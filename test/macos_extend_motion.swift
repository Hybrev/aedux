// Build with swiftc and run while Extend is connected. Use the OS display ID
// argument when more than one Aedux virtual display is present.
import AppKit
import MetalKit

let shader = """
#include <metal_stdlib>
using namespace metal;
vertex float4 vertexMain(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return float4(p * 2 - 1, 0, 1);
}
fragment float4 fragmentMain(float4 p [[position]], constant uint &frame [[buffer(0)]]) {
    constexpr uint masks[] = {119,36,93,109,46,107,123,37,127,111};
    uint col = uint(p.x / 80), row = uint(p.y / 22);
    if (col < 4 && row < 7) {
        uint divisor = col == 0 ? 1000 : col == 1 ? 100 : col == 2 ? 10 : 1;
        uint segments = masks[(frame / divisor) % 10];
        uint x = uint(p.x) % 80;
        uint bit = row == 0 ? 0 : row == 3 ? 3 : row == 6 ? 6 :
                   row < 3 ? (x < 40 ? 1 : 2) : (x < 40 ? 4 : 5);
        bool on = (segments & (1u << bit)) && x < 70 &&
                  (row % 3 == 0 || x < 12 || x >= 58);
        return on ? float4(1) : float4(0,0,0,1);
    }
    float shade = ((uint(p.x + p.y * 0.25) + frame * 7) / 48) % 2 ? 0.65 : 0.2;
    return float4(shade, shade, shade, 1);
}
"""

final class Motion: NSObject, MTKViewDelegate {
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    var sequence = 0
    var start: Double?
    var submissions: [(Int, Double)] = []
    var presentations: [(Int, Double)] = []
    let seconds: Double

    init(device: MTLDevice, seconds: Double) throws {
        self.seconds = seconds
        queue = device.makeCommandQueue()!
        let library = try device.makeLibrary(source: shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
        descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let measurementStart = start ?? (now + 2)
        start = measurementStart
        if now >= measurementStart + seconds {
            report("Source submissions", submissions)
            report("Metal presentations", presentations)
            exit(0)
        }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let id = sequence
        if now >= measurementStart { submissions.append((id, now)) }
        sequence += 1
        var number = UInt32(id)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&number, length: MemoryLayout<UInt32>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        drawable.addPresentedHandler { shown in
            let time = shown.presentedTime
            DispatchQueue.main.async {
                if let start = self.start, time >= start && time < start + self.seconds {
                    self.presentations.append((id, time))
                }
            }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    func report(_ label: String, _ observations: [(Int, Double)]) {
        guard let start, observations.count >= 2 else {
            print("\(label) timestamps unavailable")
            return
        }
        let samples = observations.sorted { $0.1 < $1.1 }
        let gaps = zip(samples, samples.dropFirst()).map { ($1.1 - $0.1) * 1000 }.sorted()
        var buckets = Array(repeating: 0, count: Int(seconds))
        for sample in samples { buckets[Int(sample.1 - start)] += 1 }
        print(String(format: "%@ %.2f fps, minimum %d frames/s, p99 %.2f ms, first ID %d, last ID %d",
                     label, Double(samples.count) / seconds, buckets.min()!, gaps[Int(ceil(Double(gaps.count) * 0.99)) - 1],
                     samples.first!.0, samples.last!.0))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let targets = NSScreen.screens.filter { screen in
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
    return CGDisplayVendorNumber(id) == 0x4145 &&
        (CommandLine.arguments.count == 1 || UInt32(CommandLine.arguments[1]) == id)
}
guard targets.count == 1, let screen = targets.first, let device = MTLCreateSystemDefaultDevice() else {
    fputs("Connect an Extend display or pass its numeric display ID.\n", stderr)
    exit(1)
}
let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.setFrame(screen.frame, display: false)
window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
window.level = .floating
NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                       object: window, queue: .main) { _ in
    print("Test window visible=\(window.occlusionState.contains(.visible)) at \(Date())")
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                  object: nil, queue: .main) { _ in
    print("Active Space changed at \(Date())")
}
let view = MTKView(frame: .zero, device: device)
let duration = ProcessInfo.processInfo.environment["AEDUX_MOTION_SECONDS"] ?? "60"
guard let seconds = Int(duration), (1...3600).contains(seconds) else {
    fputs("AEDUX_MOTION_SECONDS must be between 1 and 3600.\n", stderr)
    exit(1)
}
let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
let mode = CGDisplayCopyDisplayMode(displayID)
var modeRate = mode?.refreshRate ?? 0
if modeRate == 0 {
    var link: CVDisplayLink?
    if CVDisplayLinkCreateWithCGDisplay(displayID, &link) == kCVReturnSuccess, let link {
        let period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link)
        if period.timeValue > 0 && period.timeScale > 0 && period.flags == 0 {
            modeRate = Double(period.timeScale) / Double(period.timeValue)
        }
    }
}
let override = ProcessInfo.processInfo.environment["AEDUX_MOTION_FPS"]
let target = override.flatMap(Int.init) ?? (modeRate > 0 ? Int(modeRate.rounded()) : 60)
guard target > 0, override == nil || Int(override!) != nil else {
    fputs("AEDUX_MOTION_FPS must be a positive integer.\n", stderr)
    exit(1)
}
let motion = try Motion(device: device, seconds: Double(seconds))
view.preferredFramesPerSecond = target
view.delegate = motion
window.contentView = view
window.orderFrontRegardless()
// MTKView and AppKit display links can follow the main screen's 60 Hz cadence.
view.isPaused = true
let displayTicks = DispatchSource.makeUserDataAddSource(queue: .main)
let nominal = modeRate > 0 ? Int(modeRate.rounded()) : target
guard target <= nominal else {
    fputs("Requested motion rate exceeds the selected display mode.\n", stderr)
    exit(1)
}
var phase = 0
displayTicks.setEventHandler {
    phase += Int(displayTicks.data) * target
    if phase >= nominal {
        phase %= nominal
        view.draw()
    }
}
displayTicks.activate()
var selectedLink: CVDisplayLink?
guard CVDisplayLinkCreateWithCGDisplay(displayID, &selectedLink) == kCVReturnSuccess,
      let motionLink = selectedLink,
      CVDisplayLinkSetOutputHandler(motionLink, { _, _, _, _, _ in
          displayTicks.add(data: 1)
          return kCVReturnSuccess
      }) == kCVReturnSuccess, CVDisplayLinkStart(motionLink) == kCVReturnSuccess else {
    fputs("Could not start the virtual display clock.\n", stderr)
    exit(1)
}
print("Display \(displayID), GPU \(device.name), mode \(modeRate) Hz, requested \(target) fps, drawable \(view.drawableSize)")
DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds + 15)) {
    fputs("Timed out waiting for source frames.\n", stderr)
    exit(2)
}
app.run()
