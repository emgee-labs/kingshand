# The data index is what makes a file written in one session reachable from a brief written in the
# next. A settled brand spec sat in data\ while the site it described shipped with none of it,
# because nothing listed the file and nothing noticed that nothing did.
#
# So the two behaviours that carry the whole design are pinned hardest here: writing a file and
# indexing it must be ONE call, and a file no index lists must be counted as drift. Everything else
# - the one-line cap, the per-project scope, the four exclusions - exists to keep those two
# honest. The exclusions are an index file, a rendered `*.html` surface, a `read-first\` copy and
# a dispatch file beside its brief, and each passes the same test: it is derived from a file the
# index already lists, so an entry
# would record one fact twice. An exclusion that cannot say what it is derived from does not
# belong, whatever the count.
#
# Every case runs against its own throwaway data directory under TestDrive. The live
# $env:KINGSHAND_HOME\data\ is never read and never written by this suite.

BeforeAll {
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Index.psm1') -Force
    # Without -Force, so Index keeps the copy it holds; loaded here so a case can fake the platform.
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Paths.psm1')

    function New-DataFixture {
        param([Parameter(Mandatory)][string]$Name)
        $data = Join-Path $TestDrive "$Name\data"
        New-Item -ItemType Directory -Force -Path $data | Out-Null
        $data
    }

    function New-DataFile {
        param(
            [Parameter(Mandatory)][string]$DataPath,
            [Parameter(Mandatory)][string]$Relative,
            [string]$Content = 'x'
        )
        $full = Join-Path $DataPath $Relative
        $dir  = Split-Path -Parent $full
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        Set-Content -Path $full -Value $Content -Encoding utf8
        $full
    }
}

