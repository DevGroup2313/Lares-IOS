#!/bin/bash
# LARES  |  Copyright (c) 2026 Yannie D. Forest. All rights reserved.
# NO LICENCE IS GRANTED. See LICENCE.txt.
#
# Run by the cloud build on a Mac: build the app for the iPhone simulator,
# start it in a test mode, and wait for its page to report what it holds.
set -uo pipefail
cd "$(dirname "$0")"
APP_ID="$(python3 -c "import json;print(json.load(open('../app.json')).get('app_id','com.yannieforest.nexus'))" 2>/dev/null || echo com.yannieforest.nexus)"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
xcodebuild -project Lares.xcodeproj -scheme Lares -configuration Release \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build-sim \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build > sim-build.log 2>&1
if [ $? -ne 0 ]; then
  grep -E "error:" sim-build.log | sort -u | head -8 | while IFS= read -r l; do echo "::error::$l"; done
  tail -40 sim-build.log
  exit 1
fi
APP=build-sim/Build/Products/Release-iphonesimulator/Lares.app
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devs = json.load(sys.stdin)["devices"]
best = None
for runtime, items in devs.items():
    if "iOS" not in runtime:
        continue
    for d in items:
        # one with Face ID where there is one: the iPhone SE has a finger reader
        if d.get("isAvailable") and d["name"].startswith("iPhone") and (best is None or " SE" not in d["name"]):
            best = d["udid"]
print(best or "")')
[ -n "$UDID" ] || { echo "::error::no iPhone simulator is available on this runner"; exit 1; }
echo "Simulator: $UDID"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP" || { echo "::error::the app did not install in the simulator"; exit 1; }
# from 0.15: a face (or a finger) enrolled in this simulator, and Lares let use it, as a person would allow it once
xcrun simctl spawn "$UDID" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit.enrollmentChanged
TCC="$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db"
sqlite3 "$TCC" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags) VALUES ('kTCCServiceFaceID', '$APP_ID', 0, 2, 2, 1, 'UNUSED', 0);" \
  || echo "The simulator did not take the answer to Face ID's first question beforehand."
xcrun simctl launch --console-pty "$UDID" "$APP_ID" -nexus_selftest > selftest.log 2>&1 &
LAUNCH=$!
SEEN=0
for i in $(seq 1 240); do
  if grep -q "LARES_SELFTEST PAGE" selftest.log 2>/dev/null; then break; fi
  # each time Lares asks for the face or the finger, the right one is shown
  NOW=$(grep -c "LARES_SELFTEST ASKS" selftest.log 2>/dev/null || true)
  if [ "${NOW:-0}" -gt "$SEEN" ]; then
    SEEN=$NOW
    sleep 2
    xcrun simctl io "$UDID" screenshot asks.png > /dev/null 2>&1 || true
    xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit_Sim.pearl.match
    xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit_Sim.fingerTouch.match
  fi
  sleep 1
done
# then the same check at other addresses, in a hidden window (from 0.8)
for i in $(seq 1 50); do
  if grep -q "LARES_SELFTEST ORIGINS" selftest.log 2>/dev/null; then break; fi
  sleep 3
