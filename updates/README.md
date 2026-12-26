# Update Docker Compose apps, with a rollback of the image and the data

[`update-with-rollback.sh`](update-with-rollback.sh) updates Compose apps one at a time. If the new version doesn't answer, the old image and the data from before the update come back.

It's a general version of the script that updates this server, which is tied to CasaOS and stays private: [what that one does, and how its monthly runs went](server-runs.md).

## Use

Needs `bash` 4.4 or later, Docker with Compose v2, `curl` 7.75 or later, `flock` and `setsid` (both in util-linux). List the apps in a file, one per line ([`apps.example.conf`](apps.example.conf) explains the fields):

```text
notes|/srv/notes/compose.yaml|http://127.0.0.1:9001/health|200|/srv/notes/data|OK
```

```bash
./update-with-rollback.sh probe apps.conf     # does every app answer, can it be updated? changes nothing
./update-with-rollback.sh dry-run apps.conf   # downloads, says what would change, stops nothing
./update-with-rollback.sh run apps.conf
```

For each app it checks that the app answers now, sets the running image aside, downloads the new one, stops the app, copies its data and compares the copy, then starts the new version. The new version has to answer twice in a row without restarting in between. If it doesn't, the old image and the old data come back. Output with a version that crashes after converting its database (Compose lines left out):

```text
2026-12-25 06:45:14  app doesn't answer after the update, going back
    app-1  | version 2 crashes
2026-12-25 06:45:17  app keeps its version: rolled back, image and data
0 updated, 0 already up to date, not updated: app
```

Some apps are left alone, with the reason in the output:

- The app wasn't started from the compose files of the list, or not with the settings they give now. An override file counts: list it too, `compose.yaml,compose.override.yaml`.
- The app can write to a folder or volume that isn't in its data list. The new version could convert a database there and the rollback wouldn't bring it back. Add the folder, or write `!/srv/notes/cache` if you don't want it copied. A folder is copied whole, so one with `!` can't be inside another one of the list.
- One of its services is stopped, because an update would start it. A job that another service waits for (`service_completed_successfully`) is fine: it runs again with the update, and in its old version after a rollback. If no service waits for it, the app is left alone: add a `depends_on` with that condition. A service that was never started stays that way.

Start with `probe`, it runs the same checks.

- The version that failed is remembered and isn't tried again. The next one is.
- Without a data copy, or without enough disk space (twice the size of all the app's data, plus the margin), there is no update.
- What the failed version wrote is kept next to the data copy.
- The exit code is 0 when all is well, 3 when an app kept its old version, 1 when an app is down, even if it was before the run. With the last line as a summary, it can run under [`run-and-report.sh`](../monitoring/run-and-report.sh), with its key in the `WARNING_KEYS` variable so that 3 counts as a warning.

Limits:

- It follows the tag of the compose file: `:latest` and `:2` move, `:2.3.1` never does.
- The health check follows redirects and doesn't verify the HTTPS certificate (`curl -k`), so an app with a self-signed one works, and an expired one isn't reported.
- It only sees what the health check sees. A feature that breaks behind a working page goes unnoticed.
- Data copies are never deleted, so clean them up from time to time. The files keep their owners, so that can need `sudo`. Only the image from before the last update is kept, and an update that was rolled back counts too. `dry-run` doesn't touch it.
- What an app writes outside its volumes and folders goes away with its old container, as with any `docker compose up`, and a rollback doesn't bring it back.
- A database in another compose project isn't seen or copied, so it stays converted after a rollback. Don't list an app that uses one.
- Two apps on the same tag: after one is rolled back, `docker compose up -d` in the other one starts the old version too, maybe on newer data. Run the script again first.
- Docker kills a database that takes more than 10 s to stop, and the copy is made from what's left. Give it a longer `stop_grace_period` in the compose file, the script follows it.
- Ctrl-C during a download leaves the app as it was. While an app is stopped, it waits until that app runs again, updated or rolled back. The run ends there.
- If the run is cut (power loss, reboot, `kill -9`), the app it was working on can stay stopped. The next run refuses to start and says where the data copy is. Closing the SSH session doesn't stop it. With `| tee update.log` the log ends there, use `> update.log 2>&1` to get all of it.
- The copies keep owners, modes and dates, but not ACLs or extended attributes. After a rollback the restored folders have lost theirs.
- A new version gets about 150 s to answer, plus the time of the tries themselves. If a big database takes longer to convert, raise `TRIES`. To give a refused version another chance, empty its file in `~/app-updates/refused`.
- A volume without a name changes its name when the app is taken down. Give it one in the compose file, otherwise the list has to be corrected each time. Some images make one themselves: Navidrome does for `/music` if nothing is mounted there.
- Two apps that write to the same folder: the other one keeps running during the copy and the rollback. Don't list such an app.
- An app started with `--scale` comes back with the number of containers of its compose file.
- Don't use it on apps managed by CasaOS, which keeps its own record of them.

## Tested on

Four real apps in a throwaway Docker 29.10, on 25 December 2026, each with some data in it ([script](../tests/real-apps.sh)):

| App | From | To | Result |
| --- | --- | --- | --- |
| AdGuard Home | 0.107.52 | 1.0.3 | Updated, DNS rewrite still there |
| Flatnotes | 5.0.0 | 5.5.5 | Updated, note still there |
| Navidrome | 0.53.3 | 0.66.0 | Updated, user and playlist still there |
| Uptime Kuma | 1.23.16 | 2.5.13 | Rolled back on purpose, with a health check only version 1 passes. Version 2 had converted the database, and version 1 got its own back |

The [test suite](../tests/test-update-with-rollback.sh) covers the failures (crash loop, not enough room, Ctrl-C, closed session, failed rollback) with a small app made for it, on every push. The script hasn't run on the apps of this server, which CasaOS manages.

## Going back by hand

Needed if the rollback fails too, or if the run was cut. The message gives the folder of the data copy. `contents.txt` in there says what goes where:

```text
image update-rollback/photos:1 = ghcr.io/owner/photos:latest
data 1 = /srv/photos/db
data 2 = photos_model-cache
```

Stop the app, give each image its name back, put each copy back, start. `put_back` takes a folder or a volume, and moves what is there now next to the copy, so nothing is lost if you got one wrong. If it says `No space left on device`, nothing was put back: make room and run the same line again:

```bash
copy=~/app-updates/data/photos-20261225-064514
put_back() {
  docker run --rm -v "$copy/$1":/from:ro -v "$2":/to -v "$copy/$1-aside-$(date +%s)":/aside alpine \
    sh -c 'find /to -mindepth 1 -maxdepth 1 -exec mv {} /aside/ \; && [ -z "$(ls -A /to)" ] && cp -a /from/. /to/'
}
docker compose -f /srv/photos/compose.yaml stop
docker tag update-rollback/photos:1 ghcr.io/owner/photos:latest
put_back 1 /srv/photos/db
put_back 2 photos_model-cache
docker compose -f /srv/photos/compose.yaml up -d --pull never
```

If a `data` line is missing, the run was cut during the copy. The new version hadn't started yet, so the app's own data is still good: skip `put_back`. Once the app answers, empty `~/app-updates/interrupted` if there is something in it.

The tests run these commands after a rollback that fails.
