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
$repository = if ($env:DOTFILES_REPO) { $env:DOTFILES_REPO } else { 'https://github.com/d1ll3x/dotfiles.git' }
# mise uses MISE_TILDE_HOME or the profile directory on Windows, even if HOME points elsewhere.
$userHome = [IO.Path]::GetFullPath($(if ($env:MISE_TILDE_HOME) { $env:MISE_TILDE_HOME } elseif ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME })).TrimEnd('/', '\')
$configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $userHome '.config' }
$config = [IO.Path]::GetFullPath($(if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $configHome 'mise' }))
$windows = $env:OS -eq 'Windows_NT'
$stateHome = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $userHome 'AppData/Local' }
$logPath = Join-Path $stateHome 'dotfiles/last-run.log'
$powershell = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' })
$utf8 = New-Object Text.UTF8Encoding $false
# The same version as conf.d/cli-tools, for a machine that does not have it yet.
$gumTool = 'gum@2.0.2'
$cancelled = 130
$interactive = -not ($Yes -or $env:CI -notin $null, '', '0', 'false' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected)
$gum = $null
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

# Use Gum for prompts if it is there. Only setup downloads it: the rest works offline.
function Enable-Gum {
    if ($Plain -or -not $interactive) { return }
    Set-Environment MISE_NO_CONFIG 1
    try {
        if ($Command -cne 'install') {
            $null = Get-Output $mise 'where', $gumTool -Probe
            if ($LASTEXITCODE -ne 0) { return }
        }
        $null = Get-Output $mise 'exec', $gumTool, '--', 'gum', '--version' -Probe
        if ($LASTEXITCODE -eq 0) { $script:gum = @(Get-Output $mise 'which', '--tool', $gumTool, 'gum' -Probe)[0] }
    } finally {
        Set-Environment MISE_NO_CONFIG ''
    }
    if ($env:NO_COLOR) { return }
    # Kanagawa Wave
    $colours = @{
        GUM_CHOOSE_HEADER_FOREGROUND = '#7E9CD8'; GUM_CHOOSE_CURSOR_FOREGROUND = '#E6C384'
        GUM_CHOOSE_ITEM_FOREGROUND = '#DCD7BA'; GUM_CHOOSE_SELECTED_FOREGROUND = '#98BB6C'
        GUM_CONFIRM_PROMPT_FOREGROUND = '#7E9CD8'
        GUM_CONFIRM_SELECTED_FOREGROUND = '#1F1F28'; GUM_CONFIRM_SELECTED_BACKGROUND = '#98BB6C'
        GUM_CONFIRM_UNSELECTED_FOREGROUND = '#DCD7BA'; GUM_CONFIRM_UNSELECTED_BACKGROUND = '#2A2A37'
        GUM_STYLE_FOREGROUND = '#957FB8'
    }
    foreach ($name in $colours.Keys) { Set-Environment $name $colours[$name] }
}

function Write-Heading([string]$Text) {
    Write-Host ''
    if ($gum) { & $gum style --bold $Text } else { Write-Host $Text }
}

function Stop-Cancelled([string]$Note = 'Nothing was changed.') { Stop-Operation "Cancelled. $Note" $cancelled }

function Read-Confirmation([string]$Question, [string]$Note = 'Nothing was changed.') {
    if (-not $gum) { return (Read-Host "$Question [y/N]") -match '^\s*(y|yes)\s*$' }
    & $gum confirm --default=false $Question
    if ($LASTEXITCODE -gt 1) { Stop-Cancelled $Note }
    $LASTEXITCODE -eq 0
}

function Read-Choice([string]$Header, [string[]]$Options) {
    if ($gum) {
        $ErrorActionPreference = 'Continue'
        $encoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = $utf8
        try {
            $answer = (& $gum choose --header $Header @Options) -join "`n"
        } finally {
            [Console]::OutputEncoding = $encoding
        }
        if ($LASTEXITCODE -ne 0 -or -not $answer) { Stop-Cancelled }
        return $answer
    }
    Write-Host $Header
    for ($i = 1; $i -le $Options.Count; $i++) { Write-Host "  $i. $($Options[$i - 1])" }
    while ($true) {
        $answer = "$(Read-Host "Number [1-$($Options.Count)]")".Trim()
        if (-not $answer) { Stop-Cancelled }
        if ($answer -match '^[1-9]\d?$' -and [int]$answer -le $Options.Count) { return $Options[[int]$answer - 1] }
    }
}

# Approve a change that -Yes alone does not cover.
function Confirm-Change([string]$Question, [bool]$Approved, [string]$Option) {
    if ($Approved) { return }
    if (-not $interactive) { Stop-Operation "$Question Add $Option to approve this. Nothing was changed." }
    if (-not (Read-Confirmation $Question)) { Stop-Cancelled }
}

# $Root holds the purpose helper, which an old checkout does not have.
function Read-Purpose([string]$Root) {
    if ($Purpose) { return $Purpose.ToLowerInvariant() }
    if (Test-Checkout) {
        $answer = Get-SavedPurpose $Root
        if ($answer) { return $answer }
    }
    if (-not $interactive) { Stop-Operation 'No single purpose is saved: pass -Purpose Personal or -Purpose Work.' 2 }
    (Read-Choice 'What is this machine for?' 'Personal', 'Work').ToLowerInvariant()
}

