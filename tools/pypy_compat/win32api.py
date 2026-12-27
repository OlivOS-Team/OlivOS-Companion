"""Minimal win32api subset used by OlivOS WebUI auth/local IPC."""

from _pypy_win32 import Handle, kernel32


def GetCurrentProcess():
    return Handle(kernel32.GetCurrentProcess(), closeable=False)
