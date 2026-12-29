"""Temporary: a list taller than the screen, in the version before and in this one."""
import json, os, subprocess, sys, time

out = os.path.abspath(sys.argv[1])
here = os.path.dirname(os.path.abspath(__file__))
support = os.path.expanduser("~/Library/Application Support/Ding")
now = time.localtime().tm_hour * 60 + time.localtime().tm_min


def click(*words):
    print("   ", subprocess.run([sys.executable, os.path.join(here, "click.py"), *map(str, words)], capture_output=True, text=True).stdout.strip())


for label, app in zip(sys.argv[2::2], sys.argv[3::2]):
    subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1)
    os.makedirs(support, exist_ok=True)
    json.dump([dict(id=f"7B7B7B7B-0000-4000-8000-0000000000{n:02d}", name=f"Alarm {n}", isOn=True, kind="once", fromMinute=540,
                    untilMinute=1380, every=15, everyUnit="minutes", timeMinute=(now + 30 + n) % 1440, days=[1, 2, 3, 4, 5, 6, 7],
                    sound="Glass", plays=1, playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=False)
               for n in range(1, 31)], open(os.path.join(support, "alarms.json"), "w"))
    log = f"/tmp/tall-{label}.log"
    subprocess.run(["open", "-n", os.path.abspath(app), "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log])
    time.sleep(5)
    size = subprocess.run("system_profiler SPDisplaysDataType | grep -i resolution", shell=True, capture_output=True, text=True).stdout
    width, height = [int(w) for w in size.replace("x", " ").split() if w.isdigit()][:2] if size.strip() else (1024, 768)
    x = width - 220 if width > 1100 else 800
    shot = lambda name: subprocess.run(["screencapture", "-x", os.path.join(out, f"tall-{label}-{name}.png")])
    shot("1-open")
    click("scroll", x, 400, -15); time.sleep(1); shot("2-scrolled")
    click("scroll", x, 400, -80); time.sleep(1); shot("3-end")
    click("scroll", x, 400, 120); time.sleep(1); shot("4-top-again")
    click("move", x, height - 8); time.sleep(3); shot("5-arrow")
    subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1)
    os.remove(os.path.join(support, "alarms.json"))
