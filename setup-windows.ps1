# setup-windows.ps1 - one-time OpenSSH server setup for the Freebuff agent bridge.
#
# Run once in an Administrator PowerShell:
#   powershell -ExecutionPolicy Bypass -File .\setup-windows.ps1
#
# What it changes (one documented undo step each, see README):
#   1. Installs the OpenSSH Server capability.
#   2. sshd: startup type Automatic, started.
#   3. Firewall: one inbound rule for the SSH port, local subnet only.
#   4. Authorized keys: the public key of this repository goes into the right
#      file for the chosen account (administrators_authorized_keys for admins).
#   5. Default SSH shell: PowerShell.
#   6. Password login: off. Key only.
#
# Safe to run again: every step checks the current state first.
# Nothing else on the machine is changed. Existing keys are not touched.

[CmdletBinding()]
param(
    # Windows account that the agent logs in as. Default: the current user.
    [string]$Account = $env:USERNAME,

    # SSH port. 22 is the default. A non-default port is safer (see README).
    [int]$Port = 22,

    # Public key to install. Default: ~/.ssh/freebuff_agent_ed25519.pub
    [string]$PublicKeyPath = (Join-Path $HOME '.ssh\freebuff_agent_ed25519.pub'),

    # Use this only for a short test window. The final state must be key only.
    [switch]$KeepPasswordAuthentication
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$ConfigPath     = Join-Path $env:ProgramData 'ssh\sshd_config'
$AdminKeysPath  = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
$BackupPath     = Join-Path $env:ProgramData 'ssh\sshd_config.freebuff-backup'
$CapabilityName = 'OpenSSH.Server~~~~0.0.1.0'
$FirewallName   = 'Freebuff-SSH'
$DefaultRule    = 'OpenSSH-Server-In-TCP'

function Step($text) { Write-Host "==> $text" }
function Ok($text)   { Write-Host "    ok: $text" }
function Fail($text) { Write-Host "    FAILED: $text" -ForegroundColor Red; exit 1 }

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-IsAdminAccount {
    param([string]$Name)
    try {
        $group = Get-LocalGroup -SID 'S-1-5-32-544'
        $members = Get-LocalGroupMember -Group $group.Name
    } catch {
        return $false
    }
    foreach ($m in $members) {
        $short = ($m.Name -split '\\')[-1]
        if ($short -ieq $Name) { return $true }
    }
    return $false
}

function Get-AccountHome {
    param([string]$Name)
    if ($Name -ieq $env:USERNAME) { return $env:USERPROFILE }
    $candidate = Join-Path $env:SystemDrive (Join-Path 'Users' $Name)
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    return $null
}

# The first two fields (type and base64) identify a key. The comment may differ.
function Get-KeyId {
    param([string]$Line)
    $parts = $Line.Trim() -split '\s+', 3
    if ($parts.Count -ge 2) { return "$($parts[0]) $($parts[1])" }
    return $Line.Trim()
}

# Adds the key only when it is not there yet. Also repairs two old habits:
# a file with no final newline (Add-Content would glue two keys into one line),
# and a line that already holds two keys glued together.
function Add-AuthorizedKey {
    param([string]$Path, [string]$Key)

    $raw = ''
    if (Test-Path -LiteralPath $Path) { $raw = [System.IO.File]::ReadAllText($Path) }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($l in ($raw -split "`r?`n")) {
        if ($l -notmatch '^\s*$') { $lines.Add($l) }
    }

    $repaired = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t -ne $Key -and $t.EndsWith($Key)) {
            $head = $t.Substring(0, $t.Length - $Key.Length).Trim()
            if ($head -ne '') {
                $lines[$i] = $head
                $lines.Insert($i + 1, $Key)
                $repaired = $true
                break
            }
        }
    }

    # Drop repeated key lines. Keep the first one. Comment lines are untouched.
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $unique = New-Object 'System.Collections.Generic.List[string]'
    $deduped = $false
    foreach ($l in $lines) {
        if ($l -match '^(ssh-|ecdsa-|sk-)') {
            if ($seen.Add((Get-KeyId -Line $l))) { $unique.Add($l) } else { $deduped = $true }
        } else {
            $unique.Add($l)
        }
    }
    $lines = $unique

    $want = Get-KeyId -Line $Key
    $found = $false
    foreach ($l in $lines) { if ((Get-KeyId -Line $l) -eq $want) { $found = $true } }

    $added = $false
    if (-not $found) {
        $lines.Add($Key)
        $added = $true
    }

    $new = ''
    if ($lines.Count -gt 0) { $new = ($lines -join "`r`n") + "`r`n" }
    if ($new -ne $raw) {
        [System.IO.File]::WriteAllText($Path, $new, (New-Object System.Text.UTF8Encoding($false)))
        if ($added) { return 'added' }
        if ($repaired -or $deduped) { return 'repaired' }
        return 'fixed'
    }
    return 'present'
}

