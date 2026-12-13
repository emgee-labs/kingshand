#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\HandVerbs.psm1: each verb runs its sequence in the owning skill's order, stops at the first
# step that fails, and says which steps ran. Every underlying call is reached through the public
# verb with the call itself mocked - dispatch through a stand-in script, tasks-axi and git through
# the module's own boundaries, herdr, the cold review, the cleanup and the journal by name - so
# nothing here reaches a live worker, the live queue or the installation's own state. crew.json and
# the index are real files under the test drive.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Crew.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\HandVerbs.psm1" -Force

    # A fresh installation-shaped root: data\, state\, and one brief and report per id given.
    function New-Root {
        param([string[]]$Ids = @('w1'), [switch]$Away)
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $data = Join-Path $root 'data'
        foreach ($id in $Ids) {
            New-Item -ItemType Directory -Force -Path (Join-Path $data $id) | Out-Null
            Set-Content -LiteralPath (Join-Path $data $id 'brief.md') -Value "# $id - a task"
            Set-Content -LiteralPath (Join-Path $data $id 'report.md') -Value "# $id - findings"
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'state') | Out-Null
        $flag = Join-Path $root 'state' '.afk'
        if ($Away) { Set-Content -LiteralPath $flag -Value 'since: 2026-01-02T03:04:05Z' }
        [pscustomobject]@{
            root = $root; data = $data; state = (Join-Path $root 'state' 'crew.json'); flag = $flag
            repo = (Join-Path $root 'acme-api')
        }
    }

    function Add-Recorded {
        param($R, [string]$Id = 'w1', [string]$WaitingOn = '')
        $s = Import-CrewState -Path $R.state
        Add-CrewWorker -State $s -WorkerId $Id -Ticket $Id -Kind 'adhoc' -Repo 'acme-api' `
            -Worktree (Join-Path $R.repo ".claude\worktrees\$Id") -Branch "worktree-$Id" `
            -Brief (Join-Path $R.data $Id 'brief.md') -Base 'origin/dev' -PaneId 'p-old'
        if ($WaitingOn) { Set-CrewWaitingOn -State $s -WorkerId $Id -HoldKey $WaitingOn }
        Save-CrewState -State $s -Path $R.state
    }

    function Get-Rec { param($R, [string]$Id = 'w1') Get-CrewWorker -State (Import-CrewState -Path $R.state) -WorkerId $Id }

    # Dispatch's stand-in: records the arguments it was called with, warns once, and returns what
    # Dispatch-Worker.ps1 returns - or refuses with $global:HandStubRefuse.
    $script:Stub = Join-Path $TestDrive 'Dispatch-Stub.ps1'
    Set-Content -LiteralPath $script:Stub -Value @'
[CmdletBinding()]
param([string]$RepoPath, [string]$Name, [string]$BriefPath, [string[]]$ReadPath = @(), [string]$Base = '',
      [string]$DataPath = '')
$global:HandStubCalls.Add($PSBoundParameters)
if ($global:HandStubRefuse) { throw $global:HandStubRefuse }
if ($global:HandStubNothing) { return }
Write-Warning 'base resolved to origin/dev'
@{ id = $Name; worktree = "C:\copies\$Name"; branch = "worktree-$Name"; base = 'origin/dev'
   branchCut = $global:HandStubCut; readable = $true; startPrompt = 'taken'; paneId = 'p-9' }
'@

    # tasks-axi: every call is recorded; a verb named in $script:AxiFail fails as the tool would.
    function Set-Axi {
        param([string]$Fail = '')
        $script:AxiFail  = $Fail
        $script:AxiCalls = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName HandVerbs Invoke-HandTasksAxi {
            $script:AxiCalls.Add($Arguments -join ' | ')
            if ($Arguments[0] -eq $script:AxiFail) { throw "tasks-axi $($Arguments[0]) exited 1: VALIDATION_ERROR" }
            'ok'
        }
    }
}

