#!/bin/sh
# Installs Postgres 17, the API, the nightly sweep and the backup on a Raspberry Pi (Debian 13 / Raspberry
# Pi OS trixie, arm64). Run as root over SSH, from this folder, after copying the folder and the two binaries
# (built on the Mac, see below) to the Pi:
#
#   # on the Mac, from backend/ (a Pi 3B on a 64-bit OS; on a 32-bit OS use GOARCH=arm GOARM=7)
#   for c in api collector; do CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o deploy/pi/$c-linux-arm64 ./cmd/$c; done
#   scp -r deploy/pi <you>@<pi>:ringgit-pi
#   # on the Pi
#   sudo sh ringgit-pi/install.sh
#
# Safe to run again (an update). It never overwrites /etc/ringgit-radar/env and never touches the data: a new
# database is empty, restore a dump into it (README). It does not start a sweep; run one by hand to test:
#   sudo systemctl start ringgit-collector.service && journalctl -u ringgit-collector -n 30
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo sh $0" >&2; exit 1; }
for b in api collector; do
  [ -f "$here/$b-linux-arm64" ] || { echo "$b-linux-arm64 is missing next to this script" >&2; exit 1; }
done

id ringgit >/dev/null 2>&1 || useradd --system --home-dir /opt/ringgit-radar --shell /usr/sbin/nologin ringgit
# the one who ran sudo may read the backups, so the Mac can copy them off the Pi
[ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] && usermod -aG ringgit "$SUDO_USER"
install -d -o root -g root -m 755 /opt/ringgit-radar
install -d -o ringgit -g ringgit -m 750 /var/backups/ringgit-radar
find /var/backups/ringgit-radar -maxdepth 1 -name 'ringgit-*.dump' -type f -exec chmod 640 {} +
install -d -o root -g root -m 755 /etc/ringgit-radar
install -o root -g root -m 755 "$here/api-linux-arm64" /opt/ringgit-radar/api
install -o root -g root -m 755 "$here/collector-linux-arm64" /opt/ringgit-radar/collector
install -o root -g root -m 755 "$here/backup.sh" /opt/ringgit-radar/backup.sh
if [ ! -e /etc/ringgit-radar/env ]; then
  install -o root -g root -m 600 "$here/env.example" /etc/ringgit-radar/env
  echo "created /etc/ringgit-radar/env from the example"
fi
grep -q '^DATABASE_URL=postgres:///ringgit?host=/' /etc/ringgit-radar/env ||
  echo "warning: DATABASE_URL in /etc/ringgit-radar/env is not this Pi's Postgres (see env.example)" >&2

# Postgres on this Pi, reached over its socket as the ringgit user (peer authentication, no password);
# rsync lets the Mac copy the backups off
for p in postgresql-17 rsync; do
  dpkg -s "$p" >/dev/null 2>&1 || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$p"; }
done
conf=/etc/postgresql/17/main/conf.d/ringgit.conf
# restart only for a changed config: a restart during the 01:17 sweep would kill it
if ! cmp -s "$here/postgresql-ringgit.conf" "$conf"; then
  install -o root -g root -m 644 "$here/postgresql-ringgit.conf" "$conf"
  systemctl restart postgresql@17-main
fi
pg_isready -q -t 60
q() { (cd / && runuser -u postgres -- psql -Atq -c "$1"); }
roles="$(q "select count(*) from pg_roles where rolname='ringgit'")"
[ "$roles" != 0 ] || (cd / && runuser -u postgres -- createuser ringgit)
dbs="$(q "select count(*) from pg_database where datname='ringgit'")"
fresh=false
if [ "$dbs" = 0 ]; then
  (cd / && runuser -u postgres -- createdb -O ringgit ringgit)
  fresh=true
fi

install -o root -g root -m 644 "$here"/ringgit-api.service "$here"/ringgit-collector.service "$here"/ringgit-collector.timer \
  "$here"/ringgit-backup.service "$here"/ringgit-backup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now ringgit-collector.timer ringgit-backup.timer
systemctl enable ringgit-api.service
systemctl list-timers 'ringgit-*' --no-pager
if $fresh; then
  echo "created an empty database ringgit: restore a dump into it (README), then: systemctl start ringgit-api"
else
  systemctl restart ringgit-api.service
  systemctl is-active ringgit-api.service
fi
echo "done. The Cloudflare Tunnel (cloudflared) is installed separately: README."
