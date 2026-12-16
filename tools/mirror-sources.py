#!/usr/bin/env python3
"""Copies other apps' AltStore sources into this repo with the old
top-level fields (version, downloadURL, size, versionDate) filled from
their newest version: GBox and ESign read only those and show «null»
otherwise. Run by .github/workflows/sources.yml."""
import json, os, urllib.request

MIRRORS = {
    "sources/aidoku.json": "https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json",
}
RAW = "https://raw.githubusercontent.com/shiniru02/AnimeLibApp/main"

for path, url in MIRRORS.items():
    with urllib.request.urlopen(url, timeout=30) as r:
        src = json.load(r)
    for app in src.get("apps", []):
        vs = app.get("versions") or []
        if not vs:
            continue
        v = vs[0]
        app["version"] = v.get("version")
        app["versionDate"] = v.get("date")
        app["versionDescription"] = v.get("localizedDescription", "")
        app["downloadURL"] = v.get("downloadURL")
        app["size"] = v.get("size")
        if v.get("buildVersion"):
            app["buildVersion"] = v["buildVersion"]
    src["sourceURL"] = f"{RAW}/{path}"
    src["identifier"] = src.get("identifier", path) + ".mirror"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(src, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(path, "→", [a.get("version") for a in src.get("apps", [])])
