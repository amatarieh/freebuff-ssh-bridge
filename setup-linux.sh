#!/usr/bin/env bash
# setup-linux.sh - one-time SSH server setup for the Freebuff agent bridge.
#
# Run as root, once:
#   sudo ./setup-linux.sh
#
# Works on Arch (pacman) and Debian/Ubuntu (apt).
#
# What it changes (one documented undo step each, see README):
#   1. Installs and enables the SSH server.
#   2. Adds the agent public key to the chosen account.
#   3. Optional: one passwordless sudo line for that account (--passwordless-sudo).
#   4. Optional: turns password login off (--disable-password), after the test.
#
# Password login stays ON by default, so you cannot lock yourself out.
# Safe to run again: every step checks the current state first.

set -euo pipefail

ACCOUNT=""
PUBKEY=""
PASSWORDLESS_SUDO=0
DISABLE_PASSWORD=0

SUDOERS_FILE="/etc/sudoers.d/freebuff-agent"
DROPIN_FILE="/etc/ssh/sshd_config.d/99-freebuff-key-only.conf"
CONFIG_BACKUP="/etc/ssh/sshd_config.freebuff-backup"

die() { printf 'setup-linux: %s\n' "$*" >&2; exit 1; }
warn() { printf '\nWARNING: %s\n\n' "$*" >&2; }
step() { printf '==> %s\n' "$*"; }
ok() { printf '    ok: %s\n' "$*"; }

usage() {
  cat >&2 <<'EOF'
usage: sudo ./setup-linux.sh [options]

  --account NAME         account that the agent logs in as (default: you, the sudo user)
  --public-key PATH      public key to install (default: ~/.ssh/freebuff_agent_ed25519.pub)
  --passwordless-sudo    add one sudo rule: no password for that account (opt in, read the warning)
  --disable-password     turn off password login. Run this only after the key test works.
  -h, --help             show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --account)        [ $# -ge 2 ] || die "--account needs a value"; ACCOUNT="$2"; shift 2 ;;
    --public-key)     [ $# -ge 2 ] || die "--public-key needs a value"; PUBKEY="$2"; shift 2 ;;
    --passwordless-sudo) PASSWORDLESS_SUDO=1; shift ;;
    --disable-password)  DISABLE_PASSWORD=1; shift ;;
    -h|--help)        usage; exit 0 ;;
    *) die "unknown option: $1 (use --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "run this with sudo: sudo ./setup-linux.sh"

INVOKER="${SUDO_USER:-root}"
INVOKER_HOME="$(getent passwd "$INVOKER" 2>/dev/null | cut -d: -f6 || true)"
[ -n "${INVOKER_HOME:-}" ] || INVOKER_HOME="$HOME"
[ -n "$ACCOUNT" ] || ACCOUNT="$INVOKER"
[ -n "$PUBKEY" ]  || PUBKEY="$INVOKER_HOME/.ssh/freebuff_agent_ed25519.pub"

getent passwd "$ACCOUNT" >/dev/null 2>&1 || die "account '$ACCOUNT' does not exist"
ACCOUNT_HOME="$(getent passwd "$ACCOUNT" | cut -d: -f6)"
ACCOUNT_GROUP="$(id -gn "$ACCOUNT")"

[ -f "$PUBKEY" ] || die "public key not found: $PUBKEY
Run ./key-setup.sh as that user first, or pass --public-key PATH."
KEYLINE="$(head -n 1 "$PUBKEY" | tr -d '\r')"
case "$KEYLINE" in
  ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-\ *) ;;
  *) die "this is not a public key: $PUBKEY" ;;
esac

step "account: $ACCOUNT   key: $PUBKEY"

# ------------------------------------------------------------ 1. package + svc
FAMILY=""
if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case " ${ID:-} ${ID_LIKE:-} " in
    *arch*|*manjaro*) FAMILY=arch ;;
    *debian*|*ubuntu*) FAMILY=debian ;;
  esac
fi
[ -n "$FAMILY" ] || die "unsupported distribution. This script supports Arch and Debian families."

if [ "$FAMILY" = arch ]; then
  if pacman -Qq openssh >/dev/null 2>&1; then
    ok "openssh already installed"
  else
    step "installing openssh"
    pacman -S --needed --noconfirm openssh
    ok "openssh installed"
  fi
  SERVICE="sshd"
else
  if dpkg -s openssh-server >/dev/null 2>&1; then
    ok "openssh-server already installed"
  else
    step "installing openssh-server"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server
    ok "openssh-server installed"
  fi
  SERVICE="ssh"
  systemctl cat sshd.service >/dev/null 2>&1 && SERVICE="sshd"
fi

step "SSH service: $SERVICE"
systemctl enable "$SERVICE" >/dev/null 2>&1 || die "cannot enable $SERVICE"
systemctl start "$SERVICE" 2>/dev/null || true
systemctl is-active --quiet "$SERVICE" || die "$SERVICE did not start. Check: systemctl status $SERVICE"
ok "enabled and running"

