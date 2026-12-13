#Requires -Version 7.0
Set-StrictMode -Version Latest

# Short verbs for the runs of calls the Hand otherwise retypes every session. Each one is a fixed
# sequence of existing calls, in the order the owning skill gives, and nothing else:
#
#   Start-RecordedWorker      muster Steps 2 and 4: index the brief, dispatch, record the worker in
#                             crew.json, mark its backlog item started, and journal the dispatch
#                             where an away period is open
#   Start-RecordedColdReview  muster's cold review: Start-ColdReview, then record the reviewer it
#                             dispatched
#   Send-ConfirmedSteer       rally's steer: send one prompt, then read the screen back and say
#                             whether the text was taken
#   Register-SteadDecision    decree's row for a decision the Hand answered in the King's stead:
#                             add, hold as captain, block the work item, close with the answered
#                             note - then the away journal's decided entry with its basis
#   Complete-ReadOnlyCloseOut muster Steps 6, 7 and 8b for work that delivers only a report: index
#                             the report, attach it to the backlog item, set `reported`, close the
#                             item with a note, clean the copy up, and journal it
#
# A VERB EXECUTES, IT NEVER DECIDES. Whether work is finished, what an answer is, whether anything
# merges - each stays with the caller, who has read the evidence. Where a verb would have to decide
# one of those to run, it does not exist; merge close-out is Complete-MergeCloseOut in
# CloseOut.psm1, and cleanup alone is Remove-WorkerCopy in Teardown.psm1. The skills own when each
# sequence runs; every function called here owns its own refusals, and nothing here restates or
# relaxes one.
#
# NO VERB HALF-FINISHES SILENTLY. Each returns one object, and on a failed step it stops there:
#
#   .ok        $true only where every step ran
#   .ran       the steps that completed, in order
#   .skipped   steps that had nothing to do, each with its reason - the journal outside an away
#              period, or a cleanup the work did not need
#   .failedAt  the step that failed, or ''
#   .error     the refusal or error that step raised, word for word, or ''
#   .line      one line: what happened, or `FAILED <verb> at <step>` with the refusal and what ran
#
# plus what each verb's own comment names. Nothing is rolled back: every step is one the skill
# would have taken by hand, and the result says how far it got so the caller can finish by hand.

# NOT -Force - a module never forces a nested import; `statute`'s style rules own why.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Index.psm1')
Import-Module (Join-Path $PSScriptRoot 'Crew.psm1')
Import-Module (Join-Path $PSScriptRoot 'Projects.psm1')
Import-Module (Join-Path $PSScriptRoot 'AwayJournal.psm1')
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')
Import-Module (Join-Path $PSScriptRoot 'ColdReview.psm1')
Import-Module (Join-Path $PSScriptRoot 'Teardown.psm1')

function Get-HandDefaultStatePath { Join-Path (Get-KingshandHome) 'state' 'crew.json' }
function Get-HandDefaultFlagPath  { Join-Path (Get-KingshandHome) 'state' '.afk' }

function New-HandResult {
    param([Parameter(Mandatory)][string]$Verb)
    [pscustomobject]@{
        verb     = $Verb
        ok       = $true
        ran      = [System.Collections.Generic.List[string]]::new()
        skipped  = [System.Collections.Generic.List[string]]::new()
        failedAt = ''
        error    = ''
        line     = ''
    }
}

# Runs one step, unless an earlier one failed. A step that throws stops the verb: its name and its
# own error are recorded, and every later step is not run.
function Invoke-HandStep {
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    if (-not $Result.ok) { return $null }
    try {
        $out = & $Action
        $Result.ran.Add($Step)
        return $out
    } catch {
        $Result.ok       = $false
        $Result.failedAt = $Step
        $Result.error    = $_.Exception.Message
        return $null
    }
}

# The failure line, the same shape on every verb.
function Set-HandFailureLine {
    param([Parameter(Mandatory)]$Result)
    $done = if ($Result.ran.Count) { $Result.ran -join ', ' } else { 'nothing' }
    $Result.line = "FAILED $($Result.verb) at $($Result.failedAt) - $($Result.error) Ran: $done."
    $Result
}