Describe 'Start-RecordedWorker' {
    BeforeEach {
        $global:HandStubCalls  = [System.Collections.Generic.List[object]]::new()
        $global:HandStubRefuse = ''
        $global:HandStubCut    = $true
        $global:HandStubNothing = $false
        Set-Axi
        Mock -ModuleName HandVerbs Write-AwayJournalEntry { $script:Seen.journal = @{ Kind = $Kind; Worker = $Worker; Basis = $Basis; FlagPath = $FlagPath; Text = $Text } }
        $script:Seen = @{ journal = $null; review = $null }
    }
    AfterAll { Remove-Variable -Scope Global -Name HandStubCalls, HandStubRefuse, HandStubCut, HandStubNothing -ErrorAction SilentlyContinue }

    It 'indexes the brief, dispatches, records the pane, starts the item, and skips the journal with no away period' {
        $r = New-Root
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.ok | Should -BeTrue
        @($v.ran) | Should -Be @('index-brief', 'dispatch', 'record', 'backlog-start')
        @($v.skipped) | Should -Be @('journal: no away period is open')
        $v.startPrompt | Should -Be 'taken'
        $v.line | Should -BeLike 'DISPATCHED w1 on worktree-w1 from origin/dev*'
        $call = $global:HandStubCalls[0]
        $call.ContainsKey('ReadPath') | Should -BeFalse
        $call.ContainsKey('Base') | Should -BeFalse
        $rec = Get-Rec $r
        $rec.pane_id | Should -Be 'p-9'
        $rec.base | Should -Be 'origin/dev'
        $rec.repo | Should -Be $r.repo
        @($script:AxiCalls) | Should -Be @('start | w1')
        (Get-Content (Join-Path $r.data 'index.md') -Raw).Contains("brief.md`` - a task") | Should -BeTrue
        $script:Seen.journal | Should -BeNullOrEmpty
    }

    It 'passes -ReadPath and -Base through, keeps dispatch''s warnings, and journals where an away period is open' {
        $r = New-Root -Away
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'ticket' -Summary 'a task' `
                 -ReadPath 'C:\a.md', 'C:\b.md' -Base 'origin/epic' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.ok | Should -BeTrue
        @($v.ran)[-1] | Should -Be 'journal'
        @($global:HandStubCalls[0].ReadPath) | Should -Be @('C:\a.md', 'C:\b.md')
        $global:HandStubCalls[0].Base | Should -Be 'origin/epic'
        @($v.warnings) | Should -Contain 'base resolved to origin/dev'
        $script:Seen.journal.Kind | Should -Be 'dispatched'
        $script:Seen.journal.Worker | Should -Be 'w1'
        $script:Seen.journal.FlagPath | Should -Be $r.flag
    }

    It 'fails at dispatch with dispatch''s own refusal, and records and starts nothing' {
        $r = New-Root
        $global:HandStubRefuse = 'The usage window is held at its limit.'
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root -DispatchScript $script:Stub
        $v.ok | Should -BeFalse
        $v.failedAt | Should -Be 'dispatch'
        $v.error | Should -Be 'The usage window is held at its limit.'
        @($v.ran) | Should -Be @('index-brief')
        $v.line | Should -BeLike 'FAILED Start-RecordedWorker at dispatch - The usage window is held*Ran: index-brief.'
        Get-Rec $r | Should -BeNullOrEmpty
        $script:AxiCalls.Count | Should -Be 0
    }

    It 'fails at index-brief where there is no brief, before dispatch is called' {
        $r = New-Root -Ids @()
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root -DispatchScript $script:Stub
        $v.failedAt | Should -Be 'index-brief'
        $v.error | Should -BeLike '*no brief*'
        $v.line | Should -BeLike '*Ran: nothing.'
        $global:HandStubCalls.Count | Should -Be 0
    }

    It 're-records an id already recorded, keeping its base where dispatch cut no branch' {
        $r = New-Root
        Add-Recorded $r
        $s = Import-CrewState -Path $r.state
        (Get-CrewWorker -State $s -WorkerId 'w1').base = 'origin/old'
        Save-CrewState -State $s -Path $r.state
        $global:HandStubCut = $false
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.ok | Should -BeTrue
        $rec = Get-Rec $r
        $rec.base | Should -Be 'origin/old'
        $rec.pane_id | Should -Be 'p-9'
        $rec.worktree | Should -Be 'C:\copies\w1'
    }

    It 'fails at backlog-start with the tool''s words after the worker was recorded, and says so' {
        $r = New-Root
        Set-Axi -Fail 'start'
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.failedAt | Should -Be 'backlog-start'
        $v.error | Should -BeLike '*VALIDATION_ERROR*'
        @($v.ran) | Should -Be @('index-brief', 'dispatch', 'record')
        Get-Rec $r | Should -Not -BeNullOrEmpty
        $script:Seen.journal | Should -BeNullOrEmpty
    }

    It 'fails at journal by name where the away flag cannot be read, never reading it as no away period' {
        $r = New-Root
        Set-Content -LiteralPath $r.flag -Value 'no since line here'
        Mock -ModuleName HandVerbs Write-AwayJournalEntry { throw 'The away flag has no since: line.' }
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.failedAt | Should -Be 'journal'
        $v.error | Should -BeLike '*no since: line*'
        @($v.ran) | Should -Be @('index-brief', 'dispatch', 'record', 'backlog-start')
    }
}

Describe 'Start-RecordedColdReview' {
    BeforeEach {
        $script:Seen = @{ journal = $null; review = $null }
        Mock -ModuleName HandVerbs Start-ColdReview {
            $script:Seen.review = @{ Base = $Base; RequestPath = $RequestPath; ServerPort = $ServerPort }
            [pscustomobject]@{
                action = 'dispatched'; id = "$Worker-review"; head = ('a' * 40); decision = $null
                dispatch = @{ id = "$Worker-review"; worktree = 'C:\copies\r'; branch = 'worktree-r'
                              base = ('a' * 40); branchCut = $true; paneId = 'p-r' }
                resultPath = ''; line = 'DISPATCHED cold reviewer'
            }
        }
    }

    It 'reads the helper''s recorded base, starts the review, and records the reviewer it dispatched' {
        $r = New-Root
        Add-Recorded $r
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -DataPath $r.data -StatePath $r.state
        $v.ok | Should -BeTrue
        @($v.ran) | Should -Be @('start-review', 'record')
        $v.id | Should -Be 'w1-review'
        $script:Seen.review.Base | Should -Be 'origin/dev'
        $script:Seen.review.RequestPath | Should -BeNullOrEmpty
        $script:Seen.review.ServerPort | Should -BeNullOrEmpty
        $rec = Get-Rec $r 'w1-review'
        $rec.pane_id | Should -Be 'p-r'
        $rec.brief | Should -Be (Join-Path $r.data 'w1-review' 'brief.md')
        $v.line | Should -Be 'DISPATCHED cold reviewer w1-review on aaaaaaaaaaaa, recorded. Next: arm Watch.ps1 worker w1-review.'
    }

    It 'passes an explicit base, the ticket text and a server port through' {
        $r = New-Root
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -Base 'origin/epic' -RequestPath 'C:\t.md' `
                 -ServerPort 4200 -DataPath $r.data -StatePath $r.state
        $v.ok | Should -BeTrue
        $script:Seen.review.Base | Should -Be 'origin/epic'
        $script:Seen.review.RequestPath | Should -Be 'C:\t.md'
        $script:Seen.review.ServerPort | Should -Be 4200
    }

    It 'records nothing for a skipped review, and says the record had nothing to do' {
        $r = New-Root
        Add-Recorded $r
        Mock -ModuleName HandVerbs Start-ColdReview {
            [pscustomobject]@{ action = 'skipped'; id = ''; head = ('a' * 40); decision = $null; dispatch = $null
                               resultPath = 'x'; line = 'SKIPPED cold review of w1 - small.' }
        }
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -DataPath $r.data -StatePath $r.state
        $v.ok | Should -BeTrue
        @($v.ran) | Should -Be @('start-review')
        @($v.skipped)[0] | Should -BeLike 'record:*skipped*'
        $v.line | Should -Be 'SKIPPED cold review of w1 - small.'
        Get-Rec $r 'w1-review' | Should -BeNullOrEmpty
    }

    It 'fails at start-review with the cold review''s own refusal' {
        $r = New-Root
        Add-Recorded $r
        Mock -ModuleName HandVerbs Start-ColdReview { throw 'No cold review was requested.' }
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -DataPath $r.data -StatePath $r.state
        $v.failedAt | Should -Be 'start-review'
        $v.error | Should -Be 'No cold review was requested.'
        $v.line | Should -BeLike '*Ran: nothing.'
    }

    It 'fails at start-review for a helper crew.json does not know, with no base guessed' {
        $r = New-Root
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -DataPath $r.data -StatePath $r.state
        $v.failedAt | Should -Be 'start-review'
        $v.error | Should -BeLike "*not in*no base*"
        Should -Invoke -ModuleName HandVerbs Start-ColdReview -Times 0
    }
}

