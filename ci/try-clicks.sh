#!/bin/bash
# Temporary: counts clicks in the open list, and finds out why the list ever closes by itself.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
mkdir -p out work/src
APP=work/Ding.app
sw_vers; echo "version: $VERSION"
if [ "$VERSION" = old ]; then
    git archive 8a18ae80164e372e9bd05264107034894be0b08b Sources | tar -x -C work/src
else
    cp -R Sources work/src/
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SDK="$(xcrun --sdk macosx --show-sdk-path)"; TARGET="$(uname -m)-apple-macos14.0"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" -module-name Ding -o "$APP/Contents/MacOS/Ding" work/src/Sources/*.swift || exit 1
cp Info.plist "$APP/Contents/Info.plist"; printf 'APPL????' > "$APP/Contents/PkgInfo"; cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
xcrun swiftc -swift-version 5 -target "$TARGET" -sdk "$SDK" -o work/windows ci/windows.swift || exit 1
defaults write com.shriya.Ding launchedBefore -bool true
defaults write -g NSMenuEnableActionImages -bool NO
CLEAN=work/clean/Ding.app; mkdir -p work/clean; cp -R "$APP" "$CLEAN"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" -module-name Ding -o "$CLEAN/Contents/MacOS/Ding" clean/Sources/*.swift || exit 1
codesign --force --sign - "$CLEAN"
RESULT=0
for TURN in 1 2 3; do echo "-- the list test, turn $TURN"; python3 ci/list-test.py "$CLEAN" out || RESULT=1; done
python3 ci/why.py "$APP" out
echo "== Crash reports"; ls -la ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports 2>/dev/null | grep -i ding || echo "none"
cp ~/Library/Logs/DiagnosticReports/Ding* out/ 2>/dev/null
log show --last 14m --style compact --predicate 'process == "Ding" AND (eventType == logEvent)' 2>/dev/null | grep -v -i "coreaudio\|HALC" | tail -n 3000 > out/ding-system.txt
[ $RESULT = 0 ] && echo success > out/status.txt || echo failure > out/status.txt
exit $RESULT
