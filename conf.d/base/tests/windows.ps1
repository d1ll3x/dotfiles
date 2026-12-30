# Installer and CLI tests for PowerShell 5.1 and 7: real mise and purpose
# helper, temporary homes, local Git origins, and stubs for everything else.
# Usage: windows.ps1 [name...], with the mise under test on PATH.
param([Parameter(ValueFromRemainingArguments)][string[]]$Name)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$windows = $env:OS -eq 'Windows_NT'
$shell = (Get-Process -Id $PID).Path
$realGit = (Get-Command git -CommandType Application)[0].Source
$realMise = (Get-Command mise -CommandType Application)[0].Source
$utf8 = New-Object Text.UTF8Encoding $false
$root = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())

function Assert-Equal($Expected, $Actual, $What = 'value') {
    if ("$Expected" -cne "$Actual") { throw "${What}: expected '$Expected', got '$Actual'" }
}

function Assert-Match([string]$Pattern, [string]$Actual, $What = 'output') {
    if ($Actual -notmatch $Pattern) { throw "${What}: '$Pattern' not found in:`n$Actual" }
}

function Assert-Status([int]$Expected) {
    if ($status -ne $Expected) { throw "expected exit status $Expected, got ${status}:`n$text" }
}

# Run a native command without a terminal; both streams go to $script:text.
function Invoke-Native {
    $ErrorActionPreference = 'Continue'
    $command, $arguments = $args
    $script:text = @($null | & $command @arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $script:status = $LASTEXITCODE
}

function Invoke-Checked {
    Invoke-Native @args
    if ($status -ne 0) { throw "failed: $args`n$text" }
    $text
}

function Invoke-Script([string]$Script) {
    $arguments = @('-NoProfile')
    if ($windows) { $arguments += '-ExecutionPolicy', 'Bypass' }
    Invoke-Native $shell @arguments -File $Script @args
}

function Install-Dotfiles { Invoke-Script (Join-Path $repository 'bin/install.ps1') @args }
function Invoke-Dotfiles { Invoke-Script (Join-Path $repository 'bin/dotfiles.ps1') @args }

# Type each answer when a prompt appears. PowerShell also asks the terminal for
# the cursor position, and waits long for a reply that script(1) never gives.
$terminal = @'
import os, pty, re, sys
answers = sys.argv[1].split(",")
pid, tty = pty.fork()
if pid == 0:
    os.execv(sys.argv[2], sys.argv[2:])
seen = b""
while True:
    try:
        data = os.read(tty, 4096)
    except OSError:
        break
    if not data:
        break
    sys.stdout.buffer.write(data)
    for _ in range(data.count(b"\x1b[6n")):
        os.write(tty, b"\x1b[1;1R")
    seen += data
    prompt = re.search(rb"\[(y/N|1-\d)\]: ", seen)
    if prompt and answers:
        seen = seen[prompt.end():]
        os.write(tty, answers.pop(0).encode() + b"\n")
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
'@

function Invoke-Terminal([string]$Answers, [string]$Script) {
    Invoke-Native python3 -c $terminal $Answers $shell -NoProfile -File "$repository/bin/$Script" @args
}

function Get-Text([string]$Path) { [IO.File]::ReadAllText((Join-Path $testHome $Path)).Replace("`r`n", "`n") }
function Test-Home([string]$Path) { $null -ne (Get-Item -Force (Join-Path $testHome $Path) -ErrorAction Ignore) }

function Write-Text([string]$Path, [string]$Content) {
    if (-not [IO.Path]::IsPathRooted($Path)) { $Path = Join-Path $testHome $Path }
    $null = New-Item -ItemType Directory -Force (Split-Path $Path)
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

# A command that records its arguments, then runs an optional shell line.
function Set-Stub([string]$Command, [string]$Unix = '', [string]$Batch = '') {
    if ($windows) {
        Write-Text "stubs/$Command.cmd" "@echo off`r`necho $Command %*>>`"$testHome\calls`"`r`n$Batch`r`n"
    } else {
        Write-Text "stubs/$Command" "#!/bin/sh`necho `"$Command `$*`" >>'$testHome/calls'`n$Unix`n"
        $null = Invoke-Checked chmod +x "$testHome/stubs/$Command"
    }
}

# The real mise, except that it fails when its arguments contain $Argument.
function Set-FailingMise([string]$Argument) {
    Set-Stub mise "case `"`$*`" in *'$Argument'*) exit 9 ;; esac`nexec '$realMise' `"`$@`"" (
        "echo %* | findstr /C:`"$Argument`" >nul && exit /b 9`r`n`"$realMise`" %*")
}

# A mise that reports an old version until something changes the file "version".
function Set-OldMise([string]$Directory = 'stubs') {
    Write-Text version '2025.1.0'
    Write-Text "$Directory/mise" ("#!/bin/sh`ncase `"`$1`" in`n--version) cat '$testHome/version' ;;`n" +
        "self-update) echo 2026.12.21 >'$testHome/version' ;;`n*) exec '$realMise' `"`$@`" ;;`nesac`n")
    $null = Invoke-Checked chmod +x "$testHome/$Directory/mise"
}

# Not a link: removing one with Remove-Item -Force can change its target.
function Set-Wrapper([string]$Path, [string]$Target) {
    Write-Text $Path "#!/bin/sh`nexec '$Target' `"`$@`"`n"
    $null = Invoke-Checked /bin/chmod +x (Join-Path $testHome $Path)
}

# A PATH with what mise and its hooks need, but without Git and mise.
function Hide-Tools {
    foreach ($name in 'sh', 'bash', 'env', 'cat', 'chmod', 'cp', 'mkdir', 'mktemp', 'mv', 'rm', 'readlink', 'dirname', 'uname',
        'awk', 'grep', 'paste', 'sed', 'sort', 'tr') { Set-Wrapper "tools/$name" (Get-Command $name -CommandType Application)[0].Source }
    $env:PATH = "$testHome/stubs:$testHome/tools"
}

function Get-Calls { if (Test-Home calls) { Get-Text calls } }

# The release tree: the real base module and CLI, and one of each deployment mode.
$module = @'
[dotfiles."~/copy"]
source = "copy"
mode = "copy"

[dotfiles."~/link"]
source = "link"
mode = "symlink"

[dotfiles."~/.config/app/"]
source = "app/"
mode = "symlink-each"
manifest = "git"
exclude = ["mise*.toml", "plugin/skip"]

[dotfiles."~/rendered"]
source = "rendered.tmpl"
mode = "template"

[dotfiles."~/identity"]
source = "rendered.tmpl"
mode = "template"
create_if_missing = true

[bootstrap.hooks.final]
run = "echo {{ mise_env | join(sep=',') }} >>$HOME/applied"
run_windows = "echo {{ mise_env | join(sep=',') }}>>%USERPROFILE%\\applied"
'@

function Publish-Release([string]$Message = 'release') {
    $null = Invoke-Checked $realGit -C $release add -A
    $null = Invoke-Checked $realGit -C $release -c user.name=test -c user.email=test@example.com commit -qm $Message
}

function New-Release {
    foreach ($file in 'install.ps1', 'dotfiles.ps1') {
        if (Test-Path "$repository/bin/$file") { Write-Text "$release/bin/$file" ([IO.File]::ReadAllText("$repository/bin/$file")) }
    }
    Write-Text "$release/bin/dotfiles.sh" "#!/bin/sh`n"
    Write-Text "$release/.gitignore" "/miserc.local.toml`n"
    $null = New-Item -ItemType Directory "$release/conf.d/base"
    Copy-Item "$repository/conf.d/base/*.*" "$release/conf.d/base"
    Write-Text "$release/conf.d/files/mise.toml" $module
    foreach ($file in 'copy', 'link', 'app/one', 'app/sub/two', 'app/plugin/skip', 'app/mise.toml') {
        Write-Text "$release/conf.d/files/$file" "$file v1`n"
    }
    Write-Text "$release/conf.d/files/rendered.tmpl" "{{ mise_env | join(sep=',') }}`n"
    $null = Invoke-Checked $realGit init -q -b main $release
    Publish-Release
}

# A machine as the installer leaves it, but set up by mise alone.
function New-Machine {
    $env:MISE_AUTO_ENV = 1
    $null = Invoke-Checked $realMise -E personal bootstrap --adopt $release --save-env --yes
    Remove-Item env:MISE_AUTO_ENV
    Write-Text .config/mise/miserc.local.toml "env = [`"personal`"]`nauto_env = true`n"
}

# Every file and its content, except what mise and Git keep for themselves.
function Get-Snapshot {
    @(Get-ChildItem -Recurse -Force $testHome -File | Where-Object FullName -NotMatch '[\\/](\.git|\.cache|stubs|release)[\\/]|[\\/]calls$|watch\.lock$' |
            ForEach-Object { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" }) -join "`n"
}

# The newest backup directory of the CLI.
function Get-Backup {
    Join-Path 'AppData/dotfiles/backups' (Get-ChildItem (Join-Path $testHome 'AppData/dotfiles/backups') | Sort-Object Name | Select-Object -Last 1).Name
}

$tests = [ordered]@{
    'install adopts into an empty home' = {
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        Assert-Equal "copy v1`n" (Get-Text copy)
        Assert-Equal "app/sub/two v1`n" (Get-Text .config/app/sub/two)
        Assert-Match '(^|,)personal\s*$' (Get-Text applied) 'applied environments'
        Assert-Match 'auto_env = true' (Get-Text .config/mise/miserc.local.toml)
        Assert-Equal '' (Invoke-Checked $realGit -C $config status --porcelain) 'git status'
    }
    'install refuses missing choices before changes' = {
        foreach ($case in @{ options = @(); hint = '-Yes' }, @{ options = @('-Yes'); hint = '-Purpose' },
            @{ options = '-Yes', '-Purpose', 'home'; hint = 'Personal or Work' }) {
            $options = $case.options
            Install-Dotfiles @options
            Assert-Status 2
            Assert-Match $case.hint $text
        }
        Assert-Equal $false (Test-Home .config) 'config created'
        Assert-Equal '' (Get-Calls) 'external calls'
        New-Machine
        Install-Dotfiles -Yes
        Assert-Status 2
        Assert-Match '-Purpose' $text
    }
    'install keeps an unrelated configuration' = {
        Write-Text .config/mise/config.toml "[env]`nMINE = `"1`"`n"
        Install-Dotfiles -Purpose Work -Yes
        Assert-Status 1
        Assert-Match '\.config[\\/]mise\b' $text
        Assert-Match '-BackupConfig' $text
        Assert-Equal 'config.toml' (Get-ChildItem -Force $config).Name 'files'

        Install-Dotfiles -Purpose Work -Yes -BackupConfig
        Assert-Status 0
        $backup = @(Get-ChildItem -Force (Split-Path $config) -Filter 'mise.backup-*')
        Assert-Equal 1 $backup.Count 'backups'
        Assert-Match $backup[0].Name $text
        Assert-Match 'MINE' ([IO.File]::ReadAllText((Join-Path $backup[0].FullName 'config.toml')))
        Assert-Equal "copy v1`n" (Get-Text copy)
    }
    'install restores the configuration when adoption fails' = {
        Write-Text .config/mise/config.toml "[env]`nMINE = `"1`"`n"
        Set-FailingMise --adopt
        Install-Dotfiles -Purpose Work -Yes -BackupConfig
        Assert-Status 9
        Assert-Match 'MINE' (Get-Text .config/mise/config.toml)
    }
    'install does not adopt over a different checkout' = {
        $null = Invoke-Checked $realGit clone -q $release $config
        $null = Invoke-Checked $realGit -C $config remote set-url origin https://github.com/someone/else.git
        Install-Dotfiles -Purpose Work -Yes
        Assert-Status 1
        Assert-Match '-BackupConfig' $text
        Assert-Equal $false (Test-Home copy) 'deployed'
    }
    'install preserves conflicting files' = {
        foreach ($file in 'copy', 'link', 'rendered', 'identity', '.config/app/one', '.config/app/plugin/skip', '.config/app/other') {
            Write-Text $file "mine: $file`n"
        }
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match '-ForceDotfiles' $text
        foreach ($file in 'copy', 'link', 'rendered', '\.config[\\/]app[\\/]one') { Assert-Match "(?m)~[\\/]$file\s*`$" $text }
        foreach ($file in 'identity', 'skip', 'other') {
            if ($text -match "(?m)$file\s*`$") { throw "reported a conflict for $file" }
        }
        Assert-Equal $false (Test-Home .config/mise) 'adopted'
        Assert-Equal "mine: copy`n" (Get-Text copy)

        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        Assert-Status 0
        Assert-Match 'dotfiles[\\/]backups' $text
        foreach ($file in 'copy', 'link', 'rendered', '.config/app/one') {
            Assert-Equal "mine: $file`n" (Get-Text (Join-Path (Get-Backup) $file)) "backup of $file"
        }
        Assert-Equal "copy v1`n" (Get-Text copy)
        Assert-Equal "link v1`n" (Get-Text link)
        Assert-Equal "app/one v1`n" (Get-Text .config/app/one)
        foreach ($file in 'identity', '.config/app/plugin/skip', '.config/app/other') {
            Assert-Equal "mine: $file`n" (Get-Text $file) $file
        }
    }
    'content tracked elsewhere is still a conflict' = {
        # The contents happen to match a different file in the incoming Git tree.
        Write-Text copy "link v1`n"
        Write-Text .config/app/one "copy v1`n"
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match '-ForceDotfiles' $text
        Assert-Equal "link v1`n" (Get-Text copy)
        Assert-Equal "copy v1`n" (Get-Text .config/app/one)
        Assert-Equal $false (Test-Home .config/mise) 'adopted'
    }
    'review includes local targets' = {
        New-Machine
        Write-Text .config/mise/conf.d/local/mise.toml '[dotfiles."~/unexpected"]
source = "data"
mode = "copy"
'
        Write-Text .config/mise/conf.d/local/data "new"
        Invoke-Dotfiles update -Yes
        Assert-Status 0
        $reviewSection = ($text -split 'mise bootstrap:')[0]
        Assert-Match '(?s)Review:.*~[\\/]unexpected' $reviewSection 'review section'
        Assert-Equal new (Get-Text unexpected)

        # Also with incoming commits, and without asking again for the same changes.
        Remove-Item $testHome/unexpected
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        Invoke-Dotfiles update -Yes
        Assert-Status 0
        Assert-Match '(?s)Review:.*~[\\/]unexpected' ($text -split 'mise bootstrap:')[0] 'review section'
        Assert-Equal 1 ([regex]::Matches($text, 'Review:').Count) 'reviews'
    }
    'a target that appears during the update is reviewed again' = {
        New-Machine
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        Write-Text local/mise.toml "[dotfiles.`"~/late`"]`nsource = `"data`"`nmode = `"copy`"`n"
        Write-Text local/data "late`n"
        Set-Stub mise "case `"`$*`" in *--update*) cp -R '$testHome/local' '$config/conf.d/local' ;; esac`nexec '$realMise' `"`$@`"" (
            "echo %* | findstr /C:`"--update`" >nul && xcopy /e /i /q `"$testHome\local`" `"$config\conf.d\local`" >nul`r`n`"$realMise`" %*")
        Invoke-Dotfiles update -Yes
        Assert-Status 0
        Assert-Match '(?s)configuration changed.*Review:.*~[\\/]late\s.*bootstrap: dotfiles' $text
        Assert-Equal "late`n" (Get-Text late)
    }
    'update copies links in the checkout as links' = {
        if ($windows) { Write-Output '     not on Windows: needs symlink privilege'; return }
        New-Machine
        Write-Text outside/file "mine`n"
        $null = Invoke-Checked chmod 400 $testHome/outside/file
        $null = New-Item -ItemType SymbolicLink -Path $config/outside -Target $testHome/outside
        $null = New-Item -ItemType SymbolicLink -Path $config/dangling -Target missing
        $null = New-Item -ItemType SymbolicLink -Path $config/file -Target $testHome/outside/file
        $null = New-Item -ItemType Directory "$testHome/tmp"
        # Keeps what the update copy looks like when mise first reads it.
        Set-Stub mise "case `"`$MISE_CONFIG_DIR`" in '$testHome'/tmp/*) ls -l `"`$MISE_CONFIG_DIR`" >>'$testHome/copied' ;; esac`nexec '$realMise' `"`$@`""
        $temporary = $env:TMPDIR
        $env:TMPDIR = "$testHome/tmp"
        try { Invoke-Dotfiles update -Yes } finally { Set-Item env:TMPDIR "$temporary" }
        Assert-Status 0
        foreach ($link in 'outside', 'dangling', 'file') { Assert-Match "$link -> " (Get-Text copied) 'update copy' }
        Assert-Equal "mine`n" (Get-Text outside/file)
        Assert-Equal 400 (Invoke-Checked stat -c %a $testHome/outside/file) 'mode of a linked file'
        Assert-Equal 0 @(Get-ChildItem -Force "$testHome/tmp" -Filter 'dotfiles-*').Count 'temporary copies'
    }
    'install backs up a file that equals an earlier version' = {
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Write-Text "$release/conf.d/files/link" "link v2`n"
        Publish-Release
        foreach ($file in 'copy', 'link') { Write-Text $file "$file v1`n" }
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        Assert-Status 0
        foreach ($file in 'copy', 'link') {
            Assert-Equal "$file v2`n" (Get-Text $file)
            Assert-Equal "$file v1`n" (Get-Text (Join-Path (Get-Backup) $file)) "backup of $file"
        }
    }
    'review rejects parent traversal' = {
        New-Machine
        Write-Text .config/mise/conf.d/local/mise.toml '[dotfiles."~/../notes"]
source = "data"
mode = "copy"
'
        Write-Text .config/mise/conf.d/local/data "new"
        Invoke-Dotfiles preview
        Assert-Status 1
        Assert-Match 'outside' $text
    }
    'symlinked parent on copy is a conflict' = {
        if ($windows) { Write-Output '     not on Windows: needs symlink privilege'; return }
        New-Machine
        $null = New-Item -ItemType Directory "$testHome/elsewhere"
        $null = New-Item -ItemType SymbolicLink -Path "$testHome/redirect" -Target "$testHome/elsewhere"
        Write-Text .config/mise/conf.d/local/mise.toml '[dotfiles."~/redirect/notes"]
source = "data"
mode = "copy"
'
        Write-Text .config/mise/conf.d/local/data "new"
        Invoke-Dotfiles apply -Yes
        Assert-Status 1
        Assert-Match '~[\\/]redirect' $text
        Assert-Equal $false (Test-Home elsewhere/notes) 'wrote through a link'
        Invoke-Dotfiles apply -Yes -ForceDotfiles
        Assert-Status 0
        Assert-Equal new (Get-Text redirect/notes)
        Assert-Equal $false (Test-Home elsewhere/notes) 'wrote through a link'
    }
    'failed apply restores stale files and protects the log' = {
        New-Machine
        Remove-Item "$testHome/link"
        Write-Text link "link v1`n"
        Write-Text .config/mise/conf.d/files/link "link v2`n"
        Write-Text notes "notes"
        if (-not $windows) {
            $null = New-Item -ItemType Directory -Force "$testHome/AppData/dotfiles"
            $null = New-Item -ItemType SymbolicLink -Path "$testHome/AppData/dotfiles/last-run.log" -Target "$testHome/notes"
        }
        Write-Text .config/mise/conf.d/local/mise.toml '[bootstrap.hooks.pre-dotfiles]
run = "exit 7"
run_windows = "exit 7"
'
        Invoke-Dotfiles apply -Yes
        Assert-Status 1
        Assert-Equal "link v1`n" (Get-Text link)
        Assert-Equal notes (Get-Text notes)
        Assert-Equal 0 @(Get-ChildItem -Force "$testHome/AppData/dotfiles" -Filter 'stale-*' -ErrorAction Ignore).Count 'stale dir left behind'

        Remove-Item -Recurse $config/conf.d/local
        Invoke-Dotfiles apply -Yes
        Assert-Status 0
        Assert-Equal "link v2`n" (Get-Text link)
        Assert-Equal 0 @(Get-ChildItem -Force "$testHome/AppData/dotfiles" -Filter 'stale-*').Count 'stale directories'
        Assert-Equal $false (Test-Home AppData/dotfiles/backups) 'backups'
    }
    'install preserves blocking parents and links' = {
        Write-Text elsewhere/two "mine`n"
        Write-Text .config/app/plugin "a file`n"
        if (-not $windows) {
            $null = New-Item -ItemType SymbolicLink -Path $testHome/.config/app/sub -Target $testHome/elsewhere
            $null = New-Item -ItemType SymbolicLink -Path $testHome/copy -Target $testHome/elsewhere/two
            $null = New-Item -ItemType SymbolicLink -Path $testHome/link -Target $testHome/missing
        }
        Write-Text "$release/conf.d/files/app/plugin/on" "on`n"
        Publish-Release
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        Assert-Status 0
        Assert-Equal "a file`n" (Get-Text (Join-Path (Get-Backup) .config/app/plugin))
        Assert-Equal "on`n" (Get-Text .config/app/plugin/on)
        Assert-Equal "app/sub/two v1`n" (Get-Text .config/app/sub/two)
        Assert-Equal "mine`n" (Get-Text elsewhere/two) 'file behind a link'
        if (-not $windows) {
            foreach ($file in 'copy', '.config/app/sub', 'link') {
                Assert-Equal 'SymbolicLink' (Get-Item (Join-Path (Join-Path $testHome (Get-Backup)) $file)).LinkType "backup of $file"
            }
        }
    }
    'install repeats without changes' = {
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        $before = Get-ChildItem -Force $testHome, "$testHome/.config/app", "$testHome/.config/mise" -File | ForEach-Object { "$_ $($_.LastWriteTimeUtc.Ticks)" }
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        $after = Get-ChildItem -Force $testHome, "$testHome/.config/app", "$testHome/.config/mise" -File | ForEach-Object { "$_ $($_.LastWriteTimeUtc.Ticks)" }
        Assert-Equal ($before -notmatch 'applied |calls ') ($after -notmatch 'applied |calls ') 'files'
        Assert-Equal $false (Test-Home AppData/dotfiles/backups) 'backups'
    }
    'install recognises GitHub addresses of the repository' = {
        Remove-Item env:DOTFILES_REPO
        Write-Text gitconfig ("[url `"$($release.Replace('\', '/'))`"]`n" +
            "insteadOf = https://github.com/d1ll3x/dotfiles.git`ninsteadOf = git@github.com:D1ll3x/dotfiles`n")
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        $null = Invoke-Checked $realGit -C $config remote set-url origin git@github.com:D1ll3x/dotfiles
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        $null = Invoke-Checked $realGit -C $config remote set-url origin git@github.com:d1ll3x/dotfiles-old
        Install-Dotfiles -Yes -Purpose Personal
        Assert-Status 1
        Assert-Match '-BackupConfig' $text
    }
    'install migrates a checkout from before the CLI' = {
        foreach ($path in "$release/bin", "$release/conf.d/base") { Move-Item $path $testHome }
        Copy-Item "$PSScriptRoot/fixtures/pre-migration/*" $release
        Publish-Release old
        $null = Invoke-Checked $realMise -E 'workstation,personal' bootstrap --adopt $release --save-env --yes
        Move-Item $testHome/bin, $testHome/base $release
        Move-Item $release/base $release/conf.d/base
        Remove-Item $release/config.toml, $release/miserc.toml
        Publish-Release new
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        Assert-Match '(?m),personal$|^personal$' (Get-Text rendered)
        if ((Get-Text .config/mise/miserc.local.toml) -match 'workstation') { throw 'kept the legacy role' }
        Assert-Match 'auto_env = true' (Get-Text .config/mise/miserc.local.toml)
    }
    'update applies the incoming revision' = {
        New-Machine
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Write-Text "$release/conf.d/files/app/three" "three`n"
        Write-Text "$release/conf.d/files/rendered.tmpl" "new {{ mise_env | join(sep=',') }}`n"
        Publish-Release
        # What mise deploys on Windows, where it cannot link: a copy of version 1.
        Remove-Item $testHome/.config/app/one, $testHome/link
        Write-Text .config/app/one "app/one v1`n"
        Write-Text link "link v1`n"
        Write-Text "$release/conf.d/files/app/one" "app/one v2`n"
        Publish-Release
        Write-Text .config/mise/conf.d/files/local.txt "untracked`n"
        [IO.File]::AppendAllText("$config/conf.d/files/mise.toml", "# local`n")

        Invoke-Dotfiles update -Yes
        Assert-Status 0
        Assert-Equal "copy v2`n" (Get-Text copy)
        Assert-Equal "three`n" (Get-Text .config/app/three)
        Assert-Equal "app/one v2`n" (Get-Text .config/app/one)
        Assert-Match '^new ' (Get-Text rendered)
        Assert-Match '# local' (Get-Text .config/mise/conf.d/files/mise.toml)
        Assert-Equal "untracked`n" (Get-Text .config/mise/conf.d/files/local.txt)
        Assert-Equal $false (Test-Home AppData/dotfiles/backups) 'backups'
    }
    'update stops before changes that need approval' = {
        New-Machine
        $before = Invoke-Checked $realGit -C $config rev-parse HEAD
        Write-Text copy "edited`n"
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        Invoke-Dotfiles update -Yes
        Assert-Status 1
        Assert-Match '-ForceDotfiles' $text
        Assert-Equal $before (Invoke-Checked $realGit -C $config rev-parse HEAD) 'revision'
        Assert-Equal "edited`n" (Get-Text copy)
        Invoke-Dotfiles upgrade -Yes -ForceDotfiles
        Assert-Status 0
        Assert-Equal "edited`n" (Get-Text (Join-Path (Get-Backup) copy))
        Assert-Equal "copy v2`n" (Get-Text copy)
    }
    'update keeps local work that it cannot merge' = {
        New-Machine
        [IO.File]::AppendAllText("$config/conf.d/files/copy", "local`n")
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        Invoke-Dotfiles update -Yes
        if ($status -eq 0) { throw 'updated over a local change' }
        Assert-Match 'conf\.d/files/copy' $text
        Assert-Match 'local changes' $text
        Assert-Equal "copy v1`nlocal`n" (Get-Text .config/mise/conf.d/files/copy)
        Assert-Equal "copy v1`n" (Get-Text copy)

        $null = Invoke-Checked $realGit -C $config -c user.name=t -c user.email=t@example.com commit -qam local
        Invoke-Dotfiles update -Yes
        Assert-Status 1
        Assert-Match 'diverged' $text
    }
    'a commit pushed during the update is checked too' = {
        New-Machine
        Write-Text "$release/conf.d/files/app/three" "three`n"
        Publish-Release
        Write-Text .config/app/late "mine`n"
        $push = "'$realGit' -C '$release' mv conf.d/files/app/two2 conf.d/files/app/late && '$realGit' -C '$release' -c user.name=t -c user.email=t@example.com commit -qm late"
        Write-Text "$release/conf.d/files/app/two2" "late`n"
        Publish-Release
        Set-Stub mise "case `"`$*`" in *--update*) $push ;; esac`nexec '$realMise' `"`$@`"" (
            "echo %* | findstr /C:`"--update`" >nul && ($($push.Replace("'", '"')))`r`n`"$realMise`" %*")
        Invoke-Dotfiles update -Yes
        Assert-Status 1
        Assert-Match '(?m)late\s*$' $text
        Assert-Match '-ForceDotfiles' $text
        Assert-Equal "mine`n" (Get-Text .config/app/late)
        Assert-Equal $false (Test-Home .config/app/three) 'applied'
    }
    'apply uses the local checkout without pulling' = {
        New-Machine
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        Remove-Item $testHome/link
        [IO.File]::AppendAllText("$config/conf.d/files/copy", "local`n")
        Invoke-Dotfiles apply -Yes
        Assert-Status 0
        Assert-Equal "copy v1`nlocal`n" (Get-Text copy)
        Assert-Equal "link v1`n" (Get-Text link)
        Set-FailingMise '--yes'
        Invoke-Dotfiles apply -Yes
        Assert-Status 9
    }
    'usage is shown and errors change nothing' = {
        foreach ($arguments in @(), @('-Help'), @('--help')) {
            Invoke-Dotfiles @arguments
            Assert-Status 0
            foreach ($word in 'apply', 'update', 'upgrade', 'preview', 'status', 'doctor', 'purpose', 'logs', '-Plain', '-Yes', '-ForceDotfiles') {
                Assert-Match "(?<!\w)$word\b" $text 'usage'
            }
        }
        foreach ($arguments in @('unknown'), @('apply', 'extra'), @('purpose', 'home'), @('apply', '-Purpose', 'home'),
            @('status', '-Purpose', 'work'), @('update', '-BackupConfig')) {
            Invoke-Dotfiles @arguments
            Assert-Status 2
        }
        Assert-Equal $false (Test-Home .config) 'config created'
        Assert-Equal $false (Test-Home AppData/dotfiles) 'state created'
        Invoke-Dotfiles update -Yes
        Assert-Status 1
        Assert-Match 'installer' $text
    }
    'changes need a terminal or -Yes' = {
        New-Machine
        $before = Get-Snapshot
        foreach ($command in @('apply'), @('update'), @('upgrade'), @('purpose', 'work')) {
            Invoke-Dotfiles @command
            Assert-Status 2
            Assert-Match '-Yes' $text
        }
        Assert-Equal $before (Get-Snapshot) 'files'
    }
    'purpose changes the machine and keeps the rest' = {
        New-Machine
        Invoke-Dotfiles purpose
        Assert-Status 0
        Assert-Equal 'personal' $text
        Write-Text identity "edited`n"
        Write-Text .config/mise/miserc.local.toml "env = [`"lab`", `"personal`"]`nauto_env = true`n"
        Invoke-Dotfiles apply -Yes -ForceDotfiles
        Remove-Item -Recurse $testHome/AppData/dotfiles/backups

        Invoke-Dotfiles purpose Work -Yes
        Assert-Status 0
        Assert-Match 'config\.local' $text
        Assert-Match '(?m)lab,work$' (Get-Text rendered)
        Assert-Equal "edited`n" (Get-Text identity)
        Assert-Equal $false (Test-Home AppData/dotfiles/backups) 'backups'
        Invoke-Dotfiles purpose
        Assert-Equal 'work' $text
        $before = Get-Text applied
        Invoke-Dotfiles purpose work -Yes
        Assert-Status 0
        Assert-Equal $before (Get-Text applied) 'applied again'
    }
    'purpose does not save when files conflict' = {
        New-Machine
        Write-Text rendered "mine`n"
        Invoke-Dotfiles purpose work -Yes
        Assert-Status 1
        Assert-Match '-ForceDotfiles' $text
        Invoke-Dotfiles purpose
        Assert-Equal 'personal' $text
    }
    'an ambiguous purpose is reported' = {
        New-Machine
        Write-Text .config/mise/miserc.local.toml "env = [`"personal`", `"work`"]`nauto_env = true`n"
        foreach ($command in @('purpose'), @('apply', '-Yes'), @('preview')) {
            Invoke-Dotfiles @command
            if ($status -eq 0) { throw "accepted both purposes: $command" }
        }
        Invoke-Dotfiles purpose work -Yes
        Assert-Status 0
        Invoke-Dotfiles purpose
        Assert-Equal 'work' $text
    }
    'preview and status change nothing' = {
        New-Machine
        Write-Text copy "edited`n"
        Remove-Item $testHome/.config/app/one
        Write-Text "$release/conf.d/files/copy" "copy v2`n"
        Publish-Release
        $head = Invoke-Checked $realGit -C $config rev-parse HEAD origin/main
        $before = Get-Snapshot
        Invoke-Dotfiles preview
        Assert-Status 0
        Assert-Match '(?m)~[\\/]copy\s*$' $text
        Assert-Match '(?m)~[\\/]\.config[\\/]app[\\/]one\s*$' $text
        Invoke-Dotfiles preview -Purpose Work
        Assert-Status 0
        Assert-Match '(?m)~[\\/]rendered\s*$' $text
        Invoke-Dotfiles status
        Assert-Status 0
        Assert-Match 'personal' $text
        Assert-Match '~/copy' $text
        Assert-Equal $before (Get-Snapshot) 'files'
        Assert-Equal $head (Invoke-Checked $realGit -C $config rev-parse HEAD origin/main) 'fetched'
    }
    'logs keep the last operation without secrets' = {
        Invoke-Dotfiles logs
        Assert-Status 0
        Write-Text copy "mine`n"
        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        $log = Get-Text AppData/dotfiles/last-run.log
        Assert-Match 'install' $log
        Assert-Match '\d{4}-\d\d-\d\dT\d\d:\d\d' $log
        Assert-Match 'backups[\\/].*copy' $log
        Assert-Match 'completed' $log
        foreach ($command in 'logs', 'status', 'preview', 'doctor', 'purpose') { Invoke-Dotfiles $command }
        Assert-Equal $log (Get-Text AppData/dotfiles/last-run.log) 'log after reading'
        Invoke-Dotfiles logs
        Assert-Equal $log.Trim() $text.Trim()

        $env:DOTFILES_REPO = 'https://user:hunter2@localhost:1/dotfiles.git'
        $null = Invoke-Checked $realGit -C $config remote set-url origin $env:DOTFILES_REPO
        Invoke-Dotfiles update -Yes
        if ($status -eq 0) { throw 'updated' }
        $log = Get-Text AppData/dotfiles/last-run.log
        Assert-Match 'update' $log
        Assert-Match 'failed' $log
        if ($log -match 'hunter2') { throw 'logged a credential' }
    }
    'a failed apply puts the moved files back' = {
        Write-Text copy "mine`n"
        Set-FailingMise 'bootstrap --yes'
        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        Assert-Status 9
        Assert-Equal "mine`n" (Get-Text copy)
        Set-Stub mise "exec '$realMise' `"`$@`"" "`"$realMise`" %*"
        Install-Dotfiles -Purpose Personal -Yes -ForceDotfiles
        Assert-Status 0
        Assert-Equal "copy v1`n" (Get-Text copy)
    }
    'doctor tells failures from optional steps' = {
        Set-Stub ssh-add 'exit 0' 'exit /b 0'
        New-Machine
        Write-Text gitconfig "[user]`nname = Test`nemail = test@example.com`n"
        Invoke-Dotfiles doctor
        Assert-Status 0
        Assert-Match '(?m)^OK\s+.*personal' $text
        Assert-Match 'OPTIONAL.*GitHub[^\n]*\n[^\n]*gh auth login' $text
        Remove-Item $testHome/copy
        Set-Stub ssh-add 'exit 2' 'exit /b 2'
        Invoke-Dotfiles doctor
        Assert-Status 1
        Assert-Match 'FAILED.*~/copy[^\n]*\n[^\n]*dotfiles apply' $text
        Assert-Match 'FAILED.*SSH' $text
        Write-Text .config/mise/miserc.local.toml "env = [`"personal`"]`n"
        Invoke-Dotfiles doctor
        Assert-Status 1
        Assert-Match 'FAILED.*(windows|unix)' $text
    }
    'the CLI leaves the calling session alone' = {
        New-Machine
        $env:MISE_ENV = 'work'
        $script = Join-Path $repository 'bin/dotfiles.ps1'
        Invoke-Native $shell -NoProfile -Command "function mise { throw 'wrapper used' }; & '$script' status *> `$null; (@(`$env:MISE_ENV, `$env:MISE_AUTO_ENV, `$env:MISE_CONFIG_DIR, (`$PWD.Path -eq '$testHome'), `$LASTEXITCODE) -join '/')"
        Remove-Item env:MISE_ENV
        Assert-Equal "work//$config/True/0" $text
    }
    'install gets missing Git and mise' = {
        if ($windows) { Write-Output '     not on Windows: a stub cannot replace git.exe'; return }
        Hide-Tools
        Set-Wrapper git $realGit
        Set-Wrapper mise $realMise
        Set-Stub winget "case `"`$*`" in *Git.Git*) cp '$testHome/git' '$testHome/stubs/git' ;; *) exit 1 ;; esac"
        # Stands in for the download of the mise installer.
        $download = "function Invoke-RestMethod { `"```$null = New-Item -ItemType Directory -Force '$testHome/.local/bin'; Copy-Item '$testHome/mise' '$testHome/.local/bin/mise'`" }"
        Invoke-Native $shell -NoProfile -Command "$download; & '$repository/bin/install.ps1' -Purpose Personal -Yes; exit `$LASTEXITCODE"
        Assert-Status 0
        Assert-Match '(?m)^winget install .*Git\.Git' (Get-Calls)
        Assert-Match 'mise\s+missing' $text
        Assert-Equal "copy v1`n" (Get-Text copy)
    }
    'install stops when a prerequisite cannot be installed' = {
        if ($windows) { Write-Output '     not on Windows: a stub cannot replace git.exe'; return }
        Hide-Tools
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match 'Git' $text
        Assert-Equal $false (Test-Home .config) 'config created'
        Remove-Item $testHome/stubs/winget
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match 'git-scm\.com' $text
    }
    'install updates mise through its owner' = {
        if ($windows) { Write-Output '     not on Windows: a stub cannot replace mise.exe'; return }
        Set-OldMise
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
        Assert-Match '2025\.1\.0' $text

        Remove-Item $testHome/stubs/mise
        Set-OldMise scoop/shims
        $env:PATH = "$testHome/scoop/shims:$env:PATH"
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match '(?m)^scoop update mise' (Get-Calls)
        Set-Stub scoop "echo 2026.12.21 >'$testHome/version'"
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 0
    }
    'install works when piped to iex' = {
        $read = "[IO.File]::ReadAllText('$(Join-Path $repository 'bin/install.ps1')')"
        Invoke-Native $shell -NoProfile -Command "`$ErrorActionPreference = 'Continue'; `$config = 'mine'; try { iex ($read) } catch { `$_.ToString(); 'caught' }; (`$config + ' ' + `$ErrorActionPreference)"
        Assert-Match '-Purpose' $text
        Assert-Match "caught\nmine Continue$" $text
        Invoke-Native $shell -NoProfile -Command "& ([scriptblock]::Create($read)) -Purpose Work -Yes; 'alive'"
        Assert-Match 'alive$' $text
        Assert-Match 'work\s*$' (Get-Text applied)
    }
    'install puts the commands on the user PATH once' = {
        if (-not $windows) { Write-Output '     only on Windows: needs the registry'; return }
        $null = New-Item $env:DOTFILES_ENVIRONMENT_KEY -Force
        New-ItemProperty $env:DOTFILES_ENVIRONMENT_KEY -Name Path -PropertyType ExpandString -Value '%SystemRoot%\mine' | Out-Null
        foreach ($run in 1, 2) {
            Install-Dotfiles -Purpose Personal -Yes
            Assert-Status 0
            $key = Get-Item $env:DOTFILES_ENVIRONMENT_KEY
            $expected = '%SystemRoot%\mine', "$testHome\.local\bin", "$testHome\AppData\mise\shims" -join ';'
            Assert-Equal $expected $key.GetValue('Path', '', 'DoNotExpandEnvironmentNames') "PATH after run $run"
            Assert-Equal ExpandString $key.GetValueKind('Path')
        }
    }
    'the deployed CLI works from a new session' = {
        New-Machine
        # Outside Windows, mise deploys the Bash command instead.
        $cli = if ($windows) { Join-Path $testHome '.local/bin/dotfiles.ps1' } else { $null = New-Item -ItemType Directory $testHome/other; Copy-Item $repository/bin/dotfiles.ps1 $testHome/other; "$testHome/other/dotfiles.ps1" }
        $env:PATH = (Split-Path $cli), $env:PATH -join [IO.Path]::PathSeparator
        Invoke-Native $shell -NoProfile -Command 'dotfiles.ps1 purpose; exit $LASTEXITCODE'
        Assert-Status 0
        Assert-Equal 'personal' $text
    }
    'prompts on a terminal decide each change' = {
        if ($windows) { Write-Output '     not on Windows: Python has no pty there'; return }
        Write-Text copy "mine`n"
        Invoke-Terminal '1,n' install.ps1 -Plain
        Assert-Status 130
        Assert-Match 'Nothing was changed' $text
        Assert-Equal $false (Test-Home .config) 'adopted'
        Invoke-Terminal '1,y' install.ps1 -Plain
        Assert-Status 0
        Assert-Equal "copy v1`n" (Get-Text copy)
        Assert-Equal "mine`n" (Get-Text (Join-Path (Get-Backup) copy))

        Invoke-Terminal 'n' dotfiles.ps1 purpose work -Plain
        Assert-Status 130
        Invoke-Dotfiles purpose
        Assert-Equal 'personal' $text
        Invoke-Terminal 'y,n' dotfiles.ps1 purpose work -Plain
        Assert-Status 0
        Assert-Match 'saved but not applied' $text
        Invoke-Dotfiles purpose
        Assert-Equal 'work' $text
        Assert-Match 'personal' (Get-Text rendered)

        # The menu, and the template that the declined change left behind.
        Invoke-Terminal '1,y' dotfiles.ps1 -Plain
        Assert-Status 0
        Assert-Match 'work' (Get-Text rendered)
        Invoke-Terminal '' dotfiles.ps1 -Plain
        Assert-Status 130
    }
    'unattended hooks get no input' = {
        $hook = "`n[bootstrap.hooks.post-dotfiles]`nrun = 'if read -r line; then echo got; else echo none; fi >>`"`$HOME/input`"'`n" +
            "run_windows = 'cmd /v:on /c `"set line=none& set /p line=& echo !line!>>%USERPROFILE%\input& exit /b 0`"'`n"
        Write-Text "$release/conf.d/files/mise.toml" ($module + $hook)
        Publish-Release
        New-Machine
        # Unlike the other tests, offer an answer that a hook could read.
        $script = Join-Path $repository 'bin/dotfiles.ps1'
        $output = & {
            $ErrorActionPreference = 'Continue'
            'answer' | & $shell -NoProfile -ExecutionPolicy Bypass -File $script apply -Yes 2>&1
        }
        if ($LASTEXITCODE -ne 0) { throw "$output" }
        Assert-Equal 'none none' ((Get-Text input).Trim() -replace '\s+', ' ')
        if ($windows) { return }
        Invoke-Terminal '' dotfiles.ps1 apply -Yes
        Assert-Status 0
        Assert-Equal 'none none none' ((Get-Text input).Trim() -replace '\s+', ' ') 'input on a terminal'
    }
    'unattended Git over SSH does not ask' = {
        New-Machine
        if ($windows) {
            # Git for Windows runs GIT_SSH_COMMAND under MSYS2 sh, which looks for ssh rather than ssh.cmd.
            Write-Text stubs/ssh "#!/bin/sh`necho `"ssh `$*`" >>'$($testHome.Replace('\', '/'))/calls'`nexit 1`n"
        }
        $env:DOTFILES_REPO = 'git@localhost:d1ll3x/dotfiles.git'
        $null = Invoke-Checked $realGit -C $config remote set-url origin $env:DOTFILES_REPO
        Invoke-Dotfiles update -Yes
        if ($status -eq 0) { throw 'updated' }
        Assert-Match '(?m)^ssh -o BatchMode=yes ' (Get-Calls)
        $configured = if ($windows) { 'ssh.cmd -v' } else { 'ssh -v' }
        Write-Text gitconfig "[core]`nsshCommand = $configured`n"
        Install-Dotfiles -Purpose Personal -Yes
        Assert-Status 1
        Assert-Match '(?m)^ssh -v -o BatchMode=yes ' (Get-Calls)
    }
}

$caller = @{}
Get-ChildItem env: | ForEach-Object { $caller[$_.Name] = $_.Value }
$failed = 0
try {
    Remove-Item env:MISE_*, env:__MISE_*, env:XDG_*, env:GIT_*, env:DOTFILES_*, env:CI, env:NO_COLOR -ErrorAction Ignore
    $env:GIT_CONFIG_NOSYSTEM = 1
    foreach ($test in $tests.Keys) {
        if ($Name -and $test -notin $Name) { continue }
        $testHome = Join-Path $root ($test -replace '\W', '-')
        $config = Join-Path $testHome '.config/mise'
        $release = Join-Path $testHome 'release'
        $null = New-Item -ItemType Directory $testHome
        $env:HOME = $env:USERPROFILE = $env:MISE_TILDE_HOME = $testHome
        $env:APPDATA = $env:LOCALAPPDATA = Join-Path $testHome 'AppData'
        $env:MISE_CONFIG_DIR = $config
        $env:MISE_DATA_DIR = Join-Path $testHome 'AppData/mise'
        $env:MISE_STATE_DIR = Join-Path $testHome '.cache/mise-state'
        $env:MISE_CACHE_DIR = Join-Path $testHome '.cache/mise'
        $env:GIT_CONFIG_GLOBAL = Join-Path $testHome 'gitconfig'
        $env:DOTFILES_REPO = $release
        $env:DOTFILES_ENVIRONMENT_KEY = 'HKCU:\Software\dotfiles-test'
        $env:PATH = (Join-Path $testHome 'stubs'), $caller['PATH'] -join [IO.Path]::PathSeparator
        Push-Location $testHome
        try {
            # Never reach a real package manager, agent or account.
            foreach ($command in 'winget', 'scoop', 'choco', 'ssh', 'ssh-add', 'gh') { Set-Stub $command 'exit 1' 'exit /b 1' }
            New-Release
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
    if ($windows) { Remove-Item -Recurse HKCU:\Software\dotfiles-test -ErrorAction Ignore }
    foreach ($variable in $caller.Keys) { Set-Item "env:$variable" $caller[$variable] }
    if (Test-Path $root) { Remove-Item -Recurse -Force $root }
}
exit $failed
