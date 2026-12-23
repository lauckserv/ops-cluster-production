# Mealie on int

Everything is on the app's volume, `/app/data`: one SQLite database, and the recipe
images as files. The nightly backup of `int` has the volume, and separately a consistent
copy of the database.

## Restoring

First restore the volume with `mildlyimpressive/app-backup/README.md` in
`ops-infra-argo`. That is usually enough. If the database in it turns out to be damaged,
get the separate copy from the same night. From `mildlyimpressive/app-backup`:

```bash
export KUBECONFIG=~/.kube/int.yaml
./restic.sh mealie snapshots --host mealie --path /mealie-main.db
./restic.sh mealie dump --host mealie --path /mealie-main.db \
  latest /mealie-main.db > mealie.db   # or an ID in place of latest
```

Then load only that file:

```bash
size=$(stat -c %s mealie.db)
sum=$(sha256sum < mealie.db | cut -c1-64)
(cat mealie.db; sleep 10) |
  kubectl -n mealie exec -i deploy/mealie -- env size=$size sum=$sum sh -ec '
  head -c $size > /tmp/restore.db
  echo "$sum  /tmp/restore.db" | sha256sum -c' &&
kubectl -n mealie exec deploy/mealie -- python -c "
import sqlite3
old = sqlite3.connect('/tmp/restore.db')
new = sqlite3.connect('/app/data/mealie.db')
old.backup(new)
print(new.execute('pragma integrity_check').fetchone()[0])
print(new.execute('select count(*) from recipes').fetchone()[0], 'recipes')
" &&
kubectl -n mealie rollout restart deploy/mealie
```

`kubectl exec` can lose the end of a file when its input closes, so this keeps the input
open and checks the checksum. If that fails, nothing is replaced: run it again.

## Moving it from the old cluster

The old one keeps running until the DNS record changes, so going back is easy. Don't
change anything in Mealie from step 2 until the end of step 4: those changes would be
left behind.

1. Wait until the new, empty one runs, and see how much data there is. It must fit in
   the new volume of 5 GB.

   ```bash
   export OLD=<kubeconfig of the old cluster>
   export NEW=~/.kube/int.yaml
   app=mealie
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- du -sh /app/data
   kubectl --kubeconfig $NEW -n $app get pods,pvc,ingress
   ```

2. Download the files and a consistent copy of the database. They contain the password
   hashes and the key that signs logins.

   ```bash
   umask 077
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- \
     tar -C /app/data --exclude=./lost+found --exclude='./mealie.db*' \
     --exclude='./mealie.log*' -cf - . > mealie.tar
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- python -c '
   import sqlite3, sys
   sys.stdout.buffer.write(sqlite3.connect("/app/data/mealie.db").serialize())' > mealie.db
   tar -tf mealie.tar > /dev/null && ls -l mealie.tar mealie.db
   ```

3. Load them into the new one. This replaces everything in it.

   ```bash
   kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- sh -ec '
     rm -rf /app/data/.incoming
     mkdir /app/data/.incoming
     tar -C /app/data/.incoming -xf -' < mealie.tar
   kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- \
     sh -c 'cat > /app/data/.incoming/mealie.db' < mealie.db
   kubectl --kubeconfig $NEW -n $app exec deploy/$app -- sh -ec '
     cd /app/data
     python -c "
   import sqlite3
   db = sqlite3.connect(\".incoming/mealie.db\")
   assert db.execute(\"pragma integrity_check\").fetchone()[0] == \"ok\"
   print(db.execute(\"select count(*) from recipes\").fetchone()[0], \"recipes\")"
     find . -mindepth 1 -maxdepth 1 ! -name .incoming ! -name lost+found -exec rm -rf {} +
     find .incoming -mindepth 1 -maxdepth 1 -exec mv -t . {} +
     rmdir .incoming'
   kubectl --kubeconfig $NEW -n $app rollout restart deploy/$app
   kubectl --kubeconfig $NEW -n $app rollout status deploy/$app
   ```

   It prints the number of recipes. Then compare all files, and the number of rows in
   every table. This must print `same`:

   ```bash
   list() {
     kubectl --kubeconfig $1 -n $app exec deploy/$app -- sh -ec '
       cd /app/data
       find . -path ./lost+found -prune -o -type f ! -name "mealie.db*" \
         ! -name "mealie.log*" -exec sha256sum {} + | sort -k2
       python -c "
   import sqlite3
   db = sqlite3.connect(\"mealie.db\")
   for (t,) in db.execute(\"select name from sqlite_master where type = \\\"table\\\" order by 1\").fetchall():
       print(t, db.execute(f\"select count(*) from [{t}]\").fetchone()[0])"'
   }
   list $OLD > old.txt; list $NEW > new.txt
   grep '^recipes ' old.txt && diff old.txt new.txt && echo same
   ```

4. On the domain controller, add an A record `mealie` in `lauckserv.net` to
   192.168.39.100. Wait until this prints that address:

   ```bash
   getent hosts mealie.lauckserv.net
   ```

   Open Mealie, log in, and check a few recipes with their pictures. Then remove the copies:

   ```bash
   rm mealie.tar mealie.db old.txt new.txt
   ```

If Mealie sends webhooks or notifications for meal plans, the old one keeps sending them
too, until it is removed.

**Going back:** delete the DNS record. Changes made since the move are only in the new
one.

**Afterwards:** when it has worked for a week or so, remove `apps/internal/mealie`, which
deletes the old one. Check first that its data is kept or archived.
