#Requires -Version 7.0
Set-StrictMode -Version Latest

# Every case here runs against throwaway fixtures under $TestDrive. NOTHING in this file reads or
# writes the real ~\.claude.json - that file is the user's own Claude Code configuration, and it
# carries the whole list of projects they have ever opened. Every Grant-ClaudeFolderTrust call
# below passes -ConfigPath at a fixture, and a case that forgot to would be editing the machine
# the suite happens to be running on.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\ClaudeWorkspace.psm1" -Force

    function New-CaseDir {
        $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $d
    }

    function New-ConfigFixture {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Json)
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        [System.IO.File]::WriteAllText($Path, $Json)
        $Path
    }

    # Read back through JsonNode, the same way the module writes, because that is the only reader
    # that preserves two keys differing only in case. ConvertFrom-Json refuses such a file outright
    # and -AsHashtable silently merges them - either would make the case-preservation test below
    # pass or fail for the wrong reason.
    function Get-ConfigProjects {
        param([Parameter(Mandatory)][string]$Path)
        $root = [System.Text.Json.Nodes.JsonNode]::Parse([System.IO.File]::ReadAllText($Path))
        # Wrapped in the leading-comma idiom on purpose. A JsonObject is enumerable, so returning
        # it bare makes PowerShell unroll it into loose key/value pairs - and an unrolled map
        # cannot be indexed by key, which is the only reason this reads the file at all.
        , $root['projects']
    }

    function Get-ProjectKeys {
        param([Parameter(Mandatory)][string]$Path)
        @((Get-ConfigProjects -Path $Path).GetEnumerator() | ForEach-Object { $_.Key })
    }
}

Describe 'Set-WorkerWorkspaceSettings writes the two grants that used to be command-line flags' {
    # herdr cannot pass arguments to claude on Windows, so `--permission-mode bypassPermissions`
    # and `--add-dir <briefdir>` have nowhere to go but the worktree's own settings.local.json.
    # A worker whose directory was not prepared stops at the first permission prompt with nobody
    # there to answer it.

    BeforeEach {
        $script:Worktree = New-CaseDir
        $script:Settings = Join-Path $script:Worktree '.claude\settings.local.json'
    }

    It 'writes .claude\settings.local.json into the worktree and returns its path' {
        $returned = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\briefs\t-9001')
        $returned | Should -Be $script:Settings
        Test-Path -LiteralPath $script:Settings -PathType Leaf | Should -BeTrue
    }

    # Every command a brief hands a worker is PowerShell, and on macOS and Linux the PowerShell tool
    # is opt-in, so a worker without this key has only a Bash tool to run them through.
    It 'turns on the PowerShell tool in the worker''s env block' {
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $json.env.CLAUDE_CODE_USE_POWERSHELL_TOOL | Should -Be '1'
    }

    It 'sets permissions.defaultMode to bypassPermissions' {
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\briefs\t-9001') | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $json.permissions.defaultMode | Should -Be 'bypassPermissions'
    }

    It 'carries every additional directory it was given' {
        $dirs = @('D:\briefs\t-9001', 'D:\shared\reference')
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories $dirs | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.additionalDirectories) | Should -Be $dirs
    }

    It 'writes additionalDirectories as an array even for a single directory' {
        # A one-element list that serialises as a bare string is a settings file Claude Code reads
        # as malformed, and the worker then cannot reach its brief at all.
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\briefs\t-9001') | Out-Null
        $raw = Get-Content -LiteralPath $script:Settings -Raw
        $raw | Should -Match '"additionalDirectories"\s*:\s*\['
    }

    It 'writes an empty array when no additional directory was given' {
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $json.permissions.defaultMode | Should -Be 'bypassPermissions'
        @($json.permissions.additionalDirectories).Count | Should -Be 0
    }

    It 'allows the Monitor tool and serena''s tools, and nothing else, so a worker in Manual mode is not stopped on them' {
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\briefs\t-9001') | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.allow) | Should -Be @('Monitor', 'mcp__serena__*')
        Get-Content -LiteralPath $script:Settings -Raw | Should -Match '"allow"\s*:\s*\['
    }

    It 'creates the .claude directory itself - a worktree is a fresh checkout that has none' {
        Test-Path -LiteralPath (Join-Path $script:Worktree '.claude') | Should -BeFalse
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree | Out-Null
        Test-Path -LiteralPath (Join-Path $script:Worktree '.claude') -PathType Container | Should -BeTrue
    }

    It 'overwrites a previous settings file rather than merging into it' {
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\first') | Out-Null
        Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -AdditionalDirectories @('D:\second') | Out-Null
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.additionalDirectories) | Should -Be @('D:\second')
    }

    It 'throws rather than creating a worktree that does not exist' {
        # Writing into a path git never created would leave a directory nothing owns and a worker
        # that appears prepared while its checkout is absent.
        $absent = Join-Path $TestDrive 'no-such-worktree'
        { Set-WorkerWorkspaceSettings -WorktreePath $absent } | Should -Throw '*Worktree not found*'
        Test-Path -LiteralPath $absent | Should -BeFalse
    }

    It 'names the missing worktree in the refusal' {
        $absent = Join-Path $TestDrive 'also-no-such-worktree'
        $err = $null
        try { Set-WorkerWorkspaceSettings -WorktreePath $absent } catch { $err = $_.Exception.Message }
        $err | Should -Not -BeNullOrEmpty
        $err.Contains($absent) | Should -BeTrue -Because 'the reader has to know which path was wrong'
    }
}

