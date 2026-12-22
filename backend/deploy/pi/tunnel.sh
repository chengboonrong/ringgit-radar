#!/bin/sh
# Installs cloudflared from Cloudflare's apt repository and runs the ringgit-pi tunnel as a service.
# Copy next to this script, from the Mac's ~/.cloudflared: the tunnel's <id>.json credentials (secret).
#   sudo sh ringgit-pi/tunnel.sh
# Safe to run again. It moves the credentials file to /etc/cloudflared (root only).
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo sh $0" >&2; exit 1; }
id="$(sed -n 's/^tunnel: *//p' "$here/cloudflared.yml")"
[ -n "$id" ] || { echo "no tunnel id in cloudflared.yml" >&2; exit 1; }

if ! command -v cloudflared >/dev/null 2>&1; then
  install -d -m 755 /usr/share/keyrings
  curl -fsSL https://pkg.cloudflare.com/cloudflare-public-v2.gpg -o /usr/share/keyrings/cloudflare-public-v2.gpg
  echo 'deb [signed-by=/usr/share/keyrings/cloudflare-public-v2.gpg] https://pkg.cloudflare.com/cloudflared any main' \
    > /etc/apt/sources.list.d/cloudflared.list
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cloudflared
fi

install -d -o root -g root -m 700 /etc/cloudflared
if [ -f "$here/$id.json" ]; then
  install -o root -g root -m 600 "$here/$id.json" "/etc/cloudflared/$id.json"
  rm -f "$here/$id.json"
fi
[ -f "/etc/cloudflared/$id.json" ] || { echo "missing the tunnel credentials $id.json" >&2; exit 1; }
install -o root -g root -m 644 "$here/cloudflared.yml" /etc/cloudflared/config.yml
cloudflared --config /etc/cloudflared/config.yml tunnel ingress validate

if systemctl cat cloudflared.service >/dev/null 2>&1; then
  systemctl restart cloudflared.service
else
  cloudflared --config /etc/cloudflared/config.yml service install
fi
sleep 5
systemctl is-active cloudflared.service
echo "done: curl https://ringgitradar-api.snitco.com/healthz"
