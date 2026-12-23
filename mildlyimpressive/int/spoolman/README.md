# Spoolman on int

Everything is in one SQLite database, on the app's volume. The nightly backup of
`int` has the volume, and separately a consistent copy of the database.

## Restoring the database

Spoolman can keep running. From `mildlyimpressive/app-backup` in `ops-infra-argo`:

```bash
export KUBECONFIG=~/.kube/int.yaml
./restic.sh spoolman snapshots --host spoolman --path /spoolman-main.db
./restic.sh spoolman dump --host spoolman --path /spoolman-main.db \
  latest /spoolman-main.db > spoolman.db   # or an ID in place of latest
```

Then load that file as in step 3 below, where `NEW` is `~/.kube/int.yaml` and `data` is
`/home/app/.local/share/spoolman`.

## Moving it from the old cluster

The old one keeps running until the DNS record changes, so going back is easy.
Don't print or change anything in Spoolman from step 2 until the end of step 4:
those changes would be left behind.

1. Wait until the new, empty one runs:

   ```bash
   export OLD=<kubeconfig of the old cluster>
   export NEW=~/.kube/int.yaml
   kubectl --kubeconfig $OLD -n spoolman get pods
   kubectl --kubeconfig $NEW -n spoolman get pods,pvc,ingress
   ```

2. Back up the old database and download it:

   ```bash
   data=/home/app/.local/share/spoolman
   curl -X POST https://spoolman.lauckserv.net/api/v1/backup; echo
   kubectl --kubeconfig $OLD -n spoolman exec deploy/spoolman -- \
     cat $data/backups/spoolman.db > spoolman.db
   ls -l spoolman.db
   ```

3. Load it into the new one. This replaces everything in it.

   ```bash
   size=$(stat -c %s spoolman.db)
   sum=$(sha256sum < spoolman.db | cut -c1-64)
   (cat spoolman.db; sleep 10) |
     kubectl --kubeconfig $NEW -n spoolman exec -i deploy/spoolman -- \
     env size=$size sum=$sum sh -ec '
     head -c $size > /tmp/restore.db
     echo "$sum  /tmp/restore.db" | sha256sum -c' &&
   kubectl --kubeconfig $NEW -n spoolman exec deploy/spoolman -- python -c "
   import sqlite3
   old = sqlite3.connect('/tmp/restore.db')
   new = sqlite3.connect('$data/spoolman.db')
   old.backup(new)
   print(new.execute('pragma integrity_check').fetchone()[0])
   print(new.execute('select count(*) from spool').fetchone()[0], 'spools')
   " &&
   kubectl --kubeconfig $NEW -n spoolman rollout restart deploy/spoolman &&
   kubectl --kubeconfig $NEW -n spoolman rollout status deploy/spoolman
   ```

   `kubectl exec` can lose the end of a file when its input closes, so this keeps the input
   open and checks the checksum. If that fails, nothing is replaced: run it again.

   It prints `ok` and the number of spools. Then compare both, which must print
   `same` 4 times:

   ```bash
   for t in vendor filament 'spool?allow_archived=true' setting/; do
     url=https://spoolman.lauckserv.net/api/v1/$t
     a=$(curl -sf --resolve spoolman.lauckserv.net:443:192.168.222.254 "$url")
     b=$(curl -sf --resolve spoolman.lauckserv.net:443:192.168.39.100 "$url")
     if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "same       $t"; else echo "DIFFERENT  $t"; fi
   done
   ```

4. On the domain controller, add an A record `spoolman` in `lauckserv.net` to
   192.168.39.100. When this prints that address, open Spoolman and check it:

   ```bash
   getent hosts spoolman.lauckserv.net
   ```

**Going back:** delete the DNS record. Changes made since the move are only in the
new one.

**Afterwards:** when it has worked for a week or so, remove `apps/internal/spoolman`,
which deletes the old one. Check first that its data is kept or archived.
