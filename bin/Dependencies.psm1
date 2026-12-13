#Requires -Version 7.0
Set-StrictMode -Version Latest

# The pinned dependencies: what each kingshand release was verified with, what this machine has,
# and what has been published since.
#
# `dependencies.json` at the repo root is the one record of the pins. It is JSON because
# ConvertFrom-Json already reads it - nothing here parses a format of its own. Each entry is one
# dependency:
#
#   source      herdr | github | npm - where it comes from, and so how it is read and installed
#   version     the exact version this release was verified with
#   minimum     instead of `version`, for a dependency that updates itself: the oldest that works
#   package     npm only - the package name, which is not always the dependency's name
#   repository  github only - owner/name of the repository that publishes the release
#   protocol    herdr only - the protocol the pinned version speaks
#   sha256      herdr only - the digest of each platform's download, keyed by herdr's platform name
#
# Three readers, and none of them writes anything that outlasts the call:
#
#   Get-DependencyPinStatus   pinned against installed, for install.ps1 to report and to sync
#   Get-DependencyPinReport   pinned against latest published, for the maintainers' weekly refresh
#   Get-DependencySyncCommand the command that moves one dependency to its pin
#
# One step does write: Invoke-ReviewGateReplacement, which replaces the review gate's binary with
# its background service stopped. Its section below owns how. The weekly report's behaviour check,
# Test-DependencyBehaviour, installs a newer version into a scratch directory of its own and removes
# it afterwards, and never touches the machine's copies; its section below owns that.
#
# EVERY VERSION IS READ FROM THE TOOL THAT OWNS IT, and an answer that could not be read stays
# unreadable. An installed version comes from npm's own JSON, herdr's own `status --json`, or the one
# version line no-mistakes and Claude Code print; a published one from npm's registry, herdr's
# latest.json or the GitHub release API. None is ever guessed, defaulted or carried over from a
# previous read, because a fabricated "current" is how a machine stays behind its pin unnoticed.
#
# NOT -Force on either import - a module never forces a nested import. The rule and the failure it
# prevents are in the `statute` skill's style rules.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')

$script:ManifestName = 'dependencies.json'
$script:KnownSources = @('herdr', 'github', 'npm')

# herdr's platform name for this machine - the key its latest.json and the pin's sha256 both use -
# is Get-HerdrPlatformKey's in Paths.psm1, asked at the point of use rather than at load, so a
# machine herdr publishes nothing for fails the herdr pin with that reason instead of failing to
# load this module at all. Every platform herdr publishes is pinned, so the record is whole.

# A release version: three numbers and an optional leading `v`, nothing after them. Anything else
# is not a version this compares, and reads as unreadable rather than being coerced into one.
$script:VersionPattern = '^v?(\d+)\.(\d+)\.(\d+)$'

function Get-DependencyManifestPath {
    [CmdletBinding()]
    param([string]$Root = (Get-KingshandHome))

    Join-Path $Root $script:ManifestName
}

function Get-PinField {
    param($Object, [string]$Name)
    if ($null -ne $Object -and $Object.PSObject.Properties.Name -contains $Name) { return $Object.$Name }
    $null
}

# Every pin in the manifest, in file order, or a throw that names what is wrong with it.
#
# A manifest that cannot be read is never treated as "nothing is pinned": that would let a sync move
# nothing and report success. Each entry is checked for the fields its source needs, so a typo fails
# here, by name, rather than as a command run against a package called nothing.
function Read-DependencyPins {
    [CmdletBinding()]
    param([string]$Path = (Get-DependencyManifestPath))

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "There is no $($script:ManifestName) at $Path, so no dependency has a pin to check against."
    }

    $doc = $null
    try { $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "$Path is not valid JSON - $($_.Exception.Message)" }
    if ($null -eq $doc -or $doc -isnot [pscustomobject]) {
        throw "$Path holds no object of pins."
    }

    $pins = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $doc.PSObject.Properties) {
        $name  = $p.Name
        $entry = $p.Value
        $where = "$($script:ManifestName) entry '$name'"

        if ($entry -isnot [pscustomobject]) { throw "$where is not an object." }

        $source = "$(Get-PinField $entry 'source')"
        if ($script:KnownSources -notcontains $source) {
            throw "$where names source '$source'; it must be one of $($script:KnownSources -join ', ')."
        }

        $version = Get-PinField $entry 'version'
        $minimum = Get-PinField $entry 'minimum'
        if ([bool]$version -eq [bool]$minimum) {
            throw "$where must carry exactly one of version or minimum."
        }
        $stated = if ($version) { "$version" } else { "$minimum" }
        if (-not (ConvertTo-DependencyVersion -Text $stated)) {
            throw "$where pins '$stated', which is not a version of three numbers."
        }

        $package    = "$(Get-PinField $entry 'package')"
        $repository = "$(Get-PinField $entry 'repository')"
        if ($source -eq 'npm' -and -not $package)    { throw "$where is an npm package with no package name." }
        if ($source -eq 'github' -and -not $repository) { throw "$where is a GitHub release with no repository." }

        $protocol = $null
        $sha256   = $null
        if ($source -eq 'herdr') {
            $protocol = Get-PinField $entry 'protocol'
            if (-not ($protocol -is [long] -or $protocol -is [int])) { throw "$where carries no protocol number." }
            $protocol = [int]$protocol
            $digests = Get-PinField $entry 'sha256'
            $key     = Get-HerdrPlatformKey
            $mine    = Get-PinField $digests $key
            if (-not $mine -or "$mine" -notmatch '^[0-9a-fA-F]{64}$') {
                throw "$where carries no SHA-256 for $key."
            }
            $sha256 = $digests
        }

        $pins.Add([pscustomobject]@{
            name       = $name
            source     = $source
            version    = if ($version) { "$version" } else { $null }
            minimum    = if ($minimum) { "$minimum" } else { $null }
            package    = $package
            repository = $repository
            protocol   = $protocol
            sha256     = $sha256
        })
    }
    return , $pins
}

# The SHA-256 a herdr pin carries for this platform, lower-cased.
function Get-HerdrPinnedDigest {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Pin)

    "$(Get-PinField $Pin.sha256 (Get-HerdrPlatformKey))".ToLowerInvariant()
}

