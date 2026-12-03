#!/usr/bin/env bash
# Self-bump of Formula/poisonzero.rb to the latest public PoisonZero release.
#
# Run by .github/workflows/bump.yml (hourly + manual). No secrets: everything
# it reads is public, and the commit is pushed with the repo's own GITHUB_TOKEN
# by the workflow, not by this script.
#
# Steps:
#   1. read <BASE>/latest/VERSION (plain "1.2.3", no "v")
#   2. stop unless it is a final x.y.z release strictly newer than the formula
#      (never downgrade, never a release candidate)
#   3. download <BASE>/v<ver>/SHA256SUMS + SHA256SUMS.bundle and verify the
#      cosign keyless signature: it must come from the core release workflow
#      at tag v<ver> (GitHub Actions OIDC)
#   4. check that the five assets the formula downloads answer on
#      https://poisonzero.com/dl/v<ver>/ (else: try again next hour)
#   5. regenerate the formula with scripts/update-homebrew-formula.js (a
#      vendored copy of the core generator; it fails if an asset is missing
#      from SHA256SUMS)
#
# Env: COSIGN (cosign binary, default "cosign"), BASE (default
# https://dl.poison0.com), FORMULA (default Formula/poisonzero.rb).
# Writes "changed=true|false" and "version=<ver>" to $GITHUB_OUTPUT if set.
set -euo pipefail

BASE="${BASE:-https://dl.poison0.com}"
FORMULA="${FORMULA:-Formula/poisonzero.rb}"
COSIGN="${COSIGN:-cosign}"
ASSET_BASE="https://poisonzero.com/dl"
IDENTITY_PREFIX="https://github.com/poisonzero-com/poisonzero/.github/workflows/release.yml@refs/tags/v"
OIDC_ISSUER="https://token.actions.githubusercontent.com"
here="$(cd "$(dirname "$0")" && pwd)"

out() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
}

# newer A B: true if A > B (both x.y.z, numeric per component).
newer() {
  local IFS=.
  local -a a=($1) b=($2)
  local i
  for i in 0 1 2; do
    if ((10#${a[i]} > 10#${b[i]})); then return 0; fi
    if ((10#${a[i]} < 10#${b[i]})); then return 1; fi
  done
  return 1
}

semver='^[0-9]+\.[0-9]+\.[0-9]+$'

latest="$(curl -fsS --retry 3 --max-time 30 "$BASE/latest/VERSION" | tr -d ' \r\n')"
latest="${latest#v}"
if ! [[ "$latest" =~ $semver ]]; then
  echo "latest/VERSION is not a final x.y.z release: '$latest'" >&2
  exit 1
fi

current="$(sed -n 's/^  version "\(.*\)"$/\1/p' "$FORMULA" | head -n 1)"
if ! [[ "$current" =~ $semver ]]; then
  echo "cannot read the version from $FORMULA: '$current'" >&2
  exit 1
fi

echo "formula: $current, latest release: $latest"
out "version=$latest"
if ! newer "$latest" "$current"; then
  echo "nothing to do (latest is not newer than the formula)"
  out "changed=false"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsS --retry 3 --max-time 60 -o "$work/SHA256SUMS" "$BASE/v$latest/SHA256SUMS"
curl -fsS --retry 3 --max-time 60 -o "$work/SHA256SUMS.bundle" "$BASE/v$latest/SHA256SUMS.bundle"

"$COSIGN" verify-blob \
  --bundle "$work/SHA256SUMS.bundle" \
  --certificate-identity "${IDENTITY_PREFIX}${latest}" \
  --certificate-oidc-issuer "$OIDC_ISSUER" \
  "$work/SHA256SUMS"

for f in poisonzero-darwin-arm64 poisonzero-darwin-amd64 poisonzero-linux-arm64 poisonzero-linux-amd64 THIRD_PARTY_LICENSES; do
  code="$(curl -sS -o /dev/null -I -L --max-time 30 -w '%{http_code}' "$ASSET_BASE/v$latest/$f" || true)"
  if [ "$code" != "200" ]; then
    echo "$ASSET_BASE/v$latest/$f answers $code: not published yet, retry next run"
    out "changed=false"
    exit 0
  fi
done

node "$here/update-homebrew-formula.js" "$latest" "$work/SHA256SUMS" "$work/poisonzero.rb"
mv "$work/poisonzero.rb" "$FORMULA"
out "changed=true"