Describe 'Send-ConfirmedSteer' {
    BeforeEach {
        Mock -ModuleName HandVerbs Send-HerdrPrompt { [pscustomobject]@{ name = $Name } }
        Mock -ModuleName HandVerbs Confirm-HerdrPromptTaken { [pscustomobject]@{ taken = $true; outcome = 'taken' } }
        Mock -ModuleName HandVerbs Read-HerdrAgent { 'the screen' }
    }

    It 'sends, confirms the prompt was taken, and hands the screen back' {
        $v = Send-ConfirmedSteer -Name 'w1' -Text 'use the second option'
        $v.ok | Should -BeTrue
        $v.landed | Should -BeTrue
        $v.outcome | Should -Be 'taken'
        $v.screen | Should -Be 'the screen'
        @($v.ran) | Should -Be @('send', 'confirm', 'read')
        Should -Invoke -ModuleName HandVerbs Send-HerdrPrompt -Times 1 -ParameterFilter { $Text -eq 'use the second option' -and -not $AllowNonEmptyBox }
    }

    It 'refuses on a prompt box holding text, exactly as the send does, and confirms nothing' {
        Mock -ModuleName HandVerbs Send-HerdrPrompt { throw "Refusing to submit a prompt at worker 'w1': its prompt box already holds text" }
        $v = Send-ConfirmedSteer -Name 'w1' -Text 'x'
        $v.ok | Should -BeFalse
        $v.failedAt | Should -Be 'send'
        $v.error | Should -BeLike '*prompt box already holds text*'
        $v.outcome | Should -Be 'refused'
        $v.landed | Should -BeFalse
        Should -Invoke -ModuleName HandVerbs Confirm-HerdrPromptTaken -Times 0
    }

    It 'fails at send where herdr refuses a worker blocked on an interactive prompt' {
        Mock -ModuleName HandVerbs Send-HerdrPrompt { [pscustomobject]@{ blocked = $true; error = 'agent_blocked' } }
        $v = Send-ConfirmedSteer -Name 'w1' -Text 'x'
        $v.failedAt | Should -Be 'send'
        $v.error | Should -BeLike '*blocked*agent_blocked*'
    }

    It 'says the steer did not land when the text was not taken' {
        Mock -ModuleName HandVerbs Confirm-HerdrPromptTaken { [pscustomobject]@{ taken = $false; outcome = 'unsent' } }
        $v = Send-ConfirmedSteer -Name 'w1' -Text 'x'
        $v.ok | Should -BeTrue
        $v.landed | Should -BeFalse
        $v.outcome | Should -Be 'unsent'
        $v.line | Should -BeLike 'NOT LANDED on w1 - unsent*'
    }

    It 'fails at read with the outcome it already confirmed kept' {
        Mock -ModuleName HandVerbs Read-HerdrAgent { throw 'herdr is not answering' }
        $v = Send-ConfirmedSteer -Name 'w1' -Text 'x'
        $v.failedAt | Should -Be 'read'
        $v.outcome | Should -Be 'taken'
        $v.screen | Should -Be ''
        @($v.ran) | Should -Be @('send', 'confirm')
    }
}

