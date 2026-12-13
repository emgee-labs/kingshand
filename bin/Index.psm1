#Requires -Version 7.0
Set-StrictMode -Version Latest

# The data index: one line per durable file kingshand holds, so a later session can find it.
#
# The failure this exists to prevent: a fully settled brand spec sat in data\ naming itself the
# input to the website brief, and the site shipped with none of it, because nothing made anyone
# read the file. The first fix attempted was a "settled decisions" category - and classifying a
# file as important at the moment it is written means guessing what some future task will need.
# That guess is wrong regularly and silently, which is the same failure in a different hat.
#
# So nothing here judges importance. EVERY durable file gets one line; the reader decides at read
# time, with the context to decide, which handful of files their own task actually touches.
#
# Entry format, one physical line however long, matching the registry's one-line rule:
#   - `data\emgee-brand.md` - settled brand: logo, favicon, tagline, palettes (added 2026-08-29)
#
# Paths are stored relative to the installation root, so a clone at a different path still
# resolves. The summary is capped: this is a table of contents, never content, and a cap is the
# only thing that keeps it one.
#
# The exclusions are mechanical and none is a judgement about worth. The test each one passes is
# DERIVATION: the file is produced from something else that is itself listed, so listing it would
# record the same fact twice. An index does not index itself; a rendered `*.html` surface is
# regenerated from state; a `read-first\` copy is the snapshot dispatch took of a file that already
# has its own entry at its own path; and `<name>.dispatch.md` beside `<name>.md` is what dispatch
# added to that brief, composed from the brief and from files listed at their own paths. An
# exclusion that cannot answer "derived from what?" is the
# rejected classification creeping back, and does not belong here.
#
# Anything else under data\ that no index lists is drift, and Get-IndexDrift counts it - "this file
# was never indexed" is detectable, where "somebody should have realised this mattered" never was.

# NOT -Force - a module never forces a nested import. The rule and the failure it prevents are in
# the `statute` skill's style rules; tests\Index.Tests.ps1 pins this edge.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')

$script:MaxSummary   = 160
# One entry line, in one place. Three functions match it and they must agree, because a reader that
# parses a line a writer never produces reports the file it names as drift.
$script:EntryPattern = '^-\s+`(?<path>[^`]+)`\s+-\s+(?<summary>.*)$'
$script:IndexHeader  = @(
    '# Index'
    ''
    'One line per durable file, so a later session can find it. A table of contents, never'
    'content: open the file itself for anything longer than its line. Paths are relative to the'
    'installation root, and an entry is exactly one line however long.'
)

function Get-DefaultIndexDataPath {
    Join-Path (Get-KingshandHome) 'data'
}

# The one place a caller's -DataPath becomes an absolute path, so every function below compares
# like with like. It resolves against POWERSHELL's location, not [System.IO.Path]::GetFullPath's,
# because those two disagree: GetFullPath uses the process working directory, which Set-Location
# does not move. A relative `data` then resolved somewhere nobody was looking, Get-ChildItem
# quietly found nothing there, and the drift count came back empty instead of wrong-looking.
#
# It does not require the directory to exist: an index can be written into a data directory that
# is about to be created.
#
# Exported, because anything outside this module that compares a path against what an index holds
# has to arrive at the same absolute root. A second copy of the rooting rule is a copy that drifts,
# and the two roots then differ only for a relative -DataPath - the case nothing routine exercises.
function Resolve-IndexDataPath {
    param([Parameter(Mandatory)][string]$DataPath)

    $p = ConvertTo-IndexNativeSeparator $DataPath.Trim()
    if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $PWD.ProviderPath $p }
    ConvertTo-NormalPath $p
}

# The separator an entry is STORED with is always `\`, on every system, so an index file reads the
# same wherever it was written and every index already on disk stays valid. That is the index's own
# format, not a path for the operating system: on macOS and Linux `\` is a legal file-name
# character rather than a separator, so a stored path is turned into this platform's separators
# before anything treats it as a path. On Windows both separators already work and nothing changes.
$script:StoredSeparator = '\'

function ConvertTo-IndexNativeSeparator {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Path)

    $Path.Replace($script:StoredSeparator, [System.IO.Path]::DirectorySeparatorChar)
}

