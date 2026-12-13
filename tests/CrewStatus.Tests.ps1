# Get-CrewStatus.ps1 is the one join between what kingshand intended (crew.json) and what is
# actually running (herdr). Two things are worth more than any single field here.
#
# The first is the state vocabulary. `claude agents --json` said `done` when a worker had finished;
# herdr says `idle` whenever a worker is not mid-turn, which a worker also is for the seconds
# between `agent start` and its brief arriving. Anything that reads herdr's `idle` as the old
# `done` reports every worker finished the moment it starts, and the Hand tears down live work.
#
# The second is the join key. crew.json keeps kingshand's id; herdr only ever knows the normalised
# name ConvertTo-HerdrAgentName derives from it, and for an id that is not a clean pass-through the
# two differ by a hash suffix. Joining on the raw id would silently report every such worker dead.
#
# The third is that herdr's word for a stopped worker cannot be trusted. Measured on this machine,
# herdr 0.8.2 called a worker sitting on an unanswered menu `idle`, then called that same still
# blocked worker `done` while a genuinely finished one read `idle`. So `agentState` here is herdr's
# state corrected by the worker's live screen, through Get-HerdrAgentState, and the cases below
# pin both directions of that inversion.
#
# herdr is stubbed by a shim on PATH rather than by mocking a function, so the real Herdr.psm1
# argument list, JSON parsing and error handling are all exercised. Get-HerdrCommandPath honours a
# herdr on PATH ahead of the bundled one, which is what makes this possible.

BeforeAll {
    $script:StatusScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Get-CrewStatus.ps1'
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Herdr.psm1') -Force

    $script:ShimDir   = Join-Path $TestDrive 'herdr-shim'
    $script:CallLog   = Join-Path $script:ShimDir 'calls.txt'
    $script:Response  = Join-Path $script:ShimDir 'response.json'
    $script:SavedPath = $env:PATH

    New-Item -ItemType Directory -Force -Path $script:ShimDir | Out-Null

    # The shim records every argument list so a test can assert how many calls were made, then
    # answers per command: `agent get <name>` and `agent read <name>` are per-worker and get their
    # own files, everything else gets response.json. A launchable program specifically: it has to
    # resolve as an Application, which is the only command type Get-HerdrCommandPath accepts.
    Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
    $script:Shim = New-TestExecutable -Path (Join-Path $script:ShimDir 'herdr') -Cmd @(
        '>>"%KINGSHAND_TEST_HERDR_CALLS%" echo %*',
        'if /I "%~2"=="get" goto agentget',
        'if /I "%~2"=="read" goto agentread',
        'type "%KINGSHAND_TEST_HERDR_RESPONSE%"',
        'goto :eof',
        ':agentget',
        'if exist "%KINGSHAND_TEST_HERDR_DIR%\get-%~3.json" type "%KINGSHAND_TEST_HERDR_DIR%\get-%~3.json"',
        'if not exist "%KINGSHAND_TEST_HERDR_DIR%\get-%~3.json" type "%KINGSHAND_TEST_HERDR_DIR%\notfound.json"',
        'goto :eof',
        ':agentread',
        'if exist "%KINGSHAND_TEST_HERDR_DIR%\screen-%~3.txt" type "%KINGSHAND_TEST_HERDR_DIR%\screen-%~3.txt"'
    ) -Sh @(
        'echo "$*" >> "$KINGSHAND_TEST_HERDR_CALLS"',
        'd="$KINGSHAND_TEST_HERDR_DIR"',
        'case "$2" in',
        '  get) if [ -f "$d/get-$3.json" ]; then cat "$d/get-$3.json"; else cat "$d/notfound.json"; fi ;;',
        '  read) if [ -f "$d/screen-$3.txt" ]; then cat "$d/screen-$3.txt"; fi ;;',
        '  *) cat "$KINGSHAND_TEST_HERDR_RESPONSE" ;;',
        'esac'
    )

    $env:KINGSHAND_TEST_HERDR_CALLS    = $script:CallLog
    $env:KINGSHAND_TEST_HERDR_RESPONSE = $script:Response
    $env:KINGSHAND_TEST_HERDR_DIR      = $script:ShimDir
    $env:PATH = $script:ShimDir + [IO.Path]::PathSeparator + $env:PATH

    @{ id = 'cli:agent:get'; error = @{ code = 'agent_not_found'; message = 'no such agent' } } |
        ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $script:ShimDir 'notfound.json') -Encoding utf8

    # A worker on an unanswered AskUserQuestion menu, and one whose turn has ended. Plain ASCII:
    # the real screens are drawn with box characters, but none of the phrases that tell the two
    # apart is one of them.
    $script:BlockedScreen = @'
