#!/bin/bash
# Compiles Tetris with fake hardware, runs the scripted test, writes the screens to build/host/*.ppm.
# Uses the Mac's compiler if it can link, otherwise a throw-away Alpine container (pulled on first use).
set -e
cd "$(dirname "$0")"
mkdir -p build
if echo 'int main(void){return 0;}' | cc -x c - -o build/.cc_probe 2>/dev/null; then
  cc -O1 -Wall -Wno-unused-function -o build/host_test host_test.c && ./build/host_test
else
  docker run --rm -v "$PWD/..:/work" -w /work/tetris alpine sh -c \
    'apk add --no-cache gcc musl-dev >/dev/null && mkdir -p build && gcc -O1 -Wall -Wno-unused-function -o build/host_test host_test.c && ./build/host_test'
fi
