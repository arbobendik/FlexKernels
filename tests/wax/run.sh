#!/bin/bash
# run.sh TREE FLAGS: builds and runs red.cpp in a FlexKernels tree next to it on the box
cd ~/lead-fk-5/$1 || exit 1; shift
mkdir -p build; make build/cpp-passes/pathtracer.cpp SLANG_PATH=$HOME/lead-fk-5/slang CXX=g++ 2>&1 | tail -3
g++ -std=c++20 -O2 -ffunction-sections -Wl,--gc-sections -Ibuild/cpp-passes -Itests $* tests/wax/red.cpp -o build/wax-red && time build/wax-red 16384
