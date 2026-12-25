#!/bin/bash
# Run a plaintext voyage playtest script against a temporary copy of an Orbit source tree.
#
#   QA/VoyagePlaytest/run.sh [--repo DIR] [--out DIR] [--fixture DIR] SCRIPT.play
#
# --repo     source tree to build (default: the checkout containing this folder).
#            Uncommitted changes are included; .git is not copied.
# --out      new or empty folder for evidence, outside --repo and ~/Library
#            (default: <work folder>/out/<run id>).
# --fixture  a fixture-NAME folder exported by an earlier run's `fixture NAME` step.
#            The run starts from that save instead of signing a new captain.
#
# Never edits --repo. Everything else lives under $(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest
# and the isolated dev.orb.vq.* app container, which this script never reads.
# Exits 0 only if the suite ran and every step passed.
# PLAYTEST_TIMEOUT (seconds, default 900, at least 60) bounds the whole run.
# PLAYTEST_INSTANCE (optional, 1-8 lowercase letters/digits, starting with a letter) gives
#            this run its own work folder (OrbitVoyagePlaytest-NAME) and app container
#            (dev.orb.vq.NAME.*), so separate checkouts never share a lock, build or save.
# PLAYTEST_JOBS (optional, 1-64) passes -jobs N to xcodebuild.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out=""
script=""
fixture=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || { echo "--repo needs a folder" >&2; exit 2; }; repo="$(cd "$2" && pwd)"; shift 2 ;;
    --out) [ $# -ge 2 ] || { echo "--out needs a folder" >&2; exit 2; }; out="$2"; shift 2 ;;
    --fixture) [ $# -ge 2 ] || { echo "--fixture needs a folder" >&2; exit 2; }; fixture="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) [ -z "$script" ] || { echo "one script only" >&2; exit 2; }; script="$1"; shift ;;
  esac
done
[ -n "$script" ] && [ -f "$script" ] || { echo "usage: $0 [--repo DIR] [--out DIR] [--fixture DIR] SCRIPT.play" >&2; exit 2; }
script="$(cd "$(dirname "$script")" && pwd)/$(basename "$script")"
[ "$(wc -c < "$script" | tr -d ' ')" -le 65536 ] || { echo "script is over 64 KiB" >&2; exit 2; }
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || { echo "Apple silicon Mac only" >&2; exit 2; }
[ -f "$repo/SpaceTrader.xcodeproj/project.pbxproj" ] || { echo "no SpaceTrader.xcodeproj in $repo" >&2; exit 2; }
timeout_s="${PLAYTEST_TIMEOUT:-900}"
case "$timeout_s" in ''|*[!0-9]*) echo "PLAYTEST_TIMEOUT must be whole seconds" >&2; exit 2 ;; esac
[ "$timeout_s" -ge 60 ] && [ "$timeout_s" -le 86400 ] || { echo "PLAYTEST_TIMEOUT must be 60-86400 seconds" >&2; exit 2; }
instance="${PLAYTEST_INSTANCE:-}"
if [ -n "$instance" ] && ! [[ "$instance" =~ ^[a-z][a-z0-9]{0,7}$ ]]; then
  echo "PLAYTEST_INSTANCE must be 1-8 lowercase letters or digits, starting with a letter" >&2; exit 2
fi
jobs_flags=()
if [ -n "${PLAYTEST_JOBS:-}" ]; then
  case "$PLAYTEST_JOBS" in *[!0-9]*) echo "PLAYTEST_JOBS must be 1-64" >&2; exit 2 ;; esac
  [ "$PLAYTEST_JOBS" -ge 1 ] && [ "$PLAYTEST_JOBS" -le 64 ] || { echo "PLAYTEST_JOBS must be 1-64" >&2; exit 2; }
  jobs_flags=(-jobs "$PLAYTEST_JOBS")
fi

