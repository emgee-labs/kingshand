#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\Dependencies.psm1 is exercised with no network, no npm and no herdr. Each narrow reader - npm's
# JSON, a binary's version line, a web document, herdr's own version - is mocked inside the module,
# so every case below drives the public functions with exactly the answer a tool could give.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Dependencies.psm1" -Force

    $script:RepoRoot = Resolve-Path "$PSScriptRoot\.."

    $script:Digest = 'd2c6c9c971c43a0bfdde8c692a9a1a7a45c3e4807cd01ae45662b4734fac1cbf'

    # A manifest written to a directory of its own, with whatever entries a case needs.
    function New-PinRoot {
        param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'dependencies.json') -Value $Json -Encoding utf8
        $dir
    }

    $script:HerdrEntry = "`"herdr`":{`"source`":`"herdr`",`"version`":`"0.9.5`",`"protocol`":22,`"sha256`":{`"windows-x86_64`":`"$($script:Digest)`"}}"
    $script:NpmEntry   = '"tasks-axi":{"source":"npm","package":"tasks-axi","version":"0.2.6"}'
    $script:GhEntry    = '"no-mistakes":{"source":"github","repository":"acme/no-mistakes","version":"1.84.0"}'
    $script:MinEntry   = '"claude-code":{"source":"npm","package":"@acme/cli","minimum":"2.1.307"}'

    # Which digest a herdr pin is read for depends on the machine. The fixtures above carry the
    # Windows one, so every case reads as a Windows machine unless it says otherwise - the
    # per-platform choice has its own cases below, each overriding this.
    Mock -ModuleName Dependencies Get-HerdrPlatformKey { 'windows-x86_64' }

    # herdr's own file name on the host running the suite: herdr.exe on Windows, herdr elsewhere.
    $script:HostHerdr = if ($IsWindows) { 'herdr.exe' } else { 'herdr' }
}

Describe 'a herdr pin is read for the machine it runs on' {
    It 'reads the <key> digest from the tracked manifest' -ForEach @(
        @{ key = 'windows-x86_64' }, @{ key = 'linux-x86_64' }, @{ key = 'linux-aarch64' },
        @{ key = 'macos-x86_64' }, @{ key = 'macos-aarch64' }
    ) {
        $k = $key
        Mock -ModuleName Dependencies Get-HerdrPlatformKey { $k }.GetNewClosure()
        $pins = Read-DependencyPins -Path (Join-Path $script:RepoRoot 'dependencies.json')
        $h = @($pins | Where-Object name -eq 'herdr')[0]
        $published = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'dependencies.json') -Raw |
                      ConvertFrom-Json).herdr.sha256.$k
        Get-HerdrPinnedDigest -Pin $h | Should -Be $published.ToLowerInvariant()
    }

    It 'refuses a manifest with no digest for this machine, naming the machine' {
        Mock -ModuleName Dependencies Get-HerdrPlatformKey { 'linux-aarch64' }
        $root = New-PinRoot -Json "{$($script:HerdrEntry)}"
        { Read-DependencyPins -Path (Join-Path $root 'dependencies.json') } |
            Should -Throw '*no SHA-256 for linux-aarch64*'
    }

    It 'knows the bundled copy by this system''s file name' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        $manifest = Join-Path (New-PinRoot -Json "{$($script:HerdrEntry)}") 'dependencies.json'
        $pin  = (Read-DependencyPins -Path $manifest)[0]
        $root = Join-Path $TestDrive 'unix-install'
        $exe  = Join-Path $root 'tools' 'herdr' 'herdr'
        Mock -ModuleName Dependencies Get-HerdrVersion {
            [pscustomobject]@{ version = '0.9.5'; protocol = 22; path = $exe; detail = '' }
        }.GetNewClosure()
        (Get-InstalledDependencyVersion -Pin $pin -Root $root).bundled | Should -BeTrue
    }
}

Describe 'the tracked manifest' {
    It 'pins herdr 0.9.5, protocol 22, with its Windows digest' {
        $pins = Read-DependencyPins -Path (Join-Path $script:RepoRoot 'dependencies.json')
        $h = @($pins | Where-Object name -eq 'herdr')[0]
        $h.version  | Should -Be '0.9.5'
        $h.protocol | Should -Be 22
        Get-HerdrPinnedDigest -Pin $h | Should -Be $script:Digest
    }

    It 'pins every dependency the release depends on, and Claude Code by minimum only' {
        $pins = Read-DependencyPins -Path (Join-Path $script:RepoRoot 'dependencies.json')
        @($pins.name) | Should -Be @('herdr', 'no-mistakes', 'lavish-axi', 'tasks-axi', 'claude-code')
        $c = @($pins | Where-Object name -eq 'claude-code')[0]
        $c.minimum | Should -Not -BeNullOrEmpty
        $c.version | Should -BeNullOrEmpty -Because 'it updates itself, so only a floor is pinned'
        @($pins | Where-Object { $_.name -ne 'claude-code' -and -not $_.version }).Count | Should -Be 0
    }
}

# Statute's collection-return rule: the list itself on assignment, at every size, from each reader.
Describe 'the pin lists come back whole' {
    BeforeAll {
        $script:ShapeEntries = @($script:NpmEntry, $script:GhEntry, $script:MinEntry)
        function New-ShapeRoot {
            param([int]$Count)
            New-PinRoot -Json ('{' + (@($script:ShapeEntries | Select-Object -First $Count) -join ',') + '}')
        }
    }

    It 'reads <n> pins as a list on assignment' -TestCases @(@{ n = 0 }, @{ n = 1 }, @{ n = 3 }) {
        $pins = Read-DependencyPins -Path (Join-Path (New-ShapeRoot $n) 'dependencies.json')
        $pins -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $pins.Count | Should -Be $n
    }

    It 'returns <n> status rows as a list on assignment' -TestCases @(@{ n = 0 }, @{ n = 1 }, @{ n = 3 }) {
        Mock -ModuleName Dependencies Get-InstalledDependencyVersion {
            [pscustomobject]@{ found = $true; version = '9.9.9'; path = 'C:\x'; bundled = $false; detail = '' }
        }
        $rows = Get-DependencyPinStatus -Root (New-ShapeRoot $n)
        $rows -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $rows.Count | Should -Be $n
    }

    It 'returns <n> report rows as a list on assignment' -TestCases @(@{ n = 0 }, @{ n = 1 }, @{ n = 3 }) {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"tag_name":"v1.84.0"}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Invoke-NpmJson { '"0.2.6"' | ConvertFrom-Json }
        $rows = Get-DependencyPinReport -Root (New-ShapeRoot $n)
        $rows -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $rows.Count | Should -Be $n
    }

    # The script runs the report itself, against the network, so only the empty manifest is
    # reachable here without one - the report's own sizes are covered by the case above.
    It 'is returned whole by bin\Update-DependencyPins.ps1 too' {
        $rows = & "$PSScriptRoot\..\bin\Update-DependencyPins.ps1" -Root (New-ShapeRoot 0)
        $rows -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $rows.Count | Should -Be 0
    }
}

Describe 'Read-DependencyPins refuses a manifest it cannot trust, by name' {
    It 'refuses <why>' -ForEach @(
        @{ why = 'a missing file';                 json = $null }
        @{ why = 'text that is not JSON';          json = '{ not json' }
        @{ why = 'an unknown source';              json = '{"x":{"source":"pip","version":"1.0.0"}}' }
        @{ why = 'both version and minimum';       json = '{"x":{"source":"npm","package":"x","version":"1.0.0","minimum":"1.0.0"}}' }
        @{ why = 'neither version nor minimum';    json = '{"x":{"source":"npm","package":"x"}}' }
        @{ why = 'a version that is not three numbers'; json = '{"x":{"source":"npm","package":"x","version":"latest"}}' }
        @{ why = 'an npm entry with no package';   json = '{"x":{"source":"npm","version":"1.0.0"}}' }
        @{ why = 'a GitHub entry with no repository'; json = '{"x":{"source":"github","version":"1.0.0"}}' }
        @{ why = 'a herdr entry with no protocol'; json = '{"herdr":{"source":"herdr","version":"0.9.5","sha256":{"windows-x86_64":"' + ('a' * 64) + '"}}}' }
        @{ why = 'a herdr entry with no Windows digest'; json = '{"herdr":{"source":"herdr","version":"0.9.5","protocol":22,"sha256":{"linux-x86_64":"' + ('a' * 64) + '"}}}' }
    ) {
        $path = if ($null -eq $json) { Join-Path $TestDrive 'absent\dependencies.json' }
                else { Join-Path (New-PinRoot -Json $json) 'dependencies.json' }
        { Read-DependencyPins -Path $path } | Should -Throw
    }

    It 'names the entry that is wrong' {
        $root = New-PinRoot -Json '{"lavish-axi":{"source":"npm","version":"1.0.0"}}'
        { Read-DependencyPins -Path (Join-Path $root 'dependencies.json') } | Should -Throw "*'lavish-axi'*"
    }
}

