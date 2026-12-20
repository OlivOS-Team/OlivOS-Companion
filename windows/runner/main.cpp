#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

bool UsesChineseUi() {
  return PRIMARYLANGID(::GetUserDefaultUILanguage()) == LANG_CHINESE;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  const bool headless =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--local-runtime-service") != command_line_arguments.end();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  std::wstring window_title = UsesChineseUi() ? L"OlivOS \u6258\u76d8"
                                              : L"OlivOS Companion";
#ifdef FLUTTER_VERSION
  std::string version = FLUTTER_VERSION;
  const auto build_metadata = version.find('+');
  if (build_metadata != std::string::npos) {
    version.resize(build_metadata);
  }
  if (!version.empty()) {
    window_title += L" v" + std::wstring(version.begin(), version.end());
  }
#endif

  FlutterWindow window(project);
  window.SetHeadless(headless);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(window_title, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
