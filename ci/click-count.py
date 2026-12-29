"""Temporary: clicks a switch in the open list hundreds of times. Says which clicks got lost, and whether the list
closed or Ding stopped meanwhile.    python3 click-count.py APP OUT ROUNDS"""
import json, os, subprocess, sys, time

app, out, rounds = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]), int(sys.argv[3])
here = os.path.dirname(os.path.abspath(__file__))
windows = os.path.abspath("work/windows")
support = os.path.expanduser("~/Library/Application Support/Ding")
path = os.path.join(support, "alarms.json")
log = "/tmp/clicks.log"
os.makedirs(out, exist_ok=True); os.makedirs(support, exist_ok=True)


def run(*words): return subprocess.run(words, capture_output=True, text=True).stdout.strip()
def is_on(): return json.load(open(path))[0]["isOn"]
def lines(): return open(log).read().splitlines() if os.path.exists(log) else []


x, y = int(run(windows, "width")) - 58, 121


def start(number):
    run("pkill", "-x", "Ding"); time.sleep(1)
    if os.path.exists(log): os.rename(log, f"{out}/ding-{number}.log")
    now = time.localtime().tm_hour * 60 + time.localtime().tm_min
    json.dump([dict(id="7C7C7C7C-0000-4000-8000-000000000001", name="Only one", isOn=True, kind="once", fromMinute=540, untilMinute=1380,
                    every=15, everyUnit="minutes", timeMinute=(now + 60) % 1440, days=[1, 2, 3, 4, 5, 6, 7], sound="Glass", plays=1,
                    playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=False)], open(path, "w"))
    run("open", "-n", app, "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log)
    time.sleep(5)
    if run(windows, "once") != "open":
        print("  The list didn't open. On screen:", run("bash", "-c", f"{windows} watch & sleep 1; kill %1"))
        sys.exit(1)
    return run("pgrep", "-x", "Ding")


KINDS = [
    ("click", [(0, "move"), (0.1, "down"), (0.16, "up")], 1, 30),
    ("tap", [(0, "move"), (0.1, "down"), (0.1, "up")], 1, 30),
    ("double click", [(0, "move"), (0.1, "down"), (0.16, "up"), (0.26, "down"), (0.32, "up")], 2, 100),
]
timeline = subprocess.Popen([windows, "watch"], stdout=open(f"{out}/timeline.txt", "w"))
starts, bad = 1, 0
pid = start(starts)
for turn in range(1, rounds + 1):
    for kind, steps, presses, count in KINDS:
        wrong, dropped = 0, 0
        for number in range(1, count + 1):
            before, seen = is_on(), len(lines())
            subprocess.run([sys.executable, os.path.join(here, "click.py"), "timed", *(f"{at}:{what}:{x}:{y}" for at, what in steps)],
                           stdout=subprocess.DEVNULL)
            time.sleep(0.6)
            new = lines()[seen:]
            downs, ups, flips = (sum(f" trace {what}" in line for line in new) for what in ("down", "up", "flip"))
            traced = any(" trace " in line for line in lines())
            problems = []
            if (is_on() != before) != (presses % 2 == 1): problems.append("the switch ended up wrong")
            if traced and (downs, flips) != (presses, presses): problems.append(f"{downs} presses and {flips} flips, not {presses}")
            if traced and ups != downs: dropped += 1
            gone = run("pgrep", "-x", "Ding") != pid
            closed = run(windows, "once") != "open"
            if gone: problems.append("DING STOPPED")
            elif closed: problems.append("THE LIST CLOSED")
            if problems:
                wrong += 1; bad += 1
                print(f"  {time.time():.1f} {kind} {number}: {', '.join(problems)} | {[line.split(' ', 1)[1] for line in new[-6:]]}", flush=True)
                run("screencapture", "-x", f"{out}/problem-{bad}.png")
            if gone or closed:
                starts += 1; pid = start(starts)
        print(f"round {turn}: {kind}: {wrong} of {count} went wrong; macOS kept the end of {dropped} to itself", flush=True)
run("pkill", "-x", "Ding"); time.sleep(1)
if os.path.exists(log): os.rename(log, f"{out}/ding-{starts}.log")
timeline.terminate()
print(f"{'OK' if not bad else 'PROBLEMS'}: {bad} went wrong, Ding was started {starts} time{'s' if starts > 1 else ''}")
sys.exit(1 if bad else 0)
