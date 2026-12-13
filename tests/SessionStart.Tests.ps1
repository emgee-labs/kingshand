# Get-SessionStart.ps1 runs from a SessionStart hook, which means two things this suite exists to
# hold. It must never throw, because a digest that explodes is a session that will not start; and
# it must state absence plainly, because a fresh session's whole picture of the fleet comes from
# this one block and a silently omitted fact reads as a fact that is not there.
#
# Every case runs against its own throwaway root under TestDrive, with a fake toolchain check and a
# fake budget file. The live $env:KINGSHAND_HOME\data\ and $env:KINGSHAND_HOME\state\ are never read and
# never written by this suite.

BeforeAll {
    $script:DigestScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Get-SessionStart.ps1'

    function New-Fixture {
        param(
            [Parameter(Mandatory)][string]$Name,
            [switch]$NoDataDirectory,
            [switch]$FailingPrereqs,
            [switch]$NoVersionFile,
            [switch]$Maintainer
        )
        $root = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Force -Path $root | Out-Null

        # A version nothing else on this machine has, so a digest that read the live installation's
        # VERSION instead of the fixture's would be obvious rather than plausible.
        if (-not $NoVersionFile) {
            Set-Content -Path (Join-Path $root 'VERSION') -Value '9.9.9' -Encoding utf8
        }
        if (-not $NoDataDirectory) {
            New-Item -ItemType Directory -Force -Path (Join-Path $root 'data') | Out-Null
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'state')  | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'config') | Out-Null
        # The maintainer marker. Absent by default, as it is on every installation but a maintainer's.
        if ($Maintainer) {
            New-Item -ItemType File -Force -Path (Join-Path $root 'config\maintainer') | Out-Null
        }

        # A real toolchain check reads this machine, so its verdict would vary between machines and
        # between days. Both shapes are faked here so each case chooses the verdict it is testing.
        $prereq = Join-Path $root 'prereq.ps1'
        if ($FailingPrereqs) {
            Set-Content -Path $prereq -Encoding utf8 -Value @(
                'Write-Host "Checking crew prerequisites"'
                'Write-Host "  OK  git            C:\git.exe"'
                'Write-Host ""'
                'Write-Host "FAILED:"'
                'Write-Host "  - lavish-axi not found. Run: npm install -g lavish-axi"'
                'exit 1'
            )
        } else {
            Set-Content -Path $prereq -Encoding utf8 -Value @(
                'Write-Host "Checking crew prerequisites"'
                'Write-Host "  OK  git            C:\git.exe"'
                'Write-Host ""'
                'Write-Host "All prerequisites satisfied."'
                'exit 0'
            )
        }

        [pscustomobject]@{
            Root         = $root
            Data         = Join-Path $root 'data'
            State        = Join-Path $root 'state\crew.json'
            Registry     = Join-Path $root 'data\projects.md'
            Budget       = Join-Path $root 'config\startup-memory-budget'
            Instructions = Join-Path $root 'instructions.md'
            Version      = Join-Path $root 'VERSION'
            Prereq       = $prereq
            Maintainer   = Join-Path $root 'config\maintainer'
            # The checkout the new-release notice reads. The fixture root is not a git repository,
            # so by default the notice says it could not check; a case about the notice points this
            # at a real clone with its own bare remote instead. Never the live installation, whose
            # remote is a real server.
            ReleaseRepo  = $root
            # Absent unless a case writes one, which is the ordinary state on a machine where no
            # review surface has ever been opened. Passed explicitly by Get-Digest for the same
            # reason every other path is: unset, it would resolve to the live store belonging to
            # whoever is running the suite, and their own open surfaces would decide these cases.
            LavishState  = Join-Path $root 'lavish\state.json'
        }
    }

    # One session row in lavish-axi's own shape. Only the fields the digest reads are written, and
    # each is omittable, because the cases below need to drive an absent one as well as a present.
    function New-LavishStore {
        param(
            [Parameter(Mandatory)]$Fixture,
            [Parameter(Mandatory)][AllowEmptyCollection()][array]$Sessions,
            [switch]$NoSessionsField,
            [string]$RawText
        )
        New-Item -ItemType Directory -Force -Path (Split-Path $Fixture.LavishState -Parent) | Out-Null
        if ($PSBoundParameters.ContainsKey('RawText')) {
            Set-Content -LiteralPath $Fixture.LavishState -Value $RawText -Encoding utf8
            return $Fixture.LavishState
        }

        $map = [ordered]@{}
        $i = 0
        foreach ($s in $Sessions) {
            $map["key$i"] = $s
            $i++
        }
        $store = if ($NoSessionsField) { [ordered]@{ version = 1 } } else { [ordered]@{ sessions = $map } }
        $store | ConvertTo-Json -Depth 6 |
            Set-Content -LiteralPath $Fixture.LavishState -Encoding utf8
        $Fixture.LavishState
    }

    # `artifact_failures` is the second half of lavish-axi's own "nothing to collect" condition, so
    # it is drivable here the same way `pending_prompts` is - present and empty, present and
    # holding something, or absent altogether.
    function New-LavishSession {
        param([string]$File, $Pending, $Failures, [string]$Status = 'open',
              [string]$Updated = '2026-09-16T11:34:32Z')
        $row = [ordered]@{ file = $File; status = $Status; updated_at = $Updated }
        if ($PSBoundParameters.ContainsKey('Pending'))  { $row['pending_prompts']   = $Pending }
        if ($PSBoundParameters.ContainsKey('Failures')) { $row['artifact_failures'] = $Failures }
        else                                            { $row['artifact_failures'] = @() }
        $row
    }

    # Every path is passed explicitly, including Instructions and Version. An omitted parameter
    # falls back to Get-KingshandHome, which would read the live instructions.md belonging to
    # whoever is running the suite - their own standing preferences, printed into test output - and
    # the live VERSION, which would make the version line pass whatever the fixture holds.
    #
    # -QueueToon puts a stand-in tasks-axi first on PATH that answers with exactly those lines, so a
    # case can drive the queue - held decisions, an answer that will not decode - without a backlog.
    # Without it the real tasks-axi reads the fixture's own empty root.
    #
    # -OwnProcess runs the script in a child pwsh rather than in this one. A case that runs a copy of
    # the installation from another root needs it: the script imports its modules with -Force, so
    # in-process it loads every module a second time from the copy's bin\, and the session keeps
    # both. Every later file that mocks one of those modules then fails on "Multiple script or
    # manifest modules named ...". The child inherits the environment, PATH shim included, and the
    # digest comes back through Clixml so its text is exactly what the script returned.
    function Get-Digest {
        param([Parameter(Mandatory)]$Fixture, [switch]$Json, [switch]$ResolveLavishStatePath,
              [string[]]$QueueToon, [switch]$OwnProcess)
        $lavish = @{}
        if (-not $ResolveLavishStatePath) { $lavish['LavishStatePath'] = $Fixture.LavishState }
        $savedPath = $env:PATH
        if ($PSBoundParameters.ContainsKey('QueueToon')) {
            $shim = Join-Path $Fixture.Root 'queue-shim'
            New-Item -ItemType Directory -Force -Path $shim | Out-Null
            Set-Content -LiteralPath (Join-Path $shim 'queue.txt') -Value $QueueToon -Encoding utf8
            Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
            $queue = Join-Path $shim 'queue.txt'
            $null = New-TestExecutable -Path (Join-Path $shim 'tasks-axi') `
                -Cmd @("type `"$queue`"") -Sh @("cat '$($queue.Replace("'", "'\''"))'")
            $env:PATH = $shim + [IO.Path]::PathSeparator + $env:PATH
        }
        $digestArgs = @{
            DataPath         = $Fixture.Data
            StatePath        = $Fixture.State
            RegistryPath     = $Fixture.Registry
            BudgetPath       = $Fixture.Budget
            InstructionsPath = $Fixture.Instructions
            VersionPath      = $Fixture.Version
            PrereqScript     = $Fixture.Prereq
            QueueRoot        = $Fixture.Root
            MaintainerPath   = $Fixture.Maintainer
            ReleaseRepoPath  = $Fixture.ReleaseRepo
            Json             = [bool]$Json
        } + $lavish
        try {
            if (-not $OwnProcess) { return (& $script:DigestScript @digestArgs) }

            $own = Join-Path $TestDrive ('own-process-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path $own | Out-Null
            $argsFile = Join-Path $own 'args.xml'
            $outFile  = Join-Path $own 'out.xml'
            $runner   = Join-Path $own 'run.ps1'
            $digestArgs | Export-Clixml -LiteralPath $argsFile
            Set-Content -LiteralPath $runner -Encoding utf8 -Value @(
                'param([string]$Script, [string]$ArgsFile, [string]$OutFile)'
                '$a = Import-Clixml -LiteralPath $ArgsFile'
                '$r = & $Script @a'
                'Export-Clixml -LiteralPath $OutFile -InputObject $r'
            )
            $null = & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $runner `
                -Script $script:DigestScript -ArgsFile $argsFile -OutFile $outFile 2>&1
            if (-not (Test-Path -LiteralPath $outFile)) {
                throw "the digest run in its own process wrote no result (exit $LASTEXITCODE)"
            }
            Import-Clixml -LiteralPath $outFile
        } finally { $env:PATH = $savedPath }
    }

    # Same shape the registry parser expects: one entry line, with its indented path: line
    # immediately after it.
    function Add-RegistryEntry {
        param(
            [Parameter(Mandatory)]$Fixture,
            [Parameter(Mandatory)][string]$Line,
            [Parameter(Mandatory)][string]$Path
        )
        if (-not (Test-Path $Fixture.Registry)) {
            Set-Content -Path $Fixture.Registry -Value '# Projects' -Encoding utf8
        }
        Add-Content -Path $Fixture.Registry -Encoding utf8 -Value @('', $Line, "      path: $Path")
    }
}

# The digest script imports its modules with -Force in this process, and one case runs a copied
# installation. Neither may leave a second copy of a bin\ module behind for the files after this one.
AfterAll {
    Import-Module (Join-Path $PSScriptRoot 'ModuleIsolation.psm1') -Force
    Assert-NoStrayModuleCopy -BinPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin')
}

# regency's rule used to be "record it, never answer it". This change deliberately overrides it: a
# decision a worker wrote into its report may be answered in the King's stead on `petition`'s
# reversibility test. The digest is the Hand's first input in exactly that scenario, and CLAUDE.md
# tells it to trust the digest rather than re-read the fleet behind it - so a digest still carrying
# the old prohibition reinstates the overridden rule before `regency` is ever loaded, and a worker
# parked on a reversible decision sits until morning.
Describe 'the away block routes a parked decision instead of forbidding an answer' {
    BeforeAll {
        $script:Away = New-Fixture 'away'
        Set-Content -Path (Join-Path $script:Away.Root 'state\.afk') -Encoding utf8 `
            -Value @('since: 2026-09-04T08:33:19.8396570Z')
        $script:AwayText = Get-Digest $script:Away
    }

    It 'reports the regency and points at the skill carrying the test rather than restating it' {
        $script:AwayText.Contains('AWAY: a regency is in force') | Should -BeTrue
        $script:AwayText.Contains('load `regency`') |
            Should -BeTrue -Because 'the digest points at the skill that owns the reversibility test'
        $script:AwayText.Contains('reversib') |
            Should -BeFalse -Because 'petition owns that test and the digest never restates it'
    }

    It 'does not tell the Hand never to answer a worker''s question' {
        $script:AwayText |
            Should -Not -Match "never answer a worker's question" `
            -Because 'that is the rule this change overrides, and the digest is read before regency'
    }

    It 'splits a blocked prompt by office and personal and routes a report''s decision to petition' {
        $script:AwayText.Contains('never answer a prompt a worker is blocked on') |
            Should -BeFalse -Because 'a personal project''s prompt inside its brief is answered while he is away'
        $script:AwayText.Contains('only on a personal project and inside its brief') |
            Should -BeTrue -Because 'the digest is read before regency and must carry the personal-project rule'
        $script:AwayText.Contains('on an office project it waits') |
            Should -BeTrue -Because 'an office project''s prompt still waits for the King'
        $script:AwayText.Contains('decided under `petition`') |
            Should -BeTrue -Because 'a decision written into a report is decided, not left parked'
    }

    It 'stays two lines rather than growing into a paragraph' {
        $lines = @($script:AwayText -split "`r?`n")
        $i = [array]::FindIndex($lines, [Predicate[string]] { $args[0] -match 'AWAY: a regency is in force' })
        $i | Should -Not -Be -1 -Because 'the away flag has to surface at all'
        $lines[$i + 1] | Should -Match 'Batch everything that does not need them'
        $lines[$i + 2] |
            Should -Not -Match 'petition|blocked on' -Because 'the block is two lines, not a paragraph'
    }

    It 'says nothing about a regency when the flag is absent' {
        $bare = Get-Digest (New-Fixture 'no-away')
        $bare.Contains('AWAY:') |
            Should -BeFalse -Because 'the block is the flag''s consequence, not a permanent heading'
    }

    # The journal's file name comes from the flag's since:, so a flag nobody can read is a regency
    # nothing can be recorded for. That is invisible otherwise - the away line would look normal and
    # every outcome of the period would be lost exactly as it was before the journal existed.
    It 'says the away period has no journal when the flag carries no readable since' -ForEach @(
        @{ case = 'no since line';   flag = @('note: overnight') }
        @{ case = 'unparseable';     flag = @('since: last tuesday') }
    ) {
        $f = New-Fixture ('away-bad-' + ($case -replace '\W', '-'))
        Set-Content -Path (Join-Path $f.Root 'state\.afk') -Encoding utf8 -Value $flag
        $text = Get-Digest $f

        $text.Contains('AWAY: a regency is in force') |
            Should -BeTrue -Because 'the King is still away even when the flag is malformed'
        $text.Contains('NO JOURNAL:') |
            Should -BeTrue -Because 'a period nothing can be recorded for has to say so'
        $text | Should -Match 'Nothing can be recorded for this away period until that is fixed'
    }
}

Describe 'a session with nothing recorded still gets a digest' {
    BeforeAll {
        $script:Bare     = New-Fixture 'bare'
        $script:BareText = Get-Digest $script:Bare
    }

    It 'renders without throwing when the registry, crew and context files are all absent' {
        { Get-Digest $script:Bare } | Should -Not -Throw
    }

    It 'renders every section even though each one is empty' {
        foreach ($section in @('=== KINGSHAND SESSION START', 'FLEET', 'QUEUE', 'CONTEXT')) {
            $script:BareText.Contains($section) |
                Should -BeTrue -Because "a section that renders only when populated is a delta, not a digest: $section"
        }
    }

    It 'says an empty registry means nothing can be dispatched yet' {
        $script:BareText.Contains('nothing can be dispatched until a project is registered with /annex') |
            Should -BeTrue -Because 'an empty registry is a state with a consequence, and the consequence is the useful part'
    }

    It 'says there are no workers rather than omitting the line' {
        $script:BareText.Contains('Workers: none recorded.') | Should -BeTrue
    }

    It 'does not throw when the data directory itself does not exist' {
        $missing = New-Fixture 'no-data' -NoDataDirectory
        { Get-Digest $missing } | Should -Not -Throw
        (Get-Digest $missing).Contains('ABSENT') | Should -BeTrue
    }
}

# The digest is this session's whole picture of the fleet, and CLAUDE.md tells the Hand to trust it
# rather than re-read the fleet behind it. A worker parked on a decision the King owes has settled,
# so it is live and idle and prints identically to one still working - crew.json's pointer is the
# only thing that separates them, and dropping it from the line puts the guess back on the surface
# the field was added to take it off.
#
# Both workers are read live from a herdr stand-in on PATH, because that is the case the pointer
# is for, and because whether a worker recorded as working gets a line at all turns on liveness:
# read not live, it is counted rather than named. Left to this machine's own herdr, a server that
# answers and does not know these fixture workers counts them both, and the lines these cases read
# are never printed.
Describe 'a worker parked on a decision is not printed as a worker still working' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        # One answer to every call: the server is running, both workers are in the agent list, and
        # each reads `idle` - a parked worker's turn has ended cleanly - with nothing on its screen.
        $herdrDir = Join-Path $TestDrive 'herdr-parked'
        New-Item -ItemType Directory -Force -Path $herdrDir | Out-Null
        $answer = Join-Path $herdrDir 'answer.txt'
        Set-Content -LiteralPath $answer -Encoding utf8 -Value (
            '{"server":{"running":true,"status":"running","compatible":true},' +
            '"agents":[{"name":"w-parked","agent_status":"idle"},{"name":"w-running","agent_status":"idle"}],' +
            '"agent":{"name":"w-parked","agent_status":"idle"},"panes":[],"workspaces":[]}')
        $null = New-TestExecutable -Path (Join-Path $herdrDir 'herdr') `
            -Cmd @("type `"$answer`"", 'exit /b 0') -Sh @("cat '$answer'", 'exit 0')
        $script:HerdrLive = $herdrDir

        function Get-ParkedDigest {
            param([Parameter(Mandatory)]$Fixture)
            $saved = $env:PATH
            try {
                $env:PATH = $script:HerdrLive + [IO.Path]::PathSeparator + $env:PATH
                Get-Digest $Fixture
            } finally { $env:PATH = $saved }
        }

        $script:Parked = New-Fixture 'parked'
        @{
            workers = @{
                'w-parked'  = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing'
                                 waiting_on = 'T-1001-shorter-hero-copy' }
                'w-running' = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $script:Parked.State -Encoding utf8
        $script:ParkedText = Get-ParkedDigest $script:Parked
    }

    It 'names the decision the parked worker stopped on, on its own line' {
        $line = @($script:ParkedText -split "`r?`n" | Where-Object { $_ -match '^\s*- w-parked ' })[0]
        $line | Should -Not -BeNullOrEmpty -Because 'a live worker is always listed'
        $line.Contains('live/idle') |
            Should -BeTrue -Because 'liveness comes from the stand-in, never from this machine''s herdr'
        $line.Contains('last parked on decision T-1001-shorter-hero-copy') |
            Should -BeTrue -Because 'the pointer is the only thing that separates it from a worker making progress'
    }

    # The pointer is never cleared, so it names that key for the rest of the worker's life. A line
    # that asserted a live park would tell the King a decision is waiting on him that he answered
    # hours ago - on the surface CLAUDE.md tells the Hand to trust without re-reading the fleet.
    It 'says the park is the last one rather than asserting it is still open' {
        $line = @($script:ParkedText -split "`r?`n" | Where-Object { $_ -match '^\s*- w-parked ' })[0]
        $line -match ',\s*parked on decision' |
            Should -BeFalse -Because 'a worker answered hours ago still carries this key'
    }

    It 'adds nothing to the line of a worker that has never parked' {
        $line = @($script:ParkedText -split "`r?`n" | Where-Object { $_ -match '^\s*- w-running ' })[0]
        $line | Should -Not -BeNullOrEmpty
        $line.Contains('parked on decision') |
            Should -BeFalse -Because 'a null pointer is never parked, not parked on nothing'
    }

    It 'still renders without throwing, which is the whole contract of this script' {
        { Get-ParkedDigest $script:Parked } | Should -Not -Throw
    }
}

# A finished review or a read-only investigation is recorded `reported`. Counted with `ready`, it
# would sit in the live-or-waiting list for good and keep its project named as waiting on the King.
Describe 'a reported worker is over, the same as a landed one' {
    BeforeAll {
        $script:Rep = New-Fixture 'reported'
        foreach ($n in @('alpha', 'beta')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:Rep.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $script:Rep '- alpha [review-only] - alpha repo (added 2026-01-01)' (Join-Path $script:Rep.Root 'repos\alpha')
        Add-RegistryEntry $script:Rep '- beta [direct-PR] - beta repo (added 2026-01-02)' (Join-Path $script:Rep.Root 'repos\beta')
        @{
            workers = @{
                'w-reported' = @{ ticket = 'T-3001'; kind = 'ticket'; repo = 'alpha'; stage = 'reported' }
                'w-landed'   = @{ ticket = 'T-3002'; kind = 'ticket'; repo = 'beta'; stage = 'landed'; landed = $true }
                'w-ready'    = @{ ticket = 'T-3003'; kind = 'ticket'; repo = 'beta'; stage = 'ready' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $script:Rep.State -Encoding utf8
        $script:RepText = Get-Digest $script:Rep
    }

    It 'does not list the reported worker as live or not finished' {
        @($script:RepText -split "`r?`n" | Where-Object { $_ -match '^\s*- w-reported ' }).Count |
            Should -Be 0
        # Named either way: on a full line where it reads live, or by id on the waiting line.
        @($script:RepText -split "`r?`n" | Where-Object {
            $_ -match '^\s*- w-ready ' -or $_ -match '^\s*Waiting on you, not read live - .*\bready: w-ready\b'
        }).Count | Should -Be 1 -Because 'ready still means waiting on the merge'
    }

    It 'counts it beside the landed and failed ones' {
        $script:RepText.Contains('1 live or not finished, 1 landed, 1 reported and 0 failed') |
            Should -BeTrue
    }

    It 'does not name its project as having something live or waiting' {
        @($script:RepText -split "`r?`n" | Where-Object { $_ -match '^\s*- alpha \[' }).Count |
            Should -Be 0
        $script:RepText.Contains('1 with something live or waiting') | Should -BeTrue
    }
}

# The SessionStart hook ships inside the repository, so this digest fires on a fresh clone before
# anything is installed. The skills load from .claude\skills\ and are readable at once, but the
# toolchain and local directories every one of them depends on are not there yet. A digest that
# says "run /annex" to someone who has not set up yet sends them after something that cannot work.
# install.ps1 creates data\, so its absence is the signal.
# KINGSHAND_HOME wins over a script's own location, which is right for the ordinary case and wrong
# for exactly one: a second clone, whose install.ps1 finds the variable already claimed by the
# first and leaves it alone. That copy then runs its own code against the other installation's
# data, and the digest names directories the reader never chose. The precedence is deliberate; the
# silence was the defect.
Describe 'two cross-wired installations are named rather than left to confuse' {
    AfterEach { Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue }

    It 'says so when KINGSHAND_HOME points somewhere other than this copy' {
        $env:KINGSHAND_HOME = Join-Path $TestDrive 'some-other-install'
        $text = Get-Digest (New-Fixture 'cross-wired')
        $text.Contains('HOME MISMATCH') | Should -BeTrue
        $text.Contains('Two cross-wired') | Should -BeFalse -Because 'the heading is the marker, not the prose'
        $text.Contains('so everything below is read from there') | Should -BeTrue
    }

    It 'names both paths, so the reader can tell which copy is which' {
        $other = Join-Path $TestDrive 'some-other-install'
        $env:KINGSHAND_HOME = $other
        $text = Get-Digest (New-Fixture 'cross-wired-paths')
        $text.Contains($other) | Should -BeTrue
        $text.Contains('Run install.ps1 -Force here to claim it') | Should -BeTrue
    }

    It 'names the variable''s root once, on the HOME line, when that is where it reads from' {
        $f = New-Fixture 'cross-wired-home'
        $env:KINGSHAND_HOME = $f.Root
        $lines = @((Get-Digest $f) -split "`r?`n")
        $lines | Should -Contain '  but KINGSHAND_HOME points at HOME, so everything below is read from there.'
        $here = Split-Path (Split-Path $script:DigestScript -Parent) -Parent
        $lines | Should -Contain "  This copy lives at $here" -Because 'the one path the HOME line does not show'
        @($lines | Where-Object { $_.Contains($f.Root) -and -not $_.StartsWith('UPDATE_CHECK:') }).Count |
            Should -Be 1 -Because 'only the HOME line names the root'
    }

    It 'stays silent when the variable agrees with this copy' {
        $env:KINGSHAND_HOME = Split-Path (Split-Path $script:DigestScript -Parent) -Parent
        (Get-Digest (New-Fixture 'home-agrees')).Contains('HOME MISMATCH') |
            Should -BeFalse -Because 'the ordinary case is a variable that matches, and it must not warn'
    }

    It 'stays silent when the variable is unset' {
        Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue
        (Get-Digest (New-Fixture 'home-unset')).Contains('HOME MISMATCH') |
            Should -BeFalse -Because 'unset is the ordinary state of a fresh clone, never an error'
    }
}

Describe 'a fresh clone is told to set up, and is not sent after a skill that cannot work yet' {
    BeforeAll {
        $script:Fresh     = New-Fixture 'fresh-clone' -NoDataDirectory
        $script:FreshText = Get-Digest $script:Fresh
    }

    It 'leads with a first-run banner' {
        $script:FreshText.Contains('NOT SET UP YET') | Should -BeTrue
        $script:FreshText.Contains('This looks like a fresh clone') | Should -BeTrue
    }

    It 'names the one thing that works, in the words the setup skill answers to' {
        $script:FreshText.Contains('Tell the Hand "set it up".') | Should -BeTrue
        $script:FreshText.Contains('The one useful next step is "set it up".') | Should -BeTrue
    }

    It 'does not name /annex while it is still unreachable' {
        $script:FreshText.Contains('/annex') |
            Should -BeFalse -Because 'the registry and toolchain it needs are created by install.ps1, which has not run'
        $script:FreshText.Contains('nothing can be dispatched until "set it up" has run first.') |
            Should -BeTrue -Because 'the registry line names the same step the banner does, as a sentence'
        $script:FreshText.Contains('until set it up first') |
            Should -BeFalse -Because 'a new reader''s first screen should not read as a typo'
    }

    # A fresh clone has no check record, so without this the digest always asked a brand-new user
    # about the weekly dependency check before they had installed anything it checks.
    It 'does not ask about the weekly dependency check before setup has run' {
        $script:FreshText.Contains('DEPENDENCY_CHECK_DUE') |
            Should -BeFalse -Because 'the one step that works on a fresh clone is "set it up"'
        $installed = New-Fixture 'installed-never-checked' -Maintainer
        (Get-Digest $installed).Contains('DEPENDENCY_CHECK_DUE: the weekly dependency check has never run on this machine.') |
            Should -BeTrue -Because 'once installed, a check that never ran is due again'
    }

    It 'still renders every other section rather than stopping at the banner' {
        foreach ($section in @('FLEET', 'QUEUE', 'CONTEXT')) {
            $script:FreshText.Contains($section) |
                Should -BeTrue -Because 'the banner is a heading, not an early return'
        }
    }

    It 'drops the banner once the installation exists' {
        $installed = New-Fixture 'already-installed'
        $text = Get-Digest $installed
        $text.Contains('NOT SET UP YET') | Should -BeFalse
        $text.Contains('/annex') |
            Should -BeTrue -Because 'once the installation exists, naming the real next step is correct again'
    }
}

# The registry is named only where something is live or waiting there - a worker not yet finished,
# a decision of the King's held in the queue - or where the entry itself is broken. Everything else
# is a count, because a digest that lists every project with its path does not fit the harness's
# inline limit, and a digest that does not fit is cut to a preview.
Describe 'the registry names the projects with something live or waiting, with their posture' {
    BeforeAll {
        # One worker record per project, so each is live or waiting in the digest's terms. Liveness
        # is unknown in a fixture, and unknown is never read as dead.
        function Add-FixtureWorkers {
            param([Parameter(Mandatory)]$Fixture, [Parameter(Mandatory)][string[]]$Projects)
            $w = @{}
            foreach ($n in $Projects) { $w["w-$n"] = @{ ticket = "w-$n"; kind = 'adhoc'; repo = $n; stage = 'gating' } }
            @{ workers = $w } | ConvertTo-Json -Depth 10 | Set-Content -Path $Fixture.State -Encoding utf8
        }
        function Get-ProjectLine {
            param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Name)
            @($Text -split "`r?`n" | Where-Object { $_ -match "^\s*- $([regex]::Escape($Name)) \[" })[0]
        }

        $script:Reg = New-Fixture 'registry'
        foreach ($n in @('alpha', 'beta', 'gamma', 'delta')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:Reg.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $script:Reg '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $script:Reg.Root 'repos\alpha')
        Add-RegistryEntry $script:Reg '- beta [no-mistakes +yolo] - beta repo (added 2026-01-02)' (Join-Path $script:Reg.Root 'repos\beta')
        Add-RegistryEntry $script:Reg '- gamma [local-only] - gamma repo (added 2026-01-03)' (Join-Path $script:Reg.Root 'repos\gamma')
        Add-RegistryEntry $script:Reg '- delta [local-only] - nothing under way (added 2026-01-04)' (Join-Path $script:Reg.Root 'repos\delta')
        Add-FixtureWorkers $script:Reg @('alpha', 'beta', 'gamma')
        $script:RegText = Get-Digest $script:Reg
    }

    It 'counts every registered project, and how many have something live or waiting' {
        $script:RegText.Contains('Projects: 4 registered') | Should -BeTrue
        $script:RegText.Contains('3 with something live or waiting') | Should -BeTrue
    }

    It 'names <name> with its posture and yolo standing' -ForEach @(
        @{ name = 'alpha'; line = '- alpha [direct-PR] yolo off' }
        @{ name = 'beta';  line = '- beta [no-mistakes] yolo on' }
        @{ name = 'gamma'; line = '- gamma [local-only] yolo off' }
    ) {
        (Get-ProjectLine $script:RegText $name).Trim() | Should -Be $line
    }

    It 'counts a project with nothing live or waiting instead of naming it' {
        Get-ProjectLine $script:RegText 'delta' | Should -BeNullOrEmpty
        $script:RegText.Contains('... and 1 more with nothing live or waiting') | Should -BeTrue
    }

    It 'names a project whose decision is held in the queue, though no worker is there' {
        $f = New-Fixture 'registry-held'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\delta') | Out-Null
        Add-RegistryEntry $f '- delta [local-only] - held decision (added 2026-01-04)' (Join-Path $f.Root 'repos\delta')
        $text = Get-Digest $f -QueueToon @(
            'count: 0'
            'ready: 0 unblocked queued tasks'
            'held[1]{id,state,kind,repo,title,hold_reason,hold_kind,hold_until}:'
            '  delta-which-way,queued,task,delta,Which way,"The question is the King''s",captain,"-"'
        )
        (Get-ProjectLine $text 'delta').Trim() | Should -Be '- delta [local-only] yolo off'
    }

    # The permission is standing authority to merge to a branch that may deploy on merge, and the
    # digest is the King's whole picture of the fleet at session open. Without this an entry
    # carrying it printed byte-identical to one that did not.
    It 'says so on an entry carrying the merge permission, and stays silent on one that does not' {
        $f = New-Fixture 'registry-merge'
        foreach ($n in @('alpha', 'beta')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $f.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $f '- alpha [no-mistakes +yolo +merge] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-RegistryEntry $f '- beta [no-mistakes +yolo] - beta repo (added 2026-01-02)' (Join-Path $f.Root 'repos\beta')
        Add-FixtureWorkers $f @('alpha', 'beta')
        $text = Get-Digest $f
        (Get-ProjectLine $text 'alpha').Trim() | Should -Be '- alpha [no-mistakes] yolo on +merge'
        (Get-ProjectLine $text 'beta').Trim() |
            Should -Be '- beta [no-mistakes] yolo on' -Because 'a project without the permission prints exactly as it always has'
    }

    # An annotation the parser could not read in full never yields the permission, so the digest
    # must not announce one either - this is the surface the King would trust it from.
    It 'does not announce merge on an entry whose annotation could not be read in full' {
        $f = New-Fixture 'registry-merge-unreadable'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [no-mistakes garbage +merge] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-FixtureWorkers $f @('alpha')
        (Get-Digest $f).Contains('+merge') | Should -BeFalse
    }

    # The Hand writes ticket text itself and CLAUDE.md sends it to the family's shared rules before
    # it does. Where the digest names a project at all, it says which family that project is in.
    It 'says which family a project belongs to, and stays silent for one in none' {
        $f = New-Fixture 'registry-family'
        foreach ($n in @('alpha', 'beta')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $f.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $f '- alpha [direct-PR +yolo +family:acme] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-RegistryEntry $f '- beta [direct-PR +yolo] - beta repo (added 2026-01-02)' (Join-Path $f.Root 'repos\beta')
        Add-FixtureWorkers $f @('alpha', 'beta')
        $text = Get-Digest $f
        (Get-ProjectLine $text 'alpha').Trim() | Should -Be '- alpha [direct-PR] yolo on +family:acme'
        (Get-ProjectLine $text 'beta').Trim() |
            Should -Be '- beta [direct-PR] yolo on' -Because 'a project in no family prints exactly as it always has'
    }

    # An annotation the parser could not read in full yields no family, so the digest must not name
    # one - and a family the Hand read here and acted on would be one nothing else agrees with.
    It 'names no family on an entry whose annotation could not be read in full' {
        $f = New-Fixture 'registry-family-unreadable'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [no-mistakes garbage +family:acme] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-FixtureWorkers $f @('alpha')
        (Get-Digest $f).Contains('+family') | Should -BeFalse
    }

    It 'flags a registered project whose path is gone, naming the path, with nothing under way' {
        $f = New-Fixture 'registry-gone'
        $gone = Join-Path $f.Root 'repos\vanished'
        Add-RegistryEntry $f '- vanished [local-only] - deleted repo (added 2026-01-01)' $gone
        $line = Get-ProjectLine (Get-Digest $f) 'vanished'
        $line | Should -BeLike "*PATH MISSING: $gone*" -Because 'a posture that points nowhere cannot be dispatched into'
    }

    # The registry is maintained by hand as well as by /annex, and a name the index cannot turn into
    # a file name fails one brief at a time, always after the brief is on disk. Said here instead,
    # and said without taking the digest down: reading the registry may not throw.
    It 'flags a hand-written project name the index cannot resolve, without failing the digest' {
        $f = New-Fixture 'registry-unindexable'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\web') | Out-Null
        Add-RegistryEntry $f '- @acme/web [local-only] - a hand-written entry (added 2026-01-01)' (Join-Path $f.Root 'repos\web')

        $text = Get-Digest $f
        $text.Contains('Projects: 1 registered') |
            Should -BeTrue -Because 'the entry is flagged, not dropped - the user did register it'
        $text.Contains('NAME NOT INDEXABLE') |
            Should -BeTrue -Because 'the mismatch has to be visible before a brief is written for it'
        $text.Contains('@acme/web') | Should -BeTrue
    }

    It 'leaves a slug-shaped name unflagged' {
        $script:RegText.Contains('NAME NOT INDEXABLE') |
            Should -BeFalse -Because 'every fixture name here is one the index can resolve'
        $script:RegText.Contains('PATH MISSING') |
            Should -BeFalse -Because 'every fixture path was created on disk'
    }
}

Describe 'an absent context file is a fact, not an omission' {
    BeforeAll {
        $script:Ctx     = New-Fixture 'context-absent'
        $script:CtxText = Get-Digest $script:Ctx
    }

    It 'delimits king.md and marks it ABSENT' {
        $script:CtxText.Contains('----- BEGIN king.md') | Should -BeTrue
        $script:CtxText.Contains('ABSENT - nothing has been recorded about how the King works yet.') |
            Should -BeTrue -Because 'absent means no preferences recorded, and the digest must say which'
        $script:CtxText.Contains('----- END king.md -----') | Should -BeTrue
    }

    It 'delimits learnings.md and marks it ABSENT too' {
        $script:CtxText.Contains('----- BEGIN learnings.md') | Should -BeTrue
        $script:CtxText.Contains('ABSENT - no operational learnings have been recorded yet.') | Should -BeTrue
        $script:CtxText.Contains('----- END learnings.md -----') | Should -BeTrue
    }

    It 'delimits instructions.md and marks it ABSENT, exactly as it does a memory file' {
        # The King having stated nothing is an ordinary state. Treating it as an error, or as a
        # prompt to create the file, is how a tool ends up writing into the one file it may not.
        $script:CtxText.Contains('----- BEGIN instructions.md') | Should -BeTrue
        $script:CtxText.Contains('ABSENT - the King has stated no standing instructions. Read it, never write it.') |
            Should -BeTrue -Because 'absence here is a state the digest states plainly, not an omission'
        $script:CtxText.Contains('----- END instructions.md -----') | Should -BeTrue
    }

    It 'never invents a placeholder body for any of the three files' {
        $script:CtxText.Contains('EMPTY -') |
            Should -BeFalse -Because 'none of the three exists, so none is empty-but-present'
    }
}

Describe 'the King''s stated instructions reach the session verbatim' {
    It 'prints instructions.md in full, before either memory file' {
        $f = New-Fixture 'instructions-present'
        Set-Content -Path $f.Instructions -Encoding utf8 -Value @(
            '# Standing instructions'
            '- Lead with the answer, then the evidence.'
            '- Never open a pull request against an unregistered repository.'
        )
        $text = Get-Digest $f

        $text.Contains('- Lead with the answer, then the evidence.') |
            Should -BeTrue -Because 'a standing instruction the session never sees is not standing at all'
        $text.Contains('- Never open a pull request against an unregistered repository.') | Should -BeTrue

        # Ordering is load-bearing: what the King stated is read before what the Hand inferred.
        $text.IndexOf('----- BEGIN instructions.md') |
            Should -BeLessThan ($text.IndexOf('----- BEGIN king.md')) `
            -Because 'the stated word is read before the inferred one, never after it'
    }

    It 'is not counted against the startup-memory budget' {
        # 900 bytes of instructions against a budget of 10 tokens. If instructions.md were
        # accounted, this would report an overrun - and an overrun tells the Hand to run /chronicle,
        # which is a curation pass over a file nothing is allowed to curate.
        $f = New-Fixture 'instructions-unbudgeted'
        Set-Content -Path $f.Budget -Value '10' -NoNewline -Encoding utf8
        Set-Content -Path $f.Instructions -NoNewline -Encoding utf8 -Value ('x' * 900)
        $text = Get-Digest $f

        $text.Contains('STARTUP_MEMORY_BUDGET:') |
            Should -BeFalse -Because 'the budget measures what chronicle may prune, and chronicle may not prune this file'
        $text.Contains('  Startup memory: 0 of 10 estimated tokens.') |
            Should -BeTrue -Because 'with both memory files absent the accounted total is zero'
    }

    It 'reports an unreadable instructions.md rather than failing the digest' {
        $f = New-Fixture 'instructions-directory'
        New-Item -ItemType Directory -Force -Path $f.Instructions | Out-Null
        { Get-Digest $f } | Should -Not -Throw
        (Get-Digest $f).Contains('----- BEGIN instructions.md') | Should -BeTrue
    }
}

Describe 'an empty file and an absent file are different facts' {
    BeforeAll {
        $script:Mixed = New-Fixture 'context-empty'
        Set-Content -Path (Join-Path $script:Mixed.Data 'king.md') -Value '' -NoNewline -Encoding utf8
        $script:MixedText = Get-Digest $script:Mixed
    }

    It 'calls the present-but-empty file EMPTY, never ABSENT' {
        $script:MixedText.Contains('EMPTY - the file exists but holds no content.') |
            Should -BeTrue -Because 'someone recorded nothing is not the same as nothing has been recorded'
    }

    It 'still calls the file that is not there ABSENT' {
        $script:MixedText.Contains('ABSENT - no operational learnings have been recorded yet.') | Should -BeTrue
    }

    It 'prints a present file''s body between its own delimiters' {
        $f = New-Fixture 'context-body'
        Set-Content -Path (Join-Path $f.Data 'learnings.md') -Encoding utf8 -Value @(
            '# Learnings'
            '- 2026-08-28: lavish on 4387 is WSL and answers silently.'
        )
        $text = Get-Digest $f
        $text.Contains('- 2026-08-28: lavish on 4387 is WSL and answers silently.') |
            Should -BeTrue -Because 'the two context files are the one thing the digest prints in full'
        $text.Contains('ABSENT - nothing has been recorded about how the King works yet.') | Should -BeTrue
    }
}

Describe 'the startup-memory budget is reported with its numbers' {
    BeforeAll {
        # 120 ASCII bytes against a budget of 10 tokens: ceil(120 / 3) is 40, so the overrun is 30
        # and every number in the diagnostic is known in advance rather than read back out of it.
        $script:Over = New-Fixture 'budget-over'
        Set-Content -Path $script:Over.Budget -Value '10' -NoNewline -Encoding utf8
        Set-Content -Path (Join-Path $script:Over.Data 'king.md') -NoNewline -Encoding utf8 -Value ('x' * 120)
        $script:OverText = Get-Digest $script:Over
    }

    It 'names the total, the budget and the overrun' {
        $script:OverText.Contains('STARTUP_MEMORY_BUDGET: 40 estimated tokens against a budget of 10, over by 30') |
            Should -BeTrue -Because 'a budget diagnostic without its numbers cannot be acted on'
    }

    It 'names /chronicle as the way to curate it down' {
        $script:OverText.Contains('/chronicle') |
            Should -BeTrue -Because 'the diagnostic must name the one thing that fixes it'
    }

    It 'prints the file anyway, because the budget is a signal and not a gate' {
        $script:OverText.Contains('xxxxxxxxxx') | Should -BeTrue
        $script:OverText.Contains('the budget is a signal, not a gate') | Should -BeTrue
    }

    It 'reports the ordinary total when the two files are within budget' {
        $under = New-Fixture 'budget-under'
        Set-Content -Path $under.Budget -Value '7500' -NoNewline -Encoding utf8
        $text = Get-Digest $under
        $text.Contains('Startup memory: 0 of 7500 estimated tokens.') | Should -BeTrue
        $text.Contains('STARTUP_MEMORY_BUDGET:') |
            Should -BeFalse -Because 'a diagnostic that prints when nothing is wrong trains the reader to skip it'
    }

    It 'degrades with a diagnostic rather than throwing on a malformed budget file' {
        $bad = New-Fixture 'budget-malformed'
        Set-Content -Path $bad.Budget -Value 'seven thousand' -NoNewline -Encoding utf8
        { Get-Digest $bad } | Should -Not -Throw
        (Get-Digest $bad).Contains('STARTUP_MEMORY_BUDGET: could not be accounted') | Should -BeTrue
    }
}

Describe 'a broken section loses only itself' {
    BeforeAll {
        $script:Broken = New-Fixture 'malformed-crew'
        New-Item -ItemType Directory -Force -Path (Join-Path $script:Broken.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $script:Broken '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $script:Broken.Root 'repos\alpha')
        Set-Content -Path $script:Broken.State -Value '{ "workers": ' -Encoding utf8
        $script:BrokenText = Get-Digest $script:Broken
    }

    It 'does not throw on a malformed crew.json' {
        { Get-Digest $script:Broken } | Should -Not -Throw
    }

    It 'prints a diagnostic naming what it lost' {
        $script:BrokenText.Contains('FLEET:') |
            Should -BeTrue -Because 'a section that fails silently is worse than one that fails loudly'
        $script:BrokenText.Contains('crew.json') |
            Should -BeTrue -Because 'the diagnostic must name the source, or nobody can act on it'
    }

    It 'still renders the registry the broken file never touched' {
        $script:BrokenText.Contains('Projects: 1 registered') | Should -BeTrue
        $script:BrokenText.Contains('1 registered') | Should -BeTrue
    }

    It 'still renders the context section' {
        $script:BrokenText.Contains('----- BEGIN king.md') | Should -BeTrue
    }
}

Describe 'the toolchain check is detect-only and silent when it is clean' {
    It 'prints nothing at all when every prerequisite is satisfied' {
        $clean = New-Fixture 'prereq-clean'
        $text  = Get-Digest $clean
        $text.Contains('PREREQS:') |
            Should -BeFalse -Because 'a routine confirmation at session start trains the reader to skip the section'
        $text.Contains('All prerequisites satisfied.') |
            Should -BeFalse -Because 'the check runs, but its clean output is not the digest''s output'
    }

    It 'prints the actionable problem, and only that' {
        $broken = New-Fixture 'prereq-failing' -FailingPrereqs
        $text   = Get-Digest $broken
        $text.Contains('PREREQS: lavish-axi not found. Run: npm install -g lavish-axi') |
            Should -BeTrue -Because 'an actionable problem must reach the session with what fixes it'
        $text.Contains('OK  git') |
            Should -BeFalse -Because 'a passing check is not news'
    }

    # Exactly one problem is the ordinary shape, and it was the broken one: assigning from an `if`
    # unrolled the single-element array to a bare string, so the guard below it threw under strict
    # mode. The problem line was printed and then the section reported itself unable to run - a
    # check that HAD run, and had found precisely one thing.
    It 'does not report itself unable to run when it ran and found one problem' {
        $broken = New-Fixture 'prereq-single' -FailingPrereqs
        $text   = Get-Digest $broken
        $text.Contains('could not run the toolchain check') |
            Should -BeFalse -Because 'the check ran; saying otherwise discards its verdict'
        $text.Contains('named nothing') |
            Should -BeFalse -Because 'it named exactly one thing'
    }

    It 'prints every problem when the check finds more than one' {
        $f = New-Fixture 'prereq-many' -FailingPrereqs
        Set-Content -Path $f.Prereq -Encoding utf8 -Value @(
            'Write-Host "FAILED:"'
            'Write-Host "  - lavish-axi not found. Run: npm install -g lavish-axi"'
            'Write-Host "  - herdr not found. Run: npm install -g herdr"'
            'exit 1'
        )
        $text = Get-Digest $f
        $text.Contains('PREREQS: lavish-axi not found') | Should -BeTrue
        $text.Contains('PREREQS: herdr not found')      | Should -BeTrue
        $text.Contains('could not run the toolchain check') | Should -BeFalse
    }

    It 'says so rather than throwing when the check itself is missing' {
        $f = New-Fixture 'prereq-missing'
        Remove-Item -LiteralPath $f.Prereq -Force
        { Get-Digest $f } | Should -Not -Throw
        (Get-Digest $f).Contains('PREREQS: the toolchain check is not at') |
            Should -BeTrue -Because 'nothing verified is a different fact from everything verified'
    }
}

Describe 'the hook envelope carries the digest as parseable JSON' {
    BeforeAll {
        $script:JsonFixture = New-Fixture 'json'
        $script:JsonRaw     = Get-Digest $script:JsonFixture -Json
    }

    It 'emits one JSON document and nothing else' {
        @($script:JsonRaw).Count | Should -Be 1
        { $script:JsonRaw | ConvertFrom-Json } | Should -Not -Throw
    }

    It 'names the SessionStart hook event' {
        $obj = $script:JsonRaw | ConvertFrom-Json
        $obj.hookSpecificOutput.hookEventName | Should -Be 'SessionStart'
    }

    It 'carries the whole digest as additionalContext' {
        $obj = $script:JsonRaw | ConvertFrom-Json
        $obj.hookSpecificOutput.additionalContext.Contains('=== KINGSHAND SESSION START') | Should -BeTrue
        $obj.hookSpecificOutput.additionalContext.Contains('CONTEXT')                     | Should -BeTrue
        $obj.hookSpecificOutput.additionalContext.Contains('ABSENT')                      | Should -BeTrue
    }

    It 'carries the same text the plain-text mode renders' {
        $plain = Get-Digest $script:JsonFixture
        $obj   = $script:JsonRaw | ConvertFrom-Json
        # The timestamp line differs between two runs a minute apart, so the comparison starts
        # below it; everything after that is the same digest in both modes.
        $strip = { param($t) ($t -split "`n" | Select-Object -Skip 1) -join "`n" }
        (& $strip $obj.hookSpecificOutput.additionalContext) | Should -Be (& $strip $plain)
    }
}

Describe 'the index reaches the session as a location and two counts, never as content' {
    # A settled brand spec sat in data\ while the site it described shipped with none of it. The
    # digest is where a fresh session learns the index exists at all, so what it must carry is where
    # to look and how far the index has drifted from what is on disk - and what it must NOT carry is
    # any of the files, because paying for them at every session open is how a bounded digest stops
    # being bounded.
    BeforeAll {
        function Add-IndexedFile {
            param(
                [Parameter(Mandatory)]$Fixture,
                [Parameter(Mandatory)][string]$Relative,
                [Parameter(Mandatory)][string]$Summary,
                [string]$Project,
                [string]$Body = 'body'
            )
            Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Index.psm1') -Force
            Write-DataFile -Path $Relative -Content $Body -Summary $Summary -Project $Project -DataPath $Fixture.Data | Out-Null
        }
    }

    It 'says nothing at all on an installation with no index and nothing to index' {
        $f = New-Fixture 'index-fresh'
        (Get-Digest $f).Contains('INDEX') |
            Should -BeFalse -Because 'a fresh installation is a state, not a fault, and an empty section is not news'
    }

    It 'names where the index lives and how much it covers' {
        $f = New-Fixture 'index-present'
        Add-IndexedFile -Fixture $f -Relative 'data\brand.md' -Summary 'settled brand: logo, favicon, tagline' -Project 'emgeelabs-site'
        $text = Get-Digest $f
        $text.Contains("INDEX  ($(Join-Path 'data' 'index.md'), and index\<project>.md per project)") |
            Should -BeTrue -Because 'a session that cannot find the index cannot read it'
        $text.Contains('1 file listed across 1 index - read the one for a project before writing a brief against it.') |
            Should -BeTrue
    }

    It 'reports drift as a count, and never as a list of files' {
        $f = New-Fixture 'index-drift'
        Add-IndexedFile -Fixture $f -Relative 'data\brand.md' -Summary 'settled brand' -Project 'emgeelabs-site'
        Set-Content -Path (Join-Path $f.Data 'nobody-listed-me.md') -Value 'x' -Encoding utf8
        Set-Content -Path (Join-Path $f.Data 'nor-me.md')           -Value 'x' -Encoding utf8
        $text = Get-Digest $f

        $text.Contains('UNINDEXED: 2 files are listed nowhere. Index each as you touch it.') |
            Should -BeTrue -Because 'the count is what makes the gap visible without paying for a list'
        $text.Contains('nobody-listed-me.md') |
            Should -BeFalse -Because 'a digest that grows with the drift is the bulk this section avoids'
    }

    It 'reports an indexed file that has gone as stale' {
        $f = New-Fixture 'index-stale'
        Add-IndexedFile -Fixture $f -Relative 'data\gone.md' -Summary 'deleted since' -Project 'acme'
        Remove-Item -LiteralPath (Join-Path $f.Data 'gone.md') -Force
        (Get-Digest $f).Contains('STALE: 1 indexed file is no longer on disk.') | Should -BeTrue
    }

    It 'prints no line from any indexed file, only its count' {
        $f = New-Fixture 'index-not-content'
        Add-IndexedFile -Fixture $f -Relative 'data\brand.md' -Summary 'settled brand' `
            -Project 'emgeelabs-site' -Body 'the accent is deep teal and amber was rejected'
        $text = Get-Digest $f
        $text.Contains('amber was rejected') |
            Should -BeFalse -Because 'the file is read at brief-writing time, not paid for at every session open'
        $text.Contains('settled brand') |
            Should -BeFalse -Because 'even the one-line summaries are the index''s job, not the digest''s'
    }

    It 'is not accounted against the startup-memory budget' {
        # 900 bytes of index against a budget of 10 tokens. An index that counted would report an
        # overrun, and an overrun tells the Hand to run /chronicle - a curation pass over files this
        # is not one of.
        $f = New-Fixture 'index-unbudgeted'
        Set-Content -Path $f.Budget -Value '10' -NoNewline -Encoding utf8
        Add-IndexedFile -Fixture $f -Relative 'data\big.md' -Summary ('x' * 150) -Project 'acme' -Body ('y' * 900)
        $text = Get-Digest $f
        $text.Contains('STARTUP_MEMORY_BUDGET:') |
            Should -BeFalse -Because 'the budget measures the two curated memory files and nothing else'
        $text.Contains('  Startup memory: 0 of 10 estimated tokens.') | Should -BeTrue
    }

    It 'degrades with a diagnostic rather than throwing when the index location is malformed' {
        $f = New-Fixture 'index-malformed'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Data 'index.md') | Out-Null
        Set-Content -Path (Join-Path $f.Data 'orphan.md') -Value 'x' -Encoding utf8
        { Get-Digest $f } | Should -Not -Throw
        $text = Get-Digest $f
        $text.Contains('No index exists yet.') |
            Should -BeTrue -Because 'a malformed location is an ordinary state, not an error'
        $text.Contains('UNINDEXED: 1 file is listed nowhere.') | Should -BeTrue
    }
}

# The prose side of this feature - CLAUDE.md's Session start section and its read-once rule - is
# asserted in tests\Docs.Tests.ps1, which owns every assertion about CLAUDE.md's wording.

Describe 'the digest reads the fleet without changing it' {
    It 'writes nothing under the fixture it was pointed at' {
        $f = New-Fixture 'readonly'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Set-Content -Path (Join-Path $f.Data 'king.md') -Value '# preferences' -Encoding utf8
        Set-Content -Path $f.State -Value (@{ workers = @{} } | ConvertTo-Json) -Encoding utf8

        $inventory = {
            Get-ChildItem -Path $f.Root -Recurse -File -Force | Sort-Object FullName |
                ForEach-Object { "$($_.FullName)|$((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }
        }
        $before = @(& $inventory)
        Get-Digest $f | Out-Null
        $after = @(& $inventory)

        $after | Should -Be $before -Because 'a digest that mutates what it reports is not a digest'
    }
}

# A user who cannot say which version they are on cannot say whether a fix they were promised is
# in it. The line is one line by design, and an unreadable VERSION file reads as unreadable: a
# number invented here is a number the reader would quote back as the version they are running.
Describe 'the digest says which version this installation is' {
    It 'prints the version on one VERSION: line' {
        $text = Get-Digest (New-Fixture 'version')
        $text.Contains('VERSION: 9.9.9') |
            Should -BeTrue -Because 'the version comes from the file, not from anywhere else'
        @($text -split "`n" | Where-Object { $_ -match '^VERSION:' }).Count |
            Should -Be 1 -Because 'it is one line of a bounded digest, not a section'
    }

    It 'says unreadable, and no version at all, when the file is not there' {
        $text = Get-Digest (New-Fixture 'noversion' -NoVersionFile)
        $text.Contains('VERSION: unreadable') | Should -BeTrue
        $text.Contains('There is no VERSION file at') |
            Should -BeTrue -Because 'the reason belongs on the line, so the reader can act on it'
        $text | Should -Not -Match 'VERSION: \d' -Because 'a fabricated version would be trusted'
    }

    It 'still renders every other section when the version cannot be read' {
        $f = New-Fixture 'noversion-rest' -NoVersionFile
        { Get-Digest $f } | Should -Not -Throw
        foreach ($section in @('FLEET', 'QUEUE', 'CONTEXT')) {
            (Get-Digest $f).Contains($section) |
                Should -BeTrue -Because "one unreadable file must cost one line, not the digest: $section"
        }
    }
}

# --------------------------------------------------------------------------------------------
# RE-ARM. A background job belongs to the session that armed it, so a restart takes the usage
# pulse and every review-surface poll with it. Neither failure shows at once: a pulse that has
# stopped produces the same output as one with nothing to say - nothing - until a quiet hour
# passes with no still-on line, and a surface whose poll is gone looks exactly like a King who
# has not answered yet. Neither is visible in the fleet, which is why the digest has to carry them.
# --------------------------------------------------------------------------------------------
Describe 'the digest says how to re-arm the usage pulse' {
    BeforeAll { $script:Pulse = Get-Digest (New-Fixture 're-arm-pulse') }

    It 'carries a runnable arming command rather than a reminder to remember one' {
        $script:Pulse.Contains('RE-ARM') | Should -BeTrue
        $sep = [regex]::Escape([IO.Path]::DirectorySeparatorChar)
        $script:Pulse | Should -Match "Import-Module .*bin$($sep)Usage\.psm1" -Because (
            'the path is copied into a command, and a backslash is a file name character on macOS and Linux')
        $script:Pulse.Contains('Watch-UsagePulse') |
            Should -BeTrue -Because 'the Hand copies the block, so it has to be runnable'
    }

    # R-002. Three ticks at the default cadence is thirty minutes against a session lasting hours,
    # and the silence after the last tick is the same silence a working pulse produces - so a
    # finite count reinstates the bug on a delay rather than fixing it.
    It 'arms it for the whole session rather than for a set number of ticks' {
        $script:Pulse | Should -Match 'It runs until the session ends rather than for a set number of ticks'
        $script:Pulse | Should -Not -Match 'Watch-UsagePulse\s+-Count' `
            -Because 'a count is a promise to go quiet at a moment nobody will notice'
    }

    # R-006, bounded. One line at arming time, because silence is the pulse working and a reader
    # who never saw it start cannot tell that from a pulse that never did.
    It 'asks for one line saying the pulse is on' {
        $script:Pulse | Should -Match 'say in one line that it is on'
        $script:Pulse | Should -Match 'plus one still-on line after each quiet hour'
        $script:Pulse | Should -Match 'for that hour a quiet pulse and a dead one look the same'
        $script:Pulse | Should -Not -Match 'speaks\s+only when something has changed' `
            -Because 'the pulse also says a still-on line after each quiet hour'
    }

    # R-005, and it is the reason this is a printed command rather than a decision. instructions.md
    # is open-ended prose somebody wrote by hand; nothing in bin\ may match a phrase out of it, so
    # the digest prints the command unconditionally and the Hand decides from having read the file.
    It 'prints the command unchanged when the King has switched the pulse off' {
        $f = New-Fixture 're-arm-off'
        Set-Content -Path $f.Instructions -Encoding utf8 `
            -Value @('# Standing instructions', '', '- No usage pulse. Keep it off.')
        $text = Get-Digest $f

        $text.Contains('Watch-UsagePulse') |
            Should -BeTrue -Because 'nothing in bin\ reads that file, so nothing in bin\ can act on it'
        $text | Should -Match 'Whether to arm it at all is yours'
        $text.Contains('No usage pulse. Keep it off.') |
            Should -BeTrue -Because 'the Hand decides it from the file, which is printed whole'
    }

    # `C:\Users\John Smith\kingshand` is an ordinary place to keep a clone, and unquoted the printed
    # path binds as two arguments - `Import-Module` fails on a positional parameter and names the
    # second half of the path. That error arrives at session open, the pulse is never armed, and
    # the silence that follows is exactly what a working pulse produces for up to an hour. Driven by running the emitted line rather than by reading it: the block exists to be
    # copied and run, so whether it runs is the only thing worth asserting about it.
    It 'emits a command that still runs when the installation root has a space in it' {
        $saved = $env:KINGSHAND_HOME
        try {
            $spaced = Join-Path $TestDrive 'My Tools\kings hand'
            New-Item -ItemType Directory -Force -Path (Join-Path $spaced 'bin') | Out-Null
            $module = Join-Path $spaced 'bin\Usage.psm1'
            Set-Content -LiteralPath $module -Encoding utf8 `
                -Value 'function Watch-UsagePulse { ''armed'' }'

            $env:KINGSHAND_HOME = $spaced
            $emitted = @((Get-Digest (New-Fixture 'pulse-spaced')) -split "`r?`n" |
                         Where-Object { $_.Contains('Import-Module') })
            $emitted.Count | Should -Be 1 -Because 'the arming block is one Import-Module line'

            # A separate runspace, so the stub never lands in the session running the suite.
            $ps = [powershell]::Create()
            try {
                $null = $ps.AddScript($emitted[0].Trim() + "`n(Get-Module Usage).Path")
                $loaded = @($ps.Invoke())
                (@($ps.Streams.Error) -join '; ') |
                    Should -BeNullOrEmpty -Because 'the Hand copies this line and runs it unchanged'
                $loaded[-1] | Should -Be $module `
                    -Because 'the whole path has to bind as one argument, spaces and all'
            } finally {
                $ps.Dispose()
            }
        } finally {
            if ($null -eq $saved) { Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue }
            else                 { $env:KINGSHAND_HOME = $saved }
        }
    }
}

# The other half, and the one the King loses something to. lavish-axi ships no command that lists
# its sessions, so its own store is the one place the answer exists. Something uncollected is the
# signal rather than an open session: nothing ends a session when its decision is settled, so `open`
# accumulates for good, while a queued prompt is his answer sitting where nobody is listening.
Describe 'the digest names review surfaces holding something nobody collected' {
    It 'names a surface with queued feedback, with the path a poll needs' {
        $f = New-Fixture 'surface-queued'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File (Join-Path $f.Data 'kh-thing\gate.html') -Pending 2 -Status 'feedback')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '1 of 1 .* hold something nobody'
        $text | Should -Match 'Still open - re-run the poll and leave it armed'
        $text.Contains('2 queued, status feedback') | Should -BeTrue
        $text.Contains((Join-Path $f.Data 'kh-thing\gate.html')) |
            Should -BeTrue -Because 'the poll takes an absolute path and nothing else has told the Hand it'
        $text | Should -Match '`muster`''s `## The review surface` owns what a return'
    }

    # THE ROW A STATUS-ONLY FILTER LOSES, and it is the one this whole section exists for.
    # lavish-axi's `takeFeedback` reports `ended` only where the queued prompts and the artifact
    # failures are both empty; with a prompt still queued it hands that feedback over instead,
    # carrying `session_ended` alongside. So `ended` plus a queued prompt is a Send & End whose
    # final answer was never delivered, and one poll still collects it. Dropping it sends the Hand
    # back to ask for a decision the King already made - two such rows sat in the live store.
    It 'names an ended session that still has a queued prompt, as a poll to run once' {
        $f = New-Fixture 'surface-ended'
        $gone = Join-Path $f.Data 'kh-ended\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $gone -Pending 1 -Status 'ended')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '1 of 1 .* hold something nobody'
        $text.Contains($gone) |
            Should -BeTrue -Because 'one poll still delivers it, and the poll takes that path'
        $text | Should -Match 'Already ended - run the poll once to collect it, then do not re-arm'
        $text | Should -Not -Match 'Still open - re-run the poll' `
            -Because 'an ended session is collected once, never left armed'
    }

    # The other half of the tool's condition, and on its own it is enough to keep a row: a session
    # with nothing queued but a failure recorded still has something the next poll hands over.
    It 'names an ended session whose only uncollected thing is an artifact failure' {
        $f = New-Fixture 'surface-ended-artifact'
        $gate = Join-Path $f.Data 'kh-artifact\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $gate -Pending 0 -Failures @('render failed') -Status 'ended')
        ) | Out-Null
        $text = Get-Digest $f

        $text.Contains($gate) |
            Should -BeTrue -Because 'the tool reports ended only when the failures are empty too'
        $text.Contains('0 queued, 1 artifact failure, status ended') |
            Should -BeTrue -Because 'the reason the row was kept has to be visible on the row'
        $text | Should -Match 'Already ended - run the poll once to collect it'
    }

    # The one an ended session is genuinely dropped for: the tool's condition satisfied on both
    # halves, which is the state that actually returns `ended` and delivers nothing.
    It 'leaves out an ended session with nothing queued and no failures' {
        $f = New-Fixture 'surface-ended-empty'
        $gate = Join-Path $f.Data 'kh-settled\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $gate -Pending 0 -Failures @() -Status 'ended')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'none of the 1 .* is holding anything nobody'
        $text.Contains($gate) |
            Should -BeFalse -Because 'there is nothing on it for a poll to collect'
    }

    # Both states on one store, so the split is shown telling them apart rather than each branch
    # being shown alone. Both are named; only what to do afterwards differs.
    It 'names an open surface and an ended one under their own headings' {
        $f = New-Fixture 'surface-ended-and-open'
        $live = Join-Path $f.Data 'kh-live\gate.html'
        $gone = Join-Path $f.Data 'kh-gone\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $live -Pending 1 -Status 'open'),
            (New-LavishSession -File $gone -Pending 1 -Status 'ended')
        ) | Out-Null
        $lines = @((Get-Digest $f) -split "`r?`n")

        (@($lines) -join "`n") | Should -Match '2 of 2 .* hold something nobody'
        $openAt  = [array]::FindIndex([string[]]$lines, [Predicate[string]]{ $args[0].Contains('Still open - re-run') })
        $endedAt = [array]::FindIndex([string[]]$lines, [Predicate[string]]{ $args[0].Contains('Already ended - run the poll once') })
        $liveAt  = [array]::FindIndex([string[]]$lines, [Predicate[string]]{ $args[0].Contains('kh-live') })
        $goneAt  = [array]::FindIndex([string[]]$lines, [Predicate[string]]{ $args[0].Contains('kh-gone') })

        @($openAt, $endedAt, $liveAt, $goneAt) | Should -Not -Contain -1
        $liveAt | Should -BeGreaterThan $openAt
        $liveAt | Should -BeLessThan $endedAt -Because 'each surface sits under the heading that tells its reader what to do'
        $goneAt | Should -BeGreaterThan $endedAt
    }

    # The direction the doubt is resolved in, and it is deliberate: re-arming a surface that did not
    # need it costs a moment, failing to re-arm one that did costs the King's answer. So only the
    # tool's own exact word takes the collect-once path - a status it did not give, and one spelled
    # any other way, are re-armed the ordinary way.
    It 'treats a status that is missing or is not exactly ended as a surface to re-arm' {
        $f = New-Fixture 'surface-not-ended'
        $none  = Join-Path $f.Data 'kh-nostatus\gate.html'
        $cased = Join-Path $f.Data 'kh-cased\gate.html'
        $row = New-LavishSession -File $none -Pending 1
        $row.Remove('status')
        New-LavishStore -Fixture $f -Sessions @(
            $row,
            (New-LavishSession -File $cased -Pending 1 -Status 'Ended')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '2 of 2 .* hold something nobody'
        $text.Contains($none) |
            Should -BeTrue -Because 'a status the store did not give is not the store saying ended'
        $text.Contains($cased) |
            Should -BeTrue -Because 'the exact word is the match, and anything else is not it'
        $text | Should -Not -Match 'Already ended - run the poll once' `
            -Because 'neither row is the tool saying ended, so neither takes the collect-once path'
    }

    # Both halves of the condition read the same defensive way. A list that is absent, null or not
    # a list at all is the tool not answering, and "nothing is waiting" is the one answer this
    # section must never give without having looked.
    It 'keeps a surface whose artifact failures could not be read' {
        $f = New-Fixture 'surface-artifact-unreadable'
        $absent = Join-Path $f.Data 'kh-af-absent\gate.html'
        $junk   = Join-Path $f.Data 'kh-af-junk\gate.html'
        $row = New-LavishSession -File $absent -Pending 0
        $row.Remove('artifact_failures')
        New-LavishStore -Fixture $f -Sessions @(
            $row,
            (New-LavishSession -File $junk -Pending 0 -Failures 17)
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '2 of 2 .* hold something nobody'
        @($text -split "`r?`n" | Where-Object { $_.Contains('artifact failures unreadable') }).Count |
            Should -Be 2 -Because 'an absent list and one that is not a list are both the tool not answering'
        $text.Contains($absent) | Should -BeTrue
        $text.Contains($junk)   | Should -BeTrue
    }

    # Stated rather than left to be inferred from what the list happens to contain. A reader told
    # which surfaces are named needs telling which are not, or silence reads as "nothing else".
    It 'says what it cannot see, so the list is not read as everything that was being waited on' {
        $f = New-Fixture 'surface-limits'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File (Join-Path $f.Data 'kh-limits\gate.html') -Pending 0 -Status 'open')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'Not named here: a session still open with nothing queued on it'
        $text | Should -Match 'records no field saying a poll was armed'
    }

    # The store belongs to lavish-axi. The digest reads it for one fact and must leave it exactly
    # as it found it - a hook that corrupted another tool's own record before the session had even
    # started would be a failure nobody could trace back here. Observed from the file rather than
    # argued from the source: same bytes, same modification time, and the surface named proves the
    # run actually opened it.
    It 'leaves the session store exactly as it found it' {
        $f = New-Fixture 'surface-readonly'
        $gate = Join-Path $f.Data 'kh-ro\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $gate -Pending 1 -Status 'feedback')
        ) | Out-Null

        $stat = {
            $i = Get-Item -LiteralPath $f.LavishState
            "$((Get-FileHash -LiteralPath $f.LavishState -Algorithm SHA256).Hash)|$($i.LastWriteTimeUtc.Ticks)|$($i.Length)"
        }
        $before = & $stat
        $text = Get-Digest $f
        $after = & $stat

        $text.Contains($gate) |
            Should -BeTrue -Because 'a store the run never opened would be unchanged for the wrong reason'
        $after | Should -Be $before -Because 'the digest reads another tool''s record and never writes it'
    }

    # An open session is not evidence anyone is waiting. Counting them keeps the digest honest
    # about what it looked at without turning dozens of settled decisions into a to-do list.
    It 'counts a surface with nothing queued rather than naming it' {
        $f = New-Fixture 'surface-quiet'
        $quiet = Join-Path $f.Data 'kh-quiet\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $quiet -Pending 0 -Status 'open')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'none of the 1 .* is holding anything nobody'
        $text.Contains($quiet) |
            Should -BeFalse -Because 'a settled decision named at every session start is noise, not work'
    }

    It 'leaves alone a session whose file is outside this installation''s data directory' {
        $f = New-Fixture 'surface-elsewhere'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File (Join-Path $TestDrive 'somewhere-else\gate.html') -Pending 4)
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'none of the 0 '
        $text.Contains('4 queued') |
            Should -BeFalse -Because 'another tool''s review surfaces are not this fleet''s work'
    }

    # Criterion 7, and the failure it is for: zero means nobody sent anything, which is a settled
    # fact this section may be quiet about. A field that is absent or is not a whole number is the
    # tool not answering, and reading that as zero drops the King's own reply out of the digest.
    It 'lists a surface whose queued count could not be read, and says so' {
        $f = New-Fixture 'surface-unreadable-count'
        $a = Join-Path $f.Data 'kh-a\gate.html'
        $b = Join-Path $f.Data 'kh-b\gate.html'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File $a -Status 'open'),
            (New-LavishSession -File $b -Pending 'lots' -Status 'open')
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '2 of 2 .* hold something nobody'
        @($text -split "`n" | Where-Object { $_.Contains('queued count unreadable') }).Count |
            Should -Be 2 -Because 'an absent count and an unparseable one are both the tool not answering'
        $text.Contains($a) | Should -BeTrue
        $text.Contains($b) | Should -BeTrue
    }

    It 'says the status the tool gave it, and says so plainly when it gave none' {
        $f = New-Fixture 'surface-no-status'
        $row = New-LavishSession -File (Join-Path $f.Data 'kh-c\gate.html') -Pending 1
        $row.Remove('status')
        New-LavishStore -Fixture $f -Sessions @($row) | Out-Null

        (Get-Digest $f).Contains('1 queued, status status not given') |
            Should -BeTrue -Because 'the digest does not own that vocabulary and never invents a word for it'
    }

    It 'says so when the tool gave no time, rather than printing a made-up one' {
        $f = New-Fixture 'surface-no-stamp'
        $row = New-LavishSession -File (Join-Path $f.Data 'kh-e\gate.html') -Pending 1
        $row.Remove('updated_at')
        New-LavishStore -Fixture $f -Sessions @($row) | Out-Null

        (Get-Digest $f).Contains('status open, last touched not given') |
            Should -BeTrue -Because 'a time nobody gave is not a time to fill in'
    }

    It 'does not count a session that names no file as one of this installation''s' {
        $f = New-Fixture 'surface-no-file'
        $row = New-LavishSession -File (Join-Path $f.Data 'kh-f\gate.html') -Pending 1
        $row['file'] = ''
        New-LavishStore -Fixture $f -Sessions @($row) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'none of the 0 ' `
            -Because 'a session with no path cannot be shown to be ours, and a poll could not take it'
        $text.Contains('1 queued') | Should -BeFalse
    }

    It 'renders the timestamp one unambiguous way rather than in the machine''s date format' {
        $f = New-Fixture 'surface-stamp'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File (Join-Path $f.Data 'kh-d\gate.html') -Pending 1 `
                               -Updated '2026-09-16T11:34:32.101Z')
        ) | Out-Null

        (Get-Digest $f).Contains('2026-09-16 11:34:32Z') |
            Should -BeTrue -Because '09/16/2026 is two different days depending on who reads it'
    }

    It 'stays bounded when a machine has more surfaces than the digest may print' {
        $f = New-Fixture 'surface-many'
        New-LavishStore -Fixture $f -Sessions @(
            0..29 | ForEach-Object {
                New-LavishSession -File (Join-Path $f.Data "kh-$_\gate.html") -Pending 1
            }
        ) | Out-Null
        $text = Get-Digest $f

        $text | Should -Match '30 of 30 .* hold something nobody'
        $text.Contains('... and 5 more') |
            Should -BeTrue -Because 'the tail is counted rather than printed, as every other list here is'
    }
}

# Every one of these is an answer the digest must not give confidently. "No surface is waiting" is
# the one sentence a broken reader would produce by accident, and it is indistinguishable from the
# truth - so each failure says what could not be read instead.
Describe 'a session store that cannot be read says so rather than saying nothing is waiting' {
    It 'says no store exists rather than that nothing is waiting' {
        $f = New-Fixture 'store-absent'
        $text = Get-Digest $f
        $text.Contains('no session store at') | Should -BeTrue
        $text | Should -Match 'there is nothing to re-arm'
        $text | Should -Not -Match 'hold something nobody'
    }

    It 'names the failure when the store is not the JSON it reads' {
        $f = New-Fixture 'store-garbage'
        New-LavishStore -Fixture $f -Sessions @() -RawText 'this is not json {{{' | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'could not be read'
        $text | Should -Not -Match 'none of the \d+ ' `
            -Because 'a store nobody could parse is not a store saying nothing is waiting'
    }

    It 'tells a store that named no sessions from a store that said there are none' {
        $f = New-Fixture 'store-no-field'
        New-LavishStore -Fixture $f -Sessions @() -NoSessionsField | Out-Null
        $text = Get-Digest $f

        $text | Should -Match 'named no sessions at all'
        $text | Should -Match 'which surfaces are open was not established'

        $g = New-Fixture 'store-empty-map'
        New-LavishStore -Fixture $g -Sessions @() | Out-Null
        (Get-Digest $g) | Should -Match 'none of the 0 ' `
            -Because 'an empty map is the tool affirmatively saying there are none'
    }

    It 'renders every other section when the store cannot be read' {
        $f = New-Fixture 'store-garbage-rest'
        New-LavishStore -Fixture $f -Sessions @() -RawText '[[[' | Out-Null
        { Get-Digest $f } | Should -Not -Throw
        foreach ($section in @('FLEET', 'RE-ARM', 'QUEUE', 'CONTEXT')) {
            (Get-Digest $f).Contains($section) |
                Should -BeTrue -Because "one unreadable file must cost one line, not the digest: $section"
        }
    }
}

# The default nobody passes is the one the hook uses, so it is the one that has to work. Both
# branches of it are the tool's own documented pair - its override variable first, the home
# directory second - and neither is exercised by any other case, because every other case passes
# the path explicitly to keep the suite off the live store.
Describe 'the store path resolves the way lavish-axi resolves it' {
    BeforeAll {
        $script:SavedStateDir = $env:LAVISH_AXI_STATE_DIR
        $script:SavedProfile  = $env:USERPROFILE
        $script:SavedUnixHome = $env:HOME
        # The variable Paths.psm1's Get-UserHomePath reads on the system running the suite.
        $script:HomeVar = if ($IsWindows) { 'USERPROFILE' } else { 'HOME' }
    }
    AfterAll {
        $env:LAVISH_AXI_STATE_DIR = $script:SavedStateDir
        $env:USERPROFILE          = $script:SavedProfile
        $env:HOME                 = $script:SavedUnixHome
    }

    It 'takes LAVISH_AXI_STATE_DIR when it is set' {
        $f = New-Fixture 'resolve-statedir'
        New-LavishStore -Fixture $f -Sessions @(
            (New-LavishSession -File (Join-Path $f.Data 'kh-env\gate.html') -Pending 1)
        ) | Out-Null

        $env:LAVISH_AXI_STATE_DIR = Split-Path $f.LavishState -Parent
        [Environment]::SetEnvironmentVariable($script:HomeVar, (Join-Path $TestDrive 'no-such-profile'))
        (Get-Digest $f -ResolveLavishStatePath).Contains((Join-Path $f.Data 'kh-env\gate.html')) |
            Should -BeTrue -Because 'the tool honours that variable, so this has to honour it too'
    }

    It 'falls back to the home directory when it is not' {
        $f = New-Fixture 'resolve-profile'
        $fakeHome = Join-Path $f.Root 'profile'
        New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.lavish-axi') | Out-Null
        ([ordered]@{ sessions = [ordered]@{ k = (New-LavishSession `
            -File (Join-Path $f.Data 'kh-home\gate.html') -Pending 1) } } | ConvertTo-Json -Depth 6) |
            Set-Content -LiteralPath (Join-Path $fakeHome '.lavish-axi' 'state.json') -Encoding utf8

        Remove-Item Env:\LAVISH_AXI_STATE_DIR -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable($script:HomeVar, $fakeHome)
        (Get-Digest $f -ResolveLavishStatePath).Contains((Join-Path $f.Data 'kh-home\gate.html')) |
            Should -BeTrue -Because 'that is where the tool keeps it when nothing overrides the location'
    }

    It 'says there is nowhere to look rather than inventing a path' {
        $f = New-Fixture 'resolve-nothing'
        Remove-Item Env:\LAVISH_AXI_STATE_DIR -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable($script:HomeVar, '')
        $text = Get-Digest $f -ResolveLavishStatePath

        $text | Should -Match 'no home directory to resolve lavish-axi''s session store against'
        $text | Should -Not -Match 'none of the \d+ ' `
            -Because 'a path invented here holds nothing, which reads as nothing being waited on'
    }
}

# A `fief` session's warm worker carries every ticket or fix on its branch. The digest is this
# session's whole picture of the fleet, so it shows that worker as one line with its list - and an
# unreadable list as unreadable, never as a session with nothing on it.
Describe 'a session worker is printed as one worker with its list of items' {
    BeforeAll {
        $script:Sess = New-Fixture 'session-worker'
        @{
            workers = @{
                'acme-api-session' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'
                                        branch = 'feature-x'; session = $true; checkout = $true
                                        items = @(@{ id = 'T-1001'; kind = 'ticket' }, @{ id = 'fix-header'; kind = 'adhoc' }) }
                'acme-web-session' = @{ ticket = 'T-2001'; kind = 'ticket'; repo = 'acme-web'; stage = 'implementing'
                                        session = $true; items = @(@{ label = 'T-2001' }) }
                'T-3001'           = @{ ticket = 'T-3001'; kind = 'ticket'; repo = 'acme-docs'; stage = 'dispatched' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $script:Sess.State -Encoding utf8
        $script:SessText = Get-Digest $script:Sess
    }

    It 'names every id on the session branch, in order, on the worker''s one line' {
        $lines = @($script:SessText -split "`r?`n" | Where-Object { $_ -match '^\s*- acme-api-session ' })
        $lines.Count | Should -Be 1
        $lines[0].Contains('session worker in the checkout on feature-x carrying T-1001, fix-header') |
            Should -BeTrue
    }

    It 'says an item list it cannot read is unreadable' {
        $line = @($script:SessText -split "`r?`n" | Where-Object { $_ -match '^\s*- acme-web-session ' })[0]
        $line.Contains('items unreadable') | Should -BeTrue
    }

    It 'prints an ordinary worker exactly as before' {
        $line = @($script:SessText -split "`r?`n" | Where-Object { $_ -match '^\s*- T-3001 ' })[0]
        # The ticket is said only where it differs from the worker id, which it does not here.
        $line.Trim() | Should -Be '- T-3001 (acme-docs) stage dispatched, liveness unknown'
    }
}

# THE DIGEST HAS TO ARRIVE WHOLE. Claude Code caps a hook's additionalContext at 10,000 characters
# and replaces anything longer with a saved file and a 2,000-character preview that nothing makes the
# session open - every digest measured between 2026-10-02 and 2026-10-22 was 39.9k to 52.0k
# characters and every one was cut, and two sessions ran without the King's instructions because of
# it. The realistic fixture below is one installation's shape in counts and sizes rather than
# content - a 4,600-character instructions.md, memory files of 12,400 and 10,000 characters, 26
# projects, 26 un-dispatched briefs, 94 ready items and 46 held of which 22 are on a decision of the
# King's, and a regency in force - and its workers as that installation had them once it was over
# the limit again: 833 recorded, 217 of them stale, and of the unfinished ones 26 read not live
# while still recorded as working and 9 not live and waiting on the King. Liveness is read, from a
# herdr stand-in whose server is stopped, because what the digest may count rather than name turns
# on a liveness read that ran.
Describe 'the digest arrives whole, under the harness''s inline limit' {
    BeforeAll {
        $script:Limit = 10000
        # Room to grow: the realistic fixture must leave a tenth of the limit free, so the next
        # held decision or the next paragraph of instructions is not what carries it over.
        $script:Headroom = 9000

        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        $herdrDir = Join-Path $TestDrive 'herdr-realistic'
        New-Item -ItemType Directory -Force -Path $herdrDir | Out-Null
        $answer = Join-Path $herdrDir 'answer.txt'
        Set-Content -LiteralPath $answer -Encoding utf8 -Value ('{"server":{"running":false,"status":"stopped"},' +
            '"agents":[],"panes":[],"workspaces":[]}')
        $null = New-TestExecutable -Path (Join-Path $herdrDir 'herdr') `
            -Cmd @("type `"$answer`"", 'exit /b 0') -Sh @("cat '$answer'", 'exit 0')
        $script:HerdrStopped = $herdrDir

        function New-RealisticFixture {
            param([Parameter(Mandatory)][string]$Name, [int]$InstructionsChars = 4600)
            $f = New-Fixture $Name
            $para = 'The King states a standing preference here, in his own words, with its reason. '
            $text = ($para * [Math]::Ceiling($InstructionsChars / $para.Length)).Substring(0, $InstructionsChars)
            Set-Content -LiteralPath $f.Instructions -Value $text -Encoding utf8
            $mem = 'A curated memory line about how the King works, dated and backed by evidence. '
            Set-Content -LiteralPath (Join-Path $f.Data 'king.md') -Encoding utf8 `
                -Value ($mem * 160).Substring(0, 12400)
            Set-Content -LiteralPath (Join-Path $f.Data 'learnings.md') -Encoding utf8 `
                -Value ($mem * 130).Substring(0, 10000)
            Set-Content -Path (Join-Path $f.Root 'state\.afk') -Encoding utf8 `
                -Value @('since: 2026-10-21T18:01:30.4884001Z')

            # Seven of the 26 share one posture and one family, as a family of repositories does;
            # the rest take one of three postures.
            for ($i = 1; $i -le 26; $i++) {
                $repo = Join-Path $f.Root "repos\project-$i"
                New-Item -ItemType Directory -Force -Path $repo | Out-Null
                $mode = if ($i -le 7) { 'direct-PR +family:acme' }
                        elseif ($i % 4 -eq 0) { 'no-mistakes +yolo +merge' }
                        elseif ($i % 4 -eq 1) { 'local-only' } else { 'direct-PR' }
                Add-RegistryEntry $f "- project-$i [$mode] - project number $i (added 2026-01-01)" $repo
            }

            $w = @{}
            $old = (Get-Date).ToUniversalTime().AddDays(-30).ToString('o')
            $new = (Get-Date).ToUniversalTime().AddDays(-1).ToString('o')
            $stages = @('dispatched') * 26 + @('gating') * 4 + @('ready') * 5 + @('stale') * 217 +
                      @('landed') * 367 + @('reported') * 210 + @('failed') * 4
            for ($i = 0; $i -lt $stages.Count; $i++) {
                $id = "worker-task-number-$i"
                # Unfinished work sits in 11 of the 26 projects; finished work in all of them.
                $spread = if ($i -lt 35) { 11 } else { 26 }
                $stage  = if ($stages[$i] -eq 'stale') { 'dispatched' } else { $stages[$i] }
                $w[$id] = @{ ticket = $id; kind = 'adhoc'; repo = "project-$(($i % $spread) + 1)"
                             stage = $stage; dispatched_at = $(if ($stages[$i] -eq 'stale') { $old } else { $new }) }
                if ($i % 3 -eq 0) { $w[$id].waiting_on = "$id-a-decision-it-parked-on" }
                New-Item -ItemType Directory -Force -Path (Join-Path $f.Data $id) | Out-Null
                Set-Content -LiteralPath (Join-Path $f.Data "$id\report.md") -Value 'findings' -Encoding utf8
            }
            @{ workers = $w } | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8
            for ($i = 0; $i -lt 26; $i++) {
                New-Item -ItemType Directory -Force -Path (Join-Path $f.Data "brief-not-sent-$i") | Out-Null
                Set-Content -LiteralPath (Join-Path $f.Data "brief-not-sent-$i\brief.md") -Value '# b' -Encoding utf8
            }
            $f
        }

        function New-RealisticQueue {
            $lines = @('count: 94', 'ready[94]{id,state,kind,repo,title}:')
            for ($i = 0; $i -lt 94; $i++) {
                $lines += "  ready-item-number-$i,queued,task,project-$(($i % 26) + 1),A queued piece of work number $i"
            }
            $lines += 'held[46]{id,state,kind,repo,title,hold_reason,hold_kind,hold_until}:'
            for ($i = 0; $i -lt 46; $i++) {
                $kind = if ($i -lt 22) { 'captain' } else { 'future' }
                # Ids as long as the ones a real queue holds, which run to about thirty characters.
                $lines += "  held-decision-on-project-thing-$i,queued,task,project-$(($i % 11) + 1),A held item,Held for a reason,$kind,`"-`""
            }
            $lines
        }

        function Get-RealisticDigest {
            param([Parameter(Mandatory)]$Fixture, [switch]$OwnProcess)
            $saved = $env:PATH
            try {
                $env:PATH = $script:HerdrStopped + [IO.Path]::PathSeparator + $env:PATH
                Get-Digest $Fixture -QueueToon (New-RealisticQueue) -OwnProcess:$OwnProcess
            } finally { $env:PATH = $saved }
        }

        $script:SavedHome = $env:KINGSHAND_HOME
        Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue
        $script:Real     = New-RealisticFixture 'realistic'
        $script:RealText = Get-RealisticDigest $script:Real
    }
    AfterAll {
        if ($null -ne $script:SavedHome) { $env:KINGSHAND_HOME = $script:SavedHome }
    }

    It 'stays under the limit at this installation''s own size, with a tenth of it to spare' {
        $script:RealText.Length | Should -BeLessOrEqual $script:Headroom -Because (
            "the harness cuts anything over $($script:Limit) characters to a preview, and the " +
            "digest is held to $($script:Headroom) so it has room to grow; this was " +
            "$($script:RealText.Length)")
        $script:RealText.Contains('OVER THE INLINE LIMIT') | Should -BeFalse
    }

    # The cap on the full worker lines used to cut the workers waiting on the King first, because
    # the ones read not live but still recorded as working filled it.
    It 'names every worker waiting on the King and counts the ones recorded as working' {
        $waiting = @(26..34 | ForEach-Object { "worker-task-number-$_" })
        foreach ($id in $waiting) {
            $script:RealText | Should -Match "[:,] $([regex]::Escape($id))(,|;|`r?`n|$)" -Because "$id waits on the King"
        }
        $line = @($script:RealText -split "`r?`n" | Where-Object { $_.StartsWith('  Waiting on you, not read live - ') })
        $line.Count | Should -Be 1
        $line[0].Contains('gating: worker-task-number-26, worker-task-number-27') | Should -BeTrue
        $script:RealText.Contains('  Not live but recorded as working: 26 - `rally` reconciles them.') |
            Should -BeTrue
        $script:RealText.Contains('worker-task-number-0,') | Should -BeFalse -Because 'not live and not waiting is a count'
        $script:RealText | Should -Not -Match '(?m)^\s*- worker-task-number-0 '
    }

    # Crew.psm1: a paused worker waits on a relaunch, not on the King, so it must not be named as
    # waiting on him, and it is not recorded as working either, so it keeps its own line.
    It 'gives a paused worker read not live its own line rather than naming it as waiting on the King' {
        $f = New-RealisticFixture 'realistic-paused'
        $crew = Get-Content -LiteralPath $f.State -Raw | ConvertFrom-Json
        $crew.workers.'worker-task-number-26'.stage = 'paused'
        $crew | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8
        $text = Get-RealisticDigest $f
        $text | Should -Match '(?m)^\s*- worker-task-number-26 .*stage paused, not live'
        $line = @($text -split "`r?`n" | Where-Object { $_.StartsWith('  Waiting on you, not read live - ') })
        $line.Count | Should -Be 1
        $line[0] | Should -Not -Match 'paused|worker-task-number-26(,|;|$)'
        $line[0].Contains('gating: worker-task-number-27, worker-task-number-28') | Should -BeTrue
    }

    # The cap on the full lines once cut every worker waiting on the King when liveness could not be
    # read, because the 26 recorded as working and the 217 stale ones then all kept full lines.
    It 'names every worker waiting on the King when liveness cannot be read' {
        $brokenDir = Join-Path $TestDrive 'herdr-realistic-broken'
        New-Item -ItemType Directory -Force -Path $brokenDir | Out-Null
        $null = New-TestExecutable -Path (Join-Path $brokenDir 'herdr') `
            -Cmd @('echo something herdr would never print', 'exit /b 3') -Sh @("echo 'something herdr would never print'", 'exit 3')
        $f = New-RealisticFixture 'realistic-liveness-unknown'
        $saved = $env:PATH
        try {
            $env:PATH = $brokenDir + [IO.Path]::PathSeparator + $env:PATH
            $text = Get-Digest $f -QueueToon (New-RealisticQueue)
        } finally { $env:PATH = $saved }
        $text.Contains('STALE-WORKERS: unreadable (liveness unknown)') | Should -BeTrue
        $line = @($text -split "`r?`n" | Where-Object { $_.StartsWith('  Waiting on you, not read live - ') })
        $line.Count | Should -Be 1
        foreach ($id in @(26..34 | ForEach-Object { "worker-task-number-$_" })) {
            $line[0] | Should -Match "[:,] $([regex]::Escape($id))(,|;|$)" -Because "$id waits on the King"
        }
        $text.Contains('Not live but recorded as working') | Should -BeFalse -Because 'an unknown read counts nobody away'
    }

    It 'shares one line between projects whose posture is the same' {
        $script:RealText.Contains('- project-1, project-2, project-3, project-4, project-5, project-6, ' +
                                  'project-7 [direct-PR] yolo off +family:acme') | Should -BeTrue
    }

    It 'prints instructions.md whole, and before anything else in the digest' {
        $start = $script:RealText.IndexOf('----- BEGIN instructions.md')
        $end   = $script:RealText.IndexOf('----- END instructions.md -----')
        $start | Should -BeGreaterThan -1
        $end - $start | Should -BeGreaterThan 4200 -Because 'all of it is there, not a summary'
        $start | Should -BeLessThan $script:RealText.IndexOf('VERSION:')
        $start | Should -BeLessThan $script:RealText.IndexOf('FLEET')
    }

    It 'keeps the away block and every re-arm line' {
        $script:RealText.Contains('AWAY: a regency is in force') | Should -BeTrue
        $script:RealText.Contains('Watch-UsagePulse') | Should -BeTrue
        $script:RealText.Contains('Whether to arm it at all is yours') | Should -BeTrue
    }

    It 'names a memory file that does not fit, with its path, and tells the reader to read it' {
        $line = @($script:RealText -split "`r?`n" | Where-Object { $_ -like '----- NOT PRINTED king.md*' })[0]
        $line | Should -Not -BeNullOrEmpty
        $line.Contains("($(Join-Path 'data' 'king.md'))") | Should -BeTrue -Because 'relative to the HOME line'
        $line | Should -BeLike '*Read it in full*'
    }

    # The installation root is said once and every path under it relative to it, so the digest grows
    # by one copy of the root rather than one per path it names. Measured before the change: 10,189
    # characters from a long checkout, and 10,983 here from a 204-character root.
    It 'stays under the limit from a long installation root, naming the root once' {
        $deep = ('a-deliberately-long-folder-name-for-the-root', 'and-another-one-nested-under-it',
                 'and-a-third-to-take-it-well-past-the-mark') -join [IO.Path]::DirectorySeparatorChar
        $f = New-RealisticFixture (Join-Path $deep 'realistic-long')
        $f.Root.Length | Should -BeGreaterOrEqual 120 -Because 'the case is about a long root'
        # Run as an installation at that root is: its own copy of the script, and KINGSHAND_HOME
        # pointing at it the way install.ps1 leaves it, so the runnable commands are built from the
        # long root too rather than from the checkout running the suite. In its own process, because
        # in this one the copy's modules would stay loaded beside the suite's own.
        Copy-Item -Recurse -LiteralPath (Split-Path $script:DigestScript -Parent) -Destination $f.Root
        $savedHome = $env:KINGSHAND_HOME
        $savedScript = $script:DigestScript
        try {
            $env:KINGSHAND_HOME = $f.Root
            $script:DigestScript = Join-Path $f.Root 'bin' 'Get-SessionStart.ps1'
            $text = Get-RealisticDigest $f -OwnProcess
        } finally {
            $script:DigestScript = $savedScript
            if ($null -eq $savedHome) { Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue }
            else                      { $env:KINGSHAND_HOME = $savedHome }
        }

        $text.Contains('HOME MISMATCH') | Should -BeFalse -Because 'the copy is the installation'
        $text.Length | Should -BeLessOrEqual $script:Limit -Because (
            "a long root must not carry the digest over $($script:Limit); this was $($text.Length)")
        $named = @($text -split "`r?`n" | Where-Object { $_.Contains($f.Root) })
        # UPDATE_CHECK carries the release check's own failure message, which names the checkout and
        # is cut to 200 characters, so it is bounded whatever the root - and the fixture is not a git
        # repository, so that line is always there. Every other mention would be a second copy.
        $others = @($named | Where-Object { -not $_.StartsWith('UPDATE_CHECK:') })
        $others.Count | Should -Be 1 -Because "only the HOME line names the root, not: $($others -join ' | ')"
        $others[0] | Should -Be "HOME: $($f.Root) - a path below that is not written in full is relative to it."
        $text.Contains("----- BEGIN instructions.md (instructions.md) -----") | Should -BeTrue
        $text.Contains("QUEUE  (tasks-axi ready --include-held, from HOME)") | Should -BeTrue
    }

    It 'prints a path outside the root whole' {
        $f = New-Fixture 'outside-root'
        $text = & $script:DigestScript -DataPath $f.Data -StatePath $f.State -RegistryPath $f.Registry `
            -BudgetPath $f.Budget -InstructionsPath (Join-Path $TestDrive 'elsewhere' 'instructions.md') `
            -VersionPath $f.Version -PrereqScript $f.Prereq -QueueRoot $f.Root `
            -MaintainerPath $f.Maintainer -ReleaseRepoPath $f.ReleaseRepo -LavishStatePath $f.LavishState
        $text = $text -join "`n"
        $text.Contains("----- BEGIN instructions.md ($(Join-Path $TestDrive 'elsewhere' 'instructions.md')) -----") |
            Should -BeTrue
    }

    # A data directory given as a bare relative name has no parent to read a root from. Said as
    # unreadable, with every path whole, rather than relative to a root nobody named.
    It 'says the root is unreadable, and prints every path whole, when the data directory names none' {
        $f = New-Fixture 'no-root'
        Push-Location -LiteralPath $f.Root
        try {
            $text = & $script:DigestScript -DataPath 'data' -StatePath $f.State -RegistryPath $f.Registry `
                -BudgetPath $f.Budget -InstructionsPath $f.Instructions -VersionPath $f.Version `
                -PrereqScript $f.Prereq -QueueRoot $f.Root -MaintainerPath $f.Maintainer `
                -ReleaseRepoPath $f.ReleaseRepo -LavishStatePath $f.LavishState
        } finally { Pop-Location }
        $text = $text -join "`n"
        $text.Contains("HOME: unreadable from the data directory 'data' - every path below is written in full.") |
            Should -BeTrue
        $text.Contains("----- BEGIN instructions.md ($($f.Instructions)) -----") | Should -BeTrue
        $text.Contains("from $($f.Root))") | Should -BeTrue
    }

    It 'names every hold on a decision of the King''s, by id, and counts the rest' {
        $script:RealText.Contains('94 ready, 46 held, 22 of them on a decision of yours') | Should -BeTrue
        $ids = (0..21 | ForEach-Object { "held-decision-on-project-thing-$_" }) -join ', '
        $script:RealText.Contains("Waiting on your decision: $ids") | Should -BeTrue
        $script:RealText.Contains('held-decision-on-project-thing-22') | Should -BeFalse -Because 'not a decision of his'
        $script:RealText.Contains('ready-item-number-0') | Should -BeFalse -Because 'ready work is a count'
    }

    It 'counts every worker that is neither live nor waiting on the King' {
        $script:RealText.Contains('Workers: 833 recorded - 35 live or not finished, 217 stale, 367 landed, ' +
                                  '210 reported and 4 failed') | Should -BeTrue
        $script:RealText | Should -Not -Match '(?m)^\s*\.\.\. and \d+ more$' -Because (
            'no worker line is cut by the cap when none is live')
    }

    It 'says so on its first line when what cannot give still carries it over the limit' {
        $f = New-RealisticFixture 'over-limit' -InstructionsChars 12000
        $text = Get-RealisticDigest $f
        $text.Length | Should -BeGreaterThan $script:Limit
        @($text -split "`r?`n")[1] | Should -BeLike 'OVER THE INLINE LIMIT*Read the saved file in full*'
        $text.Contains('----- END instructions.md -----') | Should -BeTrue -Because 'it is never cut'
    }

    It 'prints a memory file whole where it fits' {
        $f = New-Fixture 'memory-fits'
        Set-Content -LiteralPath (Join-Path $f.Data 'king.md') -Value 'The King prefers plain words.' -Encoding utf8
        $text = Get-Digest $f
        $text.Contains('----- BEGIN king.md') | Should -BeTrue
        $text.Contains('The King prefers plain words.') | Should -BeTrue
        $text.Contains('NOT PRINTED') | Should -BeFalse
    }
}

# A backlog answer this digest cannot decode is not an empty backlog. Saying "0 ready" over it would
# be a state word made up from a failed read.
Describe 'a queue answer that cannot be read says so rather than reading as empty' {
    It 'names the failure and the command to run instead' {
        $text = Get-Digest (New-Fixture 'queue-garbled') -QueueToon @('ready[3]{id,state}:', '  only-one,queued')
        $line = @($text -split "`r?`n" | Where-Object { $_ -like '  QUEUE:*' })[0]
        $line | Should -BeLike '*could not decode*'
        $line | Should -BeLike '*run tasks-axi ready --include-held yourself*'
        $text.Contains(' ready, ') | Should -BeFalse
    }

    It 'reads an answer with no held group as nothing held' {
        $text = Get-Digest (New-Fixture 'queue-none-held') -QueueToon @('count: 0', 'ready: 0 unblocked queued tasks')
        $text.Contains('0 ready, 0 held, 0 of them on a decision of yours') | Should -BeTrue
    }
}

# The weekly dependency check is due-based: nothing schedules it, and the next session to start after
# seven days says so. Each case writes its own record into the fixture's state\ - the live one is
# never read - and the filed case builds a real backlog in the fixture root with tasks-axi itself,
# because whether an item is open is that tool's answer and not something this suite should fake.
Describe 'the digest says when the weekly dependency check is due' {
    BeforeAll {
        function Set-CheckRecord {
            param($Fixture, [string]$Text)
            Set-Content -LiteralPath (Join-Path $Fixture.Root 'state\dependency-check.json') -Value $Text -Encoding utf8
        }
        function Set-CheckAge {
            param($Fixture, [double]$Days)
            $when = [datetime]::UtcNow.AddDays(-$Days).ToString('o')
            Set-CheckRecord $Fixture "{`"owner`":`"kingshand-dependency-check`",`"lastRun`":`"$when`"}"
        }
    }

    It 'says how long it has been when the last run is past seven days' {
        $f = New-Fixture 'dep-due' -Maintainer
        Set-CheckAge $f 12.5
        $text = Get-Digest $f
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check last ran 12 days ago'
        $text.Contains('Ask the King: run it now, or file it as dep-check-') | Should -BeTrue
    }

    It 'says nothing when the check is not due' {
        $f = New-Fixture 'dep-fresh' -Maintainer
        Set-CheckAge $f 2
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') | Should -BeFalse
    }

    It 'says so when the check has never run' {
        $text = Get-Digest (New-Fixture 'dep-never' -Maintainer)
        $text.Contains('DEPENDENCY_CHECK_DUE: the weekly dependency check has never run on this machine.') |
            Should -BeTrue
    }

    It 'reads a record it cannot read as unreadable and asks about it as due' {
        $f = New-Fixture 'dep-garbled' -Maintainer
        Set-CheckRecord $f 'not json at all'
        $text = Get-Digest $f
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check cannot be told from its record, so it is treated as due'
        $text | Should -Not -Match 'last ran \d+ days ago' -Because 'an unreadable record never becomes a date'
    }

    It 'stays quiet when the check is already filed and open' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $f = New-Fixture 'dep-filed' -Maintainer
        Set-CheckAge $f 12
        Push-Location $f.Root
        try { $null = tasks-axi add dep-check-2026-w01 'Weekly dependency check' --kind dependency-check 2>&1 }
        finally { Pop-Location }
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') |
            Should -BeFalse -Because 'an open item means the King has already answered this week'
    }

    It 'asks again once the filed item is done' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $f = New-Fixture 'dep-filed-done' -Maintainer
        Set-CheckAge $f 12
        Push-Location $f.Root
        try {
            $null = tasks-axi add dep-check-2026-w01 'Weekly dependency check' --kind dependency-check 2>&1
            $null = tasks-axi done dep-check-2026-w01 2>&1
        } finally { Pop-Location }
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') | Should -BeTrue
    }

    # An item postponed to a date and left open after that date once silenced this line for 16 days.
    It 'asks again when a filed item''s postponement has lapsed and it is still open' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $f = New-Fixture 'dep-filed-lapsed' -Maintainer
        Set-CheckAge $f 12
        Push-Location $f.Root
        try {
            $null = tasks-axi add dep-check-2026-w01 'Weekly dependency check' --kind dependency-check 2>&1
            $null = tasks-axi hold dep-check-2026-w01 --reason 'next week' --until 2020-01-01 --kind future 2>&1
        } finally { Pop-Location }
        $text = Get-Digest $f
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check last ran 12 days ago'
        $text.Contains('Whether it is already filed could not be read') | Should -BeFalse
    }

    It 'stays quiet while a filed item is still <name>' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) -ForEach @(
        @{ name = 'postponed to a later date'; hold = @('--until', '2099-01-01', '--kind', 'future') }
        @{ name = 'held with no date';         hold = @('--kind', 'captain') }
    ) {
        $f = New-Fixture "dep-filed-held-$($hold[-1])" -Maintainer
        Set-CheckAge $f 12
        Push-Location $f.Root
        try {
            $null = tasks-axi add dep-check-2026-w01 'Weekly dependency check' --kind dependency-check 2>&1
            $null = tasks-axi hold dep-check-2026-w01 --reason 'waiting' @hold 2>&1
        } finally { Pop-Location }
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') |
            Should -BeFalse -Because 'an item still waiting means the King has already answered'
    }

    It 'asks, and says why, when the backlog does not say <name>' -ForEach @(
        @{ name = 'whether an open item is held'
           toon = @('count: 1', 'tasks[1]{id,state}:', '  dep-check-2026-w01,queued')
           why  = 'its answer did not say whether each open item is held.' }
        @{ name = 'which items it counted'
           toon = @('count: 2', 'tasks[1]{id,state,held,hold_until}:', '  dep-check-2026-w01,queued,no,"-"')
           why  = 'its answer counted 2 open items but did not list them.' }
    ) {
        $f = New-Fixture "dep-filed-unread-$($toon[0].Split(' ')[1])" -Maintainer
        Set-CheckAge $f 12
        $text = Get-Digest $f -QueueToon $toon
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check last ran 12 days ago'
        $text.Contains("Whether it is already filed could not be read - $why") | Should -BeTrue
    }

    It 'asks, and says so, when whether it is filed could not be read' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $f = New-Fixture 'dep-queue-broken' -Maintainer
        Set-CheckAge $f 12
        Set-Content -LiteralPath (Join-Path $f.Root '.tasks.toml') -Value 'backend = "nonsense"' -Encoding utf8
        $text = Get-Digest $f
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check last ran 12 days ago'
        $text.Contains('Whether it is already filed could not be read - tasks-axi exited 1.') | Should -BeTrue
    }

    It 'still prints the rest of the digest when the check cannot be asked' {
        $f = New-Fixture 'dep-dir' -Maintainer
        New-Item -ItemType Directory -Path (Join-Path $f.Root 'state\dependency-check.json') | Out-Null
        $text = Get-Digest $f
        $text | Should -Match 'DEPENDENCY_CHECK_DUE: the weekly dependency check cannot be told from its record'
        $text.Contains('=== END KINGSHAND SESSION START ===') | Should -BeTrue
    }
}

# Moving a pin is a maintainer's job, so only an installation marked as a maintainer's is asked about
# it. Every case here would be due if it were asked, so silence can only come from the marker.
Describe 'the weekly dependency check is asked only on a maintainer''s installation' {
    It 'says nothing without the marker, even when the check has never run' {
        $text = Get-Digest (New-Fixture 'dep-user')
        $text.Contains('DEPENDENCY_CHECK_DUE') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $TestDrive 'dep-user\state\dependency-check.json') | Should -BeFalse
    }

    It 'says nothing without the marker when the record cannot be read either' {
        $f = New-Fixture 'dep-user-garbled'
        Set-Content -LiteralPath (Join-Path $f.Root 'state\dependency-check.json') -Value 'not json' -Encoding utf8
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') | Should -BeFalse
    }

    It 'takes only a file as the marker, not a directory of that name' {
        $f = New-Fixture 'dep-user-dir'
        New-Item -ItemType Directory -Path $f.Maintainer | Out-Null
        (Get-Digest $f).Contains('DEPENDENCY_CHECK_DUE') | Should -BeFalse
    }

    It 'asks once the marker is there' {
        (Get-Digest (New-Fixture 'dep-maintainer' -Maintainer)).Contains(
            'DEPENDENCY_CHECK_DUE: the weekly dependency check has never run on this machine.') | Should -BeTrue
    }
}

# Every installation is told when a newer release exists. bin\Update.psm1 and tests\Update.Tests.ps1
# own the answer and its cache; these cases hold the digest's half - the one line, its wording, and
# silence where there is nothing to say. Each notice case points the digest at a throwaway clone of
# its own bare remote, so nothing reaches a server.
Describe 'the digest says when a newer release exists, for every installation' {
    BeforeAll {
        function New-ReleaseClone {
            param([Parameter(Mandatory)][string]$Name, [string[]]$Releases = @(), [string]$Installed = '0.1.0')
            $base   = Join-Path $TestDrive "rel-$Name"
            $remote = Join-Path $base 'remote'
            $seed   = Join-Path $base 'seed'
            $clone  = Join-Path $base 'clone'
            git init --bare -b main $remote -q
            git init -b main $seed -q
            git -C $seed config user.name 'Test'
            git -C $seed config user.email 'test@example.invalid'
            Set-Content -LiteralPath (Join-Path $seed 'VERSION') -Value $Installed -Encoding utf8
            git -C $seed add -A
            git -C $seed commit -q -m 'Seed'
            foreach ($r in $Releases) { git -C $seed tag $r }
            git -C $seed remote add origin $remote
            git -C $seed push -q origin main --tags 2>&1 | Out-Null
            git clone -q $remote $clone 2>&1 | Out-Null
            $clone
        }
    }

    It 'prints one line naming both versions and /update when a newer release exists' {
        $f = New-Fixture 'rel-newer'
        $f.ReleaseRepo = New-ReleaseClone -Name 'newer' -Releases @('v0.1.0', 'v0.2.0')
        $text = Get-Digest $f
        $text.Contains('UPDATE_AVAILABLE: 0.1.0 -> 0.2.0 - run /update') | Should -BeTrue
        @($text -split "`r?`n" | Where-Object { $_ -like '*UPDATE_*' }).Count | Should -Be 1
        Test-Path -LiteralPath (Join-Path $f.Root 'state\release-check.json') |
            Should -BeTrue -Because 'the answer is cached beside the other state, so the next session today does not ask'
    }

    It 'says nothing when the installed release is the latest' {
        $f = New-Fixture 'rel-same'
        $f.ReleaseRepo = New-ReleaseClone -Name 'same' -Releases @('v0.1.0')
        (Get-Digest $f).Contains('UPDATE_') | Should -BeFalse
    }

    It 'says nothing when the installed version is ahead of every release' {
        $f = New-Fixture 'rel-older'
        $f.ReleaseRepo = New-ReleaseClone -Name 'older' -Releases @('v0.0.9') -Installed '0.1.0'
        (Get-Digest $f).Contains('UPDATE_') | Should -BeFalse
    }

    It 'says nothing on a checkout off the release branch' {
        $f = New-Fixture 'rel-dev'
        $f.ReleaseRepo = New-ReleaseClone -Name 'dev' -Releases @('v0.1.0', 'v0.2.0')
        git -C $f.ReleaseRepo checkout -q -b dev 2>&1 | Out-Null
        (Get-Digest $f).Contains('UPDATE_') | Should -BeFalse
    }

    It 'says in one line that it could not check, naming no version, when the tags cannot be read' {
        $f = New-Fixture 'rel-unreadable'
        $f.ReleaseRepo = New-ReleaseClone -Name 'unreadable' -Releases @('v0.1.0', 'v0.2.0')
        git -C $f.ReleaseRepo remote set-url origin (Join-Path $TestDrive 'rel-nowhere')
        $text = Get-Digest $f
        $line = @($text -split "`r?`n" | Where-Object { $_ -like 'UPDATE_CHECK:*' })
        $line.Count | Should -Be 1
        $line[0] | Should -BeLike 'UPDATE_CHECK: could not check for a newer release - *'
        $text.Contains('UPDATE_AVAILABLE') | Should -BeFalse
        $text.Contains('=== END KINGSHAND SESSION START ===') | Should -BeTrue
    }

    It 'says when a failed check was made once it is answered from the cache' {
        $f = New-Fixture 'rel-cachedfail'
        $f.ReleaseRepo = New-ReleaseClone -Name 'cachedfail' -Releases @('v0.1.0')
        git -C $f.ReleaseRepo remote set-url origin (Join-Path $TestDrive 'rel-nowhere-either')
        $null = Get-Digest $f
        (Get-Digest $f) | Should -Match 'UPDATE_CHECK: could not check for a newer release \(as of \d{4}-\d\d-\d\d \d\d:\d\d UTC\) - '
    }

    It 'asks nothing and writes nothing before setup has run' {
        $f = New-Fixture 'rel-fresh' -NoDataDirectory
        $f.ReleaseRepo = New-ReleaseClone -Name 'fresh' -Releases @('v0.1.0', 'v0.2.0')
        (Get-Digest $f).Contains('UPDATE_') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $f.Root 'state\release-check.json') | Should -BeFalse
    }
}
# What earlier cleanups left behind is one line, printed only when there is something to clear or a
# read failed. bin\Teardown.psm1 owns the counts; this pins that the digest carries them, names the
# sweep, says nothing on a clean fixture, and prints a failed read as unreadable rather than zero.
Describe 'the leftovers line' {
    It 'counts a dispatched folder git no longer lists, and names the sweep' {
        $f = New-Fixture 'leftovers'
        $repo = Join-Path $f.Root 'acme-api'
        $null = & git init -q -b main $repo 2>&1
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $repo '.claude\worktrees\w-gone\bin')
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $f.Data 'w-gone')
        Set-Content -LiteralPath (Join-Path $f.Data 'w-gone\brief.md') -Value 'brief'
        Add-RegistryEntry -Fixture $f -Line '- acme-api [local-only] - a project' -Path $repo

        $line = @((Get-Digest $f) -split "`n" | Where-Object { $_ -like '*LEFTOVERS:*' })
        $line.Count | Should -Be 1
        $line[0] | Should -BeLike '*1 leftover copies*'
        $line[0] | Should -BeLike '*Invoke-WorkerSweep*'
    }

    It 'says unreadable, never zero, when git cannot list a project''s copies' {
        $f = New-Fixture 'leftovers-unreadable'
        $repo = Join-Path $f.Root 'not-a-repo'
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $repo '.claude\worktrees')
        Add-RegistryEntry -Fixture $f -Line '- not-a-repo [local-only] - a project' -Path $repo

        (Get-Digest $f).Contains('leftover copies unreadable') | Should -BeTrue
    }

    # The pane and workspace counts come from this machine's real herdr, as the fleet's liveness
    # does, so only the copies half - which the fixture controls - is pinned here.
    It 'counts no leftover copies where no project has any' {
        $f = New-Fixture 'leftovers-none'
        (Get-Digest $f) | Should -Not -Match '([1-9]\d*|unreadable) leftover copies|leftover copies unreadable'
    }
}

# Stale worker records - Crew.psm1's header owns the rule - are counted on their own line and leave
# the live-or-not-finished list. herdr is a stand-in on PATH here, so liveness is decided by the
# case rather than by whatever this machine is running.
Describe 'stale worker records get a line of their own' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force

        # A herdr that answers every call with one fixed text and exit code.
        function New-HerdrStandIn {
            param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Answer, [int]$Exit = 0)
            $dir = Join-Path $TestDrive "herdr-$Name"
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            $file = Join-Path $dir 'answer.txt'
            Set-Content -LiteralPath $file -Value $Answer -Encoding utf8
            $null = New-TestExecutable -Path (Join-Path $dir 'herdr') `
                -Cmd @("type `"$file`"", "exit /b $Exit") -Sh @("cat '$file'", "exit $Exit")
            $dir
        }

        function Get-DigestWithHerdr {
            param([Parameter(Mandatory)]$Fixture, [Parameter(Mandatory)][string]$HerdrDir)
            $saved = $env:PATH
            try {
                $env:PATH = $HerdrDir + [IO.Path]::PathSeparator + $env:PATH
                Get-Digest $Fixture
            } finally { $env:PATH = $saved }
        }

        function New-StaleFixture {
            param([Parameter(Mandatory)][string]$Name)
            $f = New-Fixture $Name
            $old = (Get-Date).ToUniversalTime().AddDays(-30).ToString('o')
            $new = (Get-Date).ToUniversalTime().AddDays(-1).ToString('o')
            $w = @{
                'gone-and-old'   = @{ ticket = 'gone-and-old'; kind = 'adhoc'; repo = 'acme-web'; stage = 'dispatched'
                                      dispatched_at = $old; worktree = (Join-Path $f.Root 'no-such-copy') }
                'parked-and-old' = @{ ticket = 'parked-and-old'; kind = 'adhoc'; repo = 'acme-web'; stage = 'ready'
                                      dispatched_at = $old; worktree = (Join-Path $f.Root 'no-such-copy')
                                      waiting_on = 'acme-a-decision' }
                'still-recent'   = @{ ticket = 'still-recent'; kind = 'adhoc'; repo = 'acme-web'; stage = 'gating'
                                      dispatched_at = $new; worktree = (Join-Path $f.Root 'no-such-copy') }
                'long-landed'    = @{ ticket = 'long-landed'; kind = 'adhoc'; repo = 'acme-web'; stage = 'landed'
                                      dispatched_at = $old }
            }
            @{ workers = $w } | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8
            $f
        }

        $script:Stopped = New-HerdrStandIn 'stopped' '{"server":{"running":false,"status":"stopped"}}'
        $script:Broken  = New-HerdrStandIn 'broken' 'something herdr would never print' -Exit 3
    }

    It 'counts stale records on their own line, by class, and takes them out of the list' {
        $text = Get-DigestWithHerdr (New-StaleFixture 'stale-readable') $script:Stopped
        $text.Contains('Workers: 4 recorded - 1 live or not finished, 2 stale, 1 landed') | Should -BeTrue
        $text.Contains('STALE-WORKERS: 2 not live and over a week old - 1 auto, 1 ask. ' +
                       'Get-CrewStale lists them, Move-CrewToArchive moves one.') | Should -BeTrue
        $text | Should -Match '(?m)^  Waiting on you, not read live - gating: still-recent$'
        $text.Contains('- gone-and-old') | Should -BeFalse -Because 'a stale record is counted, not named'
        $text.Contains('- parked-and-old') | Should -BeFalse
        $text | Should -Not -Match '(?m)^\s*STALE: ' -Because 'the index line keeps its own name'
    }

    It 'prints no stale line where nothing is stale' {
        $f = New-Fixture 'stale-none'
        $new = (Get-Date).ToUniversalTime().AddDays(-1).ToString('o')
        @{ workers = @{ 'fresh' = @{ ticket = 'fresh'; kind = 'adhoc'; repo = 'acme-web'; stage = 'gating'; dispatched_at = $new } } } |
            ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8
        $text = Get-DigestWithHerdr $f $script:Stopped
        $text.Contains('STALE-WORKERS') | Should -BeFalse
        $text | Should -Match '(?m)^  Waiting on you, not read live - gating: fresh$'
    }

    It 'says the stale count is unreadable and sets nothing aside when liveness cannot be read' {
        $text = Get-DigestWithHerdr (New-StaleFixture 'stale-unknown') $script:Broken
        $text.Contains('STALE-WORKERS: unreadable (liveness unknown) - none set aside; Get-CrewStale says why.') | Should -BeTrue
        $text.Contains('- gone-and-old') | Should -BeTrue -Because 'an unknown read hides nobody'
        $text | Should -Match '(?m)^  Waiting on you, not read live - .*ready: parked-and-old' -Because 'an unknown read hides nobody'
        $text.Contains(' stale, ') | Should -BeFalse
        $text.Contains('STALE-COPIES') | Should -BeFalse -Because 'one failure is said once'
    }

    It 'says the stale copies are unreadable when only they could not be read' {
        $f = New-StaleFixture 'stale-copies-unreadable'
        Set-Content -LiteralPath (Join-Path (Split-Path $f.State) 'crew-archive.json') -Value '{"x":1}' -Encoding utf8
        $text = Get-DigestWithHerdr $f $script:Stopped
        $line = @($text -split "`r?`n" | Where-Object {
            $_ -like '  STALE-COPIES: unreadable - the stale records could not be read: The file at *' })
        $line.Count | Should -Be 1
        $line[0].Length | Should -BeLessOrEqual 160 -Because 'the full reason is the function''s to give, not the digest''s'
        $text.Contains('STALE-WORKERS: 2 not live') | Should -BeTrue
    }

    It 'counts the copies stale records still hold, on a line of their own' {
        $f = New-Fixture 'stale-copies'
        $repo = Join-Path $f.Root 'acme-web'
        $null = & git init -q -b main $repo 2>&1
        $null = & git -C $repo -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init 2>&1
        $copy = Join-Path $repo '.claude\worktrees\old-copy'
        $null = & git -C $repo worktree add -q -b worktree-old-copy $copy main 2>&1
        Add-RegistryEntry -Fixture $f -Line '- acme-web [local-only] - a project' -Path $repo
        $old = (Get-Date).ToUniversalTime().AddDays(-30).ToString('o')
        @{ workers = @{ 'old-copy' = @{ ticket = 'old-copy'; kind = 'adhoc'; repo = 'acme-web'; stage = 'ready'
                                        dispatched_at = $old; worktree = $copy } } } |
            ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8

        $text = Get-DigestWithHerdr $f $script:Stopped
        $text.Contains('STALE-COPIES: 1 held by stale records, never swept. Get-WorkerLeftovers -MeasureSize sizes them.') |
            Should -BeTrue
        Test-Path -LiteralPath $copy | Should -BeTrue
    }
}