function ConvertTo-DependencyVersion {
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Text)

    if (-not $Text) { return $null }
    $m = [regex]::Match($Text.Trim(), $script:VersionPattern)
    if (-not $m.Success) { return $null }
    [version]::new([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
}

# Whether moving from one version to another crosses a line that may break a caller.
#
# The leftmost part that is not zero is the one that may break: 1.x to 2.x, and while a project is
# still on 0.x, 0.9 to 0.10 - semantic versioning's own rule for a pre-1.0 line. For herdr a protocol
# change is a break on its own whatever the version says, because a binary and a server on two
# protocols cannot talk at all. $null when either version could not be read.
function Test-DependencyMoveBreaking {
    [CmdletBinding()]
    param(
        [string]$From,
        [string]$To,
        $FromProtocol = $null,
        $ToProtocol = $null
    )

    if ($null -ne $FromProtocol -and $null -ne $ToProtocol -and [int]$FromProtocol -ne [int]$ToProtocol) {
        return $true
    }

    $a = ConvertTo-DependencyVersion -Text $From
    $b = ConvertTo-DependencyVersion -Text $To
    if (-not $a -or -not $b) { return $null }

    if ($a.Major -ne $b.Major) { return $true }
    if ($a.Major -eq 0 -and $a.Minor -ne $b.Minor) { return $true }
    if ($a.Major -eq 0 -and $a.Minor -eq 0 -and $a.Build -ne $b.Build) { return $true }
    $false
}

# ---------------------------------------------------------------------------------------------
# The narrow readers. Each runs one tool and hands back what it said; the functions above them
# decide what it means. They are separate so a test can stand in for the tool.
# ---------------------------------------------------------------------------------------------

# The npm to run. `npm.cmd` first where it exists: a Node version manager's `npm.ps1` shim was
# measured on 2026-10-22 answering `& npm ls` with `Unknown command: "pm"`, because it re-derives its
# own arguments from how it was invoked. The .cmd shim takes its arguments as given.
function Get-NpmCommand {
    [CmdletBinding()]
    param()

    foreach ($name in 'npm.cmd', 'npm') {
        $c = Get-Command $name -CommandType Application, ExternalScript -ErrorAction SilentlyContinue |
             Select-Object -First 1
        if ($c) { return $c.Source }
    }
    $null
}

# What a machine with no npm is told, said the same way by install.ps1 and the toolchain check.
#
# A fresh Windows machine has no Node.js, and every npm install command printed beside it fails
# with "npm is not recognized" - so naming those commands without naming Node first hands a new
# user three fixes that cannot work.
function Get-NpmMissingHint {
    [CmdletBinding()]
    param()

    # The command comes from the one package table in Paths.psm1, so on macOS and Linux this names
    # the system's own manager rather than winget.
    'npm was not found. It comes with Node.js, and Claude Code, lavish-axi and tasks-axi are all ' +
    "installed through it. Install Node.js LTS with: $(Get-SystemPackageHint -Tool node) - or " +
    'from https://nodejs.org - then open a new shell so PATH is picked up.'
}

# npm's JSON answer to one command, or $null when it printed nothing that parses.
function Invoke-NpmJson {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $npm = Get-NpmCommand
    if (-not $npm) { return $null }
    $PSNativeCommandUseErrorActionPreference = $false
    $text = (& $npm @Arguments 2>$null | Out-String).Trim()
    $global:LASTEXITCODE = 0
    if (-not $text) { return $null }
    try { $text | ConvertFrom-Json -ErrorAction Stop } catch { $null }
}

# The first line a binary prints for --version, or '' when it printed nothing.
function Read-VersionLine {
    param([Parameter(Mandatory)][string]$Path)

    $PSNativeCommandUseErrorActionPreference = $false
    $line = @(& $Path --version 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) |
            Select-Object -First 1
    $global:LASTEXITCODE = 0
    "$line"
}

# The version a review gate or Claude Code binary names on its one version line, read the way
# Get-InstalledDependencyVersion reads it and the behaviour check below reads a scratch copy:
#
#   .version  the version, or $null when the line names none
#   .detail   what the line said when it named none, empty when it did
#
# Each pattern is anchored at both ends of the version: `no-mistakes version v1.84.0 (sha) date`,
# and `2.1.307 (Claude Code)`.
function Read-BinaryVersion {
    param([Parameter(Mandatory)]$Pin, [Parameter(Mandatory)][string]$Path)

    $pattern = if ($Pin.source -eq 'github') { '^no-mistakes version (v?\d+\.\d+\.\d+)(\s|$)' }
               else { '^(\d+\.\d+\.\d+)(\s|$)' }
    $line = Read-VersionLine -Path $Path
    $m = [regex]::Match($line, $pattern)
    if ($m.Success) { return [pscustomobject]@{ version = $m.Groups[1].Value.TrimStart('v'); detail = '' } }
    [pscustomobject]@{ version = $null; detail = "$Path --version printed '$line', which names no version" }
}

function Invoke-WebJson {
    param([Parameter(Mandatory)][string]$Uri)
    Invoke-RestMethod -Uri $Uri -Headers @{ 'User-Agent' = 'kingshand-dependencies' } -TimeoutSec 30 -ErrorAction Stop
}

# What this machine has for one pin:
#
#   .found    $true when the dependency is installed, $false when it is not, and $null when that
#             could not be told - npm absent, or answering nothing readable
#   .version  the installed version, or $null when it is absent or could not be read
#   .path     the binary that answered, where there is one
#   .bundled  $true when that binary is the copy install.ps1 keeps under -Root's own tools\ - the
#             only copy a sync may replace. A copy on PATH belongs to whoever put it there, and a
#             copy under another installation's tools\ belongs to that installation.
#   .detail   why the version could not be read, empty when it was
function Get-InstalledDependencyVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Pin,
        [string]$Root = (Get-KingshandHome)
    )

    $home_ = $Root
    $out = [ordered]@{ found = $false; version = $null; path = $null; bundled = $false; detail = '' }

    switch ($Pin.source) {
        'herdr' {
            $v = Get-HerdrVersion
            if (-not $v.path) { $out.detail = 'herdr is not installed'; break }
            $out.found   = $true
            $out.path    = $v.path
            $out.bundled = Test-SamePath $v.path (
                Join-Path $home_ 'tools' 'herdr' (Get-ExecutableName 'herdr'))
            if ($v.version -and (ConvertTo-DependencyVersion -Text $v.version)) { $out.version = $v.version }
            else { $out.detail = "herdr's version could not be read - $($v.detail)" }
        }
        'github' {
            $path = Get-NoMistakesCommandPath
            if (-not $path) { $out.detail = "$($Pin.name) is not installed"; break }
            $out.found   = $true
            $out.path    = $path
            $out.bundled = Test-SamePath $path (
                Join-Path $home_ 'tools' 'no-mistakes' (Get-ExecutableName 'no-mistakes'))
            $read = Read-BinaryVersion -Pin $Pin -Path $path
            $out.version = $read.version
            $out.detail  = $read.detail
        }
        'npm' {
            if ($Pin.name -eq 'claude-code') {
                # Claude Code may be installed outside npm, so the binary is asked rather than npm.
                $path = Get-ClaudeCommandPath
                if (-not $path) { $out.detail = 'Claude Code is not installed'; break }
                $out.found = $true
                $out.path  = $path
                $read = Read-BinaryVersion -Pin $Pin -Path $path
                $out.version = $read.version
                $out.detail  = $read.detail
                break
            }

            if (-not (Get-NpmCommand)) {
                $out.found  = $null
                $out.detail = "npm is not on PATH, so whether $($Pin.package) is installed cannot be read"
                break
            }
            $doc  = Invoke-NpmJson -Arguments @('ls', '-g', $Pin.package, '--depth=0', '--json')
            $deps = Get-PinField $doc 'dependencies'
            $mine = Get-PinField $deps $Pin.package
            if ($null -eq $doc) {
                $out.found  = $null
                $out.detail = "npm ls answered nothing readable for $($Pin.package)"
            } elseif ($null -eq $mine) {
                $out.detail = "$($Pin.package) is not installed"
            } else {
                $out.found = $true
                $v = "$(Get-PinField $mine 'version')"
                if (ConvertTo-DependencyVersion -Text $v) { $out.version = $v }
                else { $out.detail = "npm ls named no version for $($Pin.package)" }
            }
        }
    }

    [pscustomobject]$out
}

# Whether the herdr binary may be replaced right now:
#
#   .ok      $true only when herdr's server is known to be stopped
#   .reason  why not, in words a person can act on; empty when .ok
#
# ONLY A STOPPED SERVER PASSES. A running server keeps every worker's pane, and a binary replaced
# under it leaves the two on different protocols, unable to read any worker - bin\Herdr.psm1 records
# that measurement. A server whose state could not be read is refused too, because "could not tell"
# is not "nothing is running". install.ps1 asks this before it touches tools\herdr\.
function Test-HerdrReplaceable {
    [CmdletBinding()]
    param()

    $server = Get-HerdrServerState
    if ($server.state -eq 'stopped') { return [pscustomobject]@{ ok = $true; reason = '' } }

    $why = if ($server.state -eq 'running') { "herdr's server is running" }
           else { "whether herdr's server is running could not be read - $($server.detail)" }
    [pscustomobject]@{
        ok     = $false
        reason = ("$why. Replacing herdr under a running server leaves the two on different " +
                  'versions, unable to read any worker. With no worker live, stop the server with ' +
                  "``herdr server stop`` - this ends every pane - then run $(Get-InstallerCommand '-SyncPins').")
    }
}

# ---------------------------------------------------------------------------------------------
# THE REVIEW GATE'S BACKGROUND SERVICE. The gate runs a service that holds its own binary open, so
# a copy cannot be replaced under it - measured on 2026-11-16, when a sync could not install a new
# gate for exactly that reason. Invoke-ReviewGateReplacement is the one step that stops it, lets the
# binary be replaced, and starts it again; install.ps1's review gate install is its one caller, and
# `/update` reaches it through `install.ps1 -SyncPins`.
#
# EVERY STOP AND START GOES THROUGH THE GATE'S OWN COMMAND - `daemon stop`, `daemon status`,
# `daemon start` - and no process is ever killed by name. `daemon stop` is run WITHOUT `--force`,
# so the gate itself refuses while any of its runs is in progress on this machine, and its own words
# naming those runs are what the refusal relays. Stopping under a live run would break that run.
# ---------------------------------------------------------------------------------------------

# One gate command's answer: .exit, .out (stdout lines, trimmed, blanks dropped) and .err (stderr).
# The narrow reader the functions below decide on, separate so a test can stand in for the gate.
# The update check is switched off for the call, so a notice about a newer gate never lands in an
# answer that is read for its shape.
function Invoke-ReviewGateCommand {
    param(
        [Parameter(Mandatory)][string]$GatePath,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $PSNativeCommandUseErrorActionPreference = $false
    $errFile = [IO.Path]::GetTempFileName()
    $before  = $env:NO_MISTAKES_NO_UPDATE_CHECK
    try {
        $env:NO_MISTAKES_NO_UPDATE_CHECK = '1'
        $out  = @(& $GatePath @Arguments 2>$errFile | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        $code = $LASTEXITCODE
        $global:LASTEXITCODE = 0
        $err  = (Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue)
        [pscustomobject]@{ exit = $code; out = $out; err = "$err".Trim() }
    } finally {
        $env:NO_MISTAKES_NO_UPDATE_CHECK = $before
        Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
    }
}

# Everything a gate command said, as one line for a message a person reads.
function Format-ReviewGateAnswer {
    param([Parameter(Mandatory)]$Answer)
    $all = @($Answer.out) + @($Answer.err) | Where-Object { $_ }
    $text = (($all -join ' ') -replace '\s+', ' ').Trim()
    if ($text) { $text } else { 'nothing' }
}

# Whether the gate's background service is running, asked of the gate's own `daemon status`:
#
#   .state   running | stopped | unknown
#   .detail  why it is unknown, empty otherwise
#
# The answer is one line of a closed pair - a status mark, then `daemon running (pid <n>)` or
# `daemon not running` - and both ends are anchored. Anything else, a non-zero exit, or no gate at
# the path reads as unknown with what it did say, never as stopped: "could not tell" is not
# "nothing is running".
function Get-ReviewGateServiceState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$GatePath)

    $unknown = { param([string]$Why) [pscustomobject]@{ state = 'unknown'; detail = "``daemon status`` $Why" } }

    $a = $null
    try { $a = Invoke-ReviewGateCommand -GatePath $GatePath -Arguments @('daemon', 'status') }
    catch { return & $unknown "could not be run - $($_.Exception.Message)" }
    if ($a.exit -ne 0) { return & $unknown "exited $($a.exit) and said $(Format-ReviewGateAnswer $a)" }

    $lines = @($a.out)
    if ($lines.Count -eq 1) {
        if ($lines[0] -match '^(\S+\s+)?daemon running \(pid \d+\)$') {
            return [pscustomobject]@{ state = 'running'; detail = '' }
        }
        if ($lines[0] -match '^(\S+\s+)?daemon not running$') {
            return [pscustomobject]@{ state = 'stopped'; detail = '' }
        }
    }
    & $unknown "said $(Format-ReviewGateAnswer $a), which is neither running nor not running"
}

