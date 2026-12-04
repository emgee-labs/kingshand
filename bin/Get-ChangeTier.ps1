#Requires -Version 7.0
<#
.SYNOPSIS
  Sorts a change into a tier - style, logic or shared - from the paths it touches, and says which
  checks that tier runs.
.DESCRIPTION
  A helper's checks are sized to its change, and the size is read off the diff here rather than
  judged by the helper, because a helper left to judge leans towards testing less. `muster`'s brief
  template owns when a helper runs this and what it reports [rule:muster/change-sized-checks]; this
  header owns the mechanics.

  WHAT IS READ: the paths changed against the merge base of -Base and HEAD - committed, staged and
  unstaged together, as `git diff --name-only --no-renames` against that merge base gives them,
  plus every untracked file git does not ignore. With -Head, the paths changed between that merge
  base and the -Head commit instead, and nothing uncommitted or untracked: that is the form the
  cold review's skip decision reads, because it decides about one commit rather than a working
  copy [rule:muster/cold-review]. A rename is read as the old path and the new one,
  so moving a file out of a shared directory still counts the directory it left. Nothing reads what
  is inside any file: a path is classified by its name alone. Each git answer is read NUL-separated
  (`-z`), so no path is ever unquoted or split by hand.

  THE THREE TIERS, highest first, and the highest any one file reaches is the tier of the change:

    shared   a file matching a shared pattern - shared code, a library, a package manifest or
             lockfile, build or environment configuration, a database schema or migration - or code
             spread across more than one area, or code at the repository root, which no area
             covers.
    logic    code, all of it in one area. Code is any file that matches neither pattern list.
    style    every file matches a style pattern - stylesheets, templates, static markup, images,
             fonts, copy.

  Shared patterns are tried before style patterns, so `requirements.txt` is a manifest and not copy.

  A PATTERN is PowerShell's own wildcard (`*`, `?`, `[...]`), matched without regard to case. One
  with no `/` is matched against the file's name alone, so `*.css` is every stylesheet anywhere. One
  with a `/` is matched against the whole path from the repository root, and against that path with
  a `/` in front, so `*/shared/*` covers a top-level `shared/` as well as `src/app/shared/`. A `*`
  crosses directory boundaries.

  AN AREA is where a code file belongs. By default it is the file's directory cut to its first
  -AreaDepth segments (3 unless the checks file says otherwise): `src/app/billing/invoice.ts` and
  `src/app/billing/models/total.ts` are both `src/app/billing`, and a file at the root is `(root)`,
  which names no directory a check could be narrowed to, so code there is shared.
  A checks file may name its areas instead: a file matching one of an area's patterns belongs to
  that area, areas tried in name order, and a file matching none falls back to the depth rule.

  AN EMPTY DIFF IS `empty` AND AN UNREADABLE ONE IS `unreadable`, NEVER `style`. Either way the
  helper runs everything, because neither says what the change is. Unreadable covers a directory
  that is not a git repository, a -Base that is missing or does not resolve, no common history
  with it, a git call that fails, and a checks file that was named and cannot be read or does not
  hold the shape below - a file whose patterns cannot be read cannot be trusted to classify.

  THE CHECKS FILE is the project's own, `data\checks-<project>.psd1`, owned by the Hand and handed
  to the helper by dispatch. It is read with Import-PowerShellDataFile and nothing else, and every
  key is checked against this closed list - an unknown key is refused, so a misspelt one cannot
  quietly switch a check off:

    Typecheck  required, a non-empty command. Runs at every tier - the one check that never drops.
    Checks     required, a table with all three of style, logic and shared, each a command or a
               list of them, @() where a tier adds nothing beyond the typecheck. The tier's list is
               complete for that tier: shared does not inherit logic's, so name the full build and
               the full tests under shared. `{area}` in a logic command is replaced with the one
               area the change touches, and is refused anywhere else.
    Patterns   optional, a table with style, shared or both, each a list of patterns. A list given
               REPLACES that tier's defaults rather than adding to them.
    AreaDepth  optional, 1 to 20.
    Areas      optional, a table of area name to a list of patterns.
    ReviewSkipLines
               optional, 0 to 100000: the changed-line count under which a style- or logic-tier
               change skips the cold review. Read by bin\ColdReview.psm1, which owns the default; nothing here
               acts on it beyond checking it and handing it back.

  Patterns are written with forward slashes, the way git names paths; one holding a backslash would
  never match, so it is refused rather than left to switch its tier off in silence.

    @{
        Typecheck = 'npm run typecheck'
        Checks    = @{
            style  = @()
            logic  = @('npm test -- {area}')
            shared = @('npm run build', 'npm test')
        }
    }

  With NO checks file every tier runs everything this project's rules and the brief already ask
  for, which is the behaviour from before tiers existed, so a project nobody configured tests no
  less. A -ChecksPath that is named and not there is unreadable, not absent: whoever named it meant
  a file to be there.

  OUTPUT: one line to the host, and one object:

    .tier           'style', 'logic', 'shared', 'empty' or 'unreadable'
    .base           the -Base given
    .mergeBase      the commit the diff was taken from, '' where it could not be found
    .files          every changed path, each with .path, .tier, .area ('' unless code) and .why
    .decidedBy      the paths that put the change in its tier
    .areas          the areas the code files fell into
    .checksFile     the checks file read, '' where none was named
    .runEverything  true where the helper runs every check the brief and the rules ask for: no
                    checks file, an empty diff, or an unreadable one
    .run            the commands to run, typecheck first; empty when .runEverything is true
    .skipped        each command this tier does not run, with .command and .reason
    .problem        why the answer is unreadable, '' otherwise
    .reviewSkipLines the checks file's ReviewSkipLines, or $null where it names none
    .line           the same one line

  The exit code is 0 for style, logic or shared, 1 for empty and 2 for unreadable. Never throws.

  Self-contained on purpose: dispatch copies it beside every brief, and the copy runs from inside
  whatever repository the helper is working in, so it imports nothing.
