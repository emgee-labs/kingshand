#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\Usage.psm1 is exercised here against a mocked probe. Nothing below reaches the network, needs a
# subscription or spends usage, and the one file the reader writes - its gate file - is pointed at a
# fresh path under the test drive for every case.
#
# `Invoke-UsageProbe` is the module's one boundary to the outside world - every reading goes through
# it - so mocking it is what makes the whole answer testable, including the cases that matter most:
# the ones where nothing answers at all. By default it is mocked to fail, and each case that wants an
# answer says what the probe printed.
#
# The rule most of these defend is one line: an unanswered question is `unknown` and `percent` stays
# unset. Zero is the fabrication that costs the most here, because it reads as a wide open window
# and would wave through the dispatch this module exists to refuse.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Usage.psm1" -Force

    # The real probe boundary, taken before the mock below replaces it, for the cases that drive it
    # against a stand-in rather than mocking it.
    $script:RealInvokeUsageProbe = (Get-Command -Module Usage -Name Invoke-UsageProbe).ScriptBlock

    $script:TempFixtures = [System.Collections.Generic.List[string]]::new()

    function New-TempFixtureDir {
        param([string]$Prefix = 'usage-')
        $p = Join-Path ([System.IO.Path]::GetTempPath()) ($Prefix + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $p | Out-Null
        $script:TempFixtures.Add($p)
        $p
    }

    # A fleet row in the shape Get-CrewStatus.ps1 emits. Only the fields the pulse reads are set,
    # because a fixture carrying fields nothing looks at proves nothing about either.
    function New-FleetRow {
        param(
            [string]$Ticket,
            [string]$Stage = 'implementing',
            [bool]$Live = $true,
            [string]$AgentState = 'working',
            [string]$Id = ''
        )
        [pscustomobject]@{
            id = if ($Id) { $Id } else { "w-$Ticket" }
            ticket = $Ticket; repo = 'C:\repo'; stage = $Stage
            live = $Live; agentState = $AgentState; agentStatus = ''; waitingOn = ''
        }
    }

    # What Get-HerdrLiveness answers, in its own shape. A case that hands the pulse a fleet mocks the
    # liveness read as live, so the fleet rows' own `live` flags are what decide; the cases about
    # liveness itself pass a state of their own.
    function New-LivenessAnswer {
        param([string]$State = 'live', [string]$Read = '', [string]$Evidence = '')
        [pscustomobject]@{ state = $State; workers = @(); read = $Read; evidence = $Evidence }
    }

    # What a worker's own gate run is doing, in Get-GateRunState's shape. A case about something
    # else mocks the gate seam to answer no run on the branch, which leaves a worker still on its
    # own work `working`; the cases about the phase pass their own.
    function New-GateAnswer {
        param([string]$Status = 'no-run', [string]$Signal = 'no-run-reported',
              [string]$Outcome = '', [bool]$Parked = $false)
        [pscustomobject]@{ status = $Status; signal = $Signal; detail = 'x'
                           outcome = $Outcome; isParked = $Parked }
    }

    # The probe's stdout in the shape measured on this machine: an init line, the event, a result.
    # Fractions, not percentages - 0.08 is eight percent - and epoch seconds for the resets.
    #
    # A reset is RELATIVE TO NOW, NEVER A FIXED DATE: a window only counts while its reset is still
    # ahead, so a fixture pinned to a literal timestamp passes until that moment arrives and then
    # fails for everyone afterwards. A reset passed as $null leaves the field out, and anything else
    # is written as given, so a case can hand the reader a reset time that is not a number.
    function New-ProbeOutput {
        param(
            [object]$FiveHour = 0.08,
            [object]$SevenDay = 0.33,
            [object]$FiveHourResets = ([datetimeoffset]::UtcNow.AddHours(3).ToUnixTimeSeconds()),
            [object]$SevenDayResets = ([datetimeoffset]::UtcNow.AddDays(4).ToUnixTimeSeconds()),
            [switch]$NoSevenDay,
            # The spend cap at 100 percent with no reset, which is real on this machine and must
            # never decide the answer: taking the worst window would refuse every dispatch.
            [switch]$WithSpendCap,
            [switch]$NoEvent,
            [switch]$NoUnified,
            [switch]$NoAccountWindows
        )
        $lines = @('{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}')
        if (-not $NoEvent) {
            $info = [ordered]@{ status = 'allowed'; rateLimitType = 'five_hour' }
            if (-not $NoUnified) {
                $unified = [ordered]@{}
                if ($NoAccountWindows) {
                    $unified['some_new_window'] = @{ utilization = 0.5 }
                } else {
                    $five = [ordered]@{ utilization = $FiveHour }
                    if ($null -ne $FiveHourResets) { $five['resetsAt'] = $FiveHourResets }
                    $unified['five_hour'] = $five
                    if (-not $NoSevenDay) {
                        $seven = [ordered]@{ utilization = $SevenDay }
                        if ($null -ne $SevenDayResets) { $seven['resetsAt'] = $SevenDayResets }
                        $unified['seven_day'] = $seven
                    }
                }
                if ($WithSpendCap) { $unified['extra_usage'] = @{ utilization = 1.0 } }
                $info['unifiedWindows'] = $unified
            }
            $lines += (@{ type = 'rate_limit_event'; rate_limit_info = $info } | ConvertTo-Json -Depth 8 -Compress)
        }
        $lines += '{"type":"result","subtype":"success","result":"ok"}'
        $lines -join "`n"
    }
    function New-ProbeOk   { param([string]$Value, [int]$ExitCode = 0, [string]$Error = '') [pscustomobject]@{ ok = $true; value = $Value; exitCode = $ExitCode; error = $Error } }
    function New-ProbeFail { param([string]$Error = 'the usage probe did not answer within 45 seconds and was stopped') [pscustomobject]@{ ok = $false; value = ''; exitCode = $null; error = $Error } }

    # A gate file of a case's own, so one case's hold or history is never another's.
    function New-GatePath { Join-Path (New-TempFixtureDir -Prefix 'usage-gate-') 'state\usage-gate.json' }

    # EVERY CASE STARTS WITH A PROBE THAT FAILS AND A GATE FILE NOBODY ELSE HAS SEEN. Nothing reaches
    # the real Claude Code, and nothing writes into the installation's own state\. The default path
    # is fresh on every call, so a hold one case set never stands in front of the next; a case about
    # the hold or the climb passes -StatePath and keeps one file throughout.
    Mock -ModuleName Usage Get-UsageStatePath { New-GatePath }
    Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeFail 'the usage probe is not run in this test' }
}

AfterAll {
    foreach ($p in $script:TempFixtures) {
        if (Test-Path -LiteralPath $p) {
            Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    $script:TempFixtures.Clear()
}

Describe 'Get-UsageWindow answers, or says plainly that it cannot' {

    Context 'when the probe reports the account' {
        It 'reads the percentage from the account window nearest its limit' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -NoSevenDay) }

            $r = Get-UsageWindow
            $r.status  | Should -Be 'has-usage'
            $r.signal  | Should -Be 'driving-window'
            $r.source  | Should -Be 'probe'
            $r.percent | Should -Be 4
            $r.window  | Should -Be 'five_hour'
        }

        # THE MEASURED TRAP, AND THE ONE CASE THE KING ASKED FOR BY NAME. `extra_usage` on this
        # machine reports 100 percent used with no reset time at all. Take the worst percentage
        # across the whole list and the answer is 100 for ever, which blocks every dispatch
        # permanently - the hard block this guard is written never to perform.
        It 'never lets a hundred-percent window with no reset time decide the answer' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -NoSevenDay -WithSpendCap)
            }

            $r = Get-UsageWindow
            $r.percent | Should -Be 4 -Because 'the spend cap in the fixture sits at 100 with no reset'
            $r.window  | Should -Not -Be 'extra_usage'
            $r.percent | Should -BeLessThan 90 -Because 'this reading must not refuse a dispatch'
        }

        It 'carries the reset time and says it in words a person can read' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -NoSevenDay) }

            $r = Get-UsageWindow
            $r.resetsAt | Should -Not -BeNullOrEmpty
            $r.detail   | Should -BeLike '*resets at*'
            $r.detail   | Should -BeLike '*session window*' -Because 'the detail is read out to a person'
        }

        # THE SESSION WINDOW AND THE WEEK ARE CONSIDERED TOGETHER. An overnight run sits comfortably
        # inside a five-hour window while burning the week, and the weekly window resets in days
        # rather than hours, so tripping that one costs far more.
        It 'is driven by the week when the week is nearer its limit than the session' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.12 -SevenDay 0.61) }

            $r = Get-UsageWindow
            $r.status  | Should -Be 'has-usage'
            $r.percent | Should -Be 61 -Because 'the weekly window in the fixture sits at 61'
            $r.window  | Should -Be 'seven_day'
            $r.detail  | Should -BeLike '*weekly window*'
            $r.detail  | Should -BeLike '*nearest its limit*'
        }

        It 'is driven by the session when the session is nearer its limit than the week' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.77 -SevenDay 0.61) }

            $r = Get-UsageWindow
            $r.percent | Should -Be 77
            $r.window  | Should -Be 'five_hour'
        }

        # A window whose reset has already passed describes a pool that has rolled, so its
        # percentage is about a window that is over rather than the one running now. It is the one
        # thing still discarded, and even this one is discarded out loud.
        It 'ignores a window whose reset time has already passed, and says it did' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.95 -SevenDay 0.61 `
                                             -FiveHourResets ([datetimeoffset]::UtcNow.AddHours(-1).ToUnixTimeSeconds()))
            }

            $r = Get-UsageWindow
            $r.percent | Should -Be 61 -Because 'the spent session window has rolled and does not count'
            $r.window  | Should -Be 'seven_day'
            $r.detail  | Should -BeLike '*session window was left out*'
            $r.detail  | Should -BeLike '*already passed*'
        }

        # THE FAILURE THIS CLOSES, IN THE SHAPE IT WAS FOUND IN. An account window with a readable
        # percentage and no reset time used to be dropped whole, so a session window at 95 percent
        # vanished and the reader answered a confident 30 from the week - and a worker was
        # dispatched into a window that was nearly spent. The percentage is what bounds the
        # dispatch and it was read perfectly well; only the claim about when it clears was lost.
        It 'keeps an account window that reports a percentage with no reset time' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.95 -FiveHourResets $null -SevenDay 0.30)
            }

            $r = Get-UsageWindow
            $r.status   | Should -Be 'has-usage'
            $r.percent  | Should -Be 95 -Because 'the window nearest its limit still decides'
            $r.window   | Should -Be 'five_hour'
            $r.resetsAt | Should -Be '' -Because 'only when it clears was unreadable'
            $r.detail   | Should -BeLike '*no reset time this could read*'
        }

        # The same rule from the other side, and the direction that actually costs something: the
        # weekly window at 95 percent with no reset must not disappear behind a comfortable 10
        # percent from the session.
        It 'is still driven by the week when the week has no reset time and is nearer its limit' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.10 -SevenDay 0.95 -SevenDayResets $null)
            }

            $r = Get-UsageWindow
            $r.percent | Should -Be 95
            $r.window  | Should -Be 'seven_day'
            $r.detail  | Should -BeLike '*weekly window carries no reset time this could read*'
        }

        # An unreadable reset time is the same fact as an absent one: the number stands and only
        # the time is lost.
        It 'keeps the percentage when the reset time is there and cannot be read' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -FiveHourResets 'whenever' -NoSevenDay)
            }

            $r = Get-UsageWindow
            $r.status   | Should -Be 'has-usage'
            $r.percent  | Should -Be 4
            $r.resetsAt | Should -Be ''
            $r.detail   | Should -BeLike '*no reset time this could read*'
            $r.detail   | Should -Not -BeLike '*resets at*'
        }

        It 'reports unknown when every account window has already reset' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -NoSevenDay `
                                             -FiveHourResets ([datetimeoffset]::UtcNow.AddHours(-1).ToUnixTimeSeconds()))
            }

            $r = Get-UsageWindow
            $r.status       | Should -Be 'unknown'
            $r.signal       | Should -Be 'no-applicable-window'
            $r.percent      | Should -BeNullOrEmpty
            $r.floorPercent | Should -BeNullOrEmpty
            $r.detail       | Should -BeLike '*session window was left out*'
        }

        It 'turns a fraction into a percentage and an epoch into a reset time' {
            $reset = [datetimeoffset]::UtcNow.AddHours(2)
            $p = ConvertFrom-UsageProbe -Value (New-ProbeOutput -FiveHour 0.5 -FiveHourResets $reset.ToUnixTimeSeconds())
            $p.ok | Should -BeTrue
            $five = @($p.windows | Where-Object { $_.id -eq 'five_hour' })[0]
            $five.percentUsed | Should -Be 50
            ([datetimeoffset]::Parse($five.resetsAt) - $reset).TotalSeconds | Should -BeLessThan 1
        }

        It 'pairs the reading with the active account' {
            Mock -ModuleName Usage Get-ActiveAccountName { 'personal' }
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput) }
            (Get-UsageWindow).account | Should -Be 'personal'
        }

        # The fully-spent case has never been seen, and a turn refused at the limit may still exit
        # non-zero after printing the event. What it printed is read; nothing is assumed from the code.
        It 'reads the event from a probe that exited non-zero after printing it' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 1.0 -SevenDay 0.4) -ExitCode 1 }
            $r = Get-UsageWindow
            $r.status  | Should -Be 'has-usage'
            $r.percent | Should -Be 100
        }

        # The fields a caller used to read off the fallback tool's answer are still there, and empty,
        # so a caller that reads them finds the field rather than an error.
        It 'still carries every field a caller reads, with nothing stamped where the probe stamps nothing' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput) }
            $r = Get-UsageWindow
            foreach ($f in @('status', 'signal', 'percent', 'floorPercent', 'stale', 'detail', 'resetsAt',
                             'window', 'windows', 'account', 'generatedAt', 'schemaVersion', 'source',
                             'previous', 'takenAt')) {
                $r.PSObject.Properties.Name | Should -Contain $f
            }
            $r.generatedAt   | Should -Be ''
            $r.schemaVersion | Should -Be ''
            $r.stale         | Should -BeFalse
        }
    }

    # THE PROBE IS THE ONLY SOURCE, so each of these is the whole answer: `unknown`, the signal
    # `probe-failed`, no percentage and no floor, and the detail saying what the probe said.
    Context 'when the probe cannot answer - one case per failure path, with the failure forced' {
        BeforeAll {
            function Assert-ProbeFailed {
                param($Reading, [string]$Says)
                $Reading.status       | Should -Be 'unknown'
                $Reading.signal       | Should -Be 'probe-failed'
                $Reading.percent      | Should -BeNullOrEmpty -Because 'a fabricated 0 reads as a wide open window'
                $Reading.floorPercent | Should -BeNullOrEmpty
                $Reading.source       | Should -Be ''
                $Reading.detail       | Should -BeLike 'How much of the usage window is spent could not be established: *'
                $Reading.detail       | Should -BeLike "*$Says*"
            }
        }

        It 'reports unknown when the probe printed no rate_limit_event' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -NoEvent) }
            Assert-ProbeFailed (Get-UsageWindow) 'no rate_limit_event'
        }

        It 'reports unknown when the event carries no unifiedWindows, and names its status' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -NoUnified) }
            Assert-ProbeFailed (Get-UsageWindow) 'no unifiedWindows (its status was allowed)'
        }

        # An empty answer is the one that switches every guard off quietly, so the probe never
        # gives it: a renamed window is a failed probe, not an account with nothing to report.
        It 'reports unknown rather than settling on no windows when neither account window is there' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -NoAccountWindows) }
            $r = Get-UsageWindow
            $r.status | Should -Not -Be 'no-usage'
            Assert-ProbeFailed $r 'neither the session nor the weekly window'
        }

        It 'reports unknown, never reading zero, when a utilization is not a number' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 'lots') }
            Assert-ProbeFailed (Get-UsageWindow) 'not a fraction this can read'
        }

        It 'reports unknown when a utilization is negative' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -SevenDay -0.2) }
            Assert-ProbeFailed (Get-UsageWindow) 'weekly window that is not a fraction this can read'
        }

        It 'never reads a true as one percent spent' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour $true) }
            Assert-ProbeFailed (Get-UsageWindow) 'not a fraction this can read'
        }

        It 'reports unknown when the probe timed out' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeFail }
            Assert-ProbeFailed (Get-UsageWindow) 'did not answer within 45 seconds'
        }

        It 'reports unknown, naming what it said, when the probe exited non-zero with no event' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -NoEvent) -ExitCode 1 -Error 'not logged in'
            }
            Assert-ProbeFailed (Get-UsageWindow) 'exited 1 saying: not logged in'
        }

        It 'reports unknown when Claude Code is not there to run' {
            Mock -ModuleName Usage Get-UsageProbeCommandPath { $null }
            $p = & $script:RealInvokeUsageProbe
            $p.ok    | Should -BeFalse
            $p.error | Should -BeLike '*Claude Code was not found*'

            $script:Hint = $p.error
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeFail $script:Hint }
            Assert-ProbeFailed (Get-UsageWindow) 'Claude Code was not found'
        }

        It 'never reports zero percent as a stand-in for not knowing' {
            foreach ($reply in @(
                { New-ProbeFail },
                { New-ProbeOk 'not json' },
                { New-ProbeOk '' },
                { New-ProbeOk (New-ProbeOutput -NoEvent) },
                { New-ProbeOk (New-ProbeOutput -NoAccountWindows) }
            )) {
                Mock -ModuleName Usage Invoke-UsageProbe $reply
                $r = Get-UsageWindow
                $r.status  | Should -Not -Be 'has-usage'
                $r.status  | Should -Not -Be 'no-usage'
                $r.percent | Should -BeNullOrEmpty -Because 'a fabricated 0 reads as a wide open window'
            }
        }

        # THE CATCH-ALL. Dispatch-Worker.ps1 calls Get-UsageWindow as the first check of a dispatch,
        # under $ErrorActionPreference = 'Stop', so an exception out of the reader would not degrade
        # to a warning - it would stop the dispatch outright, turning a guard written to fail OPEN
        # into the hard block the design rules out. Tested by making the boundary itself fail in a
        # way nothing below anticipates.
        It 'answers unknown rather than throwing when the boundary itself fails unexpectedly' {
            Mock -ModuleName Usage Invoke-UsageProbe { throw 'the temp directory is gone' }

            { Get-UsageWindow } | Should -Not -Throw

            $r = Get-UsageWindow
            $r.status  | Should -Be 'unknown'
            $r.signal  | Should -Be 'lookup-failed'
            $r.percent | Should -BeNullOrEmpty
            $r.window  | Should -Be ''
            $r.detail  | Should -BeLike '*the temp directory is gone*'
        }

        # The consequence, in the words the King reads: the pulse says the usage is unknown.
        It 'says the usage is unknown in the pulse rather than any number' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -NoEvent) }
            Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
            Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
            Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
            InModuleScope Usage { $script:LastSpoken = $null }

            Get-UsagePulse | Should -Be 'usage unknown - 1 running: kh working'
        }
    }
}

