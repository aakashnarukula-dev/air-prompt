#!/usr/bin/env bash
# Build the launcher client and a standalone test copy. Pass debug for development.
set -euo pipefail
cd "$(dirname "$0")"
../.airprompt/build-widget-app.sh "${1:-release}" launcher
mkdir -p build
rm -rf build/AirPrompt.app
ditto "../.airprompt/Air Prompt Widget.app" build/AirPrompt.app
