#Requires -Version 7.0
Set-StrictMode -Version Latest

# The whole suite runs in one process, so a test file that leaves a second copy of a bin\ module
# loaded breaks every later file that mocks that module: Pester refuses with "Multiple script or
# manifest modules named ..." and the file that caused it passes. Not a test file - Pester only runs
# *.Tests.ps1 - but the one check for that leak, so a file that runs bin\ code it could leak from
# asserts it in its AfterAll and fails itself, naming the copy, rather than the files after it.
#
# A copy arises one way in practice: bin\ code run in this process from somewhere other than the
# suite's own bin\ - a copied installation, say - imports its modules from there, and the session
# keeps both. Run such code in its own pwsh instead.

# Every bin\ module loaded in this session that should not be: a name loaded more than once, or a
# module of a bin\ name loaded from a file outside -BinPath. One line per problem, naming the paths.
# Empty when the session is clean.
function Get-StrayModuleCopy {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BinPath)

    $bin = [IO.Path]::GetFullPath($BinPath).TrimEnd([IO.Path]::DirectorySeparatorChar,
                                                      [IO.Path]::AltDirectorySeparatorChar)
    $names = @(Get-ChildItem -LiteralPath $bin -Filter '*.psm1' -File |
        ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) })
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }

    $found = [System.Collections.Generic.List[object]]::new()
    $loaded = @(Get-Module -All | Where-Object { $_.ModuleType -eq 'Script' -and $names -contains $_.Name })
    foreach ($group in ($loaded | Group-Object Name)) {
        $paths = @($group.Group | ForEach-Object { $_.Path })
        if ($group.Count -gt 1) {
            $found.Add("$($group.Name) is loaded $($group.Count) times: $($paths -join ', ')")
            continue
        }
        $dir = Split-Path $paths[0] -Parent
        if (-not [string]::Equals([IO.Path]::GetFullPath($dir).TrimEnd('\', '/'), $bin, $comparison)) {
            $found.Add("$($group.Name) is loaded from outside the suite's bin\: $($paths[0])")
        }
    }
    return , $found
}

# Throws naming every stray copy, for a test file's AfterAll.
function Assert-NoStrayModuleCopy {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BinPath)

    $found = Get-StrayModuleCopy -BinPath $BinPath
    if ($found.Count -gt 0) {
        throw ("this test file left bin\ modules loaded that later files cannot mock - run the code " +
               "that loaded them in its own pwsh: " + ($found -join '; '))
    }
}

Export-ModuleMember -Function Get-StrayModuleCopy, Assert-NoStrayModuleCopy
