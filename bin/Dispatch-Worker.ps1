#Requires -Version 7.0
<#
.SYNOPSIS
  Creates one worker's git worktree, prepares it, and starts a Claude Code agent in it under herdr.
.DESCRIPTION
  The worker id is now CHOSEN, not discovered. `claude --bg --worktree` ignored --session-id and
  minted its own id, so dispatch had to diff `claude agents --json` before and after the spawn and
  hope exactly one background session appeared in the gap. herdr takes the name it is given, so the
  id is simply $Name and the whole before/after diff is gone. crew.json keeps that id verbatim;
  herdr only ever sees `ConvertTo-HerdrAgentName $Name`, which Herdr.psm1 owns.

  kingshand creates the worktree itself now - `claude --bg --worktree` used to. It goes at
  <repo>\.claude\worktrees\<name>, which is exactly where Claude Code put it, because .gitignore
  already covers .claude/worktrees/ and every other script, skill and recorded crew.json row
  already names that location.

  ORDER IS LOAD-BEARING, and each step exists because of a concrete failure:

    1. Get-UsageWindow, before every other check, because it is the one that costs nothing to fail.
       A worker started into the last few percent of a usage window dies mid-run and leaves the
       work half done. It fails OPEN: only a percentage actually read, or a window held at its
       limit, refuses, and a reading that could not be taken warns and dispatches.
    2. Resolve-BaseRef, BEFORE anything is spawned - or, where this dispatch was handed a -Base,
       that value instead, checked earlier still. Either way it refuses rather than inventing a
       ref, and a refusal after a worker exists would leave one running with nothing recorded.
       It is settled before the dispatch file is written, because that file carries it in the
       change classifier's command line.
    3. git worktree add - the isolated checkout the worker will never leave.
    4. Set-WorkerWorkspaceSettings - the two grants that used to be command-line flags. herdr
       cannot pass arguments to claude on Windows at all (it launches through Start-Process against
       a .ps1 and dies with "%1 is not a valid Win32 application"), so --permission-mode and
       --add-dir have to be on disk in the worktree before the agent starts. It also writes the
       grant to edit the worktree's own .claude folder and the approval of the project's own MCP
       servers, both of which ClaudeWorkspace.psm1 owns.
    5. Grant-ClaudeFolderTrust - a fresh worktree is a directory Claude Code has never seen, so it
       stops on the folder-trust dialog with nobody there to answer. `claude --bg --worktree` never
       met this: it inherited the trust of the session that spawned it. A grant that does not land
       - no config, no projects map, a config that cannot be read or written - REFUSES the
       dispatch by name before the spawn, because a worker started into that dialog sits blocked
       where nobody is looking.
    6. Start-HerdrServer, New-HerdrPane, Start-HerdrAgent - the spawn.
    7. Send-HerdrPrompt with NO -Wait. Arming the wait is the caller's job: a dispatch that blocked
       here would hold the Hand for the length of the worker's first turn.
    8. Confirm-HerdrPromptTaken - a bounded wait, seconds rather than a turn, for the box to empty
       and the worker to start. `agent prompt` returns once the text is written, and a paste left
       sitting unsent in the box used to come back as a successful dispatch of a worker that had
       not started. `unsent`, `blocked` and `gone` are refused by their outcome name.
       `not-started` and `unreadable` are not: the worker exists and may still start, so they warn
       and return, and the result's startPrompt key carries the outcome - `taken` on the ordinary
       path - for the caller to record and watch it as usual. Herdr.psm1 owns the one resend it
       allows and why that resend can never submit the brief twice.

  -Base NAMES THE REF FOR ONE TASK, and it exists for a repository whose work integrates on a
  feature branch. Resolve-BaseRef reads a declaration out of `.no-mistakes.yaml`, which is tracked -
  and a tracked file is the wrong place to name a branch that disappears the moment it merges. So a
  repository parallel-integrating on one cannot be dispatched into at all today: every worker is cut
  from the default branch while its work is proposed against the feature branch, and the landing
  gate then measures against a tree the branch was never based on. Passing the ref here keeps that
  declaration out of the repository and inside the one dispatch that needs it.

  It REPLACES the resolver rather than steering it. Passed, Resolve-BaseRef is not called; left off -
  which is the ordinary path and what every caller that names no base gets - Resolve-BaseRef is
  called exactly as it always was, and nothing about that resolution changes. The value is then used
  TWICE, exactly as a resolved one is: as the branch point `git worktree add -b` cuts from, and as
  the base returned for the crew record. Those two being one string is the whole point of accepting
  the parameter at all, because a base naming one tree while the worktree was cut from another is
  the landing gate measuring work nobody in the ticket wrote - which once read an empty diff as
  clean and let a commit carrying an agent co-author trailer through the attribution scan.

  It is VERIFIED BEFORE ANYTHING IS CREATED, on the resolver's own two grounds, and refuses on
  either. A `worktree-*` name is refused on its name alone, whether or not it resolves - the
  question is asked through Resolve-BaseRef.ps1's own Test-WorkerBranch, because going around the
  resolver must not go around its guard. A ref `git rev-parse --verify` cannot confirm is refused
  for the reason the resolver throws rather than returning one: `git log` and `git diff` against a
  ref that does not exist write nothing to stdout, so the evidence comes back empty and empty reads
  as clean.

  A dispatch that survives both of those still WARNS, every time and unconditionally. Skipping the
  resolver skips the one thing that says out loud when the branch point and the pull request target
  have come apart, so the dispatch most likely to have them apart would otherwise be the quietest.
  The warning claims nothing about what the repository declares and reads no `.no-mistakes.yaml` to
  find out - the target is decided from `pr.base_branch` on the default branch, or that default
  branch itself, neither of which is the named ref unless somebody has already pointed it there.

  The brief is passed BY PATH, never by value. That began as a defence against Start-Process
  flattening -ArgumentList (a 1,733-character brief arrived as its 57-character first line), and it
  outlives the defect: a brief on disk is what the worker can re-read mid-task and what survives a
  restart, and the settings written in step 3 grant read access to the brief's directory, which
  lives outside the repo.

  -ReadPath carries the files the brief's `Read first` section names, and it does it by COPYING
  each one into <briefdir>\read-first\ rather than by granting where it lives. Those files sit
  beside the brief's directory rather than inside it - a settled spec at data\<name>.md is a
  sibling of data\<id>\ - and a brief naming a file the worker cannot open delivers nothing, which
  is the original failure with one extra hop.

  Granting the containing directory was the obvious answer and it is wrong. The canonical settled
  file is data\<name>.md, whose containing directory IS the kingshand data root, so that grant
  hands the worker every other worker's brief and report, king.md, learnings.md, backlog.md and
  projects.md - and hands them writable, because these settings also set bypassPermissions. Copying
  keeps additionalDirectories at exactly one entry, the brief's own directory, on every dispatch
  and whatever the brief names.

  The copy is a snapshot taken at dispatch, which is the same thing the brief itself is. A worker
  re-reading it mid-task sees what it was given, not what has changed underneath it since. It is
  derived from a file the index already lists at its own path, so Get-IndexableFiles excludes
  read-first\ and the drift count does not grow by one per dispatch forever.

  UP TO FOUR FILES ARE STAGED WITHOUT ANYONE PASSING THEM, keyed off the project this dispatch
  already resolves from the registry: data\done-<project>.md, the standing criteria,
  data\rules-<project>.md, the standing rules - conventions, vocabulary, exclusions, branch naming,
  where a login is kept - and data\checks-<project>.psd1, the checks each tier of change runs,
  which the change classifier below reads. Each is staged when it exists, and its absence is an
  ordinary state.

  THE FOURTH IS THE FAMILY'S, and it is there because a set of repositories that share conventions
  should not have to repeat them once per repository. Where the project's registry entry carries a
  `+family:<name>` token, data\families\<name>.md is staged on exactly the same terms as the two
  above and named by a line of the same shape, under the leaf family-<name>.md. A family declared
  with no file yet is an ordinary state like any other absent one, because a family is named before
  its shared rules are written. Passing that file in -ReadPath as well is REFUSED, because the
  staged leaf is not the source's own: the two copies would both be made, only one of them would be
  refreshed on the next dispatch, and nothing prunes the other.

  THE PROJECT'S OWN FILE WINS where the two rules files disagree, and the family's composed line
  says so, because that line is the one place a worker holding both will read it and a worker left
  to work out which source wins picks wrong half the time. The family's line is written last, so
  the order in the dispatch file matches the precedence.

  Automatic because delivery by memory has already failed: a settled brand spec sat in data\ naming
  itself the input to the website brief while the site shipped without its logo, favicon, tagline or
  palette, because no brief named the file. A per-project file the Hand has to remember to pass is
  that failure with a shorter fuse - it applies to EVERY task in the project, so forgetting it once
  is forgetting it for whichever task happened to be dispatched that day.

  Staging alone would not be enough: a file copied beside the brief that nothing tells the worker to
  read reaches it not at all, which is the original failure with an extra step. So this script also
  writes one `Read first` line per file it staged itself - a file the Hand passed to -ReadPath is
  one the Hand already named - under a lead-in saying those files came from dispatch and not by hand.

  THOSE LINES GO INTO THE DISPATCH FILE, AND THIS SCRIPT NEVER EDITS THE BRIEF. The dispatch file is
  <brief stem>.dispatch.md beside the brief, and the worker's start prompt names it beside the
  brief. An earlier version inserted the lines into the brief itself, and the brief
  is the file the Hand has just written: the harness hands a changed file the Hand has open back to
  the Hand, so every dispatch re-injected the whole brief into the Hand's own context, where it was
  paid for again on every call until a compaction - measured at 249 echoes of 95 briefs, up to nine
  for one brief. The worker gets every line it got before; only where they are written moved.

  The dispatch file is composed in full on every dispatch, so a re-dispatch writes exactly what it
  knows and nothing an earlier dispatch left behind. It is this script's own file: its first line is
  a heading this script composes, and a file at that path not opening with it is refused by name
  rather than overwritten. Every dispatch writes one, because every dispatch has at least the
  background-process wait and the change classifier below to name, and it is never indexed: it is derived from the brief
  beside it and from files the index already lists, so Get-IndexableFiles excludes it as it
  excludes the read-first\ copies.

  EVERY WORKER IS HANDED THE BACKGROUND-PROCESS WAIT, bin\Wait-BackgroundProcess.ps1, copied to
  read-first\ and named in the dispatch file under its own heading, whatever the project. A worker
  that starts a dev server in the background and waits on it by eye misses the line saying it is up
  or the crash that killed it, and a worker in another repository can reach nothing of kingshand's
  but the brief's own directory - so the copy is what it runs. `muster`'s brief template owns when it
  must be used. A -ReadPath with the same file name is refused, because the two would land on one
  leaf.

  EVERY WORKER IS HANDED THE CHANGE CLASSIFIER TOO, bin\Get-ChangeTier.ps1, on exactly the same
  terms, and the dispatch file names it under `## Sizing your checks` with the one command line the
  worker runs: this dispatch's base, and the copy of data\checks-<project>.psd1 where one was
  staged. `muster`'s brief template owns when it runs and what the worker does with its answer
  [rule:muster/change-sized-checks].

  AND EVERY WORKER IS HANDED THE COLD-REVIEW WAIT, bin\Wait-ColdReview.ps1, on the same terms
  again, named under `## Cold review` with its two command lines: the request, made once the
  change is committed, and the wait, run before the review gate, a push or a pull request. Both
  carry this brief's own directory, which is where the request is recorded and the result is
  handed back. `muster` owns when a worker runs them [rule:muster/cold-review], and only a brief
  with a `## Cold review` section of its own asks for either.

  The reverse also holds. A standing file the King has REMOVED must stop reaching the worker, so
  where this script's own composed line for that file was in its earlier dispatch file, the copy in
  read-first\ is deleted along with the line. Never a copy the Hand passed, whose line the Hand
  wrote - the comment at that code owns the two conditions that make the removal safe. A project
  taken out of a family is the same retirement reached the other way, and it is handled at its own
  code, because with the token gone there is no family name left to compose the old line from.

  NONE OF THEM counts towards the index gate below, for the reason the gate's own comment gives: a
  path that arrives on every dispatch is no evidence that the index was consulted for THIS task.
  That holds hardest for the family's file, which arrives on every brief for every project in the
  family - a gate a whole family could never fail is a gate that has stopped working.

  A standing file that exists and cannot be opened is refused by name. Reading it as absent would
  be the worst outcome available - the worker would ship without standing rules nobody could see had
  gone missing, which is the failure this whole mechanism exists to close.

  Nothing here reads what is INSIDE any of them. They are reference material handed to a worker
  whole, so the only question this script asks is whether the file is there.

  The paths arrive STRUCTURALLY, in -ReadPath, and nothing here reads them back out of the brief's
  prose. An earlier version did: it parsed the `Read first` section for file paths and compared
  that set against -ReadPath in both directions. The intent was right and the mechanism has no last
  bug. It cost six consecutive review rounds - refuse paths outside the grant, read every path
  form, read whole paths, tighten the parsing, refuse spaced names, refuse spaced mentions - each
  one closing a real hole and exposing the next, because a path written in prose can be absolute or
  relative, forward or back slashed, quoted or bare, contain spaces, sit inside a sentence, or wrap
  across a line. Two of those rounds had already refused correct briefs over paths nobody wrote.

  The Hand writes the brief AND calls this script, so it is holding the list at the moment it
  dispatches. Passing that list is the whole fix, and there is nothing left to infer. The prose
  section stays as what the WORKER reads and acts on, and exactly two things below read it
  mechanically: that its heading is there, and that one line states the index was checked. Neither
  turns prose into a file name. Do not reintroduce a parser here.

  What survives is the one check that never needed a path: the section must EXIST. A brief with no
  `## Read first` heading names no settled file at all - the original failure verbatim rather than
  a variant of it, since a brief with nothing to read says so in one line while a brief missing the
  slot says nothing, and only the first is a decision somebody made. It is a regex against a
  heading, and refusing here costs one line in a brief that has not been dispatched yet.

  Fenced code is quoted text, so it is skipped while looking for that heading. A brief for a task
  on muster's own template quotes that template, fence and all, and the quoted `## Read first`
  heading satisfied the check for a brief that had no section of its own.

  The section being PRESENT is not the same as the index having been read, and the second refusal
  closes that gap. When anything at all is indexed for this dispatch, it is refused unless one of two
  deliberate acts is on record: at least one -ReadPath was passed, or the section states in one line
  that the index was checked and nothing in it applies. An index of pointers nobody is obliged to
  follow is the settled-spec failure at a larger scale and worse, because it looks solved. Neither
  way past is an absence: an empty section, or a heading with nothing under it, still refuses.

  UP TO SIX PATHS do not count towards it, and all for one reason: each arrives by rote rather than
  because this task touches it. THE STANDING FILES THIS PROJECT CARRIES are data\done-<project>.md,
  data\rules-<project>.md and data\checks-<project>.psd1 for the project this dispatch resolved to,
  plus data\families\<name>.md where its entry declares a family. All arrive on every brief for a project that has them - the
  criteria file because muster hands it over, and any of them because this script stages it whether
  or not anyone did. The other two are .claude\skills\witness\SKILL.md and
  bin\BrowserVerify.psm1, the browser procedure and the module it imports, which muster hands over on
  every brief carrying a `## Browser checks` section - a worker reaches its own worktree and the
  brief's directory and nowhere else, and it cannot load a skill from this repository at all, so both
  travel as copies. Those two discounts apply ONLY to a brief carrying that section, which is the one
  place the files are passed by rote: a kingshand task to change the procedure itself passes it
  because it is the subject, carries no browser checks, and engages the gate like any other chosen
  file. Counting a path that arrives by rote would make this refusal unreachable from the moment the
  first criteria file is written, and the premise of the whole check is that a -ReadPath is evidence
  the Hand went through the index for THIS task. Every other path counts, including another file
  sitting beside them in data\. When the discounted paths are the only ones the brief passed, the
  refusal says which it discounted and why - a message denying what the reader can see it just
  did is one nobody can act on - and it recommends muster's longer stated line rather than the short
  one, because the short one would tell the worker there is nothing beyond the brief in the same
  breath as the section hands it those copies.

  EVERY index that could cover the dispatch counts, and the root one counts first. data\index.md is
  where the settled files this gate exists to protect actually land - chronicle, annex and survey all
  write data\<topic>.md with no project - while data\index\<project>.md holds little beyond briefs
  and reports. A gate that consulted the project index alone therefore never fired at all on a real
  installation: the inert version of the very failure it was written for. The root index is not
  project-scoped, so it gates a repo the registry has never heard of exactly as it gates a registered
  one, and only the project index needs the project resolved at all.

  The project is resolved from the REGISTRY by repo path, never from a parameter. A parameter can be
  left off, and a gate that is skipped by forgetting one is the forgetting it exists to stop. An
  unregistered repo resolves to no project and so has no project index - posture is read there, never
  inferred, and hard rule 2 already forbids dispatching into one. A registry that is there and
  cannot be read, or one entry whose path is unusable, WARNS and carries on rather than switching the
  gate off in silence: one hand-edited `path:` line used to disable it for every project at once,
  with no signal at all. A registry that does not exist yet says nothing, because a fresh
  installation has registered nothing and a warning on every dispatch teaches the reader to skip the
  next one. A data root where nothing is indexed anywhere is the only case that leaves a dispatch
  untouched, and it is the only case where "no index to check" is actually true.

  That check parses nothing about paths either. It counts -ReadPath entries, which arrived
  structurally, asks Index.psm1 what each index lists, and looks at the section's own lines for one
  stated sentence. Nothing in it turns prose into a file name.

  A brief carrying a `## Browser checks` section is refused unless it passes BOTH the browser
  procedure and the module, because that section points the worker at copies under read-first and
  those copies exist only where -ReadPath put them. Forget either and the worker follows its brief
  to a file that is not there, then drives a browser with none of the rules the section carries.
  Prose said so first and prose is not a mechanism; this is the same principle as the rest of the
  gate, that a check a forgotten argument switches off is not a check.

  Everything else refused here is about a path that is known exactly, with nothing being read out of
  anything: a -ReadPath that is not on disk, a directory where a file was meant, a -ReadPath naming
  the family's own file this script attaches itself, two entries whose file names would collide in
  the staging directory - the background-process wait's, the change classifier's and the cold-review
  wait's own leaves included - a standing file that is there and cannot be opened, any of those three
  scripts missing from this installation, the Paths.psm1 a staged BrowserVerify.psm1 imports missing
  from beside its source or colliding with another file of that name, and a
  dispatch file that is somebody else's or cannot be written to.

  WHEREVER BrowserVerify.psm1 IS STAGED, the Paths.psm1 beside its source is staged with it,
  because the module imports it from its own directory and a copy alone would not load. No line
  in the dispatch file names it: it is there for the import, not to be read.

  The usage refusal is the one exception to that shape, and it is about a number rather than a path.
  bin\Usage.psm1 owns where the number comes from and what its three answers mean; the only thing
  decided here is the threshold, that a reading which could not be taken never blocks a dispatch,
  and that a window held at its limit is the one exception to that.

  The two -Base refusals belong to no part of this gate and are not counted among the paths above.
  They are about the ref this dispatch was handed rather than a file it was told to stage, and the
  -Base section near the top of this header owns both of them.

  -InCheckout RUNS THE WORKER IN THE PROJECT'S OWN CHECKOUT, with no worktree, on the branch -Branch
  names. It is the `fief` skill's warm worker: one worker making a run of small fixes on one branch,
  where the King may be watching that checkout from a dev server and a worktree per fix would cost
  more than the fix. Left off - every ordinary dispatch - nothing below applies and the worktree path
  is exactly what it was.

  It CREATES OR SWITCHES NO BRANCH and cuts no worktree. Steps 3 to 5 of the order above become one:
  folder trust is granted for the checkout itself, first, and then the checkout's own
  .claude\settings.local.json is edited rather than written. Before anything is created it
  refuses four ways, each by name: a -Branch with no -InCheckout, an -InCheckout with no -Branch,
  a path that is not the top of a git checkout, and a checkout that is not already on the named
  branch - a detached HEAD included.
  Two more come from ClaudeWorkspace.psm1's plan, which owns them: a settings file that is there and
  cannot be read as a JSON object, and a record left by an earlier checkout worker nobody cleaned up.

  The permission file is the part that went wrong by hand, so ClaudeWorkspace.psm1 owns all of it:
  the backup, whether a file existed, keeping the existing allow list, never building from a failed
  read, and putting it back. Its record sits beside the brief, is indexed as it is written, and is
  what Stop-CheckoutWorker reads at cleanup - that function, not a prose copy, is the teardown.

  The dispatch file gets a fixed section, `## Working in the checkout, not a worktree`: not in a
  worktree, the branch to stay on, the commands never to run, commit and push only on a prompt, and
  git's own listing of what was already uncommitted and stashed, quoted line for line as not the
  worker's. A re-dispatch composes it afresh, because the tree may have moved.
  The first dispatch keeps git's listing as a baseline beside the brief, never in the checkout, so a
  relaunch of the same worker on the same branch quotes only the baseline's files as not its own
  and lists everything else uncommitted as the session's own earlier fixes. A baseline left by a
  different first dispatch, or one that cannot be read, is refused with nothing created.

  The base is resolved exactly as for a worktree, and it is what the landing gate measures the whole
  session branch against.
