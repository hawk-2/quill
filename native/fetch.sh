# Every source must deliver the exact same pinned archive.
fetch() {
    local path=$1 digest=$2 url
    shift 2
    if echo "$digest  $path" | sha256sum --check --status 2>/dev/null; then
        return 0
    fi
    for url in "$@"; do
        if curl --connect-timeout 15 --retry 3 -fsSL "$url" -o "$path.part" &&
            echo "$digest  $path.part" | sha256sum --check; then
            mv "$path.part" "$path"
            return
        fi
        echo "Rejected download of $path from $url" >&2
    done
    rm -f -- "$path.part"
    return 1
}
