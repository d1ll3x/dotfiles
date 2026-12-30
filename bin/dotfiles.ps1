#requires -Version 5.1
# Manage the dotfiles on this machine. See Get-Usage for the commands.
#
# mise deploys a copy of this file to ~/.local/bin, and the installer runs it
# from a temporary clone, so it finds the checkout through the mise config.
# Keep this file ASCII: Windows PowerShell reads scripts in the system code page.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][string]$Command,
    [Parameter(Position = 1)][string]$Argument,
    [string]$Purpose,
    [switch]$Yes,
    [switch]$Plain,
    [switch]$BackupConfig,
    [switch]$ForceDotfiles,
    [switch]$Help,
    # Internal: the clone that the installer runs this file from.
    [string]$Candidate
)


$ErrorActionPreference = 'Stop'
# mise uses MISE_TILDE_HOME or the profile directory on Windows, even if HOME points elsewhere.
$userHome = [IO.Path]::GetFullPath($(if ($env:MISE_TILDE_HOME) { $env:MISE_TILDE_HOME } elseif ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME })).TrimEnd('/', '\')
$configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $userHome '.config' }
$config = [IO.Path]::GetFullPath($(if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $configHome 'mise' }))
$windows = $env:OS -eq 'Windows_NT'
$stateHome = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $userHome 'AppData/Local' }
$logPath = Join-Path $stateHome 'dotfiles/last-run.log'
$powershell = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' })
$utf8 = New-Object Text.UTF8Encoding $false
$logFile = $null
$environment = @{}
$saved = @{}

function Get-Usage {
    @'
Usage: dotfiles [-Help]

Commands are wired in a later stack PR.

Options:
  -Help                    Show this help
'@
}

function Stop-Operation([string]$Message, [int]$Code = 1) {
    $script:exitCode = $Code
    throw $Message
}

# This may run inside the user's session: remember what to restore.
function Set-Environment([string]$Name, [string]$Value) {
    if (-not $environment.ContainsKey($Name)) { $environment[$Name] = [Environment]::GetEnvironmentVariable($Name) }
    if ($Value) { Set-Item "env:$Name" $Value } else { Remove-Item "env:$Name" -ErrorAction Ignore }
}

function Reset-Environment([string]$Name) {
    if ($null -eq $environment[$Name]) { Remove-Item "env:$Name" -ErrorAction Ignore } else { Set-Item "env:$Name" $environment[$Name] }
}

# Skips functions and aliases, such as the mise wrapper of mise activate.
function Get-Tool([string]$Name) {
    $tool = Get-Command $Name -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (-not $tool) { Stop-Operation "$Name is not installed or not on PATH. Run the dotfiles installer." }
    $tool.Source
}

# Run a tool and return its output. With -Probe, failure is an answer: see $LASTEXITCODE.
function Get-Output([string]$Tool, [string[]]$Arguments, [switch]$Probe) {
    # Windows PowerShell turns redirected native errors into exceptions under Stop.
    $ErrorActionPreference = 'Continue'
    $encoding = [Console]::OutputEncoding
    [Console]::OutputEncoding = $utf8
    try {
        if ($Probe) { & $Tool @Arguments 2>$null } else { & $Tool @Arguments }
    } finally {
        [Console]::OutputEncoding = $encoding
    }
    if (-not $Probe -and $LASTEXITCODE -ne 0) {
        # Not the arguments: an address can hold a password.
        Stop-Operation "$([IO.Path]::GetFileNameWithoutExtension($Tool)) failed with status $LASTEXITCODE." $LASTEXITCODE
    }
}

# Run mise attached to the terminal. Never capture the output of a caller. Hooks
# ask questions if they have an input, so an unattended run gives them none.
function Invoke-Mise([string[]]$Arguments) {
    if ($interactive) { & $mise @Arguments } else { $null | & $mise @Arguments }
    if ($LASTEXITCODE -ne 0) { Stop-Operation "mise failed with status $LASTEXITCODE." $LASTEXITCODE }
}

function Invoke-PurposeHelper([string]$Root, [string[]]$Arguments, [switch]$Probe) {
    $helper = Join-Path $Root 'conf.d/base/purpose.ps1'
    if (-not (Test-Path -LiteralPath $helper)) { Stop-Operation 'This checkout is too old. Run the dotfiles installer.' }
    Get-Output $powershell (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $helper) + $Arguments) -Probe:$Probe
}

# The saved purpose, or nothing. Each start of PowerShell takes a while, so ask once.
function Get-SavedPurpose([string]$Root = $config) {
    if (-not $saved.ContainsKey('Status')) {
        $saved.Purpose = Invoke-PurposeHelper $Root 'read' -Probe
        $saved.Status = $LASTEXITCODE
    }
    if ($saved.Status -eq 0) { $saved.Purpose }
}

# The environments to pass to mise: what else is saved, then the purpose.
function Select-Environment([string]$Root, [string]$Selected) {
    if (-not $saved.ContainsKey('Others')) {
        $saved.Others = (Invoke-PurposeHelper $Root 'select', 'personal') -creplace 'personal$', ''
    }
    "$($saved.Others)$Selected"
}

function Save-Purpose([string]$Selected) {
    Invoke-PurposeHelper $config 'save', $Selected
    $saved.Clear()
    Add-LogLine "Saved purpose: $Selected"
}

# A summary for people. Only fixed text, paths and versions: no output of other
# commands, prompt answers or addresses.
function Start-Log([string]$Operation) {
    $directory = Split-Path $logPath
    $dirItem = Get-Item -Force -LiteralPath $directory -ErrorAction Ignore
    if ($dirItem -and (Get-LinkTarget $dirItem)) { Stop-Operation "Cannot write the log through a link at $directory." }
    $null = New-Item -ItemType Directory -Force $directory
    $existing = Get-Item -Force -LiteralPath $logPath -ErrorAction Ignore
    if ($existing) {
        if ($existing.PSIsContainer -and -not (Get-LinkTarget $existing)) { Stop-Operation "Cannot replace directory $logPath with a log file." }
        Remove-Entry $existing
    }
    [IO.File]::WriteAllText($logPath, "Operation: $Operation`nStarted: $(Get-Timestamp)`nSystem: $(Get-Platform)`n", $utf8)
    $script:logFile = $logPath
}

function Add-LogLine([string]$Line) {
    if ($logFile) { [IO.File]::AppendAllText($logFile, "$Line`n", $utf8) }
}

function Get-Timestamp { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'") }

function Get-Architecture {
    if ($windows -and $env:PROCESSOR_ARCHITECTURE) {
        switch ($env:PROCESSOR_ARCHITECTURE.ToUpperInvariant()) {
            'AMD64' { return 'X64' }
            'ARM64' { return 'Arm64' }
            default { return $env:PROCESSOR_ARCHITECTURE }
        }
    }
    "$([Runtime.InteropServices.RuntimeInformation]::OSArchitecture)"
}

function Get-Platform {
    $name = if ($windows) { 'Windows' } else { [Runtime.InteropServices.RuntimeInformation]::OSDescription }
    "$name $(Get-Architecture)"
}

if ($Help -or $Command -cin '--help', 'help' -or -not $Command) {
    Get-Usage
    exit 0
}
[Console]::Error.WriteLine("dotfiles: command '$Command' is not wired yet.")
exit 2