Describe 'ConvertTo-DependencyVersion reads three numbers and nothing else' {
    It 'reads <text> as <expected>' -ForEach @(
        @{ text = '0.9.5';      expected = '0.9.5' }
        @{ text = 'v1.84.0';    expected = '1.84.0' }
        @{ text = ' 2.1.307 ';  expected = '2.1.307' }
    ) {
        "$(ConvertTo-DependencyVersion -Text $text)" | Should -Be $expected
    }

    It 'reads <text> as no version at all' -ForEach @(
        @{ text = '' }, @{ text = '1.2' }, @{ text = '1.0.0-rc1' }, @{ text = 'latest' }
    ) {
        ConvertTo-DependencyVersion -Text $text | Should -BeNullOrEmpty
    }
}

Describe 'Test-DependencyMoveBreaking marks a move that may break a caller' {
    It '<from> to <to> is breaking: <expected>' -ForEach @(
        @{ from = '1.84.0'; to = '1.90.2'; expected = $false }
        @{ from = '1.84.0'; to = '2.0.0';  expected = $true }
        @{ from = '0.9.5';  to = '0.9.6';  expected = $false }
        @{ from = '0.9.5';  to = '0.10.0'; expected = $true }
        @{ from = '0.0.3';  to = '0.0.4';  expected = $true }
    ) {
        Test-DependencyMoveBreaking -From $from -To $to | Should -Be $expected
    }

    It 'calls a herdr protocol change breaking whatever the version says' {
        Test-DependencyMoveBreaking -From '0.9.5' -To '0.9.6' -FromProtocol 22 -ToProtocol 23 | Should -BeTrue
    }

    It 'answers nothing, rather than false, when a version could not be read' {
        Test-DependencyMoveBreaking -From '0.9.5' -To '' | Should -BeNullOrEmpty
    }
}

Describe 'Get-InstalledDependencyVersion reads each version from the tool that owns it' {
    BeforeAll {
        $pins = Read-DependencyPins -Path (Join-Path (New-PinRoot -Json "{$($script:HerdrEntry),$($script:NpmEntry),$($script:GhEntry),$($script:MinEntry)}") 'dependencies.json')
        $script:PinHerdr = $pins[0]; $script:PinNpm = $pins[1]; $script:PinGh = $pins[2]; $script:PinMin = $pins[3]
        $script:FakeRoot = Join-Path $TestDrive 'install'
    }

    Context 'herdr' {
        It 'reads the version herdr reports, and knows the copy under this root''s tools\ as its own' {
            $exe = Join-Path $script:FakeRoot 'tools' 'herdr' $script:HostHerdr
            Mock -ModuleName Dependencies Get-HerdrVersion { [pscustomobject]@{ version = '0.8.2'; protocol = 20; path = $exe; detail = '' } }
            $r = Get-InstalledDependencyVersion -Pin $script:PinHerdr -Root $script:FakeRoot
            $r.found   | Should -BeTrue
            $r.version | Should -Be '0.8.2'
            $r.bundled | Should -BeTrue
        }

        It 'does not claim a herdr under another installation''s tools\ as its own' {
            Mock -ModuleName Dependencies Get-HerdrVersion {
                [pscustomobject]@{ version = '0.8.2'; protocol = 20; path = (Join-Path $TestDrive 'other\tools\herdr\herdr.exe'); detail = '' }
            }
            (Get-InstalledDependencyVersion -Pin $script:PinHerdr -Root $script:FakeRoot).bundled | Should -BeFalse
        }

        It 'reads a herdr whose version could not be read as unreadable, not as any version' {
            Mock -ModuleName Dependencies Get-HerdrVersion { [pscustomobject]@{ version = $null; protocol = $null; path = 'C:\x\herdr.exe'; detail = 'no client version' } }
            $r = Get-InstalledDependencyVersion -Pin $script:PinHerdr -Root $script:FakeRoot
            $r.found   | Should -BeTrue
            $r.version | Should -BeNullOrEmpty
            $r.detail  | Should -Match 'no client version'
        }

        It 'reads no herdr as not installed' {
            Mock -ModuleName Dependencies Get-HerdrVersion { [pscustomobject]@{ version = $null; protocol = $null; path = $null; detail = 'herdr was not found' } }
            (Get-InstalledDependencyVersion -Pin $script:PinHerdr -Root $script:FakeRoot).found | Should -BeFalse
        }
    }

    Context 'the review gate' {
        BeforeEach { Mock -ModuleName Dependencies Get-NoMistakesCommandPath { 'C:\x\no-mistakes.exe' } }

        It 'reads the version out of its one version line' {
            Mock -ModuleName Dependencies Read-VersionLine { 'no-mistakes version v1.84.0 (4822244) 2026-09-26T08:30:47Z' }
            (Get-InstalledDependencyVersion -Pin $script:PinGh -Root $script:FakeRoot).version | Should -Be '1.84.0'
        }

        It 'reads a line that names no version as unreadable' {
            Mock -ModuleName Dependencies Read-VersionLine { 'error: unknown flag --version' }
            $r = Get-InstalledDependencyVersion -Pin $script:PinGh -Root $script:FakeRoot
            $r.version | Should -BeNullOrEmpty
            $r.detail  | Should -Match 'names no version'
        }
    }

    Context 'an npm package' {
        BeforeEach { Mock -ModuleName Dependencies Get-NpmCommand { 'C:\x\npm.cmd' } }

        It 'reads the version npm lists' {
            Mock -ModuleName Dependencies Invoke-NpmJson { '{"dependencies":{"tasks-axi":{"version":"0.2.5"}}}' | ConvertFrom-Json }
            $r = Get-InstalledDependencyVersion -Pin $script:PinNpm -Root $script:FakeRoot
            $r.found   | Should -BeTrue
            $r.version | Should -Be '0.2.5'
        }

        It 'reads a package npm does not list as not installed' {
            Mock -ModuleName Dependencies Invoke-NpmJson { '{"name":"npm"}' | ConvertFrom-Json }
            (Get-InstalledDependencyVersion -Pin $script:PinNpm -Root $script:FakeRoot).found | Should -BeFalse
        }

        It 'says it could not tell when npm answered nothing readable' {
            Mock -ModuleName Dependencies Invoke-NpmJson { $null }
            $r = Get-InstalledDependencyVersion -Pin $script:PinNpm -Root $script:FakeRoot
            $r.found  | Should -BeNullOrEmpty -Because 'nothing readable is not the same as not installed'
            $r.detail | Should -Match 'nothing readable'
        }

        It 'says it could not tell when there is no npm at all' {
            Mock -ModuleName Dependencies Get-NpmCommand { $null }
            $r = Get-InstalledDependencyVersion -Pin $script:PinNpm -Root $script:FakeRoot
            $r.found  | Should -BeNullOrEmpty
            $r.detail | Should -Match 'npm is not on PATH'
        }
    }

    Context 'the agent CLI, pinned by minimum' {
        It 'asks the binary itself, which may not have come from npm' {
            Mock -ModuleName Dependencies Get-ClaudeCommandPath { 'C:\x\cli.exe' }
            Mock -ModuleName Dependencies Read-VersionLine { '2.1.310 (Acme CLI)' }
            Mock -ModuleName Dependencies Invoke-NpmJson { throw 'npm must not be asked' }
            $pin = [pscustomobject]@{ name = 'claude-code'; source = 'npm'; package = '@acme/cli'; minimum = '2.1.307'; version = $null }
            (Get-InstalledDependencyVersion -Pin $pin -Root $script:FakeRoot).version | Should -Be '2.1.310'
        }
    }
}

