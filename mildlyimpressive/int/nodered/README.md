# Node-RED on int

Flows, their passwords, added nodes and settings are plain files on the app's volume,
`/data`, so the nightly backup of the volume is enough: there is no separate dump. To
restore, see `mildlyimpressive/app-backup/README.md` in `ops-infra-argo`.

`flows_cred.json` has the passwords and tokens of the flows, and `.config.runtime.json`
the key to read them. One is useless without the other.

**Only one may run at a time**, or every automation runs twice.

**Network:** the flows connect to Home Assistant (TCP 8123) and the MQTT broker (TCP
1883), both on 192.168.222.21. Nothing connects to Node-RED except browsers.

**Login:** the editor needs one, because whoever can open it can read the token of Home
Assistant and run code. The old one has no login. It is `adminAuth` in
`/data/settings.js`.

## Moving it from the old cluster

The automations stop for a few minutes in step 4. Don't deploy anything in the old one
from step 2 on: those changes would be left behind.

1. Wait until the new, empty one runs, and check that it reaches both services. This
   needs a firewall rule: Server to Internal, 192.168.222.21, TCP 1883 and 8123.

   ```bash
   export OLD=<kubeconfig of the old cluster>
   export NEW=~/.kube/int.yaml
   app=nodered
   kubectl --kubeconfig $NEW -n $app get pods,pvc,ingress
   kubectl --kubeconfig $NEW -n $app exec deploy/$app -- sh -c '
     nc -z -w 5 192.168.222.21 1883 && echo "MQTT ok"
     nc -z -w 5 192.168.222.21 8123 && echo "Home Assistant ok"'
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- du -sh /data
   ```

   Both must say `ok`, and the data must fit in the new volume of 5 GB. Then open the old
   one, and under **Configuration nodes** the server of Home Assistant. If its **Base
   URL** is not `http://192.168.222.21:8123`, the new one must reach that address too.

2. Copy the data while the old one keeps running. The file contains the token of Home
   Assistant.

   ```bash
   umask 077
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- sh -ec '
     cd /data
     tar -cf /tmp/nodered.tar $(ls -A | grep -vxE "[.]npm|lost[+]found")
     sha256sum < /tmp/nodered.tar'
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- cat /tmp/nodered.tar > nodered.tar
   kubectl --kubeconfig $OLD -n $app exec deploy/$app -- rm /tmp/nodered.tar
   sha256sum < nodered.tar
   ```

   It must print the same checksum twice.

3. Upload it to the new one, next to the live data:

   ```bash
   size=$(stat -c %s nodered.tar)
   sum=$(sha256sum < nodered.tar | cut -c1-64)
   (cat nodered.tar; sleep 10) |
     kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- \
     env size=$size sum=$sum sh -ec '
     cd /data
     rm -rf .incoming
     mkdir .incoming
     head -c $size > .incoming/nodered.tar
     cd .incoming
     echo "$sum  nodered.tar" | sha256sum -c
     tar -xf nodered.tar
     rm nodered.tar
     ls flows.json flows_cred.json settings.js .config.runtime.json'
   ```

   It prints `nodered.tar: OK` and four file names. If the checksum fails, run it again.
   If a file is missing, stop here.

   Then set a password for the user `admin`:

   ```bash
   read -rsp 'New password: ' pw; echo
   (printf '%s\n' "$pw"; sleep 5) |
     kubectl --kubeconfig $NEW -n $app exec -i deploy/$app -- sh -ec '
     IFS= read -r PW
     export PW
     cd /data/.incoming
     node -e "
       const fs = require(\"fs\"), file = process.cwd() + \"/settings.js\"
       if (!process.env.PW) throw \"empty password\"
       if (require(file).adminAuth) throw \"there is a login already\"
       const password = require(\"bcryptjs\").hashSync(process.env.PW, 10)
       const auth = { type: \"credentials\",
         users: [{ username: \"admin\", password, permissions: \"*\" }] }
       const text = fs.readFileSync(file, \"utf8\")
       fs.writeFileSync(file, text.replace(/module[.]exports *= *{/,
         m => m + \"\\n    adminAuth: \" + JSON.stringify(auth) + \",\"))
       delete require.cache[file]
       if (!require(file).adminAuth) throw \"settings.js was not changed\"
       console.log(\"login set\")"'
   unset pw
   ```

   It must print `login set`.

4. Merge the pull request that stops the old one (`replicas: 0` in
   `apps/internal/nodered/values.yaml`). This waits until it is gone, then starts the new
   one with the data:

   ```bash
   until [ "$(kubectl --kubeconfig $OLD -n $app get deploy/$app \
       -o jsonpath='{.spec.replicas}')" = 0 ] &&
     pods=$(kubectl --kubeconfig $OLD -n $app get pods -o name) && [ -z "$pods" ]
   do echo "the old one still runs"; sleep 10; done
   kubectl --kubeconfig $NEW -n $app exec deploy/$app -- sh -ec '
     cd /data
     grep -q adminAuth.*credentials.*admin .incoming/settings.js
     test -f .incoming/flows.json
     find . -mindepth 1 -maxdepth 1 ! -name .incoming ! -name lost+found -exec rm -rf {} +
     find .incoming -mindepth 1 -maxdepth 1 -exec mv {} . \;
     rmdir .incoming' &&
   kubectl --kubeconfig $NEW -n $app rollout restart deploy/$app &&
   kubectl --kubeconfig $NEW -n $app rollout status deploy/$app
   ```

   Then check that it has the same flows, which must print `same`, and that it is
   connected:

   ```bash
   a=$(tar -xOf nodered.tar flows.json | sha256sum)
   b=$(kubectl --kubeconfig $NEW -n $app exec deploy/$app -- cat /data/flows.json | sha256sum)
   [ "$a" = "$b" ] && echo same
   kubectl --kubeconfig $NEW -n $app logs deploy/$app | grep -iE 'started flows|connect|missing|error'
   ```

   It must show `Started flows`, and `Connected` for both Home Assistant and the broker.

5. On the domain controller, add an A record `nodered` in `lauckserv.net` to
   192.168.39.100. Wait until this prints that address:

   ```bash
   getent hosts nodered.lauckserv.net
   ```

   Open it, log in as `admin`, and trigger an automation. Then remove the copy:

   ```bash
   rm nodered.tar
   ```

**Going back:** first stop the new one, with a pull request that adds `replicas: 0` under
`controllers.main` in its `values.yaml`. Then revert the pull request of step 4 and delete
the DNS record. Changes made since the move are only in the new one.

**Afterwards:** when it has worked for a week or so, remove `apps/internal/nodered`,
which deletes the old one. Check first that its data is kept or archived.