# A repository with a .mcp.json shows a picker asking which of its servers to enable, and an
# unattended worker sits on it. The worker's settings approve exactly the servers the file declares,
# and serena's tools are allowed outright, so neither stops a worker on a prompt nobody is there for.
Describe 'a worker''s settings approve the project''s own MCP servers and allow serena''s tools' {
    BeforeAll {
        function Set-McpJson {
            param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
            [System.IO.File]::WriteAllText((Join-Path $Dir '.mcp.json'), $Text)
        }
        function Read-Settings {
            param([Parameter(Mandatory)][string]$Path)
            Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        }
    }

    BeforeEach {
        $script:Worktree = New-CaseDir
        $script:Settings = Join-Path $script:Worktree '.claude\settings.local.json'
    }

    It 'approves exactly the two servers a .mcp.json declares, never every server' {
        Set-McpJson $script:Worktree '{ "mcpServers": { "alpha": { "command": "a" }, "beta": { "type": "http", "url": "http://x" } } }'
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree
        $json = Read-Settings $script:Settings
        @($json.enabledMcpjsonServers) | Should -Be @('alpha', 'beta')
        $json.PSObject.Properties.Name | Should -Not -Contain 'enableAllProjectMcpServers'
    }

    It 'writes a single declared server as a list' {
        Set-McpJson $script:Worktree '{ "mcpServers": { "alpha": {} } }'
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree
        Get-Content -LiteralPath $script:Settings -Raw | Should -Match '"enabledMcpjsonServers"\s*:\s*\['
    }

    It 'writes nothing about project servers where there is no .mcp.json' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -WarningVariable w -WarningAction SilentlyContinue
        $names = (Read-Settings $script:Settings).PSObject.Properties.Name
        $names | Should -Not -Contain 'enabledMcpjsonServers'
        $names | Should -Not -Contain 'enableAllProjectMcpServers'
        @($w).Count | Should -Be 0
        (Get-ProjectMcpServers -Path $script:Worktree).state | Should -Be 'none'
    }

    It 'writes nothing about project servers where the .mcp.json declares none' {
        Set-McpJson $script:Worktree '{ "mcpServers": {} }'
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree
        (Read-Settings $script:Settings).PSObject.Properties.Name | Should -Not -Contain 'enabledMcpjsonServers'
        $r = Get-ProjectMcpServers -Path $script:Worktree
        $r.state | Should -Be 'read'
        @($r.servers).Count | Should -Be 0
    }

    It 'reports an unreadable .mcp.json by name, approves nothing, and still writes the settings' {
        Set-McpJson $script:Worktree '{ "mcpServers": { "alpha": '
        $mcp = Join-Path $script:Worktree '.mcp.json'
        $returned = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree -WarningVariable w -WarningAction SilentlyContinue
        $returned | Should -Be $script:Settings
        @($w).Count | Should -Be 1
        "$($w[0])".Contains($mcp) | Should -BeTrue -Because 'the reader has to know which file could not be read'
        "$($w[0])" | Should -BeLike '*not read*'
        $json = Read-Settings $script:Settings
        $json.PSObject.Properties.Name | Should -Not -Contain 'enabledMcpjsonServers'
        $json.PSObject.Properties.Name | Should -Not -Contain 'enableAllProjectMcpServers'
        @($json.permissions.allow) | Should -Contain 'mcp__serena__*'
    }

    It 'answers unreadable, naming the file and approving nothing, for <name>' -ForEach @(
        @{ name = 'a file that is not JSON';         text = 'not json';                why = '*not valid JSON*' }
        @{ name = 'an empty file';                   text = '';                        why = '*not valid JSON*' }
        @{ name = 'JSON that is not an object';      text = '["alpha"]';               why = '*not hold a JSON object*' }
        @{ name = 'JSON null';                       text = 'null';                    why = '*not hold a JSON object*' }
        @{ name = 'servers that are not an object';  text = '{ "mcpServers": ["a"] }'; why = '*''mcpServers'' value that is not an object*' }
        @{ name = 'a server named twice';            text = '{ "mcpServers": { "a": {}, "a": {} } }'; why = '*could not be read as JSON*' }
        @{ name = 'the servers key named twice';     text = '{ "mcpServers": {}, "mcpServers": {} }'; why = '*could not be read as JSON*' }
    ) {
        Set-McpJson $script:Worktree $text
        $r = Get-ProjectMcpServers -Path $script:Worktree
        $r.state | Should -Be 'unreadable'
        @($r.servers).Count | Should -Be 0
        $r.detail | Should -BeLike $why
        $r.detail.Contains((Join-Path $script:Worktree '.mcp.json')) | Should -BeTrue
    }

    It 'answers unreadable for a .mcp.json that is a directory' {
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Worktree '.mcp.json')
        $r = Get-ProjectMcpServers -Path $script:Worktree
        $r.state  | Should -Be 'unreadable'
        $r.detail | Should -BeLike '*is a directory*'
    }

    It 'allows every tool of the serena server in every worker''s settings' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree
        @((Read-Settings $script:Settings).permissions.allow) | Should -Contain 'mcp__serena__*'
    }

    Context 'in the project''s own checkout, where the settings file is merged' {
        BeforeEach {
            $script:Checkout = New-CaseDir
            $script:CSettings = Join-Path $script:Checkout '.claude\settings.local.json'
            $script:Record = Join-Path (New-CaseDir) 'checkout-settings.json'
            New-Item -ItemType Directory -Force -Path (Split-Path $script:CSettings -Parent) | Out-Null
        }

        It 'keeps every server already approved and every rejection, and adds each declared one once' {
            [System.IO.File]::WriteAllText($script:CSettings,
                '{ "enabledMcpjsonServers": ["beta", "gamma"], "disabledMcpjsonServers": ["delta"] }')
            Set-McpJson $script:Checkout '{ "mcpServers": { "alpha": {}, "beta": {}, "delta": {} } }'
            $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
            $null = Set-CheckoutWorkerSettings -Plan $plan
            $json = Read-Settings $script:CSettings
            @($json.enabledMcpjsonServers)  | Should -Be @('beta', 'gamma', 'alpha', 'delta')
            @($json.disabledMcpjsonServers) | Should -Be @('delta')
        }

        It 'approves nothing from an unreadable .mcp.json, says so by name, and still plans the rest' {
            [System.IO.File]::WriteAllText($script:CSettings, '{ "enabledMcpjsonServers": ["beta"] }')
            Set-McpJson $script:Checkout 'not json'
            $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record `
                        -WarningVariable w -WarningAction SilentlyContinue
            "$($w[0])".Contains((Join-Path $script:Checkout '.mcp.json')) | Should -BeTrue
            $null = Set-CheckoutWorkerSettings -Plan $plan
            $json = Read-Settings $script:CSettings
            @($json.enabledMcpjsonServers) | Should -Be @('beta')
            @($json.permissions.allow)     | Should -Contain 'mcp__serena__*'
        }

        It 'refuses an approved-server value that is not a list, changing nothing' {
            $text = '{ "enabledMcpjsonServers": "alpha" }'
            [System.IO.File]::WriteAllText($script:CSettings, $text)
            Set-McpJson $script:Checkout '{ "mcpServers": { "alpha": {} } }'
            { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
                Should -Throw '*''enabledMcpjsonServers'' value that is not a list*'
            Test-Path -LiteralPath $script:Record | Should -BeFalse
            [System.IO.File]::ReadAllText($script:CSettings) | Should -Be $text
        }

        It 'puts the file back byte for byte at cleanup, approvals and all' {
            $original = '{ "enabledMcpjsonServers": ["beta"] }'
            [System.IO.File]::WriteAllText($script:CSettings, $original)
            Set-McpJson $script:Checkout '{ "mcpServers": { "alpha": {} } }'
            $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
            $null = Set-CheckoutWorkerSettings -Plan $plan
            $null = Restore-CheckoutWorkerSettings -RecordPath $script:Record
            [System.IO.File]::ReadAllText($script:CSettings) | Should -Be $original
        }
    }
}

# Cleanup tells dispatch's own settings file from a worker's edit by the record the writer keeps in
# the worktree's administrative folder under .git.
Describe 'Set-WorkerWorkspaceSettings records what it wrote, and Get-WorkerSettingsState reads it back' {
    BeforeEach {
        $script:Repo = New-CaseDir
        $null = & git init -q -b main $script:Repo 2>&1
        $null = & git -C $script:Repo -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init 2>&1
        $script:Copy = Join-Path $script:Repo '.claude\worktrees\w1'
        $null = & git -C $script:Repo worktree add -q -b worktree-w1 $script:Copy main 2>&1
        $script:File = Join-Path $script:Copy '.claude\settings.local.json'
    }

    It 'writes the record inside the worktree''s own folder under .git, never in the working tree' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy
        $where = Get-WorkerSettingsRecordPath -WorktreePath $script:Copy
        $where.ok | Should -BeTrue
        Test-Path -LiteralPath $where.path -PathType Leaf | Should -BeTrue
        $root = [IO.Path]::GetFullPath((Join-Path $script:Repo '.git\worktrees')) + [IO.Path]::DirectorySeparatorChar
        [IO.Path]::GetFullPath($where.path).StartsWith($root, [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'as-written'
    }

    It 'reads a file changed after the write as changed, and a deleted one as changed' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy
        Add-Content -LiteralPath $script:File -Value ' '
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'changed'
        Remove-Item -LiteralPath $script:File
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'changed'
    }

    It 'answers no-record where the writer never ran' {
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'no-record'
    }

    It 'answers unreadable, naming the record, for a record that is not JSON' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy
        $where = Get-WorkerSettingsRecordPath -WorktreePath $script:Copy
        Set-Content -LiteralPath $where.path -Value 'not json'
        $s = Get-WorkerSettingsState -WorktreePath $script:Copy
        $s.state | Should -Be 'unreadable'
        $s.detail.Contains($where.path) | Should -BeTrue
    }

    It 'answers unreadable for a record missing its hash' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy
        $where = Get-WorkerSettingsRecordPath -WorktreePath $script:Copy
        Set-Content -LiteralPath $where.path -Value '{ "kind": "kingshand-worker-settings", "file": ".claude/settings.local.json" }'
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'unreadable'
    }

    It 'answers unreadable where the folder is not a linked worktree' {
        (Get-WorkerSettingsState -WorktreePath (New-CaseDir)).state | Should -Be 'unreadable'
        (Get-WorkerSettingsState -WorktreePath $script:Repo).state | Should -Be 'unreadable'
    }

    It 'rewrites its own record when the same worktree is prepared again' {
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy -AdditionalDirectories @('D:\first')
        $null = Set-WorkerWorkspaceSettings -WorktreePath $script:Copy -AdditionalDirectories @('D:\second')
        (Get-WorkerSettingsState -WorktreePath $script:Copy).state | Should -Be 'as-written'
    }

    It 'refuses to write over a file at the record''s path it did not write, and writes no settings' {
        $where = Get-WorkerSettingsRecordPath -WorktreePath $script:Copy
        Set-Content -LiteralPath $where.path -Value 'somebody else''s'
        { Set-WorkerWorkspaceSettings -WorktreePath $script:Copy } | Should -Throw '*not a record this module wrote*'
        Get-Content -LiteralPath $where.path -Raw | Should -BeLike "somebody else's*"
        Test-Path -LiteralPath $script:File | Should -BeFalse
    }

    It 'writes no record, and nothing into any .git, for a folder that is not a worktree''s root' {
        $inside = Join-Path $script:Copy 'sub'
        $null = New-Item -ItemType Directory -Force -Path $inside
        $null = Set-WorkerWorkspaceSettings -WorktreePath $inside
        (Get-WorkerSettingsRecordPath -WorktreePath $inside).ok | Should -BeFalse
        Test-Path -LiteralPath (Get-WorkerSettingsRecordPath -WorktreePath $script:Copy).path | Should -BeFalse
    }
}

# Claude Code ignores defaultMode bypassPermissions in a settings.local.json and starts the worker in
# Manual mode, where a write under .claude\ is a protected path that stops on a menu. The grant is a
# PermissionRequest hook in the same file, scoped to the one .claude folder it was written for.
Describe 'the folder-edit grant lets a worker edit its own .claude folder and nothing else' {
    BeforeAll {
        function New-Request {
            param([string]$Tool = 'Edit', [string]$Path, [string]$Key = 'file_path')
            [ordered]@{
                hook_event_name = 'PermissionRequest'
                tool_name       = $Tool
                tool_input      = [ordered]@{ $Key = $Path }
            } | ConvertTo-Json -Compress
        }

        # Runs the hook exactly as Claude Code does: the command from the written settings, spawned
        # with its args and no shell, the request on stdin. Returns what it printed on each stream.
        function Invoke-WrittenHook {
            param([Parameter(Mandatory)][string]$SettingsPath, [Parameter(Mandatory)][string]$Request)
            $json = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
            $h    = @(@($json.hooks.PermissionRequest)[0].hooks)[0]
            $psi  = [System.Diagnostics.ProcessStartInfo]::new($h.command)
            foreach ($a in @($h.args)) { $psi.ArgumentList.Add($a) }
            $psi.RedirectStandardInput  = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError  = $true
            $p = [System.Diagnostics.Process]::Start($psi)
            $p.StandardInput.Write($Request)
            $p.StandardInput.Close()
            $out = $p.StandardOutput.ReadToEnd()
            $err = $p.StandardError.ReadToEnd()
            $p.WaitForExit()
            [pscustomobject]@{ exit = $p.ExitCode; out = $out.Trim(); err = $err }
        }
    }

    BeforeEach {
        $script:Worktree = New-CaseDir
        $script:Claude   = Join-Path $script:Worktree '.claude'
        $script:Settings = Set-WorkerWorkspaceSettings -WorktreePath $script:Worktree
    }

    It 'the written hook, run the way Claude Code runs it, allows an edit under that .claude folder' {
        $r = Invoke-WrittenHook -SettingsPath $script:Settings `
                 -Request (New-Request -Path (Join-Path $script:Claude 'skills\muster\SKILL.md'))
        $r.exit | Should -Be 0
        $d = $r.out | ConvertFrom-Json
        $d.hookSpecificOutput.hookEventName     | Should -Be 'PermissionRequest'
        $d.hookSpecificOutput.decision.behavior | Should -Be 'allow'
    }

    It 'the written hook gives no decision for a file outside that folder, and says why' {
        $other = Join-Path (New-CaseDir) '.claude\skills\x\SKILL.md'
        $r = Invoke-WrittenHook -SettingsPath $script:Settings -Request (New-Request -Path $other)
        $r.exit | Should -Be 0
        $r.out  | Should -BeNullOrEmpty
        $r.err  | Should -BeLike '*is outside*'
    }

    It 'allows Write, MultiEdit and NotebookEdit under the folder too' {
        foreach ($t in 'Write', 'MultiEdit') {
            Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude 2>$null `
                -InputJson (New-Request -Tool $t -Path (Join-Path $script:Claude 'agents\a.md')) |
                Should -Not -BeNullOrEmpty -Because "$t is a file tool"
        }
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude 2>$null `
            -InputJson (New-Request -Tool 'NotebookEdit' -Key 'notebook_path' -Path (Join-Path $script:Claude 'n.ipynb')) |
            Should -Not -BeNullOrEmpty
    }

    It 'gives no decision for <name>' -ForEach @(
        @{ name = 'the folder''s own settings.local.json, which holds the grants'
           path = { Join-Path $script:Claude 'settings.local.json' } }
        @{ name = 'the folder''s own settings.json, which also holds permissions'
           path = { Join-Path $script:Claude 'settings.json' } }
        @{ name = 'a settings file reached through its data stream'
           path = { Join-Path $script:Claude 'settings.json::$DATA' } }
        @{ name = 'a named stream on a file in the folder'
           path = { Join-Path $script:Claude 'skills\x.md:foo' } }
        @{ name = 'a sibling whose name only starts the same'
           path = { Join-Path $script:Worktree '.claude-other\x.md' } }
        @{ name = 'a path that climbs out with ..'
           path = { Join-Path $script:Claude '..\outside.md' } }
        @{ name = 'the worktree itself, outside .claude'
           path = { Join-Path $script:Worktree 'README.md' } }
        @{ name = 'a relative path'
           path = { '.claude\skills\x.md' } }
    ) {
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude 2>$null `
            -InputJson (New-Request -Path (& $path)) | Should -BeNullOrEmpty
    }

    It 'allows a settings.json one level down, which grants nothing' {
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude 2>$null `
            -InputJson (New-Request -Path (Join-Path $script:Claude 'skills\x\settings.json')) |
            Should -Not -BeNullOrEmpty
    }

    It 'gives no decision for a shell tool, even naming a path inside the folder' {
        $req = [ordered]@{ tool_name = 'Bash'; tool_input = @{ command = "echo x > $script:Claude\x.md" } } |
               ConvertTo-Json -Compress
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude -InputJson $req 2>$null | Should -BeNullOrEmpty
    }

    It 'gives no decision through a link that leads out of the folder' {
        $outside = New-CaseDir
        # A junction on Windows; macOS and Linux have none, and a symbolic link is the same escape.
        $kind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        New-Item -ItemType $kind -Path (Join-Path $script:Claude 'linked') -Target $outside | Out-Null
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude 2>$null `
            -InputJson (New-Request -Path (Join-Path $script:Claude 'linked' 'x.md')) | Should -BeNullOrEmpty
    }

    # Unreadable input is no decision, never an allow: the request then meets Claude Code's own flow.
    It 'gives no decision for a request it cannot read: <name>' -ForEach @(
        @{ name = 'not JSON';            json = '{ nope' }
        @{ name = 'empty';               json = '' }
        @{ name = 'not an object';       json = '[1,2]' }
        @{ name = 'no tool';             json = '{"tool_input":{"file_path":"C:\\x"}}' }
        @{ name = 'no path in the input'; json = '{"tool_name":"Edit","tool_input":{}}' }
    ) {
        Resolve-WorkerClaudeFolderEdit -ClaudeDir $script:Claude -InputJson $json 2>$null | Should -BeNullOrEmpty
    }

    It 'the written hook names an unreadable request on stderr rather than deciding' {
        $r = Invoke-WrittenHook -SettingsPath $script:Settings -Request '{ nope'
        $r.out | Should -BeNullOrEmpty
        $r.err | Should -BeLike '*could not be read as JSON*'
    }

    It 'keeps the two grants that were there before it' {
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $json.permissions.defaultMode | Should -Be 'bypassPermissions'
        $json.PSObject.Properties.Name | Should -Contain 'hooks'
    }
}

Describe 'Grant-ClaudeFolderTrust records one worktree as trusted' {
    # A fresh worktree is a directory Claude Code has never seen, so an unattended worker stops on
    # the folder-trust dialog and herdr reports agent_not_ready while the agent sits blocked. The
    # grant is pre-seeded before launch instead: a written, inspectable record that cannot race,
    # rather than a synthetic keystroke sent blind at a security prompt.

    BeforeEach {
        $script:Case   = New-CaseDir
        $script:Config = Join-Path $script:Case '.claude.json'
    }

    It 'writes the key with FORWARD SLASHES, which is how Claude Code stores it' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":{"D:/repo":{"hasTrustDialogAccepted":true}}}' | Out-Null

        $r = Grant-ClaudeFolderTrust -Path 'D:\repo\.claude\worktrees\t-9001' -ConfigPath $script:Config
        $r.granted | Should -BeTrue
        $r.reason  | Should -Be 'written'
        $r.key     | Should -Be 'D:/repo/.claude/worktrees/t-9001'
        $r.key     | Should -Not -Match '\\' -Because 'a backslash key is simply never matched by Claude Code'

        $keys = Get-ProjectKeys -Path $script:Config
        $keys | Should -Contain 'D:/repo/.claude/worktrees/t-9001'
    }

    It 'marks the new entry as having accepted the trust dialog' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":{"D:/repo":{}}}' | Out-Null
        Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config | Out-Null
        $projects = Get-ConfigProjects -Path $script:Config
        [bool]$projects['D:/repo/wt']['hasTrustDialogAccepted'] | Should -BeTrue
    }

    It 'leaves every project that was already there alone' {
        New-ConfigFixture -Path $script:Config `
            -Json '{"projects":{"D:/one":{"a":1},"D:/two":{"b":2}},"other":"kept"}' | Out-Null

        Grant-ClaudeFolderTrust -Path 'D:\three' -ConfigPath $script:Config | Out-Null

        $keys = Get-ProjectKeys -Path $script:Config
        $keys.Count | Should -Be 3
        $keys | Should -Contain 'D:/one'
        $keys | Should -Contain 'D:/two'

        # Top-level settings outside `projects` belong to the user too, and an edit that dropped
        # them would take their whole Claude Code configuration with it.
        $root = [System.Text.Json.Nodes.JsonNode]::Parse([System.IO.File]::ReadAllText($script:Config))
        [string]$root['other'] | Should -Be 'kept'
    }

    It 'is idempotent: a second call reports already and duplicates nothing' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":{"D:/repo":{}}}' | Out-Null

        $first = Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config
        $first.reason | Should -Be 'written'
        $afterFirst = Get-ProjectKeys -Path $script:Config

        $second = Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config
        $second.granted | Should -BeTrue
        $second.reason  | Should -Be 'already'
        $second.key     | Should -Be 'D:/repo/wt'

        $afterSecond = Get-ProjectKeys -Path $script:Config
        $afterSecond.Count | Should -Be $afterFirst.Count
        @($afterSecond | Where-Object { $_ -eq 'D:/repo/wt' }).Count |
            Should -Be 1 -Because 'a re-dispatch into the same worktree must not grow the file'
    }

    It 'treats a trailing separator as the same worktree, not a second one' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":{"D:/repo":{}}}' | Out-Null
        Grant-ClaudeFolderTrust -Path 'D:\repo\wt'  -ConfigPath $script:Config | Out-Null
        $second = Grant-ClaudeFolderTrust -Path 'D:\repo\wt\' -ConfigPath $script:Config
        $second.reason | Should -Be 'already'
        (Get-ProjectKeys -Path $script:Config).Count | Should -Be 2
    }

    It 'returns granted=$false with reason no-config rather than inventing a config file' {
        # No ~\.claude.json means Claude Code has never run here. Writing one on its behalf would
        # be guessing at a schema nobody has seen; dispatch refuses on this result instead.
        Test-Path -LiteralPath $script:Config | Should -BeFalse

        $r = Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config
        $r.granted | Should -BeFalse
        $r.reason  | Should -Be 'no-config'
        $r.key     | Should -BeNullOrEmpty

        Test-Path -LiteralPath $script:Config |
            Should -BeFalse -Because 'the absent config must still be absent afterwards'
    }

    It 'returns granted=$false with reason no-projects when the config has no projects map' {
        New-ConfigFixture -Path $script:Config -Json '{"other":"kept"}' | Out-Null
        $r = Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config
        $r.granted | Should -BeFalse
        $r.reason  | Should -Be 'no-projects'
        $r.key     | Should -Be 'D:/repo/wt'
    }

    It 'leaves no temp file behind' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":{"D:/repo":{}}}' | Out-Null
        Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config | Out-Null
        Test-Path -LiteralPath "$($script:Config).kingshand-tmp" | Should -BeFalse
    }
}