# The one boundary to `tasks-axi`, run from the installation the backlog belongs to. A non-zero exit
# throws with what the tool printed, so the step that ran it fails by its own words.
function Invoke-HandTasksAxi {
    param([Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][string]$Root)
    $exe = Get-Command 'tasks-axi' -CommandType Application -ErrorAction SilentlyContinue |
           Select-Object -First 1
    if (-not $exe) { throw 'tasks-axi is not installed.' }
    Push-Location -LiteralPath $Root
    try {
        $out  = & $exe.Source @Arguments 2>&1 | Out-String
        $code = $LASTEXITCODE
        $global:LASTEXITCODE = 0
    } finally { Pop-Location }
    if ($code -ne 0) { throw "tasks-axi $($Arguments[0]) exited $code`: $("$out".Trim())" }
    "$out".Trim()
}

# The one boundary to git: how many commits a branch carries past its base, or a throw naming why
# that could not be counted. Never a guessed zero.
function Get-HandCommitCount {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Branch
    )
    $out  = & git -C $Repo rev-list --count "$Base..$Branch" 2>&1
    $code = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    $text = "$(@($out) -join ' ')".Trim()
    if ($code -ne 0 -or $text -notmatch '^\d+$') {
        throw "git could not count the commits on $Branch past $Base in $Repo ($text)."
    }
    [int]$text
}

# The project a crew record's repo names: the registry entry of that name, else the entry whose path
# it is, else '' - the root index, as Start-ColdReview indexes work no project owns.
function Resolve-HandProject {
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$DataPath)
    $registry = Join-Path $DataPath 'projects.md'
    if (-not (Test-Path -LiteralPath $registry -PathType Leaf)) { return '' }
    foreach ($e in (Get-AllProjects -RegistryPath $registry -WarningAction SilentlyContinue)) {
        if ("$($e.name)" -eq $Repo) { return "$($e.name)" }
    }
    if (Test-Path -LiteralPath $Repo) {
        return Resolve-ColdReviewProject -RepoPath $Repo -DataPath $DataPath
    }
    ''
}

# Records what one dispatch returned: a first dispatch is added, and an id already recorded is
# re-recorded with Set-CrewRelaunch, which owns which base the record keeps - exactly the two cases
# muster Step 4 names, told apart by whether crew.json holds the id.
function Save-HandDispatchRecord {
    param(
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Brief,
        [Parameter(Mandatory)]$Dispatch
    )
    $s = Import-CrewState -Path $StatePath
    if (Get-CrewWorker -State $s -WorkerId $Id) {
        Set-CrewRelaunch -State $s -WorkerId $Id -Worktree "$($Dispatch.worktree)" `
            -Branch "$($Dispatch.branch)" -Base "$($Dispatch.base)" -BranchCut ([bool]$Dispatch.branchCut) `
            -PaneId "$($Dispatch.paneId)"
        $how = 're-recorded'
    } else {
        Add-CrewWorker -State $s -WorkerId $Id -Ticket $Id -Kind $Kind -Repo $Repo `
            -Worktree "$($Dispatch.worktree)" -Branch "$($Dispatch.branch)" -Base "$($Dispatch.base)" `
            -PaneId "$($Dispatch.paneId)" -Brief $Brief
        $how = 'recorded'
    }
    Save-CrewState -State $s -Path $StatePath
    $how
}

# The away journal entry, where an away period is open. No flag is no away period: the step is
# skipped and says so. A flag that is there and cannot be read fails the step by name, never reads
# as no away period.
function Write-HandJournal {
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][hashtable]$Entry,
        [Parameter(Mandatory)][string]$FlagPath,
        [Parameter(Mandatory)][string]$DataPath
    )
    if (-not $Result.ok) { return }
    if (-not (Test-Path -LiteralPath $FlagPath)) {
        $Result.skipped.Add('journal: no away period is open')
        return
    }
    $null = Invoke-HandStep $Result 'journal' {
        $null = Write-AwayJournalEntry @Entry -FlagPath $FlagPath -DataPath $DataPath
    }
}

