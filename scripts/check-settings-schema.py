#!/usr/bin/env python3
"""Checks that every setting the app stores is in settings-schema.json or on the exclusion list below.

usage: check-settings-schema.py [--plugin <path to the Arcfin-Sync checkout>]

Scans the app's Swift sources for @AppStorage("key") / @AppStorage(Type.constant) and
UserDefaults reads and writes with forKey: "key" or forKey: Type.constant. Each key found
has to be in LocalPackages/Sources/SyncEngine/Resources/settings-schema.json (scope synced or
device) or in EXCLUDED, with the reason it isn't a setting the plugin should know about.
An @AppStorage whose key can't be worked out fails too, so a new setting can't slip past.
Keys built at run time ("prefix.\\(id)") aren't checked.

Each schema setting also needs a control that follows an administrator's lock on every
platform it lists: `.syncLocked(key, authManager)` or a check of
`authManager.arcfinSyncLockedKeys.contains(key)`, in Arcfin/Shared or that platform's folder.
A setting locked some other way goes in LOCKED_ELSEWHERE with how.
Wherever the app gives a setting's value for when it's unset (an @AppStorage's initial value,
or a read like bool(forKey:), which is false when unset, or object(forKey:) as? Bool ?? true),
that value has to be the schema's default. Values it can't work out aren't checked.

A new or changed setting goes in SettingsSyncRegistry (synced) or the schema's device scope,
with its title and options, and the same schema file goes to the Arcfin-Sync plugin
(Schema/settings-schema.json) in the same change. --plugin checks that copy is identical.
"""
import json
import os
import re
import sys

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SCHEMA = os.path.join(REPO, "LocalPackages", "Sources", "SyncEngine", "Resources", "settings-schema.json")
SOURCES = ["Arcfin", "LocalPackages/Sources", "ArcfinWidgets", "ArcfinTopShelf", "ArcfinWatch Watch App"]

# Stored by the app but deliberately not in the schema: secrets, state and history, and what
# would break another device. Every setting a screen lets someone choose is in the schema.
EXCLUDED = {
    # Secrets and sign-in state
    "arcfin.deviceId": "this device's Jellyfin device id",
    "arcfin.cachedDeviceName": "the device name read from the system",
    "arcfin.activeProfileID": "which profile is signed in",
    "arcfin.keychainAfterFirstUnlock": "Keychain migration flag",
    "arcfin.seerrAccountOwner": "which profile the Seerr sign-in belongs to",
    # State and history, not choices
    "homeShelfKnown": "the shelves there were at the last save, to spot new ones (bookkeeping)",
    "lastPlaybackRate": "the speed last used, not a choice (Remember Playback Speed reads it)",
    "arcfin.showTrackMemory": "the tracks last picked in each show (history)",
    "recentSearches": "private search history",
    "arcfin.dismissedAnnouncements": "which of the server's announcements were dismissed here (state)",
    "smartDownloadsIgnored": "titles this profile told Smart Downloads to leave alone, by name (private, per profile)",
    "smartDownloadsKeptShows": "shows this profile keeps downloaded, by name (private, per profile)",
    "defaultExternalPlayer": "an app installed on this device, kept for each profile (per profile)",
    "carplay.recentSearches": "private search history",
    "bottomNavProfile": "which profile the tab layout in place belongs to (bookkeeping)",
    "tvMusicNowPlayingPanel": "which panel is open (state)",
    # What this device is doing right now
    "offlineModeEnabled": "what this device is doing right now; on another device it would cut it off from the server",
    "AppleLanguages": "owned by the system (Settings › Arcfin › Language) and read only at launch",
    # Onboarding and prompts
    "arcfin.introduction.onboardingSeen": "onboarding",
    "arcfin.introduction.whatsNewSeen": "onboarding",
    "arcfin.adminTabOffered": "prompt shown once",
    "arcfin.arcsTabOffered": "prompt shown once",
    "arcfin.pendingArcsClip": "link waiting for launch",
    "arcfin.pendingArcsFriend": "link waiting for launch",
    "arcfin.whoIsWatchingOffered": "prompt shown once",
    # Sync's own bookkeeping
    "arcfin.settingsSync.lastSynced": "sync state",
    "arcfin.settingsSync.lastProfile": "sync state",
    "arcfin.settingsSync.handledRemote": "sync state",
    "arcfin.settingsSync.pendingRemote": "sync state: the Ask First question still waiting",
    "arcfin.settingsSync.declinedRemote": "sync state: what Ask First was told to keep",
    "arcfin.profileSettings.owner": "sync state",
    "arcfin.offlineProgressOfDeletedDownloads": "progress waiting to sync",
    # Queues, caches and hand-offs between parts of the app
    "arcfin.autoplayStreak": "state",
    "arcfin.downloadQueue": "state",
    "arcfin.pendingDownloads": "state",
    "pendingWatchedDeleteIDs": "state",
    "smartDownloadsItemIds": "state",
    "smartDownloadsMovieIds": "state",
    "music.autoRecent": "state",
    "music.seenNewAlbums": "state",
    "arcfin.downloadArtworkUpgraded": "which download folders have had their artwork fetched again (bookkeeping)",
    "arcfin.pendingSeerrRequests": "a notification's hand-off to the Seerr requests screen (state)",
    "arcfin.pendingSeerrIssue": "a notification's hand-off to an issue (state)",
    "musicLyricsDelays": "per-song state",
    "arcfin.notify.announcedWatchlistIDs": "state",
    "arcfin.notify.lastActivityID": "state",
    "arcfin.notify.lastOpenCheck": "state",
    "arcfin.notify.seerrRequestStatus": "state",
    "arcfin.notify.sentRequestNotices": "state",
    "arcfin.pendingControlLink": "hand-off",
    "arcfin.pendingDiscover": "hand-off",
    "arcfin.pendingDownloadID": "hand-off",
    "arcfin.pendingFindFocus": "hand-off",
    "arcfin.pendingOpenFile": "hand-off",
    "arcfin.pendingPartyCode": "hand-off",
    "arcfin.pendingPickCode": "hand-off",
    "arcfin.pendingPlayID": "hand-off",
    "arcfin.pendingResume": "hand-off",
    "arcfin.pendingSearch": "hand-off",
    "arcfin.pendingSeerrTitle": "hand-off",
    "arcfin.pendingShowDownloads": "hand-off",
    "arcfin.pendingWatchID": "hand-off",
    "arcfin.pendingWatchStart": "hand-off",
    "arcfin.seerrCertifications": "cache",
    "arcfin.seerrSpotlight": "cache",
    "arcfin.trustedClock.monotonic": "cache",
    "arcfin.trustedClock.serverDate": "cache",
    "topShelf.continueWatching": "Top Shelf cache",
    "topShelf.liveChannels": "Top Shelf cache",
    "topShelf.nextUp": "Top Shelf cache",
    "topShelf.recentlyAdded": "Top Shelf cache",
}

