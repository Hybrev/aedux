# Aedux

Use an Android phone as a display for a Windows or macOS computer over local Wi-Fi. Mirror shares an existing display. Extend attaches a second display to the host desktop.

## Run locally

- Android receiver: `flutter build apk --debug`.
- macOS host: `flutter build macos`. macOS 13 or later with Screen Recording permission is required for ScreenCaptureKit. Extend uses the private `CGVirtualDisplay` interface, so test each proposed macOS version and hardware configuration before listing it as supported.
- Windows host: `flutter build windows`. Mirror uses Windows Graphics Capture. Extend requires the Aedux IddCx driver on Windows 11. Build `windows/virtual_display_driver/IddSampleDriver.vcxproj` with the Windows Driver Kit using the matching architecture. For distribution, submit the driver package for Microsoft signing. Run `install_aedux_display.exe path\to\IddSampleDriver.inf` from an elevated prompt with the signed package, and restart if the installer returns exit code 3010. The host app runs as a normal user. Its driver handle owns the virtual monitor.
- Run `flutter analyze` and `flutter test`. The pairing and session tests use loopback networking.

Open the host and select **Show pairing code**. Use **Scan pairing code** or enter the address and full code on Android. Approve the phone on the host, then choose **Mirror** or **Extend** on Android. Discovery uses UDP 42618 and pairing/signaling uses HTTPS on TCP 42617. The Wi-Fi network also needs to allow peer-to-peer WebRTC traffic. If discovery fails, use the QR or manual connection. Extend uses a fixed 1920 × 1080 workspace throughout the session. The Mac virtual monitor uses a 2× HiDPI backing display and captures it at 1920 × 1080.

## Release checks

1. Build Windows and macOS releases and install them on clean test machines. On each host, pair the same Android receiver with both pairing methods. Exercise decline, expiry, and revocation. Verify that Mirror captures the selected display.
2. In Extend, move a window onto the phone through the virtual monitor. Drop Wi-Fi briefly and verify that the same virtual monitor survives and video resumes. Test receiver disconnect, host disconnect, reconnect timeout, and host process exit. Confirm the virtual monitor is removed after each ended session.
3. On a physical foldable, fold and unfold with Mirror and Extend active. Test tabletop, rotation, and split-screen. Verify window placement, complete video framing, and access to Disconnect with TalkBack and 200% text. Use macOS and Windows keyboard navigation for the host flow.
4. Record OS build, CPU architecture, Android hardware, negotiated resolution, and measured fps. Compare 4K Mirror and 1080p Extend against baseline `4638bce` using the same physical receiver, network, and motion sequence. Film the source and receiver together with a high-speed camera to measure p50 and p95 glass-to-glass latency. The targets are 1080p at 60 fps on capable devices and under 80 ms on the test network.
5. For macOS, archive in Xcode with a Developer ID team and hardened runtime. Export the signed host app for direct distribution. Verify signing, submit the archive with `xcrun notarytool submit <zip> --keychain-profile <profile> --wait`, and staple the app with `xcrun stapler staple <app>` before creating the download archive. Check the final archive on a clean Mac. The Mac App Store requires public APIs.

A production Windows driver signature and macOS Developer ID credentials are required to complete distribution. Publish the compatibility matrix after the native release checks pass. Dynamic resizing is a v1 stretch item after fixed-resolution Windows Extend is validated. Linux host support starts in v2.

## Streaming diagnostics

Profile and debug builds log interval summaries. Read Android receiver logs via `adb logcat`, macOS logs in Console, and Windows native capture logs in a debugger. Compare host CPU, captured and delivered fps, skipped frames, readback wait, CPU scaling, I420 conversion, encode and decode times, packet loss, and jitter-buffer delay where reported. For a 30 fps comparison, rebuild the updated host with `--dart-define=AEDUX_CAPTURE_FPS=30`. Record the baseline capture rate separately.

Run the shared native sizing cases with `cc -std=c11 test/mirror_size_test.c -o /tmp/aedux-mirror-size-test && /tmp/aedux-mirror-size-test`.

The Windows driver derives from Microsoft's MIT-licensed [Indirect Display sample](https://github.com/microsoft/Windows-driver-samples/tree/d5569c08aa2818c6240744bb47a00f67f20fdb54/video/IndirectDisplay). Its license is included with the driver source.
