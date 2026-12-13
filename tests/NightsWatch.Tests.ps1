#Requires -Version 7.0
Set-StrictMode -Version Latest

# Night's watch works the queue and merges while the King sleeps, so every floor that code can hold
# is held here, and each one is driven through the module's public functions with its failure
# forced. gh, tasks-axi and herdr are reached through one boundary function each, and those are
# what these cases mock - nothing here reaches a forge, the live queue or a real worker.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\AwayJournal.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\NightsWatch.psm1" -Force

    function New-CaseDir {
        $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $d
    }

    $script:Sha  = 'a' * 40
    $script:Opts = New-WatchOptions

    function New-Project {
        param([string]$WatchMerge = 'on', [string]$Merge = 'off', [string]$Mode = 'direct-PR', [string]$Yolo = 'on')
        [pscustomobject]@{ name = 'acme-api'; mode = $Mode; yolo = $Yolo; merge = $Merge; watchMerge = $WatchMerge }
    }

    # A brief and a report with no parley marker, the ordinary case.
    function New-CleanFiles {
        $d = New-CaseDir
        Set-Content -LiteralPath (Join-Path $d 'brief.md')  -Value '# T-1001'
        Set-Content -LiteralPath (Join-Path $d 'report.md') -Value '# report'
        [pscustomobject]@{ Brief = (Join-Path $d 'brief.md'); Report = (Join-Path $d 'report.md') }
    }

    # gh pr view's JSON for one pull request.
    function New-PrJson {
        param([object[]]$Checks = @(), [string]$State = 'OPEN', [bool]$Draft = $false, [string]$Head = $script:Sha)
        @{ headRefOid = $Head; state = $State; isDraft = $Draft; statusCheckRollup = @($Checks) } |
            ConvertTo-Json -Depth 6
    }
    function New-GreenRun { @{ __typename = 'CheckRun'; status = 'COMPLETED'; conclusion = 'SUCCESS' } }

    function Get-Verdict {
        param($Project = (New-Project), $Options = $script:Opts, [string]$Mode = 'direct-PR',
              [string]$Gate = 'not-run', [string]$Ci = 'has-ci', [switch]$HoldOpen, $Files = (New-CleanFiles))
        Get-WatchMergeVerdict -Project $Project -Options $Options -PullRequest 'https://github.com/acme/acme-api/pull/7' `
            -BriefPath $Files.Brief -ReportPath $Files.Report -Mode $Mode -GateOutcome $Gate -CiStatus $Ci -HoldOpen:$HoldOpen
    }

    function Set-PrReply {
        param([string]$Json, [bool]$Ok = $true)
        $script:PrReply = [pscustomobject]@{ ok = $Ok; text = $Json; error = if ($Ok) { '' } else { 'gh exited 1.' } }
        Mock -ModuleName NightsWatch Invoke-WatchGh { $script:PrReply }
    }
}

Describe 'the invocation' {
    It 'defaults to 90 percent, two workers, and merging on where a project allows it' {
        $o = New-WatchOptions
        $o.thresholdPercent | Should -Be 90
        $o.maxWorkers       | Should -Be 2
        $o.merge            | Should -Be 'on'
    }

    It 'takes each of the three as an argument' {
        $o = New-WatchOptions -ThresholdPercent 88 -MaxWorkers 3 -NoMerge
        $o.thresholdPercent | Should -Be 88
        $o.maxWorkers       | Should -Be 3
        $o.merge            | Should -Be 'off'
    }

    It 'has no argument that turns merging on' {
        (Get-Command New-WatchOptions).Parameters.Keys | Should -Not -Contain 'Merge'
    }

    It 'allows another worker only below the limit' {
        Test-WatchDispatchSlot -Options $script:Opts -LiveWorkers 1 | Should -BeTrue
        Test-WatchDispatchSlot -Options $script:Opts -LiveWorkers 2 | Should -BeFalse
    }

    It 'counts the live workers itself when called as the skill shows' {
        Mock -ModuleName NightsWatch Get-HerdrLiveness {
            [pscustomobject]@{ state = 'live'; workers = @([pscustomobject]@{ name = 'w1' }); read = ''; evidence = '' }
        }
        Test-WatchDispatchSlot -Options $script:Opts | Should -BeTrue

        Mock -ModuleName NightsWatch Get-HerdrLiveness {
            [pscustomobject]@{ state = 'live'; workers = @([pscustomobject]@{ name = 'w1' }, [pscustomobject]@{ name = 'w2' }); read = ''; evidence = '' }
        }
        Test-WatchDispatchSlot -Options $script:Opts | Should -BeFalse
    }

    It 'grants a slot where herdr reads no worker at all' {
        Mock -ModuleName NightsWatch Get-HerdrLiveness { [pscustomobject]@{ state = 'none'; workers = @(); read = ''; evidence = '' } }
        Test-WatchDispatchSlot -Options $script:Opts | Should -BeTrue
    }

    It 'refuses the slot and names the failed read where liveness is unknown' {
        Mock -ModuleName NightsWatch Get-HerdrLiveness {
            [pscustomobject]@{ state = 'unknown'; workers = @(); read = 'agents'; evidence = 'herdr agent list: boom' }
        }
        $r = Test-WatchDispatchSlot -Options $script:Opts -WarningVariable w -WarningAction SilentlyContinue
        $r | Should -BeFalse
        "$w" | Should -BeLike '*could not be read (agents)*herdr agent list: boom*'
    }
}

Describe 'the pool is only work the queue can prove is decided' {
    It 'reads the ready list the queue tool printed' {
        $toon = "count: 2`nready[2]{id,state,kind,repo,title}:`n  T-1001,queued,task,acme-api,Fix the header`n  T-1002,queued,task,acme-web,Fix the footer"
        $r = Get-WatchReadyItems -ToonText $toon
        $r.readable     | Should -BeTrue
        @($r.items.id)  | Should -Be @('T-1001', 'T-1002')
        $r.items[0].repo | Should -Be 'acme-api'
    }

    It 'says the queue is unreadable rather than returning an empty pool' {
        $r = Get-WatchReadyItems -ToonText 'count: 1'
        $r.readable | Should -BeFalse
        $r.problem  | Should -BeLike '*no ready list*'
    }

    It 'refuses a queue whose item carries no id' {
        $r = Get-WatchReadyItems -ToonText "ready[1]{state,repo}:`n  queued,acme-api"
        $r.readable | Should -BeFalse
        $r.problem  | Should -BeLike '*no id*'
    }

    It 'says so when the queue tool cannot be run' {
        Mock -ModuleName NightsWatch Invoke-WatchTasksAxi { [pscustomobject]@{ ok = $false; text = ''; error = 'tasks-axi is not installed.' } }
        $r = Get-WatchReadyItems
        $r.readable | Should -BeFalse
        $r.problem  | Should -BeLike '*not installed*'
    }

    It 'keeps only items on a registered project that proceeds without asking' {
        $items = @(
            [pscustomobject]@{ id = 'T-1'; repo = 'acme-api' },
            [pscustomobject]@{ id = 'T-2'; repo = 'acme-web' },
            [pscustomobject]@{ id = 'T-3'; repo = 'acme-docs' },
            [pscustomobject]@{ id = 'T-4'; repo = '-' }
        )
        $projects = @(
            [pscustomobject]@{ name = 'acme-api'; yolo = 'on' },
            [pscustomobject]@{ name = 'acme-web'; yolo = 'off' }
        )
        $r = Select-WatchPool -Items $items -Projects $projects
        @($r.pool.id) | Should -Be @('T-1')
        ($r.excluded | Where-Object id -eq 'T-2').reason | Should -BeLike '*approval before a dispatch*'
        ($r.excluded | Where-Object id -eq 'T-3').reason | Should -BeLike '*not registered*'
        ($r.excluded | Where-Object id -eq 'T-4').reason | Should -BeLike '*names no project*'
    }

    It 'reads yolo as the string on, never for truthiness' {
        $r = Select-WatchPool -Items @([pscustomobject]@{ id = 'T-1'; repo = 'acme-api' }) `
                -Projects @([pscustomobject]@{ name = 'acme-api'; yolo = 'off' })
        @($r.pool).Count | Should -Be 0
    }

    It 'returns an empty pool for an empty queue, which is when the watch stops' {
        $r = Select-WatchPool -Items @() -Projects @()
        @($r.pool).Count | Should -Be 0
    }
}

Describe 'a merge happens only under every floor' {
    It 'allows a green pull request on a +watch-merge project and binds it to the live head' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $v = Get-Verdict
        $v.allowed | Should -BeTrue
        $v.head    | Should -Be $script:Sha
    }

    It 'refuses a project with +merge but no +watch-merge' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $v = Get-Verdict -Project (New-Project -WatchMerge 'off' -Merge 'on')
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike '*does not declare +watch-merge*'
    }

    It 'refuses when this run turned merging off' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        (Get-Verdict -Options (New-WatchOptions -NoMerge)).allowed | Should -BeFalse
    }

    It 'never relocates a local-only landing' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $v = Get-Verdict -Project (New-Project -Mode 'local-only') -Mode 'local-only'
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike '*never relocated*'
    }

    It 'never merges for a review-only project, whichever side names the mode' -ForEach @(
        @{ projectMode = 'review-only'; taskMode = 'review-only' }
        @{ projectMode = 'review-only'; taskMode = 'direct-PR' }
        @{ projectMode = 'direct-PR';   taskMode = 'review-only' }
    ) {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $v = Get-Verdict -Project (New-Project -Mode $projectMode) -Mode $taskMode
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike '*review-only project lands nothing*'
    }

    It 'never merges red' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun), @{ __typename = 'CheckRun'; status = 'COMPLETED'; conclusion = 'FAILURE' }))
        $v = Get-Verdict
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike '*red*Never merge red*'
    }

    It 'refuses a failed commit status as red too' {
        Set-PrReply (New-PrJson -Checks @(@{ __typename = 'StatusContext'; state = 'FAILURE' }))
        (Get-Verdict).allowed | Should -BeFalse
    }

    It 'refuses a check still pending at the live head' {
        Set-PrReply (New-PrJson -Checks @(@{ __typename = 'CheckRun'; status = 'IN_PROGRESS'; conclusion = '' }))
        ((Get-Verdict).reasons -join ' ') | Should -BeLike '*pending*'
    }

    It 'refuses a check in a shape it cannot read rather than counting it green' {
        Set-PrReply (New-PrJson -Checks @(@{ __typename = 'SomethingNew' }))
        ((Get-Verdict).reasons -join ' ') | Should -BeLike '*could not be read*'
    }

    It 'counts no checks as green only where the repository is settled as having none' {
        Set-PrReply (New-PrJson -Checks @())
        (Get-Verdict -Ci 'no-ci').allowed  | Should -BeTrue
        (Get-Verdict -Ci 'has-ci').allowed | Should -BeFalse
    }

    It 'refuses when whether anything reports a check is unknown' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        (Get-Verdict -Ci 'unknown').allowed | Should -BeFalse
    }

    It 'refuses a no-mistakes task whose gate did not complete' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        (Get-Verdict -Mode 'no-mistakes' -Gate 'incomplete').allowed | Should -BeFalse
        (Get-Verdict -Mode 'no-mistakes' -Gate 'complete').allowed   | Should -BeTrue
    }

    # The two shapes parley writes, laid out as they are written on disk.
    It 'refuses a run whose <file> carries the parley marker where parley writes it' -ForEach @(
        @{ file = 'brief';  lines = @('# T-1001', '', '## Requirements', '- R1. Do the thing.',
                                     '- PARLEY DISPATCH - NO REVIEW GATE RAN. Nothing has established that this run is safe to',
                                     '  merge.', '', '## Done means', '- Committed.') }
        @{ file = 'report'; lines = @('# report', '', '## No review gate', '',
                                     'PARLEY DISPATCH - NO REVIEW GATE RAN. Nothing has established that this run is safe to merge,',
                                     'so it must not be merged on the forge.') }
    ) {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $f = New-CleanFiles
        $path = if ($file -eq 'brief') { $f.Brief } else { $f.Report }
        Set-Content -LiteralPath $path -Value $lines
        $v = Get-Verdict -Files $f
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike "*$file.md carries the parley marker*"
    }

    # A gated task that talks about parley quotes the token. It ran the full gate, so the floor
    # has nothing to refuse.
    It 'merges a gated run whose brief and report only quote the marker in prose' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $f = New-CleanFiles
        Set-Content -LiteralPath $f.Brief -Value @(
            '# T-1001', '', '## Requirements',
            '- The floor matches `PARLEY DISPATCH - NO REVIEW GATE RAN.` anywhere today; narrow it.')
        Set-Content -LiteralPath $f.Report -Value @(
            '# report', '', '## What changed',
            'PARLEY DISPATCH - NO REVIEW GATE RAN. is now matched only where parley writes it.')
        (Get-Verdict -Mode 'no-mistakes' -Gate 'complete' -Files $f).allowed | Should -BeTrue
    }

    It 'refuses when the <file> cannot be read, because the marker was not checked' -ForEach @(
        @{ file = 'brief' }, @{ file = 'report' }
    ) {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $f = New-CleanFiles
        Remove-Item -LiteralPath $(if ($file -eq 'brief') { $f.Brief } else { $f.Report })
        $v = Get-Verdict -Files $f
        $v.allowed | Should -BeFalse
        ($v.reasons -join ' ') | Should -BeLike "*$file.md could not be read*marker*"
    }

    It 'refuses a worker parked on a decision that is still open' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        (Get-Verdict -HoldOpen).allowed | Should -BeFalse
    }

    It 'refuses a pull request that could not be read' {
        Set-PrReply -Json 'not json' -Ok $false
        $v = Get-Verdict
        $v.allowed | Should -BeFalse
        $v.head    | Should -Be ''
    }

    It 'refuses a closed pull request, a draft, and one with no head to bind to' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)) -State 'MERGED')
        (Get-Verdict).allowed | Should -BeFalse
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)) -Draft $true)
        (Get-Verdict).allowed | Should -BeFalse
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)) -Head '')
        (Get-Verdict).allowed | Should -BeFalse
    }

    It 'merges with the repository''s strategy, bound to the head the checks were read at' {
        Set-PrReply (New-PrJson -Checks @((New-GreenRun)))
        $v = Get-Verdict
        $script:Merged = $null
        Mock -ModuleName NightsWatch Invoke-WatchGh { $script:Merged = $Arguments; [pscustomobject]@{ ok = $true; text = 'merged'; error = '' } }
        $r = Invoke-WatchMerge -Verdict $v -Strategy 'merge'
        $r.callOk | Should -BeTrue
        $r.pullRequest | Should -Be 'https://github.com/acme/acme-api/pull/7'
        # The call is not the merge: nothing on this result claims the pull request merged.
        $r.PSObject.Properties.Name | Should -Not -Contain 'merged'
        @($script:Merged) | Should -Be @('pr', 'merge', 'https://github.com/acme/acme-api/pull/7', '--merge',
                                         '--match-head-commit', $script:Sha)
    }

    It 'never calls the forge for a verdict that refused' {
        Set-PrReply (New-PrJson -Checks @(@{ __typename = 'CheckRun'; status = 'COMPLETED'; conclusion = 'FAILURE' }))
        $v = Get-Verdict
        Mock -ModuleName NightsWatch Invoke-WatchGh { throw 'must not be called' }
        { Invoke-WatchMerge -Verdict $v -Strategy 'merge' } | Should -Throw '*may not merge*'
    }
}

# The reader muster Step 7 runs before any forge merge, and the one the watch's verdict calls. It
# looks for the marker only where parley writes it, so a quotation is never read as the marker.
Describe 'the parley marker is read only where parley writes it' {
    BeforeAll {
        $script:Token = 'PARLEY DISPATCH - NO REVIEW GATE RAN.'
        function Get-Marker {
            param([string[]]$Lines, [string]$Kind)
            $p = Join-Path (New-CaseDir) "$Kind.md"
            Set-Content -LiteralPath $p -Value $Lines
            Test-WatchParleyMarker -Path $p -Kind $Kind
        }
    }

    It 'finds the <kind> marker opening a line <how> under its own heading' -ForEach @(
        @{ kind = 'brief';  heading = '## Requirements';   prefix = '- '; how = 'as a bullet' }
        @{ kind = 'brief';  heading = '## Requirements';   prefix = '';   how = 'bare' }
        @{ kind = 'report'; heading = '## No review gate'; prefix = '';   how = 'bare' }
        @{ kind = 'report'; heading = '## No review gate'; prefix = '- '; how = 'as a bullet' }
    ) {
        Get-Marker -Kind $kind -Lines @('# x', '', $heading, '- other line', '', "$prefix$($script:Token) Nothing more.") |
            Should -Be 'MARKER'
    }

    It 'still finds it with only the token on the line' {
        Get-Marker -Kind 'brief' -Lines @('## Requirements', "- $($script:Token)") | Should -Be 'MARKER'
    }

    It 'reads <case> as CLEAN' -ForEach @(
        @{ case = 'a quotation in backticks under the right heading'
           kind = 'brief'; lines = @('## Requirements', "- The floor matches ``PARLEY DISPATCH - NO REVIEW GATE RAN.`` anywhere.") }
        @{ case = 'the token mid-line under the right heading'
           kind = 'report'; lines = @('## No review gate', "This report carries PARLEY DISPATCH - NO REVIEW GATE RAN. as a quote.") }
        @{ case = 'the token indented, as in a code block or a continuation'
           kind = 'brief'; lines = @('## Requirements', "    - PARLEY DISPATCH - NO REVIEW GATE RAN. Nothing.") }
        @{ case = 'the token opening a line under another heading'
           kind = 'report'; lines = @('## What changed', "PARLEY DISPATCH - NO REVIEW GATE RAN. is matched by position now.") }
        @{ case = 'the brief''s heading in a report'
           kind = 'report'; lines = @('## Requirements', "- PARLEY DISPATCH - NO REVIEW GATE RAN.") }
        @{ case = 'the report''s heading in a brief'
           kind = 'brief'; lines = @('## No review gate', "PARLEY DISPATCH - NO REVIEW GATE RAN.") }
        @{ case = 'the token before any heading'
           kind = 'brief'; lines = @("- PARLEY DISPATCH - NO REVIEW GATE RAN.", '## Requirements', '- R1.') }
        @{ case = 'the token after its section has ended'
           kind = 'brief'; lines = @('## Requirements', '- R1.', '## Done means', "- PARLEY DISPATCH - NO REVIEW GATE RAN.") }
        @{ case = 'a respelled token'
           kind = 'brief'; lines = @('## Requirements', '- Parley dispatch - no review gate ran.') }
    ) {
        Get-Marker -Kind $kind -Lines $lines | Should -Be 'CLEAN'
    }

    It 'reads a missing file as UNREADABLE, never as CLEAN' {
        Test-WatchParleyMarker -Path (Join-Path (New-CaseDir) 'brief.md') -Kind 'brief' | Should -Be 'UNREADABLE'
    }

    It 'reads a directory where the file should be as UNREADABLE' {
        $d = Join-Path (New-CaseDir) 'report.md'
        New-Item -ItemType Directory -Path $d | Out-Null
        Test-WatchParleyMarker -Path $d -Kind 'report' | Should -Be 'UNREADABLE'
    }

    It 'reads a file it cannot open as UNREADABLE' -Skip:(-not $IsWindows) {
        $p = Join-Path (New-CaseDir) 'brief.md'
        Set-Content -LiteralPath $p -Value @('## Requirements', "- $($script:Token)")
        $lock = [System.IO.File]::Open($p, 'Open', 'ReadWrite', 'None')
        try { Test-WatchParleyMarker -Path $p -Kind 'brief' | Should -Be 'UNREADABLE' }
        finally { $lock.Dispose() }
    }
}

Describe 'the usage window paces the night' {
    BeforeAll {
        function New-Reading {
            param($Percent, $Floor = $null, [string]$Status = 'has-usage', [string]$Window = 'five_hour',
                  [string]$ResetsAt = ([datetime]::UtcNow.AddHours(2).ToString('o')))
            [pscustomobject]@{ status = $Status; percent = $Percent; floorPercent = $Floor; window = $Window
                               resetsAt = $ResetsAt; detail = 'reading' }
        }

        # A reading carrying the earlier reading of its own window, the shape Usage.psm1 hands back:
        # taken now, with `previous` taken -MinutesAgo before it at -Before percent.
        function New-ClimbingReading {
            param($Percent, $Before, [double]$MinutesAgo = 2, [string]$Window = 'five_hour',
                  [string]$PreviousWindow = '')
            $now  = [datetimeoffset]::UtcNow
            $prev = if ($null -eq $Before) { $null } else {
                [pscustomobject]@{ percent = $Before
                                   window = if ($PreviousWindow) { $PreviousWindow } else { $Window }
                                   takenAt = $now.AddMinutes(-$MinutesAgo).ToString('o') }
            }
            [pscustomobject]@{ status = 'has-usage'; percent = $Percent; floorPercent = $null; window = $Window
                               resetsAt = $now.AddHours(2).ToString('o'); detail = 'reading'
                               takenAt = $now.ToString('o'); previous = $prev }
        }
    }

    It 'carries on below the threshold, reading every five minutes under 85' {
        $s = Get-WatchUsageStep -Reading (New-Reading 40) -Options $script:Opts
        $s.action          | Should -Be 'continue'
        $s.nextReadMinutes | Should -Be 5
        (Get-WatchUsageStep -Reading (New-Reading 84.9) -Options $script:Opts).nextReadMinutes | Should -Be 5
    }

    It 'reads every two minutes from 85 percent' {
        (Get-WatchUsageStep -Reading (New-Reading 85) -Options $script:Opts).nextReadMinutes | Should -Be 2
        (Get-WatchUsageStep -Reading (New-Reading $null -Floor 86 -Status 'unknown') -Options $script:Opts).nextReadMinutes |
            Should -Be 2 -Because 'a floor that high is known to be near the limit too'
    }

    It 'pauses at 90 percent, pinning the wake to the reset plus the margin' {
        $reset = [datetime]::UtcNow.AddHours(2)
        $s = Get-WatchUsageStep -Reading (New-Reading 90 -ResetsAt $reset.ToString('o')) -Options $script:Opts
        $s.action | Should -Be 'pause'
        ([datetimeoffset]::Parse($s.wakeAt).UtcDateTime - $reset).TotalMinutes | Should -BeGreaterOrEqual 4.9
    }

    It 'carries on at 89 percent when there is no earlier reading to measure a climb from' {
        (Get-WatchUsageStep -Reading (New-Reading 89) -Options $script:Opts).action | Should -Be 'continue'
        (Get-WatchUsageStep -Reading (New-ClimbingReading 89 $null) -Options $script:Opts).action |
            Should -Be 'continue' -Because 'without two readings the plain threshold decides'
    }

    # Nothing reads a held window again before its reset, so a held floor of 91 never rises to meet
    # a threshold of 95 - the watch has to pause on the hold itself.
    It 'pauses on a held window whatever the threshold' {
        $held = New-Reading $null -Floor 91 -Status 'unknown'
        $held | Add-Member -NotePropertyName signal -NotePropertyValue 'held-at-limit'
        $s = Get-WatchUsageStep -Reading $held -Options (New-WatchOptions -ThresholdPercent 95)
        $s.action | Should -Be 'pause'
        $s.wakeAt | Should -Not -BeNullOrEmpty

        $weekly = New-Reading $null -Floor 91 -Status 'unknown' -Window 'seven_day'
        $weekly | Add-Member -NotePropertyName signal -NotePropertyValue 'held-at-limit'
        (Get-WatchUsageStep -Reading $weekly -Options (New-WatchOptions -ThresholdPercent 95)).action |
            Should -Be 'stop-weekly'
    }

    It 'honours a different threshold given at invocation' {
        (Get-WatchUsageStep -Reading (New-Reading 88) -Options (New-WatchOptions -ThresholdPercent 95)).action |
            Should -Be 'continue'
        (Get-WatchUsageStep -Reading (New-Reading 88) -Options (New-WatchOptions -ThresholdPercent 88)).action |
            Should -Be 'pause'
    }

    # THE KING'S CASE, 2026-10-20: 83 to 88 in two minutes. At 88 the next read is two minutes away,
    # and the same climb again puts the window at 93 - past the limit before the reading that
    # would have caught it.
    It 'pauses below 90 when the climb since the last reading reaches 90 by the next read' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 88 83 -MinutesAgo 2) -Options $script:Opts
        $s.action           | Should -Be 'pause'
        $s.projectedPercent | Should -Be 93
        $s.wakeAt           | Should -Not -BeNullOrEmpty
        $s.detail           | Should -BeLike '*climbing fast enough*'
    }

    # The probe reports whole points, so 87 a minute before 88 may be no climb at all. A baseline
    # younger than the time to the next read is not one, and the plain threshold decides.
    It 'measures no climb from a reading younger than the time to the next read' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 88 87 -MinutesAgo 1) -Options $script:Opts
        $s.projectedPercent | Should -BeNullOrEmpty
        $s.action           | Should -Be 'continue'
    }

    It 'carries on below 90 when the climb would not reach it by the next read' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 86 85 -MinutesAgo 2) -Options $script:Opts
        $s.action           | Should -Be 'continue'
        $s.projectedPercent | Should -Be 87
    }

    # The climb is measured per minute and carried over the time to the next read, so a previous
    # reading ten minutes old does not count its whole rise against a read two minutes away.
    It 'scales the climb to the time until the next read' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 86 76 -MinutesAgo 10) -Options $script:Opts
        $s.projectedPercent | Should -Be 88
        $s.action           | Should -Be 'continue'
    }

    It 'measures no climb across two different windows' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 88 40 -PreviousWindow 'seven_day') -Options $script:Opts
        $s.projectedPercent | Should -BeNullOrEmpty
        $s.action           | Should -Be 'continue'
    }

    It 'stops rather than sleeping when the weekly window is climbing to the limit' {
        $s = Get-WatchUsageStep -Reading (New-ClimbingReading 88 83 -Window 'seven_day') -Options $script:Opts
        $s.action | Should -Be 'stop-weekly'
        $s.detail | Should -BeLike 'The weekly window is at 88 percent and climbing*'
    }

    # NO READING WHILE NOTHING RUNS. The number barely moves with no worker spending it, and the
    # first dispatch takes its own reading before it starts.
    It 'takes no reading while no worker is running, and says the next dispatch reads for itself' {
        Mock -ModuleName NightsWatch Get-UsageWindow { throw 'must not be read while idle' }
        $r = Read-WatchUsage -LiveCount 0
        $r | Should -BeNullOrEmpty
        Should -Invoke -ModuleName NightsWatch Get-UsageWindow -Times 0 -Exactly

        $s = Get-WatchUsageStep -Reading $r -Options $script:Opts
        $s.action          | Should -Be 'idle'
        $s.nextReadMinutes | Should -Be 5
        $s.detail          | Should -BeLike '*next dispatch takes its own reading*'
    }

    It 'reads once a worker is running, and reads to confirm a wake with every worker paused' {
        Mock -ModuleName NightsWatch Get-UsageWindow { New-Reading 40 }
        (Read-WatchUsage -LiveCount 1).percent | Should -Be 40
        (Read-WatchUsage -Confirming).percent  | Should -Be 40
        Should -Invoke -ModuleName NightsWatch Get-UsageWindow -Times 2 -Exactly
    }

    It 'stops rather than sleeping when the weekly window is the one at the limit' {
        (Get-WatchUsageStep -Reading (New-Reading 91 -Window 'seven_day') -Options $script:Opts).action |
            Should -Be 'stop-weekly'
    }

    It 'stops when the reset time cannot be read, because there is nothing to sleep to' {
        $s = Get-WatchUsageStep -Reading (New-Reading 90 -ResetsAt '') -Options $script:Opts
        $s.action | Should -Be 'stop-weekly'
        $s.detail | Should -BeLike '*could not be read*'
    }

    It 'fails open on a reading it could not take, and says it could not see' {
        $s = Get-WatchUsageStep -Reading (New-Reading $null -Status 'unknown') -Options $script:Opts
        $s.action  | Should -Be 'blind'
        $s.percent | Should -BeNullOrEmpty
    }

    It 'pauses on a stale floor already at the threshold' {
        (Get-WatchUsageStep -Reading (New-Reading $null -Floor 90 -Status 'unknown') -Options $script:Opts).action |
            Should -Be 'pause'
    }

    It 'refuses a wake more than six hours away' {
        (Get-WatchWakeTime -ResetsAt ([datetime]::UtcNow.AddDays(3).ToString('o'))).ok | Should -BeFalse
        { Wait-WatchReset -WakeAt ([datetime]::UtcNow.AddDays(3).ToString('o')) } | Should -Throw '*not a five-hour window*'
    }

    It 'wakes at once for a pinned time already past' {
        $r = Wait-WatchReset -WakeAt ([datetime]::UtcNow.AddSeconds(-5).ToString('o'))
        $r.woke | Should -BeTrue
    }

    It 'confirms the window rolled only on a current reading below the threshold' {
        Test-WatchWindowRolled -Reading (New-Reading 3) -Options $script:Opts | Should -BeTrue
        Test-WatchWindowRolled -Reading (New-Reading 95) -Options $script:Opts | Should -BeFalse
        Test-WatchWindowRolled -Reading (New-Reading $null -Floor 3 -Status 'unknown') -Options $script:Opts | Should -BeFalse
    }

    It 'restarts after the wake on a current reading below the threshold' {
        $woke = [datetime]'2026-10-22T07:05:00Z'
        (Get-WatchWakeStep -Reading (New-Reading 3) -Options $script:Opts -WokeAt $woke -Now $woke).action |
            Should -Be 'restart'
    }

    It 'rereads a stale reading every five minutes while the thirty-minute bound lasts' {
        $woke = [datetime]'2026-10-22T07:05:00Z'
        $s = Get-WatchWakeStep -Reading (New-Reading $null -Floor 95 -Status 'unknown') -Options $script:Opts `
                 -WokeAt $woke -Now $woke.AddMinutes(25)
        $s.action          | Should -Be 'reread'
        $s.nextReadMinutes | Should -Be 5
    }

    It 'restarts anyway once a stale reading has lasted thirty minutes, with a line for the journal' {
        $woke = [datetime]'2026-10-22T07:05:00Z'
        $s = Get-WatchWakeStep -Reading (New-Reading $null -Status 'unknown') -Options $script:Opts `
                 -WokeAt $woke -Now $woke.AddMinutes(30)
        $s.action | Should -Be 'restart-unconfirmed'
        $s.detail | Should -BeLike '*without confirming the window rolled*'
    }

    It 're-arms from a current reading still at the limit, pinned to its reset time' {
        $woke  = [datetime]::UtcNow
        $reset = $woke.AddHours(1)
        $s = Get-WatchWakeStep -Reading (New-Reading 92 -ResetsAt $reset.ToString('o')) -Options $script:Opts `
                 -WokeAt $woke -Now $woke.AddMinutes(40)
        $s.action | Should -Be 'pause'
        ([datetimeoffset]::Parse($s.wakeAt).UtcDateTime - $reset).TotalMinutes | Should -BeGreaterOrEqual 4.9
    }
}

