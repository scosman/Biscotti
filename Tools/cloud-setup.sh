#!/usr/bin/env bash
# Setup for Linux cloud agent containers (e.g. Claude Code on the web).
#
# Biscotti is a macOS app: its Swift packages need Apple SDKs (SwiftData, AppKit,
# SwiftUI, AVFoundation, CoreAudio, os, CoreML via WhisperKit, ...), so nothing
# compiles or tests on Linux. What *does* work on Linux is the style gate:
# `make lint` and `make format` with the pinned SwiftLint/SwiftFormat. This
# script pre-fetches those binaries into .tools/ so the first lint is instant.
#
# Idempotent and non-interactive. The cloud environment's setup script should
# just call it, e.g.:  if [ -d Biscotti ]; then (cd Biscotti && ./Tools/cloud-setup.sh); fi
set -euo pipefail

cd "$(dirname "$0")/.."

if [ "$(uname -s)" != "Linux" ]; then
  echo "cloud-setup.sh is for Linux containers; on macOS use 'make bootstrap'." >&2
  exit 1
fi

missing=()
for cmd in make curl unzip shasum; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if [ ${#missing[@]} -gt 0 ]; then
  # shasum ships in Debian/Ubuntu's perl package.
  pkgs=()
  for cmd in "${missing[@]}"; do
    case "$cmd" in shasum) pkgs+=(perl) ;; *) pkgs+=("$cmd") ;; esac
  done
  echo "==> Installing missing tools: ${pkgs[*]}"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}"
fi

make tools

echo "==> Linux setup done. Available here: make lint, make format."
echo "    Not available on Linux: make build / test / build-app (need macOS + Xcode); CI runs them."
