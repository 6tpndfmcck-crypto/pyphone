import Foundation
import CoreML
import UIKit
import Metal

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


    private struct MetalTrainingParams {
        var samples: UInt32
        var inputSize: UInt32
        var outputSize: UInt32
        var learningRate: Float
    }

    private static let trainingShader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Params { uint samples; uint inputSize; uint outputSize; float learningRate; };
    kernel void calculateGradients(
        device const float *x [[buffer(0)]], device const float *y [[buffer(1)]],
        device const float *weights [[buffer(2)]], device const float *bias [[buffer(3)]],
        device float *gradients [[buffer(4)]], constant Params& p [[buffer(5)]],
        uint tid [[thread_position_in_grid]]) {
        uint weightCount = p.inputSize * p.outputSize;
        uint total = weightCount + p.outputSize;
        if (tid >= total) return;
        bool isBias = tid >= weightCount;
        uint output = isBias ? tid - weightCount : tid / p.inputSize;
        uint input = isBias ? 0 : tid % p.inputSize;
        float gradient = 0.0;
        for (uint sample = 0; sample < p.samples; ++sample) {
            float z = bias[output];
            for (uint j = 0; j < p.inputSize; ++j)
                z += x[sample * p.inputSize + j] * weights[output * p.inputSize + j];
            float prediction = max(0.0, z);
            float error = (prediction - y[sample * p.outputSize + output]) * (z > 0.0 ? 1.0 : 0.0);
            gradient += error * (isBias ? 1.0 : x[sample * p.inputSize + input]);
        }
        gradients[tid] = (2.0 / float(p.samples)) * gradient;
    }
    kernel void applyGradients(
        device float *weights [[buffer(0)]], device float *bias [[buffer(1)]],
        device const float *gradients [[buffer(2)]], constant Params& p [[buffer(3)]],
        uint tid [[thread_position_in_grid]]) {
        uint weightCount = p.inputSize * p.outputSize;
        uint total = weightCount + p.outputSize;
        if (tid >= total) return;
        if (tid < weightCount)
            weights[tid] -= p.learningRate * gradients[tid];
        else
            bias[tid - weightCount] -= p.learningRate * gradients[tid];
    }
    """

    private static func trainDense(_ request: [String: Any]) throws -> [String: Any] {
        guard let rows = request["inputs"] as? [[NSNumber]],
              let targets = request["targets"] as? [[NSNumber]],
              !rows.isEmpty, rows.count == targets.count, !rows[0].isEmpty, !targets[0].isEmpty else {
            throw NSError(domain: "PyPhoneNeural", code: 20, userInfo: [NSLocalizedDescriptionKey: "train_dense expects inputs and targets as non-empty rectangular 2D numeric lists with matching row counts."])
        }
        let inputSize = rows[0].count
        let outputSize = targets[0].count
        guard rows.allSatisfy({ $0.count == inputSize }), targets.allSatisfy({ $0.count == outputSize }) else {
            throw NSError(domain: "PyPhoneNeural", code: 21, userInfo: [NSLocalizedDescriptionKey: "Every input and target row must have the same width."])
        }
        let epochs = max(1, min((request["epochs"] as? Int) ?? 100, 100000))
        let learningRate = Float((request["learning_rate"] as? NSNumber)?.doubleValue ?? 0.01)
        guard learningRate.isFinite, learningRate > 0 else {
            throw NSError(domain: "PyPhoneNeural", code: 22, userInfo: [NSLocalizedDescriptionKey: "learning_rate must be a finite positive number."])
        }
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: trainingShader, options: nil),
              let gradientFunction = library.makeFunction(name: "calculateGradients"),
              let applyFunction = library.makeFunction(name: "applyGradients") else {
            throw NSError(domain: "PyPhoneNeural", code: 23, userInfo: [NSLocalizedDescriptionKey: "Metal GPU training is unavailable on this device."])
        }
        let gradientPipeline = try device.makeComputePipelineState(function: gradientFunction)
        let applyPipeline = try device.makeComputePipelineState(function: applyFunction)
        let x = rows.flatMap { $0.map { Float($0.doubleValue) } }
        let y = targets.flatMap { $0.map { Float($0.doubleValue) } }
        guard x.allSatisfy(\.isFinite), y.allSatisfy(\.isFinite) else {
            throw NSError(domain: "PyPhoneNeural", code: 24, userInfo: [NSLocalizedDescriptionKey: "Training values must be finite numbers."])
        }
        var weights = (request["weights"] as? [[NSNumber]])?.flatMap { $0.map { Float($0.doubleValue) } }
            ?? (0..<(inputSize * outputSize)).map { Float(($0 % 7) - 3) * 0.01 }
        var bias = (request["bias"] as? [NSNumber])?.map { Float($0.doubleValue) } ?? Array(repeating: 0.01, count: outputSize)
        guard weights.count == inputSize * outputSize, bias.count == outputSize,
              weights.allSatisfy(\.isFinite), bias.allSatisfy(\.isFinite) else {
            throw NSError(domain: "PyPhoneNeural", code: 25, userInfo: [NSLocalizedDescriptionKey: "Initial weights or bias have the wrong shape or contain non-finite values."])
        }
        let xBuffer = try makeBuffer(device, values: x)
        let yBuffer = try makeBuffer(device, values: y)
        guard let weightBuffer = makeBuffer(device, values: weights),
              let biasBuffer = makeBuffer(device, values: bias),
              let gradientBuffer = device.makeBuffer(length: (weights.count + bias.count) * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw NSError(domain: "PyPhoneNeural", code: 26, userInfo: [NSLocalizedDescriptionKey: "Metal could not allocate training buffers."])
        }
        var parameters = MetalTrainingParams(samples: UInt32(rows.count), inputSize: UInt32(inputSize), outputSize: UInt32(outputSize), learningRate: learningRate)
        guard let parameterBuffer = device.makeBuffer(bytes: &parameters, length: MemoryLayout<MetalTrainingParams>.stride, options: .storageModeShared) else {
            throw NSError(domain: "PyPhoneNeural", code: 27, userInfo: [NSLocalizedDescriptionKey: "Metal could not allocate the training configuration."])
        }
        let total = weights.count + bias.count
        let threadWidth = max(1, min(gradientPipeline.maxTotalThreadsPerThreadgroup, 128))
        for _ in 0..<epochs {
            guard let command = queue.makeCommandBuffer(),
                  let gradientEncoder = command.makeComputeCommandEncoder() else {
                throw NSError(domain: "PyPhoneNeural", code: 28, userInfo: [NSLocalizedDescriptionKey: "Metal could not create a training command."])
            }
            gradientEncoder.setComputePipelineState(gradientPipeline)
            gradientEncoder.setBuffer(xBuffer, offset: 0, index: 0)
            gradientEncoder.setBuffer(yBuffer, offset: 0, index: 1)
            gradientEncoder.setBuffer(weightBuffer, offset: 0, index: 2)
            gradientEncoder.setBuffer(biasBuffer, offset: 0, index: 3)
            gradientEncoder.setBuffer(gradientBuffer, offset: 0, index: 4)
            gradientEncoder.setBuffer(parameterBuffer, offset: 0, index: 5)
            gradientEncoder.dispatchThreadgroups(MTLSize(width: (total + threadWidth - 1) / threadWidth, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: threadWidth, height: 1, depth: 1))
            gradientEncoder.endEncoding()
            guard let applyEncoder = command.makeComputeCommandEncoder() else {
                throw NSError(domain: "PyPhoneNeural", code: 29, userInfo: [NSLocalizedDescriptionKey: "Metal could not create the optimizer command."])
            }
            applyEncoder.setComputePipelineState(applyPipeline)
            applyEncoder.setBuffer(weightBuffer, offset: 0, index: 0)
            applyEncoder.setBuffer(biasBuffer, offset: 0, index: 1)
            applyEncoder.setBuffer(gradientBuffer, offset: 0, index: 2)
            applyEncoder.setBuffer(parameterBuffer, offset: 0, index: 3)
            applyEncoder.dispatchThreadgroups(MTLSize(width: (total + threadWidth - 1) / threadWidth, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: threadWidth, height: 1, depth: 1))
            applyEncoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if command.status == .error {
                throw command.error ?? NSError(domain: "PyPhoneNeural", code: 30, userInfo: [NSLocalizedDescriptionKey: "Metal training command failed."])
            }
        }
        let trainedWeights = weightBuffer.contents().bindMemory(to: Float.self, capacity: weights.count)
        let trainedBias = biasBuffer.contents().bindMemory(to: Float.self, capacity: bias.count)
        weights = Array(UnsafeBufferPointer(start: trainedWeights, count: weights.count))
        bias = Array(UnsafeBufferPointer(start: trainedBias, count: bias.count))
        var loss: Double = 0
        for sample in rows.indices {
            for output in 0..<outputSize {
                var z = Double(bias[output])
                for input in 0..<inputSize { z += Double(rows[sample][input].doubleValue) * Double(weights[output * inputSize + input]) }
                let prediction = max(0, z)
                let error = prediction - targets[sample][output].doubleValue
                loss += error * error
            }
        }
        loss /= Double(rows.count * outputSize)
        let result: [String: Any] = [
            "trained": true, "backend": "Metal GPU", "device": device.name,
            "activation": "relu", "loss": loss, "epochs": epochs,
            "weights": stride(from: 0, to: weights.count, by: inputSize).map { Array(weights[$0..<($0 + inputSize)]).map(Double.init) },
            "bias": bias.map(Double.init)
        ]
        if let output = request["output"] as? String {
            let destination = resolve(output)
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }
        return result
    }

    private static func makeBuffer(_ device: MTLDevice, values: [Float]) throws -> MTLBuffer {
        guard let buffer = values.withUnsafeBufferPointer({ pointer in
            pointer.baseAddress.map { device.makeBuffer(bytes: $0, length: values.count * MemoryLayout<Float>.stride, options: .storageModeShared) }
        }) else {
            throw NSError(domain: "PyPhoneNeural", code: 31, userInfo: [NSLocalizedDescriptionKey: "Metal could not allocate a tensor buffer."])
        }
        return buffer
    }
\n    @objc(handleAction:payload:)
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
            case "train_dense":\n                return try jsonData(trainDense(request))\n            case "predict":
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
                let originalURL = resolve(path)\n                let sourceURL = try modelURL(path)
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
