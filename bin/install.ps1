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
    $windows = $env:OS -eq 'Windows_NT'
    $userHome = if ($env:MISE_TILDE_HOME) { $env:MISE_TILDE_HOME } elseif ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
    $dataHome = @($env:XDG_DATA_HOME, $env:LOCALAPPDATA, (Join-Path $userHome 'AppData\Local') | Where-Object { $_ })[0]
    $dataDirectory = if ($env:MISE_DATA_DIR) { $env:MISE_DATA_DIR } else { Join-Path $dataHome 'mise' }
    # The dotfiles command and mise, then the tools that mise installs.
    $commandPaths = (Join-Path $userHome '.local\bin'), (Join-Path $dataDirectory 'shims')
    # Tests point this at a key of their own.
    $environmentKey = if ($env:DOTFILES_ENVIRONMENT_KEY) { $env:DOTFILES_ENVIRONMENT_KEY } else { 'HKCU:\Environment' }
    $result = @{ Code = 1 }

    function Stop-Setup([string]$Message, [int]$Code = 1) {
        $result.Code = $Code
        throw $Message
    }


    function Get-Usage {
        @'
Usage: install.ps1 [-Help]

Installer execution is wired in a later stack PR.

Options:
  -Help            Show this help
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

    if ($Help) {
        Get-Usage
        return
    }
    try {
        Test-Option
        Stop-Setup 'Installer execution is not wired yet.' 2
    } catch {
        if (-not $PSCommandPath) { throw }
        [Console]::Error.WriteLine("dotfiles: $_")
        exit $result.Code
    }
}
