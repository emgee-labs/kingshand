BeforeAll {
    # Every case drives the script through its own command line, the way a worker runs its copy,
    # against a throwaway git repository: `main` holds the base, `work` holds the change.
    $script:Tier     = Join-Path $PSScriptRoot '..' 'bin' 'Get-ChangeTier.ps1'
    $script:Fixtures = [System.Collections.Generic.List[string]]::new()

    function New-TierDir {
        $d = Join-Path ([System.IO.Path]::GetTempPath()) ('tier-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $script:Fixtures.Add($d)
        $d
    }

    function Set-RepoFile {
        param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Path,
              [string]$Value = 'x')
        $full = Join-Path $Repo $Path
        New-Item -ItemType Directory -Force -Path (Split-Path $full -Parent) | Out-Null
        Set-Content -LiteralPath $full -Value $Value -Encoding utf8
    }

    # A repository whose `main` carries the given files, checked out on a fresh `work` branch.
    function New-TierRepo {
        param([string[]]$Files = @())
        $d = New-TierDir
        git init -b main $d -q
        git -C $d config user.name  'Test'
        git -C $d config user.email 'test@example.invalid'
        git -C $d config core.autocrlf false
        Set-RepoFile -Repo $d -Path 'README.md' -Value 'base'
        foreach ($f in $Files) { Set-RepoFile -Repo $d -Path $f -Value 'base' }
        git -C $d add -A
        git -C $d commit -q -m 'Base'
        git -C $d checkout -q -b work
        $d
    }

    function Save-Commit {
        param([Parameter(Mandatory)][string]$Repo)
        git -C $Repo add -A
        git -C $Repo commit -q -m 'Change'
    }

    function New-ChecksFile {
        param([Parameter(Mandatory)][string[]]$Lines)
        $p = Join-Path (New-TierDir) 'checks-acme-web.psd1'
        Set-Content -LiteralPath $p -Value $Lines -Encoding utf8
        $p
    }

    # The full three-tier file most cases use.
    $script:ChecksLines = @(
        '@{',
        "    Typecheck = 'npm run typecheck'",
        '    Checks    = @{',
        "        style  = @('npm run lint:styles')",
        "        logic  = @('npm test -- {area}')",
        "        shared = @('npm run build', 'npm test')",
        '    }',
        '}'
    )

    # The script's object and its exit code; the host line goes to stream 6 and is dropped.
    function Invoke-Tier {
        param([Parameter(Mandatory)][string]$Repo, [string]$Base = 'main', [string]$ChecksPath = '')
        $splat = @{ RepoPath = $Repo; Base = $Base }
        if ($ChecksPath) { $splat.ChecksPath = $ChecksPath }
        $r = & $script:Tier @splat 6>$null
        [pscustomobject]@{ result = $r; exit = $LASTEXITCODE }
    }
}

AfterAll {
    foreach ($d in $script:Fixtures) {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Get-ChangeTier - the three tiers' {
    It 'reads styling, markup and images alone as style, never anything lower' {
        $repo = New-TierRepo -Files @('src/app/site.css')
        Set-RepoFile -Repo $repo -Path 'src/app/site.css' -Value 'body { color: red }'
        Set-RepoFile -Repo $repo -Path 'src/app/logo.svg' -Value '<svg/>'
        $r = Invoke-Tier -Repo $repo
        $r.exit | Should -Be 0
        $r.result.tier | Should -Be 'style'
        @($r.result.decidedBy | Sort-Object) | Should -Be @('src/app/logo.svg', 'src/app/site.css')
    }

    It 'reads code in one area as logic, and names the area' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Set-RepoFile -Repo $repo -Path 'src/app/billing/models/total.ts'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'logic'
        @($r.result.areas) | Should -Be @('src/app/billing')
    }

    It 'reads a package manifest as shared' {
        $repo = New-TierRepo -Files @('package.json')
        Set-RepoFile -Repo $repo -Path 'package.json' -Value '{ "name": "acme-web" }'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'shared'
        @($r.result.decidedBy) | Should -Be @('package.json')
    }

    It 'reads a migration and shared code as shared' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'db/migrations/001_add_total.sql'
        Set-RepoFile -Repo $repo -Path 'src/app/shared/format.ts'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'shared'
        @($r.result.decidedBy | Sort-Object) |
            Should -Be @('db/migrations/001_add_total.sql', 'src/app/shared/format.ts')
    }

    It 'lets a manifest outrank copy, so requirements.txt is never read as text' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'requirements.txt' -Value 'requests'
        (Invoke-Tier -Repo $repo).result.tier | Should -Be 'shared'
    }
}

