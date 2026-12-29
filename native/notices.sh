#!/usr/bin/env bash
# Produce a local review bundle, including the licenses of distribution-gated probes.
set -euo pipefail
export LC_ALL=C
mkdir -p zig-out
out=zig-out/native-notices.txt
include() {
    test -s "$1" || { echo "Missing notice $1" >&2; exit 1; }
    printf '\n===== %s =====\n' "$1"
    cat "$1"
}
{
    for file in native/notices/*; do include "$file"; done
    include .tools/xapian-core-1.4.27/COPYING
    include .tools/gmp-6.3.0/COPYING.LESSERv3
    include .tools/gmp-6.3.0/COPYINGv3
    include .tools/m4-1.4.19/COPYING
    if [[ ${1:-} == --pdfium ]]; then
        for file in abseil-cpp/LICENSE agg23/copying bigint/LICENSE brotli/src/LICENSE \
            dragonbox/src/LICENSE-{Apache2-LLVM,Boost} fast_float/src/LICENSE-MIT \
            freetype/FTL.TXT harfbuzz/src/COPYING highway/LICENSE icu/LICENSE lcms/src/LICENSE \
            libjpeg_turbo/LICENSE.md.chromium libopenjpeg/src/LICENSE llvm-libc/src/LICENSE.TXT \
            zlib/LICENSE; do
            include ".tools/pdfium/third_party/$file"
        done
    fi
} > "$out.part"
mv "$out.part" "$out"
sha256sum "$out"
