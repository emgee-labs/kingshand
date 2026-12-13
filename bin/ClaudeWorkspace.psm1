#Requires -Version 7.0
Set-StrictMode -Version Latest

# Prepares a directory so Claude Code can run in it unattended.
#
# This module exists because herdr cannot pass arguments to claude on Windows. `claude --bg` took
# `--permission-mode bypassPermissions --add-dir <briefdir>` on the command line; herdr's
# equivalent (`agent start ... -- <args>`) launches through Start-Process against a .ps1 and
# fails with "%1 is not a valid Win32 application". So both grants have to be in place on disk
# before the agent starts, and a worker whose directory was not prepared will stop at the first
# permission prompt with nobody there to answer it.
#
# Everything here is a grant. Each one is written where the user can read it back, and each is
# scoped to a single worktree that kingshand created itself from a repo the King registered -
# never to the machine. The one exception to "never the repo" is a worker the King asked to run in
# the project's own checkout, and the section near the end of this file owns how that grant is
# made and taken back.

# Nested imports, WITHOUT -Force - `statute`'s style rules own why. Paths.psm1 answers every path
# comparison and where Claude Code keeps its config. Stop-CheckoutWorker is the only caller of the
# other two: it stops the worker through Herdr.psm1 and drops the record's index line through
# Index.psm1.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1')
Import-Module (Join-Path $PSScriptRoot 'Index.psm1')

# The two grants that used to be command-line flags, written into the worktree.
#
#   defaultMode: bypassPermissions   was --permission-mode bypassPermissions
#   additionalDirectories: [...]     was --add-dir <briefdir>
#
#   hooks.PermissionRequest          the folder-edit grant, never a flag - see below
#   permissions.allow: [...]         the Monitor tool and serena's tools - see $script:WorkerAllowRules
#   env                              the PowerShell tool switch, never a flag - see $script:WorkerEnv
#   enabledMcpjsonServers: [...]     the project's own MCP servers - see Get-ProjectMcpServers
#
# It must be written INTO THE WORKTREE, not the repo. A worktree is a fresh checkout with no
# .claude directory of its own, and settings.local.json is usually untracked, so nothing carries
# across from the main checkout. Where a project does track it, the write replaces the tracked file
# in the copy, and the record of what was written - see below - is what lets cleanup put it back.
#
# THE defaultMode GRANT NO LONGER TAKES EFFECT FROM THIS FILE. Claude Code's permission-modes
# documentation: "If you set bypassPermissions in [.claude/settings.json or
# .claude/settings.local.json], it doesn't take effect ... and the session starts in Manual mode."
# It is honoured only from user, --settings or managed settings - the machine, or a command line
# herdr cannot pass. It stays written because a Claude Code that still honours it gets the full
# grant from it. A worker therefore runs in Manual mode, where the user's own allow rules carry
# ordinary edits and a write under .claude\ - a protected path no allow rule pre-approves - stops on
# a menu. The third grant below, the folder-edit hook, is what answers that menu.

# The allow rules every worker gets, and nothing more. Manual mode prompts for any tool no allow
# rule covers, and the Monitor tool is not covered by the user's own list, so a worker reaching for
# it stopped on a menu with nobody there. A bare tool name with no parentheses matches every use of
# that tool (Claude Code's permissions documentation, "Match all uses of a tool"), and an untracked
# settings.local.json applies its allow rules without the folder-trust step. Widening this list is
# a decision of its own, not a convenience.
#
# mcp__serena__* is every tool of the serena MCP server, which otherwise asks on each use and parked
# a worker's review twice. The King chose a lasting allowance for it over answering each prompt.
# The permissions documentation: "To match every tool from an MCP server, write mcp__<server>__*",
# and an allow glob is honoured only after a literal mcp__<server>__ prefix, so this names one
# server and no other. Where a machine has no serena server the rule matches nothing.
$script:WorkerAllowRules = @('Monitor', 'mcp__serena__*')

# The environment every worker gets. On macOS and Linux Claude Code's PowerShell tool is opt-in, and
# every command a brief or a skill hands a worker is written as PowerShell, so a worker without it
# has only a Bash tool to run them through. On Windows the variable changes nothing for an ordinary
# account. The Hand's own copy is in the tracked .claude\settings.json.
$script:WorkerEnv = [ordered]@{ CLAUDE_CODE_USE_POWERSHELL_TOOL = '1' }

# ---------------------------------------------------------------------------------------------
# The project's own MCP servers, approved by name so no worker stops on Claude Code's server picker.
#
# A repository with a .mcp.json at its root makes Claude Code ask which of its servers to enable
# before the session does anything, and an unattended worker sits on that picker. The settings
# documentation names the key that answers it ahead of time: enabledMcpjsonServers, "Approve
# specific servers from a project's .mcp.json", honoured from any settings file. Its MCP page adds
# that an untracked settings.local.json is applied only in a trusted folder, which the worktree is
# by the time the worker starts - Grant-ClaudeFolderTrust runs before the spawn.
#
# EXACTLY THE SERVERS THE FILE DECLARES, read from its mcpServers names, and never
# enableAllProjectMcpServers: that key approves whatever the file names at any later moment,
# including a server a commit adds after this grant was written. No .mcp.json writes nothing about
# project servers at all.
#
# AN UNREADABLE FILE APPROVES NOTHING. A .mcp.json that is there and cannot be read as a JSON object
# with an object of servers is answered as unreadable, by name, and the caller warns and carries on
# without approving a single server from it - the worker may then stop on the picker, which is the
# cost of never guessing at an approval. The file is parsed by System.Text.Json, never scanned.
#
#   .state    none        there is no .mcp.json
#             read        it was read; .servers holds every server name it declares, maybe none
#             unreadable  it is there and could not be read; .detail says why and names it
#   .path     the .mcp.json looked for
#   .servers  the declared names, in the file's order - empty for every state but read
#   .detail   why, for unreadable, and '' otherwise
#
# Never throws on the file's content.
# ---------------------------------------------------------------------------------------------
function Get-ProjectMcpServers {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.mcp.json'
    $say  = {
        param($state, [string[]]$names, $why)
        [pscustomobject]@{ state = $state; path = $file; servers = [string[]]@($names); detail = $why }
    }
    if (-not (Test-Path -LiteralPath $file)) { return & $say 'none' @() '' }
    if (Test-Path -LiteralPath $file -PathType Container) {
        return & $say 'unreadable' @() "$file is a directory, not a file"
    }
    try { $text = [IO.File]::ReadAllText($file) }
    catch { return & $say 'unreadable' @() "$file could not be read ($($_.Exception.Message))" }
    try { $root = [System.Text.Json.Nodes.JsonNode]::Parse($text.TrimStart([char]0xFEFF)) }
    catch { return & $say 'unreadable' @() "$file is not valid JSON ($($_.Exception.Message))" }
    if ($root -isnot [System.Text.Json.Nodes.JsonObject]) {
        return & $say 'unreadable' @() "$file does not hold a JSON object"
    }
    # JsonNode parses an object lazily, so a repeated key is met only on first touch - every touch
    # is inside the try, and that file is unreadable rather than a throw out of here.
    try {
        if (-not $root.ContainsKey('mcpServers')) { return & $say 'read' @() '' }
        $servers = $root['mcpServers']
        if ($servers -isnot [System.Text.Json.Nodes.JsonObject]) {
            return & $say 'unreadable' @() "$file has an 'mcpServers' value that is not an object"
        }
        $names = @($servers | ForEach-Object { $_.Key })
    } catch {
        return & $say 'unreadable' @() "$file could not be read as JSON ($($_.Exception.Message))"
    }
    & $say 'read' $names ''
}

