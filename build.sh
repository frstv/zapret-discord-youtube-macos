#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[ "$(uname -s)" = Darwin ] || { echo 'Сборка требует macOS и Xcode Command Line Tools'; exit 1; }
make -C vendor/tpws mac
cp vendor/tpws/tpws bin/tpws
codesign --force --sign - bin/tpws
shasum -a 256 bin/tpws > bin/SHA256SUMS
./service.command --check
