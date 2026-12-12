BeforeAll {
    # Every case drives the script through its own command line, the way a worker runs its copy,
    # with a fake process and a temporary log. The interval is driven down to a second or two so no
    # case waits the 30 seconds a real caller gets; the cases that take the defaults are the ones
    # that settle on the first check, which is made at once.
    $script:Wait  = Join-Path $PSScriptRoot '..' 'bin' 'Wait-BackgroundProcess.ps1'
    $script:Pwsh  = (Get-Process -Id $PID).Path
    $script:Dirs  = [System.Collections.Generic.List[string]]::new()
    $script:Procs = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()

    function New-WaitDir {
        $d = Join-Path ([System.IO.Path]::GetTempPath()) ('wait-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $script:Dirs.Add($d)
        $d
    }

    # A port nothing is listening on: bound by the system and released at once.
    function Get-ClosedPort {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop()
        $p
    }

    # A fake process: a pwsh child running the given script, which writes to the log the way a
    # dev server would. Encoded so no quoting survives to trip on.
    function Start-FakeProcess {
        param([Parameter(Mandatory)][string]$Script)
        $enc = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Script))
        $splat = @{
            FilePath     = $script:Pwsh
            ArgumentList = @('-NoProfile', '-NonInteractive', '-EncodedCommand', $enc)
            PassThru     = $true
        }
        if ($IsWindows) { $splat.WindowStyle = 'Hidden' }
        $p = Start-Process @splat
        $script:Procs.Add($p)
        $p
    }

    # The script's object and its exit code. The host line goes to stream 6, captured separately.
    function Invoke-Wait {
        param([hashtable]$With)
        $hostLines = $null
        $r = & $script:Wait @With 6>&1 | Tee-Object -Variable all |
             Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] }
        $code = $LASTEXITCODE
        $hostLines = @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
        [pscustomobject]@{ result = $r; exit = $code; hostLines = $hostLines }
    }
}

AfterAll {
    foreach ($p in $script:Procs) {
        try { if (-not $p.HasExited) { $p.Kill($true) } } catch { }
    }
    foreach ($d in $script:Dirs) {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Wait-BackgroundProcess - ready' {
    # Called with nothing but the port and the log, so the interval and limit are the defaults
    # every real caller takes - and the result says which it used.
    It 'is ready on the port answering, with the default interval and limit' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'listening' -Encoding utf8
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        try {
            $w = Invoke-Wait @{ LogPath = $log; Port = $l.LocalEndpoint.Port }
        } finally { $l.Stop() }
        $w.exit                   | Should -Be 0
        $w.result.outcome         | Should -Be 'ready'
        $w.result.reason          | Should -Be 'port'
        $w.result.intervalSeconds | Should -Be 30
        $w.result.timeoutSeconds  | Should -Be 1800
        $w.result.checks          | Should -Be 1
    }

    It 'is ready on the ready pattern, once the process writes it' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        $p = Start-FakeProcess "Add-Content -LiteralPath '$log' 'building'; Start-Sleep 2; Add-Content -LiteralPath '$log' 'compiled successfully'; Start-Sleep 60"
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id
                            IntervalSeconds = 1; TimeoutSeconds = 60 }
        $w.exit           | Should -Be 0
        $w.result.outcome | Should -Be 'ready'
        $w.result.reason  | Should -Be 'pattern'
        $w.result.checks  | Should -BeGreaterThan 1
    }

    # A dev server can open its port before it has finished building, so both are required.
    It 'needs both when both the port and the pattern are given' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'compiled successfully' -Encoding utf8
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'
                            Port = (Get-ClosedPort); IntervalSeconds = 1; TimeoutSeconds = 2 }
        $w.result.outcome | Should -Be 'timed-out'
        $w.result.line    | Should -BeLike '*was not answering*'
    }

    It 'reads a UTF-16 log, as Windows PowerShell''s own redirection writes it' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value @('building', 'compiled successfully') -Encoding unicode
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully' }
        $w.result.outcome | Should -Be 'ready'
    }

    # PowerShell's location moves with Push-Location while the process's working directory does not,
    # so a relative log must be found where the shell sees it, and reported as that file.
    It 'reads a relative log from the shell''s location, not the process''s working directory' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'compiled successfully' -Encoding utf8
        Push-Location -LiteralPath $d
        try {
            $w = Invoke-Wait @{ LogPath = 'serve.log'; ReadyPattern = 'compiled successfully' }
        } finally { Pop-Location }
        $w.result.outcome | Should -Be 'ready'
        $w.result.logPath | Should -Be $log
    }

    It 'writes exactly one line to the host, the same as the object''s' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'compiled successfully' -Encoding utf8
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully' }
        $w.hostLines.Count          | Should -Be 1
        "$($w.hostLines[0])"        | Should -Be $w.result.line
        $w.result.line              | Should -BeLike 'ready - *'
        $w.result.line.Contains("`n") | Should -BeFalse
    }
}

