#!/bin/bash
# build.sh TAG [NAMES OFF ON PROCS]: the kernels of the checkout as TAG, the cases on them, then a run
set -e; export TMPDIR=$PWD/.agent; T=.agent/built/$1; mkdir -p $T
make build/cpp-passes/pathtracer.cpp && cp build/cpp-passes/pathtracer.cpp $T/
python3 .agent/cases/gen.py $T/walk_gen.cpp
c++ -std=c++20 -O2 -w -include tests/hooks.h -DPATHTRACER='"pathtracer.cpp"' -I$T -I.agent/cases -Itests -I$PWD/.deps/slang-2026.19/include .agent/cases/cases.cpp -o $T/cases
echo built $1; [ $# -lt 2 ] || $T/cases ${@:2}
