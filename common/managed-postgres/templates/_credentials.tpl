{{/* Nested HelmReleases should use the same Flux shard as the application
     release when the platform has already assigned one. */}}
{{- define "cozyllm.flux.shardLabels" -}}
{{- $outer := lookup "helm.toolkit.fluxcd.io/v2" "HelmRelease" .Release.Namespace .Release.Name -}}
{{- if and $outer $outer.metadata $outer.metadata.labels -}}
  {{- with index $outer.metadata.labels "sharding.fluxcd.io/key" -}}
sharding.fluxcd.io/key: {{ . | quote }}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/* The Credential API exists in Cozystack 1.8+. Keep the legacy Secret
     reference on clusters that do not advertise the resource. */}}
{{- define "cozyllm.postgres.mintAPI" -}}
{{- if .root.Capabilities.APIVersions.Has "core.cozystack.io/v1alpha1/Credential" -}}true{{- end -}}
{{- end -}}

{{- define "cozyllm.postgres.credentialName" -}}
{{- printf "postgres-%s.%s" .database (regexReplaceAll "[^a-z0-9-]" (lower .settings.user) "-") -}}
{{- end -}}

{{- define "cozyllm.postgres.bootstrapName" -}}
{{- printf "%s-pg-client-%s" (.root.Release.Name | trunc 36 | trimSuffix "-") (include "cozyllm.postgres.credentialName" . | sha256sum | trunc 8) -}}
{{- end -}}

{{- define "cozyllm.postgres.secretName" -}}
{{- if .settings.existingSecret -}}
{{- .settings.existingSecret -}}
{{- else if include "cozyllm.postgres.mintAPI" . -}}
{{- include "cozyllm.postgres.bootstrapName" . -}}
{{- else -}}
{{- printf "postgres-%s-credentials" .database -}}
{{- end -}}
{{- end -}}

{{- define "cozyllm.postgres.secretKey" -}}
{{- if .settings.existingSecret -}}
{{- .settings.existingSecretKey | default "password" -}}
{{- else if include "cozyllm.postgres.mintAPI" . -}}password
{{- else -}}
{{- .settings.user -}}
{{- end -}}
{{- end -}}

{{/* Always render an object instead of a null user. On 1.8 the password
     field is ignored by the server; use a client Secret, not the verifier. */}}
{{- define "cozyllm.postgres.userSpec" -}}
{{- $user := dict -}}
{{- with .settings.password -}}
  {{- if include "cozyllm.postgres.mintAPI" $ -}}
    {{- fail "Cozystack Credentials API does not accept an explicit database password. Set existingSecret to a Secret containing a minted password, or leave password empty for a new account." -}}
  {{- end -}}
  {{- $_ := set $user "password" . -}}
{{- end -}}
{{- $user | toJson -}}
{{- end -}}

{{- define "cozyllm.postgres.bootstrap" -}}
{{- if and (include "cozyllm.postgres.mintAPI" .) (not .settings.existingSecret) -}}
{{- $name := include "cozyllm.postgres.bootstrapName" . -}}
{{- $credential := include "cozyllm.postgres.credentialName" . -}}
---
apiVersion: v1
kind: Secret
metadata:
  name: {{ $name }}
type: Opaque
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ $name }}
automountServiceAccountToken: false
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {{ $name }}
rules:
  - apiGroups: [""]
    resources: ["secrets"]
    resourceNames: [{{ $name | quote }}]
    verbs: ["get", "patch"]
  - apiGroups: ["core.cozystack.io"]
    resources: ["credentials"]
    resourceNames: [{{ $credential | quote }}]
    verbs: ["get"]
  - apiGroups: ["core.cozystack.io"]
    resources: ["credentials/mint"]
    resourceNames: [{{ $credential | quote }}]
    verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {{ $name }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: {{ $name }}
subjects:
  - kind: ServiceAccount
    name: {{ $name }}
    namespace: {{ .root.Release.Namespace }}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ $name }}
data:
  bootstrap.py: |
    {{- include "cozyllm.postgres.bootstrapScript" . | nindent 4 }}
---
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ printf "%s-init" $name }}
spec:
  backoffLimit: 1
  activeDeadlineSeconds: 420
  template:
    metadata:
      labels:
        policy.cozystack.io/allow-to-apiserver: "true"
    spec:
      serviceAccountName: {{ $name }}
      automountServiceAccountToken: true
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: bootstrap
          image: python:3.12-alpine
          command: ["python", "-B", "/bootstrap/bootstrap.py"]
          env:
            - name: POD_NAMESPACE
              valueFrom:
                fieldRef:
                  fieldPath: metadata.namespace
            - name: POD_UID
              valueFrom:
                fieldRef:
                  fieldPath: metadata.uid
            - name: CREDENTIAL_NAME
              value: {{ $credential | quote }}
            - name: CLIENT_SECRET
              value: {{ $name | quote }}
            - name: SERVICE_ACCOUNT
              value: {{ $name | quote }}
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 250m
              memory: 128Mi
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          volumeMounts:
            - name: script
              mountPath: /bootstrap
              readOnly: true
      volumes:
        - name: script
          configMap:
            name: {{ $name }}
{{- end -}}
{{- end -}}