.EXAMPLE
  $r = .\Dispatch-Worker.ps1 -RepoPath C:\repos\foo -Name T-1001 -BriefPath $env:KINGSHAND_HOME\data\T-1001\brief.md
  $r.id, $r.worktree, $r.branch
.EXAMPLE
  # The brief's Read first section names $env:KINGSHAND_HOME\data\T-1001\read-first\emgee-brand.md,
  # which is where this call puts it.
  $r = .\Dispatch-Worker.ps1 -RepoPath C:\repos\foo -Name T-1001 `
         -BriefPath $env:KINGSHAND_HOME\data\T-1001\brief.md `
         -ReadPath $env:KINGSHAND_HOME\data\emgee-brand.md
.EXAMPLE
  # A repository integrating on a feature branch for the length of one epic. Nothing is declared in
  # a tracked file, because that declaration would be wrong the moment the branch merges.
  $r = .\Dispatch-Worker.ps1 -RepoPath C:\repos\foo -Name T-1003 `
         -BriefPath $env:KINGSHAND_HOME\data\T-1003\brief.md -Base origin/epic-checkout
.EXAMPLE
  # A session's warm worker, in the checkout the King already has on feature-x.
  $r = .\Dispatch-Worker.ps1 -RepoPath C:\repos\acme-api -Name acme-api-session `
         -BriefPath $env:KINGSHAND_HOME\data\acme-api-session\brief.md -InCheckout -Branch feature-x
  $r.checkout, $r.settingsRecord
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepoPath,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$BriefPath,
    [string[]]$ReadPath = @(),
    # The ref this worker branches from and the landing gate diffs against, for this task alone.
    # EMPTY IS THE ORDINARY CASE and the default every caller takes unless it has a reason not to:
    # the base is resolved from the repository instead, exactly as it was before this parameter
    # existed. The header owns why it is here, and what it refuses before anything is created.
    [string]$Base = '',
    [int]$TimeoutSeconds = 90,
    # How long the start prompt is given to be taken. Left off - what every caller does - and
    # Confirm-HerdrPromptTaken's own default applies, so the ordinary path is the one tested there;
    # a test passes a short one so a prompt that is never taken does not cost the full wait.
    [int]$PromptConfirmSeconds = 0,
    # How much of the usage window may be spent before a new dispatch is refused. Every caller
    # takes this default - muster passes it never - so the branch it guards is the ordinary path
    # rather than one only an override reaches.
    [int]$UsageThresholdPercent = 90,
    # The data root the index gate reads: this installation's data\ unless a caller points it
    # elsewhere. Index.psm1 and Projects.psm1 both take the same seam for the same reason - a check
    # that can only ever be exercised against the real installation is a check no test can drive.
    # Resolved in the body rather than here: a parameter default is evaluated before the script's
    # own Import-Module lines run, so Get-DefaultIndexDataPath is not loaded yet at this point.
    [string]$DataPath = '',
    # Run the worker in the project's OWN checkout, on the branch -Branch names, with no worktree.
    # OFF IS THE ORDINARY CASE and every dispatch that does not pass it is exactly the worktree
    # dispatch above; the `fief` skill is the caller that passes it. The header owns what it
    # refuses and what it writes.
    [switch]$InCheckout,
    # The branch the checkout must already be on. Required with -InCheckout and refused without
    # it, so its empty default is reached only by an ordinary dispatch, which never reads it.
    [string]$Branch = ''
)

$ErrorActionPreference = 'Stop'

# Every git call below is checked on $LASTEXITCODE and reported with git's own output. Left mapped
# onto $ErrorActionPreference, the first probe for a branch that does not exist would terminate the
# whole dispatch with "Program git.exe ended with non-zero exit code: 1" and say nothing useful.
$PSNativeCommandUseErrorActionPreference = $false

if (-not (Test-Path $RepoPath))  { throw "Repo path not found: $RepoPath" }
if (-not (Test-Path $BriefPath)) { throw "Brief not found: $BriefPath" }

Import-Module (Join-Path $PSScriptRoot 'Herdr.psm1') -Force
# Index BEFORE Projects and ClaudeWorkspace, and all before anything reads them. Both import
# Index.psm1 as a nested module without -Force, so forcing Index afterwards would remove the copy
# they are already holding - the failure Test-CrewPrereqs hit, recorded in `statute`'s style rules.
Import-Module (Join-Path $PSScriptRoot 'Index.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Projects.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeWorkspace.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Usage.psm1') -Force
# LAST and without -Force: every module above already loaded Paths as a nested module, so this only
# brings its path helpers into this script's scope. Forcing it would remove the copy they hold.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')

# Dot-sourced up here rather than at the call site far below, because the two functions it defines
# are wanted at different moments: Test-WorkerBranch by the -Base check a few lines down, which has
# to refuse before anything at all is created, and Resolve-BaseRef only much later, where the base
# is actually settled. Dot-sourcing defines those two names and does nothing else - no git call, no
# state - so moving it up costs nothing and the resolution itself has not moved.
. (Join-Path $PSScriptRoot 'Resolve-BaseRef.ps1')

