#!/usr/bin/env bash
set -euo pipefail
mkdir -p .tools
cd .tools
source ../native/fetch.sh
fetch zig.tar.xz 02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239 https://ziglang.org/download/0.15.2/zig-x86_64-linux-0.15.2.tar.xz
fetch bun.tgz 0c72edca57b0cbf0a07a242daf0ea8ea96711827f042b80a1c383ce1cc51c771 https://registry.npmjs.org/@oven/bun-linux-x64/-/bun-linux-x64-1.4.5.tgz
fetch protoc.zip e9c129c176bb7df02546c4cd6185126ca53c89e7d2f09511e209319704b5dd7e https://github.com/protocolbuffers/protobuf/releases/download/v32.1/protoc-32.1-linux-x86_64.zip
unzip -ojq protoc.zip bin/protoc
tar xf zig.tar.xz
tar xf bun.tgz
ln -sf zig-x86_64-linux-0.15.2/zig zig
ln -sf package/bin/bun bun
fetch zstd.tgz 37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3 https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7
fetch http.tgz 4e8319093a9e1d36692c6deaf6464c1a8b78f4ec3ff03ac5aca0dc24effbf00e https://codeload.github.com/karlseguin/http.zig/tar.gz/f059d0f9318eff0aeb33572ddfc4898815d468d9
fetch metrics.zig.tgz 932a616ee637232833753fc3bb36c714f87a4732aa5400c1666d68630323e740 https://codeload.github.com/karlseguin/metrics.zig/tar.gz/603954879849c331a26529b88254770089acac8b
fetch websocket.zig.tgz f2bc8b5930e94978b7c53104afd51445076f16a78e18652af97171de25b34aae https://codeload.github.com/karlseguin/websocket.zig/tar.gz/1b1ea9295cbca2f4d192c2c4a8566f44f2a8a157
for archive in zstd metrics.zig websocket.zig; do ./zig fetch "./$archive.tgz"; done
mkdir -p httpz
tar xf http.tgz -C httpz --strip-components=1
patch --batch --fuzz=0 -p1 -d httpz < ../native/httpz-shutdown.patch
fetch cmake.tar.gz 5a1133ff103c71eb5120e2cc3de922733e7d8a26a98ae716397e8676adb367bf https://github.com/Kitware/CMake/releases/download/v3.31.6/cmake-3.31.6-linux-x86_64.tar.gz
fetch zlib-1.4.tar.gz 02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584 https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz https://zlib.net/fossils/zlib-1.4.tar.gz
fetch libxml2-2.15.4.tar.xz 98087fd181d9070724f3fbc65c7377db03038eb92bd882374daff44940138821 https://download.gnome.org/sources/libxml2/2.15/libxml2-2.15.4.tar.xz
fetch libzip-1.12.1.tar.xz c40062022a1963c80573d48f6070792297cecd7c6bffe3aefcac0d8b9bee8913 https://libzip.org/download/libzip-1.12.1.tar.xz
for archive in cmake.tar.gz zlib-1.4.tar.gz libxml2-2.15.4.tar.xz libzip-1.12.1.tar.xz; do tar xf "$archive"; done
fetch utf8proc.tgz 6f4f1b639daa6dca9f80bc5db1233e9cbaa31a67790887106160b33ef743f136 https://codeload.github.com/JuliaStrings/utf8proc/tar.gz/refs/tags/v2.10.0
./zig fetch ./utf8proc.tgz
fetch usearch.tgz 07111141af55649c244c75fab33f0febf6fe6cc4d04a409e006d3d417878fff0 https://codeload.github.com/unum-cloud/usearch/tar.gz/refs/tags/v2.21.0
tar xf usearch.tgz
printf '%s\n' '#!/bin/sh' 'exec zig cc "$@"' > zig-cc
printf '%s\n' '#!/bin/sh' 'exec zig c++ "$@"' > zig-cxx
chmod +x zig-cc zig-cxx
source ../native/gitiles.sh
fetch_tree pdfium 51e071aaf747cbf578a9ca17337192b831d34402a2fc6aaca0632fe92a57f09b https://pdfium.googlesource.com/pdfium/+archive/eb6d9f29be15dc121c89314b6b408a8e0ff760ab.tar.gz
fetch x.tar.xz bcbc99cfbf16080119c2571fc296794f539bd542ca3926f17c2999600830ab61 https://oligarchy.co.uk/xapian/1.4.27/xapian-core-1.4.27.tar.xz
tar xf x.tar.xz
fetch symengine.tgz 11c5f64e9eec998152437f288b8429ec001168277d55f3f5f1df78e3cf129707 https://codeload.github.com/symengine/symengine/tar.gz/refs/tags/v0.14.0
fetch m4.tar.xz 63aede5c6d33b6d9b13511cd0be2cac046f2e70fd0a07aa9573a04a82783af96 https://mirrors.kernel.org/gnu/m4/m4-1.4.19.tar.xz https://ftp.gnu.org/gnu/m4/m4-1.4.19.tar.xz
fetch gmp.tar.xz a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898 https://mirrors.kernel.org/gnu/gmp/gmp-6.3.0.tar.xz https://ftp.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz
for archive in symengine.tgz m4.tar.xz gmp.tar.xz; do tar xf "$archive"; done
fetch protobuf4.tgz 28d89cd596ece14bd7c001b726ce1f70985670aa6983d2f4f73e90e2f1ad2d4a https://codeload.github.com/Arwalk/zig-protobuf/tar.gz/622e9e84f6df66758718b1196e1ccd6dd45a8930
./zig fetch ./protoc.zip
./zig fetch ./protobuf4.tgz