# THE FALLBACK TOOL WAS REMOVED ON 2026-11-15. A user's gate file may still carry what it wrote -
# the stamp of when it was last asked, and history entries it answered - and that file is theirs:
# it is read, its old fields ignored, and nothing is migrated or deleted.
Describe 'The gate file an earlier version wrote' {
    BeforeAll {
        function New-OldGateFile {
            param([string]$Path, [object]$Hold = $null, [object[]]$History = @())
            New-Item -ItemType Directory -Force -Path (Split-Path $Path -Parent) | Out-Null
            [ordered]@{
                owner           = 'kingshand-usage-gate'
                fallbackAskedAt = [datetimeoffset]::UtcNow.AddMinutes(-3).ToString('o')
                hold            = $Hold
                history         = @($History)
            } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path -Encoding utf8
        }
    }
    # The fixtures below are written for no account, so the reader is told it has none.
    BeforeEach { Mock -ModuleName Usage Get-ActiveAccountName { '' } }

    It 'reads a record still carrying the old fields without failing, and probes as normal' {
        $path  = New-GatePath
        $script:Reset = [datetimeoffset]::UtcNow.AddHours(3)
        $reset = $script:Reset
        New-OldGateFile -Path $path -History @(
            @{ account = ''; window = 'five_hour'; percent = 41; resetsAt = $reset.ToString('o')
               takenAt = [datetimeoffset]::UtcNow.AddMinutes(-20).ToString('o'); source = 'quota-axi' }
        )
        Mock -ModuleName Usage Invoke-UsageProbe {
            New-ProbeOk (New-ProbeOutput -FiveHour 0.45 -SevenDay 0.1 -FiveHourResets $script:Reset.ToUnixTimeSeconds())
        }

        $r = Get-UsageWindow -StatePath $path
        $r.status  | Should -Be 'has-usage'
        $r.source  | Should -Be 'probe'
        $r.percent | Should -Be 45
        $r.previous.percent | Should -Be 41 -Because 'an old reading of the same window is still a baseline'
        Should -Invoke -ModuleName Usage Invoke-UsageProbe -Times 1 -Exactly

        $after = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $after.owner | Should -Be 'kingshand-usage-gate'
        $after.PSObject.Properties.Name | Should -Contain 'fallbackAskedAt' -Because 'the old field is left alone, not migrated'
        @($after.history).Count | Should -Be 2
    }

    It 'still honours a hold an earlier version recorded' {
        $path = New-GatePath
        New-OldGateFile -Path $path -Hold @{
            account = ''; window = 'five_hour'; percent = 93
            resetsAt = [datetimeoffset]::UtcNow.AddHours(1).ToString('o')
            takenAt  = [datetimeoffset]::UtcNow.AddMinutes(-5).ToString('o'); source = 'quota-axi'
        }

        $r = Get-UsageWindow -StatePath $path
        $r.signal       | Should -Be 'held-at-limit'
        $r.floorPercent | Should -Be 93
        Should -Invoke -ModuleName Usage Invoke-UsageProbe -Times 0 -Exactly
    }

    It 'probes as normal when the old record holds nothing it reads' {
        $path = New-GatePath
        New-OldGateFile -Path $path
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.2 -SevenDay 0.1) }

        (Get-UsageWindow -StatePath $path).percent | Should -Be 20
    }
}

Describe 'The gate file is changed under a lock, and only when it is this reader''s own' {
    # THE POINT OF THE FILE. The pulse, night's watch and a dispatch are separate processes, and a
    # hold kept in memory would hold only the one keeping it. A second process sees this one's hold.
    It 'shows a hold this process recorded to another process' {
        $path = New-GatePath
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.92 -SevenDay 0.4) }
        (Get-UsageWindow -StatePath $path).percent | Should -Be 92

        $module = (Resolve-Path "$PSScriptRoot\..\bin\Usage.psm1").Path
        $script = "Import-Module '$($module.Replace("'", "''"))'; " +
                  "`$env:KINGSHAND_USAGE_PROBE_COMMAND = 'no-such-probe-binary'; " +
                  "(Get-UsageWindow -StatePath '$($path.Replace("'", "''"))').signal"
        $other = & pwsh -NoProfile -NonInteractive -Command $script
        "$other".Trim() | Should -Be 'held-at-limit'
    }

    It 'refuses rather than waits for ever when the gate file is locked by another process' {
        $path = New-GatePath
        $null = Update-UsageGateState -Path $path
        $held = [System.IO.File]::Open("$path.lock", 'Open', 'ReadWrite', 'None')
        try {
            $r = Update-UsageGateState -Path $path -Change { param($s) $s['hold'] = $null }
            $r.ok      | Should -BeFalse
            $r.problem | Should -BeLike '*stayed locked*'
        } finally { $held.Dispose() }
    }

    # A locked gate file costs the hold and the baseline, never the reading.
    It 'still answers from the probe when the gate file cannot be used' {
        $path = New-GatePath
        $null = Update-UsageGateState -Path $path
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.3 -SevenDay 0.1) }
        $held = [System.IO.File]::Open("$path.lock", 'Open', 'ReadWrite', 'None')
        try {
            $r = Get-UsageWindow -StatePath $path
            $r.status  | Should -Be 'has-usage'
            $r.percent | Should -Be 30
        } finally { $held.Dispose() }
    }

    # A process killed mid-write must never leave partial JSON the owner check then refuses for
    # good, so the record is written whole beside the file and renamed over it - and the temp file
    # is never left behind, whether the write happened or was refused.
    It 'replaces the record whole, leaving no temp file after a write or a refused write' {
        $path = New-GatePath
        $dir  = Split-Path $path -Parent
        (Update-UsageGateState -Path $path -Change { param($s) $s['hold'] = @{ percent = 1 } }).ok | Should -BeTrue
        (Update-UsageGateState -Path $path -Change { param($s) $s['hold'] = @{ percent = 2 } }).ok | Should -BeTrue
        (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).hold.percent | Should -Be 2
        @(Get-ChildItem -LiteralPath $dir -Filter '*.tmp').Count | Should -Be 0

        # A rename that fails - here because a directory sits where the record goes - takes its
        # temp file with it.
        $blocked = Join-Path (New-TempFixtureDir) 'usage-gate.json'
        New-Item -ItemType Directory -Path $blocked | Out-Null
        (Update-UsageGateState -Path $blocked -Change { param($s) $s['hold'] = @{ percent = 1 } }).ok | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Split-Path $blocked -Parent) -Filter '*.tmp').Count | Should -Be 0

        '{ "workers": {} }' | Set-Content -LiteralPath $path -Encoding utf8
        (Update-UsageGateState -Path $path -Change { param($s) $s['hold'] = @{ percent = 3 } }).ok | Should -BeFalse
        @(Get-ChildItem -LiteralPath $dir -Filter '*.tmp').Count | Should -Be 0
    }

    # Criterion 8: the gate file cannot land on anything it does not own.
    It 'refuses a path that is not the gate file, and leaves the file there untouched' {
        $dir  = New-TempFixtureDir
        $crew = Join-Path $dir 'crew.json'
        '{ "workers": {} }' | Set-Content -LiteralPath $crew -Encoding utf8
        $before = Get-Content -LiteralPath $crew -Raw

        $u = Update-UsageGateState -Path $crew -Change { param($s) $s['hold'] = @{ percent = 1 } }
        $u.ok      | Should -BeFalse
        $u.problem | Should -BeLike '*has to be named usage-gate.json*'
        Get-Content -LiteralPath $crew -Raw | Should -Be $before
    }

    It 'refuses a file at the gate path that is not its own record, and leaves it untouched' {
        $path = New-GatePath
        New-Item -ItemType Directory -Force -Path (Split-Path $path -Parent) | Out-Null
        '{ "workers": { "T-1": {} } }' | Set-Content -LiteralPath $path -Encoding utf8
        $before = Get-Content -LiteralPath $path -Raw

        $u = Update-UsageGateState -Path $path -Change { param($s) $s['hold'] = @{ percent = 1 } }
        $u.ok      | Should -BeFalse
        $u.problem | Should -BeLike "*not this reader's own record*"
        Get-Content -LiteralPath $path -Raw | Should -Be $before

        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.95 -SevenDay 0.1) }
        (Get-UsageWindow -StatePath $path).percent | Should -Be 95 -Because 'the reading still stands'
        Get-Content -LiteralPath $path -Raw | Should -Be $before -Because 'nor does a reading write over it'
    }
}

