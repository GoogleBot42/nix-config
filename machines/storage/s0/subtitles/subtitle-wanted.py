"""Write the paths of the videos Bazarr lacks an English subtitle for.

usage: subtitle-wanted BAZARR_URL BAZARR_CONFIG OUTPUT

This is the only subtitle job that talks to Bazarr and holds its API key. It
opens no media file; subtitle-generate works from the list it leaves.
"""
import json
import os
import sys

import requests
import yaml


def main():
    url, config, output = sys.argv[1:]
    with open(config) as handle:
        key = yaml.safe_load(handle)["auth"]["apikey"]
    session = requests.Session()
    session.headers["X-API-KEY"] = key

    def get(path, **params):
        response = session.get(url.rstrip("/") + "/api/" + path, params=params, timeout=120)
        response.raise_for_status()
        return response.json()["data"]

    paths = []
    for kind, id_field, id_param in (("episodes", "sonarrEpisodeId", "episodeid[]"),
                                     ("movies", "radarrId", "radarrid[]")):
        ids = [
            item[id_field]
            for item in get(f"{kind}/wanted", length=-1)
            if any(missing.get("code2") == "en" and not missing.get("forced")
                   for missing in item.get("missing_subtitles") or [])
        ]
        for start in range(0, len(ids), 50):
            for item in get(kind, **{id_param: ids[start:start + 50]}):
                if item.get("path"):
                    paths.append(item["path"])

    with open(output + ".tmp", "w") as handle:
        json.dump(paths, handle)
    os.replace(output + ".tmp", output)
    print(f"{len(paths)} videos lack an English subtitle")


main()
