#!/usr/bin/env bash
set -euo pipefail

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

require() {
	if ! grep -Fq -- "$2" "$1"; then
		echo "Expected '$2' in $1" >&2
		exit 1
	fi
}

reject() {
	if grep -Fq -- "$2" "$1"; then
		echo "Unexpected '$2' in $1" >&2
		exit 1
	fi
}

helm lint . -f values-test.yaml
helm template test-release . -f values-test.yaml >"$workdir/default"
require "$workdir/default" 'cert-manager.io/cluster-issuer: "letsencrypt-prod"'
require "$workdir/default" 'acme.cert-manager.io/http01-edit-in-place: "true"'
require "$workdir/default" 'nginx.org/client-max-body-size: "10m"'
reject "$workdir/default" 'nginx.ingress.kubernetes.io/proxy-body-size:'
require "$workdir/default" 'nginx.org/ssl-redirect: "true"'
require "$workdir/default" 'nginx.ingress.kubernetes.io/ssl-redirect: "true"'
require "$workdir/default" 'value: "https://wiki.example.com"'
require "$workdir/default" 'name: test-release-mysql'
require "$workdir/default" 'name: test-release-uploads'
require "$workdir/default" 'name: test-release-storage'
require "$workdir/default" 'name: "bookstack-azure"'
require "$workdir/default" 'name: "bookstack-smtp"'
require "$workdir/default" 'path: /status'
require "$workdir/default" '--execute="SELECT 1"'
reject "$workdir/default" '--password='

for name in APP_KEY DB_PASSWORD MYSQL_ROOT_PASSWORD MYSQL_PASSWORD MAIL_PASSWORD AZURE_APP_SECRET; do
	if ! grep -A5 -- "- name: $name" "$workdir/default" | grep -Fq 'secretKeyRef:'; then
		echo "$name must be sourced from a Secret" >&2
		exit 1
	fi
done

helm template private . -f values-test.yaml \
	--set ingress.clusterIssuer=private-dns \
	--set ingress.http01EditInPlace=false \
	--set ingress.allowHttp=true \
	--set ingress.tlsSecretName=private-tls \
	--set ingress.proxyBodySize=25m \
	--set persistence.mysql.storageClass=microk8s-hostpath \
	--set persistence.uploads.existingClaim=existing-uploads \
	--set persistence.storage.size=8Gi \
	--set mysql.database=wiki \
	--set mysql.username=wikiuser \
	--set secrets.database.name=custom-db \
	--set azuread.enabled=false \
	--set smtp.enabled=false >"$workdir/private"
require "$workdir/private" 'cert-manager.io/cluster-issuer: "private-dns"'
reject "$workdir/private" 'acme.cert-manager.io/http01-edit-in-place'
require "$workdir/private" 'nginx.org/ssl-redirect: "false"'
require "$workdir/private" 'nginx.ingress.kubernetes.io/ssl-redirect: "false"'
require "$workdir/private" 'nginx.org/client-max-body-size: "25m"'
require "$workdir/private" 'secretName: "private-tls"'
require "$workdir/private" 'storageClassName: "microk8s-hostpath"'
require "$workdir/private" 'claimName: "existing-uploads"'
reject "$workdir/private" 'name: private-uploads'
require "$workdir/private" 'storage: "8Gi"'
require "$workdir/private" 'value: "wikiuser"'
require "$workdir/private" 'value: "wiki"'
require "$workdir/private" 'name: "custom-db"'
reject "$workdir/private" 'name: AZURE_APP_SECRET'
reject "$workdir/private" 'name: MAIL_PASSWORD'

helm template external . -f values-test.yaml \
	--set persistence.mysql.existingClaim=database-data \
	--set persistence.uploads.existingClaim=uploaded-data \
	--set persistence.storage.existingClaim=application-data >"$workdir/external"
require "$workdir/external" 'claimName: "database-data"'
require "$workdir/external" 'claimName: "uploaded-data"'
require "$workdir/external" 'claimName: "application-data"'
reject "$workdir/external" 'kind: PersistentVolumeClaim'

expect_failure() {
	local message=$1
	shift
	if helm template test-release . "$@" >"$workdir/failure" 2>&1; then
		echo "Expected Helm to reject invalid configuration: $message" >&2
		exit 1
	fi
	require "$workdir/failure" "$message"
}

expect_failure 'appHost is required' --set secrets.app.name=app --set secrets.database.name=db
expect_failure 'secrets.app.name is required' --set appHost=wiki.example.com --set secrets.database.name=db
expect_failure 'secrets.database.name is required' --set appHost=wiki.example.com --set secrets.app.name=app
expect_failure 'azuread.secretName is required' -f values-test.yaml --set azuread.secretName=
expect_failure 'smtp.secretName is required' -f values-test.yaml --set smtp.secretName=
expect_failure 'secrets.database.passwordKey is required' -f values-test.yaml --set secrets.database.passwordKey=
expect_failure 'secrets.database.rootPasswordKey is required' -f values-test.yaml --set secrets.database.rootPasswordKey=
expect_failure 'appKey is no longer supported' -f values-test.yaml --set appKey=legacy
expect_failure 'allowHttp has moved' -f values-test.yaml --set allowHttp=true
expect_failure 'azuread.appSecret is no longer supported' -f values-test.yaml --set azuread.appSecret=legacy
expect_failure 'smtp.password is no longer supported' -f values-test.yaml --set smtp.password=legacy
echo "Chart regression checks passed"
