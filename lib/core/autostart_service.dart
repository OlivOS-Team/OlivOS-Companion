import 'dart:io';

/// Manages per-user launch-at-startup registration on desktop platforms.
class AutostartService {
  static const _linuxDesktopFileName = 'olivos-companion.desktop';
  static const _windowsValueName = 'OlivOS Companion';
  static const _macosLabel = 'com.olivosteam.olivos_companion';

  static Future<void> setEnabled(bool enabled) async {
    if (Platform.isWindows) {
      await _setWindows(enabled);
    } else if (Platform.isMacOS) {
      await _setMacos(enabled);
    } else if (Platform.isLinux) {
      await _setLinux(enabled);
    }
  }

  static Future<void> _setWindows(bool enabled) async {
    const key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
    if (enabled) {
      await Process.run('reg', [
        'add',
        key,
        '/v',
        _windowsValueName,
        '/t',
        'REG_SZ',
        '/d',
        Platform.resolvedExecutable,
        '/f',
      ]);
    } else {
      await Process.run('reg', ['delete', key, '/v', _windowsValueName, '/f']);
    }
  }

  static File _macosPlist() {
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '';
    return File('$home/Library/LaunchAgents/$_macosLabel.plist');
  }

  static Future<void> _setMacos(bool enabled) async {
    final file = _macosPlist();
    if (!enabled) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      return;
    }
    await file.parent.create(recursive: true);
    final executable = _xmlEscape(Platform.resolvedExecutable);
    await file.writeAsString(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      '<plist version="1.0">\n'
      '<dict>\n'
      '  <key>Label</key><string>$_macosLabel</string>\n'
      '  <key>ProgramArguments</key>\n'
      '  <array><string>$executable</string></array>\n'
      '  <key>RunAtLoad</key><true/>\n'
      '</dict>\n'
      '</plist>\n',
      flush: true,
    );
  }

  static File _linuxDesktopFile() {
    final configHome =
        Platform.environment['XDG_CONFIG_HOME'] ??
        '${Platform.environment['HOME'] ?? ''}/.config';
    return File('$configHome/autostart/$_linuxDesktopFileName');
  }

  static Future<void> _setLinux(bool enabled) async {
    final file = _linuxDesktopFile();
    if (!enabled) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      return;
    }
    await file.parent.create(recursive: true);
    final executable = Platform.resolvedExecutable.replaceAll('"', r'\"');
    await file.writeAsString(
      '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=OlivOS Companion\n'
      'Exec="$executable"\n'
      'X-GNOME-Autostart-enabled=true\n',
      flush: true,
    );
  }

  static String _xmlEscape(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
  }
}
