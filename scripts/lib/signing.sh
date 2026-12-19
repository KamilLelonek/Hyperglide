# Helper library for code-signing identity classification and log redaction.
# Intentionally defines functions only and executes nothing when sourced.

is_developer_id_identity() {
    local label="${1:-}"
    [[ "$label" == *"Developer ID Application"* ]]
}

redact_identity_label() {
    local identity="${1:-}"
    local label="${2:-}"
    if [[ "$identity" == "-" || "$label" == "ad hoc" ]]; then
        printf '%s\n' "ad hoc"
    elif [[ "$label" == Developer\ ID\ Application:* || "$label" == *"Developer ID Application:"* ]]; then
        printf '%s\n' "Developer ID Application"
    elif [[ "$label" == Apple\ Development:* || "$label" == *"Apple Development:"* ]]; then
        printf '%s\n' "Apple Development"
    else
        printf '%s\n' "configured signing identity"
    fi
}

resolve_signing_identity_label() {
    local identity="${1:-}"
    [[ -n "$identity" && "$identity" != "-" ]] || return 1
    local match
    match="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -v 'CSSMERR' \
        | grep -F "$identity" \
        | head -n 1)" || true
    if [[ -n "$match" ]]; then
        sed -E 's/^[^"]*"(.*)"[^"]*$/\1/' <<<"$match"
        return 0
    fi
    printf '%s\n' "$identity"
}
