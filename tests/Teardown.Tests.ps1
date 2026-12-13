#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\Teardown.psm1 against real git repositories in TestDrive, each with a bare repository as its
# remote, and with herdr faked: the herdr functions the module calls are mocked over one
# in-memory picture of agents, panes and workspaces, so a pane closed by the code under test is
# gone from the next read exactly as it would be from herdr's.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Teardown.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\Crew.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\ClaudeWorkspace.psm1" -Force

    function Invoke-Git {
        param([string]$Dir, [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
        $out = & git -C $Dir @Rest 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($Rest -join ' ') failed: $out" }
        $out
    }

    # A project with one commit pushed to its remote, a registry naming it, an empty crew record
    # and a data folder - everything a cleanup reads, and nothing from the real installation.
    function New-Fixture {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $remote = Join-Path $root 'remote.git'
        $repo = Join-Path $root 'acme-api'
        $null = New-Item -ItemType Directory -Force -Path $root
        $null = & git init --bare -q $remote 2>&1
        $null = & git init -q -b main $repo 2>&1
        Invoke-Git $repo config user.email 't@example.com' | Out-Null
        Invoke-Git $repo config user.name 't' | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'readme.md') -Value 'x'
        Invoke-Git $repo add -A | Out-Null
        Invoke-Git $repo commit -q -m init | Out-Null
        Invoke-Git $repo remote add origin $remote | Out-Null
        Invoke-Git $repo push -q origin main | Out-Null

        $data = Join-Path $root 'data'
        $null = New-Item -ItemType Directory -Force -Path $data
        $registry = Join-Path $data 'projects.md'
        Set-Content -LiteralPath $registry -Value @("- acme-api [local-only] - a test project", "  path: $repo")
        $statePath = Join-Path $root 'state\crew.json'
        Save-CrewState -State (New-CrewState) -Path $statePath

        [pscustomobject]@{ root = $root; repo = $repo; data = $data; registry = $registry; state = $statePath }
    }

    # A worker copy the way dispatch makes one, recorded in crew.json with a brief on disk.
    function New-WorkerCopy {
        param($F, [string]$Name, [string]$Stage = 'ready', [string]$PaneId = '', [switch]$Push, [switch]$NoRecord)
        $copy = Join-Path $F.repo ".claude\worktrees\$Name"
        Invoke-Git $F.repo worktree add -q -b "worktree-$Name" $copy main | Out-Null
        Set-Content -LiteralPath (Join-Path $copy 'work.txt') -Value $Name
        Invoke-Git $copy add -A | Out-Null
        Invoke-Git $copy commit -q -m "work $Name" | Out-Null
        if ($Push) { Invoke-Git $copy push -q origin "worktree-$Name" | Out-Null }

        $brief = Join-Path $F.data "$Name\brief.md"
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $brief)
        Set-Content -LiteralPath $brief -Value 'brief'
        if (-not $NoRecord) {
            $s = Import-CrewState -Path $F.state
            $rec = @{
                State = $s; WorkerId = $Name; Ticket = $Name; Kind = 'adhoc'; Repo = 'acme-api'
                Worktree = $copy; Branch = "worktree-$Name"; Brief = $brief; Base = 'origin/main'
            }
            if ($PaneId) { $rec.PaneId = $PaneId }
            Add-CrewWorker @rec
            Set-CrewStage -State $s -WorkerId $Name -Stage $Stage
            Save-CrewState -State $s -Path $F.state
        }
        (Resolve-Path $copy).Path
    }

    # A copy cut from a commit rather than a branch, recorded with that commit as its base - the way
    # a cold reviewer is dispatched onto the commit under review. It adds nothing of its own unless
    # -Commit says so.
    function New-CommitBaseCopy {
        param($F, [string]$Name, [Parameter(Mandatory)][string]$From, [switch]$Commit)
        $copy = Join-Path $F.repo ".claude\worktrees\$Name"
        Invoke-Git $F.repo worktree add -q -b "worktree-$Name" $copy $From | Out-Null
        if ($Commit) {
            Set-Content -LiteralPath (Join-Path $copy 'review.txt') -Value $Name
            Invoke-Git $copy add -A | Out-Null
            Invoke-Git $copy commit -q -m "review $Name" | Out-Null
        }
        $brief = Join-Path $F.data "$Name\brief.md"
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $brief)
        Set-Content -LiteralPath $brief -Value 'brief'
        $s = Import-CrewState -Path $F.state
        Add-CrewWorker -State $s -WorkerId $Name -Ticket $Name -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree $copy -Branch "worktree-$Name" -Brief $brief -Base $From
        Set-CrewStage -State $s -WorkerId $Name -Stage 'reported'
        Save-CrewState -State $s -Path $F.state
        (Resolve-Path $copy).Path
    }

    # The project tracks .claude/settings.local.json, so the file dispatch writes into every copy
    # reads as a change to a tracked file.
    function Add-TrackedSettings {
        param($F)
        $dir = Join-Path $F.repo '.claude'
        $null = New-Item -ItemType Directory -Force -Path $dir
        Set-Content -LiteralPath (Join-Path $dir 'settings.local.json') -Value '{ "permissions": { "allow": ["Read"] } }'
        Invoke-Git $F.repo add -f '.claude/settings.local.json' | Out-Null
        Invoke-Git $F.repo commit -q -m 'track settings' | Out-Null
        Invoke-Git $F.repo push -q origin main | Out-Null
    }

    # The project neither tracks nor ignores .claude/settings.local.json: this repository's own
    # excludes file is pointed at nothing, so no global ignore on the machine running the suite
    # hides the file dispatch writes.
    function Clear-Ignores {
        param($F)
        Invoke-Git $F.repo config core.excludesFile (Join-Path $F.root 'no-excludes') | Out-Null
    }

    # The settings file dispatch writes into a copy, through dispatch's own writer.
    function Set-DispatchSettings {
        param([string]$Copy)
        $null = Set-WorkerWorkspaceSettings -WorktreePath $Copy -AdditionalDirectories @('D:\briefs\x')
        Join-Path $Copy '.claude\settings.local.json'
    }

    # The fake herdr: one picture, read by the inventories and changed by the closes and stops.
    function Reset-FakeHerdr {
        $script:Herdr = @{
            agents = [System.Collections.Generic.List[object]]::new()
            panes = [System.Collections.Generic.List[object]]::new()
            workspaces = [System.Collections.Generic.List[object]]::new()
            fail = ''
            stops = [System.Collections.Generic.List[string]]::new()
            stopRefuses = $false
        }
    }
    function Add-FakePane {
        param([string]$PaneId, [string]$Cwd, [string]$Workspace = 'w1', [string]$Agent = '', [string]$Label = 'kingshand')
        $script:Herdr.panes.Add([pscustomobject]@{ pane_id = $PaneId; cwd = $Cwd; workspace_id = $Workspace })
        if (-not @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq $Workspace })) {
            $script:Herdr.workspaces.Add([pscustomobject]@{ workspace_id = $Workspace; label = $Label })
        }
        if ($Agent) {
            $script:Herdr.agents.Add([pscustomobject]@{ name = $Agent; pane_id = $PaneId; cwd = $Cwd; workspace_id = $Workspace })
        }
    }
    function Get-FakeInventory {
        param([string]$Field)
        if ($script:Herdr.fail) { return [pscustomobject]@{ ok = $false; $Field = @(); error = $script:Herdr.fail } }
        [pscustomobject]@{ ok = $true; $Field = @($script:Herdr[$Field]); error = '' }
    }
    # The same picture through the three-valued liveness reader cleanup decides on.
    function Get-FakeLiveness {
        if ($script:Herdr.fail) {
            return [pscustomobject]@{ state = 'unknown'; workers = @(); read = 'agents'; evidence = $script:Herdr.fail }
        }
        $w = @($script:Herdr.agents)
        [pscustomobject]@{ state = $(if ($w.Count -gt 0) { 'live' } else { 'none' }); workers = $w; read = ''; evidence = '' }
    }
}