# Settings whose controls follow a lock in a way the scan below can't see.
LOCKED_ELSEWHERE = {
    "seerrURL": "the Seerr sign-in is edited as one form, locked when any of its three keys is (SeerrPluginView)",
    "seerrUsername": "the Seerr sign-in is edited as one form, locked when any of its three keys is (SeerrPluginView)",
    "seerrAuthMethod": "the Seerr sign-in is edited as one form, locked when any of its three keys is (SeerrPluginView)",
}

TYPE = re.compile(r"^(\s*)(?:(?:@\w+(?:\([^)]*\))?|public|private|fileprivate|internal|final|nonisolated)\s+)*"
                  r"(?:enum|struct|class|extension|actor)\s+(\w+)")
CONST = re.compile(r'\blet\s+(\w+)(?:\s*:\s*String)?\s*=\s*"([^"\\]+)"')
APPSTORAGE_LITERAL = re.compile(r'@AppStorage\(\s*"([^"\\]+)"')
APPSTORAGE_NAME = re.compile(r"@AppStorage\(\s*([A-Za-z_][\w.]*)")
FORKEY_LITERAL = re.compile(r'forKey:\s*"([^"\\]+)"')
FORKEY_NAME = re.compile(r"forKey:\s*([A-Z][\w]*\.[a-z]\w*)\s*[,)]")
LOCK_AWARE = re.compile(r'(?:\.syncLocked|arcfinSyncLockedKeys\.contains)\(\s*(?:"([^"\\]+)"|([A-Za-z_][\w.]*))')
PLATFORMS = ("iOS", "macOS", "tvOS")

# Where the app says what a setting is when nobody has set it. An @AppStorage's initial value,
# and a read that falls back: bool(forKey:) is false and integer(forKey:) 0 when unset (#645).
KEY = r'("[^"\\]+"|[A-Za-z_][\w.]*)'
STORAGE_DEFAULT = re.compile(r"@AppStorage\(\s*" + KEY + r"[^)\n]*\)\s*(?:(?:private|fileprivate|public|internal|static)\s+)*"
                             r"var\s+\w+\s*(?::\s*[\w.?]+)?\s*=\s*([^\n]+)")
