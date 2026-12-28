#!/usr/bin/env python3
"""Writes source.json, an AltStore-format app source (GBox, ESign, SideStore,
AltStore read it), from the GitHub releases: the newest one first.
source-beta.json («AnimeLib Beta») has the test builds (pre-releases) too.
Run after `gh release create`, then commit and push both."""
import json, subprocess, sys, re

REPO = "shiniru02/AnimeLibApp"
RAW = f"https://raw.githubusercontent.com/{REPO}/main"

def gh(*args):
    return json.loads(subprocess.check_output(["gh", "api", *args]))

def numbers(v):
    return tuple(int(x) for x in re.findall(r"\d+", v))

def write(name, title, ident, beta):
    releases = [r for r in all_releases if not r["draft"] and (beta or not r["prerelease"])]
    versions = []
    for r in releases:
        ipa = next((a for a in r["assets"] if a["name"] == "AnimeLib.ipa"), None)
        if not ipa:
            continue
        body = r.get("body") or ""
        notes = body.split("Что нового:", 1)[-1].strip() if "Что нового:" in body else body.strip()
        if r["prerelease"]:
            notes = notes.split("Неподписанный .ipa", 1)[0].strip()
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
    # A test build 2.59.9 comes before 2.59, whatever the dates.
    if beta:
        versions.sort(key=lambda v: numbers(v["version"]), reverse=True)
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
        "name": title,
        "identifier": ident,
        "sourceURL": f"{RAW}/{name}",
        "website": f"https://github.com/{REPO}",
        "apps": [app],
        "news": [],
    }
    with open(name, "w", encoding="utf-8") as f:
        json.dump(source, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(name, "→", latest["version"])

all_releases = gh(f"repos/{REPO}/releases?per_page=30")
write("source.json", "AnimeLib", "io.github.shiniru02.animelib.source", beta=False)
write("source-beta.json", "AnimeLib Beta", "io.github.shiniru02.animelib.source.beta", beta=True)
