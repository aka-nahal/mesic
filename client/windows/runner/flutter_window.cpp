#include "flutter_window.h"

#include <optional>

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include "flutter/generated_plugin_registrant.h"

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

  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "mesic/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const auto* flag = std::get_if<bool>(call.arguments());
        const bool on = flag != nullptr && *flag;
        if (call.method_name() == "setFullScreen") {
          SetFullScreen(on);
          result->Success();
        } else if (call.method_name() == "isFullScreen") {
          result->Success(flutter::EncodableValue(fullscreen_));
        } else if (call.method_name() == "setKeepScreenOn") {
          SetKeepScreenOn(on);
          result->Success();
        } else if (call.method_name() == "isPowerSave") {
          result->Success(flutter::EncodableValue(false));
        } else if (call.method_name() == "setMiniMode") {
          SetMiniMode(on);
          result->Success();
        } else if (call.method_name() == "setAlwaysOnTop") {
          SetWindowPos(GetHandle(), on ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
                       SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
          result->Success();
        } else if (call.method_name() == "setCloseToTray") {
          close_to_tray_ = on;
          result->Success();
        } else if (call.method_name() == "showWindow") {
          HWND hwnd = GetHandle();
          ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
          SetForegroundWindow(hwnd);
          result->Success();
        } else if (call.method_name() == "hideWindow") {
          ShowWindow(GetHandle(), SW_HIDE);
          result->Success();
        } else if (call.method_name() == "isWindowVisible") {
          result->Success(flutter::EncodableValue(IsWindowVisible(GetHandle()) != FALSE));
        } else if (call.method_name() == "quit") {
          close_to_tray_ = false;
          PostMessage(GetHandle(), WM_CLOSE, 0, 0);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  lyrics_overlay_ = std::make_unique<LyricsOverlay>(flutter_controller_->engine()->messenger());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetFullScreen(bool on) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || on == fullscreen_) return;
  if (on) {
    saved_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(hwnd, &saved_placement_);
    MONITORINFO monitor{sizeof(MONITORINFO)};
    if (!GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor)) return;
    SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& r = monitor.rcMonitor;
    SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  }
  fullscreen_ = on;
  if (window_channel_) {
    window_channel_->InvokeMethod("fullScreenChanged",
                                  std::make_unique<flutter::EncodableValue>(on));
  }
}

// Mini player: a small window where the big one was; leaving puts the big one back.
void FlutterWindow::SetMiniMode(bool on) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || on == mini_) return;
  if (on) {
    if (fullscreen_) SetFullScreen(false);
    if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    GetWindowRect(hwnd, &before_mini_);
    mini_ = true;
    double scale = FlutterDesktopGetDpiForMonitor(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)) / 96.0;
    SetWindowPos(hwnd, nullptr, 0, 0, static_cast<int>(380 * scale),
                 static_cast<int>(132 * scale), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
  } else {
    mini_ = false;
    const RECT& r = before_mini_;
    if (r.right > r.left) {
      SetWindowPos(hwnd, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
    }
  }
}

void FlutterWindow::SetKeepScreenOn(bool on) {
  SetThreadExecutionState(on ? (ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
                             : ES_CONTINUOUS);
}

void FlutterWindow::OnDestroy() {
  SetKeepScreenOn(false);
  lyrics_overlay_ = nullptr;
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
    case WM_CLOSE:
      // The title bar's close button: hide to the tray when the app asked for it.
      if (close_to_tray_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case WM_GETMINMAXINFO:
      if (mini_) {
        auto info = reinterpret_cast<MINMAXINFO*>(lparam);
        double scale = FlutterDesktopGetDpiForMonitor(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)) / 96.0;
        info->ptMinTrackSize.x = static_cast<LONG>(280 * scale);
        info->ptMinTrackSize.y = static_cast<LONG>(96 * scale);
        return 0;
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
