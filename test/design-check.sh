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
<b style={{ outline: "none" }}>Now</b>
<b style={{ transition: "all 1s" }}>Now</b>
HERO
echo "hr { border: 1px solid #ccc; }" >"$work/bad/hr.css"
echo ":root { --brand-color: #0b4f8a; }" >"$work/good/tokens.css"
cat >>"$work/good/tokens.css" <<'CSS'
button:focus:not(:focus-visible) { outline: none; }
button:focus-visible { outline: 0.125rem solid var(--brand-color); }
CSS
echo '<b style={{ color: "#ff0000" }}>Now</b>' >"$work/good/Hero.test.tsx"
cat >"$work/good/Hero.tsx" <<'HERO'
<h1 className="text-5xl font-medium">Rent a cargo bike in Bergen</h1>
<a className="bg-accent transition-colors focus-visible:outline-2">Choose a bike</a>
<button className="outline-none focus-visible:ring-2">Rent</button>
<Skeleton className="animate-pulse" />
HERO

if signs="$(sh "$check" "$work/bad")"; then
  fail "expected signs in the bad file"
fi
count="$(grep -c 'Hero.tsx' <<<"$signs")"
[[ "$count" == 14 ]] || fail "expected 14 signs, got $count: $signs"
grep -q 'hr.css' <<<"$signs" || fail "expected the color of the border"
sh "$check" "$work/good" >/dev/null || fail "expected no signs in the good file"

# Usage: refuses <reason> <path>
refuses() {
  local code=0
  sh "$check" "$2" >/dev/null 2>&1 || code=$?
  [[ "$code" == 2 ]] || fail "expected exit code 2 for $1, got $code"
}
refuses "a missing path" "$work/missing"
echo "x" >"$work/notes.js"
refuses "a file that it cannot read" "$work/notes.js"
refuses "only a test file" "$work/good/Hero.test.tsx"

for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "a { color: #fff; }"; done >"$work/many.css"
many="$(sh "$check" "$work/many.css" || true)"
grep -q 'and 2 more' <<<"$many" || fail "expected a limit of 10 lines, got: $many"

echo "design-check: ok"
