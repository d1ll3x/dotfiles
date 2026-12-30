@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # The launchers are interactive CLIs that write to the terminal.
        'PSAvoidUsingWriteHost'
        # Script-private helpers, not exported cmdlets.
        'PSUseShouldProcessForStateChangingFunctions'
        'PSUseSingularNouns'
        # Misses script parameters that functions read.
        'PSReviewUnusedParameter'
    )
    Rules        = @{
        # The launchers must run on stock Windows PowerShell 5.1.
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1', '7.0')
        }
    }
}
