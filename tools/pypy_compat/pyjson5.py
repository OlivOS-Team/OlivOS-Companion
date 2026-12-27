"""Pure-Python pyjson5 compatibility shim backed by the ``json5`` package."""

import json5 as _json5


def loads(text, *args, **kwargs):
    return _json5.loads(text, *args, **kwargs)


def decode(text, *args, **kwargs):
    return loads(text, *args, **kwargs)


def load(stream, *args, **kwargs):
    return _json5.load(stream, *args, **kwargs)


def dumps(value, *args, **kwargs):
    return _json5.dumps(value, *args, **kwargs)


def encode(value, *args, **kwargs):
    return dumps(value, *args, **kwargs)


def dump(value, stream, *args, **kwargs):
    return _json5.dump(value, stream, *args, **kwargs)
