# Purpose migration tests for PowerShell 5.1 and 7: real mise, temporary homes
# and local Git only. Outside Windows, mise runs the Unix hook of the release.
# Usage: migration.ps1 [name...], with the mise under test on PATH.
param([Parameter(ValueFromRemainingArguments)][string[]]$Name)

$ErrorActionPreference = 'Stop'
$base = Split-Path $PSScriptRoot
$windows = $env:OS -eq 'Windows_NT'
$shell = (Get-Process -Id $PID).Path
$utf8 = New-Object Text.UTF8Encoding $false
$root = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())

function Assert-Equal($Expected, $Actual, $What = 'value') {
    if ("$Expected" -cne "$Actual") { throw "${What}: expected '$Expected', got '$Actual'" }
}

# Run a native command with its error stream in $script:errors.
function Invoke-Native {
    $ErrorActionPreference = 'Continue'
    $command, $arguments = $args
    $output = & $command @arguments 2>&1
    $script:status = $LASTEXITCODE
    $script:errors = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) -join "`n"
    @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] }) -join "`n"
}

function Invoke-Purpose {
    $arguments = @('-NoProfile')
    if ($windows) { $arguments += '-ExecutionPolicy', 'Bypass' }
    Invoke-Native $shell @arguments -File (Join-Path $base 'purpose.ps1') @args
}

function Assert-Rejected([int]$Expected) {
    Assert-Equal '' (Invoke-Purpose @args) "output of $args"
    Assert-Equal $Expected $status "exit status of $args"
}

function Write-Saved([string]$Content) {
    $null = New-Item -ItemType Directory -Force $config
    [IO.File]::WriteAllText($file, $Content, $utf8)
}

function Get-Saved { [IO.File]::ReadAllText($file).Replace("`r`n", "`n") }

