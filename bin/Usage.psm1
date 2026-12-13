#Requires -Version 7.0
Set-StrictMode -Version Latest

# How much of the current usage window is spent, and one line saying what the fleet is doing.
#
# The failure this exists to prevent: kingshand can spend the whole of a five-hour window without
# noticing, and the King finds out when work dies mid-run. Three things follow from that - a reader
# that answers or says plainly it cannot, a refusal that stops a new dispatch near the limit
# (Dispatch-Worker.ps1 owns that), and a pulse line that speaks when something has changed - plus
# one still-on line after each full quiet hour, so a quiet pulse can be told from a dead one.
#
# WHERE THE NUMBER COMES FROM: one source, a one-turn headless Claude Code probe - an ordinary
# inference call whose stream-json output carries a `rate_limit_event` with both windows' live
# utilization and reset time, so the usage endpoint's own rate limit never touches it. When the
# probe cannot answer, nothing else is asked: the reading is `unknown`, saying why. Nothing in this
# file opens a credential file, a transcript or a terminal - it runs that one binary and parses its
# JSON, which is the same boundary Ci.psm1 keeps to `gh`. That keeps standing criterion 12
# honoured, because the only formats read here are JSON documents the tool emits, one per line, and
# it keeps this module clear of the account-switch machinery, which reads credentials and is none
# of this module's business.
#
# docs\2026-09-05-usage-window-watch.md records the candidates that were tried, the probe's measured
# cost, and when the probe became the only source.
#
# KINGSHAND_USAGE_PROBE_COMMAND NAMES ANOTHER BINARY FOR THE PROBE TO LAUNCH, and two callers set
# it. A test driving the real dispatcher points it at a stand-in: Dispatch-Worker.ps1 re-imports
# this module with -Force, which discards any mock a test set on the probe, so there is no other
# way to keep each dispatch from spending real usage. And bin\Dependencies.psm1's weekly behaviour
# check points it at a candidate Claude Code installed in a scratch directory, for the length of
# one probe, so the new version is read exactly as this module reads the installed one. Unset is
# every other caller, and the probe then launches the binary Paths.psm1 resolves.
#
# THREE ANSWERS, AND THE THIRD IS THE POINT - the shape Ci.psm1 already uses on this repo.
# `has-usage` and `no-usage` are answers; `unknown` is the refusal to guess when the question could
# not be settled - no Claude Code to run, a probe that would not answer in time, output that is not
# the JSON this expects, or a window already held at its limit. The probe never answers `no-usage`,
# so that status is one a caller handles and this reader does not give. A percentage is NEVER
# invented to fill the gap. Zero is the most dangerous fabrication available here: it reads as a
# wide open window and would wave through the dispatch this module exists to refuse.
#
# NOTHING HERE READS instructions.md. The King turns the pulse off by writing a line in that file,
# and the Hand honours it by reading its own instructions - which are injected in full at session
# start. A script matching a phrase in free prose written by a person is exactly the open-ended
# scanner standing criterion 12 forbids, and there is no round after which such a matcher is
# finished. The switch is a person's word read by the Hand, and it stays that way.

# Nested import WITHOUT -Force - `statute`'s style rules own why. Paths.psm1 is where the Claude Code
# binary and the installation root are resolved, and the probe and the gate file need one each.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
# Herdr.psm1 for Get-HerdrLiveness, the one liveness reader for a caller that decides, and the agent
# name a crew record is joined on; Crew.psm1 for Test-CrewStageOver, which owns which stages are over.
# The pulse decides what it calls running, so it reads both rather than a display's collapsed view.
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')
Import-Module (Join-Path $PSScriptRoot 'Crew.psm1')
# GateRun.psm1 for Get-GateRunState: what a worker's own gate run is doing, which is the freshest
# word on its phase while the record still says the stage it was dispatched at.
Import-Module (Join-Path $PSScriptRoot 'GateRun.psm1')

# THE KING'S CADENCE, 2026-10-22, owned here and taken from Get-UsageReadIntervalMinutes by both the
# pulse and night's watch: a reading every five minutes, every two once a reading is at or above 85
# percent, and none at all from 90 percent until that window resets - the hold below. The last tenth
# is what keeps the watch alive across the gap and nudges the paused workers after the reset, so it
# is not spent on reading.
$script:ReadIntervalMinutes      = 5
$script:CloseReadIntervalMinutes = 2
$script:CloseFromPercent         = 85
$script:HoldFromPercent          = 90

# How long the probe may take. Measured at about five seconds on this machine; the rest is headroom
# for a slow start, and a probe still running at the end is killed and reads as a failed probe. It
# reaches the network, so a dispatch that waited on it indefinitely would be a dispatch a hung tool
# could stop - which is the fail-closed outcome R-006 rules out. A timeout reads as `unknown`, which
# fails open.
$script:DefaultProbeTimeoutSeconds = 45

# The probe's whole command line, from this module and never from a caller. Each flag is checked
# against `claude --help` and exists for one property:
#   -p                          non-interactive: one turn, then exit, and no trust dialog
#   --output-format stream-json one JSON document per line, which is where rate_limit_event arrives
#   --verbose                   stream-json in print mode requires it
#   --model haiku               the cheapest model
#   --tools ''                  no tools at all
#   --strict-mcp-config         no MCP servers - none is passed through --mcp-config
#   --setting-sources ''        no user, project or local settings file is loaded
#   --safe-mode                 no CLAUDE.md, skills, plugins, hooks or custom agents
#   --no-session-persistence    no transcript is saved and nothing can be resumed
#   --disable-slash-commands    nothing in the prompt is expanded as a command
#   --permission-prompts none   anything that would prompt is denied instead
#   --no-chrome                 no browser integration
#   --system-prompt             one line, so the turn costs as little as a turn can
# `--bare` is NOT used, although it skips more: it never reads the OAuth login, so on a subscription
# it has no account to report on. The probe runs from a fresh empty directory that is removed
# afterwards, so no project's own hooks or settings can be found from where it starts.
$script:ProbeArguments = @(
    '-p',
    '--output-format', 'stream-json',
    '--verbose',
    '--model', 'haiku',
    '--tools', '',
    '--strict-mcp-config',
    '--setting-sources', '',
    '--safe-mode',
    '--no-session-persistence',
    '--disable-slash-commands',
    '--permission-prompts', 'none',
    '--no-chrome',
    '--system-prompt', 'Reply with the single word ok.',
    'ok'
)

# THE GATE FILE. The pulse, night's watch and every dispatch are separate processes, so the hold at
# 90 percent and the readings a climb is measured from live in one file under state\, read and
# changed under an exclusive lock. Update-UsageGateState owns the lock and the ownership check.
$script:GateFileName        = 'usage-gate.json'
$script:GateOwner           = 'kingshand-usage-gate'
$script:GateLockTimeoutMs   = 3000
# Enough readings to find one a full five-minute read interval old behind the pulse, the watch and
# a dispatch for each of night's watch's most workers, all reading the same window - twice over -
# and no more.
$script:GateHistoryLimit    = 20

# How many workers the pulse names before the rest become a count. The line is one line, hard cap,
# however many workers are live - so the tail is summarised rather than wrapped.
$script:PulseNameLimit = 3

# THE QUIET HOUR. After this long with nothing said, the pulse says one still-on line and then waits
# another full quiet hour. A changed-only pulse that has died and one with nothing to say both print
# nothing, and the King read that silence as breakage three times; one line an hour is what tells
# them apart without turning the pulse into the heartbeat hard rule 6 forbids. A module constant
# rather than a parameter: tests drive the clock through Get-UsageNow instead.
$script:PulseQuietMinutes = 60

# The windows that bound every dispatch, and the only ones the threshold is taken across. A single
# model's window and a spend cap are excluded deliberately - Get-AccountUsageWindows owns why.
$script:AccountWindowIds = @('five_hour', 'seven_day')

# WHAT THE PULSE LAST SAID, HELD FOR THE LIFE OF THE PROCESS AND WRITTEN NOWHERE.
#
# This is the whole of the pulse's memory: the band and the fleet shape of the last line it spoke,
# when it spoke it, and when it last said anything at all - a still-on line included - which is the
# quiet hour's clock. It never needs to outlive the process, because a tick is only ever compared
# against the tick before it and the documented arming is one long-lived background job.
#
# THE PULSE OPENS NO FILE TO KEEP IT, and that is deliberate rather than incidental. A record here
# would live in state\, beside crew.json, and every guard written to stop a mistyped path replacing
# the fleet is a guard that can be got wrong - a half-written crew.json read as a half-written
# record of ours was exactly that, and it cost the fleet with nothing raised anywhere. There is no
# path to mistype and no file to overwrite when the baseline is a variable. The reader's gate file
# is a different thing with a different owner - Update-UsageGateState - and the pulse never touches
# it except through Get-UsageWindow.
#
# The accepted cost is one line: a restarted session speaks its first pulse even where nothing has
# moved, because it has nothing yet to compare against.
$script:LastSpoken = $null

# The reading the pulse last took, held only so Watch-UsagePulse can pick its next interval from it.
# $null while nothing runs, because nothing was read.
$script:LastPulseReading = $null

# A property off a ConvertFrom-Json object, or $null when it is not there. Under
# Set-StrictMode -Version Latest a missing property throws, and every field below is one the tool
# is allowed to leave out.
function Get-JsonField {
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Object) { return $null }
    if ($Object -isnot [psobject]) { return $null }
    if ($Object.PSObject.Properties.Name -notcontains $Name) { return $null }

    # The leading comma is statute's collection-return idiom, and it is here for the case that
    # idiom exists for: PowerShell unrolls an array on return, so a field the tool
    # wrote as `[]` came back as $null - indistinguishable from one it wrote as `null`, which is the
    # difference between "there are none" and "the tool did not say". The outer array survives the
    # unwrap and every scalar field reads exactly as it did.
    , $Object.$Name
}

