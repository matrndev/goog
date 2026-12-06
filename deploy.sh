#!/usr/bin/env bash
# Runs the transcriber on a Linux server (systemd, Debian/Ubuntu or Fedora/RHEL).
#
#   sudo ./deploy.sh install   first-time setup (or re-run to refresh it): packages, clone,
#                              goog.service on port 80, goog-update.timer (checks every 5 min)
#   sudo ./deploy.sh deploy    pull latest + restart, even if nothing changed
#   sudo ./deploy.sh update    pull + restart only if there's a new commit (the timer runs this)
#   sudo ./deploy.sh status | logs | restart | stop | start
#
# Override defaults with env vars: REPO=... BRANCH=... DIR=... sudo -E ./deploy.sh install
set -euo pipefail

REPO="${REPO:-https://github.com/matrndev/goog.git}"
BRANCH="${BRANCH:-main}"
DIR="${DIR:-/opt/goog}"
APP_USER="goog"

pull_and_restart() {
  git -C "$DIR" reset -q --hard "origin/$BRANCH"
  python3 -m pip install -q --break-system-packages --root-user-action=ignore -r "$DIR/requirements.txt"
  systemctl restart goog
  echo "deployed $(git -C "$DIR" log -1 --format='%h %s')"
}

install() {
  echo "==> packages"
  if command -v dnf >/dev/null; then
    dnf install -y -q git python3 python3-pip
  elif command -v apt-get >/dev/null; then
    apt-get update -qq && apt-get install -y -qq git python3 python3-pip
  fi

  id "$APP_USER" &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin "$APP_USER"

  echo "==> code in $DIR"
  if [[ ! -d "$DIR/.git" ]]; then
    git clone -q --branch "$BRANCH" "$REPO" "$DIR"
  else
    git -C "$DIR" fetch -q origin "$BRANCH" && git -C "$DIR" reset -q --hard "origin/$BRANCH"
  fi
  python3 -m pip install -q --break-system-packages --root-user-action=ignore -r "$DIR/requirements.txt"

  local need_env=""
  if [[ ! -f "$DIR/.env" ]]; then
    cat > "$DIR/.env" <<'EOF'
TWILIO_ACCOUNT_SID=ACxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
TWILIO_AUTH_TOKEN=your_auth_token
TWILIO_NUMBER=+10000000000
PUBLIC_URL=http://your.server.address
SPEECH_LANG=en-US
GAME_TOKEN=pick_a_long_random_string
EOF
    need_env=1
  fi
  chown root:"$APP_USER" "$DIR/.env" && chmod 640 "$DIR/.env"   # app can read the secrets, nobody else

  echo "==> systemd units"
  cat > /etc/systemd/system/goog.service <<EOF
[Unit]
Description=Twilio transcriber
After=network-online.target
Wants=network-online.target

[Service]
User=$APP_USER
WorkingDirectory=$DIR
Environment=PORT=80 PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 $DIR/server.py
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/goog-update.service <<EOF
[Unit]
Description=Pull goog repo and restart on new commits
After=network-online.target

[Service]
Type=oneshot
Environment=DIR=$DIR BRANCH=$BRANCH
ExecStart=/usr/bin/bash $DIR/deploy.sh update
EOF

  cat > /etc/systemd/system/goog-update.timer <<EOF
[Unit]
Description=Check for new goog commits every 5 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=5min
AccuracySec=10s

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable -q --now goog-update.timer

  echo "==> firewall"
  if command -v firewall-cmd >/dev/null && firewall-cmd --state &>/dev/null; then
    firewall-cmd -q --permanent --add-service=http && firewall-cmd -q --reload
  elif command -v ufw >/dev/null && ufw status | grep -q active; then
    ufw allow 80/tcp >/dev/null
  fi

  systemctl enable -q goog
  if [[ -n "$need_env" ]]; then
    echo
    echo "!! Fill in $DIR/.env, then run: sudo $DIR/deploy.sh restart"
  else
    systemctl restart goog
    sleep 2 && systemctl --no-pager --lines=5 status goog
  fi
}

# Everything runs from inside main, so bash has read the whole file before
# "git reset" can rewrite this script mid-run.
main() {
  [[ $EUID -eq 0 ]] || { echo "run with sudo"; exit 1; }
  case "${1:-}" in
    install) install ;;
    deploy)  git -C "$DIR" fetch -q origin "$BRANCH"; pull_and_restart ;;
    update)  git -C "$DIR" fetch -q origin "$BRANCH"
             if [[ "$(git -C "$DIR" rev-parse HEAD)" == "$(git -C "$DIR" rev-parse "origin/$BRANCH")" ]]; then
               echo "up to date ($(git -C "$DIR" log -1 --format=%h))"
             else
               pull_and_restart
             fi ;;
    status)  systemctl --no-pager status goog || true; echo; systemctl --no-pager list-timers goog-update.timer ;;
    logs)    journalctl -u goog -u goog-update -f ;;
    restart|stop|start) systemctl "$1" goog ;;
    *) echo "usage: sudo $0 {install|deploy|update|status|logs|restart|stop|start}"; exit 1 ;;
  esac
}

main "$@"
exit
