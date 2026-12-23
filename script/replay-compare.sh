#!/usr/bin/env bash
# Record replay traces with a baseline engine, replay them with a candidate
# engine and report the first divergence. Developer-only; see REPLAY.md.
#
# Nothing here reads or writes a player's saves. Engines are copied out of
# git with `git archive` into the work directory, so no worktree or branch
# is touched. Exit status: 0 every trace identical, 1 a divergence, 2 a
# usage or build error, 3 an engine could not replay a trace.
set -euo pipefail

# The beta 23 engine: the Beta 24 roadmap commit, before any beta 24 change.
BETA23=9fc3595dcc4c9a9debecadaa5df54223d76de2c8

usage() {
  cat <<'EOF'
Usage: script/replay-compare.sh [options]

  --baseline <ref>            Engine that records the traces (default: beta 23, 9fc3595)
  --baseline-engine <dir>     Use this SpaceTraderKit directory as the baseline engine instead
  --candidate <ref>           Engine that replays them (default: this working tree)
  --candidate-engine <dir>    Use this SpaceTraderKit directory as the candidate engine instead
  --replay-source <ref>       Replay package for an engine ref that has none (default: the
                              commit that added Packages/OrbitReplay, else this working tree)
  --scenario <name>           Record and compare one scenario (repeatable; default: all)
  --trace <file>              Compare an existing trace instead (repeatable)
  --states                    Keep full states in run reports to explain any difference
  --work <dir>                Builds, traces and reports (default: $TMPDIR/orbit-replay-compare)
  --jobs <n>                  Build parallelism (default: 4)
EOF
}

root=$(git rev-parse --show-toplevel)
baseline_ref=$BETA23
baseline_engine=""
candidate_ref=""
candidate_engine=""
replay_source=""
scenarios=()
traces=()
states=()
work="${TMPDIR:-/tmp}/orbit-replay-compare"
jobs=4

value() { # option value
  if [[ -z "${2:-}" ]]; then echo "$1 needs a value." >&2; usage >&2; exit 2; fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --states) states=(--states); shift; continue ;;
    -h|--help) usage; exit 0 ;;
    --baseline|--baseline-engine|--candidate|--candidate-engine|--replay-source|--scenario|--trace|--work|--jobs)
      value "$1" "${2:-}" ;;
    *) echo "Unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
  case "$1" in
    --baseline) baseline_ref=$2 ;;
    --baseline-engine) baseline_engine=$2 ;;
    --candidate) candidate_ref=$2 ;;
    --candidate-engine) candidate_engine=$2 ;;
    --replay-source) replay_source=$2 ;;
    --scenario) scenarios+=("$2") ;;
    --trace)
      [[ -f "$2" ]] || { echo "No trace at $2" >&2; exit 2; }
      traces+=("$(cd "$(dirname "$2")" && pwd)/$(basename "$2")") ;;
    --work) work=$2 ;;
    --jobs) jobs=$2 ;;
  esac
  shift 2
done

# Replay sources for an engine ref that predates the replay package: the
# commit that added it, whose engine is the beta 23 engine, so it builds
# against beta 23 even after later commits update the command mirror.
if [[ -z "$replay_source" ]]; then
  replay_source=$(git -C "$root" log --diff-filter=A --format=%H --reverse -- Packages/OrbitReplay/Package.swift | head -n 1)
fi

mkdir -p "$work"
work=$(cd "$work" && pwd)

# Prints the OrbitReplay package path to build for one side. A ref that has
# its own replay package uses it with its own engine; otherwise this
# checkout's replay package is built against the ref's engine.
prepare() { # side ref engine-dir
  local side=$1 ref=$2 engine=$3
  if [[ -n "$engine" ]]; then
    [[ -f "$engine/Package.swift" ]] || { echo "No SpaceTraderKit package at $engine" >&2; exit 2; }
    echo "$root/Packages/OrbitReplay|$(cd "$engine" && pwd)"
    return
  fi
  if [[ -z "$ref" ]]; then
    echo "$root/Packages/OrbitReplay|$root/Packages/SpaceTraderKit"
    return
  fi
  local sha
  sha=$(git -C "$root" rev-parse --verify "$ref^{commit}") || { echo "Unknown ref $ref" >&2; exit 2; }
  local own=yes
  git -C "$root" cat-file -e "$sha:Packages/OrbitReplay/Package.swift" 2>/dev/null || own=no
  local source=""
  if [[ $own == no && -n "$replay_source" ]]; then
    source=$(git -C "$root" rev-parse --verify "$replay_source^{commit}") || { echo "Unknown ref $replay_source" >&2; exit 2; }
    if ! git -C "$root" diff --quiet "$sha" "$source" -- Packages/SpaceTraderKit; then
      echo "WARNING: the replay sources at ${source:0:12} were written for a different engine than $ref;" \
        "if they do not build, pass --replay-source with a commit whose engine matches." >&2
    fi
  fi
  local tree="$work/$side-${sha:0:12}${source:+-replay-${source:0:12}}"
  if [[ ! -d "$tree/Packages/SpaceTraderKit" ]]; then
    rm -rf "$tree.partial" "$tree" && mkdir -p "$tree.partial"
    if ! git -C "$root" archive "$sha" Packages/SpaceTraderKit | tar -x -C "$tree.partial"; then
      rm -rf "$tree.partial"; echo "Could not copy the engine at $ref" >&2; exit 2
    fi
    if [[ $own == yes || -n "$source" ]]; then
      if ! git -C "$root" archive "${source:-$sha}" Packages/OrbitReplay | tar -x -C "$tree.partial"; then
        rm -rf "$tree.partial"; echo "Could not copy the replay package" >&2; exit 2
      fi
    fi
    mv "$tree.partial" "$tree"
  fi
  if [[ -d "$tree/Packages/OrbitReplay" ]]; then
    echo "$tree/Packages/OrbitReplay|$tree/Packages/SpaceTraderKit"
  else
    if ! git -C "$root" diff --quiet "$sha" -- Packages/SpaceTraderKit; then
      echo "WARNING: this checkout's replay sources are built against the engine at $ref, which differs from" \
        "this checkout's engine; if they do not build, pass --replay-source with a commit whose engine matches." >&2
    fi
    echo "$root/Packages/OrbitReplay|$tree/Packages/SpaceTraderKit"
  fi
}