# WHETHER THE TOOL WROTE THE FIELD AT ALL, which is a different question from what it wrote there.
#
# Get-JsonField answers $null to both an absent key and a key the tool wrote as JSON `null`, and
# collapsing those two is how a renamed field would read as a settled fact about this machine. "The
# tool did not mention windows" and "the tool says there are none" are not the same sentence.
function Test-JsonField {
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Object) { return $false }
    if ($Object -isnot [psobject]) { return $false }
    $Object.PSObject.Properties.Name -contains $Name
}

# Now, as the one clock every hold and climb decision is taken against, so a test can move it.
function Get-UsageNow {
    [CmdletBinding()]
    param()
    [datetimeoffset]::UtcNow
}

# The Claude Code the probe launches.
#
# KINGSHAND_USAGE_PROBE_COMMAND names another binary when it is set - by a test driving the real
# dispatcher, or by the weekly behaviour check for a candidate version; the module header owns both.
# Unset - everywhere else - it is Paths.psm1's own resolution, which prefers the binary over npm's
# wrapper.
function Get-UsageProbeCommandPath {
    [CmdletBinding()]
    param()

    $standIn = "$env:KINGSHAND_USAGE_PROBE_COMMAND".Trim()
    if ($standIn) { return $standIn }
    Get-ClaudeCommandPath
}

# The probe's boundary with the outside world, the one place this module starts a process, and its
# promise is that it never throws: a missing binary, a hang and a crash all arrive as ok = $false
# carrying what happened. A run that exited non-zero still hands back what it printed, because the
# event this reads can arrive on a turn that then failed - the fully-spent case is exactly that
# shape, and ConvertFrom-UsageProbe is what decides whether the output answers.
#
# THE ARGUMENTS ARE PASSED AS A LIST, NEVER AS ONE STRING. Two of them are empty, and an empty
# argument survives only when the framework quotes each element itself. Standard input is closed at
# once, so print mode cannot sit waiting on a pipe nobody writes to.
function Invoke-UsageProbe {
    [CmdletBinding()]
    param([int]$TimeoutSeconds = $script:DefaultProbeTimeoutSeconds)

    $exe = Get-UsageProbeCommandPath
    if (-not $exe) {
        return [pscustomobject]@{ ok = $false; value = ''; exitCode = $null; error = (Get-ClaudeCommandHint) }
    }

    $dir = $null
    $p   = $null
    try {
        # A fresh empty directory, so the probe starts somewhere no project's hooks or settings can
        # be found from, and nothing it might create outlives the call.
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('kh-usage-probe-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop | Out-Null

        $psi = [System.Diagnostics.ProcessStartInfo]::new($exe)
        foreach ($a in $script:ProbeArguments) { $psi.ArgumentList.Add($a) }
        $psi.WorkingDirectory       = $dir
        $psi.UseShellExecute        = $false
        $psi.CreateNoWindow         = $true
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true

        $p = [System.Diagnostics.Process]::Start($psi)
        $p.StandardInput.Close()
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill($true) } catch { }
            return [pscustomobject]@{
                ok = $false; value = ''; exitCode = $null
                error = "the usage probe did not answer within $TimeoutSeconds seconds and was stopped"
            }
        }
        $p.WaitForExit()
        [pscustomobject]@{
            ok       = $true
            value    = "$($outTask.GetAwaiter().GetResult())"
            exitCode = $p.ExitCode
            error    = (("$($errTask.GetAwaiter().GetResult())") -replace '\s+', ' ').Trim()
        }
    } catch {
        [pscustomobject]@{
            ok = $false; value = ''; exitCode = $null
            error = "the usage probe could not be run: $($_.Exception.Message)"
        }
    } finally {
        if ($p) { $p.Dispose() }
        if ($dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# The probe's output as a list of account windows, or the reason it is not one.
#
# .ok       whether a rate_limit_event carrying at least one account window was found
# .windows  @{ id; percentUsed; resetsAt } per window, the shape Get-AccountUsageWindows reads
# .problem  what was missing, written to sit inside a sentence
#
# ONE JSON DOCUMENT PER LINE, EACH PARSED BY THE FRAMEWORK. stream-json is a bounded format the
# tool owns, so nothing here scans text: a line that does not parse is not one of the documents and
# is skipped, and of the documents only one `type` is read. The last event wins where there are two.
#
# FAILS CLOSED ON ANYTHING IT DOES NOT RECOGNISE, and never towards zero. What the event carries once
# a window is fully spent has never been seen, so every departure from the measured shape is a
# failed probe, and a failed probe is an `unknown` reading: no event, no `unifiedWindows`, neither
# account window inside it, a utilization that is not a number or is negative. An empty window list
# is a failure here rather than a settled "no windows", because this tool has never been seen to
# say it - and that answer is the one that switches every guard off quietly.
# Utilization arrives as a fraction - 0.08 is eight percent - and is turned into a percentage.
function ConvertFrom-UsageProbe {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Value)

    $fail = { param($why) [pscustomobject]@{ ok = $false; windows = @(); problem = $why } }

    $found = $null
    foreach ($line in ("$Value" -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t) { continue }
        $doc = $null
        try { $doc = $t | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ((Get-JsonField $doc 'type') -eq 'rate_limit_event') { $found = $doc }
    }
    if ($null -eq $found) { return & $fail 'its output carried no rate_limit_event' }

    $info = Get-JsonField $found 'rate_limit_info'
    if (-not (Test-JsonField $info 'unifiedWindows') -or $null -eq (Get-JsonField $info 'unifiedWindows')) {
        $status = "$(Get-JsonField $info 'status')".Trim()
        $said = if ($status) { " (its status was $status)" } else { '' }
        return & $fail "its rate_limit_event carried no unifiedWindows$said"
    }
    $unified = Get-JsonField $info 'unifiedWindows'

    $windows = @()
    foreach ($id in $script:AccountWindowIds) {
        if (-not (Test-JsonField $unified $id)) { continue }
        $w = Get-JsonField $unified $id
        $fraction = ConvertTo-UsageNumber (Get-JsonField $w 'utilization')
        $percent = $null
        if ($null -ne $fraction -and $fraction -ge 0) { $percent = [Math]::Round($fraction * 100, 4) }

        $reset = ''
        $epoch = ConvertTo-UsageNumber (Get-JsonField $w 'resetsAt')
        if ($null -ne $epoch) {
            try { $reset = [datetimeoffset]::FromUnixTimeSeconds([int64]$epoch).ToString('o') }
            catch { $reset = '' }
        }
        $entry = @{ id = $id; percentUsed = $percent }
        if ($reset) { $entry['resetsAt'] = $reset }
        $windows += [pscustomobject]$entry
    }
    if ($windows.Count -eq 0) {
        return & $fail 'its rate_limit_event carried neither the session nor the weekly window'
    }
    foreach ($w in $windows) {
        if ($null -eq $w.percentUsed) {
            $named = Format-UsageWindowName -Id $w.id
            return & $fail ("its rate_limit_event reported a utilization for $named " +
                            'that is not a fraction this can read')
        }
    }
    [pscustomobject]@{ ok = $true; windows = $windows; problem = '' }
}

# Where the gate file lives: state\ under this installation, beside crew.json and owned by this
# module alone. state\ rather than data\ because it is machine-local coordination between running
# processes, not durable knowledge anyone reads later, and nothing indexes it.
function Get-UsageStatePath {
    [CmdletBinding()]
    param()
    Join-Path (Get-KingshandHome) 'state' $script:GateFileName
}

# Reads and changes the gate file under an exclusive lock, so two processes can never both read the
# same state and both act on it. This is the mechanism that holds the hold at 90 percent and the
# climb history across separate processes; a sentence asking callers to take turns would hold
# nothing, because each caller is inside its own read when it matters.
#
# .ok       whether the file was read and, where -Change altered it, written
# .state    the record after the change, as a hashtable
# .problem  why not, written to sit inside a sentence
#
# IT CANNOT OVERWRITE A FILE IT DOES NOT OWN, two ways. The path must end in the one file name this
# module writes, so a mistyped path cannot land on crew.json or anything else in state\. And a file
# already there must be this module's own record - JSON stamped with its owner - or it is refused
# untouched. Only a missing or empty file is taken as new.
#
# IT CAN NEVER LEAVE A HALF-WRITTEN FILE. A process killed mid-write - the pulse's job stopped at a
# session restart - would otherwise leave partial JSON that the owner check refuses on every later
# call, and the hold and the climb baseline would stop working for good. So the new record is
# written whole to a temp file beside it and renamed over it. Windows will not rename over a file
# held open, so the exclusive lock is held on a sibling `.lock` file rather than on the record
# itself, and the rename happens while that lock is still held.
#
# It never throws. A lock that cannot be had in three seconds, a directory that cannot be made and a
# file that is not ours all come back as ok = $false, and every caller decides what that costs it.
function Update-UsageGateState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [scriptblock]$Change = $null
    )

    $fail = { param($why) [pscustomobject]@{ ok = $false; state = $null; problem = $why } }
    if ((Split-Path -Path $Path -Leaf) -ne $script:GateFileName) {
        return & $fail "the gate file has to be named $script:GateFileName and $Path is not, so it was not written"
    }

    $lock = $null
    $temp = $null
    try {
        $dir = Split-Path -Path $Path -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
        }

        $deadline = [datetime]::UtcNow.AddMilliseconds($script:GateLockTimeoutMs)
        while (-not $lock) {
            try {
                $lock = [System.IO.File]::Open("$Path.lock", [System.IO.FileMode]::OpenOrCreate,
                    [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            } catch [System.IO.IOException] {
                if ([datetime]::UtcNow -ge $deadline) {
                    return & $fail ("the gate file $Path stayed locked by another process for " +
                                     "$($script:GateLockTimeoutMs / 1000) seconds")
                }
                # Not Start-Sleep: a test that mocks the pulse's sleep must not also stall this one.
                [System.Threading.Thread]::Sleep(50)
            }
        }

        $text = ''
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false))
        }

        $state = $null
        if ($text.Trim()) {
            try { $state = $text | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $state = $null }
            if ($state -isnot [System.Collections.IDictionary] -or "$($state['owner'])" -ne $script:GateOwner) {
                return & $fail ("$Path holds something that is not this reader's own record, so it " +
                                 'was left untouched')
            }
        } else {
            $state = @{ owner = $script:GateOwner }
        }
        # Only these two keys are read. A record an earlier version wrote can carry others - the stamp
        # of the fallback tool this reader used to ask until 2026-11-15 - and those are carried along
        # untouched and never read, so an existing file keeps working with nothing to migrate.
        if (-not $state.Contains('hold')) { $state['hold'] = $null }
        if (-not $state.Contains('history') -or $null -eq $state['history']) { $state['history'] = @() }
        $state['history'] = @($state['history'])

        $before = $state | ConvertTo-Json -Depth 8 -Compress
        if ($Change) { & $Change $state }
        $after = $state | ConvertTo-Json -Depth 8 -Compress
        if ($after -ne $before -or -not $text.Trim()) {
            $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
            [System.IO.File]::WriteAllText($temp, ($state | ConvertTo-Json -Depth 8),
                                           [System.Text.UTF8Encoding]::new($false))
            [System.IO.File]::Move($temp, $Path, $true)
            $temp = $null
        }
        [pscustomobject]@{ ok = $true; state = $state; problem = '' }
    } catch {
        & $fail "the gate file $Path could not be used: $($_.Exception.Message)"
    } finally {
        if ($temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
        if ($lock) { $lock.Dispose() }
    }
}

