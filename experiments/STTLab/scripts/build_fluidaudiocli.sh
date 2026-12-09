#!/usr/bin/env bash
set -euo pipefail

# Pinned to same FluidAudio revision as Packages/Transcription/Package.swift.
# Re-pin to a tagged release when one ships.
FLUID_REV="4f2da071b5c4d2fd948676163fb55a4a78e5de3c"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$SCRIPT_DIR/../build"
CLONE_DIR="$BUILD_DIR/FluidAudio"

if [ -d "$CLONE_DIR" ]; then
    echo "FluidAudio already cloned at $CLONE_DIR"
    # Re-fetch if the revision changed.
    cd "$CLONE_DIR"
    if ! git cat-file -e "$FLUID_REV" 2>/dev/null; then
        echo "Revision $FLUID_REV not in local clone; fetching..."
        git fetch origin
    fi
    git checkout "$FLUID_REV"
    cd -
else
    mkdir -p "$BUILD_DIR"
    git clone https://github.com/FluidInference/FluidAudio.git "$CLONE_DIR"
    cd "$CLONE_DIR"
    git checkout "$FLUID_REV"
    cd -
fi

cd "$CLONE_DIR"
swift build -c release --product fluidaudiocli
echo "Built: $(swift build -c release --show-bin-path)/fluidaudiocli"
