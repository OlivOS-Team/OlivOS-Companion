"""pywintypes-compatible error and SECURITY_ATTRIBUTES helpers for PyPy."""

import ctypes
from ctypes import wintypes as _wt

from _pypy_win32 import advapi32, raise_last_error


class error(Exception):
    def __init__(self, winerror=0, funcname='', strerror=''):
        if isinstance(winerror, str) and not funcname and not strerror:
            self.winerror = 0
            self.funcname = ''
            self.strerror = winerror
            super().__init__(winerror)
        else:
            self.winerror = int(winerror)
            self.funcname = '' if funcname is None else str(funcname)
            self.strerror = '' if strerror is None else str(strerror)
            super().__init__(self.winerror, self.funcname, self.strerror)


class SECURITY_DESCRIPTOR:
    """Self-relative security descriptor wrapper used for named-pipe DACLs."""

    def __init__(self):
        self._buffer = ctypes.create_string_buffer(64)
        self._ptr = ctypes.cast(self._buffer, ctypes.c_void_p)
        self._acl = None
        if not advapi32.InitializeSecurityDescriptor(self._ptr, 1):
            raise_last_error('InitializeSecurityDescriptor')

    @property
    def pointer(self):
        return self._ptr

    def SetSecurityDescriptorDacl(self, present, acl, defaulted):
        acl_ptr = acl._ptr if acl is not None else None
        if not advapi32.SetSecurityDescriptorDacl(
            self._ptr,
            bool(present),
            acl_ptr,
            bool(defaulted),
        ):
            raise_last_error('SetSecurityDescriptorDacl')
        self._acl = acl
        return None


class SECURITY_ATTRIBUTES:
    def __init__(self):
        self.nLength = 0
        self.bInheritHandle = False
        self.SECURITY_DESCRIPTOR = SECURITY_DESCRIPTOR()

    def _as_ctypes(self):
        class _SecurityAttributes(ctypes.Structure):
            _fields_ = [
                ('nLength', _wt.DWORD),
                ('lpSecurityDescriptor', ctypes.c_void_p),
                ('bInheritHandle', _wt.BOOL),
            ]

        attributes = _SecurityAttributes()
        attributes.nLength = ctypes.sizeof(_SecurityAttributes)
        descriptor = self.SECURITY_DESCRIPTOR
        attributes.lpSecurityDescriptor = (
            descriptor.pointer.value if descriptor is not None else None
        )
        attributes.bInheritHandle = bool(self.bInheritHandle)
        self.nLength = attributes.nLength
        return attributes
