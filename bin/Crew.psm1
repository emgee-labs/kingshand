#Requires -Version 7.0
Set-StrictMode -Version Latest

# crew.json data model.
#
# This module owns intent only: which worker is doing which ticket, in which repo, at which
# stage. Liveness is never stored here - it comes from herdr, which is the only thing that
# actually knows whether a process exists. Get-CrewStatus.ps1 owns that join.
#
# The worker id stored here is kingshand's own, and it is the name dispatch chose rather than one
# a supervisor minted. herdr never sees it in this form: ConvertTo-HerdrAgentName normalises it to
# herdr's much narrower `^[a-z][a-z0-9_-]{0,31}$`, and that mapping lives in Herdr.psm1 so this
# file keeps exactly one id.
#
# Add-CrewWorker, Set-CrewStage and Set-CrewWaitingOn deliberately return nothing. A
# hashtable is a reference type, so mutation is visible to the caller without a return value.
# Returning the state would emit it to the pipeline at every call site and flood both test output
# and the Hand's console with hashtable dumps.
#
# `waiting_on` is a pointer, not a stage, and the distinction is the whole reason it exists.
# The stages are a lifecycle - a worker is at exactly one of them and moves forward. Waiting
# for a decision is a condition that can happen at any of them and then resolves back to wherever
# the worker already was, so a stage for it would destroy the one fact most needed afterwards:
# what the worker was doing before it parked. This field holds the tasks-axi hold key carrying
# that decision. The `decree` skill owns the hold's own lifecycle and how its key is composed;
# this module only records which key a worker parked on, so no session has to reconstruct it.
#
# `paused` is the one stage off that forward line. Suspend-Worker in bin\Teardown.psm1 sets it once
# a worker is stopped with its copy kept, so a later session reads it as paused rather than dead,
# and a relaunch moves it back to `dispatched` with Set-CrewRelaunch. A pause does not resolve back
# to where the worker was - a relaunch starts over at `dispatched` - so nothing is lost by it being a
# stage, and the stage it left is written into its pause record.
#
# `reported` means delivered a report, nothing to land: a review-only job or a read-only
# investigation whose findings have been relayed. It is over, the same as `landed`, and it never
# sets the `landed` flag, because nothing was merged. Test-CrewStageOver is the one list of the
# stages that are over, and every reader that decides over-or-waiting asks it.
#
# THERE IS NO CLEARING VERB, AND THAT IS THE DESIGN RATHER THAN AN OMISSION. Once a worker parks,
# the field keeps naming that hold for the rest of the worker's life. Clearing it on the way back
# out would give one null two opposite meanings - a worker that never parked, and a worker that
# parked, was answered and carried on - and the first must be read for a question nobody has
# registered yet while the second is a finished delivery. Read as one, either the question is
# lost or already-delivered work is refused and re-asked. So the field has two values and no
# third: a null means no park has been recorded on this record - never that there is nothing to
# answer, because only a Hand who has read the report ever writes it - and whether a set pointer's
# decision is still outstanding is the hold's own state, read from the queue under that key.
# Parking a second time replaces the key rather than clearing it.
#
# docs\2026-09-04-parked-decision-route.md is the design record behind both paragraphs above.
#
# ONE WORKER, SEVERAL ITEMS, AND ONLY FOR A SESSION WORKER. Every other record maps one worker to one
# ticket and reads exactly as it always has: no key is added to it, here or on import. A worker the
# `fief` skill keeps warm for a run of fixes on one branch is recorded with -Session, and its record
# carries `items` - every ticket or fix id riding that branch, in the order they joined it, each
# with its kind. `ticket` stays the first item, so anything that reads one ticket per worker still
# reads a true one. The list is durable, so it survives a restart, and it is the one source for the
# commit and pull request titles, which name every id. Get-CrewItems reads either shape.
#
# A worker in the project's own checkout, with no worktree, carries `checkout` and the path of the
# permission-file record dispatch wrote, which is what its cleanup reads back.
#
# `pane_id` is the herdr pane dispatch started the worker in, absent on records from before it was
# kept, and `torn_down_at` says its cleanup finished. bin\Teardown.psm1 reads the first and writes
# the second. `session_id` is the conversation a relaunch picks back up, and the section on the
# worker's conversation below owns it.
#
# STALE RECORDS AND THE ARCHIVE. A record's stage moves only when the Hand moves it, so a worker
# abandoned at `dispatched` or `ready` reads as unfinished work for ever, and every status read, the
# session-start digest and the pulse pay for it. Get-CrewStale names those records and
# Move-CrewToArchive moves one into `state\crew-archive.json` beside crew.json. THIS COMMENT OWNS
# WHAT STALE MEANS AND WHO MAY MOVE WHAT; every other mention points here.
#
#   Stale     not over by Test-CrewStageOver, read by herdr as not live, and dispatched more than
#             7 days ago. A liveness read that comes back unknown makes nothing stale - Get-CrewStale
#             throws naming the read instead of answering - and a record whose dispatch time cannot
#             be read is not stale, because its age is not known.
#   auto      a stale record whose cleanup is recorded, or whose copy is already gone from disk, and
#             that is not parked on a decision. There is nothing left to do on it, so the Hand moves
#             it without asking the King (his word, 2026-12-13).
#   ask       every other stale record: its copy is still on disk, its copy path cannot be read, it
#             is a checkout worker with no cleanup recorded (its "copy" is the project's own
#             checkout, which says nothing), or it carries a `waiting_on` pointer whose hold has to
#             be read in the queue first. These are listed for the King to sort, once.
#
# NOTHING MOVES ON ITS OWN. The digest only counts them; the Hand runs the move. A record is moved,
# never deleted: the archive is written first and crew.json second, so a move that stops half way
# leaves the record in both files rather than in neither. Archive entries are keyed by id plus
# archive time and carry their own `id`, so a reused id archives alongside the old one, and
# "already archived" means the same id and the same dispatch time. Move-CrewToArchive refuses a
# record the archive already holds, an id herdr reads as live, any id while liveness cannot be
# read, an id Get-CrewStale does not list, and an archive file that is not one this module wrote.
# No copy on disk is touched by any of it.