Describe 'a pause rescues the gate''s commits first, and a restart carries what survived' {
    BeforeAll {
        function New-Repo {
            $d = New-CaseDir
            git init -q -b main $d
            git -C $d config user.name 'Test'; git -C $d config user.email 'test@example.invalid'
            Set-Content -LiteralPath (Join-Path $d 'a.txt') -Value 'a'
            git -C $d add -A; git -C $d commit -q -m 'base'
            $d
        }
    }

    It 'fetches a commit only the gate mirror holds into a ref named for the task and the moment' {
        $repo = New-Repo
        $mirrors = New-CaseDir
        $mirror = Join-Path $mirrors 'abc123.git'
        git clone -q --bare $repo $mirror
        $work = New-CaseDir
        git clone -q $mirror $work
        git -C $work config user.name 'Test'; git -C $work config user.email 'test@example.invalid'
        Set-Content -LiteralPath (Join-Path $work 'b.txt') -Value 'fix'
        git -C $work add -A; git -C $work commit -q -m 'gate fix'
        git -C $work push -q origin HEAD:refs/heads/gate-run 2>&1 | Out-Null
        $head = (git -C $work rev-parse HEAD).Trim()

        $r = Save-WatchGateRescue -RepoPath $repo -Head $head -Task 'T-1001' -MirrorRoot $mirrors -At ([datetime]'2026-10-22T02:30:00Z')
        $r.ref  | Should -Be 'refs/gate/T-1001-20261022T0230'
        (git -C $repo rev-parse $r.ref).Trim() | Should -Be $head
    }

    It 'looks in the gate''s own mirrors under the profile when no mirror root is named' {
        $repo = New-Repo
        $profileDir = New-CaseDir
        $mirror = Join-Path $profileDir '.no-mistakes' 'repos' 'abc123.git'
        git clone -q --bare $repo $mirror
        $work = New-CaseDir
        git clone -q $mirror $work
        git -C $work config user.name 'Test'; git -C $work config user.email 'test@example.invalid'
        Set-Content -LiteralPath (Join-Path $work 'b.txt') -Value 'fix'
        git -C $work add -A; git -C $work commit -q -m 'gate fix'
        git -C $work push -q origin HEAD:refs/heads/gate-run 2>&1 | Out-Null
        $head = (git -C $work rev-parse HEAD).Trim()

        $saved = $env:USERPROFILE; $savedUnixHome = $env:HOME
        try {
            if ($IsWindows) { $env:USERPROFILE = $profileDir } else { $env:HOME = $profileDir }
            $r = Save-WatchGateRescue -RepoPath $repo -Head $head -Task 'T-1001'
        } finally { $env:USERPROFILE = $saved; $env:HOME = $savedUnixHome }
        $r.from | Should -Be $mirror
        (git -C $repo rev-parse $r.ref).Trim() | Should -Be $head
    }

    # With no home directory there is nowhere the gate's mirrors could be, and a mirror root
    # invented here would be searched, found empty, and reported as "no mirror holds the commit".
    It 'refuses, naming the missing variable, when there is no home directory to find the mirrors in' {
        $repo = New-Repo
        $saved = $env:HOME
        try {
            Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
            $env:HOME = ''
            { Save-WatchGateRescue -RepoPath $repo -Head ('a' * 40) -Task 'T-1001' } |
                Should -Throw '*HOME environment variable is not set*'
        } finally { $env:HOME = $saved }
    }

    It 'writes the ref directly when the repository already has the commit' {
        $repo = New-Repo
        $head = (git -C $repo rev-parse HEAD).Trim()
        (Save-WatchGateRescue -RepoPath $repo -Head $head -Task 'T-1001' -MirrorRoot (New-CaseDir)).from |
            Should -Be 'repository'
    }

    It 'never overwrites an earlier rescue' {
        $repo = New-Repo
        $head = (git -C $repo rev-parse HEAD).Trim()
        $at = [datetime]'2026-10-22T02:30:00Z'
        $null = Save-WatchGateRescue -RepoPath $repo -Head $head -Task 'T-1001' -At $at -MirrorRoot (New-CaseDir)
        { Save-WatchGateRescue -RepoPath $repo -Head $head -Task 'T-1001' -At $at -MirrorRoot (New-CaseDir) } |
            Should -Throw '*already exists*'
    }

    It 'refuses a commit nothing holds, and a head that is not a full commit id' {
        $repo = New-Repo
        { Save-WatchGateRescue -RepoPath $repo -Head ('b' * 40) -Task 'T-1001' -MirrorRoot (New-CaseDir) } |
            Should -Throw '*could not be rescued*'
        { Save-WatchGateRescue -RepoPath $repo -Head 'abc' -Task 'T-1001' -MirrorRoot (New-CaseDir) } |
            Should -Throw '*not a full commit id*'
    }

    It 'resumes a parked or running run, starts fresh after a failed one, and will not guess' {
        Get-WatchResumeChoice -GateState ([pscustomobject]@{ status = 'has-run'; isParked = $true; runStatus = 'running' }) | Should -Be 'resume'
        Get-WatchResumeChoice -GateState ([pscustomobject]@{ status = 'has-run'; isParked = $false; runStatus = 'failed' }) | Should -Be 'fresh'
        Get-WatchResumeChoice -GateState ([pscustomobject]@{ status = 'no-run'; isParked = $false; runStatus = '' }) | Should -Be 'fresh'
        Get-WatchResumeChoice -GateState ([pscustomobject]@{ status = 'unreadable'; isParked = $false; runStatus = '' }) | Should -Be 'unknown'
        Get-WatchResumeChoice -GateState ([pscustomobject]@{ status = 'has-run'; isParked = $false; runStatus = 'odd' }) | Should -Be 'unknown'
    }

    It 'builds a restart prompt carrying all four things' {
        $p = New-WatchRestartPrompt -RescueRef 'refs/gate/T-1001-20261022T0230' -Resume 'fresh' `
                -Directions @('Keep the header copy as the King wrote it.') -Settled @('The flaky test is a timing race.')
        $p | Should -BeLike '*refs/gate/T-1001-20261022T0230*'
        $p | Should -BeLike '*Start a fresh gate run*'
        $p | Should -BeLike '*Keep the header copy as the King wrote it.*'
        $p | Should -BeLike '*do not re-investigate: The flaky test is a timing race.*'
    }

    It 'refuses a restart prompt with a part left out unless it is said to be empty' {
        { New-WatchRestartPrompt -RescueRef 'refs/gate/x' -Resume 'fresh' -Settled @('x') } | Should -Throw '*standing direction*'
        { New-WatchRestartPrompt -RescueRef 'refs/gate/x' -Resume 'fresh' -Directions @('x') } | Should -Throw '*settled*'
        { New-WatchRestartPrompt -RescueRef '' -Resume 'fresh' -NoDirections -NothingSettled } | Should -Throw '*rescued*'
        { New-WatchRestartPrompt -RescueRef 'refs/gate/x' -Resume 'unknown' -NoDirections -NothingSettled } | Should -Throw '*not settled*'
        New-WatchRestartPrompt -RescueRef '' -Resume 'resume' -NoDirections -NothingSettled -NothingRescued |
            Should -BeLike '*resume it*'
    }

    It 'dismisses the usage-limit dialog with Escape and nothing else' {
        Mock -ModuleName NightsWatch Read-HerdrAgentScreen { [pscustomobject]@{ ok = $true; text = "What do you want to do?`n> 1. Stop and wait for limit to reset`n  2. Ask your admin" } }
        Mock -ModuleName NightsWatch Send-HerdrKeys { }
        (Clear-WatchLimitDialog -Name 'T-1001').dismissed | Should -BeTrue
        Should -Invoke -ModuleName NightsWatch Send-HerdrKeys -Times 1 -ParameterFilter { @($Keys) -join ',' -eq 'escape' }
    }

    It 'leaves any other prompt alone' {
        Mock -ModuleName NightsWatch Read-HerdrAgentScreen { [pscustomobject]@{ ok = $true; text = "> 1. Rewrite the parser`n  2. Chat about this`n  Enter to select" } }
        Mock -ModuleName NightsWatch Send-HerdrKeys { }
        (Clear-WatchLimitDialog -Name 'T-1001').dismissed | Should -BeFalse
        Should -Invoke -ModuleName NightsWatch Send-HerdrKeys -Times 0
    }

    It 'reads only the live screen, so a dialog left in scrollback is not dismissed' {
        Mock -ModuleName NightsWatch Read-HerdrAgent { "> 1. Stop and wait for limit to reset" }
        Mock -ModuleName NightsWatch Read-HerdrAgentScreen { [pscustomobject]@{ ok = $true; text = "Working on the parser" } }
        Mock -ModuleName NightsWatch Send-HerdrKeys { }
        (Clear-WatchLimitDialog -Name 'T-1001').dismissed | Should -BeFalse
        Should -Invoke -ModuleName NightsWatch Send-HerdrKeys -Times 0
    }

    It 'sends nothing when the live screen cannot be read' {
        Mock -ModuleName NightsWatch Read-HerdrAgentScreen { [pscustomobject]@{ ok = $false; text = '' } }
        Mock -ModuleName NightsWatch Send-HerdrKeys { }
        (Clear-WatchLimitDialog -Name 'T-1001').dismissed | Should -BeFalse
        Should -Invoke -ModuleName NightsWatch Send-HerdrKeys -Times 0
    }
}

Describe 'a parked lane is recorded once, not once per wait' {
    It 'writes a record the first time and nothing for the same fact again' {
        $root = New-CaseDir
        $flag = Join-Path $root 'state\.afk'
        New-Item -ItemType Directory -Force -Path (Split-Path $flag) | Out-Null
        Set-Content -LiteralPath $flag -Value "since: 2026-10-22T01:00:00Z`nnote: nights-watch"
        $data = Join-Path $root 'data'

        $a = Write-WatchRecordOnce -Kind waiting -Text 'T-1001 is parked on decision T-1001-hero-copy' -Worker 'T-1001' -FlagPath $flag -DataPath $data
        $b = Write-WatchRecordOnce -Kind waiting -Text 'T-1001 is parked on decision T-1001-hero-copy' -Worker 'T-1001' -FlagPath $flag -DataPath $data
        $c = Write-WatchRecordOnce -Kind waiting -Text 'T-1002 is parked on decision T-1002-x' -Worker 'T-1002' -FlagPath $flag -DataPath $data
        $a.written | Should -BeTrue
        $b.written | Should -BeFalse
        $c.written | Should -BeTrue
        (Get-AwayDigest -FlagPath $flag -DataPath $data).count | Should -Be 2
    }
}