READ_DEFAULT = re.compile(
    r"(\w+)\(rawValue:\s*[\w.]+\.string\(forKey:\s*" + KEY + r'\s*\)\s*\?\?\s*""\s*\)\s*\?\?\s*(\.\w+)'
    r"|[\w.]+\.(bool|integer|double)\(forKey:\s*" + KEY + r"\s*\)"
    r"|[\w.]+\.object\(forKey:\s*" + KEY + r"\s*\)\s*as\?\s*\w+\s*\?\?\s*([\w.\"-]+)")
UNSET_GUARD = re.compile(r"\.object\(forKey:\s*" + KEY + r"\s*\)\s*==\s*nil\s*\|\|")
NUMBER_CONST = re.compile(r"\blet\s+(\w+)(?:\s*:\s*(?:Int|Double))?\s*=\s*([\d.\s*+-]+?)\s*$")
CASE = re.compile(r"^\s*case\s+(.+?)\s*(?://.*)?$")


def swift_files():
    for folder in SOURCES:
        for directory, _, names in os.walk(os.path.join(REPO, folder)):
            if "/.build" in directory:
                continue
            for name in names:
                if name.endswith(".swift"):
                    yield os.path.join(directory, name)


def main():
    files = list(swift_files())
    by_type, by_file = {}, {}
    numbers, cases = {}, {}
    for path in files:
        stack = []
        for line in open(path, errors="ignore"):
            closing = re.match(r"^(\s*)\}\s*$", line)
            if closing:
                while stack and stack[-1][0] >= len(closing.group(1)):
                    stack.pop()
            match = TYPE.match(line)
            if match:
                indent = len(match.group(1))
                while stack and stack[-1][0] >= indent:
                    stack.pop()
                stack.append((indent, match.group(2)))
            for name, value in CONST.findall(line):
                if stack:
                    by_type.setdefault(f"{stack[-1][1]}.{name}", set()).add(value)
                by_file.setdefault((path, name), set()).add(value)
            number = NUMBER_CONST.search(line)
            if number and stack and re.fullmatch(r"\d+(?:\.\d+)?(?:\s*[*+-]\s*\d+(?:\.\d+)?)*", number.group(2).strip()):
                numbers[f"{stack[-1][1]}.{number.group(1)}"] = float(eval(number.group(2)))
            case = CASE.match(line)
            if case and stack and "(" not in case.group(1):
                for part in case.group(1).split(","):
                    named = re.match(r'(\w+)\s*(?:=\s*"?([^"]*)"?)?$', part.strip())
                    if named:
                        cases[(stack[-1][1], named.group(1))] = named.group(2) if named.group(2) is not None else named.group(1)

    def resolve(token, path):
        if token.startswith("Self."):
            return by_file.get((path, token[5:]))
        if "." in token:
            return by_type.get(token)
        return by_file.get((path, token))

    found, problems = {}, []
    lock_aware = {platform: set() for platform in PLATFORMS}
    for path in files:
        rel = os.path.relpath(path, REPO)
        source = open(path, errors="ignore").read()
        parts = rel.split(os.sep)
        if parts[0] == "Arcfin":
            platforms = [parts[1]] if len(parts) > 2 and parts[1] in PLATFORMS else PLATFORMS
            for literal, token in LOCK_AWARE.findall(source):
                for key in {literal} if literal else (resolve(token, path) or ()):
                    for platform in platforms:
                        lock_aware[platform].add(key)
        for key in APPSTORAGE_LITERAL.findall(source) + FORKEY_LITERAL.findall(source):
            found.setdefault(key, rel)
        for token in APPSTORAGE_NAME.findall(source):
            values = resolve(token, path)
            if not values:
                problems.append(f"{rel}: can't tell which key @AppStorage({token}) stores; "
                                "give it a string constant this script can read")
            for value in values or ():
                found.setdefault(value, rel)
        for token in FORKEY_NAME.findall(source):
            for value in resolve(token, path) or ():
                found.setdefault(value, rel)

    schema = json.load(open(SCHEMA))
    keys = {setting["key"] for setting in schema["settings"]}
    for key in sorted(found):
        if key not in keys and key not in EXCLUDED:
            problems.append(f"{found[key]}: setting {key!r} is in neither settings-schema.json nor this script's "
                            "EXCLUDED list. Add it to SettingsSyncRegistry (synced) or the schema's device scope, "
                            "or exclude it here with the reason")
    for key in sorted(keys & EXCLUDED.keys()):
        problems.append(f"{key!r} is in the schema and on the exclusion list")
    group_ids = {group["id"] for group in schema["groups"]}
    for setting in schema["settings"]:
        if not setting.get("title"):
            problems.append(f"{setting['key']!r} has no title")
        if setting["group"] not in group_ids:
            problems.append(f"{setting['key']!r} is in unknown group {setting['group']!r}")
        if setting["scope"] not in ("synced", "device"):
            problems.append(f"{setting['key']!r} has scope {setting['scope']!r}")
        if setting["key"] not in LOCKED_ELSEWHERE:
            missing = [p for p in setting.get("platforms", PLATFORMS) if setting["key"] not in lock_aware[p]]
            if missing:
                problems.append(f"{setting['key']!r} has no control that follows an administrator's lock on "
                                f"{', '.join(missing)}: add .syncLocked({setting['key']!r}, authManager) to it, "
                                "or list it in LOCKED_ELSEWHERE with how it's locked")

    default_problems, checked = check_defaults(files, schema, resolve, by_type, numbers, cases)
    problems += default_problems

    if "--plugin" in sys.argv:
        plugin = sys.argv[sys.argv.index("--plugin") + 1]
        copy = os.path.join(plugin, "Schema", "settings-schema.json")
        if not os.path.exists(copy):
            problems.append(f"{copy} is missing")
        elif open(copy, "rb").read() != open(SCHEMA, "rb").read():
            problems.append(f"{copy} differs from the app's settings-schema.json; copy it over")

    if problems:
        print("\n".join(problems))
        sys.exit(1)
    print(f"settings-schema.json covers all {len(found)} stored keys "
          f"({len(keys)} in the schema, {len(found) - len(keys & found.keys())} excluded or not settings), "
          f"and the {checked} places the app gives a setting's default agree with it")