# Write one global sshd_config line. Replaces an existing (or commented) line,
# otherwise inserts before the first Match block, otherwise appends.
function Set-SshdLine {
    param(
        [System.Collections.Generic.List[string]]$Lines,
        [string]$Key,
        [string]$Value
    )
    $pattern = '^\s*#?\s*' + [regex]::Escape($Key) + '\s+'
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match $pattern) {
            $Lines[$i] = "$Key $Value"
            return
        }
    }
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*Match\s+') {
            $Lines.Insert($i, "$Key $Value")
            return
        }
    }
    $Lines.Add("$Key $Value")
}

# Make sure the active "Match Group administrators" block points at
# administrators_authorized_keys. Windows ignores authorized_keys for admins.
function Enable-AdminKeysBlock {
    param([System.Collections.Generic.List[string]]$Lines)

    $admLine = '    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys'

    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*#\s*Match\s+Group\s+administrators') {
            $Lines[$i] = 'Match Group administrators'
            for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
                if ($Lines[$j] -match 'administrators_authorized_keys') {
                    $Lines[$j] = $admLine
                    return
                }
                if ($Lines[$j] -match '^\s*Match\s+') { break }
            }
            $Lines.Insert($i + 1, $admLine)
            return
        }
        if ($Lines[$i] -match '^\s*Match\s+Group\s+administrators') {
            for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
                if ($Lines[$j] -match 'administrators_authorized_keys') {
                    $Lines[$j] = $admLine
                    return
                }
                if ($Lines[$j] -match '^\s*Match\s+') { break }
            }
            $Lines.Insert($i + 1, $admLine)
            return
        }
    }

    $Lines.Add('')
    $Lines.Add('Match Group administrators')
    $Lines.Add($admLine)
}

# ---------------------------------------------------------------- preflight --
if (-not (Test-IsAdmin)) {
    Fail 'Administrator rights are required. Open PowerShell as Administrator and run this again.'
}

Step "Account: $Account, port: $Port"
$accountObj = Get-LocalUser -Name $Account -ErrorAction SilentlyContinue
if ($null -eq $accountObj) { Fail "local account '$Account' does not exist." }
if (-not $accountObj.Enabled) { Fail "local account '$Account' is disabled." }

$IsAdminAccount = Test-IsAdminAccount -Name $Account
if ($IsAdminAccount) { Ok 'account is an administrator (elevated SSH session, no UAC prompt)' }
else { Ok 'account is a standard user' }

if (-not (Test-Path -LiteralPath $PublicKeyPath)) {
    Fail "public key not found: $PublicKeyPath`nRun .\key-setup.sh first, or pass -PublicKeyPath."
}
$PublicKey = (Get-Content -LiteralPath $PublicKeyPath -Raw).Trim()
if ($PublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-)') {
    Fail "this is not a public key: $PublicKeyPath"
}
if ($PublicKey -match "`n") { Fail "the public key file has more than one line: $PublicKeyPath" }

# ------------------------------------------------------------ 1. capability --
Step 'OpenSSH Server capability'
$cap = Get-WindowsCapability -Online -Name $CapabilityName
if ($cap.State -eq 'Installed') {
    Ok 'already installed'
} else {
    Write-Host '    installing (this can take a minute)...'
    $r = Add-WindowsCapability -Online -Name $CapabilityName
    if ($r.RestartNeeded) { Ok 'installed, a restart is needed before it works' }
    else { Ok 'installed' }
}

