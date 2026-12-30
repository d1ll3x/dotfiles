# Windows SSH setup tests, with stubbed services and key commands.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File setup.tests.ps1
# Runs in PowerShell 7 on any platform. Without a terminal, it skips the prompts.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Stubs')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Stubs')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Fixtures')]
param()

$setup = Join-Path (Split-Path $PSScriptRoot) 'setup.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('ssh-setup-' + [Guid]::NewGuid())
$interactive = -not [Console]::IsInputRedirected
# Shared with the stubs, where a script scope would be the one of setup.ps1.
$fixture = @{ Failed = 0 }

# Functions take precedence over programs, so no test reaches a real service or key.
function Get-Service { $fixture.Service }
function Set-Service { $fixture.Calls += 'Set-Service' }
function Start-Service { $fixture.Calls += 'Start-Service' }
function ssh-keygen {
    $fixture.Calls += "ssh-keygen $args"
    $global:LASTEXITCODE = $fixture.KeygenStatus
}
function ssh-add {
    if ("$args" -eq '-L') { return $fixture.AgentKeys }
    $fixture.Calls += "ssh-add $args"
    $global:LASTEXITCODE = 0
}

function New-TestKey([switch]$PublicOnly) {
    $null = New-Item -ItemType Directory -Force (Split-Path $fixture.Key)
    # Made-up key material: it cannot authenticate.
    Set-Content -LiteralPath "$($fixture.Key).pub" 'ssh-ed25519 AAAAFIXTUREKEYA alice@example.org'
    if (-not $PublicOnly) { Set-Content -LiteralPath $fixture.Key 'fixture' }
}

function Invoke-Setup([hashtable]$Arguments) {
    $global:LASTEXITCODE = 0
    $fixture.Output = & $setup @Arguments 3>&1 | Out-String
    $fixture.Status = $LASTEXITCODE
}

function Assert-Equal($Expected, $Actual) {
    if ("$Expected" -cne "$Actual") { throw "expected '$Expected', got '$Actual'" }
}

function Assert-Output([string]$Text) {
    $flat = $fixture.Output -replace '\s+', ' '
    if (-not $flat.Contains($Text)) { throw "expected '$Text' in: $flat" }
}

function Test-Case([string]$Name, [scriptblock]$Body, [switch]$Terminal) {
    if ($Terminal -and -not $interactive) {
        Write-Output "skip $Name (no terminal)"
        return
    }
    # A home may contain spaces, quotes and wildcards.
    $fixture.Key = Join-Path $root "$Name/it's a [home]/.ssh/id_ed25519"
    $fixture.Service = [pscustomobject]@{ Status = 'Running'; StartType = 'Automatic' }
    $fixture.AgentKeys = @('The agent has no identities.')
    $fixture.KeygenStatus = 0
    $fixture.Calls = @()
    try {
        & $Body
        Write-Output "ok   $Name"
    } catch {
        Write-Output "FAIL $Name" "    $_"
        $fixture.Failed = 1
    }
}

try {
    Test-Case 'another agent warns about a running OpenSSH service' {
        Invoke-Setup @{}
        Assert-Equal 0 $fixture.Status
        Assert-Output 'blocks the Bitwarden SSH agent'
        Assert-Equal '' $fixture.Calls
    }
    Test-Case 'another agent accepts a stopped or missing OpenSSH service' {
        foreach ($service in $null, [pscustomobject]@{ Status = 'Stopped' }) {
            $fixture.Service = $service
            Invoke-Setup @{}
            Assert-Equal 0 $fixture.Status
            Assert-Equal '' $fixture.Output
        }
    }
    Test-Case 'a loaded key needs nothing' {
        New-TestKey
        $fixture.AgentKeys = @('ssh-rsa AAAAOTHER other', 'ssh-ed25519 AAAAFIXTUREKEYA renamed')
        Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
        Assert-Equal 0 $fixture.Status
        Assert-Equal '' $fixture.Output
        Assert-Equal '' $fixture.Calls
    }
    Test-Case 'a missing OpenSSH service is explained' {
        New-TestKey
        $fixture.Service = $null
        Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
        Assert-Equal 0 $fixture.Status
        Assert-Output 'add OpenSSH Client under Optional features'
        Assert-Equal '' $fixture.Calls
    }
    # Only Windows knows who is an administrator.
    if ($env:OS -eq 'Windows_NT') {
        Test-Case 'a stopped OpenSSH service is started or explained' {
            New-TestKey
            $fixture.Service = [pscustomobject]@{ Status = 'Stopped'; StartType = 'Disabled' }
            Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
            Assert-Equal 0 $fixture.Status
            if ($fixture.Calls) { Assert-Equal 'Set-Service Start-Service' $fixture.Calls }
            else { Assert-Output 'The OpenSSH agent service is not set up' }
        }
    }
    Test-Case 'a key without the OpenSSH agent ignores the service' {
        New-TestKey
        $fixture.Service = $null
        Invoke-Setup @{ IdentityFile = $fixture.Key }
        Assert-Equal 0 $fixture.Status
        Assert-Equal '' $fixture.Output
    }
    Test-Case 'a public key without its private key fails' {
        New-TestKey -PublicOnly
        Invoke-Setup @{ IdentityFile = $fixture.Key }
        Assert-Equal 1 $fixture.Status
        Assert-Output 'without its private key'
        Assert-Equal '' $fixture.Calls
    }
    if (-not $interactive) {
        Test-Case 'no key is generated without a terminal' {
            Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
            Assert-Equal 0 $fixture.Status
            Assert-Output 'rerun mise bootstrap in a terminal'
            Assert-Equal '' $fixture.Calls
        }
        Test-Case 'no key is loaded without a terminal' {
            New-TestKey
            Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
            Assert-Equal 0 $fixture.Status
            Assert-Output 'Load the key into the OpenSSH agent'
            Assert-Equal '' $fixture.Calls
        }
    }
    Test-Case 'a missing key is generated' -Terminal {
        Invoke-Setup @{ IdentityFile = $fixture.Key }
        Assert-Equal 0 $fixture.Status
        Assert-Equal "ssh-keygen -t ed25519 -f $($fixture.Key)" $fixture.Calls
    }
    Test-Case 'a failed key generation stops the bootstrap' -Terminal {
        $fixture.KeygenStatus = 3
        Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
        Assert-Equal 3 $fixture.Status
    }
    Test-Case 'an unloaded key is added to the agent' -Terminal {
        New-TestKey
        Invoke-Setup @{ IdentityFile = $fixture.Key; UseOpenSshAgent = $true }
        Assert-Equal 0 $fixture.Status
        Assert-Equal "ssh-add $($fixture.Key)" $fixture.Calls
    }
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
exit $fixture.Failed
