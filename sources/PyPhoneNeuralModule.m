#import <Foundation/Foundation.h>
#include <Python/Python.h>
#import "NeuralEngineBridge.h"

static PyObject *neural_dispatch(PyObject *self, PyObject *args) {
    const char *action = NULL;
    const char *payload = NULL;
    if (!PyArg_ParseTuple(args, "ss", &action, &payload)) return NULL;
    NSString *actionString = [NSString stringWithUTF8String:action];
    NSString *payloadString = [NSString stringWithUTF8String:payload];
    NSString *result = [NeuralEngineBridge handleAction:actionString payload:payloadString];
    return PyUnicode_FromString(result.UTF8String ?: "{}");
}

static PyMethodDef NeuralMethods[] = {
    {"dispatch", neural_dispatch, METH_VARARGS, "Dispatch a request to PyPhone's native Core ML engine."},
    {NULL, NULL, 0, NULL}
};

static struct PyModuleDef NeuralModule = {
    PyModuleDef_HEAD_INIT,
    "_pyphone_neural",
    "Native Core ML bridge for PyPhone.",
    -1,
    NeuralMethods
};

PyMODINIT_FUNC PyInit__pyphone_neural(void) {
    return PyModule_Create(&NeuralModule);
}