Describe 'nothing reads a window from 90 percent until it resets, but the one confirming read' {
    It 'holds a window read at 90 or more, answering from the hold as a floor without probing' {
        $path = New-GatePath
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.92 -SevenDay 0.4) }
        (Get-UsageWindow -StatePath $path).percent | Should -Be 92

        $held = Get-UsageWindow -StatePath $path
        $held.status       | Should -Be 'unknown'
        $held.signal       | Should -Be 'held-at-limit'
        $held.source       | Should -Be 'hold'
        $held.percent      | Should -BeNullOrEmpty
        $held.floorPercent | Should -Be 92
        $held.window       | Should -Be 'five_hour'
        $held.resetsAt     | Should -Not -BeNullOrEmpty
        Should -Invoke -ModuleName Usage Invoke-UsageProbe -Times 1 -Exactly
    }

    It 'takes the confirming read once the reset has passed, and clears the hold when it rolled' {
        $path  = New-GatePath
        $start = [datetimeoffset]::UtcNow
        $script:Clock = $start
        Mock -ModuleName Usage Get-UsageNow { $script:Clock }
        $reset = $start.AddHours(1).ToUnixTimeSeconds()
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.95 -SevenDay 0.4 -FiveHourResets $reset
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk $script:ProbeReply }
        $null = Get-UsageWindow -StatePath $path

        $script:Clock = $start.AddMinutes(59)
        (Get-UsageWindow -StatePath $path).signal | Should -Be 'held-at-limit'

        $script:Clock = $start.AddMinutes(61)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.03 -SevenDay 0.4 -FiveHourResets ($start.AddHours(6).ToUnixTimeSeconds())
        $confirm = Get-UsageWindow -StatePath $path
        $confirm.status | Should -Be 'has-usage'
        $confirm.source | Should -Be 'probe'
        $script:Clock = $start.AddMinutes(62)
        (Get-UsageWindow -StatePath $path).source | Should -Be 'probe' -Because 'the hold was cleared'
        Should -Invoke -ModuleName Usage Invoke-UsageProbe -Times 3 -Exactly
    }

    It 'holds only the account it was read on' {
        $path = New-GatePath
        $script:Account = 'personal'
        Mock -ModuleName Usage Get-ActiveAccountName { $script:Account }
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.93 -SevenDay 0.4) }
        $null = Get-UsageWindow -StatePath $path

        $script:Account = 'office'
        (Get-UsageWindow -StatePath $path).source | Should -Be 'probe'
    }

    # The dispatch refusal acts on a floor exactly as it acts on any floor, so a held window still
    # refuses new work - which is the point of not spending the last tenth on reading it.
    It 'reads nothing at all while held, however many times it is asked' {
        $path = New-GatePath
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.9 -SevenDay 0.4) }
        1..5 | ForEach-Object { $null = Get-UsageWindow -StatePath $path }
        Should -Invoke -ModuleName Usage Invoke-UsageProbe -Times 1 -Exactly
    }
}

Describe 'a reading carries the earlier reading of its window, for the climb' {
    BeforeEach {
        $script:Start = [datetimeoffset]::UtcNow
        $script:Clock = $script:Start
        Mock -ModuleName Usage Get-UsageNow { $script:Clock }
        $script:Reset = $script:Start.AddHours(3).ToUnixTimeSeconds()
    }

    It 'carries the reading taken two minutes earlier from the same window' {
        $path = New-GatePath
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.83 -SevenDay 0.2 -FiveHourResets $script:Reset
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk $script:ProbeReply }
        (Get-UsageWindow -StatePath $path).previous | Should -BeNullOrEmpty -Because 'there is nothing before the first'

        $script:Clock = $script:Start.AddMinutes(2)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.88 -SevenDay 0.2 -FiveHourResets $script:Reset
        $r = Get-UsageWindow -StatePath $path
        $r.previous.percent | Should -Be 83
        $r.previous.window  | Should -Be 'five_hour'
        ([datetimeoffset]::Parse($r.takenAt) - [datetimeoffset]::Parse($r.previous.takenAt)).TotalMinutes |
            Should -Be 2
    }

    It 'takes no baseline from a reading younger than the time to the next read' {
        $path = New-GatePath
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.5 -SevenDay 0.2 -FiveHourResets $script:Reset) }
        $null = Get-UsageWindow -StatePath $path
        $script:Clock = $script:Start.AddMinutes(4)
        (Get-UsageWindow -StatePath $path).previous | Should -BeNullOrEmpty -Because 'under 85 the next read is five minutes away'
    }

    # The pulse, the watch and every dispatch share one history, so a reader out of phase leaves a
    # reading too young to measure from between two that are not. The older one is still found.
    It 'skips a too-young reading from another reader for an older one old enough' {
        $path = New-GatePath
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.83 -SevenDay 0.2 -FiveHourResets $script:Reset
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk $script:ProbeReply }
        $null = Get-UsageWindow -StatePath $path

        $script:Clock = $script:Start.AddMinutes(1)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.86 -SevenDay 0.2 -FiveHourResets $script:Reset
        $null = Get-UsageWindow -StatePath $path

        $script:Clock = $script:Start.AddMinutes(2)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.88 -SevenDay 0.2 -FiveHourResets $script:Reset
        $r = Get-UsageWindow -StatePath $path
        $r.previous.percent | Should -Be 83

        Import-Module "$PSScriptRoot\..\bin\NightsWatch.psm1"
        $step = Get-WatchUsageStep -Reading $r -Options (New-WatchOptions)
        $step.projectedPercent | Should -Be 93
        $step.action           | Should -Be 'pause'
    }

    # Night's watch runs up to eight workers, and each dispatch reads the window too. A burst of
    # them inside one read interval must not push the one reading old enough out of the history.
    It 'keeps a baseline a full interval old behind a burst of dispatches' {
        $path = New-GatePath
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.70 -SevenDay 0.2 -FiveHourResets $script:Reset
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk $script:ProbeReply }
        $null = Get-UsageWindow -StatePath $path

        $script:ProbeReply = New-ProbeOutput -FiveHour 0.72 -SevenDay 0.2 -FiveHourResets $script:Reset
        foreach ($i in 1..10) {
            $script:Clock = $script:Start.AddSeconds(25 * $i)
            $null = Get-UsageWindow -StatePath $path
        }

        $script:Clock = $script:Start.AddMinutes(5)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.75 -SevenDay 0.2 -FiveHourResets $script:Reset
        (Get-UsageWindow -StatePath $path).previous.percent | Should -Be 70
    }

    It 'takes no baseline from before the window reset' {
        $path = New-GatePath
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.5 -SevenDay 0.2 -FiveHourResets $script:Reset
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk $script:ProbeReply }
        $null = Get-UsageWindow -StatePath $path
        $script:Clock = $script:Start.AddMinutes(5)
        $script:ProbeReply = New-ProbeOutput -FiveHour 0.5 -SevenDay 0.2 -FiveHourResets ($script:Start.AddHours(5).ToUnixTimeSeconds())
        (Get-UsageWindow -StatePath $path).previous | Should -BeNullOrEmpty
    }
}

Describe 'the cadence is the King''s, and decided in one place' {
    It 'is five minutes, and two from 85 percent' {
        Get-UsageReadIntervalMinutes -Percent 84.9 | Should -Be 5
        Get-UsageReadIntervalMinutes -Percent 85   | Should -Be 2
        Get-UsageReadIntervalMinutes -Percent 99   | Should -Be 2
        Get-UsageReadIntervalMinutes -Percent $null | Should -Be 5 -Because 'an unknown is not known to be near the limit'
    }
}

Describe 'the probe boundary itself, against a stand-in for Claude Code' {
    BeforeAll {
        $script:StandInDir = New-TempFixtureDir -Prefix 'usage-probe-standin-'
        $script:ArgsFile   = Join-Path $script:StandInDir 'args.txt'
        $script:CwdFile    = Join-Path $script:StandInDir 'cwd.txt'
        $script:Reply      = Join-Path $script:StandInDir 'reply.txt'
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        $script:StandIn = New-TestExecutable -Path (Join-Path $script:StandInDir 'claude-standin') -Cmd @(
            'echo %*>"%KH_TEST_PROBE_ARGS%"',
            'cd>"%KH_TEST_PROBE_CWD%"',
            'if exist "%KH_TEST_PROBE_DIR%\slow" ping -n 30 127.0.0.1 >nul',
            'type "%KH_TEST_PROBE_DIR%\reply.txt"',
            'exit /b 0'
        ) -Sh @(
            # An empty argument is written as "", the way a Windows command line shows it, so the
            # same assertion reads both - and here it proves the empty value arrived as its own.
            'out=""',
            'for a in "$@"; do if [ -z "$a" ]; then out="$out \"\""; else out="$out $a"; fi; done',
            'echo "$out" > "$KH_TEST_PROBE_ARGS"',
            'pwd > "$KH_TEST_PROBE_CWD"',
            'if [ -f "$KH_TEST_PROBE_DIR/slow" ]; then sleep 30; fi',
            'cat "$KH_TEST_PROBE_DIR/reply.txt"'
        )
        (New-ProbeOutput -FiveHour 0.07) | Set-Content -LiteralPath $script:Reply -Encoding utf8
        $script:Saved = @{ cmd = $env:KINGSHAND_USAGE_PROBE_COMMAND }
        $env:KINGSHAND_USAGE_PROBE_COMMAND = $script:StandIn
        $env:KH_TEST_PROBE_ARGS = $script:ArgsFile
        $env:KH_TEST_PROBE_CWD  = $script:CwdFile
        $env:KH_TEST_PROBE_DIR  = $script:StandInDir
    }
    AfterAll {
        $env:KINGSHAND_USAGE_PROBE_COMMAND = $script:Saved.cmd
        Remove-Item Env:\KH_TEST_PROBE_ARGS, Env:\KH_TEST_PROBE_CWD, Env:\KH_TEST_PROBE_DIR -ErrorAction SilentlyContinue
    }

    # Through the real boundary, so the flags that make the probe side-effect free are the flags
    # the stand-in actually received.
    It 'runs with the flags that keep it cheap and side-effect free, from a directory it removes' {
        $p = & $script:RealInvokeUsageProbe
        $p.ok | Should -BeTrue
        (ConvertFrom-UsageProbe -Value $p.value).ok | Should -BeTrue

        $line = Get-Content -LiteralPath $script:ArgsFile -Raw
        foreach ($flag in @('-p', '--output-format stream-json', '--verbose', '--model haiku',
                            '--tools ""', '--strict-mcp-config', '--setting-sources ""', '--safe-mode',
                            '--no-session-persistence', '--disable-slash-commands',
                            '--permission-prompts none', '--no-chrome')) {
            $line.Contains($flag) | Should -BeTrue -Because "the probe passes $flag"
        }
        $cwd = (Get-Content -LiteralPath $script:CwdFile -Raw).Trim()
        $cwd | Should -BeLike '*kh-usage-probe-*'
        Test-Path -LiteralPath $cwd | Should -BeFalse -Because 'the probe leaves nothing on disk'
    }

    It 'stops a probe that does not answer in time, and reports it as a failure' {
        Set-Content -LiteralPath (Join-Path $script:StandInDir 'slow') -Value 'x'
        try {
            $p = & $script:RealInvokeUsageProbe -TimeoutSeconds 2
            $p.ok    | Should -BeFalse
            $p.error | Should -BeLike '*did not answer within 2 seconds*'
        } finally {
            Remove-Item -LiteralPath (Join-Path $script:StandInDir 'slow') -Force
        }
    }
}