Describe 'Register-SteadDecision' {
    BeforeEach {
        Set-Axi
        $script:Seen = @{ journal = $null; review = $null }
        Mock -ModuleName HandVerbs Write-AwayJournalEntry { $script:Seen.journal = @{ Kind = $Kind; Worker = $Worker; Basis = $Basis; FlagPath = $FlagPath; Text = $Text } }
    }

    It 'adds, holds as captain, blocks the work item, closes with the answered note - in that order - then journals with its basis' {
        $r = New-Root -Away
        $v = Register-SteadDecision -Key 'w1-port' -Title 'which port' -WorkId 'w1' -Decision 'use 4200' `
                 -Reasoning 'the brief names it' -Basis 'recorded' -Worker 'w1' `
                 -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.ok | Should -BeTrue
        @($v.ran) | Should -Be @('check', 'add', 'hold', 'block', 'done', 'journal')
        $calls = @($script:AxiCalls)
        $calls[0] | Should -Be 'add | w1-port | which port'
        $calls[1] | Should -Be "hold | w1-port | --reason | Answering in the King's stead under petition's test - use 4200 | --kind | captain"
        $calls[2] | Should -Be 'block | w1 | --by | w1-port'
        $calls[3] | Should -Be 'done | w1-port | --note | answered: use 4200 - reasoning: the brief names it - rested on a position the King had already stated'
        $script:Seen.journal.Kind | Should -Be 'decided'
        $script:Seen.journal.Basis | Should -Be 'recorded'
        $script:Seen.journal.Worker | Should -Be 'w1'
    }

    It 'records judgement as the basis, names no worker when none is given, and skips the journal with no away period' {
        $r = New-Root
        $v = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'judgement' `
                 -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.ok | Should -BeTrue
        $v.note | Should -BeLike '*rested on my own judgement'
        @($v.skipped) | Should -Be @('journal: no away period is open')
        $script:Seen.journal | Should -BeNullOrEmpty

        $r2 = New-Root -Away
        $null = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'judgement' `
                    -Root $r2.root -FlagPath $r2.flag -DataPath $r2.data
        $script:Seen.journal.Worker | Should -BeNullOrEmpty
    }

    It 'refuses a basis that is neither recorded nor judgement' {
        { Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'hunch' } |
            Should -Throw '*Basis*'
    }

    It 'refuses a decision tasks-axi could not take as a hold reason, before anything is registered' {
        $r = New-Root
        $v = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'use 4200 (the default)' `
                 -Reasoning 'r' -Basis 'judgement' -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*parenthesis*Nothing was registered.'
        $script:AxiCalls.Count | Should -Be 0
    }

    It 'stops at a failed block and never closes the hold, so no answer claims an authorisation the queue lacks' {
        $r = New-Root
        Set-Axi -Fail 'block'
        $v = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'judgement' `
                 -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.failedAt | Should -Be 'block'
        @($v.ran) | Should -Be @('check', 'add', 'hold')
        @($script:AxiCalls | Where-Object { $_ -like 'done*' }).Count | Should -Be 0
        $v.line | Should -BeLike 'FAILED Register-SteadDecision at block*Ran: check, add, hold.'
    }
}

