#!/bin/bash
# Temporary: only the list test, for quick runs on the try-list branch.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
mkdir -p out work
APP=work/Ding.app
case "$1" in
build)
    sw_vers; xcodebuild -version | head -n 2
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
        -module-name Ding -o "$APP/Contents/MacOS/Ding" Sources/*.swift || { echo failure > out/status.txt; exit 1; }
    cp Info.plist "$APP/Contents/Info.plist"; printf 'APPL????' > "$APP/Contents/PkgInfo"
    cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    codesign --force --sign - "$APP"
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" -o work/schedule-tests \
        Sources/Models.swift Sources/Schedule.swift Sources/Microphone.swift ci/tests/main.swift && TZ=Asia/Kolkata work/schedule-tests \
        || { echo failure > out/status.txt; exit 1; }
    ditto -c -k --keepParent "$APP" out/Ding-try.zip ;;
fetch)
    sw_vers
    git fetch -q --depth 1 origin try-list-26 && git show FETCH_HEAD:Ding-try.zip > work/app.zip && ditto -x -k work/app.zip work ;;
test)
    system_profiler SPDisplaysDataType 2>/dev/null | grep -i resolution
    defaults write com.shriya.Ding launchedBefore -bool true
    defaults write -g NSMenuEnableActionImages -bool NO
    git fetch -q --depth 1 origin build && git show FETCH_HEAD:Ding.zip > work/before.zip && mkdir -p work/before && ditto -x -k work/before.zip work/before
    python3 ci/list-test.py "$APP" out && echo success > out/status.txt || echo failure > out/status.txt
    for ROUND in 1 2 3; do python3 ci/stress-test.py now "$APP"; cp /tmp/stress-now.log out/stress-$ROUND.log; done
    python3 ci/click.py key escape >/dev/null; grep -q success out/status.txt; exit
    mkdir -p out/light && sed 's/"-DingDark", "YES", //' ci/list-test.py > ci/list-test-light.py
    echo "-- in light mode"; python3 ci/list-test-light.py "$APP" out/light || echo failure > out/status.txt
    if git fetch -q --depth 1 origin build && git show FETCH_HEAD:Ding.zip > work/before.zip; then
        mkdir -p work/before && ditto -x -k work/before.zip work/before
        python3 ci/tall-test.py out before work/before/Ding.app now "$APP"
    fi
    cp /tmp/ding-list.log out/ 2>/dev/null
    grep -q success out/status.txt ;;
publish)
    cp build.log out/ 2>/dev/null
    [ -f out/status.txt ] || echo failure > out/status.txt
    echo "$GITHUB_SHA" >> out/status.txt
    cd out && git init -q && git checkout -q -b "$RESULTS"
    git config user.name "github-actions[bot]"; git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
    git add -A && git commit -q -m "Results of ${GITHUB_SHA}"
    git push -q --force "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "$RESULTS" ;;
esac
