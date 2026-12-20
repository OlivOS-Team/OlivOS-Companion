import Cocoa
import Darwin
import FlutterMacOS

private struct TrayEntry {
  let id: String
  let label: String
  let separator: Bool
}

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var windowChannel: FlutterMethodChannel?
  private var titleBarDark = false
  private var launchSplashActive = false
  private var accentColor: NSColor?
  private var accentDark = false
  private var statusItem: NSStatusItem?
  private var trayLockDescriptor: Int32 = -1
  private var runtimeServiceLockDescriptor: Int32 = -1
  private var trayEntries: [TrayEntry] = []
  private var closeToTray = false
  private var allowClose = false

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // Keep a compact, usable viewport available on desktop.
    self.minSize = NSSize(width: 480, height: 640)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "olivos_companion/window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "setTitleBarTheme":
        guard let dark = call.arguments as? Bool else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Expected a boolean",
              details: nil
            )
          )
          return
        }
        self?.titleBarDark = dark
        self?.applyTitleBarStyle()
        result(nil)
      case "setTitleBarAccent":
        guard
          let args = call.arguments as? [String: Any],
          let color = (args["color"] as? NSNumber)?.intValue,
          let dark = args["dark"] as? Bool
        else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Expected color and dark",
              details: nil
            )
          )
          return
        }
        self?.accentColor = NSColor(
          srgbRed: CGFloat((color >> 16) & 0xFF) / 255.0,
          green: CGFloat((color >> 8) & 0xFF) / 255.0,
          blue: CGFloat(color & 0xFF) / 255.0,
          alpha: 1.0
        )
        self?.accentDark = dark
        self?.applyTitleBarStyle()
        result(nil)
      case "clearTitleBarAccent":
        self?.accentColor = nil
        self?.applyTitleBarStyle()
        result(nil)
      case "setLaunchSplashActive":
        guard let active = call.arguments as? Bool else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Expected a boolean",
              details: nil
            )
          )
          return
        }
        self?.launchSplashActive = active
        self?.applyTitleBarStyle()
        result(nil)
      case "getRefreshRate":
        guard let screen = self?.screen ?? NSScreen.main else {
          result(
            FlutterError(
              code: "unavailable",
              message: "Could not find active screen",
              details: nil
            )
          )
          return
        }
        result(screen.maximumFramesPerSecond)
      case "acquireRuntimeServiceLock":
        result(self?.acquireRuntimeServiceOwnership() ?? false)
      case "initTray":
        guard let self else {
          result(false)
          return
        }
        if self.statusItem == nil {
          guard self.acquireTrayOwnership() else {
            result(false)
            return
          }
          let args = call.arguments as? [String: Any]
          let tooltip = (args?["tooltip"] as? String) ?? "OlivOS Companion"
          let statusItem = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.squareLength
          )
          if let iconPath = args?["iconPath"] as? String,
            let image = NSImage(contentsOfFile: iconPath)
          {
            image.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = image
          } else {
            statusItem.button?.title = "O"
          }
          statusItem.button?.toolTip = tooltip
          self.statusItem = statusItem
        }
        result(true)
      case "setTrayMenu":
        guard
          let args = call.arguments as? [String: Any],
          let items = args["items"] as? [[String: Any]]
        else {
          result(nil)
          return
        }
        self?.trayEntries = items.map { item in
          TrayEntry(
            id: item["id"] as? String ?? "",
            label: item["label"] as? String ?? "",
            separator: item["separator"] as? Bool ?? false
          )
        }
        self?.rebuildTrayMenu()
        result(nil)
      case "setCloseToTray":
        self?.closeToTray = (call.arguments as? Bool) ?? false
        result(nil)
      case "showWindow":
        self?.showMainWindow()
        result(nil)
      case "hideWindow":
        self?.orderOut(nil)
        result(nil)
      case "quitApp":
        self?.allowClose = true
        self?.statusItem = nil
        self?.releaseTrayOwnership()
        NSApp.terminate(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    windowChannel = channel
    self.delegate = self

    super.awakeFromNib()

    let info = Bundle.main.localizedInfoDictionary ?? Bundle.main.infoDictionary
    let appName =
      (info?["CFBundleDisplayName"] as? String)
      ?? (info?["CFBundleName"] as? String)
      ?? "OlivOS Companion"
    var title = appName
    if let version = Bundle.main.object(
      forInfoDictionaryKey: "CFBundleShortVersionString"
    ) as? String, !version.isEmpty {
      title += " v\(version)"
    }
    self.title = title
    if ProcessInfo.processInfo.arguments.contains("--local-runtime-service") {
      NSApp.setActivationPolicy(.accessory)
      self.orderOut(nil)
      DispatchQueue.main.async { [weak self] in
        self?.orderOut(nil)
      }
    }
  }

  private func rebuildTrayMenu() {
    guard let statusItem else { return }
    let menu = NSMenu()
    for entry in trayEntries {
      if entry.separator {
        menu.addItem(.separator())
        continue
      }
      let item = NSMenuItem(
        title: entry.label,
        action: #selector(handleTrayItem(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = entry.id
      menu.addItem(item)
    }
    statusItem.menu = menu
  }

  private func showMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }

  @objc private func handleTrayItem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    if id == "show" {
      showMainWindow()
      return
    }
    windowChannel?.invokeMethod("onTrayAction", arguments: id)
  }

  private func acquireTrayOwnership() -> Bool {
    if trayLockDescriptor >= 0 { return true }
    let baseURL =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let directory = baseURL.appendingPathComponent(
      "com.olivosteam.olivos_companion",
      isDirectory: true
    )
    try? FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let lockPath = directory.appendingPathComponent("tray.lock").path
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
    if fd < 0 { return false }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      Darwin.close(fd)
      return false
    }
    trayLockDescriptor = fd
    return true
  }

  private func releaseTrayOwnership() {
    if trayLockDescriptor >= 0 {
      flock(trayLockDescriptor, LOCK_UN)
      Darwin.close(trayLockDescriptor)
      trayLockDescriptor = -1
    }
  }

  private func acquireRuntimeServiceOwnership() -> Bool {
    if runtimeServiceLockDescriptor >= 0 { return true }
    let baseURL =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let directory = baseURL.appendingPathComponent(
      "com.olivosteam.olivos_companion",
      isDirectory: true
    )
    try? FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let lockPath = directory.appendingPathComponent(
      "local-runtime-service.lock"
    ).path
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
    if fd < 0 { return false }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      Darwin.close(fd)
      return false
    }
    runtimeServiceLockDescriptor = fd
    return true
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if allowClose { return true }
    if closeToTray, statusItem != nil {
      orderOut(nil)
      return false
    }
    windowChannel?.invokeMethod("onCloseRequested", arguments: nil)
    return false
  }

  private func applyTitleBarStyle() {
    if launchSplashActive {
      appearance = NSAppearance(named: .darkAqua)
      backgroundColor = NSColor(
        srgbRed: 0.0,
        green: 160.0 / 255.0,
        blue: 234.0 / 255.0,
        alpha: 1.0
      )
      titlebarAppearsTransparent = true
      titlebarSeparatorStyle = .none
      return
    }

    if let accentColor {
      appearance = NSAppearance(named: accentDark ? .darkAqua : .aqua)
      backgroundColor = accentColor
      titlebarAppearsTransparent = true
      titlebarSeparatorStyle = .none
      return
    }

    appearance = NSAppearance(named: titleBarDark ? .darkAqua : .aqua)
    backgroundColor = .windowBackgroundColor
    titlebarAppearsTransparent = false
    titlebarSeparatorStyle = .automatic
  }
}