Describe 'Complete-ReadOnlyCloseOut' {
    BeforeEach {
        Set-Axi
        $script:Seen = @{ journal = $null; review = $null }
        Mock -ModuleName HandVerbs Write-AwayJournalEntry { $script:Seen.journal = @{ Kind = $Kind; Worker = $Worker; Basis = $Basis; FlagPath = $FlagPath; Text = $Text } }
        Mock -ModuleName HandVerbs Get-HandCommitCount { 0 }
        Mock -ModuleName HandVerbs Remove-WorkerCopy {
            [pscustomobject]@{ id = $WorkerId; outcome = 'removed'; removed = @("worker $WorkerId"); kept = @(); reviewer = $null }
        }
    }

    It 'indexes and attaches the report, sets reported, closes the item, cleans up, and journals while away' {
        $r = New-Root -Away
        Add-Recorded $r
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 'found the cause' -Note 'findings relayed' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.ok | Should -BeTrue
        @($v.ran) | Should -Be @('check', 'index-report', 'attach-report', 'reported', 'close-item', 'cleanup', 'journal')
        # tasks-axi refuses --report unless it reads `data/<id>/report.md` with forward slashes, on
        # every platform - a backslash path exits 2 with VALIDATION_ERROR.
        @($script:AxiCalls) | Should -Be @('update | w1 | --report | data/w1/report.md',
                                           'done | w1 | --note | findings relayed')
        (Get-Rec $r).stage | Should -Be 'reported'
        (Get-Rec $r).landed | Should -BeFalse
        $script:Seen.journal.Kind | Should -Be 'closed-out'
        $v.cleanup.outcome | Should -Be 'removed'
        Should -Invoke -ModuleName HandVerbs Get-HandCommitCount -Times 1 -ParameterFilter { $Base -eq 'origin/dev' -and $Branch -eq 'worktree-w1' }
    }

    It 'refuses work that committed anything to land, before anything else runs' {
        $r = New-Root
        Add-Recorded $r
        Mock -ModuleName HandVerbs Get-HandCommitCount { 2 }
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*committed 2 change(s)*not read-only work*'
        $script:AxiCalls.Count | Should -Be 0
        (Get-Rec $r).stage | Should -Be 'dispatched'
        Should -Invoke -ModuleName HandVerbs Remove-WorkerCopy -Times 0
    }

    It 'refuses where git cannot count the commits, never reading that as none' {
        $r = New-Root
        Add-Recorded $r
        Mock -ModuleName HandVerbs Get-HandCommitCount { throw 'git could not count the commits on worktree-w1.' }
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*could not count*'
        $script:AxiCalls.Count | Should -Be 0
    }

    It 'refuses a worker parked on a hold' {
        $r = New-Root
        Add-Recorded $r -WaitingOn 'w1-q'
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*parked on hold w1-q*'
    }

    It 'refuses where there is no report on disk' {
        $r = New-Root
        Add-Recorded $r
        Remove-Item -LiteralPath (Join-Path $r.data 'w1' 'report.md')
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*no report*'
    }

    It 'fails at cleanup with what the copy kept, after the item was closed, and says so' {
        $r = New-Root
        Add-Recorded $r
        Mock -ModuleName HandVerbs Remove-WorkerCopy {
            [pscustomobject]@{ id = $WorkerId; outcome = 'kept'; removed = @()
                               kept = @([pscustomobject]@{ what = 'copy'; why = 'uncommitted changes' }); reviewer = $null }
        }
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root
        $v.failedAt | Should -Be 'cleanup'
        $v.error | Should -BeLike '*copy: uncommitted changes*'
        @($v.ran)[-1] | Should -Be 'close-item'
        $v.cleanup.outcome | Should -Be 'kept'
        $v.line | Should -BeLike 'FAILED Complete-ReadOnlyCloseOut at cleanup*Ran: check, index-report, attach-report, reported, close-item.'
    }
}