# True when a relative path opens with the data directory's own leaf as its first segment.
function Test-IndexLeafPrefix {
    param([string]$Relative, [string]$Leaf)

    $cmp = Get-PathComparison
    $Relative.StartsWith($Leaf + [System.IO.Path]::DirectorySeparatorChar, $cmp) -or
        $Relative.StartsWith($Leaf + [System.IO.Path]::AltDirectorySeparatorChar, $cmp)
}

# What a project name may be, stated ONCE. It becomes a file name - data\index\<project>.md - so
# the index is where the constraint comes from, and every other place that has to agree with it
# calls in here rather than keeping a second copy of the pattern. The registry did keep no copy at
# all, which let `@acme/web` register and then fail every index write it was named in, each time
# after the brief or report was already on disk.
$script:ProjectNameClass   = 'A-Za-z0-9._-'
$script:ProjectNamePattern = "^[$script:ProjectNameClass]+$"
$script:ProjectNameRule    = "letters, digits, '.', '_' and '-'"

function Test-IndexProjectName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Project)

    [bool]($Project -match $script:ProjectNamePattern)
}

function Get-IndexProjectNameRule {
    $script:ProjectNameRule
}

# The name a caller could use instead, derived from the same character class the test above uses,
# so a refusal's suggested name cannot drift from what the index actually accepts. A second copy of
# the class in the registry would have gone on mangling `+` after the index started allowing it,
# and would have suggested a name the index still refused after any narrowing edit.
function ConvertTo-IndexProjectName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Project)

    $Project -replace "[^$script:ProjectNameClass]", '-'
}

# The root index holds kingshand's own operational files; a project's index holds that project's.
# The root is a file beside the directory rather than a reserved name inside it, so no project can
# ever collide with it.
function Get-IndexPath {
    [CmdletBinding()]
    param(
        [string]$Project,
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    if ([string]::IsNullOrWhiteSpace($Project)) { return (Join-Path $DataPath 'index.md') }
    if (-not (Test-IndexProjectName -Project $Project)) {
        throw ("Project name '$Project' is not slug-shaped, and it has to be: it becomes the file " +
               "name data\index\$Project.md. Allowed: $script:ProjectNameRule. Register the project " +
               "under a name of that shape - the registry refuses any other.")
    }
    Join-Path $DataPath 'index' "$Project.md"
}

# Every index that exists: the root one first, then one per project, in name order.
function Get-AllIndexPaths {
    [CmdletBinding()]
    param([string]$DataPath = (Get-DefaultIndexDataPath))

    $paths = [System.Collections.Generic.List[object]]::new()
    $root  = Join-Path $DataPath 'index.md'
    if (Test-Path -LiteralPath $root -PathType Leaf) { $paths.Add($root) }

    $dir = Join-Path $DataPath 'index'
    if (Test-Path -LiteralPath $dir -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File | Sort-Object Name)) {
            $paths.Add($f.FullName)
        }
    }
    # Returned whole under statute's collection-return rule, as every list function below is, so
    # a caller assigns it. An `@(...)` at the call site would wrap it a second time and `.Count`
    # would report 1 - which is how the first draft of Get-IndexDrift counted three files as one.
    return , $paths
}

# Whatever a caller had to hand - an absolute path, or one already relative - reduced to the single
# stored form. The data directory's own leaf is tolerated at the head so `data\x.md` and `x.md`
# both resolve, and a fixture whose data directory is not called `data` still works.
#
# BOTH branches resolve and then check containment, and they refuse the same input the same way.
# The relative branch used to strip leading dots instead, so `..\..\notes.md` came back as
# `data\notes.md` - a wrong answer returned without failing, for a file that was never the
# caller's subject, while the identical file named absolutely threw.
function ConvertTo-IndexRelativePath {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$DataPath
    )

    $leaf  = Split-Path $DataPath -Leaf
    $data  = Resolve-IndexDataPath -DataPath $DataPath
    $clean = ConvertTo-IndexNativeSeparator $Path.Trim()

    $full = if ([System.IO.Path]::IsPathRooted($clean)) {
        ConvertTo-NormalPath $clean
    } else {
        $rel = $clean.TrimStart([System.IO.Path]::DirectorySeparatorChar,
                                [System.IO.Path]::AltDirectorySeparatorChar)
        if (Test-IndexLeafPrefix -Relative $rel -Leaf $leaf) {
            $rel = $rel.Substring($leaf.Length + 1)
        }
        if (-not $rel.Trim()) { throw "An index entry needs a file path. '$Path' names no file under $DataPath." }
        ConvertTo-NormalPath ([System.IO.Path]::Combine($data, $rel))
    }

    if (-not (Test-PathWithin -Path $full -Root $data -ExcludeRoot)) {
        throw "Only files under $DataPath can be indexed. $Path is outside it."
    }
    $inside = [System.IO.Path]::GetRelativePath($data, $full)
    $leaf + $script:StoredSeparator +
        $inside.Replace([System.IO.Path]::DirectorySeparatorChar, $script:StoredSeparator[0])
}

