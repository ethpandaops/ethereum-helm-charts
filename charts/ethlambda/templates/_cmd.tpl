{{/*
# Beacon command
*/}}
{{- define "ethlambda.beaconCommand" -}}
{{- tpl .Values.defaultBeaconCommandTemplate . }}
{{- end }}
