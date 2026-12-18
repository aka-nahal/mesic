#ifndef RUNNER_LYRICS_OVERLAY_H_
#define RUNNER_LYRICS_OVERLAY_H_

#include <flutter/binary_messenger.h>
#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// The desktop lyrics overlay (lib/core/platform/lyrics_overlay.dart): a borderless,
// transparent, always-on-top tool window running a second Flutter engine with
// `--lyrics-overlay` (lib/features/lyrics_overlay/overlay_app.dart). The app's engine drives
// it over the "mesic/lyrics_overlay" channel; messages between the two engines pass through
// here.
//
// From the app: open {x, y, w, h, clickThrough}, close, setClickThrough(bool), setBounds,
// getBounds, workArea, send(message) -> the overlay's "message". From the overlay: startDrag,
// setSize {w, h}, getBounds, send(message) -> the app's "overlayMessage". Coordinates are
// logical pixels from the top-left of the virtual screen.
class LyricsOverlay {
 public:
  explicit LyricsOverlay(flutter::BinaryMessenger* app_messenger);
  ~LyricsOverlay();

  LyricsOverlay(const LyricsOverlay&) = delete;
  LyricsOverlay& operator=(const LyricsOverlay&) = delete;

 private:
  using Channel = flutter::MethodChannel<flutter::EncodableValue>;
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  void OnAppCall(const Call& call, Result result);
  void OnOverlayCall(const Call& call, Result result);

  void Open(double x, double y, double w, double h);
  void Close();
  void SetClickThrough(bool on);
  void SetBounds(double x, double y, double w, double h);
  flutter::EncodableValue Bounds() const;
  flutter::EncodableValue WorkArea() const;

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);
  LRESULT HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);

  std::unique_ptr<Channel> app_channel_;
  std::unique_ptr<Channel> overlay_channel_;
  std::unique_ptr<flutter::FlutterViewController> controller_;
  HWND hwnd_ = nullptr;
  bool click_through_ = false;
};

#endif  // RUNNER_LYRICS_OVERLAY_H_
