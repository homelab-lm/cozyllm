# OCI marketplace catalog

Cozystack 1.8 supports the PackageSource marketplace alongside the Git and Helm bootstrap. The generator assembles the existing CozyLLM charts into one self-contained OCI catalog, with two PackageSources:

| PackageSource | Components |
| --- | --- |
| `homelab.cozyllm-free` | vLLM, LiteLLM, ComfyUI, JupyterHub, Langflow, ComfyUI ComputePlane workload, and platform registration |
| `homelab.cozyllm-contrib` | n8n, Open WebUI, and platform registration |

Contrib remains an explicit opt-in to the vendors' licensing terms. The original charts remain the source of application configuration. The generated catalog vendors the same managed PostgreSQL library into every applicable chart, so Flux does not need a path outside the OCI artifact. It changes registration `chartRef` values to the corresponding `ExternalArtifact` and uses an external artifact for the ComfyUI ComputePlane workload. External vendor HelmRepositories remain necessary. Both administrative registration components are marked privileged because they create namespaces and platform-level registrations and, in Free, aggregated ClusterRoles. HolmesGPT remains an optional administrative component, disabled by default.

## Build and validate

Run from the repository root with Python 3 and the Cozystack 1.8 `cozypkg` CLI. The output directory must not exist, so the generator never overwrites a previous build.

```bash
python3 scripts/build-oci-catalog.py --output /tmp/cozyllm-catalog
cozypkg validate /tmp/cozyllm-catalog --helm-lint
```

The build does not connect to Kubernetes. Its output is disposable and should not be committed. Publish it to an OCI registry that the management cluster can access using an immutable release tag. Provide the actual git source URL and commit of the build for provenance.

```bash
cozypkg push oci://REGISTRY/ORG/cozyllm:VERSION \
  --path /tmp/cozyllm-catalog \
  --source https://github.com/homelab-lm/cozyllm \
  --revision COMMIT \
  --helm-lint --reproducible
```

## Connect and migrate an existing installation

Connect the OCI reference through Admin → Repositories (with a registry pull Secret if required), or use `cozypkg tap`. Connecting alone only materializes PackageSources. The two sources are separate rows belonging to the same OCIRepository.

The Git-bootstrap installation and OCI registration use the same ApplicationDefinition names. Do not activate the OCI Packages while the old Git registration still owns those definitions. Check for application instances and data, obtain authorization for any cleanup or migration, and preserve the exact previous source and release for rollback. When the existing catalog has no instances, uninstall its registration releases first, wait for their resources to disappear, then activate the two OCI Packages with variant `default`. The two registration releases should become Ready and the seven application types should return to the Marketplace. Verify all artifact references, permissions and source digest. Do not create applications as part of catalog registration.

This change changes catalog distribution only. Application runtime compatibility, licenses and GPU availability have the same constraints as the source charts. Static validation is not an end-to-end provision test.
