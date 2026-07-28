{{/*
Expand the name of the chart.
*/}}
{{- define "application.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Create namespace with fallback.
*/}}
{{- define "application.namespace" -}}
{{- .Release.Namespace | default "default" -}}
{{- end }}

{{/*
Create a fully qualified app name.
*/}}
{{- define "application.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "application.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Kubernetes Standard Labels + Dynamic Common Labels
*/}}
{{- define "application.labels" -}}
helm.sh/chart: {{ include "application.chart" . }}
{{ include "application.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- if .Values.commonLabels }}
{{ toYaml .Values.commonLabels }}
{{- end }}
{{- end }}

{{/*
Selector labels used for Services, Deployments, HPAs, etc.
*/}}
{{- define "application.selectorLabels" -}}
app.kubernetes.io/name: {{ include "application.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Dynamic Common Annotations
*/}}
{{- define "application.annotations" -}}
{{- if .Values.commonAnnotations }}
{{ toYaml .Values.commonAnnotations }}
{{- end }}
{{- end }}

{{/*
Dynamic Service Account Name
*/}}
{{- define "application.serviceAccountName" -}}
{{- if and .Values.serviceAccount .Values.serviceAccount.create -}}
    {{- default (include "application.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" (and .Values.serviceAccount .Values.serviceAccount.name) -}}
{{- end -}}
{{- end }}

{{/*
Dynamic Image Helper
Handles Registry override, Tags, Digests, and optional DaemonSet overrides dynamically.
*/}}
{{- define "application.image" -}}
{{- $registry := "" -}}
{{- if .Values.global -}}
  {{- $registry = .Values.global.imageRegistry | default "" -}}
{{- end -}}
{{- $repository := .Values.image.repository -}}
{{- $tag := .Values.image.tag | default .Chart.AppVersion | default "latest" -}}
{{- $digest := .Values.image.digest | default "" -}}

{{/* Check for DaemonSet container image override if enabled */}}
{{- if and .Values.daemonset .Values.daemonset.enabled .Values.daemonset.container -}}
  {{- if and .Values.daemonset.container.image .Values.daemonset.container.image.repository -}}
    {{- $repository = .Values.daemonset.container.image.repository -}}
  {{- end -}}
  {{- if and .Values.daemonset.container.image .Values.daemonset.container.image.tag -}}
    {{- $tag = .Values.daemonset.container.image.tag -}}
  {{- end -}}
  {{- if and .Values.daemonset.container.image .Values.daemonset.container.image.digest -}}
    {{- $digest = .Values.daemonset.container.image.digest -}}
  {{- end -}}
{{- end -}}

{{/* Sanitize global image registry URL */}}
{{- if $registry -}}
  {{- $registry = printf "%s/" (trimSuffix "/" $registry) -}}
{{- end -}}

{{/* Construct full image path based on availability of digest vs tag */}}
{{- if $digest -}}
  {{- printf "%s%s@%s" $registry $repository $digest -}}
{{- else -}}
  {{- printf "%s%s:%s" $registry $repository $tag -}}
{{- end -}}
{{- end }}

{{/*
Dynamic ConfigMap Name
*/}}
{{- define "application.configmapName" -}}
{{- if and .Values.configmap .Values.configmap.nameOverride -}}
{{- .Values.configmap.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-config" (include "application.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{/*
Dynamic Secret Name
*/}}
{{- define "application.secretName" -}}
{{- if and .Values.secret .Values.secret.nameOverride -}}
{{- .Values.secret.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-secret" (include "application.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{/*
Dynamic Checksum Annotations (Triggers Rollout only when data exists)
*/}}
{{- define "application.checksumAnnotations" -}}
{{- if and .Values.configmap .Values.configmap.enabled .Values.configmap.data }}
checksum/configmap: {{ toYaml .Values.configmap.data | sha256sum }}
{{- end }}
{{- if and .Values.secret .Values.secret.enabled .Values.secret.data }}
checksum/secret: {{ toYaml .Values.secret.data | sha256sum }}
{{- end }}
{{- end }}

{{/*
HPA API Version Discovery
*/}}
{{- define "application.hpa.apiVersion" -}}
{{- if .Capabilities.APIVersions.Has "autoscaling/v2" -}}
autoscaling/v2
{{- else -}}
autoscaling/v2beta2
{{- end -}}
{{- end }}

{{/*
===============================================================================
DYNAMIC SECURITY CONTEXT HELPERS (Merge Global, Chart Defaults & App Overrides)
===============================================================================
*/}}

{{/*
Dynamic Pod Security Context
Merged Hierarchy: global.podSecurityContext -> securityDefaults.pod -> podSecurityContext
*/}}
{{- define "application.podSecurityContext" -}}
{{- $globalSec := index .Values "global" "podSecurityContext" | default dict -}}
{{- $defaultSec := index .Values "securityDefaults" "podSecurityContext" | default dict -}}
{{- $localSec := .Values.podSecurityContext | default dict -}}
{{- $merged := mergeOverwrite $globalSec $defaultSec $localSec -}}
{{- if $merged }}
{{ toYaml $merged }}
{{- end }}
{{- end }}

{{/*
Dynamic Container Security Context
Merged Hierarchy: global.securityContext -> securityDefaults.container -> securityContext
*/}}
{{- define "application.containerSecurityContext" -}}
{{- $globalSec := index .Values "global" "securityContext" | default dict -}}
{{- $defaultSec := index .Values "securityDefaults" "containerSecurityContext" | default dict -}}
{{- $localSec := .Values.securityContext | default dict -}}
{{- $merged := mergeOverwrite $globalSec $defaultSec $localSec -}}
{{- if $merged }}
{{ toYaml $merged }}
{{- end }}
{{- end }}

{{/*
InitContainer Image Helper
Falls back to the main application image if repository/tag not specified.
Usage: {{ include "application.initImage" (dict "root" $ "init" .initContainer) }}
*/}}
{{- define "application.initImage" -}}
{{- $root := .root -}}
{{- $init := .init -}}
{{- $registry := "" -}}
{{- if $root.Values.global -}}
  {{- $registry = $root.Values.global.imageRegistry | default "" -}}
{{- end -}}
{{- if $registry -}}
  {{- $registry = printf "%s/" (trimSuffix "/" $registry) -}}
{{- end -}}
{{- $repository := $init.image.repository | default $root.Values.image.repository -}}
{{- $tag := $init.image.tag | default $root.Values.image.tag | default $root.Chart.AppVersion -}}
{{- if $init.image.digest -}}
  {{- printf "%s%s@%s" $registry $repository $init.image.digest -}}
{{- else -}}
  {{- printf "%s%s:%s" $registry $repository $tag -}}
{{- end -}}
{{- end }}