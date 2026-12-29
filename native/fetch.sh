fetch() {
    if ! echo "$2  $1" | sha256sum --check --status 2>/dev/null; then
        curl --retry 3 -fsSL "$3" -o "$1.part"
        echo "$2  $1.part" | sha256sum --check
        mv "$1.part" "$1"
    fi
}
