"""Native Core ML access for PyPhone.

Inference uses Core ML with all available compute units (ANE/GPU/CPU).
Training uses Core ML's on-device update API and requires an updatable model.
"""
import json

try:
    import _pyphone_neural
except ImportError as exc:
    raise ImportError("PyPhone's native Neural Engine bridge is unavailable. Update/rebuild PyPhone.") from exc


def _call(action, **payload):
    raw = _pyphone_neural.dispatch(action, json.dumps(payload, allow_nan=False))
    result = json.loads(raw)
    if "error" in result:
        raise RuntimeError(result["error"])
    return result


def info():
    """Return Core ML and accelerator capabilities exposed by this device."""
    return _call("info")


def predict(model, inputs):
    """Run model inference.

    model: path to a .mlmodel or .mlmodelc inside PyPhone's Files folder.
    inputs: dict mapping Core ML input feature names to numbers or nested lists.
    """
    if not isinstance(inputs, dict):
        raise TypeError("inputs must be a dictionary of feature names to values")
    return _call("predict", model=str(model), inputs=inputs)


def train(model, samples, *, output=None):
    """Update a Core ML model that was exported with updatable layers.

    samples is a list of dictionaries containing the model's training feature
    names, including target/label features. Training is performed on-device.
    """
    if not isinstance(samples, (list, tuple)) or not samples:
        raise ValueError("samples must be a non-empty list of training dictionaries")
    payload = {"model": str(model), "samples": list(samples)}
    if output is not None:
        payload["output"] = str(output)
    return _call("train", **payload)


__all__ = ["info", "predict", "train"]