# How many minutes until the next reading - the King's cadence, the one place it is decided. A
# percentage that could not be read takes the ordinary interval: the close one is for a window
# known to be near its limit, and an unknown is not known to be.
function Get-UsageReadIntervalMinutes {
    [CmdletBinding()]
    param(
        $Percent,
        [double]$IntervalMinutes      = $script:ReadIntervalMinutes,
        [double]$CloseIntervalMinutes = $script:CloseReadIntervalMinutes
    )

    $n = ConvertTo-UsageNumber $Percent
    if ($null -ne $n -and $n -ge $script:CloseFromPercent) { return $CloseIntervalMinutes }
    $IntervalMinutes
}

# The figure a reading lets anything act on: the measurement where there is one, otherwise the
# floor, otherwise $null. Never 0 for "not known".
function Get-UsageActedPercent {
    [CmdletBinding()]
    param($Reading)

    if ("$(Get-JsonField $Reading 'status')" -eq 'has-usage') {
        $n = ConvertTo-UsageNumber (Get-JsonField $Reading 'percent')
        if ($null -ne $n) { return $n }
    }
    ConvertTo-UsageNumber (Get-JsonField $Reading 'floorPercent')
}

# A JSON field that must be a number, as a double - or $null where it is anything else.
#
# WHY THIS IS NOT A CAST. `[double]$Value` on a field the tool wrote as a word, an object or a list
# raises a terminating error, and the one caller that matters runs under
# $ErrorActionPreference = 'Stop' with nothing between it and the dispatch. A percentage that cannot
# be read is the `unknown` this module already has an answer for, so it is converted here and tested
# for $null there rather than thrown from the middle of a reading.
#
# $true converts to 1 and would read as one percent spent, so a boolean is refused by name rather
# than left to the framework. NaN and infinity go the same way: both survive a conversion and
# neither is a percentage anything downstream can compare against.
function ConvertTo-UsageNumber {
    [CmdletBinding()]
    param($Value)

    if ($null -eq $Value)  { return $null }
    if ($Value -is [bool]) { return $null }
    if ($Value -is [string] -and -not $Value.Trim()) { return $null }

    $n = $null
    try { $n = [System.Convert]::ToDouble($Value, [cultureinfo]::InvariantCulture) } catch { return $null }
    if ([double]::IsNaN($n) -or [double]::IsInfinity($n)) { return $null }
    $n
}

# The reset time as an ISO string, or '' when the tool did not give one that parses.
#
# Separate from the percentage on purpose. A reset time that cannot be read is not evidence against
# a percentage that was read perfectly well, and collapsing the two would throw away the answer over
# the footnote. Parsed by the framework rather than by anything hand-written here.
function ConvertTo-UsageResetTime {
    [CmdletBinding()]
    param($Value)

    if ($null -eq $Value) { return '' }
    if ($Value -is [datetime])       { return ([datetimeoffset]$Value).ToString('o') }
    if ($Value -is [datetimeoffset]) { return $Value.ToString('o') }

    $text = "$Value".Trim()
    if (-not $text) { return '' }
    $parsed = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse($text, [ref]$parsed)) { return $parsed.ToString('o') }
    ''
}

# A reset time and a window name as a person would say them, because `detail` is a line the Hand
# reads out and CLAUDE.md has it translate internal labels before they leave. The window names are
# a closed set of two and anything else passes through as the tool's own word rather than being
# renamed into something this cannot stand behind.
#
# THE DAY IS SAID WHENEVER IT IS NOT TODAY, and that is not decoration. This sentence is pasted
# straight into the dispatch refusal, immediately before "Wait for the window to reset", so it is
# the sentence the user acts on. The limiting window is not always the five-hour one - the weekly
# window bounds the answer often enough to be ordinary - and a reset six days out rendered as a
# bare "10:00" reads as this morning. Nothing errors and no number is wrong; the reader simply
# waits for a time that has already passed and finds the window still spent.
#
# Decided against the local day of the reset itself rather than against a fixed number of hours,
# so a reset at one in the morning says tomorrow's date instead of reading as tonight.
function Format-UsageResetTime {
    [CmdletBinding()]
    param([string]$IsoTime)

    if (-not $IsoTime) { return '' }
    $parsed = [datetimeoffset]::MinValue
    if (-not [datetimeoffset]::TryParse($IsoTime, [ref]$parsed)) { return '' }

    $local = $parsed.ToLocalTime()
    $when  = $local.ToString('HH:mm') + ' local time'
    if ($local.Date -ne (Get-Date).Date) { $when += ' on ' + $local.ToString('ddd d MMM') }
    " It resets at $when."
}

function Format-UsageWindowName {
    [CmdletBinding()]
    param([string]$Id)

    switch ($Id) {
        'five_hour' { return 'the session window' }
        'seven_day' { return 'the weekly window' }
    }
    $Id
}

# The same two windows in the one or two words the pulse has room for.
function Format-UsageWindowShortName {
    [CmdletBinding()]
    param([string]$Id)

    switch ($Id) {
        'five_hour' { return 'session' }
        'seven_day' { return 'week' }
    }
    $Id
}

# WHICH ACCOUNT THIS PERCENTAGE BELONGS TO, AND WHY IT HAS TO BE SAID OUT LOUD.
#
# The probe runs as whichever account Claude Code's live credential file holds, and on this machine
# that file is swapped between two accounts by a script of the King's own. So the percentage is
# always about whichever account is active at that moment, and a switch changes which pool it
# describes with nothing visible to show it. Two readings either side of a switch are about
# different quotas and must never be compared.
#
# THE NAME ONLY. This opens one file that holds one word. It never reads, logs or stores anything
# from a credential file, and nothing here may start: the deliverable stops at knowing which account
# is active, and the account-switch machinery is none of this module's business.
#
# An absent file is the ordinary state on a machine with no such script, and reads as no account
# rather than as an error.
function Get-ActiveAccountName {
    [CmdletBinding()]
    param()

    $profileRoot = $null
    try { $profileRoot = Get-UserHomePath } catch { return '' }
    $path = Join-Path $profileRoot '.claude' 'accounts' '.active'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
    try {
        $name = (Get-Content -LiteralPath $path -Raw -ErrorAction Stop).Trim()
    } catch { return '' }
    # One word, and only a plausible one. A file holding anything else is not a name this can vouch
    # for, and reporting whatever it happened to contain would put unchecked text into the pulse.
    if ($name -match '\A[A-Za-z0-9._-]{1,64}\z') { return $name }
    ''
}

# The account's own windows - the only ones that bound a dispatch - each carrying what could be
# read off it and what could not.
#
# .id           five_hour or seven_day
# .percent      the used percentage, or $null where the tool wrote something that is not a number
# .resetsAt     when it resets, ISO, or '' where the tool gave no time this could read
# .resetStatus  known | unreadable | rolled
# .applies      whether this window bounds the dispatch running now
#
# ONLY THE ACCOUNT-LEVEL WINDOWS, AND THAT FILTER ALONE CARRIES THE MEASURED TRAP. A single model's
# window bounds that model and a spend cap bounds spending; neither says whether the next worker can
# run. `extra_usage` on this machine reports 100 percent used with no reset time at all, and taking
# the worst percentage across the whole list would answer 100 for ever - blocking every dispatch
# permanently, which is the hard block this guard is written never to perform. It is excluded
# because it is neither `five_hour` nor `seven_day`, so it never reaches the reset rule below.
#
# A MISSING RESET TIME DOES NOT DISQUALIFY AN ACCOUNT WINDOW - IT ONLY COSTS THE CLAIM ABOUT WHEN IT
# CLEARS. The percentage is what bounds the dispatch and it was read perfectly well; throwing it
# away over the footnote is how a session window reported at 95 percent disappeared while the reader
# answered a confident 30 from the week, and a worker went out into it. So the number survives and
# only `resetsAt` is lost. A session or weekly window at 100 percent with no reset therefore refuses,
# which is right - unlike the spend cap, that one really does bound the next worker.
#
# A RESET ALREADY IN THE PAST IS DIFFERENT AND IS STILL DISCARDED. That pool has genuinely rolled, so
# its percentage describes a window that is over rather than the one running now.
#
# NOTHING IS DROPPED IN SILENCE EITHER WAY. Every window present comes back annotated, and
# Format-UsageWindowNotes turns what could not be read into a sentence beside the percentage - an
# unreadable input has to read as unreadable rather than simply vanishing.
function Get-AccountUsageWindows {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][array]$Windows, [datetimeoffset]$Now)

    if (-not $PSBoundParameters.ContainsKey('Now')) { $Now = [datetimeoffset]::UtcNow }

    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($id in $script:AccountWindowIds) {
        $w = @($Windows | Where-Object { (Get-JsonField $_ 'id') -eq $id }) | Select-Object -First 1
        if (-not $w) { continue }

        $iso    = ConvertTo-UsageResetTime (Get-JsonField $w 'resetsAt')
        $status = 'known'
        $reset  = [datetimeoffset]::MinValue
        if (-not $iso -or -not [datetimeoffset]::TryParse($iso, [ref]$reset)) {
            $iso    = ''
            $status = 'unreadable'
        } elseif ($reset -le $Now) {
            $status = 'rolled'
        }

        $out.Add([pscustomobject]@{
            id          = $id
            percent     = ConvertTo-UsageNumber (Get-JsonField $w 'percentUsed')
            resetsAt    = $iso
            resetStatus = $status
            applies     = ($status -ne 'rolled')
        })
    }
    return , $out
}

