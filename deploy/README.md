# Webfold ledger stack (`deploy/`)

Formance **Ledger v2.4.12**, built **from this fork**, with its own PostgreSQL, one parameterised definition for staging and production.
It is Webfold's own: no `tc-` (Tas Cloud) service, data, key or network is involved. Nothing outside `deploy/` is changed (no upstream Go).

## What the image is built from (read this first)

* The release tag `v2.4.12` (commit `f43a7078e7e1b9f6a354307ef994431593bf57e0`, the same commit as `formancehq/ledger` `v2.4.12`) is **not an
  ancestor of this fork's default branch**: the default branch is on the 3.x line, 75 commits apart. The image is therefore built from
  `git archive <tag>` and **never from the working tree** (`deploy/build.sh` refuses a ref that does not exactly describe the commit). The
  `deploy/` directory itself lives on the default branch.
* `deploy/Dockerfile`: `golang:1.25-alpine` (digest-pinned) builder with the upstream Earthfile's ldflags (`cmd.Version`, `cmd.BuildDate`,
  `cmd.Commit`) -> static binary -> `alpine:3.22` (digest-pinned) runtime, uid 10001. The binary reports `Version: v2.4.12 Commit: f43a7078...`.
* **Delivery limit.** There is no registry. The image reaches each guest by `docker save | gzip | docker load`, so each guest holds a loaded copy
  identified by its **image config digest**, not by a registry digest. The compose file pins that config digest (`image: sha256:<config digest>`).
  A registry (follow-up) is what turns it into a portable digest. Record the built commit and the config digest per guest (the build output prints both).
* **Image identity rule.** Pin and compare the **config digest**, and call it that: never "the image ID". The build box uses containerd's image store,
  where `docker image inspect .Id` reports the *manifest-list* digest (`sha256:2191c857...` for this build); a classic store reports a different `.Id`
  after `docker load` (`sha256:5bc240ae...`). The config digest `sha256:5bc240aee166a43b1ade35fa182d50df079e2b75d560ad3906ab65196fc6210d`
  (from `docker save <tag> | tar -xO manifest.json`, the `Config` blob name) is identical on both, and is what `build.sh` prints and the compose file pins.

**Provenance is a decision.** We deliberately build the 2.4.x **tag** to match the Formance Ledger 2.4.12 the box dev stack already runs. Moving to
this fork's default branch (the 3.x line) is a decision with a data migration, not a pull. Proof of what is deployed is the binary's own report:
`Version: v2.4.12  Commit: f43a7078e7e1b9f6a354307ef994431593bf57e0` (and `/_info` after bring-up); the image config digest
(`sha256:5bc240aee166a43b1ade35fa182d50df079e2b75d560ad3906ab65196fc6210d` for this build) is a config digest, not a registry digest (and not "the image ID").

**What the config-digest pin does and does not prove (measured).** It identifies **one built artefact**, not a recipe. The image config embeds a creation time, so two builds of the same
commit differ: a second `docker build --no-cache` of `f43a7078` on the same box (2026-12-05, about 26 minutes after the first) produced config digest
`sha256:8c3e877b00242304217317e8394e4e0d0ca1ff57272d0c2643d7415d84067486`, not `sha256:5bc240ae...`. **Rebuild reproducibility is therefore NOT verified (measured: it does not hold bit-for-bit).**
A rebuild needs a re-pin and a fresh parity run; the digest also resolves only where the image was loaded (classic store after `docker load`), never from a registry. The reproducible evidence is
the binary's own `Version`/`Commit` report and `/_info`, not the digest.

## Source of truth and parity (zero drift)

* docker compose for both environments (k8s is not a target today). `compose.yaml` is the single stack; `envs/staging.vars` and
  `envs/production.vars` hold declared values only (endpoint, memory, secret **slot path**); never secrets. Named `.vars`, not `.env`: the agent
  tooling's machine floor refuses any path containing `.env` (a gate false positive) and the Webfold API repo's `deploy/app` uses `.vars`.
