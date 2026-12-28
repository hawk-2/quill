#!/usr/bin/env bash
set -euo pipefail
cd .tools
export PATH="$PWD/cmake-3.31.6-linux-x86_64/bin:$PWD:$PATH"
echo '#!/bin/sh
exec zig cc "$@"' > zig-cc
chmod +x zig-cc
export CC="$PWD/zig-cc"
prefix="$PWD/epub"
compile() {
    local src=$1
    shift
    cmake -S "$src" -B "$src-build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF "$@"
    cmake --build "$src-build" -j2
    cmake --install "$src-build"
}
compile zlib-1.3.1 -DZLIB_BUILD_EXAMPLES=OFF
compile libzip-1.11.4 -DZLIB_LIBRARY="$prefix/lib/libz.a" -DZLIB_INCLUDE_DIR="$prefix/include" -DENABLE_{BZIP2,LZMA,ZSTD,OPENSSL,GNUTLS,MBEDTLS}=OFF -DBUILD_{TOOLS,REGRESS,EXAMPLES,DOC}=OFF
compile libxml2-2.14.6 -DLIBXML2_WITH_{ICONV,PROGRAMS,PYTHON,TESTS,ZLIB,HTTP,MODULES,XINCLUDE,CATALOG}=OFF
