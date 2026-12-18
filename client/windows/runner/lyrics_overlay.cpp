#include "lyrics_overlay.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <optional>
#include <string>
#include <vector>

namespace {

constexpr wchar_t kWindowClass[] = L"MESIC_LYRICS_OVERLAY";

double Num(const flutter::EncodableValue* args, const char* key, double fallback) {
  const auto* map = args == nullptr ? nullptr : std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) return fallback;
  auto it = map->find(flutter::EncodableValue(std::string(key)));
  if (it == map->end()) return fallback;
  if (const auto* d = std::get_if<double>(&it->second)) return *d;
  if (const auto* i = std::get_if<int32_t>(&it->second)) return static_cast<double>(*i);
  if (const auto* l = std::get_if<int64_t>(&it->second)) return static_cast<double>(*l);
  return fallback;
}

bool Flag(const flutter::EncodableValue* args, const char* key) {
  const auto* map = args == nullptr ? nullptr : std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) return false;
  auto it = map->find(flutter::EncodableValue(std::string(key)));
  if (it == map->end()) return false;
  const auto* b = std::get_if<bool>(&it->second);
  return b != nullptr && *b;
}

double ScaleAt(POINT pt) {
  return FlutterDesktopGetDpiForMonitor(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST)) / 96.0;
}

double ScaleOf(HWND hwnd) {
  return FlutterDesktopGetDpiForMonitor(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)) / 96.0;
}

flutter::EncodableValue Rect(double x, double y, double w, double h) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("x"), flutter::EncodableValue(x)},
      {flutter::EncodableValue("y"), flutter::EncodableValue(y)},
      {flutter::EncodableValue("w"), flutter::EncodableValue(w)},
      {flutter::EncodableValue("h"), flutter::EncodableValue(h)},
  });
}

// Lets the window's transparent pixels show what is underneath: the DWM frame over the
// whole window, and a fully transparent accent (as the window_manager and flutter_acrylic
// plugins do for transparent Flutter windows).
void MakeTransparent(HWND hwnd) {
  MARGINS margins = {-1, -1, -1, -1};
  DwmExtendFrameIntoClientArea(hwnd, &margins);
  struct AccentPolicy {
    int state;
    int flags;
    int color;
    int animation;
  };
  struct CompositionData {
    int attribute;
    PVOID data;
    ULONG size;
  };
  using SetCompositionFn = BOOL(WINAPI*)(HWND, CompositionData*);
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32 == nullptr) return;
  auto set = reinterpret_cast<SetCompositionFn>(GetProcAddress(user32, "SetWindowCompositionAttribute"));
  if (set == nullptr) return;
  AccentPolicy accent = {2 /* ACCENT_ENABLE_TRANSPARENTGRADIENT */, 2, 0, 0};
  CompositionData data = {19 /* WCA_ACCENT_POLICY */, &accent, sizeof(accent)};
  set(hwnd, &data);
}

}  // namespace

LyricsOverlay::LyricsOverlay(flutter::BinaryMessenger* app_messenger) {
  app_channel_ = std::make_unique<Channel>(app_messenger, "mesic/lyrics_overlay",
                                           &flutter::StandardMethodCodec::GetInstance());
  app_channel_->SetMethodCallHandler(
      [this](const Call& call, Result result) { OnAppCall(call, std::move(result)); });
}

LyricsOverlay::~LyricsOverlay() {
  Close();
  app_channel_ = nullptr;
}

