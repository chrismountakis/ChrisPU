#!/bin/bash
# Builds the host test (the generated game with fake hardware) and runs it: host_test.sh <last frame> <script> <dump frames>
# Uses the Mac's compiler if it can link, otherwise a throw-away Alpine container (pulled on first use).
set -e
cd "$(dirname "$0")"
python3 make_port.py > /dev/null
mkdir -p build
if echo 'int main(void){return 0;}' | cc -x c - -o build/.cc_probe 2>/dev/null; then
  cc -O1 -w -o build/host_test host_test.c && ./build/host_test "$@"
else
  docker run --rm -v "$PWD/..:/work" -w /work/pacman alpine sh -c "apk add --no-cache gcc musl-dev >/dev/null && mkdir -p build && gcc -O1 -w -o build/host_test host_test.c -lm && ./build/host_test $(printf '%q ' "$@")"
fi
