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
(sleep 16; python3 ci/click.py key escape; echo "  (the list was closed on purpose)") &
python3 ci/list-test.py "$APP" out; RESULT=$?
mkdir -p out/light && sed 's/"-DingDark", "YES", //' ci/list-test.py > ci/list-test-light.py
echo "-- in light mode"; python3 ci/list-test-light.py "$APP" out/light || RESULT=1
echo "== Crash reports"; ls -la ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports 2>/dev/null | grep -i ding || echo "none"
cp ~/Library/Logs/DiagnosticReports/Ding* out/ 2>/dev/null
log show --last 14m --style compact --predicate 'process == "Ding" AND (eventType == logEvent)' 2>/dev/null | grep -v -i "coreaudio\|HALC" | tail -n 3000 > out/ding-system.txt
[ $RESULT = 0 ] && echo success > out/status.txt || echo failure > out/status.txt
exit $RESULT