$script:ValidStages = @('dispatched', 'implementing', 'gating', 'ready', 'landed', 'failed', 'paused',
                        'reported')
$script:OverStages  = @('landed', 'failed', 'reported')
$script:ValidKinds  = @('ticket', 'adhoc')

# tasks-axi ids are slug-shaped - letters, digits, '.', '_' and '-', with no spaces - and the first
# character must be a letter or a digit. A key that cannot be one is a key no hold was ever filed
# under, so it is refused here rather than stored and discovered to match nothing later.
#
# The leading class is narrower than the rest on purpose, because the tool's own validator is:
# ID_CHARS is `[A-Za-z0-9][A-Za-z0-9._-]*` in tasks-axi's markdown-grammar.js, anchored into ID_RE
# and enforced by validateId. A key like '-1001-hero-copy' - a work id whose first character was
# lost - would pass a uniform class and then resolve to nothing, which is the same
# matches-no-hold failure the whitespace case below describes.
#
# Anchored \A..\z rather than ^..$ on purpose. In .NET, `$` also matches immediately before a
# single trailing newline, so an `^...$` guard accepts "T-1001-hero-copy`n" - which is exactly
# the key-that-matches-no-hold this guard exists to refuse, and a trailing newline is what a
# pasted or here-string value arrives with. \z matches the end of the string and nothing else.
$script:HoldKeyPattern = '\A[A-Za-z0-9][A-Za-z0-9._-]*\z'

# The stale-record rule in the header: how old an unfinished, not-live record must be, the archive's
# file name beside crew.json, and the marker that says an archive file is this module's own.
$script:StaleAfterDays = 7
$script:ArchiveLeaf    = 'crew-archive.json'
$script:ArchiveKind    = 'kingshand-crew-archive'

# NOT -Force - a module never forces a nested import. The `statute` skill's style rules own why.
# Paths for the default home, Herdr for liveness and for the herdr name a worker id maps to.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')

function New-CrewState {
    [CmdletBinding()]
    param()
    @{ workers = @{} }
}

function Add-CrewWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$Ticket,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Brief,
        # The ref the worktree actually branched from, as reported by Dispatch-Worker. Usually
        # origin/<default>, which is NOT the same as the local default branch when the local one
        # is behind. Every diff, log and attribution check at the landing gate must use this.
        [string]$Base = 'origin/main',
        # A `fief` session's warm worker, which carries a list of items rather than one ticket.
        # Off for every ordinary dispatch, so its records keep their shape.
        [switch]$Session,
        # Dispatched with -InCheckout, into the project's own checkout. SettingsRecord is the path
        # Dispatch-Worker returned as settingsRecord, and it is required here because cleanup
        # cannot put the King's settings file back without it.
        [switch]$InCheckout,
        [string]$SettingsRecord = '',
        # The herdr pane the worker was started in, as Dispatch-Worker returned it in paneId. Kept so
        # cleanup can close that pane after the worker has exited, when herdr no longer has an agent
        # to find it through. Left off, nothing is recorded and cleanup finds the pane by its cwd.
        [string]$PaneId = ''
    )

    if ($Kind -notin $script:ValidKinds) {
        throw "Invalid kind '$Kind'. Must be one of: $($script:ValidKinds -join ', ')"
    }
    # A second dispatch under an id already recorded is a re-dispatch, and Set-CrewRelaunch owns
    # how one is recorded - so the refusal names it rather than leaving the Hand at a dead end.
    if ($State.workers.ContainsKey($WorkerId)) {
        throw ("Duplicate worker id '$WorkerId'. It is already recorded, so this is a re-dispatch: " +
               "re-record it with Set-CrewRelaunch, passing -BranchCut from the dispatch result's " +
               "branchCut, which keeps the recorded base unless that dispatch cut a new branch.")
    }
    if ($InCheckout -and -not $SettingsRecord.Trim()) {
        throw ("A checkout worker needs -SettingsRecord - the record Dispatch-Worker returned as " +
               "settingsRecord - or nothing can put the checkout's settings file back at cleanup.")
    }
    if ($SettingsRecord.Trim() -and -not $InCheckout) {
        throw "-SettingsRecord is for a checkout worker; pass -InCheckout as well, or leave it off."
    }
    if ($Session -and $Ticket -notmatch $script:HoldKeyPattern) {
        throw ("Invalid item id '$Ticket'. Must be slug-shaped: letters, digits, '.', '_' or '-', " +
               "and the first character must be a letter or a digit.")
    }

    $State.workers[$WorkerId] = @{
        ticket        = $Ticket
        kind          = $Kind
        repo          = $Repo
        worktree      = $Worktree
        branch        = $Branch
        base          = $Base
        brief         = $Brief
        stage         = 'dispatched'
        dispatched_at = (Get-Date).ToUniversalTime().ToString('o')
        landed        = $false
        waiting_on    = $null
    }
    if ($Session) {
        $State.workers[$WorkerId].session = $true
        $State.workers[$WorkerId].items   = @(@{ id = $Ticket; kind = $Kind })
    }
    if ($InCheckout) {
        $State.workers[$WorkerId].checkout        = $true
        $State.workers[$WorkerId].settings_record = $SettingsRecord.Trim()
    }
    if ($PaneId.Trim()) { $State.workers[$WorkerId].pane_id = $PaneId.Trim() }
}

