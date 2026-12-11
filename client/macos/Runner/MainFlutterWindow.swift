import Cocoa
import FlutterMacOS
import IOKit.pwr_mgt

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // 1280x800 by default, centred; macOS restores the user's size and position after that.
    self.setContentSize(NSSize(width: 1280, height: 800))
    self.center()
    self.setFrameAutosaveName("MesicMainWindow")
    // Narrow windows switch to the phone layout, so the minimum stays phone-sized.
    self.minSize = NSSize(width: 360, height: 560)
    self.title = "Mesic"
    self.backgroundColor = NSColor(red: 9 / 255, green: 9 / 255, blue: 11 / 255, alpha: 1)

    RegisterGeneratedPlugins(registry: flutterViewController)
    setUpWindowChannel(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  // "mesic/window" (lib/core/platform/window_mode.dart): full screen and keep-awake for the
  // full-screen player.
  private var windowChannel: FlutterMethodChannel?
  private var sleepAssertion: IOPMAssertionID = 0
  private var observers: [NSObjectProtocol] = []

  private var isFullScreen: Bool { styleMask.contains(.fullScreen) }

  // Desktop extras (lib/core/platform/desktop_window.dart): the mini player window, keep it
  // above other windows, and closing to the menu bar icon instead of quitting.
  private var mini = false
  private var beforeMini: NSRect?
  var closeToTray = false

  /// Mini player: a small window at the big one's top-left corner; leaving puts it back.
  private func setMiniMode(_ on: Bool) {
    if on == mini { return }
    mini = on
    if on {
      if isFullScreen { wantFullScreen = false; applyFullScreen() }
      beforeMini = frame
      // The mini size must never be what the next launch restores.
      setFrameAutosaveName("")
      minSize = NSSize(width: 280, height: 96)
      let top = frame.maxY
      setContentSize(NSSize(width: 380, height: 132))
      setFrameTopLeftPoint(NSPoint(x: frame.minX, y: top))
    } else {
      minSize = NSSize(width: 360, height: 560)
      if let r = beforeMini { setFrame(r, display: true, animate: false) }
      setFrameAutosaveName("MesicMainWindow")
    }
  }

  /// The close button and Cmd-W: hide to the menu bar icon when the app asked for it.
  override func performClose(_ sender: Any?) {
    if closeToTray {
      orderOut(nil)
      return
    }
    super.performClose(sender)
  }

  /// What Dart asked for last. During the ~0.5 s animation `isFullScreen` still shows the old
  /// state, so a request then is held and applied once the animation ends.
  private var wantFullScreen = false
  private var inTransition = false

  private func applyFullScreen() {
    if !inTransition && wantFullScreen != isFullScreen {
      inTransition = true
      toggleFullScreen(nil)
    }
  }

  private func setUpWindowChannel(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mesic/window", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      let on = call.arguments as? Bool ?? false
      switch call.method {
      case "setFullScreen":
        self.wantFullScreen = on
        self.applyFullScreen()
        result(nil)
      case "isFullScreen":
        result(self.isFullScreen)
      case "setKeepScreenOn":
        self.setKeepScreenOn(on)
        result(nil)
      case "isPowerSave":
        result(false)
      case "setMiniMode":
        self.setMiniMode(on)
        result(nil)
      case "setAlwaysOnTop":
        self.level = on ? .floating : .normal
        result(nil)
      case "setCloseToTray":
        self.closeToTray = on
        result(nil)
      case "showWindow":
        NSApp.activate(ignoringOtherApps: true)
        self.makeKeyAndOrderFront(nil)
        result(nil)
      case "hideWindow":
        self.orderOut(nil)
        result(nil)
      case "isWindowVisible":
        result(self.isVisible)
      case "quit":
        self.closeToTray = false
        NSApp.terminate(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    windowChannel = channel
    let center = NotificationCenter.default
    // A transition we didn't start (the green button, a gesture) sets what the window wants.
    observers.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: self, queue: .main) {
      [weak self] _ in
      guard let self = self else { return }
      if !self.inTransition { self.wantFullScreen = true }
      self.inTransition = true
    })
    observers.append(center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: self, queue: .main) {
      [weak self] _ in
      guard let self = self else { return }
      if !self.inTransition { self.wantFullScreen = false }
      self.inTransition = true
    })
    observers.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: self, queue: .main) {
      [weak self] _ in
      self?.inTransition = false
      self?.windowChannel?.invokeMethod("fullScreenChanged", arguments: true)
      self?.applyFullScreen()
    })
    observers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) {
      [weak self] _ in
      self?.inTransition = false
      self?.windowChannel?.invokeMethod("fullScreenChanged", arguments: false)
      self?.applyFullScreen()
    })
  }

  private func setKeepScreenOn(_ on: Bool) {
    if on && sleepAssertion == 0 {
      IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
        IOPMAssertionLevel(kIOPMAssertionLevelOn),
        "Playing in full screen" as CFString,
        &sleepAssertion)
    } else if !on && sleepAssertion != 0 {
      IOPMAssertionRelease(sleepAssertion)
      sleepAssertion = 0
    }
  }
}
