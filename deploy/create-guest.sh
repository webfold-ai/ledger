#!/usr/bin/env bash
# Create the Proxmox LXC guest for this stack from a declared parameter file, so it is reproducible, not hand-built. Run on
# the Proxmox host (root). The guest rule is ENFORCED here, not remembered: cpulimit, cpuunits and memory are mandatory, and cpuunits MUST be 20
# (the standing rule for new guests; cgroup v2's default weight is 100) unless GUEST_CPUUNITS_OVERRIDE_REASON names why not.
# The same rule is enforced, as its own copy of this file, in the other stacks (webfold-saas-api deploy/stack/openmeter and deploy/stack/ai-gateway, the ledger fork deploy/):
# copied, not shared, because each repository is its own source of truth; if the rule changes, change all three.
# usage: create-guest.sh guest/interim.vars        (or guest/target.vars once the 747 gateway exists)
#        create-guest.sh --selftest                 (no Proxmox needed: asserts the EXPECTED refusal messages, and that the selftest itself goes red when they change)
#        GUEST_DRY_RUN=1 create-guest.sh <vars>     (validate the declaration only)
#        create-guest.sh --write-marker <vars>      (a guest that ALREADY exists: write its marker /etc/webfold-guest once, after checking its hostname)
# The marker (one line, `name=<GUEST_NAME> vmid=<GUEST_VMID>`) is written at first boot of a new guest, for the guest-side scripts' TARGET ASSERTION: a script that finds
# itself on any other machine refuses (assert-guest.sh in the ai-gateway stack; the OpenMeter and ledger stacks add theirs with their deploy.sh). This file is
# byte-identical in the three stacks (compare with sha256sum); the selftest takes the expected name and vmid from the stack's own guest/interim.vars.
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

MSG_HOST='has hostname'
# write_marker <vmid> <name>: wait until the guest answers, REFUSE if its hostname is not <name> (a wrong vmid), then write the marker
write_marker() {
  local i=0 host
  while ! pct exec "$1" -- true > /dev/null 2>&1; do i=$((i+1)); [ "$i" -le 15 ] || { echo "guest $1 does not answer pct exec" >&2; return 1; }; sleep 2; done
  host=$(pct exec "$1" -- hostname)
  [ "$host" = "$2" ] || { echo "REFUSED: guest $1 $MSG_HOST '$host', not $2: the marker is not written" >&2; return 4; }
  pct exec "$1" -- sh -c "printf 'name=%s vmid=%s\n' '$2' '$1' > /etc/webfold-guest && chmod 0644 /etc/webfold-guest"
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
  # the marker: a pct shim that logs every call and applies the marker command to a sandbox root instead of /etc
  mkdir -p "$t/pbin" "$t/proot/etc"
  cat > "$t/pbin/pct" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >> "$PCT_LOG"
case "$*" in
  *"-- true"*) exit 0;;
  *"-- hostname"*) echo "$PCT_HOST";;
  *"-- sh -c"*) all="$*"; cmd="${all#*-- sh -c }"; eval "$(printf '%s' "$cmd" | sed "s#/etc/webfold-guest#$PCT_ROOT/etc/webfold-guest#g")";;
esac
SHIM
  chmod +x "$t/pbin/pct"
  marker_run() { # <hostname the shim reports>: runs --write-marker on the real interim vars; prints rc and the marker (or none)
    local rc=0; : > "$t/pctlog"; rm -f "$t/proot/etc/webfold-guest"
    PATH="$t/pbin:$PATH" PCT_LOG="$t/pctlog" PCT_HOST="$1" PCT_ROOT="$t/proot" bash "$0" --write-marker "$here/guest/interim.vars" > "$t/mout" 2>&1 || rc=$?
    echo "$rc $(cat "$t/proot/etc/webfold-guest" 2> /dev/null || echo none)"
  }
  # the expected name and vmid come from THIS stack's own interim.vars, so this file stays byte-identical in every stack that carries it
  exp_name=$(sed -n 's/^GUEST_NAME=//p' "$here/guest/interim.vars"); exp_vmid=$(sed -n 's/^GUEST_VMID=//p' "$here/guest/interim.vars")
  r=$(marker_run "$exp_name")
  if [ "$r" = "0 name=$exp_name vmid=$exp_vmid" ]; then ok "marker: a guest with the declared hostname gets exactly 'name=$exp_name vmid=$exp_vmid'"; else bad "marker: wanted '0 name=$exp_name vmid=$exp_vmid', got '$r'"; fi
  r=$(marker_run mini1)
  if [ "$r" = "4 none" ] && grep -qF "$MSG_HOST 'mini1', not $exp_name" "$t/mout" && ! grep -q -- "sh -c" "$t/pctlog"; then ok "marker: wrong hostname refused (exit 4) and NO write was attempted"; else bad "marker: wrong hostname refused: got '$r' ($(head -c 160 "$t/mout"))"; fi
  # meta-control: the selftest must go RED when a refusal text changes (mutate a copy of this script and run its selftest)
  if [ -z "${CG_NO_META:-}" ]; then
    for m in 's/the standing rule is 20 (set/the standing rule is 21 (set/' 's/is not declared in/was not provided in/'; do
      sed "$m" "$0" > "$t/mutant.sh"
      if CG_NO_META=1 CG_HERE="$here" bash "$t/mutant.sh" --selftest > "$t/mut.out" 2>&1; then bad "the selftest stayed GREEN with the refusal text mutated ($m)"
      else ok "the selftest went RED when the refusal text was mutated ($m)"; fi
    done
    # each marker check removed must make the selftest fail ON ITS OWN control (not merely somewhere)
    for pair in 's/\[ "\$host" = "\$2" \] ||/true ||/|SELFTEST FAIL: marker: wrong hostname refused' 's/name=%s vmid=%s/id=%s %s/|SELFTEST FAIL: marker: wanted'; do
      m=${pair%%|SELFTEST*}; want="SELFTEST${pair#*|SELFTEST}"
      sed "$m" "$0" > "$t/mutant.sh"
      if cmp -s "$0" "$t/mutant.sh"; then bad "the marker mutation did not change the script ($m)"; continue; fi
      if CG_NO_META=1 CG_HERE="$here" bash "$t/mutant.sh" --selftest > "$t/mut.out" 2>&1; then bad "the selftest stayed GREEN with a marker check mutated ($m)"
      elif grep -qF "$want" "$t/mut.out"; then ok "the selftest went RED on '$want' when the marker code was mutated"
      else bad "the selftest went RED but not on '$want' ($m)"; fi
    done
  fi
  exit $rc
fi

if [ "${1:-}" = "--write-marker" ]; then
  mf=${2:?usage: create-guest.sh --write-marker <guest vars file>}; validate "$mf"; set -a; . "$mf"; set +a
  write_marker "$GUEST_VMID" "$GUEST_NAME"; echo "marker written in guest $GUEST_VMID: $(pct exec "$GUEST_VMID" -- cat /etc/webfold-guest)"; exit 0
fi

f=${1:?usage: create-guest.sh <guest vars file> | --selftest | --write-marker <guest vars file>}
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
write_marker "$GUEST_VMID" "$GUEST_NAME"
echo "marker written in guest $GUEST_VMID: $(pct exec "$GUEST_VMID" -- cat /etc/webfold-guest)"
pct config "$GUEST_VMID" | grep -E '^(hostname|cores|cpulimit|cpuunits|memory|swap|rootfs|features|net0)'