# What could not be read off the account's windows, as a sentence to sit beside the percentage.
#
# THE POINT IS THAT DISCARDED EVIDENCE IS NEVER SILENT. This module already splits an absent
# `windows` field from an empty one so a renamed field cannot read as a settled fact; the same rule
# has to hold one level down, or a window the reader threw away leaves the answer looking whole. A
# reading that names what it could not use is one a person can judge; one that quietly drops it is
# not, and that is the defect this whole feature exists to prevent.
function Format-UsageWindowNotes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][array]$Windows)

    $notes = @()
    foreach ($w in $Windows) {
        $named = Format-UsageWindowName -Id $w.id
        if (-not $w.applies) {
            $notes += "$named was left out because its own reset time has already passed, so that " +
                      'window is over'
            continue
        }
        if ($w.resetStatus -eq 'unreadable') {
            $notes += "$named carries no reset time this could read, so its percentage still counts " +
                      'and only when it clears is unknown'
        }
        if ($null -eq $w.percent) {
            $notes += "$named reported a used percentage this could not read as a number"
        }
    }
    if ($notes.Count -eq 0) { return '' }
    # Each note is its own sentence following a full stop, so it opens in upper case. The window
    # names are written for the middle of a sentence - "the session window" - and reading one back
    # as the start of one is the only place that shows.
    ' ' + (@($notes | ForEach-Object { $_.Substring(0, 1).ToUpper() + $_.Substring(1) }) -join '. ') + '.'
}

# The applicable window NEAREST ITS THRESHOLD, which is the one a dispatch is really bounded by.
#
# Not the session window alone. An overnight run sits comfortably inside a five-hour window and
# still burns the week, and the weekly window resets in days rather than hours, so tripping that one
# costs far more. Both are considered and the worse of them decides.
function Select-DrivingUsageWindow {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][array]$Applicable)

    @($Applicable | Where-Object { $null -ne $_.percent } |
        Sort-Object -Property percent -Descending) | Select-Object -First 1
}

# One reading's fields before anything has been read into them, so a caller reads every answer -
# a measurement, a hold, a failure - from the same shape.
#
# `generatedAt` and `schemaVersion` were stamped by the fallback tool this reader asked until
# 2026-11-15. The probe stamps neither, so both stay '' - kept so a caller that reads them finds the
# field rather than an error.
function New-UsageReading {
    [CmdletBinding()]
    param([string]$Account = '', [string]$TakenAt = '')

    [ordered]@{
        status        = 'unknown'
        signal        = ''
        percent       = $null
        floorPercent  = $null
        stale         = $false
        detail        = ''
        resetsAt      = ''
        window        = ''
        windows       = $null
        account       = $Account
        generatedAt   = ''
        schemaVersion = ''
        source        = ''
        previous      = $null
        takenAt       = $TakenAt
    }
}

function Complete-UsageReading {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Reading,
        [Parameter(Mandatory)][string]$Status,
        [Parameter(Mandatory)][string]$Signal,
        [Parameter(Mandatory)][string]$Detail
    )

    $Reading.status = $Status
    $Reading.signal = $Signal
    $Reading.detail = $Detail
    [pscustomobject]$Reading
}

# From a list of windows to an answer. -Source names where the windows came from at the start of a
# sentence.
#
# WHICH WINDOW, AND WHY IT IS THE WORST OF ONLY SOME OF THEM. An account reports several windows and
# they do not all bound the same thing. The session and weekly windows both bound every dispatch, so
# the threshold is taken across BOTH and the one nearest its limit decides - an overnight run sits
# comfortably inside a five-hour window while burning the week, and the weekly one resets in days
# rather than hours, so tripping it costs far more. A single model's window and a spend cap bound
# something else and are excluded, as is an account window whose reset has already passed - that
# pool has rolled. A missing or unreadable reset time costs only the claim about when the window
# clears, never the percentage. Get-AccountUsageWindows owns those rules and the measured trap
# behind them, and nothing it drops is dropped in silence.
function Resolve-UsageWindows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Reading,
        [Parameter(Mandatory)][AllowEmptyCollection()][array]$Windows,
        [Parameter(Mandatory)][string]$Source
    )

    # The account's own windows, looked up BY ID and never by position, each annotated with what
    # could be read off it. Get-AccountUsageWindows owns which windows those are and what makes
    # one of them stop applying.
    $present = Get-AccountUsageWindows -Windows $Windows

    # A LIST OF WINDOWS THIS RECOGNISES NONE OF IS NOT AN ACCOUNT WITH NO WINDOWS. It is the
    # tool saying something this cannot read, and the difference decides whether every dispatch
    # from now on is guarded. `no-usage` is the one answer that neither refuses nor warns, so
    # settling on it here would switch the guard off permanently and tell nobody - which is
    # exactly what a renamed window id would produce. This is `unknown`, which warns and still
    # dispatches, so the reader stays fail-open while saying plainly what it saw.
    #
    # The ids it did report are named, because the whole point is that a person can tell a
    # rename from an account that really has only a spend cap.
    if ($present.Count -eq 0) {
        $seen = @($Windows | ForEach-Object { "$(Get-JsonField $_ 'id')".Trim() } |
                  Where-Object { $_ } | Select-Object -Unique)
        $listed = if ($seen.Count -gt 0) {
            ' It reported ' + ($seen -join ', ') + ' instead.'
        } else { ' None of them carried an id this could read.' }
        return Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'no-account-windows' -Detail (
            "$Source reported usage windows for the Claude account and not one of them is " +
            'the session or weekly window this reads, so how much of the window is spent was ' +
            'not established - a renamed window id arrives looking exactly like this.' + $listed)
    }

    # Every account window present, with the percentage this reading can stand behind for each -
    # $null where the tool wrote no number or the window has already rolled. The pulse shows both
    # windows from this; only the driving one below is ever acted on.
    $Reading.windows = @($present | ForEach-Object {
        [pscustomobject]@{ id = $_.id; percent = $(if ($_.applies) { $_.percent } else { $null }) }
    })

    # Every note this reading could carry, computed once from every window present rather than
    # only from the ones that survived - a window that was dropped is exactly the one whose
    # absence has to be said out loud.
    $notes      = Format-UsageWindowNotes -Windows $present
    $applicable = @($present | Where-Object { $_.applies })
    if ($applicable.Count -eq 0) {
        return Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'no-applicable-window' -Detail (
            "$Source reported the Claude account's windows and every one of them has " +
            'already reset, so none of them describes a window that is currently running and ' +
            'how much is spent is not known.' + $notes)
    }

    $driving = Select-DrivingUsageWindow -Applicable $applicable
    if (-not $driving) {
        return Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'no-percentage' -Detail (
            "$Source reported the Claude account's windows and a used percentage could not " +
            'be read from any of them, so the usage window is not known.' + $notes)
    }

    $Reading.window   = $driving.id
    $Reading.resetsAt = $driving.resetsAt
    $named = Format-UsageWindowName -Id $driving.id
    $when  = Format-UsageResetTime -IsoTime $driving.resetsAt

    $others = @($applicable | Where-Object { $_.id -ne $driving.id -and $null -ne $_.percent })
    $beside = if ($others.Count -gt 0) {
        ' It is the nearest its limit of ' +
        (@(@($driving) + $others | ForEach-Object {
            "$(Format-UsageWindowName -Id $_.id) at $([Math]::Round($_.percent, 1)) percent"
        }) -join ' and ') + '.'
    } else { '' }

    $Reading.percent = $driving.percent
    Complete-UsageReading -Reading $Reading -Status 'has-usage' -Signal 'driving-window' -Detail (
        "$([Math]::Round($driving.percent, 1)) percent of $named is spent." + $when + $beside + $notes)
}

# One reading from the headless probe, the only source there is. Anything short of a percentage
# comes back `unknown` with a named signal and what went wrong as its detail - `probe-failed` where
# the probe could not answer, or Resolve-UsageWindows' own signal where it answered and that could
# not settle - never a number, and never `no-usage`, because the probe has never been seen to say
# there is nothing to report.
function Read-UsageFromProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Reading,
        [int]$TimeoutSeconds = $script:DefaultProbeTimeoutSeconds
    )

    $lead = 'How much of the usage window is spent could not be established: '
    $r = Invoke-UsageProbe -TimeoutSeconds $TimeoutSeconds
    if (-not $r.ok) {
        # Invoke-UsageProbe's own message already names the probe or Claude Code as its subject.
        return Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'probe-failed' -Detail (
            $lead + "$("$($r.error)".Trim().TrimEnd('.')).")
    }
    $parsed = ConvertFrom-UsageProbe -Value $r.value
    if (-not $parsed.ok) {
        $why = $parsed.problem
        if ($null -ne $r.exitCode -and $r.exitCode -ne 0) { $why += ", and it exited $($r.exitCode)" }
        if ($r.error) { $why += " saying: $("$($r.error)".TrimEnd('.'))" }
        return Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'probe-failed' -Detail (
            $lead + "the usage probe ran and $why.")
    }
    Resolve-UsageWindows -Reading $Reading -Windows $parsed.windows -Source 'The usage probe'
}