Describe 'Remove-WorkerCopy' {
    BeforeEach {
        Reset-FakeHerdr
        Mock -ModuleName Teardown Get-HerdrLiveness { Get-FakeLiveness }
        Mock -ModuleName Teardown Get-HerdrPaneInventory { Get-FakeInventory 'panes' }
        Mock -ModuleName Teardown Get-HerdrWorkspaceInventory { Get-FakeInventory 'workspaces' }
        Mock -ModuleName Teardown Remove-HerdrPane {
            $gone = @($script:Herdr.panes | Where-Object { $_.pane_id -eq $PaneId })
            foreach ($g in $gone) { $null = $script:Herdr.panes.Remove($g) }
        }
        Mock -ModuleName Teardown Remove-HerdrWorkspace {
            $gone = @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq $WorkspaceId })
            foreach ($g in $gone) { $null = $script:Herdr.workspaces.Remove($g) }
        }
        Mock -ModuleName Teardown Stop-HerdrAgent {
            $script:Herdr.stops.Add($Name)
            if ($script:Herdr.stopRefuses) {
                return [pscustomobject]@{ stopped = $false; paneId = 'p1'; refused = 'prompt-box-not-empty'; promptBox = 'hello' }
            }
            $gone = @($script:Herdr.agents | Where-Object { $_.name -eq $Name })
            foreach ($g in $gone) { $null = $script:Herdr.agents.Remove($g) }
            [pscustomobject]@{ stopped = $true; paneId = 'p1'; refused = ''; promptBox = '' }
        }
        $script:F = New-Fixture
    }

    It 'closes the recorded pane of a worker that has already exited, and removes the copy and branch' {
        $copy = New-WorkerCopy $script:F 'w-exited' -PaneId 'p7' -Push
        # The shell in the pane has moved away, so only the recorded id finds it.
        Add-FakePane -PaneId 'p7' -Cwd 'C:\elsewhere' -Workspace 'w7'

        $r = Remove-WorkerCopy -WorkerId 'w-exited' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Contain 'pane p7'
        $r.removed | Should -Contain 'branch worktree-w-exited'
        @($script:Herdr.panes).Count | Should -Be 0
        Test-Path -LiteralPath $copy | Should -BeFalse
        (Import-CrewState -Path $script:F.state).workers['w-exited'].torn_down_at | Should -Not -BeNullOrEmpty
        $script:Herdr.stops.Count | Should -Be 0 -Because 'no agent was alive, so nothing is stopped'
    }

    It 'leaves a pane that reuses the recorded id somewhere else alone, and still removes the copy' {
        $copy = New-WorkerCopy $script:F 'w-reused' -PaneId 'p9' -Push
        Add-FakePane -PaneId 'p9' -Cwd 'C:\elsewhere' -Workspace 'w9' -Agent 'someone-else'
        $r = Remove-WorkerCopy -WorkerId 'w-reused' -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Not -Contain 'pane p9'
        @($script:Herdr.panes).Count | Should -Be 1
        $script:Herdr.stops.Count | Should -Be 0
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'never closes a pane at the recorded id in a workspace dispatch did not make, nor that workspace' {
        $copy = New-WorkerCopy $script:F 'w-reused-shell' -PaneId 'p11' -Push
        Add-FakePane -PaneId 'p11' -Cwd 'C:\elsewhere' -Workspace 'w11' -Label 'someone-elses'
        $r = Remove-WorkerCopy -WorkerId 'w-reused-shell' -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Not -Contain 'pane p11'
        $r.removed | Should -Not -Contain 'workspace w11'
        @($script:Herdr.panes).Count | Should -Be 1
        @($script:Herdr.workspaces).Count | Should -Be 1
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'keeps the copy rather than throwing when an agent in it has no name' {
        $copy = New-WorkerCopy $script:F 'w-unnamed' -PaneId 'p10' -Push
        Add-FakePane -PaneId 'p10' -Cwd $copy -Workspace 'w10'
        $script:Herdr.agents.Add([pscustomobject]@{ name = ''; pane_id = 'p10'; cwd = $copy; workspace_id = 'w10' })
        $r = Remove-WorkerCopy -WorkerId 'w-unnamed' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*unnamed agent*'
        $script:Herdr.stops.Count | Should -Be 0
        @($script:Herdr.panes).Count | Should -Be 1
        Test-Path -LiteralPath $copy | Should -BeTrue
    }

    It 'finds the pane by its cwd where no pane id was recorded' {
        $copy = New-WorkerCopy $script:F 'w-old' -Push
        Add-FakePane -PaneId 'p3' -Cwd $copy -Workspace 'w3'
        $r = Remove-WorkerCopy -WorkerId 'w-old' -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Contain 'pane p3'
    }

    It 'stops a live agent by the name herdr gave it, found by cwd, never by the dispatched id' {
        $copy = New-WorkerCopy $script:F 'acme-api-a-very-long-worker-name' -Push
        Add-FakePane -PaneId 'p4' -Cwd $copy -Workspace 'w4' -Agent 'acme-api-a-very-long-wor-1a2b3c'
        $r = Remove-WorkerCopy -WorkerId 'acme-api-a-very-long-worker-name' -StatePath $script:F.state
        $script:Herdr.stops | Should -Be @('acme-api-a-very-long-wor-1a2b3c')
        $r.outcome | Should -Be 'removed'
    }

    It 'closes the workspace when the worker''s pane was the last one in it (R10)' {
        $copy = New-WorkerCopy $script:F 'w-ws' -PaneId 'p5' -Push
        Add-FakePane -PaneId 'p5' -Cwd $copy -Workspace 'w5'
        $r = Remove-WorkerCopy -WorkerId 'w-ws' -StatePath $script:F.state
        $r.removed | Should -Contain 'workspace w5'
        @($script:Herdr.workspaces).Count | Should -Be 0
    }

    It 'never closes a workspace that still holds a live agent (R10)' {
        $copy = New-WorkerCopy $script:F 'w-shared' -PaneId 'p6' -Push
        Add-FakePane -PaneId 'p6' -Cwd $copy -Workspace 'w6'
        Add-FakePane -PaneId 'p6b' -Cwd 'C:\other' -Workspace 'w6' -Agent 'someone-else'
        $r = Remove-WorkerCopy -WorkerId 'w-shared' -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Not -Contain 'workspace w6'
        @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq 'w6' }).Count | Should -Be 1
    }

    It 'keeps a copy with uncommitted changes, and touches nothing' {
        $copy = New-WorkerCopy $script:F 'w-dirty' -PaneId 'p8' -Push
        Add-FakePane -PaneId 'p8' -Cwd $copy -Workspace 'w8' -Agent 'w-dirty'
        Set-Content -LiteralPath (Join-Path $copy 'unsaved.txt') -Value 'not committed'

        $r = Remove-WorkerCopy -WorkerId 'w-dirty' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*uncommitted changes*'
        Test-Path -LiteralPath $copy | Should -BeTrue
        $script:Herdr.stops.Count | Should -Be 0
        @($script:Herdr.panes).Count | Should -Be 1
        (Import-CrewState -Path $script:F.state).workers['w-dirty'].Contains('torn_down_at') | Should -BeFalse
    }

    It 'keeps a copy whose commit is on no remote branch, and keeps its branch (R3, R4)' {
        $copy = New-WorkerCopy $script:F 'w-unpushed'
        $r = Remove-WorkerCopy -WorkerId 'w-unpushed' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*1 commits on it are on no remote branch*'
        Test-Path -LiteralPath $copy | Should -BeTrue
        Invoke-Git $script:F.repo branch --list 'worktree-w-unpushed' | Should -Not -BeNullOrEmpty
    }

    It 'does not count the review gate''s own local remote as a remote' {
        $gate = Join-Path $script:F.root 'gate.git'
        $null = & git init --bare -q $gate 2>&1
        Invoke-Git $script:F.repo remote add no-mistakes $gate | Out-Null
        $copy = New-WorkerCopy $script:F 'w-gate'
        Invoke-Git $copy push -q no-mistakes 'worktree-w-gate' | Out-Null
        $r = Remove-WorkerCopy -WorkerId 'w-gate' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
    }

    It 'keeps everything when herdr cannot be read, and says so rather than reading it as no panes' {
        $copy = New-WorkerCopy $script:F 'w-blind' -Push
        $script:Herdr.fail = 'herdr agent list: server_down - from the fake'
        $r = Remove-WorkerCopy -WorkerId 'w-blind' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*herdr could not be read*server_down*'
        Test-Path -LiteralPath $copy | Should -BeTrue
    }

    It 'keeps the copy when the workspace list cannot be read and the recorded pane is still open' {
        $copy = New-WorkerCopy $script:F 'w-nospaces' -PaneId 'p12' -Push
        Add-FakePane -PaneId 'p12' -Cwd 'C:\elsewhere' -Workspace 'w12'
        Mock -ModuleName Teardown Get-HerdrWorkspaceInventory {
            [pscustomobject]@{ ok = $false; workspaces = @(); error = 'herdr workspace list: timeout - from the fake' }
        }

        $r = Remove-WorkerCopy -WorkerId 'w-nospaces' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*recorded pane could not be checked*timeout*'
        @($script:Herdr.panes).Count | Should -Be 1
        Test-Path -LiteralPath $copy | Should -BeTrue
        (Import-CrewState -Path $script:F.state).workers['w-nospaces'].Contains('torn_down_at') | Should -BeFalse
    }

    # A version mismatch throws out of every herdr read rather than answering, and it must come
    # back as a kept copy naming why, not as an exception half way through a cleanup.
    It 'keeps everything when herdr throws, and names the failure' {
        $copy = New-WorkerCopy $script:F 'w-throw' -Push
        Mock -ModuleName Teardown Get-HerdrLiveness { throw 'herdr protocol_mismatch: from the fake' }
        $r = Remove-WorkerCopy -WorkerId 'w-throw' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*protocol_mismatch*'
        Test-Path -LiteralPath $copy | Should -BeTrue
    }

    # Unknown liveness is not "nobody to stop": the copy is kept and the evidence is the reason.
    It 'keeps everything when whether any worker is live is unknown, and names the evidence' {
        $copy = New-WorkerCopy $script:F 'w-unknown' -Push
        Add-FakePane -PaneId 'p13' -Cwd $copy -Workspace 'w13'
        Mock -ModuleName Teardown Get-HerdrLiveness {
            [pscustomobject]@{ state = 'unknown'; workers = @(); read = 'server'
                               evidence = "whether herdr's server is running could not be read - exited 1" }
        }
        $r = Remove-WorkerCopy -WorkerId 'w-unknown' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*could not be read*exited 1*'
        @($script:Herdr.panes).Count | Should -Be 1 -Because 'nothing is closed on an unknown answer'
        Test-Path -LiteralPath $copy | Should -BeTrue
    }

    It 'keeps the copy when a pane does not close, because it may still hold the folder' {
        $copy = New-WorkerCopy $script:F 'w-stuckpane' -PaneId 'p11' -Push
        Add-FakePane -PaneId 'p11' -Cwd $copy -Workspace 'w11'
        Mock -ModuleName Teardown Remove-HerdrPane { }
        $r = Remove-WorkerCopy -WorkerId 'w-stuckpane' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike 'pane p11 did not close*'
        Test-Path -LiteralPath $copy | Should -BeTrue
    }

    It 'keeps a copy whose worker refuses to stop, without closing its pane' {
        $copy = New-WorkerCopy $script:F 'w-box' -Push
        Add-FakePane -PaneId 'p9' -Cwd $copy -Workspace 'w9' -Agent 'w-box'
        $script:Herdr.stopRefuses = $true
        $r = Remove-WorkerCopy -WorkerId 'w-box' -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*prompt-box-not-empty*'
        @($script:Herdr.panes).Count | Should -Be 1
    }

    It 'deletes the folder git dropped but left behind' {
        $copy = New-WorkerCopy $script:F 'w-left' -Push
        # What a cleanup against a held folder leaves: git's record gone, the folder still there.
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $copy 'node_modules\pkg')
        Set-Content -LiteralPath (Join-Path $copy 'node_modules\pkg\index.js') -Value 'x'

        $r = Remove-WorkerCopy -WorkerId 'w-left' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'deletes a leftover folder whose paths are longer than 260 characters' {
        $copy = New-WorkerCopy $script:F 'w-long' -Push
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $deep = Join-Path $copy 'node_modules'
        while ($deep.Length -lt 300) { $deep = Join-Path $deep 'node_modules_nested_package_dir' }
        $null = New-Item -ItemType Directory -Force -Path $deep
        Set-Content -LiteralPath (Join-Path $deep 'f.js') -Value 'x'

        $r = Remove-WorkerCopy -WorkerId 'w-long' -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    # Windows only: an open file there blocks deleting its folder, and macOS and Linux have no such lock.
    It 'reports a leftover folder something still holds as kept with the reason locked, once (R11)' -Skip:(-not $IsWindows) {
        $copy = New-WorkerCopy $script:F 'w-locked' -Push
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $copy 'obj')
        $held = Join-Path $copy 'obj\held.txt'
        Set-Content -LiteralPath $held -Value 'x'
        $fs = [System.IO.File]::Open($held, 'Open', 'Read', 'None')
        try {
            $r = Remove-WorkerCopy -WorkerId 'w-locked' -StatePath $script:F.state
        } finally { $fs.Dispose() }

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike 'locked*'
        $r.removed | Should -Not -Contain "copy $copy"
        (Import-CrewState -Path $script:F.state).workers['w-locked'].Contains('torn_down_at') | Should -BeFalse
    }

    It 'keeps a folder git dropped that still holds a source file, when its worker has not finished' {
        $copy = New-WorkerCopy $script:F 'w-src' -Push
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path $copy
        Set-Content -LiteralPath (Join-Path $copy 'app.ts') -Value 'unsaved work'

        $r = Remove-WorkerCopy -WorkerId 'w-src' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -Be 'unlisted folder still holds files - check it by hand'
        Test-Path -LiteralPath (Join-Path $copy 'app.ts') | Should -BeTrue
    }

    It 'removes a landed worker''s folder git dropped when its branch is all on a remote, source files and all' {
        $copy = New-WorkerCopy $script:F 'w-landed' -Stage 'landed' -Push
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path $copy
        Set-Content -LiteralPath (Join-Path $copy 'app.ts') -Value 'x'
        Set-Content -LiteralPath (Join-Path $copy '.git') -Value 'gitdir: C:\nowhere'

        $r = Remove-WorkerCopy -WorkerId 'w-landed' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'removes a reported worker''s folder git dropped when its branch is all on a remote' {
        $copy = New-WorkerCopy $script:F 'w-rep-dropped' -Stage 'reported' -Push
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path $copy
        Set-Content -LiteralPath (Join-Path $copy 'notes.txt') -Value 'x'

        $r = Remove-WorkerCopy -WorkerId 'w-rep-dropped' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'removes a local-only landed worker merged into its base branch and never pushed, branch and all' {
        $copy = New-WorkerCopy $script:F 'w-merged' -Stage 'landed'
        Invoke-Git $script:F.repo merge -q --ff-only 'worktree-w-merged' | Out-Null

        $r = Remove-WorkerCopy -WorkerId 'w-merged' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        $r.removed | Should -Contain 'branch worktree-w-merged'
        Test-Path -LiteralPath $copy | Should -BeFalse
        Invoke-Git $script:F.repo branch --list 'worktree-w-merged' | Should -BeNullOrEmpty
    }

    It 'keeps a copy whose commit is neither pushed nor merged into its base branch' {
        $copy = New-WorkerCopy $script:F 'w-neither' -Stage 'landed'

        $r = Remove-WorkerCopy -WorkerId 'w-neither' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -Be '1 commits on it are on no remote branch nor merged into its base'
        Test-Path -LiteralPath $copy | Should -BeTrue
        Invoke-Git $script:F.repo branch --list 'worktree-w-neither' | Should -Not -BeNullOrEmpty
    }

    It 'removes a folder git dropped when its landed worker''s branch is merged into the local base' {
        $copy = New-WorkerCopy $script:F 'w-dropped-merged' -Stage 'landed'
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        Invoke-Git $script:F.repo merge -q --ff-only 'worktree-w-dropped-merged' | Out-Null
        $null = New-Item -ItemType Directory -Force -Path $copy
        Set-Content -LiteralPath (Join-Path $copy 'app.ts') -Value 'x'

        $r = Remove-WorkerCopy -WorkerId 'w-dropped-merged' -StatePath $script:F.state

        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $copy | Should -BeFalse
    }

    It 'keeps a landed worker''s folder git dropped when its branch has a commit on no remote' {
        $copy = New-WorkerCopy $script:F 'w-landed-unpushed' -Stage 'landed'
        Invoke-Git $script:F.repo worktree remove $copy | Out-Null
        $null = New-Item -ItemType Directory -Force -Path $copy
        Set-Content -LiteralPath (Join-Path $copy 'app.ts') -Value 'x'

        $r = Remove-WorkerCopy -WorkerId 'w-landed-unpushed' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -Be 'unlisted folder still holds files - check it by hand'
        Test-Path -LiteralPath (Join-Path $copy 'app.ts') | Should -BeTrue
        Invoke-Git $script:F.repo branch --list 'worktree-w-landed-unpushed' | Should -Not -BeNullOrEmpty
    }

    # The review gate rebases a helper's commits before it pushes them, so once the pull request
    # merges, the copy's own commits carry hashes no remote has, though their content is in the
    # base. Cleanup judges those by content.
    Context 'a copy whose commits were rewritten before they landed' {
        BeforeAll {
            # A second commit in the copy, so its own work is two commits touching two files.
            function Add-CopyCommit {
                param([string]$Copy, [string]$File)
                Set-Content -LiteralPath (Join-Path $Copy $File) -Value $File
                Invoke-Git $Copy add -A | Out-Null
                Invoke-Git $Copy commit -q -m "add $File" | Out-Null
            }

            # What the gate and the forge do, in a clone of their own so the project's copy of the
            # base stays stale until cleanup fetches it: the base moves on, the copy's commits are
            # re-applied on top with new hashes, and they land by merge commit or by squash. -Count
            # lands only the first that many of the copy's commits; 0 lands none and only moves the
            # base on.
            function Publish-Rewritten {
                param($F, [string]$Branch, [string]$How = 'merge', [int]$Count = -1)
                $clone = Join-Path $F.root ('gate-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
                $null = & git clone -q -b main (Join-Path $F.root 'remote.git') $clone 2>&1
                Invoke-Git $clone config user.email 'g@example.com' | Out-Null
                Invoke-Git $clone config user.name 'gate' | Out-Null
                Set-Content -LiteralPath (Join-Path $clone 'other.txt') -Value 'someone else'
                Invoke-Git $clone add -A | Out-Null
                Invoke-Git $clone commit -q -m 'the base moves on' | Out-Null
                Invoke-Git $clone fetch -q $F.repo $Branch | Out-Null
                $own = @(Invoke-Git $clone rev-list --reverse 'origin/main..FETCH_HEAD')
                if ($Count -ge 0) { $own = @($own | Select-Object -First $Count) }
                if ($own.Count -gt 0) {
                    Invoke-Git $clone checkout -q -b gate | Out-Null
                    foreach ($c in $own) { Invoke-Git $clone cherry-pick $c | Out-Null }
                    Invoke-Git $clone checkout -q main | Out-Null
                    if ($How -eq 'squash') {
                        Invoke-Git $clone merge -q --squash gate | Out-Null
                        Invoke-Git $clone commit -q -m 'the pull request, squashed' | Out-Null
                    } else {
                        Invoke-Git $clone merge -q --no-ff -m 'Merge the pull request' gate | Out-Null
                    }
                }
                Invoke-Git $clone push -q origin main | Out-Null
            }
        }

        It 'removes a copy whose two commits were rewritten and merged by a merge commit, branch and all' {
            $copy = New-WorkerCopy $script:F 'w-rewritten' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-rewritten'

            $r = Remove-WorkerCopy -WorkerId 'w-rewritten' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            $r.removed | Should -Contain 'branch worktree-w-rewritten'
            Test-Path -LiteralPath $copy | Should -BeFalse
            Invoke-Git $script:F.repo branch --list 'worktree-w-rewritten' | Should -BeNullOrEmpty
        }

        It 'removes a copy whose two commits landed squashed into one' {
            $copy = New-WorkerCopy $script:F 'w-squashed' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-squashed' -How 'squash'

            $r = Remove-WorkerCopy -WorkerId 'w-squashed' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'removes a local-only copy whose rewritten commits were merged into its local base' {
            Invoke-Git $script:F.repo remote remove origin | Out-Null
            $copy = New-WorkerCopy $script:F 'w-local-rewritten' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            $repo = $script:F.repo
            Set-Content -LiteralPath (Join-Path $repo 'other.txt') -Value 'someone else'
            Invoke-Git $repo add -A | Out-Null
            Invoke-Git $repo commit -q -m 'the base moves on' | Out-Null
            Invoke-Git $repo checkout -q -b gate | Out-Null
            foreach ($c in @(Invoke-Git $repo rev-list --reverse 'gate..worktree-w-local-rewritten')) {
                Invoke-Git $repo cherry-pick $c | Out-Null
            }
            Invoke-Git $repo checkout -q main | Out-Null
            Invoke-Git $repo merge -q --no-ff -m 'Merge the work' gate | Out-Null
            # Spelled out: a bare -D would bind to Invoke-Git's own -Dir.
            Invoke-Git $repo branch --delete --force gate | Out-Null

            (Remove-WorkerCopy -WorkerId 'w-local-rewritten' -StatePath $script:F.state).outcome | Should -Be 'removed'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'keeps a copy with one commit landed and one not, and its branch' {
            $copy = New-WorkerCopy $script:F 'w-partly' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-partly' -Count 1

            $r = Remove-WorkerCopy -WorkerId 'w-partly' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -Be '1 commits on it are on no remote branch nor merged into its base'
            Test-Path -LiteralPath $copy | Should -BeTrue
            Invoke-Git $script:F.repo branch --list 'worktree-w-partly' | Should -Not -BeNullOrEmpty
        }

        It 'keeps a copy none of whose commits landed while the base moved on' {
            $copy = New-WorkerCopy $script:F 'w-never' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-never' -Count 0

            $r = Remove-WorkerCopy -WorkerId 'w-never' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -Be '2 commits on it are on no remote branch nor merged into its base'
            Test-Path -LiteralPath $copy | Should -BeTrue
        }

        It 'keeps a copy whose landed work is followed by a commit that touches no path' {
            $copy = New-WorkerCopy $script:F 'w-empty' -Stage 'landed'
            Publish-Rewritten $script:F 'worktree-w-empty'
            Invoke-Git $copy commit -q --allow-empty -m 'nothing' | Out-Null

            $r = Remove-WorkerCopy -WorkerId 'w-empty' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -Be '1 commits on it are on no remote branch nor merged into its base'
        }

        It 'removes a landed worker''s folder git dropped when its rewritten branch landed by content' {
            $copy = New-WorkerCopy $script:F 'w-dropped-rewritten' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-dropped-rewritten'
            Invoke-Git $script:F.repo worktree remove $copy | Out-Null
            $null = New-Item -ItemType Directory -Force -Path $copy
            Set-Content -LiteralPath (Join-Path $copy 'app.ts') -Value 'x'

            $r = Remove-WorkerCopy -WorkerId 'w-dropped-rewritten' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            $r.removed | Should -Contain 'branch worktree-w-dropped-rewritten'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'keeps a copy whose base cannot be fetched, naming why, even where its work did land' {
            $copy = New-WorkerCopy $script:F 'w-unreadable' -Stage 'landed'
            Add-CopyCommit $copy 'second.txt'
            Publish-Rewritten $script:F 'worktree-w-unreadable'
            Invoke-Git $script:F.repo remote set-url origin (Join-Path $script:F.root 'gone.git') | Out-Null

            $r = Remove-WorkerCopy -WorkerId 'w-unreadable' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike 'its base origin/main could not be fetched (*) - whether its commits already landed is unread, so it is kept'
            Test-Path -LiteralPath $copy | Should -BeTrue
            Invoke-Git $script:F.repo branch --list 'worktree-w-unreadable' | Should -Not -BeNullOrEmpty
        }
    }

    # A cold reviewer is cut from the commit under review, which is usually the helper's own and on
    # no remote yet. That commit is the reviewer's base, never its own work.
    Context 'a copy whose base is a commit id' {
        It 'removes a reviewer copy cut from a commit on no remote, branch and all, and leaves the helper alone' {
            $helper = New-WorkerCopy $script:F 'w-helper'
            $sha = "$(Invoke-Git $helper rev-parse HEAD)".Trim()
            $copy = New-CommitBaseCopy $script:F 'w-helper-review' -From $sha

            $r = Remove-WorkerCopy -WorkerId 'w-helper-review' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            $r.removed | Should -Contain 'branch worktree-w-helper-review'
            Test-Path -LiteralPath $copy | Should -BeFalse
            Test-Path -LiteralPath $helper | Should -BeTrue
            "$(Invoke-Git $script:F.repo rev-parse 'worktree-w-helper')".Trim() | Should -Be $sha
        }

        It 'removes a copy cut from a commit id in a repository with no remote at all' {
            Invoke-Git $script:F.repo remote remove origin | Out-Null
            $helper = New-WorkerCopy $script:F 'w-noremote'
            $sha = "$(Invoke-Git $helper rev-parse HEAD)".Trim()
            $copy = New-CommitBaseCopy $script:F 'w-noremote-review' -From $sha

            $r = Remove-WorkerCopy -WorkerId 'w-noremote-review' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'removes a copy whose base is an abbreviated commit id' {
            $helper = New-WorkerCopy $script:F 'w-short'
            $sha = "$(Invoke-Git $helper rev-parse --short HEAD)".Trim()
            $copy = New-CommitBaseCopy $script:F 'w-short-review' -From $sha

            (Remove-WorkerCopy -WorkerId 'w-short-review' -StatePath $script:F.state).outcome | Should -Be 'removed'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'removes a copy whose base is a local branch in a repository with no remote' {
            Invoke-Git $script:F.repo remote remove origin | Out-Null
            $copy = New-CommitBaseCopy $script:F 'w-branch-base' -From 'main'

            (Remove-WorkerCopy -WorkerId 'w-branch-base' -StatePath $script:F.state).outcome | Should -Be 'removed'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'keeps a copy cut from a commit id that adds a commit of its own on no remote, and its branch' {
            $helper = New-WorkerCopy $script:F 'w-own'
            $sha = "$(Invoke-Git $helper rev-parse HEAD)".Trim()
            $copy = New-CommitBaseCopy $script:F 'w-own-review' -From $sha -Commit

            $r = Remove-WorkerCopy -WorkerId 'w-own-review' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -Be '1 commits on it are on no remote branch nor merged into its base'
            Test-Path -LiteralPath $copy | Should -BeTrue
            Invoke-Git $script:F.repo branch --list 'worktree-w-own-review' | Should -Not -BeNullOrEmpty
        }

        It 'never reads a symbolic name like HEAD as a base that vouches for the copy''s own commits' {
            $copy = New-WorkerCopy $script:F 'w-headbase' -NoRecord
            $s = Import-CrewState -Path $script:F.state
            Add-CrewWorker -State $s -WorkerId 'w-headbase' -Ticket 'w-headbase' -Kind 'adhoc' -Repo 'acme-api' `
                           -Worktree $copy -Branch 'worktree-w-headbase' -Brief 'b' -Base 'HEAD'
            Save-CrewState -State $s -Path $script:F.state

            $r = Remove-WorkerCopy -WorkerId 'w-headbase' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '1 commits on it*'
        }

        It 'keeps a copy whose base names no commit, counting only what is on a remote' {
            $copy = New-WorkerCopy $script:F 'w-badbase' -NoRecord
            $s = Import-CrewState -Path $script:F.state
            Add-CrewWorker -State $s -WorkerId 'w-badbase' -Ticket 'w-badbase' -Kind 'adhoc' -Repo 'acme-api' `
                           -Worktree $copy -Branch 'worktree-w-badbase' -Brief 'b' -Base 'deadbeefdeadbeef'
            Save-CrewState -State $s -Path $script:F.state

            $r = Remove-WorkerCopy -WorkerId 'w-badbase' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '1 commits on it*'
        }
    }

    # Dispatch writes .claude/settings.local.json into every copy. In a project that tracks that
    # file, dispatch's own write is a change to a tracked file.
    Context 'the settings file dispatch writes' {
        It 'restores a tracked settings file dispatch wrote, and removes the copy' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-tracked' -Push
            $null = Set-DispatchSettings $copy

            $r = Remove-WorkerCopy -WorkerId 'w-tracked' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            $r.removed | Should -Contain 'settings .claude/settings.local.json restored to what the project tracks'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'removes an untracked settings file dispatch wrote where the project does not ignore it' {
            Clear-Ignores $script:F
            $copy = New-WorkerCopy $script:F 'w-untracked' -Push
            $null = Set-DispatchSettings $copy

            $r = Remove-WorkerCopy -WorkerId 'w-untracked' -StatePath $script:F.state

            $r.outcome | Should -Be 'removed'
            $r.removed | Should -Contain 'settings .claude/settings.local.json deleted, as the project does not track it'
            Test-Path -LiteralPath $copy | Should -BeFalse
        }

        It 'keeps a copy whose worker changed the settings file dispatch wrote, and leaves the file as it is' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-changed' -Push
            $file = Set-DispatchSettings $copy
            Add-Content -LiteralPath $file -Value ' '
            $before = Get-FileHash -LiteralPath $file

            $r = Remove-WorkerCopy -WorkerId 'w-changed' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '*settings.local.json was changed after dispatch wrote it*'
            (Get-FileHash -LiteralPath $file).Hash | Should -Be $before.Hash
        }

        It 'keeps a copy whose untracked settings file the worker changed' {
            Clear-Ignores $script:F
            $copy = New-WorkerCopy $script:F 'w-changed-untracked' -Push
            $file = Set-DispatchSettings $copy
            Set-Content -LiteralPath $file -Value '{}'

            $r = Remove-WorkerCopy -WorkerId 'w-changed-untracked' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '*settings.local.json was changed after dispatch wrote it*'
            Test-Path -LiteralPath $file | Should -BeTrue
        }

        It 'keeps a copy whose tracked settings file has no record of what dispatch wrote' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-norecord' -Push
            Set-Content -LiteralPath (Join-Path $copy '.claude\settings.local.json') -Value '{}'

            $r = Remove-WorkerCopy -WorkerId 'w-norecord' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '*no record says what dispatch wrote*'
            Test-Path -LiteralPath $copy | Should -BeTrue
        }

        It 'keeps a copy whose record of what dispatch wrote cannot be read, and says why' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-badrecord' -Push
            $null = Set-DispatchSettings $copy
            $record = Get-WorkerSettingsRecordPath -WorktreePath $copy
            Set-Content -LiteralPath $record.path -Value 'not json'

            $r = Remove-WorkerCopy -WorkerId 'w-badrecord' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '*record of what dispatch wrote*could not be read*'
            Test-Path -LiteralPath $copy | Should -BeTrue
        }

        It 'keeps a copy whose worker staged a change to the settings file' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-staged' -Push
            $null = Set-DispatchSettings $copy
            Invoke-Git $copy add -f '.claude/settings.local.json' | Out-Null

            $r = Remove-WorkerCopy -WorkerId 'w-staged' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -BeLike '*settings.local.json*staged*'
        }

        It 'still keeps a copy with another uncommitted change beside dispatch''s settings file' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-both' -Push
            $file = Set-DispatchSettings $copy
            $written = Get-FileHash -LiteralPath $file
            Set-Content -LiteralPath (Join-Path $copy 'unsaved.txt') -Value 'x'

            $r = Remove-WorkerCopy -WorkerId 'w-both' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            $r.kept[0].why | Should -Be 'it has uncommitted changes (1 paths)'
            (Get-FileHash -LiteralPath $file).Hash | Should -Be $written.Hash -Because 'nothing is touched on a refusal'
        }

        It 'leaves dispatch''s settings file in place while a worker that will not stop runs under it' {
            Add-TrackedSettings $script:F
            $copy = New-WorkerCopy $script:F 'w-live' -Push
            $file = Set-DispatchSettings $copy
            $written = Get-FileHash -LiteralPath $file
            Add-FakePane -PaneId 'p12' -Cwd $copy -Workspace 'w12' -Agent 'w-live'
            $script:Herdr.stopRefuses = $true

            $r = Remove-WorkerCopy -WorkerId 'w-live' -StatePath $script:F.state

            $r.outcome | Should -Be 'kept'
            (Get-FileHash -LiteralPath $file).Hash | Should -Be $written.Hash
        }
    }

    # The one destination this module deletes is a folder directly under a project's
    # .claude\worktrees. A record pointing anywhere else - a hand-edited one, an old shape - is
    # refused by its path before anything is read or removed.
    It 'never deletes a recorded copy outside a project''s .claude\worktrees folder' {
        $elsewhere = Join-Path $script:F.root 'not-a-worker-copy'
        $null = New-Item -ItemType Directory -Force -Path $elsewhere
        Set-Content -LiteralPath (Join-Path $elsewhere 'keep.txt') -Value 'x'
        $s = Import-CrewState -Path $script:F.state
        Add-CrewWorker -State $s -WorkerId 'w-odd' -Ticket 'w-odd' -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree $elsewhere -Branch 'main' -Brief 'b'
        Save-CrewState -State $s -Path $script:F.state

        $r = Remove-WorkerCopy -WorkerId 'w-odd' -StatePath $script:F.state

        $r.outcome | Should -Be 'kept'
        $r.kept[0].why | Should -BeLike '*not under a project*'
        Test-Path -LiteralPath (Join-Path $elsewhere 'keep.txt') | Should -BeTrue
        Invoke-Git $script:F.repo branch --list main | Should -Not -BeNullOrEmpty
    }

    It 'throws for a worker crew.json does not know' {
        { Remove-WorkerCopy -WorkerId 'nobody' -StatePath $script:F.state } | Should -Throw '*nothing recorded*'
    }

    It 'sends a checkout worker to Stop-CheckoutWorker and never to the copy path (R3)' {
        $s = Import-CrewState -Path $script:F.state
        Add-CrewWorker -State $s -WorkerId 'w-co' -Ticket 'w-co' -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree $script:F.repo -Branch 'feature-x' -Brief 'b' -InCheckout -SettingsRecord 'rec.json'
        Save-CrewState -State $s -Path $script:F.state
        Mock -ModuleName Teardown Stop-CheckoutWorker { [pscustomobject]@{ stopped = $true; paneRemoved = $true; settings = 'restored' } }

        $r = Remove-WorkerCopy -WorkerId 'w-co' -StatePath $script:F.state

        Should -Invoke -ModuleName Teardown Stop-CheckoutWorker -Times 1 -ParameterFilter { $RecordPath -eq 'rec.json' -and $EndSession }
        $r.outcome | Should -Be 'removed'
        Test-Path -LiteralPath $script:F.repo | Should -BeTrue
    }
}

# Every committed change gets a cold reviewer, recorded as `<id>-review` with its own copy and
# agent. These run the real cleanup and the real close-out against real git, with herdr faked and
# the forge and the queue answered at close-out's own boundaries.
Describe 'the cold reviewer goes with its helper' {
    BeforeAll {
        Import-Module "$PSScriptRoot\..\bin\ColdReview.psm1" -Force
        Import-Module "$PSScriptRoot\..\bin\CloseOut.psm1" -Force

        # A helper whose change was pushed and reviewed cold: the reviewer staged by the cold
        # review's own call, its copy cut from the commit under review the way dispatch cuts it, and
        # recorded as `<id>-review`. -HandBack writes the reviewer's findings and hands them back
        # through Complete-ColdReview, as the Hand does once the reviewer settles.
        function New-ReviewedHelper {
            param($F, [string]$Name, [switch]$HandBack, [string]$PaneId = '')
            $helper = New-WorkerCopy $F $Name -Push -PaneId $PaneId
            $brief = Join-Path $F.data "$Name\brief.md"
            Set-Content -LiteralPath $brief -Value @("# $Name", '', '## Goal', 'A change.', '',
                                                     '## Requirements', '1. It works.')
            $sha = "$(Invoke-Git $helper rev-parse HEAD)".Trim()
            $reviewDir = Join-Path $F.data "$Name-review"
            $null = New-ColdReviewStage -Name "$Name-review" -ReviewDirectory $reviewDir -RepoPath $F.repo `
                        -Base 'main' -Head $sha -BriefPath $brief
            $reviewer = New-CommitBaseCopy $F "$Name-review" -From $sha
            if ($HandBack) { Complete-Review $F $Name }
            [pscustomobject]@{ id = $Name; rid = "$Name-review"; helper = $helper; reviewer = $reviewer; sha = $sha }
        }
        function Complete-Review {
            param($F, [string]$Name)
            $reviewDir = Join-Path $F.data "$Name-review"
            $report = Join-Path $reviewDir 'report.md'
            Set-Content -LiteralPath $report -Value @('# Findings', '', 'verdict: clear')
            $staged = (Get-Item -LiteralPath (Join-Path $reviewDir 'read-first\request.md')).LastWriteTimeUtc
            (Get-Item -LiteralPath $report).LastWriteTimeUtc = $staged.AddMinutes(1)
            $null = Complete-ColdReview -Worker $Name -DataPath $F.data 3>$null
        }
        # The reviewer's agent, live in its own copy, in the state herdr reports.
        function Add-ReviewerAgent {
            param($W, [string]$Status)
            Add-FakePane -PaneId "p-$($W.rid)" -Cwd $W.reviewer -Workspace "ws-$($W.rid)" -Agent $W.rid
            $script:Herdr.agents[$script:Herdr.agents.Count - 1] |
                Add-Member -NotePropertyName agent_status -NotePropertyValue $Status
        }
        function Get-Record { param($F, [string]$Id) (Import-CrewState -Path $F.state).workers[$Id] }
        function Test-TornDown {
            param($F, [string]$Id)
            $rec = Get-Record $F $Id
            [bool]($rec.ContainsKey('torn_down_at') -and "$($rec.torn_down_at)")
        }
    }

    BeforeEach {
        Reset-FakeHerdr
        Mock -ModuleName Teardown Get-HerdrLiveness { Get-FakeLiveness }
        Mock -ModuleName Teardown Get-HerdrPaneInventory { Get-FakeInventory 'panes' }
        Mock -ModuleName Teardown Get-HerdrWorkspaceInventory { Get-FakeInventory 'workspaces' }
        Mock -ModuleName Teardown Remove-HerdrPane {
            $gone = @($script:Herdr.panes | Where-Object { $_.pane_id -eq $PaneId })
            foreach ($g in $gone) { $null = $script:Herdr.panes.Remove($g) }
        }
        Mock -ModuleName Teardown Remove-HerdrWorkspace {
            $gone = @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq $WorkspaceId })
            foreach ($g in $gone) { $null = $script:Herdr.workspaces.Remove($g) }
        }
        Mock -ModuleName Teardown Stop-HerdrAgent {
            $script:Herdr.stops.Add($Name)
            $gone = @($script:Herdr.agents | Where-Object { $_.name -eq $Name })
            foreach ($g in $gone) { $null = $script:Herdr.agents.Remove($g) }
            [pscustomobject]@{ stopped = $true; paneId = 'p1'; refused = ''; promptBox = '' }
        }
        # The screen-corrected state: herdr's own word, unless the fake says a prompt is showing.
        $script:Prompting = @()
        Mock -ModuleName Teardown Get-HerdrAgentState {
            if ($script:Prompting -contains $Name) { return 'blocked' }
            $a = @($script:Herdr.agents | Where-Object { $_.name -eq $Name }) | Select-Object -First 1
            if (-not $a -or -not $a.PSObject.Properties['agent_status']) { return $null }
            $a.agent_status
        }
        $script:Url = 'https://github.com/acme/acme-api/pull/7'
        Mock -ModuleName CloseOut Invoke-CloseOutGh {
            $body = @{ state = 'MERGED'; mergedAt = '2026-01-02T03:04:05Z'; mergeCommit = @{ oid = ('b' * 40) } }
            [pscustomobject]@{ ok = $true; text = ($body | ConvertTo-Json -Depth 4); error = '' }
        }
        Mock -ModuleName CloseOut Invoke-CloseOutTasksAxi { [pscustomobject]@{ ok = $true; text = ''; error = '' } }
        $script:F = New-Fixture
    }

    # Verify first: what a merge close-out does to the reviewer. Before this change the helper went
    # and the reviewer's agent, pane, copy, branch and record all stayed.
    It 'a merge close-out cleans up the helper''s reviewer as well - agent, pane, copy, branch and record' {
        $w = New-ReviewedHelper $script:F 'w-rv' -HandBack
        Add-FakePane -PaneId 'p21' -Cwd $w.reviewer -Workspace 'w21' -Agent 'w-rv-review'
        $script:Herdr.agents[0] | Add-Member -NotePropertyName agent_status -NotePropertyValue 'idle'

        $c = Complete-MergeCloseOut -WorkerId $w.id -PullRequest $script:Url -StatePath $script:F.state -Root $script:F.root

        $c.outcome | Should -Be 'landed'
        $c.cleanup.outcome | Should -Be 'removed'
        $c.reviewer.status | Should -Be 'removed'
        $c.reviewer.id | Should -Be 'w-rv-review'
        $script:Herdr.stops | Should -Be @('w-rv-review')
        @($script:Herdr.panes).Count | Should -Be 0
        Test-Path -LiteralPath $w.reviewer | Should -BeFalse
        Invoke-Git $script:F.repo branch --list 'worktree-w-rv-review' | Should -BeNullOrEmpty
        Test-TornDown $script:F 'w-rv-review' | Should -BeTrue
    }

    # The four reviewers left running for hours were behind helpers cleaned up at `ready`, before
    # the merge, so close-out's own cleanup never ran for them.
    It 'a merge close-out cleans up the reviewer of a helper already cleaned up at ready' {
        $w = New-ReviewedHelper $script:F 'w-early' -HandBack
        Add-ReviewerAgent $w 'idle'
        $s = Import-CrewState -Path $script:F.state
        Set-CrewTornDown -State $s -WorkerId $w.id
        Save-CrewState -State $s -Path $script:F.state

        $c = Complete-MergeCloseOut -WorkerId $w.id -PullRequest $script:Url -StatePath $script:F.state -Root $script:F.root

        $c.cleanupSkipped | Should -BeLike 'already cleaned up*'
        $c.reviewer.status | Should -Be 'removed'
        Test-Path -LiteralPath $w.reviewer | Should -BeFalse
        Test-TornDown $script:F $w.rid | Should -BeTrue
    }

    It 'leaves a reviewer still working alone, naming why, while its helper is cleaned up' {
        $w = New-ReviewedHelper $script:F 'w-busy' -HandBack
        Add-ReviewerAgent $w 'working'

        $c = Complete-MergeCloseOut -WorkerId $w.id -PullRequest $script:Url -StatePath $script:F.state -Root $script:F.root

        $c.cleanup.outcome | Should -Be 'removed'
        $c.reviewer.status | Should -Be 'left'
        $c.reviewer.detail | Should -BeLike '*still working - herdr reports it working'
        $c.reviewer.cleanup | Should -BeNullOrEmpty
        $script:Herdr.stops.Count | Should -Be 0
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
        Test-TornDown $script:F $w.rid | Should -BeFalse
    }

    It 'leaves a reviewer herdr reports blocked alone - only idle or done is finished' {
        $w = New-ReviewedHelper $script:F 'w-blocked' -HandBack
        Add-ReviewerAgent $w 'blocked'
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*herdr reports it blocked'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'cleans up a reviewer herdr reports done' {
        $w = New-ReviewedHelper $script:F 'w-done' -HandBack
        Add-ReviewerAgent $w 'done'
        (Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state).reviewer.status | Should -Be 'removed'
        Test-Path -LiteralPath $w.reviewer | Should -BeFalse
    }

    It 'cleans up a reviewer whose agent is already gone' {
        $w = New-ReviewedHelper $script:F 'w-gone' -HandBack
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'removed'
        $r.reviewer.detail | Should -BeLike 'w-gone-review cleaned up:*'
        Test-Path -LiteralPath $w.reviewer | Should -BeFalse
    }

    It 'leaves a reviewer alone, saying so, where herdr cannot be read' {
        $w = New-ReviewedHelper $script:F 'w-blind' -HandBack
        $s = Import-CrewState -Path $script:F.state
        Set-CrewTornDown -State $s -WorkerId $w.id
        Save-CrewState -State $s -Path $script:F.state
        $script:Herdr.fail = 'herdr is down from the fake'
        $r = [pscustomobject]@{ reviewer = (Remove-ColdReviewer -WorkerId $w.id -StatePath $script:F.state) }
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*its state could not be read - herdr is down from the fake'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'leaves a reviewer alone, saying so, where herdr gives no state for its agent' {
        $w = New-ReviewedHelper $script:F 'w-nostatus' -HandBack
        Add-ReviewerAgent $w ''
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*its state could not be read - herdr gave no state for its agent'
    }

    It 'leaves a reviewer alone, saying so, where its state read throws' {
        $w = New-ReviewedHelper $script:F 'w-statethrows' -HandBack
        Add-ReviewerAgent $w 'idle'
        Mock -ModuleName Teardown Get-HerdrAgentState { throw 'agent read failed from the fake' }
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*its state could not be read - agent read failed from the fake'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'leaves a reviewer herdr calls idle alone while a prompt is showing on its screen' {
        $w = New-ReviewedHelper $script:F 'w-prompt' -HandBack
        Add-ReviewerAgent $w 'idle'
        $script:Prompting = @($w.rid)
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*herdr reports it blocked'
        $script:Herdr.stops.Count | Should -Be 0
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'never cleans up a reviewer whose findings have not been handed back' {
        $w = New-ReviewedHelper $script:F 'w-unread'
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*no result has been handed back for*never cleaned up before that'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
        Test-TornDown $script:F $w.rid | Should -BeFalse
    }

    It 'never cleans up a reviewer whose handed-back result is for another commit' {
        $w = New-ReviewedHelper $script:F 'w-stale' -HandBack
        $result = Join-Path $script:F.data "$($w.id)\review-result.md"
        (Get-Content -LiteralPath $result) -replace '^head: .*$', "head: $('c' * 40)" | Set-Content -LiteralPath $result
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*for another commit*'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'never reads a skip as a reviewer''s findings handed back' {
        $w = New-ReviewedHelper $script:F 'w-skipverdict' -HandBack
        $result = Join-Path $script:F.data "$($w.id)\review-result.md"
        (Get-Content -LiteralPath $result) -replace '^verdict: .*$', 'verdict: skipped' | Set-Content -LiteralPath $result
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*carries skipped*'
    }

    It 'leaves a reviewer alone, naming the failed read, where its staged request is gone' {
        $w = New-ReviewedHelper $script:F 'w-nostage' -HandBack
        Remove-Item -LiteralPath (Join-Path $script:F.data "$($w.rid)\read-first\request.md")
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*could not be read (no staged review request is at*'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'leaves a reviewer alone, naming the failed read, where the helper''s result is not the review''s own' {
        $w = New-ReviewedHelper $script:F 'w-foreign' -HandBack
        Set-Content -LiteralPath (Join-Path $script:F.data "$($w.id)\review-result.md") -Value 'somebody else''s file'
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*could not be read*does not open with*'
    }

    It 'leaves a reviewer alone, naming the failed read, where the helper''s result is locked' {
        $w = New-ReviewedHelper $script:F 'w-locked-result' -HandBack
        $result = Join-Path $script:F.data "$($w.id)\review-result.md"
        $lock = [System.IO.File]::Open($result, 'Open', 'Read', 'None')
        try { $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state } finally { $lock.Dispose() }
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*handed-back result could not be read*'
    }

    It 'keeps a reviewer copy holding a change of its own, through the same refusals as any copy' {
        $w = New-ReviewedHelper $script:F 'w-dirtyrv' -HandBack
        Set-Content -LiteralPath (Join-Path $w.reviewer 'scratch.txt') -Value 'x'
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.reviewer.status | Should -Be 'kept'
        $r.reviewer.detail | Should -BeLike '*uncommitted changes*'
        $r.reviewer.cleanup.outcome | Should -Be 'kept'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
        Test-TornDown $script:F $w.rid | Should -BeFalse
    }

    It 'leaves the reviewer with a helper the cleanup kept' {
        $w = New-ReviewedHelper $script:F 'w-keephelper' -HandBack
        Set-Content -LiteralPath (Join-Path $w.helper 'unsaved.txt') -Value 'x'
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.outcome | Should -Be 'kept'
        $r.reviewer.status | Should -Be 'left'
        $r.reviewer.detail | Should -BeLike '*its helper w-keephelper was kept*'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    # Step 8b's cleanup of work that delivered only a report - review-only, or a read-only
    # investigation - is the same Remove-WorkerCopy, so its reviewer goes the same way.
    It 'cleans up the reviewer of work closed out as reported, with no merge' {
        $w = New-ReviewedHelper $script:F 'w-reported' -HandBack
        $s = Import-CrewState -Path $script:F.state
        Set-CrewStage -State $s -WorkerId $w.id -Stage 'reported'
        Save-CrewState -State $s -Path $script:F.state
        $r = Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state
        $r.outcome | Should -Be 'removed'
        $r.reviewer.status | Should -Be 'removed'
        Test-Path -LiteralPath $w.reviewer | Should -BeFalse
    }

    It 'answers none for a helper with no reviewer recorded, and never looks for a folder' {
        $copy = New-WorkerCopy $script:F 'w-solo' -Push
        # A folder named like a reviewer, with no record, is not a reviewer.
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $script:F.repo '.claude\worktrees\w-solo-review')
        $r = Remove-WorkerCopy -WorkerId 'w-solo' -StatePath $script:F.state
        $r.reviewer.status | Should -Be 'none'
        $r.reviewer.id | Should -Be 'w-solo-review'
        Test-Path -LiteralPath (Join-Path $script:F.repo '.claude\worktrees\w-solo-review') | Should -BeTrue
    }

    It 'answers already-removed for a reviewer whose cleanup already finished' {
        $w = New-ReviewedHelper $script:F 'w-twice' -HandBack
        $s = Import-CrewState -Path $script:F.state
        Set-CrewTornDown -State $s -WorkerId $w.rid
        Save-CrewState -State $s -Path $script:F.state
        (Remove-WorkerCopy -WorkerId $w.id -StatePath $script:F.state).reviewer.status | Should -Be 'already-removed'
    }

    It 'leaves the reviewer with a helper close-out did not clean up on an open hold' {
        $w = New-ReviewedHelper $script:F 'w-parked' -HandBack
        $s = Import-CrewState -Path $script:F.state
        Set-CrewWaitingOn -State $s -WorkerId $w.id -HoldKey 'w-parked-decision'
        Save-CrewState -State $s -Path $script:F.state
        Mock -ModuleName CloseOut Invoke-CloseOutTasksAxi {
            if ($Arguments[0] -eq 'show') {
                return [pscustomobject]@{ ok = $true; error = ''
                    text = "task:`n  id: w-parked-decision`n  title: a decision`n  state: open`n" }
            }
            [pscustomobject]@{ ok = $true; text = ''; error = '' }
        }

        $c = Complete-MergeCloseOut -WorkerId $w.id -PullRequest $script:Url -StatePath $script:F.state -Root $script:F.root

        $c.cleanupSkipped | Should -BeLike 'parked on hold*'
        $c.reviewer.status | Should -Be 'left'
        $c.reviewer.detail | Should -BeLike '*its helper w-parked was not cleaned up'
        Test-Path -LiteralPath $w.reviewer | Should -BeTrue
    }

    It 'throws for a helper crew.json does not know' {
        { Remove-ColdReviewer -WorkerId 'nobody' -StatePath $script:F.state } | Should -Throw '*no reviewer recorded for it*'
    }

    It 'reads the installation''s own crew record when no path is passed' {
        $w = New-ReviewedHelper $script:F 'w-default' -HandBack
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $script:F.root
            (Remove-ColdReviewer -WorkerId $w.id).status | Should -Be 'removed'
        } finally { $env:KINGSHAND_HOME = $saved }
    }
}

Describe 'Get-WorkerLeftovers, Format-WorkerLeftovers and Invoke-WorkerSweep' {
    BeforeEach {
        Reset-FakeHerdr
        Mock -ModuleName Teardown Get-HerdrLiveness { Get-FakeLiveness }
        Mock -ModuleName Teardown Get-HerdrPaneInventory { Get-FakeInventory 'panes' }
        Mock -ModuleName Teardown Get-HerdrWorkspaceInventory { Get-FakeInventory 'workspaces' }
        Mock -ModuleName Teardown Remove-HerdrPane {
            $gone = @($script:Herdr.panes | Where-Object { $_.pane_id -eq $PaneId })
            foreach ($g in $gone) { $null = $script:Herdr.panes.Remove($g) }
        }
        Mock -ModuleName Teardown Remove-HerdrWorkspace {
            $gone = @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq $WorkspaceId })
            foreach ($g in $gone) { $null = $script:Herdr.workspaces.Remove($g) }
        }
        Mock -ModuleName Teardown Stop-HerdrAgent { [pscustomobject]@{ stopped = $true; paneId = $null; refused = ''; promptBox = '' } }
        $script:F = New-Fixture
        $script:Paths = @{ RegistryPath = $script:F.registry; StatePath = $script:F.state; DataPath = $script:F.data }
    }

    It 'counts nothing and prints no line when nothing is left over' {
        $l = Get-WorkerLeftovers @script:Paths
        @($l.copies).Count | Should -Be 0
        $null -eq $l.copies | Should -BeFalse -Because 'an empty list is a count of zero, and $null would mean unreadable'
        Format-WorkerLeftovers -Leftovers $l | Should -Be ''
    }

    It 'counts a dispatched folder git dropped, a finished worker''s copy, dead panes and empty workspaces' {
        $left = New-WorkerCopy $script:F 'w-dropped' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $left 'bin')
        $done = New-WorkerCopy $script:F 'w-done' -Stage 'landed' -Push
        $null = New-WorkerCopy $script:F 'w-busy' -Stage 'implementing' -Push
        Add-FakePane -PaneId 'p1' -Cwd $done -Workspace 'w1'
        Add-FakePane -PaneId 'p2' -Cwd 'C:\anything' -Workspace 'w2'
        Add-FakePane -PaneId 'p3' -Cwd 'C:\live' -Workspace 'w3' -Agent 'live-one'

        $l = Get-WorkerLeftovers @script:Paths

        @($l.copies | ForEach-Object name | Sort-Object) | Should -Be @('w-done', 'w-dropped')
        @($l.deadPanes | ForEach-Object pane_id | Sort-Object) | Should -Be @('p1', 'p2')
        @($l.emptyWorkspaces | ForEach-Object workspace_id | Sort-Object) | Should -Be @('w1', 'w2')
        Format-WorkerLeftovers -Leftovers $l |
            Should -Be 'LEFTOVERS: 2 dead panes, 2 empty workspaces, 2 leftover copies - Invoke-WorkerSweep (bin\Teardown.psm1) clears them.'
    }

    # A finished review or read-only investigation is over like a landed one, so a copy its
    # cleanup missed is a leftover rather than work in hand.
    It 'counts a reported worker''s copy as a leftover, the same as a landed one' {
        $done = New-WorkerCopy $script:F 'w-reported' -Stage 'reported' -Push

        $l = Get-WorkerLeftovers @script:Paths

        @($l.copies | ForEach-Object name) | Should -Be @('w-reported')
        $l.copies[0].reason | Should -Be 'its worker is recorded reported'
    }

    It 'never counts or touches a folder kingshand did not dispatch (R8)' {
        $other = Join-Path $script:F.repo '.claude\worktrees\desktop-session-copy'
        $null = New-Item -ItemType Directory -Force -Path $other
        Add-FakePane -PaneId 'p9' -Cwd $other -Workspace 'wx' -Label 'someone-elses'

        $l = Get-WorkerLeftovers @script:Paths
        @($l.copies).Count | Should -Be 0
        @($l.deadPanes).Count | Should -Be 0
        @($l.emptyWorkspaces).Count | Should -Be 0

        $null = Invoke-WorkerSweep @script:Paths
        Test-Path -LiteralPath $other | Should -BeTrue
        @($script:Herdr.panes).Count | Should -Be 1
    }

    It 'reports an unreadable herdr as unreadable in the line, never as zero' {
        $script:Herdr.fail = 'herdr pane list: server_down - from the fake'
        $l = Get-WorkerLeftovers @script:Paths
        $l.deadPanes | Should -BeNullOrEmpty
        $null -eq $l.deadPanes | Should -BeTrue
        $line = Format-WorkerLeftovers -Leftovers $l
        $line | Should -BeLike '*dead panes unreadable*empty workspaces unreadable*0 leftover copies*server_down*'
        $line.Length | Should -BeLessOrEqual 220 -Because 'the digest is built to a fixed limit, and the full reason is the sweep''s to give'
    }

    It 'reports an unreadable crew record as unreadable copies, never as zero' {
        Set-Content -LiteralPath $script:F.state -Value '{ not json'
        $l = Get-WorkerLeftovers @script:Paths
        $null -eq $l.copies | Should -BeTrue
        $l.problems[0] | Should -BeLike 'crew.json could not be read*'
    }

    It 'reports an unreadable git as unreadable, never as zero' {
        Remove-Item -LiteralPath (Join-Path $script:F.repo '.git') -Recurse -Force
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $script:F.repo '.claude\worktrees')
        $l = Get-WorkerLeftovers @script:Paths
        $null -eq $l.copies | Should -BeTrue
        Format-WorkerLeftovers -Leftovers $l | Should -BeLike '*leftover copies unreadable*'
    }

    It 'clears what it counts, keeps what is unsafe, and says so in one line' {
        $left = New-WorkerCopy $script:F 'w-dropped' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $left 'obj')
        $done = New-WorkerCopy $script:F 'w-done' -Stage 'landed' -PaneId 'p1' -Push
        $unsafe = New-WorkerCopy $script:F 'w-failed' -Stage 'failed'
        Add-FakePane -PaneId 'p1' -Cwd $done -Workspace 'w1'
        Add-FakePane -PaneId 'p2' -Cwd 'C:\anything' -Workspace 'w2'

        $r = Invoke-WorkerSweep @script:Paths

        $r.summary | Should -Be 'Sweep: 2 dead panes closed, 2 leftover copies removed, 2 workspaces closed, 1 kept.'
        $r.kept[0].what | Should -Be $unsafe
        $r.kept[0].why | Should -BeLike '*on no remote branch*'
        Test-Path -LiteralPath $left | Should -BeFalse
        Test-Path -LiteralPath $done | Should -BeFalse
        Test-Path -LiteralPath $unsafe | Should -BeTrue
        @($script:Herdr.panes).Count | Should -Be 0
        @($script:Herdr.workspaces).Count | Should -Be 0
        (Import-CrewState -Path $script:F.state).workers['w-done'].torn_down_at | Should -Not -BeNullOrEmpty
    }

    It 'removes an unrecorded dropped folder that holds only build output' {
        $left = New-WorkerCopy $script:F 'w-build' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        foreach ($d in 'node_modules\pkg', 'dist', '.angular') { $null = New-Item -ItemType Directory -Force -Path (Join-Path $left $d) }
        Set-Content -LiteralPath (Join-Path $left 'node_modules\pkg\index.js') -Value 'x'

        $r = Invoke-WorkerSweep @script:Paths

        $r.summary | Should -BeLike '*1 leftover copies removed*0 kept*'
        Test-Path -LiteralPath $left | Should -BeFalse
    }

    It 'keeps an unrecorded dropped folder that holds a source file, and says why' {
        $left = New-WorkerCopy $script:F 'w-src' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $left 'obj')
        Set-Content -LiteralPath (Join-Path $left 'app.ts') -Value 'unsaved work'

        $r = Invoke-WorkerSweep @script:Paths

        $r.kept[0].what | Should -Be $left
        $r.kept[0].why | Should -Be 'unlisted folder still holds files - check it by hand'
        Test-Path -LiteralPath (Join-Path $left 'app.ts') | Should -BeTrue
    }

    It 'keeps an unrecorded dropped folder that still holds a .git pointer file' {
        $left = New-WorkerCopy $script:F 'w-pointer' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $left 'node_modules')
        Set-Content -LiteralPath (Join-Path $left '.git') -Value 'gitdir: C:\moved\.git\worktrees\w-pointer'

        $r = Invoke-WorkerSweep @script:Paths

        $r.kept[0].why | Should -Be 'unlisted folder still holds files - check it by hand'
        Test-Path -LiteralPath (Join-Path $left '.git') | Should -BeTrue
    }

    # A copy whose record is stale - Crew.psm1's header owns the rule - is counted on its own list
    # with its size, and the sweep never touches it: removing one is the King's call.
    Context 'copies held by stale records' {
        BeforeAll {
            function Set-RecordAge {
                param($F, [string]$Id, [double]$Days)
                $s = Import-CrewState -Path $F.state
                $s.workers[$Id].dispatched_at = (Get-Date).ToUniversalTime().AddDays(-$Days).ToString('o')
                Save-CrewState -State $s -Path $F.state
            }
        }

        It 'counts a stale record''s copy, sizes it on request, and the sweep leaves it alone' {
            $old = New-WorkerCopy $script:F 'w-stale' -Stage 'ready' -Push
            Set-RecordAge $script:F 'w-stale' 20
            $null = New-WorkerCopy $script:F 'w-fresh' -Stage 'ready' -Push

            $l = Get-WorkerLeftovers @script:Paths
            @($l.staleCopies | ForEach-Object name) | Should -Be @('w-stale')
            $l.staleCopies[0].workerId | Should -Be 'w-stale'
            $l.staleCopies[0].bytes | Should -BeNullOrEmpty -Because 'unmeasured is not zero'
            $l.staleBytes | Should -BeNullOrEmpty
            @($l.copies).Count | Should -Be 0 -Because 'the sweep''s own list stays as it was'
            Format-WorkerLeftovers -Leftovers $l | Should -Be ''

            $sized = Get-WorkerLeftovers @script:Paths -MeasureSize
            $sized.staleCopies[0].bytes | Should -BeGreaterThan 0
            $sized.staleBytes | Should -Be $sized.staleCopies[0].bytes

            $r = Invoke-WorkerSweep @script:Paths
            $r.summary | Should -BeLike '*0 leftover copies removed*'
            Test-Path -LiteralPath $old | Should -BeTrue
        }

        # The digest tells the King to run -MeasureSize, and with nothing stale it must answer zero
        # rather than throw: no copies hold no bytes.
        It 'sizes no stale copies as zero bytes rather than failing' {
            $null = New-WorkerCopy $script:F 'w-fresh' -Stage 'ready' -Push

            $l = Get-WorkerLeftovers @script:Paths -MeasureSize
            @($l.staleCopies).Count | Should -Be 0
            $l.staleBytes | Should -Be 0
            $l.staleCopiesError | Should -Be ''
        }

        It 'counts the copy of a record moved to the archive' {
            $old = New-WorkerCopy $script:F 'w-archived' -Stage 'dispatched' -Push
            Set-RecordAge $script:F 'w-archived' 20
            $null = Move-CrewToArchive -WorkerId 'w-archived' -Reason 'test' -StatePath $script:F.state `
                -Liveness ([pscustomobject]@{ state = 'none'; workers = @(); read = ''; evidence = '' })

            $l = Get-WorkerLeftovers @script:Paths
            @($l.staleCopies | ForEach-Object path) | Should -Be @($old)
            @($l.staleCopies | ForEach-Object workerId) | Should -Be @('w-archived') -Because 'the worker id, not the archive key'
        }

        It 'does not count a stale record''s copy that unfinished live work still points at' {
            $old = New-WorkerCopy $script:F 'w-shared' -Stage 'ready' -Push
            Set-RecordAge $script:F 'w-shared' 20
            $s = Import-CrewState -Path $script:F.state
            Add-CrewWorker -State $s -WorkerId 'w-relaunch' -Ticket 'w-shared' -Kind 'adhoc' -Repo 'acme-api' `
                           -Worktree $old -Branch 'worktree-w-shared' -Brief 'b'
            Save-CrewState -State $s -Path $script:F.state

            @((Get-WorkerLeftovers @script:Paths).staleCopies).Count | Should -Be 0
        }

        It 'says the stale copies are unreadable, never none, when liveness cannot be read' {
            $null = New-WorkerCopy $script:F 'w-stale' -Stage 'ready' -Push
            Set-RecordAge $script:F 'w-stale' 20
            $script:Herdr.fail = 'agent list failed in the fake'

            $l = Get-WorkerLeftovers @script:Paths
            $null -eq $l.staleCopies | Should -BeTrue
            $l.staleCopiesError | Should -BeLike '*stale records could not be read*agent list failed in the fake*'
        }

        It 'says the stale copies are unreadable when the archive is not one it can read' {
            Set-Content -LiteralPath (Join-Path (Split-Path $script:F.state) 'crew-archive.json') -Value '{"x":1}'
            $l = Get-WorkerLeftovers @script:Paths
            $null -eq $l.staleCopies | Should -BeTrue
            $l.staleCopiesError | Should -BeLike '*not a crew archive*'
            @($l.problems).Count | Should -Be 0 -Because 'the existing counts read exactly as before'
        }

        It 'says the size is unread, never a partial sum, when one copy cannot be walked' {
            $null = New-WorkerCopy $script:F 'w-stale' -Stage 'ready' -Push
            Set-RecordAge $script:F 'w-stale' 20
            Mock -ModuleName Teardown Get-ChildItem { Microsoft.PowerShell.Management\Get-ChildItem @PesterBoundParameters }
            Mock -ModuleName Teardown Get-ChildItem { throw 'access denied from the fake' } -ParameterFilter { $Recurse }

            $l = Get-WorkerLeftovers @script:Paths -MeasureSize
            @($l.staleCopies).Count | Should -Be 1
            $l.staleCopies[0].bytes | Should -BeNullOrEmpty
            $l.staleBytes | Should -BeNullOrEmpty
        }
    }

    # The Hand calls all three with no paths, so the defaults - the installation root's own
    # state\crew.json, data\projects.md and data\ - are the route every real call takes.
    It 'reads the installation''s own files when no path is passed' {
        $left = New-WorkerCopy $script:F 'w-default' -Stage 'landed' -Push
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $script:F.root
            @((Get-WorkerLeftovers).copies).Count | Should -Be 1
            (Invoke-WorkerSweep).summary | Should -BeLike '*1 leftover copies removed*'
            Test-Path -LiteralPath $left | Should -BeFalse
            $null = New-WorkerCopy $script:F 'w-default2' -Push
            (Remove-WorkerCopy -WorkerId 'w-default2').outcome | Should -Be 'removed'
        } finally { $env:KINGSHAND_HOME = $saved }
    }

    # Windows only, for the same reason: elsewhere an open file never stops its folder being deleted.
    It 'keeps a locked leftover with the reason locked and counts it again next time (R11)' -Skip:(-not $IsWindows) {
        $left = New-WorkerCopy $script:F 'w-held' -Push -NoRecord
        Invoke-Git $script:F.repo worktree remove $left | Out-Null
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $left 'obj')
        $held = Join-Path $left 'obj\held.txt'
        Set-Content -LiteralPath $held -Value 'x'
        $fs = [System.IO.File]::Open($held, 'Open', 'Read', 'None')
        try {
            $r = Invoke-WorkerSweep @script:Paths
            $r.kept[0].why | Should -BeLike 'locked*'
            $r.summary | Should -BeLike '*0 leftover copies removed*1 kept*'
            @((Get-WorkerLeftovers @script:Paths).copies).Count | Should -Be 1
        } finally { $fs.Dispose() }

        $again = Invoke-WorkerSweep @script:Paths
        $again.summary | Should -BeLike '*1 leftover copies removed*0 kept*'
        Test-Path -LiteralPath $left | Should -BeFalse
    }
}

# Suspend-Worker with herdr and the review gate faked: the same in-memory herdr picture as above,
# a queue of gate-run readings, and the gate binary's answers - `axi sync` answering in real TOON so
# the decoder the module reads it with is exercised too. Git is real.
Describe 'Suspend-Worker' {
    BeforeAll {
        Import-Module "$PSScriptRoot\..\bin\Index.psm1"

        # One `axi sync --check` answer, in the shape the tool prints.
        function New-SyncAnswer {
            param([string]$Safety, [string]$Relation, [string]$CurrentHead = '', [string]$Note = '', [string]$Run = '01RUN')
            @"
branch_sync:
  state: x
  changed: false
  local:
    branch: worktree-w
    head: "0000000000000000000000000000000000000000"
    clean: true
  pipeline:
    run: "$Run"
    status: cancelled
    current_head: "$CurrentHead"
  relation: $Relation
  safety: $Safety
  note: "$Note"
"@
        }

        # One gate-run reading, in Get-GateRunState's shape.
        function New-GateReading {
            param([string]$Status = 'has-run', [string]$RunStatus = 'running', [switch]$Parked,
                  [string]$ParkedOn = '', [object[]]$Steps = @(), [string]$Pr = '', [string]$Outcome = '',
                  [string]$Signal = 'x')
            [pscustomobject]@{
                status = $Status; signal = $Signal; detail = "reading $Status $RunStatus"
                runId = '01RUN'; branch = ''; head = ''; pr = $Pr; runStatus = $RunStatus
                outcome = $Outcome; isParked = [bool]$Parked; parkedOn = $ParkedOn
                steps = @($Steps); findings = @(); notUnderstood = @()
            }
        }

        # What a worker's live screen shows after `/exit` did not end it.
        $script:Screens = @{
            exit = @(
                ' Background work is running',
                ' The following will stop when you exit:',
                ' npm run dev',
                " $([char]0x276F) 1. Exit and stop tasks",
                '   2. Move to background and exit',
                '   3. Stay'
            ) -join "`n"
            permission = @(
                ' Bash command',
                '   rm -rf build',
                ' Do you want to proceed?',
                " $([char]0x276F) 1. Yes",
                '   2. No, and tell Claude what to do differently (esc)',
                ' Esc to cancel'
            ) -join "`n"
            menu = @(
                ' Which database should the tests use?',
                " $([char]0x276F) 1. The local one",
                '   2. The shared one',
                '   3. Type something.',
                '   4. Chat about this',
                ' Enter to select · Esc to cancel'
            ) -join "`n"
            none = @(' Still thinking about the parser', " $([char]0x276F)") -join "`n"
        }
    }

    BeforeEach {
        Reset-FakeHerdr
        $script:Herdr.stopResult = 'exit'   # exit | box | hang
        $script:Herdr.screen = 'none'
        Mock -ModuleName Herdr Read-HerdrAgentScreen { [pscustomobject]@{ ok = $true; text = $script:Screens[$script:Herdr.screen] } }
        Mock -ModuleName Teardown Get-HerdrLiveness { Get-FakeLiveness }
        Mock -ModuleName Teardown Get-HerdrPaneInventory { Get-FakeInventory 'panes' }
        Mock -ModuleName Teardown Get-HerdrWorkspaceInventory { Get-FakeInventory 'workspaces' }
        Mock -ModuleName Teardown Remove-HerdrPane {
            $gone = @($script:Herdr.panes | Where-Object { $_.pane_id -eq $PaneId })
            foreach ($g in $gone) { $null = $script:Herdr.panes.Remove($g) }
            # Closing a pane ends whatever was running in it.
            $dead = @($script:Herdr.agents | Where-Object { $_.pane_id -eq $PaneId })
            foreach ($d in $dead) { $null = $script:Herdr.agents.Remove($d) }
        }
        Mock -ModuleName Teardown Remove-HerdrWorkspace {
            $gone = @($script:Herdr.workspaces | Where-Object { $_.workspace_id -eq $WorkspaceId })
            foreach ($g in $gone) { $null = $script:Herdr.workspaces.Remove($g) }
        }
        Mock -ModuleName Teardown Stop-HerdrAgent {
            $script:Herdr.stops.Add($Name)
            switch ($script:Herdr.stopResult) {
                'box'  { return [pscustomobject]@{ stopped = $false; paneId = 'p1'; refused = 'prompt-box-not-empty'; promptBox = 'half a thought' } }
                'hang' { return [pscustomobject]@{ stopped = $false; paneId = 'p1'; refused = ''; promptBox = '' } }
            }
            $gone = @($script:Herdr.agents | Where-Object { $_.name -eq $Name })
            foreach ($g in $gone) { $null = $script:Herdr.agents.Remove($g) }
            [pscustomobject]@{ stopped = $true; paneId = 'p1'; refused = ''; promptBox = '' }
        }
        Mock -ModuleName Teardown Send-HerdrKeys { }

        # The gate: readings handed out in order, the last one repeating; the binary's answers by
        # what it was asked, `--check` answering custody_returned bound to run 01RUN once its queue
        # is empty; every call recorded.
        $script:Gate = @{
            readings = [System.Collections.Generic.Queue[object]]::new()
            last     = $null
            checks   = [System.Collections.Generic.Queue[string]]::new()
            recover  = [pscustomobject]@{ ok = $true; stdout = ''; stderr = ''; exitCode = 0; error = '' }
            abort    = [pscustomobject]@{ ok = $true; stdout = ''; stderr = ''; exitCode = 0; error = '' }
            calls    = [System.Collections.Generic.List[string]]::new()
            rescues  = [System.Collections.Generic.List[string]]::new()
        }
        Mock -ModuleName Teardown Get-GateRunState {
            if ($script:Gate.readings.Count -gt 0) { $script:Gate.last = $script:Gate.readings.Dequeue() }
            $script:Gate.last
        }
        Mock -ModuleName Teardown Invoke-PauseGate {
            $said = $Arguments -join ' '
            $script:Gate.calls.Add($said)
            switch -Wildcard ($said) {
                'axi abort --run *' { return $script:Gate.abort }
                'axi sync --recover' { return $script:Gate.recover }
                'axi sync --check'   {
                    $answer = if ($script:Gate.checks.Count -gt 0) { $script:Gate.checks.Dequeue() } else { New-SyncAnswer 'custody_returned' 'equal' }
                    return [pscustomobject]@{ ok = $true; stdout = $answer; stderr = ''; exitCode = 0; error = '' }
                }
            }
            throw "unexpected gate call: $said"
        }
        Mock -ModuleName Teardown Save-WatchGateRescue {
            $script:Gate.rescues.Add($Head)
            [pscustomobject]@{ ref = "refs/gate/$Task-20261104T0100"; head = $Head; from = 'repository' }
        }

        $script:F = New-Fixture
        $script:Copy = New-WorkerCopy $script:F 'w-pause' -Stage 'implementing' -PaneId 'p1'
        Add-FakePane -PaneId 'p1' -Cwd $script:Copy -Workspace 'w1' -Agent 'w-pause'
        $script:Record = Join-Path $script:F.data 'w-pause\pause.md'
        $script:Projects = Join-Path $script:F.root 'projects'
        $script:Suspend = { Suspend-Worker -WorkerId 'w-pause' -StatePath $script:F.state -DataPath $script:F.data -ProjectsRoot $script:Projects }
    }

    It 'ends a running gate run, stops the worker, closes its pane, keeps the copy and writes the record' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running' -Steps @(
            [pscustomobject]@{ step = 'review'; status = 'completed' },
            [pscustomobject]@{ step = 'test'; status = 'running' },
            [pscustomobject]@{ step = 'push'; status = 'pending' })))
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'equal'))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $r.failedStep | Should -Be ''
        $r.stoppedBy | Should -Be 'exit'
        @($r.steps | ForEach-Object { $_.step }) | Should -Be @('read', 'gate', 'custody', 'stop', 'pane', 'record')
        $script:Gate.calls | Should -Be @('axi sync --check', 'axi abort --run 01RUN', 'axi sync --check')
        $script:Herdr.stops | Should -Be @('w-pause')
        @($script:Herdr.panes).Count | Should -Be 0
        Test-Path -LiteralPath $script:Copy | Should -BeTrue -Because 'a pause keeps the copy'
        & git -C $script:F.repo rev-parse --verify --quiet refs/heads/worktree-w-pause | Should -Not -BeNullOrEmpty

        $text = Get-Content -LiteralPath $r.record -Raw
        (Get-Content -LiteralPath $r.record -TotalCount 1) | Should -Be '# Paused - w-pause'
        $head = (& git -C $script:Copy rev-parse HEAD).Trim()
        $text.Contains("- Head: $head") | Should -BeTrue
        $text.Contains('- Branch: worktree-w-pause') | Should -BeTrue
        $text.Contains('- Stage before the pause: implementing') | Should -BeTrue
        $text.Contains('run 01RUN read running; steps: review completed, test running') | Should -BeTrue
        $text.Contains('## Uncommitted files') | Should -BeTrue
        $text.Contains("Start-WorkerRelaunch -WorkerId 'w-pause' -StatePath '$($script:F.state)'") | Should -BeTrue
        $text.Contains('- Conversation: none to resume, so the resume starts fresh (none:') | Should -BeTrue

        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'paused'
        (Import-CrewState -Path $script:F.state).workers['w-pause'].Contains('session_id') | Should -BeFalse
        @((Get-IndexEntries -Project 'acme-api' -DataPath $script:F.data) | Where-Object { $_.path -like '*w-pause\pause.md' }).Count |
            Should -Be 1
    }

    It 'lists uncommitted files in the record and leaves them on disk' {
        Set-Content -LiteralPath (Join-Path $script:Copy 'half.txt') -Value 'not yet committed'
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        (Get-Content -LiteralPath $r.record -Raw).Contains('?? half.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Copy 'half.txt') | Should -BeTrue
    }

    It 'aborts nothing when the gate run has already finished, and still checks custody' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'completed' -Pr 'https://example.com/pr/1' -Outcome 'passed'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'equal'))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $script:Gate.calls | Should -Be @('axi sync --check')
        ($r.steps | Where-Object step -eq 'gate').detail | Should -BeLike '*already ended (completed)*'
        (Get-Content -LiteralPath $r.record -Raw).Contains('pull request https://example.com/pr/1') | Should -BeTrue
    }

    It 'skips the custody steps when the gate never ran on the branch' {
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_wrong_branch' 'unknown' '' 'no binding' -Run ''))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $script:Gate.calls | Should -Be @('axi sync --check')
        Should -Invoke -ModuleName Teardown Get-GateRunState -Times 0 -Exactly
        (Get-Content -LiteralPath $r.record -Raw).Contains('- Review gate: no review gate run of its own on this branch') | Should -BeTrue
    }

    Context 'another worker''s gate run is the newest in the repository' {
        BeforeEach {
            # Asked without a run id the gate answers about the newest run, which is on another
            # branch; asked for this branch's own run by id it answers about that run.
            Mock -ModuleName Teardown Get-GateRunState {
                if ($Run -ne '01MINE' -or $Branch -ne 'worktree-w-pause') {
                    return (New-GateReading -Status 'no-run' -RunStatus '' -Signal 'wrong-branch')
                }
                if ($script:Gate.readings.Count -gt 0) { $script:Gate.last = $script:Gate.readings.Dequeue() }
                $script:Gate.last
            }
        }

        It 'pauses a worker that never gated, ending nothing' {
            $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_wrong_branch' 'unknown' '' 'no binding' -Run ''))

            $r = & $script:Suspend

            $r.outcome | Should -Be 'paused'
            @($script:Gate.calls | Where-Object { $_ -like 'axi abort*' }).Count | Should -Be 0
            @($r.steps | ForEach-Object { $_.step }) | Should -Be @('read', 'gate', 'stop', 'pane', 'record')
            (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'paused'
        }

        It 'ends the worker''s own run, read by its id, and checks custody' {
            $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_active' 'equal' -Run '01MINE'))
            $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'equal' -Run '01MINE'))
            $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
            $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))

            $r = & $script:Suspend

            $r.outcome | Should -Be 'paused'
            $script:Gate.calls | Should -Be @('axi sync --check', 'axi abort --run 01MINE', 'axi sync --check')
            Should -Invoke -ModuleName Teardown Get-GateRunState -Times 2 -Exactly -ParameterFilter {
                $Run -eq '01MINE' -and $Branch -eq 'worktree-w-pause'
            }
            ($r.steps | Where-Object step -eq 'gate').detail | Should -BeLike '*ended its gate run*cancelled*'
        }
    }

    It 'writes a resume line that moves the record back to dispatched only once the prompt was taken' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $r = & $script:Suspend
        $r.outcome | Should -Be 'paused'
        $text = Get-Content -LiteralPath $r.record -Raw
        $resume = ([regex]::Match($text, '(?s)```powershell\r?\n(.*?)\r?\n```')).Groups[1].Value
        $resume | Should -Not -BeNullOrEmpty

        Mock -ModuleName Teardown Start-HerdrServer { $script:Herdr.stops.Add('server') }
        Mock -ModuleName Teardown New-HerdrPane { 'p9' }
        Mock -ModuleName Teardown Start-HerdrAgent { [pscustomobject]@{ name = $Name } }
        Mock -ModuleName Teardown Get-HerdrAgentState { 'idle' }
        Mock -ModuleName Teardown Send-HerdrPrompt { [pscustomobject]@{ blocked = $true } }

        { Invoke-Expression $resume } | Should -Throw '*did not take its prompt*'
        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'paused'
        $script:Herdr.stops | Should -Contain 'server'

        Mock -ModuleName Teardown Send-HerdrPrompt { [pscustomobject]@{ status = 'idle' } }
        Invoke-Expression $resume
        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'dispatched'
    }

    It 'records the conversation the resume picks back up, read from the copy''s newest transcript' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $id = '11111111-2222-4333-8444-555555555555'
        $folder = Join-Path $script:Projects ($script:Copy -replace '[^A-Za-z0-9]', '-')
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder "$id.jsonl") -Value "{`"sessionId`":`"$id`"}"

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        (Get-Content -LiteralPath $r.record -Raw).Contains("- Conversation: $id - the resume picks this conversation back up") |
            Should -BeTrue
        (Import-CrewState -Path $script:F.state).workers['w-pause'].session_id | Should -Be $id
    }

    It 'reports pane-closed when one of several workers in the copy had its pane closed' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        Add-FakePane -PaneId 'p2' -Cwd $script:Copy -Workspace 'w1' -Agent 'w-helper'
        $script:Herdr.screen = 'exit'
        Mock -ModuleName Teardown Stop-HerdrAgent {
            $script:Herdr.stops.Add($Name)
            if ($Name -eq 'w-pause') { return [pscustomobject]@{ stopped = $false; paneId = 'p1'; refused = ''; promptBox = '' } }
            $gone = @($script:Herdr.agents | Where-Object { $_.name -eq $Name })
            foreach ($g in $gone) { $null = $script:Herdr.agents.Remove($g) }
            [pscustomobject]@{ stopped = $true; paneId = 'p2'; refused = ''; promptBox = '' }
        }

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $script:Herdr.stops | Should -Be @('w-pause', 'w-helper')
        $r.stoppedBy | Should -Be 'pane-closed'
    }

    It 'saves the gate''s head, recovers its commits and checks custody came back when the gate still holds them' {
        $gateHead = 'a' * 40
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running' -Parked -ParkedOn 'review'))
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_active' 'equal' $gateHead))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind' $gateHead))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'equal' $gateHead))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        @($r.steps | ForEach-Object { $_.step }) |
            Should -Be @('read', 'gate', 'custody', 'rescue', 'recover', 'verify', 'stop', 'pane', 'record')
        $script:Gate.calls | Should -Be @('axi sync --check', 'axi abort --run 01RUN', 'axi sync --check', 'axi sync --recover', 'axi sync --check')
        $script:Gate.rescues | Should -Be @($gateHead)
        $text = Get-Content -LiteralPath $r.record -Raw
        $text.Contains('recovered to the branch - custody_returned, equal; also saved at refs/gate/w-pause-') | Should -BeTrue
        $text.Contains('parked at its review step') | Should -BeTrue
    }

    It 'stops at the recover when the gate refuses it, leaving the worker running and naming the saved ref' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind' ('b' * 40)))
        $script:Gate.recover = [pscustomobject]@{
            ok = $true; stderr = ''; exitCode = 1; error = ''
            stdout = (New-SyncAnswer 'blocked_remote_moved' 'diverged' '' 'the remote moved')
        }

        $r = & $script:Suspend

        $r.outcome | Should -Be 'failed'
        $r.failedStep | Should -Be 'recover'
        ($r.steps | Where-Object step -eq 'recover').detail |
            Should -BeLike '*refused*blocked_remote_moved*the remote moved*saved at refs/gate/w-pause-*'
        $script:Herdr.stops.Count | Should -Be 0 -Because 'a failed step stops the sequence there'
        @($script:Herdr.panes).Count | Should -Be 1
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'implementing'
    }

    It 'stops at the verify when custody did not come back after the recover' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'behind'))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'verify'
        ($r.steps | Where-Object step -eq 'verify').detail | Should -BeLike '*relation behind*'
        $script:Gate.rescues.Count | Should -Be 0 -Because 'no gate head was named, so there was nothing to save'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'moves nothing on a custody answer it does not recover' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_wrong_branch' 'unknown' '' 'no binding'))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'custody'
        ($r.steps | Where-Object step -eq 'custody').detail | Should -BeLike '*blocked_wrong_branch*no binding*nothing was moved*'
        $script:Gate.calls | Should -Not -Contain 'axi sync --recover'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'carries on to the stop when the branch is already user owned and equal, with nothing to recover' {
        $gateHead = 'c' * 40
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_active' 'equal' $gateHead))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'user_owned' 'equal' $gateHead))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $r.failedStep | Should -Be ''
        @($r.steps | ForEach-Object { $_.step }) | Should -Be @('read', 'gate', 'custody', 'stop', 'pane', 'record')
        ($r.steps | Where-Object step -eq 'custody').detail | Should -BeLike '*nothing to recover*user_owned, equal*'
        $script:Gate.calls | Should -Be @('axi sync --check', 'axi abort --run 01RUN', 'axi sync --check')
        $script:Gate.rescues.Count | Should -Be 0
        $script:Herdr.stops | Should -Be @('w-pause')
        @($script:Herdr.panes).Count | Should -Be 0
        (Get-Content -LiteralPath $r.record -Raw).Contains('- Gate commits: nothing to recover - the branch reads user_owned, equal') |
            Should -BeTrue
        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'paused'
    }

    It 'still moves nothing when the branch is user owned but <relation>' -ForEach @(
        @{ relation = 'behind' }
        @{ relation = 'ahead' }
        @{ relation = 'diverged' }
    ) {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'user_owned' $relation ('d' * 40)))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'failed'
        $r.failedStep | Should -Be 'custody'
        ($r.steps | Where-Object step -eq 'custody').detail | Should -BeLike "*safety user_owned, relation $relation*nothing was moved*"
        $script:Gate.calls | Should -Not -Contain 'axi sync --recover'
        $script:Herdr.stops.Count | Should -Be 0
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    It 'reads a user owned answer with no relation as unreadable, never as equal' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_active' 'equal'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'user_owned' ''))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'custody'
        ($r.steps | Where-Object step -eq 'custody').detail | Should -BeLike '*could not be read*relation is missing*'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'reads a custody answer it cannot decode as unreadable, never as a state' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_active' 'equal'))
        $script:Gate.checks.Enqueue('')

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'custody'
        ($r.steps | Where-Object step -eq 'custody').detail | Should -BeLike '*could not be read*printed nothing*'
    }

    It 'ends nothing when the gate run cannot be read' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'unreadable' -RunStatus ''))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'gate'
        $script:Gate.calls | Should -Be @('axi sync --check')
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'ends nothing when which run belongs to the branch cannot be read and the gate reports <what>' -ForEach @(
        @{ what = 'a run'; status = 'has-run'; signal = 'x'; unread = '' }
        @{ what = 'a run on another branch'; status = 'no-run'; signal = 'wrong-branch'; unread = '' }
        @{ what = 'nothing readable'; status = 'unreadable'; signal = 'x'; unread = '' }
        @{ what = 'a parked gate response'; status = 'no-run'; signal = 'gate-response'; unread = '' }
        @{ what = 'a run field it could not read'; status = 'no-run'; signal = 'no-run-reported'; unread = 'run' }
    ) {
        $script:Gate.checks.Enqueue('')
        $reading = New-GateReading -Status $status -RunStatus 'running' -Signal $signal
        if ($unread) { $reading.notUnderstood = @($unread) }
        $script:Gate.readings.Enqueue($reading)

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'gate'
        ($r.steps | Where-Object step -eq 'gate').detail | Should -BeLike '*which gate run belongs to its branch could not be read*'
        $script:Gate.calls | Should -Be @('axi sync --check')
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'pauses a worker in a repository with no gate, whose sync answer is an error' {
        $script:Gate.checks.Enqueue("error: repository not initialized`nhelp[1]: Run no-mistakes init")
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus '' -Signal 'no-run-reported'))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        @($r.steps | ForEach-Object { $_.step }) | Should -Be @('read', 'gate', 'stop', 'pane', 'record')
        $script:Gate.calls | Should -Be @('axi sync --check')
        (Get-Content -LiteralPath $r.record -Raw).Contains('- Gate commits: no gate run of its own on this branch') | Should -BeTrue
    }

    It 'still recovers the gate''s commits when the run bound to the branch reads as no run' {
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'custody_returned' 'equal'))
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        @($r.steps | ForEach-Object { $_.step }) | Should -Be @('read', 'gate', 'custody', 'recover', 'verify', 'stop', 'pane', 'record')
        $script:Gate.calls | Should -Be @('axi sync --check', 'axi sync --recover', 'axi sync --check')
        $text = Get-Content -LiteralPath $r.record -Raw
        $text.Contains('- Gate commits: recovered to the branch') | Should -BeTrue
        $text.Contains('- Review gate: run 01RUN is bound to this branch but read as no run') | Should -BeTrue
    }

    It 'stops at the gate when the run does not read ended after the abort' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
        $script:Gate.abort = [pscustomobject]@{ ok = $true; stdout = ''; stderr = 'no active run'; exitCode = 1; error = '' }

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'gate'
        ($r.steps | Where-Object step -eq 'gate').detail | Should -BeLike '*exited 1*does not read ended*no active run*'
        $script:Gate.calls | Should -Be @('axi sync --check', 'axi abort --run 01RUN')
    }

    It 'stops at the gate when the gate binary does not answer the abort' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))
        $script:Gate.abort = [pscustomobject]@{ ok = $false; stdout = ''; stderr = ''; exitCode = $null; error = 'it did not answer within 60 seconds' }

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'gate'
        ($r.steps | Where-Object step -eq 'gate').detail | Should -BeLike '*could not be ended*did not answer*'
    }

    It 'refuses to stop a worker whose input box holds text, quoting it and closing nothing' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $script:Herdr.stopResult = 'box'

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'stop'
        $r.stoppedBy | Should -Be ''
        ($r.steps | Where-Object step -eq 'stop').detail | Should -BeLike "*prompt-box-not-empty*'half a thought'*"
        @($script:Herdr.panes).Count | Should -Be 1
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    It 'closes the pane of a worker sitting on the exit dialog for its own background work, and says so' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $script:Herdr.stopResult = 'hang'
        $script:Herdr.screen = 'exit'

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $r.stoppedBy | Should -Be 'pane-closed'
        Should -Invoke -ModuleName Teardown Remove-HerdrPane -ParameterFilter { $PaneId -eq 'p1' }
        Should -Invoke -ModuleName Teardown Send-HerdrKeys -Times 0 -Exactly
        @($script:Herdr.agents).Count | Should -Be 0
        Test-Path -LiteralPath $script:Copy | Should -BeTrue
        (Get-Content -LiteralPath $r.record -Raw).Contains('its pane p1 was closed rather than the dialog answered') |
            Should -BeTrue
    }

    It 'leaves a worker running that did not exit on <screen>, quoting its screen and closing nothing' -ForEach @(
        @{ screen = 'permission' }
        @{ screen = 'menu' }
        @{ screen = 'none' }
    ) {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $script:Herdr.stopResult = 'hang'
        $script:Herdr.screen = $screen

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'stop'
        $r.stoppedBy | Should -Be ''
        $detail = ($r.steps | Where-Object step -eq 'stop').detail
        $detail | Should -BeLike '*not on the exit dialog for its own background work*nothing closed and nothing sent*'
        $detail.Contains($script:Screens[$screen]) | Should -BeTrue -Because 'the screen is quoted as drawn'
        Should -Invoke -ModuleName Teardown Remove-HerdrPane -Times 0 -Exactly
        Should -Invoke -ModuleName Teardown Send-HerdrKeys -Times 0 -Exactly
        @($script:Herdr.panes).Count | Should -Be 1
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    It 'stops nothing when herdr cannot be read' {
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $script:Herdr.fail = 'server not running'

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'stop'
        ($r.steps | Where-Object step -eq 'stop').detail | Should -BeLike '*server not running*'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'pauses a worker that has already exited, closing only its leftover pane' {
        $script:Herdr.agents.Clear()
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        $r.stoppedBy | Should -Be 'not-running'
        ($r.steps | Where-Object step -eq 'pane').detail | Should -BeLike '*pane p1*'
    }

    It 'refuses a pause record it did not write, before touching anything' {
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $script:Record)
        Set-Content -LiteralPath $script:Record -Value 'notes somebody kept here'
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'read'
        ($r.steps | Where-Object step -eq 'read').detail | Should -BeLike '*did not write it*not overwritten*'
        Get-Content -LiteralPath $script:Record -Raw | Should -BeLike 'notes somebody kept here*'
        Should -Invoke -ModuleName Teardown Get-GateRunState -Times 0 -Exactly
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'rewrites its own pause record on a second pause' {
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $script:Record)
        Set-Content -LiteralPath $script:Record -Value @('# Paused - w-pause', '', 'an older pause')
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.outcome | Should -Be 'paused'
        Get-Content -LiteralPath $script:Record -Raw | Should -Not -BeLike '*an older pause*'
    }

    It 'refuses a worker whose copy is gone' {
        Invoke-Git $script:F.repo worktree remove --force $script:Copy | Out-Null

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'read'
        ($r.steps | Where-Object step -eq 'read').detail | Should -BeLike '*not on disk*'
    }

    It 'refuses <name> before touching anything' -ForEach @(
        @{ name = 'a worker in the project''s own checkout'; field = 'checkout'; value = $true; like = '*own checkout*fief*' }
        @{ name = 'a worker whose cleanup already finished'; field = 'torn_down_at'; value = '2026-11-01T00:00:00Z'; like = '*cleanup already finished*' }
        @{ name = 'a project name its record cannot be indexed under'; field = 'repo'; value = 'not/a name'; like = '*could not be indexed*' }
    ) {
        $s = Import-CrewState -Path $script:F.state
        $s.workers['w-pause'][$field] = $value
        Save-CrewState -State $s -Path $script:F.state
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'running'))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'read'
        ($r.steps | Where-Object step -eq 'read').detail | Should -BeLike $like
        Should -Invoke -ModuleName Teardown Get-GateRunState -Times 0 -Exactly
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'moves nothing when the gate''s head cannot be saved first' {
        Mock -ModuleName Teardown Save-WatchGateRescue { throw 'No gate mirror holds it.' }
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind' ('c' * 40)))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'rescue'
        ($r.steps | Where-Object step -eq 'rescue').detail | Should -BeLike '*could not be saved*No gate mirror*'
        $script:Gate.calls | Should -Not -Contain 'axi sync --recover'
    }

    It 'stops at the recover when the gate binary does not answer it' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind'))
        $script:Gate.recover = [pscustomobject]@{ ok = $false; stdout = ''; stderr = ''; exitCode = $null; error = 'it was stopped' }

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'recover'
        ($r.steps | Where-Object step -eq 'recover').detail | Should -BeLike '*could not be recovered*it was stopped*'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'stops at the verify when the second custody answer cannot be read' {
        $script:Gate.readings.Enqueue((New-GateReading -RunStatus 'cancelled'))
        $script:Gate.checks.Enqueue((New-SyncAnswer 'blocked_pipeline_owned_recoverable' 'behind'))
        $script:Gate.checks.Enqueue('branch_sync: just text')

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'verify'
        ($r.steps | Where-Object step -eq 'verify').detail | Should -BeLike '*could not be read*'
    }

    It 'stops nothing it has no name for' {
        $script:Herdr.agents.Clear()
        $script:Herdr.agents.Add([pscustomobject]@{ name = ''; pane_id = 'p1'; cwd = $script:Copy; workspace_id = 'w1' })
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'stop'
        ($r.steps | Where-Object step -eq 'stop').detail | Should -BeLike '*unnamed agent*pane p1*'
        $script:Herdr.stops.Count | Should -Be 0
    }

    It 'stops at the stop when a worker on the exit dialog outlives its closed pane' {
        Mock -ModuleName Teardown Remove-HerdrPane { }
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))
        $script:Herdr.stopResult = 'hang'
        $script:Herdr.screen = 'exit'

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'stop'
        $r.stoppedBy | Should -Be ''
        ($r.steps | Where-Object step -eq 'stop').detail | Should -BeLike '*still there after its pane p1 was closed*'
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    It 'stops at the pane step when a pane in the copy will not close' {
        $script:Herdr.agents.Clear()
        Mock -ModuleName Teardown Remove-HerdrPane { }
        $script:Gate.readings.Enqueue((New-GateReading -Status 'no-run' -RunStatus ''))

        $r = & $script:Suspend

        $r.failedStep | Should -Be 'pane'
        ($r.steps | Where-Object step -eq 'pane').detail | Should -BeLike '*pane p1 did not close*'
        (Import-CrewState -Path $script:F.state).workers['w-pause'].stage | Should -Be 'implementing'
    }

    It 'throws for a worker crew.json does not know' {
        { Suspend-Worker -WorkerId 'nobody' -StatePath $script:F.state -DataPath $script:F.data } |
            Should -Throw '*nothing recorded to pause*'
    }
}

