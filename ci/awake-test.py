"""Temporary: does macOS really stay awake from 30 minutes before the first ring until the last?    python3 awake-test.py APP"""
import json, os, subprocess, sys, time

app = os.path.abspath(sys.argv[1])
here = os.path.dirname(os.path.abspath(__file__))
support = os.path.expanduser("~/Library/Application Support/Ding")
path = os.path.join(support, "alarms.json")
log = "/tmp/awake.log"
os.makedirs(support, exist_ok=True)
problems = []


def held():
    """Whether macOS lists Ding among the programs that keep the Mac from sleeping."""
    said = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    return any("Ding keeps your Mac awake" in line and "PreventUserIdleSystemSleep" in line for line in said.splitlines())


def start(**changes):
    subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1)
    alarm = dict(id="7D7D7D7D-0000-4000-8000-000000000001", name="Awake", isOn=True, kind="once", fromMinute=540, untilMinute=1380,
                 every=1, everyUnit="minutes", timeMinute=600, days=[1, 2, 3, 4, 5, 6, 7], sound="Glass", plays=1,
                 playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=True)
    alarm.update(changes)
    json.dump([alarm], open(path, "w"))
    if os.path.exists(log): os.remove(log)
    subprocess.run(["open", "-n", app, "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log])
    time.sleep(4)


def clock(at): return time.strftime("%H:%M:%S", time.localtime(at))


def wait_for(state, until):
    while time.time() < until:
        if held() == state: return time.time()
        time.sleep(1)
    return None


def check(good, text):
    print(f"  {'OK' if good else 'FAIL'}: {text}", flush=True)
    if not good: problems.append(text)


# 1. An alarm that rings once, 31 to 32 minutes from now: awake from 30 minutes before.
now = time.time()
ring = (int(now // 60) + 32) * 60
local = time.localtime(ring)
start(kind="once", timeMinute=local.tm_hour * 60 + local.tm_min)
begins = ring - 30 * 60
print(f"  It rings at {clock(ring)}, so the Mac should stay awake from {clock(begins)}; now it's {clock(time.time())}")
early = [clock(time.time()) for _ in iter(lambda: time.time() < begins - 1, False) if held() or time.sleep(2)]
check(not early, f"until {clock(begins)} the Mac may sleep")
came = wait_for(True, begins + 60)
check(came is not None and came <= begins + 40, f"kept awake from {clock(came) if came else 'never'}")

# 2. Switched off in the open list: the Mac may sleep again, right away. On again: kept awake again.
x, y = next((float(l.split()[2]), float(l.split()[3])) for l in open(log) if l.split()[1] == "switch")
for wanted in (False, True):
    subprocess.run([sys.executable, os.path.join(here, "click.py"), "timed", f"0:move:{x}:{y}", f"0.1:down:{x}:{y}", f"0.16:up:{x}:{y}"], stdout=subprocess.DEVNULL)
    clicked = time.time()
    came = wait_for(wanted, clicked + 5)
    check(came is not None, f"switched {'on' if wanted else 'off'}: {'kept awake' if wanted else 'free to sleep'} "
                            f"{'after %.1f s' % (came - clicked) if came else 'never'}")

# 3. One that rings every minute, with its last ring a minute or two from now: awake until that ring.
last = (int(time.time() // 60) + 2) * 60
local = time.localtime(last)
end = local.tm_hour * 60 + local.tm_min
start(kind="repeating", fromMinute=max(0, end - 10), untilMinute=end)
check(held(), f"between its rings, kept awake (last ring {clock(last)}, now {clock(time.time())})")
gaps = [clock(time.time()) for _ in iter(lambda: time.time() < last - 1.5, False) if not held() or time.sleep(1)]
check(not gaps, "all the way to the last ring")
came = wait_for(False, last + 20)
check(came is not None and came >= last - 1, f"free to sleep again at {clock(came) if came else 'never'}")
subprocess.run(["pkill", "-x", "Ding"]); time.sleep(1); os.remove(path)
print(subprocess.run(["grep", " ring ", log], capture_output=True, text=True).stdout.strip())
sys.exit(1 if problems else 0)
