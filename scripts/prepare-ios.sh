#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/prepare-ios-voice.sh
echo "iPhone dependencies are ready. Open iOS/SideCue.xcodeproj and run the SideCue scheme."