Describe 'Get-ChangeTier - the highest tier wins' {
    It 'reads a stylesheet beside code as logic, decided by the code alone' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.css'
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'logic'
        @($r.result.decidedBy) | Should -Be @('src/app/billing/invoice.ts')
        @($r.result.files | Where-Object path -eq 'src/app/billing/invoice.css').tier | Should -Be 'style'
    }

    It 'reads style, logic and a lockfile together as shared' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.css'
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Set-RepoFile -Repo $repo -Path 'package-lock.json'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'shared'
        @($r.result.decidedBy) | Should -Be @('package-lock.json')
    }

    It 'reads code across more than one area as shared, decided by every code file' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Set-RepoFile -Repo $repo -Path 'src/app/orders/order.ts'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'shared'
        @($r.result.areas) | Should -Be @('src/app/billing', 'src/app/orders')
        @($r.result.decidedBy | Sort-Object) |
            Should -Be @('src/app/billing/invoice.ts', 'src/app/orders/order.ts')
    }
}

Describe 'Get-ChangeTier - what counts as the change' {
    It 'reads committed, staged, unstaged and untracked changes together' {
        $repo = New-TierRepo -Files @('src/app/a.css', 'src/app/b.css')
        Set-RepoFile -Repo $repo -Path 'src/app/a.css' -Value 'committed'
        Save-Commit -Repo $repo
        Set-RepoFile -Repo $repo -Path 'src/app/b.css' -Value 'unstaged'
        Set-RepoFile -Repo $repo -Path 'src/app/c.css' -Value 'staged'
        git -C $repo add 'src/app/c.css'
        Set-RepoFile -Repo $repo -Path 'src/app/d.css' -Value 'untracked'
        $r = Invoke-Tier -Repo $repo
        @($r.result.files.path | Sort-Object) |
            Should -Be @('src/app/a.css', 'src/app/b.css', 'src/app/c.css', 'src/app/d.css')
    }

    It 'measures from the merge base, so work landed on the base since is not counted' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        Save-Commit -Repo $repo
        git -C $repo checkout -q main
        Set-RepoFile -Repo $repo -Path 'package.json'
        Save-Commit -Repo $repo
        git -C $repo checkout -q work
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'style'
        @($r.result.files.path) | Should -Be @('src/app/site.css')
    }

    It 'counts the directory a renamed file left, not only where it went' {
        $repo = New-TierRepo -Files @('src/app/shared/format.ts')
        New-Item -ItemType Directory -Force -Path (Join-Path $repo 'src/app/billing') | Out-Null
        git -C $repo mv 'src/app/shared/format.ts' 'src/app/billing/format.ts'
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'shared'
        @($r.result.decidedBy) | Should -Be @('src/app/shared/format.ts')
    }

    # The ordinary call: the worker runs its copy from inside its working copy and names no path.
    It 'takes the current directory as the repository when none is named' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        Push-Location $repo
        try { $r = & $script:Tier -Base 'main' 6>$null } finally { Pop-Location }
        $r.tier | Should -Be 'style'
    }
}

Describe 'Get-ChangeTier - nothing to classify' {
    It 'reads an empty diff as empty, never as style, and runs everything' {
        $repo = New-TierRepo
        $r = Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile $script:ChecksLines)
        $r.exit | Should -Be 1
        $r.result.tier | Should -Be 'empty'
        $r.result.runEverything | Should -BeTrue
        @($r.result.run).Count | Should -Be 0
    }

    It 'is unreadable with no -Base, rather than guessing one' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        Push-Location $repo
        try { $r = & $script:Tier 6>$null; $code = $LASTEXITCODE } finally { Pop-Location }
        $code | Should -Be 2
        $r.tier | Should -Be 'unreadable'
        $r.problem | Should -BeLike '*No -Base was given*'
        $r.runEverything | Should -BeTrue
    }

    It 'is unreadable against a base that does not resolve' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        $r = Invoke-Tier -Repo $repo -Base 'origin/no-such-branch'
        $r.exit | Should -Be 2
        $r.result.tier | Should -Be 'unreadable'
        $r.result.problem | Should -BeLike '*origin/no-such-branch does not resolve*'
    }

    It 'is unreadable outside a git repository' {
        $r = Invoke-Tier -Repo (New-TierDir)
        $r.result.tier | Should -Be 'unreadable'
        $r.result.problem | Should -BeLike '*not inside a git repository*'
    }

    It 'is unreadable where HEAD shares no history with the base' {
        $repo = New-TierRepo
        git -C $repo checkout -q --orphan stray
        git -C $repo rm -rq --cached .
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        Save-Commit -Repo $repo
        $r = Invoke-Tier -Repo $repo
        $r.result.tier | Should -Be 'unreadable'
        $r.result.problem | Should -BeLike '*shares no history*'
    }
}