build() { # side package engine
  local side=$1 package=$2 engine=$3
  local scratch="$work/build-$side-$(printf '%s' "$package|$engine" | shasum | cut -c1-12)"
  echo "Building $side replay tool against $engine" >&2
  ORBIT_REPLAY_ENGINE="$engine" swift build --package-path "$package" --scratch-path "$scratch" \
    --jobs "$jobs" --product orbit-replay >&2 || exit 2
  echo "$(ORBIT_REPLAY_ENGINE="$engine" swift build --package-path "$package" --scratch-path "$scratch" --show-bin-path)/orbit-replay"
}

label() { # ref engine-dir
  if [[ -n "$2" ]]; then echo "engine:$2"; elif [[ -n "$1" ]]; then git -C "$root" rev-parse --short=12 "$1"; else
    echo "worktree:$(git -C "$root" rev-parse --short=12 HEAD)$(git -C "$root" diff --quiet HEAD -- Packages || echo +changes)"; fi
}

baseline_paths=$(prepare baseline "$baseline_ref" "$baseline_engine")
candidate_paths=$(prepare candidate "$candidate_ref" "$candidate_engine")
baseline_package=${baseline_paths%%|*} baseline_kit=${baseline_paths#*|}
candidate_package=${candidate_paths%%|*} candidate_kit=${candidate_paths#*|}
baseline_bin=$(build baseline "$baseline_package" "$baseline_kit")
candidate_bin=$(build candidate "$candidate_package" "$candidate_kit")
baseline_label=$(label "$baseline_ref" "$baseline_engine")
candidate_label=$(label "$candidate_ref" "$candidate_engine")

# Both sides should run the same replay tool, so only the engine differs.
tool_digest() { # package
  (cd "$1" && find Package.swift Sources -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -c1-12)
}
tool_note=""
if [[ "$(tool_digest "$baseline_package")" != "$(tool_digest "$candidate_package")" ]]; then
  tool_note="WARNING: baseline and candidate build different replay-tool sources; a difference may come from the tool, not the engine."
  echo "$tool_note" >&2
fi

mkdir -p "$work/traces" "$work/runs"
if [[ ${#traces[@]} -eq 0 ]]; then
  if [[ ${#scenarios[@]} -eq 0 ]]; then
    while read -r name _; do scenarios+=("$name"); done < <("$baseline_bin" scenarios)
  fi
  for name in "${scenarios[@]}"; do
    "$baseline_bin" record "$name" -o "$work/traces/$name.json" --label "$baseline_label" > /dev/null
    traces+=("$work/traces/$name.json")
  done
fi

status=0
summary=()
for trace in "${traces[@]}"; do
  name=$(basename "$trace" .json)
  echo
  echo "=== $name"
  base_run="$work/runs/$name.baseline.json"
  cand_run="$work/runs/$name.candidate.json"
  # A fresh baseline process must reproduce the trace's own recording.
  set +e
  "$baseline_bin" replay "$trace" -o "$base_run" --label "$baseline_label" ${states[@]+"${states[@]}"} > "$work/runs/$name.baseline.txt"
  base_status=$?
  "$candidate_bin" replay "$trace" -o "$cand_run" --label "$candidate_label" ${states[@]+"${states[@]}"} > "$work/runs/$name.candidate.txt"
  cand_status=$?
  set -e
  if [[ $base_status -ne 0 && $base_status -ne 1 ]] || [[ $cand_status -ne 0 && $cand_status -ne 1 ]]; then
    echo "An engine could not replay $trace (baseline $base_status, candidate $cand_status)."
    summary+=("$name: NOT REPLAYED"); status=3; continue
  fi
  if [[ $base_status -ne 0 ]]; then
    echo "WARNING: the baseline engine does not reproduce its own recording in a fresh process:"
    tail -n +1 "$work/runs/$name.baseline.txt" | sed -n '/^Trace/,$p'
  fi
  set +e
  "$candidate_bin" compare "$base_run" "$cand_run" --trace "$trace"
  compare_status=$?
  set -e
  if [[ $compare_status -eq 0 && $base_status -eq 0 ]]; then summary+=("$name: identical")
  elif [[ $compare_status -le 1 ]]; then summary+=("$name: DIVERGED"); [[ $status -eq 0 ]] && status=1
  else summary+=("$name: compare failed"); status=2; fi
done

echo
echo "Baseline  $baseline_label"
echo "Candidate $candidate_label"
printf '  %s\n' "${summary[@]}"
[[ -z "$tool_note" ]] || echo "$tool_note"
echo "Traces and reports: $work"
exit $status
