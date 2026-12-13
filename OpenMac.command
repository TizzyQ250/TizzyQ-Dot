#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="$PWD/.local-build/Mac/Build/Products/Release/TizzyQ Dot.app"
if [[ -d "$app" ]]; then open "$app"
else echo "请先运行 Install.command，或在 Xcode 中运行 TizzyQDotMac。"; fi