# Whether the gate's binary can be opened for exclusive write right now. It is opened with no
# sharing and closed at once, and nothing is ever written to it. The narrow reader the wait below
# decides on, separate so a test can stand in for a file held open.
function Test-ReviewGateBinaryFree {
    param([Parameter(Mandatory)][string]$GatePath)
    try {
        $fs = [IO.File]::Open($GatePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $fs.Dispose()
        $true
    } catch { $false }
}

# How long to wait for Windows to let go of the gate's binary once its service reads as stopped,
# and how often to look. Measured on 2026-12-13: the exe stays locked for 1-2 seconds after
# `daemon stop` reports success, and about a second after a bare `daemon status`, with no gate
# process left. Module-scoped so a test can shorten them.
$script:GateReleaseWaitMs = 10000
$script:GateReleasePollMs = 250

# Waits, up to the deadline above, until the gate's binary can be opened for exclusive write.
# Returns $true as soon as it can, $false when the deadline passes with it still held.
function Wait-ReviewGateBinaryFree {
    param([Parameter(Mandatory)][string]$GatePath)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if (Test-ReviewGateBinaryFree -GatePath $GatePath) { return $true }
        if ($clock.ElapsedMilliseconds -ge $script:GateReleaseWaitMs) { return $false }
        Start-Sleep -Milliseconds $script:GateReleasePollMs
    }
}

# Replaces the review gate's binary with its background service stopped, and starts it again after.
#
#   -GatePath  the installed binary - the one asked to stop and start its service, and the one
#              -Replace overwrites. Where there is none yet nothing can hold it, and nothing is
#              stopped or started.
#   -Replace   writes the new binary; returns $true when it did. It runs only once the service is
#              confirmed stopped, and in the caller's own scope, so it reports its own failures.
#
#   .ok         the binary was replaced, and a service this stopped is running again
#   .attempted  whether -Replace ran at all; $false means the step refused before writing anything
#   .replaced   whether -Replace ran and returned $true
#   .stopped    whether this stopped a running service
#   .restarted  $true when a service this stopped is running again, $false when it is not, $null
#               when nothing was stopped
#   .reason     why not .ok, in words a person can act on; empty when .ok
#
# A service that cannot be stopped, or whose state cannot be read, stops the step before anything
# is written, so a file held open is never overwritten and no binary is left half-installed. So
# does a binary still held open once the wait for its release runs out. One
# this stopped is started again whether or not the replacement worked. A service that was not
# running is left not running.
function Invoke-ReviewGateReplacement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GatePath,
        [Parameter(Mandatory)][scriptblock]$Replace
    )

    $out = [ordered]@{
        ok = $false; attempted = $false; replaced = $false; stopped = $false; restarted = $null; reason = ''
    }
    $retry = Get-InstallerCommand '-SyncPins'
    $held  = $false

    if (Test-Path -LiteralPath $GatePath -PathType Leaf) {
        $before = Get-ReviewGateServiceState -GatePath $GatePath
        if ($before.state -eq 'unknown') {
            $out.reason = ("whether the review gate's background service is running could not be " +
                           "read - $($before.detail). Nothing was replaced, because a binary its " +
                           'service holds open cannot be. Check it with `no-mistakes daemon status`, ' +
                           "then run $retry.")
            return [pscustomobject]$out
        }

        if ($before.state -eq 'running') {
            $stop = $null
            try { $stop = Invoke-ReviewGateCommand -GatePath $GatePath -Arguments @('daemon', 'stop') }
            catch { $stop = [pscustomobject]@{ exit = -1; out = @(); err = $_.Exception.Message } }
            if ($stop.exit -ne 0) {
                $out.reason = ("its background service could not be stopped, so nothing was " +
                               "replaced. The gate said: $(Format-ReviewGateAnswer $stop). It refuses " +
                               'while a gate run is in progress, because stopping it would break ' +
                               "that run. If one is, let it finish; then run $retry.")
                return [pscustomobject]$out
            }
            $after = Get-ReviewGateServiceState -GatePath $GatePath
            if ($after.state -ne 'stopped') {
                $seen = if ($after.state -eq 'running') { 'still running' } else { "unreadable - $($after.detail)" }
                $out.reason = ("its background service was told to stop, but afterwards it read as " +
                               "$seen, so nothing was replaced. Check it with " +
                               "``no-mistakes daemon status``, then run $retry.")
                return [pscustomobject]$out
            }
            $out.stopped = $true
        }

        # Windows keeps the exe locked for a moment after the service reads as stopped, so wait
        # for it to be released rather than writing into that window.
        $held = -not (Wait-ReviewGateBinaryFree -GatePath $GatePath)
        if ($held) {
            $secs = [math]::Round($script:GateReleaseWaitMs / 1000, 1)
            $out.reason = ("$GatePath was still held open $secs seconds after its background " +
                           "service read as stopped, so nothing was replaced. Wait a moment, " +
                           "then run $retry.")
        }
    }

    if (-not $held) {
        $out.attempted = $true
        $failure = ''
        try {
            $said = @(& $Replace)
            $out.replaced = ($said.Count -gt 0 -and $said[-1] -eq $true)
        } catch {
            $failure = " - $($_.Exception.Message)"
        }
        if (-not $out.replaced) { $out.reason = "it could not be written to $GatePath$failure." }
    }

    if ($out.stopped) {
        $start = $null
        try { $start = Invoke-ReviewGateCommand -GatePath $GatePath -Arguments @('daemon', 'start') }
        catch { $start = [pscustomobject]@{ exit = -1; out = @(); err = $_.Exception.Message } }
        $again = if ($start.exit -eq 0) { Get-ReviewGateServiceState -GatePath $GatePath } else { $null }
        $out.restarted = ($null -ne $again -and $again.state -eq 'running')
        if (-not $out.restarted) {
            $why = if ($start.exit -ne 0) {
                       "``daemon start`` exited $($start.exit) and said $(Format-ReviewGateAnswer $start)"
                   } elseif ($again.state -eq 'stopped') { 'it read as not running afterwards' }
                   else { "its state could not be read afterwards - $($again.detail)" }
            $restart = ("its background service was stopped for the replacement and did not start " +
                        "again - $why. Start it with ``no-mistakes daemon start``.")
            $out.reason = if ($out.reason) { "$($out.reason.TrimEnd('.')), and $restart" } else { $restart }
        }
    }

    $out.ok = $out.replaced -and ($out.restarted -ne $false)
    [pscustomobject]$out
}

# The one command that moves a dependency to its pin, as the person running it would type it.
function Get-DependencySyncCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Pin)

    if ($Pin.minimum) {
        # A dependency pinned by minimum updates itself; its own updater is the honest command.
        if ($Pin.name -eq 'claude-code') { return 'claude update' }
        return "npm install -g $($Pin.package)@latest"
    }
    switch ($Pin.source) {
        'npm'    { return "npm install -g $($Pin.package)@$($Pin.version)" }
        default  { return Get-InstallerCommand '-SyncPins' }
    }
}

# Every pin against what this machine has. One row per pin:
#
#   .name .pinned .minimum .installed .path .bundled .command .detail
#   .state  current    installed at exactly the pinned version
#           satisfied  a minimum pin, met
#           behind     installed below the pin or the minimum
#           ahead      installed above an exact pin
#           missing    not installed
#           unreadable installed, or maybe installed, and its version could not be read
function Get-DependencyPinStatus {
    [CmdletBinding()]
    param([string]$Root = (Get-KingshandHome))

    $pins = Read-DependencyPins -Path (Get-DependencyManifestPath -Root $Root)
    $rows = [System.Collections.Generic.List[object]]::new()

    foreach ($pin in $pins) {
        $have  = Get-InstalledDependencyVersion -Pin $pin -Root $Root
        $want  = if ($pin.version) { $pin.version } else { $pin.minimum }
        $state = if ($have.found -eq $false) {
            'missing'
        } elseif (-not $have.version) {
            'unreadable'
        } else {
            $cmp = (ConvertTo-DependencyVersion -Text $have.version).CompareTo((ConvertTo-DependencyVersion -Text $want))
            if ($pin.minimum) { if ($cmp -ge 0) { 'satisfied' } else { 'behind' } }
            elseif ($cmp -eq 0) { 'current' }
            elseif ($cmp -lt 0) { 'behind' }
            else { 'ahead' }
        }

        $rows.Add([pscustomobject]@{
            name      = $pin.name
            source    = $pin.source
            pinned    = $pin.version
            minimum   = $pin.minimum
            installed = $have.version
            state     = $state
            path      = $have.path
            bundled   = $have.bundled
            command   = Get-DependencySyncCommand -Pin $pin
            detail    = $have.detail
        })
    }
    return , $rows
}