Describe 'Get-DependencyPinStatus sets every pin against what is installed' {
    BeforeAll {
        $script:StatusRoot = New-PinRoot -Json "{$($script:HerdrEntry),$($script:NpmEntry),$($script:GhEntry),$($script:MinEntry)}"
    }

    It 'calls <installed> against a pin of <name> <state>' -ForEach @(
        @{ name = 'herdr';       installed = '0.9.5';   found = $true;  state = 'current' }
        @{ name = 'herdr';       installed = '0.8.2';   found = $true;  state = 'behind' }
        @{ name = 'herdr';       installed = '0.9.6';   found = $true;  state = 'ahead' }
        @{ name = 'herdr';       installed = $null;     found = $false; state = 'missing' }
        @{ name = 'herdr';       installed = $null;     found = $true;  state = 'unreadable' }
        @{ name = 'tasks-axi';   installed = $null;     found = $null;  state = 'unreadable' }
        @{ name = 'claude-code'; installed = '2.1.400'; found = $true;  state = 'satisfied' }
        @{ name = 'claude-code'; installed = '2.1.307'; found = $true;  state = 'satisfied' }
        @{ name = 'claude-code'; installed = '2.1.200'; found = $true;  state = 'behind' }
    ) {
        $script:CaseVersion = $installed
        $script:CaseFound   = $found
        Mock -ModuleName Dependencies Get-InstalledDependencyVersion {
            [pscustomobject]@{ found = $script:CaseFound; version = $script:CaseVersion; path = 'C:\x'; bundled = $true; detail = 'read failed' }
        }

        $row = @((Get-DependencyPinStatus -Root $script:StatusRoot) | Where-Object name -eq $name)[0]
        $row.state | Should -Be $state
    }

    It 'gives each row the command that moves it' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Windows' }
        Mock -ModuleName Dependencies Get-InstalledDependencyVersion {
            [pscustomobject]@{ found = $true; version = '0.0.1'; path = 'C:\x'; bundled = $true; detail = '' }
        }
        $rows = Get-DependencyPinStatus -Root $script:StatusRoot
        @($rows | Where-Object name -eq 'tasks-axi')[0].command | Should -Be 'npm install -g tasks-axi@0.2.6'
        @($rows | Where-Object name -eq 'herdr')[0].command     | Should -Be '.\install.ps1 -SyncPins'
        @($rows | Where-Object name -eq 'claude-code')[0].command | Should -Be 'claude update'
    }
}

Describe 'Get-DependencySyncCommand never moves a dependency past its pin' {
    It 'installs an npm package at exactly its pinned version' {
        $pin = [pscustomobject]@{ name = 'lavish-axi'; source = 'npm'; package = 'lavish-axi'; version = '0.1.90'; minimum = $null }
        Get-DependencySyncCommand -Pin $pin | Should -Be 'npm install -g lavish-axi@0.1.90'
    }
}

Describe 'Test-HerdrReplaceable lets herdr be replaced only under a stopped server' {
    It 'allows it when the server is stopped' {
        Mock -ModuleName Dependencies Get-HerdrServerState { [pscustomobject]@{ state = 'stopped'; detail = ''; compatible = $null } }
        (Test-HerdrReplaceable).ok | Should -BeTrue
    }

    It 'refuses while the server is running, and says how to stop it' {
        Mock -ModuleName Dependencies Get-HerdrServerState { [pscustomobject]@{ state = 'running'; detail = ''; compatible = $true } }
        $r = Test-HerdrReplaceable
        $r.ok     | Should -BeFalse
        $r.reason | Should -Match 'is running'
        $r.reason | Should -Match 'herdr server stop'
    }

    It 'names the installer the way this system runs it' {
        Mock -ModuleName Paths Get-KingshandPlatform { 'Linux' }
        Mock -ModuleName Dependencies Get-HerdrServerState { [pscustomobject]@{ state = 'running'; detail = ''; compatible = $true } }
        (Test-HerdrReplaceable).reason | Should -Match ([regex]::Escape('pwsh ./install.ps1 -SyncPins'))
        $pin = [pscustomobject]@{ name = 'herdr'; source = 'herdr'; version = '0.9.6'; minimum = $null }
        Get-DependencySyncCommand -Pin $pin | Should -Be 'pwsh ./install.ps1 -SyncPins'
    }

    It 'refuses when whether it is running could not be read' {
        Mock -ModuleName Dependencies Get-HerdrServerState { [pscustomobject]@{ state = 'unknown'; detail = 'answered nothing at all'; compatible = $null } }
        $r = Test-HerdrReplaceable
        $r.ok     | Should -BeFalse
        $r.reason | Should -Match 'could not be read - answered nothing at all'
    }
}

Describe 'Get-ReviewGateServiceState asks the gate''s own daemon status' {
    BeforeAll {
        Import-Module "$PSScriptRoot\TestExecutable.psm1" -Force

        # A stand-in gate that prints one fixed answer to anything it is asked, and exits as told.
        function New-StatusGate {
            param([string[]]$Lines, [int]$Exit = 0)
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $dir | Out-Null
            $cmd = @($Lines | ForEach-Object { "echo $_" }) + @("exit /b $Exit")
            $sh  = @($Lines | ForEach-Object { "echo '$_'" }) + @("exit $Exit")
            New-TestExecutable -Path (Join-Path $dir 'no-mistakes') -Cmd $cmd -Sh $sh
        }
    }

    It 'reads a running service' {
        $gate = New-StatusGate -Lines @('  * daemon running (pid 15508)')
        (Get-ReviewGateServiceState -GatePath $gate).state | Should -Be 'running'
    }

    It 'reads a stopped service' {
        $gate = New-StatusGate -Lines @('  o daemon not running')
        (Get-ReviewGateServiceState -GatePath $gate).state | Should -Be 'stopped'
    }

    It 'reads anything else as unknown, with what the gate said' {
        $gate = New-StatusGate -Lines @('daemon is having a think')
        $s = Get-ReviewGateServiceState -GatePath $gate
        $s.state  | Should -Be 'unknown'
        $s.detail | Should -Match 'daemon is having a think'
    }

    It 'reads two lines as unknown rather than picking one' {
        $gate = New-StatusGate -Lines @('o daemon not running', 'o daemon running (pid 1)')
        (Get-ReviewGateServiceState -GatePath $gate).state | Should -Be 'unknown'
    }

    It 'reads a non-zero exit as unknown, naming the exit' {
        $gate = New-StatusGate -Lines @('o daemon not running') -Exit 3
        $s = Get-ReviewGateServiceState -GatePath $gate
        $s.state  | Should -Be 'unknown'
        $s.detail | Should -Match 'exited 3'
    }

    It 'reads a gate that is not there as unknown' {
        $s = Get-ReviewGateServiceState -GatePath (Join-Path $TestDrive 'no-such-gate')
        $s.state  | Should -Be 'unknown'
        $s.detail | Should -Match 'could not be run'
    }
}

