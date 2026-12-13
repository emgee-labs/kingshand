#Requires -Version 7.0

# The Stop hook that asks the Hand to run `chronicle` before its context compacts.
#
# CLAUDE.md says to run chronicle before a context compaction, and nothing used to make that
# happen, so a long Hand session could compact and lose whatever lived only in the conversation.
# This runs at every turn end. Once the session's context is at or over a token line, it blocks
# that one turn end and asks the Hand to run chronicle and then carry on - once per crossing.
#
# WHERE IT SPEAKS. Only in the Hand's own checkout. A `fief` worker runs in that same checkout
# and cannot be told apart from the Hand here, so the request itself tells a worker to ignore it.
# `.claude\settings.json` is tracked, so this hook is in every worker's copy of the repository and
# in the review gate's checkout too, and none of those may ever see a block. It stays silent
# unless CLAUDE_PROJECT_DIR names the same place as this installation's root (`Test-SamePath` in
# Paths.psm1), and also wherever that place is a linked git worktree - `.git` there is a file -
# because a copy with KINGSHAND_HOME unset derives its root from this script's own location,
# which is always its own project directory.
#
# THE STATE FILE is `state\chronicle-guard.json` under the root. Absent means on, at the default
# line. Its keys, every one optional:
#
#   enabled    false turns the guard off. The Hand writes it only on the King's word.
#   threshold  the token line, a whole number above zero. Default $DefaultThreshold below.
#   crossings  written by this script alone: one entry per session it has asked, keyed by the
#              session id, each { boundary }. Only the $MaxSessions newest sessions are kept.
#
# A file that is there but is not that record - not JSON, not an object, a key it does not know,
# a value of the wrong type - is unreadable, and the guard does nothing at all: no block and no
# write. It never overwrites a file it does not own, and it writes no other path.
#
# THE READING. The hook payload on stdin carries `transcript_path` and `session_id`. The last
# $TailBytes bytes of the transcript are decoded as JSON lines with ConvertFrom-Json - the first
# line is dropped when the read starts mid-file - and the newest assistant `usage` reading is the
# context size: input plus cache-creation plus cache-read tokens. A line that will not decode makes
# the whole tail unreadable, and the guard does nothing.
#
# ONCE PER CROSSING, PER SESSION. Having asked, it records the crossing against that session and
# stays quiet in it until it re-arms, which happens when the newest reading drops below two-thirds
# of the line, or when the transcript shows a compaction boundary newer than the one recorded with
# the crossing. A session it has not asked starts armed. Crossings are kept per session so two
# sessions open in the same checkout never re-arm each other.
# The compaction re-arm is there because on this machine a compacted Hand session can come back at
# more than two-thirds of the line, and would otherwise never be asked again in that session.
# It deliberately does NOT read the payload's `stop_hook_active`: the recorded crossing is what
# stops a loop, and gating on that flag misses a crossing that lands on a turn the hook continued.
#
# A CHRONICLE RUN COUNTS. Chronicle run as a `Skill` tool call or typed as `/chronicle`, while the
# context is over the line and since the last reading under it, consumes the crossing: the guard
# records it without asking, because the work it would ask for is already done. A typed command is
# recognised by the exact literal `<command-name>/chronicle</command-name>` in a decoded user
# record's content - one fixed token, never a parse of the text around it.
#
# FAILURE. Every failure exits 0 without blocking and writes one line to stderr naming it. A guard
# that blocks on its own error is a Hand that cannot finish a turn.
#
# Output: nothing, or on a block one JSON object on stdout - {"decision":"block","reason":"..."}.

[CmdletBinding()]
param(
    # The hook payload. Read from stdin when not given, which is how the hook calls it.
    [string]$Payload
)

Set-StrictMode -Version Latest

$DefaultThreshold = 175000
$TailBytes        = 4MB
$StateFileName    = 'chronicle-guard.json'
$MaxSessions      = 16
$CommandToken     = '<command-name>/chronicle</command-name>'
$PayloadGiven     = $PSBoundParameters.ContainsKey('Payload')

function Write-GuardNote {
    param([string]$Why)
    [Console]::Error.WriteLine("chronicle guard: $Why - not asking.")
}