# The latest version the publisher offers for one pin, with herdr's protocol where it has one.
#
#   .version   the latest published version, or $null when it could not be read
#   .protocol  herdr only: the protocol that version speaks
#   .detail    why it could not be read, empty when it was
function Get-PublishedDependencyVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Pin)

    $out = [ordered]@{ version = $null; protocol = $null; detail = '' }
    try {
        switch ($Pin.source) {
            'herdr' {
                $doc = Invoke-WebJson -Uri 'https://herdr.dev/latest.json'
                $v = "$(Get-PinField $doc 'version')"
                $p = Get-PinField $doc 'protocol'
                if (ConvertTo-DependencyVersion -Text $v) { $out.version = $v }
                else { $out.detail = 'herdr.dev/latest.json named no version' }
                if ($p -is [long] -or $p -is [int]) { $out.protocol = [int]$p }
            }
            'github' {
                $doc = Invoke-WebJson -Uri "https://api.github.com/repos/$($Pin.repository)/releases/latest"
                $tag = "$(Get-PinField $doc 'tag_name')"
                if (ConvertTo-DependencyVersion -Text $tag) { $out.version = $tag.TrimStart('v') }
                else { $out.detail = "the latest $($Pin.repository) release is tagged '$tag', which is not a version" }
            }
            'npm' {
                $v = Invoke-NpmJson -Arguments @('view', $Pin.package, 'version', '--json')
                if ($v -is [string] -and (ConvertTo-DependencyVersion -Text $v)) { $out.version = $v }
                else { $out.detail = "npm view answered no version for $($Pin.package)" }
            }
        }
    } catch {
        $out.detail = "the latest $($Pin.name) could not be read - $($_.Exception.Message)"
    }
    [pscustomobject]$out
}

# ---------------------------------------------------------------------------------------------
# THE BEHAVIOUR CHECK. A version number says what a publisher meant to change, not what changed. On
# 2026-11-14 the weekly report called four bumps non-breaking by their numbers, and one tool's new
# output shape broke the usage reader anyway, because the suite stands in for every tool and so
# never saw the new shape. So a move is never called non-breaking on its number alone: the new
# version is installed into a scratch directory and exercised the way bin\ calls it - the same
# arguments, read by bin\'s own reader for the same fields - and that result decides.
#
# SCRATCH ONLY. The candidate goes under a directory made fresh in the system temp folder for this
# one check, named with a new GUID so it can never be a directory something else owns, and that
# directory and nothing else is removed afterwards. Nothing is installed over the machine's tools:
# npm installs with --prefix into the scratch directory, and the review gate and herdr are
# downloaded there and checked against the digest their publisher records before they are unpacked.
# While the calls run, the scratch copy is first on PATH, so bin\'s own command resolution finds it,
# and each tool is pointed away from the machine's live state: the review gate at a scratch home,
# herdr at a scratch socket, the backlog calls at a scratch backlog. Claude Code is the one
# exception, by necessity: the usage probe has to reach the account, so it runs on the real login
# exactly as bin\ runs it, and spends one turn of the cheapest model.
#
# One answer per pin, from Test-DependencyBehaviour:
#
#   .result  pass        every call read the way bin\ reads it
#            changed     at least one call answered in a shape bin\ cannot read
#            unreadable  the candidate could not be installed or run, so nothing was learned
#            unchecked   bin\ reads something of this tool a scratch copy cannot produce
#   .calls   one row per call: .call, .result (pass | changed | unreadable | unchecked), .detail
#   .detail  one line: what every call that did not pass said, or the calls that passed
#
# A call that cannot be run is unreadable and never pass. A bin\ reader that fails on a call's
# answer is changed, because failing on it is exactly what bin\ would do.
#
# HOW FAR EACH TOOL IS CHECKED. tasks-axi and Claude Code are checked on every read bin\ parses, so
# they can come back pass. The review gate and herdr are checked only partly - a scratch copy has no
# real gate run and no live server or workers to answer from - so each always carries an unchecked
# call and comes back unchecked unless a call changed: their breaking stays blank, and the pin stays.
# ---------------------------------------------------------------------------------------------

# How long one install may take, and one call to a scratch copy. A hung npm or tool is stopped and
# reads as unreadable rather than holding the weekly check open. Module-scoped so a test can
# shorten them.
$script:ScratchInstallSeconds = 600
$script:ScratchCallSeconds    = 60

# The pins this check knows: each has its calls below, except lavish-axi, whose one read cannot be
# made from a scratch copy and is reported unchecked with that reason. A pin not named here is
# unchecked too, never pass.
$script:BehaviourChecked = @('tasks-axi', 'no-mistakes', 'herdr', 'claude-code', 'lavish-axi')

# One program run with a deadline, its standard input closed at once:
#
#   .exit      the exit code, or $null when it was stopped at the deadline
#   .out .err  what it printed on each stream
#   .all       both, stdout first - the shape a bin\ caller reading `2>&1` sees
#   .timedOut  whether the deadline stopped it
#
# A program that cannot be started at all throws.
function Invoke-ScratchProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [int]$TimeoutSeconds = $script:ScratchCallSeconds
    )

    $psi = [Diagnostics.ProcessStartInfo]::new($FilePath)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    $psi.RedirectStandardInput  = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true

    $p = [Diagnostics.Process]::Start($psi)
    try {
        $p.StandardInput.Close()
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill($true) } catch { }
            return [pscustomobject]@{ exit = $null; out = ''; err = ''; all = ''; timedOut = $true }
        }
        $p.WaitForExit()
        $out = "$($outTask.GetAwaiter().GetResult())"
        $err = "$($errTask.GetAwaiter().GetResult())"
        [pscustomobject]@{ exit = $p.ExitCode; out = $out; err = $err; all = "$out$err"; timedOut = $false }
    } finally {
        $p.Dispose()
    }
}

# A program's last few lines, flattened, for a message a person reads.
function Format-ScratchOutput {
    param([AllowEmptyString()][string]$Text)
    $lines = @("$Text" -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) |
             Select-Object -Last 5
    $flat = ($lines -join ' ').Trim()
    if ($flat) { $flat } else { 'nothing' }
}

# The digest a download must carry, compared before anything is unpacked. A mismatch throws.
function Assert-ScratchDigest {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Want, [string]$What)
    $want = ($Want -replace '^sha256:', '').Trim()
    $got  = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if (-not $got.Equals($want, [StringComparison]::OrdinalIgnoreCase)) {
        throw "$What failed its SHA-256 check (expected $want, got $got), so it was not unpacked"
    }
}

# Where a program landed in an unpacked download: the first file of that name anywhere under it.
function Find-ScratchProgram {
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Name)
    $found = @(Get-ChildItem -LiteralPath $Directory -Filter $Name -Recurse -File) | Select-Object -First 1
    if (-not $found) { throw "the download unpacked, but held no $Name" }
    if ((Get-KingshandPlatform) -ne 'Windows') {
        [IO.File]::SetUnixFileMode($found.FullName, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }
    [pscustomobject]@{ binDir = $found.DirectoryName; exe = $found.FullName }
}