# Records that a worker's cleanup finished: its pane, workspace and copy are gone. The stage is left
# where it was - cleanup runs at `ready` or at `landed`, and both still say truly how far the work
# got - so this is a field beside the stage rather than a seventh stage every reader would have to
# learn. bin\Teardown.psm1 is the one writer.
function Set-CrewTornDown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    $State.workers[$WorkerId].torn_down_at = (Get-Date).ToUniversalTime().ToString('o')
}

# One more ticket or fix joining a session worker's branch, appended in order. Refused on a worker
# that is not a session worker - an ordinary record maps one worker to one ticket and gaining a list
# would change what every reader of it sees - and refused for an id already on the branch, because
# a title naming one id twice is a title nobody can trust.
function Add-CrewItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$Item,
        [Parameter(Mandatory)][string]$Kind
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    if ($Kind -notin $script:ValidKinds) {
        throw "Invalid kind '$Kind'. Must be one of: $($script:ValidKinds -join ', ')"
    }
    if ($Item -notmatch $script:HoldKeyPattern) {
        throw ("Invalid item id '$Item'. Must be slug-shaped: letters, digits, '.', '_' or '-', " +
               "and the first character must be a letter or a digit.")
    }
    $rec = $State.workers[$WorkerId]
    if (-not ($rec.ContainsKey('session') -and $rec.session -eq $true)) {
        throw ("Worker '$WorkerId' is not a session worker, so it carries one ticket and nothing " +
               "joins it. Dispatch the new work on its own, or record the session worker with -Session.")
    }
    $items = Get-CrewItems -State $State -WorkerId $WorkerId
    if (@($items | Where-Object { $_.id -eq $Item }).Count -gt 0) {
        throw "Item '$Item' is already on worker '$WorkerId''s branch."
    }
    $rec.items = @(@($rec.items) + @(@{ id = $Item; kind = $Kind }))
}

# Every item a worker carries, in order, as objects with `id` and `kind`. An ordinary record answers
# with its one ticket, so a caller never has to know which shape it is holding. A session record
# whose list cannot be read as that is refused by name: a title or a status line built from a guess
# would name work that is not on the branch, or leave out work that is.
function Get-CrewItems {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    $rec = $State.workers[$WorkerId]
    $out = [System.Collections.Generic.List[object]]::new()
    if (-not ($rec -is [System.Collections.IDictionary] -and $rec.Contains('items'))) {
        $out.Add([pscustomobject]@{ id = "$($rec.ticket)"; kind = "$($rec.kind)" })
        return , $out
    }
    foreach ($it in @($rec.items)) {
        if (-not ($it -is [System.Collections.IDictionary]) -or -not $it.Contains('id') -or
            -not $it.Contains('kind') -or "$($it.id)" -notmatch $script:HoldKeyPattern -or
            "$($it.kind)" -notin $script:ValidKinds) {
            throw ("Worker '$WorkerId' records an item list that cannot be read: every entry must " +
                   "carry an id and a kind of $($script:ValidKinds -join ' or ').")
        }
        $out.Add([pscustomobject]@{ id = "$($it.id)"; kind = "$($it.kind)" })
    }
    if ($out.Count -eq 0) {
        throw "Worker '$WorkerId' records an empty item list, so nothing says what rides its branch."
    }
    return , $out
}

