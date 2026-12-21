#!/usr/bin/env python3
"""Assemble the existing CozyLLM charts as one Cozystack OCI marketplace tree.

The Git bootstrap remains available. Free and Contrib are distinct PackageSources
in the same published OCI artifact so that vendor-licensed apps stay opt-in.
The output is generated from the existing charts, not a second implementation.
"""
import argparse
import json
import re
import shutil
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[1]
CATALOGS = {
    "free": ("vllm-inference", "litellm", "comfyui", "jupyterhub", "langflow"),
    "contrib": ("n8n", "open-webui"),
}
CREDENTIAL_APPS = {"litellm", "jupyterhub", "langflow", "n8n", "open-webui"}


def artifact_name(section, component):
    return f"homelab-cozyllm-{section}-default-{component}"


def source_name(section):
    return f"homelab.cozyllm-{section}"


def copy_chart(source, destination):
    shutil.copytree(source, destination, ignore=shutil.ignore_patterns("charts", "Chart.lock", "__pycache__", ".DS_Store"))


def replace_exact(path, old, new):
    content = path.read_text()
    if content.count(old) != 1:
        raise ValueError(f"Expected exactly one matching reference in {path}")
    path.write_text(content.replace(old, new))


def assemble_app(section, app, packages):
    destination = packages / "apps" / app
    copy_chart(REPOSITORY / section / "packages" / "apps" / app, destination)
    if app in CREDENTIAL_APPS:
        # OCI artifacts must be self-contained. Vendor the same library chart
        # rather than including a dependency path outside the package tree.
        lib = destination / "charts" / "cozyllm-managed-postgres"
        copy_chart(REPOSITORY / "common" / "managed-postgres", lib)
        replace_exact(destination / "Chart.yaml", "repository: file://../../../../common/managed-postgres", 'repository: ""')
    if app == "comfyui":
        replace_exact(
            destination / "templates" / "comfyui.yaml",
            "kind: HelmChart\n    name: cozyllm-comfyui-workload\n    namespace: cozy-public",
            "kind: ExternalArtifact\n    name: " + artifact_name("free", "comfyui-workload") + "\n    namespace: cozy-system",
        )
    return {"name": app, "path": f"apps/{app}"}


def assemble_registration(section, packages):
    destination = packages / "system" / f"cozyllm-{section}-rd"
    copy_chart(REPOSITORY / section / "packages" / "core" / "platform", destination)
    shutil.copyfile(REPOSITORY / section / "NOTICE", destination / "NOTICE")
    shutil.copyfile(REPOSITORY / "LICENSE", destination / "LICENSE")
    templates = destination / "templates"
    # Source-controller HelmCharts are used by the existing Git bootstrap;
    # the package controller now materializes the corresponding artifacts.
    (templates / "helmcharts.yaml").unlink()
    rd_template = templates / "cozyrds.yaml"
    definitions = re.split(r"(?m)^---\s*$", rd_template.read_text())
    rd_template.unlink()
    assets = destination / "cozyrds"
    assets.mkdir()
    seen = set()
    for doc in definitions:
        if not doc.strip():
            continue
        match = re.search(r"(?m)^metadata:\n  name: ([a-z0-9-]+)\s*$", doc)
        if not match or "kind: ApplicationDefinition" not in doc:
            raise ValueError(f"Unexpected registration document in {section}")
        app = match.group(1)
        if app not in CATALOGS[section] or app in seen:
            raise ValueError(f"Unexpected or duplicate app {app}")
        prefix = "cozyllm-" if section == "free" else "cozyllm-contrib-"
        old = f"kind: HelmChart\n      name: {prefix}{app}\n      namespace: cozy-public"
        new = f"kind: ExternalArtifact\n      name: {artifact_name(section, app)}\n      namespace: cozy-system"
        if doc.count(old) != 1:
            raise ValueError(f"Unrecognized chartRef for {app}")
        (assets / f"{app}.yaml").write_text(doc.strip().replace(old, new) + "\n")
        seen.add(app)
    if seen != set(CATALOGS[section]):
        raise ValueError(f"Missing registration assets in {section}: {seen}")
    (templates / "cozyrd.yaml").write_text('{{- range $path, $_ := .Files.Glob "cozyrds/*" }}\n---\n{{ $.Files.Get $path }}\n{{- end }}\n')
    # The original platform chart creates namespaces and tenant aggregate
    # ClusterRoles; the install component is explicitly marked privileged.
    return {
        "name": f"cozyllm-{section}-rd",
        "path": f"system/cozyllm-{section}-rd",
        "install": {"namespace": "cozy-system", "privileged": True},
    }


def write_source(section, components, packages):
    destination = packages / "core" / "platform" / "sources"
    destination.mkdir(parents=True, exist_ok=True)
    source = {
        "apiVersion": "cozystack.io/v1alpha1",
        "kind": "PackageSource",
        "metadata": {"name": source_name(section)},
        "spec": {
            "sourceRef": {"kind": "OCIRepository", "name": "cozyllm-packages", "namespace": "cozy-system", "path": "/"},
            "variants": [{"name": "default", "components": components}],
        },
    }
    # JSON is valid YAML, and keeps the generator dependency-free.
    (destination / f"cozyllm-{section}.yaml").write_text(json.dumps(source, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="New output directory, never overwrites an existing catalog")
    args = parser.parse_args()
    output = args.output.resolve()
    if output.exists():
        parser.error(f"Output directory already exists: {output}")
    packages = output / "packages"
    packages.mkdir(parents=True)
    for section, apps in CATALOGS.items():
        components = [assemble_app(section, app, packages) for app in apps]
        if section == "free":
            copy_chart(REPOSITORY / "free" / "packages" / "system" / "comfyui-workload", packages / "system" / "comfyui-workload")
            components.append({"name": "comfyui-workload", "path": "system/comfyui-workload"})
        components.append(assemble_registration(section, packages))
        write_source(section, components, packages)
        print(f"{source_name(section)}: {len(apps)} applications, {len(components)} components")
    shutil.copyfile(REPOSITORY / "LICENSE", output / "LICENSE")
    (output / "README.md").write_text("# CozyLLM OCI catalog\n\nGenerated from the CozyLLM fork. Free and Contrib are separate PackageSources; vendor terms still apply to Contrib.\n")
    print(output)


if __name__ == "__main__":
    main()