# Checked here rather than at the first herdr call: without it nothing below can work, and finding
# that out after a worktree and a branch exist leaves debris to clean up.
if (-not (Get-HerdrCommandPath)) { throw (Get-HerdrCommandHint) }

# THE USAGE WINDOW, FIRST OF EVERY CHECK, because it is the one that costs nothing to fail. Nothing
# has been created at this point - no worktree, no branch, no staged copy, no agent - so a refusal
# here is genuinely free, and a worker started into the last few percent of a window dies mid-run
# and leaves work half done.
#
# IT FAILS OPEN, DELIBERATELY. A reading that could not be taken is a warning and a dispatch, never
# a block. The prompt-box guards already made this call for an unreadable screen and the reasoning
# transfers unchanged: a blind guard that blocks everything costs more than one that lets work
# through and says it could not see. So a probe that could not answer - no Claude Code, a timeout,
# output that would not parse - dispatches.
#
# A HELD WINDOW STILL REFUSES. A window already read at or past 90 percent is held by Usage.psm1
# without being read again until it resets, so its reading is `unknown` with the earlier number
# carried alongside as a floor. Consumption never falls inside a window, so that floor is a true
# lower bound, and nothing here treats it as the answer: the message says plainly that it is held.
#
# A settled "nothing here reports this" says nothing at all. That is a stable fact about the
# machine rather than something wrong with it, and a warning on every dispatch for a state nobody
# can act on teaches the reader to skip the next one. The probe never gives that answer today, so
# this is the reader's contract being honoured rather than a case that arises.
$usage = Get-UsageWindow
$measured = if ($usage.status -eq 'has-usage') { ConvertTo-UsageNumber $usage.percent } else { $null }
$floor    = ConvertTo-UsageNumber $usage.floorPercent

if ($null -ne $measured -and $measured -ge $UsageThresholdPercent) {
    throw ("The usage window is $([int][Math]::Round($measured)) percent spent and new work is " +
           "refused from $UsageThresholdPercent percent, so worker $Name was not dispatched. " +
           "$($usage.detail) Wait for the window to reset, or dispatch with a higher " +
           "-UsageThresholdPercent if this one has to go out now. Nothing was created.")
}
# A HELD WINDOW REFUSES WHATEVER THE THRESHOLD. Usage.psm1 stops reading a window once it reaches
# 90 percent, so a held floor of 91 never climbs past a -UsageThresholdPercent of 95 or 99, and a
# dispatch compared against it would go out into a window that may already be spent. The figure is
# rounded DOWN in the message because it is a lower bound and "at least" has to stay true.
if ("$($usage.signal)" -eq 'held-at-limit' -and $null -ne $floor) {
    throw ("The usage window is held from 90 percent until its reset, at least " +
           "$([int][Math]::Floor($floor)) percent spent, and nothing reads it again before then, " +
           "so worker $Name was not dispatched whatever -UsageThresholdPercent says." +
           "$(Format-UsageResetTime -IsoTime "$($usage.resetsAt)") Nothing was created.")
}
if ($usage.status -eq 'unknown') {
    Write-Warning ("This dispatch went ahead without a current usage reading, because it could " +
                   "give no figure at all. " +
                   "$($usage.detail) Failing open is deliberate - a reading nobody can take must " +
                   "not make kingshand undispatchable - but nothing here will now stop a worker " +
                   "being started into a window that is nearly spent.")
}

$RepoPath  = (Resolve-Path $RepoPath).Path
$BriefPath = (Resolve-Path $BriefPath).Path
$briefDir  = Split-Path $BriefPath -Parent
if (-not $DataPath.Trim()) { $DataPath = Get-DefaultIndexDataPath }

# THE BASE THIS DISPATCH WAS HANDED, checked here and used far below. Checked HERE because a bad
# value has to cost the caller the message and nothing else: no worktree, no branch, no staged
# read-first copy, no pane. That is the discipline every other refusal in this script keeps, and it
# is the reason the resolver is called before the spawn too.
#
# Both grounds are the resolver's, not a second opinion. The worker-branch question goes through
# Resolve-BaseRef.ps1's own Test-WorkerBranch rather than a pattern repeated here, so a base that
# skips the resolver does not skip the resolver's guard with it.
#
# With no -Base this whole block does nothing and the base is resolved below exactly as it always
# was, which is what every dispatch that names no base gets.
$baseOverride = $Base.Trim()
if ($baseOverride) {
    if (Test-WorkerBranch $baseOverride) {
        throw ("-Base names $baseOverride, which sits in kingshand's worker branch namespace, and " +
               "a worktree-* ref is never a base - a branch there would belong to another worker, " +
               "so basing on it would measure this worker's diff and attribution scan against " +
               "unlanded work instead of against the branch this task integrates into. It is " +
               "refused on its name alone, whether or not it resolves here, so neither fetching " +
               "nor creating it changes anything: name a base outside that namespace, or leave " +
               "-Base off and let the repository decide. Nothing was created.")
    }
    # A probe, like every other git call in this script: the exit code is the answer rather than a
    # failure, and it is cleared afterwards so a later check cannot read this one's leftover.
    $null = & git -C $RepoPath rev-parse --verify --quiet "$baseOverride^{commit}" 2>$null
    $baseConfirmed = $LASTEXITCODE -eq 0
    $global:LASTEXITCODE = 0
    if (-not $baseConfirmed) {
        throw ("-Base names $baseOverride and git cannot resolve it in $RepoPath, so the worktree " +
               "would be cut from nothing and the landing gate would diff against a ref that does " +
               "not exist. That failure is silent rather than loud - git log and git diff against " +
               "a missing ref write their error to stderr and nothing at all to stdout, so an " +
               "empty diff and an empty attribution scan read as clean. Fetch the branch, or name " +
               "a ref this repository already has. Nothing was created.")
    }
}

# THE CHECKOUT THIS DISPATCH WAS TOLD TO WORK IN, checked here for the same reason as -Base: a bad
# value must cost the caller the message and nothing else. With no -InCheckout this block does
# nothing at all, and the worktree path below is exactly what it always was.
#
# Nothing here creates or switches a branch. The checkout must ALREADY be on the branch the King
# named, because the warm worker's commits go wherever HEAD points - a checkout left on the wrong
# branch would put a run of fixes on top of somebody else's work.
$checkoutPlan   = $null
$checkoutRecord = ''
if ($Branch.Trim() -and -not $InCheckout) {
    throw ("-Branch names $($Branch.Trim()) but -InCheckout was not passed. A worktree dispatch " +
           "always cuts its own worktree-<name> branch, so -Branch would be ignored silently. " +
           "Pass -InCheckout as well, or leave -Branch off. Nothing was created.")
}
if ($InCheckout) {
    $Branch = $Branch.Trim()
    if (-not $Branch) {
        throw ("-InCheckout needs -Branch: the branch the checkout is already on and the worker " +
               "must stay on. Nothing was created.")
    }
    $topLevel = (& git -C $RepoPath rev-parse --show-toplevel 2>$null | Out-String).Trim()
    $topOk = $LASTEXITCODE -eq 0
    $global:LASTEXITCODE = 0
    $sameRoot = $false
    if ($topOk -and $topLevel) {
        $sameRoot = Test-SamePath $topLevel $RepoPath
    }
    if (-not $sameRoot) {
        throw ("-InCheckout needs the top of a git checkout and $RepoPath is not one, so the " +
               "worker's settings would land in the wrong .claude directory. Pass the checkout's " +
               "own root. Nothing was created.")
    }
    # Asked of git, never read out of .git\HEAD: symbolic-ref answers with the branch name, or
    # fails on a detached HEAD, and that failure is its own refusal rather than a branch name.
    $current = (& git -C $RepoPath symbolic-ref --quiet --short HEAD 2>$null | Out-String).Trim()
    $onBranch = $LASTEXITCODE -eq 0 -and $current
    $global:LASTEXITCODE = 0
    if (-not $onBranch) {
        throw ("$RepoPath is not on any branch (HEAD is detached), and this dispatch was told to " +
               "work on $Branch. Nothing here switches branches - check out $Branch yourself " +
               "first. Nothing was created.")
    }
    if ($current -cne $Branch) {
        throw ("$RepoPath is on $current, and this dispatch was told to work on $Branch. Nothing " +
               "here switches branches, because the checkout is the King's and what it is on is " +
               "his to decide - check out $Branch first, or dispatch naming $current. " +
               "Nothing was created.")
    }
    # The permission file, planned and not yet written: a settings file that cannot be read, or a
    # record left by a worker nobody cleaned up, is refused here with nothing created.
    $checkoutRecord = Get-CheckoutSettingsRecordPath -BriefDirectory $briefDir
    $checkoutPlan   = New-CheckoutSettingsPlan -CheckoutPath $RepoPath -RecordPath $checkoutRecord `
                          -AdditionalDirectories @($briefDir)

    # What is uncommitted now, split against the baseline the session's first dispatch took: a
    # baseline left by a different first dispatch, or one that cannot be read, is refused here.
    $dirty = @((& git -C $RepoPath status --porcelain 2>$null) | Where-Object { $_ })
    $global:LASTEXITCODE = 0
    $baselinePlan = New-CheckoutBaselinePlan -BriefDirectory $briefDir -Name $Name `
                        -CheckoutPath $RepoPath -Branch $Branch -Dirty $dirty

    # The base, resolved HERE for a checkout rather than just before the spawn, because one answer
    # the resolver can give is wrong only in this mode and has to be refused with nothing created.
    # Where the repository records neither a declared integration branch nor origin/HEAD, the
    # resolver falls back to the branch the checkout is on, or its origin/ copy - which for a
    # worktree is the default branch, and for a checkout is the session branch itself. A landing
    # diff of that branch against itself, or against what of it is already pushed, is empty or
    # partial, and empty reads as clean.
    $checkoutBase = if ($baseOverride) { $baseOverride } else { Resolve-BaseRef -RepoPath $RepoPath }
    if ($checkoutBase -ceq $Branch -or $checkoutBase -ceq "origin/$Branch") {
        throw ("The base for this checkout resolved to $checkoutBase, which is the session branch " +
               "$Branch itself, so the landing diff would measure the branch against itself and " +
               "read as clean. This repository records no integration branch or origin/HEAD for " +
               "the resolver to use instead. Name the branch the work will be proposed against " +
               "with -Base. Nothing was created.")
    }
}

# The data root, rooted ONCE by Index.psm1's own rule, so this script and the indexes it reads below
# agree about where data\ is. [IO.Path]::GetFullPath would not be that rule: it resolves against the
# process working directory, which Set-Location does not move, so a relative -DataPath could put the
# project's own files somewhere the index never looked.
#
# Unguarded on purpose, and it decides where the standing files are looked for as well as what
# the index gate discounts. A root this cannot resolve has to stop the dispatch rather than fall
# through to an empty answer that quietly attaches nothing and discounts nothing. Nothing is created
# at this point, so throwing here costs the caller only the message.
$dataRoot = Resolve-IndexDataPath -DataPath $DataPath

# The project is resolved from the registry by repo path. Nothing is inferred from the path itself
# and no -Project parameter is taken: a parameter can be omitted, and a gate or an attachment that a
# forgotten argument switches off is not one. An unregistered repo therefore resolves to no project,
# has no project index, no declared family and gets no standing file at all - but the root index is
# not project-scoped and gates it all the same.
#
# The try covers the REGISTRY READ and nothing else, which is the only thing the catch below can
# honestly claim to be a state rather than a fault. It used to wrap the whole loop, so one
# hand-edited `path: ` line with no value - which parses, is truthy, and throws from GetFullPath -
# abandoned resolution for every project at once and turned the gate off in silence.
#
# A registry that is not there at all is silent, and only that one: a fresh installation has
# registered nothing yet, and a warning on every dispatch until the first /annex is noise that
# teaches a reader to skip the next one. A registry that EXISTS and cannot be read is different -
# something is wrong with a file somebody wrote - so that one says so.
$project      = ''
$registered   = @()
$registryPath = Join-Path $DataPath 'projects.md'
if (Test-Path -LiteralPath $registryPath -PathType Leaf) {
    try {
        # Assigned, never wrapped in @() - statute's collection-return rule.
        $registered = Get-AllProjects -RegistryPath $registryPath -WarningAction SilentlyContinue
    } catch {
        Write-Warning ("The project registry at $registryPath could not be read " +
                       "($($_.Exception.Message)), so no project index can be checked for this " +
                       "dispatch and no standing file can be attached. The root index still gates it.")
        $registered = @()
    }
}

$target = ConvertTo-NormalPath $RepoPath
$family = ''
foreach ($entry in $registered) {
    if (-not $entry.path -or -not $entry.indexable) { continue }
    # Guarded per entry, so one unusable path costs that entry and not the whole resolution.
    $entryPath = ''
    # A blank path is refused by name rather than left to GetFullPath: Windows throws on one, but on
    # macOS and Linux it resolves quietly to a file called " " in the working directory.
    try {
        if ([string]::IsNullOrWhiteSpace($entry.path)) { throw 'the path is blank' }
        $entryPath = ConvertTo-NormalPath $entry.path
    }
    catch {
        Write-Warning ("Project $($entry.name) records a 'path:' line that is not a usable path " +
                       "($($_.Exception.Message)); skipping it while resolving this dispatch.")
        continue
    }
    if (Test-SamePath $entryPath $target) {
        $project = $entry.name
        # Empty where this project declares no family, which is the ordinary state and is what
        # Projects.psm1 reports rather than a word - so nothing below can compose it into a file
        # name and go looking for it. That module's header owns the choice.
        $family  = $entry.family
        break
    }
}

