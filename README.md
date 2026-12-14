# homelab-oidc

Public OIDC discovery documents for the homelab Kubernetes cluster's
service-account token issuer, served at **https://oidc.h4h.dev**.

Microsoft Entra (and any other OIDC relying party) reads these files to verify
tokens that cluster ServiceAccounts present through workload identity
federation. That lets in-cluster workloads, such as the Crossplane Entra
provider, sign in to Entra without a stored client secret.

| Path | Contents |
|---|---|
| `/.well-known/openid-configuration` | Issuer URL and where to find the keys |
| `/openid/v1/jwks` | The cluster's service-account **public** signing keys |

## Why this repo is public

Everything here is public by design: OIDC discovery only works if the relying
party can fetch it. There are no secrets in this repo, and `update.sh` refuses
to publish any key containing private fields. The infrastructure repo itself
stays private.

## Updating

The keys change only when the cluster's service-account signing key changes
(a Talos secrets rotation, or a rebuild from new secrets). Restoring from the
saved Talos secrets keeps the same key.

```sh
./update.sh          # fetch keys from the cluster, commit and push if changed
./update.sh --check  # change nothing; exit 1 if the site and the cluster differ
```

Needs `kubectl` (context `admin@homelab`, override with `KUBE_CONTEXT`), `jq`,
`git` and `curl`. Pushing to `main` deploys `site/` with GitHub Pages.

When rotating the signing key, have the API server accept both the old and new
keys first, run `./update.sh` (the JWKS then lists both), and only remove the
old key once nothing still holds a token signed with it.
