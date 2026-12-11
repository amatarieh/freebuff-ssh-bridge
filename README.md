# freebuff-ssh-bridge

One SSH key, one SSH server on the machine you work on, and one command line
that a coding agent can use to run a command on that machine without a password
prompt for each command.

You run one script on Windows and one script on Linux. After that:

```bash
./run-remote localhost "Get-Service sshd"
```

## What it is for

An agent that works on your computer needs to run commands as you: restart a
service, read a log, install a package. Each of those would normally need a
password prompt or an approval click. This bridge gives the agent one dedicated
key and one small script, so a command is one line and no secret is typed into
the chat.

What it does:

- Makes one dedicated SSH key. Your own keys are not read or changed.
- Installs and starts an SSH server on the machine.
- Lets that one key in. The final state is key only, no password.
- Opens the SSH port in the firewall for the local network only.
- Logs in as your own account. On Windows an administrator's SSH session is
  already elevated, so an administrator command runs straight away.

What it does not do:

- It does not put the machine on the internet. Do not forward the port.
- It does not create a user and does not store your password.
- It does not touch any other key, rule or setting.

## Prerequisites

Windows:

| Need | Notes |
| --- | --- |
| Windows 10 or 11, or Windows Server | The OpenSSH Server capability must be available. `setup-windows.ps1` installs it. |
| PowerShell 5.1 or newer | Used by the setup script and by the shell of an SSH session. |
| Git for Windows | Gives you Git Bash, `ssh-keygen` and the `run-remote` shell. |
| An account that may log in over SSH | An administrator account is normal here. |
| Administrator rights | Needed once, for the setup script. |

Linux:

| Need | Notes |
| --- | --- |
| Arch, Debian or Ubuntu family | The script installs `openssh` or `openssh-server`. |
| `bash`, `ssh-keygen`, `sudo` | Present on a normal desktop install. |
| root | `sudo ./setup-linux.sh` |

Both: the agent and the target machine can be the same machine. That is the
usual case (`localhost`).

## One-time setup

Clone on each machine. The repository is public:

```bash
git clone https://github.com/amatarieh/freebuff-ssh-bridge.git
cd freebuff-ssh-bridge
chmod +x key-setup.sh setup-linux.sh run-remote
```

Make the key on each machine:

```bash
./key-setup.sh
```

It prints the public key and keeps an existing key. Nothing is overwritten.