> 1. Rewrite the parser
  2. Chat about this instead

  Enter to select, up/down to navigate
'@

    $script:FinishedScreen = '> Done. Wrote report.md and committed 3 files.'

    # $Agents is a list of hashtables shaped like herdr's AgentInfo - the fields this join reads
    # are name, agent_status and title. $Screens maps an agent name to what its live viewport
    # shows; anything unnamed shows a finished screen, which corrects nothing.
    function Set-HerdrAgents {
        param([object[]]$Agents = @(), [hashtable]$Screens = @{})
        @{ id = 'cli:agent:list'; result = @{ agents = @($Agents) } } |
            ConvertTo-Json -Depth 8 | Set-Content -Path $script:Response -Encoding utf8

        Get-ChildItem -LiteralPath $script:ShimDir -Filter 'get-*.json' -ErrorAction SilentlyContinue |
            Remove-Item -Force
        Get-ChildItem -LiteralPath $script:ShimDir -Filter 'screen-*.txt' -ErrorAction SilentlyContinue |
            Remove-Item -Force

        foreach ($a in @($Agents)) {
            @{ id = 'cli:agent:get'; result = @{ agent = $a } } | ConvertTo-Json -Depth 8 |
                Set-Content -Path (Join-Path $script:ShimDir "get-$($a.name).json") -Encoding utf8
            $screen = if ($Screens.ContainsKey($a.name)) { $Screens[$a.name] } else { $script:FinishedScreen }
            Set-Content -Path (Join-Path $script:ShimDir "screen-$($a.name).txt") -Value $screen -Encoding utf8
        }

        if (Test-Path -LiteralPath $script:CallLog) { Remove-Item -LiteralPath $script:CallLog -Force }
    }

    function Get-HerdrCallCount {
        if (-not (Test-Path -LiteralPath $script:CallLog)) { return 0 }
        @(Get-Content -LiteralPath $script:CallLog | Where-Object { $_.Trim() }).Count
    }

    function New-CrewFile {
        param([Parameter(Mandatory)][hashtable]$Workers, [Parameter(Mandatory)][string]$Name)
        $path = Join-Path $TestDrive "$Name.json"
        @{ workers = $Workers } | ConvertTo-Json -Depth 8 | Set-Content -Path $path -Encoding utf8
        $path
    }

    function Get-Status {
        param([Parameter(Mandatory)][string]$StatePath)
        # The script returns one list; its rows are unrolled here so each case can pipe them.
        $rows = & $script:StatusScript -StatePath $StatePath
        $rows.ToArray()
    }
}

AfterAll {
    $env:PATH = $script:SavedPath
    Remove-Item Env:\KINGSHAND_TEST_HERDR_CALLS    -ErrorAction SilentlyContinue
    Remove-Item Env:\KINGSHAND_TEST_HERDR_RESPONSE -ErrorAction SilentlyContinue
    Remove-Item Env:\KINGSHAND_TEST_HERDR_DIR      -ErrorAction SilentlyContinue
}