Describe 'Wait-BackgroundProcess - failed' {
    # The 2026-12-04 failure: a heap out-of-memory ten minutes in, and nothing noticed. It must
    # end the wait at the next check, nowhere near the limit.
    It 'fails on a heap out-of-memory line within one interval' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        $oom = 'FATAL ERROR: Reached heap limit Allocation failed - JavaScript heap out of memory'
        $p = Start-FakeProcess ("Add-Content -LiteralPath '$log' 'building'; Start-Sleep 2; " +
                                "Add-Content -LiteralPath '$log' '$oom'; Start-Sleep 120")
        $w = Invoke-Wait @{ LogPath = $log; Port = (Get-ClosedPort); ProcessId = $p.Id
                            IntervalSeconds = 3; TimeoutSeconds = 120 }
        $w.exit                 | Should -Be 1
        $w.result.outcome       | Should -Be 'failed'
        $w.result.reason        | Should -Be 'failure-pattern'
        $w.result.evidence      | Should -BeLike '*JavaScript heap out of memory*'
        # Written about two seconds in; one interval and the port checks later at the outside.
        $w.result.waitedSeconds | Should -BeLessThan 20
    }

    It 'fails on a port already in use' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'Error: listen EADDRINUSE: address already in use :::4200'
        $w = Invoke-Wait @{ LogPath = $log; Port = (Get-ClosedPort) }
        $w.result.outcome  | Should -Be 'failed'
        $w.result.evidence | Should -BeLike '*EADDRINUSE*'
    }

    It 'fails on a caller''s own failure pattern, on top of the defaults' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'Build failed with 3 errors' -Encoding utf8
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled'; FailurePattern = @('Build failed') }
        $w.result.outcome | Should -Be 'failed'
    }

    # Matched case-sensitively, so an ordinary sentence that happens to hold the words is not one.
    It 'does not read a non-fatal error as a fatal one' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value @('a non-fatal error was logged', 'compiled successfully')
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully' }
        $w.result.outcome | Should -Be 'ready'
    }

    It 'fails on the process exiting, with its exit code' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        $p = Start-FakeProcess "Add-Content -LiteralPath '$log' 'building'; Start-Sleep 1; exit 7"
        $w = Invoke-Wait @{ LogPath = $log; Port = (Get-ClosedPort); ProcessId = $p.Id
                            IntervalSeconds = 1; TimeoutSeconds = 60 }
        $w.exit                 | Should -Be 1
        $w.result.outcome       | Should -Be 'failed'
        $w.result.reason        | Should -Be 'process-exited'
        $w.result.exitCode      | Should -Be 7
        $w.result.waitedSeconds | Should -BeLessThan 30
    }

    It 'fails at once on a process that was not running when the wait began' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value 'building' -Encoding utf8
        $p = Start-FakeProcess 'exit 0'
        $p.WaitForExit()
        $w = Invoke-Wait @{ LogPath = $log; Port = (Get-ClosedPort); ProcessId = $p.Id }
        $w.result.outcome | Should -Be 'failed'
        $w.result.reason  | Should -Be 'process-not-running'
    }
}

Describe 'Wait-BackgroundProcess - a process that exits' {
    # A short job that writes its ready line and exits cleanly between two checks succeeded. The
    # interval is longer than the job, so its ready line and its exit both land inside one.
    It 'is ready when the ready line was written and the process exited 0 inside one interval' {
        $d = New-WaitDir
        $log = Join-Path $d 'job.log'
        $p = Start-FakeProcess ("Add-Content -LiteralPath '$log' 'building'; Start-Sleep 1; " +
                                "Add-Content -LiteralPath '$log' 'compiled successfully'; exit 0")
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id
                            IntervalSeconds = 8; TimeoutSeconds = 60 }
        $w.exit            | Should -Be 0
        $w.result.outcome  | Should -Be 'ready'
        $w.result.reason   | Should -Be 'pattern'
        $w.result.exitCode | Should -Be 0
        $w.result.checks   | Should -BeGreaterOrEqual 2
        $w.result.line     | Should -BeLike '*exited with exit code 0*'
    }

    # A server that printed ready and then crashed has failed, whatever it said first.
    It 'fails when the ready line was written and the process then exited non-zero' {
        $d = New-WaitDir
        $log = Join-Path $d 'job.log'
        # The pause first keeps the ready line out of the wait's first check, made at once.
        $p = Start-FakeProcess ("Start-Sleep 1; Add-Content -LiteralPath '$log' 'compiled successfully'; " +
                                "Add-Content -LiteralPath '$log' 'segfault'; exit 3")
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id
                            IntervalSeconds = 8; TimeoutSeconds = 60 }
        $w.exit            | Should -Be 1
        $w.result.outcome  | Should -Be 'failed'
        $w.result.reason   | Should -Be 'process-exited'
        $w.result.exitCode | Should -Be 3
        $w.result.evidence | Should -BeLike '*segfault*'
    }

    It 'fails when the process exited 0 without ever writing the ready line' {
        $d = New-WaitDir
        $log = Join-Path $d 'job.log'
        $p = Start-FakeProcess "Add-Content -LiteralPath '$log' 'building'; Start-Sleep 1; exit 0"
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id
                            IntervalSeconds = 8; TimeoutSeconds = 60 }
        $w.exit            | Should -Be 1
        $w.result.outcome  | Should -Be 'failed'
        $w.result.reason   | Should -Be 'process-exited'
        $w.result.exitCode | Should -Be 0
    }

    # A process gone before the wait began leaves no handle to read its exit code from, which is
    # how an unreadable exit code is forced here. The ready line alone does not make it ready.
    It 'is unreadable, never ready, when the ready line is there but the exit code cannot be read' {
        $d = New-WaitDir
        $log = Join-Path $d 'job.log'
        $p = Start-FakeProcess "Add-Content -LiteralPath '$log' 'compiled successfully'; exit 0"
        $p.WaitForExit()
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id }
        $w.exit            | Should -Be 3
        $w.result.outcome  | Should -Be 'unreadable'
        $w.result.reason   | Should -Be 'exit-code-unreadable'
        $w.result.exitCode | Should -BeNullOrEmpty
        $w.result.line     | Should -BeLike '*could not be read*'
    }

    # The last read at the exit still looks for a crash, and a crash line beats the ready line.
    It 'fails on a failure line written alongside the ready line before a clean exit' {
        $d = New-WaitDir
        $log = Join-Path $d 'job.log'
        $p = Start-FakeProcess ("Add-Content -LiteralPath '$log' 'compiled successfully'; " +
                                "Add-Content -LiteralPath '$log' 'FATAL ERROR: gone'; exit 0")
        $p.WaitForExit()
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'; ProcessId = $p.Id }
        $w.result.outcome  | Should -Be 'failed'
        $w.result.reason   | Should -Be 'failure-pattern'
        $w.result.evidence | Should -BeLike '*FATAL ERROR*'
    }
}