function ConvertFrom-IndexRelativePath {
    param(
        [Parameter(Mandatory)][string]$Relative,
        [Parameter(Mandatory)][string]$DataPath
    )
    $leaf  = Split-Path $DataPath -Leaf
    $clean = ConvertTo-IndexNativeSeparator $Relative.Trim()
    if (Test-IndexLeafPrefix -Relative $clean -Leaf $leaf) {
        $clean = $clean.Substring($leaf.Length + 1)
    }
    Join-Path $DataPath $clean
}

# A table of contents cannot hold a paragraph. Whitespace collapses to one line, and anything over
# the cap is refused rather than truncated, because a silently cut summary is a summary that lies.
function ConvertTo-IndexSummary {
    param([Parameter(Mandatory)][string]$Summary)

    $one = ($Summary -replace '\s+', ' ').Trim()
    if (-not $one) { throw 'An index entry needs a summary saying what the file is, in one line.' }
    if ($one.Length -gt $script:MaxSummary) {
        throw "That summary is $($one.Length) characters and the index allows $($script:MaxSummary). The index is a table of contents, never content - say what the file is in one line and put the rest in the file."
    }
    $one
}

function Read-IndexFile {
    param(
        [Parameter(Mandatory)][string]$IndexPath,
        [Parameter(Mandatory)][string]$DataPath
    )

    $entries = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $IndexPath -PathType Leaf)) { return , $entries }

    $project = ''
    if ((Split-Path $IndexPath -Leaf) -ne 'index.md') {
        $project = [System.IO.Path]::GetFileNameWithoutExtension($IndexPath)
    }

    foreach ($line in @(Get-Content -LiteralPath $IndexPath)) {
        $m = [regex]::Match($line, $script:EntryPattern)
        if (-not $m.Success) { continue }

        $summary = $m.Groups['summary'].Value.Trim()
        $added   = ''
        $am = [regex]::Match($summary, '\s*\(added\s+(?<d>\d{4}-\d{2}-\d{2})\)$')
        if ($am.Success) {
            $added   = $am.Groups['d'].Value
            $summary = $summary.Substring(0, $am.Index).Trim()
        }

        # A hand-edited line naming somewhere outside data\ is one bad line, not a broken index.
        # Skipping it leaves every other entry readable, where throwing would cost the digest its
        # whole INDEX section over a line nobody can act on from the error anyway.
        $relative = $null
        try { $relative = ConvertTo-IndexRelativePath -Path $m.Groups['path'].Value -DataPath $DataPath }
        catch { $relative = $null }
        if (-not $relative) { continue }
        $full = ConvertFrom-IndexRelativePath -Relative $relative -DataPath $DataPath

        $entries.Add(@{
            project  = $project
            path     = $relative
            fullPath = $full
            summary  = $summary
            added    = $added
            exists   = [bool](Test-Path -LiteralPath $full -PathType Leaf)
        })
    }

    return , $entries
}