.EXAMPLE
  & .\Get-ChangeTier.ps1 -Base origin/dev
.EXAMPLE
  & .\Get-ChangeTier.ps1 -Base origin/dev -ChecksPath .\checks-acme-web.psd1 | ConvertTo-Json -Depth 5
#>
[CmdletBinding()]
param(
    # The ref the work branched from. No default ref is guessed: dispatch writes the right one into
    # the command line it hands the helper, and a call without one is unreadable rather than wrong.
    [string]$Base = '',
    # Where the change is. The helper runs the copy from inside its worktree, so the current
    # directory is the ordinary answer.
    [string]$RepoPath = '.',
    # The project's checks file. '' - no file - is the ordinary state for a project nobody
    # configured, and it means run everything.
    [string]$ChecksPath = '',
    # The commit the change ends at. '' - every helper's own call - reads the working copy as it
    # always did; bin\ColdReview.psm1 passes the commit a review was requested for.
    [string]$Head = ''
)

Set-StrictMode -Version Latest

$tierRank = @{ style = 1; logic = 2; shared = 3 }

$defaultStyle = @(
    '*.css', '*.scss', '*.sass', '*.less', '*.styl',
    '*.html', '*.htm', '*.hbs', '*.handlebars', '*.mustache', '*.ejs', '*.pug', '*.njk', '*.liquid',
    '*.svg', '*.png', '*.jpg', '*.jpeg', '*.gif', '*.webp', '*.avif', '*.ico', '*.bmp',
    '*.woff', '*.woff2', '*.ttf', '*.otf', '*.eot',
    '*.md', '*.txt'
)

$defaultShared = @(
    # Package manifests and lockfiles.
    'package.json', 'package-lock.json', 'npm-shrinkwrap.json', 'yarn.lock', 'pnpm-lock.yaml',
    'pnpm-workspace.yaml', 'bun.lockb', '*.csproj', '*.vbproj', '*.fsproj', '*.sln',
    'packages.config', 'packages.lock.json', 'nuget.config', 'global.json', 'go.mod', 'go.sum',
    'Cargo.toml', 'Cargo.lock', 'pyproject.toml', 'poetry.lock', 'Pipfile', 'Pipfile.lock',
    'requirements*.txt', 'setup.py', 'setup.cfg', 'Gemfile', 'Gemfile.lock', 'composer.json',
    'composer.lock', 'pom.xml', 'build.gradle', 'build.gradle.kts', 'settings.gradle',
    'settings.gradle.kts', '*.psd1',
    # Build and environment configuration.
    '*.props', '*.targets', 'tsconfig*.json', 'jsconfig*.json', 'angular.json', 'nx.json',
    'webpack*.js', 'vite.config.*', 'rollup.config.*', 'babel.config.*', '.babelrc*',
    '.browserslistrc', 'jest.config.*', 'karma.conf.*', 'vitest.config.*', 'playwright.config.*',
    '.eslintrc*', 'eslint.config.*', '.prettierrc*', '.npmrc', '.nvmrc', '.node-version',
    'Dockerfile*', 'docker-compose*', 'Makefile', '*.mk', '.env*', 'appsettings*.json',
    'web.config', 'app.config', 'azure-pipelines*.yml', '*/.github/*',
    # Database schema and migrations.
    '*.sql', '*.prisma', '*/migrations/*', '*/migration/*',
    # Shared code and libraries.
    '*/shared/*', '*/common/*', '*/lib/*', '*/libs/*', '*/packages/*', '*/vendor/*'
)

