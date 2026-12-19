#!/usr/bin/env bash
# Architecture check helpers for Hyperglide build scripts.
# Sourcing this file defines functions only and executes nothing.

require_apple_silicon() {
    local arch="${1:-$(uname -m)}"
    if [[ "$arch" != "arm64" ]]; then
        echo "error: Hyperglide app bundles require Apple Silicon (arm64); detected '$arch'." >&2
        echo "Local speech models (Parakeet TDT v3 and Cohere Transcribe) run on Apple's Neural Engine." >&2
        echo "Building an app bundle with scripts/build_app.sh on Intel Macs is not supported." >&2
        return 1
    fi
}