Describe 'an entry says where a file is and what it is, in one line' {
    BeforeAll {
        $script:Data = New-DataFixture 'entry'
        $script:File = New-DataFile -DataPath $script:Data -Relative 'emgee-brand.md'
        $script:Entry = Add-IndexEntry -Path $script:File -Summary 'settled brand: logo, favicon, tagline, palettes' `
            -Project 'emgeelabs-site' -DataPath $script:Data
    }

    It 'writes the project index under data\index\, named for the project' {
        $script:Entry.indexPath | Should -Be (Join-Path $script:Data 'index\emgeelabs-site.md')
        Test-Path -LiteralPath $script:Entry.indexPath | Should -BeTrue
    }

    It 'records the path relative to the installation root, so a clone elsewhere still resolves' {
        $script:Entry.path | Should -Be 'data\emgee-brand.md'
        (Get-Content -LiteralPath $script:Entry.indexPath -Raw).Contains('- `data\emgee-brand.md` - settled brand: logo, favicon, tagline, palettes (added') |
            Should -BeTrue -Because 'path, one line of what it is, and the date is the whole entry'
    }

    It 'reads back with the path resolved to a file that exists' {
        $entries = Get-IndexEntries -Project 'emgeelabs-site' -DataPath $script:Data
        $entries.Count      | Should -Be 1
        $entries[0].fullPath | Should -Be $script:File
        $entries[0].exists   | Should -BeTrue
        $entries[0].summary  | Should -Be 'settled brand: logo, favicon, tagline, palettes'
        $entries[0].added    | Should -Match '^\d{4}-\d{2}-\d{2}$'
    }

    It 'takes an already-relative path and stores it identically' {
        $data = New-DataFixture 'relative'
        New-DataFile -DataPath $data -Relative 'notes.md' | Out-Null
        (Add-IndexEntry -Path 'data\notes.md' -Summary 'a note' -DataPath $data).path |
            Should -Be 'data\notes.md' -Because 'an absolute and a relative path must not produce two entries for one file'
    }

    It 'collapses a summary written across lines into the one line an index allows' {
        $data = New-DataFixture 'collapse'
        New-DataFile -DataPath $data -Relative 'x.md' | Out-Null
        (Add-IndexEntry -Path 'data\x.md' -Summary "what it   is`nand more of it" -DataPath $data).summary |
            Should -Be 'what it is and more of it'
    }

    It 'refuses a summary long enough to be content rather than a table of contents' {
        $data = New-DataFixture 'too-long'
        New-DataFile -DataPath $data -Relative 'x.md' | Out-Null
        { Add-IndexEntry -Path 'data\x.md' -Summary ('x' * 161) -DataPath $data } |
            Should -Throw -ExpectedMessage '*table of contents, never content*' `
            -Because 'truncating it silently would be a summary that lies'
    }

    It 'refuses a file outside data\, which is not kingshand''s to index' {
        $data = New-DataFixture 'outside'
        { Add-IndexEntry -Path (Join-Path $TestDrive 'elsewhere.md') -Summary 'not ours' -DataPath $data } |
            Should -Throw -ExpectedMessage '*outside it*'
    }

    # The relative branch used to strip leading dots, so this came back as data\notes.md: an entry
    # for a file that was never the caller's subject, written into the index with no error, while
    # the identical file named absolutely threw. Both branches now refuse the same input.
    It 'refuses a relative path that climbs out of data\ rather than rewriting it' {
        $data = New-DataFixture 'escape'
        { Add-IndexEntry -Path '..\..\notes.md' -Summary 'not ours' -DataPath $data } |
            Should -Throw -ExpectedMessage '*outside it*'
        Test-Path -LiteralPath (Join-Path $data 'index.md') |
            Should -BeFalse -Because 'a refused entry must leave no line behind'
    }

    It 'still resolves a relative path that stays inside data\' {
        $data = New-DataFixture 'inside-relative'
        New-DataFile -DataPath $data -Relative 'sub\deep.md' | Out-Null
        (Add-IndexEntry -Path '.\sub\deep.md' -Summary 'a nested note' -DataPath $data).path |
            Should -Be 'data\sub\deep.md'
    }

    # A hand-edited line naming somewhere outside data\ is one bad line, not a broken index: the
    # digest reads drift through here and would otherwise lose its whole INDEX section to it.
    It 'skips an unreadable line rather than failing the whole index' {
        $data = New-DataFixture 'bad-line'
        New-DataFile -DataPath $data -Relative 'good.md' | Out-Null
        Add-IndexEntry -Path 'data\good.md' -Summary 'a good one' -DataPath $data | Out-Null
        Add-Content -LiteralPath (Join-Path $data 'index.md') -Value '- `..\..\escape.md` - hand-edited'

        $entries = Get-IndexEntries -DataPath $data
        $entries.Count   | Should -Be 1
        $entries[0].path | Should -Be 'data\good.md'
        { Get-IndexDrift -DataPath $data } | Should -Not -Throw
    }

    It 'indexes a new file into an index that already holds an unreadable line' {
        $data = New-DataFixture 'bad-line-write'
        New-DataFile -DataPath $data -Relative 'next.md' | Out-Null
        Set-Content -LiteralPath (Join-Path $data 'index.md') -Encoding utf8 -Value @(
            '# Index'
            ''
            '- `..\..\escape.md` - hand-edited'
        )

        { Add-IndexEntry -Path 'data\next.md' -Summary 'the next one' -DataPath $data } | Should -Not -Throw
        (Get-IndexEntries -DataPath $data).path | Should -Be 'data\next.md'
    }

    It 'refuses a project name that is not slug-shaped' {
        $data = New-DataFixture 'bad-project'
        { Get-IndexPath -Project '..\..\escape' -DataPath $data } |
            Should -Throw -ExpectedMessage '*slug-shaped*' -Because 'the index file name comes straight from it'
    }
}

Describe 're-indexing a file rewrites its line rather than adding a second one' {
    BeforeAll {
        $script:Data = New-DataFixture 'reindex'
        New-DataFile -DataPath $script:Data -Relative 'spec.md' | Out-Null
        $indexDir = Join-Path $script:Data 'index'
        New-Item -ItemType Directory -Force -Path $indexDir | Out-Null
        Set-Content -Path (Join-Path $indexDir 'acme.md') -Encoding utf8 -Value @(
            '# Index'
            ''
            '- `data\spec.md` - the first summary (added 2026-01-01)'
        )
        $script:Again = Add-IndexEntry -Path 'data\spec.md' -Summary 'the corrected summary' `
            -Project 'acme' -DataPath $script:Data
    }

    It 'leaves exactly one entry for that file' {
        (Get-IndexEntries -Project 'acme' -DataPath $script:Data).Count | Should -Be 1
    }

    It 'keeps the date it first entered the index' {
        $script:Again.added | Should -Be '2026-01-01' -Because 'a re-index is not a new file'
    }

    It 'carries the corrected summary' {
        # The list comes back whole, so [0] is the entry - never a key lookup on a lone hashtable,
        # which quietly returns $null.
        (Get-IndexEntries -Project 'acme' -DataPath $script:Data)[0].summary | Should -Be 'the corrected summary'
    }

    # A hand-edited index whose last line has no terminator took the appended entry onto the end of
    # it. The reader's regex still matched that joined line as the FIRST entry, with the second
    # swallowed into its summary - so the file just indexed silently became drift again, which is
    # the one failure this module exists to prevent.
    It 'appends to an index whose last line has no newline without joining the two' {
        $data = New-DataFixture 'unterminated'
        New-DataFile -DataPath $data -Relative 'a.md' | Out-Null
        New-DataFile -DataPath $data -Relative 'b.md' | Out-Null
        $index = Join-Path $data 'index\acme.md'
        New-Item -ItemType Directory -Force -Path (Split-Path $index -Parent) | Out-Null
        [IO.File]::WriteAllText($index, "# Index`n`n- ``data\a.md`` - the brand (added 2026-08-29)")

        Add-IndexEntry -Path 'data\b.md' -Summary 'the report' -Project 'acme' -DataPath $data | Out-Null

        $entries = Get-IndexEntries -Project 'acme' -DataPath $data
        @($entries | ForEach-Object { $_.path }) | Should -Be @('data\a.md', 'data\b.md')
        @($entries | Where-Object { $_.path -eq 'data\a.md' })[0].summary |
            Should -Be 'the brand' -Because 'the first entry must not swallow the second as its summary'
        @(Get-IndexDrift -DataPath $data).unindexed |
            Should -BeNullOrEmpty -Because 'a file that was just indexed must not still read as drift'
    }
}

