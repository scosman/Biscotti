#!/usr/bin/env bash
set -euo pipefail

# Pinned to same FluidAudio revision as Packages/Transcription/Package.swift.
# TODO: Re-pin to a tagged FluidInference/FluidAudio release (one that contains 21da845 or later) when one ships.
FLUID_REV="21da845be254c736aa7f02e68e0b5e129f8deb6f"
FLUID_REMOTE="https://github.com/FluidInference/FluidAudio.git"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$SCRIPT_DIR/../build"
CLONE_DIR="$BUILD_DIR/FluidAudio"

if [ -d "$CLONE_DIR" ]; then
    echo "FluidAudio already cloned at $CLONE_DIR"
    cd "$CLONE_DIR"
    # Point origin at the current remote (may differ from a previous clone).
    git remote set-url origin "$FLUID_REMOTE"
    # Re-fetch if the revision changed.
    if ! git cat-file -e "$FLUID_REV" 2>/dev/null; then
        echo "Revision $FLUID_REV not in local clone; fetching..."
        git fetch origin
    fi
    git checkout "$FLUID_REV"
    cd -
else
    mkdir -p "$BUILD_DIR"
    git clone "$FLUID_REMOTE" "$CLONE_DIR"
    cd "$CLONE_DIR"
    git checkout "$FLUID_REV"
    cd -
fi

cd "$CLONE_DIR"
swift build -c release --product fluidaudiocli
echo "Built: $(swift build -c release --show-bin-path)/fluidaudiocli"