Describe 'Invoke-ReviewGateReplacement replaces the gate only with its service stopped' {
    BeforeAll {
        # The gate's own commands, stood in for by one fake that keeps the service's state and
        # records every command it was asked, in order.
        Mock -ModuleName Dependencies Invoke-ReviewGateCommand {
            $g = $script:Gate
            $verb = $Arguments -join ' '
            $g.calls.Add($verb)
            switch ($verb) {
                'daemon status' {
                    if ($g.statusAnswer) { return $g.statusAnswer }
                    $line = if ($g.running) { 'o daemon running (pid 42)' } else { 'o daemon not running' }
                    return [pscustomobject]@{ exit = 0; out = @($line); err = '' }
                }
                'daemon stop' {
                    if ($g.stopExit -eq 0 -and $g.stopWorks) { $g.running = $false }
                    if ($g.stopExit -eq 0 -and $g.statusAfterStop) { $g.statusAnswer = $g.statusAfterStop }
                    return [pscustomobject]@{ exit = $g.stopExit; out = @($g.stopOut); err = '' }
                }
                'daemon start' {
                    if ($g.startExit -eq 0 -and $g.startWorks) { $g.running = $true }
                    return [pscustomobject]@{ exit = $g.startExit; out = @($g.startOut); err = '' }
                }
            }
            throw "unexpected gate command: $verb"
        }

        function Reset-Gate {
            param([bool]$Running = $true)
            $script:Gate = @{
                running = $Running; calls = [System.Collections.Generic.List[string]]::new()
                stopExit = 0; stopOut = 'o daemon stopped'; stopWorks = $true; statusAfterStop = $null
                startExit = 0; startOut = 'o daemon started'; startWorks = $true; statusAnswer = $null
            }
        }

        # A replacement that records what the gate's service looked like when it ran.
        function New-Replace {
            param([bool]$Result = $true)
            $script:ReplaceSaw = $null
            if ($Result) { return { $script:ReplaceSaw = $script:Gate.running; $true } }
            { $script:ReplaceSaw = $script:Gate.running; $false }
        }

        $script:GateExe = Join-Path $TestDrive 'no-mistakes.exe'
        Set-Content -LiteralPath $script:GateExe -Value 'stand-in'
    }

    It 'stops the service, confirms it stopped, replaces, and starts it again' {
        Reset-Gate
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.ok        | Should -BeTrue
        $r.replaced  | Should -BeTrue
        $r.stopped   | Should -BeTrue
        $r.restarted | Should -BeTrue
        $script:ReplaceSaw | Should -BeFalse -Because 'the binary is written only with the service down'
        $script:Gate.calls -join ', ' |
            Should -Be 'daemon status, daemon stop, daemon status, daemon start, daemon status'
        $script:Gate.running | Should -BeTrue
    }

    It 'never forces the stop, so the gate keeps its own refusal' {
        Reset-Gate
        $null = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $script:Gate.calls | Where-Object { $_ -match 'force' } | Should -BeNullOrEmpty
    }

    It 'refuses while a gate run is in progress, naming it in the gate''s own words' {
        Reset-Gate
        $script:Gate.stopExit = 1
        $script:Gate.stopOut  = @('active pipeline runs:', '01ABC  feature-x  running')
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.ok        | Should -BeFalse
        $r.attempted | Should -BeFalse
        $r.reason    | Should -Match '01ABC'
        $r.reason    | Should -Match 'feature-x'
        $r.replaced  | Should -BeFalse
        $script:ReplaceSaw | Should -BeNullOrEmpty -Because 'nothing is written when the service will not stop'
        $script:Gate.calls -join ', ' | Should -Be 'daemon status, daemon stop'
        $script:Gate.running | Should -BeTrue
    }

    It 'refuses when the stop fails for any other reason, saying what the gate said' {
        Reset-Gate
        $script:Gate.stopExit = 2
        $script:Gate.stopOut  = 'permission denied'
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.attempted | Should -BeFalse
        $r.reason    | Should -Match 'could not be stopped'
        $r.reason    | Should -Match 'permission denied'
    }

    It 'refuses when the service still reads as running after a stop that said it worked' {
        Reset-Gate
        $script:Gate.stopWorks = $false
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.attempted | Should -BeFalse
        $r.reason    | Should -Match 'still running'
        $script:ReplaceSaw | Should -BeNullOrEmpty
    }

    It 'refuses when the service cannot be read after the stop' {
        Reset-Gate
        $script:Gate.statusAfterStop = [pscustomobject]@{ exit = 0; out = @('???'); err = '' }
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.attempted | Should -BeFalse
        $r.reason    | Should -Match 'unreadable'
    }

    It 'refuses when whether the service is running cannot be read, and stops nothing' {
        Reset-Gate
        $script:Gate.statusAnswer = [pscustomobject]@{ exit = 5; out = @(); err = 'socket gone' }
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.attempted | Should -BeFalse
        $r.reason    | Should -Match 'could not be read'
        $r.reason    | Should -Match 'socket gone'
        $script:Gate.calls -join ', ' | Should -Be 'daemon status'
    }

    It 'replaces without stopping or starting a service that was not running' {
        Reset-Gate -Running $false
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.ok        | Should -BeTrue
        $r.stopped   | Should -BeFalse
        $r.restarted | Should -BeNullOrEmpty
        $script:Gate.calls -join ', ' | Should -Be 'daemon status'
        $script:Gate.running | Should -BeFalse
    }

    It 'asks the gate nothing where there is no gate yet' {
        Reset-Gate
        $r = Invoke-ReviewGateReplacement -GatePath (Join-Path $TestDrive 'not-yet.exe') -Replace (New-Replace)
        $r.ok | Should -BeTrue
        $script:Gate.calls.Count | Should -Be 0
    }

    It 'starts the service again when the replacement fails' {
        Reset-Gate
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace -Result $false)
        $r.ok        | Should -BeFalse
        $r.attempted | Should -BeTrue
        $r.replaced  | Should -BeFalse
        $r.restarted | Should -BeTrue
        $r.reason    | Should -Match 'could not be written'
        $script:Gate.running | Should -BeTrue
    }

    It 'starts the service again when the replacement throws, and names the throw' {
        Reset-Gate
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace { throw 'disk full' }
        $r.replaced  | Should -BeFalse
        $r.restarted | Should -BeTrue
        $r.reason    | Should -Match 'disk full'
    }

    It 'says plainly when the service does not start again' {
        Reset-Gate
        $script:Gate.startExit = 1
        $script:Gate.startOut  = 'service registration failed'
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.ok        | Should -BeFalse
        $r.replaced  | Should -BeTrue
        $r.restarted | Should -BeFalse
        $r.reason    | Should -Match 'did not start again'
        $r.reason    | Should -Match 'service registration failed'
        $r.reason    | Should -Match ([regex]::Escape('no-mistakes daemon start'))
    }

    It 'says plainly when a start that said it worked leaves the service down' {
        Reset-Gate
        $script:Gate.startWorks = $false
        $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
        $r.restarted | Should -BeFalse
        $r.reason    | Should -Match 'not running afterwards'
    }

    It 'runs the replacement in its caller''s scope, so it sees the caller''s own variables' {
        Reset-Gate
        function Invoke-CallerShape {
            $archive = 'from-the-caller'
            $replace = { $script:ReplaceSaw = $archive; $true }
            Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace $replace
        }
        (Invoke-CallerShape).ok | Should -BeTrue
        $script:ReplaceSaw | Should -Be 'from-the-caller'
    }

    Context 'the binary stays locked for a moment after the service stops' {
        BeforeAll {
            InModuleScope Dependencies { $script:GateReleaseWaitMs = 300; $script:GateReleasePollMs = 10 }
        }
        AfterAll {
            InModuleScope Dependencies { $script:GateReleaseWaitMs = 10000; $script:GateReleasePollMs = 250 }
        }

        It 'waits for the binary to be released, then replaces it' {
            Reset-Gate
            $script:FreeAsks = 0
            Mock -ModuleName Dependencies Test-ReviewGateBinaryFree {
                $script:FreeAsks++
                $script:FreeAsks -ge 3 -and -not $script:Gate.running
            }
            $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
            $r.ok        | Should -BeTrue
            $r.replaced  | Should -BeTrue
            $r.restarted | Should -BeTrue
            $script:FreeAsks   | Should -Be 3
            $script:ReplaceSaw | Should -BeFalse
        }

        It 'refuses when the binary is still held at the deadline, and starts the service again' {
            Reset-Gate
            Mock -ModuleName Dependencies Test-ReviewGateBinaryFree { $false }
            $r = Invoke-ReviewGateReplacement -GatePath $script:GateExe -Replace (New-Replace)
            $r.ok        | Should -BeFalse
            $r.attempted | Should -BeFalse
            $r.replaced  | Should -BeFalse
            $r.stopped   | Should -BeTrue
            $r.restarted | Should -BeTrue
            $r.reason    | Should -Match 'held open'
            $r.reason    | Should -Match ([regex]::Escape($script:GateExe))
            $r.reason    | Should -Match ([regex]::Escape('-SyncPins'))
            $script:ReplaceSaw | Should -BeNullOrEmpty -Because 'nothing is written to a held binary'
            $script:Gate.calls -join ', ' |
                Should -Be 'daemon status, daemon stop, daemon status, daemon start, daemon status'
            $script:Gate.running | Should -BeTrue
        }
    }
}

