# PyPhone Neural Engine

PyPhone exposes native Apple machine-learning APIs through the built-in `neural` Python module. No PyTorch or JAX package is required.

## Hardware-backed inference

Put a Core ML `.mlmodel` or compiled `.mlmodelc` model in PyPhone's Files folder. Core ML is configured with `MLComputeUnits.all`, allowing the system to select supported operations across the Apple Neural Engine, GPU, and CPU. This is an acceleration request, not a promise that every layer runs on the Neural Engine.

```python
import neural

print(neural.info())

result = neural.predict(
    "Models/classifier.mlmodel",
    {"input": [[0.1, 0.2, 0.3, 0.4]]},
)
print(result["outputs"])
```

The input dictionary keys and tensor shapes must match the model's Core ML input descriptions. Numeric scalars, strings, and rectangular numeric lists are supported by the current bridge. Multi-array outputs are returned as a dictionary containing `shape` and flattened `values`.

## Metal GPU training

`train_dense` trains a single fully connected ReLU layer with mean-squared-error loss using Metal compute shaders on the GPU. It is intended as a small, transparent on-device training primitive, not a replacement for a full deep-learning framework.

```python
import neural

result = neural.train_dense(
    inputs=[[0.0, 0.0], [0.0, 1.0], [1.0, 0.0], [1.0, 1.0]],
    targets=[[0.0], [1.0], [1.0], [2.0]],
    epochs=500,
    learning_rate=0.03,
    output="Models/dense_weights.json",
)
print("GPU:", result["device"])
print("loss:", result["loss"])
```

The saved JSON contains the trained weights and bias. This is a one-layer ReLU model; the current API does not yet export those weights as a Core ML model.

## Core ML on-device model updates

`neural.train(model, samples)` uses Apple's `MLUpdateTask` to update a compiled Core ML model that was explicitly exported with updatable layers and training inputs. Ordinary inference-only models cannot be trained this way. Training examples must provide the feature names and value shapes described by that model.

```python
result = neural.train(
    "Models/updatable_classifier.mlmodelc",
    [
        {"features": [0.2, 0.8], "label": "A"},
        {"features": [0.9, 0.1], "label": "B"},
    ],
)
print(result["model"])
```

The updated model is written as a new `.mlmodelc` folder in Files by default; the original model is not overwritten.

## API

- `neural.info()`: reports the native backend and compute-unit policy.
- `neural.predict(model, inputs)`: Core ML inference with all available compute units.
- `neural.train_dense(inputs, targets, ...)`: single-layer ReLU training on Metal GPU.
- `neural.train(model, samples, ...)`: Core ML on-device update for updatable models.

The first implementation supports numeric arrays and strings, not image feature conversion or arbitrary custom model operators. Actual accelerator placement remains Core ML's decision.
