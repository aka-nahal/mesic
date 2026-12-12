# Google Play store assets

- `screenshots/phone/`: 8 phone screenshots, 1080x1920
- `screenshots/tablet/`: 4 tablet screenshots, 1920x1200 (the wide layout)
- `feature_graphic.png`: 1024x500

All of them are opaque RGB PNGs (Play rejects alpha).

## Regenerate

From `client/`:

```sh
flutter test test_store/
```

The generator (`test_store/screenshots_test.dart`) renders the real `MesicApp` headless as Android,
against a fake server holding an invented library (`test_store/library.dart`: made-up artists,
albums, songs and lyrics) with cover art painted in code (`test_store/png.dart`). It loads the
Figtree, Roboto and Material Icons fonts so text renders properly. It lives outside `test/`, so a
plain `flutter test` skips it. Every run deletes `screenshots/` and writes it again.

The Home greeting and date come from the clock when you run it ("Good morning", "Good evening").
