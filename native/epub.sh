#!/usr/bin/env bash
set -euo pipefail
cd .tools
export PATH="$PWD/cmake-3.31.6-linux-x86_64/bin:$PWD:$PATH"
export CC="$PWD/zig-cc"
prefix="$PWD/epub"
compile() {
    local src=$1
    shift
    cmake -S "$src" -B "$src-build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF "$@"
    cmake --build "$src-build" -j2
    cmake --install "$src-build"
}
compile zlib-1.4 -DZLIB_BUILD_{TESTING,SHARED}=OFF
compile libzip-1.12.1 -DZLIB_LIBRARY="$prefix/lib/libz.a" -DZLIB_INCLUDE_DIR="$prefix/include" -DENABLE_{BZIP2,LZMA,ZSTD,OPENSSL,GNUTLS,COMMONCRYPTO,WINDOWS_CRYPTO}=OFF -DBUILD_{TOOLS,REGRESS,EXAMPLES,DOC,OSSFUZZ}=OFF
compile libxml2-2.15.4 -DLIBXML2_WITH_{ICONV,PROGRAMS,PYTHON,TESTS,HTTP,MODULES,XINCLUDE,CATALOG}=OFF
