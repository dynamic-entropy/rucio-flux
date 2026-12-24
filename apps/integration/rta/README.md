# CMS integration RTA setup

This directory adds NATS JetStream, `rta` workers, `rta admin init`, and
`conveyor-receiver-rta` to the CMS integration Flux overlay. FTS3 stays
configured. RTA is selected per RSE with `rta_enabled=True`.

Do not commit certificates, private keys, NKey seeds, `.creds` files, or
JWTs. Create the Secrets below in the cluster before Flux reconciles this
overlay.

`clusters/integration/flux-system/gotk-sync.yaml` is unchanged. The cluster
owner switches Flux to this repository and branch when ready.

## Switch Flux to this branch

On the integration cluster, point the Flux GitRepository at
`dynamic-entropy/rucio-flux` branch `rta`. The current committed sync still
tracks `ericvaandering/rucio-flux` branch `new_prod`.

1. Edit `clusters/integration/flux-system/gotk-sync.yaml`:
   - `spec.url`: `ssh://git@github.com/dynamic-entropy/rucio-flux`
   - `spec.ref.branch`: `rta`
2. Commit that change only when the owner is ready to switch the cluster.
3. Apply the live object if Flux is already bootstrapped:

```bash
flux suspend source git flux-system
kubectl -n flux-system edit gitrepository flux-system
# set spec.url and spec.ref.branch as above
flux resume source git flux-system
flux reconcile source git flux-system
```

Until that switch, pushing `origin/rta` does not change the running cluster.

## Image pins

`kustomization.yaml` currently sets:

- `ghcr.io/dynamic-entropy/rta:edge`
- `ghcr.io/dynamic-entropy/rucio-daemons:rta`

Replace those tags with a published digest or immutable tag before a long
test. `apps/integration/int-release.yaml` still uses
`release-39.0.0.cms1`. Switch `image.repository` and `image.tag` there to
the `dynamic-entropy/rucio` `rta`-branch daemon image before enabling RTA
on an RSE. The stock CMS daemon image does not contain the RTA transfer
tool or `rucio-conveyor-receiver-rta`.

If the images are private, create the pull Secret in namespace `rucio`:

```bash
kubectl -n rucio create secret docker-registry ghcr-pull \
  --docker-server=ghcr.io \
  --docker-username="$GITHUB_USER" \
  --docker-password="$GITHUB_TOKEN"
```

## Required Secrets

All of these live in namespace `rucio` unless noted.

| Secret | Type | Keys |
| --- | --- | --- |
| `nats-auth` | Opaque | `operator-jwt`, `sys-account`, `sys-account-jwt`, `rta-account`, `rta-account-jwt`, `js-key` |
| `nats-ca` | Opaque | `ca.crt` |
| `nats-client-tls` | kubernetes.io/tls | `tls.crt`, `tls.key` |
| `nats-cluster-tls` | kubernetes.io/tls | `tls.crt`, `tls.key` |
| `rta-nats` | Opaque | `user.creds`, `tls.crt`, `tls.key` |
| `rta-nats-admin` | Opaque | `user.creds`, `tls.crt`, `tls.key` |
| `rucio-nats` | Opaque | `user.creds`, `tls.crt`, `tls.key` |
| `nats-box-sys` | Opaque | `user.creds`, `tls.crt`, `tls.key` |
| `ghcr-pull` | kubernetes.io/dockerconfigjson | `.dockerconfigjson` |

`conveyor-submitter` and `conveyor-receiver-rta` mount `rucio-nats` and
`nats-ca`. `rta` mounts `rta-nats` and `nats-ca`. The init Job mounts
`rta-nats-admin` and `nats-ca`. NATS mounts `nats-auth`, `nats-ca`,
`nats-client-tls`, and `nats-cluster-tls`.

Existing CMS Secrets such as `rucio-secrets`, `idpsecrets`, and
`server-rucio-x509up` stay required. The receiver also mounts
`daemons.config.common`, which the `rucio-daemons` Helm release creates.

## Certificates with OpenSSL

NATS is in namespace `rucio`, Helm full name `nats`. Client certificate
SANs:

- `nats`
- `nats.rucio`
- `nats.rucio.svc`
- `nats.rucio.svc.cluster.local`

Cluster route certificate SAN:

- `*.nats-headless.rucio.svc.cluster.local`

The cluster certificate needs `serverAuth` and `clientAuth`. Application
client certificates need `clientAuth`. NATS requires client certificates
(`verify: true`).

```bash
openssl req -x509 -newkey rsa:4096 -nodes -days 3650 \
  -keyout ca.key -out ca.crt -subj "/CN=rta-nats-ca"

openssl req -newkey rsa:4096 -nodes -keyout client.key -out client.csr \
  -subj "/CN=nats" \
  -addext "subjectAltName=DNS:nats,DNS:nats.rucio,DNS:nats.rucio.svc,DNS:nats.rucio.svc.cluster.local" \
  -addext "extendedKeyUsage=serverAuth"
openssl x509 -req -in client.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out client.crt -days 825 -copy_extensions copy

openssl req -newkey rsa:4096 -nodes -keyout cluster.key -out cluster.csr \
  -subj "/CN=nats-route" \
  -addext "subjectAltName=DNS:*.nats-headless.rucio.svc.cluster.local" \
  -addext "extendedKeyUsage=serverAuth,clientAuth"
openssl x509 -req -in cluster.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out cluster.crt -days 825 -copy_extensions copy

# Repeat for rta, admin, rucio, and sys.
openssl req -newkey rsa:4096 -nodes -keyout rta-client.key -out rta-client.csr \
  -subj "/CN=rta" -addext "extendedKeyUsage=clientAuth"
openssl x509 -req -in rta-client.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out rta-client.crt -days 825 -copy_extensions copy
```

