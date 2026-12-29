"""Temporary: how many clicks on a switch in the open list get lost, in the version before and in this one."""
import json, os, subprocess, sys, time

here = os.path.dirname(os.path.abspath(__file__))
support = os.path.expanduser("~/Library/Application Support/Ding")
path = os.path.join(support, "alarms.json")
now = time.localtime().tm_hour * 60 + time.localtime().tm_min
where = None


def is_on():
    return json.load(open(path))[0]["isOn"]


def play(*steps):
    words = [f"{at}:{what}:{where[0]}:{where[1]}" for at, what in steps]
    subprocess.run([sys.executable, os.path.join(here, "click.py"), "timed", *words], stdout=subprocess.DEVNULL)


KINDS = {
    "click": ([(0, "move"), (0.1, "down"), (0.16, "up")], True),
    "tap": ([(0, "move"), (0.1, "down"), (0.1, "up")], True),
    "double click": ([(0, "move"), (0.1, "down"), (0.16, "up"), (0.26, "down"), (0.32, "up")], False),
}
for label, app in zip(sys.argv[1::2], sys.argv[2::2]):
    subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1)
    os.makedirs(support, exist_ok=True)
    json.dump([dict(id="7C7C7C7C-0000-4000-8000-000000000001", name="Only one", isOn=True, kind="once", fromMinute=540, untilMinute=1380,
                    every=15, everyUnit="minutes", timeMinute=(now + 60) % 1440, days=[1, 2, 3, 4, 5, 6, 7], sound="Glass", plays=1,
                    playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=False)], open(path, "w"))
    log = f"/tmp/stress-{label}.log"
    if os.path.exists(log): os.remove(log)
    subprocess.run(["open", "-n", os.path.abspath(app), "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log])
    time.sleep(5)
    for line in open("/tmp/stress-now.log") if os.path.exists("/tmp/stress-now.log") else []:
        if line.split()[1] == "switch": where = line.split()[2:4]
    for kind, (steps, flips) in KINDS.items():
        lost = []
        for number in range(40):
            before = is_on()
            play(*steps)
            time.sleep(0.6)
            if (is_on() != before) != flips: lost.append(number + 1)
        print(f"  {label}: {kind}: {len(lost)} of 40 went wrong {lost if lost else ''}", flush=True)
    subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1)
