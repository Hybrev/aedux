import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var viewerLink: CADisplayLink?
  private var sampleStart: CFTimeInterval = 0
  private var intervals = 0
  private var measureCadence = false

  @objc private func viewerTick(_ link: CADisplayLink) {
    guard measureCadence else { return }
    if sampleStart == 0 { sampleStart = link.timestamp; return }
    intervals += 1
    let elapsed = link.timestamp - sampleStart
    if elapsed >= 2 {
      NSLog("Aedux viewer_vsync_hz=%.2f", Double(intervals) / elapsed)
      sampleStart = link.timestamp
      intervals = 0
    }
  }

  private func requestViewerRate(_ rate: Int, screen: UIScreen?, diagnostics: Bool) {
    viewerLink?.invalidate()
    viewerLink = nil
    guard rate > 0, let screen,
          let link = screen.displayLink(withTarget: self, selector: #selector(viewerTick(_:))) else { return }
    let target = Float(min(rate, screen.maximumFramesPerSecond))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, target),
      maximum: target, preferred: target)
    sampleStart = 0
    intervals = 0
    measureCadence = diagnostics
    link.add(to: .main, forMode: .common)
    viewerLink = link
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "aedux/client_display",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
      if call.method == "viewerRefreshRate" {
        let args = call.arguments as? [String: Any]
        self?.requestViewerRate(args?["rate"] as? Int ?? 0, screen: scene?.screen,
          diagnostics: args?["diagnostics"] as? Bool == true)
        result(nil)
        return
      }
      guard call.method == "physicalSize" else { result(FlutterMethodNotImplemented); return }
      guard let screen = scene?.screen else {
        result(nil)
        return
      }
      let size = screen.nativeBounds.size
      result(["width": Int(size.width), "height": Int(size.height),
              "refreshRates": [60, screen.maximumFramesPerSecond]])
    }
  }
}