run="$(date +%Y%m%d-%H%M%S)-$$"
# One work folder per user, whatever TMPDIR the caller has.
user_tmp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
[ -n "$user_tmp" ] && [ -d "$user_tmp" ] || { echo "no per-user temporary folder" >&2; exit 2; }
work="$(cd "$user_tmp" && pwd -P)/OrbitVoyagePlaytest${instance:+-$instance}"
src="$work/src"
bundle_prefix="dev.orb.vq${instance:+.$instance}"
repo_real="$(cd "$repo" && pwd -P)"
mkdir -p "$work/out"
# Is $1 (an existing path) inside folder $2? Compared by device and inode along $1's
# ancestors, so another spelling of a path (letter case, /System/Volumes/Data) cannot
# get around it.
under() {
  local want p
  case "$1" in /*) ;; *) return 1 ;; esac
  want="$(stat -L -f '%d:%i' "$2" 2>/dev/null)" || return 1
  p="$1"
  while :; do
    [ "$(stat -f '%d:%i' "$p" 2>/dev/null)" = "$want" ] && return 0
    [ "$p" = / ] && return 1
    p="$(dirname "$p")"
  done
}

# Fixture: a folder with FIXTURE, save.json and optionally drafts.json, nothing else,
# no links, nowhere under ~/Library. Everything is checked again in Swift.
fixture_env=()
if [ -n "$fixture" ]; then
  [ -d "$fixture" ] && [ ! -L "${fixture%/}" ] || { echo "--fixture must be a fixture-NAME folder" >&2; exit 2; }
  fixture="$(cd "$fixture" && pwd -P)"
  if under "$fixture" "$HOME/Library"; then
    echo "--fixture must not point into ~/Library (app containers, Application Support)" >&2; exit 2
  fi
  for entry in "$fixture"/* "$fixture"/.[!.]* "$fixture"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    case "$(basename "$entry")" in FIXTURE|save.json|drafts.json) ;;
      *) echo "unexpected file in fixture: $(basename "$entry")" >&2; exit 2 ;; esac
    [ -f "$entry" ] && [ ! -L "$entry" ] || { echo "fixture entries must be regular files" >&2; exit 2; }
  done
  manifest="$fixture/FIXTURE"; save="$fixture/save.json"
  [ -f "$manifest" ] && [ -f "$save" ] || { echo "fixture needs FIXTURE and save.json" >&2; exit 2; }
  [ "$(wc -c < "$manifest" | tr -d ' ')" -le 4096 ] || { echo "fixture manifest too large" >&2; exit 2; }
  [ "$(head -n1 "$manifest")" = "orbit-voyage-qa-fixture 1" ] || { echo "not a playtest fixture" >&2; exit 2; }
  field() { sed -n "s/^$1 //p" "$manifest" | head -n1; }
  bytes="$(wc -c < "$save" | tr -d ' ')"
  [ "$bytes" -le 262144 ] && [ "$bytes" = "$(field bytes)" ] || { echo "fixture save size does not match (limit 256 KiB)" >&2; exit 2; }
  [ "$(shasum -a 256 "$save" | cut -d' ' -f1)" = "$(field sha256)" ] || { echo "fixture save checksum does not match" >&2; exit 2; }
  fixture_env+=("TEST_RUNNER_ORBIT_PLAYTEST_FIXTURE=$(base64 < "$save" | tr -d '\n')")
  fixture_env+=("TEST_RUNNER_ORBIT_PLAYTEST_FIXTURE_MANIFEST=$(base64 < "$manifest" | tr -d '\n')")
  if [ -f "$fixture/drafts.json" ]; then
    dbytes="$(wc -c < "$fixture/drafts.json" | tr -d ' ')"
    [ "$dbytes" -le 65536 ] && [ "$dbytes" = "$(field drafts-bytes)" ] || { echo "fixture drafts size does not match" >&2; exit 2; }
    [ "$(shasum -a 256 "$fixture/drafts.json" | cut -d' ' -f1)" = "$(field drafts-sha256)" ] || { echo "fixture drafts checksum does not match" >&2; exit 2; }
    fixture_env+=("TEST_RUNNER_ORBIT_PLAYTEST_FIXTURE_DRAFTS=$(base64 < "$fixture/drafts.json" | tr -d '\n')")
  elif [ -n "$(field drafts-sha256)" ]; then
    echo "fixture manifest lists drafts.json but the file is missing" >&2; exit 2
  fi
fi

# --out: checked before anything is created. Resolve its deepest existing ancestor.
out="${out:-$work/out/$run}"
case "/$out/" in */./*|*/../*) echo "--out must not contain . or .. components" >&2; exit 2 ;; esac
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
probe="$out"; rest=""
while [ ! -e "$probe" ]; do rest="/$(basename "$probe")$rest"; probe="$(dirname "$probe")"; done
[ -d "$probe" ] || { echo "--out must be a folder" >&2; exit 2; }
probe="$(cd "$probe" && pwd -P)"   # symlinks resolved before the identity checks
out_real="$probe$rest"
if under "$probe" "$repo_real" || under "$probe" "$HOME/Library" || { [ -n "$fixture" ] && under "$probe" "$fixture"; } \
   || { under "$probe" "$work" && ! under "$probe" "$work/out"; }; then
  echo "--out must be outside the source tree, the fixture, ~/Library and the work folder (except $work/out)" >&2; exit 2
fi
# Nor inside another instance's work folder (its next run would delete or trip over it).
for other in "${work%/*}"/OrbitVoyagePlaytest "${work%/*}"/OrbitVoyagePlaytest-*; do
  [ -d "$other" ] && [ "$other" != "$work" ] || continue
  if under "$probe" "$other"; then
    echo "--out must not be inside another playtest work folder ($other)" >&2; exit 2
  fi
done
if [ -d "$out_real" ] && [ -n "$(ls -A "$out_real")" ]; then echo "--out $out_real is not empty" >&2; exit 2; fi

# One run at a time: runs share the copy, DerivedData and the app container. The lock
# names this run.sh, its process group and, if it outlives the run, its test host, each
# with its start time. They are only looked at (ps, pgrep), never signalled. A lock
# whose processes are all gone is stale.
deadline=$(( $(date +%s) + timeout_s - 20 ))
started() { LC_ALL=C TZ=UTC0 ps -p "$1" -o lstart= 2>/dev/null | tr -s ' ' '_'; }
same_process() { [ -n "$1" ] && [ -n "$2" ] && [ "$(started "$1")" = "$2" ]; }
lock_line() { [ -n "$2" ] && printf '%s %s %s\n' "$1" "$2" "$(started "$2")"; return 0; }
refuse_lock() { echo "$1" >&2; echo "(lock: $work/lock; remove it only if no playtest is running)" >&2; exit 2; }
mkdir -p "$work"
if ! mkdir "$work/lock" 2>/dev/null; then
  # Only one run may judge and replace a lock at a time. A takeover folder is only
  # ever removed by the run that created it; a leftover one is for you to remove.
  mkdir "$work/lock.takeover" 2>/dev/null || \
    refuse_lock "another run is checking the playtest lock ($work/lock.takeover; remove it only if no playtest is running)"
  own_takeover=1
  release_takeover() {
    trap - EXIT INT TERM HUP
    [ -z "$own_takeover" ] || rmdir "$work/lock.takeover" 2>/dev/null || true
    own_takeover=""
  }
  trap release_takeover EXIT
  trap 'exit 130' INT TERM HUP
  record="$(cat "$work/lock/run" 2>/dev/null || true)"
  case "$record" in runsh\ *) ;; *) release_takeover; refuse_lock "the playtest lock has no readable record" ;; esac
  while read -r kind pid when; do
    case "$pid" in ''|*[!0-9]*) release_takeover; refuse_lock "the playtest lock record is not understood" ;; esac
    case "$kind" in
      runsh|host) if same_process "$pid" "$when"; then release_takeover
          refuse_lock "another playtest is still running ($kind pid $pid); a test host exits by itself at its deadline"; fi ;;
      group) if pgrep -g "$pid" >/dev/null 2>&1; then release_takeover
          refuse_lock "an earlier playtest's xcodebuild (process group $pid) is still running"; fi ;;
      *) release_takeover; refuse_lock "the playtest lock record is not understood" ;;
    esac
  done <<< "$record"
  # Replace it only if it is still the record judged stale.
  if [ "$(cat "$work/lock/run" 2>/dev/null || true)" != "$record" ]; then release_takeover; refuse_lock "the playtest lock changed"; fi
  rm -rf "$work/lock"
  mkdir "$work/lock" 2>/dev/null || { release_takeover; refuse_lock "could not take the playtest lock"; }
  release_takeover
fi
group=""
host=""
write_lock() {
  { lock_line runsh "$$"; [ -z "$group" ] || echo "group $group"; lock_line host "$host"; } > "$work/lock/run.$$"
  mv -f "$work/lock/run.$$" "$work/lock/run"
}
write_lock
out=""
fail_out() { [ -z "$out" ] || printf '%s\n' "$1" > "$out/ERROR.txt"; echo "error: $1" >&2; }
group_alive() { [ -n "$group" ] && pgrep -g "$group" >/dev/null 2>&1; }
stop_group() {
  # Only this script's own background job's process group. A group id cannot be
  # reused while pgrep still finds members in it.
  group_alive || return 0
  kill -TERM -- "-$group" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do group_alive || return 0; sleep 1; done
  kill -KILL -- "-$group" 2>/dev/null || true
}
cleanup() {
  local status=$?
  trap '' INT TERM HUP
  [ -n "$group" ] || group="$(jobs -p 2>/dev/null | head -n1)"
  stop_group
  if [ "$status" -ne 0 ] && [ -n "$out" ] && [ ! -f "$out/ERROR.txt" ]; then
    printf 'run.sh stopped with status %s before the run finished (see the terminal and xcodebuild.log)\n' "$status" > "$out/ERROR.txt"
  fi
  [ -z "$out" ] || [ ! -f "$out/xcodebuild.log" ] || \
    host="$(sed -n 's/^ORBIT_PLAYTEST_PID \([0-9][0-9]*\)$/\1/p' "$out/xcodebuild.log" | head -n1)"
  if [ -n "$host" ] && ps -p "$host" -o command= 2>/dev/null | grep -qF "${work##*/}/DerivedData"; then
    # Keep the lock until that host is gone, so no new run shares its container.
    group=""; write_lock
    echo "The test host (pid $host) is still running. It is not this script's child, so it was left" >&2
    echo "alone; it exits by itself at its deadline. Until then a new run refuses to start." >&2
  else
    rm -rf "$work/lock"
  fi
}
trap cleanup EXIT
trap 'fail_out "interrupted"; exit 130' INT TERM HUP

