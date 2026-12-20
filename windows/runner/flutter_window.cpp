#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <windowsx.h>

#include <cstdint>
#include <cwchar>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr int kFullscreenHotkeyId = 1;
constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr UINT kTrayCommandBase = 40000;

COLORREF ColorRefFromRgbValue(int64_t value) {
  return RGB(static_cast<BYTE>((value >> 16) & 0xFF),
             static_cast<BYTE>((value >> 8) & 0xFF),
             static_cast<BYTE>(value & 0xFF));
}

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return std::wstring();
  const int size = MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                       static_cast<int>(value.size()), nullptr,
                                       0);
  if (size <= 0) return std::wstring();
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size);
  return result;
}

std::string GetString(const flutter::EncodableMap& map, const char* key) {
  auto entry = map.find(flutter::EncodableValue(std::string(key)));
  if (entry == map.end()) return std::string();
  if (const auto* value = std::get_if<std::string>(&entry->second)) {
    return *value;
  }
  return std::string();
}

bool GetBool(const flutter::EncodableMap& map, const char* key,
             bool fallback) {
  auto entry = map.find(flutter::EncodableValue(std::string(key)));
  if (entry == map.end()) return fallback;
  if (const auto* value = std::get_if<bool>(&entry->second)) {
    return *value;
  }
  return fallback;
}

std::optional<int64_t> EncodableInt(const flutter::EncodableMap& map,
                                    const char* key) {
  auto entry = map.find(flutter::EncodableValue(std::string(key)));
  if (entry == map.end()) {
    return std::nullopt;
  }
  if (const auto* value = std::get_if<int32_t>(&entry->second)) {
    return *value;
  }
  if (const auto* value = std::get_if<int64_t>(&entry->second)) {
    return *value;
  }
  return std::nullopt;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "olivos_companion/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setTitleBarTheme") {
          const auto* dark_mode = std::get_if<bool>(call.arguments());
          if (dark_mode == nullptr) {
            result->Error("invalid_arguments", "Expected a boolean");
            return;
          }
          SetThemeOverride(*dark_mode);
          result->Success();
          return;
        }
        if (call.method_name() == "setTitleBarAccent") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (args == nullptr) {
            result->Error("invalid_arguments", "Expected an argument map");
            return;
          }
          const std::optional<int64_t> color = EncodableInt(*args, "color");
          const std::optional<int64_t> text = EncodableInt(*args, "textColor");
          auto dark_entry =
              args->find(flutter::EncodableValue(std::string("dark")));
          const bool* dark =
              dark_entry == args->end()
                  ? nullptr
                  : std::get_if<bool>(&dark_entry->second);
          if (!color.has_value() || !text.has_value() || dark == nullptr) {
            result->Error("invalid_arguments",
                          "Expected color, textColor and dark");
            return;
          }
          SetTitleBarColors(Win32Window::TitleBarColors{
              ColorRefFromRgbValue(*color), ColorRefFromRgbValue(*text),
              *dark});
          result->Success();
          return;
        }
        if (call.method_name() == "clearTitleBarAccent") {
          SetTitleBarColors(std::nullopt);
          result->Success();
          return;
        }
        if (call.method_name() == "setLaunchSplashActive") {
          const auto* active = std::get_if<bool>(call.arguments());
          if (active == nullptr) {
            result->Error("invalid_arguments", "Expected a boolean");
            return;
          }
          SetLaunchSplashActive(*active);
          result->Success();
          return;
        }
        if (call.method_name() == "getRefreshRate") {
          HMONITOR monitor =
              MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTONEAREST);
          MONITORINFOEXW monitor_info{};
          monitor_info.cbSize = sizeof(MONITORINFOEXW);
          if (monitor == nullptr ||
              !GetMonitorInfoW(monitor, &monitor_info)) {
            result->Error("unavailable", "Could not read monitor info");
            return;
          }

          DEVMODEW mode{};
          mode.dmSize = sizeof(DEVMODEW);
          if (!EnumDisplaySettingsW(monitor_info.szDevice,
                                    ENUM_CURRENT_SETTINGS, &mode)) {
            result->Error("unavailable", "Could not read display settings");
            return;
          }
          if (mode.dmDisplayFrequency <= 1) {
            result->Error("unavailable", "Display refresh rate is unknown");
            return;
          }
          result->Success(flutter::EncodableValue(
              static_cast<int32_t>(mode.dmDisplayFrequency)));
          return;
        }
        if (call.method_name() == "acquireRuntimeServiceLock") {
          result->Success(
              flutter::EncodableValue(AcquireRuntimeServiceOwnership()));
          return;
        }
        if (call.method_name() == "initTray") {
          if (!EnsureTrayOwnership()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          std::wstring tooltip = L"OlivOS Companion";
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const std::string tip = GetString(*args, "tooltip");
            if (!tip.empty()) tooltip = Utf8ToWide(tip);
          }
          SetupTrayIcon(tooltip);
          if (!tray_created_) ReleaseTrayOwnership();
          result->Success(flutter::EncodableValue(tray_created_));
          return;
        }
        if (call.method_name() == "setTrayMenu") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (args == nullptr) {
            result->Error("invalid_arguments", "Expected an argument map");
            return;
          }
          tray_labels_.clear();
          tray_ids_.clear();
          tray_separators_.clear();
          auto items_entry =
              args->find(flutter::EncodableValue(std::string("items")));
          if (items_entry != args->end()) {
            if (const auto* items =
                    std::get_if<flutter::EncodableList>(&items_entry->second)) {
              for (const auto& item : *items) {
                const auto* map = std::get_if<flutter::EncodableMap>(&item);
                if (map == nullptr) continue;
                const bool separator = GetBool(*map, "separator", false);
                tray_separators_.push_back(separator);
                if (separator) {
                  tray_labels_.push_back(std::wstring());
                  tray_ids_.push_back(std::string());
                } else {
                  tray_ids_.push_back(GetString(*map, "id"));
                  tray_labels_.push_back(
                      Utf8ToWide(GetString(*map, "label")));
                }
              }
            }
          }
          result->Success();
          return;
        }
        if (call.method_name() == "setCloseToTray") {
          const auto* enabled = std::get_if<bool>(call.arguments());
          if (enabled == nullptr) {
            result->Error("invalid_arguments", "Expected a boolean");
            return;
          }
          close_to_tray_ = *enabled;
          result->Success();
          return;
        }
        if (call.method_name() == "showWindow") {
          ShowMainWindow();
          result->Success();
          return;
        }
        if (call.method_name() == "hideWindow") {
          HWND hwnd = GetHandle();
          if (hwnd != nullptr) ShowWindow(hwnd, SW_HIDE);
          result->Success();
          return;
        }
        if (call.method_name() == "quitApp") {
          allow_close_ = true;
          RemoveTrayIcon();
          HWND hwnd = GetHandle();
          if (hwnd != nullptr) PostMessageW(hwnd, WM_CLOSE, 0, 0);
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  if (!headless_) {
    flutter_controller_->engine()->SetNextFrameCallback([&]() {
      this->Show();
    });

    // Flutter can complete the first frame before the "show window" callback is
    // registered. The following call ensures a frame is pending to ensure the
    // window is shown. It is a no-op if the first frame hasn't completed yet.
    flutter_controller_->ForceRedraw();
  }

  return true;
}

