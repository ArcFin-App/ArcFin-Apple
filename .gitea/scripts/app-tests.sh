#!/usr/bin/env bash
# Runs the app's unit tests (ArcfinTests, not the UI tests) on an iPhone simulator and, when
# any fail, prints why from the result bundle; xcodebuild's log only names the test.
#
# usage: app-tests.sh <derived data path>
#
# Takes the largest iPhone on the newest runtime installed. xcodebuild runs the tests on clones
# of it, so a simulator someone has open isn't touched.
set -euo pipefail

derived=$1
result="$derived/ArcfinTests.xcresult"
rm -rf "$result"

udid=$(xcrun simctl list devices available -j | python3 -I -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
def version(runtime):
    return tuple(int(n) for n in re.findall(r"\d+", runtime.rsplit(".", 1)[-1]))
found = [(version(rt), "Pro Max" in d["name"], d["udid"]) for rt, ds in devices.items()
         if "iOS" in rt for d in ds if d["name"].startswith("iPhone")]
print(max(found)[2] if found else "")
')
if [ -z "$udid" ]; then
  echo "::error::No iPhone simulator is installed."
  exit 1
fi

status=0
xcodebuild test \
  -scheme Arcfin \
  -destination "id=$udid" \
  -only-testing:ArcfinTests \
  -derivedDataPath "$derived" \
  -resultBundlePath "$result" \
  -disableAutomaticPackageResolution \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  | grep -E ' error:|failed on|\*\* TEST' || status=${PIPESTATUS[0]}

if [ "$status" -ne 0 ] && [ -d "$result" ]; then
  xcrun xcresulttool get test-results tests --path "$result" | python3 -I -c '
import json, sys
def walk(node, test):
    if node.get("nodeType") == "Test Case":
        test = node.get("nodeIdentifier") or node.get("name")
    if node.get("nodeType") == "Failure Message":
        message = node.get("name")
        print(f"::error::{test}: {message}")
    for child in node.get("children", []):
        walk(child, test)
for node in json.load(sys.stdin)["testNodes"]:
    walk(node, None)
'
fi
exit "$status"
