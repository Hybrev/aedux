# Aedux

Use your Android phone as a second display for your Windows or Mac computer. Aedux extends your desktop over Wi-Fi or Android USB tethering, so you can move windows onto your phone and work with your computer's keyboard and mouse.

## What you need

| Device or connection | Requirements |
| --- | --- |
| Computer | Windows 11 on an x64 PC, or macOS 13 or later with Screen Recording permission. |
| Phone | An Android phone with Aedux installed and camera permission to scan connection codes. iPhone and iPad are not currently enabled in the app. |
| Wi-Fi | Both devices on the same local network, with device-to-device connections allowed. Guest or managed networks may block this. |
| USB (optional) | A data-capable USB cable and Android USB tethering. On a Mac, the phone must appear as an active USB network adapter. |

Install matching, up-to-date Aedux versions on both devices. Linux hosts are not currently supported. macOS Extend compatibility depends on the Mac and macOS version; check the compatibility information supplied with your build.

## Install and prepare

You need the desktop app and the Android app. Use the installation files supplied for your build. If you only have the source code, follow the [developer setup guide](docs/DEVELOPMENT.md#run-locally) to build them first.

Packaged apps do not require Flutter, Go, Android Studio, or the Windows Driver Kit. Those tools are needed when building from source.

### Windows

1. Double-click the Windows setup file and open **Aedux** from the Start menu. App installation uses your Windows account and requires no administrator permission.
2. In Aedux, select **Set up Extend** if offered. Approve the Windows administrator prompt to install or update the bundled signed display driver. A compatible driver already installed can be used right away.
3. If Aedux asks you to restart Windows, restart and reopen the app before connecting your phone.
4. If Windows Firewall prompts you, allow Aedux on the trusted network you will use. For USB, also allow the bundled Aedux USB relay on the tether network if prompted.

To update, close Aedux and run the new setup file. To remove the app for your account, select **Aedux** in **Settings > Apps > Installed apps**. Windows manages the system-wide display driver separately.

### macOS

1. Install the supplied Aedux app and open it.
2. Allow Aedux to record the screen when prompted. You can also enable it in **System Settings > Privacy & Security > Screen Recording**. The setting name may include system audio on newer macOS versions.
3. Quit and reopen Aedux if macOS requests it after changing permission.

Screen Recording permission lets Aedux send the extended display to your phone. For USB, confirm that macOS recognizes the phone as a network adapter; a charging connection alone is not enough.

### Android

1. Install the supplied Aedux Android app. If it is an APK, open it on your phone and allow installation from that source when Android asks. Install only a build you trust.
2. Open Aedux and allow camera access when scanning a connection QR.
3. For Wi-Fi, connect the phone to the same network as your computer. For USB, follow the tethering steps below.

## Connect over Wi-Fi

1. Open Aedux on your computer and phone.
2. On the phone, tap your computer under **Nearby computers**.
3. On the computer, select **Generate QR**.
4. On the phone, select **Scan QR** and scan the code on your computer.
5. On the computer, select **Approve** when asked **Start Extend with …?**
6. Wait for the extended desktop to appear on your phone.

If your computer is not listed, select **Show connection QR** on the computer, then **Scan connection QR** on the phone. Scan the code and approve the session on the computer. Both devices still need a working network connection to each other.

Connection codes expire after three minutes. Generate a new code if yours expires. Each new session requires approval on the computer.

## Connect over USB

USB uses Android's tethered network connection. It does not require USB debugging.

1. Connect the phone to your computer with a data-capable USB cable.
2. Enable **USB tethering** in Android settings. Its location varies by phone; look under hotspot or tethering settings.
3. Open Aedux on both devices.
4. On the computer, find **USB tethering**, select **Refresh USB**, and choose the phone's **USB adapter**.
5. Select **Show USB connection QR** on the computer.
6. On the phone, select **Scan connection QR** and scan the code.
7. Select **Approve** on the computer when asked to start Extend.

The active session should show **USB** as its connection. If no adapter appears, check the cable and tethering setting. On macOS, USB is available only when the operating system exposes a compatible USB network adapter.

## Use your extended display

After connecting, open your computer's display settings to arrange the Aedux display beside your main screen:

- **Windows:** Open **Settings > System > Display**.
- **macOS:** Open **System Settings > Displays**.

Arrange the displays to match where you placed your phone, then drag a window across the corresponding edge of your desktop. Use the computer's keyboard and mouse to work in that window.

The virtual monitor is sized from the phone's viewer area when you connect. On foldables with a separating hinge, Aedux uses the largest pane. For a different starting size or orientation, disconnect, position or unfold the phone, and connect again.

On macOS, **Stream quality** offers:

- **Smooth (1080p):** The default setting.
- **Lower bandwidth (720p):** Use this when the connection struggles.
- **Native:** Uses the monitor's native size, which can require more bandwidth and processing.

You can change this setting before or during a session. It changes the video size while keeping the virtual monitor's configured size. Delivered resolution and smoothness can vary with the device and connection.

Select **Disconnect** on either device to end the session and remove the virtual display. On the phone, tap **Show session controls** to reveal **Disconnect**. Brief interruptions may reconnect automatically while preserving the desktop; if recovery expires, start a new session.

## Troubleshooting

| Problem | What to try |
| --- | --- |
| The computer does not appear on the phone | Confirm both devices use the same network, select **Search again**, or use the connection QR. Guest networks, VPNs, and firewalls may prevent devices from reaching each other. |
| Scanning fails | Allow camera access, display a fresh QR, and scan it inside Aedux. |
| The phone is waiting for approval | Check Aedux on the computer and select **Approve**. If the request expired, begin again. |
| Extend needs setup on Windows | Select **Set up Extend** on the PC and approve the administrator prompt. If Aedux asks for a restart, restart Windows and reopen the app. Use the Windows setup file for your release if the installed build lacks driver setup. |
| Capture fails on a Mac | Check Screen Recording permission, reopen Aedux, and check your build's macOS compatibility information. |
| USB adapter is missing | Enable USB tethering, try a data cable or another port, then select **Refresh USB**. macOS must recognize the phone as a network adapter. |
| USB reconnects with a different address | On the phone, use **Update USB address** and enter the address shown by Aedux on the computer. |
| Wi-Fi or USB connects but no video starts on Windows | Check that Windows Firewall allows Aedux on your trusted connection. For USB, check the Aedux USB relay entry for the tether network as well. |
| Video stutters | Try a stronger Wi-Fi connection or USB. On macOS, try **Smooth (1080p)** or **Lower bandwidth (720p)**. |
| Connected, but no window appears on the phone | Check the display arrangement on your computer and drag a window onto the Aedux display. |

For managed networks, local discovery uses UDP `42618`, Wi-Fi connection setup uses TCP `42617`, and USB uses TCP and UDP `42619` on the tether adapter. Wi-Fi also requires peer-to-peer WebRTC traffic. Ask your network administrator to allow these connections if needed.

## Building and contributing

See the [developer guide](docs/DEVELOPMENT.md) for source builds, native driver packaging, diagnostics, benchmarks, and release verification.