# The names to approve for one directory, with an unreadable file reported by name as a warning
# rather than a throw: the dispatch carries on, approving nothing from it.
function Get-ApprovedMcpServerNames {
    param([Parameter(Mandatory)][string]$Path)

    $mcp = Get-ProjectMcpServers -Path $Path
    if ($mcp.state -eq 'unreadable') {
        Write-Warning ("The project's MCP server list was not read: $($mcp.detail). No server from it " +
                       "was approved, so the worker may stop on Claude Code's server prompt.")
    }
    if ($mcp.state -ne 'read') { return , [string[]]@() }
    , [string[]]@($mcp.servers)
}

function Set-WorkerWorkspaceSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorktreePath,
        [string[]]$AdditionalDirectories = @()
    )

    if (-not (Test-Path -LiteralPath $WorktreePath)) {
        throw "Worktree not found, so its settings cannot be written: $WorktreePath"
    }

    $claudeDir = Join-Path $WorktreePath '.claude'
    if (-not (Test-Path -LiteralPath $claudeDir)) {
        New-Item -ItemType Directory -Force -Path $claudeDir | Out-Null
    }

    $settings = [ordered]@{
        permissions = [ordered]@{
            defaultMode           = 'bypassPermissions'
            additionalDirectories = @($AdditionalDirectories)
            allow                 = @($script:WorkerAllowRules)
        }
        hooks       = [ordered]@{
            PermissionRequest = @(New-ClaudeFolderEditHook -ClaudeDir $claudeDir)
        }
        env         = $script:WorkerEnv
    }
    $servers = Get-ApprovedMcpServerNames -Path $WorktreePath
    if ($servers.Count -gt 0) { $settings['enabledMcpjsonServers'] = @($servers) }

    $target = Join-Path $claudeDir 'settings.local.json'
    $record = Get-WorkerSettingsRecordPath -WorktreePath $WorktreePath
    if ($record.ok) { Assert-WorkerSettingsRecordOwned -Path $record.path }
    $settings | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $target -Encoding utf8
    if ($record.ok) {
        $json = [ordered]@{
            kind   = $script:SettingsRecordKind
            file   = $script:SettingsRelativePath
            sha256 = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
        } | ConvertTo-Json
        [System.IO.File]::WriteAllText($record.path, $json)
    }
    $target
}

# ---------------------------------------------------------------------------------------------
# The record of what dispatch wrote, so cleanup can tell its own edit from the worker's.
#
# Where a project tracks .claude/settings.local.json, or neither tracks nor ignores it, the file
# above reads as an uncommitted change and cleanup would keep every copy for it. So the writer keeps
# the SHA-256 of the bytes it wrote, and Get-WorkerSettingsState answers whether the file still holds
# exactly those bytes. Teardown.psm1's header owns what cleanup does with that answer.
#
# THE RECORD LIVES IN THE WORKTREE'S OWN ADMINISTRATIVE FOLDER under the repository's .git - never
# in the working tree, where it would be one more change, and never beside the brief, which cleanup
# never touches. git removes that folder with the worktree. It is written only for the root of a
# linked worktree, so a directory that is not one - or sits inside some other repository - gets no
# record and nothing is written into any .git. Without a record, cleanup keeps a copy whose settings
# file reads as changed and says so.
# ---------------------------------------------------------------------------------------------

$script:SettingsRecordLeaf   = 'kingshand-settings-record.json'
$script:SettingsRecordKind   = 'kingshand-worker-settings'
$script:SettingsRelativePath = '.claude/settings.local.json'

function Invoke-WorkspaceGit {
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string[]]$Arguments)
    $PSNativeCommandUseErrorActionPreference = $false
    $out  = & git -C $Directory @Arguments 2>&1
    $code = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    [pscustomobject]@{ ok = ($code -eq 0); text = ((@($out) | ForEach-Object { "$_" }) -join "`n").Trim() }
}

# Where the record for one worktree lives.
#
#   .ok     whether $WorktreePath is the root of a linked worktree and the path could be worked out
#   .path   the record's path, or ''
#   .error  why not, or ''
function Get-WorkerSettingsRecordPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorktreePath)

    $fail = { param($why) [pscustomobject]@{ ok = $false; path = ''; error = $why } }
    if (-not (Test-Path -LiteralPath $WorktreePath -PathType Container)) { return & $fail "$WorktreePath is not a folder" }
    $r = Invoke-WorkspaceGit -Directory $WorktreePath -Arguments @(
        'rev-parse', '--path-format=absolute', '--show-toplevel', '--git-dir', '--git-common-dir')
    if (-not $r.ok) { return & $fail "git could not read $WorktreePath - $($r.text)" }
    $lines = @($r.text -split "`n" | ForEach-Object { $_.Trim() })
    if ($lines.Count -ne 3) { return & $fail "git rev-parse in $WorktreePath answered $($lines.Count) lines, not 3" }
    if (-not (Test-SamePath $lines[0] $WorktreePath)) { return & $fail "$WorktreePath is not the root of a checkout" }
    if (Test-SamePath $lines[1] $lines[2]) { return & $fail "$WorktreePath is a main checkout, not a linked worktree" }
    [pscustomobject]@{ ok = $true; path = (Join-Path (ConvertTo-NormalPath $lines[1]) $script:SettingsRecordLeaf); error = '' }
}

# Refuses to write over a file at the record's path that this module did not write.
function Assert-WorkerSettingsRecordOwned {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $kind = $null
    try { $kind = (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop).kind } catch { }
    if ("$kind" -ne $script:SettingsRecordKind) {
        throw ("$Path is there and is not a record this module wrote, so it is not overwritten and " +
               "the worktree's settings file was not written.")
    }
}

