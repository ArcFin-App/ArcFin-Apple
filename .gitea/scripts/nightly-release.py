# SPDX-License-Identifier: AGPL-3.0-or-later
"""Publishes the Gitea pre-release for tonight's tag, then removes nightlies past the last KEEP.

One release covers every platform that uploaded. A build that goes to the App Store is made a
full release by hand, which keeps it: only pre-releases of this scheme's tags (and the older
nightly-<date> ones) are removed. A release that's already there is left as it is, so a run
can be repeated.
"""

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

API = os.environ["API"]
REPO = f"{os.environ['SERVER_URL']}/{os.environ['REPOSITORY']}"
VERSION, BUILD, SHA, TAG = os.environ["VERSION"], os.environ["BUILD"], os.environ["SHA"], os.environ["TAG"]
PREVIOUS = os.environ.get("PREVIOUS", "")
UPLOADED = os.environ["UPLOADED"].split()
TITLES = {"iOS": "iOS & iPadOS", "macOS": "macOS", "tvOS": "tvOS"}
BADGES = {"iOS": "iOS%20%7C%20iPadOS", "macOS": "macOS", "tvOS": "tvOS"}
PRUNED = ("v", "nightly-")
# Commit subjects are <type>(scope): message (CONTRIBUTING.md › Commit messages).
COMMIT = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[a-z0-9-]+)\))?!?: (?P<message>.+)$")
SECTIONS = {"feat": "New", "perf": "Improved", "fix": "Fixed"}
UNDER_THE_HOOD = {"refactor", "style", "test", "docs", "build", "ci", "chore"}
SCOPES = {"ios": "iPhone & iPad", "mac": "Mac", "tv": "Apple TV", "watch": "Apple Watch", "carplay": "CarPlay",
          "livetv": "Live TV", "seerr": "Seerr", "listenbrainz": "ListenBrainz", "ci": "CI"}


def call(method: str, path: str, body: dict | None = None):
    request = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": f"token {os.environ['TOKEN']}",
                                              "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            text = response.read()
            return json.loads(text) if text else None
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:300]
        sys.exit(f"::error::{method} {path}: {error.code} {detail}")


def exists(path: str) -> bool:
    request = urllib.request.Request(API + path, headers={"Authorization": f"token {os.environ['TOKEN']}"})
    try:
        urllib.request.urlopen(request, timeout=60).close()
        return True
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return False
        raise


def entry(subject: str, sha: str) -> tuple[str, str]:
    """The section a commit goes in, and its line: "- **Scope:** Message (sha)"."""
    match = COMMIT.match(subject)
    if not match or match["type"] not in SECTIONS.keys() | UNDER_THE_HOOD:
        return "Other changes", f"- {subject} ({sha})"
    message = match["message"][:1].upper() + match["message"][1:]
    scope = match["scope"]
    if scope:
        message = f"**{SCOPES.get(scope, scope.replace('-', ' ').capitalize())}:** {message}"
    return SECTIONS.get(match["type"], "Under the hood"), f"- {message} ({sha})"


def changes() -> list[str]:
    """The changes, under New, Improved and Fixed, then older-style commits, with the ones
    testers won't notice folded away at the end."""
    sections: dict[str, list[str]] = {}
    with open(os.environ["CHANGES"], encoding="utf-8") as log:
        for line in log:
            subject, _, sha = line.rstrip("\n").partition("\t")
            if subject:
                section, text = entry(subject, sha)
                sections.setdefault(section, []).append(text)
    out = []
    for title in ("New", "Improved", "Fixed", "Other changes"):
        if title in sections:
            out += [f"## {title}", *sections[title], ""]
    hood = sections.get("Under the hood", [])
    if hood:
        out += ["<details>", f"<summary>Under the hood ({len(hood)})</summary>", "", *hood, "", "</details>", ""]
    return out or ["## Changes", "- Small fixes and changes under the hood.", ""]


def first_of_version() -> bool:
    """Build 1 of this version, with no earlier build of it tagged (in this scheme or the older
    per-platform tags)."""
    if BUILD.split(".")[0] != "1":
        return False
    tags = subprocess.run(["git", "tag", "-l", f"v{VERSION}-build-*", f"*-{VERSION}-build-*"],
                          capture_output=True, text=True).stdout.split()
    return not [t for t in tags if t != TAG]