mkdir -p "$out_real"
[ "$(cd "$out_real" && pwd -P)" = "$out_real" ] || { echo "--out did not resolve to $out_real" >&2; exit 2; }
out="$out_real"

echo "Copying $repo -> $src"
mkdir -p "$src"
rsync -a --delete --exclude .git --exclude /QA/ --exclude .build --exclude DerivedData --exclude xcuserdata \
  "$repo/" "$src/"
cp "$here/VoyagePlaytest.swift" "$src/SpaceTraderTests/VoyagePlaytest.swift"
python3 - "$src/SpaceTrader.xcodeproj/project.pbxproj" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
ref, build = "FACE0000000000000000A001", "FACE0000000000000000A002"
def once(pattern, insert):
    global text
    matches = list(re.finditer(pattern, text, re.M))
    if len(matches) != 1:
        sys.exit(f"pbxproj anchor not unique: {pattern} ({len(matches)})")
    end = matches[0].end()
    text = text[:end] + insert + text[end:]
once(r"^\t\t\w+ /\* SpaceTraderTests\.swift in Sources \*/ = \{isa = PBXBuildFile;[^\n]*\n",
     f"\t\t{build} /* VoyagePlaytest.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* VoyagePlaytest.swift */; }};\n")
once(r"^\t\t\w+ /\* SpaceTraderTests\.swift \*/ = \{isa = PBXFileReference;[^\n]*\n",
     f"\t\t{ref} /* VoyagePlaytest.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = VoyagePlaytest.swift; sourceTree = \"<group>\"; }};\n")
