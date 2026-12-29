# Set up the SSH key and agent on Windows.
#
#   setup.ps1                                       another agent holds the keys
#   setup.ps1 -IdentityFile <path>                  local key without an agent
#   setup.ps1 -IdentityFile <path> -UseOpenSshAgent local key in the OpenSSH agent
param(
    [string]$IdentityFile,
    [switch]$UseOpenSshAgent
)

$agent = Get-Service ssh-agent -ErrorAction SilentlyContinue

if (-not $IdentityFile) {
    if ($agent.Status -eq 'Running') {
        Write-Warning 'The OpenSSH agent service blocks the Bitwarden SSH agent. In PowerShell as administrator, run: Stop-Service ssh-agent; Set-Service ssh-agent -StartupType Disabled'
    }
    exit 0
}

if ($UseOpenSshAgent) {
    if (-not $agent) {
        Write-Warning 'No OpenSSH agent service: add OpenSSH Client under Optional features in Settings, then rerun mise bootstrap'
    } elseif ($agent.Status -ne 'Running' -or $agent.StartType -ne 'Automatic') {
        $user = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
        if ($user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            Set-Service ssh-agent -StartupType Automatic -ErrorAction Stop
            Start-Service ssh-agent -ErrorAction Stop
        } else {
            Write-Warning 'The OpenSSH agent service is not set up. In PowerShell as administrator, run: Set-Service ssh-agent -StartupType Automatic; Start-Service ssh-agent. Then rerun mise bootstrap'
        }
    }
}

$publicFile = "$IdentityFile.pub"
if (-not (Test-Path -LiteralPath $IdentityFile)) {
    if (Test-Path -LiteralPath $publicFile) {
        Write-Output 'Public key exists without its private key'
        exit 1
    }
    if ([Console]::IsInputRedirected) {
        Write-Output 'No terminal for a passphrase: rerun mise bootstrap in a terminal'
        exit 0
    }
    $null = New-Item -ItemType Directory -Force (Split-Path $IdentityFile)
    ssh-keygen -t ed25519 -f $IdentityFile
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

if (-not $UseOpenSshAgent) { exit 0 }
if ((Get-Service ssh-agent -ErrorAction SilentlyContinue).Status -ne 'Running') { exit 0 }

if (-not (Test-Path -LiteralPath $publicFile)) {
    Write-Warning "Cannot check the OpenSSH agent without ${publicFile}: load the key with ssh-add"
    exit 0
}
$public = (Get-Content -LiteralPath $publicFile -TotalCount 1).Split(' ')[1]
if ((ssh-add -L) -match [regex]::Escape($public)) { exit 0 }
if ([Console]::IsInputRedirected) {
    Write-Warning "Load the key into the OpenSSH agent: ssh-add $IdentityFile"
    exit 0
}
ssh-add $IdentityFile
exit $LASTEXITCODE
