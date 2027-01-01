import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  // Home, export and the other phone screens get a phone-sized window; the editor a desk one.
  // Each shape keeps the size it was last left at.
  private var phoneSize = NSSize.zero
  private var deskSize = NSSize.zero
  private var phone = true
  // Counts the reshapes; `resizing` holds the one still moving the window.
  private var reshapes = 0
  private var resizing: Int?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let screen = self.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    // AbsentMotion's desk window: 90% of the screen.
    deskSize = NSSize(width: screen.width * 0.9, height: screen.height * 0.9)
    // A phone's shape, as tall as the desk window.
    phoneSize = NSSize(width: min(480, deskSize.height * 0.5), height: deskSize.height)
    let windowFrame = NSRect(
      x: screen.midX - phoneSize.width / 2, y: screen.midY - phoneSize.height / 2,
      width: phoneSize.width, height: phoneSize.height)
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 360, height: 560)

    RegisterGeneratedPlugins(registry: flutterViewController)

    FlutterMethodChannel(
      name: "motive/window", binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { [weak self] call, result in
      if call.method == "setPhone", let phone = call.arguments as? Bool {
        // Answers once the resize ends, so a screen can wait for its shape.
        if let self = self { self.setPhone(phone) { result(nil) } } else { result(nil) }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
    // The nib's 800x600 content size wins over a frame set while it loads.
    DispatchQueue.main.async {
      self.setFrame(windowFrame, display: true)
      self.center()
    }
  }

  private func setPhone(_ phone: Bool, done: @escaping () -> Void) {
    if phone == self.phone { return done() }
    self.phone = phone
    // The shape being left keeps its size, unless a resize to it was still running: that
    // half-way size would come back as the editor's window.
    if resizing == nil {
      if phone { deskSize = frame.size } else { phoneSize = frame.size }
    }
    reshapes += 1
    let reshape = reshapes
    resizing = reshape
    // The editor's desk layout starts at 900 dp wide.
    minSize = phone ? NSSize(width: 360, height: 560) : NSSize(width: 920, height: 560)
    let size = phone ? phoneSize : deskSize
    // Grow or shrink about the window's center, kept on its screen.
    let screen = self.screen?.visibleFrame ?? frame
    var next = NSRect(
      x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
      width: min(size.width, screen.width), height: min(size.height, screen.height))
    next.origin.x = max(screen.minX, min(next.origin.x, screen.maxX - next.width))
    next.origin.y = max(screen.minY, min(next.origin.y, screen.maxY - next.height))
    // One eased 0.35 s move instead of AppKit's default resize steps.
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.35
      context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      self.animator().setFrame(next, display: true)
    } completionHandler: {
      if self.resizing == reshape {
        self.resizing = nil
        // A resize it took over from may have left the window short of its size.
        if self.frame != next { self.setFrame(next, display: true) }
      }
      done()
    }
  }
}
