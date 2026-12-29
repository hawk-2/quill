#!/usr/bin/env bash
set -euo pipefail
cd .tools/pdfium
cat >build/config/gclient_args.gni <<'ARGS'
android_ndk_version="2@31.0.16996043"
build_with_chromium=false
checkout_android=false
checkout_skia=false
ARGS
../gn gen out/Release --script-executable="$(command -v python3)" --args="$(cat ../../native/pdfium.gn)"
../ninja -C out/Release -t commands pdfium >out/Release/commands.txt
if grep -E 'rustc|cargo |\.rs( |$)' out/Release/commands.txt; then
    echo "Unexpected Rust compilation in PDFium target" >&2
    exit 1
fi
../ninja -C out/Release -j2 pdfium
runtime=$(g++ -print-file-name=libstdc++.so)
test -f "$runtime"
ln -sf "$(realpath "$runtime")" out/Release/libstdc++.so
