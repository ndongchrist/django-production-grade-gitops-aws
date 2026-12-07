{{/*
Morceaux de templates réutilisables.
On les appelle avec : {{ include "django-app.nom" . }}
*/}}

{{/* Le nom des ressources : celui de la release (ex. "django-app") */}}
{{- define "django-app.fullname" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Le tag de l'image : celui donné par le pipeline, sinon l'appVersion du chart */}}
{{- define "django-app.tag" -}}
{{- .Values.image.tag | default .Chart.AppVersion -}}
{{- end -}}

{{/* L'image complète. "required" arrête tout si le dépôt n'est pas fourni */}}
{{- define "django-app.image" -}}
{{- $repo := required "image.repository est obligatoire (voir environments/<env>/values.yaml)" .Values.image.repository -}}
{{- printf "%s:%s" $repo (include "django-app.tag" .) -}}
{{- end -}}

{{/* Les labels qui permettent de SÉLECTIONNER les pods (ne doivent jamais changer) */}}
{{- define "django-app.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Les labels standards, posés sur toutes les ressources */}}
{{- define "django-app.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{ include "django-app.selectorLabels" . }}
app.kubernetes.io/version: {{ include "django-app.tag" . | trunc 63 | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
environment: {{ .Values.environment }}
{{- end -}}