# Whether a worktree's .claude/settings.local.json is still exactly what dispatch wrote.
#
#   .state  as-written - the file holds the bytes the record names
#           changed    - the record was read and the file differs from it, or is gone
#           no-record  - there is no record, so nothing says what dispatch wrote
#           unreadable - the record, or the file, could not be read
#   .detail why, in words, for every state but as-written
#
# Never throws, and never answers as-written on a read that failed.
function Get-WorkerSettingsState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorktreePath)

    $say = { param($state, $why) [pscustomobject]@{ state = $state; detail = $why } }
    $where = Get-WorkerSettingsRecordPath -WorktreePath $WorktreePath
    if (-not $where.ok) { return & $say 'unreadable' "the record's place could not be found - $($where.error)" }
    if (-not (Test-Path -LiteralPath $where.path)) { return & $say 'no-record' "there is no record at $($where.path)" }
    try { $rec = Get-Content -LiteralPath $where.path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { return & $say 'unreadable' "$($where.path) could not be read ($($_.Exception.Message))" }
    $names = @(if ($rec -is [pscustomobject]) { $rec.PSObject.Properties.Name })
    foreach ($k in 'kind', 'file', 'sha256') {
        if ($names -notcontains $k) { return & $say 'unreadable' "$($where.path) has no '$k'" }
    }
    if ("$($rec.kind)" -ne $script:SettingsRecordKind -or "$($rec.file)" -ne $script:SettingsRelativePath -or
        "$($rec.sha256)" -notmatch '^[0-9A-Fa-f]{64}$') {
        return & $say 'unreadable' "$($where.path) is not a settings record this module wrote"
    }
    $file = Join-Path (Join-Path $WorktreePath '.claude') 'settings.local.json'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return & $say 'changed' "$file is gone" }
    try { $now = (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash }
    catch { return & $say 'unreadable' "$file could not be read ($($_.Exception.Message))" }
    if ($now -ne "$($rec.sha256)".ToUpperInvariant()) { return & $say 'changed' "$file differs from what dispatch wrote" }
    & $say 'as-written' ''
}

# ---------------------------------------------------------------------------------------------
# The folder-edit grant: edits to files under one directory's own .claude folder, with no menu.
#
# Claude Code protects .claude\ from writes in every mode but bypassPermissions, and settings
# allow rules do not pre-approve it - the safety check runs before them. What it documents for a
# session that cannot answer a prompt is a PermissionRequest hook: it runs when Claude Code is
# about to ask, and a decision of "allow" grants the call. So the grant is a hook in the same
# settings.local.json, and the hook's decision is Resolve-WorkerClaudeFolderEdit below.
#
# THE SCOPE IS ONE DIRECTORY. The hook is written with the absolute path of the .claude folder it
# belongs to, and approves only a file tool whose target resolves under that folder - never the
# machine-wide ~\.claude, never another repository. Anything else gets no decision from it, which
# leaves Claude Code's own flow exactly as it was.
# ---------------------------------------------------------------------------------------------

# The file tools whose target is one path. Bash and PowerShell are not here: a shell command names
# its targets in free text, and approving one would mean parsing that.
$script:FolderEditTools = @{ Edit = 'file_path'; MultiEdit = 'file_path'; Write = 'file_path'; NotebookEdit = 'notebook_path' }

# The two files at the root of .claude\ the grant never covers: both settings files grant
# permissions - allow rules and hooks - so a worker that could rewrite either could widen its own
# permissions, and an edit to either is left to the menu. Files in subfolders (skills, agents,
# commands) stay granted.
$script:FolderEditExcludedLeaves = @('settings.json', 'settings.local.json')

# The matcher group for one .claude folder, as settings.json's hooks.PermissionRequest takes it.
# Exec form - `args` present, so no shell parses the line - running this module from the
# installation it was loaded from, with the folder's absolute path written in.
function New-ClaudeFolderEditHook {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ClaudeDir)

    $exe    = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    $module = Join-Path $PSScriptRoot 'ClaudeWorkspace.psm1'
    $dir    = [IO.Path]::GetFullPath($ClaudeDir)
    $quote  = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $script = "Import-Module $(& $quote $module); " +
              "Resolve-WorkerClaudeFolderEdit -ClaudeDir $(& $quote $dir) " +
              "-InputJson ([Console]::In.ReadToEnd())"

    [ordered]@{
        matcher = (@($script:FolderEditTools.Keys | Sort-Object) -join '|')
        hooks   = @(
            [ordered]@{
                type    = 'command'
                command = $exe
                args    = @('-NoProfile', '-NonInteractive', '-Command', $script)
                timeout = 30
            }
        )
    }
}

# The hook's decision. Reads the PermissionRequest input Claude Code sends on stdin and returns the
# allow decision as JSON, or nothing at all. NOTHING is never a denial - it is no decision, and the
# request then goes on exactly as it would with no hook. Every way of returning nothing writes its
# reason to stderr, so a menu that still appears says why.
function Resolve-WorkerClaudeFolderEdit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ClaudeDir,
        [AllowEmptyString()][Parameter(Mandatory)][string]$InputJson
    )

    $none = { param($why) [Console]::Error.WriteLine("kingshand folder-edit grant: no decision - $why") }

    try { $in = $InputJson | ConvertFrom-Json -ErrorAction Stop }
    catch { & $none 'the request could not be read as JSON'; return }
    if ($in -isnot [pscustomobject]) { & $none 'the request is not a JSON object'; return }
    $fields = @($in.PSObject.Properties | ForEach-Object Name)
    if ($fields -notcontains 'tool_name' -or $fields -notcontains 'tool_input') {
        & $none 'the request names no tool'; return
    }

    $tool = "$($in.tool_name)"
    if (-not $script:FolderEditTools.ContainsKey($tool)) { & $none "$tool is not a file tool"; return }
    $key = $script:FolderEditTools[$tool]
    if ($in.tool_input -isnot [pscustomobject] -or @($in.tool_input.PSObject.Properties | ForEach-Object Name) -notcontains $key) {
        & $none "the $tool request has no $key"; return
    }
    $target = "$($in.tool_input.$key)"
    if (-not [IO.Path]::IsPathRooted($target)) { & $none "$target is not an absolute path"; return }

    $cmp  = Get-PathComparison
    $sep  = [IO.Path]::DirectorySeparatorChar
    $root = ConvertTo-NormalPath $ClaudeDir
    $full = [IO.Path]::GetFullPath($target)
    if (-not $full.StartsWith($root + $sep, $cmp)) { & $none "$full is outside $root"; return }
    if ($full.Substring($root.Length).Contains(':')) { & $none "$full names a file stream"; return }
    foreach ($leaf in $script:FolderEditExcludedLeaves) {
        if ($full.Equals((Join-Path $root $leaf), $cmp)) { & $none "$full holds permissions"; return }
    }

    # A link anywhere from the folder down to the file would let a path that reads as inside land
    # outside, so every existing step on the way is checked.
    $step = $full
    while ($true) {
        if (Test-Path -LiteralPath $step) {
            $item = Get-Item -LiteralPath $step -Force
            if ($item.LinkType) { & $none "$step is a link"; return }
        }
        if ($step.Equals($root, $cmp)) { break }
        $step = [IO.Path]::GetDirectoryName($step)
        if (-not $step) { & $none "$full did not resolve under $root"; return }
    }

    [ordered]@{
        hookSpecificOutput = [ordered]@{
            hookEventName = 'PermissionRequest'
            decision      = [ordered]@{ behavior = 'allow' }
        }
    } | ConvertTo-Json -Depth 5 -Compress
}

