# -*- coding: utf-8 -*-
"""Companion-side Android bootstrap for running OlivOS with Chaquopy.

This module monkey-patches multiprocessing for Android and reuses OlivOS's
existing threading mode (StoppableThread/start_lite) without modifying the
downloaded OlivOS source snapshot.
"""

import ctypes
import inspect
import json
import os
import queue
import sys
import tempfile
import threading
import time
import traceback
import types
from pathlib import Path


class _ThreadQueue(queue.Queue):
    def close(self):
        pass

    def join_thread(self):
        pass

    def cancel_join_thread(self):
        pass


class _ThreadValue:
    def __init__(self, typecode, value=0):
        self._type = ctypes.c_double if typecode == 'd' else ctypes.c_int
        self._value = self._type(value)
        self._lock = threading.RLock()

    @property
    def value(self):
        return self._value.value

    @value.setter
    def value(self, value):
        self._value.value = value

    def get_lock(self):
        return self._lock


class _ThreadArray:
    def __init__(self, typecode, size_or_initializer):
        self._type = ctypes.c_double if typecode == 'd' else ctypes.c_int
        if isinstance(size_or_initializer, int):
            self._data = (self._type * size_or_initializer)()
        else:
            values = list(size_or_initializer)
            self._data = (self._type * len(values))(*values)

    def __len__(self):
        return len(self._data)

    def __getitem__(self, index):
        return self._data[index]

    def __setitem__(self, index, value):
        self._data[index] = value


class _ThreadProcess(threading.Thread):
    def __init__(self, group=None, target=None, name=None, args=(), kwargs=None,
                 daemon=None):
        super().__init__(group=group, target=target, name=name, args=args,
                         kwargs=kwargs or {}, daemon=daemon)
        self._exitcode = None

    @property
    def pid(self):
        return os.getpid()

    @property
    def exitcode(self):
        return self._exitcode

    def terminate(self):
        if not self.is_alive() or self.ident is None:
            return
        self._exitcode = -1
        try:
            res = ctypes.pythonapi.PyThreadState_SetAsyncExc(
                ctypes.c_ulong(self.ident), ctypes.py_object(SystemExit))
            if res > 1:
                ctypes.pythonapi.PyThreadState_SetAsyncExc(
                    ctypes.c_ulong(self.ident), None)
        except Exception:
            pass

    def kill(self):
        self.terminate()

    def close(self):
        pass


class _MainProcess:
    name = 'MainProcess'
    daemon = False

    @property
    def pid(self):
        return os.getpid()


def _install_pyjson5_shim():
    """Provide pyjson5 for hook imports when no Android wheel is available.

    pyjson5 is a compiled extension without Chaquopy wheels. OlivOS only
    imports it from hook modules at startup; API-compatible pure-Python json5
    covers plugins that call loads/dumps.
    """
    try:
        import pyjson5  # noqa: F401
        return
    except Exception:
        pass
    import json

    module = types.ModuleType('pyjson5')
    try:
        import json5 as _json5

        module.loads = _json5.loads
        module.load = _json5.load
        module.dumps = _json5.dumps
        module.dump = _json5.dump
    except Exception:
        module.loads = json.loads
        module.load = json.load
        module.dumps = json.dumps
        module.dump = json.dump
    sys.modules['pyjson5'] = module


def _configure_android_tempdir():
    # Android has no writable /tmp. Without a short temp dir, OlivOS's WebUI
    # local management socket exceeds the Unix socket path limit or falls
    # back to /tmp, causing WebUI startup to fail.
    if os.path.isdir('/proc/self/cwd'):
        tempfile.tempdir = '/proc/self/cwd'


def _patch_psutil():
    # Android's procfs restrictions deny reading /proc/<pid>/stat even for
    # the current app process (psutil raises AccessDenied). OlivOS calls
    # psutil.Process().create_time() while starting WebUI, so provide a stable
    # per-process fallback for self.
    import psutil

    original = psutil.Process.create_time
    if getattr(original, '_olivos_android_patched', False):
        return
    started_at = time.time()

    def create_time(self):
        try:
            return original(self)
        except psutil.Error:
            if self.pid == os.getpid():
                return started_at
            raise

    create_time._olivos_android_patched = True
    psutil.Process.create_time = create_time


