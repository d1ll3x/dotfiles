# The saved machine purpose, in the global miserc.local.toml.
#
#   purpose.ps1 read              print the saved purpose
#   purpose.ps1 select <purpose>  print the environments to pass to mise -E
#   purpose.ps1 save <purpose>    save them, with platform discovery enabled
#
# Exits 2 on usage errors, 3 without a saved purpose, 4 if both are saved and
# 1 on any other failure. Never prompts. Run it with -File, in its own process:
# it changes the environment. Keep in step with purpose.sh.
$ErrorActionPreference = 'Stop'
$purposes = 'personal', 'work'
# Legacy roles are part of the platform defaults now.
$roles = 'workstation', 'dev-tools', 'ai-tools'
$utf8 = New-Object Text.UTF8Encoding $false

function Exit-WithError([int]$Status, [string]$Message) {
    [Console]::Error.WriteLine("purpose: $Message")
    exit $Status
}

# Windows PowerShell turns redirected native errors into exceptions under Stop.
function Invoke-MiseConfig {
    $ErrorActionPreference = 'Continue'
    & mise config @args 2>$null
}

function Get-Environment([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $null = Invoke-MiseConfig get --file $Path
    if ($LASTEXITCODE -ne 0) { Exit-WithError 1 "cannot read $Path" }
    $list = "$(Invoke-MiseConfig get --file $Path env)"
    if ($LASTEXITCODE -ne 0) { return }
    if ($list -notmatch '^\[(.*)\]$') { Exit-WithError 1 "env is not a list in $Path" }
    if (-not $Matches[1]) { return }
    foreach ($name in $Matches[1].Split(',')) {
        $name = $name.Trim().Trim('"')
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') {
            Exit-WithError 1 "unsupported environment $name in $Path"
        }
        $name
    }
}

function Read-Purpose([string]$Path, [switch]$Optional) {
    $saved = @(Get-Environment $Path | Where-Object { $_ -cin $purposes } | Select-Object -Unique)
    if ($Optional -and $saved.Count -ne 1) { return }
    switch ($saved.Count) {
        0 { Exit-WithError 3 "no saved purpose in $Path" }
        1 { $saved[0] }
        2 { Exit-WithError 4 "both personal and work are saved in $Path" }
    }
}

function Select-Environment([string]$Path, [string]$Purpose) {
    (@(Get-Environment $Path | Where-Object { $_ -cnotin $purposes + $roles }) + $Purpose) -join ','
}

# mise only edits files that are valid as mise.toml, where env must be a table.
# Edit a copy in which the top-level env has another name.
function Rename-Key([string]$Path, [string]$From, [string]$To) {
    $text = [IO.File]::ReadAllText($Path)
    $table = [regex]::Match($text, '(?m)^[ \t]*\[')
    $end = if ($table.Success) { $table.Index } else { $text.Length }
    $key = [regex]"(?m)^([ \t]*)[`"']?$From[`"']?(?=[ \t]*=)"
    [IO.File]::WriteAllText($Path, $key.Replace($text.Substring(0, $end), "`$1$To", 1) + $text.Substring($end), $utf8)
}

function Edit-Copy([string]$Path) {
    Invoke-MiseConfig set --file $Path @args
    if ($LASTEXITCODE -ne 0) { throw "mise config set $args failed" }
}

function Save-Purpose([string]$Path, [string]$Purpose) {
    $expected = Select-Environment $Path $Purpose
    if ((@(Get-Environment $Path) -join ',') -ceq $expected -and
        "$(Invoke-MiseConfig get --file $Path auto_env)" -ceq 'true') { return }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Ignore
    if ($item -and $item.LinkType -eq 'SymbolicLink') {
        # A relative target starts from the directory of the link.
        $Path = [IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path $Path), "$($item.Target)"))
    }
    $directory = Split-Path $Path
    # Same filesystem, so that the final rename is atomic.
    $work = Join-Path $directory ('.purpose.' + [IO.Path]::GetRandomFileName())
    $null = New-Item -ItemType Directory -Force $work
    try {
        $copy = Join-Path $work 'miserc.local.toml'
        if (Test-Path -LiteralPath $Path) { Copy-Item -LiteralPath $Path $copy } else { [IO.File]::WriteAllText($copy, '') }
        $env:MISE_TRUSTED_CONFIG_PATHS = $work

        Rename-Key $copy env dotfiles_env
        foreach ($name in $roles + $purposes) { Edit-Copy $copy --remove dotfiles_env $name }
        Edit-Copy $copy --append dotfiles_env $Purpose
        Edit-Copy $copy --type bool auto_env true
        Rename-Key $copy dotfiles_env env

        if ((@(Get-Environment $copy) -join ',') -cne $expected) { throw "cannot edit env in $Path" }
        if (Test-Path -LiteralPath $Path) {
            [IO.File]::Replace($copy, $Path, [NullString]::Value)
        } else {
            [IO.File]::Move($copy, $Path)
        }
    } finally {
        Remove-Item -Recurse -Force -LiteralPath $work
    }
}

$command, $purpose = $args
$valid = switch -CaseSensitive ($command) {
    'read' { $args.Count -eq 1 }
    'migrate' { $args.Count -eq 3 }
    { $_ -cin 'select', 'save' } { $args.Count -eq 2 -and $purpose -cin $purposes }
}
if (-not $valid) {
    Exit-WithError 2 'usage: purpose.ps1 read | select personal|work | save personal|work'
}

$configDir = $env:MISE_CONFIG_DIR
if ($command -eq 'migrate') {
    $configDir = $args[1]
    $env:PATH = (Split-Path $args[2]) + [IO.Path]::PathSeparator + $env:PATH
}
if (-not $configDir) {
    $configHome = $env:XDG_CONFIG_HOME
    if (-not $configHome) {
        $userHome = if ($env:OS -eq 'Windows_NT') { $env:USERPROFILE } else { $env:HOME }
        $configHome = Join-Path $userHome '.config'
    }
    $configDir = Join-Path $configHome 'mise'
}
$file = Join-Path $configDir 'miserc.local.toml'

# No config: it can select both purposes, which fails every other command.
Remove-Item env:MISE_ENV -ErrorAction Ignore
$env:MISE_NO_CONFIG = 1

try {
    $null = Get-Command mise
    switch ($command) {
        'read' { Read-Purpose $file }
        'migrate' {
            $saved = Read-Purpose $file -Optional
            if ($saved) { Save-Purpose $file $saved }
            else { Write-Warning 'Save a purpose with dotfiles purpose personal or work.' }
        }
        'select' { Select-Environment $file $purpose }
        'save' { Save-Purpose $file $purpose }
    }
} catch {
    Exit-WithError 1 $_
}
exit 0
