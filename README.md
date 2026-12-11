# Freebuff SSH bridge

A small SSH setup for your own machines. A Freebuff coding agent can then run
administrator commands without a password prompt for each command.

You run one script on Windows. You run one script on Linux. After that the
agent uses one short command:

```bash
./run-remote localhost "sudo apt-get update"
```

## What this does

- Makes one dedicated SSH key, only for this job. Your existing keys are not touched.
- Installs an SSH server on the machine and starts it at boot.
- Lets that one key in. In the final state, password login is off.
- Opens the SSH port in the firewall for your local network only.
- Logs in as your own administrator account. On Windows, an SSH session for an
  administrator is already elevated, so there is no UAC prompt and no password.

## What this does not do

- It does not put your machine on the internet.
- It does not change your existing SSH keys or other files.
- It does not give your password to anyone, and it does not create a new user.

## Files

| File | Purpose |
| --- | --- |
| `key-setup.sh` | Makes the one key pair at a fixed path. |
| `setup-windows.ps1` | Windows setup. Run once as Administrator. |
| `setup-linux.sh` | Linux setup (Arch, Debian, Ubuntu). Run once with sudo. |
| `run-remote` | Runs a command on a machine over SSH. |
| `hosts.example` | Copy to `hosts.conf` and fill in your machines. |
| `hosts.conf` | Your real values. Ignored by git. |

The key lives at these fixed paths, outside this repository:

```
~/.ssh/freebuff_agent_ed25519       private key, mode 600
~/.ssh/freebuff_agent_ed25519.pub   public key
```

## Step 1: clone

The repository is private, so sign in to GitHub first:

```bash
gh auth login
gh auth setup-git
```

Then clone it on each machine:

```bash
git clone https://github.com/amatarieh/freebuff-ssh-bridge.git
cd freebuff-ssh-bridge
chmod +x key-setup.sh setup-linux.sh run-remote
```

## Step 2: make the key (on each machine)

```bash
./key-setup.sh
```

The script prints the public key. Run it again any time: it keeps the key it
finds. It never overwrites your other keys.

## Step 3: Windows, one command

Open PowerShell **as Administrator**, go to the repository folder, then:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1
```

It is safe to run twice. Options:

| Option | Default | Meaning |
| --- | --- | --- |
| `-Account` | you | Windows account the agent logs in as. |
| `-Port` | `22` | SSH port. A number above 1024 is safer. |
| `-PublicKeyPath` | `~/.ssh/freebuff_agent_ed25519.pub` | Key to install. |
| `-KeepPasswordAuthentication` | off | Test window only. Do not leave it on. |

What it changes:

1. Installs the OpenSSH Server capability.
2. Sets the `sshd` service to Automatic and starts it.
3. Adds one firewall rule: the SSH port, inbound, **local subnet only**. It also
   turns off the installer's own rule, which is open to every address.
4. Writes the public key into `%ProgramData%\ssh\administrators_authorized_keys`
   when the account is an administrator, with an ACL for Administrators and
   SYSTEM only. For a standard account it uses `%USERPROFILE%\.ssh\authorized_keys`.
5. Sets PowerShell as the default shell for SSH sessions.
6. Sets `PasswordAuthentication no` in `sshd_config`. The original file is saved
   as `sshd_config.freebuff-backup`.

## Step 4: Linux, one command

```bash
sudo ./setup-linux.sh
```

It is safe to run twice. Options:

| Option | Meaning |
| --- | --- |
| `--account NAME` | Account the agent logs in as. Default: you. |
| `--passwordless-sudo` | Adds `NAME ALL=(ALL) NOPASSWD: ALL` in `/etc/sudoers.d/freebuff-agent`. Read the warning it prints. |
| `--disable-password` | Turns off password login. Run this only after the test in Step 6 works. |

What it changes:

1. Installs `openssh` (Arch) or `openssh-server` (Debian), enables and starts it.
2. Adds the public key to `~/.ssh/authorized_keys` of the chosen account, mode 600.
3. Optionally adds the one sudo rule, checked with `visudo`.
4. Optionally writes `/etc/ssh/sshd_config.d/99-freebuff-key-only.conf` and
   restarts the service.

Password login stays **on** until you pass `--disable-password`. This way you
cannot lock yourself out.

## Step 5: fill in your machines

```bash
cp hosts.example hosts.conf
```

Edit `hosts.conf`. One machine per line:

```
localhost   = me@127.0.0.1:22
workstation = me@192.168.1.20:22
laptop      = me@192.168.1.31:2222
```

`localhost` sends the command to this machine. That is the normal case.

`hosts.conf` is ignored by git. Keep the real values there.

## Step 6: test

From the repository folder:

```bash
# Linux: who am I, and is sudo passwordless?
./run-remote localhost "whoami"
./run-remote localhost "sudo -n id -u"      # prints 0 when it works