once(r"^\t\t\t\t\w+ /\* SpaceTraderTests\.swift \*/,\n", f"\t\t\t\t{ref} /* VoyagePlaytest.swift */,\n")
once(r"^\t\t\t\t\w+ /\* SpaceTraderTests\.swift in Sources \*/,\n", f"\t\t\t\t{build} /* VoyagePlaytest.swift in Sources */,\n")
open(path, "w").write(text)
PY

# Optional harness code follows the copied source, never the other way round. A
# revision that has the draft archive but an unrecognised GameStore init stops here.
conditions='$(inherited) SILENT_PREVIEW'
has_archive=""; has_param=""
grep -rqsE 'struct[[:space:]]+VoyageDraftArchive' "$src/SpaceTrader" && has_archive=1
grep -qsE 'drafts:[[:space:]]*VoyageDraftArchive\?' "$src/SpaceTrader/App/GameStore.swift" && has_param=1
if [ -n "$has_archive" ] && [ -n "$has_param" ]; then
  conditions="$conditions ORBIT_QA_VOYAGE_DRAFTS"
elif [ -n "$has_archive$has_param" ]; then
  fail_out "this revision has a VoyageDraftArchive the harness does not recognise; update VoyagePlaytest.swift"
  exit 2
fi
# `viewport` reports the game's interface scale; `probe console` mounts the console controls.
if grep -qsE '^enum[[:space:]]+InterfaceScale[^[:alnum:]_]' "$src/SpaceTrader/ContentView.swift" && \
   grep -qsE 'func[[:space:]]+factor\(in[[:space:]]+window:[[:space:]]*CGSize\)' "$src/SpaceTrader/ContentView.swift"; then
  conditions="$conditions ORBIT_QA_INTERFACE_SCALE"
