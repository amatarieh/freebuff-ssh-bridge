#!/usr/bin/env bash
# key-setup.sh - create the one dedicated SSH key for the agent bridge.
#
# The key lives at a fixed path and never goes into git:
#   ~/.ssh/freebuff_agent_ed25519      (private, mode 600)
#   ~/.ssh/freebuff_agent_ed25519.pub  (public, mode 644)
#
# Safe to run again: an existing key is kept and only printed.
#
# Works on Linux, macOS and Windows Git Bash (Freebuff terminal.)

set -euo pipefail

KEY_DIR="${FREE_BUFF_KEY_DIR:-$HOME/.ssh}"
KEY="$KEY_DIR/freebuff_agent_ed25519"
PUB="$KEY.pub"
COMMENT="freebuff-agent"

die() { printf 'key-setup: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

command -v ssh-keygen >/dev/null 2>&1 || die "ssh-keygen is not installed. Install OpenSSH and run again."

umask 077
mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR" 2>/dev/null || true

if [ -f "$KEY" ]; then
  say "Key already exists, keeping it: $KEY"
  if [ ! -f "$PUB" ]; then
    ssh-keygen -y -f "$KEY" > "$PUB" || die "cannot read the existing private key: $KEY"
    say "Rebuilt the public key file: $PUB"
  fi
else
  ssh-keygen -t ed25519 -a 100 -N "" -C "$COMMENT" -f "$KEY" >/dev/null ||
    die "key generation failed"
  say "Created a new key pair:"
  say "  private: $KEY"
  say "  public:  $PUB"
fi

chmod 600 "$KEY"
chmod 644 "$PUB"

# Git Bash on Windows: chmod does not change the real NTFS permissions.
# Set an ACL that names only the current user, so the key stays private.
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    if command -v icacls.exe >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
      wkey="$(cygpath -w "$KEY")"
      owner="${USERNAME:-$(whoami)}"
      icacls.exe "$wkey" /inheritance:r >/dev/null ||
        die "icacls failed to remove inherited permissions on $wkey"
      icacls.exe "$wkey" /grant:r "${owner}:F" >/dev/null ||
        die "icacls failed to grant access to $owner on $wkey"
      acl="$(icacls.exe "$wkey" 2>/dev/null || true)"
      printf '%s\n' "$acl" | grep -qiF "$owner" ||
        die "the ACL of $wkey does not name $owner. Fix the file permissions by hand."
      say "Windows ACL set. Only $owner has access:"
      printf '%s\n' "$acl" | sed 's/^/  /'
    else
      say "NOTE: icacls not found, so the Windows file permissions were not checked."
    fi
    ;;
esac

[ -f "$KEY" ] || die "the private key is missing: $KEY"
if [ "$(wc -c < "$KEY")" -lt 100 ]; then
  die "the private key looks empty: $KEY"
fi

# Refuse to continue if the key was ever added to a git repository.
if git -C "$(dirname "$KEY")" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  say "WARNING: this key folder is inside a git repository. The private key must stay out of git."
fi

say ""
say "Public key (give this to the setup script):"
say ""
cat "$PUB"
say ""
say "Next steps:"
say "  Windows (as Administrator):  powershell -ExecutionPolicy Bypass -File .\\setup-windows.ps1"
say "  Linux   (as root):          sudo ./setup-linux.sh"
say "The setup scripts read this key file automatically."
