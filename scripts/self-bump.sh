#!/usr/bin/env bash
# Self-bump of Formula/poisonzero.rb to the latest public PoisonZero release.
#
# Run by .github/workflows/bump.yml (hourly + manual). No secrets: everything
# it reads is public, and the commit is pushed with the repo's own GITHUB_TOKEN
# by the workflow, not by this script.
#
# Hosts: GitHub-hosted runners get "403 (cf-mitigated: challenge)" from
# Cloudflare on dl.poison0.com (bot protection on datacenter IPs; seen in run
# 47354283404 and in core's latest-links check). poisonzero.com/dl is served by
# the website on Google (not Cloudflare) and answers runners. So metadata
# (latest/VERSION, SHA256SUMS, SHA256SUMS.bundle) is read from
# poisonzero.com/dl first, dl.poison0.com second. Binaries on poisonzero.com/dl
# are 302s to dl.poison0.com; see step 4 for how presence is proven.
#
# Steps:
#   1. read latest/VERSION (plain "1.2.3", no "v")
#   2. stop unless it is a final x.y.z release strictly newer than the formula
#      (never downgrade, never a release candidate)
#   3. download v<ver>/SHA256SUMS + SHA256SUMS.bundle and verify the cosign
#      keyless signature: it must come from the core release workflow at tag
#      v<ver> (GitHub Actions OIDC)
#   4. check that the five assets the formula downloads exist under
#      https://poisonzero.com/dl/v<ver>/ (200, or 302 to dl.poison0.com which
#      answers 200). If Cloudflare refuses this network on dl.poison0.com, the
#      proof is poisonzero.com/dl/latest/downloads.json: the release writes it
#      LAST, after every file is in v<ver>/ in both stores; it must name <ver>
#      and the four binaries with exactly the SHA-256 of the verified
#      SHA256SUMS. Else: not published yet, try again next run.
#   5. regenerate the formula with scripts/update-homebrew-formula.js (a
#      vendored copy of the core generator; it fails if an asset is missing
#      from SHA256SUMS)
#
# Env: COSIGN (cosign binary, default "cosign"), BASES (space-separated
# metadata hosts, tried in order, default "https://poisonzero.com/dl
# https://dl.poison0.com"), FORMULA (default Formula/poisonzero.rb).
# Writes "changed=true|false" and "version=<ver>" to $GITHUB_OUTPUT if set.
set -euo pipefail

BASES="${BASES:-https://poisonzero.com/dl https://dl.poison0.com}"
FORMULA="${FORMULA:-Formula/poisonzero.rb}"
COSIGN="${COSIGN:-cosign}"
ASSET_BASE="https://poisonzero.com/dl"
R2_BASE="https://dl.poison0.com"
UA="poisonzero-homebrew-tap-selfbump (+https://github.com/poisonzero-com/homebrew-tap)"
IDENTITY_PREFIX="https://github.com/poisonzero-com/poisonzero/.github/workflows/release.yml@refs/tags/v"
OIDC_ISSUER="https://token.actions.githubusercontent.com"
BINARIES="poisonzero-darwin-arm64 poisonzero-darwin-amd64 poisonzero-linux-arm64 poisonzero-linux-amd64"
here="$(cd "$(dirname "$0")" && pwd)"

out() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
}

# get URL FILE: GET with our user agent; on failure print the URL and status.
get() {
  local code
  code="$(curl -sS -A "$UA" --retry 3 --max-time 60 -o "$2" -w '%{http_code}' "$1" || true)"
  if [ "$code" != "200" ]; then
    echo "GET $1 failed: HTTP ${code:-000}" >&2
    return 1
  fi
}