Describe 'Complete-ReadOnlyCloseOut against a real branch' {
    # git itself counts the commits here - only the queue and the cleanup are stood in for.
    BeforeEach {
        Set-Axi
        Mock -ModuleName HandVerbs Remove-WorkerCopy {
            [pscustomobject]@{ id = $WorkerId; outcome = 'removed'; removed = @(); kept = @(); reviewer = $null }
        }
        $script:R = New-Root
        Add-Recorded $script:R
        $script:Wt = Join-Path $script:R.repo '.claude\worktrees\w1'
        New-Item -ItemType Directory -Force -Path $script:Wt | Out-Null
        function Invoke-TestGit { param([string[]]$A) $null = & git -C $script:Wt -c user.name=t -c user.email=t@example.invalid @A 2>&1 }
        Invoke-TestGit @('init', '-q', '-b', 'dev')
        Invoke-TestGit @('commit', '-q', '--allow-empty', '-m', 'base')
        Invoke-TestGit @('update-ref', 'refs/remotes/origin/dev', 'HEAD')
        Invoke-TestGit @('checkout', '-q', '-b', 'worktree-w1')
        $global:LASTEXITCODE = 0
    }

    It 'closes out a branch with no commits past its base' {
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' -DataPath $script:R.data `
                 -StatePath $script:R.state -FlagPath $script:R.flag -Root $script:R.root
        $v.ok | Should -BeTrue
    }

    It 'refuses a branch carrying a commit' {
        Invoke-TestGit @('commit', '-q', '--allow-empty', '-m', 'work')
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' -DataPath $script:R.data `
                 -StatePath $script:R.state -FlagPath $script:R.flag -Root $script:R.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*committed 1 change(s)*'
        $script:AxiCalls.Count | Should -Be 0
    }

    It 'refuses a base git cannot read, never counting it as none' {
        Invoke-TestGit @('update-ref', '-d', 'refs/remotes/origin/dev')
        $v = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 's' -Note 'n' -DataPath $script:R.data `
                 -StatePath $script:R.state -FlagPath $script:R.flag -Root $script:R.root
        $v.failedAt | Should -Be 'check'
        $v.error | Should -BeLike '*could not count*'
        $script:AxiCalls.Count | Should -Be 0
    }
}
Describe 'the refusals the other cases stand in for' {
    # Each one forced at its real source: the queue tool missing or failing, a helper recorded with
    # no base, and dispatch handing back nothing.
    BeforeEach {
        $global:HandStubCalls  = [System.Collections.Generic.List[object]]::new()
        $global:HandStubRefuse = ''
        $global:HandStubCut    = $true
        $global:HandStubNothing = $false
        $script:SavedPath = $env:PATH
    }
    AfterEach { $env:PATH = $script:SavedPath }
    AfterAll { Remove-Variable -Scope Global -Name HandStubCalls, HandStubRefuse, HandStubCut, HandStubNothing -ErrorAction SilentlyContinue }

    It 'fails at the first queue step by name where tasks-axi is not installed' {
        $r = New-Root
        $empty = Join-Path $r.root 'no-tools'
        New-Item -ItemType Directory -Force -Path $empty | Out-Null
        $env:PATH = $empty
        $v = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'judgement' `
                 -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.failedAt | Should -Be 'add'
        $v.error | Should -Be 'tasks-axi is not installed.'
    }

    It 'fails with the tool''s own words where tasks-axi exits non-zero' {
        $r = New-Root
        $bin = Join-Path $r.root 'tools'
        New-Item -ItemType Directory -Force -Path $bin | Out-Null
        if ($IsWindows) {
            Set-Content -LiteralPath (Join-Path $bin 'tasks-axi.cmd') -Value "@echo VALIDATION_ERROR: no such task`r`n@exit /b 1"
        } else {
            $sh = Join-Path $bin 'tasks-axi'
            Set-Content -LiteralPath $sh -Value "#!/bin/sh`necho 'VALIDATION_ERROR: no such task'`nexit 1"
            & chmod +x $sh
        }
        $env:PATH = $bin
        $v = Register-SteadDecision -Key 'k1' -Title 't' -WorkId 'w1' -Decision 'd' -Reasoning 'r' -Basis 'judgement' `
                 -Root $r.root -FlagPath $r.flag -DataPath $r.data
        $v.failedAt | Should -Be 'add'
        $v.error | Should -BeLike 'tasks-axi add exited 1*VALIDATION_ERROR: no such task*'
        @($v.ran) | Should -Be @('check')
    }

    It 'fails at start-review for a helper recorded with no base, guessing none' {
        $r = New-Root
        $s = Import-CrewState -Path $r.state
        Add-CrewWorker -State $s -WorkerId 'w1' -Ticket 'w1' -Kind 'adhoc' -Repo 'acme-api' -Worktree 'C:\copies\w1' `
            -Branch 'worktree-w1' -Brief (Join-Path $r.data 'w1' 'brief.md') -Base ''
        Save-CrewState -State $s -Path $r.state
        Mock -ModuleName HandVerbs Start-ColdReview { throw 'unreachable' }
        $v = Start-RecordedColdReview -Worker 'w1' -RepoPath $r.repo -DataPath $r.data -StatePath $r.state
        $v.failedAt | Should -Be 'start-review'
        $v.error | Should -BeLike '*no base recorded*'
        Should -Invoke -ModuleName HandVerbs Start-ColdReview -Times 0
    }

    It 'fails at dispatch where dispatch hands back nothing, and records nothing' {
        $r = New-Root
        $global:HandStubNothing = $true
        Mock -ModuleName HandVerbs Invoke-HandTasksAxi { 'ok' }
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $r.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $r.data -StatePath $r.state -FlagPath $r.flag -Root $r.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.failedAt | Should -Be 'dispatch'
        $v.error | Should -BeLike '*returned nothing*'
        Get-Rec $r | Should -BeNullOrEmpty
        Should -Invoke -ModuleName HandVerbs Invoke-HandTasksAxi -Times 0
    }
}

