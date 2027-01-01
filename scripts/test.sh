#!/bin/bash
# Runs all the tests, optimised. TOLEH_SAMPLE=<an .insv file> also tries them on a real recording, which is only read.
set -euo pipefail
cd "$(dirname "$0")/../TolehKit"
swift test -c release -Xswiftc -enable-testing "$@"