# The FAMILY's file, composed in ONE place because the same text has to be produced twice and the
# two must never drift: once for the family this project declares now, and once for a family it has
# since been taken OUT of, where the only way to find the line an earlier dispatch wrote is to
# compose exactly what was written. Everything it needs is the family name and the project name, so
# the retired case can be driven from a staged copy's own file name with nothing read out of prose.
#
# The PRECEDENCE SENTENCE is here rather than anywhere else because this is the one place a worker
# holding both files will actually read it, and it is UNCONDITIONAL - it does not vary with whether
# the project's own rules file happens to exist. A line whose wording depended on another file being
# there would be composed differently on the dispatch that retires it, so the line an earlier
# dispatch wrote could never be recognised again and the copy it named would never be deleted.
#
# The wording ASSERTS a shared origin - "shared by every project in the <family> family" - and that
# is true BY CONSTRUCTION, not by anything checking it: a family's file lives in data\families\ and
# a project's own rules file lives in data\, so no family name can ever aim this at some project's
# private conventions. A change that moves family files back beside project files makes the claim
# checkable again rather than structural, and has to reword this line or guard the collision itself.
function New-FamilyEntry {
    param([Parameter(Mandatory)][string]$Family)
    @{
        path = Join-Path $dataRoot 'families' "$Family.md"
        what = ("the standing rules shared by every project in the $Family family - conventions, " +
                "vocabulary, exclusions, branch naming, environment facts")
        how  = ('Read it in full before you start. It is reference to consult, not a list to ' +
                'answer, so never self-report against its lines. Where it and this project''s own ' +
                "rules-$project.md disagree, rules-$project.md wins - the project's own file is " +
                'the more specific of the two.')
        kind = 'family'
    }
}

# The files this dispatch attaches by itself, composed by name from the project the registry just
# resolved and from the family that project declares. Only a name the index can turn into a file
# name ever reaches this - the loop above skips an entry whose name is not indexable, and
# Projects.psm1 drops a `+family:` token whose name is not either - so every name is letters,
# digits, '.', '_' and '-' and can hold no separator and no traversal. That is the whole constraint
# keeping these paths inside the data root and off any other file.
#
# The KEY is the leaf the copy is staged under, which is not the leaf of the source for a family:
# data\families\<name>.md is staged as family-<name>.md. The prefix says what the copy is once it is
# sitting beside the project's own files in one flat directory, and it cannot collide with
# done-<project>.md or rules-<project>.md by shape - which is why no name here has to be checked
# against any other.
#
# `kind` says which of the two things a file is, and it is read only by the refusal below of a
# -ReadPath naming the family's own file, which this script attaches itself. Everything else
# here treats all four identically, which is the point: staged the same way, named the same way,
# discounted the same way, retired the same way.
$standing = [ordered]@{}
if ($project) {
    $standing["done-$project.md"]  = @{
        path = Join-Path $dataRoot "done-$project.md"
        what = "the standing definition of done for $project"
        # Says only what is true from HERE. muster usually pastes these lines into the brief as well
        # and writes its own line saying so, but this script never reads the brief's body, so a claim
        # about what the body contains is one it cannot stand behind - and it would be wrong in
        # exactly the case this attachment is the backstop for, where nobody pasted anything.
        how  = 'Read it in full. It is this project''s standing definition of done, and you work its lines one by one.'
        kind = 'project'
    }
    $standing["rules-$project.md"] = @{
        path = Join-Path $dataRoot "rules-$project.md"
        what = ("the standing rules for $project - conventions, vocabulary, exclusions, branch " +
                "naming, environment facts")
        how  = ('Read it in full before you start. It is reference to consult, not a list to ' +
                'answer, so never self-report against its lines.')
        kind = 'project'
    }
    # The checks each tier of change runs, which the change classifier reads rather than the
    # worker. Absent is the ordinary state - every tier then runs everything - and the classifier's
    # command line below names this copy only where it was staged.
    $standing["checks-$project.psd1"] = @{
        path = Join-Path $dataRoot "checks-$project.psd1"
        what = "the checks each tier of change runs for $project"
        how  = ('The change classifier reads it, through the command line under Sizing your checks ' +
                'below; you do not run it yourself.')
        kind = 'project'
    }
    # Added LAST, so the project's own files are named above the family's in every brief and the
    # order matches which one wins.
    if ($family) {
        $standing["family-$family.md"] = New-FamilyEntry -Family $family
    }
}

# Staged BEFORE the worktree exists, for the same reason the base ref is resolved first: a brief
# naming a file that is not there is a brief the worker cannot carry out, and finding that out
# after a worker is running means one more dispatch spent discovering it. Every refusal below
# names the offending path and leaves nothing created.
#
# Keyed by file name and deliberately case-insensitive on every system, unlike the path comparisons
# below: this guards one directory against two files landing on one name, and a macOS volume is
# usually case-insensitive, so refusing `A.md` beside `a.md` is the safe answer everywhere.
$readFirstDir = Join-Path $briefDir 'read-first'
$staged       = [System.Collections.Generic.Dictionary[string, string]]::new(
                    [System.StringComparer]::OrdinalIgnoreCase)

foreach ($p in @($ReadPath | Where-Object { $_ -and $_.Trim() })) {
    if (-not (Test-Path -LiteralPath $p)) {
        throw ("The brief names $p under Read first and it does not exist, so the worker would be " +
               "told to read a file that is not there. Nothing was created.")
    }
    $resolved = (Resolve-Path -LiteralPath $p).Path
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        throw ("Read first names the directory $resolved. Name the files the worker must read, " +
               "one path each - a directory would copy whatever happens to be in it. Nothing was created.")
    }

    # The family's shared file is attached from the registry entry, so a copy passed by hand is the
    # same source arriving twice under two names - once as its own leaf, once as family-<name>.md.
    # Refused rather than deduplicated, because the second copy outlives the dispatch that made it:
    # the next dispatch of the same ticket passes nothing, stages family-<name>.md fresh, and prunes
    # only the leaves this script composes - so the hand-passed copy stays behind, frozen at the
    # content it had on the day it was passed, beside a current one and described identically.
    foreach ($standingLeaf in $standing.Keys) {
        if ($standing[$standingLeaf].kind -ne 'family') { continue }
        if (-not $resolved.Equals($standing[$standingLeaf].path,
                                  (Get-PathComparison))) { continue }
        throw ("Read first names $resolved, the shared rules of the $family family. This dispatch " +
               "attaches that file itself for every project in the family and names the copy " +
               "$standingLeaf, so passing it by hand stages one file twice under two names. Leave " +
               "it out of -ReadPath and out of the section. Nothing was created.")
    }

    $leaf = Split-Path $resolved -Leaf

    # Two sources with one file name would land on top of each other, and the worker would read
    # whichever was copied last with no sign the other ever existed.
    if ($staged.ContainsKey($leaf) -and $staged[$leaf] -ne $resolved) {
        throw ("Read first names two different files called $leaf - $($staged[$leaf]) and " +
               "$resolved. One would overwrite the other. Pass only the one this task needs, or " +
               "copy one under a distinct name first and pass that copy. Do not rename either " +
               "original: two reports really are both called report.md, and that name is the " +
               "convention every index entry pointing at them already uses. Nothing was created.")
    }
    $staged[$leaf] = $resolved
}

# THE BACKGROUND-PROCESS WAIT, handed to EVERY worker whatever its project. A worker that starts a
# dev server in the background and waits on it by eye misses the line saying it is up, or misses the
# crash that killed it, and a worker in another repository cannot reach anything of kingshand's but
# the brief's own directory. So the script is copied beside the brief on every dispatch and named in
# the dispatch file; `muster`'s brief template owns when the worker must use it.
#
# It lands in read-first\ under its own leaf, the staging directory and leaf-name space the -ReadPath
# copies share, so a -ReadPath with the same file name would land on it - and it is refused here,
# before anything is created, rather than one silently replacing the other. Nothing else writes that
# leaf: the standing files are all .md.
#
# Its source is this installation's own bin\, so a copy that cannot be opened is a broken install,
# refused by name rather than dispatched without the wait.
$waitLeaf   = 'Wait-BackgroundProcess.ps1'
$waitSource = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $waitLeaf))
if ($staged.ContainsKey($waitLeaf)) {
    throw ("Read first names $($staged[$waitLeaf]), and every dispatch copies kingshand's own " +
           "background-process wait to read-first under that same name, $waitLeaf. One would " +
           "overwrite the other. Pass the file under a distinct name. Nothing was created.")
}
try { [System.IO.File]::OpenRead($waitSource).Dispose() }
catch {
    throw ("The background-process wait at $waitSource, which every worker is handed, could not be " +
           "opened ($($_.Exception.Message)). This installation is missing part of itself - " +
           "restore the file before dispatching. Nothing was created.")
}

# THE CHANGE CLASSIFIER, handed to EVERY worker on exactly the wait's terms and for the same
# reason: a worker in another repository reaches nothing of kingshand's but the brief's directory,
# so the copy is what it runs. `muster`'s brief template owns when it runs and what the worker does
# with the answer. Same staging directory, same leaf-name space, the same refusal of a -ReadPath
# under its name, and the same refusal of an installation that cannot open its own copy.
$tierLeaf   = 'Get-ChangeTier.ps1'
$tierSource = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $tierLeaf))
if ($staged.ContainsKey($tierLeaf)) {
    throw ("Read first names $($staged[$tierLeaf]), and every dispatch copies kingshand's own " +
           "change classifier to read-first under that same name, $tierLeaf. One would " +
           "overwrite the other. Pass the file under a distinct name. Nothing was created.")
}
try { [System.IO.File]::OpenRead($tierSource).Dispose() }
catch {
    throw ("The change classifier at $tierSource, which every worker is handed, could not be " +
           "opened ($($_.Exception.Message)). This installation is missing part of itself - " +
           "restore the file before dispatching. Nothing was created.")
}

# THE COLD-REVIEW WAIT, handed to EVERY worker on exactly the same terms, for the same reason: the
# copy is what a worker in another repository can run. `muster` owns when it runs.
$coldLeaf   = 'Wait-ColdReview.ps1'
$coldSource = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $coldLeaf))
if ($staged.ContainsKey($coldLeaf)) {
    throw ("Read first names $($staged[$coldLeaf]), and every dispatch copies kingshand's own " +
           "cold-review wait to read-first under that same name, $coldLeaf. One would " +
           "overwrite the other. Pass the file under a distinct name. Nothing was created.")
}
try { [System.IO.File]::OpenRead($coldSource).Dispose() }
catch {
    throw ("The cold-review wait at $coldSource, which every worker is handed, could not be " +
           "opened ($($_.Exception.Message)). This installation is missing part of itself - " +
           "restore the file before dispatching. Nothing was created.")
}

# What this dispatch attaches on its own, because nobody has to remember to. Order follows
# $standing, so the criteria file is named before the project's rules file and its checks file,
# and the family's shared rules last of the four, in every brief.
#
# ABSENT IS AN ORDINARY STATE and says so quietly: a project with none of them dispatches exactly as
# it did before any existed, and a family declared before anybody wrote its file is that same state.
# UNREADABLE IS NOT ABSENT, and the difference is the point - a rules file skipped in silence ships a
# worker without the standing instructions it was meant to carry and leaves no trace that anything
# went missing, which is the failure this attachment exists to close. So a file that is there and
# cannot be opened stops the dispatch and names itself.
$autoStaged = [System.Collections.Generic.List[hashtable]]::new()
foreach ($leaf in $standing.Keys) {
    $p = $standing[$leaf].path
    if (-not (Test-Path -LiteralPath $p)) { continue }

    if (Test-Path -LiteralPath $p -PathType Container) {
        throw ("$p is where a standing file attached to every brief for project $project belongs " +
               "and it is a directory. A worker cannot be handed a directory to read. Move it " +
               "aside, or put the file there. Nothing was created.")
    }
    # Test-Path answers whether the entry is there, never whether it can be read. Opened rather than
    # read: this script never looks at what is inside any of them, and a locked or unreadable file
    # has to fail here rather than at the copy, where a worktree would already exist.
    try { [System.IO.File]::OpenRead($p).Dispose() }
    catch {
        throw ("The standing file $p, attached to every brief for project $project, exists and " +
               "could not be opened ($($_.Exception.Message)), so the worker would go out without " +
               "it and nothing would show that it had. Fix the file or move it aside deliberately - " +
               "an absent file is attached as nothing, an unreadable one is refused. Nothing was " +
               "created.")
    }

    if ($staged.ContainsKey($leaf)) {
        # The same file, passed by hand as well. The Hand's own `Read first` line already names it,
        # so this adds nothing and writes no second line for it.
        if ($staged[$leaf].Equals($p, (Get-PathComparison))) { continue }
        throw ("Read first names $($staged[$leaf]), and $leaf at $p is attached to every brief for " +
               "project $project. Both would land on $leaf in the staging " +
               "directory and one would overwrite the other. Pass the file under a distinct name, " +
               "or leave it out and let the attached copy be the one the worker reads. " +
               "Nothing was created.")
    }

    $autoStaged.Add(@{
        leaf = $leaf
        path = $p
        what = $standing[$leaf].what
        how  = $standing[$leaf].how
    })
}