fi
if grep -rqsE '^struct[[:space:]]+ConsoleStepper[^[:alnum:]_]' "$src/SpaceTrader" && \
   grep -rqsE '^struct[[:space:]]+ConsoleToggleStyle[^[:alnum:]_]' "$src/SpaceTrader"; then
  conditions="$conditions ORBIT_QA_CONSOLE_CONTROLS"
fi
# Only the tree's own .git counts: an archive extracted inside another checkout is "unknown",
# not that checkout's HEAD.
source_label=unknown
[ ! -e "$repo/.git" ] || source_label="$(git -C "$repo" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
if [ "$source_label" != unknown ] && \
   [ -n "$(git --no-optional-locks -c core.fsmonitor=false -C "$repo" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
  source_label="$source_label+changes"
fi

encoded="$(base64 < "$script" | tr -d '\n')"
[ -n "$encoded" ] || { fail_out "empty script: $script"; exit 2; }
rm -rf "$work/last.xcresult"
products="$work/DerivedData/Build/Products/Debug"
echo "Building and running VoyagePlaytest (log: $out/xcodebuild.log; conditions: ${conditions#\$(inherited) })"

# Packages come only from the source tree's Package.resolved pins.
package_flags=()
[ ! -f "$src/SpaceTrader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" ] || \
  package_flags=(-onlyUsePackageVersionsFromResolvedFile)

# xcodebuild gets a minimal environment, so nothing exported in the caller's shell
# (xcconfig overrides, signing settings) changes the build.
xcb() {
  local action="$1"; shift
  env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-${USER:-}}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${TMPDIR:-/tmp}" LANG=en_US.UTF-8 ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} "$@" \
    xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader -configuration Debug \
      -destination 'platform=macOS,arch=arm64' \
      -derivedDataPath "$work/DerivedData" -resultBundlePath "$work/last.xcresult" \
      -parallel-testing-enabled NO -only-testing:SpaceTraderTests/VoyagePlaytest ${package_flags[@]+"${package_flags[@]}"} \
      ${jobs_flags[@]+"${jobs_flags[@]}"} \
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$conditions" \
      "PRODUCT_BUNDLE_IDENTIFIER=$bundle_prefix.\$(PRODUCT_NAME:rfc1034identifier)" \
      ENABLE_APP_SANDBOX=YES ORBIT_RELEASE_VERSION= \
      "$action"
}

