#!/usr/bin/python3 -I
"""Edits the Cap project of record.sh: trims the wait before the demo opens and puts the window on a gradient
with a shadow. Every setting is replaced on each run, so it can run again after a change.

    edit.py <cap-cli> <project.cap>

Follows scripts/demo-edit.py of centipede.
"""
import json
import subprocess
import sys

LEAD_IN = 1.5  # seconds cut from the start: tour.sh waits 3 before its first key
TAIL = 0.5  # seconds cut from the end


def cap(cli, *args, stdin=None):
    out = subprocess.run([cli, *args], input=stdin, capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"edit: cap {' '.join(args[:2])} failed: {out.stderr.strip() or out.stdout.strip()}")
    return out.stdout


def main():
    cli, project = sys.argv[1], sys.argv[2]
    length = json.loads(cap(cli, "project", "inspect", project, "--json"))["sources"][0]["durationSeconds"]
    changes = {
        "set": {
            "timeline": {
                "segments": [{"recordingSegment": 0, "start": LEAD_IN, "end": length - TAIL, "timescale": 1}],
                "zoomSegments": [],
            },
            "background": {
                "source": {"type": "gradient", "from": [30, 41, 59], "to": [71, 85, 105], "angle": 135},
                "padding": 8,
                "rounding": 10,
                "roundingType": "rounded",
                "shadow": 60,
            },
        }
    }
    cap(cli, "project", "edit", project, "--stdin", "--json", stdin=json.dumps(changes))


main()