Describe 'Get-ChangeTier - the project''s checks file' {
    It 'runs the typecheck and the style tier''s checks for a style change, and says what it skipped' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        $r = (Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile $script:ChecksLines)).result
        $r.runEverything | Should -BeFalse
        @($r.run) | Should -Be @('npm run typecheck', 'npm run lint:styles')
        @($r.skipped.command) | Should -Be @('npm test -- {area}', 'npm run build', 'npm test')
        @($r.skipped)[0].reason | Should -Be 'a logic-tier check, and this change is style'
    }

    It 'fills the one area into a logic check' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        $r = (Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile $script:ChecksLines)).result
        $r.tier | Should -Be 'logic'
        @($r.run) | Should -Be @('npm run typecheck', 'npm test -- src/app/billing')
    }

    It 'reads code at the repository root as shared, never filling (root) into a logic check' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'server.js'
        $r = (Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile $script:ChecksLines)).result
        $r.tier | Should -Be 'shared'
        @($r.decidedBy) | Should -Be @('server.js')
        @($r.run) | Should -Be @('npm run typecheck', 'npm run build', 'npm test')
        $r.line | Should -BeLike '*repository root*'
    }

    It 'runs the full build and tests for a shared change, with the typecheck still first' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'tsconfig.json'
        $r = (Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile $script:ChecksLines)).result
        $r.tier | Should -Be 'shared'
        @($r.run) | Should -Be @('npm run typecheck', 'npm run build', 'npm test')
    }

    It 'falls back to everything, with the tier still reported, where the project has no file' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/site.css'
        $r = Invoke-Tier -Repo $repo
        $r.exit | Should -Be 0
        $r.result.tier | Should -Be 'style'
        $r.result.runEverything | Should -BeTrue
        @($r.result.run).Count | Should -Be 0
        $r.result.line | Should -BeLike '*no checks file*every check*'
    }

    It 'replaces the default patterns with the project''s own' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/shared/format.ts'
        Set-RepoFile -Repo $repo -Path 'src/core/clock.ts'
        $checks = New-ChecksFile @(
            '@{',
            "    Typecheck = 'tsc --noEmit'",
            '    Checks    = @{ style = @(); logic = @(); shared = @() }',
            "    Patterns  = @{ shared = @('*/core/*'); style = @('*.ts') }",
            '}'
        )
        $r = (Invoke-Tier -Repo $repo -ChecksPath $checks).result
        @($r.files | Where-Object path -eq 'src/app/shared/format.ts').tier | Should -Be 'style'
        @($r.files | Where-Object path -eq 'src/core/clock.ts').tier | Should -Be 'shared'
        $r.tier | Should -Be 'shared'
        @($r.run) | Should -Be @('tsc --noEmit')
    }

    It 'groups code into the project''s own areas, so a feature and its tests stay one area' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Set-RepoFile -Repo $repo -Path 'tests/billing/invoice.spec.ts'
        $checks = New-ChecksFile @(
            '@{',
            "    Typecheck = 'tsc --noEmit'",
            "    Checks    = @{ style = @(); logic = @('npm test -- {area}'); shared = @() }",
            "    Areas     = @{ billing = @('src/app/billing/*', 'tests/billing/*') }",
            '}'
        )
        $r = (Invoke-Tier -Repo $repo -ChecksPath $checks).result
        $r.tier | Should -Be 'logic'
        @($r.run) | Should -Be @('tsc --noEmit', 'npm test -- billing')
    }

    It 'cuts areas at the depth the project names' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Set-RepoFile -Repo $repo -Path 'src/app/orders/order.ts'
        $checks = New-ChecksFile @(
            "@{ Typecheck = 'tsc'; AreaDepth = 2; Checks = @{ style = @(); logic = @(); shared = @() } }")
        (Invoke-Tier -Repo $repo -ChecksPath $checks).result.tier | Should -Be 'logic'
    }
}

