#!/bin/sh
# Run by an agent or a person, as the current user. Prints the mode of the attacker: look, attack or off.
# A model reads a misspelled value, such as "atack", as the mode that it looks like, so this script decides.
set -eu

case "${KIT_ATTACKER_MODE:-look}" in
  look | attack | off) echo "${KIT_ATTACKER_MODE:-look}" ;;
  *)
    echo look
    echo "KIT_ATTACKER_MODE has the unknown value '$KIT_ATTACKER_MODE', so the mode is look. Say this in the report."
    ;;
esac