# Claude Code creates a folder's entry the first time it opens it, before the dialog is answered,
# and keeps the entry with the flag false when the dialog is dismissed - so an entry that exists is
# not an entry that is trusted. A checkout dispatch met exactly this: the folder's entry had been
# there for months with the flag false, the grant reported it as already trusted, and the worker
# stopped on the dialog.
Describe 'Grant-ClaudeFolderTrust on an entry that is already there' {
    BeforeEach {
        $script:Case   = New-CaseDir
        $script:Config = Join-Path $script:Case '.claude.json'
    }

    It 'sets a false flag to true, keeping every other key in the entry and its order' {
        New-ConfigFixture -Path $script:Config -Json (
            '{"projects":{"D:/repo":{"allowedTools":["Bash"],"hasTrustDialogAccepted":false,' +
            '"lastSessionId":"abc","lastCost":1.5},"D:/other":{"x":1}},"top":"kept"}') | Out-Null

        $r = Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config
        $r.granted | Should -BeTrue
        $r.reason  | Should -Be 'updated'
        $r.key     | Should -Be 'D:/repo'

        $projects = Get-ConfigProjects -Path $script:Config
        $projects.Count | Should -Be 2 -Because 'an update adds no project'
        $entry = $projects['D:/repo']
        $entry['hasTrustDialogAccepted'].GetValue[bool]() | Should -BeTrue
        @($entry.AsObject() | ForEach-Object Key) |
            Should -Be @('allowedTools', 'hasTrustDialogAccepted', 'lastSessionId', 'lastCost')
        [string]$entry['lastSessionId'] | Should -Be 'abc'
        $entry['allowedTools'].ToJsonString() | Should -Be '["Bash"]'
        $projects['D:/other'].ToJsonString() | Should -Be '{"x":1}'
    }

    It 'adds the flag to an entry that has none, keeping the keys it had' {
        New-ConfigFixture -Path $script:Config -Json (
            '{"projects":{"D:/repo":{"allowedTools":[],"lastSessionId":"abc"}}}') | Out-Null

        $r = Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config
        $r.granted | Should -BeTrue
        $r.reason  | Should -Be 'updated'

        $entry = (Get-ConfigProjects -Path $script:Config)['D:/repo']
        $entry['hasTrustDialogAccepted'].GetValue[bool]() | Should -BeTrue
        @($entry.AsObject() | ForEach-Object Key) |
            Should -Be @('allowedTools', 'lastSessionId', 'hasTrustDialogAccepted')
    }

    It 'treats a flag that is not the JSON value true as not accepted' {
        New-ConfigFixture -Path $script:Config `
            -Json '{"projects":{"D:/repo":{"hasTrustDialogAccepted":"true"}}}' | Out-Null
        (Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config).reason |
            Should -Be 'updated'
        (Get-ConfigProjects -Path $script:Config)['D:/repo']['hasTrustDialogAccepted'].ToJsonString() |
            Should -Be 'true'
    }

    It 'leaves an entry that is already true untouched, without writing the file' {
        $json = '{"projects":{"D:/repo":{"hasTrustDialogAccepted":true,"lastCost":2}}}'
        New-ConfigFixture -Path $script:Config -Json $json | Out-Null
        $stamp = (Get-Item -LiteralPath $script:Config).LastWriteTimeUtc

        $r = Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config
        $r.granted | Should -BeTrue
        $r.reason  | Should -Be 'already'
        [System.IO.File]::ReadAllText($script:Config) | Should -Be $json
        (Get-Item -LiteralPath $script:Config).LastWriteTimeUtc | Should -Be $stamp
    }

    It 'refuses to replace an entry that is not an object, naming it' {
        $json = '{"projects":{"D:/repo":"odd"}}'
        New-ConfigFixture -Path $script:Config -Json $json | Out-Null
        { Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config } |
            Should -Throw '*entry for D:/repo is not a JSON object*'
        [System.IO.File]::ReadAllText($script:Config) | Should -Be $json
    }
}

# A config that cannot be read or written is named, never swallowed into a not-granted result
# that a caller could take for an ordinary state - and the file is left as it was.
Describe 'Grant-ClaudeFolderTrust names a config it cannot read or write' {
    BeforeEach {
        $script:Case   = New-CaseDir
        $script:Config = Join-Path $script:Case '.claude.json'
    }

    It 'throws naming a config that is not JSON, and changes nothing' {
        New-ConfigFixture -Path $script:Config -Json '{ "projects": ' | Out-Null
        { Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config } |
            Should -Throw "*Could not read $($script:Config) as JSON*not recorded*unchanged*"
        [System.IO.File]::ReadAllText($script:Config) | Should -Be '{ "projects": '
    }

    It 'throws naming a projects value that is not an object' {
        New-ConfigFixture -Path $script:Config -Json '{"projects":[]}' | Out-Null
        { Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config } |
            Should -Throw '*projects value is not a JSON object*'
    }

    It 'throws naming a config it cannot write, and leaves the config unchanged' {
        # A directory where the temp file goes is a write that fails on every system, with no
        # permission bits to set or restore.
        $json = '{"projects":{"D:/repo":{"hasTrustDialogAccepted":false}}}'
        New-ConfigFixture -Path $script:Config -Json $json | Out-Null
        $tmp = "$($script:Config).kingshand-tmp"
        New-Item -ItemType Directory -Path $tmp | Out-Null

        { Grant-ClaudeFolderTrust -Path 'D:\repo' -ConfigPath $script:Config } |
            Should -Throw "*Could not write*$($script:Config)*not recorded*unchanged*"
        [System.IO.File]::ReadAllText($script:Config) | Should -Be $json
        Test-Path -LiteralPath $tmp -PathType Container |
            Should -BeTrue -Because 'a directory it did not create is not its to remove'
    }
}

# Where the trust is written when the caller names no file: the one Claude Code itself reads. That
# is CLAUDE_CONFIG_DIR when it is set, on every system, and the home directory otherwise - HOME on
# macOS and Linux, where USERPROFILE does not exist. Both variables point at fixtures in every case,
# so the real file is never in reach.
Describe 'Grant-ClaudeFolderTrust with no -ConfigPath writes where Claude Code reads' {
    BeforeAll {
        $script:SavedConfigDir = $env:CLAUDE_CONFIG_DIR
        $script:SavedProfile   = $env:USERPROFILE
        $script:SavedUnixHome  = $env:HOME
    }
    AfterAll {
        $env:CLAUDE_CONFIG_DIR = $script:SavedConfigDir
        $env:USERPROFILE       = $script:SavedProfile
        $env:HOME              = $script:SavedUnixHome
    }
    BeforeEach {
        $script:Case = New-CaseDir
        $env:CLAUDE_CONFIG_DIR = ''
        $env:USERPROFILE = Join-Path $script:Case 'profile'
        $env:HOME        = Join-Path $script:Case 'home'
    }

    It 'follows CLAUDE_CONFIG_DIR' {
        $env:CLAUDE_CONFIG_DIR = Join-Path $script:Case 'config'
        $config = New-ConfigFixture -Path (Join-Path $env:CLAUDE_CONFIG_DIR '.claude.json') -Json '{"projects":{}}'
        (Grant-ClaudeFolderTrust -Path 'D:\repo\wt').granted | Should -BeTrue
        Get-ProjectKeys -Path $config | Should -Contain 'D:/repo/wt'
    }

    It 'uses HOME on Linux' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $config = New-ConfigFixture -Path (Join-Path $env:HOME '.claude.json') -Json '{"projects":{}}'
        (Grant-ClaudeFolderTrust -Path '/home/x/repo/wt').granted | Should -BeTrue
        Get-ProjectKeys -Path $config | Should -Contain '/home/x/repo/wt'
    }

    It 'uses USERPROFILE on Windows' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Windows' }
        $config = New-ConfigFixture -Path (Join-Path $env:USERPROFILE '.claude.json') -Json '{"projects":{}}'
        (Grant-ClaudeFolderTrust -Path 'D:\repo\wt').granted | Should -BeTrue
        Get-ProjectKeys -Path $config | Should -Contain 'D:/repo/wt'
    }

    It 'throws naming the missing variable rather than writing anywhere' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $env:HOME = ''
        { Grant-ClaudeFolderTrust -Path '/home/x/repo/wt' } | Should -Throw '*HOME*'
    }
}

Describe 'Grant-ClaudeFolderTrust preserves two keys that differ only in case' {
    # THE CASE THIS MODULE'S JsonNode CODE EXISTS FOR. A real ~\.claude.json can hold the same
    # directory twice under keys differing only in drive-letter case - 'D:/code' and 'd:/code' -
    # because Windows treats the paths as one and JSON does not. A PowerShell hashtable round trip
    # would silently merge them and destroy user data; this test is what stops someone
    # "simplifying" the JsonNode code back to `ConvertFrom-Json -AsHashtable`.
    #
    # The failure is silent and total: -AsHashtable merges the pair, the file is written back with
    # one of the two gone, and the user loses that project's history to save four lines of code.
    # Plain ConvertFrom-Json refuses outright with "keys with different casing", which is the same
    # hazard announcing itself rather than hiding.

    BeforeEach {
        $script:Case   = New-CaseDir
        $script:Config = Join-Path $script:Case '.claude.json'
        New-ConfigFixture -Path $script:Config -Json (
            '{"projects":{' +
            '"D:/foo":{"hasTrustDialogAccepted":true,"marker":"upper"},' +
            '"d:/foo":{"hasTrustDialogAccepted":true,"marker":"lower"}}}') | Out-Null
    }

    It 'both keys are still there after the edit' {
        Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config | Out-Null

        $keys = Get-ProjectKeys -Path $script:Config
        $keys | Should -Contain 'D:/foo'
        $keys | Should -Contain 'd:/foo'
        $keys | Should -Contain 'D:/repo/wt'
        $keys.Count | Should -Be 3 -Because 'a hashtable round trip would have merged the pair into one'
    }

    It 'each of the two keeps its own distinct contents' {
        Grant-ClaudeFolderTrust -Path 'D:\repo\wt' -ConfigPath $script:Config | Out-Null

        $projects = Get-ConfigProjects -Path $script:Config
        [string]$projects['D:/foo']['marker'] | Should -Be 'upper'
        [string]$projects['d:/foo']['marker'] | Should -Be 'lower'
    }

    It 'a PowerShell hashtable really does merge them, which is why this is not done that way' {
        # Asserted rather than asserted-about. If a future PowerShell made hashtable keys
        # case-sensitive, this case fails and tells the next reader that the constraint changed -
        # far better than a comment claiming a hazard that no longer exists.
        $h = @{}
        $h['D:/foo'] = 'upper'
        $h['d:/foo'] = 'lower'
        $h.Keys.Count | Should -Be 1 -Because 'PowerShell hashtable keys are case-insensitive'
    }

    It 'ConvertFrom-Json refuses the same file outright, so it is no substitute either' {
        $raw = [System.IO.File]::ReadAllText($script:Config)
        { $raw | ConvertFrom-Json } |
            Should -Throw -Because 'the plain reader announces the hazard instead of hiding it'
    }
}

# A worker in the project's own checkout, with no worktree. The settings file there is the King's,
# so it is edited rather than written, its original is recorded before the first change, and it is
# put back exactly at cleanup - or deleted, where there was none. Each case below is one of the
# things that went wrong when this was done by hand.
Describe 'the permission file in a checkout is backed up, edited and put back' {
    BeforeAll {
        function Set-Original {
            param([Parameter(Mandatory)][string]$Text)
            New-Item -ItemType Directory -Force -Path (Split-Path $script:Settings -Parent) | Out-Null
            [System.IO.File]::WriteAllText($script:Settings, $Text)
        }
    }

    BeforeEach {
        $script:Checkout = New-CaseDir
        $script:Settings = Join-Path $script:Checkout '.claude\settings.local.json'
        $script:Record   = Join-Path (New-CaseDir) 'checkout-settings.json'
    }

    It 'keeps the existing allow list and every other key, and adds the grants' {
        Set-Original '{ "permissions": { "allow": ["Bash(npm test)"] }, "env": { "A": "1" } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record `
                    -AdditionalDirectories @('D:\data\acme-api-session')
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.allow)                 | Should -Be @('Bash(npm test)', 'Monitor', 'mcp__serena__*')
        $json.env.A                                | Should -Be '1'
        $json.permissions.defaultMode              | Should -Be 'bypassPermissions'
        @($json.permissions.additionalDirectories) | Should -Be @('D:\data\acme-api-session')
    }

    It 'adds the brief directory once, beside directories the file already granted' {
        Set-Original '{ "permissions": { "additionalDirectories": ["D:\\shared", "D:\\brief"] } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record `
                    -AdditionalDirectories @('D:\brief')
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.additionalDirectories) | Should -Be @('D:\shared', 'D:\brief')
    }

    It 'adds the folder-edit grant for the checkout''s own .claude folder beside the King''s hooks' {
        Set-Original '{ "hooks": { "PermissionRequest": [ { "matcher": "Bash", "hooks": [] } ], "Stop": [] } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json   = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $groups = @($json.hooks.PermissionRequest)
        $groups.Count       | Should -Be 2
        $groups[0].matcher  | Should -Be 'Bash'
        $json.hooks.PSObject.Properties.Name | Should -Contain 'Stop'
        $scope = [IO.Path]::GetFullPath((Join-Path $script:Checkout '.claude'))
        (@($groups[1].hooks)[0].args -join ' ').Contains("-ClaudeDir '$scope'") | Should -BeTrue
    }

    It 'takes the folder-edit grant back at cleanup, leaving the original byte for byte' {
        $original = '{ "permissions": { "allow": ["Bash(ls)"] } }'
        Set-Original $original
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        (Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).PSObject.Properties.Name |
            Should -Contain 'hooks'

        $null = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $original
        (Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).PSObject.Properties.Name |
            Should -Not -Contain 'hooks'
    }

    # The PowerShell tool switch a worker needs on macOS and Linux, added where the King's file does
    # not name it - and his own value kept where it does.
    It 'adds the PowerShell tool switch to the env block beside the King''s own variables' {
        Set-Original '{ "env": { "A": "1" } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        $json.env.CLAUDE_CODE_USE_POWERSHELL_TOOL | Should -Be '1'
        $json.env.A | Should -Be '1'
    }

    It 'keeps a PowerShell tool value the King set himself' {
        Set-Original '{ "env": { "CLAUDE_CODE_USE_POWERSHELL_TOOL": "0" } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        (Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).env.CLAUDE_CODE_USE_POWERSHELL_TOOL |
            Should -Be '0' -Because 'a value he set himself is his'
    }

    It 'refuses an env value that is not an object, changing nothing' {
        $json = '{ "env": [] }'
        Set-Original $json
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
            Should -Throw '*''env'' value that is not an object*'
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $json
    }

    It 'refuses a hooks value it cannot add to: <name>' -ForEach @(
        @{ name = 'hooks not an object';             json = '{ "hooks": [] }';                         msg = '*''hooks'' value that is not an object*' }
        @{ name = 'PermissionRequest not a list';    json = '{ "hooks": { "PermissionRequest": {} } }'; msg = '*PermissionRequest'' value that is not a list*' }
    ) {
        Set-Original $json
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } | Should -Throw $msg
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $json
    }

    It 'never writes allow: [null] where there was no allow list - only the worker''s own rules' {
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record `
                    -AdditionalDirectories @('D:\brief')
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.allow) | Should -Be @('Monitor', 'mcp__serena__*')
    }

    It 'does not add a rule a second time where the King already allows it' {
        Set-Original '{ "permissions": { "allow": ["Monitor", "Bash(ls)", "mcp__serena__*"] } }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $json = Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json
        @($json.permissions.allow) | Should -Be @('Monitor', 'Bash(ls)', 'mcp__serena__*')
    }

    It 'takes the Monitor rule back at cleanup, leaving the King''s allow list byte for byte' {
        $original = '{ "permissions": { "allow": ["Bash(ls)"] } }'
        Set-Original $original
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        @((Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).permissions.allow) |
            Should -Contain 'Monitor'

        $null = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $original
        @((Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).permissions.allow) |
            Should -Not -Contain 'Monitor'
    }

    It 'takes the Monitor rule back at cleanup by deleting a file that did not exist before' {
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        @((Get-Content -LiteralPath $script:Settings -Raw | ConvertFrom-Json).permissions.allow) |
            Should -Be @('Monitor', 'mcp__serena__*')

        $null = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        Test-Path -LiteralPath $script:Settings | Should -BeFalse
    }

    It 'refuses an allow value that is not a list, and writes nothing' {
        $json = '{ "permissions": { "allow": "Bash(ls)" } }'
        Set-Original $json
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
            Should -Throw '*''allow'' value that is not a list*'
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $json
    }

    It 'refuses a settings file that is not JSON, and writes nothing' {
        Set-Original '{ "permissions": '
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
            Should -Throw '*not valid JSON*'
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be '{ "permissions": '
    }

    It 'refuses a settings file that is not a JSON object' {
        Set-Original '[1, 2]'
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
            Should -Throw '*does not hold a JSON object*'
    }

    It 'refuses a settings file that cannot be read rather than building from the failure' {
        Set-Original '{ "permissions": { "allow": ["Bash(ls)"] } }'
        $lock = [System.IO.File]::Open($script:Settings, 'Open', 'ReadWrite', 'None')
        try {
            { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
                Should -Throw '*could not be read*'
        } finally { $lock.Dispose() }
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    # The record is the only copy of the original. A second dispatch into an un-cleaned checkout
    # would otherwise record the first worker's edit as the original and lose the King's file.
    It 'refuses to overwrite a record it did not just write' {
        Set-Original '{ "a": 1 }'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $before = [System.IO.File]::ReadAllText($script:Record)
        { New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record } |
            Should -Throw '*record already exists*'
        { Set-CheckoutWorkerSettings -Plan $plan } | Should -Throw '*could not be created*'
        [System.IO.File]::ReadAllText($script:Record) | Should -Be $before
    }

    It 'restores the original byte for byte and removes the record' {
        $original = "{`r`n  // a comment of the owner's`r`n  `"permissions`": { `"allow`": [`"Bash(ls)`"] }`r`n}`r`n"
        Set-Original $original
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record `
                    -AdditionalDirectories @('D:\brief')
        $null = Set-CheckoutWorkerSettings -Plan $plan
        [System.IO.File]::ReadAllText($script:Settings) | Should -Not -Be $original

        $r = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        $r.action | Should -Be 'restored'
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be $original
        Test-Path -LiteralPath $script:Record | Should -BeFalse
    }

    It 'deletes the file, and the .claude directory it made, where neither existed before' {
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        Test-Path -LiteralPath $script:Settings | Should -BeTrue

        $r = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        $r.action | Should -Be 'deleted'
        Test-Path -LiteralPath $script:Settings | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Checkout '.claude') | Should -BeFalse
    }

    It 'leaves a .claude directory that existed before, with its other files' {
        New-Item -ItemType Directory -Force -Path (Join-Path $script:Checkout '.claude') | Out-Null
        Set-Content -Path (Join-Path $script:Checkout '.claude\settings.json') -Value '{}'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $null = Restore-CheckoutWorkerSettings -RecordPath $script:Record
        Test-Path -LiteralPath $script:Settings | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Checkout '.claude\settings.json') | Should -BeTrue
    }

    It 'refuses to restore with no record, because nothing says whether a file existed' {
        Set-Original '{ "a": 1 }'
        { Restore-CheckoutWorkerSettings -RecordPath $script:Record } |
            Should -Throw '*no permission-file record*'
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be '{ "a": 1 }'
    }

    It 'refuses a record it cannot parse, and changes nothing' {
        Set-Original '{ "a": 1 }'
        Set-Content -LiteralPath $script:Record -Value '{ not json'
        { Restore-CheckoutWorkerSettings -RecordPath $script:Record } | Should -Throw '*could not be read*'
        [System.IO.File]::ReadAllText($script:Settings) | Should -Be '{ "a": 1 }'
    }

    It 'refuses a record that does not say plainly whether a file existed' {
        @{ settingsPath = $script:Settings; existed = 'yes'; claudeDirCreated = $false; original = $null } |
            ConvertTo-Json | Set-Content -LiteralPath $script:Record
        { Restore-CheckoutWorkerSettings -RecordPath $script:Record } |
            Should -Throw '*does not say plainly*'
    }

    It 'refuses a record whose copy of the original is unreadable' {
        @{ settingsPath = $script:Settings; existed = $true; claudeDirCreated = $false; original = '%%%' } |
            ConvertTo-Json | Set-Content -LiteralPath $script:Record
        { Restore-CheckoutWorkerSettings -RecordPath $script:Record } |
            Should -Throw '*copy of that file is unreadable*'
    }

    # A record is a file anyone could edit, and a cleanup that deletes whatever it names would
    # delete a file it never wrote.
    It 'refuses a record naming anything but a .claude\settings.local.json' {
        $victim = Join-Path $script:Checkout 'important.txt'
        Set-Content -LiteralPath $victim -Value 'keep me'
        @{ settingsPath = $victim; existed = $false; claudeDirCreated = $false; original = $null } |
            ConvertTo-Json | Set-Content -LiteralPath $script:Record
        { Restore-CheckoutWorkerSettings -RecordPath $script:Record } | Should -Throw '*is not a .claude*'
        Test-Path -LiteralPath $victim | Should -BeTrue
    }
}