# Compare GitHub addresses by owner and name, and any other address as text.
function Get-RepositoryName([string]$Address) {
    $github = '^(?:gh:|git@github\.com:|(?:https?|ssh|git)://(?:[^/@]*@)?github\.com(?::\d+)?/)?([^/:\\]+/[^/:\\]+?)(?:\.git)?/?$'
    if ($Address -match $github) { return "github.com/$($Matches[1])".ToLowerInvariant() }
    $Address.TrimEnd('/', '\')
}

# Not git remote get-url, which applies the user's insteadOf addresses.
function Test-Checkout {
    if (-not (Test-Path -LiteralPath (Join-Path $config '.git'))) { return $false }
    $origin = Get-Output $git '-C', $config, 'config', '--get', 'remote.origin.url' -Probe
    $origin -and (Get-RepositoryName $origin) -eq (Get-RepositoryName $repository)
}

function Get-UniquePath([string]$Path) {
    $unique = $Path
    for ($i = 2; Get-Item -Force -LiteralPath $unique -ErrorAction Ignore; $i++) { $unique = "$Path-$i" }
    $unique
}

# Unlike Copy-Item, this never follows a link.
function Copy-Tree([string]$Source, [string]$Destination) {
    $null = New-Item -ItemType Directory $Destination
    foreach ($item in Get-ChildItem -Force -LiteralPath $Source) {
        $copy = Join-Path $Destination $item.Name
        if ($item.LinkType -in 'SymbolicLink', 'Junction') {
            $null = New-Item -ItemType $item.LinkType -Path $copy -Target @($item.Target)[0]
        } elseif ($item.PSIsContainer) {
            Copy-Tree $item.FullName $copy
        } else {
            [IO.File]::Copy($item.FullName, $copy)
            # Remove-Tree cannot delete read-only files, such as Git objects.
            if ($windows) { [IO.File]::SetAttributes($copy, 'Normal') }
        }
    }
}

# Delete one item without following a link, clearing ReadOnly on Windows first.
function Remove-Entry($Item) {
    if ($windows -and $Item.LinkType -notin 'SymbolicLink', 'Junction' -and ($Item.Attributes -band [IO.FileAttributes]::ReadOnly)) {
        $Item.Attributes = $Item.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
    }
    $Item.Delete()
}

# Unlike Remove-Item -Force, this never changes what a link leads to, and also
# removes read-only files such as newly fetched Git objects on Windows.
function Remove-Tree([string]$Path) {
    $rootItem = Get-Item -Force -LiteralPath $Path -ErrorAction Ignore
    if (-not $rootItem) { return }
    if ($rootItem.LinkType -in 'SymbolicLink', 'Junction' -or -not $rootItem.PSIsContainer) {
        Remove-Entry $rootItem
        return
    }
    foreach ($item in Get-ChildItem -Force -LiteralPath $Path) {
        if ($item.LinkType -in 'SymbolicLink', 'Junction' -or -not $item.PSIsContainer) {
            Remove-Entry $item
        } else {
            Remove-Tree $item.FullName
        }
    }
    Remove-Entry $rootItem
}

# Build the result of an update in a copy of the checkout, keeping local edits.
function New-UpdateCandidate {
    $gitDir = Get-Item -Force -LiteralPath (Join-Path $config '.git') -ErrorAction Ignore
    if (-not $gitDir -or -not $gitDir.PSIsContainer -or (Get-LinkTarget $gitDir)) {
        Stop-Operation "$config is a linked Git worktree. Update it with Git, then run dotfiles apply."
    }
    $clone = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-$([Guid]::NewGuid())"
    try {
        Copy-Tree $config $clone
        $upstream = Get-Output $git '-C', $clone, 'rev-parse', '--verify', '--quiet', '@{upstream}' -Probe
        if (-not $upstream) { Stop-Operation "The current branch of $config follows no remote branch. Switch to main." }
        $null = Get-Output $git '-C', $clone, '-c', 'gc.auto=0', 'fetch', '--quiet'
        $null = Get-Output $git '-C', $clone, 'merge-base', '--is-ancestor', 'HEAD', '@{upstream}' -Probe
        $canFastForward = $LASTEXITCODE -eq 0
        if (-not $canFastForward) {
            $null = Get-Output $git '-C', $clone, 'merge-base', '--is-ancestor', '@{upstream}', 'HEAD' -Probe
            if ($LASTEXITCODE -ne 0) {
                Stop-Operation "Your commits in $config have diverged from the remote branch. Rebase or merge them first."
            }
            return $clone
        }
        try {
            # Without -Probe, so that Git names the files in the way.
            $null = Get-Output $git '-C', $clone, '-c', 'core.hooksPath=/dev/null', 'merge', '--quiet', '--ff-only', '@{upstream}'
        } catch {
            Stop-Operation "The update does not fit on your local changes in $config. Commit or stash them, then rerun."
        }
        $clone
    } catch {
        Remove-Tree $clone
        throw
    }
}

function Get-Revision([string]$Root) { Get-Output $git '-C', $Root, 'rev-parse', 'HEAD' }

if ($Help -or $Command -cin '--help', 'help' -or -not $Command) {
    Get-Usage
    exit 0
}
[Console]::Error.WriteLine("dotfiles: command '$Command' is not wired yet.")
exit 2
