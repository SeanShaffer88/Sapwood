# PSScriptAnalyzer settings for Sapwood.
#
# Sapwood is a single-file, read-only WPF tool, not a PowerShell module. Four
# default rules encode conventions for modules and for state-changing cmdlets
# that this design intentionally does not follow; each exclusion below records
# why. Every other default rule stays enabled, and the CI Error-severity gate
# (.github/workflows/ci.yml) plus the non-blocking full report keep the result
# visible. The rules that encode the product's security contract are enforced by
# tests/Compliance.Static.Tests.ps1 and tools/check_repo.py, which do not depend
# on this module being installed.
@{
    ExcludeRules = @(
        # Sapwood.ps1 has 23 empty catch blocks, and every one carries a comment
        # saying why nothing is done there: best-effort teardown (Timer.Stop,
        # Window.Close, runspace and PowerShell instance disposal, collection
        # clears during shutdown), a failure that is already reported on the
        # lines around it, or a cosmetic UI step such as BringIntoView. A failure
        # in those paths must not mask the original error. The rule stays
        # excluded because the blocks are deliberate, but tests/test_script_metrics.py
        # fails if a new one appears without a reason. See AUDIT.md finding F9.
        'PSAvoidUsingEmptyCatchBlock'

        # The scan is read-only: it contains no Remove-Item, Set-Content,
        # New-Item, Move-Item or Copy-Item calls at all, and tools/check_repo.py
        # enforces that. It does write files, but only the three exports the
        # operator asks for by choosing a path first — Write-CsvFile,
        # Write-SapwoodDiagnosticsDumpToPath and Write-SapwoodSnapshotFile, each
        # through [System.IO.File]::WriteAllText, which the cmdlet rule does not
        # see. Those are the reason this exclusion is worded carefully rather
        # than claiming the product never writes. Its Add-*, New-*, Set-*,
        # Update-* and Clear-* functions mutate in-memory compact models and UI
        # state, never filesystem or system state, so SupportsShouldProcess would
        # add confirmation prompts to 400+ internal helpers and change nothing.
        'PSUseShouldProcessForStateChangingFunctions'

        # Internal helpers use verbs outside the approved list on purpose, e.g.
        # Process-ReparseMetadata, Enumerate-DirectoryStack, AddFolder, AddFile,
        # GetFolderCount. The public surface of this product is the script's
        # parameter block, not a set of exported cmdlets, so the approved-verb
        # convention does not apply.
        'PSUseApprovedVerbs'

        # Function names describe the collection they return, e.g.
        # Get-SapwoodPreflightWpfAssemblies, Copy-SapwoodCompactModelLists,
        # Get-SapwoodIssuesGridRowsFromStore, Get-SapwoodUiOwnedList.
        'PSUseSingularNouns'
    )
}
