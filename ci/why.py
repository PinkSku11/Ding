"""Temporary: where does a click in the open list get lost?    python3 why.py APP OUT"""
import json, os, subprocess, sys, time

app, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
here = os.path.dirname(os.path.abspath(__file__))
windows = os.path.abspath("work/windows")
support = os.path.expanduser("~/Library/Application Support/Ding")
path = os.path.join(support, "alarms.json")
log = "/tmp/why.log"
os.makedirs(out, exist_ok=True); os.makedirs(support, exist_ok=True)


def run(*words): return subprocess.run(words, capture_output=True, text=True).stdout.strip()
def lines(): return open(log).read().splitlines() if os.path.exists(log) else []
def is_open(): return run(windows, "once") == "open"


x, y = int(run(windows, "width")) - 58, 121
starts = 0


def start():
    global starts
    starts += 1
    run("pkill", "-x", "Ding"); time.sleep(1)
    if os.path.exists(log): os.rename(log, f"{out}/ding-{starts}.log")
    now = time.localtime().tm_hour * 60 + time.localtime().tm_min
    alarms = [dict(id=f"7C7C7C7C-0000-4000-8000-00000000000{n}", name=f"Alarm {n}", isOn=True, kind="once", fromMinute=540, untilMinute=1380,
                   every=15, everyUnit="minutes", timeMinute=(now + 60 + n) % 1440, days=[1, 2, 3, 4, 5, 6, 7], sound="Glass", plays=1,
                   playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=False) for n in (1, 2, 3)]
    json.dump(alarms, open(path, "w"))
    run("open", "-n", app, "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log)
    time.sleep(5)
    if not is_open(): print("  the list didn't open"); sys.exit(1)


def play(steps, linger):
    done = subprocess.run([sys.executable, os.path.join(here, "click.py"), "timed", *(f"{at}:{what}:{px}:{py}" for at, what, px, py in steps)],
                          capture_output=True, text=True, env=dict(os.environ, LINGER=str(linger))).stdout
    return [f"{line.split()[0]} posted {line.split()[1]}" for line in done.splitlines()]


def story(posted, seen, since):
    """Everything that happened, in order: what was posted, what macOS saw, what reached Ding, and what it did."""
    seconds = [l for l in open(f"{out}/buttons.txt").read().splitlines() if float(l.split()[0]) >= since - 0.05]
    everything = sorted([(float(l.split(" ", 1)[0]), "test   " + l.split(" ", 1)[1]) for l in posted]
                        + [(float(l.split(" ", 1)[0]), "macOS  " + l.split(" ", 1)[1]) for l in seconds]
                        + [(float(l.split(" ", 1)[0]), "Ding   " + l.split(" ", 1)[1]) for l in seen])
    for at, what in everything[:70]: print(f"      {at - since:7.3f}  {what}")
    if len(everything) > 70: print(f"      ... and {len(everything) - 70} more")


buttons = subprocess.Popen([windows, "buttons"], stdout=open(f"{out}/buttons.txt", "w"))
time.sleep(1)
print("  " + open(f"{out}/buttons.txt").read().strip())
start()

# 1. Double clicks, posted by a program that quits at once, or one that stays half a second.
lost, told = {0: 0, 0.5: 0}, 0
for block in range(6):
    linger = 0 if block % 2 == 0 else 0.5
    for number in range(50):
        if not is_open(): print("  (the machine closed the list)"); start()
        seen, since = len(lines()), time.time()
        posted = play([(0, "move", x, y), (0.1, "down", x, y), (0.16, "up", x, y), (0.26, "down", x, y), (0.32, "up", x, y)], linger)
        time.sleep(0.8 - linger)
        new = lines()[seen:]
        ups, flips = sum(" trace up" in l for l in new), sum(" trace flip" in l for l in new)
        if (ups, flips) != (2, 2) and is_open():
            lost[linger] += 1
            print(f"  double click, the program {'quits at once' if linger == 0 else 'stays'}: {ups} ends and {flips} flips arrived, not 2")
            if told < 6: story(posted, new, since); told += 1
            play([(0, "move", x, y - 60)], 0.5); time.sleep(0.3)
for linger, count in lost.items():
    print(f"DOUBLE CLICKS, the program {'quits at once' if linger == 0 else 'stays half a second'}: {count} of 150 lost something", flush=True)

run("pkill", "-x", "Ding"); time.sleep(1)
buttons.terminate()
if os.path.exists(log): os.rename(log, f"{out}/ding-last.log")