# A property's value, or $null where the object has no such property. StrictMode throws on a
# missing property, and transcript records carry different keys by type.
function Get-Prop {
    param($Object, [string]$Name)
    if ($Object -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

# The state record, or a reason it is not one. Absent is the default record, never an error.
function Read-GuardState {
    param([string]$Path)

    $state = [ordered]@{ enabled = $true; threshold = $DefaultThreshold; crossings = [ordered]@{} }
    if (-not (Test-Path -LiteralPath $Path)) { return @{ ok = $true; state = $state; set = @() } }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{ ok = $false; why = "$Path is not a file" }
    }
    try {
        $text = [IO.File]::ReadAllText($Path)
        $doc  = $text | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch {
        return @{ ok = $false; why = "$Path is not readable JSON" }
    }
    if ($doc -isnot [System.Collections.IDictionary]) {
        return @{ ok = $false; why = "$Path does not hold a JSON object" }
    }
    foreach ($key in $doc.Keys) {
        if ($key -notin 'enabled', 'threshold', 'crossings') {
            return @{ ok = $false; why = "$Path carries a key this guard does not own: $key" }
        }
    }
    if ($doc.Contains('enabled')) {
        if ($doc['enabled'] -isnot [bool]) {
            return @{ ok = $false; why = "$Path has an enabled that is not true or false" }
        }
        $state.enabled = $doc['enabled']
    }
    if ($doc.Contains('threshold')) {
        $t = $doc['threshold']
        if (($t -isnot [int] -and $t -isnot [long]) -or $t -le 0) {
            return @{ ok = $false
                      why = "$Path has a threshold that is not a whole number above zero" }
        }
        $state.threshold = [long]$t
    }
    if ($doc.Contains('crossings')) {
        $all = $doc['crossings']
        if ($all -isnot [System.Collections.IDictionary]) {
            return @{ ok = $false; why = "$Path has crossings that are not this guard's record" }
        }
        foreach ($id in $all.Keys) {
            $c = $all[$id]
            if ($c -isnot [System.Collections.IDictionary] -or
                ($null -ne $c['boundary'] -and $c['boundary'] -isnot [string])) {
                return @{ ok = $false; why = "$Path has crossings that are not this guard's record" }
            }
            $state.crossings[$id] = [ordered]@{ boundary = $c['boundary'] }
        }
    }
    @{ ok = $true; state = $state; set = @($doc.Keys | Where-Object { $_ -ne 'crossings' }) }
}

# Written whole to a temp file beside it and moved over it, so a killed process never leaves a
# half-written record that every later call would read as unreadable. Only the keys the file
# already set are carried, so a default this script holds is never frozen into the file.
function Save-GuardState {
    param([string]$Path, $State, [string[]]$Set)
    $record = [ordered]@{}
    foreach ($k in $Set) { $record[$k] = $State[$k] }
    $record['crossings'] = $State['crossings']
    $dir = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
    }
    $temp = "$Path.$PID.tmp"
    [IO.File]::WriteAllText($temp, ($record | ConvertTo-Json -Depth 4))
    Move-Item -LiteralPath $temp -Destination $Path -Force -ErrorAction Stop
}

# The last $TailBytes of the transcript as decoded records, or $null where any line will not decode.
function Read-TranscriptTail {
    param([string]$Path)

    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                              [IO.FileShare]::ReadWrite)
    try {
        $start = [Math]::Max(0, $stream.Length - $TailBytes)
        $null  = $stream.Seek($start, [IO.SeekOrigin]::Begin)
        $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false))
        $text  = $reader.ReadToEnd()
    } finally { $stream.Dispose() }

    $lines = $text.Split("`n")
    $from  = if ($start -gt 0) { 1 } else { 0 }
    $records = [System.Collections.Generic.List[object]]::new()
    for ($i = $from; $i -lt $lines.Count; $i++) {
        $line = $lines[$i].TrimEnd("`r")
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $records.Add(($line | ConvertFrom-Json -Depth 100 -ErrorAction Stop)) }
        catch { return $null }
    }
    return , $records
}

# True when a decoded record is chronicle being run, either way it can be.
function Test-ChronicleRun {
    param($Record)

    $message = Get-Prop $Record 'message'
    $content = Get-Prop $message 'content'
    switch (Get-Prop $Record 'type') {
        'assistant' {
            foreach ($item in @($content)) {
                if ((Get-Prop $item 'type') -eq 'tool_use' -and (Get-Prop $item 'name') -eq 'Skill' -and
                    (Get-Prop (Get-Prop $item 'input') 'skill') -eq 'chronicle') { return $true }
            }
        }
        'user' {
            $texts = if ($content -is [string]) { @($content) }
                     else { @(@($content) | Where-Object { (Get-Prop $_ 'type') -eq 'text' } |
                              ForEach-Object { Get-Prop $_ 'text' } | Where-Object { $_ -is [string] }) }
            foreach ($t in $texts) { if ($t.Contains($CommandToken)) { return $true } }
        }
    }
    $false
}