done
kill $LAUNCH 2>/dev/null || true
xcrun simctl terminate "$UDID" "$APP_ID" 2>/dev/null || true
echo "---------------- what the app said ----------------"
grep -v "^\s*$" selftest.log | tail -30
echo "---------------------------------------------------"
line=$(grep "LARES_SELFTEST PAGE" selftest.log | tail -1)
[ -n "$line" ] || { echo "::error::the app's page did not load in the simulator"; exit 1; }
json="${line#*LARES_SELFTEST PAGE }"
oline=$(grep "LARES_SELFTEST ORIGINS" selftest.log | tail -1)
export NX_ORIGINS="${oline#*LARES_SELFTEST ORIGINS }"
echo "$json" | python3 -c '
import json, sys
r = json.loads(sys.stdin.read().strip())
import os
c = r.get("crypto") or {}
need = ("secure", "subtle", "storage", "aes", "raw", "ecdsa", "pkcs8", "reimport", "spki", "ecdh", "hkdf")
here = ("argon", "noscript", "nofetch", "walk", "sheet")
yes = lambda o, k: "yes" if o.get(k) is True else "NO"
def needs(o):
    return ("a secure context %s; the browser\x27s cryptography %s; storage %s; PBKDF2 and AES-GCM %s (100,000 rounds in %s ms); "
            "a key of 32 bytes %s; ECDSA P-256 %s, its key exported %s, taken back %s, its public half %s%s"
            % (yes(o, "secure"), yes(o, "subtle"), yes(o, "storage"), yes(o, "aes"), o.get("ms", "?"), yes(o, "raw"), yes(o, "ecdsa"),
               yes(o, "pkcs8"), yes(o, "reimport"), yes(o, "spki"), ("; error: " + o["error"]) if o.get("error") else ""))
cok = all(c.get(k) is True for k in need + here)
st = c.get("store") or {}
sok = not st.get("on") or c.get("quiet") is True
ok = r.get("title") == "Lares" and r.get("sound") and r.get("drawing") and r.get("app") == "ios" and cok and sok
print("### iPhone simulator test %s" % ("passed: the page loaded inside the app, with what the sign-in needs" if ok else "FAILED"))
print("* Title %s; sounds %s; drawings %s; told it is in the app: %s; %s characters" % (r.get("title"), r.get("sound"), r.get("drawing"), r.get("app"), r.get("chars")))
print("* What the sign-in needs, at %s: %s" % (c.get("href", "?"), needs(c)))
print("* From 0.12: ECDH %s; HKDF %s; Argon2id\x27s known answer %s (19 MB worked through twice in %s ms); a worker of its own: %s" % (yes(c, "ecdh"), yes(c, "hkdf"), yes(c, "argon"), c.get("argonms", "?"), yes(c, "worker")))
print("* The page\x27s own rules: a script put into it does not run %s; no address is asked %s" % (yes(c, "noscript"), yes(c, "nofetch")))
print("* A household made at the door, and something kept in a room and read again: %s, with %s, holding the keys %s, in %s ms" % (yes(c, "walk") if isinstance(c.get("walk"), bool) else c.get("walk", "NO"), c.get("kdf", "?"), c.get("held", "?"), c.get("walkms", "?")))
print("* From 0.13, a recovery sheet made in the app, and the space opened again by the ten words and the sheet together: %s, in %s ms" % (yes(c, "sheet"), c.get("sheetms", "?")))
print("* From 0.15, the security chip, as the simulator has it: %s; it can ask for: %s; someone who opens straight away, their key sealed by it: %s" % ("answers" if st.get("on") else "NONE", st.get("by", "?"), yes(c, "quiet") if st.get("on") else "not tried"))
print("* Its face or finger asked for beside the passkey: %s; asked again later, it opens: %s%s (a simulator makes no key that asks, so a quiet one stands in: this shows the question and all that follows, not the chip\x27s own refusal)" % (yes(c, "here"), yes(c, "again"), "" if c.get("again") else " (" + str(c.get("againsaid") or c.get("heresaid") or c.get("error") or "not reached") + ")"))
if st.get("on") and not c.get("again"): print("::warning::The face or finger beside the passkey was not tried to its end in the simulator", file=sys.stderr)
try:
    for o in json.loads(os.environ.get("NX_ORIGINS") or "[]"):
        print("* The same on a blank page at %s: %s" % (o.get("href", "?"), needs(o)))
except Exception as e:
    print("* The other addresses were not read: %s" % e)
if r.get("errors"): print("* Script errors the page met: %s" % "; ".join(r["errors"]))
sys.exit(0 if ok else 1)' >> "$SUMMARY" || { echo "::error::the page in the simulator did not hold what it should: $json"; exit 1; }
exit 0