# Records that one worktree path is trusted, so an unattended worker does not stop on Claude
# Code's folder-trust dialog.
#
# `claude --bg --worktree` never met this dialog - it spawned inside an already-trusted session
# and the worktree never got an entry of its own. Confirmed: no worktree-shaped key exists in a
# ~\.claude.json with 41 projects in it. Under herdr the worker is a fresh launch in a directory
# Claude Code has never seen, so it stops and asks, and herdr reports agent_not_ready while the
# agent sits blocked.
#
# The alternative was to let dispatch answer the dialog with a synthetic keystroke. This is
# preferred because it is a written, inspectable record made before launch rather than a blind
# key sent at a security prompt, and because it cannot race. It is still a real grant, so it is
# deliberately narrow: exactly the worktree kingshand just created, never its parent repo.
#
# THE FILE IS EDITED THROUGH JsonNode, NOT ConvertFrom-Json -AsHashtable. A real ~\.claude.json
# seen in the wild contained the same directory twice under 'D:/code' and 'd:/code'. PowerShell hashtables
# are case-insensitive, so an -AsHashtable round trip merges those two keys and writes back a
# file with one of them silently gone - it would destroy a user's project history to save four
# lines. Plain ConvertFrom-Json refuses outright with "keys with different casing", which is the
# same hazard announcing itself.
#
# AN ENTRY THAT EXISTS IS NOT AN ENTRY THAT IS TRUSTED. Claude Code creates a project's entry the
# first time it opens the folder, before the dialog is answered, and keeps it with
# hasTrustDialogAccepted false when the dialog is dismissed - while the entry goes on collecting
# history, allowed tools and MCP state. A folder the user has opened is therefore often present
# and untrusted, and the King's own checkout is exactly such a folder. So only the flag being the
# JSON value true counts as `already`; an entry with it false, missing or anything else has it set
# to true in place, every other key in that entry left as it was, and comes back as `updated`.
#
# Returns granted, reason and key. `written` and `updated` changed the file and `already` did not.
# `no-config` (no file at all) and `no-projects` (a file with no projects map) write nothing and
# come back not granted, because writing either would be guessing at a schema Claude Code owns.
# A file that is there and cannot be read as JSON, a projects map or an entry of the wrong shape,
# and a write that fails all THROW naming the file and what went wrong, with the file unchanged -
# never a not-granted result a caller could mistake for an ordinary state.
function Grant-ClaudeFolderTrust {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ConfigPath
    )

    if (-not $ConfigPath) { $ConfigPath = Get-ClaudeGlobalConfigPath }
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        # No config yet means Claude Code has never run here. Writing a trust file on its behalf
        # would be guessing at a schema we have not seen, so leave it: dispatch refuses on this
        # result rather than starting a worker that would stop at the dialog.
        return [pscustomobject]@{ granted = $false; reason = 'no-config'; key = $null }
    }

    # Keys are stored with forward slashes and the drive letter preserved.
    $key = ($Path -replace '\\', '/').TrimEnd('/')

    $unchanged = "Folder trust for $key was not recorded and $ConfigPath is unchanged."
    try {
        $text = [IO.File]::ReadAllText($ConfigPath)
        $root = [System.Text.Json.Nodes.JsonNode]::Parse($text)
    } catch {
        throw "Could not read $ConfigPath as JSON ($($_.Exception.Message)). $unchanged"
    }
    if ($root -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "Could not read $ConfigPath - it is not a JSON object. $unchanged"
    }
    if (-not $root.ContainsKey('projects') -or $null -eq $root['projects']) {
        return [pscustomobject]@{ granted = $false; reason = 'no-projects'; key = $key }
    }
    $projects = $root['projects']
    if ($projects -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "Could not read $ConfigPath - its projects value is not a JSON object. $unchanged"
    }

    $before = $projects.Count
    if ($projects.ContainsKey($key)) {
        $entry = $projects[$key]
        if ($entry -isnot [System.Text.Json.Nodes.JsonObject]) {
            throw ("Could not read $ConfigPath - the entry for $key is not a JSON object, and " +
                   "replacing it would discard whatever it holds. $unchanged")
        }
        $hasFlag = $entry.ContainsKey('hasTrustDialogAccepted')
        $flag    = if ($hasFlag) { $entry['hasTrustDialogAccepted'] }
        if ($null -ne $flag -and $flag.GetValueKind() -eq [System.Text.Json.JsonValueKind]::True) {
            return [pscustomobject]@{ granted = $true; reason = 'already'; key = $key }
        }
        $entryKeys = $entry.Count + $(if ($hasFlag) { 0 } else { 1 })
        $entry['hasTrustDialogAccepted'] = [System.Text.Json.Nodes.JsonValue]::Create($true)
        $expected = $before
        $reason   = 'updated'
    } else {
        $projects[$key] = [System.Text.Json.Nodes.JsonNode]::Parse('{"hasTrustDialogAccepted":true}')
        $entryKeys = 1
        $expected  = $before + 1
        $reason    = 'written'
    }

    $opts = [System.Text.Json.JsonSerializerOptions]::new()
    $opts.WriteIndented = $true

    # Written through a temp file and moved into place. This is the user's own Claude Code
    # config; a partial write from an interrupted dispatch would take their whole project list
    # with it.
    $tmp = "$ConfigPath.kingshand-tmp"
    try {
        [IO.File]::WriteAllText($tmp, $root.ToJsonString($opts))
    } catch {
        if (Test-Path -LiteralPath $tmp -PathType Leaf) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        throw "Could not write $tmp on the way to $ConfigPath ($($_.Exception.Message)). $unchanged"
    }

    # The re-read is what says the edit is the one intended: the project count moved only by a new
    # entry, and the target entry holds the flag as true beside exactly the keys it held before.
    $check  = [System.Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($tmp))
    $landed = $check['projects'][$key]
    $wrong  = if ($check['projects'].Count -ne $expected) {
        "the project count would go from $before to $($check['projects'].Count) instead of $expected"
    } elseif ($landed.Count -ne $entryKeys -or
              $landed['hasTrustDialogAccepted'].GetValueKind() -ne
                  [System.Text.Json.JsonValueKind]::True) {
        "the entry for $key would not hold the flag as true beside its own keys"
    }
    if ($wrong) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw "Refusing to write $ConfigPath - $wrong. $unchanged"
    }

    try {
        Move-Item -LiteralPath $tmp -Destination $ConfigPath -Force -ErrorAction Stop
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw "Could not write $ConfigPath ($($_.Exception.Message)). $unchanged"
    }
    [pscustomobject]@{ granted = $true; reason = $reason; key = $key }
}