Describe 'Get-ChangeTier - a checks file that cannot be trusted' {
    BeforeAll {
        $script:Changed = New-TierRepo
        Set-RepoFile -Repo $script:Changed -Path 'src/app/site.css'
    }

    It 'is unreadable for a named file that is not there, rather than falling back' {
        $missing = Join-Path (New-TierDir) 'checks-acme-web.psd1'
        $r = Invoke-Tier -Repo $script:Changed -ChecksPath $missing
        $r.exit | Should -Be 2
        $r.result.tier | Should -Be 'unreadable'
        $r.result.problem | Should -BeLike '*was named and is not there*'
    }

    It 'is unreadable for <Case>' -ForEach @(
        @{ Case = 'a file that is not a data file'; Lines = @('this is not a hashtable');
           Problem = '*could not be read*' }
        @{ Case = 'an unknown key'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; Tests = 'x' }");
           Problem = "*holds the key 'Tests'*" }
        @{ Case = 'no typecheck'; Lines = @("@{ Checks = @{ style = @(); logic = @(); shared = @() } }");
           Problem = '*names no Typecheck*' }
        @{ Case = 'a tier left out'; Lines = @("@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @() } }");
           Problem = '*names no shared entry*' }
        @{ Case = 'a tier that does not exist'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @(); docs = @() } }");
           Problem = "*the tier 'docs'*" }
        @{ Case = '{area} outside the logic tier'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @('npm test -- {area}') } }");
           Problem = '*{area} in Checks.shared*' }
        @{ Case = 'a pattern list that is not a list'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; Patterns = @{ style = 3 } }");
           Problem = '*Patterns.style*' }
        @{ Case = 'an area depth out of range'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; AreaDepth = 0 }");
           Problem = '*AreaDepth*' }
        @{ Case = 'a shared pattern written with backslashes'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; Patterns = @{ shared = @('src\shared\*') } }");
           Problem = '*Patterns.shared with a backslash*' }
        @{ Case = 'an area pattern written with backslashes'; Lines = @(
               "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; Areas = @{ app = @('src\app\*') } }");
           Problem = "*area 'app' with a backslash*" }
    ) {
        $r = Invoke-Tier -Repo $script:Changed -ChecksPath (New-ChecksFile $Lines)
        $r.exit | Should -Be 2
        $r.result.tier | Should -Be 'unreadable'
        $r.result.runEverything | Should -BeTrue
        @($r.result.run).Count | Should -Be 0
        $r.result.problem | Should -BeLike $Problem
    }
}

Describe 'Get-ChangeTier - one commit range, for the cold review' {
    It 'reads the range to -Head alone, leaving uncommitted and untracked files out' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        Save-Commit -Repo $repo
        $head = (git -C $repo rev-parse HEAD).Trim()
        Set-RepoFile -Repo $repo -Path 'package.json' -Value '{}'
        Set-RepoFile -Repo $repo -Path 'src/other/new.ts'
        $r = & $script:Tier -RepoPath $repo -Base main -Head $head 6>$null
        $LASTEXITCODE | Should -Be 0
        $r.tier | Should -Be 'logic'
        @($r.files | ForEach-Object path) | Should -Be @('src/app/billing/invoice.ts')
    }

    It 'reads a -Head that does not resolve as unreadable' {
        $repo = New-TierRepo
        $r = & $script:Tier -RepoPath $repo -Base main -Head 'no-such-ref' 6>$null
        $LASTEXITCODE | Should -Be 2
        $r.tier | Should -Be 'unreadable'
        $r.problem | Should -BeLike '*no-such-ref does not resolve*'
    }

    It 'hands back ReviewSkipLines from the checks file, and $null where it names none' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        $with = New-ChecksFile -Lines @(
            "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; ReviewSkipLines = 40 }")
        (Invoke-Tier -Repo $repo -ChecksPath $with).result.reviewSkipLines | Should -Be 40
        (Invoke-Tier -Repo $repo -ChecksPath (New-ChecksFile -Lines $script:ChecksLines)).result.reviewSkipLines |
            Should -BeNullOrEmpty
    }

    It 'refuses a ReviewSkipLines that is not a whole number in range' {
        $repo = New-TierRepo
        Set-RepoFile -Repo $repo -Path 'src/app/billing/invoice.ts'
        $bad = New-ChecksFile -Lines @(
            "@{ Typecheck = 'tsc'; Checks = @{ style = @(); logic = @(); shared = @() }; ReviewSkipLines = -1 }")
        $t = Invoke-Tier -Repo $repo -ChecksPath $bad
        $t.exit | Should -Be 2
        $t.result.problem | Should -BeLike '*ReviewSkipLines*whole number from 0 to 100000*'
    }
}
