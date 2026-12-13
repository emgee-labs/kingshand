# Get-SurveySnapshot.ps1 is the one gather behind /survey, and the digest it feeds is only as
# honest as it is. Two properties matter more than any single field: it must never throw, because
# a catch-up that explodes leaves the user with nothing at the exact moment they asked where they
# left off; and it must never read or write the live fleet, because a status read that mutates
# state is not a status read. Every case below runs against its own throwaway root under
# TestDrive - the live data\projects.md, state\crew.json and data\<id>\ directories are never
# touched by this suite.

BeforeAll {
    $script:SnapshotScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Get-SurveySnapshot.ps1'

    function New-Fixture {
        param([Parameter(Mandatory)][string]$Name)
        $root = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'data')  | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'state') | Out-Null
        [pscustomobject]@{
            Root     = $root
            Registry = Join-Path $root 'data\projects.md'
            Data     = Join-Path $root 'data'
            State    = Join-Path $root 'state\crew.json'
        }
    }

    function Get-Snapshot {
        param([Parameter(Mandatory)]$Fixture)
        & $script:SnapshotScript -RegistryPath $Fixture.Registry -DataPath $Fixture.Data -StatePath $Fixture.State
    }

    # An entry is one line, with its indented path: line immediately after it.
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

    function New-WorkDirectory {
        param(
            [Parameter(Mandatory)]$Fixture,
            [Parameter(Mandatory)][string]$Id,
            [switch]$WithBrief,
            [switch]$WithReport
        )
        $dir = Join-Path $Fixture.Data $Id
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        if ($WithBrief)  { Set-Content -Path (Join-Path $dir 'brief.md')  -Value '# brief'  -Encoding utf8 }
        if ($WithReport) { Set-Content -Path (Join-Path $dir 'report.md') -Value '# report' -Encoding utf8 }
        $dir
    }
}

Describe 'an empty fleet is a state, not a failure' {
    It 'returns a snapshot without throwing when there is no registry and no crew.json' {
        $f = New-Fixture 'empty'
        { Get-Snapshot $f } | Should -Not -Throw
    }

    It 'reports the registry as empty when the file does not exist' {
        $f = New-Fixture 'empty-noreg'
        $s = Get-Snapshot $f
        $s.registry.present | Should -BeFalse
        $s.registry.empty   | Should -BeTrue
        $s.registry.count   | Should -Be 0
    }

    It 'reports the registry as empty when the file exists but holds no entries' {
        $f = New-Fixture 'empty-header'
        Set-Content -Path $f.Registry -Value '# Projects' -Encoding utf8
        $s = Get-Snapshot $f
        $s.registry.present | Should -BeTrue
        $s.registry.empty   | Should -BeTrue
        $s.registry.count   | Should -Be 0
    }

    It 'reports an absent crew.json as no workers rather than as a fault' {
        $f = New-Fixture 'empty-crew'
        $s = Get-Snapshot $f
        $s.crew.present     | Should -BeFalse
        $s.crew.readable    | Should -BeTrue
        $s.crew.count       | Should -Be 0
        $s.diagnostics.Count | Should -Be 0
    }
}