def check_defaults(files, schema, resolve, by_type, numbers, cases):
    """Each place the app falls back to a setting's value when it's unset agrees with the schema's
    default. Values this can't work out (an expression, a server's choice) aren't checked."""
    defaults = {s["key"]: s for s in schema["settings"] if s.get("default") is not None}

    def keys(token, path, inside):
        if token.startswith('"'):
            return {token.strip('"')}
        if "." not in token and inside and f"{inside}.{token}" in by_type:
            return by_type[f"{inside}.{token}"]
        return resolve(token, path) or set()

    def value(expression):
        expression = expression.strip().rstrip(",;")
        if "??" in expression:
            expression = expression.rsplit("??", 1)[1].strip()
        if expression in ("true", "false"):
            return expression
        if re.fullmatch(r"-?[\d.]+", expression):
            return float(expression)
        if re.fullmatch(r'"[^"\\]*"', expression):
            return expression[1:-1]
        if expression in numbers:
            return numbers[expression]
        type_name, _, case = expression.rpartition(".")
        if type_name and (type_name, case) in cases:
            return cases[(type_name, case)]
        if not type_name and expression.startswith("."):
            raws = {raw for (_, name), raw in cases.items() if name == case}
            return raws.pop() if len(raws) == 1 else None
        return None

    def agrees(setting, found):
        default = setting["default"]
        if setting["type"] == "bool":
            return found == default
        if setting["type"] in ("int", "double"):
            return isinstance(found, float) and float(default) == found
        return found == default

    problems, checked = [], 0
    for path in files:
        rel = os.path.relpath(path, REPO)
        stack = []
        for number, line in enumerate(open(path, errors="ignore"), 1):
            closing = re.match(r"^(\s*)\}\s*$", line)
            if closing:
                while stack and stack[-1][0] >= len(closing.group(1)):
                    stack.pop()
            declared = TYPE.match(line)
            if declared:
                while stack and stack[-1][0] >= len(declared.group(1)):
                    stack.pop()
                stack.append((len(declared.group(1)), declared.group(2)))
            inside = stack[-1][1] if stack else None
            found = []
            for token, expression in STORAGE_DEFAULT.findall(line):
                found += [(key, value(expression), "@AppStorage") for key in keys(token, path, inside)]
            guarded = {key for token in UNSET_GUARD.findall(line) for key in keys(token, path, inside)}
            for enum, enum_token, case, kind, plain_token, object_token, fallback in READ_DEFAULT.findall(line):
                if enum_token:
                    found += [(key, value(enum + case), "its reader") for key in keys(enum_token, path, inside)]
                elif plain_token:
                    unset = "false" if kind == "bool" else 0.0
                    found += [(key, unset, "its reader") for key in keys(plain_token, path, inside) if key not in guarded]
                else:
                    found += [(key, value(fallback), "its reader") for key in keys(object_token, path, inside)]
            for key, result, where in found:
                setting = defaults.get(key)
                if setting is None or result is None:
                    continue
                checked += 1
                if agrees(setting, result):
                    continue
                shown = result if not isinstance(result, float) else f"{result:g}"
                problems.append(f"{rel}:{number}: {where} treats an unset {key!r} as {shown!r}, but the schema's "
                                f"default is {setting['default']!r}")
    return problems, checked


main()
