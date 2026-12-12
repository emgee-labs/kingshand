#Requires -Version 7.0
Set-StrictMode -Version Latest

# The cold review: a second helper reviews a change from what was asked and the diff alone, never
# from the implementing helper's report or reasoning, before that change leaves the machine.
# `muster` owns when it runs, the checklist and the reviewer's brief [rule:muster/cold-review]; this
# module owns the mechanics the Hand calls, and bin\Wait-ColdReview.ps1 owns the helper's side.
#
# WHAT THE REVIEWER CAN READ IS WHAT IS STAGED HERE, and nothing else is granted. A reviewer is an
# ordinary dispatch: its own worktree, cut at the commit under review, and its own brief directory,
# data\<review id>\, which is the one directory outside that worktree its settings grant. Into that
# directory this module writes three things and only three - the brief, `read-first\request.md`
# (the ticket text, or the Goal, Requirements and Browser checks sections of the implementing
# brief) and `read-first\diff.patch` (git's own diff of base to head) - and dispatch adds the
# project's standing files and its own scripts. The implementing helper's report.md, its notes and
# its conversation live in data\<worker id>\, which is never copied from and never granted. A fresh
# worktree at the commit holds what was committed and nothing the helper left uncommitted.
#
# THE SKIP IS DECIDED HERE, never by the helper: Get-ChangeTier.ps1 classifies the committed range,
# and git counts its changed lines. Style or logic under the project's ReviewSkipLines skips;
# shared, unreadable, or anything git cannot count is reviewed. The skip is recorded as the result,
# with its reason, so the helper's wait ends on it exactly as it would on a review.
#
# THE FILES BETWEEN THE TWO SIDES are a closed format of whole lines, written here or by the
# helper's copy of Wait-ColdReview.ps1, and read only for those lines - never for anything else:
#
#   data\<worker id>\review-request.md   written by the helper     `# Cold review requested`
#                                                                  `head: <40 hex>`
#   data\<worker id>\review-result.md    written by this module    `# Cold review result`
#                                                                  `head: <40 hex>`
#                                                                  `verdict: clear|findings|skipped`
#                                                                  then the reviewer's report or
#                                                                  the reason for the skip
#
# Every file written here is refused rather than overwritten when something not written here
# already sits at its path: each opens with a heading only this module composes.

# NOT -Force - a module never forces a nested import; `statute`'s style rules own why.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Index.psm1')
Import-Module (Join-Path $PSScriptRoot 'Projects.psm1')
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')

# Under this many changed lines - added plus removed - a style- or logic-tier change skips the review. A
# project's checks file overrides it with ReviewSkipLines. Twenty is a small fix with its test, and
# well above the few-line fixes that cost more to review separately than to make.
$script:DefaultSkipLines = 20

$script:RequestLeaf    = 'review-request.md'
$script:ResultLeaf     = 'review-result.md'
$script:RequestHeading = '# Cold review requested'
$script:ResultHeading  = '# Cold review result'
$script:StageHeading   = '# Cold review request - what was asked'
$script:TemplateMarker = '<!-- cold-review-brief -->'

# The id a helper's cold reviewer is dispatched and recorded under. Composed here and nowhere else,
# so cleanup finds the reviewer's crew record by the same name Start-ColdReview gave it.
function Get-ColdReviewerId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worker)
    "$Worker-review"
}

function Test-ColdReviewId {
    param([string]$Id)
    $Id -and $Id.Trim() -eq $Id -and $Id -notin @('.', '..') -and
        $Id.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -lt 0
}

# The first line that opens a file, or $null where it is empty. Throws when it cannot be read.
function Get-FirstLine {
    param([Parameter(Mandatory)][string]$Path)
    $lines = @(Get-Content -LiteralPath $Path -TotalCount 1 -ErrorAction Stop)
    if ($lines.Count -eq 0) { return $null }
    "$($lines[0])"
}

# Refuses a path this module would write when a file it did not write already sits there.
function Assert-OwnFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Heading)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        throw "$Path is where the cold review writes a file, and it is a directory. Nothing was written."
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $first = Get-FirstLine -Path $Path
    if ($first -cne $Heading) {
        throw ("$Path is where the cold review writes a file, and a file is already there that " +
               "it did not write - it does not open with '$Heading'. It is not this module's to " +
               'overwrite. Move it aside. Nothing was written.')
    }
}

