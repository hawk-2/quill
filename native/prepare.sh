#!/usr/bin/env bash
set -euo pipefail
mkdir -p .tools
cd .tools
fetch() {
    if ! echo "$2  $1" | sha256sum --check --status 2>/dev/null; then
        curl --retry 3 -fsSL "$3" -o "$1.part"
        echo "$2  $1.part" | sha256sum --check
        mv "$1.part" "$1"
    fi
}
fetch zig.tar.xz 02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239 https://ziglang.org/download/0.15.2/zig-x86_64-linux-0.15.2.tar.xz
fetch bun.tgz 0c72edca57b0cbf0a07a242daf0ea8ea96711827f042b80a1c383ce1cc51c771 https://registry.npmjs.org/@oven/bun-linux-x64/-/bun-linux-x64-1.4.5.tgz
fetch protoc 9a757b79f98195a1798e6e5e698360b621121de79a87aac0f7cf4a8a3bd5dfa2 https://repo.maven.apache.org/maven2/com/google/protobuf/protoc/4.32.1/protoc-4.32.1-linux-x86_64.exe
chmod +x protoc
tar xf zig.tar.xz
tar xf bun.tgz
ln -sf zig-x86_64-linux-0.15.2/zig zig
ln -sf package/bin/bun bun
fetch zstd.tgz 37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3 https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7
fetch http.tgz 4e8319093a9e1d36692c6deaf6464c1a8b78f4ec3ff03ac5aca0dc24effbf00e https://codeload.github.com/karlseguin/http.zig/tar.gz/f059d0f9318eff0aeb33572ddfc4898815d468d9
fetch metrics.zig.tgz 932a616ee637232833753fc3bb36c714f87a4732aa5400c1666d68630323e740 https://codeload.github.com/karlseguin/metrics.zig/tar.gz/603954879849c331a26529b88254770089acac8b
fetch websocket.zig.tgz f2bc8b5930e94978b7c53104afd51445076f16a78e18652af97171de25b34aae https://codeload.github.com/karlseguin/websocket.zig/tar.gz/1b1ea9295cbca2f4d192c2c4a8566f44f2a8a157
for archive in zstd http metrics.zig websocket.zig; do ./zig fetch "./$archive.tgz"; done
