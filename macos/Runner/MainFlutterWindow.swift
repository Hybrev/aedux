import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  @IBOutlet private weak var showConnectionItem: NSMenuItem?
  @IBOutlet private weak var disconnectItem: NSMenuItem?
  private var sessionMenuChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    DisplayBridge.register(with: flutterViewController.engine.binaryMessenger)
    let channel = FlutterMethodChannel(
      name: "aedux/session_menu",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "update" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let state = call.arguments as? [String: Bool] else {
        result(FlutterError(code: "invalid_menu_state", message: nil, details: nil))
        return
      }
      self?.showConnectionItem?.isEnabled = state["canShowConnection"] == true
      self?.disconnectItem?.isEnabled = state["canDisconnect"] == true
      result(nil)
    }
    sessionMenuChannel = channel

    super.awakeFromNib()
  }

  @IBAction private func showConnection(_ sender: NSMenuItem) {
    makeKeyAndOrderFront(nil)
    sessionMenuChannel?.invokeMethod("showConnection", arguments: nil)
  }

  @IBAction private func disconnect(_ sender: NSMenuItem) {
    sessionMenuChannel?.invokeMethod("disconnect", arguments: nil)
  }
}
