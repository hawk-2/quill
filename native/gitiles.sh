# Gitiles stamps each tar member with request time. Verify the complete
# extracted tree (paths, modes, links and contents) before installing it.
fetch_tree() (
    set -euo pipefail
    umask 022
    local name=$1 expected=$2 url=$3
    local tmp archive actual
    tmp=$(mktemp -d)
    mkdir "$tmp/source"
    trap 'rm -rf "$tmp"' EXIT
    archive=$(tr / - <<<"$name").tar.gz
    if [[ ! -f "$archive" ]]; then
        curl --retry 3 -fsSL "$url" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    tar -xzf "$archive" -C "$tmp/source" --no-same-owner
    actual=$(LC_ALL=C tar -C "$tmp/source" --sort=name --format=gnu --mtime=@0 \
        --owner=0 --group=0 --numeric-owner -cf - . | sha256sum)
    if [[ ${actual%% *} != "$expected" ]]; then
        echo "Source tree checksum mismatch for $name (got ${actual%% *})" >&2
        exit 1
    fi
    mkdir -p "$name"
    cp -a "$tmp/source/." "$name/"
)