# Windows (Git Bash): is the session elevated?
./run-remote localhost "whoami"
./run-remote localhost "net session"        # no error means elevated

# From one machine to another
./run-remote workstation "hostname"
```

Read the error text if a test fails. `run-remote` says when the key or the host
alias is missing.

When the key test works on Linux, close the last hole:

```bash
sudo ./setup-linux.sh --disable-password
```

## Day to day

```bash
./run-remote localhost "command"
./run-remote <alias> "command with spaces"
```

`run-remote` always uses the agent key, never the password, never another key,
and gives up after 10 seconds if the host does not answer. Use
`FREE_BUFF_CONNECT_TIMEOUT` to change that.

## Undo

Each change has one step. Run the ones you need.

### Windows (Administrator PowerShell)

| Change | Undo |
| --- | --- |
| Key in the admin file | `Select-String -Path "$env:ProgramData\ssh\administrators_authorized_keys" -Pattern 'freebuff-agent' -NotMatch \| Set-Content "$env:ProgramData\ssh\administrators_authorized_keys"` |
| Key in a standard account | Delete the `freebuff-agent` line in `%USERPROFILE%\.ssh\authorized_keys`. |
| `sshd_config` edits | `Copy-Item "$env:ProgramData\ssh\sshd_config.freebuff-backup" "$env:ProgramData\ssh\sshd_config" -Force; Restart-Service sshd` |
| Default shell | `Remove-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue` |
| Firewall rule | `Remove-NetFirewallRule -Name 'Freebuff-SSH'` |
| Firewall default rule | `Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP'` (only if you want the old wide-open rule back) |
| `sshd` service | `Stop-Service sshd; Set-Service sshd -StartupType Disabled` |
| OpenSSH Server | `Remove-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0` |
| Local key | `rm ~/.ssh/freebuff_agent_ed25519 ~/.ssh/freebuff_agent_ed25519.pub` |

### Linux (root)

| Change | Undo |
| --- | --- |
| Key | `sed -i '/freebuff-agent$/d' /home/NAME/.ssh/authorized_keys` |
| Passwordless sudo | `rm /etc/sudoers.d/freebuff-agent` |
| Key-only login | `rm /etc/ssh/sshd_config.d/99-freebuff-key-only.conf; systemctl restart sshd` (or `ssh` on Debian) |
| `sshd_config` include line | `cp -p /etc/ssh/sshd_config.freebuff-backup /etc/ssh/sshd_config; systemctl restart sshd` |
| SSH server | `systemctl disable --now sshd` (use `ssh` on Debian) |
| Package | `pacman -Rns openssh` or `apt-get remove --purge openssh-server` |
| Local key | `rm ~/.ssh/freebuff_agent_ed25519 ~/.ssh/freebuff_agent_ed25519.pub` |

## Security

- Keep the private key private. It is the same as your password. Do not copy it
  to a shared folder, do not commit it, do not send it in chat. `.gitignore`
  blocks it, but that is not a lock.
- Keep the SSH port off the internet. Do not forward it in your router. Do not
  add a firewall rule for `Any` address. The Windows script allows the local
  subnet only, on purpose.
- Prefer a port above 1024 (`-Port 2222` on Windows). It cuts down automated
  scanning, but it is not real security.
- Password login off is the final state. Use `-KeepPasswordAuthentication` only
  for a short test window.
- Root login with a password is never allowed. Linux keeps `PermitRootLogin
  prohibit-password`.
- Passwordless sudo means the key is root. Use it only on machines you control,
  and remove `/etc/sudoers.d/freebuff-agent` when the work is done.
- Turn it all off when you do not need it: run the undo steps above. A stopped
  `sshd` and no firewall rule is the safest state.

## Limits

- The scripts change only what is listed above.
- They do not touch `~/.ssh/id_*` or any other key.
- They assume a local network you trust. They are not a hardened internet-facing
  server.
- Windows Home, Windows 10 and 11 are supported through the OpenSSH capability.
  The `sshd` ACL step needs PowerShell 5.1 or newer.
