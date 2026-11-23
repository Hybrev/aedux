# Repository Guidelines

## Project Structure

Aedux uses a phone as a second display for a macOS or Windows host. Flutter starts in `lib/main.dart`. Keep widgets and adaptive layouts in `lib/ui/`, pairing and streaming logic in `lib/session/`, and Dart platform bridges in `lib/platform/`.

Platform runners live in `android/`, `ios/`, `macos/`, and `windows/`. Desktop capture code lives in `macos/Runner/` and `windows/runner/`. Find the Windows Extend driver in `windows/virtual_display_driver/`, shared native headers and the Go USB relay in `native/`, bundled fonts in `assets/fonts/`, and Flutter and native checks in `test/`.

## Build and Development

Run Flutter commands from the repository root. Desktop builds bundle the USB relay and require Go 1.23 or later.

- `flutter pub get` installs dependencies. `flutter run -d <device-id>` launches a debug build on a device listed by `flutter devices`.
- `flutter build apk --debug` builds the Android receiver. `flutter build ios --no-codesign` builds an unsigned iOS receiver.
- `flutter build macos` and `flutter build windows` build the desktop hosts on their respective platforms. See [README.md](README.md) for macOS capture permissions and Windows Extend driver setup.

## Coding Style

Apply SOLID principles and reuse existing widgets, services, and platform bridges. Keep UI, session, and native responsibilities separate. Consider time and space costs, especially per-frame allocations and copies. Use two-space Dart indentation, `snake_case.dart` filenames, `UpperCamelCase` types, and `lowerCamelCase` members. Run `dart format lib test` and `flutter analyze` with the repository's `flutter_lints`. Format Go changes with `gofmt`.

## Testing

Run `flutter test` for the Flutter suite or target a file such as `flutter test test/session_viewer_test.dart`. Name Flutter tests `*_test.dart`. Pairing and session tests use loopback networking. Run `go test -race ./...` from `native/usb_relay/` for relay changes. Cover affected behavior and use the README's native and physical-device checks for capture, reconnect, and display changes.

## Commits and Pull Requests

Follow recent Conventional Commit subjects such as `fix: curb macOS Wi-Fi sender queue buildup` or `perf(macos): pace Extend capture at native refresh`. Describe the change, link related issues, and list checks run with the platforms tested. Include screenshots for UI changes and call out pending hardware verification.