# One git call, its output lines and its exit code. Output decoded as UTF-8 for the call.
function Invoke-ColdGit {
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string[]]$Arguments)
    $saved = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $out  = & git -C $Repo @Arguments 2>$null
        $code = $LASTEXITCODE
    } finally {
        [Console]::OutputEncoding = $saved
        $global:LASTEXITCODE = 0
    }
    [pscustomobject]@{ ok = ($code -eq 0); code = $code; lines = @($out | ForEach-Object { "$_" }) }
}

# A ref resolved to its full commit id, or a throw naming it.
function Resolve-ColdCommit {
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Ref)
    $r = Invoke-ColdGit -Repo $Repo -Arguments @('rev-parse', '--verify', '--quiet', "$Ref^{commit}")
    if (-not $r.ok -or $r.lines.Count -eq 0 -or $r.lines[0].Trim() -notmatch '^[0-9a-f]{40}$') {
        throw "$Ref does not resolve to a commit in $Repo, so there is nothing to review against it."
    }
    $r.lines[0].Trim()
}

# The project a repository is registered as, or '' where it is not. Read from the registry by path,
# the way dispatch resolves it, so the checks file found here is the one the helper was handed.
function Resolve-ColdReviewProject {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$DataPath)
    $registry = Join-Path $DataPath 'projects.md'
    if (-not (Test-Path -LiteralPath $registry -PathType Leaf)) { return '' }
    $entries = Get-AllProjects -RegistryPath $registry -WarningAction SilentlyContinue
    foreach ($e in $entries) {
        if (-not $e.path -or -not $e.indexable) { continue }
        try { if (Test-SamePath $e.path $RepoPath) { return $e.name } } catch { continue }
    }
    ''
}

# The commit a helper asked to have reviewed, read from its request file: the one `head:` line, or
# a throw naming what is wrong. Nothing else in the file is read.
function Read-ColdReviewRequest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)
    $path = Join-Path $Directory $script:RequestLeaf
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "No cold review was requested: $path is not there."
    }
    $lines = @(Get-Content -LiteralPath $path -ErrorAction Stop)
    if ($lines.Count -eq 0 -or $lines[0] -cne $script:RequestHeading) {
        throw "$path does not open with '$($script:RequestHeading)', so it is not a cold review request."
    }
    foreach ($l in $lines) {
        if ($l -cmatch '^head: ([0-9a-f]{40})$') { return $Matches[1] }
    }
    throw "$path names no head commit on a 'head: <40 hex>' line."
}

