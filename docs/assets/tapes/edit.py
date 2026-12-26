#!/usr/bin/python3 -I
"""Edits the Cap project of record.sh: trims the wait before the demo opens, crops the picture to the popup with
a margin of the window around it, and puts it on a gradient with a shadow. Every setting is replaced on each run,
so it can run again after a change. Prints the size to export at: one pixel for each point of the screen.

    edit.py <cap-cli> <project.cap> <width>x<height>

The popup's size is in fractions of the window, as record.sh opened it. Follows scripts/demo-edit.py of
centipede.
"""
import json
import subprocess
import sys

LEAD_IN = 1.5  # seconds cut from the start: tour.sh waits 3 before its first key
TAIL = 0.5  # seconds cut from the end
SCALE = 2  # pixels for each point: a Retina screen
# Where the panes of a Rex window lie in it, in pixels at SCALE 2: the tabs above, a thin frame around
# (as the clips of things.rex measure it).
LEFT, TOP, RIGHT, BOTTOM = 16, 92, 16, 18
MARGIN = 56  # pixels of the window kept around the popup
PADDING = 4  # percent of background around the picture


def cap(cli, *args, stdin=None):
    out = subprocess.run([cli, *args], input=stdin, capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"edit: cap {' '.join(args[:2])} failed: {out.stderr.strip() or out.stdout.strip()}")
    return out.stdout


def even(n):
    return int(n) // 2 * 2


def main():
    cli, project, popup = sys.argv[1], sys.argv[2], sys.argv[3]
    pw, ph = (float(f) for f in popup.split("x"))
    source = json.loads(cap(cli, "project", "inspect", project, "--json"))["sources"][0]
    length, width, height = source["durationSeconds"], source["width"], source["height"]
    inner_w, inner_h = width - LEFT - RIGHT, height - TOP - BOTTOM
    x = LEFT + inner_w * (1 - pw) / 2 - MARGIN
    y = TOP + inner_h * (1 - ph) / 2 - MARGIN
    w = inner_w * pw + 2 * MARGIN
    h = inner_h * ph + 2 * MARGIN
    crop = {"position": {"x": even(max(0, x)), "y": even(max(0, y))}, "size": {"x": even(w), "y": even(h)}}
    changes = {
        "set": {
            "timeline": {
                "segments": [{"recordingSegment": 0, "start": LEAD_IN, "end": length - TAIL, "timescale": 1}],
                "zoomSegments": [],
            },
            "background": {
                "source": {"type": "gradient", "from": [30, 41, 59], "to": [71, 85, 105], "angle": 135},
                "crop": crop,
                "padding": PADDING,
                "rounding": 6,
                "roundingType": "rounded",
                "shadow": 50,
            },
        }
    }
    cap(cli, "project", "edit", project, "--stdin", "--json", stdin=json.dumps(changes))
    grow = 1 + 2 * PADDING / 100
    print(f"{even(w / SCALE * grow)}x{even(h / SCALE * grow)}")


main()
