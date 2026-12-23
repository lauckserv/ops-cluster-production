# changedetection.io on int

Settings, watches and their history are plain files on the app's volume, `/datastore`.
Each file is replaced in one step, so the nightly backup of the volume is enough: there
is no separate dump. To restore, see `mildlyimpressive/app-backup/README.md` in
`ops-infra-argo`.

There is no browser for pages that need JavaScript, as on the old cluster.

## Moving it from the old cluster

Only one may check pages at a time, or every notification comes twice. So the old one
is paused first, and the copy starts out paused too. Don't change anything in it from
step 2 until the end of step 4.

1. Wait until the new, empty one runs, and see how much data there is. It must fit in
   the new volume of 5 GB.

   ```bash
   export OLD=<kubeconfig of the old cluster>
   export NEW=~/.kube/int.yaml
   app=changedetection
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- du -sh /datastore
   kubectl --kubeconfig $NEW -n $app get pods,pvc,ingress
   ```

2. Open https://changedetection.lauckserv.net and click **Running** at the top, so that
   it says **Paused**. Wait a minute for running checks to finish, then download the data.
   The file contains the notification addresses and the API key.

   ```bash
   (umask 077; kubectl --kubeconfig $OLD -n $app exec deploy/$app -- \
     tar -C /datastore --exclude=./lost+found --exclude='./changedetection-backup-*.zip' \
     -cf - . > changedetection.tar)
   tar -tf changedetection.tar | grep -c 'watch.json$'
   ```

   It prints the number of watches, without an error from `tar`.

3. Load it into the new one. This replaces everything in it.

   ```bash
   kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- sh -ec '
     rm -rf /datastore/.incoming
     mkdir /datastore/.incoming
     tar -C /datastore/.incoming -xf -' < changedetection.tar
   kubectl --kubeconfig $NEW -n $app exec deploy/$app -- sh -ec '
     cd /datastore
     test -f .incoming/changedetection.json
     find . -mindepth 1 -maxdepth 1 ! -name .incoming ! -name lost+found -exec rm -rf {} +
     find .incoming -mindepth 1 -maxdepth 1 -exec mv -t . {} +
     rmdir .incoming'
   kubectl --kubeconfig $NEW -n $app rollout restart deploy/$app
   kubectl --kubeconfig $NEW -n $app rollout status deploy/$app
   ```

   Then compare all files. This must print `same`:

   ```bash
   sums() {
     kubectl --kubeconfig $1 -n $app exec deploy/$app -- sh -c '
       cd /datastore
       find . -path ./lost+found -prune -o -type f ! -name "changedetection-*" \
         -exec sha256sum {} + | sort -k2'
   }
   sums $OLD > old.txt; sums $NEW > new.txt
   [ -s old.txt ] && diff old.txt new.txt && echo same
   ```

4. On the domain controller, add an A record `changedetection` in `lauckserv.net` to
   192.168.39.100. Wait until this prints that address:

   ```bash
   getent hosts changedetection.lauckserv.net
   ```

   Open it and click **Paused**, so that it says **Running**. Let it check one watch, and
   send a test notification from the settings. Then remove the copies:

   ```bash
   rm changedetection.tar old.txt new.txt
   ```

**Going back:** pause the new one, delete the DNS record, and when the name points to
192.168.222.254 again, click **Paused** in the old one. Changes made since the move are
only in the new one.

**Afterwards:** when it has worked for a week or so, remove
`apps/internal/changedetection`, which deletes the old one. Check first that its data is
kept or archived.