$defaultAreaDepth = 3

$checksKeys = @('Typecheck', 'Checks', 'Patterns', 'AreaDepth', 'Areas', 'ReviewSkipLines')
$script:reviewSkipLines = $null
$tierNames  = @('style', 'logic', 'shared')

function ConvertTo-OneLine {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $t = ($Text -replace '\s+', ' ').Trim()
    if ($t.Length -gt 300) { $t = $t.Substring(0, 300) + '...' }
    $t
}

function New-TierResult {
    param(
        [Parameter(Mandatory)][string]$Tier,
        [string]$MergeBase = '',
        $Files = @(),
        $DecidedBy = @(),
        $Areas = @(),
        [bool]$RunEverything = $true,
        $Run = @(),
        $Skipped = @(),
        [string]$Problem = '',
        [Parameter(Mandatory)][string]$Say
    )
    [pscustomobject]@{
        tier          = $Tier
        base          = $Base
        mergeBase     = $MergeBase
        files         = @($Files)
        decidedBy     = @($DecidedBy)
        areas         = @($Areas)
        checksFile    = $ChecksPath
        runEverything = $RunEverything
        run           = @($Run)
        skipped       = @($Skipped)
        problem       = $Problem
        reviewSkipLines = $script:reviewSkipLines
        line          = "$Tier - $Say"
    }
}

function Exit-Tier {
    param([Parameter(Mandatory)]$Result)
    Write-Host $Result.line
    $Result
    $code = switch ($Result.tier) {
        'empty'      { 1 }
        'unreadable' { 2 }
        default      { 0 }
    }
    exit $code
}

function Exit-Unreadable {
    param([Parameter(Mandatory)][string]$Why, [string]$MergeBase = '')
    Exit-Tier (New-TierResult -Tier 'unreadable' -MergeBase $MergeBase -Problem $Why -Say (
        "$Why Run every check the brief and the project's rules ask for."))
}

# One git call in the repository, with its exit code. Output is decoded as UTF-8 for the length of
# the call, so a path outside ASCII arrives as git wrote it.
function Invoke-Git {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string[]]$Arguments)
    $saved = $null
    try { $saved = [Console]::OutputEncoding; [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 }
    catch { $saved = $null }
    try {
        $out  = & git -C $Root @Arguments 2>$null
        $code = $LASTEXITCODE
    } finally {
        if ($null -ne $saved) { try { [Console]::OutputEncoding = $saved } catch { } }
        $global:LASTEXITCODE = 0
    }
    [pscustomobject]@{ ok = ($code -eq 0); code = $code; lines = @($out | ForEach-Object { "$_" }) }
}

# A NUL-separated git answer, as paths. PowerShell hands native output over line by line, so the
# lines are joined back before the split - a name holding a line break is the only casualty, and
# it is still counted, under its own tier.
function ConvertFrom-NulList {
    param([string[]]$Lines)
    $joined = $Lines -join "`n"
    @($joined -split "`0" | Where-Object { $_ -ne '' })
}

function Test-PatternMatch {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Pattern)
    if ($Pattern.Contains('/')) {
        return ($Path -like $Pattern) -or ("/$Path" -like $Pattern)
    }
    $leaf = ($Path -split '/')[-1]
    $leaf -like $Pattern
}

function Find-Pattern {
    param([Parameter(Mandatory)][string]$Path, [string[]]$Patterns)
    foreach ($p in $Patterns) { if (Test-PatternMatch -Path $Path -Pattern $p) { return $p } }
    $null
}

