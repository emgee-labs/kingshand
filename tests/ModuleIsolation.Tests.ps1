#Requires -Version 7.0
Set-StrictMode -Version Latest

# tests\ModuleIsolation.psm1 is the guard against one test file leaving a second copy of a bin\
# module loaded for every file after it. Each case builds its session in a child pwsh, because
# building a leak in this process is the leak.

BeforeAll {
    $script:Root   = Split-Path $PSScriptRoot -Parent
    $script:Bin    = Join-Path $script:Root 'bin'
    $script:Guard  = Join-Path $PSScriptRoot 'ModuleIsolation.psm1'
    $script:Pwsh   = [Environment]::ProcessPath

    # A copy of bin\ somewhere else, the way a test that runs a copied installation makes one.
    $script:Copy = Join-Path $TestDrive 'copied-installation\bin'
    New-Item -ItemType Directory -Force -Path $script:Copy | Out-Null
    Copy-Item -Path (Join-Path $script:Bin '*.psm1') -Destination $script:Copy

    # Runs -Setup in a fresh pwsh, then the guard against the suite's bin\, and hands back what it
    # found - or, with -Assert, the message Assert-NoStrayModuleCopy threw, or '' if it did not.
    function Invoke-Guard {
        param([Parameter(Mandatory)][AllowEmptyString()][string]$Setup, [switch]$Assert)
        $q = { param($s) "'" + $s.Replace("'", "''") + "'" }
        $check = if ($Assert) {
            "try { Assert-NoStrayModuleCopy -BinPath $(& $q $script:Bin); '' } catch { `$_.Exception.Message }"
        } else {
            "(Get-StrayModuleCopy -BinPath $(& $q $script:Bin)) | ForEach-Object { `$_ }"
        }
        $command = "`$ErrorActionPreference = 'Stop'; $Setup; " +
                   "Import-Module $(& $q $script:Guard); $check"
        $out = & $script:Pwsh -NoProfile -NonInteractive -Command $command 2>&1
        $LASTEXITCODE | Should -Be 0 -Because "the child session must build: $out"
        , @($out | ForEach-Object { "$_" } | Where-Object { $_ -ne '' })
    }
}

Describe 'the stray-module guard' {

    It 'finds nothing in a session that loaded bin\ modules only from the suite''s bin\' {
        $setup = "Import-Module '$(Join-Path $script:Bin 'Teardown.psm1')' -Force; " +
                 "Import-Module '$(Join-Path $script:Bin 'Update.psm1')' -Force"
        (Invoke-Guard $setup).Count | Should -Be 0
    }

    It 'names a module loaded a second time from a copy of bin\' {
        $setup = "Import-Module '$(Join-Path $script:Bin 'Teardown.psm1')' -Force; " +
                 "Import-Module '$(Join-Path $script:Copy 'Teardown.psm1')' -Force"
        $found = Invoke-Guard $setup
        $found.Count | Should -BeGreaterThan 0
        ($found -join "`n").Contains($script:Copy) | Should -BeTrue -Because 'the copy is what to look for'
        @($found | Where-Object { $_ -like 'Herdr is loaded 2 times:*' }).Count | Should -Be 1
    }

    It 'names a bin\ module loaded only from outside the suite''s bin\' {
        $found = Invoke-Guard "Import-Module '$(Join-Path $script:Copy 'Paths.psm1')'"
        $found.Count | Should -Be 1
        $found[0] | Should -Be "Paths is loaded from outside the suite's bin\: $(Join-Path $script:Copy 'Paths.psm1')"
    }

    It 'throws naming the copy, so the file that leaked fails rather than the files after it' {
        $setup = "Import-Module '$(Join-Path $script:Bin 'Herdr.psm1')' -Force; " +
                 "Import-Module '$(Join-Path $script:Copy 'Herdr.psm1')' -Force; " +
                 "Import-Module '$(Join-Path $script:Bin 'Update.psm1')'"
        $message = (Invoke-Guard $setup -Assert) -join ' '
        $message | Should -BeLike '*later files cannot mock*'
        $message.Contains($script:Copy) | Should -BeTrue
    }

    It 'stays quiet when nothing is wrong' {
        (Invoke-Guard '' -Assert).Count | Should -Be 0
    }
}