# An npm package at one version, installed with --prefix under the scratch directory. The program
# it puts on PATH is the one its own package.json names in `bin`. On Windows Claude Code is run as
# the binary one package directory down, which is what Get-ClaudeCommandPath prefers over npm's
# wrapper, because the wrapper mangles the empty arguments the usage probe passes.
function Install-ScratchNpmPackage {
    param([Parameter(Mandatory)]$Pin, [Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Directory)

    $npm = Get-NpmCommand
    if (-not $npm) { throw 'npm is not on PATH' }
    $spec = "$($Pin.package)@$Version"
    $r = Invoke-ScratchProcess -FilePath $npm -WorkingDirectory $Directory `
            -TimeoutSeconds $script:ScratchInstallSeconds -Arguments @(
                'install', '--prefix', $Directory, '--no-save', '--no-audit', '--no-fund',
                '--loglevel=error', $spec)
    if ($r.timedOut) { throw "npm install $spec did not finish within $($script:ScratchInstallSeconds) seconds" }
    if ($r.exit -ne 0) { throw "npm install $spec exited $($r.exit) and said $(Format-ScratchOutput $r.all)" }

    $pkgDir   = Join-Path $Directory 'node_modules' $Pin.package
    $manifest = Join-Path $pkgDir 'package.json'
    $doc = $null
    try { $doc = Get-Content -LiteralPath $manifest -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "npm installed $spec but its package.json could not be read - $($_.Exception.Message)" }
    if ("$(Get-PinField $doc 'version')" -ne $Version) {
        throw "npm was asked for $spec and installed $(Get-PinField $doc 'version')"
    }
    $bin  = Get-PinField $doc 'bin'
    $name = if ($bin -is [string]) { ($Pin.package -split '/')[-1] }
            elseif ($bin -is [pscustomobject] -and @($bin.PSObject.Properties).Count) {
                @($bin.PSObject.Properties.Name)[0] }
            else { $null }
    if (-not $name) { throw "$spec names no program in its package.json" }

    $binDir = Join-Path $Directory 'node_modules' '.bin'
    $exe = if ((Get-KingshandPlatform) -eq 'Windows') { Join-Path $binDir "$name.cmd" }
           else { Join-Path $binDir $name }
    if ($Pin.name -eq 'claude-code' -and (Get-KingshandPlatform) -eq 'Windows') {
        $nested = Join-Path $pkgDir 'bin' 'claude.exe'
        if (Test-Path -LiteralPath $nested -PathType Leaf) { $exe = $nested }
    }
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw "npm installed $spec but put no $name program in $binDir"
    }
    [pscustomobject]@{ binDir = $binDir; exe = $exe }
}

# The review gate at one version, from its GitHub release by tag: the build for this system and the
# release's checksums.txt, the build checked against it before it is unpacked. Which build is this
# system's is install.ps1's Install-NoMistakes rule, followed here rather than restated differently.
function Install-ScratchReviewGate {
    param([Parameter(Mandatory)]$Pin, [Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Directory)

    $arch = if ((Get-KingshandArchitecture) -eq 'Arm64') { 'arm64' } else { 'amd64' }
    $os, $archive = switch (Get-KingshandPlatform) {
        'Windows' { 'windows', 'zip' }
        'MacOS'   { 'darwin',  'tar.gz' }
        default   { 'linux',   'tar.gz' }
    }
    $release = Invoke-WebJson -Uri "https://api.github.com/repos/$($Pin.repository)/releases/tags/v$Version"
    $assets  = @(Get-PinField $release 'assets')
    $asset = @($assets | Where-Object { "$(Get-PinField $_ 'name')" -like "*$os-$arch.$archive" }) |
             Select-Object -First 1
    $sums  = @($assets | Where-Object { "$(Get-PinField $_ 'name')" -eq 'checksums.txt' }) | Select-Object -First 1
    if (-not $asset -or -not $sums) {
        throw "release v$Version publishes no $os-$arch build, or no checksums.txt for one"
    }

    $file = Join-Path $Directory "download.$archive"
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $file -TimeoutSec $script:ScratchInstallSeconds `
                      -ErrorAction Stop
    $sumText = Invoke-RestMethod -Uri $sums.browser_download_url -Headers @{ 'User-Agent' = 'kingshand-dependencies' } `
                                 -TimeoutSec 60 -ErrorAction Stop
    $want = $null
    foreach ($line in ("$sumText" -split "`n")) {
        $parts = ($line.Trim() -split '\s+')
        if ($parts.Count -ge 2 -and $parts[-1] -eq $asset.name) { $want = $parts[0]; break }
    }
    if (-not $want) { throw "checksums.txt names no digest for $($asset.name)" }
    Assert-ScratchDigest -Path $file -Want $want -What $asset.name

    $dest = Join-Path $Directory 'bin'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    if ($archive -eq 'zip') {
        Expand-Archive -LiteralPath $file -DestinationPath $dest -Force -ErrorAction Stop
    } else {
        $r = Invoke-ScratchProcess -FilePath 'tar' -Arguments @('-xzf', $file, '-C', $dest)
        if ($r.exit -ne 0) { throw "tar could not unpack $($asset.name): $(Format-ScratchOutput $r.all)" }
    }
    Find-ScratchProgram -Directory $dest -Name (Get-ExecutableName 'no-mistakes')
}

# herdr at one version, from herdr.dev/latest.json's `releases` map - or its top level where that
# is the version asked for - checked against the digest latest.json records for this platform before
# it is unpacked. There is no pin to compare with: the version is the one being considered.
function Install-ScratchHerdr {
    param([Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Directory)

    $key = Get-HerdrPlatformKey
    $manifest = Invoke-WebJson -Uri 'https://herdr.dev/latest.json'
    $release = Get-PinField (Get-PinField $manifest 'releases') $Version
    if (-not $release -and "$(Get-PinField $manifest 'version')" -eq $Version) { $release = $manifest }
    if (-not $release) { throw "herdr.dev/latest.json does not list $Version" }
    $asset  = "$(Get-PinField (Get-PinField $release 'assets') $key)"
    $digest = "$(Get-PinField (Get-PinField $release 'sha256') $key)"
    if (-not $asset -or -not $digest) { throw "latest.json names no $key build of $Version, or no SHA-256 for one" }
    if ($asset -notmatch '^https?://') { $asset = 'https://herdr.dev/' + $asset.TrimStart('/') }

    $ext  = [IO.Path]::GetExtension(([uri]$asset).AbsolutePath)
    $file = Join-Path $Directory "download$ext"
    Invoke-WebRequest -Uri $asset -OutFile $file -TimeoutSec $script:ScratchInstallSeconds -ErrorAction Stop
    Assert-ScratchDigest -Path $file -Want $digest -What "herdr $Version"

    $dest = Join-Path $Directory 'bin'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    $exeName = Get-ExecutableName 'herdr'
    if ($ext -eq '.zip') { Expand-Archive -LiteralPath $file -DestinationPath $dest -Force -ErrorAction Stop }
    else { Copy-Item -LiteralPath $file -Destination (Join-Path $dest $exeName) -Force }
    Find-ScratchProgram -Directory $dest -Name $exeName
}

# The candidate version of one pin, installed under -Directory and nowhere else:
#
#   .binDir  the directory put first on PATH while the calls run
#   .exe     the program itself
#
# Throws, naming why, when it cannot - which the check reads as unreadable. The narrow step the
# check stands on, separate so a test can stand in for the install.
function Install-ScratchDependency {
    param(
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][string]$Directory
    )

    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    switch ($Pin.source) {
        'npm'    { return Install-ScratchNpmPackage -Pin $Pin -Version $Version -Directory $Directory }
        'github' { return Install-ScratchReviewGate -Pin $Pin -Version $Version -Directory $Directory }
        'herdr'  { return Install-ScratchHerdr -Version $Version -Directory $Directory }
    }
    throw "there is no scratch install for source '$($Pin.source)'"
}

# Process environment variables set for the length of one script block and put back afterwards,
# whatever it does. A variable set to $null is removed for that time.
function Invoke-WithScratchEnvironment {
    param([Parameter(Mandatory)][hashtable]$Variables, [Parameter(Mandatory)][scriptblock]$Script)

    # Set and removed through the Env: drive, because a $null handed to the .NET setter arrives as
    # an empty string and leaves the variable set to nothing rather than unset.
    $put = {
        param([string]$Name, $Value)
        if ($null -eq $Value) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue }
        else { Set-Item -LiteralPath "Env:$Name" -Value $Value }
    }
    $saved = @{}
    foreach ($k in $Variables.Keys) {
        $saved[$k] = if (Test-Path -LiteralPath "Env:$k") { (Get-Item -LiteralPath "Env:$k").Value } else { $null }
    }
    try {
        foreach ($k in $Variables.Keys) { & $put $k $Variables[$k] }
        & $Script
    } finally {
        foreach ($k in $saved.Keys) { & $put $k $saved[$k] }
    }
}

# A path for one check's scratch directory: in the system temp folder, named for the pin and a new
# GUID. Only a path - Test-DependencyBehaviour makes it, and refuses one that already exists.
function New-ScratchPath {
    param([Parameter(Mandatory)][string]$Name)
    Join-Path ([IO.Path]::GetTempPath()) ("kh-pin-check-$Name-" + [guid]::NewGuid().ToString('N'))
}

function New-BehaviourCall {
    param([string]$Call, [string]$Result, [string]$Detail = '')
    [pscustomobject]@{ call = $Call; result = $Result; detail = $Detail }
}

# A scratch tool's TOON answer as a hashtable, or a sentence saying why it is not one - decoded by
# the same decoder bin\ uses, so an answer it cannot read here is one bin\ cannot read either.
function Read-ScratchToon {
    param([AllowEmptyString()][string]$Text)
    $decoded = ConvertFrom-ToonText -Text $Text
    if (-not $decoded.ok) { return "its answer did not decode ($($decoded.error))" }
    $doc = $null
    try { $doc = $decoded.value | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $doc = $null }
    if ($doc -isnot [System.Collections.IDictionary]) { return 'its answer decoded to something that is not an object' }
    $doc
}

# A scratch binary's version line, read by Read-BinaryVersion as bin\ reads the installed one, and
# recorded as one call: pass when it names the version that was installed.
function Add-VersionLineCall {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )
    $read = Read-BinaryVersion -Pin $Pin -Path $Tool.exe
    $why = if (-not $read.version) { $read.detail }
           elseif ($read.version -ne $Version) { "named $($read.version) where $Version was installed" }
           else { '' }
    $Calls.Add((New-BehaviourCall $Label ($(if ($why) { 'changed' } else { 'pass' })) $why))
}

