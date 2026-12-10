#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <string>

#include "app_links/app_links_plugin_c_api.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

// Points mesic:// links at this executable for the current user (the zip has no installer).
// Rewritten on every launch, so a moved folder keeps working.
void RegisterUrlScheme() {
  wchar_t exe[MAX_PATH];
  DWORD len = ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return;
  }
  const std::wstring command = L"\"" + std::wstring(exe) + L"\" \"%1\"";
  const std::wstring description = L"URL:Mesic";

  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\Classes\\mesic", 0, nullptr, 0,
                        KEY_WRITE, nullptr, &key, nullptr) == ERROR_SUCCESS) {
    ::RegSetValueExW(key, nullptr, 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(description.c_str()),
                     static_cast<DWORD>((description.size() + 1) * sizeof(wchar_t)));
    const wchar_t empty[] = L"";
    ::RegSetValueExW(key, L"URL Protocol", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(empty), sizeof(empty));
    ::RegCloseKey(key);
  }
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\Classes\\mesic\\shell\\open\\command", 0,
                        nullptr, 0, KEY_WRITE, nullptr, &key, nullptr) == ERROR_SUCCESS) {
    ::RegSetValueExW(key, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(command.c_str()),
                     static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
    ::RegCloseKey(key);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Single instance: hand a mesic:// link (if any) to the running Mesic, bring it forward
  // and exit.
  if (SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }
  RegisterUrlScheme();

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

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // 1280x800 (logical), centred on the primary monitor's work area when it fits.
  Win32Window::Size size(1280, 800);
  Win32Window::Point origin(10, 10);
  RECT work;
  if (::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
    const UINT dpi = FlutterDesktopGetDpiForMonitor(
        ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY));
    const double scale = dpi / 96.0;
    const double w = (work.right - work.left) / scale;
    const double h = (work.bottom - work.top) / scale;
    const double sw = static_cast<double>(size.width);
    const double sh = static_cast<double>(size.height);
    if (w > sw && h > sh) {
      origin = Win32Window::Point(static_cast<unsigned int>(work.left / scale + (w - sw) / 2),
                                  static_cast<unsigned int>(work.top / scale + (h - sh) / 2));
    }
  }
  if (!window.Create(L"Mesic", origin, size)) {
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