Windows, in an **Administrator** PowerShell, in the repository folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1
```

Linux, from the repository folder:

```bash
sudo ./setup-linux.sh
# after the key test works, close the password hole:
sudo ./setup-linux.sh --disable-password
```

Both scripts are safe to run twice: each step checks the current state first.
Options and the exact list of changes are in the script headers, and the undo
steps are further down in this file.

## `hosts.conf`

```bash
cp hosts.example hosts.conf
```

One machine per line, `alias = user@host:port`:

```
localhost   = me@127.0.0.1:22
workstation = me@192.168.1.20:22
laptop      = me@192.168.1.31:2222
```

- `alias` is the short name you type.
- `user` is the account on that machine. A name with `&` or a space in it is
  fine here; the file is read by `awk`, not by a shell.
- `port` is 22 unless you changed it.

`hosts.conf` is ignored by git. Never put real values in `hosts.example`.

## `run-remote`

```
./run-remote <alias> "<command>"
```

It always uses the agent key, never a password, never another key, and gives up
after 10 seconds if the host does not answer.

```bash
./run-remote localhost "whoami"
./run-remote localhost "sudo -n id -u"            # Linux: prints 0 when sudo needs no password
./run-remote workstation "systemctl status nginx"
```

Windows examples. The remote shell is PowerShell 5.1, so `&&` and `||` do not
work there. Use `;` or two calls:

```bash
./run-remote localhost "Get-Service markoWin"
./run-remote localhost "(Get-Service markoWin).Status"
./run-remote localhost "Get-Content C:\logs\app.log -Tail 20"
./run-remote localhost "Restart-Service nginx -Force"
```

Quote the whole command. Inside the quotes use the syntax of the remote shell,
not of your local one. Escape `$` as `\$` when the local shell is bash and the
remote command needs PowerShell variables.

Useful environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `FREE_BUFF_KEY` | `~/.ssh/freebuff_agent_ed25519` | Private key. |
| `FREE_BUFF_HOSTS` | `./hosts.conf` | Hosts file. |
| `FREE_BUFF_KNOWN_HOSTS` | `~/.ssh/freebuff_known_hosts` | Host key file for this bridge. |
| `FREE_BUFF_CONNECT_TIMEOUT` | `10` | Seconds before giving up on the connection. |
| `FREE_BUFF_SSH` | Windows `ssh.exe` on Windows, `ssh` elsewhere | Client to use. |

## Unattended use

This is the point of the repository: an agent runs commands without an approval
prompt for each one. The session is your account with your rights, so anything
you can do, the key can do.

The exact line for this machine:

```bash
./run-remote localhost "<command>"
```

## Security model

What the key can do:

- Log in as the chosen account, with no password, from any machine that has the
  private key and can reach the port.
- Do everything that account can do. On Windows, an administrator account gets
  an elevated session: no UAC prompt, full control.
- On Linux with `--passwordless-sudo`, that includes `sudo` with no password,
  which means root.

So the private key is the same as your password for that machine. Treat it that
way:

- Keep it at `~/.ssh/freebuff_agent_ed25519`, mode 600. On Windows the setup
  script sets an ACL that names only your account.
- Never send it in chat, never copy it to a share, never commit it.
- Keep the port on the local network. The Windows script allows the local
  subnet only and turns off the wide rule that the OpenSSH installer adds.
- Prefer a port above 1024 (`-Port 2222`). It reduces scanning noise. It is not
  security.
- Password login off is the final state. `-KeepPasswordAuthentication` is for a
  short test only.
- Root login by password is never allowed. Linux keeps
  `PermitRootLogin prohibit-password`.
- Remove the sudo rule (`/etc/sudoers.d/freebuff-agent`) when the work is done.

What it does not protect against: anyone who gets the private key, anyone who
can already run code as your account, and any mistake you make in an escalated
command. There is no second factor and no audit log beyond the SSH server's own.

## Limits and ports

| Item | Value |
| --- | --- |
| SSH port | `22` by default. Windows: `-Port`. Linux: edit `sshd_config`. |
| Firewall scope | TCP on that port, inbound, **local subnet only** |
| Login | Key only, no password, after `--disable-password` / the Windows script |
| Key | Ed25519, 100 KDF rounds, at `~/.ssh/freebuff_agent_ed25519` |
| Connect timeout | 10 s (`FREE_BUFF_CONNECT_TIMEOUT`) |
| Keep-alive | `ServerAliveInterval 30` |
| Host key check | `StrictHostKeyChecking=accept-new`, remembered in `freebuff_known_hosts` |
| Remote shell on Windows | PowerShell 5.1 |
| Reversible | Every change has one undo line, below |

## Undo

Windows, in an Administrator PowerShell:

| Change | Undo |
| --- | --- |
| Key line in the admin file | Remove the `freebuff-agent` line from `%ProgramData%\ssh\administrators_authorized_keys` |
| Key in a standard account | Remove the `freebuff-agent` line from `%USERPROFILE%\.ssh\authorized_keys` |
| `sshd_config` edits | `Copy-Item "$env:ProgramData\ssh\sshd_config.freebuff-backup" "$env:ProgramData\ssh\sshd_config" -Force; Restart-Service sshd` |
| Default shell | `Remove-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue` |
| Firewall rule | `Remove-NetFirewallRule -Name 'Freebuff-SSH'` |
| `sshd` service | `Stop-Service sshd; Set-Service sshd -StartupType Disabled` |
| OpenSSH Server | `Remove-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0` |
| Local key | Delete the two files `freebuff_agent_ed25519` and `.pub` in `~/.ssh` |

Linux, as root:

| Change | Undo |
| --- | --- |
| Key line | Remove the `freebuff-agent` line from `~/.ssh/authorized_keys` |
| Passwordless sudo | `rm /etc/sudoers.d/freebuff-agent` |
| Key-only login | `rm /etc/ssh/sshd_config.d/99-freebuff-key-only.conf; systemctl restart sshd` |
| Include line | Restore `/etc/ssh/sshd_config.freebuff-backup` |
| SSH server | `systemctl disable --now sshd` (`ssh` on Debian) |
| Package | `pacman -Rns openssh` or `apt-get remove --purge openssh-server` |

A stopped `sshd` and no firewall rule is the safest state. Do that when you do
not need the bridge for a while.

## Troubleshooting

These three faults were hit on a real machine and are fixed in the scripts. The
notes stay here because they can come back by hand.

**A key glued onto the last line of `administrators_authorized_keys`.** The
Windows installer can leave that file without a final newline, so `Add-Content`
joins the new key to the old line and the server rejects both. `setup-windows.ps1`
now rewrites the file as clean lines and drops repeated keys. If you edit it by
hand, end every line with a newline and keep one key per line. Check it with:

```powershell
Get-Content "$env:ProgramData\ssh\administrators_authorized_keys"
```

**An account name with `&` in it, such as `R&K`, over Git Bash.** The `ssh` that
ships with Git Bash refuses such a name as "remote username contains invalid
characters". `run-remote` uses `C:\Windows\System32\OpenSSH\ssh.exe` on Windows
for that reason. If you set `FREE_BUFF_SSH` yourself, point it at that file.
Do not pass the name through a shell; keep it in `hosts.conf`.

**A stop that hangs.** `Stop-Service <name>` can sit in `Stop Pending` when a
child process ignores the stop signal. For `sshd` that looks like this:

```powershell
Stop-Process -Name sshd -Force
Start-Service sshd
```

A Windows service that runs another program should also set its stop method
correctly: `nssm set <name> AppStopMethodSkip 0` was the fix that made the stop
work on this machine in the first place. If the service still hangs, end the
service's `nssm.exe` process and start it again with `sc.exe start <name>`.

Other common failures:

| Symptom | Cause and fix |
| --- | --- |
| `run-remote: private key not found` | Run `./key-setup.sh` in the repository folder. |
| `host alias 'x' is not in ...` | The alias is missing or misspelled in `hosts.conf`. The error lists the known ones. |
| `Permission denied (publickey)` | The key line is missing on the server, or the wrong account. Rerun the setup script for that account. |
| `Connection timed out` | The port is closed in the firewall, `sshd` is down, or the wrong port is in `hosts.conf`. |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | The host key changed. Remove the old line from `freebuff_known_hosts` after you are sure the machine is the right one. |
| A command works locally but not over the bridge | The remote shell is PowerShell 5.1 on Windows. Replace `&&` with `;`, and use Windows paths. |

## License

MIT. See `LICENSE`.
