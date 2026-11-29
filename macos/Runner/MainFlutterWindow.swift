import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    windowFrame.size.width = max(windowFrame.size.width, 600)
    windowFrame.size.height = max(windowFrame.size.height, 800)
    self.contentViewController = flutterViewController
    self.minSize = NSSize(width: 600, height: 800)
    self.setFrame(windowFrame, display: true)
    self.backgroundColor = .windowBackgroundColor

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