# The test host app launches before any harness code runs, so its identity and
# sandbox are checked on the built product first: an unsandboxed host could open
# the player's Application Support folder. Entitlements are allowlisted: Xcode's
# test-host additions (read-only file access, testmanagerd lookups) and the game's
# own; anything granting writes outside the container or shared groups stops the run.
verify_host() {
  local apps=("$products"/*.app)
  [ ${#apps[@]} -eq 1 ] && [ -d "${apps[0]}" ] || { echo "[run.sh] host check failed: expected one app in $products"; return 1; }
  local id
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${apps[0]}/Contents/Info.plist" 2>/dev/null || true)"
  case "$id" in "$bundle_prefix".*) ;; *) echo "[run.sh] host check failed: bundle id '$id'"; return 1 ;; esac
  codesign -d --entitlements - --xml "${apps[0]}" 2>/dev/null | python3 -I -c '
import plistlib, sys
data = sys.stdin.buffer.read()
entitlements = plistlib.loads(data) if data else {}
allowed = {"com.apple.security.app-sandbox", "com.apple.security.get-task-allow",
           "com.apple.security.files.user-selected.read-only", "com.apple.security.network.client",
           "com.apple.security.temporary-exception.files.absolute-path.read-only",
           "com.apple.security.temporary-exception.mach-lookup.global-name"}
extra = sorted(k for k in entitlements if k not in allowed and not k.startswith("com.apple.security.cs."))
if entitlements.get("com.apple.security.app-sandbox") is not True:
    print("[run.sh] host check failed: the app is not sandboxed"); sys.exit(1)
if extra:
    print("[run.sh] host check failed: unexpected entitlements " + ", ".join(extra)); sys.exit(1)' \
    || return 1
  echo "[run.sh] host check passed: $id, sandboxed"
}

# Build, check and test as one background job in its own process group (job
# control), so a timeout stops exactly that group and nothing else. The test host is
# launched by Xcode outside that group; it exits on its own at ORBIT_PLAYTEST_DEADLINE,
# 20 seconds before this script's timeout.
set -m
(
  cd "$src"
  rm -rf "$products"/*.app
  xcb build-for-testing || exit $?
  verify_host || exit 3
  rm -rf "$work/last.xcresult"
  xcb test-without-building TEST_RUNNER_ORBIT_PLAYTEST_SCRIPT="$encoded" \
    TEST_RUNNER_ORBIT_PLAYTEST_DEADLINE="$deadline" TEST_RUNNER_ORBIT_PLAYTEST_RUN="$run" \
    TEST_RUNNER_ORBIT_PLAYTEST_SOURCE="$source_label" ${fixture_env[@]+"${fixture_env[@]}"}
) < /dev/null > "$out/xcodebuild.log" 2>&1 &
child=$!
group=$child
write_lock
set +m
timed_out=""
started=$SECONDS
while kill -0 "$child" 2>/dev/null; do
  if [ $((SECONDS - started)) -ge "$timeout_s" ]; then
    timed_out=1
    echo "Timed out after ${timeout_s}s; stopping this run's own process group ($group)" >&2
    stop_group
    break
  fi
  sleep 1
done
set +e
wait "$child"
status=$?
set -e
stop_group   # stragglers in our own group, if any
group=""
[ -z "$timed_out" ] || status=124

# Evidence comes back as test attachments in the result bundle: this script never
# reads the app's container. Names are checked before anything is written.
found=""
evidence_error=""
rm -rf "$work/attachments"
if [ ! -d "$work/last.xcresult" ]; then
  evidence_error="no result bundle"
elif ! xcrun xcresulttool export attachments --path "$work/last.xcresult" --output-path "$work/attachments" >/dev/null 2>&1; then
  evidence_error="xcresulttool could not export attachments"
elif ! count="$(python3 -I - "$work/attachments" "$out" 2>&1 <<'PY'
import json, os, re, shutil, sys
from urllib.parse import unquote
source, target = sys.argv[1], sys.argv[2]
name = re.compile(r"^orbitqa_(.+)_\d+_[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}(\.[A-Za-z0-9]+)?$")
part = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
count = 0
for test in json.load(open(os.path.join(source, "manifest.json"))):
    for item in test.get("attachments", []):
        if not str(item.get("suggestedHumanReadableName", "")).startswith("orbitqa_"):
            continue
        match = name.match(item.get("suggestedHumanReadableName", ""))
        if not match:
            sys.exit("unexpected attachment name")
        relative = unquote(match.group(1)) + (match.group(2) or "")
        parts = relative.split("/")
        if len(parts) > 2 or not all(part.match(p) and p not in (".", "..") for p in parts):
            sys.exit("unexpected attachment name")
        path = os.path.join(target, *parts)
        if os.path.lexists(path):
            sys.exit("duplicate attachment " + relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        shutil.copyfile(os.path.join(source, os.path.basename(item["exportedFileName"])), path)
        count += 1
print(count)
PY
)"; then
  evidence_error="evidence import failed: $(printf '%s' "$count" | tail -n1)"
elif [ "$count" -gt 0 ]; then
  found=1
fi
rm -rf "$work/attachments"
if [ -z "$found" ] && grep -q '^\[playtest\]' "$out/xcodebuild.log"; then
  # The host stopped before attaching its files; keep the lines it streamed.
  sed -n 's/^\[playtest\] //p' "$out/xcodebuild.log" > "$out/log-streamed.txt"
fi
cp "$script" "$out/script.play"
grep -E '^\[playtest\]|^\[run.sh\]|FAIL|error:|✘|Test run with' "$out/xcodebuild.log" | grep -v '^\s*$' | tail -60 || true

if [ -n "$timed_out" ]; then
  fail_out "timed out after ${timeout_s}s (see xcodebuild.log)"
elif grep -q '^\[run.sh\] host check failed' "$out/xcodebuild.log"; then
  fail_out "$(grep -m1 '^\[run.sh\] host check failed' "$out/xcodebuild.log" | sed 's/^\[run.sh\] //'); nothing was run"
  [ "$status" -ne 0 ] || status=3
elif grep -q '^\[playtest\] watchdog:' "$out/xcodebuild.log"; then
  fail_out "the test host reached the PLAYTEST_TIMEOUT deadline (${timeout_s}s) and exited (see xcodebuild.log)"
  status=124
elif [ -n "$evidence_error" ] && grep -q '^\[playtest\]' "$out/xcodebuild.log"; then
  fail_out "the test ran but its evidence could not be collected: $evidence_error (see log-streamed.txt)"
  [ "$status" -ne 0 ] || status=1
elif [ -z "$found" ] && grep -q '^\[playtest\]' "$out/xcodebuild.log"; then
  fail_out "the test host stopped before attaching its evidence (see log-streamed.txt and xcodebuild.log)"
  [ "$status" -ne 0 ] || status=1
elif [ -z "$found" ]; then
  fail_out "no harness output: the build failed or the suite did not run (see xcodebuild.log)"
  [ "$status" -ne 0 ] || status=1
elif [ ! -s "$out/log.txt" ]; then
  fail_out "the harness stopped before writing log.txt (see xcodebuild.log)"
  [ "$status" -ne 0 ] || status=1
elif ! grep -q '^script complete,' "$out/log.txt"; then
  fail_out "the script did not complete (see log.txt)"
  [ "$status" -ne 0 ] || status=1
elif [ "$status" -ne 0 ]; then
  fail_out "xcodebuild exited with $status (see xcodebuild.log)"
fi
echo
echo "Evidence: $out"
exit $status
