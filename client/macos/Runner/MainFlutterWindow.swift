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
    lyricsOverlay = LyricsOverlayHost(appMessenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  // "mesic/window" (lib/core/platform/window_mode.dart): full screen and keep-awake for the
  // full-screen player.
  private var windowChannel: FlutterMethodChannel?
  // Desktop lyrics (LyricsOverlayHost below): a second panel and engine, made on demand.
  private var lyricsOverlay: LyricsOverlayHost?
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

/// The desktop lyrics overlay (lib/core/platform/lyrics_overlay.dart): a borderless, clear,
/// floating panel on every Space running a second Flutter engine with `--lyrics-overlay`
/// (lib/features/lyrics_overlay/overlay_app.dart). The app's engine drives it over the
/// "mesic/lyrics_overlay" channel; messages between the two engines pass through here.
///
/// From the app: open {x, y, w, h, clickThrough}, close, setClickThrough(bool), setBounds,
/// getBounds, workArea, send(message) -> the overlay's "message". From the overlay: startDrag,
/// setSize {w, h}, getBounds, send(message) -> the app's "overlayMessage". Coordinates are
/// points from the top-left of the main screen (AppKit's are from the bottom-left).
final class LyricsOverlayHost {
  private let appChannel: FlutterMethodChannel
  private var overlayChannel: FlutterMethodChannel?
  private var panel: NSPanel?
  private var engine: FlutterEngine?
  private var clickThrough = false
  private var dragMonitor: Any?
  private var dragOrigin: NSPoint = .zero
  private var dragFrameOrigin: NSPoint = .zero
  private var dragDone: FlutterResult?

  init(appMessenger: FlutterBinaryMessenger) {
    appChannel = FlutterMethodChannel(name: "mesic/lyrics_overlay", binaryMessenger: appMessenger)
    appChannel.setMethodCallHandler { [weak self] call, result in
      self?.onAppCall(call, result) ?? result(nil)
    }
  }

  // MARK: Coordinates

  /// Height of the main screen: flips between AppKit's bottom-left origin and the top-left one.
  private var flipHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

  private func rect(_ args: Any?) -> NSRect? {
    guard let m = args as? [String: Any] else { return nil }
    func n(_ k: String, _ d: Double) -> CGFloat { CGFloat((m[k] as? NSNumber)?.doubleValue ?? d) }
    let w = n("w", 900), h = n("h", 124)
    return NSRect(x: n("x", 0), y: flipHeight - n("y", 0) - h, width: w, height: h)
  }

  private func value(_ r: NSRect) -> [String: Double] {
    ["x": Double(r.minX), "y": Double(flipHeight - r.maxY), "w": Double(r.width), "h": Double(r.height)]
  }

  // MARK: Channels

  private func onAppCall(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "open":
      clickThrough = (call.arguments as? [String: Any])?["clickThrough"] as? Bool ?? false
      open(rect(call.arguments) ?? NSRect(x: 200, y: 120, width: 900, height: 124))
      result(nil)
    case "close":
      close()
      result(nil)
    case "setClickThrough":
      clickThrough = call.arguments as? Bool ?? false
      panel?.ignoresMouseEvents = clickThrough
      result(nil)
    case "setBounds":
      if let r = rect(call.arguments) { panel?.setFrame(r, display: true) }
      result(nil)
    case "getBounds":
      result(panel.map { value($0.frame) })
    case "workArea":
      let screen = panel?.screen ?? NSScreen.main ?? NSScreen.screens.first
      result(screen.map { value($0.visibleFrame) })
    case "send":
      overlayChannel?.invokeMethod("message", arguments: call.arguments)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func onOverlayCall(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "send":
      appChannel.invokeMethod("overlayMessage", arguments: call.arguments)
      result(nil)
    case "startDrag":
      startDrag(result)
    case "setSize":
      if let panel = panel, let m = call.arguments as? [String: Any],
        let w = (m["w"] as? NSNumber)?.doubleValue, let h = (m["h"] as? NSNumber)?.doubleValue
      {
        // The top-left corner stays put.
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - h, width: w, height: h), display: true)
      }
      result(nil)
    case "getBounds":
      result(panel.map { value($0.frame) })
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: The panel

  private func open(_ frame: NSRect) {
    if let panel = panel {
      panel.setFrame(frame, display: true)
      panel.ignoresMouseEvents = clickThrough
      return
    }
    let project = FlutterDartProject()
    project.dartEntrypointArguments = ["--lyrics-overlay"]
    let engine = FlutterEngine(name: "lyrics_overlay", project: project)
    engine.run(withEntrypoint: nil)
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    controller.backgroundColor = .clear

    let panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.contentViewController = controller
    panel.setFrame(frame, display: false)
    panel.ignoresMouseEvents = clickThrough
    panel.orderFrontRegardless()

    let channel = FlutterMethodChannel(name: "mesic/lyrics_overlay", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.onOverlayCall(call, result) ?? result(nil)
    }
    self.engine = engine
    self.panel = panel
    overlayChannel = channel
  }

  private func close() {
    endDrag()
    overlayChannel?.setMethodCallHandler(nil)
    overlayChannel = nil
    panel?.orderOut(nil)
    panel?.contentViewController = nil
    panel = nil
    engine?.shutDownEngine()
    engine = nil
  }

  /// Moves the panel with the mouse until the button is let go (the Flutter view keeps the
  /// mouse-down, so AppKit's own window drag can't start from it).
  private func startDrag(_ result: @escaping FlutterResult) {
    guard let panel = panel else { return result(nil) }
    endDrag()
    dragOrigin = NSEvent.mouseLocation
    dragFrameOrigin = panel.frame.origin
    dragDone = result
    dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) {
      [weak self] event in
      guard let self = self, let panel = self.panel else { return event }
      let now = NSEvent.mouseLocation
      panel.setFrameOrigin(
        NSPoint(x: self.dragFrameOrigin.x + now.x - self.dragOrigin.x, y: self.dragFrameOrigin.y + now.y - self.dragOrigin.y))
      if event.type == .leftMouseUp { self.endDrag() }
      return event
    }
  }

  private func endDrag() {
    if let m = dragMonitor { NSEvent.removeMonitor(m) }
    dragMonitor = nil
    dragDone?(nil)
    dragDone = nil
  }
}