# Whether a change is reviewed or skips the review, decided off the committed range alone.
#
# .review     $true or $false
# .tier       Get-ChangeTier.ps1's answer: style, logic, shared, empty or unreadable
# .lines      the changed lines, added plus removed, or $null where git could not count them
# .threshold  the skip line count in force
# .reason     one sentence saying why
function Get-ColdReviewDecision {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Head,
        # The project's checks file, '' where it has none - the ordinary state, which takes the
        # default threshold and the classifier's default patterns.
        [string]$ChecksPath = ''
    )

    $tierScript = Join-Path $PSScriptRoot 'Get-ChangeTier.ps1'
    $splat = @{ Base = $Base; Head = $Head; RepoPath = $RepoPath }
    if ($ChecksPath) { $splat.ChecksPath = $ChecksPath }
    $t = & $tierScript @splat 6>$null
    $global:LASTEXITCODE = 0

    $threshold = $script:DefaultSkipLines
    if ($null -ne $t -and $null -ne $t.reviewSkipLines) { $threshold = [int]$t.reviewSkipLines }

    $say = {
        param([bool]$review, $lines, [string]$why)
        [pscustomobject]@{
            review    = $review
            tier      = if ($null -ne $t) { $t.tier } else { 'unreadable' }
            lines     = $lines
            threshold = $threshold
            reason    = $why
        }
    }

    if ($null -eq $t) {
        return & $say $true $null 'the change classifier gave no answer, so the change is reviewed.'
    }
    switch ($t.tier) {
        'unreadable' {
            return & $say $true $null ("the change could not be classified ($($t.problem)), so " +
                                       'it is reviewed.')
        }
        'empty' {
            return & $say $false 0 "the head commit carries no change against $Base, so there is nothing to review."
        }
        'shared' {
            return & $say $true $null ('the change reaches shared code, configuration or more ' +
                                       'than one area (shared tier), which is always reviewed.')
        }
    }

    # style or logic: count the lines. -z gives one record per file, `added<TAB>removed<TAB>path`, and a
    # binary file gives '-' for both, which counts as nothing countable and so is reviewed.
    $n = Invoke-ColdGit -Repo $RepoPath -Arguments @('diff', '--numstat', '--no-renames', '-z',
                                                     $t.mergeBase, $Head)
    if (-not $n.ok) {
        return & $say $true $null "git could not count the changed lines (exit $($n.code)), so the change is reviewed."
    }
    $total = 0
    foreach ($rec in @(($n.lines -join "`n") -split "`0" | Where-Object { $_ -ne '' })) {
        $parts = $rec.Split("`t")
        if ($parts.Count -lt 3 -or $parts[0] -notmatch '^\d+$' -or $parts[1] -notmatch '^\d+$') {
            return & $say $true $null ('a changed file has no line count (a binary file), so the ' +
                                       'change is reviewed.')
        }
        $total += [int]$parts[0] + [int]$parts[1]
    }
    if ($total -lt $threshold) {
        return & $say $false $total ("a $($t.tier)-tier change of $total changed line(s), under the " +
                                     "skip threshold of $threshold, which skips the review.")
    }
    & $say $true $total "a $($t.tier)-tier change of $total changed line(s), at or over the skip threshold of $threshold."
}

# The cold request text out of an implementing brief: its Goal, Requirements and Browser checks
# sections, each from its own `## ` heading line to the next heading, fenced blocks skipped while
# looking for a heading. Three exact headings and nothing else is looked for. Goal and
# Requirements must both be there.
function Get-BriefRequestText {
    param([Parameter(Mandatory)][string]$BriefPath)
    $wanted  = @('Goal', 'Requirements', 'Browser checks')
    $found   = [ordered]@{}
    $current = $null
    $inFence = $false
    foreach ($line in @(Get-Content -LiteralPath $BriefPath -ErrorAction Stop)) {
        if ($line -match '^\s*```') {
            $inFence = -not $inFence
            if ($null -ne $current) { $found[$current].Add($line) }
            continue
        }
        if (-not $inFence -and $line -match '^#{1,2}\s') {
            $current = $null
            foreach ($w in $wanted) {
                if ($line -match "^##\s+$w\s*$") {
                    $current = $w
                    $found[$w] = [System.Collections.Generic.List[string]]::new()
                    $found[$w].Add("## $w")
                }
            }
            continue
        }
        if ($null -ne $current) { $found[$current].Add($line) }
    }
    foreach ($w in @('Goal', 'Requirements')) {
        if (-not $found.Contains($w)) {
            throw ("The brief at $BriefPath has no '## $w' section, so there is no request to " +
                   'review the change against. Pass the ticket text with -RequestPath instead.')
        }
    }
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($w in $wanted) {
        if (-not $found.Contains($w)) { continue }
        foreach ($l in $found[$w]) { $out.Add($l) }
        $out.Add('')
    }
    [pscustomobject]@{ lines = $out; browser = $found.Contains('Browser checks') }
}

# The reviewer's brief template, read from muster: the fenced block directly under the marker line.
# Three exact lines are looked for - the marker, an opening ```markdown and a closing ``` - and
# everything between them is taken whole.
function Get-ColdReviewTemplate {
    param([Parameter(Mandatory)][string]$MusterPath)
    $lines = @(Get-Content -LiteralPath $MusterPath -ErrorAction Stop)
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -ceq $script:TemplateMarker) { $at = $i; break }
    }
    if ($at -lt 0 -or $at + 1 -ge $lines.Count -or $lines[$at + 1].Trim() -cne '```markdown') {
        throw ("$MusterPath has no reviewer brief under '$($script:TemplateMarker)' opening with " +
               '```markdown, so no cold review brief can be written. Nothing was written.')
    }
    $body = [System.Collections.Generic.List[string]]::new()
    for ($i = $at + 2; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -ceq '```') { return , $body }
        $body.Add($lines[$i])
    }
    throw "$MusterPath opens the reviewer brief under '$($script:TemplateMarker)' and never closes it. Nothing was written."
}