# The heading, and NOTHING about the paths underneath it. The section's lines are what the worker
# reads and acts on; the files it must be handed arrive in -ReadPath, from the same Hand that wrote
# the section. An earlier version read the paths back out of these lines and compared the two sets,
# and that parser is what the header records: six review rounds, no last bug, and two correct
# briefs refused over paths nobody had written. Nothing here may start parsing this text again.
#
# Fenced blocks are QUOTED TEXT rather than this brief's own structure. A brief for a task on
# muster's own template quotes that template, fence and all, and the quoted `## Read first` heading
# satisfied this check for a brief that had no section of its own.
#
# The section's own lines are collected as well, for the one stated sentence the index gate below
# accepts. That is the whole of what is read out of them: no path, no file name, no comparison
# against -ReadPath. The section ends at the next heading, and a fenced block inside it is quoted
# text there too - a template a brief quotes cannot make a statement on that brief's behalf.
#
# Whether the brief carries a `## Browser checks` section is read here too, and for one purpose
# only: it is what tells the index gate below that the browser procedure was passed by rote rather
# than because this task is about that file. Read under the same fence rule, so a brief quoting
# muster's template does not acquire a browser step it never asked for.
#
# Nothing here remembers WHERE anything is any more. This script used to insert its own lines into
# the section and needed positions for that; it no longer writes to the brief at all - the header's
# paragraph on the dispatch file owns why - so the brief is read for these three facts and nothing
# else.
$briefLines   = @(Get-Content -LiteralPath $BriefPath)
$hasSection   = $false
$hasBrowser   = $false
$inSection    = $false
$inFence      = $false
$sectionLines = [System.Collections.Generic.List[string]]::new()
foreach ($line in $briefLines) {
    if ($line -match '^\s*```') { $inFence = -not $inFence; continue }
    if ($inFence) { continue }
    if ($line -match '^\s*##\s+Browser checks\b') { $hasBrowser = $true }
    if ($line -match '^\s*##\s+Read first\s*$') {
        $hasSection = $true
        $inSection  = $true
        continue
    }
    if ($inSection) {
        if ($line -match '^\s*#{1,6}\s') { $inSection = $false; continue }
        $sectionLines.Add($line)
    }
}

# The section has to be PRESENT. This is the check that closes the originating failure: a brief
# that names no settled file at all, a worker that never learns one exists, and a site shipped
# without the brand that was already decided. A brief with nothing to read says so in a line; a
# brief missing the slot says nothing, and the two are not the same fact.
#
# The line it recommends is the one the index gate below accepts, and it has to be: a first refusal
# that recommends a line the second refusal rejects costs two round trips and misleads on the first.
if (-not $hasSection) {
    throw ("The brief at $BriefPath has no '## Read first' section. Every brief carries one, " +
           "because a worker reads exactly one thing and a settled file it is never handed reaches " +
           "it not at all. Add the section naming each file to read - or the single line " +
           "'- Nothing beyond this brief - the index was checked and nothing in it applies.' when " +
           "the index turns up nothing this task touches, so that it reads as a decision rather " +
           "than an omission. Nothing was created.")
}

# The two files a browser step is carried out with: the procedure the worker reads and the module
# it imports. Rooted off this script rather than off the data root, because both are part of the
# installation rather than of anybody's data, and resolved so every comparison below sees the same
# shape Resolve-Path gave the staged copies.
$procedurePath = [System.IO.Path]::GetFullPath(
    (Join-Path $PSScriptRoot '..' '.claude' 'skills' 'witness' 'SKILL.md'))
$modulePath    = [System.IO.Path]::GetFullPath(
    (Join-Path $PSScriptRoot 'BrowserVerify.psm1'))

# A brief that asks for browser checks has to hand both of them over, and prose saying so is not
# the mechanism - this is. A worker reaches its own worktree and the brief's directory and nowhere
# else, and it cannot load a skill from this repository at all, so the section points it at copies
# under read-first and those copies exist only because -ReadPath was passed. Forget either and the
# worker follows the section to a file that is not there, then either stops with the browser step
# dead or drives a browser with no read-only boundary, no dialog rule, no credential rule and no
# record format. That is the failure the whole file-delivery mechanism was added to close, and a
# gate a forgotten argument switches off is not a gate.
if ($hasBrowser) {
    $needed = [ordered]@{
        'browser procedure' = $procedurePath
        'browser module'    = $modulePath
    }
    $absent = @(foreach ($k in $needed.Keys) {
        $p = $needed[$k]
        $there = @($staged.Values | Where-Object {
            $_.Equals($p, (Get-PathComparison)) }).Count -gt 0
        if (-not $there) { "the $k at $p" }
    })
    if ($absent.Count -gt 0) {
        throw ("The brief at $BriefPath carries a '## Browser checks' section and passes no " +
               "-ReadPath for " + ($absent -join ' or ') + ". A worker reaches its own worktree " +
               "and the brief's directory and nowhere else, so a section naming a file outside " +
               "both delivers nothing and would send it into a browser with none of the rules " +
               "attached. Pass each of those files to -ReadPath and name the copies under " +
               "'Read first' - or drop the '## Browser checks' section, which is the whole opt-in " +
               "and belongs only on a task that renders something to look at. Nothing was created.")
    }
}

# WHAT THE BROWSER MODULE IMPORTS travels with it. BrowserVerify.psm1 imports Paths.psm1 from its
# own directory, so a copy staged alone loads without the platform answer it needs and the worker's
# first credential check dies on a command that is not there. So wherever the module is staged -
# browser brief or not, since the copy is equally unimportable either way - Paths.psm1 is staged
# beside it, taken from beside the module's own source so the copy imports exactly what the original
# does. It is not reading material, so no line names it; it is there for the import alone.
#
# Same leaf-name space as every other copy: a -ReadPath naming a DIFFERENT Paths.psm1 would land on
# it and is refused, while the same file passed by hand is simply the same copy. A source that is
# missing or cannot be opened is refused by name, like the scripts above, because the copy it
# stands beside would not import either.
$pathsLeaf   = 'Paths.psm1'
$pathsSource = $null
if ($staged.ContainsKey('BrowserVerify.psm1')) {
    $pathsSource = [System.IO.Path]::GetFullPath(
        (Join-Path (Split-Path $staged['BrowserVerify.psm1'] -Parent) $pathsLeaf))
    if ($staged.ContainsKey($pathsLeaf) -and
        -not $staged[$pathsLeaf].Equals($pathsSource, (Get-PathComparison))) {
        throw ("Read first names $($staged[$pathsLeaf]), and this dispatch stages $pathsSource " +
               "under that same name, $pathsLeaf, because the browser module it also stages " +
               "imports it from beside itself. One would overwrite the other. Pass the file under " +
               "a distinct name. Nothing was created.")
    }
    try { [System.IO.File]::OpenRead($pathsSource).Dispose() }
    catch {
        throw ("The browser module $($staged['BrowserVerify.psm1']) imports $pathsLeaf from beside " +
               "itself, and $pathsSource could not be opened ($($_.Exception.Message)), so the " +
               "staged copy would not import. Restore the file before dispatching. Nothing was " +
               "created.")
    }
}

# The index gate. The section exists; this asks whether the index behind it was actually consulted.
#
# The index was built, written to as files are written, and nothing obliged anyone to open it - and
# a pointer nobody is obliged to follow is exactly the failure that already happened once, when a
# settled brand spec named itself the input to the website brief and the site shipped without it. So
# forgetting the index is refused here, at the moment it happens, rather than discovered later.
#
# Every index that could cover this dispatch. "Lists something" is Index.psm1's answer, never a
# Test-Path of ours: an index file that lists nothing has nothing to consult, and demanding a
# statement about an empty table of contents would refuse a dispatch nobody could act on.
#
# The ROOT index is read whether or not the repo is registered - it is not project-scoped, and it is
# where the settled files this gate exists to protect are listed. Reading only the project index left
# the gate unable to fire at all.
$gates = [System.Collections.Generic.List[hashtable]]::new()

$rootEntries = Get-IndexEntries -DataPath $DataPath
if ($rootEntries.Count -gt 0) {
    $gates.Add(@{
        label = 'the root index'
        path  = Get-IndexPath -DataPath $DataPath
        count = $rootEntries.Count
    })
}

if ($project) {
    $projectEntries = Get-IndexEntries -Project $project -DataPath $DataPath
    if ($projectEntries.Count -gt 0) {
        $gates.Add(@{
            label = "project $project's index"
            path  = Get-IndexPath -Project $project -DataPath $DataPath
            count = $projectEntries.Count
        })
    }
}

if ($gates.Count -gt 0) {
    # The stated line, and nothing else about these lines. It has to name the index, say what was
    # DONE to it, and say nothing in it applies - all three, on one line, because that is a decision
    # somebody made, where an empty section or `- Nothing beyond this brief.` on its own says only
    # that the slot was filled in.
    #
    # First condition - the line is ABOUT an index. The token refuses a word character or a hyphen
    # on either side, because a hyphenated compound is a different noun rather than a mention: a
    # plain \bindex\b treats the hyphen as a word boundary, so `- Nothing in the search-index module
    # changes; read only the API layer.` satisfied it and went out having never had an index opened.
    # The plural counts, because muster sends the Hand to two indexes and "both indexes were checked"
    # is the sentence that writes itself.
    #
    # Second condition - what was DONE to it, which is what makes the line a statement rather than a
    # coincidence. Without it, two ordinary words landing on one line opened the gate: `- The search
    # index rebuild is out of scope; change nothing about it.` says nothing whatever about consulting
    # an index, and it was accepted - on exactly the class of task most likely to write the word.
    #
    # Third condition - that nothing in it applies, which is the decision itself. A line saying only
    # that an index was read has not said what reading it settled.
    $statesIndexChecked = $false
    foreach ($line in $sectionLines) {
        if ($line -match '(?<![\w-])index(es)?(?![\w-])' -and
            $line -match '\b(check|checked|consulted|read|reviewed)\b' -and
            $line -match '\b(nothing|none|no entr(y|ies))\b') {
            $statesIndexChecked = $true
            break
        }
    }

    # The standing files this project carries do not count towards this - its own three, and its
    # family's shared rules where its registry entry declares a family. Every one of them arrives on
    # EVERY brief for this project: the criteria file because muster passes it, and any of them
    # because this script attaches it whether or not anyone passed it. Counting one would make this
    # refusal unreachable from the moment the first is written, and the family file is the same in
    # kind and worse in reach - a gate no project in a family could ever fail is a gate that has
    # stopped working, for the whole family at once. The gate's whole premise is that a -ReadPath is
    # evidence the Hand went through the index for THIS task, and a path that arrives by rote is no
    # evidence. Every other -ReadPath still counts, including another file sitting beside them in
    # data\.
    #
    # $standing was composed from $dataRoot, which is Index.psm1's own Resolve-IndexDataPath answer,
    # so these paths and the entries Get-IndexEntries just read above are rooted by one rule. Rooted
    # any other way - GetFullPath resolves against the process working directory, which Set-Location
    # does not move - a relative -DataPath would put the criteria file somewhere the index never
    # looked and the discount would silently stop discounting.
    #
    # The browser procedure and its module are the other two files muster passes by rote, on every
    # brief carrying a `## Browser checks` section - and by the refusal above, every such brief
    # passes both.
    #
    # Discounted only on a brief that carries that section, because only there are they passed by
    # rote. On a kingshand task to change the procedure itself, that file IS the subject and the
    # brief carries no browser checks - so it counts, exactly as any other file the Hand chose
    # would. A discount keyed on the path alone refused that dispatch and told it a reason that
    # was not true of it.
    $procedure = if ($hasBrowser) { $procedurePath } else { '' }
    $module    = if ($hasBrowser) { $modulePath }    else { '' }

    $byRote = [System.Collections.Generic.HashSet[string]]::new(
                  (Get-PathComparer))
    foreach ($leaf in $standing.Keys) { $null = $byRote.Add($standing[$leaf].path) }
    foreach ($p in @($procedure, $module)) { if ($p) { $null = $byRote.Add($p) } }

    $engaged = @($staged.Values | Where-Object { -not $byRote.Contains($_) })

    if ($engaged.Count -eq 0 -and -not $statesIndexChecked) {
        # Every index that triggered this is named with its path, because the refusal is the Hand's
        # instruction sheet: a refusal that says only "an index" is one the reader has to research.
        $named = ($gates | ForEach-Object { "$($_.label) at $($_.path), listing $($_.count) file(s)" }) -join '; '
        # Said plainly when the brief DID pass a path, or the Hand reads a refusal denying what it
        # can see it just did and has no way to work out which path was discounted.
        #
        # The line recommended below changes with it, and the two standing-file cases part company.
        #
        # A file the Hand PASSED by hand is named by a line the Hand wrote, and nothing scopes that
        # line: the lead-in this script writes covers only the bullets this script writes. So the
        # literal line would still tell the worker there is nothing beyond the brief in the same
        # breath as the Hand's own line names a copy - the contradiction muster rules out, and the
        # 2026-09-02 reasoning for the paraphrase stands unchanged. That branch keeps recommending
        # muster's paraphrase, which states both halves and passes the regex above.
        #
        # A standing file this dispatch attaches ITSELF is different, and stopped being a
        # contradiction when the lead-in below was introduced: the lead-in sits above those bullets
        # in the dispatch file and says they arrive on top of whatever the brief's section says,
        # including a line saying nothing beyond this brief was named. So that branch recommends the canonical short
        # literal line, because the lead-in is what makes it true. $beyond is what tells the two
        # apart: it is filled only from paths the brief actually passed.
        #
        # Every clause stands on its own, because any of them can be the first one written. An
        # earlier version had the browser clause open with "for the same reason" and end with
        # "either", which on a project with no criteria file referred back to a sentence that was
        # never there.
        $wasPassed = {
            param($path)
            $path -and @($staged.Values | Where-Object {
                $_.Equals($path, (Get-PathComparison)) }).Count -gt 0
        }
        # Walked in $standing's order, so the criteria file is named before the rules file wherever
        # both were passed by hand. The family's file never matches here: a -ReadPath naming it was
        # refused where the path arrived, so only the project's own can have been passed.
        $discountedPaths = @(foreach ($leaf in $standing.Keys) {
            if (& $wasPassed $standing[$leaf].path) { $standing[$leaf].path }
        })
        $passedProcedure = [bool](& $wasPassed $procedure)
        $passedModule    = [bool](& $wasPassed $module)

        $clauses = @()
        $beyond  = @()
        if ($discountedPaths.Count -eq 1) {
            $clauses += ("$($discountedPaths[0]), one of the project's own standing files, which " +
                         'every brief for this project passes')
        } elseif ($discountedPaths.Count -gt 1) {
            $clauses += (($discountedPaths -join ' and ') + " - the project's own standing files, " +
                         'which every brief for this project passes')
        }
        if ($discountedPaths.Count -gt 0) { $beyond += 'the standing criteria' }
        if ($passedProcedure) {
            $clauses += ("the browser procedure $procedure, which every brief carrying browser " +
                         'checks passes')
            $beyond  += 'the browser procedure'
        }
        if ($passedModule) {
            $clauses += ("the browser module $module, which every brief carrying browser checks " +
                         'passes')
            $beyond  += 'the browser module'
        }

        $discounted = ''
        $stated = "'- Nothing beyond this brief - the index was checked and nothing in it applies.'"
        if ($clauses.Count -gt 0) {
            $lead = if ($clauses.Count -eq 1 -and $discountedPaths.Count -le 1) {
                        'The only file this brief passes is'
                    } else { 'The only files this brief passes are' }
            $discounted = ("$lead " + ($clauses -join '; and ') + " - each passed by rote, so " +
                           'none of them says anything about this task. ')
        } elseif ($autoStaged.Count -gt 0) {
            $discounted = ("This dispatch attaches " +
                           "$(($autoStaged | ForEach-Object { $_.leaf }) -join ' and ') by itself, " +
                           "and every brief for project $project gets them, so they say nothing " +
                           "about this task either. ")
        }

        # The recommended line names every copy the section already hands over, because a line
        # saying nothing applies beyond one of them, written beside a section naming two, is the
        # same self-contradiction this branch exists to keep out of the brief. Empty where the only
        # copies came from this dispatch, so that case keeps the canonical short literal line.
        if ($beyond.Count -gt 0) {
            $beyondText = if ($beyond.Count -le 2) { $beyond -join ' and ' }
                          else { ($beyond[0..($beyond.Count - 2)] -join ', ') + ' and ' + $beyond[-1] }
            $stated = ("'- The index was checked; nothing in it applies to this task beyond " +
                       "$beyondText above.' - which says so without contradicting " +
                       'what the section already hands the worker.')
        }
        throw ("This dispatch is gated by $named - and this brief neither names a file from them to " +
               "read nor says they were checked. $discounted" +
               "A worker reads exactly one thing, so a settled file " +
               "no brief names reaches it not at all - which is how a site shipped without the brand " +
               "that was already decided. Open each index named above, then either pass -ReadPath for " +
               "each file this task touches and name the copies under 'Read first', or put one line " +
               "there saying the index was checked and nothing in it applies - $stated Nothing was " +
               "created.")
    }
}