def _install_compat():
    _configure_android_tempdir()
    _patch_psutil()
    import multiprocessing as mp

    _install_pyjson5_shim()
    mp.Queue = _ThreadQueue
    mp.Value = _ThreadValue
    mp.Array = _ThreadArray
    mp.Event = threading.Event
    mp.Process = _ThreadProcess
    mp.freeze_support = lambda *args, **kwargs: None
    mp.current_process = lambda: _MainProcess()
    try:
        import multiprocessing.util  # noqa: F401
    except Exception:
        util = types.ModuleType('multiprocessing.util')

        def register_after_fork(obj, func):
            return None

        util.register_after_fork = register_after_fork
        mp.util = util
        sys.modules['multiprocessing.util'] = util


def _prepare_conf(source_dir, data_dir, port, password, language):
    conf_dir = Path(data_dir) / 'conf'
    conf_dir.mkdir(parents=True, exist_ok=True)
    from OlivOS.core.boot import bootDataAPI

    basic_path = conf_dir / 'basic.json'
    data = None
    if basic_path.exists():
        try:
            data = json.loads(basic_path.read_text(encoding='utf-8'))
        except Exception:
            data = None
    if not isinstance(data, dict):
        data = json.loads(json.dumps(bootDataAPI.default_Conf))
    models = data.get('models')
    if isinstance(models, dict):
        for model in models.values():
            if isinstance(model, dict) and model.get('type') == 'webUI':
                server = model.setdefault('server', {})
                if isinstance(server, dict):
                    server['host'] = '127.0.0.1'
                    server['port'] = int(port)
    if language:
        system = data.setdefault('system', {})
        if isinstance(system, dict):
            system['language'] = language
    basic_path.write_text(
        json.dumps(data, ensure_ascii=False, indent=4), encoding='utf-8')
    patch_path = conf_dir / 'config.json'
    if not patch_path.exists():
        patch_path.write_text(
            json.dumps({'system': {'name': 'OlivOS'}}, ensure_ascii=False,
                       indent=4),
            encoding='utf-8')
    auth_path = conf_dir / 'webui_auth.json'
    if password:
        from OlivOS.webUI import authAPI

        keep_existing = False
        if auth_path.exists():
            try:
                record = authAPI.read_record(str(auth_path))
                keep_existing = authAPI.verify(password, record)
            except Exception:
                keep_existing = False
        if not keep_existing:
            record = authAPI.password_record(password)
            authAPI.write_record(str(auth_path), record, overwrite=True)


def _patch_proc_mode():
    from OlivOS.core.boot import bootRuntimeAPI

    original = bootRuntimeAPI.BootContext.resolve_proc_mode

    def resolve_proc_mode(self, model_conf=None, default='threading'):
        mode = original(self, model_conf, default)
        if mode == 'processing':
            return 'threading'
        return mode

    bootRuntimeAPI.BootContext.resolve_proc_mode = resolve_proc_mode


def _configure_logging(instance_dir):
    logs_dir = Path(instance_dir) / 'logs'
    logs_dir.mkdir(parents=True, exist_ok=True)
    log_path = logs_dir / 'instance.log'
    stream = open(log_path, 'a', encoding='utf-8', buffering=1)
    sys.stdout = stream
    sys.stderr = stream
    return stream


def start_instance(source_dir, instance_dir, port, password, language=''):
    """Entry point called by AndroidPythonRunner in the :olivos process."""
    stream = None
    try:
        data_dir = Path(instance_dir) / 'data'
        data_dir.mkdir(parents=True, exist_ok=True)
        os.chdir(str(data_dir))
        stream = _configure_logging(instance_dir)
        print('[olivos-android] starting instance', flush=True)
        _install_compat()
        if source_dir not in sys.path:
            sys.path.insert(0, source_dir)
        import OlivOS  # noqa: F401
        _prepare_conf(source_dir, str(data_dir), int(port), password, language)
        _patch_proc_mode()
        import importlib.util

        main_path = Path(source_dir) / 'main.py'
        spec = importlib.util.spec_from_file_location('olivos_main', main_path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        if language:
            os.environ['OLIVOS_LANGUAGE'] = language
        module.main([
            '--no-gui',
            '--basic-conf',
            './conf/basic.json',
            '--patch-conf',
            './conf/config.json',
        ] + (['--lang', language] if language else []))
        print('[olivos-android] OlivOS main returned', flush=True)
    except BaseException:
        details = traceback.format_exc()
        print(details, flush=True)
        try:
            if stream is not None:
                stream.flush()
        except Exception:
            pass
        raise
