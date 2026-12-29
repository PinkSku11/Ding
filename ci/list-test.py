"""The open alarm list keeps itself in order: click the switches in it, and check where the rows go.

    python3 list-test.py path/to/Ding.app folder-for-screenshots

Exits with 1 if anything is off. Two films (list-off.mov, list-on.mov) show the rows sliding.
"""
import json
import os
import subprocess
import sys
import time

app, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
here = os.path.dirname(os.path.abspath(__file__))
support = os.path.expanduser("~/Library/Application Support/Ding")
alarms_file = os.path.join(support, "alarms.json")
log_file = "/tmp/ding-list.log"
problems = []


class Closed(Exception):
    """Something other than this test closed the open list."""


def later(minutes):
    """That many minutes from now, as minutes after midnight."""
    now = time.localtime()
    return (now.tm_hour * 60 + now.tm_min + minutes) % 1440


# Soonest ring first. The two Trades ring next at the same minute, and nothing rings during the test.
ALARMS = [
    dict(name="Trade 15", kind="repeating", fromMinute=later(20), untilMinute=later(400), every=15),
    dict(name="Trade 30", kind="repeating", fromMinute=later(20), untilMinute=later(400), every=30),
    dict(name="Sleep", kind="once", timeMinute=later(60)),
    dict(name="Wind down", kind="once", timeMinute=later(1380)),
]
SET_FOR = {a["name"]: a["timeMinute"] if a["kind"] == "once" else a["fromMinute"] for a in ALARMS}


def expected(off):
    """The order there should be: by next ring, then the ones that are off by the time they're set for."""
    names = [a["name"] for a in ALARMS]
    return [n for n in names if n not in off] + sorted((n for n in names if n in off), key=SET_FOR.get)


def start():
    subprocess.run(["pkill", "-x", "Ding"])
    time.sleep(1)
    full = []
    for number, alarm in enumerate(ALARMS):
        base = dict(id=f"7A7A7A7A-0000-4000-8000-00000000000{number + 1}", isOn=True, fromMinute=540, untilMinute=1380,
                    every=15, everyUnit="minutes", timeMinute=540, days=[1, 2, 3, 4, 5, 6, 7], sound="Glass", plays=1,
                    playUnit="times", volume=0.3, ringWhenMuted=False, keepAwake=False)
        base.update(alarm)
        full.append(base)
    os.makedirs(support, exist_ok=True)
    json.dump(full, open(alarms_file, "w"))
    if os.path.exists(log_file):
        os.remove(log_file)
    subprocess.run(["open", "-n", app, "--args", "-DingShow", "menu", "-DingDark", "YES", "-DingRingLog", log_file])
    for _ in range(40):
        time.sleep(0.5)
        places = [line.split()[2:4] for line in log_lines() if line.split()[1] == "switch"]
        if len(places) == len(ALARMS):
            return [(float(x), float(y)) for x, y in places]
    print("The list didn't open; the log says:", log_lines())
    sys.exit(1)


def log_lines():
    return open(log_file).read().splitlines() if os.path.exists(log_file) else []


def still_open():
    """The build machines close every open menu a few times after they start; then this test has to start over."""
    last = [step for step in (line.split(" ", 1)[1].split(" | ")[0] for line in log_lines())
            if step in ("list shown", "menu closed")][-1]
    if last == "menu closed":
        raise Closed


def list_place():
    """Where the open list is on screen."""
    script = ("ObjC.import('CoreGraphics');"
              "JSON.stringify(ObjC.deepUnwrap(ObjC.castRefToObject("
              "$.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID)))"
              ".filter(w => w.kCGWindowOwnerName == 'Ding' && w.kCGWindowLayer == 101).map(w => w.kCGWindowBounds))")
    found = subprocess.run(["osascript", "-l", "JavaScript", "-e", script], capture_output=True, text=True)
    frames = json.loads(found.stdout or "[]")
    if not frames:
        print("  No list on screen", found.stderr.strip())
        return None
    return ", ".join(f"{frames[0][key]:.0f}" for key in ("X", "Y", "Width", "Height"))


