param([Parameter(ValueFromRemainingArguments)][string[]]$Path)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (mise where http:psscriptanalyzer) 'PSScriptAnalyzer.psd1')

$settings = Join-Path $PSScriptRoot '../PSScriptAnalyzerSettings.psd1'
$findings = @(foreach ($file in $Path) { Invoke-ScriptAnalyzer -Path $file -Settings $settings })
$findings | Format-Table Severity, RuleName, ScriptName, Line, Message -Wrap | Out-String -Width 160
exit [int]($findings.Count -gt 0)