* Third-party images are pinned by registry index digest: `postgres:16.15-alpine3.23` (what the box dev stack runs), `nginx:1.27-alpine`, `alpine:3.22`.
* `./parity.sh check` renders both environments with every variable in `parity.allow` replaced by a sentinel and fails on any remaining
  difference (image, service set, variable names, healthcheck, command, mounts); `./parity.sh selftest` has a positive control and seven negative
  controls, each of which must fail **with its expected message** (and never merely because compose cannot render the drifted file).
  **Claimed:** the rendered staging and production stacks are identical modulo the declared values. **Not claimed:** a running production: there
  is no production host and `production.vars` has never been deployed.
* This `parity.sh` is a complete copy of the logic in `webfold-saas-api` `deploy/stack/openmeter/parity.sh`: one source of truth per stack, no
  cross-repository path or symlink, on purpose. If you fix one, fix the other.

## Network (INTERIM, moves to VLAN 747)

**CT 601 runs staging; production is declared and render-verified only, and gets its own guest when a production host exists.** `guest/target.vars` is the
*destination attachment* of this one guest definition (vmid 601, `wf-formance`): staging and production cannot both run on it, and production will use a separate
guest definition when it is opened, not this one (parity is a render claim, not a deployment claim).

`create-guest.sh <guest vars>` creates the Proxmox LXC. The guest rule is **enforced in the script, not remembered**: cpulimit, cpuunits and memory are mandatory and
always passed, and `cpuunits` must be **20** unless `GUEST_CPUUNITS_OVERRIDE_REASON` names why not (`create-guest.sh --selftest` proves it refuses cpuunits 50 and a
missing cpulimit and accepts the real vars; `GUEST_DRY_RUN=1` validates a declaration without Proxmox). The OpenMeter and ai-gateway stacks in `webfold-saas-api` carry
the same enforcement in their own copies of the script: **duplicated rather than shared, on purpose**, because each repository is its own source of truth and a shared path
across repositories would be a hidden dependency; if the rule changes, change all three. `guest/interim.vars` is the lab net (bridge `vmbr0`); `guest/target.vars` is the destination (the VLAN-aware bridge on mini2, tag 747,
`10.7.47.0/24`); they differ in `GUEST_NET0` only, and the compose stack never changes. The router has no 747 gateway yet (owner-side) and the
bridge still carries the retired name (renaming it is a mini2 network change, an owner action): follow-ups.

**The lab-net lesson.** The lab net is effectively a /27 (`10.0.103.1`-`.30`). An address outside it has no route: a first attempt at `.60`
could not reach the gateway, `apt` hung in D state and mini1 (shared with live guests) went to load 10 / 83% IO pressure for about 15 minutes.
In use when written: `.1` gw, `.2` mini1, `.3` mini2, `.12`-`.15`, `.18`, `.22`, `.29`, `.24` wf-openmeter, **`.25` this guest**, `.26` reserved for
wf-aigw. Ping-scan before choosing, and bring guests up one at a time.

## Transport and trust boundary

The standalone Ledger has **no authentication of its own**. It sits on an internal network; the only published port is a token-gated nginx proxy
(`proxy.token` slot). The proxy speaks plain HTTP. In `production.vars` the app-facing endpoint is the **edge's https** address (TLS terminates at
the edge: a production prerequisite and a named follow-up) while `PROXY_PUBLISH` binds the guest's **internal** address, never `0.0.0.0`:
*internal cleartext gap, closes with the 747 move*. The proxy forwards `Authorization` upstream by design: whoever holds the token can use every
ledger operation (read, write, create ledgers); there is no per-consumer scoping.

## Who runs as which uid (and the matching slot modes)

Read from the running containers (`docker exec <c> id`) and the image config, not guessed. A slot or rendered file must be readable by exactly its consumer.

