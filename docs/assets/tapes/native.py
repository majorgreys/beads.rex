#!/usr/bin/env python3
"""Render a new capture of the Rex tour at 2×, then assemble a lossless WebP and a high-quality MP4."""
import json
from pathlib import Path
import subprocess
import sys

WIDTH, HEIGHT = 1056, 486
SCALE = 2
# CSS variables come from Rex's HTML capture. Keep the viewer's cell styles, using a high-contrast light palette.
STYLE = """
:root {
  --vt-palette-0:#172431; --vt-palette-1:#ad241c; --vt-palette-2:#287343;
  --vt-palette-3:#885619; --vt-palette-4:#1754a3; --vt-palette-5:#7d3c91;
  --vt-palette-6:#236a73; --vt-palette-7:#c0c8cf; --vt-palette-8:#586576;
  --vt-palette-9:#c83d38; --vt-palette-10:#378c55; --vt-palette-11:#955d18;
  --vt-palette-12:#1c66bd; --vt-palette-13:#9349a8; --vt-palette-14:#2b808a;
  --vt-palette-15:#fff; --vt-default-fg:#182330; --vt-default-bg:#fff;
}
* { box-sizing: border-box; }
body { margin: 0; height: 100vh; display: grid; place-items: center;
       color: var(--vt-default-fg); background: #283441; }
main { overflow: hidden; border: 1px solid #576574; border-radius: 11px;
       background: white; box-shadow: 0 12px 28px #080f1990; }
header { font: 600 13px -apple-system, sans-serif; padding: 8px 12px;
         background:#eef1f4; border-bottom: 1px solid #d5dce3; color: #49586b; }
section { position: relative; padding: 10px 12px 8px; font: 14px/17px Menlo, monospace; }
.click { position: absolute; width: 12px; height: 12px; border: 2px solid #1754a3;
         border-radius: 50%; box-shadow: 0 0 0 1px #ffffff; transform: translate(-50%, -50%); }
section > div { font-family: Menlo, monospace !important; }
/* The headless Rex server resolves these two theme-dependent cells as dark. Match the light palette above. */
section [style*="background-color: rgb(40, 48, 64)"] { background-color: #e8eef8 !important; }
section [style*="background-color: rgb(38, 38, 38)"] { background-color: #f2f2f2 !important; }
"""


def run(args, cwd):
    subprocess.run([str(arg) for arg in args], cwd=cwd, check=True)


def main():
    shots, out = (Path(arg).resolve() for arg in sys.argv[1:])
    times = []
    for line in (shots / "timeline.tsv").read_text().splitlines():
        name, seconds, *extra = line.split("\t")
        click = tuple(map(int, extra[0].split(","))) if extra and extra[0] else ()
        times.append((name, float(seconds), click))
    if not times:
        raise SystemExit("no Rex frames were captured")
    out.mkdir(parents=True, exist_ok=True)
    # Use a private directory rather than creating browser traces or results in the checkout.
    session = "beads-tape-" + shots.parent.name.rsplit(".", 1)[-1].lower()
    jobs = []
    for name, _, click in times:
        capture = (shots / f"{name}.html").read_text().strip()
        shell = shots / f"frame-{name}.html"
        cue = ""
        if click:
            x, y = click
            left = "6px" if x < 0 else f"calc(12px + {x + .5}ch)"
            cue = (f'<span class="click" aria-hidden="true" style="left:{left};'
                   f'top:{10 + (y + .5) * 17}px"></span>')
        shell.write_text(f'<!doctype html><meta charset="utf-8"><style>{STYLE}</style>'
                         f'<main><header>Beads Demo</header><section>{capture}{cue}</section></main>')
        jobs.append([shell.as_uri(), str(shots / f"{name}.png")])
    script = shots / "rasterize.js"
    script.write_text(f"""async page => {{
  const context = await page.context().browser().newContext({{
    viewport: {{width: {WIDTH}, height: {HEIGHT}}}, deviceScaleFactor: {SCALE}
  }});
  const scene = await context.newPage();
  try {{
    for (const [url, path] of {json.dumps(jobs)}) {{
      await scene.goto(url);
      await scene.evaluate(() => document.fonts.ready);
      await scene.screenshot({{path, animations: 'disabled'}});
    }}
  }} finally {{ await context.close(); }}
}}""")
    cli = ["playwright-cli", f"-s={session}"]
    run([*cli, "open", "about:blank"], shots)
    try:
        trace = shots / "browser.log"
        with trace.open("w") as log:
            result = subprocess.run([*cli, "run-code", f"--filename={script}"], cwd=shots, stdout=log, stderr=log)
        if result.returncode != 0 or not all(Path(path).is_file() for _, path in jobs):
            raise SystemExit(f"could not rasterize all Rex frames; see {trace}")
    finally:
        run([*cli, "close"], shots)

    concat = shots / "frames.txt"
    concat.write_text("ffconcat version 1.0\n" + "".join(
        f"file '{name}.png'\nduration {seconds:.4f}\n" for name, seconds, _ in times)
        + f"file '{times[-1][0]}.png'\n")
    duration = sum(seconds for _, seconds, _ in times)
    mp4 = out / "beads-light.mp4"
    run(["ffmpeg", "-y", "-v", "error", "-f", "concat", "-i", concat, "-t", f"{duration:.4f}",
         "-vf", "fps=24,format=yuv420p", "-c:v", "libx264", "-crf", "12", "-movflags", "+faststart", mp4], shots)
    webp = out / "beads-light.webp"
    mux = ["webpmux"]
    for name, seconds, _ in times:
        run(["cwebp", "-quiet", "-lossless", "-z", "4", f"{name}.png", "-o", f"{name}.webp"], shots)
        mux.extend(["-frame", f"{name}.webp", f"+{round(seconds * 1000)}+0+0+0-b"])
    run([*mux, "-loop", "0", "-o", webp], shots)
    print(f"{duration:.2f} s · {WIDTH * SCALE}×{HEIGHT * SCALE}\n{mp4}\n{webp}")


if __name__ == "__main__":
    main()