Describe 'the weekly pin report' {
    BeforeAll {
        $script:ReportRoot = New-PinRoot -Json "{$($script:HerdrEntry),$($script:NpmEntry),$($script:GhEntry)}"
    }

    It 'reads herdr''s latest version and protocol from latest.json' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.6","protocol":23}' | ConvertFrom-Json }
        $pin = (Read-DependencyPins -Path (Join-Path $script:ReportRoot 'dependencies.json'))[0]
        $p = Get-PublishedDependencyVersion -Pin $pin
        $p.version  | Should -Be '0.9.6'
        $p.protocol | Should -Be 23
    }

    It 'reports, per pin, the latest version, where it stands and whether it breaks' {
        Mock -ModuleName Dependencies Invoke-WebJson {
            if ($Uri -like '*herdr.dev*') { '{"version":"0.9.6","protocol":23}' | ConvertFrom-Json }
            else { '{"tag_name":"v1.90.0"}' | ConvertFrom-Json }
        }
        Mock -ModuleName Dependencies Invoke-NpmJson { '"0.2.6"' | ConvertFrom-Json }
        # The behaviour check has its own cases below; here it passes, so the number decides.
        Mock -ModuleName Dependencies Test-DependencyBehaviour {
            [pscustomobject]@{ result = 'pass'; calls = [System.Collections.Generic.List[object]]::new(); detail = 'ok' }
        }

        $rows = Get-DependencyPinReport -Root $script:ReportRoot
        $h = @($rows | Where-Object name -eq 'herdr')[0]
        $h.latest    | Should -Be '0.9.6'
        $h.move      | Should -Be 'newer'
        $h.breaking  | Should -BeTrue -Because 'the protocol moved from 22 to 23'
        $h.behaviour | Should -Be 'not-run' -Because 'a move the number already calls breaking is not installed'

        $g = @($rows | Where-Object name -eq 'no-mistakes')[0]
        $g.latest    | Should -Be '1.90.0'
        $g.behaviour | Should -Be 'pass'
        $g.breaking  | Should -BeFalse

        $n = @($rows | Where-Object name -eq 'tasks-axi')[0]
        $n.move      | Should -Be 'none'
        $n.behaviour | Should -Be 'not-run'
        Should -Invoke -ModuleName Dependencies Test-DependencyBehaviour -Times 1 -Exactly
    }

    It 'reports a latest version it could not read as unknown, and says why' {
        Mock -ModuleName Dependencies Invoke-WebJson { throw 'offline' }
        Mock -ModuleName Dependencies Invoke-NpmJson { $null }

        $rows = Get-DependencyPinReport -Root $script:ReportRoot
        foreach ($r in $rows) {
            $r.latest   | Should -BeNullOrEmpty
            $r.move     | Should -Be 'unknown'
            $r.breaking | Should -BeNullOrEmpty
            $r.detail   | Should -Not -BeNullOrEmpty
        }
        @($rows | Where-Object name -eq 'herdr')[0].detail | Should -Match 'offline'
    }

    It 'writes nothing' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.5","protocol":22,"tag_name":"v1.84.0"}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Invoke-NpmJson { '"0.2.6"' | ConvertFrom-Json }
        $before = @(Get-ChildItem -LiteralPath $script:ReportRoot -Recurse -File | ForEach-Object { "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" })

        $null = Get-DependencyPinReport -Root $script:ReportRoot

        @(Get-ChildItem -LiteralPath $script:ReportRoot -Recurse -File | ForEach-Object { "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" }) |
            Should -Be $before
    }

    It 'is what bin\Update-DependencyPins.ps1 runs, against the root it is given' {
        $bad = New-PinRoot -Json '{"x":{"source":"pip","version":"1.0.0"}}'
        { & "$PSScriptRoot\..\bin\Update-DependencyPins.ps1" -Root $bad } | Should -Throw "*'x'*"
    }
}