# The one check that spends real usage, a few hundred tokens of the cheapest model. Skipped unless
# KINGSHAND_LIVE_USAGE_PROBE is 1, so the suite as everybody runs it never spends anything.
Describe 'the live probe, opt-in' -Skip:("$env:KINGSHAND_LIVE_USAGE_PROBE" -ne '1') {
    It 'reads both windows from the real Claude Code' {
        $p = & $script:RealInvokeUsageProbe
        $parsed = ConvertFrom-UsageProbe -Value $p.value
        $parsed.ok | Should -BeTrue -Because "$($parsed.problem)"
    }
}

Describe 'A number that is not one is no number, and never a percentage' {
    It 'reads the numbers a JSON report actually carries' {
        ConvertTo-UsageNumber 4      | Should -Be 4
        ConvertTo-UsageNumber 96.5   | Should -Be 96.5
        ConvertTo-UsageNumber '37.5' | Should -Be 37.5
        ConvertTo-UsageNumber 0      | Should -Be 0
    }

    It 'refuses everything a percentage cannot be, rather than throwing on it' {
        foreach ($v in @($null, '', '   ', 'plenty', $true, $false, @(1, 2), @{ a = 1 },
                         'NaN', 'Infinity')) {
            ConvertTo-UsageNumber $v | Should -BeNullOrEmpty
        }
    }
}

Describe 'A list comes back as a list, at every size' {
    # Statute's collection-return rule: the list itself on assignment, never $null or a bare item.
    It 'returns <n> recognised account windows as a list on assignment' -TestCases @(
        @{ n = 0 }, @{ n = 1 }, @{ n = 2 }
    ) {
        $later   = [datetimeoffset]::UtcNow.AddHours(2).ToString('o')
        $windows = @(@('five_hour', 'seven_day') | Select-Object -First $n |
            ForEach-Object { [pscustomobject]@{ id = $_; percentUsed = 10; resetsAt = $later } })
        $present = Get-AccountUsageWindows -Windows $windows
        $present -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $present.Count | Should -Be $n
    }
}

Describe 'A timestamp carries its offset, and is never read as local' {
    # THE FAILURE THIS PINS COST A MEASURED RUN ELSEWHERE. Timestamps in this toolchain are UTC, and
    # reading one as if it were local time fails SILENTLY - it does not throw, it just describes a
    # different moment. In the run that found it, a UTC timestamp compared against a local cutoff
    # returned zero rows, which looks exactly like no usage at all.
    #
    # This module's own exposure to it is the reset time, so that is where it is tested: the same
    # instant written in two offsets must come back as one instant, not two.

    It 'reads one instant written in two offsets as the same instant' {
        $utc   = ConvertTo-UsageResetTime '2026-09-05T22:20:00+00:00'
        $other = ConvertTo-UsageResetTime '2026-09-06T03:50:00+05:30'
        ([datetimeoffset]$utc).UtcDateTime | Should -Be ([datetimeoffset]$other).UtcDateTime
    }

    It 'keeps the offset rather than pinning a bare time to whatever zone the machine is in' {
        $iso = ConvertTo-UsageResetTime '2026-09-05T22:20:00+00:00'
        ([datetimeoffset]$iso).UtcDateTime |
            Should -Be ([datetime]::SpecifyKind([datetime]'2026-09-05T22:20:00', 'Utc'))
    }

    It 'says the time to a person in their own zone, from that same instant' {
        $expected = ([datetimeoffset]'2026-09-05T22:20:00+00:00').ToLocalTime().ToString('HH:mm')
        Format-UsageResetTime -IsoTime (ConvertTo-UsageResetTime '2026-09-05T22:20:00+00:00') |
            Should -BeLike "*$expected local time*"
    }

    It 'says nothing at all rather than a wrong time when it cannot be read' {
        Format-UsageResetTime -IsoTime 'whenever' | Should -Be ''
        ConvertTo-UsageResetTime 'whenever'       | Should -Be ''
    }

    # THE SENTENCE THE USER ACTS ON. This is pasted into the dispatch refusal right before "Wait
    # for the window to reset", and the limiting window is not always the five-hour one - a weekly
    # window six days out used to read as a bare "10:00", so the reader waited for this morning and
    # found the window still spent. Nothing errored and no number was wrong, only the sentence.
    It 'says the day as well when the window does not reset today' {
        $days = (Get-Date).Date.AddDays(6).AddHours(10)
        $s = Format-UsageResetTime -IsoTime (([datetimeoffset]$days).ToString('o'))

        $s | Should -BeLike '*10:00 local time*'
        $s | Should -BeLike "*$($days.ToString('MMM'))*" -Because 'the reader has to see which day'
        $s | Should -Not -Be (Format-UsageResetTime `
                -IsoTime (([datetimeoffset]((Get-Date).Date.AddHours(10))).ToString('o')))
    }

    # Decided against the local day rather than a number of hours out, so a reset a few hours from
    # now that lands after midnight still says which day it lands on.
    It 'says the day for a reset that is hours away but on tomorrow' {
        $tomorrow = (Get-Date).Date.AddDays(1).AddHours(1)
        Format-UsageResetTime -IsoTime (([datetimeoffset]$tomorrow).ToString('o')) |
            Should -BeLike '*01:00 local time on *'
    }

    # Shortest in the common case: the five-hour window always resets inside the day, and a date
    # there is noise in a line that is read out loud.
    It 'says only the time when the window resets later today' {
        $today = (Get-Date).Date.AddHours(23).AddMinutes(15)
        $s = Format-UsageResetTime -IsoTime (([datetimeoffset]$today).ToString('o'))

        $s | Should -Be ' It resets at 23:15 local time.'
    }

    # End to end, because the refusal quotes `detail` verbatim and that is where it reached a
    # person. Dated from now rather than from a fixture literal, so this keeps testing what it says
    # it tests as the calendar moves.
    It 'carries the day into the detail a refusal quotes' {
        $days = (Get-Date).Date.AddDays(6).AddHours(10)
        $script:Days = $days
        Mock -ModuleName Usage Invoke-UsageProbe {
            New-ProbeOk (New-ProbeOutput -FiveHour 0.04 -NoSevenDay `
                                         -FiveHourResets ([datetimeoffset]$script:Days).ToUnixTimeSeconds())
        }

        $r = Get-UsageWindow
        $r.status | Should -Be 'has-usage'
        $r.detail | Should -BeLike "*10:00 local time on *$($days.ToString('MMM'))*"
    }
}

Describe 'Which account the reading belongs to' {
    # The reading follows whichever account is active, and on this machine that is swapped by a
    # script of the King's own - so a percentage with no name on it is one the reader cannot place.
    # Everything here reads ONE FILE HOLDING ONE WORD. No credential file is opened, and the
    # fixtures below deliberately put one beside it to prove nothing goes near it.
    # Defined in BeforeAll, not in the Describe body. A Describe body runs at discovery, so a
    # function declared there does not exist when the cases actually run.
    BeforeAll {
        $script:SavedProfile = $env:USERPROFILE
        $script:SavedUnixHome = $env:HOME

        function New-AccountsHome {
            param([string]$Active, [switch]$NoActiveFile, [string]$ActiveText)
            $root = New-TempFixtureDir -Prefix 'usage-home-'
            $dir  = Join-Path $root '.claude' 'accounts'
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            # A credential file, present exactly so the tests can show it is never read.
            '{ "accessToken": "SECRET-TOKEN-MARKER", "refreshToken": "SECRET-REFRESH-MARKER" }' |
                Set-Content -LiteralPath (Join-Path $dir 'personal.json') -Encoding utf8
            if (-not $NoActiveFile) {
                $text = if ($PSBoundParameters.ContainsKey('ActiveText')) { $ActiveText } else { $Active }
                Set-Content -LiteralPath (Join-Path $dir '.active') -Value $text -Encoding utf8
            }
            # The variable this system reads its home directory from: Paths.psm1's Get-UserHomePath.
            if ($IsWindows) { $env:USERPROFILE = $root } else { $env:HOME = $root }
            $root
        }
    }
    AfterAll { $env:USERPROFILE = $script:SavedProfile; $env:HOME = $script:SavedUnixHome }

    It 'reads the active account name' {
        New-AccountsHome -Active 'personal' | Out-Null
        Get-ActiveAccountName | Should -Be 'personal'
    }

    It 'reads the name from under HOME on macOS and Linux' {
        $root = New-AccountsHome -Active 'personal'
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $env:HOME = $root
        $env:USERPROFILE = Join-Path $TestDrive 'not-the-profile'
        Get-ActiveAccountName | Should -Be 'personal'
    }

    It 'reads no account rather than failing when there is no home directory at all' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $env:HOME = ''
        Get-ActiveAccountName | Should -Be ''
    }

    It 'reads no account rather than failing when there is no such file' {
        New-AccountsHome -NoActiveFile | Out-Null
        Get-ActiveAccountName | Should -Be ''
    }

    # Whatever is in that file goes into a line the King reads, so it is vouched for or dropped.
    It 'reports no account rather than passing through text that is not a name' {
        New-AccountsHome -ActiveText "not a name`nwith a newline" | Out-Null
        Get-ActiveAccountName | Should -Be ''
    }

    It 'never reads anything out of a credential file' {
        New-AccountsHome -Active 'personal' | Out-Null
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput) }

        $r = Get-UsageWindow
        $r.account | Should -Be 'personal'
        ($r | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*SECRET-TOKEN-MARKER*'
        ($r | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*SECRET-REFRESH-MARKER*'
    }
}

