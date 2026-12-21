# Cozystack 1.8 compatibility

Cozystack 1.8 introduced the [Credentials API](https://cozystack.io/docs/v1.8/cozystack-api/credentials/) for managed PostgreSQL accounts. The old `postgres-<name>-credentials` Secret no longer contains a usable client password. A PostgreSQL account Secret contains a password verifier, which must not be used as a client credential.

## Managed PostgreSQL clients

LiteLLM, Langflow, JupyterHub, n8n and Open WebUI use the shared `cozyllm-managed-postgres` Helm library. When the Credential resource is advertised by the cluster, a namespaced bootstrap Job waits for a new managed account, mints a password and writes it directly to a chart-owned client Secret. The Job has access to only the individual Credential and Secret. It does not print the password. The account name and the version precondition follow the Credentials API.

The bootstrap is idempotent while the client Secret exists. It refuses to rotate a password issued by another identity, migrated from an earlier cluster, or revoked. For an existing database account, mint a client password separately when appropriate and supply a Secret containing that password.

- `database.existingSecret` and `database.existingSecretKey` (default `password`) use an existing Secret in the tenant namespace. LiteLLM exposes these settings under `postgres`.
- Without the Credential API the charts retain their previous legacy Secret reference.
- `database.password` is accepted for legacy database creation and the existing raw CNPG ComputePlane mode. Cozystack 1.8 ignores this property for managed Postgres accounts; the chart fails explicitly in that case instead of pretending to configure the password.
- ComputePlane Langflow and JupyterHub retain their existing CNPG path and generated credentials. `existingSecret` is intended for the managed, co-located Postgres path.

For local Helm rendering, build the chart's local dependency first with `helm dependency build <chart> --skip-refresh`. The CI workflow builds the same shared chart before linting and rendering the app charts. Git-based Flux chart artifacts must include the local library as a dependency. A future OCI publication must bundle the library in the application chart artifact.

## Other corrections

- Flux `source.toolkit.fluxcd.io/v1` HelmChart source references use their own namespace. The two Contrib references no longer carry the invalid `namespace` attribute.
- Nested HelmReleases inherit the parent application's Flux shard label when available.
- Langflow's frontend uses same-namespace DNS for its backend via a Flux post-render patch. A backend startup probe accommodates initial migrations; the wrapper has explicit, configurable backend resources.
- Open WebUI uses the management cluster DNS suffix (or an explicit override) and configurable resource defaults.
- Co-located JupyterHub uses a private ClusterIP proxy, a numeric notebook CPU value, KubeSpawner-compatible memory suffixes, API egress labels and explicit hub resources. A storage/namespace-enforcing network policy remains enabled and blocks cloud metadata. The privileged metadata init container and cluster-wide image pre-pullers are disabled in this mode. ComputePlane keeps its existing deployment path.
- n8n, Langflow and Open WebUI have resource defaults of 500m CPU and 2Gi memory, matching the application resource settings used for the earlier functional smoke tests. They remain configurable.

## Verification boundary

The previously observed failures and workarounds were reproduced in a Cozystack 1.8 laboratory using temporary resources, including successful application credentials minted through the API. The new shared library and app wrappers have static render and mocked bootstrap tests. They still require a fresh runtime smoke test from the revised charts and validation of the Flux dependency and upgrade path. Automatic password rotation, migration of existing application credentials, production authentication, availability under failure, and GPU inference are outside this change.
