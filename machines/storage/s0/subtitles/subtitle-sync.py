"""Check every external subtitle in the library against its video with LAPSE.

usage: subtitle-sync STATE_DIR THREADS ROOT...

A subtitle is checked once, and again only when the file changes. LAPSE
rewrites a subtitle only when it is certain of the correction; the file as it
was before is kept under STATE_DIR/originals, at the same path it had in the
library.
"""
import json
import os
import shutil
import subprocess
import sys
import time

VIDEO_EXTENSIONS = (".mkv", ".mp4", ".m4v", ".avi", ".mov", ".webm", ".ts", ".wmv")
SUBTITLE_EXTENSIONS = (".srt", ".ass", ".ssa", ".vtt")
# Shifts smaller than this are measuring noise; rewriting for them would walk
# a good file about.
MIN_SHIFT_MS = "250"


def video_for(subtitle, names):
    """The video a subtitle belongs to: "Film.en.hi.srt" goes with "Film.mkv"."""
    stem = os.path.splitext(os.path.basename(subtitle))[0]
    for _ in range(4):
        for extension in VIDEO_EXTENSIONS:
            if stem + extension in names:
                return os.path.join(os.path.dirname(subtitle), stem + extension)
        if "." not in stem:
            break
        stem = stem.rsplit(".", 1)[0]
    return None


def subtitles(roots):
    for root in roots:
        for directory, _, files in os.walk(root):
            names = set(files)
            for name in sorted(files):
                if not name.lower().endswith(SUBTITLE_EXTENSIONS):
                    continue
                # Generated from the audio itself (subtitle-generate), so in sync.
                if ".lapse-unsure." in name or ".subgen." in name:
                    continue
                path = os.path.join(directory, name)
                yield path, video_for(path, names)


def fingerprint(path):
    status = os.stat(path)
    return [status.st_mtime_ns, status.st_size]


def save(path, data):
    temporary = path + ".tmp"
    with open(temporary, "w") as handle:
        json.dump(data, handle)
    os.replace(temporary, path)


def run_lapse(video, subtitle, threads):
    process = subprocess.run(
        ["lapse", video, subtitle, "--json", "--no-sidecar",
         "--min-shift", MIN_SHIFT_MS, "--threads", threads],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    lines = process.stdout.strip().splitlines()
    try:
        result = json.loads(lines[-1])
    except (IndexError, ValueError):
        result = {"verdict": "error", "why": process.stderr.strip()[-300:]}
    result["exit"] = process.returncode
    return result


def main():
    state_dir, threads, roots = sys.argv[1], sys.argv[2], sys.argv[3:]
    state_path = os.path.join(state_dir, "state.json")
    try:
        with open(state_path) as handle:
            state = json.load(handle)
    except FileNotFoundError:
        state = {}

    counts = {}
    with open(os.path.join(state_dir, "results.jsonl"), "a") as results:
        for subtitle, video in subtitles(roots):
            try:
                before = fingerprint(subtitle)
            except FileNotFoundError:
                continue
            if state.get(subtitle, {}).get("file") == before:
                continue

            backup = subtitle + ".bak"
            had_backup = os.path.exists(backup)
            if video is None:
                result = {"verdict": "no-video"}
            else:
                result = run_lapse(video, subtitle, threads)

            changed = bool(result.get("written")) and not result.get("unchanged")
            if changed and not had_backup and os.path.exists(backup):
                kept = os.path.join(state_dir, "originals", backup[:-4].lstrip("/"))
                os.makedirs(os.path.dirname(kept), exist_ok=True)
                shutil.move(backup, kept)

            verdict = result.get("verdict", "error")
            outcome = "corrected" if changed else verdict
            counts[outcome] = counts.get(outcome, 0) + 1
            record = {
                "time": int(time.time()),
                "subtitle": subtitle,
                "outcome": outcome,
                "mode": result.get("mode"),
                "offsets": result.get("offsets"),
                "ratio": result.get("ratio"),
                "why": result.get("why"),
            }
            results.write(json.dumps(record) + "\n")
            results.flush()
            if changed or verdict not in ("solid", "no-video"):
                print(f"{outcome}: {subtitle} offsets={record['offsets']} "
                      f"ratio={record['ratio']} {record['why'] or ''}", flush=True)

            try:
                state[subtitle] = {"file": fingerprint(subtitle), "outcome": outcome}
            except FileNotFoundError:
                continue
            save(state_path, state)

    for path in [path for path in state if not os.path.exists(path)]:
        del state[path]
    save(state_path, state)
    print("checked: " + (", ".join(f"{n} {k}" for k, n in sorted(counts.items())) or "nothing new"))


main()