# THE HOLD AT 90 PERCENT. Once a reading puts the driving window at or past 90 percent, nothing reads
# that window again until its own reset time has passed - not the pulse, not night's watch, not a
# dispatch - because the last tenth is what keeps the watch alive across the gap. The answer in the
# meantime is the held figure as a floor, which is sound because consumption never falls inside a
# window: the dispatch refusal and the watch's pause both act on it exactly as they act on any floor.
# The first read after the reset is the confirming one, and Save-UsageReading clears or renews the
# hold from what it finds.
#
# A HELD READING IS AN UNKNOWN, NEVER A NUMBER. It describes an earlier moment, so `percent` stays
# unset and the figure is carried as `floorPercent` - a lower bound the dispatch refusal may act on,
# and that nothing ever presents as the answer.
#
# COMPARED RAW, SHOWN ROUNDED DOWN, and the two are not in tension. The guard's safety is carried
# entirely by the comparison, which the dispatch refusal makes against the exact double and never
# against the digits. What is shown is a different job: "at least" is a claim about the evidence,
# and at a true 89.2 the sentence "at least 90 percent is spent" asserts more than the reading
# supports. Rounding a lower bound DOWN is what keeps "at least" true, so every rendering of a
# floor - here, the dispatch refusal and the pulse - floors it.
#
# Scoped to the account it was taken on, because the reading follows whichever account is active
# and another account's pool is not held. A gate file that cannot be read holds nothing: what that
# costs is one probe, which is the fail-open direction.
function Get-UsageHeldReading {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Reading,
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][datetimeoffset]$Now
    )

    $u = Update-UsageGateState -Path $StatePath
    if (-not $u.ok) { return $null }
    $hold = $u.state['hold']
    if ($hold -isnot [System.Collections.IDictionary]) { return $null }
    if ("$($hold['account'])" -ne "$($Reading.account)") { return $null }

    $iso   = ConvertTo-UsageResetTime $hold['resetsAt']
    $reset = [datetimeoffset]::MinValue
    if (-not $iso -or -not [datetimeoffset]::TryParse($iso, [ref]$reset) -or $reset -le $Now) { return $null }
    $percent = ConvertTo-UsageNumber $hold['percent']
    if ($null -eq $percent) { return $null }

    $Reading.floorPercent = $percent
    $Reading.stale        = $true
    $Reading.window       = "$($hold['window'])"
    $Reading.resetsAt     = $reset.ToString('o')
    $Reading.source       = 'hold'
    $named = Format-UsageWindowName -Id $Reading.window
    $taken = ConvertTo-UsageResetTime $hold['takenAt']
    $at    = if ($taken) { " taken at $taken," } else { '' }
    Complete-UsageReading -Reading $Reading -Status 'unknown' -Signal 'held-at-limit' -Detail (
        "The last reading,$at put $named at $([Math]::Floor($percent)) percent, and from " +
        "$script:HoldFromPercent percent nothing reads that window again until it resets, so no " +
        "current percentage is given. At least $([Math]::Floor($percent)) percent of $named is " +
        'spent, which is a floor rather than a reading.' + (Format-UsageResetTime -IsoTime $Reading.resetsAt))
}

# Records a reading that answered, sets or clears the hold from it, and hands it back carrying the
# earlier reading a climb can be measured from.
#
# .previous is the newest recorded reading from the SAME window - same account, same window id, the
# same reset time to within two minutes - taken at least the read interval for this reading's
# percentage before it, or $null. The probe reports whole percentage points, so a younger baseline
# turns one point of rounding into a steep climb; and the pulse, the watch and every dispatch share
# this history, so the newest reading old enough is searched for rather than the newest one. The
# reset time is what tells one five-hour window from the next, so a reading from before a reset is
# never a baseline for one after it. A gate file that cannot be written costs the baseline and the
# hold, never the reading.
function Save-UsageReading {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Reading,
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][datetimeoffset]$Now
    )

    $entry = @{
        account  = "$($Reading.account)"
        window   = "$($Reading.window)"
        percent  = $Reading.percent
        resetsAt = "$($Reading.resetsAt)"
        takenAt  = "$($Reading.takenAt)"
        source   = "$($Reading.source)"
    }
    $box = @{ previous = $null; now = $Now; entry = $entry
              minAge = (Get-UsageReadIntervalMinutes -Percent $Reading.percent) }

    $null = Update-UsageGateState -Path $StatePath -Change {
        param($s)
        $mine  = $box.entry
        $reset = [datetimeoffset]::MinValue
        $hasReset = [datetimeoffset]::TryParse($mine.resetsAt, [ref]$reset)
        $history = @($s['history'] | Where-Object { $_ -is [System.Collections.IDictionary] })

        if ($hasReset) {
            for ($i = $history.Count - 1; $i -ge 0; $i--) {
                $h = $history[$i]
                if ("$($h['account'])" -ne $mine.account -or "$($h['window'])" -ne $mine.window) { continue }
                $hReset = [datetimeoffset]::MinValue
                $hTaken = [datetimeoffset]::MinValue
                $hResetIso = ConvertTo-UsageResetTime $h['resetsAt']
                $hTakenIso = ConvertTo-UsageResetTime $h['takenAt']
                if (-not [datetimeoffset]::TryParse($hResetIso, [ref]$hReset)) { continue }
                if (-not [datetimeoffset]::TryParse($hTakenIso, [ref]$hTaken)) { continue }
                if ([Math]::Abs(($hReset - $reset).TotalMinutes) -gt 2) { continue }
                if (($box.now - $hTaken).TotalMinutes -lt $box.minAge) { continue }
                $p = ConvertTo-UsageNumber $h['percent']
                if ($null -eq $p) { continue }
                $box.previous = [pscustomobject]@{
                    percent = $p; window = "$($h['window'])"; resetsAt = $hResetIso
                    takenAt = $hTakenIso; source = "$($h['source'])"
                }
                break
            }
        }

        $s['history'] = @(@($history) + @($mine) | Select-Object -Last $script:GateHistoryLimit)

        $current = $s['hold']
        if ($null -ne $mine.percent -and $mine.percent -ge $script:HoldFromPercent -and
            $hasReset -and $reset -gt $box.now) {
            $s['hold'] = $mine
        } elseif ($current -is [System.Collections.IDictionary] -and "$($current['account'])" -eq $mine.account) {
            $s['hold'] = $null
        }
    }

    $Reading.previous = $box.previous
    $Reading
}