void LyricsOverlay::OnAppCall(const Call& call, Result result) {
  const auto& m = call.method_name();
  const auto* args = call.arguments();
  if (m == "open") {
    click_through_ = Flag(args, "clickThrough");
    Open(Num(args, "x", 0), Num(args, "y", 0), Num(args, "w", 900), Num(args, "h", 124));
    result->Success();
  } else if (m == "close") {
    Close();
    result->Success();
  } else if (m == "setClickThrough") {
    const auto* on = std::get_if<bool>(args);
    SetClickThrough(on != nullptr && *on);
    result->Success();
  } else if (m == "setBounds") {
    SetBounds(Num(args, "x", 0), Num(args, "y", 0), Num(args, "w", 900), Num(args, "h", 124));
    result->Success();
  } else if (m == "getBounds") {
    result->Success(Bounds());
  } else if (m == "workArea") {
    result->Success(WorkArea());
  } else if (m == "send") {
    if (overlay_channel_ && args != nullptr) {
      overlay_channel_->InvokeMethod("message", std::make_unique<flutter::EncodableValue>(*args));
    }
    result->Success();
  } else {
    result->NotImplemented();
  }
}

void LyricsOverlay::OnOverlayCall(const Call& call, Result result) {
  const auto& m = call.method_name();
  const auto* args = call.arguments();
  if (m == "send") {
    if (app_channel_ && args != nullptr) {
      app_channel_->InvokeMethod("overlayMessage",
                                 std::make_unique<flutter::EncodableValue>(*args));
    }
    result->Success();
  } else if (m == "startDrag") {
    if (hwnd_ != nullptr) {
      // The system's own move loop; it returns when the button is let go.
      ReleaseCapture();
      SendMessage(hwnd_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
      // The loop ate the button release: tell the view, or it thinks the button is still down.
      if (controller_ && controller_->view()) {
        HWND child = controller_->view()->GetNativeWindow();
        POINT pt;
        GetCursorPos(&pt);
        ScreenToClient(child, &pt);
        PostMessage(child, WM_LBUTTONUP, 0, MAKELPARAM(pt.x, pt.y));
      }
    }
    result->Success();
  } else if (m == "setSize") {
    if (hwnd_ != nullptr) {
      const double scale = ScaleOf(hwnd_);
      SetWindowPos(hwnd_, nullptr, 0, 0, static_cast<int>(Num(args, "w", 900) * scale),
                   static_cast<int>(Num(args, "h", 124) * scale),
                   SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    result->Success();
  } else if (m == "getBounds") {
    result->Success(Bounds());
  } else {
    result->NotImplemented();
  }
}

void LyricsOverlay::Open(double x, double y, double w, double h) {
  if (hwnd_ != nullptr) {
    SetBounds(x, y, w, h);
    SetClickThrough(click_through_);
    return;
  }
  HINSTANCE instance = GetModuleHandle(nullptr);
  static bool registered = false;
  if (!registered) {
    WNDCLASSEXW wc{sizeof(WNDCLASSEXW)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.lpszClassName = kWindowClass;
    registered = RegisterClassExW(&wc) != 0;
  }
  const double scale = ScaleAt(POINT{static_cast<LONG>(x), static_cast<LONG>(y)});
  const int pw = static_cast<int>(w * scale);
  const int ph = static_cast<int>(h * scale);
  hwnd_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE, kWindowClass,
                          L"Mesic lyrics", WS_POPUP, static_cast<int>(x * scale),
                          static_cast<int>(y * scale), pw, ph, nullptr, nullptr, instance, this);
  if (hwnd_ == nullptr) return;
  MakeTransparent(hwnd_);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::vector<std::string>{"--lyrics-overlay"});
  controller_ = std::make_unique<flutter::FlutterViewController>(pw, ph, project);
  if (!controller_->engine() || !controller_->view()) {
    controller_ = nullptr;
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
    return;
  }
  HWND child = controller_->view()->GetNativeWindow();
  SetParent(child, hwnd_);
  MoveWindow(child, 0, 0, pw, ph, TRUE);

  overlay_channel_ = std::make_unique<Channel>(controller_->engine()->messenger(),
                                               "mesic/lyrics_overlay",
                                               &flutter::StandardMethodCodec::GetInstance());
  overlay_channel_->SetMethodCallHandler(
      [this](const Call& call, Result result) { OnOverlayCall(call, std::move(result)); });

  SetClickThrough(click_through_);
  // Shown once the overlay has drawn: no empty frame first.
  HWND hwnd = hwnd_;
  controller_->engine()->SetNextFrameCallback([hwnd]() {
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  });
  controller_->ForceRedraw();
}

void LyricsOverlay::Close() {
  overlay_channel_ = nullptr;
  controller_ = nullptr;
  if (hwnd_ != nullptr) {
    HWND hwnd = hwnd_;
    hwnd_ = nullptr;
    DestroyWindow(hwnd);
  }
}

void LyricsOverlay::SetClickThrough(bool on) {
  click_through_ = on;
  if (hwnd_ == nullptr) return;
  // Layered + transparent: the whole window, Flutter view included, lets the mouse through.
  LONG ex = GetWindowLong(hwnd_, GWL_EXSTYLE);
  if (on) {
    ex |= WS_EX_TRANSPARENT | WS_EX_LAYERED;
  } else {
    ex &= ~(WS_EX_TRANSPARENT | WS_EX_LAYERED);
  }
  SetWindowLong(hwnd_, GWL_EXSTYLE, ex);
}

void LyricsOverlay::SetBounds(double x, double y, double w, double h) {
  if (hwnd_ == nullptr) return;
  const double scale = ScaleAt(POINT{static_cast<LONG>(x), static_cast<LONG>(y)});
  SetWindowPos(hwnd_, HWND_TOPMOST, static_cast<int>(x * scale), static_cast<int>(y * scale),
               static_cast<int>(w * scale), static_cast<int>(h * scale), SWP_NOACTIVATE);
}

flutter::EncodableValue LyricsOverlay::Bounds() const {
  if (hwnd_ == nullptr) return flutter::EncodableValue();
  RECT r;
  GetWindowRect(hwnd_, &r);
  const double scale = ScaleOf(hwnd_);
  return Rect(r.left / scale, r.top / scale, (r.right - r.left) / scale,
              (r.bottom - r.top) / scale);
}

flutter::EncodableValue LyricsOverlay::WorkArea() const {
  HMONITOR monitor = hwnd_ != nullptr ? MonitorFromWindow(hwnd_, MONITOR_DEFAULTTOPRIMARY)
                                      : MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO info{sizeof(MONITORINFO)};
  if (!GetMonitorInfo(monitor, &info)) return flutter::EncodableValue();
  const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  const RECT& r = info.rcWork;
  return Rect(r.left / scale, r.top / scale, (r.right - r.left) / scale,
              (r.bottom - r.top) / scale);
}

LRESULT CALLBACK LyricsOverlay::WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* self = reinterpret_cast<LyricsOverlay*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
  if (self != nullptr) return self->HandleMessage(hwnd, message, wparam, lparam);
  return DefWindowProc(hwnd, message, wparam, lparam);
}

LRESULT LyricsOverlay::HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (controller_) {
    std::optional<LRESULT> handled =
        controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
    if (handled) return *handled;
  }
  switch (message) {
    case WM_MOUSEACTIVATE:
      // Clicks never take focus from the app you are working in.
      return MA_NOACTIVATE;
    case WM_SIZE:
      if (controller_ && controller_->view()) {
        RECT rc;
        GetClientRect(hwnd, &rc);
        MoveWindow(controller_->view()->GetNativeWindow(), 0, 0, rc.right - rc.left,
                   rc.bottom - rc.top, TRUE);
      }
      return 0;
    case WM_DPICHANGED: {
      auto* r = reinterpret_cast<RECT*>(lparam);
      SetWindowPos(hwnd, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_CLOSE:
      // Closed from outside (Alt+F4 while placing it): that is turning it off.
      Close();
      if (app_channel_) app_channel_->InvokeMethod("overlayClosed", nullptr);
      return 0;
    case WM_ERASEBKGND:
      return 1;
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}