Describe 'writing a file and indexing it are one call' {
    # The rule that says "remember to add it afterwards" is the rule that was forgotten, so the
    # write and the index are not allowed to be two things a caller can do one of.
    BeforeAll { $script:Data = New-DataFixture 'write-data-file' }

    It 'writes the content and records the entry together' {
        $r = Write-DataFile -Path 'data\emgee-brand.md' -Content "# Brand`nteal" `
            -Summary 'settled brand' -Project 'emgeelabs-site' -DataPath $script:Data
        (Get-Content -LiteralPath $r.fullPath -Raw).Contains('teal') | Should -BeTrue
        (Get-IndexEntries -Project 'emgeelabs-site' -DataPath $script:Data).Count | Should -Be 1
    }

    It 'creates the directories the path needs' {
        $r = Write-DataFile -Path 'data\T-1001\brief.md' -Content '# brief' -Summary 'the brief for T-1001' `
            -Project 'acme' -DataPath $script:Data
        Test-Path -LiteralPath $r.fullPath | Should -BeTrue
    }

    # The summary was validated before the write and the project name was not, so a name the index
    # rejects got as far as Set-Content and threw from the indexing half - leaving a durable file
    # that nothing lists, reached through the one call that exists to make that impossible.
    It 'leaves no file behind when the project name is one the index would refuse' {
        $data = New-DataFixture 'bad-project-write'
        { Write-DataFile -Path 'data\x.md' -Content 'c' -Summary 's' -Project 'acme/web' -DataPath $data } |
            Should -Throw -ExpectedMessage '*slug-shaped*'
        Test-Path -LiteralPath (Join-Path $data 'x.md') |
            Should -BeFalse -Because 'a write that cannot be indexed must not leave the file behind'
        @(Get-IndexDrift -DataPath $data).unindexed.Count | Should -Be 0
    }

    It 'leaves no file behind when the summary is one the index would refuse' {
        { Write-DataFile -Path 'data\rejected.md' -Content 'body' -Summary ('x' * 200) -DataPath $script:Data } |
            Should -Throw
        Test-Path -LiteralPath (Join-Path $script:Data 'rejected.md') |
            Should -BeFalse -Because 'a file on disk that nothing lists is the failure this module exists to prevent'
    }
}

Describe 'the index is scoped per project, with kingshand''s own files at the root' {
    BeforeAll {
        $script:Data = New-DataFixture 'scope'
        New-DataFile -DataPath $script:Data -Relative 'site\brand.md'   | Out-Null
        New-DataFile -DataPath $script:Data -Relative 'aegis\report.md' | Out-Null
        New-DataFile -DataPath $script:Data -Relative 'learnings.md'    | Out-Null
        Add-IndexEntry -Path 'data\site\brand.md'   -Summary 'the brand'   -Project 'emgeelabs-site' -DataPath $script:Data | Out-Null
        Add-IndexEntry -Path 'data\aegis\report.md' -Summary 'a refill bug' -Project 'aegis-manager' -DataPath $script:Data | Out-Null
        Add-IndexEntry -Path 'data\learnings.md'    -Summary 'operational learnings'                 -DataPath $script:Data | Out-Null
    }

    It 'hands a project only its own files' {
        $site = Get-IndexEntries -Project 'emgeelabs-site' -DataPath $script:Data
        $site.Count  | Should -Be 1 -Because 'an index spanning every project hands a website worker the aegis reports'
        $site[0].path | Should -Be 'data\site\brand.md'
    }

    It 'keeps the operational files in the root index, which no project name can collide with' {
        $root = Get-IndexEntries -DataPath $script:Data
        $root.Count   | Should -Be 1
        $root[0].path | Should -Be 'data\learnings.md'
        Get-IndexPath -DataPath $script:Data | Should -Be (Join-Path $script:Data 'index.md')
    }

    It 'reads every index at once when asked for all of them' {
        (Get-IndexEntries -All -DataPath $script:Data).Count | Should -Be 3
        (Get-AllIndexPaths -DataPath $script:Data).Count     | Should -Be 3
    }
}

# Statute's collection-return rule: every list here is the list itself on assignment, at every
# size. Read-IndexFile is reached through Get-IndexEntries, which hands back its list untouched.
Describe 'the index lists come back whole' {
    BeforeAll {
        function Assert-ListOf {
            param($Value, [int]$Count)
            $Value -is [System.Collections.Generic.List[object]] | Should -BeTrue
            $Value.Count | Should -Be $Count
        }
    }

    It 'returns <n> entries of one index, and of all of them, as a list on assignment' -TestCases @(
        @{ n = 0 }, @{ n = 1 }, @{ n = 3 }
    ) {
        $data = New-DataFixture "shape-entries-$n"
        for ($i = 1; $i -le $n; $i++) {
            New-DataFile -DataPath $data -Relative "f$i.md" | Out-Null
            Add-IndexEntry -Path "data\f$i.md" -Summary "file $i" -Project 'acme' -DataPath $data | Out-Null
        }
        Assert-ListOf (Get-IndexEntries -Project 'acme' -DataPath $data) $n
        Assert-ListOf (Get-IndexEntries -All -DataPath $data) $n
    }

    It 'returns <n> index paths as a list on assignment' -TestCases @(
        @{ n = 0; projects = @() }
        @{ n = 1; projects = @('acme') }
        @{ n = 3; projects = @('acme', 'beta', 'gamma') }
    ) {
        $data = New-DataFixture "shape-paths-$n"
        foreach ($p in $projects) {
            New-DataFile -DataPath $data -Relative "$p.md" | Out-Null
            Add-IndexEntry -Path "data\$p.md" -Summary $p -Project $p -DataPath $data | Out-Null
        }
        Assert-ListOf (Get-AllIndexPaths -DataPath $data) $n
    }

    It 'returns <n> indexable files as a list on assignment' -TestCases @(
        @{ n = 0 }, @{ n = 1 }, @{ n = 3 }
    ) {
        $data = New-DataFixture "shape-files-$n"
        for ($i = 1; $i -le $n; $i++) { New-DataFile -DataPath $data -Relative "f$i.md" | Out-Null }
        Assert-ListOf (Get-IndexableFiles -DataPath $data) $n
    }

    It 'returns an empty list, not nothing, where there is no data directory at all' {
        Assert-ListOf (Get-IndexableFiles -DataPath (Join-Path $TestDrive 'no-such-data')) 0
    }
}

