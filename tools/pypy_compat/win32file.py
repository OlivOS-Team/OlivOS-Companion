"""ctypes-backed win32file subset for the PyPy compatibility runtime."""

import ctypes
from ctypes import wintypes as _wt

from _pypy_win32 import (
    INVALID_HANDLE_VALUE,
    Handle,
    handle_value,
    kernel32,
    raise_last_error,
)

ERROR_FILE_NOT_FOUND = 2
ERROR_BROKEN_PIPE = 109
ERROR_NO_DATA = 232
ERROR_PIPE_NOT_CONNECTED = 233
ERROR_PIPE_CONNECTED = 535
ERROR_PIPE_LISTENING = 536


def _is_invalid_handle(value):
    if value is None:
        return True
    try:
        number = int(value)
    except (TypeError, ValueError):
        return True
    return number in (-1, INVALID_HANDLE_VALUE & 0xFFFFFFFFFFFFFFFF)


def CreateFile(
    file_name,
    desired_access,
    share_mode,
    security_attributes=None,
    creation_disposition=3,
    flags_and_attributes=0,
    template_file=None,
):
    value = kernel32.CreateFileW(
        str(file_name),
        int(desired_access),
        int(share_mode),
        None,
        int(creation_disposition),
        int(flags_and_attributes),
        None,
    )
    if _is_invalid_handle(value):
        raise_last_error('CreateFile')
    return Handle(value)


def WriteFile(handle, data, overlapped=None):
    payload = bytes(data)
    if payload:
        buffer = ctypes.create_string_buffer(payload, len(payload))
        written = _wt.DWORD(0)
        ok = kernel32.WriteFile(
            _wt.HANDLE(handle_value(handle)),
            ctypes.cast(buffer, ctypes.c_void_p),
            len(payload),
            ctypes.byref(written),
            None,
        )
    else:
        written = _wt.DWORD(0)
        buffer = ctypes.create_string_buffer(1)
        ok = kernel32.WriteFile(
            _wt.HANDLE(handle_value(handle)),
            ctypes.cast(buffer, ctypes.c_void_p),
            0,
            ctypes.byref(written),
            None,
        )
    if not ok:
        raise_last_error('WriteFile')
    return (0, int(written.value))


def ReadFile(handle, size, overlapped=None):
    size = int(size)
    if size < 0:
        size = 0
    buffer = ctypes.create_string_buffer(max(1, size))
    read = _wt.DWORD(0)
    ok = kernel32.ReadFile(
        _wt.HANDLE(handle_value(handle)),
        ctypes.cast(buffer, ctypes.c_void_p),
        size,
        ctypes.byref(read),
        None,
    )
    if not ok:
        raise_last_error('ReadFile')
    return (0, bytes(buffer.raw[: read.value]))


def CloseHandle(handle):
    if not kernel32.CloseHandle(_wt.HANDLE(handle_value(handle))):
        raise_last_error('CloseHandle')
    return None
