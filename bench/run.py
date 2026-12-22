#!/usr/bin/env python3
"""Times text editors opening one file, in a private Xvfb.

Usage: run.py TEXTEMBLY OUT_DIR
Writes OUT_DIR/benchmark.json and OUT_DIR/screenshot.png.

Each launch starts the editor as a new process that opens its own window.
It counts as open when the screen stops changing: from launch until the
last drawing bigger than a blinking cursor, followed by a second of quiet.
The X server reports every drawing through its DAMAGE extension, so this
works the same for every toolkit. Memory is the proportional set size (PSS)
of every process the launch started, so shared libraries are not counted
twice.
"""
import json
import os
import random
import re
import select
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from Xlib import X, display as xdisplay
from Xlib.ext import composite, damage

TEXTEMBLY = os.path.abspath(sys.argv[1])
OUT = Path(sys.argv[2])
SIZES = [("10 KB", 10_000), ("1 MB", 1_000_000), ("10 MB", 10_000_000), ("50 MB", 50_000_000)]
RUNS = 5
FAST = 0.3         # seconds; a median below this gets FAST_RUNS launches, because
FAST_RUNS = 25     # short times depend more on which processor core a launch gets
QUIET = 1.0        # seconds without drawing that count as done
LIMIT = 30         # seconds before a launch counts as not opened
MIN_AREA = 2000    # square pixels; less (a blinking cursor) is not drawing
if os.environ.get("BENCH_QUICK"):  # a short run to check the harness itself
    SIZES, RUNS, FAST_RUNS = SIZES[:2], 1, 2

EDITORS = {  # name: (command, packages, extra environment)
    "Textembly": ([TEXTEMBLY, "--"], ["fltk"], {}),
    "Kate": (["kate", "--new"], ["kate"], {"QT_QPA_PLATFORMTHEME": "kde"}),  # the Plasma theme
    "gedit": (["gedit", "--standalone"], ["gedit"], {}),
    "GNOME Text Editor": (["gnome-text-editor", "--standalone"], ["gnome-text-editor"], {}),
    "Mousepad": (["mousepad", "--disable-server"], ["mousepad"], {}),
    "Geany": (["geany", "--new-instance"], ["geany"], {}),
    "Emacs": (["emacs", "--eval", "(setq large-file-warning-threshold nil)"], ["emacs"], {}),
    "VS Code": (["code", "--no-sandbox", "--disable-gpu", "--new-window", "--disable-extensions",
                 "--skip-welcome", "--skip-release-notes"], ["code"], {}),
}
# Every editor gets a steady cursor: a blinking one redraws forever, and Kate
# repaints its whole text area on every blink.
SETTINGS = {
    ".config/kdeglobals": "[KDE]\nCursorBlinkRate=0\n",
    ".config/gtk-3.0/settings.ini": "[Settings]\ngtk-cursor-blink=false\n",
    ".config/gtk-4.0/settings.ini": "[Settings]\ngtk-cursor-blink=false\n",
    ".config/Code - OSS/User/settings.json": json.dumps({
        "editor.cursorBlinking": "solid", "window.restoreWindows": "none",
        "workbench.startupEditor": "none", "update.mode": "none",
        "telemetry.telemetryLevel": "off", "workbench.tips.enabled": False,
        "security.workspace.trust.enabled": False, "extensions.autoCheckUpdates": False}),
}


def log(*words):
    print(*words, flush=True)


# --- the X server and its drawing reports -------------------------------------

def start_x(width=2400, height=1500):
    read_end, write_end = os.pipe()
    server = subprocess.Popen(["Xvfb", "-displayfd", str(write_end), "-screen", "0",
                               f"{width}x{height}x24", "-nolisten", "tcp"],
                              pass_fds=[write_end], stderr=subprocess.DEVNULL)
    os.close(write_end)
    number = b""
    while not number.endswith(b"\n"):
        number += os.read(read_end, 16)
    os.close(read_end)
    return server, ":" + number.decode().strip()


class Screen:
    def __init__(self, name):
        self.d = xdisplay.Display(name)
        self.d.damage_query_version()
        self.root = self.d.screen().root
        # Let the server composite every window onto the screen itself, as a
        # compositing desktop does; then all drawing shows up as screen damage.
        self.root.composite_redirect_subwindows(composite.RedirectAutomatic)
        self.root.damage_create(damage.DamageReportRawRectangles)
        self.notify = self.d.extension_event.DamageNotify  # its event type number
        # A fresh Xvfb already has a window of its own; never count it.
        self.ignore = {w.id for w in self.root.query_tree().children}

    def drawn(self, timeout):
        """Waits up to timeout; the time of the last big drawing seen, or None."""
        last = None
        select.select([self.d], [], [], timeout)
        while self.d.pending_events():
            event = self.d.next_event()
            if event.type == self.notify and event.area.width * event.area.height >= MIN_AREA:
                last = time.monotonic()
        return last

    def drain(self):
        time.sleep(0.3)
        while self.drawn(0.05):
            pass

    def settle(self, start):
        """Seconds from start to the last big drawing, once the screen is quiet."""
        last = None
        while True:
            now = time.monotonic()
            if now - start > LIMIT:
                return None
            if last is not None and now - last >= QUIET:
                return last - start
            seen = self.drawn(0.01)
            if seen:
                last = seen

    def windows(self):
        """Visible top-level windows of a useful size, as a list."""
        found = []
        for window in self.root.query_tree().children:
            if window.id in self.ignore:
                continue
            try:
                if window.get_attributes().map_state != X.IsViewable:
                    continue
                geometry = window.get_geometry()
            except Exception:
                continue
            if geometry.width >= 200 and geometry.height >= 150:
                found.append(window)
        return found