# A value read out of the checks file as a list of non-empty strings, or $null where it is not one.
function ConvertTo-StringList {
    param($Value)
    if ($null -eq $Value) { return $null }
    $items = if ($Value -is [string]) { @($Value) } elseif ($Value -is [array]) { @($Value) } else { return $null }
    foreach ($i in $items) {
        if ($i -isnot [string] -or [string]::IsNullOrWhiteSpace($i)) { return $null }
    }
    , [string[]]$items
}

# The checks file, read and checked against the closed list in the header. Returns the settings,
# or a string naming what is wrong with it.
function Read-ChecksFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return "The checks file $Path was named and is not there."
    }
    try { $data = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop }
    catch { return "The checks file $Path could not be read: $(ConvertTo-OneLine $_.Exception.Message)" }

    foreach ($k in $data.Keys) {
        if ($checksKeys -notcontains $k) {
            return ("The checks file $Path holds the key '$k', which is not one of " +
                    "$($checksKeys -join ', ').")
        }
    }

    if (-not $data.ContainsKey('Typecheck') -or $data.Typecheck -isnot [string] -or
        [string]::IsNullOrWhiteSpace($data.Typecheck)) {
        return "The checks file $Path names no Typecheck command, and the typecheck runs at every tier."
    }
    if ($data.Typecheck.Contains('{area}')) {
        return "The checks file $Path uses {area} in Typecheck; it means something only in Checks.logic."
    }

    if (-not $data.ContainsKey('Checks') -or $data.Checks -isnot [hashtable]) {
        return "The checks file $Path has no Checks table naming the commands for style, logic and shared."
    }
    $checks = @{}
    foreach ($k in $data.Checks.Keys) {
        if ($tierNames -notcontains $k) {
            return "The checks file $Path names the tier '$k' under Checks, which is not style, logic or shared."
        }
    }
    foreach ($t in $tierNames) {
        if (-not $data.Checks.ContainsKey($t)) {
            return ("The checks file $Path names no $t entry under Checks. Write @() where that tier " +
                    'adds nothing beyond the typecheck, so an empty tier is a decision.')
        }
        $v = $data.Checks[$t]
        $list = if ($v -is [array] -and $v.Count -eq 0) { , [string[]]@() } else { ConvertTo-StringList $v }
        if ($null -eq $list) {
            return "The checks file $Path gives Checks.$t as something other than a command or a list of them."
        }
        if ($t -ne 'logic' -and @($list | Where-Object { $_.Contains('{area}') }).Count -gt 0) {
            return "The checks file $Path uses {area} in Checks.$t; it means something only in Checks.logic."
        }
        $checks[$t] = $list
    }

    $style  = $defaultStyle
    $shared = $defaultShared
    if ($data.ContainsKey('Patterns')) {
        if ($data.Patterns -isnot [hashtable]) {
            return "The checks file $Path gives Patterns as something other than a table."
        }
        foreach ($k in $data.Patterns.Keys) {
            if (@('style', 'shared') -notcontains $k) {
                return "The checks file $Path names '$k' under Patterns, which takes only style and shared."
            }
            $list = ConvertTo-StringList $data.Patterns[$k]
            if ($null -eq $list) {
                return "The checks file $Path gives Patterns.$k as something other than a list of patterns."
            }
            if (@($list | Where-Object { $_.Contains('\') }).Count -gt 0) {
                return ("The checks file $Path writes a pattern under Patterns.$k with a backslash; " +
                        'patterns match paths written with forward slashes, so write / instead.')
            }
            if ($k -eq 'style') { $style = $list } else { $shared = $list }
        }
    }

    $depth = $defaultAreaDepth
    if ($data.ContainsKey('AreaDepth')) {
        if ($data.AreaDepth -isnot [int] -or $data.AreaDepth -lt 1 -or $data.AreaDepth -gt 20) {
            return "The checks file $Path gives AreaDepth as something other than a whole number from 1 to 20."
        }
        $depth = $data.AreaDepth
    }

    $skipLines = $null
    if ($data.ContainsKey('ReviewSkipLines')) {
        if ($data.ReviewSkipLines -isnot [int] -or $data.ReviewSkipLines -lt 0 -or
            $data.ReviewSkipLines -gt 100000) {
            return ("The checks file $Path gives ReviewSkipLines as something other than a whole " +
                    'number from 0 to 100000.')
        }
        $skipLines = $data.ReviewSkipLines
    }

    $areas = [ordered]@{}
    if ($data.ContainsKey('Areas')) {
        if ($data.Areas -isnot [hashtable]) {
            return "The checks file $Path gives Areas as something other than a table."
        }
        foreach ($name in @($data.Areas.Keys | Sort-Object)) {
            $list = ConvertTo-StringList $data.Areas[$name]
            if ($null -eq $list -or [string]::IsNullOrWhiteSpace("$name")) {
                return "The checks file $Path gives the area '$name' as something other than a list of patterns."
            }
            if (@($list | Where-Object { $_.Contains('\') }).Count -gt 0) {
                return ("The checks file $Path writes a pattern for the area '$name' with a backslash; " +
                        'patterns match paths written with forward slashes, so write / instead.')
            }
            $areas["$name"] = $list
        }
    }

    [pscustomobject]@{
        typecheck = $data.Typecheck
        checks    = $checks
        style     = $style
        shared    = $shared
        depth     = $depth
        areas     = $areas
        skipLines = $skipLines
    }
}

function Get-Area {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Settings)
    foreach ($name in $Settings.areas.Keys) {
        if (Find-Pattern -Path $Path -Patterns $Settings.areas[$name]) { return $name }
    }
    $segments = @($Path -split '/')
    if ($segments.Count -le 1) { return '(root)' }
    $take = [Math]::Min($segments.Count - 1, $Settings.depth)
    ($segments[0..($take - 1)]) -join '/'
}

try {
    if ([string]::IsNullOrWhiteSpace($Base)) {
        Exit-Unreadable 'No -Base was given, so there is nothing to measure the change against.'
    }
    $Base = $Base.Trim()

    $settings = $null
    if (-not [string]::IsNullOrWhiteSpace($ChecksPath)) {
        $read = Read-ChecksFile -Path $ChecksPath
        if ($read -is [string]) { Exit-Unreadable $read }
        $settings = $read
        $script:reviewSkipLines = $read.skipLines
    } else {
        $settings = [pscustomobject]@{
            typecheck = ''; checks = $null; style = $defaultStyle; shared = $defaultShared
            depth = $defaultAreaDepth; areas = [ordered]@{}
        }
    }

    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        Exit-Unreadable 'git is not installed here, so no diff can be read.'
    }
    if (-not (Test-Path -LiteralPath $RepoPath -PathType Container)) {
        Exit-Unreadable "$RepoPath is not a directory."
    }
    $top = Invoke-Git -Root $RepoPath -Arguments @('rev-parse', '--show-toplevel')
    if (-not $top.ok -or $top.lines.Count -eq 0 -or -not $top.lines[0].Trim()) {
        Exit-Unreadable "$RepoPath is not inside a git repository."
    }
    $root = $top.lines[0].Trim()

    $verify = Invoke-Git -Root $root -Arguments @('rev-parse', '--verify', '--quiet', "$Base^{commit}")
    if (-not $verify.ok) { Exit-Unreadable "The base $Base does not resolve to a commit in $root." }

    $headRef = 'HEAD'
    if (-not [string]::IsNullOrWhiteSpace($Head)) {
        $headRef = $Head.Trim()
        $hv = Invoke-Git -Root $root -Arguments @('rev-parse', '--verify', '--quiet', "$headRef^{commit}")
        if (-not $hv.ok) { Exit-Unreadable "The head $headRef does not resolve to a commit in $root." }
    }

    $mb = Invoke-Git -Root $root -Arguments @('merge-base', $Base, $headRef)
    if (-not $mb.ok -or $mb.lines.Count -eq 0 -or -not $mb.lines[0].Trim()) {
        Exit-Unreadable "$headRef in $root shares no history with $Base, so there is no merge base to diff from."
    }
    $mergeBase = $mb.lines[0].Trim()

    # With -Head the change is one commit range and nothing in the working copy; without it, the
    # working copy against the merge base, untracked files included.
    $diffArgs = @('diff', '--name-only', '--no-renames', '-z', $mergeBase)
    if ($headRef -ne 'HEAD') { $diffArgs += $headRef }
    $diff = Invoke-Git -Root $root -Arguments $diffArgs
    if (-not $diff.ok) {
        Exit-Unreadable "git diff against $mergeBase failed (exit $($diff.code))." -MergeBase $mergeBase
    }
    $untracked = [pscustomobject]@{ ok = $true; code = 0; lines = @() }
    if ($headRef -eq 'HEAD') {
        $untracked = Invoke-Git -Root $root -Arguments @('ls-files', '--others', '--exclude-standard', '-z')
    }
    if (-not $untracked.ok) {
        Exit-Unreadable "git could not list the untracked files (exit $($untracked.code))." -MergeBase $mergeBase
    }

    $seen  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $paths = [System.Collections.Generic.List[string]]::new()
    foreach ($p in @(ConvertFrom-NulList $diff.lines) + @(ConvertFrom-NulList $untracked.lines)) {
        if ($seen.Add($p)) { $paths.Add($p) }
    }

    if ($paths.Count -eq 0) {
        Exit-Tier (New-TierResult -Tier 'empty' -MergeBase $mergeBase -Say (
            "nothing has changed against $Base, so there is nothing to classify. Classify once the " +
            "change is made; until then run every check the brief and the project's rules ask for."))
    }

    $files = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $paths) {
        $shared = Find-Pattern -Path $p -Patterns $settings.shared
        if ($shared) {
            $files.Add([pscustomobject]@{ path = $p; tier = 'shared'; area = ''; why = "matches the shared pattern '$shared'" })
            continue
        }
        $style = Find-Pattern -Path $p -Patterns $settings.style
        if ($style) {
            $files.Add([pscustomobject]@{ path = $p; tier = 'style'; area = ''; why = "matches the style pattern '$style'" })
            continue
        }
        $area = Get-Area -Path $p -Settings $settings
        $files.Add([pscustomobject]@{ path = $p; tier = 'logic'; area = $area; why = "code in the area $area" })
    }

    $code  = @($files | Where-Object { $_.tier -eq 'logic' })
    $areas = @($code | ForEach-Object { $_.area } | Sort-Object -Unique)
    # The highest tier any one file reaches, and then code spread across areas lifts it to shared.
    $tier  = ($files | Sort-Object { $tierRank[$_.tier] } -Descending | Select-Object -First 1).tier
    $spread = $areas.Count -gt 1 -or $areas -contains '(root)'
    if ($spread) { $tier = 'shared' }

    $decided = [System.Collections.Generic.List[string]]::new()
    foreach ($f in $files) {
        if ($f.tier -eq $tier -or ($spread -and $f.tier -eq 'logic')) { $decided.Add($f.path) }
    }

    $why = switch ($tier) {
        'style'  { "all $($files.Count) changed file(s) are styling, markup or copy" }
        'logic'  { "code changed in one area, $($areas[0])" }
        default {
            $parts = @()
            $sharedFiles = @($files | Where-Object { $_.tier -eq 'shared' })
            if ($sharedFiles.Count -gt 0) {
                $parts += "$($sharedFiles.Count) file(s) in shared code, a manifest, configuration or schema"
            }
            if ($areas -contains '(root)') { $parts += 'code at the repository root, which no one area covers' }
            if ($areas.Count -gt 1) { $parts += "code spread across $($areas.Count) areas ($($areas -join ', '))" }
            $parts -join ' and '
        }
    }

    if ($null -eq $settings.checks) {
        Exit-Tier (New-TierResult -Tier $tier -MergeBase $mergeBase -Files $files -DecidedBy $decided `
            -Areas $areas -RunEverything $true -Say (
            "$why. This project has no checks file, so run every check the brief and the project's " +
            'rules ask for.'))
    }

    $run = [System.Collections.Generic.List[string]]::new()
    $run.Add($settings.typecheck)
    foreach ($c in $settings.checks[$tier]) {
        $cmd = if ($tier -eq 'logic') { $c.Replace('{area}', $areas[0]) } else { $c }
        if (-not $run.Contains($cmd)) { $run.Add($cmd) }
    }
    $skipped = [System.Collections.Generic.List[object]]::new()
    $skippedSeen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($t in $tierNames) {
        if ($t -eq $tier) { continue }
        foreach ($c in $settings.checks[$t]) {
            if ($run.Contains($c) -or $skippedSeen.Contains($c)) { continue }
            $null = $skippedSeen.Add($c)
            $skipped.Add([pscustomobject]@{
                command = $c
                reason  = "a $t-tier check, and this change is $tier"
            })
        }
    }

    Exit-Tier (New-TierResult -Tier $tier -MergeBase $mergeBase -Files $files -DecidedBy $decided `
        -Areas $areas -RunEverything $false -Run $run -Skipped $skipped -Say (
        "$why. Run: $($run -join '; ')."))
} catch {
    Exit-Unreadable "The classifier itself failed: $(ConvertTo-OneLine $_.Exception.Message)"
}
