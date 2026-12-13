#Requires -Version 7.0
<#
.SYNOPSIS
  Waits on a server or other long-running process started in the background, checking it every 30
  seconds, and ends with one named outcome: ready, failed, timed-out or unreadable.
.DESCRIPTION
  A helper that starts a dev server in the background and then waits on it by eye goes blind in
  two ways. It misses the line saying the server is up and sits on a server that has been ready
  for most of an hour; or the server dies - a Node heap out-of-memory ten minutes in - and nothing
  notices until somebody happens to look. This script is the one wait that replaces both: it looks
  at the process, its log and its port on a fixed interval, and it stops at the first check that
  settles the question, or at a hard time limit.

  WHAT IS WATCHED

    -LogPath         the one file the process's stdout and stderr both go to. Mandatory: a crash is
                     found in the log, so a wait with no log could only ever time out on one - and
                     Node writes its heap out-of-memory line to stderr, so a log holding stdout
                     alone never sees it.
    -Port            a TCP port on this machine that answers once the server is up. 0 is not
                     watched.
    -ReadyPattern    a regular expression a log line matches once the server is up. '' is not
                     watched.
    -ProcessId       a process that must stay alive for the whole wait. 0 is not watched, so pass
                     it whenever the id is known: it is what catches a crash that writes no line.
                     It must be a Windows process id, such as Start-Process -PassThru gives, and
                     never Git Bash's $!, which is an MSYS id that names some other process.
    -FailurePattern  more regular expressions a log line matches when the process has failed, on
                     top of the defaults, which always apply.

  At least one of -Port and -ReadyPattern has to be given, because they are what "ready" means.
  Where both are, ready needs both: a dev server can open its port well before it has finished
  building, and a port alone would call that ready.

  EACH CHECK, IN THIS ORDER, and the first that settles anything ends the wait:

    1. Every log line written since the last check is matched against the failure patterns. A match
       is `failed`, with that line.
    2. The process, where -ProcessId was given. Gone is decided only after the log is read once
       more, so a line written just before the exit is not missed:
         - a failure line in it is `failed`, with that line;
         - exit code 0 with every ready condition holding - the pattern seen, the port answering -
           is `ready`, because a short job that printed its ready line and exited cleanly between
           two checks succeeded;
         - an exit code that could not be read, with every ready condition holding, is
           `unreadable`, never `ready` on the ready line alone;
         - anything else is `failed`, with the exit code where it could be read and the log's last
           lines. A non-zero exit is `failed` whether or not a ready line came first: a server
           that printed ready and then crashed has failed.
       Not running when the wait began is decided the same way. Its exit code can never be read,
       so it is `unreadable` where the ready conditions hold and `failed` where they do not.
    3. The log could not be read. Three checks in a row is `unreadable` - never `ready`, whatever
       the port says, because a log nobody can read may be holding the crash. One or two in a row
       are tolerated, so a process given a moment to create its log is not failed for it.
    4. Every ready condition given holds - the port answers, the pattern has been seen - and the
       wait is `ready`.

  A failure pattern found or the process gone ends the wait at the next check, never at the time
  limit. The first check is made at once, and then one every -IntervalSeconds until
  -TimeoutSeconds have passed; the last check is made at the limit itself, and a wait that check
  does not settle is `timed-out`, with how long it waited, what was still missing and the log's
  last lines.

  The default failure patterns are matched case-sensitively, as every pattern here is - prefix one
  with (?i) to change that - and cover a Node heap out-of-memory ('JavaScript heap out of memory'),
  a V8 fatal error ('FATAL ERROR'), and a port already taken ('EADDRINUSE'). The process exiting is
  covered by -ProcessId rather than by a pattern.

  NOTHING HERE STARTS, STOPS OR RESTARTS ANYTHING, and it sets no memory option. Starting the
  process is the caller's job, and where a project's serve needs a larger heap its own rules say
  how to start it. A `failed` or a `timed-out` is reported, never retried here.

  Self-contained on purpose: dispatch hands every worker a copy beside its brief, and that copy has
  to run from inside any repository, so it imports nothing.

  The log is read as text a few bytes at a time and matched line by line against the patterns the
  caller gave. Nothing reads its structure: a line either matches a pattern or it does not.

  OUTPUT: one line, written to the host, and one object returned:

    .outcome          'ready', 'failed', 'timed-out', 'unreadable', 'not-armed' or 'wait-failed'
    .line             the same one line
    .reason           what settled it: 'port', 'pattern' or 'port-and-pattern' for ready;
                      'failure-pattern', 'process-exited' or 'process-not-running' for failed;
                      'limit' for timed-out; 'log-unreadable' or 'exit-code-unreadable' for
                      unreadable; the refusal for
                      not-armed; 'threw' for wait-failed
    .evidence         the log line that matched, or the log's last lines, or the read error
    .exitCode         the process's exit code, or $null where there is none or it could not be read
    .waitedSeconds    how long the wait ran
    .checks           how many checks it made
    .intervalSeconds  the interval it used
    .timeoutSeconds   the limit it used
    .logPath          the log it watched

  The exit code is 0 for ready, 1 for failed, 2 for timed-out, 3 for unreadable, 4 for not-armed
  and 5 for wait-failed, so a caller that only has the process's exit status still has the outcome.

  `not-armed` is a wait that never started: no ready condition, a blank -LogPath, or a pattern that
  is not a valid regular expression. Nothing was checked, so nothing is claimed. `wait-failed` is
  the wait itself breaking partway, which says nothing about the process either way.

  Never throws. Run it as one background command and let its exit be what wakes you: a slow serve
  takes longer than a foreground tool call is allowed to run.