| service | uid in its container | files it reads | mode / owner of those files |
|---|---|---|---|
| `render` (one-shot) | 0 | slots `postgres.pass`, `proxy.token` | 0600 root (slots on the host) |
| `postgres` | entrypoint starts as 0 and drops to its own user | `postgres.pass` (via `POSTGRES_PASSWORD_FILE`) | 0600 root (read by the root entrypoint) |
| `ledger`, `worker` | **10001** (the image's `USER`) | `/rendered/postgres-uri` | **0400 uid 10001** (written by `render`) |
| `proxy` (nginx) | 0 (master) | `/rendered/proxy.conf` | 0600 root |

A non-root consumer cannot read a 0600 root file: the first bring-up mounted the 0600 root `postgres.pass` into the ledger, which got an empty password
(`password authentication failed for user ledger`). The fix is the 0400 uid-10001 `postgres-uri`. If an image's user changes, re-own the rendered file for it.

## Judgements recorded

* **Postgres auth:** `md5` host authentication and `sslmode=disable`, on an internal-only network (the `data` network is `internal: true`, nothing but the token-gated proxy is published).
  That is a deliberate interim judgement for the lab net and is revisited with the 747 network.
* **Where addresses live:** the vars files are the declared place for addresses, but only under allow-listed names: `parity.sh` fails on an address in any other variable, and on a floating tag,
  a hard-coded lab address or a retired name in the compose file and templates.
* **Build differences from the upstream Earthfile:** the same `cmd.Version` and `cmd.Commit` ldflags; `cmd.BuildDate=0` (not the build time), `-s -w` (strip), `-trimpath` and `CGO_ENABLED=0` are ours.
  The Dockerfile's first line is the syntax directive.

## Secrets handling

Slots (`postgres.pass`, `proxy.token`) are minted by `init-slots.sh` (0600, no value printed). The `render` service writes (with `umask 077`, by 0600
`sed -f` scripts and the shell's `printf` builtin, so no secret is on any command line) the proxy config (0600 root: the nginx master runs as uid 0) and
`postgres-uri` (**0400 owned by uid 10001**, the ledger image's `USER`, which is why the 0600 root slot itself cannot be mounted into the ledger). The
ledger and worker read that file and export `POSTGRES_URI` as an environment variable, never an argument. A first attempt that mounted the 0600 root slot
failed exactly that way (empty password, `password authentication failed`) and is the reason for this arrangement.

**Rule: any credential handed to a subprocess goes via stdin or a file (`curl -K -`, `-H @file`), never on an argv.** Argv is readable by every local user through
`/proc/<pid>/cmdline` while the process runs. A credential that is interpolated into text another tool parses (a curl config read with `-K -`, a `sed` program, a config
file) is CODE for that tool: check its shape first (the slots here are minted lowercase hex) and refuse anything else, rather than escaping. The tripwire is
`deploy/push-scope.sh --lint` in `webfold-ai/webfold-saas-api` (best-effort: the rule is the rule); a lint over this repository was clean at `0f894e315`. See the
OpenMeter stack's README in that repository for the worked example and the exposure that motivated it (a key on a curl command line).

## Bring-up

```sh
deploy/build.sh v2.4.12                                   # on a docker host with a checkout of this fork; prints commit, version, image config digest
docker save wf-ledger:v2.4.12 | gzip | ssh <guest> 'gunzip | docker load'      # delivery; record the loaded config digest on the guest (see the identity rule)
deploy/create-guest.sh deploy/guest/interim.vars          # on the Proxmox host; then install docker + the compose plugin in the guest
deploy/init-slots.sh deploy/envs/staging.vars             # on the guest
docker compose --env-file envs/staging.vars -f compose.yaml up -d
```

Health: proxy `/healthz` 200 without a token, everything else 401 without it; `/_info` (with the token) reports `v2.4.12`.
Consumer (the Webfold API) variables: `FORMANCE_URL` (the proxy endpoint), `FORMANCE_TOKEN` (the slot, via `FORMANCE_TOKEN_FILE`), `FORMANCE_LEDGER=wallets`,
`FORMANCE_ASSET=USD/2`, `FORMANCE_API_PREFIX=/v2` (same as the box dev stack). **Note:** the API only loads Formance in builds with the `prepaid-wallet`
cargo feature (`src/billing/mod.rs`, `cfg!(feature = "prepaid-wallet")`: a deferred product); a launch build ignores these variables.
