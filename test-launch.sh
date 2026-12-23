#!/bin/bash
# Exercise the real Profile.launch implementation without starting Cage.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/modulecache
temp=$(mktemp -d "$PWD/build/launch-test.XXXXXX")
trap 'rm -rf "$temp"' EXIT
export TEST_HOME="$temp"
export SWIFT_MODULECACHE_PATH="$PWD/build/modulecache"
mkdir -p "$temp/Probe.app/Contents/MacOS"
cp Info.plist "$temp/Probe.app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.cagemanager.testprobe "$temp/Probe.app/Contents/Info.plist"
plutil -insert LSUIElement -bool YES "$temp/Probe.app/Contents/Info.plist"
cat > "$temp/Probe.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
let env = ProcessInfo.processInfo.environment
let folder = URL(fileURLWithPath:env["CLAUDE_CAGE_CONFIG"]!).deletingLastPathComponent()
let marker = folder.appendingPathComponent("started-\(ProcessInfo.processInfo.processIdentifier)")
try Data().write(to:marker)
Timer.scheduledTimer(withTimeInterval:0.2,repeats:true) { _ in
  if FileManager.default.fileExists(atPath:folder.appendingPathComponent("stop").path) {exit(0)}
}
DispatchQueue.main.asyncAfter(deadline:.now()+45){exit(0)}
app.run()
SWIFT
xcrun swiftc "$temp/Probe.swift" -o "$temp/Probe.app/Contents/MacOS/CageManager"
codesign --force --sign - "$temp/Probe.app"
sed -e '/^final class Settings/,$d' \
    -e 's@let home = fm.homeDirectoryForCurrentUser@let home = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TEST_HOME"]!)@' \
    -e 's@let cage = URL(fileURLWithPath: "/Applications/Cage.app")@let cage = home.appendingPathComponent("Probe.app")@' \
    -e 's/io.github.lee-xeo.claude-cage/local.cagemanager.testprobe/' Manager.swift > "$temp/main.swift"
cat >> "$temp/main.swift" <<'SWIFT'
precondition(home.path==ProcessInfo.processInfo.environment["TEST_HOME"])
precondition(cage.lastPathComponent=="Probe.app")
let app=NSApplication.shared
let profile=Profile(id:Int(CommandLine.arguments[1])!)
profile.launch { error in
  if let error=error {print(error);exit(1)}
  exit(0)
}
DispatchQueue.main.asyncAfter(deadline:.now()+10){exit(2)}
app.run()
SWIFT
sed '/^struct PathEditor/,$d' Paths.swift > "$temp/Paths.swift"
xcrun swiftc "$temp/main.swift" "$temp/Paths.swift" -o "$temp/launch"
state="$temp/Library/Application Support/Cage Manager"
mkdir -p "$state"
for n in 1 2; do
  mkdir "$temp/.cc-$n"
  touch "$state/$n.profile" "$temp/.cc-$n/environment.json"
done
burst(){
  local ids=()
  for i in {1..12}; do "$temp/launch" "$1" & ids+=("$!"); done
  for pid in "${ids[@]}"; do wait "$pid"; done
  sleep 1
}
count(){ find "$temp/.cc-$1" -name 'started-*' | wc -l | tr -d ' '; }
burst 1
burst 1
burst 2
echo "After 24 requests for profile 1 and 12 for profile 2: $(count 1), $(count 2)"
test "$(count 1)" = 1 && test "$(count 2)" = 1 || exit 1
touch "$temp/.cc-1/stop"
sleep 1
rm "$temp/.cc-1/stop"
burst 1
echo "After quitting and relaunching profile 1: $(count 1), $(count 2)"
test "$(count 1)" = 2 && test "$(count 2)" = 1 || exit 1
touch "$temp/.cc-1/stop" "$temp/.cc-2/stop"
sleep 1