.EXAMPLE
  # A dev server on port 4200, started with stdout and stderr together in serve.log.
  $p = Start-Process cmd -ArgumentList '/c', 'npm start > serve.log 2>&1' -PassThru
  & .\Wait-BackgroundProcess.ps1 -Port 4200 -ProcessId $p.Id -LogPath serve.log
.EXAMPLE
  # Ready when the log says so, with a 20-minute limit.
  & .\Wait-BackgroundProcess.ps1 -LogPath serve.log -ReadyPattern 'compiled successfully' `
      -TimeoutSeconds 1200
#>
[CmdletBinding()]
param(
    [string]$LogPath = '',
    [ValidateRange(0, 65535)][int]$Port = 0,
    [string]$ReadyPattern = '',
    [ValidateRange(0, [int]::MaxValue)][int]$ProcessId = 0,
    [string[]]$FailurePattern = @(),
    # Every caller takes this unless a test drives it down; 30 seconds is the cadence asked for.
    [ValidateRange(1, 600)][int]$IntervalSeconds = 30,
    # A firm default rather than a mandatory one, so a caller that forgets it still has a limit.
    # Thirty minutes is above the slowest serve measured, about twenty minutes end to end.
    [ValidateRange(1, 14400)][int]$TimeoutSeconds = 1800
)

Set-StrictMode -Version Latest

# Always on, whatever the caller adds. Case-sensitive, so 'non-fatal error' is not a fatal one.
$defaultFailurePatterns = @(
    'JavaScript heap out of memory',
    'FATAL ERROR',
    'EADDRINUSE'
)

# How many checks in a row may fail to read the log before the wait says it cannot read it.
$unreadableTolerance = 3

# How long one connection attempt to the port may take before it counts as not answering. A
# server on this machine answers in milliseconds; Windows spends about two seconds retrying a port
# nothing listens on, which this cuts short.
$connectTimeoutMs = 1000

# How many of the log's last lines are carried as evidence, and how long any one may be.
$tailLines   = 5
$maxLineText = 300

# One line, however much whitespace or how many line breaks the text arrived with.
function ConvertTo-OneLine {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $t = ($Text -replace '\s+', ' ').Trim()
    if ($t.Length -gt $maxLineText) { $t = $t.Substring(0, $maxLineText) + '...' }
    $t
}

$started = [System.Diagnostics.Stopwatch]::StartNew()
$checks  = 0

function New-WaitResult {
    param(
        [Parameter(Mandatory)][string]$Outcome,
        [Parameter(Mandatory)][string]$Reason,
        [Parameter(Mandatory)][string]$Say,
        [AllowEmptyString()][string]$Evidence = '',
        $ExitCode = $null
    )
    $line = ConvertTo-OneLine "$Outcome - $Say"
    # The line goes to the host, not the pipeline, so a caller assigning the result gets the
    # object alone and a person running it plainly still sees the line.
    Write-Host $line
    [pscustomobject]@{
        outcome         = $Outcome
        line            = $line
        reason          = $Reason
        evidence        = $Evidence
        exitCode        = $ExitCode
        waitedSeconds   = [int][Math]::Round($started.Elapsed.TotalSeconds)
        checks          = $checks
        intervalSeconds = $IntervalSeconds
        timeoutSeconds  = $TimeoutSeconds
        logPath         = $LogPath
    }
}

function Exit-Wait {
    param([Parameter(Mandatory)]$Result)
    $Result
    $code = switch ($Result.outcome) {
        'ready'      { 0 }
        'failed'     { 1 }
        'timed-out'  { 2 }
        'unreadable' { 3 }
        'not-armed'  { 4 }
        default      { 5 }
    }
    exit $code
}

try {
    # ---- What the wait was given -------------------------------------------------------------
    if ([string]::IsNullOrWhiteSpace($LogPath)) {
        Exit-Wait (New-WaitResult -Outcome 'not-armed' -Reason 'no log' -Say (
            'no -LogPath was given. Send the process''s output to a file and pass that file: a ' +
            'crash is found in the log, so a wait with none could only ever time out on one.'))
    }
    $LogPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogPath)
    if ($Port -eq 0 -and -not $ReadyPattern) {
        Exit-Wait (New-WaitResult -Outcome 'not-armed' -Reason 'no ready condition' -Say (
            'neither -Port nor -ReadyPattern was given, so nothing says what ready means. Pass ' +
            'the port the server answers on, a log line it writes once it is up, or both.'))
    }

    $failures = [System.Collections.Generic.List[regex]]::new()
    $ready    = $null
    $all = @($defaultFailurePatterns) + @($FailurePattern | Where-Object { $_ })
    foreach ($p in $all + @($ReadyPattern | Where-Object { $_ })) {
        try { $null = [regex]::new($p) }
        catch {
            $why = $_.Exception
            if ($null -ne $why.InnerException) { $why = $why.InnerException }
            Exit-Wait (New-WaitResult -Outcome 'not-armed' -Reason 'bad pattern' -Say (
                "the pattern '$p' is not a valid regular expression " +
                "($(ConvertTo-OneLine $why.Message)). Nothing was checked."))
        }
    }
    foreach ($p in $all) { $failures.Add([regex]::new($p)) }
    if ($ReadyPattern) { $ready = [regex]::new($ReadyPattern) }

    # ---- The log, read forward from where the last check stopped -----------------------------
    $logOffset  = [long]0
    $logCarry   = ''
    $logDecoder = $null
    $logTail    = [System.Collections.Generic.Queue[string]]::new()
    $readySeen  = $false
    $unreadable = 0
    $lastError  = ''

    # One look at the log: every complete line written since the last one, and the unfinished
    # last line on its own. Returns $null with $lastError set when the log could not be read.
    function Read-LogLines {
        try {
            if (Test-Path -LiteralPath $LogPath -PathType Container) {
                throw 'it is a directory, not a file'
            }
            if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
                throw 'it does not exist'
            }
            $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
            $fs = [System.IO.FileStream]::new($LogPath, 'Open', 'Read', $share)
            try {
                # A log cut back to shorter than where the last check stopped was truncated or
                # replaced, so it is read again from the start.
                if ($fs.Length -lt $script:logOffset) {
                    $script:logOffset  = 0
                    $script:logCarry   = ''
                    $script:logDecoder = $null
                }
                # Under three bytes there is no line to match yet and not enough to tell the
                # encoding by, so this look reads nothing and the next one starts afresh.
                if ($null -eq $script:logDecoder -and $fs.Length -lt 3) { return , @() }
                if ($null -eq $script:logDecoder) {
                    # The encoding is read off the byte-order mark once, at the start of the file.
                    # A UTF-16 log is what Windows PowerShell's own redirection writes.
                    $bom = [byte[]]::new(3)
                    $n = $fs.Read($bom, 0, 3)
                    $enc = [System.Text.UTF8Encoding]::new($false)
                    $skip = 0
                    if ($n -ge 2 -and $bom[0] -eq 0xFF -and $bom[1] -eq 0xFE) {
                        $enc = [System.Text.UnicodeEncoding]::new($false, $false); $skip = 2
                    } elseif ($n -ge 2 -and $bom[0] -eq 0xFE -and $bom[1] -eq 0xFF) {
                        $enc = [System.Text.UnicodeEncoding]::new($true, $false); $skip = 2
                    } elseif ($n -ge 3 -and $bom[0] -eq 0xEF -and $bom[1] -eq 0xBB -and $bom[2] -eq 0xBF) {
                        $skip = 3
                    }
                    $script:logDecoder = $enc.GetDecoder()
                    if ($script:logOffset -lt $skip) { $script:logOffset = $skip }
                }
                $null = $fs.Seek($script:logOffset, 'Begin')
                $buffer = [byte[]]::new(65536)
                $text = [System.Text.StringBuilder]::new($script:logCarry)
                while (($read = $fs.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $chars = [char[]]::new($script:logDecoder.GetCharCount($buffer, 0, $read))
                    $got = $script:logDecoder.GetChars($buffer, 0, $read, $chars, 0)
                    $null = $text.Append($chars, 0, $got)
                    $script:logOffset += $read
                }
            } finally { $fs.Dispose() }
        } catch {
            $why = $_.Exception
            if ($why -is [System.Management.Automation.RuntimeException] -and
                $null -ne $why.InnerException) { $why = $why.InnerException }
            $script:lastError = ConvertTo-OneLine $why.Message
            return $null
        }

        $parts = ($text.ToString()) -split '\r?\n'
        # The last part has no line break after it yet. It is matched now - a crash line need not
        # wait for its newline - and carried so the next read completes it.
        $script:logCarry = $parts[-1]
        $complete = if ($parts.Count -gt 1) { $parts[0..($parts.Count - 2)] } else { @() }
        foreach ($l in $complete) {
            if (-not $l.Trim()) { continue }
            $script:logTail.Enqueue($l)
            while ($script:logTail.Count -gt $tailLines) { $null = $script:logTail.Dequeue() }
        }
        , @(@($complete) + @($script:logCarry) | Where-Object { $_ -and $_.Trim() })
    }

    function Get-LogTail {
        $all = @($script:logTail.ToArray())
        if ($script:logCarry -and $script:logCarry.Trim()) { $all += $script:logCarry }
        $all = @($all | Select-Object -Last $tailLines)
        if ($all.Count -eq 0) { return 'the log is empty' }
        ($all | ForEach-Object { ConvertTo-OneLine $_ }) -join ' | '
    }

    # Matches log lines against the failure patterns, ending the wait as `failed` on the first
    # match, and notes the ready pattern where it is seen.
    function Search-LogLines {
        param([AllowEmptyCollection()][string[]]$Lines)
        foreach ($l in $Lines) {
            foreach ($f in $failures) {
                if ($f.IsMatch($l)) {
                    $hit = ConvertTo-OneLine $l
                    Exit-Wait (New-WaitResult -Outcome 'failed' -Reason 'failure-pattern' `
                        -Evidence $hit -Say (
                            "the log has a line matching the failure pattern '$f' after " +
                            "$([int]$started.Elapsed.TotalSeconds) s: $hit"))
                }
            }
            if ($null -ne $ready -and $ready.IsMatch($l)) { $script:readySeen = $true }
        }
    }

    function Test-PortAnswers {
        foreach ($address in @([System.Net.IPAddress]::Loopback, [System.Net.IPAddress]::IPv6Loopback)) {
            $client = $null
            try {
                $client = [System.Net.Sockets.TcpClient]::new($address.AddressFamily)
                $task = $client.ConnectAsync($address, $Port)
                if ($task.Wait($connectTimeoutMs) -and $client.Connected) { return $true }
            } catch {
                # Refused, unreachable or no IPv6 here: this address is not answering.
            } finally {
                if ($null -ne $client) { $client.Dispose() }
            }
        }
        $false
    }

    # The one decision on a process that is gone, whether it went during the wait or before it
    # began. The log is read once more first, because a short job can write its ready line and
    # exit between two checks; deciding on the exit before that read is how a clean finish was once
    # reported as a failure. Ends the wait every time.
    function Resolve-ProcessGone {
        param(
            $Code,
            [Parameter(Mandatory)][ValidateSet('process-exited', 'process-not-running')]
            [string]$Reason
        )
        $more = Read-LogLines
        $logRead = $null -ne $more
        if ($logRead) { Search-LogLines $more }
        $secs = [int]$started.Elapsed.TotalSeconds
        $tail = if ($logRead) { Get-LogTail }
                else { "the log could not be read: $script:lastError" }
        $gone = if ($Reason -eq 'process-exited') { "process $ProcessId exited" }
                else { "process $ProcessId was not running when the wait began" }

        # Every ready condition given, read now: the pattern in anything the log ever said, and
        # the port answering. A log that could not be read holds none of them.
        $readyHolds = $false
        if ($logRead) {
            $patternUp = if ($null -ne $ready) { $script:readySeen } else { $true }
            $portUp = if ($patternUp -and $Port -gt 0) { Test-PortAnswers } else { $patternUp }
            $readyHolds = $patternUp -and $portUp
        }

        if ($readyHolds -and $null -ne $Code -and $Code -eq 0) {
            # Not $reason: variable names ignore case, and that would be the -Reason parameter.
            $readyBy = if ($Port -gt 0 -and $null -ne $ready) { 'port-and-pattern' }
                       elseif ($Port -gt 0) { 'port' } else { 'pattern' }
            $what = switch ($readyBy) {
                'port'    { "port $Port answered" }
                'pattern' { "the log matched the ready pattern '$ReadyPattern'" }
                default   { "port $Port answered and the log matched '$ReadyPattern'" }
            }
            Exit-Wait (New-WaitResult -Outcome 'ready' -Reason $readyBy -ExitCode 0 -Evidence $tail `
                -Say ("$what and $gone with exit code 0, after $secs s ($script:checks check(s))."))
        }
        if ($readyHolds -and $null -eq $Code) {
            Exit-Wait (New-WaitResult -Outcome 'unreadable' -Reason 'exit-code-unreadable' `
                -Evidence $tail -Say (
                    "$gone and its exit code could not be read, after $secs s. The ready " +
                    'conditions held, but without the exit code that is not ready - whether it ' +
                    "finished cleanly or crashed is unknown. Last log lines: $tail"))
        }
        $codeSay = if ($null -ne $Code) { "with exit code $Code" }
                   else { 'with an exit code that could not be read' }
        Exit-Wait (New-WaitResult -Outcome 'failed' -Reason $Reason -ExitCode $Code -Evidence $tail `
            -Say "$gone $codeSay after $secs s. Last log lines: $tail")
    }

    # ---- The process ---------------------------------------------------------------------------
    $proc = $null
    if ($ProcessId -gt 0) {
        $missing = $false
        try {
            $proc = [System.Diagnostics.Process]::GetProcessById($ProcessId)
            # Holding the handle from now is what lets the exit code be read after it exits.
            try { $null = $proc.Handle } catch { }
        } catch { $missing = $true }
        if ($missing) {
            $checks = 1
            # Gone before the wait could hold its handle, so its exit code can never be read.
            Resolve-ProcessGone -Code $null -Reason 'process-not-running'
        }
    }

    # ---- The checks ----------------------------------------------------------------------------
    $deadline = [TimeSpan]::FromSeconds($TimeoutSeconds)
    $portUp = $false
    while ($true) {
        $checks++
        $portRead = $false

        # 1. A failure line in the log.
        $lines = Read-LogLines
        if ($null -ne $lines) {
            $unreadable = 0
            Search-LogLines $lines
        } else {
            $unreadable++
        }

        # 2. The process gone.
        if ($null -ne $proc) {
            $gone = $false
            try { $proc.Refresh(); $gone = $proc.HasExited }
            catch {
                # HasExited can be refused for a process this user cannot inspect; ask again by id.
                $gone = -not (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
            }
            if ($gone) {
                $code = $null
                try { $code = $proc.ExitCode } catch { $code = $null }
                Resolve-ProcessGone -Code $code -Reason 'process-exited'
            }
        }

        # 3. A log that cannot be read is never ready.
        if ($null -eq $lines) {
            if ($unreadable -ge $unreadableTolerance) {
                Exit-Wait (New-WaitResult -Outcome 'unreadable' -Reason 'log-unreadable' `
                    -Evidence $lastError -Say (
                        "the log at $LogPath could not be read on $unreadable checks in a row: " +
                        "$lastError. Whether the process is ready or has crashed is unknown - " +
                        'this is not ready.'))
            }
        } else {
            # 4. Every ready condition given holds.
            $portUp = if ($Port -gt 0) { Test-PortAnswers } else { $true }
            $portRead = $true
            $patternUp = if ($null -ne $ready) { $readySeen } else { $true }
            if ($portUp -and $patternUp) {
                $reason = if ($Port -gt 0 -and $null -ne $ready) { 'port-and-pattern' }
                          elseif ($Port -gt 0) { 'port' } else { 'pattern' }
                $what = switch ($reason) {
                    'port'    { "port $Port answered" }
                    'pattern' { "the log matched the ready pattern '$ReadyPattern'" }
                    default   { "port $Port answered and the log matched '$ReadyPattern'" }
                }
                Exit-Wait (New-WaitResult -Outcome 'ready' -Reason $reason -Evidence (Get-LogTail) `
                    -Say "$what after $([int]$started.Elapsed.TotalSeconds) s ($checks check(s)).")
            }
        }

        # The limit. The last check is made at the limit itself, so nothing is left unlooked at.
        $left = $deadline - $started.Elapsed
        if ($left -le [TimeSpan]::Zero) {
            # What the last check found, not a fresh look: the limit is the limit.
            $missing = @()
            if ($Port -gt 0 -and $portRead -and -not $portUp) {
                $missing += "port $Port was not answering"
            }
            if ($null -ne $ready -and -not $readySeen) {
                $missing += "the ready pattern '$ReadyPattern' was never seen"
            }
            if ($null -eq $lines) { $missing += "the log could not be read: $lastError" }
            $tail = if ($null -ne $lines) { Get-LogTail } else { '' }
            $tailSay = if ($tail) { " Last log lines: $tail" } else { '' }
            Exit-Wait (New-WaitResult -Outcome 'timed-out' -Reason 'limit' -Evidence $tail -Say (
                "after $([int]$started.Elapsed.TotalSeconds) s and $checks check(s), the limit of " +
                "$TimeoutSeconds s: $($missing -join '; ').$tailSay"))
        }
        $sleepMs = [Math]::Min([double]$IntervalSeconds * 1000, $left.TotalMilliseconds)
        Start-Sleep -Milliseconds ([int][Math]::Max(1, [Math]::Ceiling($sleepMs)))
    }
} catch {
    Exit-Wait (New-WaitResult -Outcome 'wait-failed' -Reason 'threw' -Say (
        "the wait itself failed after $checks check(s) and can say nothing about the process: " +
        "$(ConvertTo-OneLine $_.Exception.Message)"))
}