# ---------------------------------------------------------------------------------------------
# The Hand's own per-machine settings on macOS and Linux: an `env` block in this installation's
# gitignored .claude\settings.local.json.
#
# Windows keeps KINGSHAND_HOME and LAVISH_AXI_PORT as user environment variables. macOS and Linux
# have no user scope - .NET ignores a set there and a read returns nothing - so the values live
# where Claude Code itself puts them into the Hand's session and every command it runs: the `env`
# key of the project's local settings, which is the same on every system and needs no shell
# profile. install.ps1 writes them and the toolchain check reads them back.
#
# THE FILE IS SHARED. Claude Code writes its own keys there - permission rules accepted at a prompt,
# for one - so only `env.<name>` is ever touched, through JsonNode so every other key survives. A
# file that cannot be read, is not strict JSON, or does not hold an object is REFUSED rather than
# rewritten: a comment or a key that a lax parse dropped would be gone for good.
# ---------------------------------------------------------------------------------------------

function Get-HandSettingsPath {
    [CmdletBinding()]
    param([string]$Root)

    if (-not $Root) { $Root = Get-KingshandHome }
    Join-Path $Root '.claude' 'settings.local.json'
}

# The parsed file, a fresh empty object where there is no file, or a throw naming the file and why.
# Every object is returned behind the leading comma: a JsonObject is enumerable, and returned bare
# PowerShell unrolls it into loose key/value pairs - or, for an empty one, into nothing at all.
function Read-HandSettingsDocument {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return , [System.Text.Json.Nodes.JsonObject]::new() }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        throw "$Path is a directory, not a settings file. Nothing was changed."
    }
    try { $text = [IO.File]::ReadAllText($Path) }
    catch { throw "$Path could not be read ($($_.Exception.Message)). Nothing was changed." }
    if ([string]::IsNullOrWhiteSpace($text)) { return , [System.Text.Json.Nodes.JsonObject]::new() }
    try { $root = [System.Text.Json.Nodes.JsonNode]::Parse($text.TrimStart([char]0xFEFF)) }
    catch {
        throw ("$Path is not valid JSON ($($_.Exception.Message)), so nothing can be added to it " +
               "without losing what it holds. Fix the file or move it aside. Nothing was changed.")
    }
    if ($root -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$Path does not hold a JSON object. Nothing was changed."
    }
    $envBlock = $root['env']
    if ($null -ne $envBlock -and $envBlock -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$Path has an 'env' value that is not an object. Nothing was changed."
    }
    , $root
}

# One variable's value from the env block, or $null where the file or the key is absent. Throws
# where the file is there and cannot be read as settings, because "not set" would be a guess.
function Get-HandSettingsEnvValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$Path
    )

    if (-not $Path) { $Path = Get-HandSettingsPath }
    $envBlock = (Read-HandSettingsDocument -Path $Path)['env']
    if ($null -eq $envBlock -or -not $envBlock.ContainsKey($Name)) { return $null }
    $value = $envBlock[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::String) {
        throw "$Path names $Name in its 'env' block with a value that is not a string."
    }
    $value.GetValue[string]()
}

# Sets one variable in the env block and leaves every other key in the file as it was. Written
# through a temp file beside it and moved into place, so an interrupted write never leaves half a
# settings file.
function Set-HandSettingsEnvValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Value,
        [string]$Path
    )

    if (-not $Path) { $Path = Get-HandSettingsPath }
    $root = Read-HandSettingsDocument -Path $Path
    $envBlock = $root['env']
    if ($null -eq $envBlock) {
        $envBlock = [System.Text.Json.Nodes.JsonObject]::new()
        $root['env'] = $envBlock
    }
    $envBlock[$Name] = [System.Text.Json.Nodes.JsonValue]::Create($Value)

    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $opts = [System.Text.Json.JsonSerializerOptions]::new()
    $opts.WriteIndented = $true
    $tmp = "$Path.kingshand-tmp"
    [IO.File]::WriteAllText($tmp, $root.ToJsonString($opts))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
    $Path
}

# ---------------------------------------------------------------------------------------------
# A worker in the project's OWN checkout, with no worktree: the `fief` skill's warm worker.
#
# The grants are the same six, and the difference is whose file they land in. A worktree is a
# fresh checkout kingshand made, so its settings.local.json is kingshand's to write whole. A checkout
# is the King's, and its settings.local.json may already hold his own `allow` list and anything else
# he put there. So the file is EDITED rather than written - every key he had survives, the grants
# are set on top - and it is put back exactly as it was when the worker is cleaned up.
#
# FOUR THINGS WENT WRONG WHEN THIS WAS DONE BY HAND, and each is a mechanism here now:
#
#   - The original was not kept. The record below holds the file's exact bytes, taken before the
#     first write, so restoring is a byte copy rather than a reconstruction.
#   - Afterwards nobody could tell whether there had been a file at all. The record says so, and a
#     file that did not exist before is DELETED at cleanup rather than restored as an empty one.
#   - The allow list was dropped. The file is parsed as JSON through JsonNode and only the grant keys
#     are touched, so everything else is carried across untouched - and `allow` keeps every rule it
#     had, with the worker's own rules appended where it lacks them.
#   - A failed read was built from. `$orig.permissions.allow` on a Get-Content that threw produced
#     `allow: [null]`, which Claude Code meets with a settings-warning prompt the worker then sits
#     blocked on. Here a file that is there and cannot be read, or is not a JSON object, REFUSES -
#     nothing is written from an answer that was never obtained.
#
# The record lives beside the brief, at <briefdir>\checkout-settings.json, never in the checkout,
# where it would be one more untracked file in somebody's working tree.
# ---------------------------------------------------------------------------------------------

$script:CheckoutRecordLeaf = 'checkout-settings.json'

function Get-CheckoutSettingsRecordPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BriefDirectory)
    Join-Path $BriefDirectory $script:CheckoutRecordLeaf
}