# Dispatch and record, as one call. Refuses exactly where Dispatch-Worker.ps1 does, because it is
# that script's refusal: nothing here checks ahead of it.
#
#   .id           the worker id
#   .dispatch     what Dispatch-Worker.ps1 returned, $null where it refused
#   .startPrompt  whether the worker took its start prompt - `taken` on the ordinary path
#   .warnings     every warning dispatch printed, to relay as muster Step 4 says
#
# The step names are index-brief, dispatch, record, backlog-start and journal.
function Start-RecordedWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][ValidateSet('ticket', 'adhoc')][string]$Kind,
        # The brief's one-line title, for its index entry.
        [Parameter(Mandatory)][string]$Summary,
        # The originals of the files the brief's Read first section names. Empty where it names
        # none, which dispatch accepts only where the brief says the index was checked.
        [string[]]$ReadPath = @(),
        # A base for this task alone. Empty - the ordinary case - lets dispatch resolve it.
        [string]$Base = '',
        # Seams. Every real caller takes the installation's own; tests point them elsewhere.
        [string]$DataPath = (Get-DefaultIndexDataPath),
        [string]$StatePath = (Get-HandDefaultStatePath),
        [string]$FlagPath = (Get-HandDefaultFlagPath),
        [string]$Root = (Get-KingshandHome),
        [string]$DispatchScript = (Join-Path $PSScriptRoot 'Dispatch-Worker.ps1')
    )

    $res = New-HandResult 'Start-RecordedWorker'
    $res | Add-Member -NotePropertyMembers ([ordered]@{
        id = $Name; dispatch = $null; startPrompt = ''
        warnings = [System.Collections.Generic.List[string]]::new()
    })
    $DataPath = Resolve-IndexDataPath -DataPath $DataPath
    $brief    = Join-Path $DataPath $Name 'brief.md'
    $project  = ''

    $project = Invoke-HandStep $res 'index-brief' {
        if (-not (Test-Path -LiteralPath $brief -PathType Leaf)) {
            throw "There is no brief at $brief, so there is nothing to dispatch."
        }
        $p = Resolve-HandProject -Repo $RepoPath -DataPath $DataPath
        $null = Add-IndexEntry -Path $brief -Project $p -DataPath $DataPath -Summary $Summary
        $p
    }

    $r = Invoke-HandStep $res 'dispatch' {
        $a = @{ RepoPath = $RepoPath; Name = $Name; BriefPath = $brief; DataPath = $DataPath }
        if ($ReadPath.Count) { $a.ReadPath = $ReadPath }
        if ($Base) { $a.Base = $Base }
        $w = $null
        $out = & $DispatchScript @a -WarningVariable w
        foreach ($x in @($w)) { $res.warnings.Add("$x") }
        if ($null -eq $out) { throw 'Dispatch returned nothing, so there is no worker to record.' }
        $out
    }
    if ($null -ne $r) {
        $res.dispatch    = $r
        $res.startPrompt = "$($r.startPrompt)"
    }

    $repo = if ($project) { $project } else { $RepoPath }
    $null = Invoke-HandStep $res 'record' {
        Save-HandDispatchRecord -StatePath $StatePath -Id $Name -Kind $Kind -Repo $repo -Brief $brief -Dispatch $r
    }
    $null = Invoke-HandStep $res 'backlog-start' {
        Invoke-HandTasksAxi -Arguments @('start', $Name) -Root $Root
    }
    Write-HandJournal -Result $res -FlagPath $FlagPath -DataPath $DataPath -Entry @{
        Kind = 'dispatched'; Text = "$Name dispatched into $repo"; Worker = $Name
    }

    if (-not $res.ok) { return Set-HandFailureLine $res }
    $res.line = ("DISPATCHED $Name on $($r.branch) from $($r.base), start prompt $($res.startPrompt). " +
                 "Next: arm Watch.ps1 delivery or worker $Name.")
    $res
}

