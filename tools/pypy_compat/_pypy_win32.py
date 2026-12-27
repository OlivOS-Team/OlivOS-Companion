"""Minimal Win32 ctypes helpers shared by the PyPy compatibility shims.

These modules only implement the subset of pywin32 used by OlivOS' WebUI auth
and local-management IPC on Windows. They are injected into the instance venv
via PYTHONPATH by Companion; they are not installed into the system Python.
"""

import ctypes
from ctypes import wintypes

kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
advapi32 = ctypes.WinDLL('advapi32', use_last_error=True)

INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value


class Handle:
    """pywin32-like handle wrapper exposing ``Close``."""

    def __init__(self, value, *, closeable=True):
        self._value = int(value)
        self._closed = False
        self._closeable = closeable

    @property
    def value(self):
        return self._value

    def Close(self):
        if self._closed:
            return
        self._closed = True
        if not self._closeable or self._value in (0, 0xFFFFFFFFFFFFFFFF):
            return
        kernel32.CloseHandle(wintypes.HANDLE(self._value))

    close = Close

    def __int__(self):
        return self._value

    def __bool__(self):
        return bool(self._value)


def handle_value(handle):
    if isinstance(handle, Handle):
        return handle.value
    if hasattr(handle, 'value'):
        return int(handle.value)
    return int(handle)


def as_handle(value, *, closeable=True):
    if isinstance(value, Handle):
        return value
    return Handle(handle_value(value), closeable=closeable)


def raise_last_error(func_name, code=None):
    import pywintypes

    if code is None:
        code = ctypes.get_last_error()
    try:
        message = ctypes.FormatError(code)
    except Exception:
        message = ''
    raise pywintypes.error(code, func_name, message)


kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
kernel32.CloseHandle.restype = wintypes.BOOL
kernel32.GetCurrentProcess.argtypes = []
kernel32.GetCurrentProcess.restype = wintypes.HANDLE
kernel32.LocalFree.argtypes = [ctypes.c_void_p]
kernel32.LocalFree.restype = ctypes.c_void_p
kernel32.ReadFile.argtypes = [
    wintypes.HANDLE,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
    ctypes.c_void_p,
]
kernel32.ReadFile.restype = wintypes.BOOL
kernel32.WriteFile.argtypes = [
    wintypes.HANDLE,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
    ctypes.c_void_p,
]
kernel32.WriteFile.restype = wintypes.BOOL
kernel32.CreateFileW.argtypes = [
    wintypes.LPCWSTR,
    wintypes.DWORD,
    wintypes.DWORD,
    ctypes.c_void_p,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.HANDLE,
]
kernel32.CreateFileW.restype = wintypes.HANDLE
kernel32.WaitNamedPipeW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD]
kernel32.WaitNamedPipeW.restype = wintypes.BOOL
kernel32.CreateNamedPipeW.argtypes = [
    wintypes.LPCWSTR,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    ctypes.c_void_p,
]
kernel32.CreateNamedPipeW.restype = wintypes.HANDLE
kernel32.ConnectNamedPipe.argtypes = [wintypes.HANDLE, ctypes.c_void_p]
kernel32.ConnectNamedPipe.restype = wintypes.BOOL
kernel32.DisconnectNamedPipe.argtypes = [wintypes.HANDLE]
kernel32.DisconnectNamedPipe.restype = wintypes.BOOL
kernel32.SetNamedPipeHandleState.argtypes = [
    wintypes.HANDLE,
    ctypes.POINTER(wintypes.DWORD),
    ctypes.POINTER(wintypes.DWORD),
    ctypes.POINTER(wintypes.DWORD),
]
kernel32.SetNamedPipeHandleState.restype = wintypes.BOOL

advapi32.OpenProcessToken.argtypes = [
    wintypes.HANDLE,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.HANDLE),
]
advapi32.OpenProcessToken.restype = wintypes.BOOL
advapi32.GetTokenInformation.argtypes = [
    wintypes.HANDLE,
    ctypes.c_int,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
]
advapi32.GetTokenInformation.restype = wintypes.BOOL
advapi32.ConvertSidToStringSidW.argtypes = [
    ctypes.c_void_p,
    ctypes.POINTER(wintypes.LPWSTR),
]
advapi32.ConvertSidToStringSidW.restype = wintypes.BOOL
advapi32.SetNamedSecurityInfoW.argtypes = [
    wintypes.LPCWSTR,
    ctypes.c_int,
    wintypes.DWORD,
    ctypes.c_void_p,
    ctypes.c_void_p,
    ctypes.c_void_p,
    ctypes.c_void_p,
]
advapi32.SetNamedSecurityInfoW.restype = wintypes.DWORD
advapi32.InitializeSecurityDescriptor.argtypes = [
    ctypes.c_void_p,
    wintypes.DWORD,
]
advapi32.InitializeSecurityDescriptor.restype = wintypes.BOOL
advapi32.SetSecurityDescriptorDacl.argtypes = [
    ctypes.c_void_p,
    wintypes.BOOL,
    ctypes.c_void_p,
    wintypes.BOOL,
]
advapi32.SetSecurityDescriptorDacl.restype = wintypes.BOOL
advapi32.GetLengthSid.argtypes = [ctypes.c_void_p]
advapi32.GetLengthSid.restype = wintypes.DWORD
advapi32.CopySid.argtypes = [
    wintypes.DWORD,
    ctypes.c_void_p,
    ctypes.c_void_p,
]
advapi32.CopySid.restype = wintypes.BOOL
advapi32.InitializeAcl.argtypes = [
    ctypes.c_void_p,
    wintypes.DWORD,
    wintypes.DWORD,
]
advapi32.InitializeAcl.restype = wintypes.BOOL
advapi32.AddAccessAllowedAce.argtypes = [
    ctypes.c_void_p,
    wintypes.DWORD,
    wintypes.DWORD,
    ctypes.c_void_p,
]
advapi32.AddAccessAllowedAce.restype = wintypes.BOOL
