# Mesic privacy policy

Mesic is a music player for a music server that you (or someone you trust) run. This policy
covers the Mesic apps for Android (`com.lonedetective.mesic`), Linux, Windows and macOS.

## What the app collects

Nothing for us. The app has no analytics, no advertising and no crash reporting, and the
developers receive no data from it.

## Where your data goes

- **Your Mesic server.** When you sign in, the app sends your username and password to the
  server address you enter, and keeps the server's sign-in tokens on your device (Android
  Keystore-backed storage). Your library, playlists, likes, play history and settings that sync
  are stored on that server, under its owner's control.
- **Your device.** Downloaded songs, cached covers, the queue and app settings stay on the
  device. On Android, if you allow "music and audio" access, the app reads the music already on
  your phone to play it; that list stays on the device.
- **LRCLIB (lrclib.net).** For songs on your device only, when you open their lyrics, the app
  sends the song's title, artist, album and length to LRCLIB to look the lyrics up.
- **GitHub (desktop apps only).** The Linux, Windows and macOS apps ask GitHub for the latest
  release to offer updates. You can turn this off under Settings > About & updates.

Scrobbling to Last.fm or ListenBrainz, if you turn it on, is done by your server, not the app.

## Deleting your data

Sign out and uninstall the app to remove everything it stored on your device. Data on your
Mesic server is managed by that server's administrator; an admin can delete your account.

## Contact

Questions: open an issue at https://github.com/aka-nahal/mesic/issues.