function Invoke-Guard {
    Import-Module (Join-Path $PSScriptRoot 'Paths.psm1') -ErrorAction Stop
    $root = Get-KingshandHome

    $project = $env:CLAUDE_PROJECT_DIR
    if (-not (Test-SamePath $project $root)) { return }
    if (Test-Path -LiteralPath (Join-Path $project '.git') -PathType Leaf) { return }

    $statePath = Join-Path (Join-Path $root 'state') $StateFileName
    $read = Read-GuardState $statePath
    if (-not $read.ok) { Write-GuardNote $read.why; return }
    $state = $read.state
    if (-not $state.enabled) { return }
    $line = [long]$state.threshold

    $text = if ($script:PayloadGiven) { $script:Payload } else { [Console]::In.ReadToEnd() }
    try { $hook = $text | ConvertFrom-Json -ErrorAction Stop }
    catch { Write-GuardNote 'the hook payload is not JSON'; return }
    $transcript = Get-Prop $hook 'transcript_path'
    $session    = Get-Prop $hook 'session_id'
    if ($transcript -isnot [string] -or [string]::IsNullOrWhiteSpace($transcript)) {
        Write-GuardNote 'the hook payload names no transcript'; return
    }
    if ($session -isnot [string] -or [string]::IsNullOrWhiteSpace($session)) {
        Write-GuardNote 'the hook payload names no session'; return
    }
    if (-not (Test-Path -LiteralPath $transcript -PathType Leaf)) {
        Write-GuardNote "the transcript $transcript is not there"; return
    }

    $records = Read-TranscriptTail $transcript
    if ($null -eq $records) {
        Write-GuardNote 'a line of the transcript tail will not decode as JSON'; return
    }

    $tokens   = $null
    $boundary = $null
    $ranSinceUnder = $false
    foreach ($r in $records) {
        if ((Get-Prop $r 'isSidechain') -eq $true) { continue }
        $type = Get-Prop $r 'type'
        if ($type -eq 'system' -and (Get-Prop $r 'subtype') -eq 'compact_boundary') {
            $boundary = Get-Prop $r 'uuid'
            $ranSinceUnder = $false
            continue
        }
        if (Test-ChronicleRun $r) { $ranSinceUnder = $true }
        if ($type -ne 'assistant') { continue }
        $message = Get-Prop $r 'message'
        $usage   = Get-Prop $message 'usage'
        if ($null -eq $usage -or (Get-Prop $message 'model') -eq '<synthetic>') { continue }
        $sum = 0L
        foreach ($k in 'input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens') {
            $v = Get-Prop $usage $k
            if ($null -ne $v) { $sum += [long]$v }
        }
        if ($sum -le 0) { continue }
        $tokens = $sum
        if ($sum -lt $line) { $ranSinceUnder = $false }
    }
    if ($null -eq $tokens) {
        Write-GuardNote 'the transcript tail holds no context reading'; return
    }

    # Re-arm first, so a crossing after a compaction is judged afresh.
    $before   = $state.crossings | ConvertTo-Json -Compress -Depth 4
    $crossing = $state.crossings[$session]
    if ($null -ne $crossing) {
        $rearm = ($tokens * 3 -lt $line * 2) -or
                 ($null -ne $boundary -and $boundary -ne $crossing.boundary)
        if ($rearm) { $crossing = $null; $state.crossings.Remove($session) }
    }

    $ask = $false
    if ($null -eq $crossing -and $tokens -ge $line) {
        $state.crossings[$session] = [ordered]@{ boundary = $boundary }
        while ($state.crossings.Count -gt $MaxSessions) { $state.crossings.RemoveAt(0) }
        $ask = -not $ranSinceUnder
    }

    if ($before -ne ($state.crossings | ConvertTo-Json -Compress -Depth 4)) {
        try { Save-GuardState $statePath $state $read.set }
        catch { Write-GuardNote "the state file $statePath could not be written"; return }
    }

    if ($ask) {
        $reason = "This session's context is at $tokens tokens, over the chronicle line of $line. " +
                  'Run the chronicle skill now, so what this session learned is on disk before ' +
                  'the context compacts, then carry on with what you were doing. If you are a ' +
                  'worker the Hand dispatched rather than the Hand itself, do not run it - ' +
                  'carry on with your brief.'
        [ordered]@{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress
    }
}

try { Invoke-Guard }
catch { Write-GuardNote "it failed: $($_.Exception.Message)" }
exit 0