Describe 'a registered project' {
    # The ordinary real case: the repo is in the registry, so the record carries the project's name
    # and the brief and the report go to that project's own index.
    BeforeEach {
        $global:HandStubCalls  = [System.Collections.Generic.List[object]]::new()
        $global:HandStubRefuse = ''
        $global:HandStubCut    = $true
        $global:HandStubNothing = $false
        Mock -ModuleName HandVerbs Invoke-HandTasksAxi { 'ok' }
        Mock -ModuleName HandVerbs Get-HandCommitCount { 0 }
        Mock -ModuleName HandVerbs Remove-WorkerCopy {
            [pscustomobject]@{ id = $WorkerId; outcome = 'removed'; removed = @(); kept = @(); reviewer = $null }
        }
        $script:R = New-Root
        New-Item -ItemType Directory -Force -Path $script:R.repo | Out-Null
        Set-Content -LiteralPath (Join-Path $script:R.data 'projects.md') -Value @(
            '# Projects', '', '- acme-api [local-only] - a test project', "      path: $($script:R.repo)")
    }
    AfterAll { Remove-Variable -Scope Global -Name HandStubCalls, HandStubRefuse, HandStubCut, HandStubNothing -ErrorAction SilentlyContinue }

    It 'records the project name and indexes the brief, then the report, in the project''s own index' {
        $v = Start-RecordedWorker -Name 'w1' -RepoPath $script:R.repo -Kind 'adhoc' -Summary 'a task' `
                 -DataPath $script:R.data -StatePath $script:R.state -FlagPath $script:R.flag -Root $script:R.root `
                 -DispatchScript $script:Stub -WarningAction SilentlyContinue
        $v.ok | Should -BeTrue
        (Get-Rec $script:R).repo | Should -Be 'acme-api'
        $index = Join-Path $script:R.data 'index' 'acme-api.md'
        (Get-Content -LiteralPath $index -Raw).Contains("brief.md`` - a task") | Should -BeTrue

        $c = Complete-ReadOnlyCloseOut -WorkerId 'w1' -Summary 'found it' -Note 'n' -DataPath $script:R.data `
                 -StatePath $script:R.state -FlagPath $script:R.flag -Root $script:R.root
        $c.ok | Should -BeTrue
        (Get-Content -LiteralPath $index -Raw).Contains("report.md`` - found it") | Should -BeTrue
    }
}