Describe 'The pulse is one line, and it says nothing when nothing has changed' {
    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'effective-availability'
                               percent = 62; detail = 'x'; resetsAt = ''; window = 'five_hour'
                               takenAt = '2026-09-05T00:00:00.0000000Z' }
        }
        # One worker running by default, because the pulse reads nothing while nothing runs.
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }

        # The baseline the pulse compares against is one variable inside the module, living for the
        # life of the process - so each case starts from a pulse that has never spoken, the way a
        # freshly armed job does.
        InModuleScope Usage { $script:LastSpoken = $null }
    }

    # The account is named beside the percentage because the reading silently follows whichever one
    # is active, and a number with no pool attached is one the reader cannot place.
    It 'names the account beside the percentage' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 62
                               floorPercent = $null; stale = $false; detail = 'x'; resetsAt = ''
                               window = 'seven_day'; account = 'personal'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '62% week (personal) - 1 running: kh working'
    }

    # TWO READINGS EITHER SIDE OF A SWITCH ARE PERCENTAGES OF TWO DIFFERENT POOLS. Silence would
    # say they were one quota sitting still, so a change of account is always worth a line.
    It 'speaks again when the account changed, even with the same number and fleet' {
        $reading = {
            param($account)
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 62
                               floorPercent = $null; stale = $false; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = $account; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Mock -ModuleName Usage Get-UsageWindow { & $reading 'personal' }
        Get-UsagePulse | Should -Be '62% session (personal) - 1 running: kh working'
        Get-UsagePulse | Should -BeNullOrEmpty -Because 'nothing moved within that account'

        Mock -ModuleName Usage Get-UsageWindow { & $reading 'office' }
        Get-UsagePulse | Should -Be '62% session (office) - 1 running: kh working'
    }

    # A floor is never printed as a bare percentage, because a bare percentage reads as a
    # measurement - which is exactly how a cached 10 was taken for a current one. It is rounded
    # DOWN, so "at least" claims only what the cached reading actually measured: at a true 41.2,
    # "at least 42%" would assert a point nobody measured. No guard rests on the printed digits.
    It 'says a floor as a floor, rounded down, and marks it stale' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'unknown'; signal = 'stale-reading'; percent = $null
                               floorPercent = 41.2; stale = $true; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = 'personal'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be 'at least 41% used (stale, session, personal) - 1 running: kh working'
    }

    # The same number decaying from a measurement into a floor is a change worth saying, because
    # what the reader can rely on has changed even though the digits have not.
    It 'speaks when a reading decays into a floor at the same number' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 40
                               floorPercent = $null; stale = $false; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = 'a'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '40% session (a) - 1 running: kh working'

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'unknown'; signal = 'stale-reading'; percent = $null
                               floorPercent = 40; stale = $true; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = 'a'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be 'at least 40% used (stale, session, a) - 1 running: kh working'
    }

    # The same 62 percent, session one tick and week the next, is a different fact about what is
    # about to run out.
    It 'speaks when the driving window changes at the same percentage' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 62
                               floorPercent = $null; stale = $false; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = 'a'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -BeLike '*62% session (a)*'

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 62
                               floorPercent = $null; stale = $false; detail = 'x'; resetsAt = ''
                               window = 'seven_day'; account = 'a'; generatedAt = ''
                               schemaVersion = '3'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -BeLike '*62% week (a)*'
    }

    It 'names the percentage, the count and what each worker is doing' {
        Mock -ModuleName Usage Get-UsageFleet {
            @((New-FleetRow -Ticket 'kh-usage-watch' -Stage 'gating'),
              (New-FleetRow -Ticket 'emgee-seo'      -Stage 'ready'))
        }

        Get-UsagePulse |
            Should -Be '62% session - 2 running: kh-usage-watch running checks, emgee-seo waiting on you'
    }

    # ONE LINE, hard cap, however many workers are live. A second line is the thing the King ruled
    # out in as many words, and a pulse that wraps is a pulse he has to read twice.
    It 'stays on one line and summarises the tail as a count' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(1..6 | ForEach-Object { New-FleetRow -Ticket "task-$_" })
        }

        $line = Get-UsagePulse
        $line | Should -Not -BeNullOrEmpty
        $line.Contains("`n") | Should -BeFalse -Because 'the pulse is one line, hard cap'
        $line.Contains("`r") | Should -BeFalse -Because 'the pulse is one line, hard cap'
        $line | Should -BeLike '*6 running:*'
        $line | Should -BeLike '*+3 more'
    }

    It 'stays on one line when a worker name carries a newline' {
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket "one`ntwo") }

        $line = Get-UsagePulse
        $line.Contains("`n") | Should -BeFalse
    }

    It 'counts only the workers that are actually live' {
        Mock -ModuleName Usage Get-UsageFleet {
            @((New-FleetRow -Ticket 'live-one'), (New-FleetRow -Ticket 'gone' -Live $false))
        }

        Get-UsagePulse | Should -BeLike '*1 running: live-one*'
    }

    It 'names the percentage beside the one worker running' {
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
    }

    # NO READING WHILE NOTHING RUNS - the King's word, 2026-10-22. The number barely moves with no
    # worker spending it, and the first dispatch takes its own reading before it starts.
    It 'takes no reading while nothing is running, and says so rather than a number' {
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'gone' -Live $false) }
        Mock -ModuleName Usage Get-UsageWindow { throw 'must not be read while nothing runs' }

        $line = Get-UsagePulse
        $line | Should -Be 'usage not read while nothing runs - nothing running'
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 0 -Exactly
        Get-UsagePulse | Should -BeNullOrEmpty -Because 'an idle fleet that stays idle is nothing new'
    }

    It 'reads again, and speaks, the moment a worker starts' {
        Mock -ModuleName Usage Get-UsageFleet { @() }
        Get-UsagePulse | Should -Be 'usage not read while nothing runs - nothing running'

        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
    }

    It 'says a held floor as held rather than as stale' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'unknown'; signal = 'held-at-limit'; percent = $null
                               floorPercent = 92.4; stale = $true; detail = 'x'; resetsAt = ''
                               window = 'five_hour'; account = 'a'; generatedAt = ''
                               schemaVersion = ''; source = 'hold'; previous = $null; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be 'at least 92% used (held, session, a) - 1 running: kh working'
    }

    # A line every interval regardless is the progress narration hard rule 6 forbids, and the King
    # asked for this so he would not have to ask for updates - not so he would get a heartbeat.
    It 'says nothing at all on a second tick with nothing moved' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Get-UsagePulse | Should -BeNullOrEmpty
    }

    It 'speaks again when a worker changes what it is doing' {
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'implementing') }
        Get-UsagePulse | Should -BeLike '*kh working*'

        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'gating') }
        Get-UsagePulse | Should -BeLike '*kh running checks*'
    }

    # A finished review is over, so the pulse must never put it to the King as his to answer - nor
    # as running, which is what it said while its helper waited for cleanup.
    It 'leaves a reported worker out, never saying it waits on the King or is running' {
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'reported') }
        $line = Get-UsagePulse
        $line | Should -Be 'usage not read while nothing runs - nothing running'
        $line | Should -Not -BeLike '*waiting on you*'
    }

    It 'stays quiet on a percentage that moves inside its band, and speaks when it crosses one' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 67; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -BeNullOrEmpty

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 71; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '71% session - 1 running: kh working'
    }

    # THE SAME SENTENCE TWICE IS NOT A CHANGE. The band that decides whether the pulse speaks and
    # the number it prints used to round differently - the band floored the raw percentage and the
    # line rounded it - so 69.6 printed "70% used" in band b6 and 70.2 printed "70% used" again in
    # band b7, for a change the reader could not see anywhere in the line.
    It 'never prints the identical line twice for a number that has not moved' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 69.6; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '70% session - 1 running: kh working'

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 70.2; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -BeNullOrEmpty
    }

    It 'still speaks when the number it prints crosses into the next ten' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 69.2; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '69% session - 1 running: kh working'

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 70.2; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '70% session - 1 running: kh working'
    }

    # Losing the number is itself a change worth one line. Reported as the same silence as
    # "nothing happened", a reader could not tell a quiet fleet from a broken reader.
    It 'says the usage is unknown rather than inventing one, and speaks when the reading is lost' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'unknown'; signal = 'lookup-failed'; percent = $null
                               detail = 'x'; resetsAt = ''; window = ''; takenAt = 'now' }
        }
        $line = Get-UsagePulse
        $line | Should -Be 'usage unknown - 1 running: kh working'
        $line | Should -Not -BeLike '*0%*'
    }

    It 'says a phase it cannot work out rather than guessing at one' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(New-FleetRow -Ticket 'odd' -Stage 'something-nobody-recognises')
        }
        Get-UsagePulse | Should -BeLike '*odd phase not known*'
    }

    It 'says a paused worker is paused with its work kept' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(New-FleetRow -Ticket 'kh' -Stage 'paused')
        }
        Get-UsagePulse | Should -BeLike '*kh paused, its work kept*'
    }

    It 'says a worker is stuck on a question whatever stage it was recorded at' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(New-FleetRow -Ticket 'kh' -Stage 'implementing' -AgentState 'blocked')
        }
        Get-UsagePulse | Should -BeLike '*kh stuck on a question*'
    }

    It 'falls back to the worker id where there is no ticket to name' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(New-FleetRow -Ticket '' -Id 'T-9001' -Stage 'implementing')
        }
        Get-UsagePulse | Should -BeLike '*T-9001 working*'
    }

    # THE PULSE KEEPS NOTHING ON DISK, and that is the property this pins rather than a detail of
    # how it remembers. A record living in state\ was the whole of a data-loss hazard - it sits
    # beside crew.json, and the guard that stopped a mistyped path replacing the fleet read a
    # half-written crew.json as a half-written record of its own and overwrote it. There is nothing
    # left to mistype: the baseline is a variable, and every tick below leaves the installation's
    # own directory exactly as empty as it found it.
    It 'writes nothing anywhere, however many times it pulses' {
        $root  = New-TempFixtureDir -Prefix 'usage-home-'
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $root
            Get-UsagePulse | Should -Not -BeNullOrEmpty
            Get-UsagePulse | Should -BeNullOrEmpty
            Get-UsagePulse | Should -BeNullOrEmpty

            @(Get-ChildItem -LiteralPath $root -Recurse -Force).Count |
                Should -Be 0 -Because 'the pulse has no on-disk store at all'
        } finally {
            $env:KINGSHAND_HOME = $saved
        }
    }
}

# A PULSE THAT DIED AND A PULSE WITH NOTHING TO SAY BOTH PRINT NOTHING, and the King read that
# silence as breakage three times. Before this, a pulse with nothing changing printed its first line
# and then nothing at 5, 59, 60, 61, 120 or 600 minutes. Now one still-on line follows each full
# quiet hour. The clock is the module's own Get-UsageNow, moved by each case - nothing here sleeps.
Describe 'A quiet pulse says it is still on once an hour, and only then' {
    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 62
                               detail = 'x'; resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        InModuleScope Usage { $script:LastSpoken = $null }
        # Midday local time, so an hour or two either side never crosses a local midnight.
        $script:Start = [datetimeoffset]::new([datetime]::new(2026, 12, 13, 12, 0, 0),
                            [System.TimeZoneInfo]::Local.GetUtcOffset([datetime]::new(2026, 12, 13, 12, 0, 0)))
        $script:Clock = $script:Start
        Mock -ModuleName Usage Get-UsageNow { $script:Clock }
        function Set-PulseClock { param([double]$Minutes) $script:Clock = $script:Start.AddMinutes($Minutes) }
        function Get-LocalClock { param([double]$Minutes) $script:Start.AddMinutes($Minutes).ToLocalTime().ToString('HH:mm') }
    }

    It 'stays silent through every tick short of a full quiet hour' {
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
        foreach ($m in 5, 30, 55, 59.9) {
            Set-PulseClock $m
            Get-UsagePulse | Should -BeNullOrEmpty -Because "only $m minutes have been quiet"
        }
    }

    It 'says it is still on after a full quiet hour, naming its last line''s time and the count' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 60
        Get-UsagePulse | Should -Be "still on, nothing new since $(Get-LocalClock 0) - 1 running"
    }

    It 'waits another full quiet hour before the next still-on line' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 65
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        foreach ($m in 70, 100, 124) {
            Set-PulseClock $m
            Get-UsagePulse | Should -BeNullOrEmpty -Because 'the last still-on line was under an hour ago'
        }
        Set-PulseClock 125
        Get-UsagePulse | Should -Be "still on, nothing new since $(Get-LocalClock 0) - 1 running" `
            -Because 'the time named is the last real line''s, never the last still-on line''s'
    }

    # THE "SILENT TICK UPDATES NOTHING" RULE, CARRIED OVER. A still-on line moves the quiet hour's
    # clock and nothing the pulse compares against, so a real change after it still speaks at once.
    It 'is not a baseline change, so a real change after it still speaks' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 60
        Get-UsagePulse | Should -BeLike 'still on, *'
        Set-PulseClock 65
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 67
                               detail = 'x'; resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -BeNullOrEmpty -Because 'a move inside the band is still not a change'
        Set-PulseClock 70
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 'driving-window'; percent = 71
                               detail = 'x'; resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Get-UsagePulse | Should -Be '71% session - 1 running: kh working'
        Set-PulseClock 75
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'gating') }
        Get-UsagePulse | Should -Be '71% session - 1 running: kh running checks'
    }

    It 'restarts the quiet hour from a real change' {
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 30
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'gating') }
        Get-UsagePulse | Should -Be '62% session - 1 running: kh running checks'
        Set-PulseClock 60
        Get-UsagePulse | Should -BeNullOrEmpty -Because 'the last line was thirty minutes ago'
        Set-PulseClock 90
        Get-UsagePulse | Should -Be "still on, nothing new since $(Get-LocalClock 30) - 1 running"
    }

    # The 2026-10-22 rule holds for this line too: nothing running, nothing read.
    It 'takes no reading for the still-on line while nothing runs, and says nothing is running' {
        Mock -ModuleName Usage Get-UsageFleet { @() }
        Mock -ModuleName Usage Get-UsageWindow { throw 'must not be read while nothing runs' }
        Get-UsagePulse | Should -Be 'usage not read while nothing runs - nothing running'
        Set-PulseClock 60
        Get-UsagePulse | Should -Be "still on, nothing new since $(Get-LocalClock 0) - nothing running"
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 0 -Exactly
    }

    It 'counts every running worker in the still-on line' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(1..5 | ForEach-Object { New-FleetRow -Ticket "task-$_" })
        }
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 60
        $line = Get-UsagePulse
        $line | Should -Be "still on, nothing new since $(Get-LocalClock 0) - 5 running"
        $line.Contains("`n") | Should -BeFalse -Because 'the pulse is one line, hard cap'
    }

    It 'names the day as well when its last line was not today' {
        $late = [datetime]::new(2026, 12, 12, 23, 30, 0)
        $script:Start = [datetimeoffset]::new($late, [System.TimeZoneInfo]::Local.GetUtcOffset($late))
        $script:Clock = $script:Start
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        Set-PulseClock 60
        Get-UsagePulse | Should -Be ("still on, nothing new since 23:30 on " +
                                     "$($late.ToString('ddd d MMM')) - 1 running")
    }

    It 'speaks a real line, never a still-on line, on a first tick however late' {
        Set-PulseClock 600
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
    }
}

