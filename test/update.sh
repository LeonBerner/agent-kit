#!/usr/bin/env bash
# Checks what scripts/update.sh does for each result of the refresh, with a fake claude command.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT

cat >"$folder/claude" <<'EOF'
#!/bin/sh
echo "$*" >>"$CALLS"
case "$*" in
  "plugin marketplace update"*) [ -z "$REFRESH_ERROR" ] || { echo "$REFRESH_ERROR" >&2; exit 1; } ;;
  "plugin marketplace add"*) [ -z "$ADD_FAILS" ] || exit 1 ;;
esac
EOF
chmod +x "$folder/claude"

# check <name> <expected exit code> <refresh error> <add fails> <expected calls>
check() {
  local code=0
  : >"$folder/calls"
  CALLS="$folder/calls" REFRESH_ERROR="$3" ADD_FAILS="$4" PATH="$folder:$PATH" \
    scripts/update.sh >/dev/null 2>&1 || code=$?
  [[ "$code" == "$2" ]] || { echo "update: $1: exit code $code, not $2" >&2; exit 1; }
  diff <(printf '%s\n' "$5") "$folder/calls" >&2 || { echo "update: $1: wrong commands" >&2; exit 1; }
}

refresh="plugin marketplace update agent-kit"
remove="plugin marketplace remove agent-kit --scope user"
add="plugin marketplace add LeonBerner/agent-kit"
install="plugin install kit@agent-kit"
sha256="Not updated: GitHub didn't say whether this is still the same repository. Try again later."

check "the refresh works" 0 "" "" "$refresh"$'\n'"plugin update kit@agent-kit"
check "the SHA-256 error" 0 "$sha256" "" "$refresh"$'\n'"$remove"$'\n'"$add"$'\n'"$install"
check "another error keeps the plugin" 1 "Could not resolve host" "" "$refresh"
check "the new install fails" 1 "$sha256" 1 "$refresh"$'\n'"$remove"$'\n'"$add"

echo "update: ok"
