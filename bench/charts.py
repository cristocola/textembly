#!/usr/bin/env python3
"""Draws the benchmark figures and the GitHub preview image.

Usage: charts.py DIR   (reads DIR/benchmark.json and DIR/screenshot.png)

GitHub shows README images about 880 pixels wide, so the figures use large
type and little empty space to stay readable at that size.
"""
import json
import sys
import textwrap
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

DIR = Path(sys.argv[1])
DATA = json.loads((DIR / "benchmark.json").read_text())
OPEN = DATA["open"]
SIZES = list(OPEN["Textembly"])
ACCENT, OTHER, INK, MUTED, RULE = "#0f766e", "#c3cad3", "#16202a", "#5b6573", "#d5d9e0"
for family in ("Inter", "DejaVu Sans"):
    if any(family in f.name for f in font_manager.fontManager.ttflist):
        plt.rcParams["font.family"] = family
        break
plt.rcParams.update({"font.size": 14, "axes.edgecolor": RULE, "text.color": INK,
                     "axes.labelcolor": INK, "ytick.color": INK, "ytick.labelsize": 14})


def seconds_text(value):
    if value is None:
        return f"over {DATA['limit_seconds']} s"
    return f"{value * 1000:.0f} ms" if value < 1 else f"{value:.1f} s"


def mib_text(value):
    return f"{value:.0f} MiB" if value < 1024 else f"{value / 1024:.1f} GiB"


def seconds(editor, size):
    return OPEN[editor][size]["seconds"]


def bars(ax, names, values, text, title=None, labels=True, size=13.0):
    """Horizontal bars, first name on top, Textembly in the accent colour."""
    shown = [v or 0 for v in values]
    ax.barh(range(len(names)), shown, height=0.68,
            color=[ACCENT if n == "Textembly" else OTHER for n in names])
    ax.set_yticks(range(len(names)), names if labels else [""] * len(names))
    ax.invert_yaxis()
    top = max(shown) or 1
    ax.set_xlim(0, top * 1.5)
    ax.set_ylim(len(names) - 0.45, -0.55)
    for i, (name, value) in enumerate(zip(names, values)):
        mine = name == "Textembly"
        ax.text((value or 0) + top * 0.03, i, text(value), va="center", fontsize=size,
                color=ACCENT if mine else INK, fontweight="bold" if mine else "normal")
    for tick in ax.get_yticklabels():
        if tick.get_text() == "Textembly":
            tick.set_fontweight("bold")
            tick.set_color(ACCENT)
    if title:
        ax.set_title(title, loc="left", fontsize=15, fontweight="bold", pad=8)
    ax.tick_params(axis="y", length=0, pad=8)
    ax.set_xticks([])
    for side in ("top", "right", "bottom"):
        ax.spines[side].set_visible(False)


def heading(fig, title, result, note):
    """Title, the result in one line, then how it was measured. Returns the
    top of the plot area, 2.1 inches below the top edge."""
    height = fig.get_figheight()
    fig.text(0.02, 1 - 0.25 / height, title, fontsize=23, fontweight="bold", va="top")
    fig.text(0.02, 1 - 0.8 / height, result, fontsize=15.5, va="top")
    fig.text(0.02, 1 - 1.2 / height, note, fontsize=12.5, color=MUTED, va="top")
    return 1 - 2.1 / height


def footer(fig):
    versions = ", ".join(f"{k} {v}" for k, v in DATA["versions"].items())
    text = f"{DATA['cpu']}, Arch Linux container with Xvfb, {DATA['date']}. {versions}."
    fig.text(0.02, 0.012, textwrap.fill(text, int(fig.get_figwidth() * 13.5)),
             fontsize=10.5, color=MUTED, va="bottom", linespacing=1.35)


def open_time():
    order = sorted(OPEN, key=lambda e: seconds(e, "1 MB") or 1e9)
    nxt = min((e for e in OPEN if e != "Textembly"), key=lambda e: seconds(e, "10 MB") or 1e9)
    fig, axes = plt.subplots(2, 2, figsize=(10, 9.8), dpi=200)
    for ax, size in zip(axes.flat, SIZES):
        bars(ax, order, [seconds(e, size) for e in order], seconds_text, f"{size} file",
             labels=ax in axes[:, 0])
    top = heading(fig, "Time to open a file",
                  f"Textembly opens a 10 MB file in {seconds('Textembly', '10 MB') * 1000:.0f} ms. "
                  f"{nxt} is next with {seconds(nxt, '10 MB') * 1000:.0f} ms.",
                  f"From launch to the last drawing in the window. Median of {DATA['runs']} launches, "
                  f"or of {DATA['fast_runs']} where a launch takes less than {DATA['fast_seconds']} s.")
    footer(fig)
    fig.subplots_adjust(left=0.2, right=0.99, top=top, bottom=0.1, wspace=0.06, hspace=0.22)
    fig.savefig(DIR / "bench-open.png", facecolor="white")


def footprint():
    memory = {e: OPEN[e]["1 MB"]["memory_mib"] for e in OPEN}
    order = sorted(memory, key=lambda e: memory[e] or 1e9)
    others = [memory[e] for e in OPEN if e != "Textembly"]
    fig, axes = plt.subplots(1, 2, figsize=(10, 6.0), dpi=200)
    bars(axes[0], order, [memory[e] for e in order], mib_text, "Memory with a 1 MB file open")
    bars(axes[1], order, [DATA["disk_mib"][e] for e in order], mib_text,
         "Disk space with dependencies", labels=False)
    top = heading(fig, "Memory and disk space",
                  f"Textembly uses {memory['Textembly']:.0f} MiB of memory. "
                  f"The other editors use {min(others):.0f} to {max(others):.0f} MiB.",
                  "Memory is the proportional set size (PSS) of the editor's processes.")
    footer(fig)
    fig.subplots_adjust(left=0.2, right=0.99, top=top, bottom=0.15, wspace=0.06)
    fig.savefig(DIR / "bench-footprint.png", facecolor="white")


def preview():
    """1280 x 640, the size GitHub uses for a repository's social preview."""
    fig = plt.figure(figsize=(12.8, 6.4), dpi=100)
    size = "10 MB"
    fig.text(0.035, 0.955, "Textembly", fontsize=50, fontweight="bold", va="top")
    fig.text(0.037, 0.785, "A blazing fast text editor for Linux.\nIts file core is written in assembly.",
             fontsize=19, color=MUTED, va="top", linespacing=1.35)

    order = sorted(OPEN, key=lambda e: seconds(e, size) or 1e9)
    fig.text(0.037, 0.545, f"Time to open a {size} file", fontsize=17, fontweight="bold")
    ax = fig.add_axes([0.195, 0.045, 0.235, 0.47])
    bars(ax, order, [seconds(e, size) for e in order], seconds_text, size=14.5)
    ax.tick_params(axis="y", labelsize=14.5)

    shot = plt.imread(DIR / "screenshot.png")
    width = 0.537
    height = width * 1280 / 640 * shot.shape[0] / shot.shape[1]
    ax = fig.add_axes([0.985 - width, (1 - height) / 2, width, height])
    ax.imshow(shot, interpolation="lanczos")
    ax.set_xticks([])
    ax.set_yticks([])
    for spine in ax.spines.values():
        spine.set_edgecolor(RULE)
    fig.savefig(DIR / "social-preview.png", facecolor="white")


open_time()
footprint()
preview()
print("figures written to", DIR)