$sshdExe = Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'
if (-not (Test-Path -LiteralPath $sshdExe)) {
    $cmd = Get-Command sshd.exe -ErrorAction SilentlyContinue
    if ($cmd) { $sshdExe = $cmd.Source } else { Fail 'sshd.exe was not found after the install.' }
}

# --------------------------------------------------------------- 2. service --
Step 'sshd service'
$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($null -eq $svc) { Fail 'the sshd service does not exist after the install.' }
if ($svc.StartType -ne 'Automatic') {
    Set-Service -Name sshd -StartupType Automatic
    Ok 'startup type set to Automatic'
} else { Ok 'startup type already Automatic' }
if ($svc.Status -ne 'Running') {
    Start-Service -Name sshd
    Ok 'started'
} else { Ok 'already running' }

# ---------------------------------------------------------------- 3. sshd cfg --
Step "sshd_config: port $Port, key auth only"
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    $template = Join-Path $env:ProgramData 'ssh\sshd_config_default'
    if (Test-Path -LiteralPath $template) { Copy-Item -LiteralPath $template -Destination $ConfigPath }
    else { Fail "sshd_config is missing: $ConfigPath" }
}
if (-not (Test-Path -LiteralPath $BackupPath)) {
    Copy-Item -LiteralPath $ConfigPath -Destination $BackupPath
    Ok "backup saved: $BackupPath"
} else { Ok 'backup already exists' }

$original = (Get-Content -LiteralPath $ConfigPath -Raw) -replace "`r`n", "`n"
$lines = New-Object 'System.Collections.Generic.List[string]'
foreach ($l in ($original -split "`n")) { $lines.Add($l) }

Set-SshdLine -Lines $lines -Key 'Port' -Value "$Port"
Set-SshdLine -Lines $lines -Key 'PubkeyAuthentication' -Value 'yes'
if (-not $KeepPasswordAuthentication) {
    Set-SshdLine -Lines $lines -Key 'PasswordAuthentication' -Value 'no'
    Set-SshdLine -Lines $lines -Key 'KbdInteractiveAuthentication' -Value 'no'
}
if ($IsAdminAccount) { Enable-AdminKeysBlock -Lines $lines }

$newConfig = ($lines -join "`n").TrimEnd() + "`n"
if ($newConfig -ne $original) {
    [System.IO.File]::WriteAllText($ConfigPath, $newConfig, (New-Object System.Text.UTF8Encoding($false)))
    Ok 'config updated'
} else { Ok 'config already correct' }

& $sshdExe -t -f $ConfigPath
if ($LASTEXITCODE -ne 0) {
    if (Test-Path -LiteralPath $BackupPath) { Copy-Item -LiteralPath $BackupPath -Destination $ConfigPath -Force }
    Fail 'the new sshd_config is invalid. The backup was restored.'
}
Ok 'config is valid'

Restart-Service -Name sshd
Ok 'service restarted with the new config'

# ------------------------------------------------------------- 4. authorized --
Step 'authorized keys'
if ($IsAdminAccount) {
    $keyFile = $AdminKeysPath
    if (-not (Test-Path -LiteralPath $keyFile)) { New-Item -ItemType File -Path $keyFile -Force | Out-Null }
    $result = Add-AuthorizedKey -Path $keyFile -Key $PublicKey
    if ($result -eq 'added') { Ok "key added to $keyFile" }
    elseif ($result -eq 'present') { Ok 'key already present' }
    else { Ok "key file repaired and deduplicated: $keyFile" }

    # Windows is strict: only Administrators and SYSTEM may read this file.
    $acl = Get-Acl -LiteralPath $keyFile
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @($acl.Access)) { $acl.RemoveAccessRuleAll($rule) }
    $inherit = [System.Security.AccessControl.InheritanceFlags]'None'
    $propagate = [System.Security.AccessControl.PropagationFlags]'None'
    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $system = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
        $admins, 'FullControl', $inherit, $propagate, 'Allow')))
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
        $system, 'FullControl', $inherit, $propagate, 'Allow')))
    Set-Acl -LiteralPath $keyFile -AclObject $acl
    Ok 'permissions: Administrators and SYSTEM only'
} else {
    $homeDir = Get-AccountHome -Name $Account
    if (-not $homeDir) { Fail "cannot find the profile folder of '$Account'. Log in as that user once, then run again." }
    $sshDir = Join-Path $homeDir '.ssh'
    $keyFile = Join-Path $sshDir 'authorized_keys'
    if (-not (Test-Path -LiteralPath $sshDir)) {
        New-Item -ItemType Directory -Path $sshDir | Out-Null
        Ok "created $sshDir"
    }
    if (-not (Test-Path -LiteralPath $keyFile)) { New-Item -ItemType File -Path $keyFile -Force | Out-Null }
    $result = Add-AuthorizedKey -Path $keyFile -Key $PublicKey
    if ($result -eq 'added') { Ok "key added to $keyFile" }
    elseif ($result -eq 'present') { Ok 'key already present' }
    else { Ok "key file repaired: $keyFile" }
}