# A WEEKLY 5 READ AGAINST A SESSION 3 LOOKED LIKE A WRONG NUMBER, because the line named only the
# driving window. Every case here goes through the real reader - the probe mocked at its boundary
# and nothing above it - so the windows the line shows are the ones the reading saw.
Describe 'The pulse shows both account windows on one line' {
    BeforeEach {
        Mock -ModuleName Usage Get-ActiveAccountName { 'office' }
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        InModuleScope Usage { $script:LastSpoken = $null }
    }

    It 'shows both, session first, and names the account once' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -SevenDay 0.05) }
        $line = Get-UsagePulse
        $line | Should -Be '3% session / 5% week (office) - 1 running: kh working'
        ([regex]::Matches($line, 'office')).Count | Should -Be 1
    }

    It 'keeps session first when the session is the driving window' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.4 -SevenDay 0.05) }
        Get-UsagePulse | Should -Be '40% session / 5% week (office) - 1 running: kh working'
    }

    It 'collapses to one figure naming both windows when they print the same' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.05 -SevenDay 0.05) }
        Get-UsagePulse | Should -Be '5% session and week (office) - 1 running: kh working'
    }

    It 'collapses on the printed figure, not the raw one' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.049 -SevenDay 0.051) }
        Get-UsagePulse | Should -Be '5% session and week (office) - 1 running: kh working'
    }

    # A window can go missing, or roll, while the other one reads - and the probe also reports the
    # spend cap at 100, which is not an account window and must never reach the line.
    Context 'when one window cannot be read' {
        It 'says a week the probe did not report is unreadable rather than leaving it out' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -NoSevenDay -WithSpendCap) }
            $line = Get-UsagePulse
            $line | Should -Be '3% session / week unreadable (office) - 1 running: kh working'
            $line | Should -Not -BeLike '*100*' -Because 'the spend cap is not an account window'
            $line | Should -Not -BeLike '*extra*'
        }

        It 'says a week that has already rolled is unreadable rather than showing its old figure' {
            Mock -ModuleName Usage Invoke-UsageProbe {
                New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -SevenDay 0.80 `
                               -SevenDayResets ([datetimeoffset]::UtcNow.AddHours(-1).ToUnixTimeSeconds()))
            }
            $line = Get-UsagePulse
            $line | Should -Be '3% session / week unreadable (office) - 1 running: kh working'
            $line | Should -Not -BeLike '*80*'
        }

        # The probe refuses a whole event where either figure is not a number, so a reading with one
        # window unreadable and the other read arrives only from a caller - and the line still says
        # which one, in its place.
        It 'says a session whose figure is not a number is unreadable, still first' {
            $reading = [pscustomobject]@{
                status = 'has-usage'; signal = 'driving-window'; percent = 5; window = 'seven_day'
                account = 'office'
                windows = @([pscustomobject]@{ id = 'five_hour'; percent = $null },
                            [pscustomobject]@{ id = 'seven_day'; percent = 5 })
            }
            Format-UsagePulse -Reading $reading -Live @(New-FleetRow -Ticket 'kh') |
                Should -Be 'session unreadable / 5% week (office) - 1 running: kh working'
        }

        It 'says usage unknown when one figure is not a number, because the probe refuses the event' {
            Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -SevenDay 'lots') }
            Get-UsagePulse | Should -Be 'usage unknown - 1 running: kh working'
        }
    }

    It 'says usage unknown, unchanged, when neither window can be read' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeFail }
        Get-UsagePulse | Should -Be 'usage unknown - 1 running: kh working'
    }
    # The longer prefix does not change the tail rule: it summarises by count, after three names,
    # whatever the width - so the widest prefix still gives one line ending in the count.
    It 'stays on one line with the widest prefix and summarises the tail as a count' {
        Mock -ModuleName Usage Get-ActiveAccountName { 'a-long-account-name' }
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.88 -SevenDay 0.47) }
        Mock -ModuleName Usage Get-UsageFleet {
            @(1..6 | ForEach-Object { New-FleetRow -Ticket "task-$_" -Stage 'gating' })
        }
        $line = Get-UsagePulse
        $line.Contains("`n") | Should -BeFalse
        $line | Should -BeLike '88% session / 47% week (a-long-account-name) - 6 running: *'
        $line | Should -BeLike '*task-3 running checks, +3 more'
    }

    It 'still speaks again when the account changes with the same two figures' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -SevenDay 0.05) }
        Get-UsagePulse | Should -BeLike '*(office)*'
        Get-UsagePulse | Should -BeNullOrEmpty

        Mock -ModuleName Usage Get-ActiveAccountName { 'personal' }
        Get-UsagePulse | Should -Be '3% session / 5% week (personal) - 1 running: kh working'
    }

    It 'leaves the driving window, and only that one, as the figure anything acts on' {
        Mock -ModuleName Usage Invoke-UsageProbe { New-ProbeOk (New-ProbeOutput -FiveHour 0.03 -SevenDay 0.05) }
        $r = Get-UsageWindow
        $r.percent | Should -Be 5
        $r.window  | Should -Be 'seven_day'
        $r.detail  | Should -BeLike '5 percent of the weekly window is spent.*'
        @($r.windows).Count | Should -Be 2
    }
}

Describe 'The pulse takes the fleet from the reader that already joins intent to liveness' {
    # No -Fleet seam here on purpose: this is the caller path the documented background job takes,
    # so it runs the real Get-CrewStatus.ps1 against a crew record of its own. An empty one asks
    # herdr nothing, which is what keeps this case free of an external dependency.
    It 'runs the crew reader itself when nothing hands it a fleet' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 5; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        InModuleScope Usage { $script:LastSpoken = $null }
        # Live, so the crew reader is reached at all; liveness with nobody there never reads it.
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        $dir = New-TempFixtureDir
        $crew = Join-Path $dir 'crew.json'
        '{ "workers": {} }' | Set-Content -LiteralPath $crew -Encoding utf8

        Get-UsagePulse -CrewStatePath $crew |
            Should -Be 'usage not read while nothing runs - nothing running'
    }

    # A RECORD WITH A FIELD MISSING USED TO END THE PULSE FOR THE SESSION. This module runs under
    # StrictMode Latest and a script invoked with `&` inherits it, so a crew record written before
    # `stage` existed - or a herdr agent with no `title` - turned an optional read inside the crew
    # reader into an exception. The tick threw, the loop turned it into a warning, and it did the
    # same again every interval, which is indistinguishable from a pulse that has nothing to say.
    #
    # Run against the real crew reader with a worker in the record, so the loop body that does
    # those reads actually executes - the empty-record case above never enters it. herdr is a shim
    # on PATH answering with no agents, the same way CrewStatus.Tests.ps1 stubs it, so the real
    # argument list and JSON parsing are exercised without a server.
    # Statute's collection-return rule, through the real crew reader: the list itself on assignment.
    It 'returns the fleet as a list of <n> rows on assignment' -TestCases @(
        @{ n = 0 }, @{ n = 1 }, @{ n = 3 }
    ) {
        $shim = New-TempFixtureDir -Prefix 'herdr-shim-'
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        $null = New-TestExecutable -Path (Join-Path $shim 'herdr') `
            -Cmd @('type "%KINGSHAND_TEST_USAGE_HERDR%"') -Sh @('cat "$KINGSHAND_TEST_USAGE_HERDR"')
        $reply = Join-Path $shim 'agents.json'
        '{ "agents": [] }' | Set-Content -LiteralPath $reply -Encoding utf8

        $workers = @{}
        for ($i = 1; $i -le $n; $i++) {
            $workers["T-$i"] = @{ ticket = "T-$i"; repo = 'acme-api'; stage = 'implementing' }
        }
        $crew = Join-Path (New-TempFixtureDir) 'crew.json'
        @{ workers = $workers } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $crew -Encoding utf8

        $savedPath = $env:PATH
        $savedVar  = $env:KINGSHAND_TEST_USAGE_HERDR
        try {
            $env:PATH = $shim + [IO.Path]::PathSeparator + $savedPath
            $env:KINGSHAND_TEST_USAGE_HERDR = $reply

            $fleet = Get-UsageFleet -CrewStatePath $crew -Liveness (New-LivenessAnswer)
            $fleet -is [System.Collections.Generic.List[object]] | Should -BeTrue
            $fleet.Count | Should -Be $n
        } finally {
            $env:PATH = $savedPath
            $env:KINGSHAND_TEST_USAGE_HERDR = $savedVar
        }
    }

    It 'survives a crew record that is missing a field the reader treats as optional' {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 5; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        InModuleScope Usage { $script:LastSpoken = $null }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }

        $shim = New-TempFixtureDir -Prefix 'herdr-shim-'
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        $null = New-TestExecutable -Path (Join-Path $shim 'herdr') `
            -Cmd @('type "%KINGSHAND_TEST_USAGE_HERDR%"') -Sh @('cat "$KINGSHAND_TEST_USAGE_HERDR"')
        $reply = Join-Path $shim 'agents.json'
        '{ "agents": [] }' | Set-Content -LiteralPath $reply -Encoding utf8

        $dir  = New-TempFixtureDir
        $crew = Join-Path $dir 'crew.json'
        # No `stage`, which is what an older writer left behind and what Import-CrewState does not
        # backfill.
        '{ "workers": { "T-1": { "ticket": "T-1", "repo": "C:\\repo" } } }' |
            Set-Content -LiteralPath $crew -Encoding utf8

        $savedPath = $env:PATH
        $savedVar  = $env:KINGSHAND_TEST_USAGE_HERDR
        try {
            $env:PATH = $shim + [IO.Path]::PathSeparator + $savedPath
            $env:KINGSHAND_TEST_USAGE_HERDR = $reply

            { Get-UsageFleet -CrewStatePath $crew -Liveness (New-LivenessAnswer) } | Should -Not -Throw
            Get-UsagePulse -CrewStatePath $crew | Should -Be 'usage not read while nothing runs - nothing running'
        } finally {
            $env:PATH = $savedPath
            $env:KINGSHAND_TEST_USAGE_HERDR = $savedVar
        }
    }
}

