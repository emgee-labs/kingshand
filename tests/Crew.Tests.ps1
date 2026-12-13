BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Crew.psm1" -Force
}

Describe 'New-CrewState' {
    It 'creates an empty state' {
        $s = New-CrewState
        $s.workers.Count | Should -Be 0
    }
}

Describe 'Add-CrewWorker' {
    BeforeEach { $script:s = New-CrewState }

    It 'records a worker under its id' {
        Add-CrewWorker -State $script:s -WorkerId '94e2db21' -Ticket 'T-1001' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'C:/wt/T-1001' -Branch 'worktree-T-1001' -Brief 'data/T-1001/brief.md'
        $script:s.workers['94e2db21'].ticket | Should -Be 'T-1001'
        $script:s.workers['94e2db21'].repo   | Should -Be 'acme-web'
    }

    It 'defaults stage to dispatched and landed to false' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' `
                       -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        $script:s.workers['a1'].stage  | Should -Be 'dispatched'
        $script:s.workers['a1'].landed | Should -BeFalse
    }

    It 'stamps dispatched_at as round-trippable UTC' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' `
                       -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        { [datetime]::Parse($script:s.workers['a1'].dispatched_at) } | Should -Not -Throw
    }

    It 'records the base ref it was given' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' `
                       -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f' -Base 'origin/dev'
        $script:s.workers['a1'].base | Should -Be 'origin/dev'
    }

    It 'defaults base to the remote default branch, never the local one' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' `
                       -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        $script:s.workers['a1'].base | Should -Be 'origin/main'
    }

    It 'rejects an invalid kind' {
        { Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'nonsense' `
                         -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f' } | Should -Throw '*kind*'
    }

    It 'rejects a duplicate worker id' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        { Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'y' -Kind 'adhoc' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f' } |
            Should -Throw '*uplicate*'
    }

    # A duplicate is a re-dispatch, and a refusal that only says "duplicate" leaves the Hand nowhere
    # to go - which is how muster said a re-dispatch re-records the base while this threw instead.
    It 'names the way through when the id is a re-dispatch, and leaves the record as it was' {
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' -Repo 'r' `
                       -Worktree 'w' -Branch 'b' -Brief 'f' -Base 'origin/main'
        { Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' -Repo 'r' `
                         -Worktree 'w' -Branch 'b' -Brief 'f' -Base 'origin/dev' } |
            Should -Throw '*re-dispatch*Set-CrewRelaunch*-BranchCut*'
        $script:s.workers['a1'].base | Should -Be 'origin/main'
    }
}

Describe 'Set-CrewRelaunch - the recorded base on a re-dispatch' {
    # The landing gate diffs against the recorded base, so it has to stay the ref the branch was cut
    # from. A re-dispatch that finds its branch does not cut it again, and the base that dispatch
    # resolved fresh names whatever the repository points at now.
    BeforeEach {
        $script:s = New-CrewState
        Add-CrewWorker -State $script:s -WorkerId 'T-2002' -Ticket 'T-2002' -Kind 'ticket' `
                       -Repo 'acme-api' -Worktree 'C:/wt/T-2002' -Branch 'worktree-T-2002' `
                       -Brief 'f' -Base 'origin/main' -PaneId 'p-1'
        Set-CrewStage -State $script:s -WorkerId 'T-2002' -Stage 'implementing'
    }

    It 'keeps the recorded base when the dispatch reused the branch' {
        Set-CrewRelaunch -State $script:s -WorkerId 'T-2002' -Worktree 'C:/wt/T-2002' `
            -Branch 'worktree-T-2002' -Base 'origin/dev' -BranchCut $false -PaneId 'p-2'
        $rec = $script:s.workers['T-2002']
        $rec.base    | Should -Be 'origin/main' -Because 'the branch was cut from main, not dev'
        $rec.pane_id | Should -Be 'p-2'
        $rec.stage   | Should -Be 'dispatched'
    }

    It 'records the new base when the dispatch cut a new branch from it' {
        Set-CrewRelaunch -State $script:s -WorkerId 'T-2002' -Worktree 'C:/wt/T-2002' `
            -Branch 'worktree-T-2002' -Base 'origin/dev' -BranchCut $true
        $script:s.workers['T-2002'].base | Should -Be 'origin/dev'
    }

    # The default is the relaunch callers that name no -BranchCut: a paused worker's resume command,
    # and a relaunch in rally or fief. Each reuses its branch, so keeping is the true answer.
    It 'keeps the recorded base and pane when -BranchCut and -PaneId are left off' {
        Set-CrewRelaunch -State $script:s -WorkerId 'T-2002' -Worktree 'C:/wt/T-2002' `
            -Branch 'worktree-T-2002' -Base 'origin/dev'
        $rec = $script:s.workers['T-2002']
        $rec.base    | Should -Be 'origin/main'
        $rec.pane_id | Should -Be 'p-1'
    }

    It 'refuses a cut branch with no base to record, and changes nothing' {
        { Set-CrewRelaunch -State $script:s -WorkerId 'T-2002' -Worktree 'C:/wt/other' `
              -Branch 'worktree-T-2002' -BranchCut $true } | Should -Throw '*needs -Base*'
        $rec = $script:s.workers['T-2002']
        $rec.base     | Should -Be 'origin/main'
        $rec.worktree | Should -Be 'C:/wt/T-2002'
        $rec.stage    | Should -Be 'implementing'
    }
}

