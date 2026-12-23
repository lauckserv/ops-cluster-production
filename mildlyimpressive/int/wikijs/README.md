# Wiki.js on int

Pages, uploaded files, users and settings are all in one SQLite database,
`/wiki/data/db.sqlite`. The rest of the volume is a cache. The nightly backup of `int`
has the volume, and separately a consistent copy of the database.

This uses the image of the Wiki.js project. The old cluster used the one of LinuxServer,
which has the same program but keeps the database in `/config`.

**Version 3** can't use this database, so Renovate stays on version 2 (`renovate.json`).

## Restoring the database

From `mildlyimpressive/app-backup` in `ops-infra-argo`:

```bash
export KUBECONFIG=~/.kube/int.yaml
./restic.sh wikijs snapshots --host wikijs --path /wikijs-main.sqlite
./restic.sh wikijs dump --host wikijs --path /wikijs-main.sqlite \
  latest /wikijs-main.sqlite > wiki.sqlite   # or an ID in place of latest
```

Then load that file as in step 3 below, where `NEW` is `~/.kube/int.yaml` and `app` is
`wikijs`.

## Moving it from the old cluster

The old one keeps running until the DNS record changes, so going back is easy. Don't
change anything in the wiki from step 2 until the end of step 4: those changes would be
left behind.

1. Wait until the new, empty one runs, and check that the old one uses SQLite:

   ```bash
   export OLD=<kubeconfig of the old cluster>
   export NEW=~/.kube/int.yaml
   app=wikijs
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- sh -c '
     echo "DB_TYPE=$DB_TYPE"; grep -E "^  (type|storage):" /config/config.yml
     ls -lh /config /data'
   kubectl --kubeconfig $NEW -n $app get pods,pvc,ingress
   ```

   `type` must be `$(DB_TYPE)` or `sqlite`, `DB_TYPE` empty or `sqlite`, and `storage`
   `/config/db.sqlite`. If not, stop here: the data is somewhere else.

2. Download a consistent copy of the database. It contains the password hashes and the
   key that signs logins.

   ```bash
   umask 077
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- sh -ec '
     cd /app/wiki
     rm -f /tmp/wiki.sqlite
     node -e "
       const db = new (require(\"sqlite3\").Database)(\"/config/db.sqlite\")
       db.run(\"VACUUM INTO ?\", [\"/tmp/wiki.sqlite\"], e => { if (e) throw e })"
     cat /tmp/wiki.sqlite
     rm /tmp/wiki.sqlite' > wiki.sqlite
   ls -l wiki.sqlite
   ```

3. Load it into the new one. This replaces everything in it.

   ```bash
   size=$(stat -c %s wiki.sqlite)
   sum=$(sha256sum < wiki.sqlite | cut -c1-64)
   (cat wiki.sqlite; sleep 10) |
     kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- \
     env size=$size sum=$sum sh -ec '
     cd /wiki/data
     head -c $size > incoming.sqlite
     echo "$sum  incoming.sqlite" | sha256sum -c
     test "$(sqlite3 incoming.sqlite "pragma integrity_check")" = ok
     sqlite3 incoming.sqlite "select count(*) from pages"
     rm -rf db.sqlite-* cache/*
     mv incoming.sqlite db.sqlite' &&
   kubectl --kubeconfig $NEW -n $app rollout restart deploy/$app &&
   kubectl --kubeconfig $NEW -n $app rollout status deploy/$app
   ```

   `kubectl exec` can lose the end of a file when its input closes, so this keeps the
   input open and checks the checksum. If that fails, nothing is replaced: run it again.

   It prints `incoming.sqlite: OK` and the number of pages. Then compare the pages, their history and the files,
   which must print `same`:

   ```bash
   q="select (select count(*) from pages) || ' pages, ' ||
     (select count(*) from pageHistory) || ' old versions, ' ||
     (select count(*) from assets) || ' files, ' ||
     (select count(*) from users) || ' users, last change ' ||
     (select max(updatedAt) from pages) as t"
   a=$(kubectl --kubeconfig $OLD -n $app exec deploy/$app -- env q="$q" sh -c '
     cd /app/wiki && node -e "
       new (require(\"sqlite3\").Database)(\"/config/db.sqlite\")
         .get(process.env.q, (e, r) => { if (e) throw e; console.log(r.t) })"')
   b=$(kubectl --kubeconfig $NEW -n $app exec deploy/$app -- \
     sqlite3 /wiki/data/db.sqlite "$q")
   echo "$a"; echo "$b"; [ -n "$a" ] && [ "$a" = "$b" ] && echo same
   ```

4. On the domain controller, add an A record `wiki` in `lauckserv.net` to 192.168.39.100.
   Wait until this prints that address:

   ```bash
   getent hosts wiki.lauckserv.net
   ```

   Open the wiki, log in, and check a few pages, their pictures and the search. Then
   remove the copy:

   ```bash
   rm wiki.sqlite
   ```

If a storage target such as Git is active (**Administration > Storage**), the old one
keeps syncing to it as well. Turn it off in the old one after the move.

**Going back:** delete the DNS record. Changes made since the move are only in the new
one.

**Afterwards:** when it has worked for a week or so, remove `apps/internal/wikijs`, which
deletes the old one. Check first that its data is kept or archived.
