#!/usr/bin/env python3
"""Takes the API answers the UI tests play back (App/Fixtures) and the
pages the unit tests read (Tests/Unit/Resources) from the real site.

Only public requests, without signing in. What says who asked or names the
site's users is taken out before saving (clean): the repository is public. Run it by hand on the Mac
when the site's answers change shape (the site refuses GitHub's servers
with 403, so it can't run in the workflow):

    python3 Tests/tools/fetch-fixtures.py OUT_DIR

The files land in OUT_DIR/App/Fixtures and OUT_DIR/Tests/Unit/Resources.
"""
import json
import os
import re
import sys
import urllib.parse
import urllib.request

API = "https://api.cdnlibs.org/api"
SITE = "https://animelib.org"
UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
      "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")
HEADERS = {"Accept": "application/json", "Site-Id": "5", "Origin": SITE,
           "Referer": SITE + "/", "User-Agent": UA}
TITLES = 6

out = sys.argv[1] if len(sys.argv) > 1 else "fixtures-out"
fixtures = os.path.join(out, "App", "Fixtures")
resources = os.path.join(out, "Tests", "Unit", "Resources")
os.makedirs(fixtures, exist_ok=True)
os.makedirs(resources, exist_ok=True)


def get(path, query=()):
    url = API + path
    if query:
        url += "?" + urllib.parse.urlencode(list(query))
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=30) as r:
        body = r.read()
    print(f"GET {path} {list(query)[:3]} -> {len(body)} bytes")
    return json.loads(body)


def clean(obj):
    """Without the asker's country ("meta") and the site's users (names, ids,
    pictures, last visits). Video addresses lead nowhere: the UI tests check
    the screens, not the network, the video servers or the Mac's sound."""
    if isinstance(obj, str):
        return re.sub(r"^(https?:)?//([\w.-]*\.)?kodik[\w.-]*/", "//kodik.example.invalid/", obj)
    if isinstance(obj, list):
        return [clean(x) for x in obj]
    if not isinstance(obj, dict):
        return obj
    out = {}
    for key, value in obj.items():
        if key == "user" and isinstance(value, dict):
            out[key] = {"id": 1, "username": "user", "avatar": {"filename": None, "url": None}}
        elif key == "user_id":
            out[key] = 1
        elif key == "videoServers" and isinstance(value, list):
            out[key] = [dict(v, url=f"https://video{i}.example.invalid/") for i, v in enumerate(value, 1)]
        elif key == "meta" and isinstance(value, dict):
            out[key] = {k: v for k, v in value.items() if k in ("current_page", "per_page", "has_next_page")}
        else:
            out[key] = clean(value)
    return out


def suits_all(item):
    """Not an 18+ title or collection."""
    age = ((item.get("ageRestriction") or {}).get("label") or "")
    return not item.get("adult") and not age.startswith(("18", "Rx", "RX"))


def clean_kodik(html):
    """Only the page's scripts, without the signatures made for this request,
    the check link and the comment with the asker's country."""
    scripts = re.findall(r"<script[^>]*>.*?</script>", html, re.S)
    body = "\n".join(x for x in scripts if "parseSkipButton(" in x or "var type" in x)
    body = re.sub(r"<!--.*?-->", "", body, flags=re.S)
    body = re.sub(r'(_sign":")[^"]*', r"\1removed", body)
    body = re.sub(r'(cdnCheckLink = ")[^"]*', r"\1", body)
    body = re.sub(r'(country\s*[=:]\s*")[^"]*', r"\1", body)
    body = re.sub(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", "0.0.0.0", body)
    return ("<!DOCTYPE html>\n<html>\n<!-- The scripts of a real Kodik page, signatures removed "
            "(Tests/tools/fetch-fixtures.py). -->\n<body>\n" + body + "\n</body>\n</html>\n")


def save(name, obj, folder=fixtures):
    obj = clean(obj)
    # Same name the app looks for: "api" + the path with "/" as "_".
    with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1)
        f.write("\n")


def fixture_name(path, anime_id=None):
    name = "api" + path.replace("/", "_")
    if anime_id:
        name += "_" + anime_id
    return name + ".json"


# The catalog (the feed's rows and search): the first few titles only, so
# every title on screen has its page and episodes saved too.
catalog_q = [("page", "1"), ("status[]", "1"), ("sort_by", "views"), ("sort_type", "desc"),
             ("fields[]", "rate_avg"), ("fields[]", "rate"), ("fields[]", "releaseDate")]
catalog = get("/anime", catalog_q)
catalog["data"] = [x for x in catalog["data"] if suits_all(x)][:TITLES]
catalog.pop("links", None)
catalog.pop("meta", None)
save(fixture_name("/anime"), catalog)
save("catalog.json", catalog, resources)

kodik_srcs = []
for item in catalog["data"]:
    slug = item.get("slug_url") or item.get("slug")
    fields = ["summary", "releaseDate", "background", "episodes_count", "otherNames", "teams", "genres"]
    save(fixture_name("/anime/" + slug), get("/anime/" + slug, [("fields[]", f) for f in fields]))
    episodes = get("/episodes", [("anime_id", slug)])
    save(fixture_name("/episodes", slug), episodes)
    eps = episodes.get("data") or []
    if eps:
        first = eps[0]["id"]
        episode = get(f"/episodes/{first}")
        save(fixture_name(f"/episodes/{first}"), episode)
        for p in (episode.get("data") or {}).get("players") or []:
            if (p.get("player") or "").lower() == "kodik" and p.get("src"):
                kodik_srcs.append(p["src"])

updates = get("/latest-updates", [("page", "1")])
if isinstance(updates.get("data"), list):
    updates["data"] = [x for x in updates["data"] if suits_all(x)][:10]
save(fixture_name("/latest-updates"), updates)

collections = get("/collections", [("page", "1")])
if isinstance(collections.get("data"), list):
    collections["data"] = [x for x in collections["data"] if suits_all(x)][:5]
save(fixture_name("/collections"), collections)
# The first one made of titles (there are collections of characters too).
first_collection = next((c["id"] for c in collections.get("data") or [] if c.get("type") == "titles"), None)
if first_collection:
    save(fixture_name(f"/collections/{first_collection}"), get(f"/collections/{first_collection}"))

save(fixture_name("/constants"), get("/constants", [("fields[]", "videoServers")]))

# A Kodik player page with its opening and ending marks, for the parser test.
kodik_saved = False
for src in kodik_srcs:
    url = "https:" + src if src.startswith("//") else src
    req = urllib.request.Request(url, headers={"Referer": SITE + "/", "User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            html = r.read().decode("utf-8", "replace")
    except Exception as e:  # noqa: BLE001
        print(f"Kodik {url[:60]}: {e}")
        continue
    # Every page has the call; without marks it is parseSkipButton("").
    marks = re.search(r'parseSkipButton\("([^"]+)"', html)
    if marks:
        with open(os.path.join(resources, "kodik-page.html"), "w", encoding="utf-8") as f:
            f.write(clean_kodik(html))
        print(f"Kodik page saved, marks {marks.group(1)}")
        kodik_saved = True
        break
if not kodik_saved:
    print(f"Kodik: no page with marks among {len(kodik_srcs)} players")

print("Files:", sorted(os.listdir(fixtures)), sorted(os.listdir(resources)))
