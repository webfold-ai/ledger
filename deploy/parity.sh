#!/usr/bin/env bash
# Parity between the staging and production renders of THIS stack (deploy/ of the ledger fork). Needs docker compose (run it on a
# cluster host, not a workstation). This file is deliberately a COMPLETE copy of the logic of the OpenMeter stack's parity.sh
# (webfold-saas-api deploy/stack/openmeter): one source of truth per stack, no shared path or symlink across repositories; see README.
#
#   parity.sh            check: exit 0 only if every difference between the two environments is in parity.allow
#   parity.sh selftest   a positive control (must pass) and seven negative controls, each with its expected message (each injected drift must FAIL)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
COMPOSE=${COMPOSE:-docker compose}

names() { grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$1" | cut -d= -f1 | sort; }

# render <compose-file> <vars-file> : the normalised render, allowed variables replaced by their sentinels
render() {
  local cf=$1 vf=$2 tmp line name
  tmp=$(mktemp)
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue;; esac
    name=${line%%=*}
    if grep -q "^${name}=" "$here/parity.allow"; then
      grep "^${name}=" "$here/parity.allow" | head -1 >> "$tmp"
    else
      printf '%s\n' "$line" >> "$tmp"
    fi
  done < "$vf"
  $COMPOSE -f "$cf" --env-file "$tmp" config 2>&1 || { rm -f "$tmp"; echo "RENDER-FAILED $vf" >&2; return 1; }
  rm -f "$tmp"
}

static_checks() { # <deploy dir>: things that must hold in the committed files themselves
  local d=$1 bad=0
  # every image is a registry digest pin (image@sha256:...) or the locally built image config digest (image: sha256:<digest>)
  if grep -nE '^\s*image:' "$d/compose.yaml" | grep -vE '@sha256:[0-9a-f]{64}|image: sha256:[0-9a-f]{64}' > /dev/null; then
    echo "FAIL image without a digest or config-digest pin:"; grep -nE '^\s*image:' "$d/compose.yaml" | grep -vE '@sha256:[0-9a-f]{64}|image: sha256:[0-9a-f]{64}'; bad=1
  fi
  if grep -nEi ':latest|10\.0\.103\.|10\.0\.63\.|pty[k]tos|metero[i]d' "$d/compose.yaml" "$d"/templates/* > /dev/null; then
    echo "FAIL floating tag, hard-coded lab address or retired name in the stack files:"
    grep -nEi ':latest|10\.0\.103\.|10\.0\.63\.|pty[k]tos|metero[i]d' "$d/compose.yaml" "$d"/templates/*; bad=1
  fi
  # the vars files are the declared place for addresses, but only under allow-listed names: an address in any other variable is drift in disguise
  local f l n
  for f in "$d"/envs/*.vars; do
    while IFS= read -r l; do
      case "$l" in ''|'#'*) continue;; esac
      n=${l%%=*}
      if printf '%s' "${l#*=}" | grep -qE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' && ! grep -q "^${n}=" "$d/parity.allow"; then
        echo "FAIL address in a variable that is not allow-listed: $f: $n"; bad=1
      fi
    done < "$f"
  done
  return $bad
}

# check <compose-staging> <compose-production> <staging-vars> <production-vars>
check() {
  local cs=$1 cp=$2 vs=$3 vp=$4 a b n l
  if ! diff <(names "$vs") <(names "$vp") > /dev/null; then
    echo "FAIL variable names differ between environments:"; diff <(names "$vs") <(names "$vp") || true; return 1
  fi
  while IFS= read -r l; do
    case "$l" in ''|'#'*) continue;; esac
    n=${l%%=*}
    grep -q "^${n}=" "$vs" && grep -q "^${n}=" "$vp" || { echo "FAIL allow-listed ${n} is not declared in both environments"; return 1; }
  done < "$here/parity.allow"
  a=$(render "$cs" "$vs") || return 1
  b=$(render "$cp" "$vp") || return 1
  if [ "$a" != "$b" ]; then
    echo "FAIL rendered stacks differ outside the allow-list:"; diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | head -40; return 1
  fi
  echo "OK rendered stacks are identical modulo the declared values ($(grep -cE '^[A-Z]' "$here/parity.allow") allow-listed): staging == production"
}

selftest() {
  local t rc=0
  t=$(mktemp -d); trap 'rm -rf "$t"' RETURN
  echo "positive control: the real files must pass"
  check "$here/compose.yaml" "$here/compose.yaml" "$here/envs/staging.vars" "$here/envs/production.vars" || { echo "SELFTEST FAIL: the real files do not pass"; return 1; }
  reset() { cp "$here/compose.yaml" "$t/compose.production.yaml"; cp "$here/envs/production.vars" "$t/production.vars"; }
  # drift <label> <message>: the drifted production copy must FAIL the check, with THAT message, and never merely because compose
  # could not render the drifted file (a render failure would pass any drift for the wrong reason).
  drift() {
    local label=$1 want=$2
    if check "$here/compose.yaml" "$t/compose.production.yaml" "$here/envs/staging.vars" "$t/production.vars" > "$t/out" 2>&1; then
      echo "SELFTEST FAIL: drift NOT detected: $label"; rc=1
    elif grep -q 'RENDER-FAILED' "$t/out"; then
      echo "SELFTEST FAIL: '$label' failed because compose could not render it, not because the drift was detected"; rc=1
    elif ! grep -qF -- "$want" "$t/out"; then
      echo "SELFTEST FAIL: '$label' failed with the wrong message (wanted: $want)"; sed -n 1,6p "$t/out"; rc=1
    else
      echo "negative control ok (failed as it must, with '$want'): $label"
    fi
    reset
  }
  reset
  sed -i 's/interval: 10s/interval: 12s/' "$t/compose.production.yaml";                          drift "a healthcheck interval changed" "differ outside the allow-list"
  sed -i '0,/@sha256:[0-9a-f]\{64\}/s//@sha256:0000000000000000000000000000000000000000000000000000000000000000/' "$t/compose.production.yaml"; drift "an image digest changed" "differ outside the allow-list"
  printf 'EXTRA_UNDECLARED=1\n' >> "$t/production.vars";                                        drift "an extra variable name" "variable names differ"
  sed -i 's/^  proxy:/  proxy-renamed:/' "$t/compose.production.yaml";                            drift "a service renamed that nothing depends on (service set differs)" "proxy-renamed"
  sed -i 's#exec /usr/bin/ledger worker#exec /usr/bin/ledger worker --debug#' "$t/compose.production.yaml"; drift "a command changed" "differ outside the allow-list"
  sed -i '0,/rendered:\/rendered:ro/s//rendered:\/rendered/' "$t/compose.production.yaml";       drift "a mount changed (read-only dropped)" "differ outside the allow-list"
  sed -i 's/AUTO_UPGRADE: "true"/AUTO_UPGRADE: "false"/' "$t/compose.production.yaml";           drift "an environment value changed" "differ outside the allow-list"
  # the static address rule: an address in a variable that is NOT allow-listed must fail static_checks with its message (scratch copy of the stack, then discarded)
  cp -r "$here" "$t/stack"
  if static_checks "$t/stack" > /dev/null 2>&1; then :; else echo "SELFTEST FAIL: static_checks fails on the unmodified copy"; rc=1; fi
  printf 'NOT_ALLOW_LISTED=10.0.103.99\n' >> "$t/stack/envs/staging.vars"
  if static_checks "$t/stack" > "$t/out" 2>&1; then echo "SELFTEST FAIL: an address in a non-allow-listed variable was NOT detected"; rc=1
  elif grep -qF 'address in a variable that is not allow-listed' "$t/out"; then echo "negative control ok (failed as it must, with 'address in a variable that is not allow-listed'): a non-allow-listed address in staging.vars"
  else echo "SELFTEST FAIL: the address control failed with the wrong message"; sed -n 1,4p "$t/out"; rc=1; fi
  return $rc
}

case "${1:-check}" in
  check) static_checks "$here" && check "$here/compose.yaml" "$here/compose.yaml" "$here/envs/staging.vars" "$here/envs/production.vars";;
  selftest) selftest && echo "SELFTEST OK";;
  *) echo "usage: parity.sh [check|selftest]" >&2; exit 2;;
esac
