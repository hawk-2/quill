#!/usr/bin/env bash
# Local compatibility probe only. No installation or release.
set -euo pipefail
cd .tools
export PATH="$PWD:$PATH"
export CC="$PWD/zig-cc" CXX="$PWD/zig-cxx"
export CPPFLAGS="-I$PWD/epub/include" LDFLAGS="-L$PWD/epub/lib"
mkdir -p xapian-build
cd xapian-build
../xapian-core-1.4.27/configure --disable-shared --enable-static --disable-backend-remote --disable-backend-chert CXXFLAGS="-O1"
make -j2 libxapian.la
