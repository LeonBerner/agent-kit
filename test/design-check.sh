#!/usr/bin/env bash
# Runs on any machine, as the current user. It checks the design script with one good and one bad file.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/skills/design/scripts/check.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "design-check: $*" >&2
  exit 1
}

mkdir "$work/bad" "$work/good"
cat >"$work/bad/Hero.tsx" <<'HERO'
<h1 className="bg-gradient-to-r from-purple-500 bg-clip-text">Supercharge your team 🚀</h1>
<p className="text-xs uppercase tracking-widest">Loved by 10,000+ teams</p>
<a className="outline-none transition-all hover:scale-105 animate-pulse shadow-[0_0_20px_red]">Go</a>
<b style={{ color: "#ff0000" }}>Now</b>
HERO
echo ":root { --brand-color: #0b4f8a; }" >"$work/good/tokens.css"
cat >"$work/good/Hero.tsx" <<'HERO'
<h1 className="text-5xl font-medium">Rent a cargo bike in Bergen</h1>
<a className="bg-accent transition-colors focus-visible:outline-2">Choose a bike</a>
HERO

if signs="$(sh "$check" "$work/bad")"; then
  fail "expected signs in the bad file"
fi
count="$(grep -c 'Hero.tsx' <<<"$signs")"
[[ "$count" == 12 ]] || fail "expected 12 signs, got $count: $signs"
sh "$check" "$work/good" >/dev/null || fail "expected no signs in the good file"

echo "design-check: ok"
