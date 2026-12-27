"""ctypes-backed win32security subset for the PyPy compatibility runtime."""

import ctypes
from ctypes import wintypes as _wt

from _pypy_win32 import (
    Handle,
    advapi32,
    handle_value,
    kernel32,
    raise_last_error,
)

ACL_REVISION = 2
ACL_REVISION_DS = 4
TokenUser = 1
TokenGroups = 2
SE_FILE_OBJECT = 1
SE_REGISTRY_KEY = 4
DACL_SECURITY_INFORMATION = 0x00000004
PROTECTED_DACL_SECURITY_INFORMATION = 0x80000000
UNPROTECTED_DACL_SECURITY_INFORMATION = 0x20000000
OWNER_SECURITY_INFORMATION = 0x00000001
GROUP_SECURITY_INFORMATION = 0x00000002
SACL_SECURITY_INFORMATION = 0x00000008


class _Sid:
    def __init__(self, buffer):
        self._buffer = buffer
        self._ptr = ctypes.cast(self._buffer, ctypes.c_void_p)

    @property
    def pointer(self):
        return self._ptr

    @classmethod
    def from_pointer(cls, pointer):
        if not pointer:
            raise ValueError('null SID pointer')
        length = advapi32.GetLengthSid(ctypes.c_void_p(pointer))
        if length <= 0:
            raise_last_error('GetLengthSid')
        buffer = ctypes.create_string_buffer(length)
        if not advapi32.CopySid(
            length,
            ctypes.cast(buffer, ctypes.c_void_p),
            ctypes.c_void_p(pointer),
        ):
            raise_last_error('CopySid')
        return cls(buffer)


class ACL:
    def __init__(self):
        self._capacity = 4096
        self._buffer = ctypes.create_string_buffer(self._capacity)
        self._ptr = ctypes.cast(self._buffer, ctypes.c_void_p)
        if not advapi32.InitializeAcl(self._ptr, self._capacity, ACL_REVISION):
            raise_last_error('InitializeAcl')

    @property
    def pointer(self):
        return self._ptr

    def AddAccessAllowedAce(self, revision, access_mask, sid):
        if isinstance(sid, _Sid):
            sid_ptr = sid.pointer
        elif hasattr(sid, 'pointer'):
            sid_ptr = sid.pointer
        else:
            sid_ptr = ctypes.c_void_p(handle_value(sid))
        if not advapi32.AddAccessAllowedAce(
            self._ptr,
            int(revision),
            int(access_mask),
            sid_ptr,
        ):
            raise_last_error('AddAccessAllowedAce')
        return None


def OpenProcessToken(process_handle, access):
    token = _wt.HANDLE()
    if not advapi32.OpenProcessToken(
        _wt.HANDLE(handle_value(process_handle)),
        int(access),
        ctypes.byref(token),
    ):
        raise_last_error('OpenProcessToken')
    return Handle(token.value)


def GetTokenInformation(token_handle, info_class):
    token_value = _wt.HANDLE(handle_value(token_handle))
    needed = _wt.DWORD(0)
    advapi32.GetTokenInformation(
        token_value,
        int(info_class),
        None,
        0,
        ctypes.byref(needed),
    )
    if needed.value == 0:
        raise_last_error('GetTokenInformation')
    buffer = ctypes.create_string_buffer(needed.value)
    if not advapi32.GetTokenInformation(
        token_value,
        int(info_class),
        ctypes.cast(buffer, ctypes.c_void_p),
        needed.value,
        ctypes.byref(needed),
    ):
        raise_last_error('GetTokenInformation')
    if int(info_class) == TokenUser:
        sid_pointer = ctypes.c_void_p.from_buffer(buffer).value
        return (_Sid.from_pointer(sid_pointer),)
    return (bytes(buffer.raw),)


def ConvertSidToStringSid(sid):
    if isinstance(sid, _Sid):
        sid_ptr = sid.pointer
    elif hasattr(sid, 'pointer'):
        sid_ptr = sid.pointer
    else:
        sid_ptr = ctypes.c_void_p(handle_value(sid))
    text_pointer = _wt.LPWSTR()
    if not advapi32.ConvertSidToStringSidW(
        sid_ptr,
        ctypes.byref(text_pointer),
    ):
        raise_last_error('ConvertSidToStringSid')
    try:
        return str(text_pointer.value)
    finally:
        kernel32.LocalFree(ctypes.cast(text_pointer, ctypes.c_void_p))


def SetNamedSecurityInfo(
    object_name,
    object_type,
    security_info,
    owner=None,
    group=None,
    dacl=None,
    sacl=None,
):
    def resolve(value):
        if value is None:
            return None
        if isinstance(value, ACL):
            return value.pointer
        if hasattr(value, 'pointer'):
            return value.pointer
        if hasattr(value, '_ptr'):
            return value._ptr
        if hasattr(value, '_as_ctypes'):
            attrs = value._as_ctypes()
            return attrs
        return value

    owner_ptr = resolve(owner)
    group_ptr = resolve(group)
    dacl_ptr = resolve(dacl)
    sacl_ptr = resolve(sacl)
    result = advapi32.SetNamedSecurityInfoW(
        str(object_name),
        int(object_type),
        int(security_info),
        owner_ptr,
        group_ptr,
        dacl_ptr,
        sacl_ptr,
    )
    if result != 0:
        import pywintypes

        raise pywintypes.error(
            result,
            'SetNamedSecurityInfo',
            ctypes.FormatError(result),
        )
    return None