Describe 'Stop-CheckoutWorker cleans up a checkout worker and never touches the branch or checkout' {
    BeforeEach {
        $script:Checkout = New-CaseDir
        $script:Settings = Join-Path $script:Checkout '.claude\settings.local.json'
        $script:Data     = New-CaseDir
        $script:Record   = Join-Path $script:Data 'acme-api-session\checkout-settings.json'
        New-Item -ItemType Directory -Force -Path (Split-Path $script:Settings -Parent) | Out-Null
        [System.IO.File]::WriteAllText($script:Settings, '{ "permissions": { "allow": ["Bash(ls)"] } }')
        $plan = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        Set-Content -LiteralPath (Join-Path $script:Checkout 'work.txt') -Value 'the work'
    }

    It 'stops the worker, discards its pane and puts the settings back, in that order' {
        $script:order = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent {
            $script:order.Add('stop')
            [pscustomobject]@{ stopped = $true; paneId = 'p7'; paneReusable = $true }
        }
        Mock -ModuleName ClaudeWorkspace Remove-HerdrPane { $script:order.Add("pane $PaneId") }

        $r = Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data
        @($script:order) | Should -Be @('stop', 'pane p7')
        $r.settings | Should -Be 'restored'
        [System.IO.File]::ReadAllText($script:Settings) |
            Should -Be '{ "permissions": { "allow": ["Bash(ls)"] } }'
        Test-Path -LiteralPath $script:Record | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Checkout 'work.txt') | Should -BeTrue
    }

    It 'leaves the pane and the settings in place when the worker does not stop' {
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent {
            [pscustomobject]@{ stopped = $false; paneId = 'p7'; refused = ''; promptBox = '' }
        }
        Mock -ModuleName ClaudeWorkspace Remove-HerdrPane { }
        { Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data } |
            Should -Throw '*did not stop*'
        Should -Invoke -ModuleName ClaudeWorkspace Remove-HerdrPane -Times 0
        Test-Path -LiteralPath $script:Record | Should -BeTrue
    }

    It 'names the refusal and quotes the box when the worker was not stopped for text in its box' {
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent {
            [pscustomobject]@{
                stopped = $false; paneId = 'p7'; refused = 'prompt-box-not-empty'; promptBox = 'half a thought'
            }
        }
        Mock -ModuleName ClaudeWorkspace Remove-HerdrPane { }
        { Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data } |
            Should -Throw "*prompt-box-not-empty*'half a thought'*rally*"
        Should -Invoke -ModuleName ClaudeWorkspace Remove-HerdrPane -Times 0
        Test-Path -LiteralPath $script:Record | Should -BeTrue
    }

    It 'stops nothing when the record cannot be read' {
        Set-Content -LiteralPath $script:Record -Value 'garbage'
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent { [pscustomobject]@{ stopped = $true; paneId = 'p7' } }
        { Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data } |
            Should -Throw '*could not be read*'
        Should -Invoke -ModuleName ClaudeWorkspace Stop-HerdrAgent -Times 0
    }

    It 'keeps the session''s baseline, because a relaunch needs it, and removes it only at -EndSession' {
        $plan = New-CheckoutBaselinePlan -BriefDirectory (Split-Path $script:Record -Parent) `
                    -Name 'acme-api-session' -CheckoutPath $script:Checkout -Branch 'feature-x' -Dirty @('?? wip.txt')
        Set-CheckoutBaseline -Plan $plan | Should -BeTrue
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent { [pscustomobject]@{ stopped = $true; paneId = $null } }

        $r = Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data
        $r.baselineRemoved | Should -BeFalse
        Test-Path -LiteralPath $plan.path | Should -BeTrue

        $again = New-CheckoutSettingsPlan -CheckoutPath $script:Checkout -RecordPath $script:Record
        $null = Set-CheckoutWorkerSettings -Plan $again
        $r = Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $script:Record -DataPath $script:Data -EndSession
        $r.baselineRemoved | Should -BeTrue
        Test-Path -LiteralPath $plan.path | Should -BeFalse
    }
}

Describe 'the checkout baseline tells the King''s uncommitted files from the session''s own' {
    BeforeEach {
        $script:Brief    = New-CaseDir
        $script:Checkout = New-CaseDir
        $first = New-CheckoutBaselinePlan -BriefDirectory $script:Brief -Name 'acme-api-session' `
                     -CheckoutPath $script:Checkout -Branch 'feature-x' -Dirty @('?? wip.txt', ' M base.txt')
        $null = Set-CheckoutBaseline -Plan $first
    }

    It 'labels everything not yours at the first dispatch' {
        $p = New-CheckoutBaselinePlan -BriefDirectory (New-CaseDir) -Name 'acme-api-session' `
                 -CheckoutPath $script:Checkout -Branch 'feature-x' -Dirty @('?? wip.txt')
        $p.exists   | Should -BeFalse
        @($p.notYours) | Should -Be @('?? wip.txt')
        @($p.session).Count | Should -Be 0
    }

    It 'on a relaunch, keeps only the baseline''s files as not yours and the rest as the session''s' {
        $p = New-CheckoutBaselinePlan -BriefDirectory $script:Brief -Name 'acme-api-session' `
                 -CheckoutPath $script:Checkout -Branch 'feature-x' `
                 -Dirty @('?? wip.txt', 'M  base.txt', ' M src/fix.ts', '?? src/new.ts')
        $p.exists | Should -BeTrue
        @($p.notYours) | Should -Be @('?? wip.txt', 'M  base.txt')
        @($p.session)  | Should -Be @(' M src/fix.ts', '?? src/new.ts')
        Set-CheckoutBaseline -Plan $p | Should -BeFalse -Because 'the first dispatch''s baseline is never rewritten'
    }

    It 'refuses a baseline left by a different first dispatch' {
        { New-CheckoutBaselinePlan -BriefDirectory $script:Brief -Name 'acme-api-session' `
              -CheckoutPath $script:Checkout -Branch 'feature-y' -Dirty @() } | Should -Throw '*different first dispatch*'
        { New-CheckoutBaselinePlan -BriefDirectory $script:Brief -Name 'acme-web-session' `
              -CheckoutPath $script:Checkout -Branch 'feature-x' -Dirty @() } | Should -Throw '*different first dispatch*'
    }

    It 'refuses a baseline it cannot read' {
        Set-Content -LiteralPath (Get-CheckoutBaselinePath -BriefDirectory $script:Brief) -Value 'garbage'
        { New-CheckoutBaselinePlan -BriefDirectory $script:Brief -Name 'acme-api-session' `
              -CheckoutPath $script:Checkout -Branch 'feature-x' -Dirty @() } | Should -Throw '*could not be read*'
    }
}