# Start-WorkerRelaunch with herdr faked: every prompt sent is recorded in order, with whether it
# was waited on. The copy and crew.json are real; the transcript folder is a test folder.
Describe 'Start-WorkerRelaunch' {
    BeforeEach {
        $script:Sent = [System.Collections.Generic.List[object]]::new()
        $script:AfterResume = 'done'      # the state the worker reads once /resume has been sent
        $script:ResumeThrows = $false
        $script:PromptBlocked = $false
        Mock -ModuleName Teardown Start-HerdrServer { $script:Sent.Add('server') }
        Mock -ModuleName Teardown New-HerdrPane { 'p9' }
        Mock -ModuleName Teardown Start-HerdrAgent { [pscustomobject]@{ name = $Name } }
        Mock -ModuleName Teardown Get-HerdrAgentState {
            if (@($script:Sent | Where-Object { "$_" -like '/resume *' }).Count -gt 0) { return $script:AfterResume }
            'idle'
        }
        Mock -ModuleName Teardown Send-HerdrPrompt {
            if ($Text -like '/resume *' -and $script:ResumeThrows) { throw 'herdr agent prompt: timeout - waited' }
            $script:Sent.Add($Text)
            if ($Text -like '/resume *') { if (-not $Wait) { throw '/resume was sent without waiting' } }
            elseif ($script:PromptBlocked) { return [pscustomobject]@{ blocked = $true; error = 'agent_blocked' } }
            [pscustomobject]@{ agent_status = 'idle' }
        }

        $script:F = New-Fixture
        $script:Copy = New-WorkerCopy $script:F 'w-again' -Stage 'paused' -PaneId 'p1'
        $script:Projects = Join-Path $script:F.root 'projects'
        $script:Id = '11111111-2222-4333-8444-555555555555'
        $script:Relaunch = {
            Start-WorkerRelaunch -WorkerId 'w-again' -Prompt 'read your brief' -StatePath $script:F.state `
                                 -ProjectsRoot $script:Projects
        }
        function Add-Transcript {
            $folder = Join-Path $script:Projects ($script:Copy -replace '[^A-Za-z0-9]', '-')
            New-Item -ItemType Directory -Force -Path $folder | Out-Null
            Set-Content -LiteralPath (Join-Path $folder "$($script:Id).jsonl") -Value "{`"sessionId`":`"$($script:Id)`"}"
        }
    }

    It 'sends /resume first and waits on it, then the prompt, and records the session it resumed' {
        Add-Transcript
        $r = & $script:Relaunch

        $r.start     | Should -Be 'resumed'
        $r.sessionId | Should -Be $script:Id
        $r.paneId    | Should -Be 'p9'
        @($script:Sent) | Should -Be @('server', "/resume $($script:Id)", 'read your brief')
        $rec = (Import-CrewState -Path $script:F.state).workers['w-again']
        $rec.stage      | Should -Be 'dispatched'
        $rec.pane_id    | Should -Be 'p9'
        $rec.session_id | Should -Be $script:Id
    }

    It 'starts fresh with only the prompt when there is no transcript, and says so' {
        $r = & $script:Relaunch

        $r.start     | Should -Be 'fresh'
        $r.sessionId | Should -Be ''
        $r.detail    | Should -BeLike 'starting fresh:*'
        @($script:Sent) | Should -Be @('server', 'read your brief')
        $rec = (Import-CrewState -Path $script:F.state).workers['w-again']
        $rec.stage | Should -Be 'dispatched'
        $rec.Contains('session_id') | Should -BeFalse
    }

    It 'stops before the prompt when the worker sits on a prompt after /resume, answering nothing' {
        Add-Transcript
        $script:AfterResume = 'blocked'
        { & $script:Relaunch } | Should -Throw '*blocked on a prompt in pane p9 after /resume*'
        @($script:Sent) | Should -Not -Contain 'read your brief'
        (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'paused'
    }

    It 'stops naming the pane when the worker does not settle after /resume' {
        Add-Transcript
        $script:ResumeThrows = $true
        { & $script:Relaunch } | Should -Throw '*did not settle after /resume*timeout*'
        @($script:Sent) | Should -Not -Contain 'read your brief'
        (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'paused'
    }

    It 'sends nothing and leaves the record when herdr starts no worker' {
        Add-Transcript
        Mock -ModuleName Teardown Start-HerdrAgent { $null }
        { & $script:Relaunch } | Should -Throw '*herdr started no worker in pane p9*'
        @($script:Sent) | Should -Be @('server')
        (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'paused'
    }

    It 'sends nothing, not even /resume, to a worker that starts on a prompt' {
        Add-Transcript
        Mock -ModuleName Teardown Get-HerdrAgentState { 'blocked' }
        { & $script:Relaunch } | Should -Throw '*blocked on a prompt in pane p9 - read it before answering*'
        @($script:Sent) | Should -Be @('server')
        (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'paused'
    }

    It 'leaves the record as it was when the prompt bounces' {
        $script:PromptBlocked = $true
        { & $script:Relaunch } | Should -Throw '*did not take its prompt*'
        (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'paused'
    }

    It 'refuses a worker with no copy, a cleaned-up one, a checkout one and an unknown one, starting nothing' {
        $s = Import-CrewState -Path $script:F.state
        Add-CrewWorker -State $s -WorkerId 'w-gone' -Ticket 'w-gone' -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree (Join-Path $script:F.root 'nowhere') -Branch 'b' -Brief 'f'
        Add-CrewWorker -State $s -WorkerId 'w-done' -Ticket 'w-done' -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree $script:Copy -Branch 'b' -Brief 'f'
        Set-CrewTornDown -State $s -WorkerId 'w-done'
        Add-CrewWorker -State $s -WorkerId 'w-co' -Ticket 'w-co' -Kind 'adhoc' -Repo 'acme-api' `
                       -Worktree $script:F.repo -Branch 'b' -Brief 'f' -InCheckout -SettingsRecord 'r'
        Save-CrewState -State $s -Path $script:F.state

        foreach ($case in @(@('w-gone', '*no copy on disk*'), @('w-done', '*already cleaned up*'),
                            @('w-co', '*own checkout*'), @('nobody', '*nothing recorded to relaunch*'))) {
            { Start-WorkerRelaunch -WorkerId $case[0] -Prompt 'x' -StatePath $script:F.state -ProjectsRoot $script:Projects } |
                Should -Throw $case[1]
        }
        @($script:Sent).Count | Should -Be 0
    }

    It 'reads the installation''s own crew.json when no state path is passed' {
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $script:F.root
            $r = Start-WorkerRelaunch -WorkerId 'w-again' -Prompt 'read your brief' -ProjectsRoot $script:Projects
            $r.start | Should -Be 'fresh'
            (Import-CrewState -Path $script:F.state).workers['w-again'].stage | Should -Be 'dispatched'
        } finally { $env:KINGSHAND_HOME = $saved }
    }
}
