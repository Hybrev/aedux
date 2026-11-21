#!/bin/sh
set -eu

if ! command -v go >/dev/null 2>&1; then
  export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"
fi
if ! command -v go >/dev/null 2>&1; then
  echo "error: Install Go 1.23+ to build the Aedux USB relay." >&2
  exit 1
fi

cd "$(dirname "$0")"
helper_dir="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$helper_dir"
parts=""
for arch in $ARCHS; do
  case "$arch" in
    arm64) goarch=arm64 ;;
    x86_64) goarch=amd64 ;;
    *) echo "error: Unsupported USB relay architecture: $arch" >&2; exit 1 ;;
  esac
  GOOS=darwin GOARCH="$goarch" CGO_ENABLED=0 go build -trimpath -buildvcs=false -o "$DERIVED_FILE_DIR/aedux-usb-relay.$arch" .
  parts="$parts $arch"
done
set --
for arch in $parts; do
  set -- "$@" "$DERIVED_FILE_DIR/aedux-usb-relay.$arch"
done
output="$helper_dir/aedux-usb-relay"
xcrun lipo -create "$@" -output "$output"
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
codesign --force --sign "$identity" --entitlements macos_helper.entitlements "$output"