# The backlog calls, run against a scratch backlog: what bin\ asks tasks-axi and the fields it reads
# from each answer - `add`, and `hold --kind captain` as HandVerbs files a decision; the dependency
# check's `list` (count, then each id); the digest's `list --fields 'held,hold_until'` (held and
# hold_until per row) and `ready --include-held` (count, and the held group's hold_kind); night's
# watch's `ready` (through Get-WatchReadyItems itself); HandVerbs' `start`, `block --by` and
# `update --report`; the same two dependency-check reads at `--state in_flight`; close-out's
# `show --full` (the task's id and state) and its `show` of an id the backlog does not hold (a
# non-zero exit whose code is NOT_FOUND); `done` with `--note` and with `--pr`; and the data tidy's
# `list --limit --fields closed` (a whole count, exactly that many rows, each with an id and a
# state, and a closed date on a done item).
#
# Only `ready` goes through a bin\ function. The other reads are inline in their callers
# (Update-DependencyPins.ps1, Get-SessionStart.ps1) or private to a module (CloseOut.psm1,
# DataTidy.psm1), so they are mirrored here field for field - a change to one of those readers is a
# change here too.
function Test-TasksAxiBehaviour {
    param(
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][string]$Scratch,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    Import-Module (Join-Path $PSScriptRoot 'GateRun.psm1')
    Import-Module (Join-Path $PSScriptRoot 'NightsWatch.psm1')

    $exe = Get-Command 'tasks-axi' -CommandType Application -ErrorAction SilentlyContinue |
           Select-Object -First 1
    if (-not $exe -or -not (Test-SamePath (Split-Path $exe.Source -Parent) $Tool.binDir)) {
        $Calls.Add((New-BehaviourCall 'tasks-axi on PATH' 'unreadable' 'the scratch copy was not the one PATH found'))
        return
    }
    $queue = Join-Path $Scratch 'backlog'
    New-Item -ItemType Directory -Force -Path $queue | Out-Null
    $id     = 'kh-pin-probe'
    $heldId = 'kh-pin-held'
    $prId   = 'kh-pin-pr'
    $flightId  = 'kh-pin-flight'
    $blockedId = 'kh-pin-blocked'
    $missingId = 'kh-pin-missing'

    # Runs one call; a call that could not finish is recorded unreadable and answers $null.
    $run = {
        param([string]$Label, [string[]]$Arguments)
        $r = $null
        try {
            $r = Invoke-ScratchProcess -FilePath $exe.Source -Arguments $Arguments -WorkingDirectory $queue
        } catch {
            $Calls.Add((New-BehaviourCall $Label 'unreadable' "could not be run - $($_.Exception.Message)"))
            return $null
        }
        $why = if ($r.timedOut) { "did not answer within $($script:ScratchCallSeconds) seconds" } else { '' }
        if ($why) { $Calls.Add((New-BehaviourCall $Label 'unreadable' $why)); return $null }
        if ($r.exit -ne 0) {
            $said = Format-ScratchOutput $r.all
            $Calls.Add((New-BehaviourCall $Label 'changed' "exited $($r.exit) and said $said"))
            return $null
        }
        $r
    }
    $record = {
        param([string]$Label, [string]$Difference)
        if ($Difference) { $Calls.Add((New-BehaviourCall $Label 'changed' $Difference)) }
        else { $Calls.Add((New-BehaviourCall $Label 'pass')) }
    }

    $label = "tasks-axi add $id <title> --kind dependency-check"
    if (-not (& $run $label @('add', $id, 'Behaviour check', '--kind', 'dependency-check'))) { return }
    & $record $label ''

    # A decision held for the King, as HandVerbs files one: added, then held with kind captain.
    $label = "tasks-axi add $heldId <title>"
    if (-not (& $run $label @('add', $heldId, 'Held decision'))) { return }
    & $record $label ''
    $label = "tasks-axi hold $heldId --reason <reason> --kind captain"
    if (-not (& $run $label @('hold', $heldId, '--reason', 'Behaviour check.', '--kind', 'captain'))) { return }
    & $record $label ''

    # The digest's read of the filed check: each open row says whether it is held, and until when.
    $label = "tasks-axi list --kind dependency-check --state queued --fields 'held,hold_until'"
    $r = & $run $label @('list', '--kind', 'dependency-check', '--state', 'queued', '--fields', 'held,hold_until')
    if ($r) {
        $doc = Read-ScratchToon $r.all
        $tasks = $null
        if ($doc -isnot [string] -and $doc.Contains('tasks')) { $tasks = $doc['tasks'] }
        $row = if ($tasks -is [System.Collections.IList] -and $tasks.Count -eq 1) { $tasks[0] } else { $null }
        $why = if ($doc -is [string]) { $doc }
               elseif ($row -isnot [System.Collections.IDictionary]) { 'its answer did not list the one open item' }
               elseif (-not $row.Contains('held') -or "$($row['held'])" -notin 'yes', 'no') {
                   'its answer did not say whether the item is held' }
               elseif (-not $row.Contains('hold_until')) { 'its answer did not say until when the item is held' }
               else { '' }
        & $record $label $why
    }

    $label = 'tasks-axi list --kind dependency-check --state queued'
    $r = & $run $label @('list', '--kind', 'dependency-check', '--state', 'queued')
    if ($r) {
        $doc = Read-ScratchToon $r.all
        $n = 0
        $tasks = $null
        if ($doc -isnot [string] -and $doc.Contains('tasks')) { $tasks = $doc['tasks'] }
        $why = if ($doc -is [string]) { $doc }
               elseif (-not $doc.Contains('count') -or -not [int]::TryParse("$($doc['count'])", [ref]$n)) {
                   'its answer carried no count' }
               elseif ($n -ne 1) { "its answer counted $n open items where one was filed" }
               elseif ($tasks -isnot [System.Collections.IList] -or $tasks.Count -ne 1) {
                   'its answer counted one item but did not list it under tasks' }
               elseif ($tasks[0] -isnot [System.Collections.IDictionary] -or "$($tasks[0]['id'])" -ne $id) {
                   "its answer listed an item without the id $id" }
               else { '' }
        & $record $label $why
    }

    $label = 'tasks-axi ready --include-held'
    $r = & $run $label @('ready', '--include-held')
    if ($r) {
        $doc = Read-ScratchToon $r.out
        $n = 0
        $held = $null
        if ($doc -isnot [string] -and $doc.Contains('held') -and $doc['held'] -isnot [string]) { $held = @($doc['held']) }
        $captain = @($held | Where-Object {
            $_ -is [System.Collections.IDictionary] -and "$($_['id'])" -eq $heldId -and "$($_['hold_kind'])" -eq 'captain' })
        $why = if ($doc -is [string]) { $doc }
               elseif (-not $doc.Contains('count') -or -not [int]::TryParse("$($doc['count'])", [ref]$n)) {
                   'its answer carried no count of ready work' }
               elseif ($null -eq $held) { 'its answer carried no held list' }
               elseif ($captain.Count -ne 1) { "its held list did not name $heldId with hold_kind captain" }
               else { '' }
        & $record $label $why
    }

    $label = 'tasks-axi ready'
    $r = & $run $label @('ready')
    if ($r) {
        $ready = Get-WatchReadyItems -ToonText $r.all
        $why = if (-not $ready.readable) { $ready.problem }
               elseif (@($ready.items | Where-Object { $_.id -eq $id }).Count -ne 1) {
                   "its ready list did not hold $id" }
               else { '' }
        & $record $label $why
    }

    # Muster's start, then the dependency check's and the digest's reads of an in-flight check.
    $label = "tasks-axi start $flightId"
    if (-not (& $run "tasks-axi add $flightId <title> --kind dependency-check" @(
            'add', $flightId, 'In flight', '--kind', 'dependency-check'))) { return }
    if (-not (& $run $label @('start', $flightId))) { return }
    & $record $label ''

    $label = 'tasks-axi list --kind dependency-check --state in_flight'
    $r = & $run $label @('list', '--kind', 'dependency-check', '--state', 'in_flight')
    if ($r) {
        $doc = Read-ScratchToon $r.all
        $n = 0
        $tasks = $null
        if ($doc -isnot [string] -and $doc.Contains('tasks')) { $tasks = $doc['tasks'] }
        $why = if ($doc -is [string]) { $doc }
               elseif (-not $doc.Contains('count') -or -not [int]::TryParse("$($doc['count'])", [ref]$n)) {
                   'its answer carried no count' }
               elseif ($n -ne 1) { "its answer counted $n items in flight where one was started" }
               elseif ($tasks -isnot [System.Collections.IList] -or $tasks.Count -ne 1) {
                   'its answer counted one item but did not list it under tasks' }
               elseif ($tasks[0] -isnot [System.Collections.IDictionary] -or "$($tasks[0]['id'])" -ne $flightId) {
                   "its answer listed an item without the id $flightId" }
               else { '' }
        & $record $label $why
    }

    $label = "tasks-axi list --kind dependency-check --state in_flight --fields 'held,hold_until'"
    $r = & $run $label @('list', '--kind', 'dependency-check', '--state', 'in_flight', '--fields', 'held,hold_until')
    if ($r) {
        $doc = Read-ScratchToon $r.all
        $tasks = $null
        if ($doc -isnot [string] -and $doc.Contains('tasks')) { $tasks = $doc['tasks'] }
        $row = if ($tasks -is [System.Collections.IList] -and $tasks.Count -eq 1) { $tasks[0] } else { $null }
        $why = if ($doc -is [string]) { $doc }
               elseif ($row -isnot [System.Collections.IDictionary]) { 'its answer did not list the one item in flight' }
               elseif (-not $row.Contains('held') -or "$($row['held'])" -notin 'yes', 'no') {
                   'its answer did not say whether the item is held' }
               elseif (-not $row.Contains('hold_until')) { 'its answer did not say until when the item is held' }
               else { '' }
        & $record $label $why
    }

    # A decision's work item blocked on its hold, and a worker's report linked, as HandVerbs does both.
    $label = "tasks-axi block $blockedId --by $heldId"
    if (-not (& $run "tasks-axi add $blockedId <title>" @('add', $blockedId, 'Blocked work'))) { return }
    if (-not (& $run $label @('block', $blockedId, '--by', $heldId))) { return }
    & $record $label ''
    $label = "tasks-axi update $blockedId --report <path>"
    if (-not (& $run $label @('update', $blockedId, '--report', "data/$blockedId/report.md"))) { return }
    & $record $label ''

    # Close-out's read of one task: its id and its state.
    $readState = {
        param([string]$Label, [string]$Want)
        $r = & $run $Label @('show', $id, '--full')
        if (-not $r) { return }
        $doc = Read-ScratchToon $r.all
        $task = $null
        if ($doc -is [System.Collections.IDictionary] -and $doc.Contains('task')) { $task = $doc['task'] }
        $state = Get-ToonText -Table $task -Key 'state'
        $why = if ($doc -is [string]) { $doc }
               elseif ((Get-ToonText -Table $task -Key 'id') -cne $id) { 'its answer named no task with that id' }
               elseif ($state -ne $Want) { "its answer gave the state '$state' where $Want was expected" }
               else { '' }
        & $record $Label $why
    }
    & $readState "tasks-axi show $id --full" 'queued'

    $label = "tasks-axi done $id --note <note>"
    if (-not (& $run $label @('done', $id, '--note', 'Closed by the behaviour check.'))) { return }
    & $record $label ''
    & $readState "tasks-axi show $id --full, once done" 'done'

    # The data tidy's read of the whole backlog: a whole count, a table of exactly that many rows,
    # each with an id and a state, and a closed date on the item just closed.
    $label = "tasks-axi list --limit 1000000 --fields closed"
    $r = & $run $label @('list', '--limit', '1000000', '--fields', 'closed')
    if ($r) {
        $doc = Read-ScratchToon $r.all
        $count = $null
        $table = $null
        $rows = @()
        if ($doc -isnot [string]) {
            $count = Get-ToonNumber -Table $doc -Key 'count'
            $table = Read-ToonTable -Table $doc -Key 'tasks'
            $rows = @($table.rows)
        }
        $probe = @($rows | Where-Object { (Get-ToonText -Table $_ -Key 'id') -ceq $id })
        $why = if ($doc -is [string]) { $doc }
               elseif ($null -eq $count) { 'its answer carried no whole count of its items' }
               elseif (-not $table.present -or $table.shape) { 'its answer carried no readable table of its items' }
               elseif ($rows.Count -ne $count) { "its answer counted $count items and listed $($rows.Count)" }
               elseif (@($rows | Where-Object {
                       -not (Get-ToonText -Table $_ -Key 'id') -or -not (Get-ToonText -Table $_ -Key 'state') }).Count) {
                   'its answer listed an item with no id or no state' }
               elseif ($probe.Count -ne 1) { "its answer did not list $id" }
               elseif (-not (Get-ToonText -Table $probe[0] -Key 'closed')) { "its answer gave $id no closed date" }
               else { '' }
        & $record $label $why
    }

    # Close-out's own close, which names the pull request.
    $label = "tasks-axi done $prId --pr <url>"
    if (-not (& $run "tasks-axi add $prId <title>" @('add', $prId, 'Pull request'))) { return }
    if (-not (& $run $label @('done', $prId, '--pr', 'https://github.com/acme/acme-api/pull/1'))) { return }
    & $record $label ''

    # Close-out's read of a key the backlog does not hold: a non-zero exit whose answer says
    # NOT_FOUND, which is the one failure it reads on to the archive.
    $label = "tasks-axi show $missingId --full, for an id it does not hold"
    $r = $null
    try {
        $r = Invoke-ScratchProcess -FilePath $exe.Source -Arguments @('show', $missingId, '--full') -WorkingDirectory $queue
    } catch {
        $Calls.Add((New-BehaviourCall $label 'unreadable' "could not be run - $($_.Exception.Message)"))
        return
    }
    if ($r.timedOut) {
        $Calls.Add((New-BehaviourCall $label 'unreadable' "did not answer within $($script:ScratchCallSeconds) seconds"))
        return
    }
    $doc = Read-ScratchToon $r.all
    $code = if ($doc -is [string]) { '' } else { Get-ToonText -Table $doc -Key 'code' }
    $why = if ($r.exit -eq 0) { "exited 0 for an id it does not hold" }
           elseif ($doc -is [string]) { $doc }
           elseif ($code -cne 'NOT_FOUND') { "its answer gave the code '$code' where NOT_FOUND was expected" }
           else { '' }
    & $record $label $why
}

