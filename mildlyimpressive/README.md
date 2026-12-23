# mildlyimpressive

Apps on the new clusters, one Helm chart per app in `<cluster>/<app>/`. The Argo CD
on `int` deploys whatever is on `main`, through the ApplicationSet in
`mildlyimpressive/apps/apps-int.yaml` of `ops-infra-argo`. The old cluster only
reads `apps/`, so an app can be in both places while it moves.

The folder name is the name of the app, its Helm release and its namespace.

- **Storage:** `truenas-iscsi`, `ReadWriteOnce`, with the `Recreate` strategy. A
  volume can only be used on one node at a time.
- **Ingress:** only a host is needed. Traefik adds the certificate. The app gets
  traffic when its DNS record on the domain controller points to 192.168.39.100.
- **Backups:** every volume is backed up at night, without any setup. A database also
  needs a dump command: see `mildlyimpressive/app-backup/README.md` in `ops-infra-argo`.
- **Secrets:** an `ExternalSecret` that reads from `vault-backend`.

Deleting a folder deletes the app. Its volume stays on the TrueNAS until it is
removed by hand.
