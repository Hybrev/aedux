# Aedux developer guide

For installation requirements and everyday use, see the [user guide](../README.md). This guide covers source builds, diagnostics, and release verification.

Use an Android phone as an extended display for a Windows or macOS computer over Wi-Fi or USB tethering.

## Run locally

Install Go 1.23 or later when building either desktop host. The host build bundles the USB media relay.

- Android receiver: `flutter build apk --debug`.
- iOS receiver: `flutter build ios --no-codesign`. Use a signed build for device testing.
- macOS host: `flutter build macos`. macOS 13 or later with Screen Recording permission is required for ScreenCaptureKit. Extend uses the private `CGVirtualDisplay` interface, so test each proposed macOS version and hardware configuration before listing it as supported.
- Windows host: `flutter build windows`. The host can launch on Windows 11 before driver installation. Extend uses Windows Graphics Capture and the Aedux IddCx driver. The host runs as a normal user and owns the virtual monitor through a driver handle. For driver development, build `windows/virtual_display_driver/IddSampleDriver.vcxproj` with the Windows Driver Kit. A plain Flutter build can use an installed compatible driver. To install a signed package manually for development, run `install_aedux_display.exe path\to\IddSampleDriver.inf` from an elevated prompt. Restart Windows if the helper returns `3010`.
- Run `flutter analyze` and `flutter test`. The connection and session tests use loopback networking.

Open Aedux on both devices. To connect over Wi-Fi, tap the computer under **Nearby computers** on the phone. Choose **Generate QR** on the computer, then tap **Scan QR** on the phone. You can also select **Show connection QR** on the computer and **Scan connection QR** on the phone. After the scan, approve **Start Extend** on the computer. Each new session needs approval. Update both apps before connecting.

Discovery uses UDP 42618. Connection requests and signaling use HTTPS on TCP 42617. Wi-Fi also needs to allow peer-to-peer WebRTC traffic. If discovery is unavailable, scan the host QR. Extend retains the same virtual monitor while the session recovers within its lease.

## Choose a launcher icon at build time

Standard builds use the existing icon. Select `outlined` for the Cloud White outline on Charcoal or `transparent` for the same outline without a tile where the platform supports transparency.

- **Android.** Run `AEDUX_LAUNCHER_ICON=outlined flutter build apk` or set the variable to `transparent`. Adaptive launchers can provide their own backing.
- **Windows.** In PowerShell, set `$env:AEDUX_LAUNCHER_ICON = 'outlined'` or `'transparent'`, then run `flutter build windows` or the installer packaging script. The installer uses the corresponding icon and includes the variant in its filename. Clear the variable with `Remove-Item Env:AEDUX_LAUNCHER_ICON` to return to the standard icon.
- **macOS and iOS.** In the Runner target’s Xcode Build Settings, set **Primary App Icon Set Name** to `AppIconOutlined` or `AppIconTransparent`. Use `AppIcon` for the standard icon. For command-line builds, run `FLUTTER_XCODE_ASSETCATALOG_COMPILER_APPICON_NAME=AppIconOutlined flutter build macos` or use the same setting with `flutter build ios`. The iOS transparent set uses a transparent Dark appearance and an opaque Charcoal fallback for the standard appearance.
- **Web.** Run `AEDUX_LAUNCHER_ICON=outlined bash tool/build_web.sh` or set the variable to `transparent`. Pass Flutter web build flags to the script as usual. Maskable icons use Charcoal backing in either variant.

## Package the Windows release

Use an x64 Windows build machine with Flutter, Go, the Visual Studio C++ desktop workload, Windows SDK SignTool, and NSIS 3.11 or later. Build the x64 driver with the WDK and submit its package for [Microsoft signing](https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/driver-signing-offerings). Use the returned INF, catalog, and DLL for the driver version in the checkout.

From a Visual Studio Developer PowerShell, use a trusted code-signing certificate with an accessible private key in the current user's Personal store:

```powershell
.\windows\installer\package.ps1 `
  -SignedDriverDirectory C:\release\signed-driver `
  -SigningCertificateThumbprint <certificate-thumbprint> `
  -TimestampUrl <RFC-3161-timestamp-URL>
