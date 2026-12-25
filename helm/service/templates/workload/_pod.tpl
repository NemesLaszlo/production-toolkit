{{/*
The pod: the container, its settings, probes, volumes and rights. Most of the chart is in this file.
workload/deployment.yaml and workload/cronjob.yaml both use it, so a service and a job behave the same.

  metadata    labels, and the checksum that restarts the pods after a change of configFiles
  spec        rights, image, variables, probes, resources, volumes, choice of the node
*/}}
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
  # A failed job is repeated by the CronJob, up to backoffLimit, in a new pod whose log is kept.
  restartPolicy: Never
  {{- end }}
  serviceAccountName: {{ include "service.serviceAccountName" . }}
  automountServiceAccountToken: {{ .Values.serviceAccount.automountToken }}
  # Otherwise every Service in the namespace adds variables such as REDIS_PORT, which can clash with your own.
  enableServiceLinks: false
  {{- with .Values.imagePullSecrets }}
  # The login for a private registry.
  imagePullSecrets:
    {{- range . }}
    - name: {{ . }}
    {{- end }}
  {{- end }}
  # The time until the end by force, including the pause before SIGTERM. What remains must be enough for the longest request.
  terminationGracePeriodSeconds: {{ .Values.terminationGracePeriodSeconds }}
  # For the whole pod: not root, the group that owns the volumes, and the usual filter for system calls (seccomp).
  securityContext:
    {{- toYaml .Values.podSecurityContext | nindent 4 }}
  containers:
    - name: app
      image: {{ include "service.image" . | quote }}
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      {{- with .Values.command }}
      # Replaces the ENTRYPOINT of the image.
      command:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.args }}
      # Replaces the CMD of the image.
      args:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.env }}
      # Single variables. They win over envFrom.
      env:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if or .Values.envFromSecrets .Values.envFromConfigMaps }}
      # All keys of existing ConfigMaps and Secrets. The later one wins, so a Secret wins over a ConfigMap.
      # Read only at the start: after a change, run "kubectl rollout restart".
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
      # Three questions, three consequences.
      # startup: "Have you started?" The other two wait for it, so a slow start is not mistaken for a hang.
      startupProbe:
        {{- include "service.probe" .livenessPath | nindent 8 }}
        periodSeconds: 2
        timeoutSeconds: {{ .timeoutSeconds }}
        failureThreshold: {{ max 1 (div (int .startupSeconds) 2) }}
      # readiness: "Can you take requests?" No: the Service leaves this pod out until the answer is yes.
      readinessProbe:
        {{- include "service.probe" .readinessPath | nindent 8 }}
        periodSeconds: {{ .periodSeconds }}
        timeoutSeconds: {{ .timeoutSeconds }}
      # liveness: "Are you stuck?" No answer: the container is restarted. Must not depend on a database.
      livenessProbe:
        {{- include "service.probe" .livenessPath | nindent 8 }}
        periodSeconds: {{ .periodSeconds }}
        timeoutSeconds: {{ .timeoutSeconds }}
      {{- end }}
      {{- end }}
      {{- if gt (int .Values.preStopSeconds) 0 }}
      # Kubernetes stops the pod and takes it out of the Service at the same moment. This wait lets the last requests
      # arrive, before the application gets SIGTERM.
      lifecycle:
        preStop:
          sleep:
            seconds: {{ .Values.preStopSeconds }}
      {{- end }}
      {{- end }}
      # requests: what the pod is sure to get, and what decides on which node it fits. limits: the most it may use.
      resources:
        {{- toYaml .Values.resources | nindent 8 }}
      # For the container: no more rights than at the start, a read-only file system, no Linux capabilities.
      securityContext:
        {{- toYaml .Values.containerSecurityContext | nindent 8 }}
      {{- if or .Values.writablePaths .Values.configFiles .Values.persistence.enabled .Values.extraVolumeMounts }}
      # Where the volumes from the end of this file appear in the container.
      volumeMounts:
        {{- range $i, $path := .Values.writablePaths }}
        # Stays writable, although the file system is read-only.
        - name: writable-{{ $i }}
          mountPath: {{ $path }}
        {{- end }}
        {{- range $path, $content := .Values.configFiles }}
        # A single file from the ConfigMap. subPath places it without hiding the rest of the folder.
        - name: config
          mountPath: {{ $path }}
          subPath: {{ include "service.configKey" $path }}
          readOnly: true
        {{- end }}
        {{- if .Values.persistence.enabled }}
        # The disk that survives restarts.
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
      # Empty in every new pod, and lost with it.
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
  # Puts the pods on different nodes, so that one failing node does not take all of them. ScheduleAnyway: a wish and
  # not a condition, so they still start in a cluster with one node.
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: ScheduleAnyway
      labelSelector:
        matchLabels:
          {{- include "service.selectorLabels" . | nindent 10 }}
  {{- end }}
  {{- with .Values.nodeSelector }}
  # Only nodes with these labels.
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  # Also nodes that are reserved with these taints.
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.affinity }}
  # Finer rules for the choice of the node.
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end -}}