Describe 'the shim really is what herdr resolves to' {
    It 'puts the test double ahead of the bundled binary' {
        (Get-HerdrCommandPath) | Should -Be $script:Shim `
            -Because 'every case below is meaningless if the real herdr answered instead'
    }
}

Describe 'the rows come back whole' {
    # Statute's collection-return rule: the list itself on assignment, at every size.
    It 'returns a list of <n> rows on assignment' -TestCases @(@{ n = 0 }, @{ n = 1 }, @{ n = 3 }) {
        Set-HerdrAgents @()
        $workers = @{}
        for ($i = 1; $i -le $n; $i++) {
            $workers["T-100$i"] = @{ ticket = "T-100$i"; kind = 'ticket'; repo = 'acme-web'; stage = 'ready' }
        }
        $state = New-CrewFile -Name "shape-$n" -Workers $workers

        $rows = & $script:StatusScript -StatePath $state
        $rows -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $rows.Count | Should -Be $n
    }
}

Describe 'crew.json is joined with herdr on the normalised agent name' {
    It 'reports a worker herdr knows as live' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'working'; title = 'Editing src' })
        $state = New-CrewFile -Name 'live' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        $row = Get-Status $state | Where-Object { $_.id -eq 'T-1001' }
        $row.live       | Should -BeTrue -Because 'crew.json keeps T-1001 while herdr only ever knew t-1001'
        $row.agentState | Should -Be 'working'
    }

    It 'matches an id that normalisation had to rewrite, not just a clean pass-through' {
        # `9lives` cannot be a herdr name - it must start with a letter - so ConvertTo-HerdrAgentName
        # strips the digit and appends a digest of the original id to keep it collision-proof.
        # Joining on the raw id would report this worker dead while it was running.
        $herdrName = ConvertTo-HerdrAgentName -Name '9lives'
        $herdrName | Should -Not -Be '9lives' -Because 'this case only tests anything if the two differ'

        Set-HerdrAgents @(@{ name = $herdrName; agent_status = 'working'; title = '' })
        $state = New-CrewFile -Name 'normalised' -Workers @{
            '9lives' = @{ ticket = 'T-9'; kind = 'ticket'; repo = 'acme-api'; stage = 'dispatched' }
        }

        (Get-Status $state)[0].live | Should -BeTrue
    }

    It 'reports a worker herdr has never heard of as not live' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'working'; title = '' })
        $state = New-CrewFile -Name 'gone' -Workers @{
            'T-1002' = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'acme-api'; stage = 'ready' }
        }

        $row = Get-Status $state | Where-Object { $_.id -eq 'T-1002' }
        $row.live        | Should -BeFalse
        $row.agentState  | Should -Be ''
        $row.agentStatus | Should -Be ''
    }

    It 'reports a pre-herdr worker id as not live rather than failing the whole join' {
        # A supervisor-minted id from the `claude --bg` era was never a herdr name and never will
        # be. It must read as ended, and it must not stop the workers beside it being reported.
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'idle'; title = '' })
        $state = New-CrewFile -Name 'legacy' -Workers @{
            'b0f00ff5' = @{ ticket = 'acme-old'; kind = 'adhoc';  repo = 'acme-web'; stage = 'ready' }
            'T-1001'   = @{ ticket = 'T-1001';   kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        $rows = Get-Status $state
        $rows.Count | Should -Be 2
        ($rows | Where-Object { $_.id -eq 'b0f00ff5' }).live | Should -BeFalse
        ($rows | Where-Object { $_.id -eq 'T-1001'   }).live | Should -BeTrue
    }
}

Describe 'herdr''s state words are reported as herdr''s, never as the old vocabulary' {
    # This is the mapping the whole port turns on. herdr's `idle` is "not mid-turn", which includes
    # a worker that has only just started and has not been given its brief yet. The old
    # `claude agents --json` used `done` for a worker that had finished. Translating one to the
    # other reports every worker finished the moment it starts.
    It 'carries idle through as idle, and never renames it to done or finished' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'idle'; title = '' })
        $state = New-CrewFile -Name 'idle' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'dispatched' }
        }

        $row = (Get-Status $state)[0]
        $row.live       | Should -BeTrue -Because 'idle is a live worker sitting at its prompt'
        $row.agentState | Should -Be 'idle'
        $row.agentState | Should -Not -Be 'done'
        $row.agentState | Should -Not -Be 'finished'
    }

    It 'carries each of herdr''s five states through unchanged' {
        foreach ($s in @('idle', 'working', 'blocked', 'done', 'unknown')) {
            Set-HerdrAgents @(@{ name = 't-1001'; agent_status = $s; title = '' })
            $state = New-CrewFile -Name "state-$s" -Workers @{
                'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
            }
            (Get-Status $state)[0].agentState | Should -Be $s
        }
    }

    It 'surfaces blocked, because a blocked worker is waiting on a person' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'blocked'; title = 'Do you trust this folder?' })
        $state = New-CrewFile -Name 'blocked' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'dispatched' }
        }

        $row = (Get-Status $state)[0]
        $row.live        | Should -BeTrue
        $row.agentState  | Should -Be 'blocked'
        $row.agentStatus | Should -Be 'Do you trust this folder?'
    }
}

Describe 'a worker sitting on a prompt reports blocked, whatever herdr calls it' {
    # The measured failure, in both the directions it was measured in. herdr called a worker on an
    # unanswered menu `idle`, matched by live_prompt_box while every blocked rule failed, and
    # minutes later called that same still-blocked worker `done`. Since a wait with no -Until
    # returns on idle, done or blocked, either word wakes the Hand claiming completion - so a
    # worker waiting on a person is reported as finished, its worktree torn down, and work nobody
    # did reported as delivered.

    It 'corrects <herdrState> to blocked when the live screen shows a menu' -ForEach @(
        @{ herdrState = 'idle' }
        @{ herdrState = 'done' }
    ) {
        Set-HerdrAgents -Agents @(@{ name = 't-1001'; agent_status = $herdrState; title = 'Which approach?' }) `
                        -Screens @{ 't-1001' = $script:BlockedScreen }
        $state = New-CrewFile -Name "corrected-$herdrState" -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        $row = (Get-Status $state)[0]
        $row.live       | Should -BeTrue
        $row.agentState | Should -Be 'blocked' -Because "herdr called a worker on an open menu $herdrState"
    }

    It 'leaves a genuinely finished worker at the word herdr gave it' {
        Set-HerdrAgents -Agents @(@{ name = 't-1001'; agent_status = 'idle'; title = '' }) `
                        -Screens @{ 't-1001' = $script:FinishedScreen }
        $state = New-CrewFile -Name 'uncorrected' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        (Get-Status $state)[0].agentState |
            Should -Be 'idle' -Because 'the correction only fires on a screen that is actually showing a prompt'
    }

    It 'reads the live viewport and never the scrollback' {
        # `recent` and `recent-unwrapped` include history, so a worker that answered a menu earlier
        # would read as blocked for the rest of its life.
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'working'; title = '' })
        $state = New-CrewFile -Name 'viewport' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }
        $null = Get-Status $state

        $reads = @(Get-Content -LiteralPath $script:CallLog | Where-Object { $_ -like '*agent read*' })
        $reads.Count | Should -Be 1
        $reads[0]    | Should -BeLike '*--source visible*'
        $reads[0].Contains('recent') | Should -BeFalse
    }
}

Describe 'the output shape other code and the skills format on' {
    # Eight properties grew to eleven when a session worker learned to carry several items, and to
    # twelve when `over` was added, and to thirteen with `archived`. Each new one comes last, so
    # every earlier one keeps its place and its name.
    It 'emits exactly the thirteen documented properties, the original eight first and unmoved' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'working'; title = 'Running tests' })
        $state = New-CrewFile -Name 'shape' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'gating' }
        }

        $row = (Get-Status $state)[0]
        @($row.PSObject.Properties.Name) |
            Should -Be @('id', 'ticket', 'repo', 'stage', 'live', 'agentState', 'agentStatus', 'waitingOn',
                         'session', 'items', 'itemsError', 'over', 'archived')
        $row.ticket | Should -Be 'T-1001'
        $row.repo   | Should -Be 'acme-web'
        $row.stage  | Should -Be 'gating'
        $row.live   | Should -BeOfType [bool]
    }

    It 'reads an ordinary worker as not a session, carrying its one ticket' {
        Set-HerdrAgents @()
        $state = New-CrewFile -Name 'ordinary-items' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'gating' }
        }
        $row = (Get-Status $state)[0]
        $row.session      | Should -BeFalse
        @($row.items)     | Should -Be @('T-1001')
        $row.itemsError   | Should -Be ''
    }

    # A `fief` session's warm worker is one worker with its list, not one row per fix.
    It 'reads a session worker as one row carrying every id on its branch, in order' {
        Set-HerdrAgents @()
        $state = New-CrewFile -Name 'session-items' -Workers @{
            'acme-api-session' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'
                                    session = $true
                                    items = @(@{ id = 'T-1001'; kind = 'ticket' }, @{ id = 'fix-header'; kind = 'adhoc' },
                                              @{ id = 'T-1003'; kind = 'ticket' }) }
        }
        $rows = @(Get-Status $state)
        $rows.Count          | Should -Be 1
        $rows[0].session     | Should -BeTrue
        @($rows[0].items)    | Should -Be @('T-1001', 'fix-header', 'T-1003')
    }

    It 'says an item list it cannot read is unreadable rather than showing it empty' {
        Set-HerdrAgents @()
        $state = New-CrewFile -Name 'broken-items' -Workers @{
            'acme-api-session' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'
                                    session = $true; items = @(@{ name = 'T-1001' }) }
        }
        $row = (Get-Status $state)[0]
        @($row.items).Count | Should -Be 0
        $row.itemsError     | Should -BeLike '*cannot be read*'
    }

    # A worker parked on the King's own decision has settled, so herdr reports it `idle` exactly
    # like a finished one. Without the pointer on the row there is nothing here that can tell them
    # apart, and every caller describes a worker waiting on an answer as still working.
    It 'carries the pointer through, so a parked worker is not reported as a working one' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'idle'; title = 'done for now' },
                          @{ name = 't-1002'; agent_status = 'idle'; title = 'done for now' })
        $state = New-CrewFile -Name 'parked' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing'
                          waiting_on = 'T-1001-shorter-hero-copy' }
            'T-1002' = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        $rows = Get-Status $state
        $parked   = $rows | Where-Object { $_.id -eq 'T-1001' }
        $finished = $rows | Where-Object { $_.id -eq 'T-1002' }

        $parked.waitingOn   | Should -Be 'T-1001-shorter-hero-copy'
        $finished.waitingOn | Should -Be '' -Because 'a record saved before the field existed is null, never absent'
        $parked.agentState  | Should -Be $finished.agentState -Because 'liveness cannot tell the two apart'
    }

    It 'keeps crew.json as the authority for intent even while herdr is the authority for liveness' {
        # herdr knows nothing about tickets, repos or stages, so a live agent must never overwrite
        # them - the two sources answer different questions.
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'idle'; title = 'anything at all' })
        $state = New-CrewFile -Name 'intent' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready' }
        }

        $row = (Get-Status $state)[0]
        $row.stage  | Should -Be 'ready'
        $row.repo   | Should -Be 'acme-web'
    }
}

Describe 'liveness costs one call plus a corrected state per live worker' {
    # The presence call is still one for the whole fleet. What the screen correction adds is
    # bounded by the LIVE workers only, which is the point: a dead or pre-herdr worker has no
    # screen to read, so a crew.json full of finished work costs nothing extra. The correction is
    # worth what it does cost, because the alternative is reporting a worker that is waiting on a
    # person as finished.
    It 'makes one list call, and none at all for the two workers herdr does not know' {
        Set-HerdrAgents @(
            @{ name = 't-1001'; agent_status = 'working'; title = '' },
            @{ name = 't-1002'; agent_status = 'idle';    title = '' }
        )
        $state = New-CrewFile -Name 'fleet' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'r'; stage = 'implementing' }
            'T-1002' = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'r'; stage = 'ready' }
            'T-1003' = @{ ticket = 'T-1003'; kind = 'ticket'; repo = 'r'; stage = 'landed' }
            'T-1004' = @{ ticket = 'T-1004'; kind = 'ticket'; repo = 'r'; stage = 'failed' }
        }

        (Get-Status $state).Count | Should -Be 4

        $calls = @(Get-Content -LiteralPath $script:CallLog | Where-Object { $_.Trim() })
        @($calls | Where-Object { $_ -like '*agent list*' }).Count |
            Should -Be 1 -Because 'presence is still one call for the whole fleet'
        @($calls | Where-Object { $_ -like '*agent read*' }).Count |
            Should -Be 2 -Because 'only the two live workers have a screen worth reading'
        Get-HerdrCallCount | Should -Be 5
    }

    # A finished review or read-only investigation is over like a landed one; `ready` still waits.
    It 'says which workers are over, reported among them' {
        Set-HerdrAgents @()
        $state = New-CrewFile -Name 'over' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'r'; stage = 'implementing' }
            'T-1002' = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'r'; stage = 'ready' }
            'T-1003' = @{ ticket = 'T-1003'; kind = 'ticket'; repo = 'r'; stage = 'landed' }
            'T-1004' = @{ ticket = 'T-1004'; kind = 'ticket'; repo = 'r'; stage = 'failed' }
            'T-1005' = @{ ticket = 'T-1005'; kind = 'ticket'; repo = 'r'; stage = 'reported' }
        }

        $rows = Get-Status $state
        $over = @($rows | Where-Object { $_.over } | ForEach-Object id | Sort-Object)
        $over | Should -Be @('T-1003', 'T-1004', 'T-1005')
    }

    It 'makes no call at all when crew.json holds no workers' {
        Set-HerdrAgents @()
        $state = New-CrewFile -Name 'nobody' -Workers @{}

        (Get-Status $state).Count | Should -Be 0
        Get-HerdrCallCount | Should -Be 0 -Because 'nothing to join means nothing to ask herdr about'
    }

    It 'makes no call at all when crew.json does not exist' {
        Set-HerdrAgents @()
        (Get-Status (Join-Path $TestDrive 'no-such-crew.json')).Count | Should -Be 0
        Get-HerdrCallCount | Should -Be 0
    }
}

Describe 'a herdr that cannot answer reports no live workers rather than inventing them' {
    It 'reads a server that is not running as no live agents' {
        # herdr's panes die with its server, so server_not_running really does mean no worker is
        # alive. It is an ordinary answer, not a fault, and it must not take the join down.
        @{ id = 'cli:agent:list'; error = @{ code = 'server_not_running'; message = 'no herdr server is running' } } |
            ConvertTo-Json -Depth 6 | Set-Content -Path $script:Response -Encoding utf8

        $state = New-CrewFile -Name 'noserver' -Workers @{
            'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing' }
        }

        { Get-Status $state } | Should -Not -Throw
        $rows = Get-Status $state
        $rows.Count       | Should -Be 1
        $rows[0].live     | Should -BeFalse
        $rows[0].stage    | Should -Be 'implementing' -Because 'intent survives a liveness answer of none'
    }
}

# The archive holds records moved out of crew.json as stale - Crew.psm1's header owns that. It is a
# row source only when asked, and never opened otherwise.
Describe 'the archive is read only when asked' {
    BeforeAll {
        function New-ArchivedFleet {
            param([Parameter(Mandatory)][string]$Name, [string]$ArchiveText)
            $dir = Join-Path $TestDrive $Name
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            $state = Join-Path $dir 'crew.json'
            @{ workers = @{ 'T-1001' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'gating' } } } |
                ConvertTo-Json -Depth 8 | Set-Content -Path $state -Encoding utf8
            $archive = Join-Path $dir 'crew-archive.json'
            if ($PSBoundParameters.ContainsKey('ArchiveText')) {
                Set-Content -Path $archive -Value $ArchiveText -Encoding utf8
            } else {
                @{ kind = 'kingshand-crew-archive'; workers = @{
                    'T-0900@2026-01-01T00:00:00Z' = @{ id = 'T-0900'; ticket = 'T-0900'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready'
                                  archived_at = '2026-01-01T00:00:00Z'; archive_reason = 'copy gone' } } } |
                    ConvertTo-Json -Depth 8 | Set-Content -Path $archive -Encoding utf8
            }
            $state
        }
    }

    It 'lists crew.json alone without -IncludeArchive, each row archived false' {
        Set-HerdrAgents @()
        $rows = Get-Status (New-ArchivedFleet 'archive-off')
        @($rows.id) | Should -Be @('T-1001')
        $rows[0].archived | Should -BeFalse
    }

    It 'never opens the archive without -IncludeArchive, so a broken one changes nothing' {
        Set-HerdrAgents @()
        $rows = Get-Status (New-ArchivedFleet 'archive-off-broken' -ArchiveText 'not json {')
        @($rows.id) | Should -Be @('T-1001')
    }

    It 'adds each archived record as a row marked archived with -IncludeArchive' {
        Set-HerdrAgents @()
        $rows = (& $script:StatusScript -StatePath (New-ArchivedFleet 'archive-on') -IncludeArchive).ToArray()
        @($rows | Sort-Object id | ForEach-Object id) | Should -Be @('T-0900', 'T-1001')
        ($rows | Where-Object id -eq 'T-0900').archived | Should -BeTrue
        ($rows | Where-Object id -eq 'T-0900').live     | Should -BeFalse
        ($rows | Where-Object id -eq 'T-1001').archived | Should -BeFalse
    }

    It 'never reads an archived row as live, even when a worker with its id is running' {
        Set-HerdrAgents @(@{ name = 't-1001'; agent_status = 'working'; title = 'on the parser' })
        $state = New-ArchivedFleet 'archive-reused'
        @{ kind = 'kingshand-crew-archive'; workers = @{
            'T-1001@2026-01-01T00:00:00Z' = @{ id = 'T-1001'; ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready'
                                              archived_at = '2026-01-01T00:00:00Z'; archive_reason = 'copy gone' } } } |
            ConvertTo-Json -Depth 8 | Set-Content -Path (Join-Path (Split-Path $state) 'crew-archive.json') -Encoding utf8
        $rows = (& $script:StatusScript -StatePath $state -IncludeArchive).ToArray()
        $current  = @($rows | Where-Object { $_.id -eq 'T-1001' -and -not $_.archived })
        $archived = @($rows | Where-Object { $_.id -eq 'T-1001' -and $_.archived })
        $current.Count  | Should -Be 1
        $archived.Count | Should -Be 1
        $current[0].live        | Should -BeTrue
        $current[0].agentState  | Should -Be 'working'
        $current[0].agentStatus | Should -Be 'on the parser'
        $archived[0].live        | Should -BeFalse
        $archived[0].agentState  | Should -Be ''
        $archived[0].agentStatus | Should -Be ''
    }

    It 'makes no herdr call for a fleet that is only archived rows' {
        Set-HerdrAgents @()
        $state = New-ArchivedFleet 'archive-only'
        @{ workers = @{} } | ConvertTo-Json -Depth 8 | Set-Content -Path $state -Encoding utf8
        $rows = (& $script:StatusScript -StatePath $state -IncludeArchive).ToArray()
        @($rows.id) | Should -Be @('T-0900')
        $rows[0].live | Should -BeFalse
        Get-HerdrCallCount | Should -Be 0
    }

    It 'throws on an archive it cannot read when asked, rather than listing it as empty' {
        Set-HerdrAgents @()
        { & $script:StatusScript -StatePath (New-ArchivedFleet 'archive-on-broken' -ArchiveText '{"x":1}') -IncludeArchive } |
            Should -Throw '*not a crew archive*'
    }
}
