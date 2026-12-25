#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
[ "$(./g4-node-syntax a/b)" = b ]
./g4-node-syntax --help >/dev/null