Describe 'the worker''s conversation - Read-WorkerSessionId, Set-CrewSessionId, Get-WorkerResumeSession' {
    BeforeAll {
        $script:IdA = '11111111-2222-4333-8444-555555555555'
        $script:IdB = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'

        # One transcript, as Claude Code files it: <id>.jsonl in the copy's folder, the copy's path
        # with every character that is not a letter or a digit turned into '-'.
        function New-Transcript {
            param([string]$Root, [string]$Copy, [string]$Name, [string[]]$Lines, [int]$AgeMinutes = 0)
            $folder = Join-Path $Root ($Copy -replace '[^A-Za-z0-9]', '-')
            New-Item -ItemType Directory -Force -Path $folder | Out-Null
            $file = Join-Path $folder "$Name.jsonl"
            Set-Content -LiteralPath $file -Value $Lines
            (Get-Item -LiteralPath $file).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddMinutes(-$AgeMinutes)
            $file
        }
        function New-Line { param([string]$Id) "{`"type`":`"user`",`"sessionId`":`"$Id`"}" }
    }

    BeforeEach {
        $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Path $script:Root | Out-Null
        $script:Copy = 'C:\wt\T-2002'
        $script:s = New-CrewState
        Add-CrewWorker -State $script:s -WorkerId 'T-2002' -Ticket 'T-2002' -Kind 'ticket' `
                       -Repo 'acme-api' -Worktree $script:Copy -Branch 'worktree-T-2002' -Brief 'f'
    }

    It 'reads the newest transcript''s id from its content, skipping lines that are not an entry' {
        $null = New-Transcript $script:Root $script:Copy $script:IdA @((New-Line $script:IdA)) -AgeMinutes 30
        $file = New-Transcript $script:Root $script:Copy $script:IdB @('', 'not json', '"a string"',
                    '{"type":"mode"}', (New-Line $script:IdB))
        $r = Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root
        $r.status     | Should -Be 'found'
        $r.sessionId  | Should -Be $script:IdB
        $r.transcript | Should -Be $file
        (Split-Path (Split-Path $file -Parent) -Leaf) | Should -Be 'C--wt-T-2002'
    }

    It 'reads Claude Code''s own folder when no root is passed, under CLAUDE_CONFIG_DIR' {
        $saved = $env:CLAUDE_CONFIG_DIR
        try {
            $env:CLAUDE_CONFIG_DIR = $script:Root
            $null = New-Transcript (Join-Path $script:Root 'projects') $script:Copy $script:IdA @((New-Line $script:IdA))
            (Read-WorkerSessionId -Copy $script:Copy).sessionId | Should -Be $script:IdA
        } finally { $env:CLAUDE_CONFIG_DIR = $saved }
    }

    It 'answers none for a copy with no transcript folder, or a folder with no transcript' {
        (Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root).status | Should -Be 'none'
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'C--wt-T-2002') | Out-Null
        $r = Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root
        $r.status    | Should -Be 'none'
        $r.sessionId | Should -Be ''
    }

    It 'answers unreadable, never an id, for a transcript with no id on any line' {
        $null = New-Transcript $script:Root $script:Copy $script:IdA @('{"type":"mode"}', 'garbage')
        $r = Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root
        $r.status    | Should -Be 'unreadable'
        $r.sessionId | Should -Be ''
        $r.detail    | Should -BeLike '*carries no session id*'
    }

    It 'answers unreadable for an id that is not the one the file is filed under' {
        $null = New-Transcript $script:Root $script:Copy $script:IdA @((New-Line $script:IdB))
        $r = Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root
        $r.status    | Should -Be 'unreadable'
        $r.sessionId | Should -Be ''
        $r.detail    | Should -BeLike "*names session '$($script:IdB)'*"
    }

    It 'answers unreadable for a transcript that cannot be opened' {
        $file = New-Transcript $script:Root $script:Copy $script:IdA @((New-Line $script:IdA))
        $lock = [System.IO.File]::Open($file, 'Open', 'Read', 'None')
        try {
            $r = Read-WorkerSessionId -Copy $script:Copy -ProjectsRoot $script:Root
            $r.status    | Should -Be 'unreadable'
            $r.sessionId | Should -Be ''
            $r.detail    | Should -BeLike '*could not be read*'
        } finally { $lock.Dispose() }
    }

    It 'answers unreadable when there is no home to find Claude Code''s folder under' {
        $saved = @{ c = $env:CLAUDE_CONFIG_DIR; u = $env:USERPROFILE; h = $env:HOME }
        try {
            $env:CLAUDE_CONFIG_DIR = ''; $env:USERPROFILE = ''; $env:HOME = ''
            $r = Read-WorkerSessionId -Copy $script:Copy
            $r.status | Should -Be 'unreadable'
            $r.detail | Should -BeLike '*where Claude Code keeps transcripts could not be read*'
        } finally { $env:CLAUDE_CONFIG_DIR = $saved.c; $env:USERPROFILE = $saved.u; $env:HOME = $saved.h }
    }

    It 'records a session id and refuses anything that is not one' {
        Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId $script:IdA
        $script:s.workers['T-2002'].session_id | Should -Be $script:IdA
        { Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId "$($script:IdA) and more" } |
            Should -Throw '*is not a session id*'
        $script:s.workers['T-2002'].session_id | Should -Be $script:IdA
    }

    It 'resumes the copy''s newest transcript ahead of the recorded id' {
        Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId $script:IdA
        $null = New-Transcript $script:Root $script:Copy $script:IdA @((New-Line $script:IdA)) -AgeMinutes 30
        $null = New-Transcript $script:Root $script:Copy $script:IdB @((New-Line $script:IdB))
        $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2002' -ProjectsRoot $script:Root
        $r.resume    | Should -BeTrue
        $r.sessionId | Should -Be $script:IdB
        $r.source    | Should -Be 'copy'
    }

    It 'falls back to the recorded id while its transcript is there and the newest cannot be read' {
        Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId $script:IdA
        $null = New-Transcript $script:Root $script:Copy $script:IdA @((New-Line $script:IdA)) -AgeMinutes 30
        $null = New-Transcript $script:Root $script:Copy $script:IdB @('garbage')
        $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2002' -ProjectsRoot $script:Root
        $r.resume    | Should -BeTrue
        $r.sessionId | Should -Be $script:IdA
        $r.source    | Should -Be 'record'
    }

    It 'starts fresh when the recorded id''s transcript is gone, saying so' {
        Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId $script:IdA
        $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2002' -ProjectsRoot $script:Root
        $r.resume    | Should -BeFalse
        $r.sessionId | Should -Be ''
        $r.detail    | Should -BeLike "*recorded session $($script:IdA) has no transcript left*"
    }

    It 'says a recorded id could not be checked, never that its transcript is gone, with no home' {
        Set-CrewSessionId -State $script:s -WorkerId 'T-2002' -SessionId $script:IdA
        $saved = @{ c = $env:CLAUDE_CONFIG_DIR; u = $env:USERPROFILE; h = $env:HOME }
        try {
            $env:CLAUDE_CONFIG_DIR = ''; $env:USERPROFILE = ''; $env:HOME = ''
            $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2002'
            $r.resume | Should -BeFalse
            $r.detail | Should -BeLike "*whether recorded session $($script:IdA) still has a transcript could not be checked*"
            $r.detail | Should -Not -BeLike '*no transcript left*'
        } finally { $env:CLAUDE_CONFIG_DIR = $saved.c; $env:USERPROFILE = $saved.u; $env:HOME = $saved.h }
    }

    It 'starts fresh with nothing recorded and nothing in the copy' {
        $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2002' -ProjectsRoot $script:Root
        $r.resume | Should -BeFalse
        $r.detail | Should -BeLike 'starting fresh: no transcript folder*'
    }

    It 'never offers a checkout worker''s newest transcript, which may be another session''s' {
        Add-CrewWorker -State $script:s -WorkerId 'T-2003' -Ticket 'T-2003' -Kind 'ticket' -Repo 'acme-api' `
                       -Worktree 'C:\repo' -Branch 'b' -Brief 'f' -InCheckout -SettingsRecord 'r'
        $null = New-Transcript $script:Root 'C:\repo' $script:IdA @((New-Line $script:IdA))
        $r = Get-WorkerResumeSession -State $script:s -WorkerId 'T-2003' -ProjectsRoot $script:Root
        $r.resume | Should -BeFalse
        $r.detail | Should -BeLike '*own checkout*'
    }
}

Describe 'Set-CrewStage' {
    BeforeEach {
        $script:s = New-CrewState
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
    }

    It 'sets a valid stage' {
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'ready'
        $script:s.workers['a1'].stage | Should -Be 'ready'
    }

    It 'sets landed true when the stage becomes landed' {
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'landed'
        $script:s.workers['a1'].landed | Should -BeTrue
    }

    It 'sets paused, the stage a worker stopped with its copy kept is left at' {
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'paused'
        $script:s.workers['a1'].stage | Should -Be 'paused'
        $script:s.workers['a1'].landed | Should -BeFalse
    }

    # A review-only job or a read-only investigation delivers a report and lands nothing, so the
    # landed flag would claim a merge that never happened.
    It 'sets reported, and never sets the landed flag for it' {
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'reported'
        $script:s.workers['a1'].stage  | Should -Be 'reported'
        $script:s.workers['a1'].landed | Should -BeFalse
    }

    It 'rejects an invalid stage' {
        { Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'sideways' } | Should -Throw '*stage*'
    }

    It 'rejects an unknown worker id' {
        { Set-CrewStage -State $script:s -WorkerId 'nope' -Stage 'ready' } | Should -Throw '*not found*'
    }
}

Describe 'Test-CrewStageOver' {
    It 'counts <stage> as over' -ForEach @(
        @{ stage = 'landed' }, @{ stage = 'failed' }, @{ stage = 'reported' }
    ) {
        Test-CrewStageOver -Stage $stage | Should -BeTrue
    }

    It 'counts <stage> as not over' -ForEach @(
        @{ stage = 'dispatched' }, @{ stage = 'implementing' }, @{ stage = 'gating' },
        @{ stage = 'ready' }, @{ stage = 'paused' }
    ) {
        Test-CrewStageOver -Stage $stage | Should -BeFalse
    }

    # A record with no stage, or one this module never wrote, is listed rather than hidden.
    It 'counts a missing or unknown stage as not over' {
        Test-CrewStageOver -Stage ''        | Should -BeFalse
        Test-CrewStageOver -Stage $null     | Should -BeFalse
        Test-CrewStageOver -Stage 'sideways' | Should -BeFalse
    }
}

# waiting_on records which tasks-axi hold a worker parked on. Null means no park has been recorded
# on this record - never that there is nothing to answer, since only a Hand who has read the report
# ever writes it; a key means it did, and whether that decision is still outstanding is the hold's
# own state in the queue, which this module does not read.
# It is deliberately not a stage: the stages are a lifecycle a
# worker moves along, while waiting is a condition that can happen at any of them and resolves back
# to the one the worker was already at.
Describe 'waiting_on points at a hold and is never a stage' {
    BeforeEach {
        $script:s = New-CrewState
        Add-CrewWorker -State $script:s -WorkerId 'a1' -Ticket 'x' -Kind 'adhoc' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
    }

    It 'is null on a freshly dispatched worker' {
        $script:s.workers['a1'].waiting_on | Should -BeNullOrEmpty
    }

    It 'names the hold once the worker parks' {
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-shorter-hero-copy'
        $script:s.workers['a1'].waiting_on | Should -Be 'T-1001-shorter-hero-copy'
    }

    # The module offers no way back to null, and that is the invariant the route rests on. A worker
    # that parked, was answered and carried on must not read the same as one that never parked: the
    # first is a finished delivery and the second has a question nobody has registered yet, and a
    # single null for both either loses the question or refuses delivered work and re-asks it.
    It 'exposes no verb that puts the field back to null' {
        $verbs = @((Get-Module Crew).ExportedFunctions.Keys)
        $verbs | Should -Contain 'Set-CrewWaitingOn'
        $verbs | Should -Not -Contain 'Clear-CrewWaitingOn' -Because 'a cleared pointer is a null with two opposite meanings'
        @($verbs | Where-Object { $_ -like '*WaitingOn' }) |
            Should -HaveCount 1 -Because 'one writer, and no second way to move this field'
    }

    It 'keeps naming the hold after the decision it names has been answered' {
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-shorter-hero-copy'
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'gating'
        $script:s.workers['a1'].waiting_on |
            Should -Be 'T-1001-shorter-hero-copy' -Because 'the hold records the answer, so the pointer has nothing to give up'
    }

    # A second parking is the same field with a new key, not a second slot and not a history.
    # There is one worker, waiting on one decision, and nothing to enumerate.
    It 'a second parking replaces the key rather than adding to it' {
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-shorter-hero-copy'
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-drop-the-banner'
        $script:s.workers['a1'].waiting_on | Should -Be 'T-1001-drop-the-banner'
    }

    It 'leaves the stage where it was, because waiting is not a lifecycle position' {
        Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'implementing'
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-shorter-hero-copy'
        $script:s.workers['a1'].stage | Should -Be 'implementing'
    }

    It 'is not a stage Set-CrewStage will accept' {
        { Set-CrewStage -State $script:s -WorkerId 'a1' -Stage 'waiting' } | Should -Throw '*stage*'
    }

    # tasks-axi ids have no spaces, so a key that could never name a hold is refused where it is
    # written rather than stored and found to match nothing a session later.
    It 'refuses a key that could not be a tasks-axi id' {
        { Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'shorter hero copy' } |
            Should -Throw '*hold key*'
    }

    # A key pasted in, or built from a here-string, arrives with the newline still on it. .NET's
    # `$` matches immediately before a single trailing newline, so an `^...$` guard accepts that
    # key and stores it - and it then matches no hold, which is the failure this guard exists to
    # prevent. Whitespace anywhere else is refused for the same reason.
    It 'refuses a key carrying trailing whitespace, which no hold was filed under' {
        foreach ($k in @("T-1001-hero-copy`n", "T-1001-hero-copy`r`n", "T-1001-hero-copy ", " T-1001-hero-copy")) {
            { Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey $k } |
                Should -Throw '*hold key*' -Because 'a key with whitespace on it names no hold'
        }
        $script:s.workers['a1'].waiting_on |
            Should -BeNullOrEmpty -Because 'a key with whitespace on it names no hold'
    }

    # tasks-axi's own validator requires the first character to be a letter or a digit - ID_CHARS is
    # `[A-Za-z0-9][A-Za-z0-9._-]*`. A work id that lost its leading character arrives as
    # '-1001-hero-copy', which the tool can never resolve, so the guard must refuse it here rather
    # than store a pointer that matches nothing and cannot be torn down without hand repair.
    It 'refuses a key whose first character is punctuation, which no hold can exist under' {
        foreach ($k in @('-1001-hero-copy', '.1001-hero-copy', '_1001-hero-copy')) {
            { Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey $k } |
                Should -Throw '*hold key*' -Because 'tasks-axi ids start with a letter or a digit'
        }
        $script:s.workers['a1'].waiting_on |
            Should -BeNullOrEmpty -Because 'a refused key must not have been stored on the way past'
    }

    It 'still saves a key that starts with a letter and one that starts with a digit' {
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-hero-copy'
        $script:s.workers['a1'].waiting_on | Should -Be 'T-1001-hero-copy'
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey '1001-hero-copy'
        $script:s.workers['a1'].waiting_on | Should -Be '1001-hero-copy'
    }

    It 'refuses an unknown worker' {
        { Set-CrewWaitingOn -State $script:s -WorkerId 'nope' -HoldKey 'k' } | Should -Throw '*not found*'
    }

    It 'survives a save and reload, which is the point of storing it at all' {
        $p = Join-Path $TestDrive 'crew-waiting.json'
        Set-CrewWaitingOn -State $script:s -WorkerId 'a1' -HoldKey 'T-1001-shorter-hero-copy'
        Save-CrewState -State $script:s -Path $p
        (Import-CrewState -Path $p).workers['a1'].waiting_on | Should -Be 'T-1001-shorter-hero-copy'
    }

    # Absent and null must be the same thing on the way in. A record written before the field
    # existed would otherwise be a third case, and a third case is exactly what this field was
    # added to stop anyone having to enumerate.
    It 'reads a record written without the field as null rather than as absent' {
        $p = Join-Path $TestDrive 'crew-legacy.json'
        @{ workers = @{ old = @{ ticket = 'x'; stage = 'implementing' } } } |
            ConvertTo-Json -Depth 10 | Set-Content -Path $p -Encoding utf8

        $r = Import-CrewState -Path $p
        $r.workers['old'].ContainsKey('waiting_on') | Should -BeTrue
        $r.workers['old'].waiting_on | Should -BeNullOrEmpty
    }
}