# The behaviour check, driven through the report itself. The publisher's answer is mocked and the
# scratch install is a stand-in that writes a fake tool into the directory the check hands it, so
# everything from there on - PATH, the call, bin\'s own reader - is the real code against a tool
# that answers the way a published version might.
Describe 'the weekly pin report exercises a bump the way bin\ calls it' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'TestExecutable.psm1') -Force
        # The check imports the usage reader when it first needs it; one case stands in for the probe
        # there, so it is imported up front for that mock to have a command to replace.
        InModuleScope Dependencies -Parameters @{ Usage = (Join-Path $PSScriptRoot '..\bin\Usage.psm1') } {
            param($Usage) Import-Module $Usage
        }

        $script:ClaudeRoot = New-PinRoot -Json '{"claude-code":{"source":"npm","package":"@acme/cli","minimum":"2.1.307"}}'
        $script:HerdrRoot  = New-PinRoot -Json "{$($script:HerdrEntry)}"
        $script:GateRoot   = New-PinRoot -Json "{$($script:GhEntry)}"

        # A usage probe's stream-json, shaped as the probe prints it. -Renamed moves the window list
        # to a key the reader does not know - a schema bump of the kind that broke it once.
        function New-ProbeReply {
            param([switch]$Renamed)
            $windows = [ordered]@{
                five_hour = [ordered]@{ utilization = 0.08; resetsAt = 1900000000 }
                seven_day = [ordered]@{ utilization = 0.2;  resetsAt = 1900000000 }
            }
            $info = [ordered]@{ status = 'allowed' }
            if ($Renamed) { $info['windows'] = $windows } else { $info['unifiedWindows'] = $windows }
            @('{"type":"system","subtype":"init"}',
              (@{ type = 'rate_limit_event'; rate_limit_info = $info } | ConvertTo-Json -Depth 8 -Compress),
              '{"type":"result","subtype":"success","result":"ok"}') -join "`n"
        }

        # A program that prints one file for its first argument and another for anything else, with
        # the exit code it is given for the second. Written into the scratch directory it is handed.
        function New-AnsweringTool {
            param([string]$Directory, [string]$Name, [string]$FirstArg, [string]$FirstAnswer,
                  [string]$Answer, [int]$Exit = 0, [string]$SecondArg = '', [string]$SecondAnswer = '')
            New-Item -ItemType Directory -Force -Path $Directory | Out-Null
            $a = Join-Path $Directory 'first.txt'; Set-Content -LiteralPath $a -Value $FirstAnswer -Encoding utf8NoBOM
            $c = Join-Path $Directory 'other.txt'; Set-Content -LiteralPath $c -Value $Answer -Encoding utf8NoBOM
            $cmd = @("if `"%~1`"==`"$FirstArg`" (type `"$a`" & exit /b 0)")
            $sh  = @("if [ `"`$1`" = `"$FirstArg`" ]; then cat '$a'; exit 0; fi")
            if ($SecondArg) {
                $b = Join-Path $Directory 'second.txt'; Set-Content -LiteralPath $b -Value $SecondAnswer -Encoding utf8NoBOM
                $cmd += "if `"%~1`"==`"$SecondArg`" (type `"$b`" & exit /b 0)"
                $sh  += "if [ `"`$1`" = `"$SecondArg`" ]; then cat '$b'; exit 0; fi"
            }
            $cmd += @("type `"$c`"", "exit /b $Exit")
            $sh  += @("cat '$c'", "exit $Exit")
            $exe = New-TestExecutable -Path (Join-Path $Directory $Name) -Cmd $cmd -Sh $sh
            [pscustomobject]@{ binDir = $Directory; exe = $exe }
        }

        # Every case starts from a stand-in Claude Code at 2.1.308 that answers the probe as it
        # always has; a case changes only what it is about.
        $script:Scratches = [System.Collections.Generic.List[string]]::new()
        function Use-ClaudeStandIn {
            param([string]$VersionLine = '2.1.308 (Claude Code)', [switch]$Renamed)
            $script:StandInVersion = $VersionLine
            $script:StandInReply   = New-ProbeReply -Renamed:$Renamed
            Mock -ModuleName Dependencies Invoke-NpmJson { '"2.1.308"' | ConvertFrom-Json }
            Mock -ModuleName Dependencies Install-ScratchDependency {
                $script:Scratches.Add($Directory)
                New-AnsweringTool -Directory $Directory -Name 'claude' -FirstArg '--version' `
                    -FirstAnswer $script:StandInVersion -Answer $script:StandInReply
            }
        }
        function Get-OnlyRow { param($Rows) $Rows.Count | Should -Be 1; $Rows[0] }
    }

    It 'calls a bump non-breaking when every call still reads the way bin\ reads it' {
        Use-ClaudeStandIn
        $path = $env:PATH; $probe = $env:KINGSHAND_USAGE_PROBE_COMMAND

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.move      | Should -Be 'newer'
        $row.behaviour | Should -Be 'pass' -Because $row.behaviourDetail
        $row.breaking  | Should -BeFalse
        @($row.calls | ForEach-Object call) | Should -Be @('claude --version',
            'the usage probe (claude -p --output-format stream-json ...)')
        @($row.calls | Where-Object result -ne 'pass').Count | Should -Be 0
        $env:PATH | Should -Be $path -Because 'the scratch copy is first on PATH only while it is called'
        $env:KINGSHAND_USAGE_PROBE_COMMAND | Should -Be $probe
        $scratch = Split-Path $script:Scratches[-1] -Parent
        $scratch | Should -BeLike "$([IO.Path]::GetTempPath())kh-pin-check-claude-code-*"
        Test-Path -LiteralPath $scratch | Should -BeFalse -Because 'the scratch directory is removed afterwards'
    }

    It 'calls a bump breaking when its output changed shape, naming the field bin\ looked for' {
        Use-ClaudeStandIn -Renamed

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'changed'
        $row.breaking  | Should -BeTrue -Because 'a version number alone never settles it'
        $row.behaviourDetail | Should -BeLike '*usage probe*changed*no unifiedWindows*'
        @($row.calls | Where-Object result -eq 'pass' | ForEach-Object call) | Should -Be @('claude --version')
        Test-Path -LiteralPath (Split-Path $script:Scratches[-1] -Parent) | Should -BeFalse
    }

    It 'calls a bump breaking when its version line no longer reads' {
        Use-ClaudeStandIn -VersionLine 'Claude Code, version 2.1.308'

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'changed'
        $row.breaking  | Should -BeTrue
        $row.behaviourDetail | Should -BeLike "*claude --version - changed:*'Claude Code, version 2.1.308', which names no version*"
    }

    It 'leaves a bump unsettled, never non-breaking, when it cannot be installed' {
        Use-ClaudeStandIn
        Mock -ModuleName Dependencies Install-ScratchDependency {
            $script:Scratches.Add($Directory); throw 'npm install @acme/cli@2.1.308 exited 1 and said offline'
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'unreadable'
        $row.breaking  | Should -BeNullOrEmpty
        $row.behaviourDetail | Should -BeLike '*install claude-code 2.1.308 in a scratch directory - unreadable:*offline*'
        Test-Path -LiteralPath (Split-Path $script:Scratches[-1] -Parent) | Should -BeFalse
    }

    It 'leaves a bump unsettled when the install names a program that is not there' {
        Use-ClaudeStandIn
        Mock -ModuleName Dependencies Install-ScratchDependency {
            [pscustomobject]@{ binDir = $Directory; exe = (Join-Path $Directory 'no-such-program.exe') }
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'unreadable'
        $row.breaking  | Should -BeNullOrEmpty
        $row.behaviourDetail | Should -BeLike '*named no program that exists*'
    }

    It 'leaves a bump unsettled when the usage probe could not run at all' {
        Use-ClaudeStandIn
        Mock -ModuleName Dependencies Invoke-UsageProbe {
            [pscustomobject]@{ ok = $false; value = ''; exitCode = $null; error = 'the usage probe did not answer within 45 seconds and was stopped' }
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'unreadable'
        $row.breaking  | Should -BeNullOrEmpty
        $row.behaviourDetail | Should -BeLike '*usage probe*unreadable: could not be run - the usage probe did not answer*'
    }

    It 'does not install a bump the version number already calls breaking' {
        Use-ClaudeStandIn
        Mock -ModuleName Dependencies Invoke-NpmJson { '"3.0.0"' | ConvertFrom-Json }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.breaking        | Should -BeTrue
        $row.behaviour       | Should -Be 'not-run'
        $row.behaviourDetail | Should -BeLike '*already crosses a breaking line*'
        Should -Invoke -ModuleName Dependencies Install-ScratchDependency -Times 0 -Exactly
    }

    It 'refuses a scratch path that already exists, and leaves it and its contents alone' {
        Use-ClaudeStandIn
        $taken = Join-Path $TestDrive 'taken-scratch'
        New-Item -ItemType Directory -Force -Path $taken | Out-Null
        Set-Content -LiteralPath (Join-Path $taken 'keep.txt') -Value 'not the check''s' -Encoding utf8
        Mock -ModuleName Dependencies New-ScratchPath { $taken }.GetNewClosure()

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot)

        $row.behaviour | Should -Be 'unreadable'
        $row.breaking  | Should -BeNullOrEmpty
        $row.behaviourDetail | Should -BeLike '*the scratch directory - unreadable: could not be made*'
        Get-Content -LiteralPath (Join-Path $taken 'keep.txt') | Should -Be 'not the check''s'
        Should -Invoke -ModuleName Dependencies Install-ScratchDependency -Times 0 -Exactly
    }

    It 'checks herdr''s status --json through the readers bin\ uses, at a scratch socket' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.6","protocol":22}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'herdr' -FirstArg 'never' -FirstAnswer '' `
                -Answer '{"client":{"version":"0.9.6","protocol":22},"server":{"status":"not_running","running":false}}'
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:HerdrRoot)

        $row.behaviour | Should -Be 'unchecked' -Because $row.behaviourDetail
        $row.breaking  | Should -BeNullOrEmpty -Because 'agent, pane and workspace answers are never produced at a scratch socket'
        @($row.calls | ForEach-Object call) | Should -Be @('herdr status --json, client', 'herdr status --json, server',
            'herdr agent, pane and workspace answers')
        @($row.calls | Where-Object result -eq 'pass' | ForEach-Object call) |
            Should -Be @('herdr status --json, client', 'herdr status --json, server')
        ($row.calls | Where-Object call -eq 'herdr agent, pane and workspace answers').result | Should -Be 'unchecked'
    }

    It 'calls a herdr bump breaking when its status no longer says whether the server runs' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.6","protocol":22}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'herdr' -FirstArg 'never' -FirstAnswer '' `
                -Answer '{"client":{"version":"0.9.6","protocol":22},"server":{"state":"down"}}'
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:HerdrRoot)

        $row.behaviour | Should -Be 'changed'
        $row.breaking  | Should -BeTrue
        $row.behaviourDetail | Should -BeLike '*herdr status --json, server - changed:*without saying whether the server is running*'
    }

    It 'checks the review gate''s version, daemon status and axi status through bin\''s readers' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"tag_name":"v1.90.0"}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'no-mistakes' `
                -FirstArg '--version' -FirstAnswer 'no-mistakes version v1.90.0 (abc1234) 2026-01-01T00:00:00Z' `
                -SecondArg 'daemon' -SecondAnswer 'daemon not running' `
                -Answer "error: repo not initialized (run 'no-mistakes init' first)" -Exit 1
        }
        $userHome = $env:USERPROFILE

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:GateRoot)

        $row.behaviour | Should -Be 'unchecked' -Because $row.behaviourDetail
        $row.breaking  | Should -BeNullOrEmpty -Because 'a scratch repository never produces a real run''s fields'
        @($row.calls | ForEach-Object call) | Should -Be @('no-mistakes --version', 'no-mistakes daemon status',
            'no-mistakes axi status', "no-mistakes axi status, a real run's fields")
        @($row.calls | Where-Object result -eq 'pass' | ForEach-Object call) |
            Should -Be @('no-mistakes --version', 'no-mistakes daemon status', 'no-mistakes axi status')
        ($row.calls | Where-Object call -eq "no-mistakes axi status, a real run's fields").result | Should -Be 'unchecked'
        $env:USERPROFILE | Should -Be $userHome -Because 'the scratch home is set only while the gate is called'
    }

    It 'calls a review gate bump breaking when daemon status answers in a new shape' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"tag_name":"v1.90.0"}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'no-mistakes' `
                -FirstArg '--version' -FirstAnswer 'no-mistakes version v1.90.0 (abc1234) 2026-01-01T00:00:00Z' `
                -SecondArg 'daemon' -SecondAnswer 'service: stopped' `
                -Answer "error: repo not initialized (run 'no-mistakes init' first)" -Exit 1
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:GateRoot)

        $row.behaviour | Should -Be 'changed'
        $row.breaking  | Should -BeTrue
        $row.behaviourDetail | Should -BeLike '*no-mistakes daemon status - changed:*service: stopped*'
    }

    It 'runs the backlog calls bin\ makes against a scratch backlog' -Skip:(-not (Get-Command tasks-axi -CommandType Application -ErrorAction SilentlyContinue)) {
        # The machine's own tasks-axi stands in for the published one, and only ever sees the
        # scratch backlog the check makes.
        $real = (Get-Command tasks-axi -CommandType Application | Select-Object -First 1).Source
        Mock -ModuleName Dependencies Install-ScratchDependency {
            [pscustomobject]@{ binDir = (Split-Path $real -Parent); exe = $real }
        }.GetNewClosure()
        $pin = [pscustomobject]@{ name = 'tasks-axi'; source = 'npm'; package = 'tasks-axi'; version = '0.2.6'; minimum = $null; protocol = $null }

        $b = Test-DependencyBehaviour -Pin $pin -Version '0.2.7'

        $b.result | Should -Be 'pass' -Because $b.detail
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi list --kind dependency-check --state queued'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi show kh-pin-probe --full, once done'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi hold kh-pin-held --reason <reason> --kind captain'
        @($b.calls | ForEach-Object call) | Should -Contain "tasks-axi list --kind dependency-check --state queued --fields 'held,hold_until'"
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi done kh-pin-pr --pr <url>'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi start kh-pin-flight'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi list --kind dependency-check --state in_flight'
        @($b.calls | ForEach-Object call) | Should -Contain "tasks-axi list --kind dependency-check --state in_flight --fields 'held,hold_until'"
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi block kh-pin-blocked --by kh-pin-held'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi update kh-pin-blocked --report <path>'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi list --limit 1000000 --fields closed'
        @($b.calls | ForEach-Object call) | Should -Contain 'tasks-axi show kh-pin-missing --full, for an id it does not hold'
    }

    It 'calls a backlog bump breaking when show answers for an id the backlog does not hold' {
        # Close-out reads on to the archive only on a failed show that says NOT_FOUND, so a show that
        # succeeds for a missing id would leave it reading a hold that is not there.
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'tasks-axi' -FirstArg 'never' -FirstAnswer '' -Answer 'ok: done'
        }
        $pin = [pscustomobject]@{ name = 'tasks-axi'; source = 'npm'; package = 'tasks-axi'; version = '0.2.6'; minimum = $null; protocol = $null }

        $b = Test-DependencyBehaviour -Pin $pin -Version '0.2.7'

        $b.result | Should -Be 'changed'
        ($b.calls | Where-Object call -eq 'tasks-axi show kh-pin-missing --full, for an id it does not hold').result |
            Should -Be 'changed'
        $b.detail | Should -BeLike '*for an id it does not hold - changed: exited 0 for an id it does not hold*'
    }

    It 'calls a backlog bump breaking when a call bin\ makes now fails' {
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'tasks-axi' -FirstArg 'never' -FirstAnswer '' `
                -Answer 'error: unknown flag --kind' -Exit 2
        }
        $pin = [pscustomobject]@{ name = 'tasks-axi'; source = 'npm'; package = 'tasks-axi'; version = '0.2.6'; minimum = $null; protocol = $null }

        $b = Test-DependencyBehaviour -Pin $pin -Version '0.2.7'

        $b.result | Should -Be 'changed'
        $b.detail | Should -BeLike '*tasks-axi add kh-pin-probe <title> --kind dependency-check - changed: exited 2 and said error: unknown flag --kind*'
    }

    It 'reads a bin\ reader that throws on an answer as that call changing' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.6","protocol":22}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            New-AnsweringTool -Directory $Directory -Name 'herdr' -FirstArg 'never' -FirstAnswer '' -Answer '{}'
        }
        Mock -ModuleName Dependencies Get-HerdrVersion { throw 'The property ''client'' cannot be found on this object.' }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:HerdrRoot)

        $row.behaviour | Should -Be 'changed'
        $row.breaking  | Should -BeTrue
        $row.behaviourDetail | Should -BeLike "*changed: bin\'s reader failed - The property 'client' cannot be found*"
    }

    It 'leaves a bump unsettled when PATH finds something other than the scratch copy' {
        Mock -ModuleName Dependencies Invoke-WebJson { '{"version":"0.9.6","protocol":22}' | ConvertFrom-Json }
        Mock -ModuleName Dependencies Install-ScratchDependency {
            $tool = New-AnsweringTool -Directory (Join-Path $Directory 'elsewhere') -Name 'herdr' -FirstArg 'never' -FirstAnswer '' -Answer '{}'
            $empty = Join-Path $Directory 'empty'
            New-Item -ItemType Directory -Force -Path $empty | Out-Null
            [pscustomobject]@{ binDir = $empty; exe = $tool.exe }
        }

        $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:HerdrRoot)

        $row.behaviour | Should -Be 'unreadable'
        $row.breaking  | Should -BeNullOrEmpty
        $row.behaviourDetail | Should -BeLike '*herdr on PATH - unreadable: the scratch copy was not the one PATH found*'
    }

    It 'stops a call that hangs and reads it as unreadable' {
        InModuleScope Dependencies { $script:SavedCallSeconds = $script:ScratchCallSeconds; $script:ScratchCallSeconds = 2 }
        try {
            Mock -ModuleName Dependencies Install-ScratchDependency {
                New-Item -ItemType Directory -Force -Path $Directory | Out-Null
                $exe = New-TestExecutable -Path (Join-Path $Directory 'tasks-axi') `
                    -Cmd @('ping -n 30 127.0.0.1 >nul') -Sh @('sleep 30')
                [pscustomobject]@{ binDir = $Directory; exe = $exe }
            }
            $pin = [pscustomobject]@{ name = 'tasks-axi'; source = 'npm'; package = 'tasks-axi'; version = '0.2.6'; minimum = $null; protocol = $null }

            $b = Test-DependencyBehaviour -Pin $pin -Version '0.2.7'

            $b.result | Should -Be 'unreadable'
            $b.detail | Should -BeLike '*tasks-axi add kh-pin-probe <title> --kind dependency-check - unreadable: did not answer within 2 seconds*'
        } finally {
            InModuleScope Dependencies { $script:ScratchCallSeconds = $script:SavedCallSeconds }
        }
    }

    It 'says so, and warns, when the scratch directory cannot be removed' {
        Use-ClaudeStandIn
        InModuleScope Dependencies { $script:SavedWaitMs = $script:GateReleaseWaitMs; $script:GateReleaseWaitMs = 300 }
        Mock -ModuleName Dependencies Remove-Item { }
        try {
            $row = Get-OnlyRow (Get-DependencyPinReport -Root $script:ClaudeRoot -WarningVariable warned -WarningAction SilentlyContinue)

            $scratch = Split-Path $script:Scratches[-1] -Parent
            $row.behaviour | Should -Be 'pass' -Because 'every call still read; only the cleanup failed'
            $row.behaviourDetail | Should -BeLike "*the scratch directory $scratch could not be removed*"
            @($warned).Count | Should -Be 1
            "$($warned[0])" | Should -BeLike "*left $scratch behind*"
        } finally {
            InModuleScope Dependencies { $script:GateReleaseWaitMs = $script:SavedWaitMs }
            $left = Split-Path $script:Scratches[-1] -Parent
            if (Test-Path -LiteralPath $left) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $left -Recurse -Force }
        }
    }

    It 'leaves <name> unchecked, never passed, and installs nothing' -ForEach @(
        @{ name = 'lavish-axi'; why = 'only a live review session writes it' }
        @{ name = 'acme-tool';  why = 'no behaviour check is written for acme-tool' }
    ) {
        Mock -ModuleName Dependencies Install-ScratchDependency { throw 'must not be installed' }
        $pin = [pscustomobject]@{ name = $name; source = 'npm'; package = $name; version = '0.1.0'; minimum = $null; protocol = $null }

        $b = Test-DependencyBehaviour -Pin $pin -Version '0.1.1'

        $b.result | Should -Be 'unchecked'
        $b.detail | Should -BeLike "*$why*"
        Should -Invoke -ModuleName Dependencies Install-ScratchDependency -Times 0 -Exactly
    }

    It 'returns the calls as a list on assignment' {
        $pin = [pscustomobject]@{ name = 'acme-tool'; source = 'npm'; package = 'acme-tool'; version = '0.1.0'; minimum = $null; protocol = $null }
        $b = Test-DependencyBehaviour -Pin $pin -Version '0.1.1'
        $b.calls -is [System.Collections.Generic.List[object]] | Should -BeTrue
        $b.calls.Count | Should -Be 1
    }
}

# The weekly check's record. Every case runs against an empty manifest, which is a report that
# completes with no pins and so needs no network, and against its own root under TestDrive - the
# live state\ is never read or written.
Describe 'the weekly check''s record' {
    BeforeAll {
        $script:PinsScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin\Update-DependencyPins.ps1'
        function Get-RecordPath { param([string]$Root) Join-Path $Root 'state\dependency-check.json' }
        function Set-Record {
            param([string]$Root, [string]$Text)
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'state') | Out-Null
            Set-Content -LiteralPath (Get-RecordPath $Root) -Value $Text -Encoding utf8
        }
        function Set-RecordAge {
            param([string]$Root, [double]$Days)
            $when = [datetime]::UtcNow.AddDays(-$Days).ToString('o')
            Set-Record $Root "{`"owner`":`"kingshand-dependency-check`",`"lastRun`":`"$when`"}"
        }
    }

    It 'says never when there is no record' {
        $root = New-PinRoot -Json '{}'
        $d = & $script:PinsScript -Due -Root $root
        $d.state   | Should -Be 'never'
        $d.lastRun | Should -BeNullOrEmpty
    }

    It 'says due past seven days, with how many' {
        $root = New-PinRoot -Json '{}'
        Set-RecordAge $root 9.5
        $d = & $script:PinsScript -Due -Root $root
        $d.state | Should -Be 'due'
        $d.days  | Should -Be 9
    }

    It 'says not due inside seven days' {
        $root = New-PinRoot -Json '{}'
        Set-RecordAge $root 6.5
        (& $script:PinsScript -Due -Root $root).state | Should -Be 'not-due'
    }

    It 'reads <name> as unreadable, says why, and never gives a date' -ForEach @(
        @{ name = 'text that is not JSON';   text = 'hello';                                   why = 'not this check''s own record' }
        @{ name = 'another owner''s record'; text = '{"owner":"someone-else","lastRun":"x"}'; why = 'not this check''s own record' }
        @{ name = 'a record with no date';    text = '{"owner":"kingshand-dependency-check"}'; why = 'no date' }
        @{ name = 'a date in the future';     text = '{"owner":"kingshand-dependency-check","lastRun":"2999-01-01T00:00:00.0000000Z"}'; why = 'in the future' }
    ) {
        $root = New-PinRoot -Json '{}'
        Set-Record $root $text
        $d = & $script:PinsScript -Due -Root $root
        $d.state   | Should -Be 'unreadable'
        $d.lastRun | Should -BeNullOrEmpty
        $d.days    | Should -BeNullOrEmpty
        $d.detail  | Should -Match ([regex]::Escape($why))
    }

    It 'does not reset the clock on a plain run, which is a look and not the check' {
        $root = New-PinRoot -Json '{}'
        Set-RecordAge $root 10
        $null = & $script:PinsScript -Root $root
        (& $script:PinsScript -Due -Root $root).state | Should -Be 'due'
        $root2 = New-PinRoot -Json '{}'
        $null = & $script:PinsScript -Root $root2
        Test-Path (Get-RecordPath $root2) | Should -BeFalse -Because 'a plain run writes nothing'
    }

    It 'resets the clock on -Record, starting a record where there was none' {
        $root = New-PinRoot -Json '{}'
        $null = & $script:PinsScript -Record -Root $root
        $d = & $script:PinsScript -Due -Root $root
        $d.state | Should -Be 'not-due'
        $d.days  | Should -Be 0
        Set-RecordAge $root 10
        $null = & $script:PinsScript -Record -Root $root
        (& $script:PinsScript -Due -Root $root).state | Should -Be 'not-due'
    }

    It 'records nothing when the report could not run' {
        $root = New-PinRoot -Json '{"x":{"source":"pip","version":"1.0.0"}}'
        { & $script:PinsScript -Record -Root $root } | Should -Throw "*'x'*"
        Test-Path (Get-RecordPath $root) | Should -BeFalse
    }

    It 'refuses to overwrite a file that is not its own record, and leaves it untouched' {
        $root = New-PinRoot -Json '{}'
        Set-Record $root '{"owner":"someone-else"}'
        { & $script:PinsScript -Record -Root $root } | Should -Throw '*not this check''s own record*'
        (Get-Content -Raw (Get-RecordPath $root)).Trim() | Should -Be '{"owner":"someone-else"}'
    }

    It 'refuses a record path that is not named for it' {
        $root = New-PinRoot -Json '{}'
        $other = Join-Path $root 'state\crew.json'
        { & $script:PinsScript -Record -Root $root -RecordPath $other } | Should -Throw '*dependency-check.json*'
        Test-Path $other | Should -BeFalse
    }

    # Whether an item is open is tasks-axi's answer, so these build a real backlog in the root with
    # the tool itself rather than faking one.
    It 'closes every open item filed for the check once -Record has run, and nothing else' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $root = New-PinRoot -Json '{}'
        Set-RecordAge $root 10
        Push-Location $root
        try {
            $null = tasks-axi add dep-check-2026-w01 'Weekly dependency check' --kind dependency-check 2>&1
            $null = tasks-axi add dep-check-2026-w02 'Weekly dependency check' --kind dependency-check 2>&1
            $null = tasks-axi hold dep-check-2026-w02 --reason 'next week' --until 2099-01-01 --kind future 2>&1
            $null = tasks-axi add dep-check-2026-w03 'Weekly dependency check' --kind dependency-check --start 2>&1
            $null = tasks-axi add other-work 'Something else' --kind captain 2>&1
        } finally { Pop-Location }

        $null = & $script:PinsScript -Record -Root $root -WarningVariable warned
        @($warned).Count | Should -Be 0

        Push-Location $root
        try {
            foreach ($id in 'dep-check-2026-w01', 'dep-check-2026-w02', 'dep-check-2026-w03') {
                (tasks-axi show $id | Out-String) | Should -Match 'state: done'
            }
            (tasks-axi show other-work | Out-String) | Should -Match 'state: queued'
        } finally { Pop-Location }
    }

    It 'keeps the record and warns, naming why, when the filed items cannot be closed' -Skip:(-not (Get-Command tasks-axi -ErrorAction SilentlyContinue)) {
        $root = New-PinRoot -Json '{}'
        Set-RecordAge $root 10
        Set-Content -LiteralPath (Join-Path $root '.tasks.toml') -Value 'backend = "nonsense"' -Encoding utf8

        $null = & $script:PinsScript -Record -Root $root -WarningVariable warned -WarningAction SilentlyContinue

        (& $script:PinsScript -Due -Root $root).state | Should -Be 'not-due' -Because 'the check did run'
        @($warned).Count | Should -Be 1
        "$($warned[0])" | Should -BeLike '*could not be closed - tasks-axi list exited 1.*'
    }
}