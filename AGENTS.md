# Repository Guidelines

## Communication and Implementation

- Read `/Users/pandesal/.agents/skills/caveman/SKILL.md` at the start of each chat. Use Caveman Ultra for chat unless the user requests another mode. Use full sentences when compression would make instructions ambiguous. Write documentation, commit messages, and PR descriptions in standard prose.
- Apply Antislop in `during` mode as a project default. Use relevant guidance while implementing UI, accessibility, responsive layout, copy, and code comments.
- Preserve unrelated workspace edits. Keep diffs focused and avoid unrelated formatting churn.

## Delegation

- Use subagents for independent work or a separate review. Handle small, tightly coupled changes directly.
- Give each subagent explicit file ownership or a read-only review scope. Tell workers they share the checkout and must preserve concurrent edits. Keep shared session protocol changes under one owner. Parallelize macOS and Windows capture work when the changes are independent.
- Review and integrate subagent work, then run relevant checks before reporting completion.

## Project Structure

Aedux uses a phone as a second display for a macOS or Windows host. Flutter starts in `lib/main.dart`. Keep widgets and adaptive layouts in `lib/ui/`, pairing and streaming logic in `lib/session/`, and Dart platform bridges in `lib/platform/`.

Platform runners live in `android/`, `ios/`, `macos/`, and `windows/`. Desktop capture code lives in `macos/Runner/` and `windows/runner/`. Find the Windows Extend driver in `windows/virtual_display_driver/`, shared native headers and the Go USB relay in `native/`, bundled fonts in `assets/fonts/`, and Flutter and native checks in `test/`.

## Build and Development

Run Flutter commands from the repository root. Desktop builds bundle the USB relay and require Go 1.23 or later.

- `flutter pub get` installs dependencies. `flutter run -d <device-id>` launches a debug build on a device listed by `flutter devices`.
- `flutter build apk --debug` builds the Android receiver. `flutter build ios --no-codesign` builds an unsigned iOS receiver.
- `flutter build macos` and `flutter build windows` build the desktop hosts on their respective platforms. See [README.md](README.md) for macOS capture permissions and Windows Extend driver setup.

## Coding Style

Apply SOLID principles. Keep UI, session, and native responsibilities separate. Reuse existing widgets, services, and platform bridges when they fit. Add abstractions only when they serve a concrete need. Use two-space Dart indentation, `snake_case.dart` filenames, `UpperCamelCase` types, and `lowerCamelCase` members. Run `dart format lib test` and `flutter analyze` with the repository's `flutter_lints`. Format Go changes with `gofmt`.

## Platform and Session Changes

- Scope platform changes to the requested host or receiver. Check shared session logic and platform bridges for regressions.
- Give each session resource one owner. Release timers, subscriptions, peer connections, and capture resources when an attempt fails, a session ends, or a reconnect replaces it. Ignore callbacks from stale sessions.
- When changing pairing or signaling, check mixed-version host and receiver behavior. Preserve compatibility where practical and document any required upgrade order.
- Consider runtime and memory costs in capture and streaming. Avoid unnecessary per-frame allocations and copies. Bound live video queues and drop stale frames where safe to prevent latency from accumulating.
- For performance work, record the device, platform, transport, dimensions, and workload. Report capture FPS, encoded FPS, and phone-visible FPS separately when measured. Name the latency measured and flag any pending hardware verification.

## Testing

Run `flutter test` for the Flutter suite or target a file such as `flutter test test/session_viewer_test.dart`. Name Flutter tests `*_test.dart`. Pairing and session tests use loopback networking. Run `go test -race ./...` from `native/usb_relay/` for relay changes. Cover affected behavior and use the README's native and physical-device checks for capture, reconnect, and display changes.

## Commits and Pull Requests

Follow recent Conventional Commit subjects such as `fix: curb macOS Wi-Fi sender queue buildup` or `perf(macos): pace Extend capture at native refresh`. Describe the change, link related issues, and list checks run with the platforms tested. Include screenshots for UI changes and call out pending hardware verification.