# -------------------------------------------------------------- 2. public key
step "authorized_keys for $ACCOUNT"
SSH_DIR="$ACCOUNT_HOME/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"
install -d -m 700 -o "$ACCOUNT" -g "$ACCOUNT_GROUP" "$SSH_DIR"
[ -f "$AUTH_KEYS" ] || install -m 600 -o "$ACCOUNT" -g "$ACCOUNT_GROUP" /dev/null "$AUTH_KEYS"
if grep -qxF "$KEYLINE" "$AUTH_KEYS"; then
  ok "key already present"
else
  printf '%s\n' "$KEYLINE" >> "$AUTH_KEYS"
  ok "key added"
fi
chown "$ACCOUNT:$ACCOUNT_GROUP" "$AUTH_KEYS"
chmod 600 "$AUTH_KEYS"
chmod 700 "$SSH_DIR"
ok "$AUTH_KEYS is mode 600"

# -------------------------------------------------------- 3. passwordless sudo
if [ "$PASSWORDLESS_SUDO" -eq 1 ]; then
  warn "This adds: $ACCOUNT ALL=(ALL) NOPASSWD: ALL
Any process that can use that SSH key becomes root without a password.
Keep the private key private, keep port 22 off the internet, and remove
$SUDOERS_FILE when you no longer need it."
  command -v visudo >/dev/null 2>&1 || die "visudo is not installed (install sudo first)"
  step "passwordless sudo for $ACCOUNT"
  TMP_SUDO="$(mktemp)"
  printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$ACCOUNT" > "$TMP_SUDO"
  visudo -cf "$TMP_SUDO" >/dev/null || { rm -f "$TMP_SUDO"; die "the sudo rule is not valid"; }
  if [ -f "$SUDOERS_FILE" ] && cmp -s "$TMP_SUDO" "$SUDOERS_FILE"; then
    ok "rule already present"
    rm -f "$TMP_SUDO"
  else
    install -m 0440 -o root -g root "$TMP_SUDO" "$SUDOERS_FILE"
    rm -f "$TMP_SUDO"
    ok "rule written to $SUDOERS_FILE"
  fi
  grep -qE '^[@#]includedir[[:space:]]+/etc/sudoers\.d' /etc/sudoers 2>/dev/null ||
    warn "/etc/sudoers does not include /etc/sudoers.d. Add: @includedir /etc/sudoers.d"
else
  step "passwordless sudo: skipped (use --passwordless-sudo to add it)"
fi

# --------------------------------------------------- 4. key-only (after test)
SSHD_BIN="$(command -v sshd || true)"
[ -n "$SSHD_BIN" ] || { [ -x /usr/sbin/sshd ] && SSHD_BIN=/usr/sbin/sshd; }

if [ "$DISABLE_PASSWORD" -eq 1 ]; then
  step "turning password login off"
  install -d -m 755 /etc/ssh/sshd_config.d
  NEW_DROPIN="# Written by setup-linux.sh. Remove this file to allow passwords again.
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
"
  if [ -f "$DROPIN_FILE" ] && [ "$(cat "$DROPIN_FILE")" = "$NEW_DROPIN" ]; then
    ok "drop-in already in place"
  else
    printf '%s' "$NEW_DROPIN" > "$DROPIN_FILE"
    chmod 644 "$DROPIN_FILE"
    ok "written $DROPIN_FILE"
  fi

  if ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config; then
    [ -f "$CONFIG_BACKUP" ] || cp -p /etc/ssh/sshd_config "$CONFIG_BACKUP"
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    ok "added the sshd_config.d include (backup: $CONFIG_BACKUP)"
  else
    ok "sshd_config already includes sshd_config.d"
  fi

  [ -n "$SSHD_BIN" ] || die "cannot find sshd to validate the config"
  "$SSHD_BIN" -t || {
    rm -f "$DROPIN_FILE"
    die "sshd rejected the config. The drop-in was removed. Nothing was restarted."
  }
  systemctl restart "$SERVICE" || die "cannot restart $SERVICE"
  if "$SSHD_BIN" -T 2>/dev/null | grep -qi '^passwordauthentication no'; then
    ok "password login is off"
  else
    die "password login still looks enabled. Check /etc/ssh/sshd_config by hand."
  fi
else
  step "password login: still ON (safe default). Test the key first, then run:"
  printf '    sudo ./setup-linux.sh --disable-password\n\n'
fi

printf '\nDone. Test it from the repository folder:\n'
printf '  ./run-remote localhost "whoami"\n'
printf '  ./run-remote localhost "sudo -n id -u"   # prints 0 if sudo needs no password\n\n'
printf 'Undo steps are in README.md.\n'