# How much of the current usage window is spent.
#
# .status        has-usage | no-usage | unknown
# .signal        what settled it
# .percent       the percentage used, or $null - NEVER 0 as a stand-in for "not known", and set
#                ONLY on a current reading. A held one leaves it unset and fills floorPercent.
# .floorPercent  a lower bound from a held reading, or $null. Never an answer.
# .stale         whether the reading describes an earlier moment, which only the hold does
# .detail        one line naming the evidence, written to be read to a person
# .resetsAt      when the driving window resets, ISO, or '' where that could not be read
# .window        which window the percentage came from, or ''
# .windows       every account window the reading saw, @{ id; percent }, percent $null where it
#                could not be read or has rolled - or $null where no window list was read. Shown
#                by the pulse and never acted on; .percent is the only figure anything acts on.
# .account       which account the reading belongs to, or '' where that could not be read
# .generatedAt   always '' - New-UsageReading owns why the field is kept
# .schemaVersion always '' - likewise
# .source        which source answered: probe | hold - the hold being no source asked at all - or ''
#                where none did
# .previous      the earlier reading of this same window a climb is measured from, or $null -
#                Save-UsageReading owns which reading that is
# .takenAt       when this reading was taken, ISO
#
# THE ORDER, AND WHAT EACH STEP COSTS WHEN IT FAILS.
#   1. The hold: a window already read at or past 90 percent is not read again until it resets,
#      and answers `unknown`, `held-at-limit`, with the held figure as a floor.
#   2. The probe: one headless turn, answering only with a percentage.
#   3. A probe that falls short of a percentage: `unknown`, no percentage and no floor, saying what
#      the probe said - `probe-failed` where it could not answer, or Resolve-UsageWindows' own
#      signal where it answered and that could not settle. Never a number, and nothing else is asked.
function Get-UsageWindow {
    [CmdletBinding()]
    param(
        [int]$ProbeTimeoutSeconds = $script:DefaultProbeTimeoutSeconds,
        # Empty is every caller but a test: the gate file under this installation's state\.
        [string]$StatePath        = ''
    )

    $account = Get-ActiveAccountName
    $now     = Get-UsageNow
    $taken   = $now.UtcDateTime.ToString('o')

    # NOTHING BELOW MAY LEAVE THIS FUNCTION AS AN EXCEPTION, and the try is what guarantees it
    # rather than each read being individually careful. Dispatch-Worker.ps1 calls this under
    # $ErrorActionPreference = 'Stop' as the first check of a dispatch, so a throw would stop the
    # dispatch dead - turning a guard that was written to fail OPEN into the hard block the whole
    # design rules out. A reading nobody could take is `unknown`, whatever went wrong taking it.
    try {
        if (-not $StatePath.Trim()) { $StatePath = Get-UsageStatePath }

        $held = Get-UsageHeldReading -Reading (New-UsageReading -Account $account -TakenAt $taken) `
                    -StatePath $StatePath -Now $now
        if ($held) { return $held }

        $probe = Read-UsageFromProbe -Reading (New-UsageReading -Account $account -TakenAt $taken) `
                     -TimeoutSeconds $ProbeTimeoutSeconds
        if ($probe.status -eq 'has-usage') {
            $probe.source = 'probe'
            return Save-UsageReading -Reading $probe -StatePath $StatePath -Now $now
        }
        $probe
    } catch {
        # A fresh reading rather than one carried out of the failure. A field set on the way to a
        # throw is a half-finished answer, and a percentage carried out of a reading that failed is
        # the fabrication this module exists to refuse.
        Complete-UsageReading -Reading (New-UsageReading -Account $account -TakenAt $taken) `
            -Status 'unknown' -Signal 'lookup-failed' -Detail (
                'How much of the usage window is spent could not be established: the reading ' +
                "failed with something this could not read ($($_.Exception.Message)).")
    }
}

# What the fleet is doing, taken from the readers that already join intent to liveness rather than
# from a second inventory of this module's own. Get-CrewStatus.ps1 owns the join to the record; this
# is the seam that lets the pulse be exercised without a herdr server.
#
# `live` ON EACH ROW IS RESTAMPED FROM -Liveness, the answer Get-HerdrLiveness gave this tick, and
# never left as the crew reader's own. That reader is a display: it reads herdr through the collapsed
# Get-HerdrAgents, where an agent list that could not be read looks exactly like an empty one, so on
# its word a failed read is a fleet with nothing running. The pulse decides on the answer, so the
# reader that keeps "could not ask" apart from "nobody is there" is the one that says who is live -
# and a liveness that was not read is refused here rather than joined, because there is nothing to
# join a row to.
function Get-UsageFleet {
    [CmdletBinding()]
    param(
        [string]$CrewStatePath = '',
        [Parameter(Mandatory)]$Liveness
    )

    if ("$(Get-JsonField $Liveness 'state')" -notin @('live', 'none')) {
        throw ("The fleet cannot be joined to a liveness that was not read: herdr answered " +
               "'$(Get-JsonField $Liveness 'state')' ($(Get-JsonField $Liveness 'evidence')).")
    }
    # Assigned before it is looped: Get-JsonField hands a list back whole, as one item.
    $listed = Get-JsonField $Liveness 'workers'
    $names = @(foreach ($a in @($listed)) {
        $n = "$(Get-JsonField $a 'name')"
        if ($n) { $n }
    })

    # INVOKED IN A CHILD SCOPE WITH STRICT MODE OFF, the same way bin\Get-SurveySnapshot.ps1 calls
    # this very script and for the same reason. A script run with `&` inherits the caller's strict
    # mode, this module runs under Latest, and Get-CrewStatus.ps1 reads fields that are optional in
    # practice - a crew record written by an older version with no `stage`, a herdr agent with no
    # `title`. Under Latest each of those is an exception instead of a $null, and one such record
    # would take the pulse out for the whole session: the tick throws, the loop's containment turns
    # it into a warning, and it does the same again every interval from then on.
    #
    # Assigned inside each branch rather than from the `if`, which would unroll the script's list.
    $script = Join-Path $PSScriptRoot 'Get-CrewStatus.ps1'
    if ($CrewStatePath) {
        $rows = & { Set-StrictMode -Off; & $script -StatePath $CrewStatePath }
    } else {
        $rows = & { Set-StrictMode -Off; & $script }
    }

    foreach ($row in $rows) {
        # An id herdr can never have been told cannot be live, the same answer the crew reader gives.
        $herdrName = $null
        try { $herdrName = ConvertTo-HerdrAgentName -Name "$(Get-JsonField $row 'id')" } catch { }
        $row.live = [bool]($herdrName -and $herdrName -in $names)
    }
    return , $rows
}

# Whether the crew record holds any work that is not over and not cleaned up - cleanup can run at
# `ready`, which leaves that stage in place - read from the file alone. Throws where
# the record cannot be read, so the caller can keep that apart from a record with nothing in it.
function Test-UsageCrewUnfinished {
    [CmdletBinding()]
    param([string]$CrewStatePath = '')

    $path = if ($CrewStatePath) { $CrewStatePath } else { Join-Path (Get-KingshandHome) 'state' 'crew.json' }
    $crew = Import-CrewState -Path $path
    foreach ($rec in @($crew.workers.Values)) {
        $stage = if ($rec -is [System.Collections.IDictionary]) { "$($rec['stage'])" } else { '' }
        $tornDown = $rec -is [System.Collections.IDictionary] -and "$($rec['torn_down_at'])"
        if (-not $tornDown -and -not (Test-CrewStageOver -Stage $stage)) { return $true }
    }
    $false
}

# WHO IS RUNNING RIGHT NOW: a crew record whose helper the liveness reader lists, and whose stage is
# not over. Both, because each catches what the other cannot.
#
#   .known     $false where liveness could not be read and the record holds unfinished work - then
#              nobody is named and nothing is counted
#   .workers   the running rows, empty whenever .known is $false
#   .why       what could not be read, in a few words, and empty when .known is $true
#
# LIVE, NEVER A STAGE. A stage is what was intended, written once and never taken back, so a record
# reading `implementing` for a helper that died says nothing about now. Liveness alone decides.
#
# AND NOT OVER, because live is not running either. A helper whose work has merged, been reported or
# failed stays listed by herdr until its cleanup closes it - minutes or hours later - and counting it
# printed "8 running" with one helper working. Test-CrewStageOver owns which stages are over.
#
# UNKNOWN IS NEVER A COUNT. Where liveness could not be read the answer is that nobody can say how
# many are running - not zero, which would be the display reader's collapse all over again, and not
# the last count, which is a figure from another moment.
#
# UNLESS THE RECORD HOLDS NO UNFINISHED WORK. Then nothing kingshand dispatched can be running,
# whatever herdr would have said, so the answer is nothing running and the pulse takes no reading -
# the King's word: a machine where herdr cannot be read would otherwise run the probe every tick
# with nothing to spend it. The record is read straight from the file, never through the liveness
# that just failed, and a record that cannot be read leaves the answer unknown.
function Get-UsageRunning {
    [CmdletBinding()]
    param([string]$CrewStatePath = '')

    $liveness = Get-HerdrLiveness
    $state = "$(Get-JsonField $liveness 'state')"
    if ($state -eq 'none') {
        return [pscustomobject]@{ known = $true; workers = @(); why = '' }
    }
    if ($state -ne 'live') {
        $unfinished = $true
        try { $unfinished = Test-UsageCrewUnfinished -CrewStatePath $CrewStatePath } catch { }
        if (-not $unfinished) {
            return [pscustomobject]@{ known = $true; workers = @(); why = '' }
        }
        $why = switch ("$(Get-JsonField $liveness 'read')") {
            'herdr'  { 'herdr was not found' }
            'server' { "herdr's server could not be read" }
            'agents' { "herdr's agent list could not be read" }
            default  { 'liveness could not be read' }
        }
        return [pscustomobject]@{ known = $false; workers = @(); why = $why }
    }

    $fleet = Get-UsageFleet -CrewStatePath $CrewStatePath -Liveness $liveness
    $running = @($fleet | Where-Object {
        $true -eq (Get-JsonField $_ 'live') -and
        -not (Test-CrewStageOver -Stage "$(Get-JsonField $_ 'stage')")
    })

    # THE GATE RUN, FOR EVERY WORKER STILL DOING ITS OWN WORK - see Get-WorkerPhrase. Read only
    # where the record is still at a stage the worker itself moves through and nothing writes back,
    # and only where it is not stuck on a question, which says more than any gate could.
    $inOwnWork = @($running | Where-Object {
        "$(Get-JsonField $_ 'stage')" -in $script:OwnWorkStages -and
        "$(Get-JsonField $_ 'agentState')" -ne 'blocked'
    })
    if ($inOwnWork.Count -gt 0) {
        $path = if ($CrewStatePath) { $CrewStatePath }
                else { Join-Path (Get-KingshandHome) 'state' 'crew.json' }
        # A record that cannot be read leaves every gate unreadable, never skipped: skipping it
        # would hand each worker back to the stage that is the stale word this read replaces.
        $crew = $null
        try { $crew = Import-CrewState -Path $path } catch { }
        foreach ($row in $inOwnWork) {
            $id  = "$(Get-JsonField $row 'id')"
            $rec = if ($crew -and $crew.workers.Contains($id)) { $crew.workers[$id] } else { $null }
            $gate = Get-UsageWorkerGate -Record $rec
            $row | Add-Member -NotePropertyName 'gate' -NotePropertyValue $gate -Force
        }
    }
    [pscustomobject]@{ known = $true; workers = $running; why = '' }
}

# The stages a worker moves through on its own, which nothing ever writes back to the record:
# `dispatched` is written when the brief is handed over and stays until the Hand reads the finished
# work and sets `gating`, so a worker on its second gate park still reads `dispatched`.
$script:OwnWorkStages = @('dispatched', 'implementing')

# What one worker's own gate run is doing, read through Get-GateRunState from its isolated copy and
# guarded to its own branch. `-Record` is that worker's crew record, or $null where there is none.
#
# Never throws, and never answers anything but the gate reader's own state: a record that names no
# copy or no branch, or a read that fails, comes back `unreadable` with why, because "could not ask"
# must not read as "no run", which is a phase of its own.
function Get-UsageWorkerGate {
    [CmdletBinding()]
    param([AllowNull()]$Record)

    $refuse = {
        param($signal, $detail)
        [pscustomobject]@{ status = 'unreadable'; signal = $signal; detail = $detail
                           outcome = ''; isParked = $false }
    }
    if ($Record -isnot [System.Collections.IDictionary]) {
        return & $refuse 'no-record' 'the crew record for this worker could not be read'
    }
    $worktree = "$($Record['worktree'])"
    $branch   = "$($Record['branch'])"
    if (-not $worktree -or -not $branch) {
        return & $refuse 'no-branch' 'the crew record names no isolated copy or no branch'
    }
    try {
        Get-GateRunState -RepoPath $worktree -Branch $branch
    } catch {
        & $refuse 'lookup-failed' "the gate run could not be read: $($_.Exception.Message)"
    }
}

# What one live worker is doing, in the King's own words rather than in a stage label.
#
# The map is a closed set, which is the whole reason the phrase comes from the stage and not from
# the worker's screen: a pane title is free text a person never wrote to a schema, and reading a
# phase out of it is the open-ended scan standing criterion 12 forbids. A stage this does not
# recognise says so for that worker rather than being guessed at or quietly dropped. The pulse never
# asks it about work that is over - Get-UsageRunning leaves that out - so `merged`, `stopped after a
# failure` and `findings delivered` are for a caller that asks about one worker directly.
#
# THE GATE RUN FIRST, WHILE THE RECORD CANNOT FOLLOW. A worker at `dispatched` or `implementing` is
# moving through its own work and nothing writes that back - the record said `dispatched`, and the
# pulse said `starting`, for a worker sitting on its second review-gate park. So for those stages the
# `gate` Get-UsageRunning attached decides: a run with no outcome is running checks or parked on a
# decision, and a run with one is history read as working, exactly as no run on the branch is -
# the branch outlives one run, since a relaunch keeps its branch and resets the record to
# dispatched, and a project-session worker keeps one branch across a run of fixes. A gate that
# could not be read says `phase unreadable`, never the stage it would replace.
# Every later stage is written by the Hand after reading the work, so the record answers for it.
function Get-WorkerPhrase {
    [CmdletBinding()]
    param($Worker)

    if ((Get-JsonField $Worker 'agentState') -eq 'blocked') { return 'stuck on a question' }

    $stage = "$(Get-JsonField $Worker 'stage')"
    $gate  = Get-JsonField $Worker 'gate'
    if ($stage -in $script:OwnWorkStages -and $null -ne $gate) {
        $status = "$(Get-JsonField $gate 'status')"
        $signal = "$(Get-JsonField $gate 'signal')"
        if ($status -eq 'has-run') {
            if ("$(Get-JsonField $gate 'outcome')") { return 'working' }
            if ($true -eq (Get-JsonField $gate 'isParked')) { return 'checks parked on a decision' }
            return 'running checks'
        }
        if ($status -eq 'no-run' -and $signal -eq 'gate-response') {
            return 'checks parked on a decision'
        }
        if ($status -eq 'no-run' -and $signal -in @('no-run-reported', 'wrong-branch')) {
            return 'working'
        }
        # Unreadable: no answer the gate gave could be read.
        return 'phase unreadable'
    }

    switch ($stage) {
        # The brief is handed over in the same call that records `dispatched`, so a live helper
        # at this stage is working on it. `starting` was this word, and it outlived the start.
        'dispatched'   { return 'working' }
        'implementing' { return 'working' }
        'gating'       { return 'running checks' }
        'ready'        { return 'waiting on you' }
        'landed'       { return 'merged' }
        'failed'       { return 'stopped after a failure' }
        'paused'       { return 'paused, its work kept' }
        'reported'     { return 'findings delivered' }
    }
    'phase not known'
}

# What to call a worker out loud. Its ticket is the King's noun for the work; the internal id is a
# last resort and only where there is nothing else to say.
function Get-WorkerLabel {
    [CmdletBinding()]
    param($Worker)

    foreach ($field in @('ticket', 'id')) {
        $v = "$(Get-JsonField $Worker $field)".Trim()
        if ($v) { return $v }
    }
    'a worker'
}

# THE ONE ROUNDING OF A PERCENTAGE IN THIS MODULE, so the number the pulse prints and the band that
# decides whether it prints at all cannot disagree. They did: the band floored the raw percentage
# while the line rounded it, so 69.6 and 70.2 fell in different bands and printed the identical
# "70% used" - the same sentence twice, for a change the reader could not see.
function Get-UsagePercentShown {
    [CmdletBinding()]
    param($Percent)

    $n = ConvertTo-UsageNumber $Percent
    if ($null -eq $n) { return $null }
    [int][Math]::Round($n)
}

# Both account windows of a current reading, session first, in the few words the pulse has room
# for: `3% session / 5% week`, or `5% session and week` where the two print the same figure.
#
# BOTH, BECAUSE ONE FIGURE CANNOT BE PLACED. The line used to name only the driving window, and a
# weekly 5 read against the King's own session 3 looked like a wrong number rather than a different
# window. The driving window still decides everything that acts - this only says both.
#
# A WINDOW THAT CANNOT BE READ STAYS IN THE LINE AS UNREADABLE - `week unreadable` - and is never
# left out, because a line with one window missing reads as a line about one window. That covers a
# window the tool did not report, one whose figure is not a number and one that has already rolled.
# A reading carrying no window list at all is one built before the list existed, and gets the
# driving window alone, because nothing says what the other one was.
function Format-UsagePulseWindows {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Reading)

    $shown   = Get-UsagePercentShown (Get-JsonField $Reading 'percent')
    $driving = "$(Get-JsonField $Reading 'window')"
    $listed  = Get-JsonField $Reading 'windows'
    if ($null -eq $listed) {
        if ($driving) { return "$shown% $(Format-UsageWindowShortName -Id $driving)" }
        return "$shown%"
    }

    $parts = @(foreach ($id in $script:AccountWindowIds) {
        $w = @($listed | Where-Object { (Get-JsonField $_ 'id') -eq $id }) | Select-Object -First 1
        [pscustomobject]@{
            name  = Format-UsageWindowShortName -Id $id
            shown = $(if ($w) { Get-UsagePercentShown (Get-JsonField $w 'percent') } else { $null })
        }
    })
    $readable = @($parts | Where-Object { $null -ne $_.shown })
    if ($readable.Count -eq $parts.Count -and @($parts.shown | Select-Object -Unique).Count -eq 1) {
        return "$($parts[0].shown)% " + (@($parts.name) -join ' and ')
    }
    @($parts | ForEach-Object {
        if ($null -ne $_.shown) { "$($_.shown)% $($_.name)" } else { "$($_.name) unreadable" }
    }) -join ' / '
}

# One line. ONE LINE, whatever is live - the tail becomes a count rather than a second line.
function Format-UsagePulse {
    [CmdletBinding()]
    param(
        # $null where nothing was read, because nothing was running.
        [Parameter(Mandatory)][AllowNull()]$Reading,
        [Parameter(Mandatory)][AllowEmptyCollection()][array]$Live,
        # What could not be read where nobody can say how many are running, and then the line says
        # that instead of a count. Empty - every tick whose liveness was read - leaves -Live to say it.
        [string]$RunningUnknown = ''
    )

    # What the number is about, in the few words a one-line pulse has room for: which window, and
    # which account it belongs to - named once, after both windows on a current reading. The account
    # is there because the reading silently follows whichever account is active, so a percentage
    # with no name on it is a percentage the reader cannot place.
    # Every field of the reading is taken through Get-JsonField rather than as a property. This
    # module runs under StrictMode Latest, the reading arrives from a caller, and a reading built
    # before a field existed would otherwise throw here instead of simply not having it.
    $window  = "$(Get-JsonField $Reading 'window')"
    $account = "$(Get-JsonField $Reading 'account')"
    $status  = "$(Get-JsonField $Reading 'status')"

    $notes = @()
    if ($window)  { $notes += (Format-UsageWindowShortName -Id $window) }
    if ($account) { $notes += $account }
    $owner = if ($account) { " ($account)" } else { '' }

    $shown = Get-UsagePercentShown (Get-JsonField $Reading 'percent')
    # A floor is said as "at least" and rounded DOWN, which is what keeps that phrase true - at a
    # true 41.2 the line "at least 42% used" claims more than the reading supports. Printing it as a
    # bare percentage is the thing forbidden here: a bare percentage reads as a measurement, which is
    # exactly how a cached 10 was taken for a current one. No guard rests on these digits.
    $floor = ConvertTo-UsageNumber (Get-JsonField $Reading 'floorPercent')

    # A held floor is not a cache that went stale: it is the reader declining to spend the last
    # tenth of a window on reading it, so it says held.
    $kind = if ("$(Get-JsonField $Reading 'signal')" -eq 'held-at-limit') { 'held' } else { 'stale' }

    $head = if ($null -eq $Reading) {
        'usage not read while nothing runs'
    } elseif ($status -eq 'has-usage' -and $null -ne $shown) {
        (Format-UsagePulseWindows -Reading $Reading) + $owner
    } elseif ($null -ne $floor) {
        "at least $([int][Math]::Floor($floor))% used" +
        $(if ($notes.Count -gt 0) { " ($kind, " + ($notes -join ', ') + ')' } else { " ($kind)" })
    } elseif ($status -eq 'no-usage') {
        'usage not reported here'
    } else {
        'usage unknown'
    }

    if ($RunningUnknown) {
        return ("$head - running count unknown: $RunningUnknown" -replace '[\r\n]+', ' ').Trim()
    }
    if ($Live.Count -eq 0) { return "$head - nothing running" }

    $named = @($Live | Select-Object -First $script:PulseNameLimit | ForEach-Object {
        "$(Get-WorkerLabel $_) $(Get-WorkerPhrase $_)"
    })
    $rest = $Live.Count - $named.Count
    $tail = if ($rest -gt 0) { ", +$rest more" } else { '' }

    $line = "$head - $($Live.Count) running: " + ($named -join ', ') + $tail
    # Composed from a worker's own ticket, which is text somebody typed. A newline in one of them
    # would break the single-line contract at the one moment nobody is watching.
    ($line -replace '[\r\n]+', ' ').Trim()
}

# The one line a quiet pulse says once a full quiet hour has passed: that it is still on, the local
# time of its last real line, and how many workers are running. In the pulse's own shape - what it
# knows, then ` - `, then the fleet - and built from a count and a time alone, so it needs no reading
# and takes none. The day is said whenever the last line was not today, for the reason
# Format-UsageResetTime gives: a bare time from yesterday reads as this morning.
function Format-UsageStillOn {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][datetimeoffset]$Since,
        [Parameter(Mandatory)][datetimeoffset]$Now,
        # $null where liveness could not be read, which is said as unknown and never as a number.
        [Parameter(Mandatory)][AllowNull()][Nullable[int]]$Running
    )

    $local = $Since.ToLocalTime()
    $when  = $local.ToString('HH:mm')
    if ($local.Date -ne $Now.ToLocalTime().Date) { $when += ' on ' + $local.ToString('ddd d MMM') }
    $fleet = if ($null -eq $Running) { 'running count unknown' }
             elseif ($Running -gt 0) { "$Running running" } else { 'nothing running' }
    "still on, nothing new since $when - $fleet"
}