# Everything the write will need, worked out WITHOUT writing anything. The dispatcher calls this
# before it creates a single file, so a settings file it cannot honour costs the caller a message
# and nothing else - the same discipline as every other refusal there.
function New-CheckoutSettingsPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckoutPath,
        [Parameter(Mandatory)][string]$RecordPath,
        [string[]]$AdditionalDirectories = @()
    )

    if (-not (Test-Path -LiteralPath $CheckoutPath -PathType Container)) {
        throw "Checkout not found, so its settings cannot be prepared: $CheckoutPath"
    }
    $claudeDir    = Join-Path $CheckoutPath '.claude'
    $settingsPath = Join-Path $claudeDir 'settings.local.json'

    # The record is the only copy of what the file held before, so it is never overwritten. One
    # already there means an earlier no-worktree worker was never cleaned up, and the settings file
    # on disk is THAT worker's edit - recording it now as "the original" would make the King's real
    # original unrecoverable.
    if (Test-Path -LiteralPath $RecordPath) {
        throw ("A permission-file record already exists at $RecordPath, so an earlier worker in " +
               "this checkout was never cleaned up and $settingsPath still holds its grants. That " +
               "record is the only copy of what the file held before, and it is not overwritten. " +
               "Clean that worker up with Stop-CheckoutWorker first. Nothing was changed.")
    }

    $existed = Test-Path -LiteralPath $settingsPath
    $bytes   = $null
    $root    = $null
    if ($existed) {
        if (Test-Path -LiteralPath $settingsPath -PathType Container) {
            throw "$settingsPath is a directory, so there is no settings file to edit. Nothing was changed."
        }
        try { $bytes = [System.IO.File]::ReadAllBytes($settingsPath) }
        catch {
            throw ("$settingsPath exists and could not be read ($($_.Exception.Message)). Nothing is " +
                   "built from a read that failed - that is how a worker ends up blocked on a " +
                   "settings warning. Fix the file or move it aside. Nothing was changed.")
        }
        $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        $docOptions = [System.Text.Json.JsonDocumentOptions]::new()
        $docOptions.CommentHandling     = [System.Text.Json.JsonCommentHandling]::Skip
        $docOptions.AllowTrailingCommas = $true
        try { $root = [System.Text.Json.Nodes.JsonNode]::Parse($text, $null, $docOptions) }
        catch {
            throw ("$settingsPath is not valid JSON ($($_.Exception.Message)), so the grants cannot " +
                   "be added without losing what it holds. Fix the file or move it aside. " +
                   "Nothing was changed.")
        }
        if ($root -isnot [System.Text.Json.Nodes.JsonObject]) {
            throw ("$settingsPath does not hold a JSON object, so the grants have nowhere to go. " +
                   "Nothing was changed.")
        }
    } else {
        $root = [System.Text.Json.Nodes.JsonObject]::new()
    }

    $perms = $root['permissions']
    if ($null -eq $perms) {
        $perms = [System.Text.Json.Nodes.JsonObject]::new()
        $root['permissions'] = $perms
    } elseif ($perms -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$settingsPath has a 'permissions' value that is not an object. Nothing was changed."
    }
    $perms['defaultMode'] = [System.Text.Json.Nodes.JsonValue]::Create('bypassPermissions')

    $dirs = $perms['additionalDirectories']
    if ($null -eq $dirs) {
        $dirs = [System.Text.Json.Nodes.JsonArray]::new()
        $perms['additionalDirectories'] = $dirs
    } elseif ($dirs -isnot [System.Text.Json.Nodes.JsonArray]) {
        throw ("$settingsPath has an 'additionalDirectories' value that is not a list. " +
               "Nothing was changed.")
    }
    $have = [System.Collections.Generic.HashSet[string]]::new((Get-PathComparer))
    foreach ($n in $dirs) {
        if ($null -ne $n -and $n.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String) {
            $null = $have.Add($n.GetValue[string]())
        }
    }
    foreach ($d in @($AdditionalDirectories | Where-Object { $_ })) {
        if ($have.Add($d)) { $dirs.Add([System.Text.Json.Nodes.JsonNode][System.Text.Json.Nodes.JsonValue]::Create($d)) }
    }

    # The worker's allow rules, appended to the King's own list rather than replacing it. Rules are
    # compared exactly, as Claude Code matches tool names, so one he already has is not added twice.
    $allow = $perms['allow']
    if ($null -eq $allow) {
        $allow = [System.Text.Json.Nodes.JsonArray]::new()
        $perms['allow'] = $allow
    } elseif ($allow -isnot [System.Text.Json.Nodes.JsonArray]) {
        throw "$settingsPath has an 'allow' value that is not a list. Nothing was changed."
    }
    $rules = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($n in $allow) {
        if ($null -ne $n -and $n.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String) {
            $null = $rules.Add($n.GetValue[string]())
        }
    }
    foreach ($rule in $script:WorkerAllowRules) {
        if ($rules.Add($rule)) { $allow.Add([System.Text.Json.Nodes.JsonNode][System.Text.Json.Nodes.JsonValue]::Create($rule)) }
    }

    # The folder-edit grant, scoped to this checkout's own .claude folder and appended beside any
    # hook the King already has. The restore is a byte copy of the original, so it goes with the rest.
    $hooks = $root['hooks']
    if ($null -eq $hooks) {
        $hooks = [System.Text.Json.Nodes.JsonObject]::new()
        $root['hooks'] = $hooks
    } elseif ($hooks -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$settingsPath has a 'hooks' value that is not an object. Nothing was changed."
    }
    $requests = $hooks['PermissionRequest']
    if ($null -eq $requests) {
        $requests = [System.Text.Json.Nodes.JsonArray]::new()
        $hooks['PermissionRequest'] = $requests
    } elseif ($requests -isnot [System.Text.Json.Nodes.JsonArray]) {
        throw ("$settingsPath has a 'hooks.PermissionRequest' value that is not a list. " +
               "Nothing was changed.")
    }
    $group = New-ClaudeFolderEditHook -ClaudeDir $claudeDir | ConvertTo-Json -Depth 10
    $requests.Add([System.Text.Json.Nodes.JsonNode]::Parse($group))

    # The worker's environment, added only where the King's file does not already name the
    # variable - a value he set himself is his, and the restore puts the whole file back anyway.
    $envBlock = $root['env']
    if ($null -eq $envBlock) {
        $envBlock = [System.Text.Json.Nodes.JsonObject]::new()
        $root['env'] = $envBlock
    } elseif ($envBlock -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$settingsPath has an 'env' value that is not an object. Nothing was changed."
    }
    foreach ($name in $script:WorkerEnv.Keys) {
        if (-not $envBlock.ContainsKey($name)) {
            $envBlock[$name] = [System.Text.Json.Nodes.JsonValue]::Create([string]$script:WorkerEnv[$name])
        }
    }

    # The checkout's own MCP servers, appended to any the King already approved, each name once. A
    # server he rejected stays rejected - Claude Code ranks disabledMcpjsonServers above this key,
    # and nothing here touches it. No .mcp.json, or one that could not be read, adds no key at all.
    $servers = Get-ApprovedMcpServerNames -Path $CheckoutPath
    if ($servers.Count -gt 0) {
        $approved = $root['enabledMcpjsonServers']
        if ($null -eq $approved) {
            $approved = [System.Text.Json.Nodes.JsonArray]::new()
            $root['enabledMcpjsonServers'] = $approved
        } elseif ($approved -isnot [System.Text.Json.Nodes.JsonArray]) {
            throw ("$settingsPath has an 'enabledMcpjsonServers' value that is not a list. " +
                   "Nothing was changed.")
        }
        $known = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($n in $approved) {
            if ($null -ne $n -and $n.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String) {
                $null = $known.Add($n.GetValue[string]())
            }
        }
        foreach ($s in $servers) {
            if ($known.Add($s)) { $approved.Add([System.Text.Json.Nodes.JsonNode][System.Text.Json.Nodes.JsonValue]::Create($s)) }
        }
    }

    $opts = [System.Text.Json.JsonSerializerOptions]::new()
    $opts.WriteIndented = $true

    [pscustomobject]@{
        checkoutPath     = $CheckoutPath
        settingsPath     = $settingsPath
        recordPath       = $RecordPath
        existed          = $existed
        claudeDirExisted = (Test-Path -LiteralPath $claudeDir -PathType Container)
        original         = if ($existed) { [Convert]::ToBase64String($bytes) } else { $null }
        content          = $root.ToJsonString($opts)
    }
}

