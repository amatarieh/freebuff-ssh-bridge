# freebuff-ssh-bridge

One dedicated SSH key, one small wrapper script and setup scripts for Windows and Linux. It lets a coding agent run commands on your own machine without a password prompt for each command:

```bash
./run-remote localhost "Get-Service sshd"
```

## What it does

- Creates one dedicated Ed25519 key at `~/.ssh/freebuff_agent_ed25519`; your other keys are untouched.
- Installs and starts OpenSSH Server, allows only that key, and turns off password login.
- Opens the SSH port for the local subnet only. It does not expose the machine to the internet.
- Logs in as your own account. On Windows an administrator SSH session is already elevated.

## Requirements

- **Windows:** Windows 10/11 or Windows Server, PowerShell 5.1+, Git for Windows (Git Bash, `ssh-keygen`), administrator rights once for setup.
- **Linux:** Arch, Debian or Ubuntu family, `bash`, `ssh-keygen`, `sudo`; run setup as root.

## One-time setup

```bash
git clone https://github.com/amatarieh/freebuff-ssh-bridge.git
cd freebuff-ssh-bridge
chmod +x key-setup.sh setup-linux.sh run-remote
./key-setup.sh
```

Windows, in an Administrator PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1
```

Linux:

```bash
sudo ./setup-linux.sh
# after key login works, close password login:
sudo ./setup-linux.sh --disable-password
```

Both setup scripts are safe to run again. Undo steps are listed in the script headers.

## Hosts and usage

Copy `hosts.example` to `hosts.conf` (ignored by git) and list one machine per line as `alias = user@host:port`:

```bash
cp hosts.example hosts.conf
```

Then run commands through the wrapper:

```bash
./run-remote <alias> "<command>"
./run-remote localhost "whoami"
./run-remote workstation "systemctl status nginx"
```

On Windows the remote shell is PowerShell 5.1, so use `;` instead of `&&`. Quote the whole remote command and escape `$` for bash when needed.

| Variable | Default | Meaning |
| --- | --- | --- |
| `FREE_BUFF_KEY` | `~/.ssh/freebuff_agent_ed25519` | Private key path. |
| `FREE_BUFF_HOSTS` | `./hosts.conf` | Hosts file. |
| `FREE_BUFF_KNOWN_HOSTS` | `~/.ssh/freebuff_known_hosts` | Host key file for this bridge. |
| `FREE_BUFF_CONNECT_TIMEOUT` | `10` | Connection timeout in seconds. |
| `FREE_BUFF_SSH` | Windows `ssh.exe` on Windows, `ssh` elsewhere | SSH client. |

## Files

| Path | Purpose |
| --- | --- |
| `key-setup.sh` | Creates the dedicated key without overwriting existing keys. |
| `setup-windows.ps1` | Installs/configures OpenSSH Server and firewall on Windows. |
| `setup-linux.sh` | Installs/configures OpenSSH Server and optional passwordless sudo on Linux. |
| `run-remote` | Runs one quoted command over SSH with the bridge key and fixed safe options. |
| `hosts.example` | Example host alias file. |
| `LICENSE` | MIT license. |

## Security

The private key is equivalent to your password for that machine. Keep it private (mode 600, Windows ACL restricted to your account), never commit or share it, and keep the SSH port on the local network. Remove the key line, firewall rule and sudo file when the bridge is no longer needed. Use `-Port 2222` on Windows to reduce scanning noise. Root password login is never enabled.

## Undo

Windows, in an Administrator PowerShell: remove the `freebuff-agent` line from `%ProgramData%\ssh\administrators_authorized_keys` (or `%USERPROFILE%\.ssh\authorized_keys` for a standard account); restore `%ProgramData%\ssh\sshd_config.freebuff-backup` to `sshd_config` and restart `sshd`; remove the `DefaultShell` property at `HKLM:\SOFTWARE\OpenSSH`; run `Remove-NetFirewallRule -Name 'Freebuff-SSH'`; optionally stop/disable `sshd` and remove the `OpenSSH.Server~~~~0.0.1.0` capability; delete the `freebuff_agent_ed25519` key files from `~/.ssh`.

Linux, as root: remove the `freebuff-agent` line from `~/.ssh/authorized_keys`; remove `/etc/sudoers.d/freebuff-agent`; remove `/etc/ssh/sshd_config.d/99-freebuff-key-only.conf` and restart `sshd`; restore `/etc/ssh/sshd_config.freebuff-backup`; optionally disable and remove the SSH server package.

A stopped `sshd` with no firewall rule is the safest state when the bridge is not needed.

## License

MIT. See `LICENSE`.