def body() -> str:
    wait = ("This is the first build of a new version, so Apple's TestFlight review usually takes "
            "**1 to 3 days** before it reaches testers." if first_of_version() else
            "This is a new build of an existing version, so Apple's TestFlight review is usually done "
            "**within 24 hours**, though it can take as long as a new version (up to 3 days).")
    platforms = "%20%7C%20".join(BADGES[p] for p in UPLOADED)
    # No TestFlight button: a nightly is for the internal beta. The button and a "Promoted to the
    # public beta" line are added by hand if it goes on to the public beta (ARCHITECTURE.md).
    return "\n".join([
        f"![Version](https://img.shields.io/badge/version-{VERSION}%20(build%20{BUILD})-blue) "
        f"![Platform](https://img.shields.io/badge/platform-{platforms}-lightgrey?logo=apple&logoColor=white)",
        "",
        f"Built from `main` at {SHA[:8]} for the internal beta. A build the internal testers approve goes on "
        "to the public beta, and then the App Store.",
        "",
        "> **When will I get this build?**",
        ">",
        f"> {wait}",
        ">",
        "> - **In the internal beta?** TestFlight updates you automatically once Apple approves it.",
        "> - **Not in the internal beta?** Seats are by invitation: email support.arcfin@psmattas.com. "
        "Otherwise this build reaches the public beta once the internal testers approve it, and the App "
        "Store after that.",
        ">",
        "> Thanks for your patience.",
        "",
        *changes(),
        f"**Full changes:** [{PREVIOUS}...{TAG}]({REPO}/compare/{PREVIOUS}...{TAG})" if PREVIOUS
        else f"**Commit:** [{SHA[:8]}]({REPO}/commit/{SHA})",
    ])


def prune(keep: int) -> None:
    releases, page = [], 1
    while True:
        batch = call("GET", f"/releases?limit=50&page={page}") or []
        releases += batch
        if len(batch) < 50:
            break
        page += 1
    nightlies = [r for r in releases if r["prerelease"] and not r["draft"] and r["tag_name"].startswith(PRUNED)]
    nightlies.sort(key=lambda r: r["created_at"], reverse=True)
    for old in nightlies[keep:]:
        call("DELETE", f"/releases/{old['id']}")
        call("DELETE", f"/tags/{urllib.parse.quote(old['tag_name'], safe='')}")
        print(f"Removed {old['tag_name']}")


def attach_licences() -> None:
    """Adds the build's licenses.json, which the website publishes for the app to show."""
    path = os.environ.get("LICENSES")
    if not path:
        return
    release = call("GET", f"/releases/tags/{urllib.parse.quote(TAG, safe='')}")
    if any(a.get("name") == "licenses.json" for a in release.get("assets", [])):
        print("licenses.json is already attached")
        return
    boundary = "arcfin-licences"
    with open(path, "rb") as f:
        payload = f.read()
    data = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"attachment\"; filename=\"licenses.json\"\r\n"
            f"Content-Type: application/json\r\n\r\n").encode() + payload + f"\r\n--{boundary}--\r\n".encode()
    request = urllib.request.Request(f"{API}/releases/{release['id']}/assets?name=licenses.json", method="POST",
                                     data=data, headers={"Authorization": f"token {os.environ['TOKEN']}",
                                                         "Content-Type": f"multipart/form-data; boundary={boundary}"})
    try:
        urllib.request.urlopen(request, timeout=120).close()
    except urllib.error.HTTPError as error:
        sys.exit(f"::error::Attaching licenses.json: {error.code} {error.read().decode(errors='replace')[:300]}")
    print("Attached licenses.json")


def main() -> int:
    if exists(f"/releases/tags/{urllib.parse.quote(TAG, safe='')}"):
        print(f"{TAG} already has a release")
    else:
        # The title's "Arcfin <version> (Build <n>) ·" start is what the README's version badge reads.
        call("POST", "/releases", {
            "tag_name": TAG, "name": f"Arcfin {VERSION} (Build {BUILD}) · {' · '.join(TITLES[p] for p in UPLOADED)}",
            "body": body(), "draft": False, "prerelease": True,
        })
        print(f"Published {TAG}")
    attach_licences()
    prune(int(os.environ.get("KEEP", "14")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
