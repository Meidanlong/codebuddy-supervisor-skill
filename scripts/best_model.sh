#!/usr/bin/env bash
exec "$(cd "$(dirname "$0")/.." && pwd)/harness/h.sh" model "$@"