# get_meta PATH FILE: PATH from the first host in BASES that answers 200.
get_meta() {
  local b
  for b in $BASES; do
    if get "$b/$1" "$2"; then return 0; fi
  done
  echo "no host in [$BASES] served $1" >&2
  return 1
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

not_yet() {
  echo "$1: not published yet, retry next run"
  out "changed=false"
  exit 0
}

semver='^[0-9]+\.[0-9]+\.[0-9]+$'

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

get_meta latest/VERSION "$work/VERSION"
latest="$(tr -d ' \r\n' < "$work/VERSION")"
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

get_meta "v$latest/SHA256SUMS" "$work/SHA256SUMS"
get_meta "v$latest/SHA256SUMS.bundle" "$work/SHA256SUMS.bundle"

"$COSIGN" verify-blob \
  --bundle "$work/SHA256SUMS.bundle" \
  --certificate-identity "${IDENTITY_PREFIX}${latest}" \
  --certificate-oidc-issuer "$OIDC_ISSUER" \
  "$work/SHA256SUMS"

# Presence of the assets (HEAD, one hop at a time; the only redirect accepted
# is the one to the same file on dl.poison0.com).
refused=""
for f in $BINARIES THIRD_PARTY_LICENSES; do
  url="$ASSET_BASE/v$latest/$f"
  hop="$(curl -sS -A "$UA" -o /dev/null -I --max-time 30 -w '%{http_code} %{redirect_url}' "$url" || true)"
  code="${hop%% *}"
  loc="${hop#* }"
  if [ "$code" = "200" ]; then continue; fi
  if [ "$code" != "302" ] || [ "$loc" != "$R2_BASE/v$latest/$f" ]; then
    not_yet "$url answers ${code:-000} ${loc}"
  fi
  code="$(curl -sS -A "$UA" -o /dev/null -I --max-time 30 -D "$work/h" -w '%{http_code}' "$loc" || true)"
  if [ "$code" = "200" ]; then continue; fi
  if [ "$code" = "403" ] && grep -qiE '^(cf-mitigated:|server: *cloudflare)' "$work/h"; then
    echo "$loc: HTTP 403 from Cloudflare ($(grep -i '^cf-mitigated:' "$work/h" | tr -d '\r' || true)), this network is refused"
    refused="$refused $f"
    continue
  fi
  not_yet "$loc answers ${code:-000}"
done

if [ -n "$refused" ]; then
  echo "proving presence of [$refused ] via $ASSET_BASE/latest/downloads.json"
  get "$ASSET_BASE/latest/downloads.json" "$work/downloads.json" || not_yet "$ASSET_BASE/latest/downloads.json"
  if ! node -e '
    const fs = require("fs");
    const [doc, sums, ver, ...files] = process.argv.slice(1);
    const d = JSON.parse(fs.readFileSync(doc, "utf8"));
    const want = new Map();
    for (const line of fs.readFileSync(sums, "utf8").split("\n")) {
      const m = /^([0-9a-f]{64})\s+\*?(\S+)$/.exec(line.trim());
      if (m) want.set(m[2], m[1]);
    }
    if (!d.daemon || d.daemon.version !== ver) {
      console.log(`downloads.json names daemon ${d.daemon && d.daemon.version}, not ${ver}`);
      process.exit(1);
    }
    const named = new Map(Object.values(d.daemon.files || {}).map((e) => [e.file, e.sha256]));
    for (const f of files) {
      if (!want.has(f)) { console.log(`${f} missing from SHA256SUMS`); process.exit(1); }
      if (named.get(f) !== want.get(f)) { console.log(`${f}: downloads.json ${named.get(f)} != SHA256SUMS ${want.get(f)}`); process.exit(1); }
    }
    console.log(`downloads.json names ${ver} with the signed SHA-256 of ${files.join(", ")}`);
  ' "$work/downloads.json" "$work/SHA256SUMS" "$latest" $BINARIES; then
    not_yet "$ASSET_BASE/latest/downloads.json does not prove v$latest"
  fi
fi

node "$here/update-homebrew-formula.js" "$latest" "$work/SHA256SUMS" "$work/poisonzero.rb"
mv "$work/poisonzero.rb" "$FORMULA"
out "changed=true"