# The default -DataPath is the path the real caller takes: fief passes none, so the record's index
# line is dropped from this installation's own data root. Driven here with KINGSHAND_HOME pointed at
# a throwaway root, so the default resolves somewhere this suite owns.
Describe 'Stop-CheckoutWorker drops the record''s index line from the installation''s own data root' {
    BeforeAll {
        Import-Module "$PSScriptRoot\..\bin\Index.psm1"
        $script:SavedHome = $env:KINGSHAND_HOME
    }
    AfterAll { $env:KINGSHAND_HOME = $script:SavedHome }

    It 'uses the default data root when no -DataPath is passed' {
        $homeDir  = New-CaseDir
        $data     = Join-Path $homeDir 'data'
        $checkout = New-CaseDir
        $record   = Join-Path $data 'acme-api-session\checkout-settings.json'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $checkout -RecordPath $record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $null = Add-IndexEntry -Path $record -Summary 'checkout settings record' -DataPath $data
        (Get-IndexEntries -All -DataPath $data).Count | Should -Be 1

        $env:KINGSHAND_HOME = $homeDir
        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent { [pscustomobject]@{ stopped = $true; paneId = $null } }
        $r = Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $record
        $r.settings | Should -Be 'deleted'
        (Get-IndexEntries -All -DataPath $data).Count | Should -Be 0
    }

    # Dispatch indexes the record under the project it resolved, and a removal touches only the
    # index it names - so the cleanup has to find that project's index rather than the root one.
    It 'drops the line from the project index dispatch wrote it to, and leaves other lines alone' {
        $homeDir  = New-CaseDir
        $data     = Join-Path $homeDir 'data'
        $checkout = New-CaseDir
        $record   = Join-Path $data 'acme-api-session\checkout-settings.json'
        $plan = New-CheckoutSettingsPlan -CheckoutPath $checkout -RecordPath $record
        $null = Set-CheckoutWorkerSettings -Plan $plan
        $null = Add-IndexEntry -Path $record -Summary 'checkout settings record' -Project 'acme-api' `
                    -DataPath $data
        $other = Join-Path $data 'notes.md'
        Set-Content -LiteralPath $other -Value 'n'
        $null = Add-IndexEntry -Path $other -Summary 'unrelated root file' -DataPath $data

        Mock -ModuleName ClaudeWorkspace Stop-HerdrAgent { [pscustomobject]@{ stopped = $true; paneId = $null } }
        $null = Stop-CheckoutWorker -Name 'acme-api-session' -RecordPath $record -DataPath $data `
                    -WarningVariable warned -WarningAction SilentlyContinue

        @($warned).Count | Should -Be 0
        @((Get-IndexEntries -All -DataPath $data) | ForEach-Object { $_.path }) | Should -Be @('data\notes.md')
    }
}