def orders():
    """Every order the list has shown: (when, names from the top down)."""
    found = []
    for line in log_lines():
        when, rest = line.split(" ", 1)
        if rest.startswith("list order | "):
            found.append((float(when), rest[len("list order | "):].split(", ")))
    return found


def play(*steps):
    """Steps like (0.1, "down", place); returns when each one happened."""
    words = [f"{at}:{what}:{place[0]}:{place[1]}" for at, what, place in steps]
    done = subprocess.run([sys.executable, os.path.join(here, "click.py"), "timed", *words],
                          capture_output=True, text=True).stdout
    return [float(line.split()[0]) for line in done.splitlines()]


def click(place, at=0.0):
    return (at, "move", place), (at + 0.1, "down", place), (at + 0.16, "up", place)


def glide_and_click(start, place):
    """The pointer goes there in small steps, like a hand moves it. An open menu doesn't notice in time when it
    jumps from one part of the menu to another, and then ignores the click."""
    steps = [(n * 0.02, "move", tuple(round(a + (b - a) * n / 15) for a, b in zip(start, place))) for n in range(16)]
    play(*steps, (0.4, "down", place), (0.46, "up", place))


def check_lit(what, want):
    """Which rows are lit up as under the pointer, going by the log."""
    still_open()
    lit = []
    for line in log_lines():
        words = line.split(" ", 3)
        if len(words) == 4 and words[1] == "highlight":
            lit = [n for n in lit if n != words[3]] + ([words[3]] if words[2] == "on" else [])
    print(f"  {'OK' if lit == want else 'FAIL'}: {what}: {', '.join(lit) or 'none'} lit up")
    if lit != want:
        problems.append(f"{what}: {lit} lit up, expected {want}")


def tap(place):
    """A tap on a trackpad: the button goes down and up in the same instant."""
    return (0, "move", place), (0.3, "down", place), (0.3, "up", place)


def shot(name):
    subprocess.run(["screencapture", "-x", os.path.join(out, name + ".png")])