Describe 'Wait-BackgroundProcess - timed-out' {
    It 'times out at the limit, saying how long and what the log last said' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        Set-Content -LiteralPath $log -Value @('building', 'still building') -Encoding utf8
        $w = Invoke-Wait @{ LogPath = $log; Port = (Get-ClosedPort); IntervalSeconds = 1
                            TimeoutSeconds = 3 }
        $w.exit                 | Should -Be 2
        $w.result.outcome       | Should -Be 'timed-out'
        $w.result.reason        | Should -Be 'limit'
        $w.result.waitedSeconds | Should -BeGreaterOrEqual 3
        $w.result.waitedSeconds | Should -BeLessThan 15
        $w.result.evidence      | Should -BeLike '*still building*'
        $w.result.line          | Should -BeLike '*limit of 3 s*'
    }
}

Describe 'Wait-BackgroundProcess - unreadable' {
    # A log nobody can read may be holding the crash, so it is never ready - even with the port up.
    It 'reports a log that does not exist as unreadable, never ready, with the port answering' {
        $d = New-WaitDir
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        try {
            $w = Invoke-Wait @{ LogPath = (Join-Path $d 'missing.log'); Port = $l.LocalEndpoint.Port
                                IntervalSeconds = 1; TimeoutSeconds = 30 }
        } finally { $l.Stop() }
        $w.exit            | Should -Be 3
        $w.result.outcome  | Should -Be 'unreadable'
        $w.result.checks   | Should -Be 3
        $w.result.evidence | Should -BeLike '*does not exist*'
    }

    It 'reports a directory at the log path as unreadable' {
        $d = New-WaitDir
        $w = Invoke-Wait @{ LogPath = $d; ReadyPattern = 'x'; IntervalSeconds = 1; TimeoutSeconds = 30 }
        $w.result.outcome  | Should -Be 'unreadable'
        $w.result.evidence | Should -BeLike '*directory*'
    }

    # A process given a moment to create its log is not failed for it.
    It 'tolerates a log that appears after the first check' {
        $d = New-WaitDir
        $log = Join-Path $d 'serve.log'
        $null = Start-FakeProcess "Start-Sleep 1; Add-Content -LiteralPath '$log' 'compiled successfully'; Start-Sleep 60"
        $w = Invoke-Wait @{ LogPath = $log; ReadyPattern = 'compiled successfully'
                            IntervalSeconds = 1; TimeoutSeconds = 30 }
        $w.result.outcome | Should -Be 'ready'
    }
}

Describe 'Wait-BackgroundProcess - not armed' {
    It 'refuses a wait with no ready condition' {
        $d = New-WaitDir
        $w = Invoke-Wait @{ LogPath = (Join-Path $d 'serve.log') }
        $w.exit           | Should -Be 4
        $w.result.outcome | Should -Be 'not-armed'
        $w.result.checks  | Should -Be 0
    }

    It 'refuses a wait with no log' {
        $w = Invoke-Wait @{ Port = 4200 }
        $w.result.outcome | Should -Be 'not-armed'
        $w.result.line    | Should -BeLike '*-LogPath*'
    }

    It 'refuses a pattern that is not a regular expression' {
        $d = New-WaitDir
        $w = Invoke-Wait @{ LogPath = (Join-Path $d 'serve.log'); ReadyPattern = '(' }
        $w.result.outcome | Should -Be 'not-armed'
        $w.result.line    | Should -BeLike '*not a valid regular expression*'
    }
}
