#!/usr/bin/env bash
set -euo pipefail

# Pinned to same FluidAudio revision as Packages/Transcription/Package.swift.
# TODO: Re-pin to upstream FluidInference/FluidAudio (a tagged release) once the
# strided-copy alignment fix is merged upstream. See
# specs/projects/fluid_v2/fluidaudio_cohere_alignment_slow_path.md
FLUID_REV="f03751191eb815a891d50684c221c137dd5c21f6"
# TODO: restore to FluidInference/FluidAudio when re-pinning upstream (see above).
FLUID_REMOTE="https://github.com/scosman/FluidAudio.git"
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