## Operator, accounts, and `.creds` with `nsc`

NATS runs in operator mode with a MEMORY resolver. Clients authenticate
with a `.creds` file (user JWT + NKey seed) and mTLS. bcrypt username and
password auth is not used.

Users of account `RTA`: `rucio`, `rta`, `admin`. User `sys` belongs to
account `SYS`. Copy the subject allow and deny lists from
[dynamic-entropy/rta deploy/k8s/README.md](https://github.com/dynamic-entropy/rta/blob/master/deploy/k8s/README.md).

```bash
nsc add operator --name RTAOP --sys
nsc add account --name RTA
nsc edit account RTA --js-mem-storage -1 --js-disk-storage -1 \
  --js-streams -1 --js-consumer -1
# SYS already exists when the operator was created with --sys.

nsc add user --account RTA --name rta
nsc add user --account RTA --name admin
nsc add user --account RTA --name rucio
nsc add user --account SYS --name sys
# Then apply the publish, subscribe, and deny lists with nsc edit user.

nsc generate creds --account RTA --name rta > rta.creds
nsc generate creds --account RTA --name admin > admin.creds
nsc generate creds --account RTA --name rucio > rucio.creds
nsc generate creds --account SYS --name sys > sys.creds
```

## Create the Secrets

```bash
kubectl -n rucio create secret generic nats-auth \
  --from-literal=operator-jwt="$(nsc describe operator --raw)" \
  --from-literal=sys-account="$(nsc describe account SYS --field sub)" \
  --from-literal=sys-account-jwt="$(nsc describe account SYS --raw)" \
  --from-literal=rta-account="$(nsc describe account RTA --field sub)" \
  --from-literal=rta-account-jwt="$(nsc describe account RTA --raw)" \
  --from-literal=js-key="$(openssl rand -base64 32)"

kubectl -n rucio create secret generic nats-ca --from-file=ca.crt=ca.crt
kubectl -n rucio create secret tls nats-client-tls --cert=client.crt --key=client.key
kubectl -n rucio create secret tls nats-cluster-tls --cert=cluster.crt --key=cluster.key

kubectl -n rucio create secret generic rta-nats \
  --from-file=user.creds=rta.creds \
  --from-file=tls.crt=rta-client.crt \
  --from-file=tls.key=rta-client.key
kubectl -n rucio create secret generic rta-nats-admin \
  --from-file=user.creds=admin.creds \
  --from-file=tls.crt=admin-client.crt \
  --from-file=tls.key=admin-client.key
kubectl -n rucio create secret generic rucio-nats \
  --from-file=user.creds=rucio.creds \
  --from-file=tls.crt=rucio-client.crt \
  --from-file=tls.key=rucio-client.key
kubectl -n rucio create secret generic nats-box-sys \
  --from-file=user.creds=sys.creds \
  --from-file=tls.crt=sys-client.crt \
  --from-file=tls.key=sys-client.key
```

Keep `js-key`. Losing it makes the JetStream PVCs unreadable.

## After Flux reconciles

```bash
kubectl -n rucio get helmrelease nats
kubectl -n rucio logs job/rta-admin-init
kubectl -n rucio get deploy rta conveyor-receiver-rta
```

The init Job creates `RTA_JOBS`, `RTA_RESULTS`, and the `rta_cancel`,
`rta_state`, and `rta_limits` buckets. A finished Job is immutable. Delete
it before Flux applies a changed Job:

```bash
kubectl -n rucio delete job rta-admin-init
```

`rta` metrics are scraped the same way as the CMS daemons: pod annotations
`prometheus.io/scrape=true` and `prometheus.io/port=9464`, path `/metrics`.

## Enable RTA on one RSE pair

Leave FTS3 running. Switch the daemon image first, wait for submitter and
receiver pods, then enable both ends of a disk-to-disk `davs` hop. Both
RSEs also need `oidc_support=True`.

```bash
rucio-admin rse set-attribute --rse T2_XX_SITEA --key oidc_support --value True
rucio-admin rse set-attribute --rse T2_XX_SITEB --key oidc_support --value True
rucio-admin rse set-attribute --rse T2_XX_SITEA --key rta_enabled --value True
rucio-admin rse set-attribute --rse T2_XX_SITEB --key rta_enabled --value True
```

To roll an RSE back to FTS3:

```bash
rucio-admin rse set-attribute --rse T2_XX_SITEA --key rta_enabled --value False
```

Tape, globus, and any hop whose source or destination is not RTA-enabled
continue to use FTS3. The poller remains on `transfertool: fts3`.
`conveyor-receiver-rta` consumes RTA results.
