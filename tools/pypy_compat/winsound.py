"""Minimal winsound stub for PyPy on Windows (imported by OlivOS/hook.py)."""

SND_SYNC = 0x0000
SND_ASYNC = 0x0001
SND_NODEFAULT = 0x0002
SND_MEMORY = 0x0004
SND_LOOP = 0x0008
SND_NOSTOP = 0x0010
SND_PURGE = 0x0040
SND_ALIAS = 0x00010000
SND_FILENAME = 0x00020000

MB_ICONASTERISK = 0x40
MB_ICONEXCLAMATION = 0x30
MB_ICONERROR = 0x10
MB_ICONHAND = 0x10
MB_ICONQUESTION = 0x20
MB_OK = 0x0


def PlaySound(*args, **kwargs):
    return None


def Beep(*args, **kwargs):
    return None


def MessageBeep(*args, **kwargs):
    return None
