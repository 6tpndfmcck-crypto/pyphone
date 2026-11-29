import Foundation
import CoreML
import UIKit

@objc(NeuralEngineBridge)
final class NeuralEngineBridge: NSObject {
    private static func fail(_ message: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["error": message])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{\"error\":\"Unknown neural engine error\"}"
    }

    private static func documentsURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func resolve(_ path: String) -> URL {
        let candidate = URL(fileURLWithPath: path)
        if candidate.isFileURL && candidate.path.hasPrefix("/") { return candidate }
        return documentsURL().appendingPathComponent("Files", isDirectory: true).appendingPathComponent(path)
    }

    private static func modelURL(_ path: String) throws -> URL {
        let url = resolve(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw NSError(domain: "PyPhoneNeural", code: 1, userInfo: [NSLocalizedDescriptionKey: "Model not found at \(url.path). Put an .mlmodel or .mlmodelc in Files."])
        }
        if url.pathExtension == "mlmodel" {
            return try MLModel.compileModel(at: url)
        }
        guard url.pathExtension == "mlmodelc" || isDirectory.boolValue else {
            throw NSError(domain: "PyPhoneNeural", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected a .mlmodel or .mlmodelc model."])
        }
        return url
    }

    private static func flatten(_ value: Any, shape: inout [Int], depth: Int = 0) throws -> [Double] {
        guard depth < 16 else { throw NSError(domain: "PyPhoneNeural", code: 3, userInfo: [NSLocalizedDescriptionKey: "Tensor nesting is too deep."]) }
        if let array = value as? [Any] {
            if depth == shape.count { shape.append(array.count) }
            else if shape[depth] != array.count { throw NSError(domain: "PyPhoneNeural", code: 4, userInfo: [NSLocalizedDescriptionKey: "Tensor must be rectangular."]) }
            var values: [Double] = []
            for item in array { values += try flatten(item, shape: &shape, depth: depth + 1) }
            return values
        }
        guard let number = value as? NSNumber else {
            throw NSError(domain: "PyPhoneNeural", code: 5, userInfo: [NSLocalizedDescriptionKey: "Tensor values must be numbers."])
        }
        return [number.doubleValue]
    }

    private static func featureValue(_ value: Any, description: MLFeatureDescription?) throws -> MLFeatureValue {
        if let number = value as? NSNumber, let description = description {
            switch description.type {
            case .int64: return MLFeatureValue(int64: number.int64Value)
            case .double: return MLFeatureValue(double: number.doubleValue)
            default: break
            }
        }
        if let string = value as? String { return MLFeatureValue(string: string) }
        var shape: [Int] = []
        let values = try flatten(value, shape: &shape)
        guard !shape.isEmpty else {
            return MLFeatureValue(double: values.first ?? 0)
        }
        let multiArray = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        for (index, number) in values.enumerated() {
            multiArray[NSNumber(value: index)] = NSNumber(value: number)
        }
        return MLFeatureValue(multiArray: multiArray)
    }

    private static func provider(_ values: [String: Any], descriptions: [String: MLFeatureDescription]) throws -> MLDictionaryFeatureProvider {
        var dictionary: [String: MLFeatureValue] = [:]
        for (name, value) in values {
            dictionary[name] = try featureValue(value, description: descriptions[name])
        }
        return try MLDictionaryFeatureProvider(dictionary: dictionary)
    }

    private static func jsonValue(_ feature: MLFeatureValue) -> Any {
        switch feature.type {
        case .double: return feature.doubleValue
        case .int64: return feature.int64Value
        case .string: return feature.stringValue ?? ""
        case .multiArray:
            guard let array = feature.multiArrayValue else { return NSNull() }
            let values = (0..<array.count).map { array[NSNumber(value: $0)].doubleValue }
            return ["shape": array.shape.map { $0.intValue }, "values": values]
        default: return NSNull()
        }
    }

    private static func jsonData(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    @objc(handleAction:payload:)
    static func handleAction(_ action: String, payload: String) -> String {
        do {
            guard let data = payload.data(using: .utf8),
                  let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return fail("Request payload must be a JSON object.")
            }
            switch action {
            case "info":
                return try jsonData([
                    "available": true,
                    "framework": "Core ML",
                    "compute_units": "all",
                    "inference": "Core ML selects among Apple Neural Engine, GPU, and CPU for supported operations.",
                    "training": "Core ML on-device updates for models containing updatable layers.",
                    "device": UIDevice.current.model
                ])
            case "predict":
                guard let path = request["model"] as? String,
                      let inputs = request["inputs"] as? [String: Any] else {
                    return fail("predict requires model=path and inputs={feature: value}.")
                }
                let url = try modelURL(path)
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .all
                let model = try MLModel(contentsOf: url, configuration: configuration)
                let provider = try provider(inputs, descriptions: model.modelDescription.inputDescriptionsByName)
                let prediction = try model.prediction(from: provider)
                var outputs: [String: Any] = [:]
                for name in prediction.featureNames {
                    if let value = prediction.featureValue(for: name) { outputs[name] = jsonValue(value) }
                }
                return try jsonData(["outputs": outputs, "compute_units": "all", "model": url.lastPathComponent])
            case "train":
                guard let path = request["model"] as? String,
                      let samples = request["samples"] as? [[String: Any]], !samples.isEmpty else {
                    return fail("train requires an updatable model and a non-empty samples list of feature dictionaries.")
                }
                let sourceURL = try modelURL(path)
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .all
                let descriptionModel = try MLModel(contentsOf: sourceURL, configuration: configuration)
                guard descriptionModel.modelDescription.isUpdatable else {
                    return fail("This model is not updatable. Training requires a Core ML model exported with updatable layers and training input descriptions.")
                }
                let trainingDescriptions = descriptionModel.modelDescription.trainingInputDescriptionsByName
                let providers = try samples.map { try provider($0, descriptions: trainingDescriptions) }
                let batch = MLArrayBatchProvider(array: providers)
                let outputPath = request["output"] as? String
                let destination = outputPath.map(resolve) ?? sourceURL.deletingLastPathComponent().appendingPathComponent("updated_\(sourceURL.deletingPathExtension().lastPathComponent).mlmodelc")
                let semaphore = DispatchSemaphore(value: 0)
                var completionError: Error?
                var savedPath: String?
                let task = try MLUpdateTask(forModelAt: sourceURL, trainingData: batch, configuration: configuration) { context in
                    do {
                        try context.model.write(to: destination)
                        savedPath = destination.path
                    } catch {
                        completionError = error
                    }
                    semaphore.signal()
                }
                task.resume()
                semaphore.wait()
                if let error = completionError { throw error }
                return try jsonData([
                    "trained": true,
                    "model": savedPath ?? destination.path,
                    "samples": samples.count,
                    "compute_units": "all",
                    "note": "Core ML completed an on-device update. Actual accelerator placement is selected by Core ML."
                ])
            default:
                return fail("Unknown neural action: \(action)")
            }
        } catch {
            return fail(error.localizedDescription)
        }
    }
}
