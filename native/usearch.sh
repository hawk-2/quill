#!/usr/bin/env bash
set -euo pipefail
cd .tools
export PATH="$PWD/cmake-3.31.6-linux-x86_64/bin:$PWD:$PATH"
export CXX="$PWD/zig-cxx" CC="$PWD/zig-cc"
cmake -S USearch-2.21.0 -B usearch-build -DCMAKE_BUILD_TYPE=Release -DUSEARCH_USE_FP16LIB=OFF -DUSEARCH_USE_SIMSIMD=OFF -DUSEARCH_BUILD_LIB_C=ON -DUSEARCH_BUILD_TEST_CPP=OFF -DUSEARCH_BUILD_BENCH_CPP=OFF
cmake --build usearch-build --target usearch_static_c -j2