```

Pass `-SignToolPath` or `-MakeNsisPath` if the tools are installed outside the defaults. If the developer shell lacks `VCToolsRedistDir`, set `-RuntimeDirectory` to the C++ toolset's x64 `Microsoft.VC*.CRT` redistributable directory. Update the bundled redistributable when rebuilding against a serviced toolset.

The script verifies the catalog against the INF and DLL using Windows driver policy. It builds Flutter with the signed package embedded in the Extend helper, signs the executables, then builds and signs a single installer under `build\windows\installer`. The app checks the helper against the same signing certificate before requesting elevation. The main installer runs per user and installs the USB relay and runtime alongside the app. The signed helper runs when the user selects **Set up Extend**.

## USB tethering

Connect Android with a data cable and enable **USB tethering** in Android settings. Under **USB tethering** on the host, select **Refresh USB** and choose the phone’s adapter. Select **Show USB connection QR**, scan it from Aedux, then approve **Start Extend** on the host. A Mac can use this connection when macOS exposes the phone as an active USB network adapter. [Android tethering instructions](https://support.google.com/android/answer/9059108?hl=en)

USB signaling uses TCP 42619 and video uses UDP 42619 on the selected adapter. On Windows, allow the bundled relay through the firewall for the tether network if prompted. The viewer shows **USB** while streaming and retries the cable path while the session lease is open. If the address changes after reconnecting, use **Update USB address** on the phone and enter the address shown on the host.

For release verification, test Extend on a physical phone with Wi-Fi on and off. Verify relay candidates in the profile receiver log and check packet counters on the tether and Wi-Fi adapters. Unplug and reconnect during Extend, repeat with an address change, and verify that the workspace survives within the lease and is removed after expiry. Compare median and p95 latency with Wi-Fi at the same resolution and frame rate.

## Release checks

1. Build Windows and macOS releases and install them on clean test machines. On each host, start Extend from a nearby tap and from an already-open QR. Verify both host approvals, their decline and expiry states, cancellation from Android, and fresh approval for the next session.
2. In Extend, move a window onto the phone through the virtual monitor. Drop Wi-Fi briefly and verify that the same virtual monitor survives and video resumes. Test receiver disconnect, host disconnect, reconnect timeout, and host process exit. Confirm the virtual monitor is removed after each ended session.
3. On a physical foldable, fold and unfold with Extend active. Test tabletop, rotation, and split-screen. Verify window placement, complete video framing, and access to Disconnect with TalkBack and 200% text. Use macOS and Windows keyboard navigation for the host flow.
4. Record OS build, CPU architecture, Android hardware, negotiated resolution, and measured fps. Compare matched 1080p Extend runs using the same physical receiver, network, and motion sequence. Film the source and receiver together with a high-speed camera to measure p50 and p95 glass-to-glass latency. The targets are 1080p at 60 fps on capable devices and under 80 ms on the test network.
5. For macOS, archive in Xcode with a Developer ID team and hardened runtime. Export the signed host app for direct distribution. Verify signing, submit the archive with `xcrun notarytool submit <zip> --keychain-profile <profile> --wait`, and staple the app with `xcrun stapler staple <app>` before creating the download archive. Check the final archive on a clean Mac. The Mac App Store requires public APIs.

A production Windows driver signature, Windows publisher certificate, and macOS Developer ID credentials are required to complete distribution. Publish the compatibility matrix after the native release checks pass. Linux host support starts in v2.

### Windows installer and Extend

- Install the signed setup file from a standard account on a clean Windows 11 x64 test machine with no Aedux driver, developer tools, or separately installed Visual C++ runtime. Confirm setup and launch require no elevation. Check the Start menu shortcut and Installed apps entry.
- Select **Set up Extend**, cancel the first elevation prompt, and verify Aedux stays open and reports cancellation. Retry with administrator credentials and verify the driver appears in Device Manager. Exercise a rejected installation and a restart-required result. In the restart case, verify Aedux still asks for a restart after reopening, then confirm Extend readiness after reboot. Verify a compatible driver skips setup and an older driver can be updated.
- On the same PC and a physical Android phone, connect over Wi-Fi and USB after driver setup. Verify the appropriate Aedux firewall permissions where prompted. Open **Settings > System > Display**, move a window onto the additional display, and confirm it appears on the phone. Disconnect and confirm Windows removes the virtual display.
- Close Aedux and run a newer installer. Confirm the Start menu shortcut still works and application settings survive. Remove Aedux through **Installed apps** and verify its per-user files and shortcuts are removed.

## Display settings

Each new Extend session sizes its virtual monitor from the connecting phone's current viewer pane in physical pixels. On a device with a separating hinge, the viewer uses the largest pane. Sizes within 320–4096 pixels per edge and 8,847,360 total pixels apply as measured. Outside those limits, the host scales the size and uses the closest supported aspect ratio if needed. The host shows the applied **Virtual monitor** size and **Video target** separately. Odd video edges round down by one pixel, and WebRTC may lower the delivered resolution as conditions change. If the phone's pane changes during setup, try connecting again. After video starts, reconnects keep the same desktop. Use updated host and receiver builds. Windows requires the size-aware display driver.

On macOS, **Stream quality** defaults to **Smooth (1080p)**. Choose **Lower bandwidth (720p)** or **Native** during setup or while connected. The quality setting changes the capture size and keeps the monitor at its configured size. Compare Smooth and Native with the same motion, monitor size, phone, and transport. Record decoded dimensions, frame rate, drops, and motion latency.

For Extend release checks, use a regular phone, a foldable, then the regular phone again on the same running host over Wi-Fi and USB. Compare each receiver pane, OS display size, host video target, and decoded frame size. Repeat with the foldable open, closed, and rotated. Drop the connection briefly and confirm window placement and monitor size survive the same session. On Windows, check the driver-upgrade message with a legacy driver. Record delivered fps, bitrate, and dropped frames.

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
- **Compatible macOS USB network adapter and physical Android receiver.** Run Extend with Wi-Fi on and off. Verify relay-only traffic on the cable and recovery after unplug, reconnect, and a changed DHCP address. The workspace must survive recovery within 45 seconds and be removed after expiry.
- **Physical Android receiver and timing camera for both hosts.** Check the short screen timeout while connected and reconnecting, gesture reveal, rotation or fold, live macOS Extend quality changes, and window positions. Run matched 1080p60 and 720p60 Extend checks. Soak 1080p60 Extend for 60 minutes and film at least 30 transitions near each end. Record p50/p95 latency, FPS, freezes, CPU, memory, and stage timings. Check the under-80-ms target and investigate a repeatable p95 regression of at least 17 ms, lower delivered FPS, additional freezes, or sustained memory growth.

The Windows driver derives from Microsoft's MIT-licensed [Indirect Display sample](https://github.com/microsoft/Windows-driver-samples/tree/d5569c08aa2818c6240744bb47a00f67f20fdb54/video/IndirectDisplay). Its license is included with the driver source.
