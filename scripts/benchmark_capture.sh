#!/usr/bin/env zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACTOOLS_INTERACTION_TOOL=CapturePresentationBenchmarks.swift zsh "$ROOT/scripts/benchmark_interactions.sh"
