#Requires -Version 7.0
<#
.SYNOPSIS
  Joins crew.json (our intent) with herdr's agent list (live truth).
.DESCRIPTION
  Where the two disagree, herdr wins for liveness and crew.json wins for intent. A worker present
  in crew.json but absent from herdr has ended - live is false.

  crew.json stores the kingshand id; herdr only ever knows the normalised name that
  ConvertTo-HerdrAgentName derives from it, so the join is made on the normalised form. A worker
  recorded before the herdr port carries a supervisor-minted id that was never a herdr name, and it
  correctly reads as not live.

  AGENT STATE IS HERDR'S VOCABULARY, NOT THE OLD ONE, and the two do not line up. `claude agents
  --json` reported `done` for a worker that had finished. herdr reports one of idle, working,
  blocked, done or unknown, and its `idle` is the state a worker sits in whenever it is not
  mid-turn - which includes the seconds between `agent start` and the brief being submitted. So
  `idle` is NOT a completion signal: read as the old `done`, every worker would look finished the
  moment it started. Completion under herdr is an event, not a state you can sample. The words are
  therefore kept as herdr's own rather than translated into a vocabulary that no longer means what
  it used to.

  `agentState` IS CORRECTED BY THE WORKER'S SCREEN, not copied from herdr's answer. herdr 0.8.2
  with manifest 2026.08.21.1 was measured on this machine reporting `idle` for a worker sitting on
  an unanswered AskUserQuestion menu, and `done` for that same still-blocked worker minutes later
  while a genuinely finished worker reported `idle` - the two states inverted. So this reads
  Get-HerdrAgentState, which is the one place that correction lives, and a worker whose screen
  shows a prompt reports `blocked` whatever herdr calls it.

  `waitingOn` is crew.json's `waiting_on` pointer passed straight through: the tasks-axi hold key
  the worker parked on, or the empty string when no park has been recorded on this record - which
  never means there is nothing to answer, since only a Hand who has read the report ever writes it.
  It is never cleared, so a key here says which decision that worker stopped on, NOT that it is
  still stopped - whether the decision is still outstanding is the hold's own state and this row
  does not read the queue.
  Liveness cannot answer any of it: a parked worker's turn ended cleanly, so it reads `idle`
  exactly like a finished one. It is intent, so crew.json owns it and herdr is never consulted.

  `session`, `items` and `itemsError` say what rides a worker's branch, read through Crew.psm1's
  Get-CrewItems. A `fief` session's warm worker is one row with every id in order; any other worker
  is `session` false with its one ticket. A list that cannot be read leaves `items` empty and says
  why in `itemsError`, so an unreadable record is never shown as a worker with nothing on it.

  `over` is $true where the stage is over - `landed`, `failed` or `reported` - read through
  Crew.psm1's Test-CrewStageOver, which owns that list. Every other stage reads $false.

  `archived` is $false on every row from crew.json. The archive beside it - records moved out as
  stale, which Crew.psm1's header owns - is read only with -IncludeArchive, and then each of its
  records is one more row with `archived` $true. An archived row is never joined with herdr: it
  always reads not live with no agent state, because a record is archived only when it is not
  live. Without the switch the archive file is not opened at all.
#>
[CmdletBinding()]
param([string]$StatePath, [switch]$IncludeArchive)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\Paths.psm1" -Force
Import-Module "$PSScriptRoot\Crew.psm1" -Force
Import-Module "$PSScriptRoot\Herdr.psm1" -Force

# Resolved in the body rather than as a parameter default: the root comes from Get-KingshandHome,
# which is the one place that decision is made, and a param default cannot call it.
if (-not $StatePath) { $StatePath = Join-Path (Get-KingshandHome) 'state' 'crew.json' }

$state = Import-CrewState -Path $StatePath

# Each record to join, with whether it came from the archive. A record the archive cannot be read
# for throws here rather than being left out, which would read as nothing archived.
$sources = [System.Collections.Generic.List[object]]::new()
foreach ($id in $state.workers.Keys) { $sources.Add(@($id, $state, $false)) }
if ($IncludeArchive) {
    $archive = Import-CrewArchive -ArchivePath (Get-CrewArchivePath -StatePath $StatePath)
    foreach ($id in $archive.workers.Keys) { $sources.Add(@($id, $archive, $true)) }
}

# ONE presence call for the whole join, and none at all when there are no workers to join it to.
# This is what says which workers herdr knows about; what state each one is really in is corrected
# per live worker below.
$agents = @()
if ($state.workers.Count -gt 0) {
    # Get-HerdrAgents already swallows herdr's own errors and returns an empty list, so a server
    # that is not running reads as no live agents - which is the truth: herdr's panes die with it.
    # A herdr that is not installed at all still throws, and that is deliberate: reporting every
    # worker as dead because the tool is missing would be a confident lie. A herdr binary on a
    # different version from its running server throws for the same reason; Herdr.psm1 owns it.
    #
    # Assigned, never wrapped in @() - statute's collection-return rule. @() would nest the list a
    # second time and every worker would then fail to match an agent that is right there.
    $agents = Get-HerdrAgents
}

# The rows come back as one list under statute's collection-return rule, so a caller assigns them.
$rows = [System.Collections.Generic.List[object]]::new()
foreach ($src in $sources) {
    $key = $src[0]; $from = $src[1]; $archived = $src[2]
    $w = $from.workers[$key]
    $id = if ($archived) { "$($w['id'])" } else { $key }

    # An id with no letter in it cannot name a herdr agent at all, so normalisation refuses. That
    # is a worker herdr can never have known - it reads as not live, and it must not take the rest
    # of the fleet's status down with it.
    $herdrName = $null
    if (-not $archived) {
        try { $herdrName = ConvertTo-HerdrAgentName -Name $id } catch { $herdrName = $null }
    }

    $a = $null
    if ($herdrName) {
        $a = $agents |
             Where-Object { $_.PSObject.Properties.Name -contains 'name' -and $_.name -eq $herdrName } |
             Select-Object -First 1
    }

    # The corrected state, read only for a worker herdr actually knows. It costs an extra
    # `agent get` and a live screen read PER LIVE WORKER, and that is worth paying: the row this
    # produces is what `muster` and `survey` route on, and the failure it prevents is the Hand
    # being told a worker waiting on a human has finished - then tearing down its worktree and
    # reporting work nobody did. A worker herdr has never heard of has no screen to read and
    # cannot be sitting on a prompt, so a dead or pre-herdr worker adds no calls at all.
    $liveState = ''
    if ($a) {
        # Never `$a.agent_status`. Get-HerdrAgentState is the one owner of the correction, and a
        # second reader of the raw word is how one of them silently goes back to being wrong.
        $corrected = Get-HerdrAgentState -Name $id
        # $null means the agent went away between the list call and this read. That is unknown,
        # not finished, so it reports nothing rather than the stale word being corrected.
        if ($corrected) { $liveState = "$corrected" }
    }

    # Get-CrewItems owns both record shapes and refuses a list it cannot read; that refusal is
    # carried on the row rather than taking down the status of every other worker.
    $items = @(); $itemsError = ''
    try { $items = @(foreach ($it in (Get-CrewItems -State $from -WorkerId $key)) { $it.id }) }
    catch { $itemsError = $_.Exception.Message }

    $rows.Add([PSCustomObject]@{
        id          = $id
        ticket      = $w.ticket
        repo        = $w.repo
        stage       = $w.stage
        live        = [bool]$a
        # herdr's state word corrected by the worker's screen - see the header.
        agentState  = $liveState
        # The nearest thing herdr has to the old free-text status line. Its agent record carries a
        # state and a title and nothing else; the worker's actual words come from Read-HerdrAgent.
        agentStatus = if ($a -and $a.title) { "$($a.title)" } else { '' }
        # crew.json's own pointer, appended last so no existing field moves. Import-CrewState
        # guarantees the key on every record, so this is set or empty and never absent. Which
        # decision, never whether it is still owed - see the header.
        waitingOn   = if ($w.waiting_on) { "$($w.waiting_on)" } else { '' }
        # A `fief` session's warm worker is ONE row carrying every id on its branch, in order. An
        # ordinary worker reads `session` false and its one ticket. These come last for the same
        # reason waitingOn does: no existing field moves.
        session     = [bool]($w.ContainsKey('session') -and $w.session -eq $true)
        items       = $items
        # Why the list could not be read, or the empty string. A list that cannot be read is said
        # to be unreadable rather than shown as empty, which would read as nothing on the branch.
        itemsError  = $itemsError
        # Whether the stage is over - `landed`, `failed` or `reported`. Crew.psm1's
        # Test-CrewStageOver owns the list; appended last so no existing field moves.
        over        = (Test-CrewStageOver -Stage "$($w.stage)")
        # From the archive rather than crew.json - see the header. Appended last, like over.
        archived    = $archived
    })
}

return , $rows
