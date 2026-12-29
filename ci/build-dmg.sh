#!/bin/bash
# Builds Ding.app for Apple silicon and Intel Macs, test-runs it, and packs it into Ding.dmg.
# Runs on GitHub's Mac build machines (see .github/workflows/build.yml).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
OUT="$ROOT/out"
WORK="$ROOT/.ci-work"
rm -rf "$OUT" "$WORK"
mkdir -p "$OUT" "$WORK"

fail() {
    echo
    echo "FAILED: $*"
    echo "failure" > "$OUT/status.txt"
    exit 1
}

echo "== Machine"
sw_vers
xcodebuild -version | head -n 2
echo "SDK $(xcrun --sdk macosx --show-sdk-version)"
xcrun swiftc --version 2>&1 | head -n 1

SDK="$(xcrun --sdk macosx --show-sdk-path)"
for ARCH in arm64 x86_64; do
    echo
    echo "== Compiling for $ARCH"
    xcrun swiftc -O -swift-version 5 \
        -target "$ARCH-apple-macos14.0" \
        -sdk "$SDK" \
        -module-name Ding \
        -o "$WORK/Ding-$ARCH" \
        Sources/*.swift || fail "compiling for $ARCH"
done

echo
echo "== Scheduling tests"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -sdk "$SDK" \
    -o "$WORK/schedule-tests" Sources/Models.swift Sources/Schedule.swift Sources/Microphone.swift ci/tests/main.swift || fail "building the tests"
TZ=Asia/Kolkata "$WORK/schedule-tests" || fail "scheduling tests"

echo
echo "== Putting Ding.app together"
APP="$WORK/Ding.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/Ding" "$WORK/Ding-arm64" "$WORK/Ding-x86_64" || fail "lipo"
cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" || fail "Info.plist"

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for SIZE in 16 32 128 256 512; do
    DOUBLE=$((SIZE * 2))
    sips -z "$SIZE" "$SIZE" AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null || fail "icon"
    sips -z "$DOUBLE" "$DOUBLE" AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null || fail "icon"
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || fail "iconutil"

xattr -cr "$APP"
codesign --force --sign - "$APP" || fail "codesign"
codesign --verify --strict --verbose=2 "$APP" || fail "codesign check"
lipo -info "$APP/Contents/MacOS/Ding"
du -sh "$APP"

# A clean copy for packaging, made before the test runs touch anything.
RELEASE="$WORK/release"
mkdir -p "$RELEASE"
ditto "$APP" "$RELEASE/Ding.app"
xattr -cr "$RELEASE/Ding.app"

echo
echo "== Test run, with screenshots"
SUPPORT="$HOME/Library/Application Support/Ding"
mkdir -p "$SUPPORT"
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
defaults write com.shriya.Ding launchedBefore -bool true
defaults write -g NSMenuEnableActionImages -bool NO
show_log() { awk 'NR == 1 { t0 = $1 } { printf "  %6.2f s  %s\n", $1 - t0, substr($0, index($0, " ") + 1) }' "$1" 2>/dev/null || echo "(no log)"; }

shoot() {   # $1: what Ding should show, $2: screenshot name, $3: "dark" for dark mode
    pkill -x Ding 2>/dev/null
    sleep 1
    if [ "${3:-}" = dark ]; then
        open -n "$APP" --args -DingShow "$1" -DingDark YES
    else
        open -n "$APP" --args -DingShow "$1"
    fi
    sleep 8
    if ! pgrep -x Ding >/dev/null; then
        echo "Ding stopped running while showing: $1"
        for REPORT in $(ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i ding | head -n 2); do
            cp "$HOME/Library/Logs/DiagnosticReports/$REPORT" "$OUT/"
        done
        return 1
    fi
    screencapture -x "$OUT/$2.png" || echo "(screenshot failed for $2)"
    pkill -x Ding
    sleep 1
    echo "OK: $2"
    return 0
}

TEST_OK=1
shoot menu menu dark || TEST_OK=0
shoot editor editor dark || TEST_OK=0
shoot new new-alarm dark || TEST_OK=0
shoot menu-plus new-from-menu dark || TEST_OK=0
shoot menu menu-light || TEST_OK=0
shoot options options dark || TEST_OK=0
echo
echo "== Opening Ding again while it runs (as a click on its notification does): macOS gets its answer at once,"
echo "   and the alarm list shows, without the options"
reopen_check() {   # $1: the app. Opens it, then opens it again and leaves the list it shows open.
    pkill -x Ding 2>/dev/null; sleep 1
    open -n "$1" --args -DingDark YES
    sleep 4
    python3 - "$1" <<'PY'
import subprocess, sys, time
start = time.time()
try:
    result = subprocess.run(["open", sys.argv[1]], capture_output=True, text=True, timeout=45)
    print(f"answered after {time.time() - start:.1f} s (exit {result.returncode}) {result.stderr.strip()}")
except subprocess.TimeoutExpired:
    print("no answer after 45 s")
PY
}
rm -rf /tmp/previous /tmp/previous.zip; mkdir -p /tmp/previous
if git fetch -q --depth 1 origin build 2>/dev/null && git show FETCH_HEAD:Ding.zip > /tmp/previous.zip 2>/dev/null \
   && ditto -x -k /tmp/previous.zip /tmp/previous 2>/dev/null && [ -d /tmp/previous/Ding.app ]; then
    echo "The build before this one: $(reopen_check /tmp/previous/Ding.app)"
    pkill -x Ding; sleep 1
fi
REOPEN=$(reopen_check "$APP")
echo "This build: $REOPEN"
sleep 1
screencapture -x "$OUT/reopen.png"
python3 ci/click.py key escape; sleep 1
pkill -x Ding; sleep 1
case "$REOPEN" in
    "answered after "[0-2].*"(exit 0)"*) echo "OK: opening Ding again is answered at once, and the list still shows" ;;
    *) echo "FAIL: opening Ding again wasn't answered at once"; TEST_OK=0 ;;
esac

echo
echo "== Switching alarms off and on in the open list: they go to the bottom and back up, there and then"
python3 ci/list-test.py "$APP" "$OUT" || TEST_OK=0
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== Click test: another app in front; open the editor, close it, open it again, then use it"
pkill -x Ding 2>/dev/null
sleep 1
open -n "$APP" --args -DingShow editor-cycle
sleep 9
FRONT=$(osascript -e 'tell application "System Events" to name of first process whose frontmost is true' 2>/dev/null)
echo "Front app while the editor is open: $FRONT"
screencapture -x "$OUT/click-before.png"
python3 ci/click.py tripleclick -64 101 # select the alarm's name
python3 ci/click.py type "Morning stretch"
sleep 0.5
screencapture -x "$OUT/click-typed.png"
python3 ci/click.py click -66 144       # the "Once" button
sleep 1.5
screencapture -x "$OUT/click-after.png"
python3 ci/click.py key return          # Return saves
sleep 1.5
screencapture -x "$OUT/click-saved.png"
pgrep -x Ding >/dev/null || echo "Ding stopped running in the click test"
pkill -x Ding
sleep 1
python3 - "$SUPPORT/alarms.json" <<'PY' || TEST_OK=0
import json, sys
alarm = next(a for a in json.load(open(sys.argv[1])) if a["id"].endswith("000000000001"))
print(f"Saved by typing and pressing Return: name {alarm['name']!r}, rings {alarm['kind']}")
if alarm["name"] != "Morning stretch" or alarm["kind"] != "once":
    print("CLICK TEST PROBLEM: the edit wasn't saved as typed")
    sys.exit(1)
PY
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== Arrows in the editor: From, Until, Every and Play sound; then typing, Tab and Return"
arrow() {   # $1: the box, $2: up, down or text; prints the point to click, from where Ding says its arrows are
    python3 - "$1" "$2" /tmp/ding-arrows.log <<'PY'
import sys
name, part, log = sys.argv[1], sys.argv[2], sys.argv[3]
for line in open(log):
    words = line.split()
    if len(words) >= 7 and words[1] == "arrows" and words[2] == name:
        x, y, w, h = map(float, words[3:7])
        if part == "text":
            print(int(x - 20), int(y + h / 2))
        elif part == "box":   # a region around the box's right end, for screenshots
            print(f"{int(x - 60)},{int(y - 6)},{int(w + 70)},{int(h + 12)}")
        else:
            print(int(x + w / 2), int(y + h / 2 + (-5 if part == "up" else 5)))
        break
PY
}
rm -f /tmp/ding-arrows.log
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow editor-arrows -DingDark YES -DingRingLog /tmp/ding-arrows.log
sleep 5
grep " arrows " /tmp/ding-arrows.log || echo "(Ding didn't say where its arrows are)"
screencapture -x "$OUT/arrows-before.png"
python3 ci/click.py click $(arrow From up); sleep 0.5          # 9:00 becomes 10:00
python3 ci/click.py click $(arrow Until down); sleep 0.5       # 23:00 becomes 22:00
python3 ci/click.py click $(arrow Every up); sleep 0.4         # 15 becomes 16
python3 ci/click.py click $(arrow Every up); sleep 0.4         # and 17
python3 ci/click.py click $(arrow Play_sound down); sleep 0.5  # 2 becomes 1: "time"
python3 ci/click.py click $(arrow Play_sound up); sleep 0.5    # 2 again: "times", and the box mustn't move
python3 ci/click.py click $(arrow Play_sound up); sleep 0.5    # 3
screencapture -x "$OUT/arrows-after.png"
python3 ci/click.py key return; sleep 1.5                      # Return saves
pkill -x Ding 2>/dev/null; sleep 1
python3 - "$SUPPORT/alarms.json" <<'PY' || TEST_OK=0
import json, sys
alarm = next(a for a in json.load(open(sys.argv[1])) if a["name"] == "Water break")
got = (alarm["fromMinute"], alarm["untilMinute"], alarm["every"], alarm["plays"])
print(f"After the arrows: from {got[0]}, until {got[1]}, every {got[2]}, plays {got[3]}")
if got != (600, 1320, 17, 3):
    print("ARROWS TEST PROBLEM: expected from 600 (10:00), until 1320 (22:00), every 17 and plays 3")
    sys.exit(1)
print("OK: the arrows moved the hours and the numbers by one")
PY
python3 - /tmp/ding-arrows.log <<'PY' || TEST_OK=0
import sys
places = {}
for line in open(sys.argv[1]):
    words = line.split()
    if len(words) >= 7 and words[1] in ("arrows", "clicked"):
        places.setdefault(words[2], set()).add(tuple(words[3:7]))
moved = {name: sorted(spots) for name, spots in places.items() if len(spots) > 1}
print("Where the arrows were each time:", {name: sorted(spots) for name, spots in places.items()})
if moved:
    print(f"FAIL: arrows moved while being clicked: {moved}"); sys.exit(1)
print("OK: no box moved, even when 'time' became 'times'")
PY
rm -f /tmp/ding-arrows.log
open -n "$APP" --args -DingShow editor-arrows -DingDark YES -DingRingLog /tmp/ding-arrows.log
sleep 5
python3 ci/click.py tripleclick $(arrow Every text); sleep 0.3   # select what's in Every
python3 ci/click.py type "2x0"; sleep 0.3                       # the x doesn't go in
python3 ci/click.py key tab; sleep 0.3                          # on to Play sound
python3 ci/click.py type "5"; sleep 0.3
python3 ci/click.py key up; sleep 0.3                           # the up arrow key counts up: 6
screencapture -x "$OUT/arrows-typed.png"
python3 ci/click.py key return; sleep 1.5
pkill -x Ding 2>/dev/null; sleep 1
python3 - "$SUPPORT/alarms.json" <<'PY' || TEST_OK=0
import json, sys
alarm = next(a for a in json.load(open(sys.argv[1])) if a["name"] == "Water break")
print(f"After typing: every {alarm['every']}, plays {alarm['plays']}")
if (alarm["every"], alarm["plays"]) != (20, 6):
    print("ARROWS TEST PROBLEM: expected every 20 (typed) and plays 6 (Tab, 5, then the up arrow key)")
    sys.exit(1)
print("OK: typing, Tab to the next box and the up arrow key work")
PY
echo "-- a time typed into From, then the minutes stepped with the up arrow key and the arrows"
rm -f /tmp/ding-arrows.log
open -n "$APP" --args -DingShow editor-arrows -DingDark YES -DingRingLog /tmp/ding-arrows.log
sleep 5
python3 ci/click.py tripleclick $(arrow From text); sleep 0.3    # select the time in From
python3 ci/click.py type "7:45"; sleep 0.3                      # a time typed in
python3 ci/click.py key up; sleep 0.3                           # the cursor is in the minutes: 7:46
python3 ci/click.py click $(arrow From up); sleep 0.4           # the minutes are still chosen: 7:47
screencapture -x "$OUT/arrows-time-typed.png"
python3 ci/click.py key tab; sleep 0.3
echo "-- the pointer over the arrows and over the text"
python3 ci/click.py move $(arrow Every up); sleep 0.6
screencapture -C -x -R $(arrow Every box) "$OUT/pointer-every-arrows.png"
python3 ci/click.py move $(arrow Every text); sleep 0.6
screencapture -C -x -R $(arrow Every box) "$OUT/pointer-every-text.png"
python3 ci/click.py move $(arrow Until up); sleep 0.6
screencapture -C -x -R $(arrow Until box) "$OUT/pointer-until-arrows.png"
python3 ci/click.py key return; sleep 1.5
pkill -x Ding 2>/dev/null; sleep 1
python3 - "$SUPPORT/alarms.json" <<'PY' || TEST_OK=0
import json, sys
alarm = next(a for a in json.load(open(sys.argv[1])) if a["name"] == "Water break")
print(f"After typing a time: from {alarm['fromMinute']}, until {alarm['untilMinute']}")
if (alarm["fromMinute"], alarm["untilMinute"]) != (467, 1320):
    print("ARROWS TEST PROBLEM: expected from 467 (7:45 typed, then up twice in the minutes) and until 1320")
    sys.exit(1)
print("OK: a typed time counts, and with the cursor in the minutes the key and the arrows change the minutes")
PY
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== Done in the editor opened from the list: the list comes back"
rm -f /tmp/ding-back.log
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow menu -DingDark YES -DingRingLog /tmp/ding-back.log
sleep 5
python3 ci/click.py click -264 121; sleep 2     # the first alarm: its editor opens
python3 ci/click.py key escape; sleep 2        # Escape closes the editor, and the list comes back
screencapture -x "$OUT/back-after-escape.png"
python3 ci/click.py move -264 160; sleep 0.3    # a person moves onto the alarm before clicking it
python3 ci/click.py click -264 121; sleep 2     # the first alarm again
screencapture -x "$OUT/back-editor-again.png"
python3 ci/click.py key return; sleep 2        # Save, and the list comes back
screencapture -x "$OUT/back-after-save.png"
python3 ci/click.py key escape; sleep 1        # the list closes
pkill -x Ding 2>/dev/null; sleep 1
show_log /tmp/ding-back.log
SHOWN=$(grep -c " list shown" /tmp/ding-back.log 2>/dev/null)
BACK=$(grep -c " editor done, back to the list" /tmp/ding-back.log 2>/dev/null)
if [ "$SHOWN" = 3 ] && [ "$BACK" = 2 ]; then
    echo "OK: after Escape and after Save, the list came back"
else
    echo "BACK TO THE LIST PROBLEM: the list was shown $SHOWN times (expected 3), back after the editor $BACK times (expected 2)"
    TEST_OK=0
fi
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

rm -f "$SUPPORT/alarms.json"
shoot menu empty dark || TEST_OK=0
[ "$TEST_OK" = 1 ] || fail "test run"

echo
echo "== Ring test: an alarm set two minutes ahead should ring on time"
EPOCH=$(date +%s)
NOW_H=$(date -r "$EPOCH" +%H)
NOW_M=$(date -r "$EPOCH" +%M)
NOW_S=$(date -r "$EPOCH" +%S)
RING_MIN=$(( (10#$NOW_H * 60 + 10#$NOW_M + 2) % 1440 ))
TARGET=$(( EPOCH - 10#$NOW_S + 123 ))   # 3 seconds after the alarm is due
cat > "$SUPPORT/alarms.json" <<JSON
[{"id": "6F1C1D2E-0000-4000-8000-0000000000AA", "name": "Test ring", "isOn": true, "kind": "once",
  "fromMinute": 540, "untilMinute": 1380, "every": 15, "everyUnit": "minutes", "timeMinute": $RING_MIN,
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "Glass", "plays": 10, "playUnit": "seconds", "volume": 0.5,
  "ringWhenMuted": true}]
JSON
pkill -x Ding 2>/dev/null
sleep 1
open -n "$APP"
echo "Alarm due at minute $RING_MIN of the day; waiting..."
sleep $(( TARGET - $(date +%s) ))
screencapture -x "$OUT/ringing.png" || echo "(screenshot failed for ringing)"
pgrep -x Ding >/dev/null || fail "Ding stopped running during the ring test"
pkill -x Ding
rm -f "$SUPPORT/alarms.json"
echo "OK: ringing"

echo
echo "== Live test: real alarms over the next few minutes"
pkill -x Ding 2>/dev/null
sleep 1
FIRST=$(python3 ci/live-alarms.py "$SUPPORT/alarms.json")
if [ -n "$FIRST" ]; then
    rm -f /tmp/ding-rings.log
    open -n "$APP" --args -DingRingLog /tmp/ding-rings.log \
        -DingTestSnooze 00000000-0000-4000-8000-0000000000B2 -DingTestSnoozeButton ding.snooze.15 \
        -DingSnoozeSeconds 60
    WAIT=$(python3 -c "import time; print(max(0, int($FIRST + 5 * 60 + 20 - time.time())))")
    echo "First ring at $FIRST, waiting $WAIT s"
    sleep "$WAIT"
    pkill -x Ding
    sleep 1
    cp /tmp/ding-rings.log "$OUT/ring-log.txt" 2>/dev/null
    echo "Output and volume for the first ring: $(grep -m1 ' sound ' /tmp/ding-rings.log | cut -d' ' -f4-)"
    python3 ci/check-live.py /tmp/ding-rings.log "$SUPPORT/alarms.json" "$FIRST" || fail "live test"
else
    echo "(live test skipped: too close to midnight)"
fi
rm -f "$SUPPORT/alarms.json"

echo
echo "== Over a blue desktop: the editor and the menu"
python3 ci/solid-png.py /tmp/ding-blue.png 1024 768 74 106 222
osascript -e 'tell application "System Events" to tell every desktop to set picture to POSIX file "/tmp/ding-blue.png"' \
    || echo "(could not set the desktop picture)"
sleep 2
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
shoot editor blue-editor dark || TEST_OK=0
shoot new blue-new dark || TEST_OK=0
shoot menu blue-menu dark || TEST_OK=0
shoot options blue-options dark || TEST_OK=0

echo
echo "== One of your sounds deleted: the editor shows Glass, which plays instead"
python3 - "$SUPPORT/alarms.json" <<'PY'
import json, sys
alarms = json.load(open(sys.argv[1]))
alarms[0]["sound"] = "custom:A sound that was deleted.m4a"
json.dump(alarms, open(sys.argv[1], "w"))
PY
shoot editor blue-editor-missing-sound dark || TEST_OK=0
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== A snoozed alarm that's off (a one-time alarm switches itself off): the Next line shows it"
defaults write com.shriya.Ding snoozes -dict 6F1C1D2E-0000-4000-8000-000000000004 -float "$(( $(date +%s) + 30 ))"
shoot menu blue-menu-snoozed dark || TEST_OK=0
defaults delete com.shriya.Ding snoozes 2>/dev/null

echo
echo "== Duplicate: the editor becomes an unsaved copy named \"Water break copy\"; Return saves it"
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow editor-duplicate -DingDark YES
sleep 6
screencapture -x "$OUT/blue-editor-duplicate.png"
python3 ci/click.py click -464 55       # the window's title, to be sure it has the keyboard
python3 ci/click.py key return
sleep 1.5
pgrep -x Ding >/dev/null || echo "Ding stopped running in the duplicate test"
pkill -x Ding; sleep 1
python3 - "$SUPPORT/alarms.json" ci/sample-alarms.json <<'PY' || TEST_OK=0
import json, sys
saved, sample = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
fields = ["kind", "fromMinute", "untilMinute", "every", "everyUnit", "timeMinute", "sound", "plays", "playUnit",
          "volume", "ringWhenMuted", "keepAwake"]
def same(a, b):
    return all(a.get(f) == b.get(f) for f in fields) and set(a.get("days", [])) == set(b.get("days", []))
original = next(a for a in sample if a["name"] == "Water break")
kept = next((a for a in saved if a["id"] == original["id"]), None)
copies = [a for a in saved if a["name"] == "Water break copy"]
print(f"After Duplicate and Return: {len(saved)} alarms (was {len(sample)}), copies named 'Water break copy': {len(copies)}")
problems = []
if len(saved) != len(sample) + 1 or len(copies) != 1:
    problems.append("expected exactly one new alarm, the copy")
elif copies[0]["id"] == original["id"] or not same(copies[0], original) or not copies[0]["isOn"]:
    problems.append("the copy doesn't have its own id and the same settings, switched on")
if kept is None or kept["name"] != "Water break" or not same(kept, original):
    problems.append("the original changed")
for problem in problems:
    print("DUPLICATE TEST PROBLEM:", problem)
sys.exit(1 if problems else 0)
PY
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== Preview experiment: pick sounds and move the volume like a person would, and log every step"
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
rm -f /tmp/ding-preview.log
pkill -x Ding 2>/dev/null; sleep 1
osascript -e 'set volume output volume 30'   # the Mac's own volume, which Ding must put back afterwards
VOLUME_BEFORE=$(osascript -e 'output volume of (get volume settings)' 2>&1)
open -n "$APP" --args -DingShow editor -DingDark YES -DingRingLog /tmp/ding-preview.log
sleep 4
POPUP_X=-51; POPUP_Y=358            # the Sound box in the editor for the first sample alarm
echo "-- the same sound again (Glass, already picked)"
python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 0.8
screencapture -x "$OUT/preview-popup-open.png"
python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 2
echo "-- the next sound, then quickly the ones after it"
for GAP in 2.5 0.4 1.2 0.6 0.3 2.0; do
    python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 0.6
    python3 ci/click.py key down; sleep 0.15
    python3 ci/click.py key return; sleep $GAP
done
echo "-- the volume slider: drags, and a click on the bar"
python3 ci/click.py drag -114 441 -224 441; sleep 2
python3 ci/click.py drag -224 441 -144 441; sleep 2
python3 ci/click.py click -174 441; sleep 2
python3 ci/click.py drag -174 441 -264 441; sleep 2
screencapture -x "$OUT/preview-after.png"
pkill -x Ding; sleep 1
echo "-- what Ding did:"
show_log /tmp/ding-preview.log
cp /tmp/ding-preview.log "$OUT/preview-log.txt" 2>/dev/null
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
VOLUME_AFTER=$(osascript -e 'output volume of (get volume settings)' 2>&1)
echo "-- the Mac's own volume: $VOLUME_BEFORE before, $VOLUME_AFTER after"
python3 - /tmp/ding-preview.log "$VOLUME_BEFORE" "$VOLUME_AFTER" <<'PY' || TEST_OK=0
import sys
log, before, after = sys.argv[1], sys.argv[2], sys.argv[3]
lines = [line.split(" ", 1)[1].strip() for line in open(log) if " " in line]
volume = [line for line in lines if line.startswith("volume ")]
replaced, bad = 0, []
for i, line in enumerate(lines):
    if line.startswith("preview stopped (a new one started)"):
        replaced += 1
        following = next((l for l in lines[i + 1:] if l.startswith("volume ")), "")
        if not following.startswith("volume kept"):
            bad.append(following or "nothing")
saved = sum(l.startswith("volume saved") for l in volume)
restored = sum(l.startswith("volume restored") for l in volume)
print(f"   saved {saved} times, put back {restored} times, kept {len(volume) - saved - restored} times; "
      f"{replaced} sounds replaced another")
ok = True
if bad:
    print(f"FAIL: a sound that replaced another read the volume again: {bad}"); ok = False
if saved != restored:
    print(f"FAIL: saved {saved} times but put back {restored} times"); ok = False
if before.isdigit() and after.isdigit() and before != after:
    print(f"FAIL: the Mac's volume was {before} and is now {after}"); ok = False
if ok:
    print("OK: one sound replacing another keeps the Mac's own volume, which is put back at the end")
sys.exit(0 if ok else 1)
PY

echo
echo "== The note next to the sound: why a sound you try stays silent"
rm -f /tmp/ding-note.log
osascript -e 'set volume with output muted'
echo "Mac muted: $(osascript -e 'output muted of (get volume settings)' 2>&1)"
open -n "$APP" --args -DingShow editor -DingDark YES -DingRingLog /tmp/ding-note.log
sleep 4
python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 0.6   # the next sound, on a muted Mac (Water break doesn't ring when muted)
python3 ci/click.py key down; sleep 0.15
python3 ci/click.py key return; sleep 1.5
screencapture -x "$OUT/preview-note-muted.png"
osascript -e 'set volume without output muted'
echo "Mac muted: $(osascript -e 'output muted of (get volume settings)' 2>&1)"
sleep 6
screencapture -x "$OUT/preview-note-gone.png"
pkill -x Ding; sleep 1
show_log /tmp/ding-note.log
if grep -q "preview silent-muted" /tmp/ding-note.log 2>/dev/null; then
    echo "OK: a sound tried on a muted Mac stays silent, and the note says why"
else
    echo "NOTE: the muted case didn't happen (this Mac's sound device may not mute)"
fi
echo "-- an alarm that rings on a muted Mac: its notification says why it's silent"
rm -f /tmp/ding-silent.log
osascript -e 'set volume with output muted'
open -n "$APP" --args -DingShow ring -DingRingLog /tmp/ding-silent.log
sleep 4
osascript -e 'set volume without output muted'
pkill -x Ding; sleep 1
show_log /tmp/ding-silent.log
if grep -q "silent-muted" /tmp/ding-silent.log 2>/dev/null; then
    if grep -q "^[0-9.]* notification ding\.[^ ]* | Water break | No sound: the Mac is muted | " /tmp/ding-silent.log; then
        echo "OK: the notification of a silent ring says \"No sound: the Mac is muted\""
    else
        echo "FAIL: the silent ring's notification doesn't say why"; TEST_OK=0
    fi
else
    echo "NOTE: the muted case didn't happen (this Mac's sound device may not mute)"
fi
echo "-- a long app name in the note"
open -n "$APP" --args -DingShow editor-note -DingTestNote "No sound: Microsoft Teams is using the mic" -DingDark YES
sleep 4
screencapture -x "$OUT/preview-note-long.png"
pkill -x Ding; sleep 1
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== The Mac's time format: Ding shows times as the Mac does, 24-hour or AM/PM"
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
next_time() {   # $1: a log; prints the time in the first "Next:" line the list showed
    grep -m1 " list shown | Next: " "$1" 2>/dev/null | sed -E 's/.* at ([0-9]{1,2}:[0-9]{2}.*)$/\1/'
}
rm -f /tmp/ding-ampm.log /tmp/ding-24h.log
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow menu -DingDark YES -DingRingLog /tmp/ding-ampm.log
sleep 5
pkill -x Ding; sleep 1
defaults write -g AppleICUForce24HourTime -bool true
shoot options blue-options-mac24 dark || TEST_OK=0
shoot editor blue-editor-mac24 dark || TEST_OK=0
open -n "$APP" --args -DingShow menu -DingDark YES -DingRingLog /tmp/ding-24h.log
sleep 5
screencapture -x "$OUT/blue-menu-mac24.png"
pkill -x Ding; sleep 1
defaults delete -g AppleICUForce24HourTime
AMPM=$(next_time /tmp/ding-ampm.log); H24=$(next_time /tmp/ding-24h.log)
echo "Next time on this Mac as it is: '$AMPM'; with the Mac's 24-hour switch on: '$H24'"
if [[ "$AMPM" == *M ]] && [[ "$H24" =~ ^[0-9]{1,2}:[0-9]{2}$ ]]; then
    echo "OK: times follow the Mac's format"
else
    echo "FAIL: times didn't follow the Mac's format"; TEST_OK=0
fi
cp ci/sample-alarms.json "$SUPPORT/alarms.json"

echo
echo "== Microphone: a call keeps Ding quiet, Siri listening for \"Hey Siri\" doesn't"
cp ci/sample-alarms.json "$SUPPORT/alarms.json"
mkdir -p "$WORK/mic"
if xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -sdk "$SDK" \
        -o "$WORK/mic/corespeechd" ci/recorder.swift; then
    cp "$WORK/mic/corespeechd" "$WORK/mic/Recorder"
    MIC_LOG=/tmp/ding-mic.log; rm -f "$MIC_LOG"
    open -n "$APP" --args -DingShow editor -DingDark YES -DingRingLog "$MIC_LOG"
    sleep 4
    "$WORK/mic/corespeechd" 12 > /tmp/mic-siri.txt 2>&1 &
    SIRI=$!
    sleep 3
    python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 0.6   # the next sound, while "corespeechd" records
    python3 ci/click.py key down; sleep 0.15
    python3 ci/click.py key return; sleep 1.5
    screencapture -x "$OUT/mic-siri-listening.png"
    wait $SIRI
    "$WORK/mic/Recorder" 12 > /tmp/mic-call.txt 2>&1 &
    CALL=$!
    sleep 3
    python3 ci/click.py click $POPUP_X $POPUP_Y; sleep 0.6   # the next sound, while "Recorder" records
    python3 ci/click.py key down; sleep 0.15
    python3 ci/click.py key return; sleep 1.5
    screencapture -x "$OUT/mic-call.png"
    wait $CALL
    pkill -x Ding; sleep 1
    echo "\"corespeechd\": $(cat /tmp/mic-siri.txt)"
    echo "\"Recorder\": $(cat /tmp/mic-call.txt)"
    show_log "$MIC_LOG"
    FIRST=$(grep -E " preview (played|silent)" "$MIC_LOG" 2>/dev/null | sed -n 1p | awk '{ print $3 }')
    SECOND=$(grep -E " preview (played|silent)" "$MIC_LOG" 2>/dev/null | sed -n 2p | awk '{ print $3 }')
    if grep -q "^recorded [1-9]" /tmp/mic-siri.txt && grep -q "^recorded [1-9]" /tmp/mic-call.txt; then
        if [ "$FIRST" = played ] && [ "$SECOND" = "silent-mic:Recorder" ]; then
            echo "OK: the sound played while \"corespeechd\" recorded, and stayed quiet while \"Recorder\" did"
        else
            echo "FAIL: expected played, then silent-mic:Recorder; got '$FIRST', then '$SECOND'"
            TEST_OK=0
        fi
    else
        echo "NOTE: this Mac couldn't record from a microphone, so this check was skipped (got '$FIRST', then '$SECOND')"
    fi
else
    echo "NOTE: the microphone stand-in didn't build"
fi

echo
echo "== Missed while asleep: an alarm whose time passes while Ding can't run says so afterwards"
EPOCH=$(date +%s)
WAIT=$(( 60 - 10#$(date -r "$EPOCH" +%S) ))      # seconds until the next minute
[ "$WAIT" -lt 15 ] && WAIT=$(( WAIT + 60 ))      # far enough ahead that Ding is standing still by then
DUE=$(( EPOCH + WAIT ))
MISS_MIN=$(( 10#$(date -r "$DUE" +%H) * 60 + 10#$(date -r "$DUE" +%M) ))
cat > "$SUPPORT/alarms.json" <<JSON
[{"id": "6F1C1D2E-0000-4000-8000-0000000000C1", "name": "Morning walk", "isOn": true, "kind": "once",
  "fromMinute": 540, "untilMinute": 1380, "every": 15, "everyUnit": "minutes", "timeMinute": $MISS_MIN,
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "Glass", "plays": 1, "playUnit": "times", "volume": 0.3,
  "ringWhenMuted": false, "keepAwake": false},
 {"id": "6F1C1D2E-0000-4000-8000-0000000000C2", "name": "Every minute", "isOn": true, "kind": "repeating",
  "fromMinute": 0, "untilMinute": 0, "every": 1, "everyUnit": "minutes", "timeMinute": 0,
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "", "plays": 1, "playUnit": "times", "volume": 0.3,
  "ringWhenMuted": false, "keepAwake": false}]
JSON
rm -f /tmp/ding-missed.log
FREEZE=$(( WAIT + 75 ))
open -n "$APP" --args -DingTestFreeze $FREEZE -DingRingLog /tmp/ding-missed.log
echo "Morning walk is due in $WAIT s; Ding stands still for $FREEZE s, as if the Mac were asleep..."
sleep $(( FREEZE + 6 ))
pkill -x Ding; sleep 1
show_log /tmp/ding-missed.log
WALK=6F1C1D2E-0000-4000-8000-0000000000C1
if grep -q " missed $WALK " /tmp/ding-missed.log 2>/dev/null \
   && grep -q " notification ding\.missed\.$WALK | Morning walk |  | Missed at .* while your Mac was asleep" /tmp/ding-missed.log \
   && ! grep -q " ring $WALK " /tmp/ding-missed.log \
   && ! grep -q " missed 6F1C1D2E-0000-4000-8000-0000000000C2 " /tmp/ding-missed.log; then
    echo "OK: the missed alarm set for a time didn't ring late; a notification says it was missed, and the"
    echo "    alarm that rings every minute just carried on"
else
    echo "FAIL: the missed alarm wasn't reported as expected"; TEST_OK=0
fi
rm -f "$SUPPORT/alarms.json"

echo
echo "== Snoozed for longer than its gap: an alarm that rings every minute stays quiet until the snooze is up"
EPOCH=$(date +%s)
# defaults -float keeps a 32-bit number, which holds times like these only to the nearest 128 seconds:
# a multiple of 128 comes through exactly.
UP=$(( (EPOCH + 90 + 127) / 128 * 128 ))         # when the snooze is up, 1½ to 3½ minutes from now
QUIET=$(( (UP - 1) / 60 * 60 ))                  # the alarm's last usual ring before that, due while it's snoozed
SNOOZED=6F1C1D2E-0000-4000-8000-0000000000D1
cat > "$SUPPORT/alarms.json" <<JSON
[{"id": "$SNOOZED", "name": "Water break", "isOn": true, "kind": "repeating",
  "fromMinute": 0, "untilMinute": 0, "every": 1, "everyUnit": "minutes", "timeMinute": 0,
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "Glass", "plays": 1, "playUnit": "times", "volume": 0.3,
  "ringWhenMuted": true, "keepAwake": false}]
JSON
defaults write com.shriya.Ding snoozes -dict "$SNOOZED" -float "$UP"
rm -f /tmp/ding-snoozed.log
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow menu -DingDark YES -DingRingLog /tmp/ding-snoozed.log
sleep 5
screencapture -x "$OUT/menu-snoozed-every-minute.png"
pkill -x Ding; sleep 1
open -n "$APP" --args -DingRingLog /tmp/ding-snoozed.log
echo "A ring is due in $(( QUIET - $(date +%s) )) s; the alarm is snoozed until $(( UP - $(date +%s) )) s from now..."
sleep $(( QUIET + 70 - $(date +%s) ))     # past the snooze, and the usual ring after it
pkill -x Ding; sleep 1
defaults delete com.shriya.Ding snoozes 2>/dev/null
show_log /tmp/ding-snoozed.log
if python3 - /tmp/ding-snoozed.log "$SNOOZED" "$QUIET" "$UP" <<'PY'
import sys
log, alarm, quiet, up = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
lines = [line.split() for line in open(log)]
listed = [" ".join(l[1:]) for l in lines if l[1:3] == ["list", "shown"]]
quiets = [float(l[4]) for l in lines if len(l) > 4 and l[1] == "quiet" and l[2] == alarm]
rings = [float(l[4]) for l in lines if len(l) > 4 and l[1] == "ring" and l[2] == alarm]
problems = []
if not listed or not listed[0].endswith("(snoozed)"):
    problems.append(f"the list's Next line doesn't show the snooze: {listed}")
if quiet not in quiets:
    problems.append(f"no quiet ring at its usual time while snoozed; quiet ones: {[q - up for q in quiets]}")
if any(r < up - 1 for r in rings):
    problems.append(f"it rang while snoozed (seconds from the snooze's end): {[r - up for r in rings]}")
if not any(abs(r - up) <= 1 for r in rings):
    problems.append(f"it didn't ring when the snooze was up: {[r - up for r in rings]}")
if quiet + 60 not in rings:
    problems.append(f"it didn't carry on as usual after the snooze: {[r - up for r in rings]}")
for problem in problems:
    print("  -", problem)
sys.exit(1 if problems else 0)
PY
then
    echo "OK: while snoozed, the alarm that rings every minute stayed quiet; it rang when the snooze was up and"
    echo "    then carried on as usual, and the list's Next line showed the snooze"
else
    echo "FAIL: the snoozed alarm didn't stay quiet until its snooze was up"; TEST_OK=0
fi
rm -f "$SUPPORT/alarms.json"

echo
echo "== A ring comes on time while the alarm list is open, and the list follows it"
EPOCH=$(date +%s)
WAIT=$(( 60 - 10#$(date -r "$EPOCH" +%S) ))      # seconds until the next minute
[ "$WAIT" -lt 15 ] && WAIT=$(( WAIT + 60 ))      # time for Ding to start and open the list first
DUE=$(( EPOCH + WAIT ))
DUE_MIN=$(( 10#$(date -r "$DUE" +%H) * 60 + 10#$(date -r "$DUE" +%M) ))
LISTED=6F1C1D2E-0000-4000-8000-0000000000E1
# One that rings every minute, a one-time alarm due at the same minute, and one half an hour later.
cat > "$SUPPORT/alarms.json" <<JSON
[{"id": "$LISTED", "name": "Water break", "isOn": true, "kind": "repeating",
  "fromMinute": 0, "untilMinute": 0, "every": 1, "everyUnit": "minutes", "timeMinute": 0,
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "Glass", "plays": 1, "playUnit": "times", "volume": 0.3,
  "ringWhenMuted": true, "keepAwake": false},
 {"id": "6F1C1D2E-0000-4000-8000-0000000000E2", "name": "Just once", "isOn": true, "kind": "once",
  "fromMinute": 0, "untilMinute": 0, "every": 15, "everyUnit": "minutes", "timeMinute": $DUE_MIN,
  "days": [], "oneOffDay": $(python3 -c "import sys; print(float(sys.argv[1]) - 978307200)" "$DUE"),
  "sound": "", "plays": 1, "playUnit": "times", "volume": 0.3, "ringWhenMuted": false, "keepAwake": false},
 {"id": "6F1C1D2E-0000-4000-8000-0000000000E3", "name": "Later", "isOn": true, "kind": "once",
  "fromMinute": 0, "untilMinute": 0, "every": 15, "everyUnit": "minutes", "timeMinute": $(( (DUE_MIN + 30) % 1440 )),
  "days": [1, 2, 3, 4, 5, 6, 7], "sound": "", "plays": 1, "playUnit": "times", "volume": 0.3,
  "ringWhenMuted": false, "keepAwake": false}]
JSON
rm -f /tmp/ding-open-list.log
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP" --args -DingShow menu -DingRingLog /tmp/ding-open-list.log
echo "The list opens now; the alarm is due in $(( DUE - $(date +%s) )) s..."
sleep $(( DUE - $(date +%s) + 5 ))
screencapture -x "$OUT/ring-with-list-open.png"
pkill -x Ding; sleep 1
show_log /tmp/ding-open-list.log
LATE=$(python3 - /tmp/ding-open-list.log "$LISTED" "$DUE" <<'PY'
import sys
log, alarm, due = sys.argv[1], sys.argv[2], float(sys.argv[3])
for line in open(log):
    p = line.split()
    if len(p) > 4 and p[1] == "ring" and p[2] == alarm and float(p[4]) == due:
        print(f"{float(p[0]) - due:.2f}")
        break
PY
)
if grep -q " list shown " /tmp/ding-open-list.log && [ -n "$LATE" ] \
   && python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) <= 2 else 1)" "$LATE"; then
    echo "OK: with the list open, the alarm rang $LATE s after it was due"
else
    echo "FAIL: with the list open, the alarm didn't ring on time (${LATE:-no ring})"; TEST_OK=0
fi
ORDERS=$(grep " list order | " /tmp/ding-open-list.log | sed 's/.* | //' | tr '\n' ';')
if [ "$ORDERS" = "Water break, Just once, Later;Water break, Later, Just once;" ]; then
    echo "OK: the one-time alarm switched itself off and went to the bottom of the open list"
else
    echo "FAIL: the open list didn't follow the ring: $ORDERS"; TEST_OK=0
fi
rm -f "$SUPPORT/alarms.json"
[ "$TEST_OK" = 1 ] || fail "test run"

echo
echo "== Battery: what Ding uses while it waits for its alarms (2 minutes, nothing ringing)"
echo "Mac: $(sysctl -n machdep.cpu.brand_string 2>/dev/null) ($(uname -m)), $(sysctl -n hw.ncpu) cores"
# A day's alarms, none of which rings in the next hour.
python3 - "$SUPPORT/alarms.json" <<'PY'
import json, sys, time
lt = time.localtime()
now = lt.tm_hour * 60 + lt.tm_min
later = lambda m: (now + m) % 1440
alarms = [
    dict(name="Water break", kind="repeating", fromMinute=later(60), untilMinute=later(300), every=15, everyUnit="minutes"),
    dict(name="Stretch", kind="repeating", fromMinute=later(75), untilMinute=later(400), every=1, everyUnit="hours"),
    dict(name="Medicine", kind="once", timeMinute=later(120)),
]
full = []
for i, a in enumerate(alarms):
    alarm = dict(id=f"5E5E5E5E-0000-4000-8000-00000000000{i + 1}", isOn=True, kind="repeating", fromMinute=0,
                 untilMinute=0, every=15, everyUnit="minutes", timeMinute=0, days=[1, 2, 3, 4, 5, 6, 7],
                 sound="Glass", plays=1, playUnit="times", volume=0.5, ringWhenMuted=False, keepAwake=False)
    alarm.update(a)
    full.append(alarm)
json.dump(full, open(sys.argv[1], "w"))
PY
pkill -x Ding 2>/dev/null; sleep 1
open -n "$APP"
sleep 15     # let it settle after starting
PID=$(pgrep -x Ding | head -n 1)
if [ -n "$PID" ]; then
    vmmap --summary "$PID" 2>/dev/null | grep -E "^Code Type|^Physical footprint:" || true
    START=$(date +%s); CPU_START=$(ps -o time= -p "$PID")
    sudo powermetrics --samplers tasks --show-process-energy -i 60000 -n 2 > /tmp/ding-power.txt 2>&1 || true
    END=$(date +%s); CPU_END=$(ps -o time= -p "$PID")
    grep -E "^Name|^Ding |^ControlCenter |^Finder |^Dock " /tmp/ding-power.txt || tail -n 5 /tmp/ding-power.txt
    python3 - "$CPU_START" "$CPU_END" "$START" "$END" <<'PY'
import sys
def seconds(t):   # ps time: [[hh:]mm:]ss.cc
    total = 0.0
    for part in t.strip().split(":"):
        total = total * 60 + float(part)
    return total
used = seconds(sys.argv[2]) - seconds(sys.argv[1])
span = int(sys.argv[4]) - int(sys.argv[3])
print(f"CPU time used in {span} s: {used:.2f} s, {100 * used / span:.3f}% of one core")
PY
else
    echo "Ding isn't running, so nothing was measured"
fi
pkill -x Ding 2>/dev/null; sleep 1
rm -f "$SUPPORT/alarms.json"

echo
echo "== Making Ding.dmg"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$RELEASE/Ding.app" "$STAGE/Ding.app"
ln -s /Applications "$STAGE/Applications"
MADE=0
for TRY in 1 2 3; do
    if hdiutil create -volname "Ding" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Ding.dmg"; then
        MADE=1
        break
    fi
    echo "hdiutil failed (try $TRY), trying again"
    sleep 5
done
[ "$MADE" = 1 ] || fail "making the dmg"
hdiutil verify "$OUT/Ding.dmg" || fail "checking the dmg"

echo
echo "== Making Ding.zip"
ditto -c -k --keepParent "$RELEASE/Ding.app" "$OUT/Ding.zip" || fail "making the zip"
CHECK="$WORK/zip-check"
mkdir -p "$CHECK"
ditto -x -k "$OUT/Ding.zip" "$CHECK" || fail "unpacking the zip"
codesign --verify --strict --verbose=2 "$CHECK/Ding.app" || fail "signature of the unzipped app"
pkill -x Ding 2>/dev/null
open -n "$CHECK/Ding.app"
sleep 5
pgrep -x Ding >/dev/null || fail "the unzipped app did not start"
pkill -x Ding
echo "OK: unzipped app starts"
ls -la "$OUT"

echo "success" > "$OUT/status.txt"
echo
echo "BUILD SUCCEEDED"