Describe 'Get-CrewByStage' {
    It 'returns only workers in that stage, each carrying its id' {
        $s = New-CrewState
        Add-CrewWorker -State $s -WorkerId 'a1' -Ticket '1' -Kind 'ticket' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        Add-CrewWorker -State $s -WorkerId 'a2' -Ticket '2' -Kind 'ticket' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
        Set-CrewStage -State $s -WorkerId 'a2' -Stage 'ready'
        $r = Get-CrewByStage -State $s -Stage 'ready'
        $r.Count | Should -Be 1
        $r[0].id | Should -Be 'a2'
    }

    It 'returns an empty array when nothing matches' {
        $s = New-CrewState
        (Get-CrewByStage -State $s -Stage 'ready').Count | Should -Be 0
    }

    # Statute's collection-return rule: the list itself on assignment, at every size.
    It 'returns a list of <n> on assignment, never a bare hashtable or nothing' -TestCases @(
        @{ n = 0 }, @{ n = 1 }, @{ n = 3 }
    ) {
        $s = New-CrewState
        for ($i = 1; $i -le $n; $i++) {
            Add-CrewWorker -State $s -WorkerId "a$i" -Ticket "$i" -Kind 'ticket' -Repo 'r' -Worktree 'w' -Branch 'b' -Brief 'f'
            Set-CrewStage -State $s -WorkerId "a$i" -Stage 'ready'
        }
        $r = Get-CrewByStage -State $s -Stage 'ready'
        $r -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $r.Count | Should -Be $n
    }
}

