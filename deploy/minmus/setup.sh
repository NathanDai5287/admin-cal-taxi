#!/usr/bin/env bash
# Moves the cal.taxi websites to minmus: secrets, build, services, tunnel, then DNS.
# Safe to run again. It skips what is done and stops at the first problem.
#
#   sudo bash ~/apps/admin-cal-taxi/repo/deploy/minmus/setup.sh
set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  user="${SUDO_USER:-}"
  if [[ -z "$user" || "$user" == root ]]; then
    echo "Log in as the user who owns the site, then run this with sudo."
    exit 1
  fi
  loginctl enable-linger "$user" # keeps the site running while nobody is logged in
  # The site runs as the normal user, so nothing after this line needs root.
  exec runuser -u "$user" -- env HOME="$(getent passwd "$user" | cut -d: -f6)" \
    XDG_RUNTIME_DIR="/run/user/$(id -u "$user")" bash "$(readlink -f "$0")"
fi

APP_DIR="$HOME/apps/admin-cal-taxi"
ENV_FILE="$APP_DIR/shared/production.env"
UNITS="$HOME/.config/systemd/user"
TUNNEL=admin-cal-taxi
TUNNEL_CREDENTIALS="$HOME/.cloudflared/$TUNNEL.json"
TUNNEL_CONFIG="$HOME/.cloudflared/$TUNNEL.yml"
HOSTS=(www.cal.taxi admin.cal.taxi reimbursements.cal.taxi cal.taxi)
PAGES=(https://cal.taxi/ https://www.cal.taxi/ https://admin.cal.taxi/reimbursements/login https://reimbursements.cal.taxi/login)
ATTEMPTS=60
WAIT_SECONDS=5

step() { printf '\n== %s\n' "$*"; }
stop() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

# Pastes stay hidden. Values are limited to characters that both bash and systemd
# read literally inside single quotes.
ask_secret() {
  local name="$1" hint="$2" value
  if grep -q "^$name=." "$ENV_FILE"; then
    echo "$name is already set."
    return
  fi
  printf '\n%s\n  %s\n  Paste it (it stays hidden), or press Enter to skip: ' "$name" "$hint"
  IFS= read -rs value
  echo
  if [[ -z "$value" ]]; then
    echo "  Skipped."
    return
  fi
  if [[ ! "$value" =~ ^[A-Za-z0-9._:/+=@-]+$ ]]; then
    echo "  That has a space, quote, or symbol this script does not accept. Skipped."
    return
  fi
  sed -i "/^#$name=/d" "$ENV_FILE"
  printf "%s='%s'\n" "$name" "$value" >> "$ENV_FILE"
  echo "  Saved."
}

collect_secrets() {
  step "1/6 Secrets"
  echo "Vercel cannot show these. Skip any you do not have; run this script again to add them."
  ask_secret RESEND_API_KEY "Resend > API Keys > create one with full access. Without it, no email sends."
  ask_secret RUSH_KV_REST_API_URL "Upstash > the rush database > REST API. Without it, rush data does not load."
  ask_secret RUSH_KV_REST_API_TOKEN "On the same Upstash page."
  ask_secret DOCUMENSO_WEBHOOK_SECRET "sign.cal.taxi > Settings > Webhooks. Without it, signed contracts do not update orders."
  ask_secret EMAIL_TRACKING_SECRET "Your records. Or paste the output of: openssl rand -hex 32 (stops tracking for emails already sent)."
  ask_secret GEMINI_API_KEY "Google AI Studio. Only AI features use it."
}

pause_automatic_deploys() {
  systemctl --user stop admin-cal-taxi-deploy.timer 2>/dev/null || true
  while [[ "$(systemctl --user is-active admin-cal-taxi-deploy.service)" == activating ]]; do
    echo "Waiting for a deploy that is already running."
    sleep "$WAIT_SECONDS"
  done
}

# Also runs when the script stops early, so a failed rerun does not leave deploys off.
# shellcheck disable=SC2329
resume_automatic_deploys() {
  if systemctl --user --quiet is-enabled admin-cal-taxi-deploy.timer 2>/dev/null; then
    systemctl --user start admin-cal-taxi-deploy.timer
  fi
}

build_site() {
  step "2/6 Build main (about two minutes)"
  git -C "$APP_DIR/repo" pull --quiet --ff-only
  "$APP_DIR/repo/deploy/minmus/deploy.sh" main || stop "The build failed. See the messages above."
  local commit
  commit="$(git -C "$APP_DIR/repo" rev-parse origin/main)"
  [[ "$(readlink "$APP_DIR/current")" == *"/$commit-"* ]] || stop "The new version did not go live."
}

start_services() {
  step "3/6 Start the website and automatic deploys"
  mkdir -p "$UNITS"
  cp "$APP_DIR/current/deploy/minmus/systemd/"* "$UNITS/"
  systemctl --user daemon-reload
  systemctl --user reset-failed admin-cal-taxi-deploy.service 2>/dev/null || true
  systemctl --user enable --now admin-cal-taxi-web.service admin-cal-taxi-deploy.timer
}

start_tunnel() {
  step "4/6 Cloudflare tunnel"
  if [[ ! -f "$HOME/.cloudflared/cert.pem" ]]; then
    echo "Open the link below on any device and choose cal.taxi."
    cloudflared tunnel login
  fi
  if [[ ! -f "$TUNNEL_CREDENTIALS" ]]; then
    cloudflared tunnel create --credentials-file "$TUNNEL_CREDENTIALS" "$TUNNEL" \
      || stop "Could not create the tunnel. If the name is taken, run: cloudflared tunnel delete $TUNNEL"
  fi
  tunnel_id="$(grep -oE '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' "$TUNNEL_CREDENTIALS" | head -1)"
  sed "s/TUNNEL_ID/$tunnel_id/" "$APP_DIR/current/deploy/minmus/cloudflared.yml" > "$TUNNEL_CONFIG"
  cloudflared tunnel --config "$TUNNEL_CONFIG" ingress validate

  local since attempt
  since="$(date '+%Y-%m-%d %H:%M:%S')"
  systemctl --user enable admin-cal-taxi-cloudflared.service
  systemctl --user restart admin-cal-taxi-cloudflared.service
  for ((attempt = 0; attempt < ATTEMPTS; attempt++)); do
    if journalctl --user -u admin-cal-taxi-cloudflared --since "$since" --no-pager \
      | grep "Registered tunnel connection" > /dev/null; then
      echo "Connected to Cloudflare."
      return
    fi
    sleep 1
  done
  stop "The tunnel did not connect. See: journalctl --user -u admin-cal-taxi-cloudflared"
}

save_old_dns() {
  local backup="$APP_DIR/shared/dns-before-minmus.txt" host
  [[ -f "$backup" ]] && return
  for host in "${HOSTS[@]}"; do
    dig +noall +answer "$host" CNAME "$host" A
  done > "$backup.partial"
  mv "$backup.partial" "$backup"
  echo "Saved the old DNS records in $backup"
}

route_host() {
  local host="$1" output
  if ! output="$(cloudflared tunnel route dns --overwrite-dns "$tunnel_id" "$host" 2>&1)"; then
    printf '%s\n' "$output"
    echo "Cloudflare refused $host. In its dashboard, open cal.taxi > DNS, delete the A, AAAA, and"
    echo "CNAME records named $host, and leave MX and TXT alone. Then run this script again."
    exit 1
  fi
  printf '%s\n' "$output"
  # Signed in to another domain, cloudflared creates "cal.taxi.other-domain.com" instead.
  if grep -qF "$host." <<< "$output"; then
    stop "Cloudflare is signed in to the wrong domain. Delete ~/.cloudflared/cert.pem, run this again, and choose cal.taxi."
  fi
}

switch_dns() {
  step "5/6 Point the domains at minmus"
  save_old_dns
  local host
  for host in "${HOSTS[@]}"; do
    route_host "$host"
  done
}

check_live() {
  step "6/6 Check the public sites (up to five minutes)"
  local page code attempt failed=0
  for page in "${PAGES[@]}"; do
    for ((attempt = 0; attempt < ATTEMPTS; attempt++)); do
      # Asks Cloudflare directly, so an old address remembered by minmus does not matter.
      code="$(curl --silent --max-time 10 --output /dev/null --write-out '%{http_code}' \
        --doh-url https://1.1.1.1/dns-query "$page" || true)"
      [[ "$code" == 200 ]] && break
      sleep "$WAIT_SECONDS"
    done
    echo "$code $page"
    [[ "$code" == 200 ]] || failed=1
  done
  [[ "$failed" == 0 ]] || stop "Not every site answers yet. DNS may need a few more minutes; then run this again."
  printf '\nDone. The cal.taxi sites now run on minmus.\n'
}

main() {
  [[ -f "$ENV_FILE" ]] || stop "$ENV_FILE is missing."
  collect_secrets
  trap resume_automatic_deploys EXIT
  pause_automatic_deploys
  build_site
  start_services
  start_tunnel
  switch_dns
  check_live
}

# On one line, because the script updates its own file partway through.
main; exit