void FlutterWindow::OnDestroy() {
  SetFullscreenHotkey(false);
  RemoveTrayIcon();
  if (runtime_service_mutex_ != nullptr) {
    CloseHandle(runtime_service_mutex_);
    runtime_service_mutex_ = nullptr;
  }
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kTrayCallbackMessage) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
        ShowMainWindow();
        return 0;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowTrayMenu();
        return 0;
      default:
        return 0;
    }
  }

  if (message == WM_COMMAND) {
    const UINT command = LOWORD(wparam);
    if (command >= kTrayCommandBase &&
        command < kTrayCommandBase + tray_ids_.size()) {
      const size_t index = command - kTrayCommandBase;
      const std::string id = tray_ids_[index];
      if (id == "show") {
        ShowMainWindow();
      } else {
        InvokeDart("onTrayAction", flutter::EncodableValue(id));
      }
      return 0;
    }
  }

  if (message == WM_CLOSE && !allow_close_) {
    if (close_to_tray_ && tray_created_) {
      ShowWindow(hwnd, SW_HIDE);
    } else {
      InvokeDart("onCloseRequested", flutter::EncodableValue());
    }
    return 0;
  }

  if (message == WM_HOTKEY && wparam == kFullscreenHotkeyId) {
    ToggleBorderlessFullscreen();
    return 0;
  }

  // Fallback when RegisterHotKey is unavailable because another process owns
  // the hotkey.
  if (message == WM_KEYDOWN && wparam == VK_F11) {
    ToggleBorderlessFullscreen();
    return 0;
  }

  if (message == WM_ACTIVATE) {
    SetFullscreenHotkey(LOWORD(wparam) != WA_INACTIVE);
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

void FlutterWindow::SetFullscreenHotkey(bool enabled) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;

  if (enabled) {
    if (!fullscreen_hotkey_registered_) {
      fullscreen_hotkey_registered_ =
          RegisterHotKey(hwnd, kFullscreenHotkeyId, MOD_NOREPEAT, VK_F11) !=
          FALSE;
    }
    return;
  }

  if (fullscreen_hotkey_registered_) {
    UnregisterHotKey(hwnd, kFullscreenHotkeyId);
    fullscreen_hotkey_registered_ = false;
  }
}

