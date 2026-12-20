#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <shellapi.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  void SetHeadless(bool headless) { headless_ = headless; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void ToggleBorderlessFullscreen();
  void SetFullscreenHotkey(bool enabled);
  void SetupTrayIcon(const std::wstring& tooltip);
  void RemoveTrayIcon();
  bool EnsureTrayOwnership();
  void ReleaseTrayOwnership();
  bool AcquireRuntimeServiceOwnership();
  void ShowTrayMenu();
  void InvokeDart(const std::string& method, flutter::EncodableValue args);
  void ShowMainWindow();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  bool is_borderless_fullscreen_ = false;
  bool fullscreen_hotkey_registered_ = false;
  WINDOWPLACEMENT saved_window_placement_{};
  LONG_PTR saved_window_style_ = 0;
  LONG_PTR saved_window_ex_style_ = 0;

  bool headless_ = false;
  NOTIFYICONDATAW tray_data_{};
  HANDLE tray_mutex_ = nullptr;
  HANDLE runtime_service_mutex_ = nullptr;
  bool tray_created_ = false;
  bool close_to_tray_ = false;
  bool allow_close_ = false;
  std::vector<std::wstring> tray_labels_;
  std::vector<std::string> tray_ids_;
  std::vector<bool> tray_separators_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
