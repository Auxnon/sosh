# sosh on Google Cloud

One Compute Engine VM runs everything: Caddy (https) in front of the sosh
container, and Postgres beside it. There has to be exactly one server: each
universe is a live process in its memory, so nothing here scales out
(Cloud Run, GKE replicas and the like would each run their own copy).

```
players ──https──▶ Caddy :443 ──▶ 127.0.0.1:4000 sosh ──▶ sosh-db (postgres:17, on its own disk)
```

| Script | Does |
|---|---|
| `env.sh` | names: project, region, machine. Override in the environment |
| `create.sh` | makes the network, address, disk, buckets, registry and VM; costs money from then on |
| `build.sh [REF]` | builds the image from a commit, on Cloud Build |
| `vm.sh [HOST]` | sets the VM up (`vm-setup.sh`, run on it), or changes its host name |

All are safe to run again. They need `gcloud`, signed in as an owner of the
project.

## Updating

```sh
deploy/gcp/build.sh                    # builds HEAD; only what's committed
. deploy/gcp/env.sh
gcloud compute ssh sosh --tunnel-through-iap --zone $ZONE
sudo sosh-update                       # on the VM: the last one built, or sosh-update COMMIT
sudo sosh-deploy rollback              # back to the one before (see ../README.md)
```

## On the VM

- Logs: `sudo journalctl -u podman-sosh -f`. A console:
  `sudo podman exec -it sosh bin/sosh remote`.
- Secrets: `/var/lib/sosh/env` and `db.env`, made on the VM and kept nowhere
  else but the disk's snapshots. After changing one,
  `sudo systemctl restart podman-sosh`.
- Email: with `SMTP_HOST` unset, sign-up codes only go to the log. Google
  blocks port 25 on the way out; use 587 or 465.

## Backups

The database is dumped to `gs://<project>-backups` nightly (`sosh-backup`,
kept 30 days; the VM can add to it but not read or delete), and the data disk
gets a snapshot a day (kept 7). To restore a dump, download it, copy it to
the VM with `gcloud compute scp --tunnel-through-iap`, then there:

```sh
sudo systemctl stop podman-sosh
sudo podman exec sosh-db dropdb -U sosh sosh
sudo podman exec sosh-db createdb -U sosh sosh
gunzip -c FILE | sudo podman exec -i sosh-db psql -q -v ON_ERROR_STOP=1 -U sosh sosh
sudo systemctl start podman-sosh
```

## Moving sosh.makeavoy.com here

1. On the old server: `sudo systemctl stop podman-sosh`, then
   `sudo podman exec sosh-db pg_dump -U sosh sosh | gzip > sosh.sql.gz`.
2. Restore it here, as above. Put the old `SECRET_KEY_BASE` in
   `/var/lib/sosh/env`.
3. `deploy/gcp/vm.sh sosh.makeavoy.com`
4. In Cloudflare, point `sosh` at the VM's address, **DNS only** (grey
   cloud). Proxied, everyone would share Cloudflare's addresses for the
   sign-in limits, as Caddy passes on whoever connects to it.

## Taking it all down

The VM has deletion protection, and the data disk and backups outlive it.
Delete those by hand, once you're sure.
