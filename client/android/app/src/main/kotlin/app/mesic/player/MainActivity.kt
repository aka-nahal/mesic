package app.mesic.player

import com.ryanheise.audioservice.AudioServiceActivity

// Shares the FlutterEngine with the background audio service (media notification, lock screen).
class MainActivity : AudioServiceActivity()
