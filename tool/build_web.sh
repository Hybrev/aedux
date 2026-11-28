#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."

icon=${AEDUX_LAUNCHER_ICON:-default}
case "$icon" in
  default|outlined|transparent) ;;
  *)
    echo 'Set AEDUX_LAUNCHER_ICON to default, outlined, or transparent.' >&2
    exit 2
    ;;
esac

output=
reading_output=false
for argument in "$@"; do
  if "$reading_output"; then
    output=$argument
    reading_output=false
    continue
  fi
  case "$argument" in
    -h|--help) exec flutter build web "$@" ;;
    -o|--output|--output-dir) reading_output=true ;;
    --output=*|--output-dir=*) output=${argument#*=} ;;
  esac
done

if [[ "$icon" == default ]]; then
  exec flutter build web "$@"
fi

if [[ -z "$output" ]]; then
  output=build/web
  set -- "$@" --output "$output"
fi
flutter build web "$@"

variants=assets/branding/web-icons
cp "$variants/$icon-16.png" "$output/favicon.png"
for size in 192 512; do
  cp "$variants/$icon-$size.png" "$output/icons/Icon-$size.png"
  cp "$variants/outlined-$size.png" "$output/icons/Icon-maskable-$size.png"
done
