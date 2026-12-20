#!/bin/bash
# Run a plaintext voyage playtest script against a temporary copy of an Orbit source tree.
#
#   QA/VoyagePlaytest/run.sh [--repo DIR] [--out DIR] SCRIPT.play
#
# --repo  source tree to build (default: the checkout containing this folder).
#         Uncommitted changes are included; .git is not copied.
# --out   new or empty folder for evidence, outside --repo
#         (default: ${TMPDIR}OrbitVoyagePlaytest/out/<run id>).
#
# Never edits --repo. Everything else lives under ${TMPDIR}OrbitVoyagePlaytest and the
# isolated dev.orb.vq.* app container. Exits 0 only if every script step passed.
# PLAYTEST_TIMEOUT (seconds, default 900) stops a hung build or test host.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out=""
script=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) repo="$(cd "$2" && pwd)"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) script="$1"; shift ;;
  esac
done
[ -n "$script" ] && [ -f "$script" ] || { echo "usage: $0 [--repo DIR] [--out DIR] SCRIPT.play" >&2; exit 2; }
script="$(cd "$(dirname "$script")" && pwd)/$(basename "$script")"
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || { echo "Apple silicon Mac only" >&2; exit 2; }
[ -f "$repo/SpaceTrader.xcodeproj/project.pbxproj" ] || { echo "no SpaceTrader.xcodeproj in $repo" >&2; exit 2; }

run="$(date +%Y%m%d-%H%M%S)-$$"
work="${TMPDIR%/}/OrbitVoyagePlaytest"
src="$work/src"
bundle_prefix="dev.orb.vq"
container="$HOME/Library/Containers/$bundle_prefix.An-Orbit-of-My-Own/Data/tmp/OrbitVoyagePlaytest"
out="${out:-$work/out/$run}"
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
case "$out/" in "$(cd "$repo" && pwd -P)/"*|"$work/src/"*)
  rmdir "$out" 2>/dev/null; echo "--out must be outside the source tree and $src" >&2; exit 2 ;; esac
[ -z "$(ls -A "$out")" ] || { echo "--out $out is not empty" >&2; exit 2; }

# One run at a time: runs share the copy, DerivedData and the app container.
mkdir -p "$work"
mkdir "$work/lock" 2>/dev/null || { echo "another playtest is running (remove $work/lock if not)" >&2; exit 2; }
trap 'rm -rf "$work/lock"' EXIT
mkdir -p "$src"

echo "Copying $repo -> $src"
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

encoded="$(base64 < "$script" | tr -d '\n')"
[ -n "$encoded" ] || { echo "empty script: $script" >&2; exit 2; }
rm -rf "$work/last.xcresult"
echo "Building and running VoyagePlaytest (log: $out/xcodebuild.log)"
# Watchdog for a wedged build or test host; matches only processes under this DerivedData.
( sleep "${PLAYTEST_TIMEOUT:-900}"; echo "playtest timed out" >&2; pkill -f "$work/DerivedData" ) &
watchdog=$!
set +e
(cd "$src" && TEST_RUNNER_ORBIT_PLAYTEST_SCRIPT="$encoded" \
  TEST_RUNNER_ORBIT_PLAYTEST_RUN="$run" \
  xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$work/DerivedData" -resultBundlePath "$work/last.xcresult" \
    -parallel-testing-enabled NO -only-testing:SpaceTraderTests/VoyagePlaytest \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW' \
    "PRODUCT_BUNDLE_IDENTIFIER=$bundle_prefix.\$(PRODUCT_NAME:rfc1034identifier)" \
    ORBIT_RELEASE_VERSION= \
    test) > "$out/xcodebuild.log" 2>&1
status=$?
set -e
kill "$watchdog" 2>/dev/null || true

found=""
for candidate in "$(grep -m1 -o 'ORBIT_PLAYTEST_OUTPUT .*' "$out/xcodebuild.log" | cut -d' ' -f2- || true)" \
                 "$container/$run" "${TMPDIR%/}/OrbitVoyagePlaytest/$run"; do
  case "$candidate" in "$container/$run"|"$work/$run"|"${TMPDIR%/}/OrbitVoyagePlaytest/$run") ;; *) continue ;; esac
  if [ -d "$candidate" ]; then found="$candidate"; break; fi
done
if [ -n "$found" ]; then
  cp -R "$found/." "$out/"
  rm -rf "$found"
fi
cp "$script" "$out/script.play"
grep -E '^\[playtest\]|FAIL|error:|✘|Test run with' "$out/xcodebuild.log" | grep -v '^\s*$' | tail -60 || true
echo
echo "Evidence: $out"
if [ -z "$found" ]; then
  echo "error: no harness output (build failed or the suite did not run; see xcodebuild.log)" >&2
  [ "$status" -ne 0 ] || status=1
elif ! grep -q '^script complete,' "$out/log.txt" 2>/dev/null; then
  [ "$status" -ne 0 ] || status=1
fi
exit $status