# Stages what a reviewer reads, and nothing else, into its own brief directory: the request text,
# the diff, and the brief composed from muster's template. Returns what dispatch must be handed.
#
# .briefPath  the reviewer's brief
# .head       the commit under review
# .browser    whether the brief carries a browser check, and so needs the browser files passed
function New-ColdReviewStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$ReviewDirectory,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Head,
        # Exactly one of the two: the implementing brief, whose Goal, Requirements and Browser
        # checks are the request; or a file holding the ticket text, taken whole.
        [string]$BriefPath = '',
        [string]$RequestPath = '',
        # A dev server for this repository already running, to reuse for a browser check. 0 - the
        # ordinary case - means none was named, and the reviewer does no browser check.
        [ValidateRange(0, 65535)][int]$ServerPort = 0,
        [string]$MusterPath = (Join-Path $PSScriptRoot '..' '.claude' 'skills' 'muster' 'SKILL.md')
    )

    if (-not (Test-ColdReviewId $Name)) { throw "'$Name' is not a review id that can name a directory." }
    if ([bool]$BriefPath -eq [bool]$RequestPath) {
        throw 'Pass exactly one of -BriefPath and -RequestPath: the request the change is reviewed against.'
    }
    $source = if ($BriefPath) { $BriefPath } else { $RequestPath }
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "The request file $source is not there." }
    # The one file never to be handed over is the implementing helper's own report.
    if ((Split-Path $source -Leaf) -ieq 'report.md') {
        throw ("$source is a helper's report, and a cold review never reads one - pass the ticket " +
               'text or the implementing brief instead. Nothing was written.')
    }

    $headSha = Resolve-ColdCommit -Repo $RepoPath -Ref $Head
    $null    = Resolve-ColdCommit -Repo $RepoPath -Ref $Base
    $mb = Invoke-ColdGit -Repo $RepoPath -Arguments @('merge-base', $Base, $headSha)
    if (-not $mb.ok -or $mb.lines.Count -eq 0) {
        throw "$Head shares no history with $Base in $RepoPath, so there is no diff to review."
    }
    $mergeBase = $mb.lines[0].Trim()

    $request = if ($BriefPath) { Get-BriefRequestText -BriefPath $BriefPath }
               else {
                   [pscustomobject]@{
                       lines   = @('## The ticket', '') + @(Get-Content -LiteralPath $RequestPath -ErrorAction Stop)
                       browser = $false
                   }
               }

    $template = Get-ColdReviewTemplate -MusterPath $MusterPath

    $readFirst = Join-Path $ReviewDirectory 'read-first'
    $briefOut  = Join-Path $ReviewDirectory 'brief.md'
    $reqOut    = Join-Path $readFirst 'request.md'
    $diffOut   = Join-Path $readFirst 'diff.patch'
    $briefHead = "# $Name - cold review of $($headSha.Substring(0, 12))"

    # Refused before anything is written: a brief here that opens with any other heading is
    # somebody else's work, and so is a request file that does not open with this module's own.
    if (Test-Path -LiteralPath $briefOut -PathType Leaf) {
        $first = Get-FirstLine -Path $briefOut
        if ($null -eq $first -or -not $first.StartsWith("# $Name - cold review of ")) {
            throw ("$briefOut is already there and is not a cold review brief - it does not open " +
                   "with '# $Name - cold review of'. Move it aside or name the review differently. " +
                   'Nothing was written.')
        }
    }
    Assert-OwnFile -Path $reqOut -Heading $script:StageHeading
    if ((Test-Path -LiteralPath $reqOut -PathType Leaf) -and
        (@(Get-Content -LiteralPath $reqOut -ErrorAction Stop) -ccontains "head: $headSha")) {
        throw ("A reviewer is already staged as $Name for $($headSha.Substring(0, 12)), and staging it " +
               'again would set its findings aside. Arm Watch.ps1 worker for it and hand its report ' +
               'back with Complete-ColdReview. Nothing was written.')
    }
    if (Test-Path -LiteralPath $diffOut -PathType Container) {
        throw "$diffOut is a directory. Nothing was written."
    }

    $browserText = if (-not $request.browser) {
        'No browser check in this review: the request names none. Say so in your findings file.'
    } elseif ($ServerPort -eq 0) {
        ('No browser check in this review: the request names browser checks, but no dev server ' +
         'for this repository was named for you to reuse, and you never start one. Say so in ' +
         'your findings file.')
    } else {
        @('## Browser checks',
          ("Read ``$(Join-Path $readFirst 'SKILL.md')`` - the browser procedure - in full before you " +
           "touch a browser tool, and import ``$(Join-Path $readFirst 'BrowserVerify.psm1')`` as it " +
           "says. Check each item under ``## Browser checks`` in ``$reqOut`` against the dev server " +
           "already running for this repository on port $ServerPort, and record each by its id in " +
           'your findings file. Never start a server of your own.')) -join "`n"
    }

    $values = [ordered]@{
        '{{ID}}'      = $Name
        '{{DIR}}'     = $ReviewDirectory
        '{{REQUEST}}' = $reqOut
        '{{DIFF}}'    = $diffOut
        '{{BASE}}'    = $mergeBase
        '{{HEAD}}'    = $headSha
        '{{BROWSER}}' = $browserText
        '{{REPORT}}'  = (Join-Path $ReviewDirectory 'report.md')
    }
    $briefLines = [System.Collections.Generic.List[string]]::new()
    $briefLines.Add($briefHead)
    $briefLines.Add('')
    foreach ($l in $template) {
        $t = $l
        foreach ($k in $values.Keys) { $t = $t.Replace($k, $values[$k]) }
        if ($t.Contains('{{')) {
            throw "The reviewer brief in $MusterPath uses a placeholder this module does not fill: $l"
        }
        $briefLines.Add($t)
    }

    New-Item -ItemType Directory -Force -Path $readFirst | Out-Null
    # git writes the diff itself, so no byte of it passes through a decoder here.
    $d = Invoke-ColdGit -Repo $RepoPath -Arguments @('diff', '--no-color', '--no-ext-diff',
                                                     "--output=$diffOut", $mergeBase, $headSha)
    if (-not $d.ok) { throw "git could not write the diff of $mergeBase to $headSha (exit $($d.code))." }
    Set-Content -LiteralPath $briefOut -Value $briefLines -Encoding utf8
    $reqLines = @($script:StageHeading, '', "head: $headSha", "base: $mergeBase", '') + @($request.lines)
    Set-Content -LiteralPath $reqOut -Value $reqLines -Encoding utf8

    [pscustomobject]@{
        briefPath = $briefOut
        head      = $headSha
        base      = $mergeBase
        browser   = ($request.browser -and $ServerPort -gt 0)
    }
}

