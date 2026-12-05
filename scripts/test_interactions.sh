#!/usr/bin/env zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export MACTOOLS_INTERACTION_TOOL=InteractionSmokeTests.swift
export MACTOOLS_OPTIMIZATION=-Onone
exec zsh "$ROOT/scripts/benchmark_interactions.sh"
