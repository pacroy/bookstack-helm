# BookStack Helm Chart

[![Lint Code Base](https://github.com/pacroy/bookstack-helm/actions/workflows/linter.yml/badge.svg)](https://github.com/pacroy/bookstack-helm/actions/workflows/linter.yml) [![Test and Publish Chart](https://github.com/pacroy/bookstack-helm/actions/workflows/test-and-publish.yml/badge.svg)](https://github.com/pacroy/bookstack-helm/actions/workflows/test-and-publish.yml)

This chart installs BookStack and a single MySQL instance. It requires existing
Kubernetes Secrets, persistent storage, an ingress controller and cert-manager.

## MicroK8s prerequisites

- Enable DNS and hostpath storage (`microk8s enable dns hostpath-storage`) and
  verify the `microk8s-hostpath` StorageClass exists. The node must have
  sufficient disk space; hostpath volumes are tied to that node and are not
  highly available.
- Install an **NGINX ingress controller** listening on the intended private
  interface and ports, and set `ingress.className` to its IngressClass. The
  upload limit annotation targets F5 NGINX Ingress Controller; HTTP redirect
  annotations target both F5 NGINX and community ingress-nginx. Configure the
  upload limit separately when using community ingress-nginx. The F5 redirect
  applies to HTTP traffic arriving at the controller with TLS configured;
  deployments terminating TLS upstream can set `ingress.allowHttp: true` and
  configure redirects upstream to avoid redirect loops. MicroK8s versions
  before 1.35 used NGINX for the ingress addon; 1.35 and later use Traefik
  instead, even for its compatibility `nginx` class. Traefik's annotation
  behavior is not validated by this chart. See the
  [MicroK8s ingress documentation](https://canonical.com/microk8s/docs/addon-ingress).
- Install cert-manager and provide an existing **Ready ClusterIssuer**. The
  chart does not create issuers, DNS records or DNS-provider credentials.
  For private-origin TLS, configure a DNS-01-capable issuer separately, permit
  its DNS provider to update the public authoritative zone, and ensure the
  hostname resolves to the private ingress from intended clients. DNS-01
  validates the public DNS challenge without exposing the origin.
- Use a hostname covered by the issuer, and ensure trusted clients can reach
  the private ingress over HTTPS. Configure any upstream proxy, firewall, and
  DNS separately. `appHost` supplies both the TLS/Ingress host and the HTTPS
  `APP_URL`.

## Required Secrets

Create Secrets in the release namespace **before** installing. The chart
references them; it does not generate them or store their contents in Helm
values. Use a securely generated BookStack `APP_KEY` (32 random bytes encoded
as `base64:...`) and distinct strong MySQL user and root passwords. Keep the
application key unchanged for the life of existing encrypted data.

For example, provision protected files using your secret-management process,
then create the Secrets (do not commit these files):

```sh
kubectl create namespace bookstack
kubectl -n bookstack create secret generic bookstack-app \
  --from-file=app-key=/secure/path/app-key
kubectl -n bookstack create secret generic bookstack-db \
  --from-file=password=/secure/path/db-password \
  --from-file=root-password=/secure/path/db-root-password
```

File contents become the Secret values verbatim, so do not include an
unintended trailing newline. Protect the files and remove them securely
according to your organization's practices. Configure Kubernetes Secret
encryption at rest and restrict access to Secrets.

Optional SMTP and Azure AD integrations also use existing Secrets. Their
default keys are `password` and `app-secret`, respectively; configure the
Secret names and other settings in values. Avoid placing credentials in
command-line arguments, committed files or Helm values.

## Install

Create a values file such as:

```yaml
appHost: wiki.example.com
secrets:
  app:
    name: bookstack-app
  database:
    name: bookstack-db
ingress:
  className: nginx
  clusterIssuer: private-dns-issuer
  http01EditInPlace: false
persistence:
  mysql:
    storageClass: microk8s-hostpath
  uploads:
    storageClass: microk8s-hostpath
  storage:
    storageClass: microk8s-hostpath
```

Replace the hostname, IngressClass and issuer with your own. For the existing
HTTP-01 behavior, the defaults are `letsencrypt-prod` and
`http01EditInPlace: true`; HTTP-01 also requires a publicly reachable challenge
path. For a DNS-01 issuer, disable edit-in-place as shown above.

```sh
helm repo add pacroy https://pacroy.github.io/helm-repo/
helm repo update
helm upgrade --install wiki pacroy/bookstack \
  --namespace bookstack --values my-values.yaml --wait --timeout 15m
```

For a local checkout, replace `pacroy/bookstack` with `.`. Helm waits for
workload readiness, not for successful certificate issuance or external
reachability; verify those separately.

## Configuration

See `values.yaml` for the full defaults. Secret key names may be changed using
`secrets.app.key`, `secrets.database.passwordKey`,
`secrets.database.rootPasswordKey`, `smtp.secretKey` and `azuread.secretKey`.

| Values | Purpose |
| --- | --- |
| `appHost` | Required hostname for BookStack, ingress and TLS. |
| `secrets.app.name`, `secrets.database.name` | Required existing Secrets for the application key and MySQL passwords. |
| `image`, `mysql.image` | Image repository, tag and pull policy. |
| `mysql.database`, `mysql.username` | Database and user created on initial MySQL initialization. |
| `resources`, `mysql.resources` | Kubernetes requests and optional limits. |
| `appProxies` | Optional trusted proxy IPs or CIDRs passed as `APP_PROXIES`; configure only trusted proxies. |
| `ingress.className`, `ingress.clusterIssuer`, `ingress.tlsSecretName` | Ingress controller, existing ClusterIssuer and optional TLS Secret name. |
| `ingress.http01EditInPlace`, `ingress.allowHttp`, `ingress.proxyBodySize` | HTTP-01 annotation, F5 NGINX and ingress-nginx HTTP redirect policy, and F5 NGINX upload limit. `APP_URL` remains HTTPS. |
| `persistence.mysql`, `persistence.uploads`, `persistence.storage` | Each accepts `storageClass`, `size` and `existingClaim`. Empty storage class uses the cluster default; an existing claim must already exist in the release namespace. |
| `smtp`, `azuread` | Optional integrations, disabled by default; their Secrets must already exist when enabled. |

Set `smtp.enabled`, `smtp.host`, `smtp.port`, `smtp.username`,
`smtp.secretName`, `smtp.fromAddress` and `smtp.fromName` to enable SMTP.
Set `azuread.enabled`, `azuread.tenantId`, `azuread.appId` and
`azuread.secretName` to enable Azure AD.

## Upgrade and persistence

Chart 2.0 requires Secret references and is incompatible with the old
`appKey`, `azuread.appSecret`, `smtp.password` and top-level `allowHttp`
values. Remove those old keys, map `allowHttp` to `ingress.allowHttp`, and
provide Secret references. Use a fresh values file and `--reset-values` if
previous release values would otherwise be reused. Restore all desired
non-secret settings explicitly. Back up the database, both file volumes and
application key before upgrading.

For an existing installation, populate the new database Secret with the
**current** MySQL user and root passwords and keep the existing application
key. MySQL initializes credentials only on an empty data directory: changing
the Secret, database name or username does not update an existing database.
Rotate credentials separately in MySQL and coordinate the Secret and workload
restart. Similarly, changing the application key makes existing encrypted
data inaccessible.

By default the existing claim names remain `<release>-mysql`,
`<release>-uploads` and `<release>-storage`. Existing claims may instead be
selected explicitly; switching claims does not copy data. Check the storage
class's expansion and reclaim policies before changing sizes or deleting
claims. Helm-managed PVCs may be deleted on uninstall: back up data and
separately retain or restore claims as appropriate. Hostpath storage is not a
backup and may be lost with the VM.

## Verify and troubleshoot

```sh
kubectl -n bookstack rollout status deployment/wiki-mysql
kubectl -n bookstack rollout status deployment/wiki-bookstack
kubectl -n bookstack get pvc,ingress,certificate
kubectl -n bookstack describe certificate wiki-bookstack
kubectl get clusterissuer private-dns-issuer
curl --fail https://wiki.example.com/status
```

Adjust release, namespace, issuer and TLS Secret names for your installation.
Check the certificate's Ready condition and issuer, inspect cert-manager
CertificateRequest/Order/Challenge events on failure, and verify issuance and
renewal with your issuer's staging procedure. Test HTTPS from an intended
private client, including certificate hostname validation.

To check persistence, create a test page and upload, restart both deployments
with `kubectl -n bookstack rollout restart deployment/wiki-bookstack deployment/wiki-mysql`,
wait for rollout, and confirm the page and upload remain available. MySQL
readiness checks an authenticated query; BookStack readiness calls `/status`
to check database, cache and session functionality.

For local chart checks, install Helm 3 and run `bash tests/chart.sh`. These
checks do not replace a real MicroK8s deployment, HTTPS and persistence smoke
test.