# ---------------------------------------------------------------------------------------------
# The Hand's own env block, where macOS and Linux keep KINGSHAND_HOME and LAVISH_AXI_PORT. The file
# is shared with Claude Code, which writes its own keys there, so the one thing every case below
# protects is everything in it that is not env.<name>.
# ---------------------------------------------------------------------------------------------
Describe 'the Hand''s settings env block is read and written one key at a time' {
    BeforeEach {
        $script:Root = New-CaseDir
        $script:File = Join-Path $script:Root '.claude' 'settings.local.json'
    }

    It 'lives in this installation''s own .claude/settings.local.json' {
        Get-HandSettingsPath -Root $script:Root | Should -Be $script:File
    }

    It 'follows KINGSHAND_HOME when no root is given' {
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $script:Root
            Get-HandSettingsPath | Should -Be $script:File
        } finally { $env:KINGSHAND_HOME = $saved }
    }

    It 'reads nothing, rather than failing, where there is no file or no key yet' {
        Get-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Path $script:File | Should -BeNullOrEmpty
        New-ConfigFixture -Path $script:File -Json '{ "env": { "OTHER": "x" } }' | Out-Null
        Get-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Path $script:File | Should -BeNullOrEmpty
    }

    It 'creates the file and its folder when neither is there' {
        Set-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Value '4388' -Path $script:File | Should -Be $script:File
        Get-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Path $script:File | Should -Be '4388'
    }

    It 'leaves every other key in the file as it was' {
        New-ConfigFixture -Path $script:File -Json (
            '{ "permissions": { "allow": ["Bash(npm test)"] }, "env": { "KEEP": "me" }, "model": "x" }') | Out-Null
        Set-HandSettingsEnvValue -Name 'KINGSHAND_HOME' -Value '/home/u/kingshand' -Path $script:File | Out-Null
        $json = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($json.permissions.allow) | Should -Be @('Bash(npm test)')
        $json.env.KEEP             | Should -Be 'me'
        $json.model                | Should -Be 'x'
        $json.env.KINGSHAND_HOME   | Should -Be '/home/u/kingshand'
    }

    It 'writes the same file again when run twice, with one key and not two' {
        Set-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Value '4388' -Path $script:File | Out-Null
        $first = [IO.File]::ReadAllText($script:File)
        Set-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Value '4388' -Path $script:File | Out-Null
        [IO.File]::ReadAllText($script:File) | Should -Be $first
        @((Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json).env.PSObject.Properties).Count |
            Should -Be 1
    }

    # Writing would mean rewriting a file whose other keys were never read, so each of these is a
    # refusal that leaves the bytes exactly as they were.
    It 'refuses <name>, naming it and changing nothing' -ForEach @(
        @{ name = 'a file that is not JSON';        json = '{ not json';                  msg = '*is not valid JSON*' }
        @{ name = 'a file holding a comment';       json = "{ // mine`n ""a"": 1 }";      msg = '*is not valid JSON*' }
        @{ name = 'a file that is not an object';   json = '[]';                          msg = '*does not hold a JSON object*' }
        @{ name = 'an env value that is not an object'; json = '{ "env": "x" }';          msg = '*''env'' value that is not an object*' }
    ) {
        New-ConfigFixture -Path $script:File -Json $json | Out-Null
        { Set-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Value '4388' -Path $script:File } | Should -Throw $msg
        { Get-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Path $script:File } | Should -Throw $msg
        [IO.File]::ReadAllText($script:File) | Should -Be $json
        Test-Path -LiteralPath "$($script:File).kingshand-tmp" | Should -BeFalse
    }

    It 'refuses a directory where the file should be' {
        New-Item -ItemType Directory -Force -Path $script:File | Out-Null
        { Set-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Value '4388' -Path $script:File } |
            Should -Throw '*is a directory*'
    }

    It 'says a value that is not a string is not one, rather than reading it as unset' {
        New-ConfigFixture -Path $script:File -Json '{ "env": { "LAVISH_AXI_PORT": 4388 } }' | Out-Null
        { Get-HandSettingsEnvValue -Name 'LAVISH_AXI_PORT' -Path $script:File } | Should -Throw '*not a string*'
    }
}
