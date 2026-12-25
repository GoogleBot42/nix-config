"""Generate English subtitles with Subgen for recent videos Bazarr found none for.

usage: subtitle-generate [--dry-run] BAZARR_URL BAZARR_CONFIG SUBGEN_URL STATE_DIR WORK_DIR MIN_AGE_HOURS MAX_AGE_DAYS

Bazarr's wanted list says which videos lack an English subtitle. Only a video
file that is older than MIN_AGE_HOURS (so the subtitle providers had their
chance first) and younger than MAX_AGE_DAYS (so the backlog is left alone) is
transcribed. A video is tried once.

The result is written next to the video as "<video name>.subgen.en.srt". Bazarr
ignores a subtitle with an extra word in its name, so the video stays on its
wanted list and a provider subtitle is still fetched if one turns up; the
generated file is deleted once that happens. Jellyfin shows it as English with
the title "subgen".
"""
import json
import os
import subprocess
import sys
import time

import requests
import yaml

MIN_CUES = 5
MAX_ATTEMPTS = 3
SUBTITLE_EXTENSIONS = (".srt", ".ass", ".ssa", ".vtt")
# One request covers a whole film on the CPU.
ASR_TIMEOUT = 12 * 3600


def log(message):
    print(message, flush=True)


class Bazarr:
    def __init__(self, url, config_path):
        with open(config_path) as handle:
            key = yaml.safe_load(handle)["auth"]["apikey"]
        self.url = url.rstrip("/") + "/api/"
        self.session = requests.Session()
        self.session.headers["X-API-KEY"] = key

    def get(self, path, **params):
        response = self.session.get(self.url + path, params=params, timeout=120)
        response.raise_for_status()
        return response.json()["data"]

    def wanted(self, kind, id_field, lookup, lookup_param):
        """Videos missing a regular English subtitle, with their paths."""
        ids = [
            item[id_field]
            for item in self.get(f"{kind}/wanted", length=-1)
            if any(missing.get("code2") == "en" and not missing.get("forced")
                   for missing in item.get("missing_subtitles") or [])
        ]
        items = []
        for start in range(0, len(ids), 50):
            items += self.get(lookup, **{lookup_param: ids[start:start + 50]})
        return [item for item in items if item.get("path")]


def audio_track(path):
    """(position among the audio tracks, whether it is tagged English)."""
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries",
         "stream=index:stream_tags=language,title:stream_disposition=default,comment",
         "-of", "json", path],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=True, text=True)
    streams = json.loads(probe.stdout).get("streams", [])
    if not streams:
        return None

    def commentary(stream):
        title = stream.get("tags", {}).get("title", "").lower()
        return stream.get("disposition", {}).get("comment") or "commentary" in title

    usable = [(n, s) for n, s in enumerate(streams) if not commentary(s)] or list(enumerate(streams))
    for position, stream in usable:
        if stream.get("tags", {}).get("language", "").lower() in ("eng", "en"):
            return position, True
    for position, stream in usable:
        if stream.get("disposition", {}).get("default"):
            return position, False
    return usable[0][0], False