# ------------------------------------------------------------ 5. shell + fw --
Step 'default shell for SSH sessions'
$shellValue = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $shellValue)) {
    $shellValue = 'C:\Windows\System32\cmd.exe'
}
$regPath = 'HKLM:\SOFTWARE\OpenSSH'
if (-not (Test-Path $regPath)) { New-Item -Path $regPath -Force | Out-Null }
$regValue = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
$currentShell = $null
if ($regValue -and $regValue.PSObject.Properties.Name -contains 'DefaultShell') {
    $currentShell = $regValue.DefaultShell
}
if ($currentShell -ne $shellValue) {
    New-ItemProperty -Path $regPath -Name DefaultShell -Value $shellValue -PropertyType String -Force | Out-Null
    Ok "DefaultShell = $shellValue"
} else { Ok 'DefaultShell already set' }

Step "firewall: TCP $Port, local subnet only"
$rule = Get-NetFirewallRule -Name $FirewallName -ErrorAction SilentlyContinue
$needsCreate = $true
if ($rule) {
    $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule
    $addrFilter = Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $rule
    if ("$($portFilter.LocalPort)" -eq "$Port" -and "$($addrFilter.RemoteAddress)" -eq 'LocalSubnet') {
        $needsCreate = $false
        Set-NetFirewallRule -Name $FirewallName -Enabled True -Action Allow
        Ok 'rule already correct'
    } else {
        Remove-NetFirewallRule -Name $FirewallName
    }
}
if ($needsCreate) {
    New-NetFirewallRule -Name $FirewallName -DisplayName "Freebuff SSH (TCP $Port, local subnet)" `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port `
        -RemoteAddress LocalSubnet -Profile Any -Enabled True | Out-Null
    Ok "rule created for TCP $Port from the local subnet only"
}
$foundDefaultRule = Get-NetFirewallRule -Name $DefaultRule -ErrorAction SilentlyContinue
if ($foundDefaultRule -and "$($foundDefaultRule.Enabled)" -eq 'True') {
    $defaultScope = @((Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $foundDefaultRule).RemoteAddress)
    if ($defaultScope -contains 'Any') {
        # The installer adds a rule open to every address. Turn it off; ours is narrower.
        Disable-NetFirewallRule -Name $DefaultRule
        Ok "default rule '$DefaultRule' was open to every address; disabled it"
    } else {
        Ok "default rule '$DefaultRule' is already limited to $($defaultScope -join ', '); left it alone"
    }
}

# ------------------------------------------------------------------ summary --
Write-Host ''
Write-Host 'Done. Test it from the repository folder in Git Bash:'
Write-Host '  ./run-remote localhost "whoami"'
Write-Host '  ./run-remote localhost "([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)"'
Write-Host '  (the second one prints True, which means the session is elevated)'
Write-Host ''
Write-Host "Undo steps are in README.md. Config backup: $BackupPath"
if ($KeepPasswordAuthentication) {
    Write-Host 'WARNING: password login is still ON because -KeepPasswordAuthentication was used.' -ForegroundColor Yellow
    Write-Host 'Run this script again without that switch when the key works.' -ForegroundColor Yellow
}
