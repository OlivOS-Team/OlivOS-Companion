"""Stub pythoncom module for the PyPy compatibility runtime (COM unavailable)."""


class com_error(Exception):
    pass


def CoInitialize(*args, **kwargs):
    return None


def CoInitializeEx(*args, **kwargs):
    return None


def CoUninitialize(*args, **kwargs):
    return None