# One index read, or every index at once when no project is named and -All is passed.
function Get-IndexEntries {
    [CmdletBinding()]
    param(
        [string]$Project,
        [switch]$All,
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    if ($All) {
        $entries = [System.Collections.Generic.List[object]]::new()
        foreach ($p in (Get-AllIndexPaths -DataPath $DataPath)) {
            foreach ($e in (Read-IndexFile -IndexPath $p -DataPath $DataPath)) { $entries.Add($e) }
        }
        return , $entries
    }

    Read-IndexFile -IndexPath (Get-IndexPath -Project $Project -DataPath $DataPath) -DataPath $DataPath
}

# Records one file. An existing entry for the same path is rewritten in place and keeps the date it
# first entered the index, so re-indexing a file that changed does not make it look new.
function Add-IndexEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Summary,
        [string]$Project,
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    $relative  = ConvertTo-IndexRelativePath -Path $Path -DataPath $DataPath
    $one       = ConvertTo-IndexSummary -Summary $Summary
    $indexPath = Get-IndexPath -Project $Project -DataPath $DataPath

    $dir = Split-Path -Parent $indexPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }

    $lines = if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
        @(Get-Content -LiteralPath $indexPath)
    } else {
        @($script:IndexHeader)
    }

    $added   = Get-Date -Format 'yyyy-MM-dd'
    $replace = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], $script:EntryPattern)
        if (-not $m.Success) { continue }
        $existing = $null
        try { $existing = ConvertTo-IndexRelativePath -Path $m.Groups['path'].Value -DataPath $DataPath }
        catch { $existing = $null }
        if (-not $existing -or -not $existing.Equals($relative, (Get-PathComparison))) { continue }
        $replace = $i
        $am = [regex]::Match($m.Groups['summary'].Value, '\(added\s+(?<d>\d{4}-\d{2}-\d{2})\)\s*$')
        if ($am.Success) { $added = $am.Groups['d'].Value }
        break
    }

    $entryLine = "- ``$relative`` - $one (added $added)"

    if ($replace -ge 0) {
        $lines[$replace] = $entryLine
        Set-Content -Path $indexPath -Encoding utf8 -Value $lines
    } elseif (Test-Path -LiteralPath $indexPath -PathType Leaf) {
        # An index whose last line is unterminated would take this entry onto the end of it, and
        # the reader's regex still matches that joined line as the FIRST entry with the second
        # swallowed into its summary - so the file just added silently becomes drift again, which
        # is the failure this module exists to prevent. Module-written indexes always end in a
        # newline; a hand-edited one need not.
        $existingText = Get-Content -LiteralPath $indexPath -Raw
        if ($existingText -and -not $existingText.EndsWith("`n")) {
            Add-Content -Path $indexPath -Encoding utf8 -Value ''
        }
        Add-Content -Path $indexPath -Encoding utf8 -Value $entryLine
    } else {
        Set-Content -Path $indexPath -Encoding utf8 -Value (@($lines) + @('', $entryLine))
    }

    @{
        project   = if ([string]::IsNullOrWhiteSpace($Project)) { '' } else { $Project }
        indexPath = $indexPath
        path      = $relative
        fullPath  = ConvertFrom-IndexRelativePath -Relative $relative -DataPath $DataPath
        summary   = $one
        added     = $added
    }
}

