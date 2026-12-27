"""Stub win32com.client for the PyPy compatibility runtime."""


class _UnsupportedDispatch:
    def __init__(self, *args, **kwargs):
        raise RuntimeError(
            'COM automation is not available in the PyPy compatibility runtime'
        )


class Dispatch(_UnsupportedDispatch):
    pass


class DispatchEx(_UnsupportedDispatch):
    pass


class gencache:
    @staticmethod
    def EnsureDispatch(*args, **kwargs):
        return Dispatch(*args, **kwargs)
