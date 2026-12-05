#!/usr/bin/env bash
# Mint the secret SLOT files the stack reads, once, on the guest. Never prints a value; never overwrites an existing slot.
# usage: init-slots.sh <vars-file>      (the vars file only supplies SECRETS_DIR)
set -euo pipefail
vars=${1:?usage: init-slots.sh <vars-file>}
dir=$(sed -n 's/^SECRETS_DIR=//p' "$vars")
[ -n "$dir" ] || { echo "SECRETS_DIR is not declared in $vars" >&2; exit 2; }
umask 077
install -d -m 0700 "$dir"
for slot in postgres.pass proxy.token; do
  if [ -s "$dir/$slot" ]; then echo "slot $slot: present (kept)"; continue; fi
  head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$dir/$slot"
  chmod 0600 "$dir/$slot"
  echo "slot $slot: minted ($(stat -c %a "$dir/$slot"), $(wc -c < "$dir/$slot") bytes, value never printed)"
done
