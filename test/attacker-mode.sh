#!/bin/sh
# Runs on any machine, as the current user. Checks what the caller of the attacker reads for each value of the setting.
set -eu
cd "$(dirname "$0")/.."

check() {
  output="$(sh skills/review/scripts/attacker-mode.sh)"
  if [ "$output" != "$1" ]; then
    echo "attacker-mode: KIT_ATTACKER_MODE='${KIT_ATTACKER_MODE-}' printed '$output', but '$1' is right" >&2
    exit 1
  fi
}

unset KIT_ATTACKER_MODE
check look
export KIT_ATTACKER_MODE
for KIT_ATTACKER_MODE in look attack off; do
  check "$KIT_ATTACKER_MODE"
done
KIT_ATTACKER_MODE=
check look
KIT_ATTACKER_MODE=atack
check "look
KIT_ATTACKER_MODE has the unknown value 'atack', so the mode is look. Say this in the report."

echo "attacker-mode: ok"