# Carries out a plan. The RECORD IS WRITTEN FIRST and with CreateNew, so the settings file is never
# changed while nothing holds its original, and two dispatches racing for one record cannot both
# believe they own it - the second one's open fails.
function Set-CheckoutWorkerSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

    $record = [ordered]@{
        settingsPath     = $Plan.settingsPath
        existed          = [bool]$Plan.existed
        claudeDirCreated = -not [bool]$Plan.claudeDirExisted
        original         = $Plan.original
    } | ConvertTo-Json -Depth 3

    $recordDir = Split-Path -Parent $Plan.recordPath
    if ($recordDir -and -not (Test-Path -LiteralPath $recordDir)) {
        New-Item -ItemType Directory -Force -Path $recordDir | Out-Null
    }
    try {
        $fs = [System.IO.File]::Open($Plan.recordPath, 'CreateNew', 'Write', 'None')
        try {
            $buf = [System.Text.Encoding]::UTF8.GetBytes($record)
            $fs.Write($buf, 0, $buf.Length)
        } finally { $fs.Dispose() }
    } catch {
        throw ("The permission-file record at $($Plan.recordPath) could not be created " +
               "($($_.Exception.Message)), so $($Plan.settingsPath) was not touched.")
    }

    $claudeDir = Split-Path -Parent $Plan.settingsPath
    if (-not (Test-Path -LiteralPath $claudeDir)) {
        New-Item -ItemType Directory -Force -Path $claudeDir | Out-Null
    }
    [System.IO.File]::WriteAllText($Plan.settingsPath, $Plan.content)
    $Plan.settingsPath
}

# Reads a record back, refusing anything it cannot stand behind. A record that is missing, will not
# parse, or names something other than a settings.local.json under a .claude directory is refused
# by name: guessing at "there was probably no file" would delete the King's settings, and a record
# naming some other file would let a cleanup delete a file it never wrote.
function Read-CheckoutSettingsRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RecordPath)

    if (-not (Test-Path -LiteralPath $RecordPath -PathType Leaf)) {
        throw ("There is no permission-file record at $RecordPath, so nothing says whether the " +
               "checkout had a settings file before this worker. Nothing was changed - restore " +
               "it by hand from what you know.")
    }
    try { $r = Get-Content -LiteralPath $RecordPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch {
        throw ("The permission-file record at $RecordPath could not be read " +
               "($($_.Exception.Message)). Nothing was changed.")
    }
    $names = @($r.PSObject.Properties.Name)
    foreach ($k in 'settingsPath', 'existed', 'claudeDirCreated', 'original') {
        if ($names -notcontains $k) {
            throw "The permission-file record at $RecordPath has no '$k'. Nothing was changed."
        }
    }
    if ($r.existed -isnot [bool] -or $r.claudeDirCreated -isnot [bool]) {
        throw "The permission-file record at $RecordPath does not say plainly whether a file existed. Nothing was changed."
    }
    $sp = "$($r.settingsPath)"
    if ((Split-Path $sp -Leaf) -ne 'settings.local.json' -or
        (Split-Path (Split-Path $sp -Parent) -Leaf) -ne '.claude') {
        throw ("The permission-file record at $RecordPath names $sp, which is not a " +
               ".claude\settings.local.json. Nothing was changed.")
    }
    $bytes = $null
    if ($r.existed) {
        try { $bytes = [Convert]::FromBase64String("$($r.original)") }
        catch {
            throw ("The permission-file record at $RecordPath says a file existed and its copy of " +
                   "that file is unreadable. Nothing was changed.")
        }
    }
    [pscustomobject]@{
        recordPath       = $RecordPath
        settingsPath     = $sp
        existed          = $r.existed
        claudeDirCreated = $r.claudeDirCreated
        original         = $bytes
    }
}

# Puts the checkout's settings file back the way the record says it was, then removes the record.
function Restore-CheckoutWorkerSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RecordPath)

    $r = Read-CheckoutSettingsRecord -RecordPath $RecordPath
    if ($r.existed) {
        [System.IO.File]::WriteAllBytes($r.settingsPath, $r.original)
        $action = 'restored'
    } else {
        if (Test-Path -LiteralPath $r.settingsPath -PathType Leaf) {
            Remove-Item -LiteralPath $r.settingsPath -Force
        }
        # Only a directory this worker's dispatch created, and only while it is empty - anything
        # else in it is somebody else's.
        $claudeDir = Split-Path -Parent $r.settingsPath
        if ($r.claudeDirCreated -and (Test-Path -LiteralPath $claudeDir -PathType Container) -and
            @(Get-ChildItem -LiteralPath $claudeDir -Force).Count -eq 0) {
            Remove-Item -LiteralPath $claudeDir -Force
        }
        $action = 'deleted'
    }
    Remove-Item -LiteralPath $RecordPath -Force
    [pscustomobject]@{ settingsPath = $r.settingsPath; action = $action }
}

# ---------------------------------------------------------------------------------------------
# What was uncommitted in the checkout before the session's first dispatch.
#
# A session's fixes stay uncommitted until the King says commit, so a worker relaunched mid-session
# finds its own earlier fixes in `git status` beside the King's. The baseline is git's listing taken
# at the FIRST dispatch and kept beside the brief, never in the checkout: on a re-dispatch of the
# same worker on the same branch, only what it lists is the King's, and everything else uncommitted
# is the session's own. Cleanup keeps it, because the session is not over; only -EndSession on
# Stop-CheckoutWorker removes it. One left by a different first dispatch is refused, not reused.
# ---------------------------------------------------------------------------------------------

$script:CheckoutBaselineLeaf = 'checkout-baseline.json'

function Get-CheckoutBaselinePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BriefDirectory)
    Join-Path $BriefDirectory $script:CheckoutBaselineLeaf
}

