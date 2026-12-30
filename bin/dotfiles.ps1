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
$dataHome = if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { $stateHome }
$shims = Join-Path $(if ($env:MISE_DATA_DIR) { $env:MISE_DATA_DIR } else { Join-Path $dataHome 'mise' }) 'shims'
$logPath = Join-Path $stateHome 'dotfiles/last-run.log'
$powershell = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' })
$utf8 = New-Object Text.UTF8Encoding $false
# A staging run must do nothing else. This part has no hooks and needs macOS.
$stageOnly = '--only', 'macos-launchd-agents', '--yes'
$minimumMise = '2026.12.16'
# The same version as conf.d/cli-tools, for a machine that does not have it yet.
$gumTool = 'gum@2.0.2'
$purposes = 'personal', 'work'
$cancelled = 130
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$interactive = -not ($Yes -or $env:CI -notin $null, '', '0', 'false' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected)
$gum = $null
$logFile = $null
$script:exitCode = 1
# Whether our checkout was here before this run. Without it, no file is ours.
$script:managed = $false
$environment = @{}
$saved = @{}

function Get-Usage {
    @'
Usage: dotfiles [command] [options]

Commands:
  apply                  Apply the local configuration
  update                 Get the latest configuration and apply it
  upgrade                Update, and upgrade packages and tools within their pins
  preview                Show what apply would change, without changing anything
  status                 Show the state of this machine and its managed files
  doctor                 Check the setup and explain how to fix it
  purpose                Print the saved purpose of this machine
  purpose personal|work  Change the purpose, then offer to apply it
  logs                   Show the summary of the last operation

Without a command, a terminal gets a menu.

Options:
  -Purpose Personal|Work  Purpose to save when applying
  -Yes                    Unattended: never prompt, stop where consent is missing
  -ForceDotfiles          Allow replacing conflicting files after backing them up
  -Plain                  Plain text prompts and output
  -Help                   Show this help

Exit status: 0 on success, 2 on usage errors, 130 if cancelled, or the status
of the command that failed.

Environment:
  NO_COLOR                Disable colours
  DOTFILES_REPO           Another repository: owner/name or a Git URL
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

# Ask mise about a checkout, with the saved environments by default. A separate
# state directory keeps mise from recording anything about the question.
function Get-MiseState([string]$Root, [string]$Environments, [string[]]$Arguments) {
    if ($Environments) { $Arguments = @('-E', $Environments) + $Arguments }
    Set-Environment MISE_CONFIG_DIR $Root
    Set-Environment MISE_STATE_DIR $questionState
    $moved = $Root -cne $config
    if ($moved) {
        # Another directory keeps ~/.config/mise from loading as a project config.
        $ceiling = if ($env:MISE_CEILING_PATHS) { "$questionState$([IO.Path]::PathSeparator)$($env:MISE_CEILING_PATHS)" } else { $questionState }
        Set-Environment MISE_CEILING_PATHS $ceiling
        Push-Location -LiteralPath $questionEmpty
    }
    try {
        (Get-Output $mise ($Arguments + '--json')) -join "`n" | ConvertFrom-Json
    } finally {
        if ($moved) {
            Pop-Location
            Reset-Environment MISE_CEILING_PATHS
        }
        Set-Environment MISE_CONFIG_DIR $config
        Reset-Environment MISE_STATE_DIR
    }
}

# Name the platform and purpose layers that exist but were not loaded.
function Get-MissingLayer([string]$Root, [string]$Environments, [string]$Selected) {
    $loaded = @(Get-MiseState $Root $Environments 'config', 'ls' | ForEach-Object { $_ } | ForEach-Object { $_.path.Replace('\', '/') })
    foreach ($layer in $(if ($windows) { 'windows' } else { 'unix' }), $Selected) {
        foreach ($module in Get-ChildItem -Directory (Join-Path $Root 'conf.d')) {
            if (-not (Test-Path -LiteralPath (Join-Path $module.FullName "mise.$layer.toml"))) { continue }
            $name = "/conf.d/$($module.Name)/mise.$layer.toml"
            if (-not ($loaded | Where-Object { $_.EndsWith($name) })) { $layer; break }
        }
    }
}

# The [dotfiles] entries of a checkout.
function Get-Entry([string]$Root, [string]$Environments) {
    $state = Get-MiseState $Root $Environments 'dot', 'ls'
    # Anything unknown here could change a file that this script did not check.
    if (-not $state -or -not $state.PSObject.Properties['files']) { Stop-Operation 'mise did not list the managed files.' }
    if ($state.edits) { Stop-Operation 'Cannot check [dotfiles] entries that edit part of a file.' }
    foreach ($entry in $state.files) {
        if ($entry.mode -cnotin 'copy', 'template', 'symlink', 'symlink-each' -or $entry.target -notmatch '^~[\\/].' -or
            $entry.state -cnotin 'applied', 'missing', 'differs') {
            Stop-Operation "Cannot check $($entry.target): mode $($entry.mode), state $($entry.state)."
        }
        $entry
    }
}

function Test-Inside([string]$Parent, [string]$Child) {
    $prefix = [IO.Path]::GetFullPath($Parent).TrimEnd('/', '\') + [IO.Path]::DirectorySeparatorChar
    $full = [IO.Path]::GetFullPath($Child).TrimEnd('/', '\')
    if ($windows) { $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } else { $full.StartsWith($prefix, [StringComparison]::Ordinal) }
}

function Get-TargetPath($Entry) {
    $relative = $Entry.target.Substring(2) -replace '[\\/]+$', ''
    if (-not $relative -or $Entry.target -match '(^|[\\/])(\.\.?)(?=[\\/]|$)' -or $Entry.target -match '[\\/]{2}') {
        Stop-Operation "Unsupported target outside the home directory: $($Entry.target)"
    }
    $resolved = [IO.Path]::GetFullPath((Join-Path $userHome $relative)).TrimEnd('/', '\')
    if (-not (Test-Inside $userHome $resolved)) {
        Stop-Operation "Target $($Entry.target) resolves outside the home directory."
    }
    $resolved
}

# Match like mise: a pattern without a slash matches a name at any depth.
function Test-Excluded([string]$File, [string[]]$Patterns) {
    foreach ($pattern in $Patterns) {
        if ($pattern -match '[\[\]{}!\\]') { Stop-Operation "Cannot check the exclude pattern $pattern." }
        $regex = [regex]::Escape($pattern.Trim('/')) -replace '\\\*\\\*', '.*' -replace '(?<!\.)\\\*', '[^/]*' -replace '\\\?', '[^/]'
        $start = if ($pattern.Trim('/').Contains('/')) { '^' } else { '(^|/)' }
        if ($File -cmatch "$start$regex(/|$)") { return $true }
    }
    $false
}

function Get-Declaration($Entry) {
    (Get-Output $mise 'config', 'get', '-f', $Entry.origin.config, "dotfiles.'$($Entry.target)'") -join "`n"
}

# List the files that an entry deploys, each with its source in the repository.
function Get-ManagedFile($Entry) {
    $path = Get-TargetPath $Entry
    $source = ($Entry.origin.source -replace '^\\\\\?\\', '').TrimEnd('/', '\')
    if ($Entry.mode -cne 'symlink-each') {
        if ($Entry.mode -cne 'symlink' -and (Test-Path -LiteralPath $source -PathType Container)) {
            Stop-Operation "Cannot check $($Entry.target): $($Entry.mode) of a directory."
        }
        $prefix = Get-Output $git '-C', (Split-Path $source), 'rev-parse', '--show-prefix'
        return @{ Path = $path; Source = "$prefix$(Split-Path -Leaf $source)" }
    }

    # mise reports a directory as one entry and leaves out its exclude list.
    $declaration = Get-Declaration $Entry
    if ($declaration -notmatch '(?m)^manifest = "git"$') { Stop-Operation "Cannot check $($Entry.target) without manifest = `"git`"." }
    $patterns = if ($declaration -match '(?ms)^exclude = (\[.*?\])$') { $Matches[1] | ConvertFrom-Json }
    $prefix = Get-Output $git '-C', $source, 'rev-parse', '--show-prefix'
    foreach ($file in Get-Output $git '-C', $source, '-c', 'core.quotePath=false', 'ls-files') {
        if (Test-Excluded $file $patterns) { continue }
        $childPath = [IO.Path]::GetFullPath((Join-Path $path $file))
        if (-not (Test-Inside $path $childPath)) { Stop-Operation "Target $file resolves outside $($Entry.target)." }
        @{ Path = $childPath; Source = "$prefix$file"; Directory = $path }
    }
}

function Get-LinkTarget($Item) {
    if ($Item.LinkType -notin 'SymbolicLink', 'Junction') { return }
    $target = @($Item.Target)[0] -replace '^\\\\\?\\', ''
    [IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path $Item.FullName), $target))
}

# Find the parent that is in the way of $Path: a file, or a link that redirects
# writes outside the expected tree. Links above our own directories stay intact.
function Get-Blocker([string]$Path) {
    $parents = @()
    for ($parent = Split-Path $Path; $parent.Length -gt $userHome.Length; $parent = Split-Path $parent) { $parents = @($parent) + $parents }
    foreach ($parent in $parents) {
        $item = Get-Item -Force -LiteralPath $parent -ErrorAction Ignore
        if (-not $item) { return }
        if (Get-LinkTarget $item) {
            $owned = @($config, $stateHome, $dataHome) | Where-Object { Test-Inside $parent $_ }
            if (-not $owned) { return $parent }
        } elseif (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            return $parent
        }
    }
}

# Succeed if $Blob matches the current checkout or a historical version of $SourcePath.
function Test-KnownSourceBlob([string]$Root, [string]$SourcePath, [string]$Blob) {
    $currentFile = Join-Path $config $SourcePath
    if ((Test-Path -LiteralPath $currentFile -PathType Leaf) -and
        $Blob -ceq (Get-Output $git '-C', $Root, 'hash-object', "--path=$SourcePath", '--', $currentFile)) {
        return $true
    }
    # Include versions that a merge dropped: those may have been deployed too.
    $history = Get-Output $git '-C', $Root, '--literal-pathspecs', 'log', '--all', '--full-history', '-m', '--no-color', '--format=', '--raw', '--no-abbrev', '--', $SourcePath
    foreach ($line in $history) {
        if ($line -match '^:\d+\s+\d+\s+([0-9a-f]{40,64})\s+([0-9a-f]{40,64})\s+') {
            if ($Matches[1] -ceq $Blob -or $Matches[2] -ceq $Blob) { return $true }
        }
    }
    $false
}

# Tell what deploying a file replaces. Nothing is returned if it is in place.
#   Changes    nothing, or an unchanged earlier version
#   Stale      the same, but mise refuses to replace it by itself
#   Conflicts  something that exists only on this machine
function Get-Effect([string]$Root, [string]$Mode, $File, [bool]$Rendered) {
    $item = Get-Item -Force -LiteralPath $File.Path -ErrorAction Ignore
    if (-not $item) { return 'Changes' }

    $linked = $Mode -clike 'symlink*'
    $link = Get-LinkTarget $item
    if ($link) {
        if ($managed -and $linked -and $link -eq [IO.Path]::GetFullPath((Join-Path $config $File.Source))) { return }
        if ($managed -and (Test-Inside $config $link)) { return 'Stale' }
        return 'Conflicts'
    }
    if ($item.PSIsContainer) { return 'Conflicts' }
    if ($Rendered) { return 'Changes' }

    # mise copies files on Windows where it links them elsewhere, and does not
    # recognise its own older copies.
    $blob = Get-Output $git '-C', $Root, 'hash-object', "--path=$($File.Source)", '--', $File.Path
    $source = Join-Path $Root $File.Source
    if ($windows -and $linked -and $blob -ceq (Get-Output $git '-C', $Root, 'hash-object', "--path=$($File.Source)", '--', $source)) { return }
    if (-not $managed -or -not (Test-KnownSourceBlob $Root $File.Source $blob)) { return 'Conflicts' }
    if (-not $linked) { return 'Changes' }
    'Stale'
}

# Compare the files that a checkout declares with this machine, changing nothing.
# $Rendered names the templates that nobody edited since mise rendered them.
function Get-Review([string]$Root, [string]$Environments, [string]$Selected, [string[]]$Rendered) {
    $missing = Get-MissingLayer $Root $Environments $Selected
    if ($missing) { Stop-Operation "mise did not load the $($missing -join ' and ') configuration." }

    $review = @{ Root = $Root; Environments = $Environments; Selected = $Selected; Revision = Get-Revision $Root; Changes = @(); Stale = @(); Conflicts = @() }
    $entries = @(Get-Entry $Root $Environments)
    $single = @($entries | Where-Object { $_.mode -cne 'symlink-each' } | ForEach-Object { Get-TargetPath $_ })
    foreach ($entry in $entries) {
        if ($entry.state -ceq 'applied') { continue }
        $groupChanged = $false
        $windowsCopies = @()
        foreach ($file in Get-ManagedFile $entry) {
            if ($file.Directory -and $file.Path -in $single) { continue }
            $path = Get-Blocker $file.Path
            $effect = if ($path) { 'Conflicts' } else { Get-Effect $Root $entry.mode $file ($entry.target -in $Rendered) }
            if (-not $path) { $path = $file.Path }
            if ($effect) {
                $groupChanged = $true
                if ($path -notin $review[$effect]) { $review[$effect] += $path }
            } elseif ($windows -and $entry.mode -ceq 'symlink-each') {
                $existingItem = Get-Item -Force -LiteralPath $file.Path -ErrorAction Ignore
                if ($existingItem -and -not $existingItem.PSIsContainer -and -not (Get-LinkTarget $existingItem)) {
                    $windowsCopies += $file.Path
                }
            }
        }
        # On Windows, mise copies symlink-each files and refuses to overwrite any
        # existing copy in the group when re-applying it, even unchanged ones.
        if ($groupChanged) {
            foreach ($copyPath in $windowsCopies) {
                if ($copyPath -notin $review.Stale) { $review.Stale += $copyPath }
            }
        }
    }

    # Moving a directory must not take along a file that belongs to the user.
    foreach ($entry in $entries) {
        $path = Get-TargetPath $entry
        $parent = $review.Conflicts | Where-Object { $path.StartsWith($_ + [IO.Path]::DirectorySeparatorChar) } | Select-Object -First 1
        if ($parent -and (Test-Path -LiteralPath $path) -and (Get-Declaration $entry) -match '(?m)^create_if_missing = true$') {
            Stop-Operation "$(Format-Path $parent) holds $(Format-Path $path), which belongs to you. Move it out of the way yourself, then rerun."
        }
    }
    $review
}

# The templates that are still as mise rendered them. Try both purposes too: the
# saved one can be ambiguous, or newer than the last time it was applied.
function Get-RenderedTarget([string]$HelperRoot) {
    $null = Get-SavedPurpose $HelperRoot
    $environments = @(if ($saved.Status -ne 4) { '' }) + @($purposes | ForEach-Object { Select-Environment $HelperRoot $_ })
    $entries = foreach ($name in $environments) { Get-Entry $config $name }
    $entries | Where-Object { $_.mode -ceq 'template' -and $_.state -ceq 'applied' } | ForEach-Object { $_.target } | Select-Object -Unique
}

function Format-Path([string]$Path) {
    if ($Path.StartsWith($userHome + [IO.Path]::DirectorySeparatorChar)) { '~' + $Path.Substring($userHome.Length) } else { $Path }
}

function Write-Paths([string]$Label, [string[]]$Paths) {
    if (-not $Paths) { return }
    Write-Host "  ${Label}: $($Paths.Count)"
    foreach ($path in $Paths) { Write-Host "    $(Format-Path $path)" }
}

function Write-Review($Review, [switch]$Upgrade) {
    Write-Heading "Review: $($Review.Selected) machine, $(Get-Platform)"
    Write-Host "  Configuration: $(Format-Path $config), revision $($Review.Revision.Substring(0, 12))"
    if (Test-Checkout) {
        $local = @(Get-Output $git '-C', $config, '--no-optional-locks', 'status', '--porcelain')
        if ($local) { Write-Host "  Local changes: $($local.Count) files, kept as they are" }
        $current = Get-Revision $config
        if ($current -ne $Review.Revision) {
            Write-Host '  New commits:'
            Get-Output $git '-C', $Review.Root, 'log', '--no-color', '--format=    %h %s', '--max-count=20', "$current..HEAD" | Out-Host
        }
    }
    Write-Paths 'Files to write' ($Review.Changes + $Review.Stale)

    $state = Get-MiseState $Review.Root $Review.Environments 'bootstrap', 'status'
    $packages = foreach ($manager in $state.packages.PSObject.Properties) {
        if (-not $manager.Value.available) { continue }
        foreach ($package in $manager.Value.packages) {
            if ($package.desired_state -ne 'absent' -and $package.state -ne 'installed') { "$($manager.Name):$($package.package)" }
        }
    }
    if ($packages) { Write-Host "  Packages to install: $($packages -join ' ')" }
    $tools = Get-MiseState $Review.Root $Review.Environments 'ls', '--missing'
    $tools = @($tools.PSObject.Properties | ForEach-Object { $_.Name })
    if ($tools) { Write-Host "  Tools to install: $($tools -join ' ')" }
    if ($Upgrade) { Write-Host '  Upgrades: installed packages and tools, within their pins' }

    Write-Paths 'CONFLICTS, existing files that would be replaced' $Review.Conflicts
    if (-not ($Review.Changes + $Review.Stale + $Review.Conflicts + $packages + $tools)) { Write-Host '  Everything is up to date.' }
}

function Test-Conflict([string[]]$Paths, [string]$Note) {
    if ($Paths -and -not $interactive -and -not $ForceDotfiles) {
        Stop-Operation "Conflicting files. Add -ForceDotfiles to back them up and replace them. $Note"
    }
}

function Approve-Review($Review, [switch]$Upgrade, [string]$Note = 'Nothing was changed.') {
    Write-Review $Review -Upgrade:$Upgrade
    Test-Conflict $Review.Conflicts $Note
    if ($Yes) { return }
    $question = if ($Review.Conflicts) { 'Back up the conflicting files and apply these changes?' } else { 'Apply these changes?' }
    if (-not (Read-Confirmation $question $Note)) { Stop-Cancelled $Note }
}

function Test-SameList([string[]]$A, [string[]]$B) {
    (@($A | Sort-Object -Unique) -join "`n") -ceq (@($B | Sort-Object -Unique) -join "`n")
}

function Test-SameReview($A, $B) {
    $A.Revision -ceq $B.Revision -and
    $A.Environments -ceq $B.Environments -and
    (Test-SameList $A.Changes $B.Changes) -and
    (Test-SameList $A.Stale $B.Stale) -and
    (Test-SameList $A.Conflicts $B.Conflicts)
}

# Apply the installed checkout, after checking that it is still what was approved.
function Complete-Apply($Approved, [string[]]$Rendered, [switch]$Upgrade) {
    $review = Get-Review $config $Approved.Environments $Approved.Selected $Rendered
    if (-not (Test-SameReview $Approved $review)) {
        Write-Host 'The configuration changed since the last check.'
        Approve-Review $review -Upgrade:$Upgrade -Note 'The checkout is updated but not applied. Continue with: dotfiles apply'
    }

    $moved = @{}
    $staleMoved = @{}
    $staleRoot = Get-UniquePath (Join-Path $stateHome "dotfiles/stale-$timestamp")
    $completed = $false
    try {
        foreach ($path in $review.Conflicts) {
            if (-not (Test-Inside $userHome $path)) { Stop-Operation "Refusing to back up path outside home: $path" }
            $destination = Join-Path $backups $path.Substring($userHome.Length)
            if (-not (Test-Inside $backups $destination)) { Stop-Operation "Invalid backup destination for $path" }
            $null = New-Item -ItemType Directory -Force (Split-Path $destination)
            Move-Item -LiteralPath $path $destination
            $moved[$path] = $destination
            Write-Host "Moved $(Format-Path $path) to $destination"
            Add-LogLine "Backup: $path moved to $destination"
        }
        # Move stale files/links aside so a failed apply can put them back.
        foreach ($path in $review.Stale) {
            if (-not (Test-Inside $userHome $path)) { Stop-Operation "Refusing to move stale path outside home: $path" }
            $destination = Join-Path $staleRoot $path.Substring($userHome.Length)
            if (-not (Test-Inside $staleRoot $destination)) { Stop-Operation "Invalid holding place for $path" }
            $null = New-Item -ItemType Directory -Force (Split-Path $destination)
            Move-Item -LiteralPath $path $destination
            $staleMoved[$path] = $destination
        }

        $arguments = '-E', $review.Environments, 'bootstrap', '--yes'
        if ($Upgrade) { $arguments += '--upgrade' }
        # mise saves the answers, so ask only once everything is approved.
        if ($interactive) { $arguments += '--prompt-vars' }
        Invoke-Mise $arguments
        $completed = $true
    } finally {
        if (-not $completed) {
            Restore-File $moved
            Restore-File $staleMoved -Replaceable
        }
        # What is left was replaced. Delete the links themselves, never their targets.
        foreach ($destination in $staleMoved.Values) {
            $item = Get-Item -Force -LiteralPath $destination -ErrorAction Ignore
            if ($item) { Remove-Entry $item }
        }
        Remove-Tree $staleRoot
    }
    Add-LogLine "Applied revision $($review.Revision)"
    Test-Quickly
}

# Put back what mise did not replace before it failed.
function Restore-File($Moved, [switch]$Replaceable) {
    foreach ($path in $Moved.Keys) {
        if (Get-Item -Force -LiteralPath $path -ErrorAction Ignore) {
            if (-not $Replaceable) { Write-Host "The previous $(Format-Path $path) is in $($Moved[$path])" }
        } else {
            $null = New-Item -ItemType Directory -Force (Split-Path $path)
            Move-Item -LiteralPath $Moved[$path] $path
            Write-Host "Restored $(Format-Path $path)"
            Add-LogLine "Restored $path"
        }
    }
}

function Invoke-Apply {
    Start-Log apply
    $selected = Read-Purpose $config
    $rendered = @(Get-RenderedTarget $config)
    $review = Get-Review $config (Select-Environment $config $selected) $selected $rendered
    Approve-Review $review
    Save-Purpose $selected
    Complete-Apply $review $rendered
}

function Update-Checkout([switch]$Upgrade) {
    $clone = New-UpdateCandidate
    try {
        $revision = Get-Revision $clone
        $selected = Read-Purpose $clone
        $environments = Select-Environment $clone $selected
        $rendered = @(Get-RenderedTarget $clone)
        $review = Get-Review $clone $environments $selected $rendered
        Approve-Review $review -Upgrade:$Upgrade
    } finally {
        Remove-Tree $clone
    }

    if ($revision -ne (Get-Revision $config)) {
        Invoke-Mise (@('-E', $environments, 'bootstrap', '--update') + $stageOnly)
        Add-LogLine "Updated the checkout to $(Get-Revision $config)"
    }
    Save-Purpose $selected
    Complete-Apply $review $rendered -Upgrade:$Upgrade
}

function Install-Checkout {
    Start-Log install
    if (Test-Checkout) { Update-Checkout; return }

    $selected = Read-Purpose $Candidate
    $existing = Get-Item -Force -LiteralPath $config -ErrorAction Ignore
    if ($existing -and $existing.PSIsContainer -and -not (Get-ChildItem -Force -LiteralPath $config)) { $existing = $null }
    $review = Get-Review $Candidate $selected $selected

    if ($existing) {
        $backup = Get-UniquePath "$config.backup-$timestamp"
        Write-Host "The mise configuration in $config is not from this repository."
        Confirm-Change "Move it to ${backup}?" $BackupConfig '-BackupConfig'
    }
    Approve-Review $review

    if ($existing) {
        Move-Item -LiteralPath $config $backup
        Write-Host "Moved the previous configuration to $backup"
        Add-LogLine "Backup: $config moved to $backup"
    }
    try {
        Invoke-Mise (@('-E', $review.Environments, 'bootstrap', '--adopt', $repository, '--save-env') + $stageOnly)
    } catch {
        if ($existing) { Restore-File @{ $config = $backup } }
        throw
    }
    Add-LogLine 'Adopted the repository'
    Save-Purpose $selected
    Complete-Apply $review
}

function Show-Preview {
    $selected = Read-Purpose $config
    Write-Review (Get-Review $config (Select-Environment $config $selected) $selected @(Get-RenderedTarget $config))
    Write-Host ''
    Write-Host 'Nothing was changed. For every step, run: mise bootstrap --dry-run'
}

function Set-Purpose([string]$Selected) {
    if ((Get-SavedPurpose) -ceq $Selected) {
        Write-Host "The purpose is already $Selected. Run dotfiles apply to apply it."
        return
    }
    Start-Log "purpose $Selected"
    $rendered = @(Get-RenderedTarget $config)
    $review = Get-Review $config (Select-Environment $config $Selected) $Selected $rendered
    Write-Review $review
    Write-Host ''
    Write-Host 'Changing the purpose keeps installed applications, your Git identity and signing key.'
    Write-Host 'Review these yourself: ~/.config/git/config.local, and the settings of your SSH and coding agents.'
    Test-Conflict $review.Conflicts 'Nothing was changed.'
    if (-not $Yes -and -not (Read-Confirmation "Save $Selected as the purpose of this machine?")) { Stop-Cancelled }
    Save-Purpose $Selected
    if (-not $Yes) {
        $question = if ($review.Conflicts) { 'Saved. Back up the conflicting files and apply it now?' } else { 'Saved. Apply it now?' }
        $note = 'The purpose is saved but not applied. Run dotfiles apply.'
        if (-not (Read-Confirmation $question $note)) {
            Write-Host $note
            Add-LogLine 'Saved without applying'
            return
        }
    }
    Complete-Apply $review $rendered
}

function Show-Status {
    Set-Environment MISE_AUTO_ENV ''
    $selected = Get-SavedPurpose
    if (-not $selected) { $selected = 'not saved' }
    Write-Heading (Get-Platform)
    Write-Host "Purpose: $selected"
    Write-Host "Configuration: $(Format-Path $config)"
    & $git -C $config --no-optional-locks status --short --branch
    Write-Host ''
    Invoke-Mise 'bootstrap', 'status'
}

# --- Checks

function Write-Check([string]$Result, [string]$Text, [string]$Fix) {
    if ($Result -ceq 'FAILED') {
        $script:failures++
        Add-LogLine "Check failed: $Text"
    }
    if ($Result -ceq 'OK' -and $script:quietChecks) { return }
    Write-Host "$($Result.PadRight(9)) $Text"
    if ($Fix) { Write-Host "          $Fix" }
}

# Uses only what is saved, like a new shell. Returns false if the rest cannot work.
function Test-Configuration {
    $selected = Get-SavedPurpose
    if (-not $selected) {
        Write-Check FAILED 'No single purpose is saved' 'Run: dotfiles purpose personal, or dotfiles purpose work'
        return $false
    }
    Write-Check OK "Purpose: $selected"
    try {
        $missing = Get-MissingLayer $config '' $selected
    } catch {
        Write-Check FAILED 'mise cannot load its configuration' 'Run: mise config ls'
        return $false
    }
    if ($missing) {
        Write-Check FAILED "New shells do not load the $($missing -join ' and ') configuration" "Run: dotfiles apply"
        return $false
    }
    Write-Check OK 'Platform and purpose configuration loaded'
    $true
}

function Test-State {
    try {
        $missing = @((Get-MiseState $config '' 'ls', '--missing').PSObject.Properties | ForEach-Object { $_.Name })
        if ($missing) { Write-Check FAILED "Missing tools: $($missing -join ' ')" 'Run: dotfiles apply' } else { Write-Check OK 'All tools are installed' }
        $differing = @(Get-Entry $config | Where-Object { $_.state -cne 'applied' } | ForEach-Object { $_.target })
        if ($differing) {
            Write-Check FAILED "Managed files differ: $($differing -join ' ')" 'Compare with mise dotfiles diff, then run: dotfiles apply'
        } else {
            Write-Check OK 'Managed files are in place'
        }
    } catch {
        Write-Check FAILED 'mise cannot check the state of this machine' 'Run: dotfiles status'
    }
}

function Get-GitSetting([string[]]$Arguments) { Get-Output $git (@('-C', $userHome, 'config') + $Arguments) -Probe }

function Test-Git {
    $fix = 'in ~/.config/git/config.local'
    if ((Get-GitSetting 'user.name') -and (Get-GitSetting 'user.email')) {
        Write-Check OK 'Git identity is set'
    } else {
        Write-Check OPTIONAL 'No Git identity' "Set user.name and user.email $fix"
    }
    if ((Get-GitSetting '--bool', 'commit.gpgsign') -cne 'true') { return }
    $key = Get-GitSetting '--type=path', 'user.signingkey'
    if (-not $key) {
        Write-Check OPTIONAL 'No Git signing key, but commits are signed by default' "Set user.signingkey $fix"
    } elseif ([IO.Path]::IsPathRooted($key) -and -not (Test-Path -LiteralPath $key)) {
        Write-Check FAILED 'The Git signing key file is missing' "Set user.signingkey $fix"
    } else {
        Write-Check OK 'Git signing key is set'
    }
}

function Test-SearchPath {
    $directories = $env:PATH.Split([IO.Path]::PathSeparator) | ForEach-Object { $_.TrimEnd('/', '\').Replace('\', '/') }
    foreach ($directory in (Join-Path $userHome '.local/bin'), $shims) {
        if ($directory.Replace('\', '/') -in $directories) {
            Write-Check OK "$(Format-Path $directory) is on PATH"
        } else {
            Write-Check OPTIONAL "$(Format-Path $directory) is not on PATH in this shell" 'Open a new shell. If that does not help, run the installer again.'
        }
    }
}

function Test-Ssh {
    $ssh, $add = foreach ($name in 'ssh', 'ssh-add') { Get-Command $name -CommandType Application -ErrorAction Ignore | Select-Object -First 1 }
    if (-not $add) {
        Write-Check FAILED 'The OpenSSH client is missing' 'Add OpenSSH Client under Optional features in Settings.'
        return
    }
    $null = Get-Output $add.Source '-l' -Probe
    if ($LASTEXITCODE -eq 0) {
        Write-Check OK 'The SSH agent holds a key'
        return
    }
    $settings = Get-Output $ssh.Source '-G', 'github.com' -Probe
    foreach ($line in $settings -match '^identityfile ') {
        $file = $line.Substring(13) -replace '^~', $userHome
        if ($windows -and -not ($settings -match '^identityagent .*pipe') -and (Test-Path -LiteralPath $file)) {
            Write-Check OK "SSH key: $(Format-Path $file)"
            return
        }
    }
    if ((Get-SavedPurpose) -ceq 'work') {
        Write-Check FAILED 'No SSH key in the Windows agent' 'Run in a terminal: dotfiles apply. It explains how to start the agent and loads the key.'
    } else {
        Write-Check FAILED 'No SSH key in the agent' 'Unlock Bitwarden Desktop, enable its SSH agent, and disable the OpenSSH Authentication Agent service.'
    }
}

function Test-GitHub {
    $gh = Get-Command gh -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (-not $gh) {
        Write-Check FAILED 'GitHub CLI is missing, or its shim is not on PATH' 'Run dotfiles apply, then open a new shell.'
        return
    }
    $null = Get-Output $gh.Source 'auth', 'status' -Probe
    if ($LASTEXITCODE -eq 0) { Write-Check OK 'GitHub CLI is logged in' } else { Write-Check OPTIONAL 'GitHub CLI is not logged in' 'Run: gh auth login' }
}

# Local checks after a change. They report, but never fail a successful run.
function Test-Quickly {
    $script:quietChecks = $true
    Set-Environment MISE_AUTO_ENV ''
    if (Test-Configuration) { Test-State }
    Test-Git
    Test-SearchPath
    Write-Host 'Done. Run dotfiles doctor to check SSH, GitHub and the rest.'
}

function Test-Machine {
    Set-Environment MISE_AUTO_ENV ''
    Write-Check OK "mise $miseVersion"
    if (Test-Checkout) {
        Write-Check OK 'Checkout of the dotfiles repository'
    } else {
        Write-Check FAILED "$(Format-Path $config) has another origin, so dotfiles update cannot use it" 'Run the dotfiles installer.'
    }
    if (Test-Configuration) { Test-State }
    Test-GitHub
    Test-Git
    Test-Ssh
    Test-SearchPath
    Write-Host ''
    if ($failures) { Stop-Operation "$failures checks failed." }
    Write-Host 'No problems found.'
}

# --- Commands

function Show-Menu {
    $selected = Get-SavedPurpose
    if (-not $selected) { $selected = 'no saved purpose' }
    Write-Heading "Dotfiles: $(Get-Platform), $selected"
    $commands = [ordered]@{
        'Apply the local configuration' = 'apply'
        'Update and apply'              = 'update'
        'Upgrade packages and tools'    = 'upgrade'
        'Preview changes'               = 'preview'
        'Show status'                   = 'status'
        'Check for problems'            = 'doctor'
        'Change the purpose'            = 'purpose'
        'Show the last summary'         = 'logs'
        'Quit'                          = 'quit'
    }
    $choice = $commands[(Read-Choice 'What do you want to do?' @($commands.Keys))]
    $new = if ($choice -ceq 'purpose') { (Read-Choice 'What is this machine for?' 'Personal', 'Work').ToLowerInvariant() }
    Invoke-DotfilesCommand $choice $new
}

function Invoke-DotfilesCommand([string]$Name, [string]$Selected) {
    switch ($Name) {
        '' { Show-Menu }
        'install' { Install-Checkout }
        'apply' { Invoke-Apply }
        'update' { Start-Log update; Update-Checkout }
        'upgrade' { Start-Log upgrade; Update-Checkout -Upgrade }
        'preview' { Show-Preview }
        'status' { Show-Status }
        'doctor' { Test-Machine }
        'purpose' { if ($Selected) { Set-Purpose $Selected } else { Invoke-PurposeHelper $config 'read' } }
        'logs' {
            if (Test-Path -LiteralPath $logPath) { [IO.File]::ReadAllText($logPath).TrimEnd() } else { Write-Host 'No operation has been recorded yet.' }
        }
    }
}

# Reject what is not valid before looking at the machine.
function Test-Option {
    if ($Command -cnotin '', 'install', 'apply', 'update', 'upgrade', 'preview', 'status', 'doctor', 'purpose', 'logs') {
        Stop-Operation "Unknown command '$Command'. See dotfiles -Help." 2
    }
    if ($Argument -and $Command -cne 'purpose') { Stop-Operation "Unexpected argument '$Argument'. See dotfiles -Help." 2 }
    foreach ($value in $Purpose, $Argument) {
        if ($value -and $value -notin $purposes) { Stop-Operation "Unknown purpose '$value': choose personal or work." 2 }
    }
    if ($Purpose -and $Command -cnotin 'install', 'apply', 'update', 'upgrade', 'preview') {
        Stop-Operation "-Purpose does not apply here. Use: dotfiles purpose $Purpose" 2
    }
    if (($BackupConfig -or $Candidate) -and $Command -cne 'install') { Stop-Operation '-BackupConfig is an option of the installer.' 2 }
    if ($Command -ceq 'install' -and -not $Candidate) { Stop-Operation 'Use the installer to install.' 2 }
    if (-not $Yes -and -not $interactive -and ($Argument -or $Command -cin 'install', 'apply', 'update', 'upgrade')) {
        Stop-Operation 'No terminal for questions. Use -Yes to run unattended.' 2
    }
}

# PowerShell takes --help for a command name.
if ($Help -or $Command -cin '--help', 'help' -or (-not $Command -and -not $interactive)) {
    Get-Usage
    exit 0
}

$script:failures = 0
$script:quietChecks = $false
$questionState = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-state-$([Guid]::NewGuid())"
try {
    Push-Location -LiteralPath $userHome
    Test-Option
    # The saved purpose decides, not the environment of the calling shell.
    Set-Environment MISE_ENV ''
    Set-Environment MISE_AUTO_ENV 1

    if ($Command -cne 'logs') {
        $mise = Get-Tool mise
        $git = Get-Tool git
        if (-not $interactive) {
            Set-Environment GIT_TERMINAL_PROMPT 0
            Set-Environment GCM_INTERACTIVE never
            # ssh asks on the console, even without an input.
            $ssh = if ($env:GIT_SSH_COMMAND) { $env:GIT_SSH_COMMAND } else { Get-Output $git 'config', '--global', 'core.sshCommand' -Probe }
            Set-Environment GIT_SSH_COMMAND "$(if ($ssh) { $ssh } else { 'ssh' }) -o BatchMode=yes"
        }
        $miseVersion = "$(Get-Output $mise '--version' -Probe)" -replace '^\D*(\d+\.\d+\.\d+).*$', '$1'
        if ([version]$miseVersion -lt [version]$minimumMise) {
            Stop-Operation "mise $miseVersion is older than $minimumMise. Run the dotfiles installer to update it."
        }
        if ($Command -cne 'install' -and -not (Test-Path -LiteralPath (Join-Path $config 'conf.d/base/purpose.ps1'))) {
            Stop-Operation "$config does not hold these dotfiles, or a version from before this command. Run the dotfiles installer."
        }
        if ($Command -cin 'update', 'upgrade' -and -not (Test-Checkout)) {
            Stop-Operation "$config has another origin. Run the dotfiles installer."
        }
        $script:managed = Test-Checkout
        # Templates can use the answers that mise saved.
        $miseStateHome = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } elseif ($windows) { $stateHome } else { Join-Path $userHome '.local/state' }
        $answers = Join-Path $(if ($env:MISE_STATE_DIR) { $env:MISE_STATE_DIR } else { Join-Path $miseStateHome 'mise' }) 'vars.toml'
        $null = New-Item -ItemType Directory $questionState
        $questionEmpty = Join-Path $questionState 'empty'
        $null = New-Item -ItemType Directory $questionEmpty
        if (Test-Path -LiteralPath $answers) { Copy-Item -LiteralPath $answers $questionState }
        $backups = Get-UniquePath (Join-Path $stateHome "dotfiles/backups/$timestamp")
        Enable-Gum
    }

    Invoke-DotfilesCommand $Command $Argument.ToLowerInvariant()
    $script:exitCode = 0
    Add-LogLine 'Result: completed'
} catch {
    [Console]::Error.WriteLine("dotfiles: $_")
    Add-LogLine "Result: failed. $_"
} finally {
    if (Test-Path -LiteralPath $questionState) { Remove-Item -Recurse -Force -LiteralPath $questionState }
    foreach ($name in $environment.Keys) { Reset-Environment $name }
    Pop-Location
}
exit $script:exitCode