# The pulse: the percentage, how many workers are running, and a few words on each - or NOTHING,
# apart from one still-on line once a full quiet hour has passed.
#
# NOTHING IS THE COMMON CASE AND IT IS THE POINT. A line every interval regardless is the progress
# narration CLAUDE.md hard rule 6 forbids, and the King asked for this so he would not have to ask
# for updates - not so he would get a heartbeat. So it speaks only when the fleet has moved or the
# percentage has crossed into a new band, and the record of what it last said is what it compares
# against.
#
# BUT AN HOUR OF NOTHING SAYS ONE STILL-ON LINE. A pulse that has died and a pulse with nothing to
# say both print nothing, so after $script:PulseQuietMinutes with no line of any kind the pulse says
# it is still on, when its last real line was, and how many workers are running - and then waits
# another full quiet hour. A change speaks at once, as ever. The tick that says it is an ordinary
# tick: it reads exactly what any tick reads, which is nothing at all while nothing runs.
#
# A SILENT TICK UPDATES NOTHING AT ALL, and that is load-bearing rather than incidental. The
# baseline holds the band, shape and account of the last line actually SPOKEN, so it is only
# written on the way out of a tick that spoke. Advance it on a silent tick instead - move the
# assignment above the early return - and every reading becomes its own baseline, nothing ever
# differs from the tick before it, and the pulse goes quiet for good after the first line.
#
# A STILL-ON LINE IS NOT A CHANGE, so it moves the quiet hour's clock and nothing else. Writing the
# baseline there instead would make a real change after it compare against whatever that tick read,
# and a change that happened during the quiet hour would never be said.
function Get-UsagePulse {
    [CmdletBinding()]
    param([string]$CrewStatePath = '')

    # Get-UsageRunning owns what counts as running - live by the liveness reader and not over.
    $running = Get-UsageRunning -CrewStatePath $CrewStatePath
    $live    = @($running.workers)
    $unknown = if ($running.known) { '' } else { "$($running.why)" }

    # NO READING WHILE NOTHING RUNS - the King's word, 2026-10-22. The number barely moves with no
    # worker spending it, so a read then costs a turn for nothing; the first dispatch takes its own
    # fresh reading before it starts, which is what keeps the refusal near the limit armed. A count
    # that could not be read is not nothing running, so it is read then - a worker may be spending.
    $reading = if ($live.Count -gt 0 -or $unknown) { Get-UsageWindow } else { $null }
    $script:LastPulseReading = $reading

    # The band, so a percentage that ticks from 61 to 62 does not speak while one that crosses 70
    # does. An unknown reading is its own band, so losing the number is itself a change worth one
    # line rather than a silence indistinguishable from nothing happening.
    #
    # Banded on the number the line will print, not on the raw percentage, so the two can never
    # part company and speak for a change the reader cannot see.
    # Read the same tolerant way Format-UsagePulse does, and for the same reason.
    $status   = "$(Get-JsonField $reading 'status')"
    $window   = "$(Get-JsonField $reading 'window')"
    $account  = "$(Get-JsonField $reading 'account')"
    $shown = Get-UsagePercentShown (Get-JsonField $reading 'percent')
    $floor = ConvertTo-UsageNumber (Get-JsonField $reading 'floorPercent')
    $band = if ($null -eq $reading) {
        'idle'
    } elseif ($status -eq 'has-usage' -and $null -ne $shown) {
        "b$([int][Math]::Floor($shown / 10))"
    } elseif ($null -ne $floor) {
        # Banded separately from a real reading, so the line changes when a measurement decays into
        # a floor even though the number itself has not moved. Banded on the number the line will
        # print, floored the same way, so the band and the line can never part company.
        "f$([int][Math]::Floor([Math]::Floor($floor) / 10))"
    } else {
        $status
    }
    # Which window is driving it counts as a change too: the same 62 percent, session one tick and
    # week the next, is a different fact about what is about to run out.
    $band  = "$band/$window"
    $shape = (@($live | ForEach-Object { "$(Get-WorkerLabel $_)=$(Get-WorkerPhrase $_)" }) -join '|')
    # Losing the count is a change worth one line, the same way losing the number is.
    if ($unknown) { $shape = "unknown:$unknown" }

    # A CHANGE OF ACCOUNT VOIDS THE COMPARISON RATHER THAN PASSING IT. The reading follows whichever
    # account is active, so two ticks either side of a switch are percentages of two different pools
    # - and a silence, which is what a matching band and shape produce, would say they were the same
    # quota sitting still. Comparing only within one account is what stops that.
    $now    = Get-UsageNow
    $spoken = $script:LastSpoken
    if ($spoken -and $spoken.account -eq $account -and
        $spoken.band -eq $band -and $spoken.shape -eq $shape) {
        if (($now - $spoken.saidAt).TotalMinutes -lt $script:PulseQuietMinutes) { return }
        # The quiet hour's clock, and only that. The baseline above stays the last real line's.
        $spoken.saidAt = $now
        $count = if ($unknown) { $null } else { $live.Count }
        return Format-UsageStillOn -Since $spoken.at -Now $now -Running $count
    }

    $line = Format-UsagePulse -Reading $reading -Live $live -RunningUnknown $unknown
    $script:LastSpoken = @{
        band    = $band
        shape   = $shape
        account = $account
        line    = $line
        at      = $now
        saidAt  = $now
    }
    $line
}

