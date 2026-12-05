#!/usr/bin/env bash
# Create the Proxmox LXC guest for this stack from a declared parameter file, so it is reproducible, not hand-built. Run on
# the Proxmox host (root). The guest rule is ENFORCED here, not remembered: cpulimit, cpuunits and memory are mandatory, and cpuunits MUST be 20
# (the standing rule for new guests; cgroup v2's default weight is 100) unless GUEST_CPUUNITS_OVERRIDE_REASON names why not.
# The same rule is enforced, as its own copy of this file, in the other stacks (webfold-saas-api deploy/stack/openmeter and deploy/stack/ai-gateway, the ledger fork deploy/):
# copied, not shared, because each repository is its own source of truth; if the rule changes, change all three.
# usage: create-guest.sh guest/interim.vars        (or guest/target.vars once the 747 gateway exists)
#        create-guest.sh --selftest                 (no Proxmox needed: asserts the EXPECTED refusal messages, and that the selftest itself goes red when they change)
#        GUEST_DRY_RUN=1 create-guest.sh <vars>     (validate the declaration only)
set -euo pipefail

MSG_UNITS='the standing rule is 20'
MSG_MISSING='is not declared'

validate() { # <vars file>: prints REFUSED and returns 2 on a bad declaration
  ( set -a; . "$1"; set +a
    for v in GUEST_VMID GUEST_NAME GUEST_CORES GUEST_CPULIMIT GUEST_CPUUNITS GUEST_MEMORY_MB GUEST_DISK_GB GUEST_NET0; do
      [ -n "${!v:-}" ] || { echo "REFUSED: $v is not declared in $1 (cpulimit, cpuunits and memory are mandatory)" >&2; exit 2; }
    done
    if [ "$GUEST_CPUUNITS" != 20 ] && [ -z "${GUEST_CPUUNITS_OVERRIDE_REASON:-}" ]; then
      echo "REFUSED: GUEST_CPUUNITS=$GUEST_CPUUNITS in $1; the standing rule is 20 (set GUEST_CPUUNITS_OVERRIDE_REASON=<why> to override)" >&2; exit 2
    fi )
}

if [ "${1:-}" = "--selftest" ]; then
  here=${CG_HERE:-$(cd "$(dirname "$0")" && pwd)}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; rc=0
  ok() { echo "selftest ok: $1"; }; bad() { echo "SELFTEST FAIL: $1"; rc=1; }
  # expect_refusal <label> <expected message> <vars file>: it must be refused (non-zero) AND with exactly that message
  expect_refusal() {
    if validate "$3" 2> "$t/err"; then bad "$1: accepted, must be refused"
    elif grep -qF -- "$2" "$t/err"; then ok "$1: refused with '$2'"
    else bad "$1: refused, but not with '$2' (got: $(head -c 160 "$t/err"))"; fi
  }
  validate "$here/guest/interim.vars" && ok "the real interim vars are accepted" || bad "interim.vars refused"
  validate "$here/guest/target.vars"  && ok "the real target vars are accepted"  || bad "target.vars refused"
  sed 's/^GUEST_CPUUNITS=.*/GUEST_CPUUNITS=50/' "$here/guest/interim.vars" > "$t/units"
  expect_refusal "cpuunits 50" "$MSG_UNITS" "$t/units"
  ( export GUEST_CPUUNITS_OVERRIDE_REASON="selftest"; validate "$t/units" ) && ok "cpuunits 50 accepted with a named reason" || bad "the override was refused"
  grep -v '^GUEST_CPULIMIT=' "$here/guest/interim.vars" > "$t/nolimit"
  expect_refusal "missing cpulimit" "GUEST_CPULIMIT $MSG_MISSING" "$t/nolimit"
  # meta-control: the selftest must go RED when a refusal text changes (mutate a copy of this script and run its selftest)
  if [ -z "${CG_NO_META:-}" ]; then
    for m in 's/the standing rule is 20 (set/the standing rule is 21 (set/' 's/is not declared in/was not provided in/'; do
      sed "$m" "$0" > "$t/mutant.sh"
      if CG_NO_META=1 CG_HERE="$here" bash "$t/mutant.sh" --selftest > "$t/mut.out" 2>&1; then bad "the selftest stayed GREEN with the refusal text mutated ($m)"
      else ok "the selftest went RED when the refusal text was mutated ($m)"; fi
    done
  fi
  exit $rc
fi

f=${1:?usage: create-guest.sh <guest vars file> | --selftest}
validate "$f"
set -a; . "$f"; set +a
[ "${GUEST_DRY_RUN:-}" = 1 ] && { echo "DECLARATION OK: $f"; exit 0; }
TEMPLATE=${TEMPLATE:-local:vztmpl/debian-13-standard_13.1-2_amd64.tar.zst}
pct status "$GUEST_VMID" > /dev/null 2>&1 && { echo "guest $GUEST_VMID already exists" >&2; exit 3; }
echo "load before: $(cut -d' ' -f1-3 /proc/loadavg) (bring-ups are serial; stop if it is climbing)"
pct create "$GUEST_VMID" "$TEMPLATE" \
  --hostname "$GUEST_NAME" \
  --description "Webfold ${GUEST_NAME} (item 200). Network is the single declared setting NET0; interim = lab net, destination = the 747 bridge (guest/target.vars)." \
  --cores "$GUEST_CORES" --cpulimit "$GUEST_CPULIMIT" --cpuunits "$GUEST_CPUUNITS" --memory "$GUEST_MEMORY_MB" --swap 0 \
  --rootfs "local-lvm:${GUEST_DISK_GB}" --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 \
  --net0 "$GUEST_NET0" --nameserver "${GUEST_NAMESERVER:-10.0.2.53}" --searchdomain "${GUEST_SEARCHDOMAIN:-twn.network}" --start 1
pct config "$GUEST_VMID" | grep -E '^(hostname|cores|cpulimit|cpuunits|memory|swap|rootfs|features|net0)'