# Re-records an existing worker after a relaunch or any other re-dispatch under the same id: where
# it now runs, on which branch, in which pane, and the new permission-file record for a checkout
# worker. Its items, its waiting_on and everything else it carried are kept - a re-dispatch is the
# same work, and Add-CrewWorker refuses the id as a duplicate and points here.
#
# THE RECORDED BASE MUST STAY THE REF THE BRANCH WAS CUT FROM, because the landing gate diffs
# against it. Dispatch-Worker resolves a base on every dispatch, but cuts a branch from it only when
# the branch does not exist yet; a re-dispatch that finds the branch - its worktree still registered,
# or the branch outliving it - checks it out where the earlier dispatch cut it. So the recorded base
# is replaced only when -BranchCut says this dispatch cut the branch, and then by the -Base it was
# cut from. Otherwise it is kept, and any -Base passed is not recorded: it was resolved fresh and
# the branch was not cut from it, so recording it would let the landing diff carry commits nobody
# in this work wrote. Keeping is the default because a relaunch reuses its branch, so a caller that
# says nothing gets the true answer.
function Set-CrewRelaunch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Branch,
        # The ref the branch was cut from. Recorded only with -BranchCut $true, which requires it.
        [string]$Base = '',
        # Dispatch-Worker's branchCut: whether that dispatch cut the branch from -Base.
        [bool]$BranchCut = $false,
        [string]$SettingsRecord = '',
        # The pane the re-dispatch started the worker in, as Dispatch-Worker returned it. Left off,
        # the pane already recorded is kept.
        [string]$PaneId = ''
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    $rec = $State.workers[$WorkerId]
    $checkout = $rec.ContainsKey('checkout') -and $rec.checkout -eq $true
    if ($checkout -and -not $SettingsRecord.Trim()) {
        throw ("Worker '$WorkerId' runs in the checkout, so its relaunch needs -SettingsRecord - " +
               "the record Dispatch-Worker returned as settingsRecord.")
    }
    if ($SettingsRecord.Trim() -and -not $checkout) {
        throw "Worker '$WorkerId' is not a checkout worker, so -SettingsRecord has nothing to replace."
    }
    if ($BranchCut -and -not $Base.Trim()) {
        throw ("-BranchCut says this dispatch cut a new branch for worker '$WorkerId', so it needs " +
               "-Base - the ref the branch was cut from, the dispatch result's base. Nothing was " +
               "changed.")
    }

    $rec.worktree      = $Worktree
    $rec.branch        = $Branch
    if ($BranchCut) { $rec.base = $Base.Trim() }
    $rec.stage         = 'dispatched'
    $rec.dispatched_at = (Get-Date).ToUniversalTime().ToString('o')
    if ($checkout) { $rec.settings_record = $SettingsRecord.Trim() }
    if ($PaneId.Trim()) { $rec.pane_id = $PaneId.Trim() }
}

# ---------------------------------------------------------------------------------------------
# THE WORKER'S CONVERSATION, so a relaunch in the same copy picks it back up instead of starting
# over and paying to read everything again.
#
# Claude Code keeps each session's transcript as a JSON lines file named `<session id>.jsonl`, in
# one folder per working directory under its config directory's `projects` folder: the directory's
# full path with every character that is not a letter or a digit turned into `-`. That name is
# Claude Code's own, read off its folders rather than documented, so a version that names them
# differently reads `none` here and every relaunch starts fresh - a run of `fresh` results is that
# to check first, not a fault elsewhere. A worker's copy
# is a folder nothing else runs in, so the newest transcript there is the worker's own
# conversation - six worker copies read on one day held exactly one each, review gate runs
# included. A checkout worker shares its folder with the King's own sessions, so its newest
# transcript may not be the worker's, and nothing here offers one for it.
#
# The id is taken from the file's content, decoded line by line with ConvertFrom-Json, and must
# match the file's own name. Anything else - a folder that cannot be listed, a file that cannot be
# opened, no line carrying an id, an id that is not the file's - reads `unreadable` with the reason,
# never as an id. No folder or no transcript reads `none`. Either way the relaunch starts fresh,
# which is what every relaunch did before this existed, so a wrong `none` costs only the re-read.
#
# `session_id` on the record is the id last read from the copy - written when a worker is paused
# and when a relaunch resumes it. Get-WorkerResumeSession prefers the copy's newest transcript over
# it, because a relaunch that fell back to a fresh start began a newer conversation the record does
# not name; the record is the fallback where the copy cannot be read and its transcript is still
# there. Start-WorkerRelaunch in bin\Teardown.psm1 is what acts on the answer.
# ---------------------------------------------------------------------------------------------

$script:SessionIdPattern = '\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z'

# Claude Code's `projects` folder: under CLAUDE_CONFIG_DIR where that is set, as its own
# documentation says, and under .claude in the home directory otherwise. Throws where
# Get-UserHomePath does.
function Get-ClaudeProjectsRoot {
    $dir = $env:CLAUDE_CONFIG_DIR
    if ([string]::IsNullOrWhiteSpace($dir)) { $dir = Join-Path (Get-UserHomePath) '.claude' }
    Join-Path $dir 'projects'
}

