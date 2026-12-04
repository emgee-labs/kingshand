BeforeAll {
    # Every case drives the public functions of bin\ColdReview.psm1 and the helper's copy of
    # bin\Wait-ColdReview.ps1 against a throwaway git repository and a throwaway data directory.
    # Dispatch is a stand-in script that records what it was handed, so nothing here starts a
    # worker; Dispatch-Worker.Tests.ps1 covers the dispatcher itself.
    Import-Module (Join-Path $PSScriptRoot '..' 'bin' 'ColdReview.psm1') -Force
    $script:Wait     = Join-Path $PSScriptRoot '..' 'bin' 'Wait-ColdReview.ps1'
    $script:Muster   = Join-Path $PSScriptRoot '..' '.claude' 'skills' 'muster' 'SKILL.md'
    $script:Fixtures = [System.Collections.Generic.List[string]]::new()

    function New-ColdDir {
        $d = Join-Path ([System.IO.Path]::GetTempPath()) ('cold-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $script:Fixtures.Add($d)
        (Resolve-Path -LiteralPath $d).Path
    }

    function Set-RepoFile {
        param([string]$Repo, [string]$Path, [string[]]$Value = @('x'))
        $full = Join-Path $Repo $Path
        New-Item -ItemType Directory -Force -Path (Split-Path $full -Parent) | Out-Null
        Set-Content -LiteralPath $full -Value $Value -Encoding utf8
    }

    # `main` holds the base; `work` is checked out to take the change.
    function New-ColdRepo {
        $d = New-ColdDir
        git init -b main $d -q
        git -C $d config user.name  'Test'
        git -C $d config user.email 'test@example.invalid'
        git -C $d config core.autocrlf false
        Set-RepoFile -Repo $d -Path 'README.md' -Value @('base')
        Set-RepoFile -Repo $d -Path 'src/app/billing/invoice.ts' -Value @('base')
        git -C $d add -A
        git -C $d commit -q -m 'Base'
        git -C $d checkout -q -b work
        $d
    }

    function Save-Commit {
        param([string]$Repo)
        git -C $Repo add -A
        git -C $Repo commit -q -m 'Change'
        (git -C $Repo rev-parse HEAD).Trim()
    }

    # A logic-tier change of exactly $Lines added lines in one area.
    function Add-LogicChange {
        param([string]$Repo, [int]$Lines)
        Set-RepoFile -Repo $Repo -Path 'src/app/billing/total.ts' -Value @(1..$Lines | ForEach-Object { "line $_" })
        Save-Commit -Repo $Repo
    }

    # The implementing helper's own directory: its brief, and the report and notes a reviewer must
    # never see, each carrying a sentinel a test can look for.
    function New-WorkerDir {
        param([string]$Data, [string]$Id = 'T-1', [switch]$Browser)
        $dir = Join-Path $Data $Id
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $brief = @(
            "# $Id - add a total",
            '',
            '## Goal',
            'Invoices show a total. GOAL-SENTINEL',
            '',
            '## Read first',
            '- Nothing beyond this brief - the index was checked and nothing in it applies.',
            '',
            '## Requirements',
            '- The total sums every line. REQUIREMENT-SENTINEL',
            '',
            '## Unchanged',
            '- UNCHANGED-SENTINEL'
        )
        if ($Browser) { $brief += @('', '## Browser checks', '- C-001 the total shows. BROWSER-SENTINEL') }
        $brief += @('', '## Done means', '- DONE-SENTINEL')
        Set-Content -LiteralPath (Join-Path $dir 'brief.md') -Value $brief -Encoding utf8
        Set-Content -LiteralPath (Join-Path $dir 'report.md') -Value 'HELPER-REPORT-SENTINEL' -Encoding utf8
        Set-Content -LiteralPath (Join-Path $dir 'notes.md') -Value 'HELPER-NOTES-SENTINEL' -Encoding utf8
        $dir
    }

    # The helper's request, made the way a helper makes it: its copy of the wait, from its repo.
    function Invoke-ColdWait {
        param([string]$Repo, [string]$Directory, [switch]$Request, [int]$TimeoutSeconds = 2)
        Push-Location $Repo
        try {
            if ($Request) {
                $r = & $script:Wait -Request -Directory $Directory 6>$null
            } else {
                $r = & $script:Wait -Directory $Directory -IntervalSeconds 1 -TimeoutSeconds $TimeoutSeconds 6>$null
            }
            $code = $LASTEXITCODE
        } finally { Pop-Location }
        [pscustomobject]@{ result = $r; exit = $code }
    }

    # A stand-in for Dispatch-Worker.ps1 that records the arguments it was handed as JSON.
    function New-DispatchStub {
        $d = New-ColdDir
        $stub = Join-Path $d 'Dispatch-Stub.ps1'
        $log  = Join-Path $d 'dispatch.json'
        Set-Content -LiteralPath $stub -Encoding utf8 -Value @(
            'param([string]$RepoPath, [string]$Name, [string]$BriefPath, [string]$Base, [string]$DataPath, [string[]]$ReadPath = @())',
            "@{ RepoPath = `$RepoPath; Name = `$Name; BriefPath = `$BriefPath; Base = `$Base; ReadPath = @(`$ReadPath) } | ConvertTo-Json | Set-Content -LiteralPath '$log' -Encoding utf8",
            '@{ id = $Name; worktree = ''w''; branch = ''b''; base = $Base; branchCut = $true; paneId = ''p'' }'
        )
        [pscustomobject]@{ script = $stub; log = $log }
    }

    # Every file under a directory, relative, sorted.
    function Get-Tree {
        param([string]$Dir)
        @(Get-ChildItem -LiteralPath $Dir -File -Recurse | ForEach-Object {
            [System.IO.Path]::GetRelativePath($Dir, $_.FullName).Replace('\', '/')
        } | Sort-Object)
    }

    function Get-AllText {
        param([string]$Dir)
        (@(Get-ChildItem -LiteralPath $Dir -File -Recurse | ForEach-Object {
            [System.IO.File]::ReadAllText($_.FullName) }) -join "`n")
    }
}

AfterAll {
    foreach ($d in $script:Fixtures) {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'The skip decision, read off the committed diff' {
    It 'skips a style-tier change under the default threshold of 20 changed lines' {
        $repo = New-ColdRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.css' -Value @(1..19 | ForEach-Object { "a$_ {}" })
        $head = Save-Commit -Repo $repo
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.tier   | Should -Be 'style'
        $d.lines  | Should -Be 19
        $d.review | Should -BeFalse
    }

    It 'reviews a style-tier change at the threshold, though it is all styling' {
        $repo = New-ColdRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.css' -Value @(1..20 | ForEach-Object { "a$_ {}" })
        $head = Save-Commit -Repo $repo
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.tier   | Should -Be 'style'
        $d.lines  | Should -Be 20
        $d.review | Should -BeTrue
    }

    It 'skips a logic-tier change under the default threshold of 20 changed lines' {
        $repo = New-ColdRepo
        $head = Add-LogicChange -Repo $repo -Lines 19
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.tier      | Should -Be 'logic'
        $d.lines     | Should -Be 19
        $d.threshold | Should -Be 20
        $d.review    | Should -BeFalse
    }

    It 'reviews a logic-tier change at the threshold' {
        $repo = New-ColdRepo
        $head = Add-LogicChange -Repo $repo -Lines 20
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.lines  | Should -Be 20
        $d.review | Should -BeTrue
    }

    It 'reviews a shared-tier change however small' {
        $repo = New-ColdRepo
        Set-RepoFile -Repo $repo -Path 'package.json' -Value @('{}')
        $head = Save-Commit -Repo $repo
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.tier   | Should -Be 'shared'
        $d.review | Should -BeTrue
    }

    It 'takes the project''s ReviewSkipLines over the default' {
        $repo = New-ColdRepo
        $head = Add-LogicChange -Repo $repo -Lines 5
        $checks = Join-Path (New-ColdDir) 'checks-acme-web.psd1'
        Set-Content -LiteralPath $checks -Encoding utf8 -Value @(
            "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; ReviewSkipLines = 3 }")
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head -ChecksPath $checks
        $d.threshold | Should -Be 3
        $d.review    | Should -BeTrue
    }

    It 'reviews a change it cannot classify, and says why' {
        $repo = New-ColdRepo
        $head = Add-LogicChange -Repo $repo -Lines 1
        $checks = Join-Path (New-ColdDir) 'checks-acme-web.psd1'
        Set-Content -LiteralPath $checks -Encoding utf8 -Value "@{ Typecheck = 'tsc'; ReviewSkipLines = 'many' }"
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head -ChecksPath $checks
        $d.tier   | Should -Be 'unreadable'
        $d.review | Should -BeTrue
        $d.reason | Should -BeLike '*could not be classified*'
    }

    It 'reads the commit alone, not what is left uncommitted beside it' {
        $repo = New-ColdRepo
        $head = Add-LogicChange -Repo $repo -Lines 2
        Set-RepoFile -Repo $repo -Path 'package.json' -Value @('{ "uncommitted": true }')
        $d = Get-ColdReviewDecision -RepoPath $repo -Base main -Head $head
        $d.tier   | Should -Be 'logic'
        $d.review | Should -BeFalse
    }
}

Describe 'What is staged for a reviewer' {
    BeforeAll {
        $script:Repo = New-ColdRepo
        $script:Head = Add-LogicChange -Repo $script:Repo -Lines 30
        $script:Data = New-ColdDir
        $script:WorkerDir = New-WorkerDir -Data $script:Data
        $script:Stub = New-DispatchStub
        $null = Invoke-ColdWait -Repo $script:Repo -Directory $script:WorkerDir -Request
        $script:Started = Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main `
                              -DataPath $script:Data -DispatchScript $script:Stub.script -WarningAction SilentlyContinue
        $script:ReviewDir = Join-Path $script:Data 'T-1-review'
    }

    It 'dispatches a reviewer at the requested commit, under its own id' {
        $script:Started.action | Should -Be 'dispatched'
        $script:Started.id     | Should -Be 'T-1-review'
        $got = Get-Content -LiteralPath $script:Stub.log -Raw | ConvertFrom-Json
        $got.Name      | Should -Be 'T-1-review'
        $got.Base      | Should -Be $script:Head
        $got.BriefPath | Should -Be (Join-Path $script:ReviewDir 'brief.md')
        @($got.ReadPath | Where-Object { $_ }).Count | Should -Be 0
    }

    It 'stages the brief, the request and the diff, and nothing else' {
        Get-Tree -Dir $script:ReviewDir | Should -Be @('brief.md', 'read-first/diff.patch', 'read-first/request.md')
    }

    It 'never stages the helper''s report or notes' {
        $all = Get-AllText -Dir $script:ReviewDir
        $all.Contains('HELPER-REPORT-SENTINEL') | Should -BeFalse
        $all.Contains('HELPER-NOTES-SENTINEL')  | Should -BeFalse
    }

    It 'takes the Goal and Requirements from the brief, and no other section' {
        $req = [System.IO.File]::ReadAllText((Join-Path $script:ReviewDir 'read-first' 'request.md'))
        $req.Contains('GOAL-SENTINEL')        | Should -BeTrue
        $req.Contains('REQUIREMENT-SENTINEL') | Should -BeTrue
        $req.Contains('UNCHANGED-SENTINEL')   | Should -BeFalse
        $req.Contains('DONE-SENTINEL')        | Should -BeFalse
        $req.Contains("head: $($script:Head)") | Should -BeTrue
    }

    It 'stages git''s own diff of the change' {
        $diff = [System.IO.File]::ReadAllText((Join-Path $script:ReviewDir 'read-first' 'diff.patch'))
        $diff.Contains('src/app/billing/total.ts') | Should -BeTrue
        $diff.Contains('+line 30') | Should -BeTrue
    }

    It 'writes the reviewer''s brief from muster''s template, with every value filled' {
        $brief = [System.IO.File]::ReadAllText((Join-Path $script:ReviewDir 'brief.md'))
        $brief.Contains('{{') | Should -BeFalse
        $brief.Contains('## The checklist') | Should -BeTrue
        $brief.Contains('**Re-check every blocking finding independently before you raise it.**') | Should -BeTrue
        $brief.Contains((Join-Path $script:ReviewDir 'read-first' 'diff.patch')) | Should -BeTrue
        $brief.Contains('No browser check in this review: the request names none.') | Should -BeTrue
        $brief.Contains('## Browser checks') | Should -BeFalse
    }

    It 'refuses the helper''s report as the request, with nothing written' {
        $dir = Join-Path (New-ColdDir) 'X-review'
        { New-ColdReviewStage -Name 'X-review' -ReviewDirectory $dir -RepoPath $script:Repo -Base main `
              -Head $script:Head -RequestPath (Join-Path $script:WorkerDir 'report.md') } |
            Should -Throw '*never reads one*'
        Test-Path -LiteralPath $dir | Should -BeFalse
    }

    It 'refuses a review directory holding a brief it did not write, with nothing written' {
        $dir = Join-Path (New-ColdDir) 'X-review'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'brief.md') -Value '# somebody else''s brief' -Encoding utf8
        { New-ColdReviewStage -Name 'X-review' -ReviewDirectory $dir -RepoPath $script:Repo -Base main `
              -Head $script:Head -BriefPath (Join-Path $script:WorkerDir 'brief.md') } |
            Should -Throw '*not a cold review brief*'
        Get-Tree -Dir $dir | Should -Be @('brief.md')
    }
}

Describe 'A browser check in the reviewer''s brief' {
    BeforeAll {
        $script:Repo = New-ColdRepo
        $script:Head = Add-LogicChange -Repo $script:Repo -Lines 30
    }

    It 'names the running server and hands over the browser files when a port is given' {
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data -Browser
        $stub = New-DispatchStub
        $null = Invoke-ColdWait -Repo $script:Repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main -ServerPort 4200 `
                    -DataPath $data -DispatchScript $stub.script -WarningAction SilentlyContinue
        $brief = [System.IO.File]::ReadAllText((Join-Path $data 'T-1-review' 'brief.md'))
        $brief.Contains('## Browser checks') | Should -BeTrue
        $brief.Contains('on port 4200') | Should -BeTrue
        $got = Get-Content -LiteralPath $stub.log -Raw | ConvertFrom-Json
        @($got.ReadPath | ForEach-Object { Split-Path $_ -Leaf }) | Should -Be @('SKILL.md', 'BrowserVerify.psm1')
        $req = [System.IO.File]::ReadAllText((Join-Path $data 'T-1-review' 'read-first' 'request.md'))
        $req.Contains('BROWSER-SENTINEL') | Should -BeTrue
    }

    It 'does no browser check, and says so, when no server is named' {
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data -Browser
        $stub = New-DispatchStub
        $null = Invoke-ColdWait -Repo $script:Repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main `
                    -DataPath $data -DispatchScript $stub.script -WarningAction SilentlyContinue
        $brief = [System.IO.File]::ReadAllText((Join-Path $data 'T-1-review' 'brief.md'))
        $brief.Contains('## Browser checks') | Should -BeFalse
        $brief.Contains('no dev server for this repository was named for you to reuse, and you never start one') |
            Should -BeTrue
    }
}

Describe 'A teammate''s pull request' {
    It 'stages only the ticket text and the diff, never skips, and dispatches at the head' {
        $repo = New-ColdRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.css' -Value @('a {}')
        $head = Save-Commit -Repo $repo
        $data = New-ColdDir
        $ticket = Join-Path (New-ColdDir) 'ticket.md'
        Set-Content -LiteralPath $ticket -Value 'TICKET-SENTINEL' -Encoding utf8
        $stub = New-DispatchStub

        $c = Start-ColdReview -Name 'PR-7' -RepoPath $repo -Base main -Head work -RequestPath $ticket `
                 -DataPath $data -DispatchScript $stub.script -WarningAction SilentlyContinue
        $c.action   | Should -Be 'dispatched'
        $c.decision | Should -BeNullOrEmpty
        $dir = Join-Path $data 'PR-7'
        Get-Tree -Dir $dir | Should -Be @('brief.md', 'read-first/diff.patch', 'read-first/request.md')
        [System.IO.File]::ReadAllText((Join-Path $dir 'read-first' 'request.md')).Contains('TICKET-SENTINEL') |
            Should -BeTrue
        (Get-Content -LiteralPath $stub.log -Raw | ConvertFrom-Json).Base | Should -Be $head
    }

    It 'refuses without the ticket text' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 1
        { Start-ColdReview -Name 'PR-8' -RepoPath $repo -Base main -Head work -DataPath (New-ColdDir) `
              -DispatchScript (New-DispatchStub).script } | Should -Throw '*needs -RequestPath*'
    }
}

Describe 'The helper''s wait' {
    It 'ends on a recorded skip' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 3
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $req = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $req.result.outcome | Should -Be 'requested'
        $req.exit | Should -Be 0

        $c = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                 -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        $c.action | Should -Be 'skipped'
        Test-Path -LiteralPath (Join-Path $data 'T-1-review') | Should -BeFalse

        $w = Invoke-ColdWait -Repo $repo -Directory $wd
        $w.result.outcome | Should -Be 'skipped'
        $w.exit | Should -Be 2
    }

    It 'ends on the reviewer''s result, handed back' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                    -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $data 'T-1-review' 'report.md') -Encoding utf8 -Value @(
            'verdict: findings', '', '### F-1 the total skips discounts', '- Blocks: yes')

        $done = Complete-ColdReview -Worker 'T-1' -DataPath $data -WarningAction SilentlyContinue
        $done.verdict | Should -Be 'findings'

        $w = Invoke-ColdWait -Repo $repo -Directory $wd
        $w.result.outcome | Should -Be 'findings'
        $w.exit | Should -Be 1
        [System.IO.File]::ReadAllText($w.result.result).Contains('the total skips discounts') | Should -BeTrue
    }

    It 'times out when no result arrives, and claims none' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $wd = New-WorkerDir -Data (New-ColdDir)
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $w = Invoke-ColdWait -Repo $repo -Directory $wd -TimeoutSeconds 2
        $w.result.outcome | Should -Be 'timed-out'
        $w.exit | Should -Be 3
        $w.result.line | Should -BeLike '*no result was written*'
    }

    It 'does not take an earlier commit''s result for this one' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $wd = New-WorkerDir -Data (New-ColdDir)
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        Set-Content -LiteralPath (Join-Path $wd 'review-result.md') -Encoding utf8 -Value @(
            '# Cold review result', '', "head: $('a' * 40)", 'verdict: clear')
        $w = Invoke-ColdWait -Repo $repo -Directory $wd -TimeoutSeconds 2
        $w.result.outcome | Should -Be 'timed-out'
        $w.result.line | Should -BeLike '*only a result for an earlier commit*'
    }

    It 'reads a result file it cannot make sense of as unreadable, never as a verdict' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $wd = New-WorkerDir -Data (New-ColdDir)
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        Set-Content -LiteralPath (Join-Path $wd 'review-result.md') -Value 'verdict: clear' -Encoding utf8
        $w = Invoke-ColdWait -Repo $repo -Directory $wd -TimeoutSeconds 10
        $w.result.outcome | Should -Be 'unreadable'
        $w.exit | Should -Be 4
    }

    It 'is not armed with no request behind it' {
        $repo = New-ColdRepo
        $wd = New-WorkerDir -Data (New-ColdDir)
        $w = Invoke-ColdWait -Repo $repo -Directory $wd
        $w.result.outcome | Should -Be 'not-armed'
        $w.exit | Should -Be 5
    }

    It 'is not armed with no directory to record or read in' {
        $repo = New-ColdRepo
        Push-Location $repo
        try { $r = & $script:Wait 6>$null; $code = $LASTEXITCODE }
        finally { Pop-Location }
        $r.outcome | Should -Be 'not-armed'
        $code | Should -Be 5
        $r.line | Should -BeLike '*no -Directory was given*'
    }

    It 'requests nothing while tracked changes are uncommitted' {
        $repo = New-ColdRepo
        Set-RepoFile -Repo $repo -Path 'README.md' -Value @('edited')
        $wd = New-WorkerDir -Data (New-ColdDir)
        $r = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $r.result.outcome | Should -Be 'not-armed'
        Test-Path -LiteralPath (Join-Path $wd 'review-request.md') | Should -BeFalse
    }

    It 'refuses to overwrite a request file it did not write' {
        $repo = New-ColdRepo
        $wd = New-WorkerDir -Data (New-ColdDir)
        Set-Content -LiteralPath (Join-Path $wd 'review-request.md') -Value 'mine' -Encoding utf8
        $r = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $r.result.outcome | Should -Be 'not-armed'
        Get-Content -LiteralPath (Join-Path $wd 'review-request.md') | Should -Be 'mine'
    }
}

Describe 'Handing findings back' {
    BeforeAll {
        $script:Repo = New-ColdRepo
        $null = Add-LogicChange -Repo $script:Repo -Lines 40
    }

    It 'refuses a reviewer report with no verdict line, and writes no result' {
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $script:Repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main -DataPath $data `
                    -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $data 'T-1-review' 'report.md') -Value 'Looks fine.' -Encoding utf8
        { Complete-ColdReview -Worker 'T-1' -DataPath $data } | Should -Throw '*no ''verdict: clear''*'
        Test-Path -LiteralPath (Join-Path $wd 'review-result.md') | Should -BeFalse
    }

    It 'refuses to overwrite a result file it did not write' {
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $script:Repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main -DataPath $data `
                    -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $data 'T-1-review' 'report.md') -Value 'verdict: clear' -Encoding utf8
        Set-Content -LiteralPath (Join-Path $wd 'review-result.md') -Value 'not yours' -Encoding utf8
        { Complete-ColdReview -Worker 'T-1' -DataPath $data } | Should -Throw '*did not write*'
        Get-Content -LiteralPath (Join-Path $wd 'review-result.md') | Should -Be 'not yours'
    }

    It 'refuses an earlier review''s findings left behind when the change is reviewed again' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                    -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        $report = Join-Path $data 'T-1-review' 'report.md'
        Set-Content -LiteralPath $report -Value 'verdict: clear' -Encoding utf8
        $null = Complete-ColdReview -Worker 'T-1' -DataPath $data -WarningAction SilentlyContinue

        $null = Add-LogicChange -Repo $repo -Lines 60
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $again = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                     -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        { Complete-ColdReview -Worker 'T-1' -DataPath $data } | Should -Throw '*earlier review*'
        (Get-Content -LiteralPath (Join-Path $wd 'review-result.md')) -ccontains "head: $($again.head)" |
            Should -BeFalse
    }

    It 'refuses to stage a second reviewer for the commit one is already reviewing, keeping its findings' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        $null = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                    -DispatchScript (New-DispatchStub).script -WarningAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $data 'T-1-review' 'report.md') -Value 'verdict: clear' -Encoding utf8
        $stub = New-DispatchStub
        { Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
              -DispatchScript $stub.script -WarningAction SilentlyContinue } | Should -Throw '*already staged*'
        Test-Path -LiteralPath $stub.log | Should -BeFalse
        (Complete-ColdReview -Worker 'T-1' -DataPath $data -WarningAction SilentlyContinue).verdict |
            Should -Be 'clear'
    }

    It 'leaves the commit reviewable when dispatch refuses after staging' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        Mock -ModuleName ColdReview Get-HerdrLiveness {
            [pscustomobject]@{ state = 'live'; workers = @([pscustomobject]@{ name = 'T-9' }); read = ''; evidence = '' }
        }
        $refusing = Join-Path (New-ColdDir) 'Dispatch-Refuses.ps1'
        Set-Content -LiteralPath $refusing -Encoding utf8 -Value @(
            'param([string]$RepoPath, [string]$Name, [string]$BriefPath, [string]$Base, [string]$DataPath, [string[]]$ReadPath = @())',
            'throw ''usage window held at 90 percent''')
        { Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
              -DispatchScript $refusing -WarningAction SilentlyContinue } | Should -Throw '*usage window held*'
        Import-Module (Join-Path $PSScriptRoot '..' 'bin' 'Watch.psm1') -Force
        Watch-ReviewRequest -Name 'T-1' -DataPath $data | Should -BeLike 'REVIEW REQUESTED T-1*'

        $stub = New-DispatchStub
        $c = Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
                 -DispatchScript $stub.script -WarningAction SilentlyContinue
        $c.action | Should -Be 'dispatched'
        Test-Path -LiteralPath $stub.log | Should -BeTrue
    }

    It 'keeps the stage when dispatch throws after the reviewer started, and never starts a second' {
        $worker = 'kh-independent-review-layer'
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data -Id $worker
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        # herdr registers an id over 32 characters as its first 25, a dash, and 6 hex of the id's SHA-256.
        $hex = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes("$worker-review"))).Replace('-', '').Substring(0, 6).ToLowerInvariant()
        $script:agentName = "kh-independent-review-lay-$hex"
        Mock -ModuleName ColdReview Get-HerdrLiveness {
            [pscustomobject]@{ state = 'live'; workers = @([pscustomobject]@{ name = $script:agentName }); read = ''; evidence = '' }
        }
        $blocked = Join-Path (New-ColdDir) 'Dispatch-Blocked.ps1'
        Set-Content -LiteralPath $blocked -Encoding utf8 -Value @(
            'param([string]$RepoPath, [string]$Name, [string]$BriefPath, [string]$Base, [string]$DataPath, [string[]]$ReadPath = @())',
            'throw ''the worker is blocked on an interactive prompt''')
        { Start-ColdReview -Worker $worker -RepoPath $repo -Base main -DataPath $data `
              -DispatchScript $blocked -WarningAction SilentlyContinue } | Should -Throw '*interactive prompt*'
        Import-Module (Join-Path $PSScriptRoot '..' 'bin' 'Watch.psm1') -Force
        Watch-ReviewRequest -Name $worker -DataPath $data | Should -BeLike "REVIEWER STARTED $worker*"

        Set-Content -LiteralPath (Join-Path $data "$worker-review" 'report.md') -Value 'verdict: clear' -Encoding utf8
        (Complete-ColdReview -Worker $worker -DataPath $data -WarningAction SilentlyContinue).verdict |
            Should -Be 'clear'
    }

    It 'keeps the stage when it cannot tell whether the reviewer started' {
        $repo = New-ColdRepo
        $null = Add-LogicChange -Repo $repo -Lines 40
        $data = New-ColdDir
        $wd = New-WorkerDir -Data $data
        $null = Invoke-ColdWait -Repo $repo -Directory $wd -Request
        Mock -ModuleName ColdReview Get-HerdrLiveness {
            [pscustomobject]@{ state = 'unknown'; workers = @(); read = 'agents'; evidence = 'herdr agent list threw' }
        }
        $refusing = Join-Path (New-ColdDir) 'Dispatch-Unsure.ps1'
        Set-Content -LiteralPath $refusing -Encoding utf8 -Value @(
            'param([string]$RepoPath, [string]$Name, [string]$BriefPath, [string]$Base, [string]$DataPath, [string[]]$ReadPath = @())',
            'throw ''could not start''')
        { Start-ColdReview -Worker 'T-1' -RepoPath $repo -Base main -DataPath $data `
              -DispatchScript $refusing -WarningAction SilentlyContinue } | Should -Throw '*could not start*'
        Test-Path -LiteralPath (Join-Path $data 'T-1-review' 'read-first' 'request.md') | Should -BeTrue
    }

    It 'refuses when the reviewer has written no findings at all' {
        $data = New-ColdDir
        $null = New-WorkerDir -Data $data
        { Complete-ColdReview -Worker 'T-1' -DataPath $data } | Should -Throw '*has written no findings*'
    }

    It 'refuses to stage a brief when muster carries no reviewer template' {
        $fake = Join-Path (New-ColdDir) 'SKILL.md'
        Set-Content -LiteralPath $fake -Value '# Muster' -Encoding utf8
        $wd = New-WorkerDir -Data (New-ColdDir)
        $dir = Join-Path (New-ColdDir) 'X-review'
        { New-ColdReviewStage -Name 'X-review' -ReviewDirectory $dir -RepoPath $script:Repo -Base main `
              -Head work -BriefPath (Join-Path $wd 'brief.md') -MusterPath $fake } |
            Should -Throw '*no reviewer brief under*'
        Test-Path -LiteralPath $dir | Should -BeFalse
    }

    It 'refuses when no review was requested' {
        $data = New-ColdDir
        $null = New-WorkerDir -Data $data
        { Start-ColdReview -Worker 'T-1' -RepoPath $script:Repo -Base main -DataPath $data `
              -DispatchScript (New-DispatchStub).script } | Should -Throw '*No cold review was requested*'
    }
}
