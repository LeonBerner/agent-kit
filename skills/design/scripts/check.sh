#!/bin/sh
# Run by an agent or a person, as the current user: check.sh <files or folders>
# Lists signs of a generated design in source files. A sign is a question, not always an error.
set -u
LC_ALL=C
export LC_ALL

[ $# -gt 0 ] || { echo "usage: check.sh <files or folders>" >&2; exit 2; }

for path in "$@"; do
  [ -e "$path" ] || { echo "check: '$path' does not exist. Give a path from the current folder." >&2; exit 2; }
done

# Usage: search <grep options> <extended regular expression> <files or folders>
# find selects the files, because not every grep can.
search() {
  options="$1"
  pattern="$2"
  shift 2
  find "$@" \( -name node_modules -o -name dist -o -name .git \) -prune -o -type f \( -name '*.html' \
    -o -name '*.css' -o -name '*.scss' -o -name '*.jsx' -o -name '*.tsx' -o -name '*.vue' -o -name '*.svelte' \
    -o -name '*.astro' \) ! -name '*.test.*' ! -name '*.spec.*' ! -name '*.stories.*' \
    -exec grep "$options" -e "$pattern" {} +
}

scanned="$(search -lE '' "$@" | wc -l | tr -d ' ')"
[ "$scanned" -gt 0 ] || {
  echo "check: no file to check. It reads html, css, scss, jsx, tsx, vue, svelte and astro, but no tests or stories." >&2
  exit 2
}

found=0
except='^$'

# Usage: sign <what to think about> <extended regular expression> <files or folders>
# A line that also matches $except is not a sign.
sign() {
  message="$1"
  pattern="$2"
  shift 2
  lines="$(search -nHE "$pattern" "$@" | grep -vE -e "$except" | cut -c1-160)"
  except='^$'
  [ -n "$lines" ] || return 0
  found=1
  total="$(printf '%s\n' "$lines" | wc -l | tr -d ' ')"
  printf '%s\n' "$message"
  printf '%s\n' "$lines" | head -n 10
  [ "$total" -le 10 ] || echo "... and $((total - 10)) more"
  echo
}

emoji="$(printf '\360\237')"
sparkle="$(printf '\342\234\250')"

sign "Literal color. Use a token of the design system." \
  '-\[#[0-9a-fA-F]{3,8}\]|(^|[^-a-zA-Z])(color|background|background-color|backgroundColor|border-color|fill|stroke)(:|=) *["'"'"']?#[0-9a-fA-F]{3}|(^|[^-a-zA-Z])(border|outline)(-[a-z]+)?: *[^;]*#[0-9a-fA-F]{3}' "$@"
sign "Purple or violet gradient. Does the brand have it?" \
  '(from|via|to)-(purple|violet|indigo|fuchsia)-|gradient\([^;]*(purple|violet|indigo|#(8b5cf6|7c3aed|6366f1|a855f7|667eea|764ba2))' "$@"
sign "Gradient text. Use one solid color." 'bg-clip-text|background-clip: *text' "$@"
sign "Colored glow. Show depth with a surface or a thin border." \
  'shadow-(purple|violet|indigo|blue|cyan|pink)-|shadow-\[0_0_|box-shadow: *0 0 [0-9]{2,}px' "$@"
sign "Spaced capitals. Write the label in sentence case." \
  'uppercase[^"]*tracking-wid|tracking-wid[^"]*uppercase|text-transform: *uppercase' "$@"
sign "Emoji in the interface. Use one icon set, or nothing." "$emoji|$sparkle" "$@"
sign "Transition of everything. Name the properties." 'transition-all|transition: *["'"'"']?all' "$@"
sign "Growth on hover. Change the color or the surface." 'hover:scale-|:hover[^}]*scale\(' "$@"
except='[Ss]keleton'
sign "Endless motion. Is the thing live?" 'animate-(pulse|bounce|ping)|animation:[^;]*infinite' "$@"
except='focus(-visible)?:(ring|border|shadow|outline-[0-9])|:not\(:focus-visible\)'
sign "Focus outline removed. Is there another visible focus style?" 'outline-none|outline: *["'"'"']?(none|0)(["'"'"'; ,}]|$)' "$@"
sign "Words that fit any product. Say what this product does." \
  '[Ss]upercharge|[Ss]eamless|[Uu]nlock (the|your)|[Rr]evolutioni[sz]e|[Gg]ame-chang|[Ee]levate your|[Ee]ffortless' "$@"
sign "Claim without a source. Did the user give it?" \
  '([Tt]rusted|[Ll]oved|[Uu]sed) by [0-9]|[0-9]+x faster' "$@"

[ "$found" = 0 ] || exit 1
echo "check: no signs found in $scanned files"