# The pulse on a timer, which is what the Hand arms as a background job. `vigil` owns when it is
# armed and what the Hand does with a line; this owns only the cadence.
#
# The first tick speaks immediately and every later one waits out the interval, so arming it costs
# nothing and a -Count of 1 never sleeps. -Count 0 runs until the job is stopped, which is what the
# documented job uses.
#
# THE INTERVAL FOLLOWS THE LAST READING: -IntervalMinutes, and -CloseIntervalMinutes once that
# reading - or its floor - is at or above 85 percent. Get-UsageReadIntervalMinutes owns the choice
# and the defaults are the King's five and two. A tick past the hold at 90 percent costs nothing,
# because Get-UsageWindow answers it from the hold without reading.
function Watch-UsagePulse {
    [CmdletBinding()]
    param(
        [double]$IntervalMinutes = $script:ReadIntervalMinutes,
        [double]$CloseIntervalMinutes = $script:CloseReadIntervalMinutes,
        [int]$Count = 0,
        [string]$CrewStatePath = ''
    )

    if ($IntervalMinutes -lt 0) { throw "IntervalMinutes cannot be negative; got $IntervalMinutes." }
    if ($CloseIntervalMinutes -lt 0) {
        throw "CloseIntervalMinutes cannot be negative; got $CloseIntervalMinutes."
    }
    if ($Count -lt 0)           { throw "Count cannot be negative; got $Count." }

    # NO INTERVAL AND NO END IS A BUSY LOOP, and this is the one shape of it. The sleep is skipped
    # for an interval of zero, which is right for a bounded run - a test asking for two ticks back
    # to back should not wait - and catastrophic for an unbounded one: every pass starts a probe
    # and reads the fleet through herdr, as fast as the machine allows, for the life of the session.
    # It is all but silent while it does it, because after the first tick nothing has changed and
    # the pulse says nothing but one still-on line an hour - which the King is taught to read as a
    # pulse that is working. Refused rather than quietly given a cadence nobody asked for.
    if ($Count -eq 0 -and ($IntervalMinutes -le 0 -or $CloseIntervalMinutes -le 0)) {
        throw ("A pulse that runs until it is stopped needs an interval to wait out; got " +
               "$IntervalMinutes and $CloseIntervalMinutes. Give -IntervalMinutes and " +
               "-CloseIntervalMinutes a positive number of minutes, or pass -Count to bound the " +
               "run if you want ticks with no wait between them.")
    }

    $i = 0
    while ($Count -eq 0 -or $i -lt $Count) {
        if ($i -gt 0) {
            $wait = Get-UsageReadIntervalMinutes -Percent (Get-UsageActedPercent $script:LastPulseReading) `
                        -IntervalMinutes $IntervalMinutes -CloseIntervalMinutes $CloseIntervalMinutes
            if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 60000)) }
        }
        # ONE BAD TICK COSTS ONE TICK, never the session. This runs as a background job whose
        # normal output is mostly nothing, so an exception out of the loop would end the pulse in a
        # way that looks like a healthy quiet interval - and the King would find out only when an
        # hour went by with no still-on line. crew.json is written without a temp-and-rename,
        # so a tick that reads it mid-write is the ordinary way this happens.
        try {
            Get-UsagePulse -CrewStatePath $CrewStatePath
        } catch {
            Write-Warning ("The usage pulse could not take this reading and will try again next " +
                           "interval: $($_.Exception.Message)")
        }
        $i++
    }
}

Export-ModuleMember -Function Test-JsonField, ConvertTo-UsageNumber,
                              ConvertTo-UsageResetTime, Format-UsageResetTime,
                              Format-UsageWindowName, Format-UsageWindowShortName,
                              Get-ActiveAccountName, Get-AccountUsageWindows,
                              Format-UsageWindowNotes,
                              Select-DrivingUsageWindow, Get-UsageWindow, Get-UsageFleet,
                              Get-WorkerPhrase, Get-WorkerLabel, Format-UsagePulse,
                              Get-UsagePulse, Watch-UsagePulse,
                              Get-UsageProbeCommandPath, Invoke-UsageProbe, ConvertFrom-UsageProbe,
                              Get-UsageStatePath, Update-UsageGateState,
                              Get-UsageReadIntervalMinutes, Get-UsageActedPercent
