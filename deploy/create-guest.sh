#!/usr/bin/env bash
# Create the Proxmox LXC guest for this stack from a declared parameter file, so it is reproducible, not hand-built. Run on
# the Proxmox host (root). The guest rule is enforced: cpulimit, cpuunits and memory MUST be declared and are always passed.
# usage: create-guest.sh guest/interim.vars        (or guest/target.vars once the 747 gateway exists)
set -euo pipefail
f=${1:?usage: create-guest.sh <guest vars file>}
set -a; . "$f"; set +a
for v in GUEST_VMID GUEST_NAME GUEST_CORES GUEST_CPULIMIT GUEST_CPUUNITS GUEST_MEMORY_MB GUEST_DISK_GB GUEST_NET0; do
  [ -n "${!v:-}" ] || { echo "REFUSED: $v is not declared in $f (cpulimit, cpuunits and memory are mandatory)" >&2; exit 2; }
done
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
