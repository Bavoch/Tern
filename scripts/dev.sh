#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product Tern
exec "$(swift build --show-bin-path)/Tern" --live-ui "$@"
