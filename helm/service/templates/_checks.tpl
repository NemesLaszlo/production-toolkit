{{/*
Checks that stop the installation with an explanation. values.schema.json checks single values, and this file checks
combinations: those that Kubernetes accepts, but that lose data or do nothing.
workload/deployment.yaml calls it, before anything is created.
*/}}

{{- define "service.validate" -}}
{{- $v := .Values -}}
{{- if not $v.image.repository -}}
{{- fail "image.repository is empty. Set the image of your application, for example --set image.repository=ghcr.io/me/app --set image.tag=1.2.3" -}}
{{- end -}}
{{- if not (or $v.image.tag $v.image.digest) -}}
{{- fail "image.tag and image.digest are empty. Set a fixed version: with \"latest\" nobody can tell what runs, and a rollback changes nothing." -}}
{{- end -}}
{{- if and (eq (toString $v.image.tag) "latest") (not $v.image.digest) -}}
{{- fail "image.tag is \"latest\". Set a fixed version: with \"latest\" nobody can tell what runs, and a rollback changes nothing." -}}
{{- end -}}
{{- if and $v.persistence.enabled (has $v.persistence.mountPath $v.writablePaths) -}}
{{- fail (printf "%s is both persistence.mountPath and in writablePaths. Remove it from writablePaths, which are lost with the pod." $v.persistence.mountPath) -}}
{{- end -}}
{{- if ge (int $v.preStopSeconds) (int $v.terminationGracePeriodSeconds) -}}
{{- fail "preStopSeconds is part of terminationGracePeriodSeconds and must be shorter, or the application is killed without a chance to stop." -}}
{{- end -}}
{{- $keys := list -}}
{{- range $path, $_ := $v.configFiles -}}{{- $keys = append $keys (include "service.configKey" $path) -}}{{- end -}}
{{- if ne (len $keys) (len (uniq $keys)) -}}
{{- fail "Two paths in configFiles differ only in \"/\" and \"_\", such as /a/b and /a_b. They would get the same content. Rename one." -}}
{{- end -}}
{{- if $v.schedule -}}
{{- if and (include "service.singleWriter" .) (eq $v.job.concurrencyPolicy "Allow") -}}
{{- fail (printf "persistence.accessMode is %s, a volume for one pod, but job.concurrencyPolicy is Allow. Use Forbid or Replace, or ReadWriteMany." $v.persistence.accessMode) -}}
{{- end -}}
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
{{- if and $v.autoscaling.enabled (gt (int $v.autoscaling.minReplicas) (int $v.autoscaling.maxReplicas)) -}}
{{- fail "autoscaling.minReplicas is larger than autoscaling.maxReplicas." -}}
{{- end -}}
{{- end -}}
{{- end -}}