# The commit a staged review request names: its `head:` line, where the file opens with the stage
# heading this module writes, or $null where it does not. Throws when the file cannot be read.
function Read-StagedReviewHead {
    param([Parameter(Mandatory)][string]$Path)
    $req = @(Get-Content -LiteralPath $Path -ErrorAction Stop)
    if ($req.Count -eq 0 -or $req[0] -cne $script:StageHeading) { return $null }
    foreach ($l in $req) { if ($l -cmatch '^head: ([0-9a-f]{40})$') { return $Matches[1] } }
    $null
}

# Writes the result the helper's wait ends on. Composed here and nowhere else.
function Write-ColdReviewResult {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Head,
        [Parameter(Mandatory)][ValidateSet('clear', 'findings', 'skipped')][string]$Verdict,
        [Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()][string[]]$Body
    )
    $path = Join-Path $Directory $script:ResultLeaf
    Assert-OwnFile -Path $path -Heading $script:ResultHeading
    Set-Content -LiteralPath $path -Encoding utf8 -Value (
        @($script:ResultHeading, '', "head: $Head", "verdict: $Verdict", '') + $Body)
    $path
}

# The whole of the Hand's call: read the helper's request, decide, and either record the skip or
# stage and dispatch the reviewer. With -Worker it reviews that helper's requested commit; with
# -Name, -Head and -RequestPath it reviews someone else's change - a teammate's pull request - and
# never skips, because that review was asked for by name.
#
# .action     'skipped' or 'dispatched'
# .id         the reviewer's id, '' where skipped
# .head       the commit under review
# .decision   Get-ColdReviewDecision's answer, $null for a teammate's change
# .dispatch   what dispatch returned, for the crew record; $null where skipped
# .resultPath the result file written for a skip, '' otherwise
# .line       one line saying what happened
function Start-ColdReview {
    [CmdletBinding(DefaultParameterSetName = 'Worker')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Worker')][string]$Worker,
        [Parameter(Mandatory, ParameterSetName = 'Change')][string]$Name,
        [Parameter(Mandatory, ParameterSetName = 'Change')][string]$Head,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Base,
        # The ticket text. Mandatory for a teammate's change; for a helper's own work, '' takes the
        # Goal, Requirements and Browser checks of its brief, which is what every ordinary call does.
        [string]$RequestPath = '',
        [ValidateRange(0, 65535)][int]$ServerPort = 0,
        [string]$DataPath = (Get-DefaultIndexDataPath),
        # Every caller takes this default; a test hands in a stand-in that records its arguments.
        [string]$DispatchScript = (Join-Path $PSScriptRoot 'Dispatch-Worker.ps1')
    )

    $DataPath = Resolve-IndexDataPath -DataPath $DataPath
    $RepoPath = (Resolve-Path -LiteralPath $RepoPath -ErrorAction Stop).Path
    $project  = Resolve-ColdReviewProject -RepoPath $RepoPath -DataPath $DataPath
    $decision = $null

    if ($PSCmdlet.ParameterSetName -eq 'Worker') {
        if (-not (Test-ColdReviewId $Worker)) { throw "'$Worker' is not a worker id that can name a directory." }
        $workerDir = Join-Path $DataPath $Worker
        $headSha = Resolve-ColdCommit -Repo $RepoPath -Ref (Read-ColdReviewRequest -Directory $workerDir)
        try {
            $null = Add-IndexEntry -Path (Join-Path $workerDir $script:RequestLeaf) -Project $project `
                        -DataPath $DataPath -Summary "the commit $Worker asked to have reviewed cold"
        } catch { Write-Warning "The review request could not be indexed ($($_.Exception.Message))." }

        $checks = if ($project) { Join-Path $DataPath "checks-$project.psd1" } else { '' }
        if ($checks -and -not (Test-Path -LiteralPath $checks -PathType Leaf)) { $checks = '' }
        $decision = Get-ColdReviewDecision -RepoPath $RepoPath -Base $Base -Head $headSha -ChecksPath $checks

        if (-not $decision.review) {
            $path = Write-ColdReviewResult -Directory $workerDir -Head $headSha -Verdict 'skipped' -Body @(
                "Skipped, decided off the diff and not by any helper: $($decision.reason)")
            try {
                $null = Add-IndexEntry -Path $path -Project $project -DataPath $DataPath `
                            -Summary "cold review of $Worker skipped: $($decision.reason)"
            } catch { Write-Warning "The skip could not be indexed ($($_.Exception.Message))." }
            return [pscustomobject]@{
                action = 'skipped'; id = ''; head = $headSha; decision = $decision; dispatch = $null
                resultPath = $path
                line = "SKIPPED cold review of $Worker - $($decision.reason) The helper's wait ends on it."
            }
        }
        $id     = Get-ColdReviewerId -Worker $Worker
        $source = if ($RequestPath) { @{ RequestPath = $RequestPath } }
                  else { @{ BriefPath = (Join-Path $workerDir 'brief.md') } }
    } else {
        if (-not $RequestPath) {
            throw ("A review of someone else's change needs -RequestPath: the ticket text it is " +
                   'reviewed against. Nothing was written.')
        }
        $id      = $Name
        $headSha = Resolve-ColdCommit -Repo $RepoPath -Ref $Head
        $source  = @{ RequestPath = $RequestPath }
    }

    $reviewDir = Join-Path $DataPath $id
    $stage = New-ColdReviewStage -Name $id -ReviewDirectory $reviewDir -RepoPath $RepoPath `
                 -Base $Base -Head $headSha -ServerPort $ServerPort @source
    try {
        $null = Add-IndexEntry -Path $stage.briefPath -Project $project -DataPath $DataPath `
                    -Summary "cold review of $($headSha.Substring(0, 12)): reviewer's brief"
    } catch { Write-Warning "The reviewer's brief could not be indexed ($($_.Exception.Message))." }

    $dispatchArgs = @{
        RepoPath = $RepoPath; Name = $id; BriefPath = $stage.briefPath; Base = $headSha
        DataPath = $DataPath
    }
    if ($stage.browser) {
        $installRoot = Split-Path $PSScriptRoot -Parent
        $dispatchArgs.ReadPath = @(
            (Join-Path $installRoot '.claude' 'skills' 'witness' 'SKILL.md'),
            (Join-Path $PSScriptRoot 'BrowserVerify.psm1'))
    }
    try { $r = & $DispatchScript @dispatchArgs }
    catch {
        $live = Get-HerdrLiveness
        $agentName = $null
        try { $agentName = ConvertTo-HerdrAgentName -Name $id } catch { $agentName = $null }
        if ($agentName -and $live.state -ne 'unknown' -and
            -not @($live.workers | Where-Object { $_.PSObject.Properties.Name -contains 'name' -and "$($_.name)" -eq $agentName })) {
            Remove-Item -LiteralPath (Join-Path $reviewDir 'read-first' 'request.md') -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    [pscustomobject]@{
        action = 'dispatched'; id = $id; head = $headSha; decision = $decision; dispatch = $r
        resultPath = ''
        line = ("DISPATCHED cold reviewer $id on $($headSha.Substring(0, 12)). Next: record it and " +
                "arm Watch.ps1 worker $id.")
    }
}

# Hands a finished reviewer's findings back to the helper waiting on them: the reviewer's report,
# behind the result heading, its head and its verdict. A report not written after the review was
# staged is an earlier review's, and is refused rather than handed back under this head. The verdict is the report's first line that
# is exactly `verdict: clear` or `verdict: findings`; a report with neither is refused by name,
# never read as clear.
function Complete-ColdReview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worker,
        # The project the work belongs to, so the result is indexed beside its brief. '' indexes it
        # in kingshand's own root index, which is right only for work no project owns.
        [string]$Project = '',
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )
    if (-not (Test-ColdReviewId $Worker)) { throw "'$Worker' is not a worker id that can name a directory." }
    $DataPath  = Resolve-IndexDataPath -DataPath $DataPath
    $workerDir = Join-Path $DataPath $Worker
    $reviewDir = Join-Path $DataPath (Get-ColdReviewerId -Worker $Worker)
    $report    = Join-Path $reviewDir 'report.md'
    $request   = Join-Path $reviewDir 'read-first' 'request.md'

    if (-not (Test-Path -LiteralPath $report -PathType Leaf)) {
        throw "The reviewer has written no findings: $report is not there. Nothing was handed back."
    }
    $head = $null
    if (Test-Path -LiteralPath $request -PathType Leaf) { $head = Read-StagedReviewHead -Path $request }
    if (-not $head) {
        throw "$request names no commit under review, so the findings cannot be tied to one. Nothing was handed back."
    }
    if ((Get-Item -LiteralPath $report).LastWriteTimeUtc -le (Get-Item -LiteralPath $request).LastWriteTimeUtc) {
        throw ("$report was written before the review of $($head.Substring(0, 12)) was staged, so it " +
               'is an earlier review''s findings, not this one''s. Nothing was handed back - wait for ' +
               'the reviewer to write its own.')
    }
    $body = @(Get-Content -LiteralPath $report -ErrorAction Stop)
    $verdict = $null
    foreach ($l in $body) {
        if ($l -cmatch '^verdict: (clear|findings)\s*$') { $verdict = $Matches[1]; break }
    }
    if (-not $verdict) {
        throw ("$report carries no 'verdict: clear' or 'verdict: findings' line, so it cannot be " +
               'read as either. Nothing was handed back - read it and ask the reviewer to add one.')
    }
    $path = Write-ColdReviewResult -Directory $workerDir -Head $head -Verdict $verdict -Body $body
    try {
        $null = Add-IndexEntry -Path $path -Project $Project -DataPath $DataPath `
                    -Summary "cold review of $Worker handed back: $verdict"
    } catch { Write-Warning "The result could not be indexed ($($_.Exception.Message))." }
    [pscustomobject]@{ verdict = $verdict; head = $head; resultPath = $path }
}

# Whether a reviewer's findings have been handed back to its helper - the one thing that must be
# true before the reviewer may be cleaned up. Reads two lines this module wrote and nothing else:
# the `head:` line of the reviewer's staged request, and the `head:` and `verdict:` lines of the
# helper's result. Both directories come from the crew records' own brief paths, never from a name.
#
# .status  handed-back | not-handed-back | unreadable
# .detail  one line saying what was read
#
# handed-back needs the result to name the staged commit and a reviewer's verdict - clear or
# findings. A skip, or a result for another commit, is a result the reviewer never handed back.
# A staged request missing or not this module's, or a file that cannot be read, is unreadable:
# nothing then ties the reviewer to the commit it was reviewing.
function Get-ColdReviewHandBack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkerDirectory,
        [Parameter(Mandatory)][string]$ReviewDirectory
    )
    $answer  = {
        param([string]$Status, [string]$Detail)
        [pscustomobject]@{ status = $Status; detail = $Detail }
    }
    $request = Join-Path $ReviewDirectory 'read-first' 'request.md'
    $result  = Join-Path $WorkerDirectory $script:ResultLeaf

    if (-not (Test-Path -LiteralPath $request -PathType Leaf)) {
        return & $answer 'unreadable' "no staged review request is at $request"
    }
    try { $head = Read-StagedReviewHead -Path $request } catch {
        return & $answer 'unreadable' "the staged review request could not be read ($($_.Exception.Message))"
    }
    if (-not $head) {
        return & $answer 'unreadable' "$request is not a staged cold review naming a commit"
    }

    if (-not (Test-Path -LiteralPath $result -PathType Leaf)) {
        return & $answer 'not-handed-back' "no result has been handed back for $($head.Substring(0, 12))"
    }
    try { $res = @(Get-Content -LiteralPath $result -ErrorAction Stop) } catch {
        return & $answer 'unreadable' "the handed-back result could not be read ($($_.Exception.Message))"
    }
    if ($res.Count -eq 0 -or $res[0] -cne $script:ResultHeading) {
        return & $answer 'unreadable' "$result does not open with '$($script:ResultHeading)'"
    }
    $gotHead = $null; $verdict = $null
    foreach ($l in $res) {
        if (-not $gotHead -and $l -cmatch '^head: ([0-9a-f]{40})$') { $gotHead = $Matches[1] }
        if (-not $verdict -and $l -cmatch '^verdict: (clear|findings|skipped)$') { $verdict = $Matches[1] }
    }
    $short = $head.Substring(0, 12)
    if ($gotHead -cne $head) {
        return & $answer 'not-handed-back' "the result handed back is for another commit, not $short"
    }
    if ($verdict -notin @('clear', 'findings')) {
        $said = if ($verdict) { $verdict } else { 'no verdict' }
        return & $answer 'not-handed-back' "the result for $short carries $said, not a reviewer's verdict"
    }
    & $answer 'handed-back' "its findings ($verdict) were handed back for $short"
}

Export-ModuleMember -Function Get-ColdReviewDecision, New-ColdReviewStage, Start-ColdReview,
                              Complete-ColdReview, Read-ColdReviewRequest, Resolve-ColdReviewProject,
                              Get-ColdReviewerId, Get-ColdReviewHandBack
