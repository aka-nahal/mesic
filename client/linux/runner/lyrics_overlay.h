#ifndef RUNNER_LYRICS_OVERLAY_H_
#define RUNNER_LYRICS_OVERLAY_H_

#include <flutter_linux/flutter_linux.h>

// The desktop lyrics overlay (lib/core/platform/lyrics_overlay.dart): a borderless,
// transparent, always-on-top window running a second Flutter engine with `--lyrics-overlay`
// (lib/features/lyrics_overlay/overlay_app.dart). The app's engine drives it over the
// "mesic/lyrics_overlay" channel; messages between the two engines pass through here.
typedef struct _LyricsOverlay LyricsOverlay;

LyricsOverlay* lyrics_overlay_new(FlBinaryMessenger* app_messenger);
void lyrics_overlay_free(LyricsOverlay* self);

#endif  // RUNNER_LYRICS_OVERLAY_H_