# The folder Claude Code keeps one working directory's transcripts in.
function Get-WorkerTranscriptFolder {
    param([Parameter(Mandatory)][string]$Copy, [Parameter(Mandatory)][string]$ProjectsRoot)
    Join-Path $ProjectsRoot ($Copy.TrimEnd('\', '/') -replace '[^A-Za-z0-9]', '-')
}

# The session id of the newest transcript in one copy's transcript folder:
#
#   .status      found | none | unreadable - exactly these three
#   .sessionId   the id, and '' unless found
#   .transcript  the file it came from, and '' unless found
#   .detail      what was read, or why nothing was
#
# -ProjectsRoot defaults to Claude Code's own; tests point it elsewhere. Never throws.
function Read-WorkerSessionId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Copy,
        [string]$ProjectsRoot = ''
    )

    $answer = {
        param($status, $detail, $id = '', $file = '')
        [pscustomobject]@{ status = $status; sessionId = $id; transcript = $file; detail = $detail }
    }

    try {
        if (-not $ProjectsRoot) { $ProjectsRoot = Get-ClaudeProjectsRoot }
    } catch {
        return & $answer 'unreadable' "where Claude Code keeps transcripts could not be read - $($_.Exception.Message)"
    }
    $folder = Get-WorkerTranscriptFolder -Copy $Copy -ProjectsRoot $ProjectsRoot
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        return & $answer 'none' "no transcript folder exists for the copy at $folder"
    }
    try {
        $files = @(Get-ChildItem -LiteralPath $folder -Filter '*.jsonl' -File -ErrorAction Stop |
                   Sort-Object LastWriteTimeUtc -Descending)
    } catch {
        return & $answer 'unreadable' "the transcript folder $folder could not be listed - $($_.Exception.Message)"
    }
    if ($files.Count -eq 0) { return & $answer 'none' "the transcript folder $folder holds no transcript" }

    $newest = $files[0]
    $id = ''
    try {
        # Shared read and write: a live worker is still appending to this file.
        $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $stream = [System.IO.FileStream]::new($newest.FullName, [System.IO.FileMode]::Open,
                                              [System.IO.FileAccess]::Read, $share)
        $reader = [System.IO.StreamReader]::new($stream)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if (-not $line.Trim()) { continue }
                $entry = $null
                try { $entry = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
                if ($entry -isnot [pscustomobject]) { continue }
                if ($entry.PSObject.Properties.Name -notcontains 'sessionId') { continue }
                $id = "$($entry.sessionId)"
                break
            }
        } finally {
            $reader.Dispose()
        }
    } catch {
        return & $answer 'unreadable' "the transcript $($newest.FullName) could not be read - $($_.Exception.Message)"
    }

    if (-not $id) {
        return & $answer 'unreadable' "the transcript $($newest.FullName) carries no session id on any line"
    }
    if ($id -notmatch $script:SessionIdPattern -or $id -ne $newest.BaseName) {
        return & $answer 'unreadable' ("the transcript $($newest.FullName) names session '$id', which is not " +
                                       'the id it is filed under')
    }
    & $answer 'found' "the newest transcript in the copy is session $id" $id $newest.FullName
}

# Records the conversation a relaunch should pick back up. Refuses anything that is not a session
# id, because the id is typed into a worker as `/resume <id>`.
function Set-CrewSessionId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$SessionId
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    if ($SessionId -notmatch $script:SessionIdPattern) {
        throw "'$SessionId' is not a session id, so it was not recorded for worker '$WorkerId'."
    }
    $State.workers[$WorkerId].session_id = $SessionId
}

# Whether a relaunch of one worker in its own copy resumes a conversation, and which:
#
#   .resume     true when there is a transcript to resume
#   .sessionId  the id to send as `/resume <id>`, and '' unless .resume
#   .source     copy (its newest transcript) | record (session_id, transcript still there) | ''
#   .detail     why, in one line - what the relaunch's result says
#
# The order and the reasons are the section above's. Throws only for a worker crew.json does not
# know.
function Get-WorkerResumeSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [string]$ProjectsRoot = ''
    )

    if (-not $State.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' not found." }
    $rec = $State.workers[$WorkerId]
    $answer = {
        param($resume, $id, $source, $detail)
        [pscustomobject]@{ resume = $resume; sessionId = $id; source = $source; detail = $detail }
    }

    if ($rec.ContainsKey('checkout') -and $rec.checkout -eq $true) {
        return & $answer $false '' '' ('it runs in the project''s own checkout, whose newest transcript ' +
                                       'may be another session''s, so it starts fresh')
    }

    $read = Read-WorkerSessionId -Copy "$($rec.worktree)" -ProjectsRoot $ProjectsRoot
    if ($read.status -eq 'found') {
        return & $answer $true $read.sessionId 'copy' "resuming session $($read.sessionId), the newest in its copy"
    }

    $recorded = if ($rec.ContainsKey('session_id')) { "$($rec.session_id)" } else { '' }
    if ($recorded -match $script:SessionIdPattern) {
        try {
            $root = if ($ProjectsRoot) { $ProjectsRoot } else { Get-ClaudeProjectsRoot }
        } catch {
            return & $answer $false '' '' ("starting fresh: whether recorded session $recorded still has a " +
                                           "transcript could not be checked - $($_.Exception.Message); and $($read.detail)")
        }
        $file = Join-Path (Get-WorkerTranscriptFolder -Copy "$($rec.worktree)" -ProjectsRoot $root) "$recorded.jsonl"
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            return & $answer $true $recorded 'record' ("resuming recorded session $recorded, whose transcript " +
                                                       "is still there ($($read.detail))")
        }
        return & $answer $false '' '' "starting fresh: recorded session $recorded has no transcript left, and $($read.detail)"
    }
    & $answer $false '' '' "starting fresh: $($read.detail)"
}

function Set-CrewWaitingOn {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        # The tasks-axi hold key the worker parked on. Setting it a second time replaces the
        # first: a worker parked twice is waiting on its newest decision, not on both.
        [Parameter(Mandatory)][string]$HoldKey
    )

    if (-not $State.workers.ContainsKey($WorkerId)) {
        throw "Worker '$WorkerId' not found."
    }
    if ($HoldKey -notmatch $script:HoldKeyPattern) {
        throw ("Invalid hold key '$HoldKey'. Must be slug-shaped: letters, digits, '.', '_' or " +
               "'-', and the first character must be a letter or a digit.")
    }

    $State.workers[$WorkerId].waiting_on = $HoldKey
}

