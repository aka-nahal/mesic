#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "lyrics_overlay.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "mesic/window" (lib/core/platform/window_mode.dart): full screen and keep-awake for the
  // full-screen player.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;
  bool fullscreen_ = false;
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
  LONG_PTR saved_style_ = 0;

  void SetFullScreen(bool on);
  void SetKeepScreenOn(bool on);

  // Desktop extras (lib/core/platform/desktop_window.dart): the mini player window, keep it
  // above other windows, and closing to the tray icon instead of quitting.
  bool mini_ = false;
  RECT before_mini_{};
  bool close_to_tray_ = false;
  void SetMiniMode(bool on);

  // Desktop lyrics (lyrics_overlay.cpp): a second window and engine, made on demand.
  std::unique_ptr<LyricsOverlay> lyrics_overlay_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