# WHICH ref this is belongs to Resolve-BaseRef.ps1's header, and nothing here restates it. What
# matters at this call site is that the one string it returns is used twice below - as the branch
# point `git worktree add -b` cuts from, and as the base recorded for the landing gate - so on a
# FIRST dispatch the recorded base is where the worktree actually started, by construction.
#
# That holds for the fresh-branch path and only that one. The two re-dispatch paths below do not
# branch at all: one reuses a registered worktree without touching git, the other checks out a
# branch that survived its worktree, and in both the branch point is whatever the earlier dispatch
# chose - so the base resolved here, or handed in as a different -Base, need not be it. The result
# says which path ran in `branchCut`, true only where this dispatch cut the branch from $base, and
# Set-CrewRelaunch in Crew.psm1 owns what the record keeps on a re-dispatch: the base crew.json
# already holds under this worker id, unless the branch was cut afresh.
#
# Resolved BEFORE the spawn on purpose: Resolve-BaseRef refuses rather than inventing a ref, and
# a refusal after the worker exists would leave an orphaned agent running in the repo.
#
# WHERE this one string came from was decided at the top of the script, not here. A -Base handed to
# this dispatch was verified there, on the resolver's own two grounds and before anything existed,
# and it replaces the resolver rather than steering it; with none, Resolve-BaseRef is called exactly
# as it always was. Either way what comes out is a single ref, used for both jobs below.
#
# Resolved HERE, before the dispatch file is composed, because that file hands the worker the
# change classifier's command line with this base in it - the base its change is measured against
# has to be the one its landing is measured against. Nothing is created before this point either.
$base = if ($InCheckout)       { $checkoutBase }
        elseif ($baseOverride) { $baseOverride }
        else                   { Resolve-BaseRef -RepoPath $RepoPath }

# WHAT THIS DISPATCH ADDS GOES TO ITS OWN FILE BESIDE THE BRIEF, NEVER INTO THE BRIEF. The header's
# paragraph on the dispatch file owns why: an edit to a file the Hand just wrote comes back into the
# Hand's own context as a changed file, every dispatch, and stays there.
#
# The file is <brief stem>.dispatch.md in the brief's own directory - the one directory outside the
# worktree a worker can read - so it is reachable by construction, and the start prompt below names
# it beside the brief so a worker is told to read it rather than left to find it.
#
# OWNERSHIP IS ITS FIRST LINE. The file opens with a heading this script composes and nothing else
# writes, and a file at that path that does not open with it is somebody else's: it is refused by
# name, before anything is created, rather than overwritten. The name is derived from the brief's
# own, so two briefs in one directory cannot land on each other's file either.
$dispatchFile    = Join-Path $briefDir (
                       [System.IO.Path]::GetFileNameWithoutExtension($BriefPath) + '.dispatch.md')
$dispatchHeading = "# Added at dispatch to $(Split-Path $BriefPath -Leaf)"

# What an earlier dispatch of this same brief wrote, read only when it is this script's own file.
# The lines are compared whole against text this script composes and are never read for meaning.
$previousLines = @()
$previousOurs  = $false
if (Test-Path -LiteralPath $dispatchFile -PathType Container) {
    throw ("$dispatchFile is where this dispatch writes what it adds to the brief, and it is a " +
           "directory. Move it aside. Nothing was created.")
}
if (Test-Path -LiteralPath $dispatchFile -PathType Leaf) {
    try { $previousLines = @(Get-Content -LiteralPath $dispatchFile -ErrorAction Stop) }
    catch {
        throw ("$dispatchFile is where this dispatch writes what it adds to the brief, and it " +
               "could not be read ($($_.Exception.Message)), so whether it is this script's own " +
               "file cannot be told. Fix it or move it aside. Nothing was created.")
    }
    $previousOurs = $previousLines.Count -gt 0 -and $previousLines[0] -ceq $dispatchHeading
    if (-not $previousOurs) {
        throw ("$dispatchFile is where this dispatch writes what it adds to the brief, and a " +
               "file is already there that dispatch did not write - it does not open with " +
               "'$dispatchHeading'. It is not this script's to overwrite. Move it aside, or " +
               "rename the brief. Nothing was created.")
    }
}
$previousSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($l in $previousLines) { $null = $previousSet.Add($l.Trim()) }

# The line for one attached file, composed through one function because the same text has to be
# produced for a file that is THERE and for one that has since been REMOVED - the line an earlier
# dispatch wrote can only be recognised by composing exactly what was written. Everything it needs
# comes from $standing, which is built from the project name alone and so survives the file itself
# going away. One physical line per file, however long, so recognising it is a whole-line compare.
function New-AutoLine {
    param([Parameter(Mandatory)][string]$Leaf, [Parameter(Mandatory)]$Entry)
    "- ``$(Join-Path $readFirstDir $Leaf)`` - $($Entry.what), attached automatically at dispatch " +
    "from ``$($Entry.path)`` rather than named by hand. $($Entry.how)"
}

$autoLines = @(foreach ($a in $autoStaged) { New-AutoLine -Leaf $a.leaf -Entry $standing[$a.leaf] })

# The one line above them, and the reason they can sit beside a brief that says there is nothing to
# read. The Hand writes `- Nothing beyond this brief - the index was checked and nothing in it
# applies.` when the index turns up nothing, and that line is true about the index at the moment it
# was written; these copies arrive afterwards and from somewhere else. So the block SCOPES ITSELF
# rather than editing what the Hand wrote - nothing here rewrites a sentence of the brief, and
# nothing suppresses the attachment, because a standing file that reaches nobody is the whole
# failure this exists to close.
$autoLeadIn = ('- The file(s) named directly below were attached by dispatch from this project''s ' +
               'own standing files, not by hand. They apply as well as everything in the brief''s ' +
               'own Read first section, including any line there saying nothing beyond this brief ' +
               'was named - that line was written before these were attached. Read them.')

# A standing file the King has REMOVED must stop reaching the worker. An earlier dispatch of this
# same brief copied it into read-first\ and named it in the dispatch file; the dispatch file below is
# composed afresh, so the line goes by itself, but the copy would stay on disk unless it is deleted.
#
# Scoped by TWO conditions that are only safe together. The -ReadPath guard covers this dispatch: a
# leaf the Hand passed is the Hand's own file staged under the same name. The second covers every
# EARLIER dispatch, which the first cannot see - `read-first\<leaf>` is one directory shared by both
# routes, and muster passes `data\done-<project>.md` through -ReadPath with a line of its own in the
# brief. So the discriminator is this script's OWN composed line for that leaf in its OWN earlier
# dispatch file. That line is written by nothing else, so its presence is the only evidence that
# this script staged the copy; where it is absent the copy is left alone, because a stale copy a
# line correctly names is better than a live line naming nothing.
$staleCopies = [System.Collections.Generic.List[string]]::new()
foreach ($leaf in $standing.Keys) {
    if ($staged.ContainsKey($leaf)) { continue }
    if (Test-Path -LiteralPath $standing[$leaf].path) { continue }
    if (-not $previousSet.Contains((New-AutoLine -Leaf $leaf -Entry $standing[$leaf]).Trim())) { continue }
    $copy = Join-Path $readFirstDir $leaf
    if (Test-Path -LiteralPath $copy -PathType Leaf) { $staleCopies.Add($copy) }
}

# A project taken OUT of a family, which the loop above cannot reach. With the token gone the family
# is not in $standing at all, so there is no key left to compose the retired line from - and
# removing the token is one of the two ways this attachment is meant to be undone, the other being
# deleting the file, which the loop above already covers. The line itself goes by itself, because
# the dispatch file is composed afresh; it is the copy that would otherwise stay on disk.
#
# The candidates come from the STAGING DIRECTORY: a listing of file names an earlier dispatch
# created itself, not anything read out of any prose. Each one is turned back into the line this
# script WOULD have composed for a family of that name, and the decision is the same whole-line
# comparison the loop above makes against this script's own earlier dispatch file, whose wording
# nothing else writes. A leaf that was never a family's - a copy the Hand passed, a file called
# family-something by coincidence - composes a line that file never held and is left where it is.
#
# The 'family-' prefix makes this scan strictly safer than the 'rules-*.md' glob it replaced: that
# one had to consider every project's own rules file as a candidate and rule it out, where this one
# cannot match a project's file at all.
#
# Three guards, each ruling out a copy that is not this script's to touch: a leaf $standing still
# holds is live and the loop above owns its retirement; a leaf the Hand passed this dispatch is the
# Hand's; and a name the index could not turn into a file name was never a family, because
# Projects.psm1 drops such a token rather than reporting it.
if ($project -and (Test-Path -LiteralPath $readFirstDir -PathType Container)) {
    foreach ($file in @(Get-ChildItem -LiteralPath $readFirstDir -Filter 'family-*.md' -File)) {
        $leaf = $file.Name
        if ($standing.Contains($leaf) -or $staged.ContainsKey($leaf)) { continue }
        if ($leaf.Length -le 'family-.md'.Length) { continue }
        $wasFamily = $leaf.Substring('family-'.Length, $leaf.Length - 'family-.md'.Length)
        if (-not (Test-IndexProjectName -Project $wasFamily)) { continue }
        $line = (New-AutoLine -Leaf $leaf -Entry (New-FamilyEntry -Family $wasFamily)).Trim()
        if (-not $previousSet.Contains($line)) { continue }
        $staleCopies.Add($file.FullName)
    }
}