function Set-CrewStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$Stage
    )

    if ($Stage -notin $script:ValidStages) {
        throw "Invalid stage '$Stage'. Must be one of: $($script:ValidStages -join ', ')"
    }
    if (-not $State.workers.ContainsKey($WorkerId)) {
        throw "Worker '$WorkerId' not found."
    }

    $State.workers[$WorkerId].stage = $Stage
    if ($Stage -eq 'landed') { $State.workers[$WorkerId].landed = $true }
}

# Whether a stage is over - nothing left running and nothing waiting on the King. Anything else,
# including a stage this module does not know, is not over, so an unreadable stage is listed
# rather than hidden.
function Test-CrewStageOver {
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Stage)

    "$Stage" -in $script:OverStages
}

function Get-CrewWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$WorkerId
    )
    if ($State.workers.ContainsKey($WorkerId)) { $State.workers[$WorkerId] } else { $null }
}

function Get-CrewByStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$Stage
    )
    # Returned whole under statute's collection-return rule: a bare return would hand back the
    # one hashtable alone, and .Count would report its key count instead of 1.
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($id in $State.workers.Keys) {
        if ($State.workers[$id].stage -eq $Stage) {
            $w = $State.workers[$id].Clone()
            $w['id'] = $id
            $out.Add($w)
        }
    }
    return , $out
}

function Save-CrewState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$Path
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $State | ConvertTo-Json -Depth 10 | Set-Content -Path $Path -Encoding utf8
}

function Import-CrewState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path $Path)) { return New-CrewState }

    $raw = Get-Content -Path $Path -Raw | ConvertFrom-Json -AsHashtable
    if (-not $raw.ContainsKey('workers') -or $null -eq $raw.workers) { $raw.workers = @{} }

    # Every record carries waiting_on whether or not it was written with one. A file saved before
    # the field existed would otherwise give a reader a third case - absent, as distinct from set
    # and null - and a third case is the thing this field was added to stop existing. Normalising
    # on the way in leaves exactly two.
    foreach ($id in @($raw.workers.Keys)) {
        $rec = $raw.workers[$id]
        if ($rec -is [hashtable] -and -not $rec.ContainsKey('waiting_on')) { $rec.waiting_on = $null }
    }

    $raw
}

# ---------------------------------------------------------------------------------------------
# Stale records and the archive - the header owns the rule.
# ---------------------------------------------------------------------------------------------

# The archive's path: `crew-archive.json` beside the crew.json at -StatePath. One owner of the name,
# so every reader of the archive finds the same file for the same crew.json.
function Get-CrewArchivePath {
    [CmdletBinding()]
    param([string]$StatePath = (Join-Path (Get-KingshandHome) 'state' 'crew.json'))
    Join-Path (Split-Path -Parent $StatePath) $script:ArchiveLeaf
}

# The archive as a hashtable - `kind` and `workers`, each archived record keyed by
# `<id>@<archived_at>` and carrying `id`, `archived_at` and `archive_reason` beside its own fields.
# An absent file is an empty archive, which is the ordinary state before anything has been moved. A file that is there and is not this module's own - it will
# not parse, or it carries no archive marker - throws naming why, because it is never read as empty
# and never written over.
function Import-CrewArchive {
    [CmdletBinding()]
    param([string]$ArchivePath = (Get-CrewArchivePath))

    if (-not (Test-Path -LiteralPath $ArchivePath)) { return @{ kind = $script:ArchiveKind; workers = @{} } }
    if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) {
        throw "The archive path $ArchivePath is not a file, so it is not a crew archive."
    }
    $raw = $null
    try {
        $text = Get-Content -LiteralPath $ArchivePath -Raw -ErrorAction Stop
        $raw  = $text | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch {
        throw "The archive at $ArchivePath could not be read as JSON, so it is not read as empty: $($_.Exception.Message)"
    }
    if (-not ($raw -is [hashtable]) -or -not $raw.ContainsKey('kind') -or "$($raw.kind)" -ne $script:ArchiveKind -or
        -not $raw.ContainsKey('workers') -or -not ($raw.workers -is [hashtable])) {
        throw ("The file at $ArchivePath is not a crew archive this module wrote - it carries no " +
               "'$($script:ArchiveKind)' marker - so it is neither read nor written over.")
    }
    foreach ($key in $raw.workers.Keys) {
        $e = $raw.workers[$key]
        if (-not ($e -is [System.Collections.IDictionary]) -or -not $e.Contains('id') -or -not "$($e['id'])".Trim()) {
            throw ("The archive at $ArchivePath holds an entry under '$key' that is not a record carrying " +
                   "its own id, so the archive is neither read nor written over.")
        }
    }
    $raw
}