Describe 'a file no index lists is drift, and drift is counted' {
    # This is the part that makes the design self-checking: "this file is listed nowhere" is a fact
    # a machine can notice, where "somebody should have realised this mattered" never was.
    BeforeAll {
        $script:Data = New-DataFixture 'drift'
        New-DataFile -DataPath $script:Data -Relative 'listed.md'          | Out-Null
        New-DataFile -DataPath $script:Data -Relative 'T-1\report.md'      | Out-Null
        New-DataFile -DataPath $script:Data -Relative 'T-1\review.html'    | Out-Null
        Add-IndexEntry -Path 'data\listed.md' -Summary 'this one is listed' -Project 'acme' -DataPath $script:Data | Out-Null
        $script:Drift = Get-IndexDrift -DataPath $script:Data
    }

    It 'counts what is listed' {
        $script:Drift.indexed | Should -Be 1
    }

    It 'names the durable file nobody indexed' {
        @($script:Drift.unindexed) | Should -Be @('data\T-1\report.md')
    }

    # Dispatch stages a copy of every Read-first file into data\<id>\read-first\, teardown keeps
    # data\<id>\, and the original already has its own entry - so counting the copies grew the
    # drift number by one per dispatch forever, and the instruction it printed ("index each as you
    # touch it") would have put a duplicate entry in the table of contents for a file already
    # listed. The exclusion is derivation, not worth: the copy is made from a listed file.
    It 'never counts a dispatch''s staged read-first copy against the drift' {
        $data = New-DataFixture 'read-first-copies'
        New-DataFile -DataPath $data -Relative 'emgee-brand.md'                     | Out-Null
        New-DataFile -DataPath $data -Relative 'T-1\read-first\emgee-brand.md'       | Out-Null
        New-DataFile -DataPath $data -Relative 'T-2\read-first\emgee-brand.md'       | Out-Null
        Add-IndexEntry -Path 'data\emgee-brand.md' -Summary 'settled brand' -Project 'acme' -DataPath $data | Out-Null

        $d = Get-IndexDrift -DataPath $data
        @($d.unindexed).Count | Should -Be 0 -Because 'the copies are snapshots of a file the index already lists'
        @($d.missing).Count   | Should -Be 0
    }

    # The exclusion must not become "anything with that name is uninteresting". A worker's own
    # durable files still count, and so does a file that merely starts with the same letters.
    It 'still counts the durable files that sit beside a read-first directory' {
        $data = New-DataFixture 'read-first-siblings'
        New-DataFile -DataPath $data -Relative 'T-1\read-first\spec.md' | Out-Null
        New-DataFile -DataPath $data -Relative 'T-1\report.md'          | Out-Null
        New-DataFile -DataPath $data -Relative 'read-first-notes.md'    | Out-Null

        @(Get-IndexDrift -DataPath $data).unindexed |
            Should -Be @('data\read-first-notes.md', 'data\T-1\report.md')
    }

    # What dispatch adds to a brief goes to <name>.dispatch.md beside it, rewritten on every
    # dispatch from the brief and from files the index lists at their own paths. Derived, so it is
    # excluded - but only beside the brief it came from: a `.dispatch.md` with no `<name>.md` next
    # to it is not dispatch's file, and it counts like anything else.
    It 'never counts a dispatch file beside its brief, and still counts one with no brief' {
        $data = New-DataFixture 'dispatch-files'
        New-DataFile -DataPath $data -Relative 'T-1\brief.md'          | Out-Null
        New-DataFile -DataPath $data -Relative 'T-1\brief.dispatch.md' | Out-Null
        New-DataFile -DataPath $data -Relative 'T-2\notes.dispatch.md' | Out-Null
        Add-IndexEntry -Path 'data\T-1\brief.md' -Summary 'the brief' -Project 'acme' -DataPath $data | Out-Null

        @((Get-IndexDrift -DataPath $data).unindexed) | Should -Be @('data\T-2\notes.dispatch.md')
    }

    It 'never counts a rendered surface or an index against the drift' {
        @($script:Drift.unindexed) -contains 'data\T-1\review.html' |
            Should -BeFalse -Because 'a review surface is regenerated from state, not read as a source'
        @($script:Drift.unindexed) -contains 'data\index\acme.md' |
            Should -BeFalse -Because 'an index does not index itself'
        (Get-IndexableFiles -DataPath $script:Data).Count |
            Should -Be 2 -Because 'the exclusions are an index, a rendered surface and a read-first copy, and each one is a file derived from a listed file rather than a file judged unimportant'
    }

    It 'reports an entry whose file has gone as stale rather than as indexed cover' {
        Add-IndexEntry -Path 'data\gone.md' -Summary 'deleted since' -Project 'acme' -DataPath $script:Data | Out-Null
        @((Get-IndexDrift -DataPath $script:Data).missing) | Should -Be @('data\gone.md')
    }

    It 'reports nothing missing and nothing unindexed once every file is listed' {
        $data = New-DataFixture 'clean'
        Write-DataFile -Path 'data\a.md' -Content 'a' -Summary 'file a' -Project 'acme' -DataPath $data | Out-Null
        Write-DataFile -Path 'data\b.md' -Content 'b' -Summary 'file b' -DataPath $data | Out-Null
        $d = Get-IndexDrift -DataPath $data
        $d.indexed              | Should -Be 2
        @($d.unindexed).Count   | Should -Be 0
        @($d.missing).Count     | Should -Be 0
    }

    # Both functions are exported and CLAUDE.md advertises the module as the way to count the
    # drift, so a hand call from KINGSHAND_HOME with `data` is an ordinary thing to do. The two
    # exclusions were built by string-joining $DataPath and compared against Get-ChildItem's
    # always-absolute FullName, so every index file came back as drift with no error at all.
    It 'counts the same drift whether the data directory is named absolutely or relatively' {
        $data = New-DataFixture 'relative-datapath'
        New-DataFile -DataPath $data -Relative 'listed.md'   | Out-Null
        New-DataFile -DataPath $data -Relative 'unlisted.md' | Out-Null
        Add-IndexEntry -Path 'data\listed.md' -Summary 'listed' -Project 'acme' -DataPath $data | Out-Null

        $absolute = Get-IndexDrift -DataPath $data
        Push-Location (Split-Path $data -Parent)
        try { $relative = Get-IndexDrift -DataPath 'data' } finally { Pop-Location }

        @($relative.unindexed)       | Should -Be @($absolute.unindexed)
        @($relative.unindexed)       | Should -Be @('data\unlisted.md')
        $relative.indexed            | Should -Be $absolute.indexed
        @($relative.unindexed) -contains 'data\index\acme.md' |
            Should -BeFalse -Because 'an index does not index itself, whichever way its directory was named'
    }

    # The rooting rule is exported because Dispatch-Worker's index gate composes
    # data\done-<project>.md against it. Anything that resolved the same relative -DataPath its own
    # way would name a different file - GetFullPath goes to the PROCESS working directory, which
    # Set-Location does not move - and the gate would compare two paths that can never be equal.
    It 'roots a relative data directory where the index functions themselves read it' {
        $data = New-DataFixture 'relative-one-root'
        New-DataFile -DataPath $data -Relative 'listed.md' | Out-Null
        Add-IndexEntry -Path 'data\listed.md' -Summary 'listed' -Project 'acme' -DataPath $data | Out-Null

        Push-Location (Split-Path $data -Parent)
        try {
            $resolved = Resolve-IndexDataPath -DataPath 'data'
            $entries  = Get-IndexEntries -Project 'acme' -DataPath 'data'
        } finally { Pop-Location }

        $resolved | Should -Be (Resolve-IndexDataPath -DataPath $data) `
            -Because 'the same directory named relatively and absolutely is one root'
        @($entries).Count | Should -Be 1
        @($entries)[0].exists | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $resolved 'listed.md') |
            Should -BeTrue -Because 'the resolved root has to be the one holding the file that index just listed'
    }

    It 'reads an installation with no data directory as empty rather than failing' {
        $absent = Join-Path $TestDrive 'never-installed\data'
        { Get-IndexDrift -DataPath $absent } | Should -Not -Throw
        $d = Get-IndexDrift -DataPath $absent
        $d.indexed            | Should -Be 0
        @($d.unindexed).Count | Should -Be 0
        @($d.indexes).Count   | Should -Be 0
    }
}

# The count has to be able to reach zero from BOTH ends. Indexing a file clears the unindexed half,
# but an entry whose file is gone had no remover at all, so the digest's STALE line sat above zero
# for good - and the argument this whole module rests on is that a count nobody can clear is a count
# nobody reads. A dated `/survey file` artefact is written to be deleted, and every deletion used to
# cost one permanent line of noise.
Describe 'an entry whose file is gone can be dropped, so stale drift reaches zero' {
    It 'prunes every entry whose file has gone, across every index' {
        $data = New-DataFixture 'prune-missing'
        Write-DataFile -Path 'data\kept.md'  -Content 'k' -Summary 'still here' -DataPath $data | Out-Null
        Write-DataFile -Path 'data\gone.md'  -Content 'g' -Summary 'about to go' -DataPath $data | Out-Null
        Write-DataFile -Path 'data\acme.md'  -Content 'a' -Summary 'project file' -Project 'acme' -DataPath $data | Out-Null
        Remove-Item -LiteralPath (Join-Path $data 'gone.md') -Force
        Remove-Item -LiteralPath (Join-Path $data 'acme.md') -Force
        @((Get-IndexDrift -DataPath $data).missing).Count | Should -Be 2

        $r = Remove-IndexEntry -Missing -All -DataPath $data

        @($r.removed) | Should -Be @('data\gone.md', 'data\acme.md') `
            -Because 'the root index is read first, then one per project'
        $d = Get-IndexDrift -DataPath $data
        @($d.missing).Count   | Should -Be 0 -Because 'the stale half of the count must be clearable'
        @($d.unindexed).Count | Should -Be 0
        $d.indexed            | Should -Be 1
        @((Get-IndexEntries -All -DataPath $data) | ForEach-Object { $_.path }) | Should -Be @('data\kept.md')
    }

    It 'drops one named entry and leaves every other line as it was' {
        $data = New-DataFixture 'prune-one'
        Write-DataFile -Path 'data\a.md' -Content 'a' -Summary 'file a' -DataPath $data | Out-Null
        Write-DataFile -Path 'data\b.md' -Content 'b' -Summary 'file b' -DataPath $data | Out-Null
        $before = @(Get-Content -LiteralPath (Get-IndexPath -DataPath $data) |
                    Where-Object { $_ -notlike '*data\a.md*' })
        Remove-Item -LiteralPath (Join-Path $data 'a.md') -Force

        @((Remove-IndexEntry -Path 'data\a.md' -DataPath $data).removed) | Should -Be @('data\a.md')

        @(Get-Content -LiteralPath (Get-IndexPath -DataPath $data)) | Should -Be $before
        @((Get-IndexDrift -DataPath $data).missing).Count | Should -Be 0
    }

    # Dropping the line of a file that is still there just trades one half of the count for the
    # other: the file stays on disk and reads as unindexed from the next session on.
    It 'refuses to unlist a file that is still on disk unless that is what was meant' {
        $data = New-DataFixture 'prune-present'
        Write-DataFile -Path 'data\here.md' -Content 'h' -Summary 'still here' -DataPath $data | Out-Null

        { Remove-IndexEntry -Path 'data\here.md' -DataPath $data } | Should -Throw '*still on disk*'
        @((Get-IndexDrift -DataPath $data).indexed) | Should -Be 1

        @((Remove-IndexEntry -Path 'data\here.md' -Force -DataPath $data).removed) |
            Should -Be @('data\here.md')
        @((Get-IndexDrift -DataPath $data).unindexed) | Should -Be @('data\here.md')
    }

    # A miss in the one index a removal is pointed at must not look like a clean index: dropping a
    # project file's entry without naming the project used to return an empty removal, no error, and
    # leave the stale count exactly where it was. It now refuses, naming the index that does list it.
    It 'refuses a removal pointed at one index when only another index lists the path' {
        $data = New-DataFixture 'prune-project-scope'
        Write-DataFile -Path 'data\acme-spec.md' -Content 's' -Summary 'a project file' -Project 'acme' -DataPath $data | Out-Null
        Remove-Item -LiteralPath (Join-Path $data 'acme-spec.md') -Force
        @((Get-IndexDrift -DataPath $data).missing) | Should -Be @('data\acme-spec.md')

        { Remove-IndexEntry -Path 'data\acme-spec.md' -DataPath $data } |
            Should -Throw '*not in the root index*acme.md*-Project*'
        @((Get-IndexDrift -DataPath $data).missing) | Should -Be @('data\acme-spec.md') `
            -Because 'a refused removal touches nothing'

        @((Remove-IndexEntry -Path 'data\acme-spec.md' -Project 'acme' -DataPath $data).removed) |
            Should -Be @('data\acme-spec.md')
        @((Get-IndexDrift -DataPath $data).missing).Count | Should -Be 0
    }

    It 'removes nothing and reports nothing when the entry was never there' {
        $data = New-DataFixture 'prune-absent'
        Write-DataFile -Path 'data\a.md' -Content 'a' -Summary 'file a' -DataPath $data | Out-Null

        @((Remove-IndexEntry -Path 'data\never-listed.md' -DataPath $data).removed).Count | Should -Be 0
        @((Get-IndexEntries -All -DataPath $data) | ForEach-Object { $_.path }) | Should -Be @('data\a.md')
    }
}

# A removal with no -Project, meant to drop one duplicate line from the root index, once took that
# path's line out of every project index too, and they were restored by hand without their dates or
# summaries. A removal touches the one index it is pointed at; every index takes -All, by name; and
# a call that names no single scope is refused rather than widened.
Describe 'a removal touches only the index it is pointed at' {
    BeforeAll {
        function New-SharedPathFixture {
            param([Parameter(Mandatory)][string]$Name)
            $data = New-DataFixture $Name
            $null = New-DataFile -DataPath $data -Relative 'shared.md'
            $null = Add-IndexEntry -Path 'data\shared.md' -Summary 'root line' -DataPath $data
            $null = Add-IndexEntry -Path 'data\shared.md' -Summary 'acme line' -Project 'acme' -DataPath $data
            $null = Add-IndexEntry -Path 'data\shared.md' -Summary 'beta line' -Project 'beta' -DataPath $data
            $data
        }

        function Get-IndexTexts {
            param([Parameter(Mandatory)][string]$DataPath)
            $t = @{}
            foreach ($p in (Get-AllIndexPaths -DataPath $DataPath)) {
                $t[(Split-Path $p -Leaf)] = [System.IO.File]::ReadAllText($p)
            }
            $t
        }

        function Get-ListingIndexes {
            param([Parameter(Mandatory)][string]$DataPath)
            @((Get-IndexEntries -All -DataPath $DataPath) | Where-Object { $_.path -eq 'data\shared.md' } |
                ForEach-Object { if ($_.project) { $_.project } else { 'root' } })
        }
    }

    It 'drops the root index''s line only when no project is named' {
        $data   = New-SharedPathFixture 'scope-root'
        $before = Get-IndexTexts -DataPath $data

        $r = Remove-IndexEntry -Path 'data\shared.md' -Force -DataPath $data

        @($r.removed) | Should -Be @('data\shared.md')
        @($r.indexes) | Should -Be @(Get-IndexPath -DataPath $data)
        Get-ListingIndexes -DataPath $data | Should -Be @('acme', 'beta')
        $after = Get-IndexTexts -DataPath $data
        $after['acme.md'] | Should -Be $before['acme.md'] -Because 'a project index keeps its date and summary'
        $after['beta.md'] | Should -Be $before['beta.md']
    }

    It 'drops the named project''s line only when -Project is passed' {
        $data   = New-SharedPathFixture 'scope-project'
        $before = Get-IndexTexts -DataPath $data

        $r = Remove-IndexEntry -Path 'data\shared.md' -Project 'acme' -Force -DataPath $data

        @($r.removed) | Should -Be @('data\shared.md')
        Get-ListingIndexes -DataPath $data | Should -Be @('root', 'beta')
        $after = Get-IndexTexts -DataPath $data
        $after['index.md'] | Should -Be $before['index.md']
        $after['beta.md']  | Should -Be $before['beta.md']
    }

    It 'drops the line from every index only when -All asks for it by name' {
        $data = New-SharedPathFixture 'scope-all'

        $r = Remove-IndexEntry -Path 'data\shared.md' -All -Force -DataPath $data

        @($r.removed) | Should -Be @('data\shared.md', 'data\shared.md', 'data\shared.md')
        @($r.indexes).Count | Should -Be 3
        @(Get-ListingIndexes -DataPath $data).Count | Should -Be 0
    }

    It 'prunes the root index only when -Missing names no project and no -All' {
        $data = New-SharedPathFixture 'scope-missing-root'
        Remove-Item -LiteralPath (Join-Path $data 'shared.md') -Force

        @((Remove-IndexEntry -Missing -DataPath $data).removed) | Should -Be @('data\shared.md')
        Get-ListingIndexes -DataPath $data | Should -Be @('acme', 'beta')

        @((Remove-IndexEntry -Missing -Project 'beta' -DataPath $data).removed) |
            Should -Be @('data\shared.md')
        Get-ListingIndexes -DataPath $data | Should -Be @('acme')
    }

    It 'refuses -Project with -All on a named path, and touches nothing' {
        $data   = New-SharedPathFixture 'scope-refuse-path'
        $before = Get-IndexTexts -DataPath $data

        { Remove-IndexEntry -Path 'data\shared.md' -Project 'acme' -All -Force -DataPath $data } |
            Should -Throw '*-Project and -All*'
        (Get-IndexTexts -DataPath $data).Values | Sort-Object | Should -Be ($before.Values | Sort-Object)
    }

    It 'refuses -Project with -All on -Missing, where -All used to win silently' {
        $data = New-SharedPathFixture 'scope-refuse-missing'
        Remove-Item -LiteralPath (Join-Path $data 'shared.md') -Force
        $before = Get-IndexTexts -DataPath $data

        { Remove-IndexEntry -Missing -Project 'acme' -All -DataPath $data } |
            Should -Throw '*-Project and -All*'
        (Get-IndexTexts -DataPath $data).Values | Sort-Object | Should -Be ($before.Values | Sort-Object)
    }

    # An empty variable handed to -Project would otherwise read as no project at all and widen the
    # call to the root index - the caller meant a project and the function cannot tell which.
    It 'refuses a -Project passed empty rather than reading it as the root index' {
        $data   = New-SharedPathFixture 'scope-refuse-empty'
        $before = Get-IndexTexts -DataPath $data
        $none   = ''

        { Remove-IndexEntry -Path 'data\shared.md' -Project $none -Force -DataPath $data } |
            Should -Throw '*-Project was passed empty*'
        { Remove-IndexEntry -Missing -Project '  ' -DataPath $data } |
            Should -Throw '*-Project was passed empty*'
        (Get-IndexTexts -DataPath $data).Values | Sort-Object | Should -Be ($before.Values | Sort-Object)
    }

    It 'still clears every stale entry across every index with -Missing -All' {
        $data = New-SharedPathFixture 'scope-missing-all'
        Remove-Item -LiteralPath (Join-Path $data 'shared.md') -Force

        @((Remove-IndexEntry -Missing -All -DataPath $data).removed).Count | Should -Be 3
        @((Get-IndexDrift -DataPath $data).missing).Count | Should -Be 0
    }
}

# An index file has to read the same wherever it was written, so the stored separator is `\` on
# every system - while on macOS and Linux `\` is a legal file-name character, not a separator. These
# pin both halves: what is written, and that what is read resolves to a real path on this system.
# The resolution used to rewrite every `/` to `\` by hand, which on macOS and Linux turned an
# absolute `/home/x/data` into a relative path and refused every file as outside data\.
Describe 'an entry is stored with backslashes and resolves on any system' {
    BeforeAll {
        $script:Data = New-DataFixture 'portable'
        $script:File = New-DataFile -DataPath $script:Data -Relative (Join-Path 'sub' 'deep' 'note.md')
    }

    It 'stores the path with backslashes whatever this system''s separator is' {
        $e = Add-IndexEntry -Path $script:File -Summary 'portable note' -DataPath $script:Data
        $e.path | Should -Be 'data\sub\deep\note.md'
        (Get-Content -LiteralPath $e.indexPath -Raw).Contains('- `data\sub\deep\note.md` - portable note') |
            Should -BeTrue
    }

    It 'resolves a stored backslash entry to the real file on this system' {
        $entry = (Get-IndexEntries -DataPath $script:Data) |
                 Where-Object { $_.path -eq 'data\sub\deep\note.md' }
        $entry.fullPath | Should -Be $script:File
        $entry.exists   | Should -BeTrue -Because 'a stored path that resolves nowhere would read as stale'
    }

    It 'accepts a relative path written with <name>' -ForEach @(
        @{ name = 'forward slashes'; rel = 'data/sub/deep/note.md' }
        @{ name = 'backslashes';     rel = 'data\sub\deep\note.md' }
        @{ name = 'no data prefix';  rel = 'sub/deep/note.md' }
    ) {
        (Add-IndexEntry -Path $rel -Summary 'portable note' -DataPath $script:Data).path |
            Should -Be 'data\sub\deep\note.md'
    }

    It 'refuses a path that climbs out of data whichever separator it uses' {
        { Add-IndexEntry -Path '../outside.md' -Summary 'x' -DataPath $script:Data } | Should -Throw '*outside*'
        { Add-IndexEntry -Path '..\outside.md' -Summary 'x' -DataPath $script:Data } | Should -Throw '*outside*'
    }

    It 'refuses a sibling directory that only shares the data directory''s name as a prefix' {
        $sibling = Join-Path (Split-Path $script:Data -Parent) 'data2'
        New-Item -ItemType Directory -Force -Path $sibling | Out-Null
        $f = Join-Path $sibling 'x.md'
        Set-Content -LiteralPath $f -Value 'x' -Encoding utf8
        { Add-IndexEntry -Path $f -Summary 'x' -DataPath $script:Data } | Should -Throw '*outside*'
    }

    It 'counts a file under read-first and under index as derived, not drift' {
        $null = New-DataFile -DataPath $script:Data -Relative (Join-Path 'w1' 'read-first' 'copy.md')
        $drift = Get-IndexDrift -DataPath $script:Data
        @($drift.unindexed | Where-Object { $_ -like '*read-first*' -or $_ -like 'data\index*' }) |
            Should -BeNullOrEmpty
    }
}

# Paths differ by case only on a system that tells them apart. On Linux two entries whose paths
# differ only in case are two files, and on Windows they are one - the comparison is Paths.psm1's.
Describe 'two entries differing only in case are one file on Windows and two on Linux' {
    BeforeEach {
        $script:Data = New-DataFixture ('case-' + [guid]::NewGuid().ToString('N'))
        $null = New-DataFile -DataPath $script:Data -Relative 'Note.md'
        $null = Add-IndexEntry -Path 'data\Note.md' -Summary 'first' -DataPath $script:Data
    }

    It 'rewrites the one line on Windows' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Windows' }
        $null = Add-IndexEntry -Path 'data\note.md' -Summary 'second' -DataPath $script:Data
        (Get-IndexEntries -DataPath $script:Data).Count | Should -Be 1
    }

    It 'keeps two lines on Linux' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $null = Add-IndexEntry -Path 'data\note.md' -Summary 'second' -DataPath $script:Data
        (Get-IndexEntries -DataPath $script:Data).Count | Should -Be 2
    }
}

# A forced nested import removes Paths.psm1 before re-importing it, so a script that had already
# imported it lost Get-KingshandHome the moment this module loaded, and died on its next path
# lookup with an error from a module it never touched. Herdr.psm1 and Projects.psm1 both record
# having hit exactly that; this is the same invariant for the Index -> Paths edge. One child
# process, in the order that breaks.
Describe 'importing Index does not unload Paths from the caller' {
    BeforeAll {
        $root   = Split-Path $PSScriptRoot -Parent
        $driver = Join-Path ([IO.Path]::GetTempPath()) ("indeximport-" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $driver -Encoding utf8 -Value @"
Import-Module '$root\bin\Paths.psm1' -Force
Import-Module '$root\bin\Index.psm1' -Force
Write-Host "PATHS_BOUND=`$([bool](Get-Command Get-KingshandHome -ErrorAction SilentlyContinue))"
Write-Host "INDEX_BOUND=`$([bool](Get-Command Get-IndexDrift -ErrorAction SilentlyContinue))"
"@
        $script:IndexImportOut = & (Get-Process -Id $PID).Path -NoProfile -File $driver 2>&1 | Out-String
    }

    It 'keeps Get-KingshandHome bound in the session that imported Paths first' {
        $script:IndexImportOut | Should -BeLike '*PATHS_BOUND=True*'
    }

    It 'still binds its own exports' {
        $script:IndexImportOut | Should -BeLike '*INDEX_BOUND=True*'
    }
}