Describe 'every registry entry is named with its posture' {
    BeforeAll {
        $script:Reg = New-Fixture 'registry'
        foreach ($n in @('alpha', 'beta', 'gamma')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:Reg.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $script:Reg '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $script:Reg.Root 'repos\alpha')
        Add-RegistryEntry $script:Reg '- beta [no-mistakes +yolo] - beta repo (added 2026-01-02)' (Join-Path $script:Reg.Root 'repos\beta')
        Add-RegistryEntry $script:Reg '- gamma [no-mistakes-prod-only] - gamma repo (added 2026-01-03)' (Join-Path $script:Reg.Root 'repos\gamma')
        $script:RegSnap = Get-Snapshot $script:Reg
    }

    It 'lists all three entries' {
        $script:RegSnap.registry.count | Should -Be 3
        $script:RegSnap.registry.empty | Should -BeFalse
        @($script:RegSnap.registry.entries.name) | Should -Be @('alpha', 'beta', 'gamma')
    }

    It 'carries each entry''s registered mode' {
        $e = @($script:RegSnap.registry.entries)
        $e[0].rawMode | Should -Be 'direct-PR'
        $e[1].rawMode | Should -Be 'no-mistakes'
        $e[2].rawMode | Should -Be 'no-mistakes-prod-only'
    }

    It 'keeps rawMode distinct from the mechanically resolved mode' {
        $gamma = @($script:RegSnap.registry.entries | Where-Object { $_.name -eq 'gamma' })[0]
        $gamma.rawMode | Should -Be 'no-mistakes-prod-only'
        $gamma.mode    | Should -Be 'no-mistakes'
    }

    It 'carries yolo as the string on or off, never a boolean' {
        $e = @($script:RegSnap.registry.entries)
        $e[0].yolo | Should -Be 'off'
        $e[1].yolo | Should -Be 'on'
        $e[2].yolo | Should -Be 'off'
        foreach ($entry in $e) { $entry.yolo | Should -BeOfType [string] }
    }

    # merge is the per-repository permission to merge that project's own green pull requests. It is
    # returned by Read-Registry on every entry, and was dropped by this projection - so /survey,
    # whose only permitted data source is this snapshot, could not see it at all.
    It 'carries merge as the string on or off, never a boolean' {
        $f = New-Fixture 'registry-merge'
        foreach ($n in @('alpha', 'beta', 'gamma')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $f.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $f '- alpha [no-mistakes +merge] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-RegistryEntry $f '- beta [no-mistakes +yolo] - beta repo (added 2026-01-02)' (Join-Path $f.Root 'repos\beta')
        Add-RegistryEntry $f '- gamma [local-only] - gamma repo (added 2026-01-03)' (Join-Path $f.Root 'repos\gamma')
        $e = @((Get-Snapshot $f).registry.entries)
        $e[0].merge | Should -Be 'on'
        $e[1].merge | Should -Be 'off'
        $e[2].merge | Should -Be 'off'
        foreach ($entry in $e) { $entry.merge | Should -BeOfType [string] }
    }

    # The permission never comes from an annotation the parser could not read in full, and the
    # snapshot must not manufacture one where Read-Registry refused to.
    It 'reports merge off where the annotation could not be read in full' {
        $f = New-Fixture 'registry-merge-unreadable'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [no-mistakes garbage +merge] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        @((Get-Snapshot $f).registry.entries)[0].merge | Should -Be 'off'
    }

    # family is the set of repositories this one shares conventions with, returned by Read-Registry
    # on every entry. A projection that dropped it would leave /survey unable to see it at all -
    # the failure the merge field was added for, one field along.
    It 'carries the family as a string, empty where none is declared' {
        $f = New-Fixture 'registry-family'
        foreach ($n in @('alpha', 'beta')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $f.Root "repos\$n") | Out-Null
        }
        Add-RegistryEntry $f '- alpha [direct-PR +family:acme] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        Add-RegistryEntry $f '- beta [direct-PR] - beta repo (added 2026-01-02)' (Join-Path $f.Root 'repos\beta')
        $e = @((Get-Snapshot $f).registry.entries)
        $e[0].family | Should -Be 'acme'
        # The empty string, never a word: a word composes into data\rules-<word>.md, which somebody
        # could have written, and would then be fetched for a project that is in no family at all.
        $e[1].family | Should -Be ''
        foreach ($entry in $e) { $entry.family | Should -BeOfType [string] }
    }

    It 'reports no family where the annotation could not be read in full' {
        $f = New-Fixture 'registry-family-unreadable'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [no-mistakes garbage +family:acme] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        @((Get-Snapshot $f).registry.entries)[0].family | Should -Be ''
    }

    It 'records each entry''s path as present on disk' {
        foreach ($entry in @($script:RegSnap.registry.entries)) {
            $entry.pathExists | Should -BeTrue -Because "$($entry.name) was created under the fixture"
        }
    }
}

Describe 'a registered project whose path is gone is flagged' {
    It 'marks the missing path and leaves the present one alone' {
        $f = New-Fixture 'missing-path'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\here') | Out-Null
        Add-RegistryEntry $f '- here [local-only] - present repo (added 2026-01-01)' (Join-Path $f.Root 'repos\here')
        Add-RegistryEntry $f '- gone [local-only] - deleted repo (added 2026-01-02)' (Join-Path $f.Root 'repos\gone')

        $s = Get-Snapshot $f
        $here = @($s.registry.entries | Where-Object { $_.name -eq 'here' })[0]
        $gone = @($s.registry.entries | Where-Object { $_.name -eq 'gone' })[0]
        $here.pathExists | Should -BeTrue
        $gone.pathExists | Should -BeFalse
        $gone.path       | Should -Be (Join-Path $f.Root 'repos\gone')
    }
}

Describe 'a brief with no worker is un-dispatched work' {
    It 'lists a data directory holding brief.md with no crew.json entry' {
        $f = New-Fixture 'undispatched'
        New-WorkDirectory -Fixture $f -Id 'brief-skill' -WithBrief | Out-Null

        $s = Get-Snapshot $f
        $s.data.undispatchedCount | Should -Be 1
        $s.data.undispatched[0].id        | Should -Be 'brief-skill'
        $s.data.undispatched[0].briefPath | Should -Be (Join-Path $f.Data 'brief-skill\brief.md')
    }

    It 'ignores a data directory with no brief.md at all' {
        $f = New-Fixture 'undispatched-nobrief'
        New-WorkDirectory -Fixture $f -Id 'leftovers' | Out-Null

        (Get-Snapshot $f).data.undispatchedCount | Should -Be 0
    }

    It 'ignores directories beginning with an underscore' {
        $f = New-Fixture 'scratch'
        foreach ($scratch in @('_dispatch', '_context', '_coverage')) {
            New-WorkDirectory -Fixture $f -Id $scratch -WithBrief | Out-Null
        }
        New-WorkDirectory -Fixture $f -Id 'real-work' -WithBrief | Out-Null

        $s = Get-Snapshot $f
        $s.data.undispatchedCount | Should -Be 1
        @($s.data.undispatched.id) | Should -Be @('real-work')
    }

    # Regression. A work directory is named by TICKET - Dispatch-Worker takes -Name <ticket> while
    # the id is minted by the supervisor and is opaque. The skip originally compared a directory
    # name against worker ids, so it never matched and every dispatched worker's brief reported as
    # un-dispatched. Live on 2026-08-28: four dispatched workers, five un-dispatched briefs
    # reported, which invites dispatching work that is already running.
    #
    # The other fixtures in this file all name a directory with the same string used as the crew
    # key, so the broken comparison matched by coincidence and 381 tests passed against the bug.
    # This fixture keeps the two deliberately different, as real dispatches do.
    It 'skips a dispatched worker whose directory is named by ticket, not by id' {
        $f = New-Fixture 'ticket-named-dirs'
        New-WorkDirectory -Fixture $f -Id 'acme-low-med-email' -WithBrief | Out-Null
        New-WorkDirectory -Fixture $f -Id 'acme-repo-topology' -WithBrief | Out-Null
        New-WorkDirectory -Fixture $f -Id 'never-dispatched'    -WithBrief | Out-Null

        $crew = @{
            workers = @{
                'b0f00ff5' = @{ ticket = 'acme-low-med-email'; kind = 'adhoc'; repo = 'acme-manager'; stage = 'ready' }
                'bc6d6922' = @{ ticket = 'acme-repo-topology'; kind = 'adhoc'; repo = 'acme-manager'; stage = 'ready' }
            }
        }
        $crew | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8

        $s = Get-Snapshot $f
        $s.data.undispatchedCount | Should -Be 1
        @($s.data.undispatched.id) | Should -Be @('never-dispatched')
    }

    It 'still skips a directory named by worker id, so a rename cannot resurrect the bug' {
        $f = New-Fixture 'id-named-dirs'
        New-WorkDirectory -Fixture $f -Id 'b0f00ff5'        -WithBrief | Out-Null
        New-WorkDirectory -Fixture $f -Id 'never-dispatched' -WithBrief | Out-Null

        $crew = @{ workers = @{ 'b0f00ff5' = @{ ticket = 'some-ticket'; kind = 'adhoc'; repo = 'r'; stage = 'ready' } } }
        $crew | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8

        $s = Get-Snapshot $f
        @($s.data.undispatched.id) | Should -Be @('never-dispatched')
    }
}

Describe 'a malformed crew.json degrades rather than exploding' {
    BeforeAll {
        $script:Bad = New-Fixture 'malformed'
        New-Item -ItemType Directory -Force -Path (Join-Path $script:Bad.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $script:Bad '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $script:Bad.Root 'repos\alpha')
        Set-Content -Path $script:Bad.State -Value '{ "workers": ' -Encoding utf8
    }

    It 'does not throw' {
        { Get-Snapshot $script:Bad } | Should -Not -Throw
    }

    It 'records a diagnostic naming crew.json' {
        $s = Get-Snapshot $script:Bad
        $s.crew.readable     | Should -BeFalse
        $s.diagnostics.Count | Should -BeGreaterThan 0
        @($s.diagnostics | Where-Object { $_ -like '*crew.json*' }).Count |
            Should -BeGreaterThan 0 -Because 'a failure must say which section it lost'
    }

    It 'still populates the registry the broken file did not touch' {
        $s = Get-Snapshot $script:Bad
        $s.registry.count           | Should -Be 1
        $s.registry.entries[0].name | Should -Be 'alpha'
    }
}

Describe 'a worker is joined with its durable report' {
    # One snapshot for the whole block: workers present means one liveness call through herdr,
    # and this is the only case in the suite that has any. The join itself, and herdr's state
    # vocabulary, are covered in CrewStatus.Tests.ps1 - here the point is only that intent and
    # the durable report survive whatever liveness answers.
    BeforeAll {
        $script:Fleet = New-Fixture 'fleet'
        New-WorkDirectory -Fixture $script:Fleet -Id 'w-reported' -WithBrief -WithReport | Out-Null
        New-WorkDirectory -Fixture $script:Fleet -Id 'w-silent'   -WithBrief | Out-Null

        $crew = @{
            workers = @{
                'w-reported' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready';       brief = 'data\w-reported\brief.md'; waiting_on = 'T-1001-shorter-hero-copy' }
                'w-silent'   = @{ ticket = 'T-1002'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'; brief = 'data\w-silent\brief.md' }
            }
        }
        $crew | ConvertTo-Json -Depth 10 | Set-Content -Path $script:Fleet.State -Encoding utf8
        $script:FleetSnap = Get-Snapshot $script:Fleet
    }

    It 'reports both workers with their intent intact' {
        $script:FleetSnap.crew.readable | Should -BeTrue
        $script:FleetSnap.crew.count    | Should -Be 2
        $reported = @($script:FleetSnap.crew.workers | Where-Object { $_.id -eq 'w-reported' })[0]
        $reported.ticket | Should -Be 'T-1001'
        $reported.repo   | Should -Be 'acme-web'
        $reported.stage  | Should -Be 'ready'
    }

    It 'marks the worker whose report.md exists as having one' {
        $reported = @($script:FleetSnap.crew.workers | Where-Object { $_.id -eq 'w-reported' })[0]
        $reported.hasReport  | Should -BeTrue
        $reported.reportPath | Should -Be (Join-Path $script:Fleet.Data 'w-reported\report.md')
    }

    It 'marks the worker with no report.md as having none' {
        $silent = @($script:FleetSnap.crew.workers | Where-Object { $_.id -eq 'w-silent' })[0]
        $silent.hasReport | Should -BeFalse
    }

    # A worker parked on the King's own decision settles, so liveness reports it exactly as it
    # reports a finished one. The pointer is the only thing that separates them, so the snapshot
    # has to carry it or the digest is left guessing between finished and waiting on an answer.
    It 'carries the parked-decision pointer, which liveness cannot answer' {
        $parked = @($script:FleetSnap.crew.workers | Where-Object { $_.id -eq 'w-reported' })[0]
        $silent = @($script:FleetSnap.crew.workers | Where-Object { $_.id -eq 'w-silent' })[0]
        $parked.waitingOn | Should -Be 'T-1001-shorter-hero-copy'
        $silent.waitingOn | Should -Be '' -Because 'a worker that has never parked has no key, not a missing field'
    }

    It 'does not call a dispatched brief un-dispatched work' {
        $script:FleetSnap.data.undispatchedCount | Should -Be 0
    }

    It 'counts neither ready nor implementing as over' {
        @($script:FleetSnap.crew.workers | Where-Object { $_.over }).Count | Should -Be 0
    }
}

# A finished review or read-only investigation is recorded `reported`. Read as waiting, it would
# sit in King's Call for good as a decision nobody owes.
Describe 'a reported worker is over in the snapshot' {
    It 'marks reported and landed over, and ready not' {
        $f = New-Fixture 'reported-over'
        @{
            workers = @{
                'w-rep'    = @{ ticket = 'T-2001'; kind = 'ticket'; repo = 'acme-web'; stage = 'reported' }
                'w-landed' = @{ ticket = 'T-2002'; kind = 'ticket'; repo = 'acme-web'; stage = 'landed' }
                'w-ready'  = @{ ticket = 'T-2003'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8

        $snap = Get-Snapshot $f
        $over = @($snap.crew.workers | Where-Object { $_.over } | ForEach-Object id | Sort-Object)
        $over | Should -Be @('w-landed', 'w-rep')
    }
}

Describe 'the snapshot reads the live fleet without changing it' {
    It 'writes nothing under the fixture it was pointed at' {
        $f = New-Fixture 'readonly'
        New-Item -ItemType Directory -Force -Path (Join-Path $f.Root 'repos\alpha') | Out-Null
        Add-RegistryEntry $f '- alpha [direct-PR] - alpha repo (added 2026-01-01)' (Join-Path $f.Root 'repos\alpha')
        New-WorkDirectory -Fixture $f -Id 'pending' -WithBrief | Out-Null
        Set-Content -Path $f.State -Value (@{ workers = @{} } | ConvertTo-Json) -Encoding utf8

        $before = Get-ChildItem -Path $f.Root -Recurse -File | Sort-Object FullName |
            ForEach-Object { "$($_.FullName)|$((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }
        Get-Snapshot $f | Out-Null
        $after = Get-ChildItem -Path $f.Root -Recurse -File | Sort-Object FullName |
            ForEach-Object { "$($_.FullName)|$((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }

        @($after) | Should -Be @($before) -Because 'a status read that mutates state is not a status read'
    }
}

# A `fief` session's warm worker makes a run of fixes on one branch, so one crew record carries every
# id on that branch. The snapshot shows it as one worker with its list - and a brief written for any
# of those ids is work under way, not un-dispatched work.
Describe 'a session worker is one worker with its list of items' {
    BeforeAll {
        $script:Sf = New-Fixture 'session-worker'
        New-WorkDirectory -Fixture $script:Sf -Id 'acme-api-session' -WithBrief | Out-Null
        New-WorkDirectory -Fixture $script:Sf -Id 'T-1003'           -WithBrief | Out-Null
        New-WorkDirectory -Fixture $script:Sf -Id 'never-dispatched' -WithBrief | Out-Null
        @{
            workers = @{
                'acme-api-session' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'
                                        branch = 'feature-x'; session = $true; checkout = $true
                                        items = @(@{ id = 'T-1001'; kind = 'ticket' }, @{ id = 'fix-header'; kind = 'adhoc' },
                                                  @{ id = 'T-1003'; kind = 'ticket' }) }
                'T-2001'           = @{ ticket = 'T-2001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $script:Sf.State -Encoding utf8
        $script:SfSnap = Get-Snapshot $script:Sf
    }

    It 'carries every id on the session branch, in order, on one row' {
        $row = @($script:SfSnap.crew.workers | Where-Object { $_.id -eq 'acme-api-session' })
        $row.Count          | Should -Be 1
        $row[0].session     | Should -BeTrue
        $row[0].checkout    | Should -BeTrue
        $row[0].branch      | Should -Be 'feature-x'
        @($row[0].items)    | Should -Be @('T-1001', 'fix-header', 'T-1003')
        $row[0].itemsError  | Should -Be ''
    }

    It 'reads an ordinary worker as not a session, with its one ticket' {
        $row = @($script:SfSnap.crew.workers | Where-Object { $_.id -eq 'T-2001' })[0]
        $row.session   | Should -BeFalse
        @($row.items)  | Should -Be @('T-2001')
    }

    It 'does not list a brief for an id riding the session branch as un-dispatched' {
        @($script:SfSnap.data.undispatched.id) | Should -Be @('never-dispatched')
    }

    It 'says a list it cannot read is unreadable, and still returns the rest of the fleet' {
        $f = New-Fixture 'session-broken-items'
        @{
            workers = @{
                'acme-api-session' = @{ ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-api'; stage = 'implementing'
                                        session = $true; items = @(@{ label = 'T-1001' }) }
                'T-2001'           = @{ ticket = 'T-2001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready' }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $f.State -Encoding utf8
        $s = Get-Snapshot $f
        $row = @($s.crew.workers | Where-Object { $_.id -eq 'acme-api-session' })[0]
        @($row.items).Count | Should -Be 0
        $row.itemsError     | Should -BeLike '*cannot be read*'
        @($s.crew.workers).Count | Should -Be 2
    }
}

# Records moved to the archive as stale - Crew.psm1's header owns that - are rows only when asked,
# but their briefs were dispatched, so they never come back as un-dispatched work.
Describe 'the archive in the snapshot' {
    BeforeAll {
        function New-ArchivedFixture {
            param([Parameter(Mandatory)][string]$Name, [string]$ArchiveText)
            $f = New-Fixture $Name
            @{ workers = @{ 'live-one' = @{ ticket = 'live-one'; kind = 'adhoc'; repo = 'acme-web'; stage = 'gating' } } } |
                ConvertTo-Json -Depth 8 | Set-Content -Path $f.State -Encoding utf8
            $archive = Join-Path (Split-Path $f.State) 'crew-archive.json'
            if ($PSBoundParameters.ContainsKey('ArchiveText')) {
                Set-Content -Path $archive -Value $ArchiveText -Encoding utf8
            } else {
                @{ kind = 'kingshand-crew-archive'; workers = @{
                    'old-one@2026-01-01T00:00:00Z' = @{ id = 'old-one'; ticket = 'T-0900'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready'
                                   archived_at = '2026-01-01T00:00:00Z'; archive_reason = 'copy gone' } } } |
                    ConvertTo-Json -Depth 8 | Set-Content -Path $archive -Encoding utf8
            }
            New-WorkDirectory -Fixture $f -Id 'T-0900' -WithBrief | Out-Null
            New-WorkDirectory -Fixture $f -Id 'old-one' -WithBrief | Out-Null
            $f
        }
    }

    It 'lists no archived record without -IncludeArchive, and none of its briefs as un-dispatched' {
        $s = Get-Snapshot (New-ArchivedFixture 'archive-default')
        @($s.crew.workers.id) | Should -Be @('live-one')
        $s.crew.workers[0].archived | Should -BeFalse
        $s.data.undispatchedCount | Should -Be 0 -Because 'an archived worker''s brief was dispatched'
    }

    It 'lists archived records as rows marked archived with -IncludeArchive' {
        $f = New-ArchivedFixture 'archive-included'
        $s = & $script:SnapshotScript -RegistryPath $f.Registry -DataPath $f.Data -StatePath $f.State -IncludeArchive
        @($s.crew.workers | Sort-Object id | ForEach-Object id) | Should -Be @('live-one', 'old-one')
        ($s.crew.workers | Where-Object id -eq 'old-one').archived | Should -BeTrue
        ($s.crew.workers | Where-Object id -eq 'old-one').ticket   | Should -Be 'T-0900'
    }

    It 'does not list a brief for an item an archived session worker carried as un-dispatched' {
        $f = New-ArchivedFixture 'archive-session'
        $archive = Join-Path (Split-Path $f.State) 'crew-archive.json'
        @{ kind = 'kingshand-crew-archive'; workers = @{
            'acme-session@2026-01-01T00:00:00Z' = @{ id = 'acme-session'; ticket = 'T-0901'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready'; session = $true
                                items = @(@{ id = 'T-0901'; kind = 'ticket' }, @{ id = 'T-0902'; kind = 'ticket' }) } } } |
            ConvertTo-Json -Depth 8 | Set-Content -Path $archive -Encoding utf8
        New-WorkDirectory -Fixture $f -Id 'T-0902' -WithBrief | Out-Null
        @((Get-Snapshot $f).data.undispatched.id) | Should -Not -Contain 'T-0902'
    }

    It 'lists both entries of an id archived twice, and neither brief as un-dispatched' {
        $f = New-ArchivedFixture 'archive-twice'
        $archive = Join-Path (Split-Path $f.State) 'crew-archive.json'
        @{ kind = 'kingshand-crew-archive'; workers = @{
            'T-1001@2026-01-01T00:00:00Z' = @{ id = 'T-1001'; ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'ready'
                                              archived_at = '2026-01-01T00:00:00Z'; archive_reason = 'first' }
            'T-1001@2026-02-01T00:00:00Z' = @{ id = 'T-1001'; ticket = 'T-1001'; kind = 'ticket'; repo = 'acme-web'; stage = 'dispatched'
                                              archived_at = '2026-02-01T00:00:00Z'; archive_reason = 'second' } } } |
            ConvertTo-Json -Depth 8 | Set-Content -Path $archive -Encoding utf8
        New-WorkDirectory -Fixture $f -Id 'T-1001' -WithBrief | Out-Null
        $s = & $script:SnapshotScript -RegistryPath $f.Registry -DataPath $f.Data -StatePath $f.State -IncludeArchive
        $rows = @($s.crew.workers | Where-Object id -eq 'T-1001')
        $rows.Count | Should -Be 2
        @($rows | ForEach-Object stage | Sort-Object) | Should -Be @('dispatched', 'ready')
        @($rows | Where-Object { -not $_.archived }).Count | Should -Be 0
        @($s.data.undispatched.id) | Should -Not -Contain 'T-1001'
    }

    It 'never lends an archived row the liveness of a worker sharing its id' {
        $f = New-ArchivedFixture 'archive-reused'
        $archive = Join-Path (Split-Path $f.State) 'crew-archive.json'
        @{ kind = 'kingshand-crew-archive'; workers = @{
            'live-one@2026-01-01T00:00:00Z' = @{ id = 'live-one'; ticket = 'live-one'; kind = 'adhoc'; repo = 'acme-web'; stage = 'ready'
                                                archived_at = '2026-01-01T00:00:00Z'; archive_reason = 'copy gone' } } } |
            ConvertTo-Json -Depth 8 | Set-Content -Path $archive -Encoding utf8
        $s = & $script:SnapshotScript -RegistryPath $f.Registry -DataPath $f.Data -StatePath $f.State -IncludeArchive
        $current  = @($s.crew.workers | Where-Object { $_.id -eq 'live-one' -and -not $_.archived })
        $archived = @($s.crew.workers | Where-Object { $_.id -eq 'live-one' -and $_.archived })
        $current.Count  | Should -Be 1
        $current[0].stage | Should -Be 'gating'
        $archived.Count | Should -Be 1
        $archived[0].live        | Should -BeExactly $false
        $archived[0].agentState  | Should -Be ''
        $archived[0].agentStatus | Should -Be ''
    }

    It 'says an archive it cannot read is unreadable, and still returns the rest' {
        $s = Get-Snapshot (New-ArchivedFixture 'archive-broken' -ArchiveText '{"x":1}')
        @($s.crew.workers.id) | Should -Be @('live-one')
        @($s.diagnostics | Where-Object { $_ -like '`[archive`]*not a crew archive*' }).Count | Should -Be 1
    }
}
