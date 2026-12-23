#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
  "") name='Cage Manager'; flags=(-O) ;;
  --test) name='Cage Manager Tests'; flags=(-D SELF_TEST) ;;
  *) echo 'Usage: ./build.sh [--test]' >&2; exit 2 ;;
esac
app="build/$name.app"
if [[ -f "$app/Contents/Resources/Manager.icns" ]]; then
  mv "$app/Contents/Resources/Manager.icns" "$app/Contents/Resources/ManagerHat.icns"
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/modulecache
cp Info.plist "$app/Contents/"
cp Manager.icns "$app/Contents/Resources/ManagerHat.icns"
cp Manager.swift build/main.swift
xcrun swiftc -module-cache-path "$PWD/build/modulecache" -target arm64-apple-macosx14.0 \
  "${flags[@]}" build/main.swift Paths.swift -o "$app/Contents/MacOS/CageManager"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "$name" == 'Cage Manager Tests' ]]; then
  "$app/Contents/MacOS/CageManager"
else
  echo "Built $app"
fi
