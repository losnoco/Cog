#!/bin/zsh
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun -sdk macosx metal -mmacosx-version-min=12.0 -c Visualization/Terrain.metal -o "$work/terrain.air"
xcrun metallib "$work/terrain.air" -o "$work/terrain.metallib"
xcrun swiftc Visualization/Terrain.swift Scripts/TerrainTests/main.swift -o "$work/check"
"$work/check" "$work/terrain.metallib" "$@"
