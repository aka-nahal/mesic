import Cocoa
import FlutterMacOS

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

    super.awakeFromNib()
  }
}