# --- processes ----------------------------------------------------------------

def all_pids():
    return {int(name) for name in os.listdir("/proc") if name.isdigit()}


def descendants(roots):
    children = {}
    for pid in all_pids():
        try:
            fields = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
        except OSError:
            continue
        children.setdefault(int(fields[1]), []).append(pid)
    found, stack = set(), list(roots)
    while stack:
        pid = stack.pop()
        if pid not in found:
            found.add(pid)
            stack.extend(children.get(pid, []))
    return found


def pss_mib(pids):
    total = 0
    for pid in pids:
        try:
            for line in open(f"/proc/{pid}/smaps_rollup"):
                if line.startswith("Pss:"):
                    total += int(line.split()[1])
        except OSError:
            pass
    return total / 1024


class Session:
    """One launch: its own home, runtime folder and session bus."""

    def __init__(self, editor, home):
        self.folder = Path(tempfile.mkdtemp(prefix="run-"))
        self.home = self.folder / "home"
        shutil.copytree(home, self.home, symlinks=True)
        runtime = self.folder / "runtime"
        runtime.mkdir(mode=0o700)
        self.before = all_pids()
        self.env = {"PATH": os.environ["PATH"], "DISPLAY": os.environ["DISPLAY"],
                    "HOME": str(self.home), "XDG_RUNTIME_DIR": str(runtime), "LANG": "C.UTF-8",
                    "NO_AT_BRIDGE": "1", "GTK_A11Y": "none", "QT_LINUX_ACCESSIBILITY_ALWAYS_ON": "0"}
        self.env.update(EDITORS[editor][2] if editor in EDITORS else {})
        self.bus = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--nopidfile",
                                     "--print-address=1"], stdout=subprocess.PIPE, env=self.env)
        self.env["DBUS_SESSION_BUS_ADDRESS"] = self.bus.stdout.readline().decode().strip()
        self.launched = []

    def launch(self, command):
        process = subprocess.Popen(command, env=self.env, stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.launched.append(process)

    def memory(self):
        """Every process this launch started, minus the session bus and the
        services it launched. A launcher that hands off and exits (VS Code's)
        leaves its editor without a parent, so descendants alone miss it."""
        started = all_pids() - self.before
        return pss_mib(started - descendants([self.bus.pid]))

    def close(self):
        for pid in all_pids() - self.before:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        for process in self.launched + [self.bus]:
            process.wait()
        shutil.rmtree(self.folder, ignore_errors=True)


# --- test files ---------------------------------------------------------------

WORDS = ("the morning light comes in from the east window so the desk goes there and the "
         "long wall stays free for shelves a good tool disappears when you use it you open "
         "it you write you close it and nothing in between asks for attention river stone "
         "garden letter paper quiet coffee walk notes plan small fast plain").split()


def text_of_size(size, seed=1):
    rng = random.Random(seed)
    lines, total = [], 0
    while total < size:
        line = " ".join(rng.choice(WORDS) for _ in range(rng.randint(6, 16))).capitalize() + ".\n"
        lines.append(line)
        total += len(line)
    return "".join(lines)[:size].rsplit("\n", 1)[0] + "\n"


# --- the measurements -----------------------------------------------------------

def prepare_home(editor, root):
    home = root / editor.replace(" ", "-")
    for name, text in SETTINGS.items():
        (home / name).parent.mkdir(parents=True, exist_ok=True)
        (home / name).write_text(text)
    return home


def warm_up(screen, editor, command, home, path):
    """One unmeasured run, so libraries are cached and first-run setup is done."""
    session = Session(editor, home)
    session.env["HOME"] = str(home)  # let the first run write its setup into the template
    screen.drain()
    session.launch(command + [str(path)])
    screen.settle(time.monotonic())
    session.close()
    screen.drain()


def measure_open(screen, editor, command, home, path):
    times, memory, ok = [], [], True
    while len(times) < RUNS or len(times) < FAST_RUNS and statistics.median(times) < FAST:
        session = Session(editor, home)
        screen.drain()
        start = time.monotonic()
        session.launch(command + [str(path)])
        seconds = screen.settle(start)
        ok = seconds is not None and screen.windows()
        if ok:
            times.append(seconds)
            memory.append(session.memory())
        session.close()
        if not ok:
            break  # an editor that cannot open this file will not on a retry
    return {"runs": times, "failed": 0 if ok else 1,
            "seconds": statistics.median(times) if times else None,
            "memory_mib": statistics.median(memory) if memory else None}


def disk_mib():
    """Installed size of each editor with everything it depends on."""
    info = subprocess.run(["pacman", "-Qi"], capture_output=True, text=True, env={"LC_ALL": "C"}).stdout
    packages, provides = {}, {}
    units = {"B": 1 / 1024 ** 2, "KiB": 1 / 1024, "MiB": 1, "GiB": 1024}
    for block in info.strip().split("\n\n"):
        block = re.sub(r"\n\s+(?=\S)(?![^\n]*\s: )", " ", block)  # join wrapped lines
        fields = dict(re.findall(r"^(\S[^:]*?)\s*: (.*)$", block, re.M))
        name = fields["Name"]
        number, unit = fields["Installed Size"].split()
        depends = [] if fields["Depends On"] == "None" else fields["Depends On"].split()
        packages[name] = (float(number) * units[unit], [re.split(r"[<>=]", d)[0] for d in depends])
        for provided in ([] if fields["Provides"] == "None" else fields["Provides"].split()):
            provides[re.split(r"[<>=]", provided)[0]] = name
    sizes = {}
    for editor, (_, needed, _) in EDITORS.items():
        seen, stack = set(), list(needed)
        while stack:
            name = stack.pop()
            name = name if name in packages else provides.get(name)
            if name and name not in seen:
                seen.add(name)
                stack.extend(packages[name][1])
        sizes[editor] = sum(packages[name][0] for name in seen)
    sizes["Textembly"] += os.path.getsize(TEXTEMBLY) / 1024 ** 2
    return sizes


def version_of(editor, packages):
    if editor == "Textembly":
        return subprocess.run([TEXTEMBLY, "--version"], capture_output=True, text=True).stdout.split()[1]
    found = subprocess.run(["pacman", "-Q", packages[0]], capture_output=True, text=True).stdout.split()
    return found[1] if found else "?"


SAMPLE = """# Garden plan for spring

The raised beds get the most sun between 11 and 4, so the tomatoes and peppers go there. Lettuce and spinach move to the strip along the fence, where the shade keeps them cool through May.

Order this week:
  - 2 bags of compost
  - 6 tomato seedlings, San Marzano
  - a 15 m soaker hose for the long bed
  - about 20 wooden stakes

Watering is early in the morning, about 10 minutes per bed. Check the soil first. If it is damp 3 cm down, skip a day.

Notes from last year:
  - the beans by the east wall grew best
  - basil needs more water than the tomatoes
  - the hose timer stopped in July, so change its battery in June

Saturday: build the trellis and plant the first row of beans. Sunday: mulch the long bed with the straw from the shed.
"""


def screenshot(screen, folder):
    """Textembly at twice the normal scale in an 860 x 600 window."""
    path = folder / "garden.md"
    path.write_text(SAMPLE)
    session = Session("Textembly", folder / "shot-home")
    session.env["FLTK_SCALING_FACTOR"] = "2"
    screen.drain()
    session.launch([TEXTEMBLY, "--", str(path)])
    screen.settle(time.monotonic())
    window = screen.windows()[0]
    window.configure(width=1720, height=1200)
    screen.d.sync()
    screen.settle(time.monotonic())
    subprocess.run(["import", "-window", str(window.id), str(OUT / "screenshot.png")], check=True)
    session.close()


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    server, name = start_x()
    os.environ["DISPLAY"] = name
    screen = Screen(name)
    work = Path(tempfile.mkdtemp(prefix="bench-"))
    files = {}
    for label, size in SIZES:
        files[label] = work / f"text-{label.replace(' ', '')}.txt"
        files[label].write_text(text_of_size(size))
    homes = work / "homes"
    (work / "shot-home").mkdir()
    results = {"date": time.strftime("%Y-%m-%d"), "runs": RUNS, "fast_runs": FAST_RUNS,
               "fast_seconds": FAST, "quiet_seconds": QUIET, "limit_seconds": LIMIT,
               "cpu": " ".join(re.sub(r"\((R|TM)\)|\bCPU\b|@.*", "", next(
                   l.split(":", 1)[1] for l in open("/proc/cpuinfo") if l.startswith("model name"))).split()),
               "versions": {}, "open": {}, "disk_mib": {}}
    try:
        screenshot(screen, work)
        for editor, (command, packages, _) in EDITORS.items():
            results["versions"][editor] = version_of(editor, packages)
            home = prepare_home(editor, homes)
            warm_up(screen, editor, command, home, files[SIZES[0][0]])
            results["open"][editor] = {}
            for label, _ in SIZES:
                result = measure_open(screen, editor, command, home, files[label])
                results["open"][editor][label] = result
                log(f"{editor:18} {label:6} {result['seconds']} s, {result['memory_mib']} MiB, "
                    f"{result['failed']} failed")
            (OUT / "benchmark.json").write_text(json.dumps(results, indent=1))  # progress so far
        results["disk_mib"] = disk_mib()
        (OUT / "benchmark.json").write_text(json.dumps(results, indent=1))
        log("wrote", OUT / "benchmark.json")
    finally:
        server.terminate()
        shutil.rmtree(work, ignore_errors=True)


main()
