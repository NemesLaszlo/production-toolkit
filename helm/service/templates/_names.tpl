{{/*
Names, labels and small calculations that several templates share.
A file that starts with "_" creates no object. It only defines pieces for: include "service.fullname" .
*/}}

{{/* All objects are named after the release: the chart is generic, so its own name would say nothing. */}}
{{- define "service.fullname" -}}
{{- .Values.fullnameOverride | default .Release.Name | trunc 52 | trimSuffix "-" -}}
{{- end -}}

{{/* The labels that find the pods. They must never change for an installed release, so nothing with a version is here. */}}
{{- define "service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "service.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* The labels of every object: the recommended ones, which kubectl, dashboards and Argo CD understand. */}}
{{- define "service.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "service.selectorLabels" . }}
{{- with .Values.image.tag }}
app.kubernetes.io/version: {{ . | trunc 63 | trimAll "-_." | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* The account of the pods: our own, an existing one, or "default". */}}
{{- define "service.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- .Values.serviceAccount.name | default (include "service.fullname" .) -}}
{{- else -}}
{{- .Values.serviceAccount.name | default "default" -}}
{{- end -}}
{{- end -}}

{{/* repository:tag@digest. With a digest, the tag is only there for people to read. */}}
{{- define "service.image" -}}
{{- .Values.image.repository -}}
{{- with .Values.image.tag -}}:{{ . }}{{- end -}}
{{- with .Values.image.digest -}}@{{ . }}{{- end -}}
{{- end -}}

{{/* A key in a ConfigMap cannot hold a slash: /app/appsettings.json becomes app_appsettings.json. */}}
{{- define "service.configKey" -}}
{{- . | trimPrefix "/" | replace "/" "_" -}}
{{- end -}}

{{/* The number of pods that are always there: the lower limit with autoscaling. */}}
{{- define "service.minReplicas" -}}
{{- if .Values.autoscaling.enabled -}}{{ int .Values.autoscaling.minReplicas }}{{- else -}}{{ int .Values.replicas }}{{- end -}}
{{- end -}}

{{/* "true" when only one pod can use the volume, otherwise empty. */}}
{{- define "service.singleWriter" -}}
{{- if and .Values.persistence.enabled (ne .Values.persistence.accessMode "ReadWriteMany") -}}true{{- end -}}
{{- end -}}

{{/* One probe action: a request when a path is given, otherwise only whether the port is open. */}}
{{- define "service.probe" -}}
{{- if . -}}
httpGet:
  path: {{ . | quote }}
  port: http
{{- else -}}
tcpSocket:
  port: http
{{- end -}}
{{- end -}}