# "8 RUNNING" WITH ONE HELPER LIVE. Driven end to end through the real crew reader, the real liveness
# reader and the real herdr module, with herdr a shim on PATH, so what is counted is what the
# background job counts. The fleet is the shape that printed it: work already merged or reported
# whose helper herdr still lists because its cleanup has not run yet, work cleaned up and gone, a
# record still saying `implementing` for a helper that is not there, and one helper still working.
#
# Before the fix this fleet printed "3 running: kh-done findings delivered, kh-live working, kh-done
# merged" - the pulse counted every crew record herdr still listed, whatever its stage.
Describe 'The pulse counts as running only helpers that are live and whose work is not over' {
    BeforeAll {
        $script:LvDir = New-TempFixtureDir -Prefix 'herdr-live-shim-'
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        $null = New-TestExecutable -Path (Join-Path $script:LvDir 'herdr') -Cmd @(
            'set d=%KINGSHAND_TEST_USAGE_HERDR_DIR%',
            'if /I "%~1"=="status" goto status',
            'if /I "%~2"=="get" goto agentget',
            'if /I "%~2"=="read" goto agentread',
            'type "%d%\list.json"',
            'goto :eof',
            ':status',
            'type "%d%\status.json"',
            'goto :eof',
            ':agentget',
            'if exist "%d%\get-%~3.json" type "%d%\get-%~3.json"',
            'goto :eof',
            ':agentread',
            'if exist "%d%\screen-%~3.txt" type "%d%\screen-%~3.txt"'
        ) -Sh @(
            'd="$KINGSHAND_TEST_USAGE_HERDR_DIR"',
            'case "$1 $2" in',
            '  "status "*|status*) cat "$d/status.json" ;;',
            '  "agent get") [ -f "$d/get-$3.json" ] && cat "$d/get-$3.json" ;;',
            '  "agent read") [ -f "$d/screen-$3.txt" ] && cat "$d/screen-$3.txt" ;;',
            '  *) cat "$d/list.json" ;;',
            'esac'
        )
        '{ "server": { "running": true, "status": "running" } }' |
            Set-Content -LiteralPath (Join-Path $script:LvDir 'status.json') -Encoding utf8

        function Set-ShimAgents {
            param([string[]]$Names)
            $agents = @(foreach ($n in $Names) { @{ name = $n; agent_status = 'idle'; title = '' } })
            @{ id = 'cli:agent:list'; result = @{ agents = $agents } } | ConvertTo-Json -Depth 8 |
                Set-Content -LiteralPath (Join-Path $script:LvDir 'list.json') -Encoding utf8
            foreach ($a in $agents) {
                @{ id = 'cli:agent:get'; result = @{ agent = $a } } | ConvertTo-Json -Depth 8 |
                    Set-Content -LiteralPath (Join-Path $script:LvDir "get-$($a.name).json") -Encoding utf8
                Set-Content -LiteralPath (Join-Path $script:LvDir "screen-$($a.name).txt") `
                    -Value '> Done.' -Encoding utf8
            }
        }

        # The gate, as a stand-in that prints whatever `gate.txt` holds, so each worker's phase is
        # read through the real gate reader and decoder. Every case starts from no run on the branch.
        $null = New-TestExecutable -Path (Join-Path $script:LvDir 'no-mistakes') -Cmd @(
            '@type "%KINGSHAND_TEST_USAGE_HERDR_DIR%\gate.txt"'
        ) -Sh @(
            'cat "$KINGSHAND_TEST_USAGE_HERDR_DIR/gate.txt"'
        )
        function Set-ShimGate {
            param([string]$Text)
            Set-Content -LiteralPath (Join-Path $script:LvDir 'gate.txt') -Value $Text -Encoding utf8
        }
        # A real capture of `no-mistakes axi status` on a branch with no run, cut to one listed run.
        $script:GateNoRun = @'
current_branch: worktree-kh-live
runs_on_current_branch: 0
count: 1 of 139 total
runs[1]{id,branch,status,head,pr}:
  "01M9P5F4W53Y5NP1PMKH76RBD9",worktree-kh-other,completed,2a725d3f,"https://example.com/pull/1"
help[1]: No run exists for this branch
'@

        $script:LvCopy = New-TempFixtureDir -Prefix 'kh-live-copy-'
        $script:LvCrew = Join-Path (New-TempFixtureDir) 'crew.json'
        @{ workers = @{
            'kh-done'        = @{ ticket = 'kh-done'; repo = 'kingshand'; stage = 'landed' }
            'kh-done-review' = @{ ticket = 'kh-done'; repo = 'kingshand'; stage = 'reported' }
            'kh-gone'        = @{ ticket = 'kh-gone'; repo = 'kingshand'; stage = 'landed'
                                  torn_down_at = '2026-12-12T19:32:49Z' }
            'kh-dead'        = @{ ticket = 'kh-dead'; repo = 'kingshand'; stage = 'implementing' }
            'kh-live'        = @{ ticket = 'kh-live'; repo = 'kingshand'; stage = 'implementing'
                                  worktree = $script:LvCopy; branch = 'worktree-kh-live' }
        } } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:LvCrew -Encoding utf8

        function Set-ShimServer {
            param([bool]$Running = $true)
            $word = if ($Running) { 'running' } else { 'stopped' }
            @{ server = @{ running = $Running; status = $word } } | ConvertTo-Json -Depth 4 |
                Set-Content -LiteralPath (Join-Path $script:LvDir 'status.json') -Encoding utf8
        }
    }

    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 63; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        InModuleScope Usage { $script:LastSpoken = $null }
        Set-ShimServer -Running $true
        Set-ShimGate $script:GateNoRun
        $script:LvSavedPath = $env:PATH
        $env:PATH = $script:LvDir + [IO.Path]::PathSeparator + $env:PATH
        $env:KINGSHAND_TEST_USAGE_HERDR_DIR = $script:LvDir
    }

    AfterEach {
        $env:PATH = $script:LvSavedPath
        Remove-Item Env:\KINGSHAND_TEST_USAGE_HERDR_DIR -ErrorAction SilentlyContinue
    }

    It 'leaves out merged and reported work whose helper is still listed, and cleaned-up work' {
        Set-ShimAgents @('kh-done', 'kh-done-review', 'kh-live')
        $line = Get-UsagePulse -CrewStatePath $script:LvCrew
        $line | Should -Be '63% session - 1 running: kh-live working'
        $line | Should -Not -BeLike '*merged*'
        $line | Should -Not -BeLike '*findings delivered*'
    }

    # The join key: herdr knows `T-77` only by its normalised name, which carries a hash suffix.
    It 'finds a helper under the name herdr knows it by' {
        $crew = Join-Path (New-TempFixtureDir) 'crew.json'
        @{ workers = @{ 'T-77' = @{ ticket = 'T-77'; repo = 'acme-api'; stage = 'implementing'
                                    worktree = $script:LvCopy; branch = 'worktree-kh-live' } } } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $crew -Encoding utf8
        Import-Module (Join-Path $PSScriptRoot '..\bin\Herdr.psm1')
        Set-ShimAgents @(ConvertTo-HerdrAgentName -Name 'T-77')
        Get-UsagePulse -CrewStatePath $crew | Should -Be '63% session - 1 running: T-77 working'
    }

    It 'never counts a record whose stage says working when its helper is not listed' {
        Set-ShimAgents @('kh-live')
        Get-UsagePulse -CrewStatePath $script:LvCrew | Should -Not -BeLike '*kh-dead*'
    }

    It 'counts nothing, and reads nothing, when herdr says its server is stopped' {
        Set-ShimServer -Running $false
        Set-ShimAgents @('kh-live')
        Mock -ModuleName Usage Get-UsageWindow { throw 'must not be read while nothing runs' }
        Get-UsagePulse -CrewStatePath $script:LvCrew |
            Should -Be 'usage not read while nothing runs - nothing running'
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 0 -Exactly
    }

    # CRITERION 7, forced: herdr answers its agent list with an error. The display reader would read
    # that as no agents and the pulse would say nothing is running; the count is unknown instead.
    It 'says the count is unknown, never a number or nothing, when the agent list cannot be read' {
        @{ id = 'cli:agent:list'; error = @{ code = 'internal'; message = 'the list failed' } } |
            ConvertTo-Json -Depth 4 |
            Set-Content -LiteralPath (Join-Path $script:LvDir 'list.json') -Encoding utf8
        $line = Get-UsagePulse -CrewStatePath $script:LvCrew
        $line | Should -Be "63% session - running count unknown: herdr's agent list could not be read"
        $line | Should -Not -BeLike '*nothing running*'
        $line | Should -Not -Match '\d+ running'
    }

    # THE STALE PHASE, REPRODUCED: nothing writes a worker's own progress back to its record, so a
    # worker on its second review-gate park still reads `dispatched`. Against the code before the
    # fix the first case printed "1 running: kh-park starting". The phase now comes from the
    # worker's own gate run, read through the real gate reader on its own branch.
    Describe 'and names each one''s phase from its own gate run while the record cannot follow' {
        BeforeAll {
            $script:ParkCrew = Join-Path (New-TempFixtureDir) 'crew.json'
            function Set-ParkRecord {
                param([string]$Stage = 'dispatched', [string]$Worktree = $script:LvCopy,
                      [string]$Branch = 'worktree-kh-park')
                $rec = @{ ticket = 'kh-park'; repo = 'kingshand'; stage = $Stage }
                if ($Worktree) { $rec.worktree = $Worktree }
                if ($Branch)   { $rec.branch   = $Branch }
                @{ workers = @{ 'kh-park' = $rec } } | ConvertTo-Json -Depth 5 |
                    Set-Content -LiteralPath $script:ParkCrew -Encoding utf8
            }
            function Get-GateRunText {
                param([string]$Branch = 'worktree-kh-park', [switch]$Parked, [string]$Outcome = '')
                $lines = @('run:', '  id: 01M4PARKEDEXAMPLE0000000000', "  branch: $Branch",
                           "  status: $(if ($Outcome) { 'completed' } else { 'running' })")
                if ($Parked) { $lines += '  awaiting_agent: parked 12m' }
                $review = if ($Parked) { 'awaiting_approval' }
                          elseif ($Outcome) { 'completed' } else { 'running' }
                $lines += @('  head: abc1234d',
                            '  steps[2]{step,status,findings,duration_ms}:',
                            '    intent,completed,0,7',
                            "    review,$review,2,742000")
                if ($Outcome) { $lines += "outcome: $Outcome" }
                $lines -join "`n"
            }
        }

        BeforeEach {
            Set-ShimAgents @('kh-park')
            Set-ParkRecord
        }

        It 'says a worker parked at its review gate is parked, never starting' {
            Set-ShimGate (Get-GateRunText -Parked)
            $line = Get-UsagePulse -CrewStatePath $script:ParkCrew
            $line | Should -Be '63% session - 1 running: kh-park checks parked on a decision'
            $line | Should -Not -BeLike '*starting*'
        }

        It 'says a worker whose gate is running is running checks' {
            Set-ShimGate (Get-GateRunText)
            Get-UsagePulse -CrewStatePath $script:ParkCrew |
                Should -Be '63% session - 1 running: kh-park running checks'
        }

        It 'reads a finished gate run as history, so the worker reads working' {
            Set-ShimGate (Get-GateRunText -Outcome 'passed')
            Get-UsagePulse -CrewStatePath $script:ParkCrew |
                Should -Be '63% session - 1 running: kh-park working'
        }

        It 'says a worker with no gate run on its branch is working on its brief' {
            Get-UsagePulse -CrewStatePath $script:ParkCrew |
                Should -Be '63% session - 1 running: kh-park working'
        }

        # Requirement 4: a phase change still makes the pulse speak, and no change stays quiet.
        It 'speaks when the gate moves the phase, and only then' {
            Set-ShimGate (Get-GateRunText -Parked)
            Get-UsagePulse -CrewStatePath $script:ParkCrew | Should -BeLike '*kh-park checks parked*'
            Set-ShimGate (Get-GateRunText)
            Get-UsagePulse -CrewStatePath $script:ParkCrew | Should -BeLike '*kh-park running checks'
            Get-UsagePulse -CrewStatePath $script:ParkCrew | Should -BeNullOrEmpty
            Set-ShimGate (Get-GateRunText -Outcome 'passed')
            Get-UsagePulse -CrewStatePath $script:ParkCrew | Should -BeLike '*kh-park working'
        }

        # A stage the Hand writes after reading the work is current, so the gate does not override it.
        It 'takes the phase from the record once the Hand has moved it on' {
            Set-ParkRecord -Stage 'ready'
            Set-ShimGate (Get-GateRunText -Parked)
            Get-UsagePulse -CrewStatePath $script:ParkCrew |
                Should -Be '63% session - 1 running: kh-park waiting on you'
        }

        It 'reads a gate answering about another branch as no run here, so the worker reads working' {
            Set-ShimGate (Get-GateRunText -Parked -Branch 'worktree-kh-other')
            Get-UsagePulse -CrewStatePath $script:ParkCrew |
                Should -Be '63% session - 1 running: kh-park working'
        }

        # CRITERION 7, each failure forced: a phase that cannot be read says so, never `starting`
        # and never `working`, which would be a guess that no run is there.
        It 'says the phase is unreadable when <case>' -TestCases @(
            @{ case = 'the gate prints nothing'; gate = ''; record = @{} }
            @{ case = 'the gate prints something not TOON'; gate = '[[[ {{{'; record = @{} }
            @{ case = 'the record names no branch'; gate = $null; record = @{ Branch = '' } }
            @{ case = 'the record names no isolated copy'; gate = $null
               record = @{ Worktree = '' } }
            @{ case = 'the isolated copy is gone'; gate = $null
               record = @{ Worktree = (Join-Path ([IO.Path]::GetTempPath()) 'kh-no-such-copy-9f2') } }
        ) {
            if ($null -eq $gate) {
                Set-ShimGate (Get-GateRunText -Parked)
            } else {
                Set-ShimGate $gate
            }
            Set-ParkRecord @record
            $line = Get-UsagePulse -CrewStatePath $script:ParkCrew
            $line | Should -Be '63% session - 1 running: kh-park phase unreadable'
        }
    }
}

# The phase reads that the real-path cases above cannot force: a crew record that cannot be read
# between the fleet read and the gate read, and a worker whose screen already says more.
Describe 'A worker''s phase is never guessed when its record cannot be read' {
    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 62; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        InModuleScope Usage { $script:LastSpoken = $null }
        $script:BadCrew = Join-Path (New-TempFixtureDir) 'crew.json'
        Set-Content -LiteralPath $script:BadCrew -Value '{ "workers": { "kh": ' -Encoding utf8
    }

    It 'says the phase is unreadable when the crew record cannot be read' {
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh' -Stage 'dispatched') }
        Get-UsagePulse -CrewStatePath $script:BadCrew |
            Should -Be '62% session - 1 running: kh phase unreadable'
    }

    It 'reads no gate for a worker stuck on a question' {
        Mock -ModuleName Usage Get-UsageFleet {
            @(New-FleetRow -Ticket 'kh' -Stage 'dispatched' -AgentState 'blocked')
        }
        Mock -ModuleName Usage Get-UsageWorkerGate { throw 'must not be read' }
        Get-UsagePulse -CrewStatePath $script:BadCrew |
            Should -Be '62% session - 1 running: kh stuck on a question'
        Should -Invoke -ModuleName Usage Get-UsageWorkerGate -Times 0 -Exactly
    }
}

