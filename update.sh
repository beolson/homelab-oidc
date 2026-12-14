#!/usr/bin/env bash
# Publish the homelab cluster's service-account public keys as an OIDC issuer.
#
#   ./update.sh          fetch the keys from the cluster, rebuild site/, commit and push if changed
#   ./update.sh --check  change nothing; exit 1 if the live cluster and the published site differ
#
# Only public key material is ever written. The script refuses to publish a key
# with any field outside the public JWK set (n, e, x, y, ...).
set -euo pipefail

ISSUER="${ISSUER:-https://oidc.h4h.dev}"
KUBE_CONTEXT="${KUBE_CONTEXT:-admin@homelab}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SITE="$ROOT/site"
DISCOVERY="$SITE/.well-known/openid-configuration"
JWKS="$SITE/openid/v1/jwks"

mode=update
case "${1:-}" in
  "") ;;
  --check) mode=check ;;
  -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
esac

die() { echo "error: $*" >&2; exit 2; }

for cmd in kubectl jq git curl; do
  command -v "$cmd" >/dev/null || die "$cmd is not installed"
done

kubectl config get-contexts "$KUBE_CONTEXT" >/dev/null 2>&1 \
  || die "kubectl context '$KUBE_CONTEXT' not found (set KUBE_CONTEXT to override)"

# --- fetch and validate the live keys --------------------------------------
live_jwks="$(kubectl --context "$KUBE_CONTEXT" get --raw /openid/v1/jwks)" \
  || die "could not read /openid/v1/jwks from the cluster"

echo "$live_jwks" | jq -e '
  (.keys | type == "array" and length > 0)
  and all(.keys[];
        (.kty == "RSA" or .kty == "EC")
        and ((keys - ["kty","kid","use","alg","n","e","crv","x","y"]) | length == 0))
' >/dev/null || die "JWKS failed validation (empty, unknown key type, or non-public fields) - refusing to publish"

live_jwks="$(echo "$live_jwks" | jq -S .)"
live_discovery="$(jq -nS --arg iss "$ISSUER" '{
  issuer: $iss,
  jwks_uri: ($iss + "/openid/v1/jwks"),
  response_types_supported: ["id_token"],
  subject_types_supported: ["public"],
  id_token_signing_alg_values_supported: ["RS256"]
}')"

cluster_issuer="$(kubectl --context "$KUBE_CONTEXT" get --raw /.well-known/openid-configuration | jq -r .issuer)"
if [[ "$cluster_issuer" != "$ISSUER" ]]; then
  echo "note: the cluster still issues tokens as '$cluster_issuer', not '$ISSUER'." >&2
  echo "      Entra will not accept its tokens until the Talos service-account-issuer is changed." >&2
fi

# --- check mode: compare live against what the site actually serves --------
if [[ "$mode" == check ]]; then
  published_jwks="$(curl -fsSL "$ISSUER/openid/v1/jwks" | jq -S .)" \
    || die "could not fetch $ISSUER/openid/v1/jwks"
  published_discovery="$(curl -fsSL "$ISSUER/.well-known/openid-configuration" | jq -S .)" \
    || die "could not fetch $ISSUER/.well-known/openid-configuration"
  if [[ "$live_jwks" == "$published_jwks" && "$live_discovery" == "$published_discovery" ]]; then
    echo "in sync: $ISSUER matches the cluster"
    exit 0
  fi
  echo "DRIFT: $ISSUER does not match the cluster - run ./update.sh" >&2
  diff <(echo "$published_jwks") <(echo "$live_jwks") >&2 || true
  exit 1
fi

# --- update mode -------------------------------------------------------------
cd "$ROOT"
[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || die "not on main"
git diff --quiet && git diff --cached --quiet || die "working tree has uncommitted changes"
git pull --ff-only --quiet

mkdir -p "$(dirname "$DISCOVERY")" "$(dirname "$JWKS")"
echo "$live_discovery" > "$DISCOVERY"
echo "$live_jwks" > "$JWKS"

if git diff --quiet -- site && [[ -z "$(git status --porcelain -- site)" ]]; then
  echo "up to date: nothing to publish"
  exit 0
fi

git --no-pager diff -- site
git add site
kids="$(echo "$live_jwks" | jq -r '[.keys[].kid] | join(", ")')"
git commit --quiet -m "Publish service-account keys ($kids)"
git push --quiet
echo "pushed - GitHub Pages will deploy in about a minute; verify with ./update.sh --check"