void FlutterWindow::ToggleBorderlessFullscreen() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;

  if (!is_borderless_fullscreen_) {
    saved_window_placement_.length = sizeof(saved_window_placement_);
    if (!GetWindowPlacement(hwnd, &saved_window_placement_)) return;

    HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO monitor_info{};
    monitor_info.cbSize = sizeof(monitor_info);
    if (monitor == nullptr || !GetMonitorInfo(monitor, &monitor_info)) {
      return;
    }

    saved_window_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    saved_window_ex_style_ = GetWindowLongPtr(hwnd, GWL_EXSTYLE);

    if (IsZoomed(hwnd)) {
      ShowWindow(hwnd, SW_RESTORE);
    }

    LONG_PTR style = saved_window_style_;
    style &= ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX |
               WS_SYSMENU);
    style |= WS_POPUP;
    SetWindowLongPtr(hwnd, GWL_STYLE, style);

    const RECT& monitor_rect = monitor_info.rcMonitor;
    SetWindowPos(hwnd, HWND_TOP, monitor_rect.left, monitor_rect.top,
                 monitor_rect.right - monitor_rect.left,
                 monitor_rect.bottom - monitor_rect.top,
                 SWP_FRAMECHANGED | SWP_SHOWWINDOW | SWP_NOOWNERZORDER);
    is_borderless_fullscreen_ = true;
    return;
  }

  SetWindowLongPtr(hwnd, GWL_STYLE, saved_window_style_);
  SetWindowLongPtr(hwnd, GWL_EXSTYLE, saved_window_ex_style_);
  SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  SetWindowPlacement(hwnd, &saved_window_placement_);
  is_borderless_fullscreen_ = false;
}

void FlutterWindow::SetupTrayIcon(const std::wstring& tooltip) {
  if (tray_created_) return;
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  HICON icon = LoadIconW(GetModuleHandleW(nullptr),
                         MAKEINTRESOURCEW(IDI_APP_ICON));
  if (icon == nullptr) icon = LoadIconW(nullptr, IDI_APPLICATION);
  tray_data_ = {};
  tray_data_.cbSize = static_cast<DWORD>(sizeof(tray_data_));
  tray_data_.hWnd = hwnd;
  tray_data_.uID = 1;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_data_.hIcon = icon;
  wcsncpy_s(tray_data_.szTip, _countof(tray_data_.szTip), tooltip.c_str(),
            _TRUNCATE);
  tray_created_ = Shell_NotifyIconW(NIM_ADD, &tray_data_) != FALSE;
}

bool FlutterWindow::EnsureTrayOwnership() {
  if (tray_mutex_ != nullptr) return true;
  HANDLE mutex = CreateMutexW(nullptr, FALSE, L"Local\\OlivOSCompanionTrayOwner");
  if (mutex == nullptr) return false;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(mutex);
    return false;
  }
  tray_mutex_ = mutex;
  return true;
}

void FlutterWindow::ReleaseTrayOwnership() {
  if (tray_mutex_ != nullptr) {
    CloseHandle(tray_mutex_);
    tray_mutex_ = nullptr;
  }
}

bool FlutterWindow::AcquireRuntimeServiceOwnership() {
  if (runtime_service_mutex_ != nullptr) return true;
  HANDLE mutex = CreateMutexW(
      nullptr, FALSE, L"Local\\OlivOSCompanionLocalRuntimeService");
  if (mutex == nullptr) return false;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(mutex);
    return false;
  }
  runtime_service_mutex_ = mutex;
  return true;
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_created_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_data_);
    tray_created_ = false;
  }
  ReleaseTrayOwnership();
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) return;
  for (size_t i = 0; i < tray_ids_.size(); ++i) {
    if (tray_separators_[i]) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    } else {
      AppendMenuW(menu, MF_STRING, kTrayCommandBase + static_cast<UINT>(i),
                  tray_labels_[i].c_str());
    }
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  SetForegroundWindow(hwnd);
  TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, cursor.x, cursor.y,
                 0, hwnd, nullptr);
  PostMessageW(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

void FlutterWindow::InvokeDart(const std::string& method,
                               flutter::EncodableValue args) {
  if (!window_channel_) return;
  window_channel_->InvokeMethod(
      method,
      std::make_unique<flutter::EncodableValue>(std::move(args)));
}

void FlutterWindow::ShowMainWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  ShowWindow(hwnd, SW_SHOW);
  if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}
