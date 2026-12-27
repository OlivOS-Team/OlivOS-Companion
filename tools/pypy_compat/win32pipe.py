"""ctypes-backed win32pipe subset for the PyPy compatibility runtime."""

import ctypes
from ctypes import wintypes as _wt

from _pypy_win32 import (
    INVALID_HANDLE_VALUE,
    Handle,
    handle_value,
    kernel32,
    raise_last_error,
)

PIPE_ACCESS_INBOUND = 0x00000001
PIPE_ACCESS_OUTBOUND = 0x00000002
PIPE_ACCESS_DUPLEX = 0x00000003
PIPE_TYPE_BYTE = 0x00000000
PIPE_TYPE_MESSAGE = 0x00000004
PIPE_READMODE_BYTE = 0x00000000
PIPE_READMODE_MESSAGE = 0x00000002
PIPE_WAIT = 0x00000000
PIPE_NOWAIT = 0x00000001
PIPE_UNLIMITED_INSTANCES = 255
PIPE_REJECT_REMOTE_CLIENTS = 0x00000008
FILE_FLAG_FIRST_PIPE_INSTANCE = 0x00080000


def _is_invalid_handle(value):
    if value is None:
        return True
    try:
        number = int(value)
    except (TypeError, ValueError):
        return True
    return number in (-1, INVALID_HANDLE_VALUE & 0xFFFFFFFFFFFFFFFF)


def WaitNamedPipe(pipe_name, timeout):
    if not kernel32.WaitNamedPipeW(str(pipe_name), int(timeout)):
        raise_last_error('WaitNamedPipe')
    return None


def CreateNamedPipe(
    pipe_name,
    open_mode,
    pipe_mode,
    max_instances,
    out_buffer_size,
    in_buffer_size,
    default_timeout,
    security_attributes=None,
):
    attributes = None
    attributes_pointer = None
    if security_attributes is not None:
        if hasattr(security_attributes, '_as_ctypes'):
            attributes = security_attributes._as_ctypes()
        else:
            attributes = security_attributes
        attributes_pointer = ctypes.cast(
            ctypes.byref(attributes),
            ctypes.c_void_p,
        )
    value = kernel32.CreateNamedPipeW(
        str(pipe_name),
        int(open_mode),
        int(pipe_mode),
        int(max_instances),
        int(out_buffer_size),
        int(in_buffer_size),
        int(default_timeout),
        attributes_pointer,
    )
    if _is_invalid_handle(value):
        raise_last_error('CreateNamedPipe')
    return Handle(value)


def ConnectNamedPipe(handle, overlapped=None):
    if not kernel32.ConnectNamedPipe(
        _wt.HANDLE(handle_value(handle)),
        None,
    ):
        raise_last_error('ConnectNamedPipe')
    return None


def DisconnectNamedPipe(handle):
    if not kernel32.DisconnectNamedPipe(_wt.HANDLE(handle_value(handle))):
        raise_last_error('DisconnectNamedPipe')
    return None


def SetNamedPipeHandleState(
    handle,
    pipe_mode,
    max_collection_count=None,
    collect_data_timeout=None,
):
    mode = _wt.DWORD(int(pipe_mode))
    max_count = (
        _wt.DWORD(int(max_collection_count))
        if max_collection_count is not None
        else None
    )
    timeout = (
        _wt.DWORD(int(collect_data_timeout))
        if collect_data_timeout is not None
        else None
    )
    ok = kernel32.SetNamedPipeHandleState(
        _wt.HANDLE(handle_value(handle)),
        ctypes.byref(mode),
        ctypes.byref(max_count) if max_count is not None else None,
        ctypes.byref(timeout) if timeout is not None else None,
    )
    if not ok:
        raise_last_error('SetNamedPipeHandleState')
    return None