# When a record was dispatched, as a UTC DateTimeOffset, or $null where it cannot be read.
# ConvertFrom-Json hands an ISO stamp back as a DateTime, and a hand-edited one may still be text.
function Get-CrewDispatchedAt {
    param($Record)
    $v = $null
    if ($Record -is [System.Collections.IDictionary] -and $Record.Contains('dispatched_at')) { $v = $Record['dispatched_at'] }
    if ($v -is [datetimeoffset]) { return $v.ToUniversalTime() }
    if ($v -is [datetime]) {
        if ($v.Kind -eq [DateTimeKind]::Unspecified) { $v = [datetime]::SpecifyKind($v, [DateTimeKind]::Utc) }
        return ([datetimeoffset]$v).ToUniversalTime()
    }
    $parsed = [datetimeoffset]::MinValue
    if ("$v".Trim() -and [datetimeoffset]::TryParse("$v", [Globalization.CultureInfo]::InvariantCulture,
                                                   [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    $null
}

# The liveness read, taken from the caller or from herdr, and refused when it cannot be acted on.
# Returns the set of herdr agent names that are live.
function Get-CrewLiveNames {
    param($Liveness, [Parameter(Mandatory)][string]$Action)

    if ($null -eq $Liveness) { $Liveness = Get-HerdrLiveness }
    $state = "$($Liveness.state)"
    if ($state -notin @('live', 'none')) {
        $why = if ($Liveness.PSObject.Properties['evidence'] -and "$($Liveness.evidence)") { "$($Liveness.evidence)" } else { "it read '$state'" }
        throw "Whether any worker is live could not be read, so $Action - $why"
    }
    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($a in @($Liveness.workers)) {
        if ($null -ne $a -and $a.PSObject.Properties['name'] -and "$($a.name)") { $null = $names.Add("$($a.name)") }
    }
    , $names
}

# Whether one worker id is among the live herdr names. An id herdr can never have known - one with
# no letter in it - is not live.
function Test-CrewIdLive {
    param([string]$WorkerId, $LiveNames)
    $name = $null
    try { $name = ConvertTo-HerdrAgentName -Name $WorkerId } catch { $name = $null }
    [bool]($name -and $LiveNames.Contains($name))
}

# Every stale record, by the header's rule, each with its evidence and its class:
#
#   .id .ticket .repo .stage   from the record
#   .dispatchedAt .ageDays     when it was dispatched, in UTC, and how many whole days ago
#   .tornDown                  a cleanup is recorded on it
#   .checkout                  it ran in the project's own checkout
#   .worktree                  the copy path the record names
#   .copyOnDisk                $true or $false; $null for a checkout worker or a path that cannot
#                              be tested, neither of which says anything about a copy
#   .hasReport                 data\<id>\report.md is on disk
#   .waitingOn                 the hold key it last parked on, or ''
#   .class .why                auto or ask, and the evidence that decided it
#
# Throws, naming the read, when liveness is unknown - never an empty list standing in for "could
# not tell". Read-only: it writes nothing anywhere.
function Get-CrewStale {
    [CmdletBinding()]
    param(
        [string]$StatePath = (Join-Path (Get-KingshandHome) 'state' 'crew.json'),
        [string]$DataPath  = (Join-Path (Get-KingshandHome) 'data'),
        # A Get-HerdrLiveness answer, for a caller that has one already. Left off, herdr is read.
        $Liveness = $null
    )

    $live  = Get-CrewLiveNames -Liveness $Liveness -Action 'no record is called stale'
    $state = Import-CrewState -Path $StatePath
    $now   = [datetimeoffset]::UtcNow
    $out   = [System.Collections.Generic.List[object]]::new()

    foreach ($id in @($state.workers.Keys | Sort-Object)) {
        $rec = $state.workers[$id]
        if (-not ($rec -is [System.Collections.IDictionary])) { continue }
        $stage = if ($rec.Contains('stage')) { "$($rec['stage'])" } else { '' }
        if (Test-CrewStageOver -Stage $stage) { continue }
        if (Test-CrewIdLive -WorkerId $id -LiveNames $live) { continue }
        $at = Get-CrewDispatchedAt -Record $rec
        if ($null -eq $at) { continue }
        $age = ($now - $at).TotalDays
        if ($age -le $script:StaleAfterDays) { continue }

        $field    = { param($k) if ($rec.Contains($k) -and $null -ne $rec[$k]) { "$($rec[$k])" } else { '' } }
        $tornDown = [bool](& $field 'torn_down_at')
        $checkout = (& $field 'checkout') -eq 'True'
        $worktree = & $field 'worktree'
        $waiting  = & $field 'waiting_on'
        $onDisk   = $null
        if (-not $checkout -and $worktree) {
            try { $onDisk = [bool](Test-Path -LiteralPath $worktree) } catch { $onDisk = $null }
        }
        $hasReport = $false
        try { $hasReport = [bool](Test-Path -LiteralPath (Join-Path (Join-Path $DataPath $id) 'report.md') -PathType Leaf) } catch { }

        $class = 'ask'
        $why = if ($waiting) { "parked on decision $waiting - read its hold in the queue first" }
               elseif ($tornDown) { $class = 'auto'; 'cleanup recorded' }
               elseif ($onDisk -eq $false) { $class = 'auto'; 'copy already gone from disk' }
               elseif ($checkout) { 'checkout worker with no cleanup recorded' }
               elseif ($null -eq $onDisk) { 'copy path could not be read' }
               else { 'copy still on disk' }

        $out.Add([pscustomobject]@{
            id           = $id
            ticket       = & $field 'ticket'
            repo         = & $field 'repo'
            stage        = $stage
            dispatchedAt = $at.ToString('o')
            ageDays      = [int][Math]::Floor($age)
            tornDown     = $tornDown
            checkout     = $checkout
            worktree     = $worktree
            copyOnDisk   = $onDisk
            hasReport    = $hasReport
            waitingOn    = $waiting
            class        = $class
            why          = $why
        })
    }
    return , $out
}

# Writes JSON to a file through a temporary sibling and a rename, so a write that dies part way
# leaves the old file whole rather than half of a new one.
function Write-CrewJsonFile {
    param([Parameter(Mandatory)]$Value, [Parameter(Mandatory)][string]$Path)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = "$Path.tmp-$([guid]::NewGuid().ToString('n'))"
    try {
        $Value | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp -Encoding utf8 -ErrorAction Stop
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# Moves one record out of crew.json into the archive, with -Reason and the time it moved. The
# header owns when, and every refusal throws naming its cause with both files left as they were.
#
#   .id .archivedAt .reason .archivePath .key
function Move-CrewToArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$Reason,
        [string]$StatePath = (Join-Path (Get-KingshandHome) 'state' 'crew.json'),
        # Left off, the archive beside -StatePath, which is the one the readers find.
        [string]$ArchivePath = '',
        # The data\ directory Get-CrewStale reads for its evidence when deciding the id is stale.
        [string]$DataPath    = (Join-Path (Get-KingshandHome) 'data'),
        # A Get-HerdrLiveness answer, for a caller that has one already. Left off, herdr is read.
        $Liveness = $null
    )

    if (-not $Reason.Trim()) { throw 'A move needs a reason - say why this record is being archived.' }
    if (-not $ArchivePath) { $ArchivePath = Get-CrewArchivePath -StatePath $StatePath }
    if (Test-SamePath $ArchivePath $StatePath) {
        throw "The archive path is crew.json itself ($StatePath), so nothing was moved."
    }
    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        throw "There is no crew.json at $StatePath, so there is no record to move."
    }

    $archive = Import-CrewArchive -ArchivePath $ArchivePath
    $state = Import-CrewState -Path $StatePath
    if (-not $state.workers.ContainsKey($WorkerId)) { throw "Worker '$WorkerId' is not in $StatePath, so there is nothing to move." }
    $dispatchedAt = Get-CrewDispatchedAt -Record $state.workers[$WorkerId]
    if ($null -ne $dispatchedAt) {
        foreach ($e in $archive.workers.Values) {
            if ("$($e['id'])" -cne $WorkerId) { continue }
            $eAt = Get-CrewDispatchedAt -Record $e
            if ($null -ne $eAt -and $eAt -eq $dispatchedAt) {
                throw ("Worker '$WorkerId' dispatched at $($dispatchedAt.ToString('o')) is already in the archive at " +
                       "$ArchivePath - an earlier move stopped after writing the archive. Nothing was moved.")
            }
        }
    }

    if ($null -eq $Liveness) { $Liveness = Get-HerdrLiveness }
    $live = Get-CrewLiveNames -Liveness $Liveness -Action "worker '$WorkerId' was not moved"
    if (Test-CrewIdLive -WorkerId $WorkerId -LiveNames $live) {
        throw "Worker '$WorkerId' reads live in herdr, so it is not archived. A live worker is never moved."
    }
    $stale = Get-CrewStale -StatePath $StatePath -DataPath $DataPath -Liveness $Liveness
    if (-not @($stale | Where-Object { $_.id -ceq $WorkerId })) {
        throw ("Worker '$WorkerId' is not stale by Get-CrewStale - unfinished, not live and over a week old - " +
               "so it is not archived. Nothing was moved.")
    }

    $at  = (Get-Date).ToUniversalTime().ToString('o')
    $key = "$WorkerId@$at"
    if ($archive.workers.ContainsKey($key)) {
        throw "The archive at $ArchivePath already holds an entry under '$key', so nothing was moved."
    }
    $rec = $state.workers[$WorkerId]
    $rec.id             = $WorkerId
    $rec.archived_at    = $at
    $rec.archive_reason = $Reason.Trim()
    $archive.workers[$key] = $rec
    # The archive first: a move that stops here leaves the record in both files, never in neither.
    Write-CrewJsonFile -Value $archive -Path $ArchivePath
    $state.workers.Remove($WorkerId)
    Write-CrewJsonFile -Value $state -Path $StatePath

    [pscustomobject]@{ id = $WorkerId; archivedAt = $at; reason = $Reason.Trim(); archivePath = $ArchivePath; key = $key }
}

Export-ModuleMember -Function New-CrewState, Add-CrewWorker, Set-CrewStage, Test-CrewStageOver, Set-CrewWaitingOn,
                              Get-CrewWorker, Get-CrewByStage, Save-CrewState, Import-CrewState,
                              Add-CrewItem, Get-CrewItems, Set-CrewRelaunch, Set-CrewTornDown,
                              Get-CrewStale, Move-CrewToArchive, Get-CrewArchivePath, Import-CrewArchive,
                              Read-WorkerSessionId, Set-CrewSessionId, Get-WorkerResumeSession