# Start a helper's cold review and record the reviewer, as one call. Start-ColdReview decides the
# skip off the diff and owns every refusal; this adds only the crew record muster asks for after it.
#
#   .action    'skipped' or 'dispatched', from Start-ColdReview, '' where it failed
#   .id        the reviewer's id, '' where skipped
#   .review    Start-ColdReview's whole answer, $null where it failed
#
# The step names are start-review and record; a skip records nothing and says so.
function Start-RecordedColdReview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worker,
        [Parameter(Mandatory)][string]$RepoPath,
        # The base recorded for the helper. Empty - the ordinary case - reads it from crew.json.
        [string]$Base = '',
        # Passed through to Start-ColdReview only where given: the ticket text, and a dev server
        # already running for a browser check.
        [string]$RequestPath = '',
        [ValidateRange(0, 65535)][int]$ServerPort = 0,
        [string]$DataPath = (Get-DefaultIndexDataPath),
        [string]$StatePath = (Get-HandDefaultStatePath)
    )

    $res = New-HandResult 'Start-RecordedColdReview'
    $res | Add-Member -NotePropertyMembers ([ordered]@{ action = ''; id = ''; review = $null })
    $DataPath = Resolve-IndexDataPath -DataPath $DataPath

    $c = Invoke-HandStep $res 'start-review' {
        $b = $Base
        if (-not $b) {
            $rec = Get-CrewWorker -State (Import-CrewState -Path $StatePath) -WorkerId $Worker
            if (-not $rec) { throw "Worker '$Worker' is not in $StatePath, so no base is recorded for it." }
            $b = "$($rec.base)"
            if (-not $b) { throw "Worker '$Worker' has no base recorded, so there is nothing to review against." }
        }
        $a = @{ Worker = $Worker; RepoPath = $RepoPath; Base = $b; DataPath = $DataPath }
        if ($RequestPath) { $a.RequestPath = $RequestPath }
        if ($ServerPort) { $a.ServerPort = $ServerPort }
        Start-ColdReview @a
    }
    if ($null -ne $c) {
        $res.review = $c
        $res.action = "$($c.action)"
        $res.id     = "$($c.id)"
    }

    if ($res.ok -and $res.action -ne 'dispatched') {
        $res.skipped.Add('record: the review was skipped, so no reviewer was dispatched')
    } else {
        $null = Invoke-HandStep $res 'record' {
            $repo = Resolve-HandProject -Repo $RepoPath -DataPath $DataPath
            if (-not $repo) { $repo = $RepoPath }
            Save-HandDispatchRecord -StatePath $StatePath -Id $res.id -Kind 'adhoc' -Repo $repo `
                -Brief (Join-Path $DataPath $res.id 'brief.md') -Dispatch $c.dispatch
        }
    }

    if (-not $res.ok) { return Set-HandFailureLine $res }
    $short = "$($c.head)"
    if ($short.Length -gt 12) { $short = $short.Substring(0, 12) }
    $res.line = if ($res.action -ne 'dispatched') { "$($c.line)" }
                else { "DISPATCHED cold reviewer $($res.id) on $short, recorded. Next: arm Watch.ps1 worker $($res.id)." }
    $res
}

# Steer one worker and confirm the steer landed, as one call: Send-HerdrPrompt, which refuses a
# prompt box already holding text exactly as it always does, then Confirm-HerdrPromptTaken, which
# reads the screen back, then the screen's last lines for the caller to read.
#
#   .landed   $true only where the confirmation saw the prompt taken
#   .outcome  Confirm-HerdrPromptTaken's outcome - taken, blocked, unsent, not-started,
#             unreadable or gone - or 'refused' where the send itself refused
#   .screen   the last lines of the worker's screen, '' where they could not be read
#
# The step names are send, confirm and read. A send herdr refuses because the worker sits on an
# interactive prompt fails at send, by that name.
function Send-ConfirmedSteer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Text
    )

    $res = New-HandResult 'Send-ConfirmedSteer'
    $res | Add-Member -NotePropertyMembers ([ordered]@{ landed = $false; outcome = 'refused'; screen = '' })

    $null = Invoke-HandStep $res 'send' {
        $s = Send-HerdrPrompt -Name $Name -Text $Text
        if ($s -and $s.PSObject.Properties.Name -contains 'blocked' -and $s.blocked) {
            throw "herdr refused the prompt: worker '$Name' is blocked on an interactive prompt ($($s.error))."
        }
    }
    $taken = Invoke-HandStep $res 'confirm' { Confirm-HerdrPromptTaken -Name $Name }
    if ($null -ne $taken) {
        $res.outcome = "$($taken.outcome)"
        $res.landed  = ($taken.outcome -eq 'taken')
    }
    $screen = Invoke-HandStep $res 'read' { Read-HerdrAgent -Name $Name -Lines 20 }
    if ($null -ne $screen) { $res.screen = "$screen" }

    if (-not $res.ok) { return Set-HandFailureLine $res }
    $res.line = if ($res.landed) { "STEERED $Name - the prompt was taken and it is working." }
                else { "NOT LANDED on $Name - $($res.outcome). Read .screen and load rally." }
    $res
}

# Register and close a decision the Hand answered in the King's stead, as one call, in decree's
# order: add, hold as captain, block the work item, close with the answered note - then the away
# journal's decided entry where an away period is open. decree owns the row, why block comes before
# close, and the wording of the hold reason and the closing note composed below - change it there
# first. petition owns whether the decision may be answered at all, which the caller has already
# settled. -Basis is mandatory, as both of those skills require.
#
# The hold's reason and the closing note are composed here from the caller's words, so the reason
# always says the Hand is answering in his stead and the note always carries the decision, the
# reasoning and the basis. A decision holding a parenthesis or a line break is refused before
# anything runs - step `check` - because tasks-axi takes a hold reason only as one line without one.
#
# The step names are check, add, hold, block, done and journal.
function Register-SteadDecision {
    [CmdletBinding()]
    param(
        # The decision's stable key.
        [Parameter(Mandatory)][string]$Key,
        # One line naming the decision, the backlog item's title.
        [Parameter(Mandatory)][string]$Title,
        # The item the parked worker is already running under - the one the answer authorises.
        [Parameter(Mandatory)][string]$WorkId,
        [Parameter(Mandatory)][string]$Decision,
        [Parameter(Mandatory)][string]$Reasoning,
        [Parameter(Mandatory)][ValidateSet('recorded', 'judgement')][string]$Basis,
        # The worker the answer goes to, for the journal entry. Empty names none.
        [string]$Worker = '',
        [string]$Root = (Get-KingshandHome),
        [string]$FlagPath = (Get-HandDefaultFlagPath),
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    $res = New-HandResult 'Register-SteadDecision'
    $res | Add-Member -NotePropertyMembers ([ordered]@{ key = $Key; note = '' })

    $rested = if ($Basis -eq 'recorded') { 'a position the King had already stated' } else { 'my own judgement' }
    $reason = "Answering in the King's stead under petition's test - $Decision"
    $res.note = "answered: $Decision - reasoning: $Reasoning - rested on $rested"

    $null = Invoke-HandStep $res 'check' {
        if ($reason -match '[()\r\n]') {
            throw ('The decision holds a parenthesis or a line break, and tasks-axi takes a hold ' +
                   'reason only as one line with neither. Reword it. Nothing was registered.')
        }
    }
    $null = Invoke-HandStep $res 'add'   { Invoke-HandTasksAxi -Root $Root -Arguments @('add', $Key, $Title) }
    $null = Invoke-HandStep $res 'hold'  {
        Invoke-HandTasksAxi -Root $Root -Arguments @('hold', $Key, '--reason', $reason, '--kind', 'captain')
    }
    $null = Invoke-HandStep $res 'block' { Invoke-HandTasksAxi -Root $Root -Arguments @('block', $WorkId, '--by', $Key) }
    $null = Invoke-HandStep $res 'done'  { Invoke-HandTasksAxi -Root $Root -Arguments @('done', $Key, '--note', $res.note) }
    $entry = @{ Kind = 'decided'; Text = "$Key - $Decision"; Basis = $Basis; Evidence = $Reasoning }
    if ($Worker) { $entry.Worker = $Worker }
    Write-HandJournal -Result $res -Entry $entry -FlagPath $FlagPath -DataPath $DataPath

    if (-not $res.ok) { return Set-HandFailureLine $res }
    $res.line = "DECIDED $Key in the King's stead, on $Basis - $WorkId is released. Next: send the answer to the worker."
    $res
}

# Close out work that delivers only a report, as one call: index the report, attach it to the
# backlog item, set `reported`, close the item with the caller's note, clean the copy up through
# Remove-WorkerCopy, and journal it where an away period is open. muster owns when this is the
# close-out [rule:muster/read-only-investigation-closeout].
#
# Refused before anything runs - step `check` - where the work committed anything: a branch carrying
# even one commit past its base has something to land and is never this close-out, and a count git
# cannot give is never read as none. Refused there too for a worker parked on a hold, because only
# muster Step 8b's open-hold read may release one, and for a report that is not on disk.
#
#   .cleanup  Remove-WorkerCopy's own answer, $null where it did not run. A copy it kept fails the
#             cleanup step with what it kept and why, after the item was already closed.
#
# The step names are check, index-report, attach-report, reported, close-item, cleanup and journal.
function Complete-ReadOnlyCloseOut {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkerId,
        # One line of what the report found, for its index entry and the journal.
        [Parameter(Mandatory)][string]$Summary,
        # The closing note on the backlog item.
        [Parameter(Mandatory)][string]$Note,
        [string]$DataPath = (Get-DefaultIndexDataPath),
        [string]$StatePath = (Get-HandDefaultStatePath),
        [string]$FlagPath = (Get-HandDefaultFlagPath),
        [string]$Root = (Get-KingshandHome)
    )

    $res = New-HandResult 'Complete-ReadOnlyCloseOut'
    $res | Add-Member -NotePropertyMembers ([ordered]@{ id = $WorkerId; cleanup = $null })
    $DataPath = Resolve-IndexDataPath -DataPath $DataPath
    $report   = Join-Path $DataPath $WorkerId 'report.md'

    $rec = Invoke-HandStep $res 'check' {
        $w = Get-CrewWorker -State (Import-CrewState -Path $StatePath) -WorkerId $WorkerId
        if (-not $w) { throw "Worker '$WorkerId' is not in $StatePath, so there is nothing recorded to close out." }
        if ($w.Contains('waiting_on') -and "$($w.waiting_on)") {
            throw ("Worker '$WorkerId' is parked on hold $($w.waiting_on). Read that hold as muster " +
                   'Step 8b says before closing it out; this verb never releases one.')
        }
        if (-not (Test-Path -LiteralPath $report -PathType Leaf)) {
            throw "There is no report at $report, and a read-only close-out delivers exactly that."
        }
        $n = Get-HandCommitCount -Repo "$($w.worktree)" -Base "$($w.base)" -Branch "$($w.branch)"
        if ($n -gt 0) {
            throw ("Worker '$WorkerId' committed $n change(s) on $($w.branch) past $($w.base), so it has " +
                   'something to land and is not read-only work. Nothing was closed out.')
        }
        $w
    }

    $null = Invoke-HandStep $res 'index-report' {
        $p = Resolve-HandProject -Repo "$($rec.repo)" -DataPath $DataPath
        $null = Add-IndexEntry -Path $report -Project $p -DataPath $DataPath -Summary $Summary
    }
    $null = Invoke-HandStep $res 'attach-report' {
        # tasks-axi takes only `data/<id>/report.md`, forward slashes on every platform.
        $rel = [System.IO.Path]::GetRelativePath($Root, $report) -replace '\\', '/'
        Invoke-HandTasksAxi -Root $Root -Arguments @('update', $WorkerId, '--report', $rel)
    }
    $null = Invoke-HandStep $res 'reported' {
        $s = Import-CrewState -Path $StatePath
        Set-CrewStage -State $s -WorkerId $WorkerId -Stage 'reported'
        Save-CrewState -State $s -Path $StatePath
    }
    $null = Invoke-HandStep $res 'close-item' {
        Invoke-HandTasksAxi -Root $Root -Arguments @('done', $WorkerId, '--note', $Note)
    }
    $null = Invoke-HandStep $res 'cleanup' {
        $t = Remove-WorkerCopy -WorkerId $WorkerId -StatePath $StatePath
        $res.cleanup = $t
        if ($t.outcome -ne 'removed') {
            $why = @($t.kept | ForEach-Object { "$($_.what): $($_.why)" }) -join '; '
            throw "Cleanup kept the copy - $why. Read it; never force past it."
        }
    }
    Write-HandJournal -Result $res -FlagPath $FlagPath -DataPath $DataPath -Entry @{
        Kind = 'closed-out'; Text = "$WorkerId closed out, report only - $Summary"; Worker = $WorkerId
    }

    if (-not $res.ok) { return Set-HandFailureLine $res }
    $res.line = "CLOSED OUT $WorkerId - report indexed and attached, item closed, copy cleaned up."
    $res
}

Export-ModuleMember -Function Start-RecordedWorker, Start-RecordedColdReview, Send-ConfirmedSteer,
                              Register-SteadDecision, Complete-ReadOnlyCloseOut
