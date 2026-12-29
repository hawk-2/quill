#!/usr/bin/env bash
set -euo pipefail
cd .tools
prefix="$PWD/math"
export PATH="$prefix/bin:$PWD/cmake-3.31.6-linux-x86_64/bin:$PWD:$PATH"
export CC="$PWD/zig-cc" CXX="$PWD/zig-cxx"
mkdir -p m4-build gmp-build
(cd m4-build && ../m4-1.4.19/configure --prefix="$prefix" && make -j2 && make install)
(cd gmp-build && ../gmp-6.3.0/configure --prefix="$prefix" --disable-assembly --disable-shared --enable-static CFLAGS="-O2" && make -j2 && make install)
cmake -S symengine-0.14.0 -B symengine-build -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$prefix" -DGMP_INCLUDE_DIR="$prefix/include" -DGMP_LIBRARY="$prefix/lib/libgmp.a" -DBUILD_TESTS=OFF -DBUILD_BENCHMARKS=OFF -DBUILD_SHARED_LIBS=OFF -DCMAKE_CXX_FLAGS_RELEASE="-O1 -DNDEBUG"
cmake --build symengine-build -j2
