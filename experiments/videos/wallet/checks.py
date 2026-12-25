#!/usr/bin/env python3
"""checks.py [--repo CHECKOUT] [--movies DIR]

Always: captions, reading speed, text overflow, evidence. --repo also compares code excerpts and
git facts with the source. --movies also probes and fully decodes the three MP4s.
"""
import argparse, json, pathlib, re, subprocess
from kit import FPS, H, W, font, wrap
from scenes import EXCERPTS, SHA, VIDEOS, eng, facts, prod

HERE = pathlib.Path(__file__).resolve().parent
p = argparse.ArgumentParser()
p.add_argument("--repo", type=pathlib.Path)
p.add_argument("--movies", type=pathlib.Path)
a = p.parse_args()
done = []


def check(name, ok, detail=""):
    if not ok:
        raise SystemExit(f"FAIL {name}: {detail}")
    done.append(name)
    print("ok  ", name, detail)


run = lambda *c: subprocess.run(c, check=True, capture_output=True, text=True).stdout
for name, v in VIDEOS.items():
    check(f"{name}: length 45-90 s", 45 <= v.seconds <= 90, f"{v.seconds} s")
    gaps = [x for x, y in zip(v.cues, v.cues[1:]) if x[1] != y[0]]
    check(f"{name}: captions cover every second", v.cues[0][0] == 0 and v.cues[-1][1] == v.seconds and not gaps, f"{len(v.cues)} cues")
    speed = max(len(s) / (e - b) for b, e, s in v.cues)
    check(f"{name}: reading speed", speed <= 17, f"fastest {speed:.1f} characters/s")
    check(f"{name}: captions fit two lines", all(len(wrap(s, font("sans", 25), 1120)) <= 2 for *_, s in v.cues))
    vtt = HERE / f"captions/{name}.vtt"
    check(f"{name}: sidecar matches picture", vtt.read_text(encoding="utf-8") == v.vtt())
    issues, blank, t = [], [], 0
    for i, (seconds, _, _) in enumerate(v.scenes, 1):
        if len(v.frame(t).crop((0, 0, W, 590)).getcolors(1 << 20)) < 2:
            blank.append(i)
        t += seconds
        v.frame(t - 1 / FPS, issues)
    check(f"{name}: no text outside its limits", not issues, "; ".join(issues))
    check(f"{name}: no scene opens on a blank page", not blank, str(blank or ""))

body = lambda s: (lambda r: (r["content"][0]["text"], r["isError"]))(prod[s]["response"]["result"])
check("product: locked, then saved, then locked again", body("locked") == body("revoked") == ("EnableAgentsInField", True) and body("panel") == ("Saved", False))
check("product: sign is unknown", body("sign") == ("UnknownTool", True) and not any("sign" in t["name"] for t in prod["tools"]["response"]["result"]["tools"]))
check("product: panel row", prod["cards"] == [["My ETH", "eth"]] and prod["navigate"] == "portfolio")
check("product: lease between 3 and 4 s", len(prod["lease_seconds"]) == 12 and all(2.9 <= x <= 4.1 for x in prod["lease_seconds"]), str(prod["lease_seconds"]))
k = eng["clicks"]
check("engineering: seven calls", [c["method"] for c in k[0]["calls"]] == ["eth_chainId", "eth_blockNumber", "eth_getBalance", "eth_call"] + ["eth_getLogs"] * 3)
check("engineering: 16-block overlap", all(y["from"] == x["to"] - 15 for x, y in zip(k, k[1:])), str([(c["from"], c["to"]) for c in k]))
check("engineering: moved payment appears once", [r[1] for r in k[0]["activity"]] == [4950, 4995] and [r[1] for r in k[1]["activity"]] == [4950, 4998])

if a.repo:
    git = lambda *c: run("git", "-C", str(a.repo), *c)
    check("repo: pinned commit", git("rev-parse", "HEAD").strip() == SHA == facts["field"]["sha"])
    for key, (path, line, want) in EXCERPTS.items():
        got = [s.strip() for s in (a.repo / path).read_text(encoding="utf-8").splitlines()[line - 1:line - 1 + len(want)]]
        check(f"repo: excerpt {key}", got == want, f"{path}:{line}")
    src = (a.repo / "src/ethereum.zig").read_text(encoding="utf-8").splitlines()
    for n, sql in ((157, "BEGIN IMMEDIATE"), (159, "DELETE FROM activity WHERE owner=? AND block BETWEEN ? AND ?"), (165, "INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,?)"), (173, "COMMIT")):
        check(f"repo: SQL at L{n}", sql in src[n - 1])
    view = (a.repo / "src/view.zig").read_text(encoding="utf-8").splitlines()
    check("repo: 350 ms tick, renewal every 4", "after(350, s, tick)" in view[133] and "ticks % 4" in view[150])
    readme = (a.repo / "README.md").read_text(encoding="utf-8").splitlines()
    check("repo: README quote", "Evaluate only with watch-only addresses. Do not deposit funds or use real keys." in readme[3])
    tags = dict(reversed(s.split(" ")) for s in git("for-each-ref", "--format=%(refname:short) %(creatordate:iso-strict)", "refs/tags").splitlines())
    dates = git("log", "--reverse", "--format=%cI").split()
    check("repo: commit and tag dates", [[d, tags.get(d, "")] for d in dates] == facts["field"]["commits"])

if a.movies:
    for name, v in VIDEOS.items():
        f = a.movies / f"{name}.mp4"
        info = json.loads(run("ffprobe", "-v", "error", "-count_frames", "-show_streams", "-show_format", "-of", "json", str(f)))
        s, = info["streams"]
        ok = (s["codec_type"], s["width"], s["height"], s["r_frame_rate"], int(s["nb_read_frames"])) == ("video", W, H, f"{FPS}/1", v.seconds * FPS)
        check(f"{name}.mp4: one silent {W}x{H} {FPS} fps stream", ok and abs(float(info["format"]["duration"]) - v.seconds) < 0.05, f"{info['format']['duration']} s, {s['nb_read_frames']} frames, {int(info['format']['size']) // 1024} KiB")
        err = subprocess.run(["ffmpeg", "-v", "error", "-threads", "1", "-i", str(f), "-f", "null", "-"], capture_output=True, text=True)
        check(f"{name}.mp4: decodes cleanly", err.returncode == 0 and not err.stderr, err.stderr)
print(len(done), "checks passed")