Describe 'Save and Import round-trip' {
    It 'preserves every field' {
        $p = Join-Path $TestDrive 'crew.json'
        $s = New-CrewState
        Add-CrewWorker -State $s -WorkerId '94e2db21' -Ticket 'T-1001' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'C:/wt/T-1001' -Branch 'worktree-T-1001' -Brief 'data/T-1001/brief.md'
        Set-CrewStage -State $s -WorkerId '94e2db21' -Stage 'ready'
        Save-CrewState -State $s -Path $p

        $r = Import-CrewState -Path $p
        $r.workers['94e2db21'].ticket   | Should -Be 'T-1001'
        $r.workers['94e2db21'].stage    | Should -Be 'ready'
        $r.workers['94e2db21'].worktree | Should -Be 'C:/wt/T-1001'
    }

    It 'returns an empty state when the file does not exist' {
        (Import-CrewState -Path (Join-Path $TestDrive 'missing.json')).workers.Count | Should -Be 0
    }
}

# A `fief` session's warm worker makes a run of fixes on one branch, so one record carries every id
# riding that branch, in order - the source for the commit and pull request titles. Every other
# record keeps the one-ticket shape it always had, untouched on the way in and on the way out.
Describe 'a session worker carries several items, and nothing else changes shape' {
    BeforeAll {
        function Add-SessionWorker {
            param([Parameter(Mandatory)][hashtable]$State, [switch]$InCheckout)
            $extra = @{}
            if ($InCheckout) {
                $extra = @{ InCheckout = $true
                            SettingsRecord = 'D:\data\acme-api-session\checkout-settings.json' }
            }
            Add-CrewWorker -State $State -WorkerId 'acme-api-session' -Ticket 'T-1001' -Kind 'ticket' `
                           -Repo 'acme-api' -Worktree 'C:/repos/acme-api' -Branch 'feature-x' `
                           -Brief 'data/acme-api-session/brief.md' -Session @extra
        }
    }

    BeforeEach { $script:s = New-CrewState }

    It 'adds no new key to an ordinary record' {
        Add-CrewWorker -State $script:s -WorkerId 'T-1001' -Ticket 'T-1001' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'w' -Branch 'worktree-T-1001' -Brief 'f'
        @($script:s.workers['T-1001'].Keys | Sort-Object) |
            Should -Be @('base', 'branch', 'brief', 'dispatched_at', 'kind', 'landed', 'repo', 'stage',
                         'ticket', 'waiting_on', 'worktree')
    }

    It 'records the pane dispatch created when it is given, so cleanup can close it after an exit' {
        Add-CrewWorker -State $script:s -WorkerId 'T-1002' -Ticket 'T-1002' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'w' -Branch 'worktree-T-1002' -Brief 'f' -PaneId 'w1:p1'
        $script:s.workers['T-1002'].pane_id | Should -Be 'w1:p1'
    }

    It 'records that cleanup finished beside the stage, leaving the stage where it was' {
        Add-CrewWorker -State $script:s -WorkerId 'T-1003' -Ticket 'T-1003' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'w' -Branch 'worktree-T-1003' -Brief 'f'
        Set-CrewStage -State $script:s -WorkerId 'T-1003' -Stage 'ready'
        Set-CrewTornDown -State $script:s -WorkerId 'T-1003'
        $script:s.workers['T-1003'].torn_down_at | Should -Not -BeNullOrEmpty
        $script:s.workers['T-1003'].stage | Should -Be 'ready'
        { Set-CrewTornDown -State $script:s -WorkerId 'nobody' } | Should -Throw '*not found*'
    }

    It 'reads an ordinary record as its one ticket' {
        Add-CrewWorker -State $script:s -WorkerId 'T-1001' -Ticket 'T-1001' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'w' -Branch 'worktree-T-1001' -Brief 'f'
        $items = Get-CrewItems -State $script:s -WorkerId 'T-1001'
        $items.Count   | Should -Be 1
        $items[0].id   | Should -Be 'T-1001'
        $items[0].kind | Should -Be 'ticket'
    }

    # Statute's collection-return rule. An empty list is refused by name, so 0 is a throw, below.
    It 'returns the items as a list on assignment, for one item and for several' {
        Add-SessionWorker -State $script:s
        $one = Get-CrewItems -State $script:s -WorkerId 'acme-api-session'
        $one -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $one.Count | Should -Be 1
        Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'fix-header' -Kind 'adhoc'
        Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'T-1003' -Kind 'ticket'
        $many = Get-CrewItems -State $script:s -WorkerId 'acme-api-session'
        $many -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $many.Count | Should -Be 3
    }

    It 'starts a session worker with its first ticket as the first item' {
        Add-SessionWorker -State $script:s
        $script:s.workers['acme-api-session'].ticket | Should -Be 'T-1001'
        (Get-CrewItems -State $script:s -WorkerId 'acme-api-session').id | Should -Be @('T-1001')
    }

    It 're-records a relaunched worker without losing its items or the hold it parked on' {
        Add-SessionWorker -State $script:s -InCheckout
        Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'fix-header' -Kind 'adhoc'
        Set-CrewWaitingOn -State $script:s -WorkerId 'acme-api-session' -HoldKey 'T-1001-copy'
        Set-CrewStage -State $script:s -WorkerId 'acme-api-session' -Stage 'implementing'
        Set-CrewRelaunch -State $script:s -WorkerId 'acme-api-session' -Worktree 'C:/repos/acme-api' `
            -Branch 'feature-x' -Base 'origin/main' -SettingsRecord 'D:\data\acme-api-session\checkout-settings-2.json'
        $rec = $script:s.workers['acme-api-session']
        (Get-CrewItems -State $script:s -WorkerId 'acme-api-session').id | Should -Be @('T-1001', 'fix-header')
        $rec.waiting_on      | Should -Be 'T-1001-copy'
        $rec.base            | Should -Be 'origin/main'
        $rec.stage           | Should -Be 'dispatched'
        $rec.settings_record | Should -Be 'D:\data\acme-api-session\checkout-settings-2.json'
    }

    It 'refuses a relaunch of a checkout worker with no new settings record, or of an unknown id' {
        Add-SessionWorker -State $script:s -InCheckout
        { Set-CrewRelaunch -State $script:s -WorkerId 'acme-api-session' -Worktree 'w' -Branch 'feature-x' `
              -Base 'main' } | Should -Throw '*needs -SettingsRecord*'
        { Set-CrewRelaunch -State $script:s -WorkerId 'T-9999' -Worktree 'w' -Branch 'b' -Base 'main' } |
            Should -Throw '*not found*'
    }

    It 'refuses a session started on an id that is not slug-shaped, and records nothing' {
        { Add-CrewWorker -State $script:s -WorkerId 'acme-api-session' -Ticket 'AB#1234' -Kind 'ticket' `
                         -Repo 'acme-api' -Worktree 'w' -Branch 'feature-x' -Brief 'f' -Session } |
            Should -Throw '*slug-shaped*'
        $script:s.workers.ContainsKey('acme-api-session') | Should -BeFalse
    }

    It 'appends items in the order they joined the branch, and keeps that order through a save' {
        Add-SessionWorker -State $script:s
        Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'fix-header' -Kind 'adhoc'
        Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'T-1003' -Kind 'ticket'
        $p = Join-Path $TestDrive 'session-crew.json'
        Save-CrewState -State $script:s -Path $p
        $r = Import-CrewState -Path $p
        $items = Get-CrewItems -State $r -WorkerId 'acme-api-session'
        $items.id   | Should -Be @('T-1001', 'fix-header', 'T-1003')
        $items.kind | Should -Be @('ticket', 'adhoc', 'ticket')
    }

    It 'survives a save with a single item, which JSON could otherwise unwrap' {
        Add-SessionWorker -State $script:s
        $p = Join-Path $TestDrive 'session-one.json'
        Save-CrewState -State $script:s -Path $p
        $r = Import-CrewState -Path $p
        Add-CrewItem -State $r -WorkerId 'acme-api-session' -Item 'T-1002' -Kind 'ticket'
        (Get-CrewItems -State $r -WorkerId 'acme-api-session').id | Should -Be @('T-1001', 'T-1002')
    }

    It 'refuses an item joining a worker that is not a session worker' {
        Add-CrewWorker -State $script:s -WorkerId 'T-1001' -Ticket 'T-1001' -Kind 'ticket' `
                       -Repo 'acme-web' -Worktree 'w' -Branch 'worktree-T-1001' -Brief 'f'
        { Add-CrewItem -State $script:s -WorkerId 'T-1001' -Item 'T-1002' -Kind 'ticket' } |
            Should -Throw '*not a session worker*'
        $script:s.workers['T-1001'].ContainsKey('items') | Should -BeFalse
    }

    It 'refuses an id already on the branch' {
        Add-SessionWorker -State $script:s
        { Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'T-1001' -Kind 'ticket' } |
            Should -Throw '*already on*'
    }

    It 'refuses an item id that is not slug-shaped, and a kind it does not know' {
        Add-SessionWorker -State $script:s
        { Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'two words' -Kind 'ticket' } |
            Should -Throw '*Invalid item id*'
        { Add-CrewItem -State $script:s -WorkerId 'acme-api-session' -Item 'T-1002' -Kind 'story' } |
            Should -Throw '*Invalid kind*'
    }

    It 'refuses an item list it cannot read, by name, rather than guessing at one' {
        Add-SessionWorker -State $script:s
        $script:s.workers['acme-api-session'].items = @(@{ name = 'T-1001' })
        { Get-CrewItems -State $script:s -WorkerId 'acme-api-session' } | Should -Throw '*cannot be read*'
        $script:s.workers['acme-api-session'].items = @()
        { Get-CrewItems -State $script:s -WorkerId 'acme-api-session' } | Should -Throw '*empty item list*'
    }

    It 'records a checkout worker with the permission record its cleanup needs' {
        Add-SessionWorker -State $script:s -InCheckout
        $rec = $script:s.workers['acme-api-session']
        $rec.checkout        | Should -BeTrue
        $rec.settings_record | Should -Be 'D:\data\acme-api-session\checkout-settings.json'
    }

    It 'refuses a checkout worker with no record, because cleanup could not restore the file' {
        { Add-CrewWorker -State $script:s -WorkerId 'x' -Ticket 'T-1001' -Kind 'ticket' -Repo 'r' `
                         -Worktree 'w' -Branch 'feature-x' -Brief 'f' -InCheckout } |
            Should -Throw '*needs -SettingsRecord*'
        { Add-CrewWorker -State $script:s -WorkerId 'y' -Ticket 'T-1001' -Kind 'ticket' -Repo 'r' `
                         -Worktree 'w' -Branch 'feature-x' -Brief 'f' -SettingsRecord 'D:\x.json' } |
            Should -Throw '*pass -InCheckout*'
    }
}

