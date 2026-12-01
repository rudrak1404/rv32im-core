#!/usr/bin/env bash
# Run a command inside the project root in WSL (used from Windows shells).
cd "$(dirname "$0")/.." && exec "$@"
