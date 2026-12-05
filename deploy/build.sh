#!/usr/bin/env bash
# Build the Webfold ledger image FROM THIS FORK at a ref that carries the wanted release (default v2.4.12). Run in a checkout of the
# fork on a docker host (not a workstation). The release tag is NOT an ancestor of the fork's default branch (the default branch is on
# the 3.x line), so the source is taken with `git archive <ref>`, never from the working tree; this file and the Dockerfile come from
# the deploy/ directory of whatever branch is checked out.
# usage: deploy/build.sh [ref]       prints the built commit sha, the version the binary reports, and the image config digest
set -euo pipefail
ref=${1:-v2.4.12}
root=$(git rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse "${ref}^{commit}")
[ "$(git -C "$root" describe --tags --exact-match "$sha" 2>/dev/null | grep -Fx "$ref" || true)" = "$ref" ] \
  || { echo "REFUSED: $ref does not exactly describe commit $sha (the image must be built from a commit that carries it)" >&2; exit 2; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git -C "$root" archive "$sha" | tar -x -C "$tmp"
docker build -f "$root/deploy/Dockerfile" --build-arg LEDGER_VERSION="$ref" --build-arg LEDGER_COMMIT="$sha" -t "wf-ledger:$ref" "$tmp"
echo "built fork commit: $sha ($ref)"
echo "binary reports: $(docker run --rm --entrypoint /usr/bin/ledger "wf-ledger:$ref" version 2>&1 | tr '\n' ' ')"
echo "image config digest (pin and compare THIS; not the .Id of the local store): sha256:$(docker save "wf-ledger:$ref" | tar -xO manifest.json | sed -n 's/.*"Config":"blobs\/sha256\/\([0-9a-f]*\)".*/\1/p')   (an image ID, not a registry digest; 'docker image inspect .Id' is the manifest-list digest on a containerd-backed store and differs)"
