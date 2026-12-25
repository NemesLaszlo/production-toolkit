@{
    ExcludeRules = @(
        # The scripts talk to a person at a console. Their result is the exit code.
        'PSAvoidUsingWriteHost'
        # -Check and -Print show what would happen. The functions are not cmdlets that somebody pipes into each other.
        'PSUseShouldProcessForStateChangingFunctions'
        # install.ps1 uses $Credential inside its functions, which the rule does not see.
        'PSReviewUnusedParameter'
        'PSAvoidUsingPositionalParameters'
    )
}
