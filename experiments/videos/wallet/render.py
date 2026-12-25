#!/usr/bin/env python3
"""render.py [state|product|engineering|all] [--out DIR] [--stills] [--captions]

Default writes DIR/<name>.mp4 and captions/<name>.vtt. --captions writes only the VTT files.
--stills writes one PNG per scene instead of video.
"""
import argparse, pathlib
from scenes import VIDEOS

here = pathlib.Path(__file__).resolve().parent
p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("which", nargs="?", default="all", choices=[*VIDEOS, "all"])
p.add_argument("--out", type=pathlib.Path, default=here / "out")
p.add_argument("--stills", action="store_true")
p.add_argument("--captions", action="store_true")
a = p.parse_args()
a.out.mkdir(parents=True, exist_ok=True)
(here / "captions").mkdir(exist_ok=True)
for name, video in VIDEOS.items():
    if a.which not in (name, "all"):
        continue
    (here / f"captions/{name}.vtt").write_text(video.vtt(), encoding="utf-8")
    if a.stills:
        t = 0
        for i, (seconds, _, _) in enumerate(video.scenes, 1):
            t += seconds
            video.frame(t - 1 / 24).save(a.out / f"{name}-{i}.png")
    elif not a.captions:
        video.render(a.out / f"{name}.mp4")
        print(a.out / f"{name}.mp4", f"{video.seconds} s")