# ---------------------------------------------------------------------------------------------
# Stale records and the archive. Crew.psm1's header owns the rule; these drive it through
# Get-CrewStale and Move-CrewToArchive against a crew.json under TestDrive, never the live one.
# ---------------------------------------------------------------------------------------------
Describe 'Get-CrewStale and Move-CrewToArchive' {
    BeforeAll {
        # A liveness answer in Get-HerdrLiveness's shape: none, live naming the given agents, or
        # unknown with its evidence.
        function New-Liveness {
            param([string]$State = 'none', [string[]]$Live = @())
            [pscustomobject]@{
                state    = $State
                workers  = @($Live | ForEach-Object { [pscustomobject]@{ name = $_ } })
                read     = if ($State -eq 'unknown') { 'agents' } else { '' }
                evidence = if ($State -eq 'unknown') { 'agent list failed in the fake' } else { '' }
            }
        }

        # One record, as Add-CrewWorker would write it, aged -Days and optionally given the fields
        # that decide its class.
        function Add-Record {
            param(
                [Parameter(Mandatory)][hashtable]$Workers, [Parameter(Mandatory)][string]$Id,
                [string]$Stage = 'dispatched', [double]$Days = 30, [string]$Worktree = '',
                [switch]$TornDown, [switch]$Checkout, [string]$WaitingOn = '', [string]$DispatchedAt
            )
            $at = if ($PSBoundParameters.ContainsKey('DispatchedAt')) { $DispatchedAt }
                  else { (Get-Date).ToUniversalTime().AddDays(-$Days).ToString('o') }
            $rec = @{ ticket = $Id; kind = 'adhoc'; repo = 'acme-web'; worktree = $Worktree; branch = "worktree-$Id"
                      base = 'origin/dev'; brief = "data/$Id/brief.md"; stage = $Stage; dispatched_at = $at
                      landed = $false; waiting_on = $null }
            if ($TornDown)  { $rec.torn_down_at = (Get-Date).ToUniversalTime().AddDays(-$Days + 1).ToString('o') }
            if ($Checkout)  { $rec.checkout = $true; $rec.settings_record = 'D:\x.json' }
            if ($WaitingOn) { $rec.waiting_on = $WaitingOn }
            $Workers[$Id] = $rec
        }

        function New-CrewFile {
            param([Parameter(Mandatory)][hashtable]$Workers, [string]$Name = ([guid]::NewGuid().ToString('n')))
            $root = Join-Path $TestDrive $Name
            New-Item -ItemType Directory -Force -Path (Join-Path $root 'state'), (Join-Path $root 'data') | Out-Null
            $path = Join-Path $root 'state\crew.json'
            @{ workers = $Workers } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
            [pscustomobject]@{ Root = $root; State = $path; Data = (Join-Path $root 'data')
                               Archive = (Join-Path $root 'state\crew-archive.json') }
        }
    }

    Context 'which records are stale, and their class' {
        BeforeAll {
            $script:Copy = Join-Path $TestDrive 'a-copy-still-on-disk'
            New-Item -ItemType Directory -Force -Path $script:Copy | Out-Null
            $w = @{}
            Add-Record $w 'gone-copy'      -Worktree (Join-Path $TestDrive 'no-such-copy')
            Add-Record $w 'cleaned-up'     -Worktree $script:Copy -TornDown
            Add-Record $w 'kept-copy'      -Worktree $script:Copy
            Add-Record $w 'parked'         -Worktree (Join-Path $TestDrive 'no-such-copy') -WaitingOn 'acme-a-decision'
            Add-Record $w 'checkout-open'  -Worktree $script:Copy -Checkout
            Add-Record $w 'checkout-done'  -Worktree $script:Copy -Checkout -TornDown
            Add-Record $w 'no-path'        -Stage 'ready'
            Add-Record $w 'recent'         -Days 2
            Add-Record $w 'landed-old'     -Stage 'landed'
            Add-Record $w 'reported-old'   -Stage 'reported'
            Add-Record $w 'live-old'       -Stage 'gating'
            Add-Record $w 'no-date'        -DispatchedAt 'not a time'
            $script:F = New-CrewFile $w 'classes'
            New-Item -ItemType Directory -Force -Path (Join-Path $script:F.Data 'gone-copy') | Out-Null
            Set-Content -LiteralPath (Join-Path $script:F.Data 'gone-copy\report.md') -Value 'x' -Encoding utf8
            $script:Stale = Get-CrewStale -StatePath $script:F.State -DataPath $script:F.Data `
                                          -Liveness (New-Liveness 'live' @('live-old'))
            $script:ById = @{}
            foreach ($s in $script:Stale) { $script:ById[$s.id] = $s }
        }

        It 'names every unfinished, not-live record over a week old and nothing else' {
            @($script:ById.Keys | Sort-Object) | Should -Be @('checkout-done', 'checkout-open', 'cleaned-up',
                'gone-copy', 'kept-copy', 'no-path', 'parked')
        }

        It 'classes <id> as <class>' -TestCases @(
            @{ id = 'gone-copy';     class = 'auto'; why = 'copy already gone from disk' }
            @{ id = 'cleaned-up';    class = 'auto'; why = 'cleanup recorded' }
            @{ id = 'checkout-done'; class = 'auto'; why = 'cleanup recorded' }
            @{ id = 'kept-copy';     class = 'ask';  why = 'copy still on disk' }
            @{ id = 'checkout-open'; class = 'ask';  why = 'checkout worker with no cleanup recorded' }
            @{ id = 'no-path';       class = 'ask';  why = 'copy path could not be read' }
            @{ id = 'parked';        class = 'ask';  why = 'parked on decision acme-a-decision - read its hold in the queue first' }
        ) {
            $script:ById[$id].class | Should -Be $class
            $script:ById[$id].why   | Should -Be $why
        }

        It 'carries its evidence on each record' {
            $g = $script:ById['gone-copy']
            $g.copyOnDisk | Should -BeFalse
            $g.hasReport  | Should -BeTrue
            $g.tornDown   | Should -BeFalse
            $g.ageDays    | Should -BeGreaterOrEqual 29
            $script:ById['kept-copy'].copyOnDisk     | Should -BeTrue
            $script:ById['kept-copy'].hasReport      | Should -BeFalse
            $script:ById['checkout-open'].copyOnDisk | Should -BeNullOrEmpty -Because 'a checkout is not a copy'
            $script:ById['parked'].waitingOn         | Should -Be 'acme-a-decision'
        }

        It 'writes nothing' {
            Test-Path -LiteralPath $script:F.Archive | Should -BeFalse
            (Import-CrewState -Path $script:F.State).workers.Count | Should -Be 12
        }
    }

    It 'throws naming the read when liveness is unknown, and never answers an empty list' {
        $w = @{}; Add-Record $w 'old'
        $f = New-CrewFile $w
        { Get-CrewStale -StatePath $f.State -DataPath $f.Data -Liveness (New-Liveness 'unknown') } |
            Should -Throw '*could not be read, so no record is called stale - agent list failed in the fake*'
    }

    It 'reads herdr itself when no liveness is passed' {
        Mock -ModuleName Crew Get-HerdrLiveness { New-Liveness 'unknown' }
        $w = @{}; Add-Record $w 'old'
        $f = New-CrewFile $w
        { Get-CrewStale -StatePath $f.State -DataPath $f.Data } | Should -Throw '*agent list failed in the fake*'
        Should -Invoke -ModuleName Crew Get-HerdrLiveness -Times 1 -Exactly
    }

    It 'reads the installation''s own crew.json and data when no paths are passed' {
        $w = @{}; Add-Record $w 'old' -Worktree (Join-Path $TestDrive 'nowhere')
        $f = New-CrewFile $w 'default-home'
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $f.Root
            $s = Get-CrewStale -Liveness (New-Liveness)
            $s.Count | Should -Be 1
            $s[0].id | Should -Be 'old'
            $r = Move-CrewToArchive -WorkerId 'old' -Reason 'copy gone' -Liveness (New-Liveness)
            $r.archivePath | Should -Be $f.Archive
            Get-CrewArchivePath | Should -Be $f.Archive
            @((Import-CrewArchive).workers.Values | Where-Object { $_.id -eq 'old' }).Count | Should -Be 1
        } finally {
            if ($null -eq $saved) { Remove-Item Env:\KINGSHAND_HOME -ErrorAction SilentlyContinue } else { $env:KINGSHAND_HOME = $saved }
        }
    }

    It 'returns one list at <count> stale records' -TestCases @(@{ count = 0 }, @{ count = 1 }, @{ count = 3 }) {
        $w = @{}
        for ($i = 0; $i -lt $count; $i++) { Add-Record $w "old-$i" }
        Add-Record $w 'fresh' -Days 1
        $f = New-CrewFile $w
        $x = Get-CrewStale -StatePath $f.State -DataPath $f.Data -Liveness (New-Liveness)
        $x -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $x.Count | Should -Be $count
    }

    Context 'moving a record' {
        It 'moves one record into the archive with its reason and date, and out of crew.json' {
            $w = @{}; Add-Record $w 'old'; Add-Record $w 'other'
            $f = New-CrewFile $w
            $r = Move-CrewToArchive -WorkerId 'old' -Reason 'cleanup recorded' -StatePath $f.State -Liveness (New-Liveness)
            $r.id | Should -Be 'old'
            $r.archivePath | Should -Be $f.Archive
            $r.key | Should -Be "old@$($r.archivedAt)"

            $live = Import-CrewState -Path $f.State
            $live.workers.ContainsKey('old')   | Should -BeFalse
            $live.workers.ContainsKey('other') | Should -BeTrue
            $a = Import-CrewArchive -ArchivePath $f.Archive
            @($a.workers.Keys) | Should -Be @("old@$($r.archivedAt)")
            $e = @($a.workers.Values | Where-Object { $_.id -eq 'old' })
            $e.Count | Should -Be 1
            $e[0].archive_reason | Should -Be 'cleanup recorded'
            $e[0].ticket         | Should -Be 'old' -Because 'the record moves whole'
            # ConvertFrom-Json reads an ISO stamp back as a DateTime, so the read-back is that type.
            $e[0].archived_at | Should -BeOfType [datetime]
            $r.archivedAt | Should -Match '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d'
        }

        It 'adds to an archive it already wrote, keeping what is there' {
            $w = @{}; Add-Record $w 'one'; Add-Record $w 'two'
            $f = New-CrewFile $w
            $null = Move-CrewToArchive -WorkerId 'one' -Reason 'r1' -StatePath $f.State -Liveness (New-Liveness)
            $null = Move-CrewToArchive -WorkerId 'two' -Reason 'r2' -StatePath $f.State -Liveness (New-Liveness)
            @((Import-CrewArchive -ArchivePath $f.Archive).workers.Values | ForEach-Object { $_.id } | Sort-Object) |
                Should -Be @('one', 'two')
            (Import-CrewState -Path $f.State).workers.Count | Should -Be 0
        }

        It 'refuses the same record already in the archive, and changes neither file' {
            $at = (Get-Date).ToUniversalTime().AddDays(-30).ToString('o')
            $w = @{}; Add-Record $w 'old' -DispatchedAt $at
            $f = New-CrewFile $w
            $null = Move-CrewToArchive -WorkerId 'old' -Reason 'first' -StatePath $f.State -Liveness (New-Liveness)
            # The same record back in crew.json - a move that stopped after writing the archive.
            $w2 = @{}; Add-Record $w2 'old' -DispatchedAt $at
            @{ workers = $w2 } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $f.State -Encoding utf8
            $stateBefore   = Get-Content -LiteralPath $f.State -Raw
            $archiveBefore = Get-Content -LiteralPath $f.Archive -Raw
            { Move-CrewToArchive -WorkerId 'old' -Reason 'second' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*already in the archive*earlier move stopped*'
            Get-Content -LiteralPath $f.State -Raw   | Should -Be $stateBefore
            Get-Content -LiteralPath $f.Archive -Raw | Should -Be $archiveBefore
        }

        It 'archives a re-dispatched id alongside its earlier entry' {
            $w = @{}; Add-Record $w 'T-1001' -Days 40
            $f = New-CrewFile $w
            $first = Move-CrewToArchive -WorkerId 'T-1001' -Reason 'first' -StatePath $f.State -Liveness (New-Liveness)
            # The ticket picked back up and abandoned again: a new record under the same id.
            $w2 = @{}; Add-Record $w2 'T-1001' -Days 20
            @{ workers = $w2 } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $f.State -Encoding utf8
            $second = Move-CrewToArchive -WorkerId 'T-1001' -Reason 'second' -StatePath $f.State -Liveness (New-Liveness)
            $second.key | Should -Not -Be $first.key
            $a = Import-CrewArchive -ArchivePath $f.Archive
            $e = @($a.workers.Values | Where-Object { $_.id -eq 'T-1001' })
            $e.Count | Should -Be 2
            @($e | ForEach-Object { $_.archive_reason } | Sort-Object) | Should -Be @('first', 'second')
            (Import-CrewState -Path $f.State).workers.ContainsKey('T-1001') | Should -BeFalse
        }

        It 'refuses an archive entry with no id, and changes nothing' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            @{ kind = 'kingshand-crew-archive'; workers = @{ 'gone@2026-01-01T00:00:00.0000000Z' = @{ ticket = 'gone' } } } |
                ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $f.Archive -Encoding utf8
            $stateBefore   = Get-Content -LiteralPath $f.State -Raw
            $archiveBefore = Get-Content -LiteralPath $f.Archive -Raw
            { Import-CrewArchive -ArchivePath $f.Archive } | Should -Throw "*'gone@2026-01-01T00:00:00.0000000Z'*own id*"
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*own id*'
            Get-Content -LiteralPath $f.State -Raw   | Should -Be $stateBefore
            Get-Content -LiteralPath $f.Archive -Raw | Should -Be $archiveBefore
        }

        It 'refuses an id that reads live' {
            $w = @{}; Add-Record $w 'busy-one'
            $f = New-CrewFile $w
            { Move-CrewToArchive -WorkerId 'busy-one' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness 'live' @('busy-one')) } |
                Should -Throw '*reads live*'
            (Import-CrewState -Path $f.State).workers.ContainsKey('busy-one') | Should -BeTrue
            Test-Path -LiteralPath $f.Archive | Should -BeFalse
        }

        It 'refuses any move while liveness cannot be read' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness 'unknown') } |
                Should -Throw "*so worker 'old' was not moved - agent list failed in the fake*"
            Test-Path -LiteralPath $f.Archive | Should -BeFalse
        }

        It 'refuses an id Get-CrewStale does not list, and changes neither file' {
            $w = @{}; Add-Record $w 'recent' -Days 1 -Stage 'ready'; Add-Record $w 'done-old' -Stage 'landed'
            $f = New-CrewFile $w
            foreach ($id in 'recent', 'done-old') {
                { Move-CrewToArchive -WorkerId $id -Reason 'r' -StatePath $f.State -Liveness (New-Liveness) } |
                    Should -Throw '*is not stale by Get-CrewStale*'
            }
            $state = Import-CrewState -Path $f.State
            $state.workers.ContainsKey('recent')   | Should -BeTrue
            $state.workers.ContainsKey('done-old') | Should -BeTrue
            Test-Path -LiteralPath $f.Archive | Should -BeFalse
        }

        It 'reads herdr itself when no liveness is passed, and refuses on what it reads' {
            Mock -ModuleName Crew Get-HerdrLiveness { New-Liveness 'live' @('old') }
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State } | Should -Throw '*reads live*'
            Should -Invoke -ModuleName Crew Get-HerdrLiveness -Times 1 -Exactly
        }

        It 'refuses an id crew.json does not hold, and a move with no reason' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            { Move-CrewToArchive -WorkerId 'nobody' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw "*'nobody' is not in*"
            { Move-CrewToArchive -WorkerId 'old' -Reason '  ' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*needs a reason*'
        }

        It 'refuses to write over a file at the archive path it did not write' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            Set-Content -LiteralPath $f.Archive -Value '{"somebody":"else"}' -Encoding utf8
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*not a crew archive this module wrote*'
            Get-Content -LiteralPath $f.Archive -Raw | Should -Match 'somebody'
            (Import-CrewState -Path $f.State).workers.ContainsKey('old') | Should -BeTrue
        }

        It 'refuses an archive that will not parse, rather than reading it as empty' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            Set-Content -LiteralPath $f.Archive -Value 'not json {' -Encoding utf8
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*could not be read as JSON*'
            { Import-CrewArchive -ArchivePath $f.Archive } | Should -Throw '*not read as empty*'
        }

        It 'refuses an archive path that is crew.json itself' {
            $w = @{}; Add-Record $w 'old'
            $f = New-CrewFile $w
            { Move-CrewToArchive -WorkerId 'old' -Reason 'r' -StatePath $f.State -ArchivePath $f.State -Liveness (New-Liveness) } |
                Should -Throw '*is crew.json itself*'
            (Import-CrewState -Path $f.State).workers.ContainsKey('old') | Should -BeTrue
        }

        It 'reads an absent archive as empty' {
            (Import-CrewArchive -ArchivePath (Join-Path $TestDrive 'never-written.json')).workers.Count | Should -Be 0
        }
    }
}
