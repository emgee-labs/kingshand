#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\Invoke-ChronicleGuard.ps1 runs as a Stop hook at every turn end, in the Hand's checkout and in
# every worker's copy of the repository alike. Every case runs the script as its own process, the
# way the hook does, against a throwaway root under TestDrive with its own transcript - the live
# state\ is never read and never written here.

BeforeAll {
    $script:Guard = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Invoke-ChronicleGuard.ps1'

    function New-GuardRoot {
        param([Parameter(Mandatory)][string]$Name)
        $root = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.git') | Out-Null
        $root
    }

    # One transcript line per record, written as JSON lines exactly as the harness writes them.
    function New-Usage {
        param([long]$Tokens, [string]$Model = 'some-model')
        @{ type = 'assistant'; isSidechain = $false; uuid = [guid]::NewGuid().ToString()
           message = @{ role = 'assistant'; model = $Model; content = @(@{ type = 'text'; text = 'ok' })
                        usage = @{ input_tokens = 10; cache_creation_input_tokens = 0
                                   cache_read_input_tokens = $Tokens - 10 } } }
    }
    function New-Boundary {
        param([string]$Uuid = [guid]::NewGuid().ToString())
        @{ type = 'system'; subtype = 'compact_boundary'; uuid = $Uuid
           compactMetadata = @{ trigger = 'auto'; preTokens = 1 } }
    }
    function New-SkillCall {
        param([string]$Skill = 'chronicle')
        @{ type = 'assistant'; uuid = [guid]::NewGuid().ToString()
           message = @{ role = 'assistant'; model = 'some-model'
                        content = @(@{ type = 'tool_use'; id = 't1'; name = 'Skill'; input = @{ skill = $Skill } }) } }
    }
    function New-TypedCommand {
        param([string]$Name = 'chronicle')
        @{ type = 'user'; uuid = [guid]::NewGuid().ToString()
           message = @{ role = 'user'
                        content = "<command-message>$Name</command-message>`n<command-name>/$Name</command-name>" } }
    }

    function Set-Transcript {
        param([Parameter(Mandatory)][string]$Root, [object[]]$Records, [string]$Raw)
        $path = Join-Path $Root 'transcript.jsonl'
        $lines = @($Records | ForEach-Object { $_ | ConvertTo-Json -Depth 10 -Compress })
        if ($Raw) { $lines += $Raw }
        Set-Content -LiteralPath $path -Value $lines -Encoding utf8NoBOM
        $path
    }

    # Runs the hook as the harness does: a fresh process, the payload on stdin, the project
    # directory and the installation root in the environment.
    function Invoke-Guard {
        param(
            [Parameter(Mandatory)][string]$Root,
            [string]$Project = $Root,
            [string]$Transcript = (Join-Path $Root 'transcript.jsonl'),
            [string]$Session = 'session-1',
            [string]$Payload,
            [switch]$StopHookActive
        )
        if (-not $PSBoundParameters.ContainsKey('Payload')) {
            $Payload = @{ session_id = $Session; transcript_path = $Transcript
                          hook_event_name = 'Stop'; stop_hook_active = [bool]$StopHookActive } |
                       ConvertTo-Json -Compress
        }
        $errFile = Join-Path $TestDrive "stderr-$([guid]::NewGuid()).txt"
        $saved = @{ home = $env:KINGSHAND_HOME; project = $env:CLAUDE_PROJECT_DIR }
        try {
            $env:KINGSHAND_HOME = $Root
            $env:CLAUDE_PROJECT_DIR = $Project
            $out = $Payload | pwsh -NoProfile -File $script:Guard 2> $errFile
            $code = $LASTEXITCODE
        } finally {
            $env:KINGSHAND_HOME = $saved.home
            $env:CLAUDE_PROJECT_DIR = $saved.project
        }
        [pscustomobject]@{
            Code   = $code
            Out    = (@($out) -join "`n").Trim()
            Err    = (Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue) ?? ''
            Block  = $(if ("$out".Trim()) { "$out" | ConvertFrom-Json } else { $null })
        }
    }

    function Get-StatePath { param([string]$Root) Join-Path $Root 'state\chronicle-guard.json' }
    function Set-State {
        param([string]$Root, [string]$Text)
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'state') | Out-Null
        Set-Content -LiteralPath (Get-StatePath $Root) -Value $Text -Encoding utf8NoBOM -NoNewline
    }
}