# THE CHECKOUT WARNINGS, written by this script for every -InCheckout dispatch so that nobody has to
# remember them. A worker in the King's own working tree has none of a worktree's protection: it is
# on his branch, beside his uncommitted work and his stashes, and `git clean` there destroys files
# that exist nowhere else. So the section says where it is, which branch to stay on, the commands it
# must never run, and exactly what was already uncommitted and is not its own.
#
# What is uncommitted and what is stashed come from git's own listing, quoted line for line rather
# than read for meaning - the worker is told what is there, and nothing here interprets it. It is
# composed afresh on every dispatch, because the tree may have moved.
$checkoutLines = @()
if ($InCheckout) {
    $stashes = @((& git -C $RepoPath stash list 2>$null) | Where-Object { $_ })
    $global:LASTEXITCODE = 0

    $checkoutLines = @(
        '## Working in the checkout, not a worktree',
        ("- **You are not in a worktree.** You are working in the project's own checkout at " +
         "``$RepoPath``, which is the King's working tree."),
        ("- **Stay on branch ``$Branch``.** Do not create, switch, rename or delete any branch, " +
         "and touch no other branch."),
        ("- **Never stash, reset, checkout, restore or clean anything** - ``git clean`` above all: " +
         "a file you created is untracked until it is committed, and one clean destroys work that " +
         "exists nowhere else."),
        ("- **Do not commit, push or open a pull request until a prompt tells you to.** Each of " +
         "the three is its own instruction and authorises only itself.")
    )
    if ($dirty.Count -eq 0) {
        $checkoutLines += '- Nothing was uncommitted in this checkout when you were dispatched.'
    }
    if ($baselinePlan.notYours.Count -gt 0) {
        $checkoutLines += ('- Already uncommitted before this session began, and **not yours** - do ' +
                           'not revert, reformat, stage or commit it:')
        $checkoutLines += @($baselinePlan.notYours | ForEach-Object { "  - ``$_``" })
    }
    if ($baselinePlan.session.Count -gt 0) {
        $checkoutLines += ('- Uncommitted from **this session''s own earlier fixes**, made before ' +
                           'you were relaunched - yours to commit when a prompt says so, and never ' +
                           'to revert:')
        $checkoutLines += @($baselinePlan.session | ForEach-Object { "  - ``$_``" })
    }
    if ($stashes.Count -gt 0) {
        $checkoutLines += ('- Stashes on this repository, none of them yours - never pop, apply or ' +
                           'drop one. Read one with `git stash show -p ''stash@{N}''`:')
        $checkoutLines += @($stashes | ForEach-Object { "  - ``$_``" })
    }
}

# The section naming the background-process wait, on every dispatch. It names the copy and points
# at the rule; the rule itself is the brief's, from muster's template, and is not restated here.
$waitLines = @(
    '## Waiting on a background process',
    ("- ``$(Join-Path $readFirstDir $waitLeaf)`` - a runnable copy of kingshand's background-process " +
     'wait, put here by dispatch. Wait on any server or long process you start in the background ' +
     'through it and nothing else - your brief''s `## Background processes` section owns the rule, ' +
     'and the script''s own header lists its parameters.')
)

# The section naming the change classifier, on every dispatch, with the one command line the worker
# runs: this dispatch's base, and the project's checks file where one was staged. Composed here
# because only here are both known; the rule for what the worker does with the answer is the
# brief's, from muster's template, and is not restated. Single quotes are doubled so a path or ref
# holding one still reads as one argument.
$tierCopy = Join-Path $readFirstDir $tierLeaf
$quote    = { param($s) "'" + ($s -replace "'", "''") + "'" }
$tierCall = "& $(& $quote $tierCopy) -Base $(& $quote $base)"
$checksLeaf = if ($project) { "checks-$project.psd1" } else { '' }
$checksStaged = $checksLeaf -and (
    @($autoStaged | Where-Object { $_.leaf -eq $checksLeaf }).Count -gt 0 -or
    ($staged.ContainsKey($checksLeaf) -and
     $staged[$checksLeaf].Equals($standing[$checksLeaf].path, (Get-PathComparison))))
if ($checksStaged) {
    $tierCall += " -ChecksPath $(& $quote (Join-Path $readFirstDir $checksLeaf))"
}
$tierLines = @(
    '## Sizing your checks',
    ("- ``$tierCopy`` - a runnable copy of kingshand's change classifier, put here by dispatch. Once " +
     'your change is made, run it from inside your working copy exactly as below, and run the ' +
     'checks its answer names - your brief''s `## Sizing your checks` section owns the rule, and ' +
     'the script''s own header lists what it answers:'),
    "  ``$tierCall``"
)

# The section naming the cold-review wait, on every dispatch, with its two command lines. Both name
# this brief's own directory, the one place the request is recorded and the result handed back; the
# rule for when they run is the brief's, from muster's template, and is not restated here.
$coldCopy  = Join-Path $readFirstDir $coldLeaf
$coldLines = @(
    '## Cold review',
    ("- ``$coldCopy`` - a runnable copy of kingshand's cold-review wait, put here by dispatch. " +
     'Run it only where your brief has a `## Cold review` section, which owns the rule, and ' +
     'exactly as below - the request once your change is committed, the wait before the review ' +
     'gate, a push or a pull request:'),
    "  ``& $(& $quote $coldCopy) -Request -Directory $(& $quote $briefDir)``",
    "  ``& $(& $quote $coldCopy) -Directory $(& $quote $briefDir)``"
)

# The whole dispatch file. Composed in full every time rather than patched, so a re-dispatch writes
# exactly what this dispatch knows and nothing an earlier one left behind. It always has something
# to say now, because every dispatch hands over the background-process wait.
$dispatchLines = @(
    $dispatchHeading, '',
    ("Dispatch wrote this file beside your brief, ``$BriefPath``, and it is part of that brief: " +
     'every line here binds you exactly as the brief does. The brief itself was not edited.')
)
if ($autoLines.Count -gt 0) {
    $dispatchLines += @('', '## Read first', $autoLeadIn) + $autoLines
}
$dispatchLines += @('') + $waitLines
$dispatchLines += @('') + $tierLines
$dispatchLines += @('') + $coldLines
if ($checkoutLines.Count -gt 0) {
    $dispatchLines += @('') + $checkoutLines
}
$dispatchWrite = ($previousLines -join "`n") -cne ($dispatchLines -join "`n")

# Refused BEFORE anything is created, like every other refusal here. A dispatch file that cannot be
# written would leave the copies on disk with nothing telling the worker to open them - the failure
# this attachment exists to close, arrived at through the attachment itself.
#
# Only a file that is already there is opened, and it is OPENED for writing rather than inspected
# for its read-only flag: the flag is one cause among several, and another process holding the file
# or an ACL denying the write reaches the write below exactly the same way. Disposed at once - this
# asks the question, it is not the write. A file that is not there yet is created in the brief's own
# directory, the same directory the copies go into.
if ($dispatchWrite -and (Test-Path -LiteralPath $dispatchFile -PathType Leaf)) {
    try { [System.IO.File]::Open($dispatchFile, 'Open', 'ReadWrite', 'None').Dispose() }
    catch {
        $why = $_.Exception.Message
        $readOnly = $false
        try { $readOnly = (Get-Item -LiteralPath $dispatchFile).IsReadOnly } catch { }
        $cause = if ($readOnly) { 'that file is read-only' }
                 else           { "that file could not be opened for writing ($why)" }
        $fix   = if ($readOnly) { 'Clear the read-only flag on it.' }
                 else           { 'Close whatever is holding it open, or fix its permissions.' }
        throw ("What this dispatch adds to the brief has to be written to $dispatchFile and " +
               "$cause, so the worker would be handed copies and warnings nothing tells it to " +
               "read. $fix Nothing was created.")
    }
}

# Copied only once every check above has passed, so a refusal is always true when it says nothing
# was created. Staging first left a directory and a file on disk under a message denying both.
#
# The two sources share one directory and one leaf-name space: $staged is keyed case-insensitively
# and the auto-attach loop above refused any leaf already in it, so no copy here can land on
# another. The order is the Hand's files first, then the project's, and it does not matter - by this
# point every name is distinct.
#
# The background-process wait is copied on every dispatch, so the directory always exists by the end.
if (-not (Test-Path -LiteralPath $readFirstDir)) {
    New-Item -ItemType Directory -Force -Path $readFirstDir | Out-Null
}
foreach ($leaf in $staged.Keys) {
    Copy-Item -LiteralPath $staged[$leaf] -Destination (Join-Path $readFirstDir $leaf) -Force
}
foreach ($a in $autoStaged) {
    Copy-Item -LiteralPath $a.path -Destination (Join-Path $readFirstDir $a.leaf) -Force
}
Copy-Item -LiteralPath $waitSource -Destination (Join-Path $readFirstDir $waitLeaf) -Force
Copy-Item -LiteralPath $tierSource -Destination $tierCopy -Force
Copy-Item -LiteralPath $coldSource -Destination $coldCopy -Force
if ($pathsSource) {
    Copy-Item -LiteralPath $pathsSource -Destination (Join-Path $readFirstDir $pathsLeaf) -Force
}

# And the worker is told, because a copy nothing names reaches nobody. Written AFTER the copies, so
# the file never names one that failed to arrive. Not indexed: it is derived from the brief beside
# it and from files the index already lists, so Index.psm1 excludes it the way it excludes the
# read-first\ copies - and an index line for it would also count towards the gate above, refusing
# the next ordinary re-dispatch of a brief that had said nothing applied.
if ($dispatchWrite) {
    Set-Content -LiteralPath $dispatchFile -Encoding utf8 -Value $dispatchLines
}

# The copy of a standing file that is no longer there. Each path was composed above from a leaf this
# script owns, confirmed to be a file, and confirmed to be named by this script's own earlier line,
# so this removes something this script itself staged and nothing else.
#
# Deleted AFTER the dispatch file is rewritten, which is the safe order for a removal: an addition
# writes the line only once the file has arrived, and a removal deletes the file only once the line
# naming it has gone. Fail in between either way and the worker is still told what is on disk.
foreach ($copy in $staleCopies) { Remove-Item -LiteralPath $copy -Force }


# SAID OUT LOUD ON EVERY DISPATCH THAT NAMED ITS OWN BASE, and unconditionally: the resolver is the
# thing that warns when the branch point and the pull request target come apart, and naming a base
# skips the resolver, so without this the one dispatch most likely to have them come apart is the
# one dispatch that says nothing. It is here rather than beside the -Base check at the top of the
# script because a dispatch refused after that check would otherwise print a warning asserting a
# worker is based on something while the refusal says nothing was created.
#
# It asserts NOTHING about what the repository declares, and reads no `.no-mistakes.yaml` to find
# out. The target is taken from `pr.base_branch` on the DEFAULT branch, falling back to that
# default branch where nothing is declared - neither of which is this ref unless somebody has
# already pointed it here - so a warning conditioned on a declaration existing would cover half
# the cases while reading as though it covered all of them.
if ($baseOverride) {
    Write-Warning ("Worker $Name is based on $baseOverride because this dispatch named it, and " +
                   "the landing diff is measured against that ref. Where its pull request is " +
                   "proposed is decided somewhere this dispatch does not read - pr.base_branch " +
                   "on the default branch of $RepoPath, or that default branch itself where " +
                   "nothing is declared - so the target is not $baseOverride unless somebody " +
                   "has already made it so. Where the two differ the pull request carries every " +
                   "commit $baseOverride has and its target does not, on top of this worker's " +
                   "own work. Check what the pull request targets before landing.")
}

# In the checkout there is no worktree and no branch of kingshand's: the worker's directory IS the
# repo path, and its branch is the one the King named and the checkout was confirmed to be on.
if ($InCheckout) {
    $branch   = $Branch
    $worktree = $RepoPath
} else {
    $branch   = "worktree-$Name"
    $worktree = Join-Path (Join-Path (Join-Path $RepoPath '.claude') 'worktrees') $Name
}

function Get-GitOutput {
    param([Parameter(Mandatory)][string[]]$Arguments)
    (& git -C $RepoPath @Arguments 2>&1 | Out-String).Trim()
}

function Test-LocalBranch {
    param([Parameter(Mandatory)][string]$Ref)
    $null = & git -C $RepoPath rev-parse --verify --quiet "refs/heads/$Ref" 2>$null
    $LASTEXITCODE -eq 0
}

# git prints worktree paths with forward slashes and its own casing, so a string compare against a
# Windows path built with Join-Path never matches. Compare as paths instead - Paths.psm1 owns the
# rule, including which systems ignore case.
function Test-WorktreeRegistered {
    param([Parameter(Mandatory)][string]$Path)
    foreach ($line in @((Get-GitOutput @('worktree', 'list', '--porcelain')) -split "`r?`n")) {
        if ($line -notmatch '^worktree\s+(.+)$') { continue }
        if (Test-SamePath $Matches[1].Trim() $Path) { return $true }
    }
    $false
}

