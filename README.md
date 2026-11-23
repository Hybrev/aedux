# Aedux

Use an Android phone as a display for a Windows or macOS computer over a local network. Mirror shares an existing display. Extend attaches a second display to the host desktop.

## Run locally

Install Go 1.23 or later when building either desktop host. The host build bundles the USB media relay.

- Android receiver: `flutter build apk --debug`.
- iOS receiver: `flutter build ios --no-codesign`. Use a signed build for device testing.
- macOS host: `flutter build macos`. macOS 13 or later with Screen Recording permission is required for ScreenCaptureKit. Extend uses the private `CGVirtualDisplay` interface, so test each proposed macOS version and hardware configuration before listing it as supported.
- Windows host: `flutter build windows`. Mirror uses Windows Graphics Capture. Extend requires the Aedux IddCx driver on Windows 11. Build `windows/virtual_display_driver/IddSampleDriver.vcxproj` with the Windows Driver Kit using the matching architecture. For distribution, submit the driver package for Microsoft signing. Set `AEVRO_SIGNED_DRIVER_DIR` to the signed, architecture-matched package before configuring a clean Windows release build. The build includes the package in `driver/` alongside the installer. Run `install_aedux_display.exe path\to\IddSampleDriver.inf` from an elevated prompt with the signed package, and restart if the installer returns exit code 3010. The host app runs as a normal user. Its driver handle owns the virtual monitor.
- Run `flutter analyze` and `flutter test`. The pairing and session tests use loopback networking.

Open the host and select **Show pairing code**. Use **Scan pairing code** or enter the address and full code on Android. Approve the phone on the host, then choose **Mirror** or **Extend** on Android. Discovery uses UDP 42618 and pairing/signaling uses HTTPS on TCP 42617. The Wi-Fi network also needs to allow peer-to-peer WebRTC traffic. If discovery fails, use the QR or manual connection. Extend keeps the same virtual monitor throughout the session, including reconnects.

## USB tethering

