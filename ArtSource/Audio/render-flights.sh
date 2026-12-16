#!/bin/bash
# Run from the repository root. Requires the macOS command line tools.
set -euo pipefail
src=Packages/SpaceTraderKit/Sources/SpaceAudio
out=${1:-build/Sound}
mkdir -p "$out"
printf 'module SpaceAudio { header "%s" export * }\n' "$PWD/$src/include/SpaceAudio.h" > "$out/module.modulemap"
for source in SpaceAudio Cues; do
    xcrun clang++ -std=c++17 -O3 -I"$src/include" -c "$src/$source.cpp" -o "$out/$source.o"
done
xcrun swiftc -O -I "$out" SpaceTrader/Audio/RadioLibrary.swift ArtSource/Audio/Flights.swift \
    "$out/SpaceAudio.o" "$out/Cues.o" -lc++ -o "$out/flights"
"$out/flights" "$out"
