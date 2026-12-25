{{/* All objects are named after the release: the chart is generic, so its own name would say nothing. */}}
{{- define "service.fullname" -}}
{{- .Values.fullnameOverride | default .Release.Name | trunc 52 | trimSuffix "-" -}}
{{- end -}}

{{- define "service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "service.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "service.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "service.selectorLabels" . }}
{{- with .Values.image.tag }}
app.kubernetes.io/version: {{ . | trunc 63 | trimAll "-_." | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "service.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- .Values.serviceAccount.name | default (include "service.fullname" .) -}}
{{- else -}}
{{- .Values.serviceAccount.name | default "default" -}}
{{- end -}}
{{- end -}}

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

{{/* Combinations that Kubernetes accepts, but that lose data or do nothing. */}}
{{- define "service.validate" -}}
{{- $v := .Values -}}
{{- if not $v.image.repository -}}
{{- fail "image.repository is empty. Set the image of your application, for example --set image.repository=ghcr.io/me/app --set image.tag=1.2.3" -}}
{{- end -}}
{{- if not (or $v.image.tag $v.image.digest) -}}
{{- fail "image.tag and image.digest are empty. Set a fixed version: with \"latest\" nobody can tell what runs, and a rollback changes nothing." -}}
{{- end -}}
{{- if and $v.persistence.enabled (has $v.persistence.mountPath $v.writablePaths) -}}
{{- fail (printf "%s is both persistence.mountPath and in writablePaths. Remove it from writablePaths, which are lost with the pod." $v.persistence.mountPath) -}}
{{- end -}}
{{- if $v.schedule -}}
{{- if or $v.ingress.enabled $v.httpRoute.enabled $v.autoscaling.enabled -}}
{{- fail "schedule is set, so this is a job without a Service. Switch off ingress, httpRoute and autoscaling." -}}
{{- end -}}
{{- else -}}
{{- if include "service.singleWriter" . -}}
{{- if $v.autoscaling.enabled -}}
{{- fail (printf "persistence.accessMode is %s, a volume for one pod, but autoscaling is on. Switch autoscaling off, use ReadWriteMany, or keep the data outside of the cluster." $v.persistence.accessMode) -}}
{{- else if gt (int $v.replicas) 1 -}}
{{- fail (printf "persistence.accessMode is %s, a volume for one pod, but replicas is %d. Set replicas: 1, use ReadWriteMany, or keep the data outside of the cluster." $v.persistence.accessMode (int $v.replicas)) -}}
{{- end -}}
{{- end -}}
{{- if and (or $v.ingress.enabled $v.httpRoute.enabled) (not $v.service.enabled) -}}
{{- fail "ingress and httpRoute send requests to the Service, but service.enabled is false." -}}
{{- end -}}
{{- if and $v.httpRoute.enabled (not $v.httpRoute.parentRefs) -}}
{{- fail "httpRoute.parentRefs is empty. Name the Gateway that the route belongs to." -}}
{{- end -}}
{{- if and $v.ingress.enabled (not $v.ingress.host) -}}
{{- fail "ingress.host is empty. Without a host name the Ingress would answer for every name in the cluster." -}}
{{- end -}}
{{- if ge (int $v.preStopSeconds) (int $v.terminationGracePeriodSeconds) -}}
{{- fail "preStopSeconds is part of terminationGracePeriodSeconds and must be shorter, or the application is killed without a chance to stop." -}}
{{- end -}}
{{- if and $v.autoscaling.enabled (gt (int $v.autoscaling.minReplicas) (int $v.autoscaling.maxReplicas)) -}}
{{- fail "autoscaling.minReplicas is larger than autoscaling.maxReplicas." -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* The pod of the Deployment and of the CronJob. */}}
{{- define "service.podTemplate" -}}
{{- $isJob := ne .Values.schedule "" -}}
{{- $listens := and (not $isJob) .Values.service.enabled -}}
metadata:
  labels:
    {{- include "service.labels" . | nindent 4 }}
    {{- with .Values.podLabels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  annotations:
    # A new checksum means new pods: a file mounted by its path does not follow the ConfigMap in a running one.
    checksum/config: {{ toYaml .Values.configFiles | sha256sum }}
    {{- with .Values.podAnnotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
spec:
  {{- if $isJob }}
  restartPolicy: Never
  {{- end }}
  serviceAccountName: {{ include "service.serviceAccountName" . }}
  automountServiceAccountToken: {{ .Values.serviceAccount.automountToken }}
  # Otherwise every Service in the namespace adds variables such as REDIS_PORT, which can clash with your own.
  enableServiceLinks: false
  {{- with .Values.imagePullSecrets }}
  imagePullSecrets:
    {{- range . }}
    - name: {{ . }}
    {{- end }}
  {{- end }}
  terminationGracePeriodSeconds: {{ .Values.terminationGracePeriodSeconds }}
  securityContext:
    {{- toYaml .Values.podSecurityContext | nindent 4 }}
  containers:
    - name: app
      image: {{ include "service.image" . | quote }}
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      {{- with .Values.command }}
      command:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.args }}
      args:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.env }}
      env:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if or .Values.envFromSecrets .Values.envFromConfigMaps }}
      envFrom:
        {{- range .Values.envFromConfigMaps }}
        - configMapRef:
            name: {{ . }}
        {{- end }}
        {{- range .Values.envFromSecrets }}
        - secretRef:
            name: {{ . }}
        {{- end }}
      {{- end }}
      {{- if $listens }}
      ports:
        - name: http
          containerPort: {{ .Values.containerPort }}
          protocol: TCP
      {{- with .Values.probes }}
      {{- if .enabled }}
      startupProbe:
        {{- include "service.probe" .livenessPath | nindent 8 }}
        periodSeconds: 2
        timeoutSeconds: {{ .timeoutSeconds }}
        failureThreshold: {{ max 1 (div (int .startupSeconds) 2) }}
      readinessProbe:
        {{- include "service.probe" .readinessPath | nindent 8 }}
        periodSeconds: {{ .periodSeconds }}
        timeoutSeconds: {{ .timeoutSeconds }}
      livenessProbe:
        {{- include "service.probe" .livenessPath | nindent 8 }}
        periodSeconds: {{ .periodSeconds }}
        timeoutSeconds: {{ .timeoutSeconds }}
      {{- end }}
      {{- end }}
      {{- if gt (int .Values.preStopSeconds) 0 }}
      lifecycle:
        preStop:
          sleep:
            seconds: {{ .Values.preStopSeconds }}
      {{- end }}
      {{- end }}
      resources:
        {{- toYaml .Values.resources | nindent 8 }}
      securityContext:
        {{- toYaml .Values.containerSecurityContext | nindent 8 }}
      {{- if or .Values.writablePaths .Values.configFiles .Values.persistence.enabled .Values.extraVolumeMounts }}
      volumeMounts:
        {{- range $i, $path := .Values.writablePaths }}
        - name: writable-{{ $i }}
          mountPath: {{ $path }}
        {{- end }}
        {{- range $path, $content := .Values.configFiles }}
        - name: config
          mountPath: {{ $path }}
          subPath: {{ include "service.configKey" $path }}
          readOnly: true
        {{- end }}
        {{- if .Values.persistence.enabled }}
        - name: data
          mountPath: {{ .Values.persistence.mountPath }}
        {{- end }}
        {{- with .Values.extraVolumeMounts }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      {{- end }}
  {{- if or .Values.writablePaths .Values.configFiles .Values.persistence.enabled .Values.extraVolumes }}
  volumes:
    {{- range $i, $path := .Values.writablePaths }}
    - name: writable-{{ $i }}
      emptyDir:
        sizeLimit: {{ $.Values.writablePathSizeLimit }}
    {{- end }}
    {{- if .Values.configFiles }}
    - name: config
      configMap:
        name: {{ include "service.fullname" . }}
    {{- end }}
    {{- if .Values.persistence.enabled }}
    - name: data
      persistentVolumeClaim:
        claimName: {{ .Values.persistence.existingClaim | default (include "service.fullname" .) }}
    {{- end }}
    {{- with .Values.extraVolumes }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- end }}
  {{- if and (not $isJob) .Values.topologySpread }}
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: ScheduleAnyway
      labelSelector:
        matchLabels:
          {{- include "service.selectorLabels" . | nindent 10 }}
  {{- end }}
  {{- with .Values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.affinity }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end -}}