# The review gate, pointed at a scratch home: its version line, `daemon status` through
# Get-ReviewGateServiceState, and `axi status` in a scratch repository through Get-GateRunState.
# Either service state and either run state is a reading; unknown and unreadable are not. A
# scratch repository has no gate set up, so the fields of a real run are always recorded unchecked.
function Test-ReviewGateBehaviour {
    param(
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][string]$Scratch,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    try { Test-ReviewGateCalls -Pin $Pin -Version $Version -Tool $Tool -Scratch $Scratch -Calls $Calls }
    finally {
        $Calls.Add((New-BehaviourCall "no-mistakes axi status, a real run's fields" 'unchecked' (
            'a scratch repository has no gate set up, so the run, step, parked and findings fields ' +
            'Get-GateRunState reads from a real run are never produced - check them by hand')))
    }
}

function Test-ReviewGateCalls {
    param(
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][string]$Scratch,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    Import-Module (Join-Path $PSScriptRoot 'GateRun.psm1')

    Add-VersionLineCall -Label 'no-mistakes --version' -Pin $Pin -Version $Version -Tool $Tool -Calls $Calls

    $label = 'no-mistakes daemon status'
    $svc = Get-ReviewGateServiceState -GatePath $Tool.exe
    if ($svc.state -eq 'unknown') { $Calls.Add((New-BehaviourCall $label 'changed' $svc.detail)) }
    else { $Calls.Add((New-BehaviourCall $label 'pass')) }

    $label = 'no-mistakes axi status'
    $found = Get-NoMistakesCommandPath
    if (-not $found -or -not (Test-SamePath $found $Tool.exe)) {
        $Calls.Add((New-BehaviourCall $label 'unreadable' 'the scratch copy was not the one PATH found'))
        return
    }
    $repo = Join-Path $Scratch 'repo'
    $git = $null
    try { $git = Invoke-ScratchProcess -FilePath 'git' -Arguments @('init', '-q', $repo) } catch { $git = $null }
    if (-not $git -or $git.exit -ne 0) {
        $Calls.Add((New-BehaviourCall $label 'unreadable' 'a scratch repository could not be made with git init'))
        return
    }
    $state = Get-GateRunState -RepoPath $repo
    if ($state.status -eq 'unreadable') { $Calls.Add((New-BehaviourCall $label 'changed' $state.detail)) }
    else { $Calls.Add((New-BehaviourCall $label 'pass')) }
}