Describe 'the chronicle guard asks once the context crosses its line' {
    It 'is on with no state file at all, and asks over the default line' {
        $root = New-GuardRoot 'default-on'
        Set-Transcript $root @((New-Usage 100000), (New-Usage 180000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Code | Should -Be 0
        $r.Block.decision | Should -Be 'block'
        $r.Block.reason | Should -Match 'chronicle'
        $r.Block.reason | Should -Match '180000'
    }

    It 'stays quiet under the default line' {
        $root = New-GuardRoot 'under-default'
        Set-Transcript $root @((New-Usage 170000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Code | Should -Be 0
        $r.Out | Should -BeNullOrEmpty
        Test-Path (Get-StatePath $root) | Should -BeFalse
    }

    It 'reads the line from the state file' {
        $root = New-GuardRoot 'own-line'
        Set-State $root '{"threshold": 50000}'
        Set-Transcript $root @((New-Usage 60000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
    }

    It 'asks once per crossing, even on a turn the hook itself continued' {
        $root = New-GuardRoot 'once'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
        Set-Transcript $root @((New-Usage 180000), (New-Usage 185000)) | Out-Null
        (Invoke-Guard $root -StopHookActive).Out | Should -BeNullOrEmpty
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
    }

    # Gating on stop_hook_active would miss this one: the first reading over the line arrives on a
    # turn that some other block continued.
    It 'asks on a turn the hook continued when that turn is the crossing' {
        $root = New-GuardRoot 'active'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root -StopHookActive).Block.decision | Should -Be 'block'
    }

    It 'never freezes the default line into the file it writes' {
        $root = New-GuardRoot 'no-freeze'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        Invoke-Guard $root | Out-Null
        $saved = Get-Content -LiteralPath (Get-StatePath $root) -Raw | ConvertFrom-Json -AsHashtable
        @($saved.Keys) | Should -Be @('crossings')
        $saved.crossings.Contains('session-1') | Should -BeTrue
    }

    It 'keeps the King''s own settings when it records a crossing' {
        $root = New-GuardRoot 'keep-settings'
        Set-State $root '{"enabled": true, "threshold": 50000}'
        Set-Transcript $root @((New-Usage 60000)) | Out-Null
        Invoke-Guard $root | Out-Null
        $saved = Get-Content -LiteralPath (Get-StatePath $root) -Raw | ConvertFrom-Json -AsHashtable
        $saved.enabled | Should -BeTrue
        $saved.threshold | Should -Be 50000
    }
}

Describe 'the chronicle guard re-arms' {
    It 're-arms once the context drops below two-thirds of the line' {
        $root = New-GuardRoot 'rearm-drop'
        Set-State $root '{"threshold": 90000}'
        Set-Transcript $root @((New-Usage 95000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
        Set-Transcript $root @((New-Usage 61000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
        Set-Transcript $root @((New-Usage 95000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty -Because 'two-thirds of 90000 is 60000 and 61000 is not under it'
        Set-Transcript $root @((New-Usage 59000)) | Out-Null
        Invoke-Guard $root | Out-Null
        Set-Transcript $root @((New-Usage 95000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
    }

    It 're-arms after a compaction even where the context stays over two-thirds of the line' {
        $root = New-GuardRoot 'rearm-compact'
        Set-State $root '{"threshold": 90000}'
        Set-Transcript $root @((New-Usage 95000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
        Set-Transcript $root @((New-Usage 95000), (New-Boundary 'b-1'), (New-Usage 70000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
        Set-Transcript $root @((New-Usage 95000), (New-Boundary 'b-1'), (New-Usage 70000), (New-Usage 92000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
        # And the same boundary does not re-arm it twice.
        Set-Transcript $root @((New-Boundary 'b-1'), (New-Usage 92000), (New-Usage 93000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
    }

    It 'asks a session it has not asked yet' {
        $root = New-GuardRoot 'new-session'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root -Session 'one').Block.decision | Should -Be 'block'
        (Invoke-Guard $root -Session 'two').Block.decision | Should -Be 'block'
    }

    # Two sessions open in the same checkout must not re-arm each other at every turn end.
    It 'asks each of two concurrent sessions once, however they interleave' {
        $root = New-GuardRoot 'two-sessions'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root -Session 'one').Block.decision | Should -Be 'block'
        (Invoke-Guard $root -Session 'two').Block.decision | Should -Be 'block'
        (Invoke-Guard $root -Session 'one').Out | Should -BeNullOrEmpty
        (Invoke-Guard $root -Session 'two').Out | Should -BeNullOrEmpty
        (Invoke-Guard $root -Session 'one').Out | Should -BeNullOrEmpty
    }

    It 'keeps only the newest sixteen sessions' {
        $root = New-GuardRoot 'many-sessions'
        $old = [ordered]@{}
        foreach ($i in 1..16) { $old["s$i"] = @{ boundary = $null } }
        Set-State $root (@{ crossings = $old } | ConvertTo-Json -Depth 4)
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root -Session 'newest').Block.decision | Should -Be 'block'
        $saved = Get-Content -LiteralPath (Get-StatePath $root) -Raw | ConvertFrom-Json -AsHashtable
        $saved.crossings.Count | Should -Be 16
        $saved.crossings.Contains('s1') | Should -BeFalse
        $saved.crossings.Contains('newest') | Should -BeTrue
    }

    It 'tells a worker in the same checkout not to run it' {
        $root = New-GuardRoot 'worker-note'
        Set-Transcript $root @((New-Usage 180000)) | Out-Null
        (Invoke-Guard $root).Block.reason | Should -Match 'worker the Hand dispatched'
    }
}

Describe 'a chronicle run consumes the crossing' {
    It 'counts chronicle run as a Skill tool call' {
        $root = New-GuardRoot 'ran-skill'
        Set-Transcript $root @((New-Usage 100000), (New-Usage 180000), (New-SkillCall), (New-Usage 182000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
        Set-Transcript $root @((New-Usage 100000), (New-Usage 180000), (New-SkillCall), (New-Usage 182000), (New-Usage 190000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty -Because 'the crossing was recorded as handled'
        (Get-Content -LiteralPath (Get-StatePath $root) -Raw | ConvertFrom-Json -AsHashtable).crossings.Contains('session-1') |
            Should -BeTrue
    }

    It 'counts chronicle typed as a command' {
        $root = New-GuardRoot 'ran-typed'
        Set-Transcript $root @((New-Usage 180000), (New-TypedCommand), (New-Usage 182000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
    }

    It 'does not count a run from before the context last dropped under the line' {
        $root = New-GuardRoot 'ran-earlier'
        Set-Transcript $root @((New-SkillCall), (New-Usage 100000), (New-Usage 180000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
    }

    It 'does not count another skill or another command' {
        $root = New-GuardRoot 'ran-other'
        Set-Transcript $root @((New-Usage 100000), (New-SkillCall 'survey'), (New-TypedCommand 'compact'), (New-Usage 180000)) | Out-Null
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
    }
}

Describe 'the chronicle guard is silent outside the Hand''s own checkout' {
    It 'says nothing where the project is not this installation''s root' {
        $root = New-GuardRoot 'hand'
        $worker = New-GuardRoot 'worker-copy'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root -Project $worker
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -BeNullOrEmpty
        Test-Path (Get-StatePath $root) | Should -BeFalse
    }

    It 'says nothing in a linked worktree, where the project is its own root' {
        $root = Join-Path $TestDrive 'linked'
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        Set-Content -LiteralPath (Join-Path $root '.git') -Value 'gitdir: elsewhere'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        (Invoke-Guard $root).Out | Should -BeNullOrEmpty
        Test-Path (Get-StatePath $root) | Should -BeFalse
    }

    It 'says nothing when switched off' {
        $root = New-GuardRoot 'off'
        Set-State $root '{"enabled": false}'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        Get-Content -LiteralPath (Get-StatePath $root) -Raw | Should -Be '{"enabled": false}'
    }
}

# Every failure exits 0, blocks nothing, writes nothing, and names itself on stderr.
Describe 'every failure exits without blocking and says why' {
    It 'a state file that is not JSON' {
        $root = New-GuardRoot 'bad-json'
        Set-State $root 'not json at all'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Code | Should -Be 0; $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'not readable JSON'
        Get-Content -LiteralPath (Get-StatePath $root) -Raw | Should -Be 'not json at all'
    }

    It 'a state file that is another tool''s record is left untouched' {
        $root = New-GuardRoot 'not-ours'
        Set-State $root '{"owner": "someone-else", "hold": 1}'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'key this guard does not own'
        Get-Content -LiteralPath (Get-StatePath $root) -Raw | Should -Be '{"owner": "someone-else", "hold": 1}'
    }

    It 'a state file holding <Case>' -ForEach @(
        @{ Case = 'an array';                Text = '[1,2]';                         Why = 'does not hold a JSON object' }
        @{ Case = 'enabled as a string';     Text = '{"enabled": "off"}';            Why = 'enabled that is not true or false' }
        @{ Case = 'a zero threshold';        Text = '{"threshold": 0}';              Why = 'threshold that is not a whole number' }
        @{ Case = 'a fractional threshold';  Text = '{"threshold": 1.5}';            Why = 'threshold that is not a whole number' }
        @{ Case = 'crossings as a list';     Text = '{"crossings": [1]}';            Why = 'crossings that are not this guard''s record' }
        @{ Case = 'a malformed crossing';    Text = '{"crossings": {"s": {"boundary": 1}}}'; Why = 'crossings that are not this guard''s record' }
    ) {
        $root = New-GuardRoot "bad-$($Case -replace '\W', '-')"
        Set-State $root $Text
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Code | Should -Be 0; $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match ([regex]::Escape($Why))
        Get-Content -LiteralPath (Get-StatePath $root) -Raw | Should -Be $Text
    }

    It 'a state path that is a directory' {
        $root = New-GuardRoot 'state-dir'
        New-Item -ItemType Directory -Force -Path (Get-StatePath $root) | Out-Null
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'is not a file'
    }

    It 'a payload that is not JSON' {
        $root = New-GuardRoot 'bad-payload'
        $r = Invoke-Guard $root -Payload 'nope'
        $r.Code | Should -Be 0; $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'payload is not JSON'
    }

    It 'a payload naming no transcript' {
        $root = New-GuardRoot 'no-transcript-field'
        $r = Invoke-Guard $root -Payload '{"session_id":"s"}'
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'names no transcript'
    }

    It 'a payload naming no session' {
        $root = New-GuardRoot 'no-session-field'
        $t = Set-Transcript $root @((New-Usage 900000))
        $r = Invoke-Guard $root -Payload (@{ transcript_path = $t } | ConvertTo-Json -Compress)
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'names no session'
    }

    It 'a transcript that is not there' {
        $root = New-GuardRoot 'missing-transcript'
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'is not there'
    }

    It 'a transcript line that will not decode' {
        $root = New-GuardRoot 'bad-line'
        Set-Transcript $root @((New-Usage 900000)) -Raw '{"type": "assistant", broken' | Out-Null
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'will not decode'
        Test-Path (Get-StatePath $root) | Should -BeFalse
    }

    It 'a transcript with no context reading' {
        $root = New-GuardRoot 'no-reading'
        Set-Transcript $root @((New-TypedCommand 'compact'), (New-Usage 900000 -Model '<synthetic>')) | Out-Null
        $r = Invoke-Guard $root
        $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'no context reading'
    }

    It 'a state file that cannot be written' {
        $root = New-GuardRoot 'unwritable'
        # A file where the state directory should be, so the directory cannot be made.
        Set-Content -LiteralPath (Join-Path $root 'state') -Value 'in the way'
        Set-Transcript $root @((New-Usage 900000)) | Out-Null
        $r = Invoke-Guard $root
        $r.Code | Should -Be 0; $r.Out | Should -BeNullOrEmpty
        $r.Err | Should -Match 'chronicle guard:'
    }
}

Describe 'the transcript tail' {
    # Only the end of a long transcript is read, and a read that starts mid-line drops that line
    # rather than failing to decode it.
    It 'reads the newest reading from the end of a transcript longer than the tail' {
        $root = New-GuardRoot 'long'
        $pad = 'x' * 600000
        $big = @{ type = 'user'; message = @{ role = 'user'; content = $pad } }
        Set-Transcript $root (@(1..8 | ForEach-Object { $big }) + @(New-Usage 180000)) | Out-Null
        (Get-Item (Join-Path $root 'transcript.jsonl')).Length | Should -BeGreaterThan 4MB
        (Invoke-Guard $root).Block.decision | Should -Be 'block'
    }
}