Connect Android with a data cable and enable **USB tethering** in Android settings. On the host, open **Display settings**, select **Refresh USB**, and choose the phone’s adapter. Select **Pair over USB** and scan the code. For manual entry, also select **Use USB tethering** on the phone. A Mac can use this connection when macOS exposes the phone as an active USB network adapter. [Android tethering instructions](https://support.google.com/android/answer/9059108?hl=en)

USB pairing uses TCP 42619 and video uses UDP 42619 on the selected adapter. On Windows, allow the bundled relay through the firewall for the tether network if prompted. The viewer shows **USB** while streaming and retries the cable path while the session lease is open. If the address changes after reconnecting, use **Update USB address** on the phone and enter the address shown on the host.

For release verification, test Mirror and Extend on a physical phone with Wi-Fi on and off. Verify relay candidates in the profile receiver log and check packet counters on the tether and Wi-Fi adapters. Unplug and reconnect during Extend, repeat with an address change, and verify that the workspace survives within the lease and is removed after expiry. Compare median and p95 latency with Wi-Fi at the same resolution and frame rate.

## Release checks

1. Build Windows and macOS releases and install them on clean test machines. On each host, pair the same Android receiver with both pairing methods. Exercise decline, expiry, and revocation. Verify that Mirror captures the selected display.
2. In Extend, move a window onto the phone through the virtual monitor. Drop Wi-Fi briefly and verify that the same virtual monitor survives and video resumes. Test receiver disconnect, host disconnect, reconnect timeout, and host process exit. Confirm the virtual monitor is removed after each ended session.
3. On a physical foldable, fold and unfold with Mirror and Extend active. Test tabletop, rotation, and split-screen. Verify window placement, complete video framing, and access to Disconnect with TalkBack and 200% text. Use macOS and Windows keyboard navigation for the host flow.
4. Record OS build, CPU architecture, Android hardware, negotiated resolution, and measured fps. Compare 4K Mirror and 1080p Extend against baseline `4638bce` using the same physical receiver, network, and motion sequence. Film the source and receiver together with a high-speed camera to measure p50 and p95 glass-to-glass latency. The targets are 1080p at 60 fps on capable devices and under 80 ms on the test network.
5. For macOS, archive in Xcode with a Developer ID team and hardened runtime. Export the signed host app for direct distribution. Verify signing, submit the archive with `xcrun notarytool submit <zip> --keychain-profile <profile> --wait`, and staple the app with `xcrun stapler staple <app>` before creating the download archive. Check the final archive on a clean Mac. The Mac App Store requires public APIs.

A production Windows driver signature and macOS Developer ID credentials are required to complete distribution. Publish the compatibility matrix after the native release checks pass. Linux host support starts in v2.

## Display settings

**Extend monitor size** defaults to **Match client display**. The host uses the receiver viewer pane’s pixel dimensions and orientation, scaling proportionally if needed to fit the supported monitor size limits. On a device with a separating hinge, the viewer uses the largest pane. **Custom size** uses the saved width and height. The choice applies when a new Extend session starts. The host shows the virtual monitor size, the video target, and any fallback to 1920 × 1080. Odd video edges round down by one pixel. WebRTC may lower the delivered resolution as conditions change. On Windows, update to the size-aware driver to use client-matched or custom dimensions.

On macOS, **Extend video quality** defaults to **Smooth (1080p)**. Choose **Lower bandwidth (720p)** or **Native** while connected. The quality setting changes the capture size and keeps the monitor at its configured size. Compare Smooth and Native with the same motion, monitor size, phone, and transport. Record decoded dimensions, frame rate, drops, and motion latency.

**Mirror stream resolution** caps Mirror at 1080p, 720p, or 540p. Switch presets during a Mirror session to verify that the frame size changes while the session stays connected.

For an Extend release check, use Android and iOS phones with different display sizes on each host, including a panel above 1080p and one with an odd edge. Compare OS display dimensions, the host’s video target, and decoded frame dimensions in receiver diagnostics. Repeat with a custom portrait size, then rotate and reconnect. Confirm that window placement and monitor size survive. Test fallback with an older client and, on Windows, the legacy driver before and after upgrading it. Run the same motion sequence at native size and custom 1920 × 1080 over Wi-Fi and USB. Record delivered fps, bitrate, and dropped frames.

## Streaming diagnostics

Profile and debug builds log interval summaries. Read Android receiver logs via `adb logcat`, macOS logs in Console, and Windows native capture logs in a debugger. Compare host CPU, captured and delivered fps, skipped frames, readback wait, CPU scaling, I420 conversion, encode and decode times, packet loss, and jitter-buffer delay where reported. For a 30 fps comparison, rebuild the updated host with `--dart-define=AEDUX_CAPTURE_FPS=30`. Record the baseline capture rate separately.

For active-window drops, compare three one-minute runs per preset and transport with the same monitor size and phone. Use the same scrolling, window dragging, and video sequence for each run. Exclude idle and setup intervals. Compare the host callback and handoff rates, pool stalls, replaced frames, and sender and receiver frame-count deltas. Record decoded size, freezes, and p95 motion latency. Test Smooth and Native on Wi-Fi and USB separately. The Smooth target is at least 55 decoded fps on a capable 60 Hz receiver during continuous motion.

Both desktop hosts repeat the last valid frame when fresh capture is late. Capture logs report fresh and repeated handoffs separately. During continuous motion, verify that the numbered frames advance on the phone and record unique visible fps. During static content, compare total handoff and decoded fps, bitrate, and host CPU use.

### High-refresh macOS Extend trial

Build the host with `flutter build macos --profile --dart-define=AEDUX_HIGH_REFRESH=true` and use an updated mobile receiver. The host tries the highest supported tier at the selected dimensions (120, 90, then 60 Hz). The default host uses 60 Hz. For a matched Wi-Fi controller baseline, add `--dart-define=AEDUX_LOW_LATENCY_WIFI=false` to the high-refresh build. The 30 fps diagnostic override still takes precedence.

The motion fixture follows the virtual display rate. Use `AEDUX_MOTION_FPS` to override its target. Record monitor, capture and decoded dimensions alongside nominal Hz, source presentations, sender ceiling readback, copy p95, callback-to-WebRTC p95, rendered FPS and receiver vsync cadence. Count unique phone-visible frames and measure glass-to-glass delay with a high-speed camera. Use three one-minute Wi-Fi trials per tier plus a 15-minute soak at the best sustainable tier. Record resize recovery separately and regression-check USB at 60 Hz. High-refresh release criteria are mean visible FPS within 1 of target, p99 gap at most 1.25 frame intervals, zero freezes, and p95 latency below 80 ms without a repeatable regression against baseline.

### Native 60 fps on macOS

Select **Native** and run `swiftc test/macos_extend_motion.swift -o /tmp/aedux-motion && /tmp/aedux-motion` while Extend is connected. The tool shows a numbered moving pattern only on the Aedux virtual display. It warms up for two seconds, then measures source submissions for one minute. It also reports Metal presentation timestamps when macOS supplies them. Pass the numeric display ID if there are multiple Aedux displays.

For the cursor-dependent stall, run `AEDUX_MOTION_POINTER_PROBE=1 /tmp/aedux-motion`. Keep the animated window focused and hold the pointer still on each display for at least ten seconds. Compare the fixture's pointer phases with capture logs and phone-visible frame IDs. Repeat with Spotify showing a moving animation. Debug/profile builds accept `--dart-define=AEDUX_CAPTURE_CURSOR=false` to exclude the cursor and `--dart-define=AEDUX_EXPLICIT_CAPTURE_INTERVAL=true` to test an explicit capture interval on the same virtual display.

For each run, compare the source with the host’s raw ScreenCaptureKit callbacks, accepted images, WebRTC handoffs, and encoded dimensions and frame counts. Compare those with the receiver’s decoded dimensions, decoded fps, dropped frames, and freezes. Idle callbacks contain no new desktop frame. The host logs p99 handoff gaps and the lowest one-second handoff count in each two-second interval. Use a high-speed recording of the phone’s numbered frames to measure unique visible frames and presentation gaps.

For the native 60 fps check, use three one-minute runs per transport at the same resolution. Require 59.5–60.5 unique visible fps on average, at least 59 in each one-second bin, p99 presentation gaps of at most 20 ms, and zero freezes. Record the host and phone results separately.

For a 15-minute Wi-Fi run, set `AEDUX_MOTION_SECONDS=900` when launching the motion tool. Use a profile host and save its stdout and macOS capture logs with timestamps. Compare minutes 1, 5, and 15 at the same video dimensions. Sender summaries include encoder time, send queue delay, bitrate, and the selected ICE pair’s RTT and available outgoing bitrate when provided. During congestion, the Wi-Fi sender favors the selected resolution and reduces its bitrate ceiling after two active samples above 50 ms. Recovery raises the ceiling by 20% after ten active seconds below 20 ms.

To exercise ten capture/peer allocation cycles with a local decoding peer, build a separate Mac profile test app using `flutter build macos --profile -t test/macos_wifi_lifecycle.dart`. Launch its executable with `MallocStackLogging=1`. Compare `heap`, `leaks`, and `vmmap -summary` at startup and after cycles 1 and 10. Rebuild the normal host with the default entry point after profiling.

### macOS Extend latency trial

The fixed-size fallback uses the existing macOS 2× backing at a 1920 × 1080 video target. To compare against the 1× fallback, run `flutter run -d macos --profile --dart-define=AEDUX_EXTEND_1X=true` and connect from an older client that omits display dimensions. Check for `Extend size accepted` and confirm the reported backing and workspace are both 1920 × 1080. Record whether the fallback used 1× or 2× before comparing measurements.

The Mac reports p50 and p95 for WindowServer display time to capture callback and capture callback to WebRTC handoff. Check sender queue delay, encoder and decoder names, Android jitter-buffer target and minimum, and freezes where WebRTC exposes them. Keep the under-80-ms target. Consider a future 1× option if the trial saves at least 17 ms at p95 without reducing delivered fps or adding freezes.

Run the shared native sizing cases with `cc -std=c11 test/stream_size_test.c -o /tmp/aedux-stream-size-test && /tmp/aedux-stream-size-test`.

## Refactor verification

Use commit `6be3f3c` for matched before-and-after runs. Local verification covers Flutter and HTTPS loopback tests, macOS native buffer and delivery tests, macOS and Android profile builds, and Go relay race tests. The native delivery test exercises a saturated pool, the last frame after capture goes idle, reconfiguration, and shutdown with a retry pending.

After building the macOS profile app, run the capture delivery test from the repo root.

```sh
frameworks="$PWD/build/macos/Build/Products/Profile"
test_dir=$(mktemp -d)
clang -fobjc-arc -F "$frameworks" -Wl,-rpath,"$frameworks" \
  test/macos_capture_delivery_test.m macos/Runner/CaptureDelivery.m \
  macos/Runner/CaptureTimings.m -framework WebRTC -framework ScreenCaptureKit \
  -framework CoreMedia -framework CoreVideo -framework Foundation \
  -o "$test_dir/capture-delivery"
"$test_dir/capture-delivery"
```

Run the Windows repeat deadline tests with `c++ -std=c++17 test/windows_frame_repeat_cadence_test.cpp -o /tmp/aedux-repeat-cadence && /tmp/aedux-repeat-cadence`.

Compile `test/windows_capture_pixels_benchmark.cpp` with `windows/runner/capture_pixels.cpp` using C++17 and release optimizations. Run with `--benchmark` to test byte equality and time three warmed runs per output preset. The candidate matched all 72 input, stride, and preset cases on Apple Silicon. Median 4K downscale and conversion improved by 25–32% on that machine. Windows uses the existing converter until the candidate matches byte-for-byte and gains at least 10% across three warmed runs on the target host.

Release checks still need these setups.

- **Windows 11 host with WDK, IddCx driver, and Android receiver.** Build the host and driver, then exercise GPU scaling, CPU fallback, readback saturation, resize, and repeated start/stop. The final frame must arrive after an idle period, stale frames must be discarded, and the virtual monitor must disappear after the lease ends.
- **Compatible macOS USB network adapter and physical Android receiver.** Run Mirror and Extend with Wi-Fi on and off. Verify relay-only traffic on the cable and recovery after unplug, reconnect, and a changed DHCP address. The workspace must survive recovery within 45 seconds and be removed after expiry.
- **Physical Android receiver and timing camera for both hosts.** Check the short screen timeout while connected and reconnecting, gesture reveal, rotation or fold, live Mirror presets, and window positions. Run matched 1080p60 Mirror and Extend and 720p60 Extend. Soak 1080p60 Extend for 60 minutes and film at least 30 transitions near each end. Record p50/p95 latency, FPS, freezes, CPU, memory, and stage timings. Check the under-80-ms target and investigate a repeatable p95 regression of at least 17 ms, lower delivered FPS, additional freezes, or sustained memory growth.

The Windows driver derives from Microsoft's MIT-licensed [Indirect Display sample](https://github.com/microsoft/Windows-driver-samples/tree/d5569c08aa2818c6240744bb47a00f67f20fdb54/video/IndirectDisplay). Its license is included with the driver source.