# herdr, pointed at a scratch socket: `status --json` through Get-HerdrVersion - the client's
# version and protocol - and through Get-HerdrServerState, whose running or stopped is a reading and
# whose unknown is not. A scratch socket has no server and no workers, so the agent, pane and
# workspace answers are always recorded unchecked.
function Test-HerdrBehaviour {
    param(
        [Parameter(Mandatory)][string]$Version,
        $Protocol = $null,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    try { Test-HerdrCalls -Version $Version -Protocol $Protocol -Tool $Tool -Calls $Calls }
    finally {
        $Calls.Add((New-BehaviourCall 'herdr agent, pane and workspace answers' 'unchecked' (
            'a scratch socket has no server and no workers, so the answers bin\Herdr.psm1 reads from them ' +
            "are never produced - check them by hand, e.g. with statute step 3's live checks against a test server")))
    }
}

function Test-HerdrCalls {
    param(
        [Parameter(Mandatory)][string]$Version,
        $Protocol = $null,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    $found = Get-HerdrCommandPath
    if (-not $found -or -not (Test-SamePath $found $Tool.exe)) {
        $Calls.Add((New-BehaviourCall 'herdr on PATH' 'unreadable' 'the scratch copy was not the one PATH found'))
        return
    }

    $label = 'herdr status --json, client'
    $v = Get-HerdrVersion
    $why = if (-not $v.version) { $v.detail }
           elseif ($v.version -ne $Version) { "named $($v.version) where $Version was installed" }
           elseif ($null -eq $v.protocol) { 'named no protocol number' }
           elseif ($null -ne $Protocol -and [int]$v.protocol -ne [int]$Protocol) {
               "speaks protocol $($v.protocol) where latest.json says $Protocol" }
           else { '' }
    $Calls.Add((New-BehaviourCall $label ($(if ($why) { 'changed' } else { 'pass' })) $why))

    $label = 'herdr status --json, server'
    $s = Get-HerdrServerState
    if ($s.state -eq 'unknown') { $Calls.Add((New-BehaviourCall $label 'changed' $s.detail)) }
    else { $Calls.Add((New-BehaviourCall $label 'pass')) }
}

# Claude Code: its version line, and the usage probe - run by Invoke-UsageProbe with the scratch
# copy named as the probe command, read by ConvertFrom-UsageProbe. A probe that could not run says
# nothing about the shape; one that ran and could not be read is the shape changing.
function Test-ClaudeCodeBehaviour {
    param(
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Calls
    )

    Import-Module (Join-Path $PSScriptRoot 'Usage.psm1')

    Add-VersionLineCall -Label 'claude --version' -Pin $Pin -Version $Version -Tool $Tool -Calls $Calls

    $label = 'the usage probe (claude -p --output-format stream-json ...)'
    $r = Invoke-UsageProbe
    if (-not $r.ok) {
        $Calls.Add((New-BehaviourCall $label 'unreadable' "could not be run - $($r.error)"))
        return
    }
    $parsed = ConvertFrom-UsageProbe -Value $r.value
    if ($parsed.ok) { $Calls.Add((New-BehaviourCall $label 'pass')); return }
    $why = $parsed.problem
    if ($null -ne $r.exitCode -and $r.exitCode -ne 0) { $why += ", and it exited $($r.exitCode)" }
    $Calls.Add((New-BehaviourCall $label 'changed' $why))
}

# Whether one candidate version still answers every call bin\ makes in a shape bin\ reads. The
# section header above owns what this installs, where, and what each answer means.
function Test-DependencyBehaviour {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Pin,
        [Parameter(Mandatory)][string]$Version,
        $Protocol = $null
    )

    $calls   = [System.Collections.Generic.List[object]]::new()
    $cleanup = ''

    if ($script:BehaviourChecked -notcontains $Pin.name) {
        $calls.Add((New-BehaviourCall "$($Pin.name), every call" 'unchecked' (
            "no behaviour check is written for $($Pin.name), so nothing says bin\ still reads it")))
    } elseif ($Pin.name -eq 'lavish-axi') {
        # Nothing in bin\ runs lavish-axi: the digest reads its session store, which only a live
        # review session writes. A scratch copy has none, so that read stays unchecked.
        $calls.Add((New-BehaviourCall "lavish-axi's session store, read by the session-start digest" 'unchecked' (
            'only a live review session writes it, so a scratch install cannot be checked against it')))
    } else {
        # Made here and only here, without -Force, so a path that already exists is refused rather
        # than adopted - and only a directory this run made is ever removed.
        $scratch = New-ScratchPath -Name $Pin.name
        $made = $false
        try {
            New-Item -ItemType Directory -Path $scratch -ErrorAction Stop | Out-Null
            $made = $true
            $tool = $null
            try {
                $tool = Install-ScratchDependency -Pin $Pin -Version $Version -Directory (Join-Path $scratch 'tool')
                if (-not $tool -or -not "$($tool.exe)" -or -not (Test-Path -LiteralPath $tool.exe -PathType Leaf)) {
                    throw 'the install named no program that exists'
                }
            } catch {
                $tool = $null
                $calls.Add((New-BehaviourCall "install $($Pin.name) $Version in a scratch directory" 'unreadable' (
                    "$($_.Exception.Message)")))
            }
            if ($tool) {
                $vars = @{ PATH = "$($tool.binDir)$([IO.Path]::PathSeparator)$env:PATH" }
                switch ($Pin.name) {
                    'no-mistakes' {
                        $home_ = Join-Path $scratch 'home'
                        New-Item -ItemType Directory -Force -Path $home_ | Out-Null
                        $vars['USERPROFILE'] = $home_
                        $vars['HOME'] = $home_
                    }
                    'herdr'       { $vars['HERDR_SOCKET_PATH'] = Join-Path $scratch 'herdr.sock' }
                    'claude-code' { $vars['KINGSHAND_USAGE_PROBE_COMMAND'] = $tool.exe }
                }
                try {
                    Invoke-WithScratchEnvironment -Variables $vars -Script {
                        switch ($Pin.name) {
                            'tasks-axi'   { Test-TasksAxiBehaviour -Tool $tool -Scratch $scratch -Calls $calls }
                            'no-mistakes' {
                                Test-ReviewGateBehaviour -Pin $Pin -Version $Version -Tool $tool `
                                    -Scratch $scratch -Calls $calls
                            }
                            'herdr' {
                                Test-HerdrBehaviour -Version $Version -Protocol $Protocol -Tool $tool -Calls $calls
                            }
                            'claude-code' {
                                Test-ClaudeCodeBehaviour -Pin $Pin -Version $Version -Tool $tool -Calls $calls
                            }
                        }
                    }
                } catch {
                    # A bin\ reader that throws on an answer is bin\ failing on it.
                    $calls.Add((New-BehaviourCall "$($Pin.name), the call after the last one recorded" 'changed' (
                        "bin\'s reader failed - $($_.Exception.Message)")))
                }
            }
        } catch {
            $calls.Add((New-BehaviourCall "$($Pin.name), the scratch directory" 'unreadable' (
                "could not be made - $($_.Exception.Message)")))
        } finally {
            # Windows holds a program's file for a moment after the program exits - measured on the
            # review gate, whose release Wait-ReviewGateBinaryFree above waits for - so the removal
            # is retried up to that same deadline before it is reported.
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($made -and (Test-Path -LiteralPath $scratch)) {
                Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
                if (-not (Test-Path -LiteralPath $scratch) -or
                    $clock.ElapsedMilliseconds -ge $script:GateReleaseWaitMs) { break }
                Start-Sleep -Milliseconds $script:GateReleasePollMs
            }
            if ($made -and (Test-Path -LiteralPath $scratch)) {
                $cleanup = "the scratch directory $scratch could not be removed"
                Write-Warning "The behaviour check for $($Pin.name) $Version left $scratch behind; remove it by hand."
            }
        }
    }

    if ($calls.Count -eq 0) {
        $calls.Add((New-BehaviourCall "$($Pin.name), every call" 'unreadable' 'no call was made'))
    }
    $results = @($calls | ForEach-Object { $_.result })
    $result = if ($results -contains 'changed') { 'changed' }
              elseif ($results -contains 'unreadable') { 'unreadable' }
              elseif ($results -contains 'unchecked') { 'unchecked' }
              else { 'pass' }
    $detail = if ($result -eq 'pass') {
                  'every call read as bin\ reads it: ' + (@($calls | ForEach-Object { $_.call }) -join '; ')
              } else {
                  $failed = @($calls | Where-Object { $_.result -ne 'pass' })
                  (@($failed | ForEach-Object { "$($_.call) - $($_.result): $($_.detail)" }) -join '; ')
              }
    if ($cleanup) { $detail = "$detail; $cleanup" }

    [pscustomobject]@{ result = $result; calls = $calls; detail = $detail }
}

# Every pin against the latest published version, for the weekly refresh. Writes nothing outside
# the scratch directories the behaviour check makes and removes.
#
#   .name .pinned .latest .pinnedProtocol .latestProtocol .detail
#   .move      none | newer | older | unknown - where the latest stands against the pin
#   .behaviour pass | changed | unreadable | unchecked - Test-DependencyBehaviour's answer for a
#              newer version the number calls non-breaking - or not-run for every other row
#   .behaviourDetail  that answer's one line, or why it was not run
#   .calls     that answer's calls, one row each; empty when it was not run
#   .breaking  $true when the move crosses a breaking line (Test-DependencyMoveBreaking owns which)
#              or the behaviour check found a call that changed; $false only for a move the number
#              calls non-breaking AND the behaviour check passed; $null otherwise, so a newer version
#              is never called non-breaking on its number alone
function Get-DependencyPinReport {
    [CmdletBinding()]
    param([string]$Root = (Get-KingshandHome))

    $pins = Read-DependencyPins -Path (Get-DependencyManifestPath -Root $Root)
    $rows = [System.Collections.Generic.List[object]]::new()

    foreach ($pin in $pins) {
        $want = if ($pin.version) { $pin.version } else { $pin.minimum }
        $pub  = Get-PublishedDependencyVersion -Pin $pin

        $move = 'unknown'
        $breaking = $null
        if ($pub.version) {
            $cmp = (ConvertTo-DependencyVersion -Text $pub.version).CompareTo((ConvertTo-DependencyVersion -Text $want))
            $move = if ($cmp -eq 0) { 'none' } elseif ($cmp -gt 0) { 'newer' } else { 'older' }
            $breaking = Test-DependencyMoveBreaking -From $want -To $pub.version `
                            -FromProtocol $pin.protocol -ToProtocol $pub.protocol
        }

        # A newer version the number calls non-breaking is exercised before it is called that; one
        # the number already calls breaking stays pinned whatever it does, so it is not installed.
        $behaviour = 'not-run'
        $behaviourDetail = 'not run: there is no newer version to move to'
        $calls = [System.Collections.Generic.List[object]]::new()
        if ($move -eq 'newer') {
            if ($breaking -eq $false) {
                $b = Test-DependencyBehaviour -Pin $pin -Version $pub.version -Protocol $pub.protocol
                $behaviour       = $b.result
                $behaviourDetail = $b.detail
                $calls           = $b.calls
                $breaking = switch ($b.result) { 'pass' { $false } 'changed' { $true } default { $null } }
            } else {
                $behaviourDetail = 'not run: the version already crosses a breaking line'
            }
        }

        $rows.Add([pscustomobject]@{
            name            = $pin.name
            pinned          = $want
            latest          = $pub.version
            pinnedProtocol  = $pin.protocol
            latestProtocol  = $pub.protocol
            move            = $move
            behaviour       = $behaviour
            behaviourDetail = $behaviourDetail
            calls           = $calls
            breaking        = $breaking
            detail          = $pub.detail
        })
    }
    return , $rows
}

Export-ModuleMember -Function Get-DependencyManifestPath, Read-DependencyPins, Get-HerdrPinnedDigest,
                              Get-NpmCommand, Get-NpmMissingHint,
                              ConvertTo-DependencyVersion, Test-DependencyMoveBreaking,
                              Get-InstalledDependencyVersion, Get-DependencySyncCommand,
                              Test-HerdrReplaceable,
                              Get-ReviewGateServiceState, Invoke-ReviewGateReplacement,
                              Get-DependencyPinStatus, Get-PublishedDependencyVersion,
                              Test-DependencyBehaviour, Get-DependencyPinReport
