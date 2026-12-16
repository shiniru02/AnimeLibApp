#!/usr/bin/env python3
"""Writes source.json, an AltStore-format app source (GBox, ESign, SideStore,
AltStore read it), from the GitHub releases: the newest one first.
Run after `gh release create`, then commit and push source.json."""
import json, subprocess, sys, re

REPO = "shiniru02/AnimeLibApp"
RAW = f"https://raw.githubusercontent.com/{REPO}/main"

def gh(*args):
    return json.loads(subprocess.check_output(["gh", "api", *args]))

releases = [r for r in gh(f"repos/{REPO}/releases?per_page=30") if not r["draft"] and not r["prerelease"]]
versions = []
for r in releases:
    ipa = next((a for a in r["assets"] if a["name"] == "AnimeLib.ipa"), None)
    if not ipa:
        continue
    body = r.get("body") or ""
    notes = body.split("Что нового:", 1)[-1].strip() if "Что нового:" in body else body.strip()
    versions.append({
        "version": r["tag_name"].lstrip("v"),
        "date": r["published_at"],
        "localizedDescription": notes,
        "downloadURL": ipa["browser_download_url"],
        "size": ipa["size"],
        "minOSVersion": "18.0",
    })
if not versions:
    sys.exit("no releases with AnimeLib.ipa")
latest = versions[0]
app = {
    "name": "AnimeLib",
    "bundleIdentifier": "io.github.shiniru02.animelib",
    "developerName": "shiniru02",
    "subtitle": "Неофициальный клиент AnimeLib",
    "localizedDescription": "Неофициальный клиент AnimeLib: лента, библиотека, плеер с пропуском опенингов, умное воспроизведение, загрузки.",
    "iconURL": f"{RAW}/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png",
    "tintColor": "8B5CF6",
    "category": "entertainment",
    # Older readers (GBox, ESign) take the top-level fields.
    "version": latest["version"],
    "versionDate": latest["date"],
    "versionDescription": latest["localizedDescription"],
    "downloadURL": latest["downloadURL"],
    "size": latest["size"],
    "versions": versions,
}
source = {
    "name": "AnimeLib",
    "identifier": "io.github.shiniru02.animelib.source",
    "sourceURL": f"{RAW}/source.json",
    "website": f"https://github.com/{REPO}",
    "apps": [app],
    "news": [],
}
with open("source.json", "w", encoding="utf-8") as f:
    json.dump(source, f, ensure_ascii=False, indent=2)
    f.write("\n")
print("source.json →", latest["version"])
