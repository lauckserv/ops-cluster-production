{{/* Parse a multi-document file into {docs: {"Kind/namespace/name": object}}. */}}
{{- define "compare.parse" -}}
{{- $docs := dict -}}
{{- range $text := regexSplit "(?m)^---.*$" . -1 -}}
  {{- $obj := fromYaml $text -}}
  {{- if hasKey $obj "Error" -}}{{- fail (printf "cannot parse manifest: %s" $obj.Error) -}}{{- end -}}
  {{- if $obj.kind -}}
    {{- $meta := default dict $obj.metadata -}}
    {{- if eq $obj.kind "Secret" -}}
      {{- range $field := list "data" "stringData" -}}
        {{- if hasKey $obj $field -}}{{- $_ := set $obj $field "(redacted)" -}}{{- end -}}
      {{- end -}}
    {{- end -}}
    {{- if $meta.labels -}}{{- $_ := unset $meta.labels "helm.sh/chart" -}}{{- end -}}
    {{- $_ := set $docs (printf "%s/%s/%s" $obj.kind (default "" $meta.namespace) $meta.name) $obj -}}
  {{- end -}}
{{- end -}}
{{- toJson (dict "docs" $docs) -}}
{{- end -}}

{{/* PVC names mounted by a workload, as {names: [...]}. */}}
{{- define "compare.claims" -}}
{{- $names := list -}}
{{- $spec := default dict .spec -}}
{{- if eq .kind "CronJob" -}}{{- $spec = dig "jobTemplate" "spec" dict $spec -}}{{- end -}}
{{- range $vol := (dig "template" "spec" "volumes" list $spec) -}}
  {{- with $vol.persistentVolumeClaim -}}{{- $names = append $names .claimName -}}{{- end -}}
{{- end -}}
{{- toJson (dict "names" $names) -}}
{{- end -}}