function Write-Text([string]$Path, [string]$Content) {
    $null = New-Item -ItemType Directory -Force (Split-Path $Path)
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Invoke-Checked {
    $output = Invoke-Native @args
    if ($status -ne 0) { throw "failed: $args`n$output`n$errors" }
    $output
}

# Publish a release: old (roles), transition or final. A probe module records
# the layers that mise really loaded.
function Publish-Release([string]$Release) {
    $tree = Join-Path $testHome "releases/$Release"
    foreach ($layer in 'base', 'unix', 'windows', 'personal', 'dev-tools') {
        if ($layer -eq 'dev-tools' -and $Release -ne 'old') { continue }
        $suffix = if ($layer -eq 'base') { '' } else { ".$layer" }
        Write-Text "$tree/conf.d/probe/mise$suffix.toml" ("[bootstrap.hooks.final]`n" +
            "run = 'echo $layer >>`"`$HOME/layers`"'`nrun_windows = 'echo $layer>>%USERPROFILE%\layers'`n")
    }
    if ($Release -eq 'old') {
        Copy-Item (Join-Path $PSScriptRoot 'fixtures/pre-migration/*') $tree
    } else {
        Copy-Item -Recurse $base (Join-Path $tree 'conf.d/base')
        Copy-Item (Join-Path $base '../../.gitignore') $tree
        Write-Text "$tree/bin/dotfiles.sh" "#!/bin/sh`n# $Release`n"
        Write-Text "$tree/bin/dotfiles.ps1" "# $Release`n"
    }
    if ($Release -eq 'transition') { Write-Text "$tree/miserc.toml" "auto_env = true`n" }

    if (-not (Test-Path $origin)) { $null = Invoke-Checked git init -q --bare -b main $origin }
    $git = "--git-dir=$origin", "--work-tree=$tree", '-c', 'core.autocrlf=false'
    $null = Invoke-Checked git @git add -A $tree
    $null = Invoke-Checked git @git -c user.name=test -c user.email=test@example.com commit -qm $Release
}

function Invoke-Bootstrap([string[]]$Layers) {
    $log = Join-Path $testHome 'layers'
    if (Test-Path $log) { Remove-Item $log }
    $null = Invoke-Checked mise @args
    $platform = if ($windows) { 'windows' } else { 'unix' }
    Assert-Equal "base $platform $Layers" (@(Get-Content $log | ForEach-Object { $_.Trim() }) -join ' ') 'loaded layers'
}

function Assert-Migrated {
    # mise keeps the space of a removed first entry.
    Assert-Equal "env = [`"personal`"]`nauto_env = true`n" (Get-Saved).Replace('[ ', '[')
    Assert-Equal '' (Invoke-Checked git -C $config status --porcelain) 'git status'
}

$tests = [ordered]@{
    'read prints the saved purpose'                = {
        Write-Saved "env = [`n  `"ci`", # comment`n  `"work`",`n]`n"
        Assert-Equal 'work' (Invoke-Purpose read)
        Assert-Equal 0 $status
    }
    'read rejects missing, ambiguous and invalid'  = {
        Assert-Rejected 3 read
        Write-Saved "env = [`"workstation`"]`n"
        Assert-Rejected 3 read
        Write-Saved "env = [`"personal`", `"work`"]`n"
        Assert-Rejected 4 read
        Write-Saved "env = [`n"
        Assert-Rejected 1 read
        Write-Saved "env = `"personal`"`n"
        Assert-Rejected 1 read
    }
    'select keeps unrelated environments'          = {
        Assert-Equal 'work' (Invoke-Purpose select work)
        Assert-Equal $false (Test-Path $config)
        Write-Saved "env = [`"ci`", `"workstation`", `"dev-tools`", `"ai-tools`", `"personal`", `"lab`"]`n"
        Assert-Equal 'ci,lab,work' (Invoke-Purpose select work)
    }
    'usage errors are rejected'                    = {
        Assert-Rejected 2
        Assert-Rejected 2 read work
        Assert-Rejected 2 select
        Assert-Rejected 2 save home
        Assert-Rejected 2 save personal work
        Assert-Equal $false (Test-Path $config)
    }
    'save migrates roles and keeps other settings' = {
        Write-Saved ("# Machine`nenv = [`n  `"workstation`",`n  `"personal`",`n  `"ci`",`n] # roles`n" +
            "ceiling_paths = [`"/srv`"]`n`n[env_sets]`nlab = [`"env = [`", `"personal`"]`n")
        $null = Invoke-Purpose save personal
        Assert-Equal 0 $status $errors
        Assert-Equal ("# Machine`nenv = [`n  `"ci`", `"personal`",`n] # roles`n" +
            "ceiling_paths = [`"/srv`"]`nauto_env = true`n`n[env_sets]`nlab = [`"env = [`", `"personal`"]`n") (Get-Saved)
        Assert-Equal 'miserc.local.toml' ((Get-ChildItem -Force $config).Name) 'files'
    }
    'save creates the file and repeats unchanged'  = {
        $null = Invoke-Purpose save work
        Assert-Equal 0 $status $errors
        Assert-Equal "env = [`"work`"]`nauto_env = true`n" (Get-Saved)
        $old = [datetime]'2000-01-01'
        (Get-Item $file).LastWriteTime = $old
        $null = Invoke-Purpose save work
        Assert-Equal $old (Get-Item $file).LastWriteTime
    }
    'save resolves an ambiguous purpose'           = {
        Write-Saved "auto_env = false`nenv = [`"personal`", `"work`"]`n"
        $null = Invoke-Purpose save work
        Assert-Equal "auto_env = true`nenv = [`"work`"]`n" (Get-Saved)
    }
    'save leaves a file it cannot edit alone'      = {
        foreach ($content in "env = [`n", "env = [`"{{ env.USER }}`"]`n") {
            Write-Saved $content
            Assert-Rejected 1 save work
            Assert-Equal $content (Get-Saved)
        }
        Assert-Equal 'miserc.local.toml' ((Get-ChildItem -Force $config).Name) 'files'
    }
    'custom config locations are used'             = {
        Remove-Item env:MISE_CONFIG_DIR -ErrorAction Ignore
        $env:XDG_CONFIG_HOME = Join-Path $testHome 'xdg dir'
        $null = Invoke-Purpose save work
        Assert-Equal 'work' (Invoke-Purpose read)
        Assert-Equal $true (Test-Path (Join-Path $env:XDG_CONFIG_HOME 'mise/miserc.local.toml'))
        $env:MISE_CONFIG_DIR = Join-Path $testHome 'mise dir'
        Assert-Rejected 3 read
    }
    'updates migrate the saved roles'              = {
        Publish-Release old
        Invoke-Bootstrap 'dev-tools', 'personal' -E 'workstation,personal' bootstrap --adopt $origin --save-env --yes
        foreach ($release in 'transition', 'final') {
            Publish-Release $release
            Invoke-Bootstrap 'personal' bootstrap --update --yes
            Assert-Migrated
            $cli = if ($windows) { 'dotfiles.ps1' } else { 'dotfiles' }
            Assert-Equal "# $release" @(Get-Content (Join-Path $testHome ".local/bin/$cli"))[-1]
        }
        Invoke-Bootstrap 'personal' bootstrap --yes
        Assert-Migrated
    }
    'skipping the transition stops and recovers'   = {
        Publish-Release old
        Invoke-Bootstrap 'dev-tools', 'personal' -E 'workstation,personal' bootstrap --adopt $origin --save-env --yes
        Publish-Release final
        $null = Invoke-Native mise bootstrap --update --yes
        if ($status -eq 0) { throw 'bootstrapped without platform files' }
        Assert-Equal $true ($errors -match 'dotfiles installer') 'recovery step'
        $null = Invoke-Purpose save (Invoke-Purpose read)
        Invoke-Bootstrap 'personal' bootstrap --yes
        Assert-Migrated
    }
}

$caller = @{}
Get-ChildItem env: | ForEach-Object { $caller[$_.Name] = $_.Value }
$failed = 0
try {
    Remove-Item env:MISE_*, env:__MISE_*, env:XDG_*, env:GIT_*
    $env:GIT_CONFIG_NOSYSTEM = 1
    foreach ($test in $tests.Keys) {
        if ($Name -and $test -notin $Name) { continue }
        $testHome = Join-Path $root ($test -replace '\W', '-')
        $config = Join-Path $testHome '.config/mise'
        $file = Join-Path $config 'miserc.local.toml'
        $origin = Join-Path $testHome 'origin.git'
        $null = New-Item -ItemType Directory $testHome
        $env:HOME = $env:USERPROFILE = $env:MISE_TILDE_HOME = $testHome
        $env:APPDATA = $env:LOCALAPPDATA = Join-Path $testHome 'AppData'
        $env:MISE_CONFIG_DIR = $config
        $env:MISE_DATA_DIR = Join-Path $testHome 'AppData/mise'
        $env:MISE_STATE_DIR = Join-Path $testHome '.cache/mise-state'
        $env:MISE_CACHE_DIR = Join-Path $testHome '.cache/mise'
        Remove-Item env:XDG_CONFIG_HOME -ErrorAction Ignore
        Push-Location $testHome
        try {
            & $tests[$test]
            Write-Output "ok   $test"
        } catch {
            Write-Output "FAIL $test" "    $_"
            $failed = 1
        } finally {
            Pop-Location
        }
    }
} finally {
    Get-ChildItem env: | Where-Object { -not $caller.ContainsKey($_.Name) } | Remove-Item
    foreach ($variable in $caller.Keys) { Set-Item "env:$variable" $caller[$variable] }
    if (Test-Path $root) { Remove-Item -Recurse -Force $root }
}
exit $failed