# Splits what is uncommitted now into the King's and the session's, WITHOUT writing anything. A
# porcelain line is matched to the baseline on its path, so a file whose status letters moved is
# still the one that was there before.
function New-CheckoutBaselinePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BriefDirectory,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$CheckoutPath,
        [Parameter(Mandatory)][string]$Branch,
        [AllowEmptyCollection()][string[]]$Dirty = @()
    )

    $path    = Get-CheckoutBaselinePath -BriefDirectory $BriefDirectory
    $dirty   = @($Dirty | Where-Object { $_ })
    $outside = ConvertTo-NormalPath $CheckoutPath
    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{
            path = $path; exists = $false; name = $Name; checkout = $outside; branch = $Branch
            baseline = $dirty; notYours = $dirty; session = @()
        }
    }

    try { $b = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch {
        throw ("The checkout baseline at $path could not be read ($($_.Exception.Message)), so " +
               "nothing says which uncommitted files are the King's. Nothing was changed.")
    }
    $names = @($b.PSObject.Properties.Name)
    foreach ($k in 'worker', 'checkout', 'branch', 'dirty') {
        if ($names -notcontains $k) { throw "The checkout baseline at $path has no '$k'. Nothing was changed." }
    }
    $same = "$($b.worker)" -ceq $Name -and "$($b.branch)" -ceq $Branch -and
            (Test-SamePath "$($b.checkout)" $outside)
    if (-not $same) {
        throw ("The checkout baseline at $path belongs to worker $($b.worker) on $($b.branch) in " +
               "$($b.checkout), a different first dispatch, so it says nothing about this one. If " +
               "that session is over, end it with Stop-CheckoutWorker -EndSession. Nothing was changed.")
    }

    $baseline = @(@($b.dirty) | Where-Object { $_ } | ForEach-Object { "$_" })
    $keys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($l in $baseline) { if ($l.Length -gt 3) { $null = $keys.Add($l.Substring(3)) } }
    [pscustomobject]@{
        path = $path; exists = $true; name = $Name; checkout = $outside; branch = $Branch
        baseline = $baseline
        notYours = @($dirty | Where-Object { $_.Length -gt 3 -and $keys.Contains($_.Substring(3)) })
        session  = @($dirty | Where-Object { -not ($_.Length -gt 3 -and $keys.Contains($_.Substring(3))) })
    }
}

# Writes the baseline at the first dispatch, with CreateNew, and does nothing on a re-dispatch.
function Set-CheckoutBaseline {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

    if ($Plan.exists) { return $false }
    $json = [ordered]@{
        worker = $Plan.name; checkout = $Plan.checkout; branch = $Plan.branch; dirty = @($Plan.baseline)
    } | ConvertTo-Json -Depth 3
    $dir = Split-Path -Parent $Plan.path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $fs = [System.IO.File]::Open($Plan.path, 'CreateNew', 'Write', 'None')
    try {
        $buf = [System.Text.Encoding]::UTF8.GetBytes($json)
        $fs.Write($buf, 0, $buf.Length)
    } finally { $fs.Dispose() }
    $true
}

# Cleanup for a worker in the project's own checkout. Remove-WorkerCopy in bin\Teardown.psm1, which
# `muster` Step 8b runs, hands a checkout worker here rather than carrying a second copy of this.
#
# THREE THINGS IN THIS ORDER, and two it never does. Stop the worker, discard its pane, put the
# settings file back. It NEVER deletes the branch and NEVER removes the checkout: there is no
# worktree, the checkout is the King's own working tree, and the branch is where the work lives.
#
# The record is read BEFORE anything is stopped, so a record that cannot be stood behind stops the
# cleanup at the start instead of half way. A worker that does not stop leaves the settings alone:
# it is still running under them.
#
# The baseline beside the record is KEPT, because a cleanup mid-session is followed by a relaunch
# that needs it. -EndSession, at the session's end, removes it too.
function Stop-CheckoutWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$RecordPath,
        # The data root whose index lists the record. Index.psm1's own default unless a caller
        # points it elsewhere, which is what lets a test drive this without the real installation.
        [string]$DataPath = '',
        [switch]$EndSession
    )

    $null = Read-CheckoutSettingsRecord -RecordPath $RecordPath

    $stop = Stop-HerdrAgent -Name $Name
    if (-not $stop.stopped) {
        if ($stop.refused) {
            throw ("Worker $Name was not stopped: its input box holds text, so nothing was sent " +
                   "($($stop.refused)). Its pane and the checkout's settings file were left exactly " +
                   "as they are. The box reads: '$($stop.promptBox)'. Load rally.")
        }
        throw ("Worker $Name did not stop, so its pane and the checkout's settings file were left " +
               "exactly as they are - it is still running under those grants. Nothing else was changed.")
    }
    $paneRemoved = $false
    if ($stop.paneId) { $null = Remove-HerdrPane -PaneId $stop.paneId; $paneRemoved = $true }

    $restored = Restore-CheckoutWorkerSettings -RecordPath $RecordPath

    # The record was indexed when dispatch wrote it, so its line goes with it. A failure here is
    # drift the next digest reports, never a reason to call the cleanup failed. Dispatch indexed the
    # record under the project it resolved, or the root index where it resolved none, and this file
    # is the worker's own - so its line is dropped wherever it is listed, which a removal asks for
    # by name with -All.
    $dataArgs = @{}
    if ($DataPath) { $dataArgs.DataPath = $DataPath }
    $dropped = @($RecordPath)
    $baseline = Get-CheckoutBaselinePath -BriefDirectory (Split-Path -Parent $RecordPath)
    $baselineRemoved = $false
    if ($EndSession -and (Test-Path -LiteralPath $baseline -PathType Leaf)) {
        Remove-Item -LiteralPath $baseline -Force
        $baselineRemoved = $true
        $dropped += $baseline
    }
    foreach ($p in $dropped) {
        try {
            $null = Remove-IndexEntry -Path $p -All @dataArgs
        } catch {
            Write-Warning "The index line for $p could not be dropped ($($_.Exception.Message))."
        }
    }

    [pscustomobject]@{
        stopped         = $true
        paneRemoved     = $paneRemoved
        settings        = $restored.action
        settingsPath    = $restored.settingsPath
        baselineRemoved = $baselineRemoved
    }
}

Export-ModuleMember -Function Set-WorkerWorkspaceSettings, Get-ProjectMcpServers,
                              Get-WorkerSettingsRecordPath,
                              Get-WorkerSettingsState, Grant-ClaudeFolderTrust,
                              Resolve-WorkerClaudeFolderEdit,
                              Get-CheckoutSettingsRecordPath, New-CheckoutSettingsPlan,
                              Set-CheckoutWorkerSettings, Read-CheckoutSettingsRecord,
                              Restore-CheckoutWorkerSettings, Stop-CheckoutWorker,
                              Get-CheckoutBaselinePath, New-CheckoutBaselinePlan, Set-CheckoutBaseline,
                              Get-HandSettingsPath, Get-HandSettingsEnvValue, Set-HandSettingsEnvValue
