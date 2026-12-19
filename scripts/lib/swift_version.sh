# Helper library for parsing and enforcing minimum Swift toolchain versions.
# Intentionally defines functions only and executes nothing when sourced.

parse_swift_version() {
    local input="${1:-}"
    if [[ "$input" =~ Swift[[:space:]]version[[:space:]]+([0-9]+(\.[0-9]+)*) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

swift_version_at_least() {
    local actual="${1:-}"
    local minimum="${2:-}"
    [[ -n "$actual" && -n "$minimum" ]] || return 1

    local IFS='.'
    local -a actual_parts minimum_parts
    read -ra actual_parts <<< "$actual"
    read -ra minimum_parts <<< "$minimum"

    local count=${#actual_parts[@]}
    if [[ ${#minimum_parts[@]} -gt $count ]]; then
        count=${#minimum_parts[@]}
    fi

    local i a b
    for ((i = 0; i < count; i++)); do
        a="${actual_parts[$i]:-0}"
        b="${minimum_parts[$i]:-0}"
        [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]] || return 1
        if ((10#$a > 10#$b)); then
            return 0
        elif ((10#$a < 10#$b)); then
            return 1
        fi
    done
    return 0
}

require_swift_version() {
    local minimum="${1:-6.2}"
    local raw_version
    raw_version="$(swift --version 2>&1)" || {
        echo "error: failed to run 'swift --version'." >&2
        return 1
    }

    local detected
    if ! detected="$(parse_swift_version "$raw_version")"; then
        echo "error: could not parse Swift version from: $raw_version" >&2
        return 1
    fi

    if ! swift_version_at_least "$detected" "$minimum"; then
        cat >&2 <<EOF
error: Swift $minimum or newer is required (found Swift $detected).
Why: toolchains older than $minimum read Package.swift instead of Package@swift-6.2.swift, which pulls in FluidAudio's TTS/Nemo/G2P resources (GPL-3.0 / CC-BY-SA-4.0) instead of the ASR-only build.
How to fix: install Xcode 26 or newer and select it with:
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
(or point DEVELOPER_DIR / PATH to a Swift >= $minimum toolchain).
EOF
        return 1
    fi
}
