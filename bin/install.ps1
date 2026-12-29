#requires -Version 5.1
# Set up these dotfiles on Windows: get Git and mise, then hand over to the
# dotfiles command of a temporary checkout. Runs without an existing checkout:
#
#   irm https://raw.githubusercontent.com/d1ll3x/dotfiles/main/bin/install.ps1 | iex
#
# With options:
#
#   & ([scriptblock]::Create((irm <the same address>))) -Purpose Personal -Yes
#
# Keep this file ASCII: Windows PowerShell reads scripts in the system code page.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Purpose,
    [switch]$Yes,
    [switch]$Plain,
    [switch]$BackupConfig,
    [switch]$ForceDotfiles,
    [switch]$Help
)

# iex runs this in the scope of the caller: keep functions and variables out of it.
& {
    $ErrorActionPreference = 'Stop'
    $minimum = @{ git = '2.34.0'; mise = '2026.12.16' } # Git 2.34 signs with SSH keys
    $repository = if ($env:DOTFILES_REPO) { $env:DOTFILES_REPO } else { 'https://github.com/d1ll3x/dotfiles.git' }
    $windows = $env:OS -eq 'Windows_NT'
    $userHome = if ($env:MISE_TILDE_HOME) { $env:MISE_TILDE_HOME } elseif ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
    $configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $userHome '.config' }
    $config = if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $configHome 'mise' }
    $dataHome = @($env:XDG_DATA_HOME, $env:LOCALAPPDATA, (Join-Path $userHome 'AppData\Local') | Where-Object { $_ })[0]
    $dataDirectory = if ($env:MISE_DATA_DIR) { $env:MISE_DATA_DIR } else { Join-Path $dataHome 'mise' }
    # The dotfiles command and mise, then the tools that mise installs.
    $commandPaths = (Join-Path $userHome '.local\bin'), (Join-Path $dataDirectory 'shims')
    # Tests point this at a key of their own.
    $environmentKey = if ($env:DOTFILES_ENVIRONMENT_KEY) { $env:DOTFILES_ENVIRONMENT_KEY } else { 'HKCU:\Environment' }
    $powershell = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' })
    $temporary = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-$([Guid]::NewGuid())"
    $result = @{ Code = 1 }

    function Stop-Setup([string]$Message, [int]$Code = 1) {
        $result.Code = $Code
        throw $Message
    }

    function Get-Usage {
        @'
Usage: install.ps1 [options]

Set up this machine with d1ll3x/dotfiles, or repair and update an existing setup.

Options:
  -Purpose Personal|Work  Purpose of this machine (required with -Yes)
  -Yes                    Unattended: never prompt, stop where consent is missing
  -BackupConfig           Allow moving an unrelated mise configuration to a backup
  -ForceDotfiles          Allow replacing conflicting files after backing them up
  -Plain                  Plain text prompts and output
  -Help                   Show this help

Environment:
  DOTFILES_REPO           Another repository: owner/name or a Git URL
'@
    }

    # Reject what cannot work before installing anything.
    function Test-Option {
        if ($Purpose -and $Purpose -notin 'Personal', 'Work') { Stop-Setup "Unknown purpose '$Purpose': choose Personal or Work." 2 }
        if ($Yes) {
            if (-not $Purpose) { Stop-Setup 'Choose what this machine is for: -Yes also needs -Purpose Personal or -Purpose Work.' 2 }
        } elseif ($env:CI -notin $null, '', '0', 'false' -or [Console]::IsInputRedirected) {
            Stop-Setup 'No terminal for questions: pass -Yes with -Purpose Personal or -Purpose Work.' 2
        }
    }

    function Get-ToolPath([string]$Name) {
        $tool = Get-Command $Name -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        if ($tool) { $tool.Source }
    }

    function Get-ToolVersion([string]$Name) {
        $tool = Get-ToolPath $Name
        if ($tool -and "$(& $tool --version)" -match '\d+\.\d+(\.\d+)?') { $Matches[0] }
    }

    function Test-Tool([string]$Name) {
        $version = Get-ToolVersion $Name
        [bool]$version -and [version]$version -ge [version]$minimum[$Name]
    }

    # Only the package manager that installed a tool should replace it.
    function Get-Owner([string]$Name) {
        switch -Regex (Get-ToolPath $Name) {
            '[\\/]scoop[\\/]' { return 'scoop' }
            '[\\/]chocolatey[\\/]' { return 'choco' }
            '[\\/]WinGet[\\/]' { return 'winget' }
        }
    }

    function Get-UpdateCommand([string]$Name, [string]$Package) {
        switch (Get-Owner $Name) {
            'scoop' { return 'scoop', 'update', $Name }
            'choco' { return 'choco', 'upgrade', $Name, '--yes' }
            'winget' { return Get-WingetCommand 'upgrade' $Package }
        }
    }

    function Get-WingetCommand([string]$Action, [string]$Package) {
        'winget', $Action, '--id', $Package, '--exact', '--source', 'winget', '--accept-package-agreements', '--accept-source-agreements'
        if ($Yes) { '--disable-interactivity' }
    }

    function Invoke-Line([string[]]$Line) {
        $tool = Get-ToolPath $Line[0]
        if (-not $tool) {
            $hint = if ($Line[0] -eq 'winget') { ' Install App Installer from the Microsoft Store, or get Git from https://git-scm.com.' }
            Stop-Setup "$($Line[0]) is not available.$hint Then run the installer again."
        }
        $arguments = $Line | Select-Object -Skip 1
        if ($Yes) { $null | & $tool @arguments } else { & $tool @arguments }
        if ($LASTEXITCODE -ne 0) {
            Stop-Setup "$($Line -join ' ') failed with status $LASTEXITCODE. If it needs an administrator, run it yourself, then run the installer again."
        }
    }

    function Restore-Variable([string[]]$Names, [object[]]$Values) {
        for ($i = 0; $i -lt $Names.Count; $i++) {
            if ($null -eq $Values[$i]) { Remove-Item "env:$($Names[$i])" -ErrorAction Ignore } else { Set-Item "env:$($Names[$i])" $Values[$i] }
        }
    }

    # The official installer, in its own process: it may exit.
    function Install-Mise {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $script = Join-Path $temporary 'mise.ps1'
        [IO.File]::WriteAllText($script, "$(Invoke-RestMethod -UseBasicParsing https://mise.run/powershell)")
        # This installer adds the user PATH entries itself.
        $previous = $env:MISE_INSTALL_MODIFY_PATH, $env:MISE_INSTALL_HELP
        $env:MISE_INSTALL_MODIFY_PATH = $env:MISE_INSTALL_HELP = '0'
        try {
            $null | & $powershell -NoProfile -ExecutionPolicy Bypass -File $script
            if ($LASTEXITCODE -ne 0) { Stop-Setup "The mise installer failed with status $LASTEXITCODE. See https://mise.jdx.dev/installing-mise.html." }
        } finally {
            Restore-Variable 'MISE_INSTALL_MODIFY_PATH', 'MISE_INSTALL_HELP' $previous
        }
    }

    # Keep %VARIABLES% in the entries: [Environment]::GetEnvironmentVariable expands them.
    function Get-UserPath {
        if (Test-Path $environmentKey) { (Get-Item $environmentKey).GetValue('Path', '', 'DoNotExpandEnvironmentNames') }
    }

    function Split-SearchPath([string]$Value) {
        [Environment]::ExpandEnvironmentVariables($Value).Split([IO.Path]::PathSeparator) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\', '/') }
    }

    function Get-MissingUserPath {
        if (-not $windows) { return }
        $present = @(Split-SearchPath (Get-UserPath))
        $commandPaths | Where-Object { $_ -notin $present }
    }

    function Add-UserPath([string[]]$Directories) {
        $entries = @((Get-UserPath) -split ';' | Where-Object { $_ }) + $Directories
        if (-not (Test-Path $environmentKey)) { $null = New-Item $environmentKey -Force }
        $null = New-ItemProperty $environmentKey -Name Path -Value ($entries -join ';') -PropertyType ExpandString -Force
        # Tell running programs, such as Explorer, to reload the environment.
        [Environment]::SetEnvironmentVariable('DOTFILES_REFRESH', $null, 'User')
    }

    # Find what was just installed without opening a new terminal.
    function Update-ProcessPath {
        $entries = @($env:PATH) + [Environment]::GetEnvironmentVariable('Path', 'Machine') + [Environment]::GetEnvironmentVariable('Path', 'User')
        if ($env:MISE_INSTALL_PATH) { $entries += Split-Path $env:MISE_INSTALL_PATH }
        $env:PATH = @(@(foreach ($entry in $entries + $commandPaths) { if ($entry) { Split-SearchPath $entry } }) | Select-Object -Unique) -join [IO.Path]::PathSeparator
    }

    # New sessions must be able to run dotfiles.ps1. Look past the Bypass of this process.
    function Test-ExecutionPolicy {
        $policy = Get-ExecutionPolicy -List | Where-Object { $_.Scope -ne 'Process' -and $_.ExecutionPolicy -ne 'Undefined' } | Select-Object -First 1
        $policy -and $policy.ExecutionPolicy -notin 'Restricted', 'AllSigned'
    }

    function Enable-Script {
        # This also fails if it worked, but the policy of this process still wins.
        Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction SilentlyContinue
        if (-not (Test-ExecutionPolicy)) { Write-Warning 'A policy of your organisation keeps the dotfiles command from running in new sessions.' }
    }

    function Get-Step {
        if (-not (Test-Tool git)) {
            $update = Get-UpdateCommand git Git.Git
            if (-not $update) { $update = Get-WingetCommand $(if (Get-ToolPath git) { 'upgrade' } else { 'install' }) 'Git.Git' }
            @{ Text = $update -join ' '; Run = { Invoke-Line $step.Line }; Line = $update; Tool = 'git' }
        }
        if (-not (Get-ToolPath mise)) {
            @{ Text = 'Install mise with https://mise.run/powershell'; Run = { Install-Mise }; Tool = 'mise' }
        } elseif (-not (Test-Tool mise)) {
            $update = Get-UpdateCommand mise jdx.mise
            if (-not $update) { $update = 'mise', 'self-update', '--yes' }
            @{ Text = $update -join ' '; Run = { Invoke-Line $step.Line }; Line = $update; Tool = 'mise' }
        }
        $missing = @(Get-MissingUserPath)
        if ($missing) { @{ Text = "Add to your user PATH: $($missing -join ', ')"; Run = { Add-UserPath $step.Line }; Line = $missing } }
        if (-not (Test-ExecutionPolicy)) { @{ Text = 'Allow local scripts for your user: Set-ExecutionPolicy RemoteSigned'; Run = { Enable-Script } } }
    }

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

    function Install-Prerequisite {
        $architecture = Get-Architecture
        if ($architecture -notin 'X64', 'Arm64') { Stop-Setup "$architecture is not supported: mise needs x64 or Arm64." }
        $steps = @(Get-Step)

        Write-Host 'Dotfiles setup'
        Write-Host "  System         $(if ($windows) { 'Windows' } else { [Runtime.InteropServices.RuntimeInformation]::OSDescription }) $architecture, PowerShell $($PSVersionTable.PSVersion)"
        Write-Host "  Repository     $($repository -replace '://[^/@]*@', '://')"
        Write-Host "  Configuration  $config"
        foreach ($name in 'git', 'mise') {
            $version = Get-ToolVersion $name
            if (-not $version) { $version = 'missing' }
            $need = if (-not (Test-Tool $name)) { ", needs $($minimum[$name]) or newer" }
            Write-Host "  $($name.PadRight(14)) $version$need"
        }
        if (-not $steps) { return }
        Write-Host '  First:'
        foreach ($step in $steps) { Write-Host "    - $($step.Text)" }
        if (-not $Yes -and (Read-Host 'Continue? [y/N]') -notmatch '^\s*(y|yes)\s*$') { Stop-Setup 'Cancelled. Nothing was changed.' 130 }

        foreach ($step in $steps) {
            & $step.Run
            if (-not $step.Tool) { continue }
            Update-ProcessPath
            if (-not (Test-Tool $step.Tool)) {
                Stop-Setup "$($step.Tool) is still $(if (Get-ToolPath $step.Tool) { 'too old' } else { 'missing' }). Open a new terminal, check $($step.Tool) --version, then run the installer again."
            }
        }
    }

    function Install-Dotfiles {
        $candidate = Join-Path $temporary 'repository'
        $address = if ($repository -match '^[\w.-]+/[\w.-]+$') { "https://github.com/$repository.git" } else { $repository }
        $git = Get-ToolPath git
        $previous = $env:GIT_TERMINAL_PROMPT, $env:GCM_INTERACTIVE, $env:GIT_SSH_COMMAND
        try {
            if ($Yes) {
                # An unattended run must not wait for a password. ssh asks on the console.
                $ssh = if ($env:GIT_SSH_COMMAND) { $env:GIT_SSH_COMMAND } else { & $git config --global core.sshCommand }
                $env:GIT_TERMINAL_PROMPT = '0'
                $env:GCM_INTERACTIVE = 'never'
                $env:GIT_SSH_COMMAND = "$(if ($ssh) { $ssh } else { 'ssh' }) -o BatchMode=yes"
                $null | & $git clone --quiet $address $candidate
            } else {
                & $git clone --quiet $address $candidate
            }
        } finally {
            Restore-Variable 'GIT_TERMINAL_PROMPT', 'GCM_INTERACTIVE', 'GIT_SSH_COMMAND' $previous
        }
        if ($LASTEXITCODE -ne 0) { Stop-Setup 'Cannot clone the repository. Check the message above and your network.' }

        $options = @('-Candidate', $candidate)
        if ($Purpose) { $options += '-Purpose', $Purpose }
        foreach ($name in 'Yes', 'Plain', 'BackupConfig', 'ForceDotfiles') {
            if (Get-Variable $name -ValueOnly) { $options += "-$name" }
        }
        & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $candidate 'bin/dotfiles.ps1') install @options
        if ($LASTEXITCODE -ne 0) { Stop-Setup 'Setup did not finish. Run the installer again to continue.' $LASTEXITCODE }
    }

    if ($Help) {
        Get-Usage
        return
    }
    try {
        Test-Option
        $null = New-Item -ItemType Directory $temporary
        Update-ProcessPath
        Install-Prerequisite
        Install-Dotfiles
    } catch {
        # exit would close the window of someone who piped this script to iex.
        if (-not $PSCommandPath) { throw }
        [Console]::Error.WriteLine("dotfiles: $_")
        exit $result.Code
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -Recurse -Force -LiteralPath $temporary }
    }
}