def transcribe(subgen, path, wav):
    """SRT text, or a reason no subtitle can be made for this file."""
    track = audio_track(path)
    if track is None:
        return None, "no audio track"
    position, english = track
    subprocess.run(
        ["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", path, "-map", f"0:a:{position}",
         "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wav],
        stdin=subprocess.DEVNULL, check=True)

    language = "en"
    if not english:
        with open(wav, "rb") as audio:
            response = requests.post(subgen + "/detect-language", params={"encode": "true"},
                                     files={"audio_file": audio}, timeout=1800)
        response.raise_for_status()
        language = response.json().get("language_code") or "und"
        if language == "und":
            return None, "spoken language not recognised"

    task = "transcribe" if language == "en" else "translate"
    log(f"  {task} from '{language}', audio track {position}")
    with open(wav, "rb") as audio:
        response = requests.post(
            subgen + "/asr",
            params={"task": task, "language": language, "output": "srt", "encode": "true",
                    "video_file": os.path.basename(path)},
            files={"audio_file": audio}, timeout=ASR_TIMEOUT)
    response.raise_for_status()
    srt = response.text
    if srt.count("-->") < MIN_CUES:
        return None, f"only {srt.count('-->')} lines heard"
    return srt, None


def generated_name(video):
    return os.path.splitext(video)[0] + ".subgen.en.srt"


def has_real_subtitle(video):
    """Whether an English subtitle other than the generated one sits next to the video."""
    directory, name = os.path.split(video)
    stem = os.path.splitext(name)[0].lower()
    for other in os.listdir(directory):
        root, extension = os.path.splitext(other.lower())
        if extension not in SUBTITLE_EXTENSIONS or not root.startswith(stem):
            continue
        tags = root[len(stem):].split(".")
        if "subgen" not in tags and (root == stem or "en" in tags or "eng" in tags):
            return True
    return False


def remove_superseded(state):
    """Delete generated subtitles whose video is gone or has a real subtitle now."""
    for video, entry in list(state.items()):
        if entry.get("result") != "written":
            continue
        generated = generated_name(video)
        if not os.path.exists(video):
            reason = "its video is gone"
        elif not os.path.exists(generated):
            reason = None
        elif has_real_subtitle(video):
            reason = "a provider subtitle arrived"
        else:
            continue
        if reason and os.path.exists(generated):
            os.remove(generated)
            log(f"removed {generated}: {reason}")
        if os.path.exists(video):
            entry["result"] = "superseded"
        else:
            del state[video]


def wait_for(subgen):
    for _ in range(60):
        try:
            requests.get(subgen + "/status", timeout=5).raise_for_status()
            return
        except requests.RequestException:
            time.sleep(5)
    raise SystemExit("Subgen did not come up")


def save(path, data):
    with open(path + ".tmp", "w") as handle:
        json.dump(data, handle)
    os.replace(path + ".tmp", path)


def main():
    arguments = sys.argv[1:]
    dry_run = arguments[:1] == ["--dry-run"]
    if dry_run:
        arguments = arguments[1:]
    bazarr_url, config, subgen, state_dir, work_dir, min_age_hours, max_age_days = arguments
    subgen = subgen.rstrip("/")
    bazarr = Bazarr(bazarr_url, config)

    state_path = os.path.join(state_dir, "state.json")
    try:
        with open(state_path) as handle:
            state = json.load(handle)
    except FileNotFoundError:
        state = {}

    if not dry_run:
        remove_superseded(state)
        save(state_path, state)

    now = time.time()
    newest = now - float(min_age_hours) * 3600
    oldest = now - float(max_age_days) * 86400
    wanted = bazarr.wanted("episodes", "sonarrEpisodeId", "episodes", "episodeid[]")
    wanted += bazarr.wanted("movies", "radarrId", "movies", "radarrid[]")
    candidates = []
    for item in wanted:
        try:
            modified = os.stat(item["path"]).st_mtime
        except OSError:
            continue
        entry = state.get(item["path"], {})
        done = entry.get("mtime") == modified and "result" in entry
        if oldest <= modified <= newest and not done and not os.path.exists(generated_name(item["path"])):
            candidates.append((modified, item))
    candidates.sort(key=lambda candidate: candidate[0])
    log(f"{len(wanted)} videos lack an English subtitle, {len(candidates)} of them are in the age window")
    if dry_run:
        for _, item in candidates:
            log(f"  would transcribe {item['path']}")
        return
    if not candidates:
        return

    wait_for(subgen)
    wav = os.path.join(work_dir, "audio.wav")
    failures = 0
    for modified, item in candidates:
        path = item["path"]
        log(path)
        try:
            started = time.time()
            srt, reason = transcribe(subgen, path, wav)
            if srt:
                target = generated_name(path)
                with open(target + ".tmp", "w") as handle:
                    handle.write(srt)
                os.replace(target + ".tmp", target)
                log(f"  {srt.count('-->')} lines in {time.time() - started:.0f} s, wrote {target}")
            else:
                log(f"  skipped: {reason}")
        except (requests.RequestException, subprocess.CalledProcessError, OSError) as error:
            # The next runs try again, up to MAX_ATTEMPTS.
            log(f"  failed: {error}")
            failures += 1
            entry = state.get(path, {})
            attempts = entry.get("attempts", 0) + 1 if entry.get("mtime") == modified else 1
            state[path] = {"mtime": modified, "attempts": attempts}
            if attempts >= MAX_ATTEMPTS:
                state[path]["result"] = f"gave up: {error}"
            save(state_path, state)
            continue
        finally:
            if os.path.exists(wav):
                os.remove(wav)
        state[path] = {"mtime": modified, "time": int(now), "result": "written" if srt else reason}
        save(state_path, state)

    if failures:
        raise SystemExit(f"{failures} of {len(candidates)} videos failed")


main()