# Folder trust is granted before the worker is spawned, and a grant that did not land refuses the
# dispatch by name - a worker started into the dialog sits blocked in a pane nobody is looking at,
# and nothing here may answer it. Grant-ClaudeFolderTrust owns what counts as trusted and which
# failures throw; this only says what the refusal leaves behind.
function Grant-WorkerFolderTrust {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Left)
    try {
        $result = Grant-ClaudeFolderTrust -Path $Path
    } catch {
        throw "Worker $Name was not started: $($_.Exception.Message) $Left"
    }
    if (-not $result.granted) {
        throw ("Worker $Name was not started: folder trust for $Path could not be recorded " +
               "($($result.reason)), so it would stop on Claude Code's folder-trust dialog with " +
               "nobody there to answer. $Left")
    }
    $result
}

# Whether this dispatch cut the branch from $base. Only the fresh `-b` add below does; the checkout
# and both re-dispatch paths take a branch that already exists.
$branchCut = $false
if ($InCheckout) {
    # The checkout is a directory the King works in, and Claude Code keeps an entry for every
    # folder it has opened whether or not the dialog was accepted - so this is often an update of
    # an entry already there rather than 'already'. Granted first, so a refusal here leaves the
    # checkout exactly as it was.
    $trust = Grant-WorkerFolderTrust -Path $RepoPath `
                 -Left "The checkout at $RepoPath was not touched."

    # No prune and no worktree add: the King's repository is not touched beyond the one settings
    # file, and that file is recorded before it is changed. The record is indexed as it is written,
    # like every durable file under data\, and Stop-CheckoutWorker drops the line with the file.
    $null = Set-CheckoutWorkerSettings -Plan $checkoutPlan
    try {
        $null = Add-IndexEntry -Path $checkoutRecord -Project $project -DataPath $DataPath `
                    -Summary ("what the checkout's settings file held before worker $Name was " +
                              'dispatched into it; restored and removed at cleanup')
    } catch {
        Write-Warning "The record at $checkoutRecord could not be indexed ($($_.Exception.Message))."
    }
    if (Set-CheckoutBaseline -Plan $baselinePlan) {
        try {
            $null = Add-IndexEntry -Path $baselinePlan.path -Project $project -DataPath $DataPath `
                        -Summary ("what was uncommitted in the checkout before worker $Name's " +
                                  'session began; kept across a relaunch, removed when it ends')
        } catch {
            Write-Warning "The baseline at $($baselinePlan.path) could not be indexed ($($_.Exception.Message))."
        }
    }
} else {
    # A worktree whose directory was deleted by hand is still recorded under .git\worktrees, and
    # `git worktree add` at that path then refuses with "already exists" about a directory nobody can
    # see. Pruning first turns that into an ordinary fresh add.
    $null = Get-GitOutput @('worktree', 'prune')

    # Re-dispatching the same ticket is ordinary - a worker that stopped at the trust dialog, or one
    # the King sent back to keep going - and `git worktree add -b` cannot be told twice. So the three
    # states are decided here rather than left to a raw git error the Hand would have to interpret.
    if (Test-WorktreeRegistered $worktree) {
        # Already a checkout of this ticket's branch. Reuse it: whatever the previous attempt committed
        # is the work in progress, and discarding it to get a clean `add` would throw that away.
        if (-not (Test-LocalBranch $branch)) {
            throw ("A worktree is already registered at $worktree but branch $branch does not exist, " +
                   "so this is not a kingshand worker's checkout. Resolve it by hand - dispatch will " +
                   "not repoint someone else's worktree.")
        }
    } elseif (Test-Path -LiteralPath $worktree) {
        throw ("$worktree already exists and git does not own it, so a worktree cannot be created " +
               "there. Remove it, or dispatch this ticket under a different name.")
    } elseif (Test-LocalBranch $branch) {
        # The branch survived its worktree - the usual shape after a teardown that removed the
        # directory but kept the work. Check it out again rather than branching a second time from a
        # base that has since moved.
        $out = Get-GitOutput @('worktree', 'add', $worktree, $branch)
        if ($LASTEXITCODE -ne 0) { throw "git worktree add $worktree $branch failed: $out" }
    } else {
        $out = Get-GitOutput @('worktree', 'add', '-b', $branch, $worktree, $base)
        if ($LASTEXITCODE -ne 0) { throw "git worktree add -b $branch $worktree $base failed: $out" }
        $branchCut = $true
    }

    # The two grants that used to be `--permission-mode bypassPermissions --add-dir <briefdir>` on the
    # command line. Written into the WORKTREE, which is a fresh checkout with no .claude of its own -
    # nothing carries across from the main checkout, because settings.local.json is usually untracked
    # - where a project tracks it, ClaudeWorkspace.psm1 records the write so cleanup can undo it. The
    # same file carries the grant to edit this worktree's own .claude folder.
    $null = Set-WorkerWorkspaceSettings -WorktreePath $worktree -AdditionalDirectories @($briefDir)

    # Pre-seeded rather than answered afterwards with a synthetic keystroke: this is a written,
    # inspectable record made before launch, and it cannot race the dialog. A grant that did not land
    # refuses the dispatch here; the result is kept so a worker that still comes back blocked says
    # how trust was recorded.
    $trust = Grant-WorkerFolderTrust -Path $worktree `
                 -Left "The worktree at $worktree and branch $branch exist and hold no work yet."
}

# What a failure from here on leaves behind in the checkout, said in the one place it is composed.
# Nothing was created there but the grants, and those stay until the cleanup puts them back.
$checkoutLeft = ("The checkout at $RepoPath is on $branch exactly as before. Its settings file " +
                 "carries this worker's grants until Stop-CheckoutWorker puts it back from " +
                 "$checkoutRecord.")

Start-HerdrServer
$paneId = New-HerdrPane -Cwd $worktree

$agent = Start-HerdrAgent -Name $Name -PaneId $paneId -TimeoutMs ($TimeoutSeconds * 1000)
if (-not $agent) {
    if ($InCheckout) { throw ("herdr started no agent for $Name in pane $paneId. $checkoutLeft") }
    throw ("herdr started no agent for $Name in pane $paneId. The worktree at $worktree and " +
           "branch $branch were created and are untouched.")
}

# `agent start` can exit non-zero and still have registered the agent, so Start-HerdrAgent hands
# back the live record instead of throwing. A blocked agent is sitting on an interactive prompt: it
# is NOT given keys here, because a blind arrow-and-enter at a security prompt answers whichever
# option happens to be highlighted, and herdr delivers a batched arrow+enter out of order anyway.
#
# Read through Get-HerdrAgentState, never `agent_status` directly. herdr misreports a Claude Code
# worker sitting on a prompt - a folder-trust dialog here would come back `idle` or `done` - so the
# raw field would wave the worker through and the brief would land in a dialog instead of a session.
$state = Get-HerdrAgentState -Name $Name
if ($state -eq 'blocked') {
    # Trust is always recorded by here - a grant that did not land refused above.
    $why = "folder trust was recorded ($($trust.reason))"
    $tail = if ($InCheckout) { $checkoutLeft }
            else { "The worktree at $worktree and branch $branch exist and hold no work yet." }
    throw ("Worker $Name started but is blocked on an interactive prompt in pane $paneId - " +
           "$why. Read it with Read-HerdrAgent and answer it deliberately; nothing here sends " +
           "keys at a prompt it has not read. $tail")
}

# One line, so the brief cannot be lost in transit and the worker has to open the file. The worker
# reads the rest from disk, which is also what lets it re-read its own brief mid-task.
#
# The dispatch file is named here on every dispatch, because every dispatch writes one and this is
# the only thing that tells the worker it exists: nothing in the brief mentions it, by design.
$prompt = "Read the file $BriefPath in full - it is your brief and the complete statement of your " +
          "task - and then the file $dispatchFile, which dispatch wrote beside it and which binds " +
          "you exactly as the brief does. Carry out both exactly as written. Treat every " +
          "requirement, exclusion and Done-means item in them as binding. If you cannot read " +
          "either file, stop immediately and report that instead of guessing at the task."

# No -Wait: the caller arms the watch, as a background job running bin\Watch.ps1, and its
# completion is what wakes the Hand. Waiting here would hold the Hand for the whole first turn.
#
# The status this returns is STALE by design - herdr's `agent prompt` returns before the state
# machine has moved, so the agent still reads `idle` for a moment after submitting. It is not read
# as progress here, only for the one thing it can say straight away: that the prompt bounced.
$submitted = Send-HerdrPrompt -Name $Name -Text $prompt
if ($submitted -and $submitted.PSObject.Properties.Name -contains 'blocked') {
    if ($InCheckout) {
        throw ("Worker $Name would not take its brief - it is blocked on an interactive prompt " +
               "in pane $paneId. Read the pane with Read-HerdrAgent before answering anything. " +
               "$checkoutLeft")
    }
    throw ("Worker $Name would not take its brief - it is blocked on an interactive prompt in " +
           "pane $paneId. The worktree at $worktree and branch $branch exist; read the pane with " +
           "Read-HerdrAgent before answering anything.")
}

# The write above is not the worker taking it. Confirmed here, within seconds, so a start prompt
# left in the box comes back as a refusal naming what was seen rather than as a dispatch. An empty
# box on a worker not yet working, or a screen that could not be read, may still be a worker that
# starts, so those return with a warning rather than leave a live worker nobody records. Herdr.psm1
# owns the outcomes and the one resend; nothing here sends anything.
$confirmArgs = @{ Name = $Name }
if ($PromptConfirmSeconds -gt 0) { $confirmArgs.TimeoutMs = $PromptConfirmSeconds * 1000 }
$taken = Confirm-HerdrPromptTaken @confirmArgs
if ($taken.outcome -in @('not-started', 'unreadable')) {
    $seen = if ($taken.outcome -eq 'not-started') {
                'its input box is empty but it had not started working by the deadline'
            } else { 'its screen could not be read, so nothing could confirm it' }
    Write-Warning ("Worker $Name start prompt not confirmed ($($taken.outcome.ToUpperInvariant())) " +
                   "- $seen. The worker exists and may still start; record it and arm its watch " +
                   "as usual. Never send the brief again, which would submit it twice.")
} elseif (-not $taken.taken) {
    $seen = switch ($taken.outcome) {
        'unsent'      { "its start prompt is still sitting unsent in its input box" +
                        $(if ($taken.resent) { ' after one Enter' } else { '' }) }
        'blocked'     { 'it is blocked on an interactive prompt' }
        'gone'        { 'herdr no longer knows it' }
        default       { "the confirmation answered '$($taken.outcome)'" }
    }
    $tail = if ($InCheckout) { $checkoutLeft }
            else { "The worktree at $worktree and branch $branch exist and hold no work yet." }
    throw ("Worker $Name did not take its brief ($($taken.outcome.ToUpperInvariant())) - $seen, " +
           "in pane $paneId. Read the pane with Read-HerdrAgent before doing anything; never " +
           "send the brief again, which would submit it twice. $tail")
}

# Whether the guard can actually read this worker, checked once and reported rather than assumed.
#
# Everything that decides a worker is stuck reads its SCREEN, because herdr's own state is known to
# be wrong in both directions for a worker sitting on a prompt. A terminal too narrow to render
# "Enter to select" makes that read impossible - and the failure is silent, because a screen with no
# match looks exactly like a screen with no prompt. Two real workers were measured at 6 and 3
# columns, rendering one character per line, with both the guard and herdr's own detection blind.
#
# Not a refusal: the worker is running and will do its work, and killing it over terminal geometry
# would be worse. But the caller must be told, because "no prompt found" and "cannot look" are
# different answers and only one of them means the worker is fine.
$readable = Test-HerdrAgentReadable -Name $Name
if (-not $readable) {
    Write-Warning ("Worker $Name is in a terminal too narrow to read. Nothing can tell a stuck " +
                   "worker from a busy one in it - not this guard and not herdr's own detection, " +
                   "because both match patterns against the rendered screen. Treat its silence as " +
                   "unknown rather than healthy and read data\$Name\report.md instead of its screen." +
                   " A fresh workspace is 93 columns, so this means the herdr server's layout is " +
                   "already wrecked - almost always by an older kingshand that split panes. " +
                   "Recover it by letting every worker finish, then: herdr server stop. The next " +
                   "dispatch starts a clean one.")
}

$result = [hashtable]@{
    id          = $Name
    worktree    = $worktree
    branch      = $branch
    base        = $base
    # Whether this dispatch cut the branch from `base`. False on a re-dispatch that found its branch,
    # where Set-CrewRelaunch keeps the base already recorded.
    branchCut   = $branchCut
    readable    = $readable
    startPrompt = $taken.outcome
    # Recorded with Add-CrewWorker -PaneId, so cleanup can close this pane after the worker has
    # exited - by then herdr has no agent left to find it through.
    paneId      = $paneId
}
# Two more keys for a checkout worker and none for a worktree one, so an ordinary dispatch returns
# exactly the shape it always has. The record path is what Stop-CheckoutWorker takes back.
if ($InCheckout) {
    $result.checkout       = $true
    $result.settingsRecord = $checkoutRecord
}
$result
