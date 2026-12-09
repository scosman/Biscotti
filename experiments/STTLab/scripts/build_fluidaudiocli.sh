#!/usr/bin/env bash
set -euo pipefail

FLUID_TAG="0.18.6"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$SCRIPT_DIR/../build"
CLONE_DIR="$BUILD_DIR/FluidAudio"

if [ -d "$CLONE_DIR" ]; then
    echo "FluidAudio already cloned at $CLONE_DIR"
else
    mkdir -p "$BUILD_DIR"
    git clone --branch "$FLUID_TAG" --depth 1 \
        https://github.com/FluidInference/FluidAudio.git "$CLONE_DIR"
fi

cd "$CLONE_DIR"
swift build -c release --product fluidaudiocli
echo "Built: $(swift build -c release --show-bin-path)/fluidaudiocli"
