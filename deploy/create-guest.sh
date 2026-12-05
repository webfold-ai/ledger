#!/usr/bin/env bash
# Create the Proxmox LXC guest for this stack from a declared parameter file, so it is reproducible, not hand-built. Run on
# the Proxmox host (root). The guest rule is ENFORCED here, not remembered: cpulimit, cpuunits and memory are mandatory, and cpuunits MUST be 20
# (the standing rule for new guests; cgroup v2's default weight is 100) unless GUEST_CPUUNITS_OVERRIDE_REASON names why not.
# The same rule is enforced, as its own copy of this file, in the OpenMeter and ai-gateway stacks of webfold-saas-api (deploy/stack/*/create-guest.sh):
# copied, not shared, because each repository is its own source of truth; if the rule changes, change all three.
# usage: create-guest.sh guest/interim.vars        (or guest/target.vars once the 747 gateway exists)
#        create-guest.sh --selftest                 (no Proxmox needed: proves the enforcement refuses and accepts what it must)
#        GUEST_DRY_RUN=1 create-guest.sh <vars>     (validate the declaration only)
set -euo pipefail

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
  here=$(cd "$(dirname "$0")" && pwd); t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; rc=0
  validate "$here/guest/interim.vars" && echo "selftest ok: the real interim vars are accepted" || { echo "SELFTEST FAIL: interim.vars refused"; rc=1; }
  validate "$here/guest/target.vars"  && echo "selftest ok: the real target vars are accepted"  || { echo "SELFTEST FAIL: target.vars refused"; rc=1; }
  sed 's/^GUEST_CPUUNITS=.*/GUEST_CPUUNITS=50/' "$here/guest/interim.vars" > "$t/units"
  validate "$t/units" 2> "$t/err" && { echo "SELFTEST FAIL: cpuunits 50 accepted without a reason"; rc=1; } || { grep -q 'standing rule is 20' "$t/err" && echo "selftest ok: cpuunits 50 refused with the rule named"; }
  ( export GUEST_CPUUNITS_OVERRIDE_REASON="selftest"; validate "$t/units" ) && echo "selftest ok: cpuunits 50 accepted with a named reason" || { echo "SELFTEST FAIL: override refused"; rc=1; }
  grep -v '^GUEST_CPULIMIT=' "$here/guest/interim.vars" > "$t/nolimit"
  validate "$t/nolimit" 2> "$t/err" && { echo "SELFTEST FAIL: a missing cpulimit was accepted"; rc=1; } || { grep -q 'GUEST_CPULIMIT is not declared' "$t/err" && echo "selftest ok: a missing cpulimit is refused"; }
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
