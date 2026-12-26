#!/usr/bin/env bash
# Set the VM up (Debian 13), as root, on the VM: vm.sh sends it there. Safe
# to run again. HOST is the public name, IMAGES the registry, BUCKET where
# backups go. Secrets are made here, once, and never leave the machine.
set -euo pipefail
: "${HOST:?}" "${IMAGES:?}" "${BUCKET:?}"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -yq podman aardvark-dns netavark caddy curl unattended-upgrades

# the data disk (formatted only if there's nothing on it)
DEV=/dev/disk/by-id/google-sosh-data
if ! blkid "$DEV" >/dev/null; then mkfs.ext4 -q -L sosh-data "$DEV"; fi
install -d /var/lib/sosh
grep -q LABEL=sosh-data /etc/fstab || echo 'LABEL=sosh-data /var/lib/sosh ext4 defaults,nofail 0 2' >> /etc/fstab
systemctl daemon-reload
mountpoint -q /var/lib/sosh || mount /var/lib/sosh
chmod 750 /var/lib/sosh
install -d -m 700 /var/lib/sosh/postgres

# 4 GB is enough to run it; the swap is for surprises
if [ ! -f /swapfile ]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap -q /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab && swapon /swapfile
fi

umask 077
[ -s /var/lib/sosh/db.env ] || echo "POSTGRES_PASSWORD=$(openssl rand -hex 24)" > /var/lib/sosh/db.env
[ -s /var/lib/sosh/env ] || cat > /var/lib/sosh/env <<EOF
SECRET_KEY_BASE=$(openssl rand -base64 48 | tr -d '\n')
# Email. Without SMTP_HOST, emails (codes included) only go to the journal.
# SMTP_HOST=smtp.mailgun.org
# SMTP_PORT=587
# SMTP_USERNAME=
# SMTP_PASSWORD=
# MAIL_FROM=no-reply@makeavoy.com
EOF
umask 022
echo "PHX_HOST=$HOST" > /etc/sosh-host.env

# The containers, as systemd units (podman's quadlet), under the names
# deploy/sosh-deploy knows them by.
install -d /etc/containers/systemd
cat > /etc/containers/systemd/sosh.network <<'EOF'
[Network]
NetworkName=sosh
EOF
cat > /etc/containers/systemd/podman-sosh-db.container <<'EOF'
[Unit]
Description=Postgres for sosh
RequiresMountsFor=/var/lib/sosh
[Container]
ContainerName=sosh-db
Image=docker.io/library/postgres:17
Network=sosh.network
Environment=POSTGRES_USER=sosh POSTGRES_DB=sosh
EnvironmentFile=/var/lib/sosh/db.env
Volume=/var/lib/sosh/postgres:/var/lib/postgresql/data
HealthCmd=pg_isready -U sosh -h 127.0.0.1
HealthInterval=30s
HealthStartPeriod=60s
HealthStartupCmd=pg_isready -U sosh -h 127.0.0.1
HealthStartupInterval=2s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=300
[Install]
WantedBy=multi-user.target
EOF
cat > /etc/containers/systemd/podman-sosh.container <<'EOF'
[Unit]
Description=sosh
Requires=podman-sosh-db.service
After=podman-sosh-db.service
[Container]
ContainerName=sosh
Image=localhost/sosh:live
Pull=never
Network=sosh.network
PublishPort=127.0.0.1:4000:4000
Environment=DB_HOST=sosh-db DB_USER=sosh DB_NAME=sosh TRUST_PROXY=1
EnvironmentFile=/etc/sosh-host.env
EnvironmentFile=/var/lib/sosh/db.env
EnvironmentFile=/var/lib/sosh/env
StopTimeout=30
[Service]
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF

# Caddy: https for HOST, certificates and all, and the caller's address
# where sosh looks for it (SoshWeb.ClientIP). The DNS record has to point
# straight here: Cloudflare's proxy would make everyone look like Cloudflare.
cat > /etc/caddy/Caddyfile <<EOF
$HOST {
	encode gzip
	reverse_proxy 127.0.0.1:4000 {
		header_up X-Real-IP {remote_host}
	}
}
EOF

# a registry login from the VM's own service account, good for an hour
cat > /usr/local/bin/sosh-update <<EOF
#!/usr/bin/env bash
# Put an image from the registry live: sosh-update [COMMIT] (default the last built)
set -euo pipefail
[ "\$(id -u)" -eq 0 ] || exec sudo "\$0" "\$@"
curl -sf -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token |
  sed 's/.*"access_token":"\([^"]*\)".*/\1/' | podman login -u oauth2accesstoken --password-stdin ${IMAGES%%/*} >/dev/null
export SOSH_RELEASES=$IMAGES
exec sosh-deploy release "\${1:-latest}"
EOF
cat > /usr/local/bin/sosh-backup <<EOF
#!/usr/bin/env bash
# The database, dumped to the backup bucket (kept 30 days).
set -euo pipefail
f="\$(mktemp)"; trap 'rm -f "\$f"' EXIT
podman exec sosh-db pg_dump -U sosh sosh | gzip > "\$f"
t="\$(curl -sf -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token | sed 's/.*"access_token":"\([^"]*\)".*/\1/')"
n="sosh-\$(date -u +%Y%m%d-%H%M%S).sql.gz"
curl -sSf -o /dev/null -X POST -H @- -H 'Content-Type: application/gzip' --data-binary @"\$f" \\
  "https://storage.googleapis.com/upload/storage/v1/b/$BUCKET/o?uploadType=media&name=\$n" <<< "Authorization: Bearer \$t"
echo "backed up to gs://$BUCKET/\$n (\$(stat -c %s "\$f") bytes)"
EOF
install -m 755 "$(dirname "$0")/sosh-deploy" /usr/local/bin/sosh-deploy
chmod 755 /usr/local/bin/sosh-update /usr/local/bin/sosh-backup
cat > /etc/systemd/system/sosh-backup.service <<'EOF'
[Unit]
Description=Back up sosh's database
[Service]
Type=oneshot
ExecStart=/usr/local/bin/sosh-backup
EOF
cat > /etc/systemd/system/sosh-backup.timer <<'EOF'
[Unit]
Description=Back up sosh's database nightly
[Timer]
OnCalendar=*-*-* 07:30:00 UTC
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable -q --now sosh-backup.timer
systemctl enable -q caddy; systemctl restart caddy
systemctl start podman-sosh-db
if podman image exists localhost/sosh:live; then systemctl restart podman-sosh; fi
systemctl is-active podman-sosh-db caddy sosh-backup.timer
