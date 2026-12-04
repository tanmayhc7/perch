#!/bin/bash
# Checks for the city search used by the weather tile's city window. The Perch target can't be imported (it's an executable),
# so this compiles the real CityList.swift together with the checks in scripts/city-check/main.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)/city-check"
swiftc -o "$out" Sources/Perch/CityList.swift scripts/city-check/main.swift
"$out"
