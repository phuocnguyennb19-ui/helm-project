{{/*
Expand the name of the chart.
*/}}
{{- define "application.name" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Expand the namespace of the application.
*/}}
{{- define "application.namespace" -}}
{{- .Release.Namespace | default "default" -}}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "application.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "application.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Common labels
*/}}
{{- define "application.labels" -}}
helm.sh/chart: {{ include "application.chart" . }}
{{ include "application.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "application.selectorLabels" -}}
app.kubernetes.io/name: {{ include "application.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "application.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "application.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end }}

{{/*
Get the full image reference: registry/repository:tag
Uu tien daemonset.container.image khi daemonset.enabled = true
*/}}
{{- define "application.image" -}}
{{- $registry := .Values.global.imageRegistry -}}
{{- $repository := .Values.deployment.container.image.repository -}}
{{- $tag := .Values.deployment.container.image.tag | default "latest" -}}
{{- if and .Values.daemonset .Values.daemonset.enabled .Values.daemonset.container .Values.daemonset.container.image -}}
{{- $repository = .Values.daemonset.container.image.repository -}}
{{- $tag = .Values.daemonset.container.image.tag | default "latest" -}}
{{- end -}}
{{- if $registry -}}
{{- printf "%s/%s:%s" $registry $repository $tag -}}
{{- else -}}
{{- printf "%s:%s" $repository $tag -}}
{{- end -}}
{{- end }}

{{/*
ConfigMap name
*/}}
{{- define "application.configmapName" -}}
{{- if .Values.configmap.nameOverride -}}
{{- .Values.configmap.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-config" (include "application.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{/*
Secret name
*/}}
{{- define "application.secretName" -}}
{{- if .Values.secret.nameOverride -}}
{{- .Values.secret.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-secret" (include "application.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{/*
Checksum annotations — triggers pod restart when configmap/secret changes
*/}}
{{- define "application.checksumAnnotations" -}}
{{- if .Values.configmap.enabled }}
checksum/configmap: {{ toYaml .Values.configmap.data | sha256sum }}
{{- end }}
{{- if .Values.secret.enabled }}
checksum/secret: {{ toYaml .Values.secret.data | sha256sum }}
{{- end }}
{{- end }}

{{/*
HPA API version — autoscaling/v2 for k8s >= 1.23, fallback to v2beta2
*/}}
{{- define "application.hpa.apiVersion" -}}
{{- if .Capabilities.APIVersions.Has "autoscaling/v2" -}}
autoscaling/v2
{{- else -}}
autoscaling/v2beta2
{{- end -}}
{{- end }}