def film(name, seconds=4):
    left, top = places[0][0] - 330, places[0][1] - 95
    width, height = 380, places[-1][1] - places[0][1] + 145
    path = os.path.join(out, name + ".mov")
    return subprocess.Popen(["screencapture", "-v", "-V", str(seconds), "-x", "-R",
                             f"{left:.0f},{top:.0f},{width:.0f},{height:.0f}", path],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def check(what, off, before):
    """The list's order and the saved switches, after `before` orders had been shown."""
    still_open()
    shown = orders()
    want = expected(off)
    saved_off = {a["name"] for a in json.load(open(alarms_file)) if not a["isOn"]}
    good = shown[-1][1] == want and saved_off == set(off)
    print(f"  {'OK' if good else 'FAIL'}: {what}: {' / '.join(shown[-1][1])}"
          f" ({len(shown) - before} move{'' if len(shown) - before == 1 else 's'})")
    if not good:
        problems.append(f"{what}: the list shows {shown[-1][1]}, expected {want}; "
                        f"switched off: {sorted(saved_off)}, expected {sorted(off)}")
    return shown


def accessibility(setting, on=None):
    """One of the Mac's accessibility settings; sets it if `on` is given. Returns what it was."""
    was = subprocess.run(["defaults", "read", "com.apple.universalaccess", setting], capture_output=True, text=True)
    if on is not None:
        subprocess.run(["defaults", "write", "com.apple.universalaccess", setting, "-bool", str(on).lower()])
    return was.stdout.strip() == "1"


# The build machines ask for less motion and transparency, and then rows jump to their places. Most Macs don't.
less_motion, less_transparency = accessibility("reduceMotion", False), accessibility("reduceTransparency", False)

def test():
    global places

    # Off: down to the bottom, there and then. On: back up.
    places = start()
    print("  The switches are at", places)
    shot("list-start")
    seen = len(orders())
    filming = film("list-off")
    time.sleep(1.5)
    play(*click(places[1]))
    time.sleep(1.2)
    check("Trade 30 off", ["Trade 30"], seen)
    check_lit("the row now under the pointer", ["Sleep"])
    shot("list-off")
    filming.wait()
    play((0, "move", (places[1][0] - 420, places[1][1])))   # away from the list
    time.sleep(0.5)
    check_lit("the pointer away from the list", [])
    shot("list-off-pointer-away")
    play((0, "move", places[2]))
    time.sleep(0.5)
    check_lit("the pointer on the third row", ["Wind down"])
    seen = len(orders())
    filming = film("list-on")
    time.sleep(1.5)
    play(*tap(places[3]))
    time.sleep(1.2)
    check("Trade 30 on again, with a tap", [], seen)
    shot("list-on")
    filming.wait()

    # A quick double click switches it off and on again: nothing moves.
    seen = len(orders())
    play(*click(places[1]), (0.28, "down", places[1]), (0.34, "up", places[1]))
    time.sleep(1.5)
    if len(check("Trade 30 off and on with a quick double click", [], seen)) != seen:
        problems.append("a quick double click moved the rows")

    # Pressing one switch and letting go on another switches neither.
    seen = len(orders())
    play((0, "move", places[0]), (0.1, "down", places[0]), (0.2, "drag", places[1]), (0.3, "up", places[1]))
    time.sleep(1.2)
    check("pressed on one switch, let go on the next", [], seen)

    # A second click while the rows slide doesn't switch the alarm that's arriving there.
    seen = len(orders())
    play(*click(places[0]), (0.66, "down", places[0]), (0.72, "up", places[0]))
    time.sleep(1.5)
    check("Trade 15 off, with a second click during the slide", ["Trade 15"], seen)
    shot("list-first-off")

    # Another switch pressed as the list is about to move: it waits, and that press counts too.
    places = start()
    seen = len(orders())
    times = play(*click(places[0]), (0.3, "move", places[2]), (0.4, "down", places[2]), (0.9, "up", places[2]))
    time.sleep(2)
    shown = check("Trade 15 off, then Sleep off with a slow press", ["Trade 15", "Sleep"], seen)
    if len(shown) > seen and shown[seen][0] < times[-1]:
        problems.append(f"the rows moved {times[-1] - shown[seen][0]:.2f} s before the press ended")
    shot("list-two-off")

    # A click on the rest of a row opens the alarm, a click on + a new one, and Escape comes back to the list,
    # in exactly the same place.
    places = start()
    first_place = list_place()
    pointer = places[2]
    for what, place in (("a row", (places[1][0] - 230, places[1][1])), ("+", (places[0][0], places[0][1] - 38))):
        still_open()
        before = len(log_lines())
        glide_and_click(pointer, place)
        pointer = place
        time.sleep(1.5)
        shot("list-opened-new" if what == "+" else "list-opened-alarm")
        subprocess.run([sys.executable, os.path.join(here, "click.py"), "key", "escape"], stdout=subprocess.DEVNULL)
        time.sleep(1.5)
        steps = [line.split(" ", 1)[1].split(" | ")[0] for line in log_lines()[before:]]
        steps = [step for step in steps if step in ("list shown", "editor done, back to the list")]
        place_now = list_place()
        good = steps == ["editor done, back to the list", "list shown"] and first_place and place_now == first_place
        print(f"  {'OK' if good else 'FAIL'}: a click on {what} opens the editor, Escape comes back: {' / '.join(steps)}"
              f" at {place_now}")
        if not good:
            problems.append(f"clicking {what} and pressing Escape: {steps}; the list was at {first_place}, now {place_now}")


for attempt in range(3):
    problems.clear()
    try:
        test()
        break
    except Closed:
        print("  Something on this machine closed the list; starting over")
        time.sleep(5)   # for a film that's still being recorded
else:
    problems.append("the list closed by itself three times")

subprocess.run(["pkill", "-x", "Ding"])
time.sleep(1)
os.remove(alarms_file)
accessibility("reduceMotion", less_motion)
accessibility("reduceTransparency", less_transparency)
for problem in problems:
    print("  -", problem)
sys.exit(1 if problems else 0)
