#!/usr/bin/env bash
set -euo pipefail
cd .tools
source ../native/fetch.sh
source ../native/gitiles.sh
fetch gn.zip cb61eab6f849f2d841c307acf0ea5bed531e0af6abde1224b0ffb5a4932c91ec https://chrome-infra-packages.appspot.com/dl/gn/gn/linux-amd64/+/git_revision:16431d5a5a73417e5722db394afe4cc5d12b7892
fetch ninja.zip 3f1f1cc0f69a1bcfdf67fb6c2bc7419b1dd812bb8d0e79afa9bfa8a3553b5082 https://chrome-infra-packages.appspot.com/dl/infra/3pp/tools/ninja/linux-amd64/+/version:3@1.12.1.chromium.4
unzip -oq gn.zip gn
unzip -oq ninja.zip ninja
while read -r path digest url; do
    fetch_tree "pdfium/$path" "$digest" "$url"
done < ../native/pdfium.lock
fetch pdf-clang.tar.xz c54d5d12e62ce6086cd17101f0dad216d005cb22550dfb21a6649cb11ff26e95 https://storage.googleapis.com/chromium-browser-clang/Linux_x64/clang-llvmorg-24-init-22876-g87a9299d-3.tar.xz
mkdir -p pdfium/third_party/llvm-build/Release+Asserts
tar xf pdf-clang.tar.xz -C pdfium/third_party/llvm-build/Release+Asserts
# GN reads the version unconditionally. Only extract the metadata.
fetch pdf-rust.tar.xz 617bf99a6363c152463aca2c28d402510f567c66e768fb72ff84af2a4b161090 https://storage.googleapis.com/chromium-browser-clang/Linux_x64/rust-toolchain-b8794ab3b96cbe1cd0698ecec35b7ffcedc9e995-1-llvmorg-24-init-22876-g87a9299d.tar.xz
mkdir -p pdfium/third_party/rust-toolchain
tar xf pdf-rust.tar.xz --occurrence=1 -C pdfium/third_party/rust-toolchain VERSION
