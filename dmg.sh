#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
bash build.sh
name="Cage-Manager-$version-arm64.dmg"
stage=$(mktemp -d "$PWD/build/dmg.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/image"
ditto --noextattr --norsrc "build/Cage Manager.app" "$stage/image/Cage Manager.app"
ln -s /Applications "$stage/image/Applications"
cp CAGE-LICENSE.txt "$stage/image/"
codesign --verify --strict --deep "$stage/image/Cage Manager.app"
hdiutil create -quiet -ov -format UDZO -fs HFS+ -volname "Cage Manager" -srcfolder "$stage/image" "build/$name"
hdiutil verify "build/$name"
cd build
shasum -a 256 "$name" > "$name.sha256"
cat "$name.sha256"