# The liveness reader's three answers, through the pulse, with the reader itself mocked so each
# failure is forced one at a time. Get-HerdrLiveness's own tests own how each answer is reached.
Describe 'The running count comes from the liveness reader, and unknown is never a count' {
    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 62; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        $script:UnfinishedHome = New-TempFixtureDir
        New-Item -ItemType Directory -Path (Join-Path $script:UnfinishedHome 'state') | Out-Null
        @{ workers = @{ 'kh' = @{ ticket = 'kh'; stage = 'implementing' } } } | ConvertTo-Json -Depth 5 |
            Set-Content -LiteralPath (Join-Path $script:UnfinishedHome 'state\crew.json') -Encoding utf8
        Mock -ModuleName Usage Get-KingshandHome { $script:UnfinishedHome }
        InModuleScope Usage { $script:LastSpoken = $null }
        $script:Start = [datetimeoffset]::new([datetime]::new(2026, 12, 13, 12, 0, 0),
                            [System.TimeZoneInfo]::Local.GetUtcOffset([datetime]::new(2026, 12, 13, 12, 0, 0)))
        $script:Clock = $script:Start
        Mock -ModuleName Usage Get-UsageNow { $script:Clock }
    }

    It 'says <why> and names nobody when the <read> read fails' -TestCases @(
        @{ read = 'herdr';  why = 'herdr was not found' }
        @{ read = 'server'; why = "herdr's server could not be read" }
        @{ read = 'agents'; why = "herdr's agent list could not be read" }
    ) {
        Mock -ModuleName Usage Get-HerdrLiveness {
            New-LivenessAnswer -State 'unknown' -Read $read -Evidence 'forced'
        }
        Get-UsagePulse | Should -Be "62% session - running count unknown: $why"
        Should -Invoke -ModuleName Usage Get-UsageFleet -Times 0 -Exactly
    }

    It 'still takes a reading while the count is unknown, because a helper may be spending' {
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'agents' }
        $null = Get-UsagePulse
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 1 -Exactly
    }

    It 'says nothing running, and reads nothing, while liveness is unknown and the record <case>' -TestCases @(
        @{ case = 'is empty'; workers = @{} }
        @{ case = 'holds only work that is over'; workers = @{
            'a' = @{ ticket = 'a'; stage = 'landed' }
            'b' = @{ ticket = 'b'; stage = 'reported' }
            'c' = @{ ticket = 'c'; stage = 'failed' }
            'd' = @{ ticket = 'd'; stage = 'ready'; torn_down_at = '2026-12-01T10:00:00Z' } } }
    ) {
        $crew = Join-Path (New-TempFixtureDir) 'crew.json'
        @{ workers = $workers } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $crew -Encoding utf8
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'herdr' }
        Get-UsagePulse -CrewStatePath $crew | Should -Be 'usage not read while nothing runs - nothing running'
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 0 -Exactly
        Should -Invoke -ModuleName Usage Get-UsageFleet -Times 0 -Exactly
    }

    It 'stays unknown, and reads, while liveness is unknown and the record holds unfinished work' {
        $crew = Join-Path (New-TempFixtureDir) 'crew.json'
        @{ workers = @{
            'a' = @{ ticket = 'a'; stage = 'landed' }
            'b' = @{ ticket = 'b'; stage = 'implementing' } } } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $crew -Encoding utf8
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'herdr' }
        Get-UsagePulse -CrewStatePath $crew | Should -Be '62% session - running count unknown: herdr was not found'
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 1 -Exactly
    }

    It 'stays unknown, never nothing running, while liveness is unknown and the record cannot be read' {
        $crew = Join-Path (New-TempFixtureDir) 'crew.json'
        Set-Content -LiteralPath $crew -Value '{ "workers": ' -Encoding utf8
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'herdr' }
        $line = Get-UsagePulse -CrewStatePath $crew
        $line | Should -Be '62% session - running count unknown: herdr was not found'
        $line | Should -Not -BeLike '*nothing running*'
    }

    It 'reads no record and takes no reading when liveness says nobody is there' {
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'none' }
        Get-UsagePulse | Should -Be 'usage not read while nothing runs - nothing running'
        Should -Invoke -ModuleName Usage Get-UsageFleet -Times 0 -Exactly
        Should -Invoke -ModuleName Usage Get-UsageWindow -Times 0 -Exactly
    }

    It 'leaves out a live helper whose work is <stage>' -TestCases @(
        @{ stage = 'landed' }, @{ stage = 'reported' }, @{ stage = 'failed' }
    ) {
        Mock -ModuleName Usage Get-UsageFleet {
            @((New-FleetRow -Ticket 'over' -Stage $stage), (New-FleetRow -Ticket 'kh'))
        }
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
    }

    It 'speaks when the count is lost, and again when it comes back' {
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'agents' }
        Get-UsagePulse |
            Should -Be "62% session - running count unknown: herdr's agent list could not be read"
        Get-UsagePulse | Should -BeNullOrEmpty -Because 'still unknown is nothing new'
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
    }

    It 'speaks when the live count changes' {
        Get-UsagePulse | Should -Be '62% session - 1 running: kh working'
        Mock -ModuleName Usage Get-UsageFleet {
            @((New-FleetRow -Ticket 'kh'), (New-FleetRow -Ticket 'two'))
        }
        Get-UsagePulse | Should -Be '62% session - 2 running: kh working, two working'
    }

    It 'says the still-on line''s count as unknown, never as a number, while it cannot be read' {
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer -State 'unknown' -Read 'agents' }
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        $script:Clock = $script:Start.AddMinutes(60)
        $local = $script:Start.ToLocalTime().ToString('HH:mm')
        Get-UsagePulse | Should -Be "still on, nothing new since $local - running count unknown"
    }

    It 'uses the corrected count in the still-on line' {
        Mock -ModuleName Usage Get-UsageFleet {
            @((New-FleetRow -Ticket 'kh'), (New-FleetRow -Ticket 'done' -Stage 'landed'))
        }
        Get-UsagePulse | Should -Not -BeNullOrEmpty
        $script:Clock = $script:Start.AddMinutes(60)
        Get-UsagePulse | Should -BeLike '* - 1 running'
    }

    It 'refuses to join the fleet to a liveness that was not read' {
        { Get-UsageFleet -Liveness (New-LivenessAnswer -State 'unknown' -Evidence 'forced') } |
            Should -Throw '*not read*forced*'
    }
}

Describe 'The pulse on a timer' {
    BeforeEach {
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 5; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Mock -ModuleName Usage Get-UsageFleet { @(New-FleetRow -Ticket 'kh') }
        Mock -ModuleName Usage Get-HerdrLiveness { New-LivenessAnswer }
        Mock -ModuleName Usage Get-UsageWorkerGate { New-GateAnswer }
        InModuleScope Usage { $script:LastSpoken = $null }
    }

    # The default is what the documented background job takes - it passes no interval at all - so
    # the cadence is read off the wait the loop actually performs rather than off a note about it.
    It 'waits five minutes between ticks when nobody says otherwise' {
        $global:UsageSleeps = @()
        Mock -ModuleName Usage Start-Sleep { $global:UsageSleeps += $Milliseconds }

        Watch-UsagePulse -Count 2 | Out-Null
        @($global:UsageSleeps) | Should -Be @(300000)
        Remove-Variable -Name UsageSleeps -Scope Global -ErrorAction SilentlyContinue
    }

    # THE KING'S CADENCE: every two minutes once a reading is at or above 85 percent. Read off the
    # wait the loop really performs after a tick that read 85, and one that read a floor of 86.
    It 'waits two minutes between ticks once the reading is at or above 85 percent' {
        $global:UsageSleeps = @()
        Mock -ModuleName Usage Start-Sleep { $global:UsageSleeps += $Milliseconds }
        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'has-usage'; signal = 's'; percent = 85; detail = 'x'
                               resetsAt = ''; window = 'five_hour'; takenAt = 'now' }
        }
        Watch-UsagePulse -Count 2 | Out-Null

        Mock -ModuleName Usage Get-UsageWindow {
            [pscustomobject]@{ status = 'unknown'; signal = 'stale-reading'; percent = $null
                               floorPercent = 86; detail = 'x'; resetsAt = ''; window = 'five_hour'
                               takenAt = 'now' }
        }
        Watch-UsagePulse -Count 2 | Out-Null
        @($global:UsageSleeps) | Should -Be @(120000, 120000)
        Remove-Variable -Name UsageSleeps -Scope Global -ErrorAction SilentlyContinue
    }

    It 'keeps the ordinary interval while nothing runs, since nothing was read' {
        $global:UsageSleeps = @()
        Mock -ModuleName Usage Start-Sleep { $global:UsageSleeps += $Milliseconds }
        Mock -ModuleName Usage Get-UsageFleet { @() }
        Watch-UsagePulse -Count 2 | Out-Null
        @($global:UsageSleeps) | Should -Be @(300000)
        Remove-Variable -Name UsageSleeps -Scope Global -ErrorAction SilentlyContinue
    }

    It 'refuses a close interval of nothing on a run with no end' {
        { Watch-UsagePulse -CloseIntervalMinutes 0 } | Should -Throw '*needs an interval to wait out*'
        { Watch-UsagePulse -Count 1 -CloseIntervalMinutes -1 } | Should -Throw '*cannot be negative*'
    }

    It 'takes a different cadence when a session asks for one' {
        $global:UsageSleeps = @()
        Mock -ModuleName Usage Start-Sleep { $global:UsageSleeps += $Milliseconds }

        Watch-UsagePulse -Count 3 -IntervalMinutes 2 | Out-Null
        @($global:UsageSleeps) | Should -Be @(120000, 120000)
        Remove-Variable -Name UsageSleeps -Scope Global -ErrorAction SilentlyContinue
    }

    It 'speaks on the first tick without waiting out an interval' {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $out = @(Watch-UsagePulse -Count 1)
        $sw.Stop()
        $out.Count | Should -Be 1
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 60 -Because 'arming the pulse costs nothing'
    }

    It 'waits between ticks rather than spinning' {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Watch-UsagePulse -Count 2 -IntervalMinutes 0.05 | Out-Null
        $sw.Stop()
        $sw.Elapsed.TotalSeconds | Should -BeGreaterThan 2
    }

    It 'refuses a negative cadence rather than looping on one' {
        { Watch-UsagePulse -Count 1 -IntervalMinutes -1 } |
            Should -Throw '*cannot be negative*'
    }

    # A GUARD THAT ONLY REFUSED NEGATIVES LET THE WORST CASE THROUGH. No interval and no end is a
    # busy loop that starts a probe, reads the fleet and rewrites the record as fast as the
    # machine allows, for the life of the session - and it does it in silence, because after the
    # first tick nothing has changed and silence is what a working pulse looks like. A session that
    # asked for a constant pulse would have got exactly this. It has to refuse instead of spinning,
    # and the refusal has to say what to pass instead.
    It 'refuses an interval of nothing on a run with no end' {
        $err = { Watch-UsagePulse -IntervalMinutes 0 } |
            Should -Throw -PassThru
        "$($err.Exception.Message)" | Should -BeLike '*needs an interval to wait out*'
        "$($err.Exception.Message)" | Should -BeLike '*-Count*'
    }

    # Bounded is the case zero was written for: a caller that wants two ticks back to back should
    # not sit through a wait, and there is no loop to run away with.
    It 'still runs a bounded set of ticks with no wait between them' {
        $out = @(Watch-UsagePulse -Count 2 -IntervalMinutes 0)
        $out.Count | Should -Be 1 -Because 'the second tick has nothing new to say'
    }

    # A DEAD PULSE LOOKS EXACTLY LIKE A HEALTHY ONE, because saying nothing is the documented
    # normal case. So a tick that fails must cost that tick and nothing more - crew.json is
    # written without a temp-and-rename, and a tick that reads it mid-write is the ordinary way
    # this happens. Before this was contained, the first such tick ended the pulse for the session
    # and the King would have found out by noticing he had heard nothing all afternoon.
    It 'keeps pulsing after a tick that failed' {
        $global:UsageTickCount = 0
        Mock -ModuleName Usage Get-UsageFleet {
            $global:UsageTickCount++
            if ($global:UsageTickCount -eq 1) { throw 'crew.json was half written' }
            @(New-FleetRow -Ticket 'kh')
        }

        $out = @(Watch-UsagePulse -Count 2 -IntervalMinutes 0 `
                                  -WarningAction SilentlyContinue)
        $global:UsageTickCount | Should -Be 2 -Because 'the second tick has to happen at all'
        $out.Count | Should -Be 1
        $out[0]    | Should -Be '5% session - 1 running: kh working'
        Remove-Variable -Name UsageTickCount -Scope Global -ErrorAction SilentlyContinue
    }

    It 'says which tick failed rather than dying silently' {
        $global:UsageTickCount = 0
        Mock -ModuleName Usage Get-UsageFleet {
            $global:UsageTickCount++
            throw 'crew.json was half written'
        }

        $warnings = @()
        Watch-UsagePulse -Count 1 -IntervalMinutes 0 `
                         -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        "$warnings" | Should -BeLike '*crew.json was half written*'
        Remove-Variable -Name UsageTickCount -Scope Global -ErrorAction SilentlyContinue
    }
}