# Drops a file's line. Without it the drift count could only ever move in one direction: a file
# nothing lists is fixed by indexing it, but an entry whose file is gone had no remover at all, so
# the digest's STALE count sat above zero forever - and a count nothing can clear is a count nobody
# reads, which is the argument this whole module rests on. `/survey file` writes a dated artefact
# that is meant to be deleted, and every deletion used to cost one permanent line of noise.
#
# -Path drops one file's line; -Missing prunes every entry whose file is gone, which is the STALE
# count itself. Naming a path whose file is still on disk is refused without -Force, because that
# trades one half of the drift count for the other: the file stays there and reads as unindexed
# from the next session on.
#
# SCOPE, the same for both: no -Project touches the root index only, -Project touches that project's
# index only, and -All touches every index - the one way to reach them all, asked for by name. A
# call that names no single scope - -Project with -All, or -Project passed empty - is refused before
# anything is read. A removal with no -Project once meant "every index", and a cleanup of one
# duplicate root line took that file's line out of all 18 project indexes, which were restored by
# hand without their dates or summaries.
#
# A named path missing from the one index in scope while another index lists it is refused too,
# naming the indexes that do: an empty `removed` there would read exactly like a clean index, which
# is how a project entry dropped without its -Project once left the stale count where it was. So an
# empty `removed` means one thing: no index lists that path.
function Remove-IndexEntry {
    [CmdletBinding(DefaultParameterSetName = 'ByPath')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ByPath')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Missing')][switch]$Missing,
        [switch]$All,
        [string]$Project,
        [switch]$Force,
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    $projectNamed = $PSBoundParameters.ContainsKey('Project')
    if ($projectNamed -and [string]::IsNullOrWhiteSpace($Project)) {
        throw ("-Project was passed empty, so this removal names no index: leave -Project off for " +
               "the root index, name the project for its index, or pass -All for every index. " +
               "Nothing was removed.")
    }
    if ($projectNamed -and $All) {
        throw ("-Project and -All name two different scopes - project '$Project''s index, and every " +
               "index - so this removal cannot tell which one is meant. Pass one of them. Nothing " +
               "was removed.")
    }

    $byPath = $PSCmdlet.ParameterSetName -eq 'ByPath'
    $wanted = $null
    if ($byPath) {
        $wanted = ConvertTo-IndexRelativePath -Path $Path -DataPath $DataPath
        if (-not $Force) {
            $full = ConvertFrom-IndexRelativePath -Relative $wanted -DataPath $DataPath
            if (Test-Path -LiteralPath $full -PathType Leaf) {
                throw ("$wanted is still on disk, so dropping its line would only trade one half of " +
                       "the drift count for the other - the file would read as unindexed from the " +
                       "next session on. Drop the entry once the file is gone, or pass -Force when " +
                       "unlisting a file that is still there is what you mean.")
            }
        }
    }

    # Assigned inside each branch rather than from the `if`, which would unroll the list.
    if ($All) {
        $targets = Get-AllIndexPaths -DataPath $DataPath
    } else {
        $targets = @(Get-IndexPath -Project $Project -DataPath $DataPath)
    }

    # Read before anything is written, so a refusal leaves every index as it was.
    if ($byPath -and -not $All) {
        $cmp     = Get-PathComparison
        $inScope = @((Read-IndexFile -IndexPath $targets[0] -DataPath $DataPath) |
                     Where-Object { $_.path.Equals($wanted, $cmp) })
        if ($inScope.Count -eq 0) {
            $elsewhere = @((Get-AllIndexPaths -DataPath $DataPath) | Where-Object {
                @((Read-IndexFile -IndexPath $_ -DataPath $DataPath) |
                  Where-Object { $_.path.Equals($wanted, $cmp) }).Count -gt 0
            })
            if ($elsewhere.Count) {
                $scope = if ($projectNamed) { "project '$Project''s index" } else { 'the root index' }
                throw ("$wanted is not in $scope, but $($elsewhere -join ', ') lists it. Name that " +
                       "index's project with -Project, or pass -All to drop it from every index. " +
                       "Nothing was removed.")
            }
        }
    }

    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($indexPath in $targets) {
        if (-not (Test-Path -LiteralPath $indexPath -PathType Leaf)) { continue }

        $keep = [System.Collections.Generic.List[string]]::new()
        $hit  = $false
        foreach ($line in @(Get-Content -LiteralPath $indexPath)) {
            $existing = $null
            $m = [regex]::Match($line, $script:EntryPattern)
            if ($m.Success) {
                try { $existing = ConvertTo-IndexRelativePath -Path $m.Groups['path'].Value -DataPath $DataPath }
                catch { $existing = $null }
            }
            if ($existing) {
                $drop = if ($byPath) { $existing.Equals($wanted, (Get-PathComparison)) } else {
                    -not (Test-Path -PathType Leaf -LiteralPath `
                            (ConvertFrom-IndexRelativePath -Relative $existing -DataPath $DataPath))
                }
                if ($drop) {
                    $removed.Add($existing)
                    $hit = $true
                    continue
                }
            }
            $keep.Add($line)
        }

        if ($hit) { Set-Content -Path $indexPath -Encoding utf8 -Value $keep.ToArray() }
    }

    @{
        indexes = @($targets)
        removed = @($removed.ToArray())
    }
}

# Writing and indexing in ONE call, so the two cannot come apart. A rule that says "remember to
# index it afterwards" is the rule that was forgotten last time; this leaves nothing to remember.
function Write-DataFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Summary,
        [string]$Project,
        [string]$DataPath = (Get-DefaultIndexDataPath)
    )

    # EVERYTHING the index could refuse is checked before a byte is written, the project name
    # included. The summary was validated here and the name was not, so a name the index rejects got
    # as far as Set-Content and then threw from Add-IndexEntry - leaving a durable file on disk that
    # no index lists, which is the write-and-index-come-apart failure this function exists to
    # prevent, arrived at through the function itself.
    $one       = ConvertTo-IndexSummary -Summary $Summary
    $rel       = ConvertTo-IndexRelativePath -Path $Path -DataPath $DataPath
    $full      = ConvertFrom-IndexRelativePath -Relative $rel -DataPath $DataPath
    $null      = Get-IndexPath -Project $Project -DataPath $DataPath

    $dir = Split-Path -Parent $full
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    Set-Content -Path $full -Value $Content -Encoding utf8

    Add-IndexEntry -Path $full -Summary $one -Project $Project -DataPath $DataPath
}

# Whether a file is a dispatch's staged copy: a file whose own directory is named `read-first`. The
# rule is stated here once because two readers depend on it agreeing - the drift count below leaves
# these files out, and bin\DataTidy.psm1 is the one thing allowed to delete any of them.
function Test-IndexStagedCopy {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    (Split-Path (Split-Path -Parent $Path) -Leaf) -eq 'read-first'
}

# Every durable file under data\, minus the mechanical exclusions at the top of this file. None is
# a judgement about a file's worth: each names a file derived from one the index already covers.
function Get-IndexableFiles {
    [CmdletBinding()]
    param([string]$DataPath = (Get-DefaultIndexDataPath))

    $out = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $DataPath -PathType Container)) { return , $out }

    # Normalised the way ConvertTo-IndexRelativePath normalises, because the two are compared
    # against each other. Get-ChildItem always reports an absolute FullName, so a relative
    # -DataPath left the two exclusions below unable to match anything and every index file came
    # back as drift.
    $DataPath = Resolve-IndexDataPath -DataPath $DataPath
    $indexDir = Join-Path $DataPath 'index'
    $rootIdx  = Join-Path $DataPath 'index.md'

    $files = foreach ($f in @(Get-ChildItem -LiteralPath $DataPath -File -Recurse -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -eq '.html') { continue }
        if (Test-SamePath $f.FullName $rootIdx) { continue }
        if (Test-PathWithin -Path $f.FullName -Root $indexDir -ExcludeRoot) { continue }
        if (Test-IndexStagedCopy -Path $f.FullName) { continue }
        # Only beside the brief it was derived from: a `.dispatch.md` with no `<name>.md` next to
        # it is not dispatch's file and is drift like any other.
        if ($f.Name.EndsWith('.dispatch.md', [System.StringComparison]::OrdinalIgnoreCase) -and
            (Test-Path -LiteralPath (Join-Path $f.DirectoryName (
                $f.Name.Substring(0, $f.Name.Length - '.dispatch.md'.Length) + '.md')) -PathType Leaf)) {
            continue
        }
        $f.FullName
    }

    foreach ($f in @(@($files) | Sort-Object)) { $out.Add($f) }
    return , $out
}

# What the index covers and what it has lost track of. The count is the point: a file in data\ that
# no index lists is drift, and drift that nothing reports is how the last one went unread.
function Get-IndexDrift {
    [CmdletBinding()]
    param([string]$DataPath = (Get-DefaultIndexDataPath))

    $indexes = Get-AllIndexPaths -DataPath $DataPath
    $entries = Get-IndexEntries -All -DataPath $DataPath

    $listed = [System.Collections.Generic.HashSet[string]]::new((Get-PathComparer))
    foreach ($e in $entries) { $null = $listed.Add($e.path) }

    $unindexed = [System.Collections.Generic.List[string]]::new()
    foreach ($full in (Get-IndexableFiles -DataPath $DataPath)) {
        $rel = ConvertTo-IndexRelativePath -Path $full -DataPath $DataPath
        if (-not $listed.Contains($rel)) { $unindexed.Add($rel) }
    }

    # An entry whose file is gone is the other half of the same drift, and it is not the same fact.
    $missing = @(@($entries | Where-Object { -not $_.exists }) | ForEach-Object { $_.path })

    @{
        indexes   = @($indexes)
        indexed   = $listed.Count
        unindexed = @($unindexed.ToArray())
        missing   = @($missing)
    }
}

Export-ModuleMember -Function Get-IndexPath, Get-AllIndexPaths, Get-IndexEntries, Add-IndexEntry,
                              Remove-IndexEntry, Write-DataFile, Get-IndexableFiles, Get-IndexDrift,
                              Test-IndexStagedCopy,
                              Get-DefaultIndexDataPath, Resolve-IndexDataPath, Test-IndexProjectName,
                              Get-IndexProjectNameRule, ConvertTo-IndexProjectName
