{{- define "cozyllm.postgres.bootstrapScript" -}}
"""Mint a credential for one managed account and persist it in one client Secret.

This job owns only newly provisioned accounts. Existing externally issued or
migrated credentials require an existingSecret to avoid unrequested rotation.
"""
import base64
import json
import os
import ssl
import time
import urllib.error
import urllib.request

NAMESPACE = os.environ["POD_NAMESPACE"]
HOLDER = os.environ["POD_UID"]
SERVICE_ACCOUNT = os.environ["SERVICE_ACCOUNT"]
CLIENT_SECRET = os.environ["CLIENT_SECRET"]
CREDENTIAL = os.environ["CREDENTIAL_NAME"]
LOCK = "cozyllm.io/credential-bootstrap-holder"
LOCK_UNTIL = "cozyllm.io/credential-bootstrap-until"
HOST = os.environ["KUBERNETES_SERVICE_HOST"]
PORT = os.environ.get("KUBERNETES_SERVICE_PORT_HTTPS", "443")
if ":" in HOST and not HOST.startswith("["):
    HOST = f"[{HOST}]"
ROOT = f"https://{HOST}:{PORT}"
SA = "/var/run/secrets/kubernetes.io/serviceaccount"
CONTEXT = ssl.create_default_context(cafile=SA + "/ca.crt")
SECRET_PATH = f"/api/v1/namespaces/{NAMESPACE}/secrets/{CLIENT_SECRET}"
CRED_PATH = f"/apis/core.cozystack.io/v1alpha1/namespaces/{NAMESPACE}/credentials/{CREDENTIAL}"
IDENTITY = f"system:serviceaccount:{NAMESPACE}:{SERVICE_ACCOUNT}"


def call(path, method="GET", body=None, media="application/json"):
    # Re-read the projected token for the lifetime of the pod.
    with open(SA + "/token", encoding="utf-8") as file:
        token = file.read().strip()
    request = urllib.request.Request(
        ROOT + path,
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": "Bearer " + token, "Content-Type": media,
                 "Accept": "application/json"},
    )
    with urllib.request.urlopen(request, context=CONTEXT, timeout=10) as response:
        return json.load(response)


def patch_secret(secret, data=None, locked=True):
    patch = {
        "metadata": {
            "resourceVersion": secret["metadata"]["resourceVersion"],
            "annotations": {
                LOCK: HOLDER if locked else None,
                LOCK_UNTIL: str(int(time.time()) + 60) if locked else None,
            },
        },
    }
    if data is not None:
        patch["data"] = data
    return call(SECRET_PATH, "PATCH", patch, "application/merge-patch+json")


def can_mint(credential):
    state = credential.get("status", {}).get("password") or {}
    if state.get("origin") == "NotIssued":
        return True
    # Recover a mint response lost while this same bootstrap identity ran,
    # without rotating an account issued by an operator or another client.
    return state.get("origin") == "Minted" and state.get("by") == IDENTITY


def main():
    deadline = time.monotonic() + 360
    while time.monotonic() < deadline:
        try:
            secret = call(SECRET_PATH)
            if secret.get("data", {}).get("password"):
                print("Client Secret already initialized; password untouched", flush=True)
                return
            call(CRED_PATH)  # The database operator creates the account asynchronously.
            annotations = secret["metadata"].get("annotations") or {}
            if annotations.get(LOCK) not in (None, HOLDER) and int(annotations.get(LOCK_UNTIL, "0")) > time.time():
                time.sleep(3)
                continue
            locked = patch_secret(secret)
            # Read again under the lock and include Cozystack's version precondition
            # to avoid minting over changes made by an external operator.
            credential = call(CRED_PATH)
            if not (credential.get("status", {}).get("password") or {}).get("origin"):
                patch_secret(locked, locked=False)
                time.sleep(3)
                continue
            if not can_mint(credential):
                patch_secret(locked, locked=False)
                raise SystemExit("Account already issued or migrated; configure an existingSecret. No password rotated.")
            issued = call(CRED_PATH + "/mint", "POST", {
                "apiVersion": "core.cozystack.io/v1alpha1",
                "kind": "CredentialRequest",
                "spec": {"preconditions": {"resourceVersion": credential["metadata"]["resourceVersion"]}},
            })["status"]
            password = issued.get("password")
            username = issued.get("username")
            if not password or not username:
                raise ValueError("Incomplete credential response")
            data = {key: base64.b64encode(value.encode()).decode()
                    for key, value in {"password": password, "username": username}.items()}
            patch_secret(locked, data=data, locked=False)
            print("Client credential minted and saved", flush=True)
            return
        except urllib.error.HTTPError as error:
            if error.code in (401, 403):
                raise SystemExit(f"API authorization denied ({error.code})")
            if error.code not in (404, 409, 429, 500, 502, 503, 504):
                raise SystemExit(f"Unexpected API response ({error.code})")
            print(f"Waiting for reconciliation (HTTP {error.code})", flush=True)
        except (urllib.error.URLError, TimeoutError, ValueError):
            print("Waiting for API/account convergence", flush=True)
        time.sleep(5)
    raise SystemExit("Credential bootstrap timed out")


if __name__ == "__main__":
    main()
{{- end -}}
