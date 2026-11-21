# Aedux

Use an Android phone as a display for a Windows or macOS computer over a local network. Mirror shares an existing display. Extend attaches a second display to the host desktop.

## Run locally

Install Go 1.23 or later when building either desktop host. The host build bundles the USB media relay.

- Android receiver: `flutter build apk --debug`.
- macOS host: `flutter build macos`. macOS 13 or later with Screen Recording permission is required for ScreenCaptureKit. Extend uses the private `CGVirtualDisplay` interface, so test each proposed macOS version and hardware configuration before listing it as supported.
- Windows host: `flutter build windows`. Mirror uses Windows Graphics Capture. Extend requires the Aedux IddCx driver on Windows 11. Build `windows/virtual_display_driver/IddSampleDriver.vcxproj` with the Windows Driver Kit using the matching architecture. For distribution, submit the driver package for Microsoft signing. Run `install_aedux_display.exe path\to\IddSampleDriver.inf` from an elevated prompt with the signed package, and restart if the installer returns exit code 3010. The host app runs as a normal user. Its driver handle owns the virtual monitor.
- Run `flutter analyze` and `flutter test`. The pairing and session tests use loopback networking.

Open the host and select **Show pairing code**. Use **Scan pairing code** or enter the address and full code on Android. Approve the phone on the host, then choose **Mirror** or **Extend** on Android. Discovery uses UDP 42618 and pairing/signaling uses HTTPS on TCP 42617. The Wi-Fi network also needs to allow peer-to-peer WebRTC traffic. If discovery fails, use the QR or manual connection. Extend uses a fixed 1920 × 1080 workspace throughout the session. The Mac virtual monitor uses a 2× HiDPI backing display and captures it at 1920 × 1080.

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

A production Windows driver signature and macOS Developer ID credentials are required to complete distribution. Publish the compatibility matrix after the native release checks pass. Dynamic resizing is a v1 stretch item after fixed-resolution Windows Extend is validated. Linux host support starts in v2.

## Stream resolution

Choose **Stream resolution** in Display settings or during an active session on the computer. The setting caps the video at 1080p, 720p, or 540p and is saved on the host. Try 720p if Mirror or Extend feels slow. Extend keeps the same desktop workspace.

For a live check, switch through all three presets and back to 1080p in both modes. Confirm the frame size changes on the receiver while the session stays connected. Compare 1080p and 720p with the same motion, receiver, and network using the release check above.

## Streaming diagnostics

Profile and debug builds log interval summaries. Read Android receiver logs via `adb logcat`, macOS logs in Console, and Windows native capture logs in a debugger. Compare host CPU, captured and delivered fps, skipped frames, readback wait, CPU scaling, I420 conversion, encode and decode times, packet loss, and jitter-buffer delay where reported. For a 30 fps comparison, rebuild the updated host with `--dart-define=AEDUX_CAPTURE_FPS=30`. Record the baseline capture rate separately.

### macOS Extend latency trial

Run the Mac host with `flutter run -d macos --profile` for the default 2× backing. For the 1× trial, run `flutter run -d macos --profile --dart-define=AEDUX_EXTEND_1X=true`. Start a new Extend session after changing the flag. Check the host log for `Extend 1x trial accepted` and confirm the reported workspace and backing are both 1920 × 1080. The default build should report a 1920 × 1080 workspace and 3840 × 2160 backing. If the trial reports a fallback, record it as unavailable and use the resulting session only for 2× measurements.

Use a physical Android receiver in profile mode. Compare Mirror, Extend at 2×, and Extend at 1× with a 1080p cap and a 60 fps target. Repeat both Extend runs at 720p60. Keep the Mac, phone, network, and motion sequence fixed. For Extend, put matching timing markers driven by the same Mac clock on the Mac’s physical screen and the virtual workspace. Film the physical screen and the phone for at least 30 transitions per run. Record median and p95 delay, host CPU, delivered fps, freezes, and text legibility. Also exercise live resolution changes and reconnect during the 1× trial.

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

Compile `test/windows_capture_pixels_benchmark.cpp` with `windows/runner/capture_pixels.cpp` using C++17 and release optimizations. Run with `--benchmark` to test byte equality and time three warmed runs per output preset. The candidate matched all 72 input, stride, and preset cases on Apple Silicon. Median 4K downscale and conversion improved by 25–32% on that machine. Windows uses the existing converter until the candidate matches byte-for-byte and gains at least 10% across three warmed runs on the target host.

Release checks still need these setups.

- **Windows 11 host with WDK, IddCx driver, and Android receiver.** Build the host and driver, then exercise GPU scaling, CPU fallback, readback saturation, resize, and repeated start/stop. The final frame must arrive after an idle period, stale frames must be discarded, and the virtual monitor must disappear after the lease ends.
- **Compatible macOS USB network adapter and physical Android receiver.** Run Mirror and Extend with Wi-Fi on and off. Verify relay-only traffic on the cable and recovery after unplug, reconnect, and a changed DHCP address. The workspace must survive recovery within 45 seconds and be removed after expiry.
- **Physical Android receiver and timing camera for both hosts.** Check the short screen timeout while connected and reconnecting, gesture reveal, rotation or fold, live presets, and window positions. Run matched 1080p60 Mirror and Extend and 720p60 Extend. Soak 1080p60 Extend for 60 minutes and film at least 30 transitions near each end. Record p50/p95 latency, FPS, freezes, CPU, memory, and stage timings. Check the under-80-ms target and investigate a repeatable p95 regression of at least 17 ms, lower delivered FPS, additional freezes, or sustained memory growth.

The Windows driver derives from Microsoft's MIT-licensed [Indirect Display sample](https://github.com/microsoft/Windows-driver-samples/tree/d5569c08aa2818c6240744bb47a00f67f20fdb54/video/IndirectDisplay). Its license is included with the driver source.
