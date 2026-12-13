---
name: muster
description: Use when the user wants work done on one or more tickets or repos in parallel - e.g. "do T-1001 and T-1002", "start on ticket T-1003", "fix the flaky login test in acme-web", "what are the workers doing", "land T-1001", "dispatch a worker", "muster a worker", "muster". Writes a brief per unit of work, gates it with the user, dispatches a background worker per brief, reports on completion, and lands only on explicit approval.
tools: Bash, PowerShell, Read, Write, Glob, Grep, ToolSearch, AskUserQuestion
version: 1.0.0
---

# Muster

## Overview

You dispatch background workers, one per unit of work, each in its own git worktree. How much
the user is involved depends on the project's posture. With `yolo` off, which is the default,
they are involved at two moments: approving what gets dispatched, and approving what lands - and
that second gate is held **before** anything goes to a server rather than after it, because hard
rule 2 [rule:claude/landing-authority] says nothing reaches one until they say so. With `+yolo`
they are involved at neither -
you proceed on your own, inside the floors in Step 7 that no posture relaxes. And for the
push-capable modes, `direct-PR` and `no-mistakes`, your involvement ends at a pull request, which
you merge only where that project's registry entry declares `+merge`.

Everything you are not gating on is yours, and you stay quiet through it.

$ARGUMENTS

## Step 0 - Which operation

| The user says | Go to |
|---|---|
| names tickets, or describes work to do | Step 1 |
| asks what the workers are doing | Step 5 |
| says land / merge / ship a worker | Step 7 |

## Step 1 - Intake

Two kinds of work:

- **ticket** - an ADO work item id. Fetch it.
- **adhoc** - free text with no ticket. Use a short kebab-case slug as the id.

**Adhoc is the ordinary path and the one that needs nothing.** Azure DevOps is an optional
integration: the `ado-local-mcp` server is not a kingshand prerequisite, `install.ps1` does not
install it, and it needs an Azure DevOps organization and a token that most users do not have.
Nothing else in kingshand touches it.
<!-- rule:muster/adhoc-intake -->

For tickets, load the ADO tools:

```
ToolSearch: select:mcp__ado-local-mcp__wit_get_work_item,mcp__ado-local-mcp__wit_list_work_item_comments
```

**If those tools do not come back, say so plainly and carry on as adhoc. Never fail here, and
never retry in a loop.** An absent MCP server is a machine that is not set up for Azure DevOps,
which is the common case and not a fault. Tell the user in one line that Azure DevOps is not
connected on this machine, ask them to paste the ticket text or describe the work in their own
words, and treat what they give you as adhoc - a kebab-case slug for the id, their words as the
requirements. Keep the ticket id in the slug where they gave one, so the work is still findable by
it. Do not stop the dispatch, do not tell them to install anything, and do not go looking for the
work item another way.

Where the ADO tools did load, the rest of this section applies.

**The ADO organization and project are configuration, never built in.** Read them from
`$env:KINGSHAND_HOME\config\ado.json`, which is absent by default:

```powershell
$adoPath = Join-Path $env:KINGSHAND_HOME 'config\ado.json'
$ado = if (Test-Path $adoPath) { Get-Content $adoPath -Raw | ConvertFrom-Json } else { $null }
$ado.organization, $ado.project
```

The file holds these two keys, and one optional `review` block that only `writ` reads and owns:

```json
{
  "organization": "your-ado-organization",
  "project": "Your ADO Project"
}
```

**With no config file, ask the King for the organization and project. Do not guess, and do not
carry over a value from an earlier session.** A work item fetched from the wrong organization is
not an error you will see - it is a "work item not found" that looks like a bad ticket number, or
worse, a real ticket from somewhere else. Offer to write the answer to `config\ado.json` so the
question is asked once; `config\` is gitignored, so it stays on this machine.

Where the King has already answered in this session, use that answer and stop asking.

Fetch the work item **and its comments**. Comments frequently carry the clarification that
changes a rule; where a comment overrides the description, the comment wins and you note it
inline as `[per comment, {author} {date}]`.

Determine which repo each unit belongs to. If ambiguous, ask - do not guess. Dispatching into
the wrong repo wastes an entire worker.

Resolve the project through the registry. It supplies both the path and the posture:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Projects.psm1 -Force
$proj = Get-ProjectEntry -Name "<project name>"
[pscustomobject]$proj | Format-List name, path, rawMode, yolo, merge, family
```

**The `[pscustomobject]` cast is required.** `Get-ProjectEntry` returns a hashtable, and
`Format-List name, path, ...` does not project hashtable keys: without the cast it prints seven
empty `Name : <key>` blocks and no values, so the one moment you eyeball posture before
dispatching shows you nothing.

> **`$proj.yolo` is the string `'on'` or `'off'`, never a boolean. Always test it as
> `$proj.yolo -eq 'on'`.** A bare truthiness test is wrong: in PowerShell `if ('off')` is
> **true**, because every non-empty string is truthy. Writing `if ($proj.yolo) { ... }` treats
> every project as `+yolo` and silently skips both gates - the dispatch gate at Step 3 and the
> landing gate at Step 7 - on projects the user never granted autonomy for. There is no
> recovery from that; the work is already dispatched or already landed. Test the value, never
> the variable.

**`$proj.merge` is the same shape and takes the same test.** It is the string `'on'` or `'off'`,
it says only whether this repository's own green pull requests may be merged on the forge, and it
is `'off'` on every project that does not declare `+merge`. Test it as `$proj.merge -eq 'on'`.
Step 7 owns what it permits, and nothing before Step 7 reads it.

**An unregistered project stops the dispatch.** `Get-ProjectEntry` throws, and that is correct:
posture is never inferred, only read. Tell the user the project is not registered and offer to
import it with `/annex`. Do not guess a posture, and do not dispatch without one.

**`$proj.rawMode` is what was registered, and it is the field you route on.** For every flat mode
(`local-only`, `direct-PR`, `no-mistakes`, `review-only`) `$proj.mode` holds exactly the same value
and the two are interchangeable. They differ only for the policy: a `no-mistakes-prod-only`
project comes back with `rawMode` of `no-mistakes-prod-only` and `mode` of `no-mistakes`. That
`mode` is the most rigorous leg of the policy, a conservative fallback for mechanical callers - it
is **not** what the work ships as, and taking it at face value sends internal-only work through a
review gate the repo may not even have, stopping a dispatch at Step 1b that should have shipped
`direct-PR`.
<!-- rule:muster/resolved-mode -->

So when `rawMode` is `no-mistakes-prod-only`, classify this task's surface now: internal-only
tooling, automation, contributor or operator process and release work ships `direct-PR`, while
product-facing, mixed and uncertain work ships `no-mistakes`. Never infer internal-only from file
location or project name. Record the resolved mode and the one-line reason in the brief.

**Record the unit of work in the backlog before its brief is written.** Use the same `<id>` the
brief, the worker and `crew.json` will use, and run it from `$env:KINGSHAND_HOME` so `.tasks.toml`
resolves:

```powershell
Set-Location $env:KINGSHAND_HOME
tasks-axi add "<id>" "<one line>" --repo "<repo>"
```
<!-- rule:muster/backlog-before-brief -->

Ids are slug-shaped - letters, digits, `.`, `_` and `-`, with no spaces. Filing the item here is
what makes a unit of work visible before anything is dispatched, so do it even when the dispatch
gate is about to refuse it. `CLAUDE.md`'s Backlog contract owns why
[rule:claude/backlog-contract],
and `tasks-axi --help` owns
the flags.

## Step 1b - Preflight the review gate

This step applies only when the task's resolved mode is `no-mistakes`. A `direct-PR`,
`local-only` or `review-only` task has no review gate and skips straight to Step 2.

For a `no-mistakes` task, check the repo actually has a gate before promising one:

```powershell
Push-Location "<absolute repo path>"
& $env:KINGSHAND_HOME\tools\no-mistakes\no-mistakes.exe status 2>&1 | Select-Object -First 5
Pop-Location
```

`repo not initialized (run 'no-mistakes init' first)` means the gate has never been set up
there. Do not dispatch against it and do not let a worker run `init` itself - `init` writes git
config, a hook and a local bare repo, which is environment setup and outside any task's scope.
A worker that obeys its brief will stop and report the failure, wasting the dispatch.

Reaching this point means the gate was declined at import, or the posture was raised by hand
afterwards. `/annex` Step 4 offers initialisation at import time for exactly these two
postures, so this is the exception rather than the normal path.

Tell the user, and let them choose: run `no-mistakes init` in that repo once, or drop the gate
line from the brief for this dispatch. `init` touches no tracked files and is reversible with
`no-mistakes eject`, but it is still their repo's configuration.

**Then establish whether anything can report a check there, before promising a worker it can wait
for one.** The pipeline's `ci` step waits for checks, and it cannot tell "checks have not started
yet" from "checks will never exist" - so on a repository with no CI it waits forever. A run on the
kingshand repository sat on that step for over an hour and was found only because the King asked.

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Ci.psm1 -Force
$ci = Get-RepoCiStatus -RepoPath "<absolute repo path>"
"$($ci.status) - $($ci.detail)"
$ci.gateLine
$ci.briefLine
```

Three answers, and each one changes what happens next:

- `has-ci` - carry on. `$ci.gateLine` is the ordinary gate line, `$ci.briefLine` is the ordinary
  delivery line, and Step 2 uses both unchanged.
- `no-ci` - carry on, and **say so in one plain line when you tell the user what you are
  dispatching**. `$ci.gateLine` now carries `--skip ci`, so the step that would wait for a check
  nothing can report is never run, and `$ci.briefLine` tells the worker the pull request is where
  delivery ends. Do not offer to add CI to the repository: an absence is a
  decision somebody made, and this step makes it safe rather than reversing it.
  <!-- rule:muster/ci-preflight -->
- `unknown` - the question could not be settled: no `gh`, a remote this cannot see, an
  unauthenticated machine, a network that did not answer. **Say which, in one line, at dispatch
  time.** `$ci.gateLine` deliberately carries **no skip** here - a failed lookup is not proof that
  nothing reports, and skipping a step that may genuinely exist is a real reduction in what the gate
  checks. `$ci.briefLine` is the terminating one instead, because under uncertainty a worker that
  stops at the pull request loses at most a wait for a check the user can see on the forge anyway,
  while one told to wait for green loses an hour to checks that may not exist.

**Never substitute your own reading for the three answers, and never treat `unknown` as `no-ci`
when you report it.** The whole value of the check is that a failed lookup stays visibly a failed
lookup - `bin\Ci.psm1`'s header owns why, and it never converts one into an answer.

**On `no-ci` the answer is carried by a flag and not by a sentence, and that is the whole of the
fix.** A worker sitting on the `ci` step is inside the gate's own long-running call watching that
step - it is not reading its brief, so an instruction telling it to give up after fifteen minutes
reaches nobody. Three runs here measured exactly that: 224 seconds ending in a `cancelled` outcome
somebody then had to explain away, one more, and finally 48 minutes against a brief that said
fifteen. `--skip ci` removes the step instead. Anywhere a constraint has to hold while an agent is
inside a call like that, name the flag, the timeout or the guard that enforces it rather than
writing the constraint down and hoping.

Carry `$ci.gateLine` and `$ci.briefLine` to Step 2 verbatim. A preflight whose answer never reaches
the brief changes nothing at all, because the worker reads its brief and nothing else.

## Step 2 - Write a brief per unit of work

<!-- rule:muster/brief-contents -->
**Read the index for this project before you write anything.** It is at
`$env:KINGSHAND_HOME\data\index\<project>.md`, with kingshand's own operational files in
`$env:KINGSHAND_HOME\data\index.md`, and it is one line per durable file rather than the files
themselves - a page to scan, not a cost. Then **name in the brief, by absolute path and with an
instruction to read it in full, every file this task plausibly touches**, and say which source wins
where two disagree. Nothing else delivers them: a worker sees exactly one thing, its brief, so "it
is recorded" is not a delivery mechanism. A fully settled brand spec sat in `data\` naming itself
the input to the website brief while the site shipped without its logo, its favicon, its tagline or
its palette, because no brief ever named the file.

**`Read first` is a mandatory section of every brief**, and it is where those paths go. A
requirement that lives only in this skill reaches nobody: the worker never reads this file, it
reads the brief, so the slot has to be in the artefact. Write one line per file - the absolute
path, what it settles, and an instruction to read it in full - then the line that says which
source wins where two disagree. Where the index turns up nothing this task touches, say
`- Nothing beyond this brief - the index was checked and nothing in it applies.` rather than
dropping the section, so a brief that names no file is a decision someone made rather than a slot
someone forgot. Dispatch refuses a brief with no `## Read first` heading at all, before anything is
created - so a brief written before this section existed needs that one line adding before it can go
out.

**Where anything at all is indexed, that line is not optional, and it has to state both halves: that
the index was checked, and that nothing in it applies.** The line above is the one to copy, but the
wording is yours - dispatch accepts a paraphrase that states both halves, and refuses one that
leaves either out. Dispatch reads both indexes that could cover the work - the root `data\index.md`
and the project's own `data\index\<project>.md` - and refuses unless either a file is passed to
`-ReadPath` at Step 4 or the section states in one line that the index was checked and nothing in
it applies. The root index is not project-scoped, so it gates a repo the registry has never heard
of just as it gates a registered one, and it is where the settled files this exists to protect
actually sit. An empty section does not pass and neither does `- Nothing beyond this brief.` on its
own: a brief that says the index was checked is a decision, where a brief that says nothing is the
failure this whole mechanism exists to stop - a settled spec that sat in `data\` unread while the
site it described shipped without it. Reading the index is the first line of this step for exactly
that reason; the refusal is what stops a busy session skipping it.

**The standing files this project carries do not discharge this.** The criteria file goes to
`-ReadPath` on every brief for a project that has one, and dispatch attaches it,
`data\rules-<project>.md`, `data\checks-<project>.psd1` and the family's `data\families\<name>.md`
whether or not anyone passes them, so a gate that counted any of them would be one no dispatch could
ever fail again - worst of all the family's file, which would switch the gate off for every project
in the family at once. So dispatch knows it, discounting all four from the paths that satisfy this
refusal. Where one is the
only file this task touches, a line about the index still goes in the section beside it - but not
the literal one above, which would tell the worker there is nothing beyond the brief in the same
breath as handing it a file to read. Write what is true instead:

```markdown
- The index was checked; nothing in it applies to this task beyond the standing criteria above.
```

Dispatch accepts that because it states both halves, and the worker gets a section that agrees with
itself. Any other file you pass counts as it always did.

**Name the copy, not the original.** A worker can reach exactly two places: its own worktree and
the brief's own directory. A settled file at `data\<name>.md` is a sibling of `data\<id>\` rather
than inside it, so a brief naming it there tells the worker to open a file it cannot reach - the
original failure with one extra hop. Step 4 hands the original to `-ReadPath` and dispatch copies
it to `$env:KINGSHAND_HOME\data\<id>\read-first\<filename>`, keeping the file name exactly. That
is the path the `Read first` line names, and every path you write there goes to `-ReadPath` at
Step 4.

**Nothing checks that those two agree, so you are the one who has to.** Dispatch reads this section
for its heading and for the one line stating the index was checked, and for no path at all: the
paths reach it through `-ReadPath`, from you, in the same call. Write the section and the
parameter together, in one go, and the pair cannot come apart. A line naming the original at
`data\<name>.md` instead of the copy sends the worker to a sibling of the one directory it can
read, and a copy no line names reaches nobody - both are yours to get right at the moment you
write them.

**Substitute this work's own id, every time.** Briefs get written several at a time from one
template, and a `Read first` block carried over from the brief above it keeps the other unit's id -
`data\<other id>\read-first\<filename>` names a real file in a directory this worker cannot read,
and the file name still matches, so only the id gives it away.

Say in the same line what the copy is of, so the worker knows what it is holding and a later reader
can find the original. The copy is taken at dispatch and does not change afterwards, which is
exactly what the brief itself is.

Granting the original's own directory would be the shorter route and it is the wrong one: the
canonical settled file sits directly under `data\`, so that grant hands the worker every other
worker's brief and report, `king.md`, `learnings.md`, `backlog.md` and `projects.md`, and hands
them writable. Do not ask for it.

**Paste the project's standing criteria into the brief.** They live at
`$env:KINGSHAND_HOME\data\done-<project>.md` - one `-` bullet per criterion, each naming how it is
checked, and that one form is what every line of that file takes wherever it is written or read -
and they are what every change to that project is expected to meet whether or not this task's
ticket mentions them. Read the file, paste its lines into `## Standing criteria` unchanged, and
hand the same file to `-ReadPath` at Step 4 with a `Read first` line naming the copy, exactly like
any other settled file. Both, and for different reasons: the paste is in the artefact the worker is
judged against, so it is what gets complied with, and the copy is what a mid-task re-read reaches.
Where the file holds no criteria - it does not exist yet, or the fold-back has retired its last
line - write `- Nothing standing for this project yet.` rather than dropping the section, so an
empty list is a decision someone made. Key that on what the file holds and never on whether it
exists: a file retired down to nothing pastes an empty section, and a worker cannot tell an empty
section from one it forgot to work. Where the file is absent, also write no `Read first` line for
it and pass no `-ReadPath` for it either, because Step 4 refuses a brief naming a file that is not
there and the refusal costs a whole dispatch. Read the file every time even so, and never carry an
absence forward from the last brief you wrote: the fold-back at Step 6 creates it the first time a
gate finding generalises, so a project with nothing standing today has criteria the next dispatch
is expected to meet. Where a criterion is one this task deliberately sets aside, say so in
`Requirements` or `Unchanged` and in the `Intent` section the gate is handed - the brief wins over
the file, and a worker left to work out which source wins picks wrong half the time.
<!-- rule:muster/criteria-paste -->

**The standing rules are not pasted and not passed.** `data\rules-<project>.md` holds
context and vocabulary - tagging and casing, shorthand, folders never to touch, branch naming,
where a login is kept - and `annex` owns its format [rule:annex/rules-file]. Dispatch attaches it
by itself and names the
copy in the dispatch file Step 4 describes, so pass no `-ReadPath` for it and write no line for it.
Do not paste it into the brief and never ask the worker to report against it: it is reference, and
an `n/a` answered to "our tickets are tagged NG-" dilutes the self-check on the lines that are
really tested. **Read it yourself before you write the brief** - the copy goes to the worker, and
the ticket text is yours.

`data\families\<name>.md` goes the same way, for a project whose registry entry carries a
`+family:` token: attached by dispatch, never passed, never pasted, never reported against - and
read by you first for the same reason. **Never passed is enforced rather than asked for**: dispatch
refuses a `-ReadPath` naming that file, because it stages the copy under a leaf of its own and a
hand-passed second copy is the one nothing ever refreshes. The project's own file wins where the
two disagree, and the line dispatch writes says so, so nothing about that belongs in the brief
either.

Dispatch attaches `done-<project>.md` on the same terms if you did not pass it, which is a backstop
and not a reason to stop passing it: the paste above is what the worker is judged against, and it
is still yours to write.

**`Browser checks` is the one optional section, and it is optional both ways.** Leave it out
entirely unless this task changes something a browser renders and you can state what to look at -
most tasks change nothing of the kind, and a browser step nobody asked for is cost with no answer
attached. Where you do write it, load `witness` first, and then **hand the worker the two files the
step runs on rather than their names**: pass both
`$env:KINGSHAND_HOME\.claude\skills\witness\SKILL.md` and
`$env:KINGSHAND_HOME\bin\BrowserVerify.psm1` to `-ReadPath` at Step 4 and name both copies under
`Read first`, exactly as you would any other settled file. Naming them where they live is not
delivery - a worker reaches its own worktree and the brief's directory and nowhere else, and it
cannot load one of kingshand's skills at all - so a list of things to look at pointing at files
outside both sends it into a browser without the read-only boundary, the credential rule or the
record every check has to end up in, and the change comes back asserted, which is the one outcome
the section exists to prevent. Write both paths in that section resolved, the same way the report
path is: `$env:KINGSHAND_HOME` is often unset in a worker's session, so either path written
against it names no file at all, and the browser step dies on the first line of the procedure it
never read.

**Those copies do not discharge the index line.** Dispatch discounts them exactly as it discounts
the standing-criteria file, and for the same reason - every brief carrying browser checks passes
them, so they are evidence of nothing about this task. It also refuses the dispatch outright where
the section is there and either file was not passed, before anything is created, because a section
pointing at a copy that does not exist is the delivery failure this whole route was built to end. It is the one section in the template carrying a delete marker for that reason: every
other section stays in every brief, and this one arriving by accident is a browser step on a
migration. Give each line an id - `C-001`, `C-002` - because the worker copies those ids out
before it starts and the record answers on every one of them, which is what stops a check it never
reached going missing.

**`Background processes` is a fixed section of every brief, written as the template has it.** Any
server or long process a worker starts in the background is waited on through
`bin\Wait-BackgroundProcess.ps1` and nothing else, and a `failed`, `timed-out` or `unreadable`
result is reported with its evidence rather than retried silently. Dispatch copies the script beside
every brief and names the copy in the dispatch file, so pass no `-ReadPath` for it; write its path in
the section resolved, as the report path is. The script's hard limit is what bounds the wait, not
the worker's patience, which is why the worker runs it as a background command: a slow serve
outlasts the time limit on a foreground tool call. It sets no memory option, so **a project whose
serve needs a larger heap says how to start it in its own `data\rules-<project>.md`**, never in this
section. A helper once sat about 45 minutes on a server whose ready line it had missed
(`data\kh-worker-30s-process-check\report.md`).
<!-- rule:muster/background-wait -->

**`Sizing your checks` is a fixed section of every brief, written as the template has it.** A
worker runs the checks its change warrants rather than every check every time, and **the size is
read off the diff by `bin\Get-ChangeTier.ps1`, never judged by the worker** - left to judge, a
worker leans towards testing less. It sorts the changed paths into `style` (styling, markup, images
and copy only), `logic` (code in one area) or `shared` (shared code, a library, a manifest or
lockfile, build or environment configuration, a schema or migration, code across more than one
area, or code at the repository root, which no one area covers), and the highest any file
reaches wins. An empty or unreadable diff is reported as that, never as `style`, and runs
everything. What each tier runs is the project's `data\checks-<project>.psd1`, which you write,
index and keep: **its typecheck runs at every
tier**, `logic` adds the tests for the area touched, and `shared` names the full build and the full
tests. **A project with no checks file runs everything its rules already ask for at every tier**, so
nothing tests less than before the file existed. A `## Browser checks` section is never skipped,
whatever the tier. The worker may run more than its tier asks and never less, and `report.md` says
the tier, the files that decided it, what ran and what was skipped and why. Dispatch copies the
classifier beside every brief, attaches the checks file where there is one, and writes the one
command line with this work's base into the dispatch file, so pass `-ReadPath` for neither. The
script's header owns the patterns, the file's keys and the answer. The review gate's own steps are
not sized by this. Three two-line fixes once sat about two hours each behind a full build, the
full tests and a browser run (`data\kh-change-sized-checks\report.md`).
<!-- rule:muster/change-sized-checks -->

**`Cold review` is a fixed section of every brief whose Done-means block commits a change** -
`local-only`, `direct-PR` and the three `no-mistakes` blocks - and never of a `review-only` brief or
a read-only investigation. **A second helper reviews the change cold before it leaves this machine:
from what was asked and the diff alone, never from the implementing helper's report, notes or
reasoning**, because a reviewer handed the first helper's account of its work agrees with it.
Cold is enforced by what is staged rather than asked for: the reviewer is an ordinary dispatch whose
worktree is cut at the commit under review and whose brief directory holds the request, the diff
and its brief, and nothing else - the project's standing files arrive through dispatch as they do
for every worker, and the implementing helper's directory is never copied from or granted. The
request is the ticket text where the work came in as a ticket, and the brief's `Goal`,
`Requirements` and `Browser checks` sections otherwise. The reviewer works the checklist in its
brief template under Step 4's cold review, which is the one place it is written.
**Trivial changes skip it, and the skip is decided off the diff, never by a helper**: a `style`
or `logic` change under the project's `ReviewSkipLines` - a key of
`data\checks-<project>.psd1`, 20 changed lines where the file names none - skips, and the skip is
recorded with its reason where the helper's wait reads it; `shared`, unreadable or uncountable is
reviewed. `bin\ColdReview.psm1` owns the default and the decision. **The review runs in parallel
and ends in a hard wait**: the helper asks for it once its change is committed and carries on with
its own checks, and before the review gate, a push, a pull request or stopping on the branch it
waits through `bin\Wait-ColdReview.ps1`, which ends only on the result, the recorded skip, or its
time limit. It then fixes each blocking finding or says in `report.md` why not. **The reviewer
never starts a dev server**: its brief names the one already running for that repository to reuse,
and with none it does no browser check and says so. The same review runs on a teammate's pull
request and delivers only its findings. Pieces kept coming back from human reviewers that neither
the helper's own review nor the gate had raised (`data\kh-independent-review-layer\report.md`).
<!-- rule:muster/cold-review -->

Write `$env:KINGSHAND_HOME\data\<id>\brief.md`:

```markdown
# <id> - <one line>

## Goal
<what done looks like, 2-3 sentences>

## Read first
- `$env:KINGSHAND_HOME\data\<id>\read-first\<filename>` - <what it settles>, copied here from
  `<the original absolute path>`. Read it in full before you start. If you cannot read it, stop
  and report that rather than proceeding without it.
- Where this brief and <that file> disagree, <the one that wins> wins.

## Scope
Repo: <repo>
Touch: <paths or areas>
Do NOT touch: <explicit exclusions>

## Requirements
- <one atomic requirement per line, quoted from the ticket where possible>

## Unchanged
- <behaviour that must not change>

## Background processes
Any server or other long-running process you start in the background - a dev server, a watcher, a
build you have to wait for - is waited on through
`<the resolved KINGSHAND_HOME>\data\<id>\read-first\Wait-BackgroundProcess.ps1`, the copy dispatch
put beside this brief, and through nothing else: no sleep loop, no reading its output by eye. Send
the process's stdout and stderr together into one log file - a heap out-of-memory is written to
stderr - then run the copy as one background command with that log, the process's Windows id (from
`Start-Process -PassThru`, never Git Bash's `$!`), and the port
the process answers on or the line it writes once it is up - the script's own header lists every
parameter. It checks every 30 seconds and ends `ready`, `failed` with the line or exit that
says why, `timed-out` at its hard limit, or `unreadable`. Report anything but `ready` in `report.md`
with the line it printed; never restart the process and wait again without saying so there. It sets
no memory option: where a serve needs a larger heap, this project's rules file says how to start it.

## Sizing your checks
Your checks are sized to your change, and the size is read off the diff, never judged. Once your
change is made - before any build, test or browser run - run
`<the resolved KINGSHAND_HOME>\data\<id>\read-first\Get-ChangeTier.ps1` exactly as the dispatch file
beside this brief writes it, which carries this work's base and the project's checks file where
there is one. Run every command its answer lists under `run`, typecheck first; where it says
`runEverything`, run every check this brief and the project's rules ask for. You may run more than
it lists, never fewer, and a `## Browser checks` section below is never skipped. If your change
grows, classify again. In `report.md`, under `## Change size`, write the tier, the files that
decided it, each check run with its result, and each check skipped with the reason it gave.

## Cold review  <- delete this whole section on a review-only brief or a read-only investigation
A second helper reviews your change cold - from this brief's request and the diff, never from your
report - while you run your own checks, and nothing leaves this machine before its result is in.
Once your change is committed, run the request line under `## Cold review` in the dispatch file
beside this brief: it records your commit and returns at once. Request once. Then carry on with
your checks. Before you run the review gate, push, open a pull request or stop on the branch, run
the wait line as one background command and act on how it ends: `clear` - carry on; `findings` -
read `<the resolved KINGSHAND_HOME>\data\<id>\review-result.md`, fix each finding marked
`Blocks: yes` or say in `report.md` why not, and carry on without asking for a second review;
`skipped` - carry on. Anything else - `timed-out`, `unreadable`, `not-armed` - is not a result: do
not run the gate, push or open a pull request; write the line it printed into `report.md` and end
your turn. In `report.md`, under `## Cold review`, write how it ended and, for each finding, what
you did with it.

## Browser checks  <- delete this whole section unless the task renders something to look at
Read `<the resolved KINGSHAND_HOME>\data\<id>\read-first\SKILL.md` - the browser procedure, named
under `Read first` above - in full before you touch a browser tool. It owns how the browser is driven,
what you may not do to a live server, how a login is read, and the record each check below has to
end up in: every one of them answered by its id in `report.md`, verified, failed or not checked.
The module it tells you to import is beside it, at
`<the resolved KINGSHAND_HOME>\data\<id>\read-first\BrowserVerify.psm1`.
- C-001 <one thing to look at, stated as something observable in a browser>

## Standing criteria
<the lines of `data\done-<project>.md`, pasted unchanged>

## Intent
<the Goal in one line, plus every settled decision and standing criterion this task sets aside,
and why - this is the string the gate is given verbatim>

## Repeated findings
1. While you fix, keep a tally two ways: gate rounds by the file or component they landed in, and
   failed fix attempts per bug. The failed-attempt half applies whatever this brief asks of you.
   The round half applies only where the `Done means` block below has you run the review gate -
   where it does not there is no pass and no round to record, a report with no rounds in it is the
   right record rather than a missing one, and you never write a round for a gate you did not run.
   Where it does, the tally is kept as it happens rather than reconstructed at the end. Record every
   round in `report.md` as it lands - what it found and where - whether or not the tally ever reaches
   three, because that record is the only thing the standing criteria can be compared against once
   you are gone. Record the first pass even when it raises nothing, as `round 1: no findings`, so
   that a report with no rounds in it means the recording was skipped rather than that the gate was
   clean.
2. On the third round of findings in one component, or the third failed attempt at one bug, **carry
   on fixing every finding as normal.** Nothing here caps the rounds or lets you stop early.
3. Additionally write into `report.md` the tally, what each round or attempt found, and the design
   question: what keeps producing them - the component that goes on raising findings, or the bug
   that will not stay fixed - and what the alternative is. Whichever of the two triggers fired is
   the one to write up, and on a brief that runs no review gate the failed attempts are the only
   trigger there is. Say it in your final message too, so it arrives as a finding rather than a
   completion notice.

## Done means
<the block for this project's mode - see below>
```

With that file on disk, index it. Index the brief in the same step that writes it, so the two
cannot come apart - and never before it is written, or the index carries a line for a file that
was abandoned:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Index.psm1 -Force
Add-IndexEntry -Project "<project>" -Path "data\<id>\brief.md" -Summary "<the one-line title>"
```

**The Done-means block is generated from the resolved mode.** Use exactly one of these six - and
for a `no-mistakes` task, which of the three `no-mistakes` blocks is chosen by Step 1b's answer, not
by memory: there is one block per answer and they appear in the order `has-ci`, `no-ci`, `unknown`.

`local-only`:

```markdown
- Implemented and committed on this worktree's branch.
- Before you deliver - before you invoke the gate, push, open a pull request, or stop on the
  branch - work the `Standing criteria` section above line by line and record the result in
  `report.md`: for each line, `pass` with what you checked, `fixed` with what you changed, or `n/a`
  with the reason. A criterion you cannot check is a criterion to report, not to skip. Where
  `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it
  `n/a` naming the brief line that set it aside, and do not implement it.
- Stop on the branch. Do not push. Do not open a PR. Do not merge.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the work succeeded plainly with nothing surprising in it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping.
- Never mention Claude, AI, or an assistant in any commit message or file.
- If the repo cannot build, stop and say so plainly in your final message rather than
  reporting success.
```

`review-only` - review and report, land nothing:

```markdown
- Review what this brief asks you to review, in this worktree, and report it. Nothing else is
  delivered: do not commit, do not push, do not open a pull request, do not comment anywhere, and
  do not create or update a work item. Nothing this task produces lands or goes to a server.
- Leave the worktree as you found it. Revert any change you made to check something before you
  finish, so the copy holds nothing when it is cleaned up - what it taught you goes in `report.md`.
- Work the `Standing criteria` section above line by line against what you reviewed and record
  the result in `report.md`: for each line, `pass` with what you checked, a finding with where it
  is, or `n/a` with the reason. A criterion you cannot check is a criterion to report, not to
  skip. Where `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line:
  record it `n/a` naming the brief line that set it aside.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the review found nothing - say so plainly, and say what you
  looked at, so a clean review cannot be mistaken for one that never happened.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping.
- Never mention Claude, AI, or an assistant in any file.
- If you cannot read or run what you were asked to review, stop and say so plainly in your final
  message rather than reporting a clean review.
```

`direct-PR`:

```markdown
- Implemented and committed on this worktree's branch.
- Before you deliver - before you invoke the gate, push, open a pull request, or stop on the
  branch - work the `Standing criteria` section above line by line and record the result in
  `report.md`: for each line, `pass` with what you checked, `fixed` with what you changed, or `n/a`
  with the reason. A criterion you cannot check is a criterion to report, not to skip. Where
  `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it
  `n/a` naming the brief line that set it aside, and do not implement it.
- Push the branch and open a pull request against the default branch.
- Do not merge it. Report the pull request's full https:// URL in your final message.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the work succeeded plainly with nothing surprising in it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping.
- Never mention Claude, AI, or an assistant in any commit message, PR title, PR body or file.
- If the repo cannot build or the push is rejected, stop and say so plainly in your final
  message rather than reporting success.
```

`no-mistakes`, where Step 1b answered `has-ci`:

```markdown
- Implemented and committed on this worktree's branch.
- Before you deliver - before you invoke the gate, push, open a pull request, or stop on the
  branch - work the `Standing criteria` section above line by line and record the result in
  `report.md`: for each line, `pass` with what you checked, `fixed` with what you changed, or `n/a`
  with the reason. A criterion you cannot check is a criterion to report, not to skip. Where
  `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it
  `n/a` naming the brief line that set it aside, and do not implement it.
- Run the review gate from inside the worktree and fix what it parks:
  `no-mistakes axi run --intent '<the `Intent` section above, verbatim on one line>'`
  Single quotes, and keep them: that section names files, modes and postures in backticks, and in a
  double-quoted PowerShell string a backtick escapes the character after it, so the gate would be
  handed a mangled sentence and no error. Run the line in PowerShell and double any single quote
  inside the section - doubling is PowerShell's escape, and in a POSIX shell the same two
  characters close and reopen the string, so the apostrophe is deleted instead.
- A finding the gate classifies `ask-user` is a decision your brief does not settle, so it takes
  the `When you reach a decision your brief does not settle` bullet below - named by its text,
  because a bullet named by position points at whatever was inserted above it since. **Leave the
  run parked while you wait.** `axi run` returned at that gate rather than holding your terminal,
  so the run still owns the branch and every fix commit it has already made, and nothing is being
  lost by waiting. Do not abort it, do not start a second run, and never pass `--yes` - that flag
  decides ask-user findings itself with no escalation, which is the one thing you may not do. When
  the answer reaches you, apply it with `no-mistakes axi respond` on that same run and carry on.
- Drive the pipeline through to a pull request and report its full https:// URL when CI is
  first green. Do not merge it.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the work succeeded plainly with nothing surprising in it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping. **A finding the gate classified `ask-user` is
  never one of those.** Stating an assumption over one and carrying on is you answering your own
  ask-user finding, which is the one thing you may not do - write it down as the bullet above says
  and wait, however obvious the answer looks from here.
- Never mention Claude, AI, or an assistant in any commit message, PR title, PR body or file.
- If the repo cannot build or the gate cannot run, stop and say so plainly in your final
  message rather than reporting success.
```

`no-mistakes`, where Step 1b answered `no-ci`. Identical but for two lines, and both of them are
computed rather than chosen: the gate line carries `--skip ci`, so the step that would wait for a
check nothing can report is never run, and the `Drive the pipeline` line says the pull request is
where delivery ends. Both are named by their text and never by their position: bullets get inserted
above them, and an ordinal that has gone stale points a Hand at the wrong one:

```markdown
- Implemented and committed on this worktree's branch.
- Before you deliver - before you invoke the gate, push, open a pull request, or stop on the
  branch - work the `Standing criteria` section above line by line and record the result in
  `report.md`: for each line, `pass` with what you checked, `fixed` with what you changed, or `n/a`
  with the reason. A criterion you cannot check is a criterion to report, not to skip. Where
  `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it
  `n/a` naming the brief line that set it aside, and do not implement it.
- Run the review gate from inside the worktree and fix what it parks:
  `no-mistakes axi run --skip ci --intent '<the `Intent` section above, verbatim on one line>'`
  Single quotes, and keep them: that section names files, modes and postures in backticks, and in a
  double-quoted PowerShell string a backtick escapes the character after it, so the gate would be
  handed a mangled sentence and no error. Run the line in PowerShell and double any single quote
  inside the section - doubling is PowerShell's escape, and in a POSIX shell the same two
  characters close and reopen the string, so the apostrophe is deleted instead.
- A finding the gate classifies `ask-user` is a decision your brief does not settle, so it takes
  the `When you reach a decision your brief does not settle` bullet below - named by its text,
  because a bullet named by position points at whatever was inserted above it since. **Leave the
  run parked while you wait.** `axi run` returned at that gate rather than holding your terminal,
  so the run still owns the branch and every fix commit it has already made, and nothing is being
  lost by waiting. Do not abort it, do not start a second run, and never pass `--yes` - that flag
  decides ask-user findings itself with no escalation, which is the one thing you may not do. When
  the answer reaches you, apply it with `no-mistakes axi respond` on that same run and carry on.
- Drive the pipeline through to a pull request and stop there. Nothing reports a check on
  this repository, so your gate line carries `--skip ci` and the pipeline ends at its `pr`
  step with no `ci` step to wait on. Report the pull request's full https:// URL as
  delivered, say plainly that the `ci` step was skipped because this repository has no
  CI, and stop. Do not merge it.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the work succeeded plainly with nothing surprising in it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping. **A finding the gate classified `ask-user` is
  never one of those.** Stating an assumption over one and carrying on is you answering your own
  ask-user finding, which is the one thing you may not do - write it down as the bullet above says
  and wait, however obvious the answer looks from here.
- Never mention Claude, AI, or an assistant in any commit message, PR title, PR body or file.
- If the repo cannot build or the gate cannot run, stop and say so plainly in your final
  message rather than reporting success.
```

`no-mistakes`, where Step 1b answered `unknown`. Identical but for the `Drive the pipeline` line,
and **its gate line deliberately carries no skip**: a failed lookup is not proof that nothing
reports here, and skipping a step that may genuinely exist is a real reduction in what the gate
checks. The terminating line bounds the wait instead, which is all an unsettled question supports -
and it is the fallback wherever a skip cannot be passed at all:

```markdown
- Implemented and committed on this worktree's branch.
- Before you deliver - before you invoke the gate, push, open a pull request, or stop on the
  branch - work the `Standing criteria` section above line by line and record the result in
  `report.md`: for each line, `pass` with what you checked, `fixed` with what you changed, or `n/a`
  with the reason. A criterion you cannot check is a criterion to report, not to skip. Where
  `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it
  `n/a` naming the brief line that set it aside, and do not implement it.
- Run the review gate from inside the worktree and fix what it parks:
  `no-mistakes axi run --intent '<the `Intent` section above, verbatim on one line>'`
  Single quotes, and keep them: that section names files, modes and postures in backticks, and in a
  double-quoted PowerShell string a backtick escapes the character after it, so the gate would be
  handed a mangled sentence and no error. Run the line in PowerShell and double any single quote
  inside the section - doubling is PowerShell's escape, and in a POSIX shell the same two
  characters close and reopen the string, so the apostrophe is deleted instead.
- A finding the gate classifies `ask-user` is a decision your brief does not settle, so it takes
  the `When you reach a decision your brief does not settle` bullet below - named by its text,
  because a bullet named by position points at whatever was inserted above it since. **Leave the
  run parked while you wait.** `axi run` returned at that gate rather than holding your terminal,
  so the run still owns the branch and every fix commit it has already made, and nothing is being
  lost by waiting. Do not abort it, do not start a second run, and never pass `--yes` - that flag
  decides ask-user findings itself with no escalation, which is the one thing you may not do. When
  the answer reaches you, apply it with `no-mistakes axi respond` on that same run and carry on.
- Drive the pipeline through to a pull request and stop there.
  Checks may not report on this repository at all, so when the pipeline's `ci` step has been
  waiting more than fifteen minutes with no checks reported, report the pull request's full
  https:// URL as delivered, say plainly that no checks were reported, and stop. Do not sit on it.
  Do not merge it.
- Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish. This file is
  required every time, including when the work succeeded plainly with nothing surprising in it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of
  any kind. You are a background agent with nobody attached: there is no one to answer, and the
  run hangs until it is killed.
- When you reach a decision your brief does not settle, write the question into
  `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you
  would need in order to choose - then say so in your final message and end your turn. **Write it
  as prose, the way you would put it to a colleague at their desk.** Nothing parses the question
  you write here, so there is no heading to match exactly, no slug to keep and no marker to get
  wrong: the Hand reads what you wrote and records the decision itself. **Ending your turn is not the end of your work.**
  The answer comes back to you as an ordinary prompt and you carry on from there, so leave
  everything where it is: do not undo what you have done, do not pick a different task, and do not
  report the work as failed. When the answer reaches you, write down what was decided and what you
  did with it in that same file, and carry on. A second question later is just another question,
  written the same way.
- Where you can proceed on a stated assumption instead, do that: record the assumption in
  `report.md` and continue rather than stopping. **A finding the gate classified `ask-user` is
  never one of those.** Stating an assumption over one and carrying on is you answering your own
  ask-user finding, which is the one thing you may not do - write it down as the bullet above says
  and wait, however obvious the answer looks from here.
- Never mention Claude, AI, or an assistant in any commit message, PR title, PR body or file.
- If the repo cannot build or the gate cannot run, stop and say so plainly in your final
  message rather than reporting success.
```

Those two lines are `$ci.gateLine` and `$ci.briefLine` from Step 1b, and taking them from there
rather than retyping them is the point: the block and the preflight must agree, and only one of them
is computed from what the repository actually has. **Do not decide between the three blocks
yourself** - a repository with no workflow file may
still get checks from outside it, which is exactly the case a reading-by-eye gets wrong.

### With `yolo` off, a push-capable block stops before anything leaves the machine

Hard rule 2 [rule:claude/landing-authority] says nothing goes to a server until the user says so,
and a worker cannot ask - so the
brief stops it at the last local step, and the Step 7 gate, held before the push rather than after
it, is where the user answers. **`local-only` and `review-only` are untouched**: no Done-means
block above changes, because neither pushes or opens a pull request, so there is nothing here to
hold back and no separate confirmation exists for it. That is about this project's delivery and not
about everything it touches - a comment or a work item on a `local-only` project is gated by rule 2
like any other, and a `review-only` brief forbids both outright.

For a `direct-PR` task, replace the `Push the branch and open a pull request` bullet and the
`Do not merge it` bullet after it with this one:

```markdown
- Leave the work committed and stop there. Do not push, do not open a pull request, do not
  comment anywhere, and do not create or update a work item. Nothing this task produces goes to
  a server yet. Say in your final message that the branch is ready to go out.
```

For a `no-mistakes` task, replace the whole `Drive the pipeline` bullet - whichever of the three
Step 1b chose - with these two, and make the gate line above them `--skip push,pr,ci`:

```markdown
- Run the gate with `--skip push,pr,ci` so it stops at the last local step, and fix everything it
  parks. Do not push, do not open a pull request, do not comment anywhere, and do not create or
  update a work item. Report what the gate found and stop there.
- When you are told the push is approved, run the gate line again with the push hold lifted:
  <the gate line Step 1b chose, verbatim>
  <the `Drive the pipeline` bullet Step 1b chose, verbatim>
```

**Both of Step 1b's lines are carried into that second bullet unchanged, never dropped.** The
approved run is a full run and it reaches every step the gate line leaves in, so Step 1b's answer
still decides how the `ci` step ends - or whether there is one. That is why the bullet names the
gate line rather than saying "run it again without `--skip`": on a `no-ci` repository that sentence
would take `--skip ci` away along with the push hold and put the worker straight back inside the
wait the preflight removed. `$ci.briefLine` goes with it for the same reason - holding the push
back delays the CI wait, it does not remove it, and a brief that drops either line reinstates the
unbounded wait on exactly the repositories that cannot report a check.

Name the bullet by its text when you replace it, never by its position - bullets get inserted
above these and an ordinal that has gone stale points at the wrong one.

**The no-interactive-prompts rule is absolute, and it is there because a worker hung on it for
hours.** Worker `7372d875` called `AskUserQuestion`, drew a menu that said "Enter to select,
up/down to navigate", and waited five hours with nobody watching. herdr now recognises that state
and reports the worker `blocked`, so the hang surfaces in minutes rather than never - but being
able to see a hang is not permission to cause one. Answering a menu on the worker's behalf is a
recovery path that `rally` owns, and it spends a decision the user was never asked to make. The
worker was not misbehaving: it had loaded `inquest`, which told it to seek decisive evidence,
and asking looked like the way to get it. Reasonable behaviour, impossible situation. The
boundary is the same one the Hand lives under in reverse - workers never address the user -
so do not soften this back into advice, and do not add an exception for "just one quick
question". A question written into `report.md` reaches the user; a question drawn on a menu
never does.

**Resolve the report path fully before the brief is written.** Substitute both the real root and
the real id: write `$env:KINGSHAND_HOME\data\T-1001\report.md`, never the literal `<id>` and never a
`$env:KINGSHAND_HOME` the worker is left to expand. The worker is a separate process that may not
carry your environment, and a brief naming a variable it cannot resolve names no file at all. The
worker can already write there - the dispatcher lists the brief's directory in the worktree's
`.claude\settings.local.json` before the worker starts. Do not change the dispatcher to arrange
this, and do not try to pass it as a command-line argument: no arguments reach a worker at all.

**Say in the brief what the report must contain**, in a few lines each:

- what was done;
- what was decided and why, where a decision was not simply the brief;
- anything the worker could not do, and why;
- anything the next session would need in order to continue without asking;
- a `## Browser verification` block, where and only where this brief carries `## Browser checks`:
  the verdict line, then every check id that section listed with what was seen. Step 6 reads it,
  so a brief that asks for the checks asks for the block that answers them.

Keep it short and tell the worker so. A report that runs to an essay is as much a failure as no
report - the point is that a fresh session can pick the work up, not that the worker narrates.

The reason the file exists is that a final chat message is a session artefact. A worker's screen
dies with its pane, and its on-disk transcript is an unindexed log a later session has no reason to
search, so a finding that lives only in the worker's output is not recovered in practice.
`report.md` is kingshand state and survives teardown.

`--skip` has exactly two sanctioned uses on this path and nothing else may add one. The first is
`--skip push,pr,ci` with `yolo` off, per the section above, where the flags are what holds the push
back until the user has answered; registering `no-mistakes` consents to the full pipeline and
`+yolo` is the consent to run it unattended, so on a `+yolo` project those three flags never appear
at all. The second is `--skip ci` on the gate line of a `no-ci` brief, where Step 1b established
that nothing can report a check and the step would otherwise wait for one that cannot arrive -
which is why it is Step 1b that puts it there and never you. **No justification widens past its own
scope.** The `yolo`-off push hold is one sanctioned use of the flag and the `no-ci` skip is another,
and neither one licenses adding a step the other needed: a held run takes `--skip push,pr,ci`
because the user has not yet approved the push, and a `no-ci` gate line takes `--skip ci` because
nothing can report a check. Neither reason reaches a step beyond the one it is for. Adding any skip
for any other reason - to shorten a run, to get past a slow step, because CI looks unlikely to
report - is the misuse this line names. That last one is the near miss worth recognising in your own
reasoning: `no-ci` is proof and `unknown` is a guess, which is exactly why `unknown` keeps a
terminating sentence instead of the flag. Never remove the push prohibition from the `local-only`
variant, nor any of the `review-only` variant's prohibitions - no commit, no push, no pull request,
no comment, no work item.
<!-- rule:muster/skip-uses -->

**Say in `--intent` what this task deliberately sets aside.** You write that string, not the worker:
it is the `Intent` section of the brief, and the three `no-mistakes` blocks hand it to the gate
verbatim. Start from the Goal in one line and add to it the settled decisions and standing criteria
this work breaks, and why. Leaving the section to say only what the Goal says is how a set-aside
recorded in `Requirements` or `Unchanged` never reaches the gate at all.
`emgee-apex-design` named all seven of its settled decisions there and came back with engineering
findings only and no ask-user finding at all, where `kh-decision-carry` left a stale intent string
and the gate duly raised a finding against the mismatch.

**Never tell the review gate what not to flag.** That string says what the work is for; it never
says what the reviewer may not find. A wider intent is exactly where someone weakens the gate while
believing they are being helpful, and from outside the two are indistinguishable - a run that
raised nothing looks identical either way - so catch it in your own sentence rather than in your
motive. You are already doing it if you write "the prose assertions in `Docs.Tests.ps1` are
settled, do not raise them again", "the design notes in `docs\` are settled, so raise nothing
against them", "the King has already declined findings of this class", or "no linter is configured
here, so ignore lint". Each of those is a real decline from this repository's own gate history
turned into an instruction to the reviewer. Name the decision and the evidence for it, and let the
gate raise the finding anyway.

Rules about writing briefs, all learned the hard way:

**`Unchanged` is mandatory whenever the ticket states it.** Those lines are instructions not to
do the obvious thing, which is exactly why they get implemented backwards.

**Be literal about artefacts.** A worker told to "create a marker file" produced `MARKER.md`
when the brief asked for `WORKER_PROBE.md`. If an exact filename, route, or identifier matters,
state it exactly and say it is exact. Workers paraphrase anything left loose.

**Never leave a worker to hand-write something that reads an open-ended text format.** Anything
hand-written that parses, renders or normalises an open format has no last case, so it has no last
review round either. Two dispatches on two projects cost about 16 review rounds between them, every
round in both finding real defects, and both were spent on exactly that. The `## Read first` path
parser took six consecutive rounds, and `docs\2026-08-31-read-first-declared-not-parsed.md` says why
there was no seventh worth having: "there is no round after which the parser is finished".
`emgee-agent-crawlable` took about ten, four of them inside a hand-rolled Markdown renderer before
it was replaced by a library and the rest cleaning up after a swap made that late. Neither is an
enumeration failure - enumerating is what ends both, by showing the list has no end. So where you
already know a requirement reads an open format, say so in `Requirements` rather than leaving the
worker to find out at round six, and say what to do about it: take an existing library, or change
the requirement so the input is not open-ended.

**The `Repeated findings` section in the template is a report, never a cap.** Those ten rounds
found genuine defects every time, so a rule that stopped the fixing at three would have shipped
every one of them - what was actually wrong was a single design decision nobody questioned, and the
rounds were the signal that surfaced it. So the section adds writing and reporting to the worker's
job and takes nothing away from it: never soften **carry on fixing every finding as normal** into
permission to stop, and never put a round limit beside it. Its trigger counts failed fix attempts
on one bug as well as rounds of findings in one component, because three failed fixes is not a
failed hypothesis, it is the wrong architecture. The two actors it touches are gated differently and
conflating them is what turns the rule back into a cap. The worker's own fixing is never gated at
all: it keeps fixing at three rounds and at ten, and the only thing the tripwire adds is what it
writes down. Your own decision is the single place a round count can hold anything back, and only in
one case - deciding an ask-user finding under `petition`, withhold the Fix authorization and
escalate where the rounds show incremental corrections preserving a questionable abstraction rather
than closing independent defects. Where they were closing independent defects it is ordinary
convergence: a bare count of three is not an escalation on its own, so authorize the Fix on the
finding's own merits and send the design question to the user beside it. That is the whole rule
about repeated findings and this is the only place it is stated - `petition` step 7 points here
rather than keeping a second copy.
<!-- rule:muster/repeated-findings -->

**A requirement that names a mechanism carries the fact it rests on.** `kh-dispatch-index-gate`'s
brief said to gate on a project's own index. The worker built exactly that, then found that
`data\index\` does not exist at all while `data\index.md` holds real entries, so the gate as
built "would have refused nothing, ever" - correct to the letter, and it had to be widened;
`docs\2026-08-30-data-index.md` owns that record. Where the fact is yours to read - `data\`,
`state\`, the registry - check it and write it into the brief. Where it is inside the project, hard
rule 1 [rule:claude/workers-do-the-work] says a worker checks it, so write the requirement as a
premise to verify before building to
it rather than as a settled fact.

## The review surface

<!-- rule:muster/review-surface -->
Both gates render to Lavish and then wait in it, and so does anything else that puts a decision in
front of the user. **This section is the only statement of how that surface is opened, watched and
answered in.** Step 3 and Step 7 carry their own render command and point back here, and so do the
other skills that render.

Open the session, then arm the poll, in that order:

```powershell
$env:LAVISH_AXI_PORT = '4388'
lavish-axi <file>
lavish-axi poll <file>
```

`poll` on its own fails with `No active Lavish Editor session for this file` / `NOT_FOUND`; the
bare `lavish-axi <file>` call is what opens the session that `poll` then waits on.

**Every decision is rendered to its own file name, and no two share one.** A session is keyed by
the file's absolute path and an ended one is kept for good, so a reused name is a path that opens
nothing once they have ended a session on it, and a poll left armed from an earlier decision sits
on the same session as this one and can drain the answer meant for it. **The session is what
decides, not a judgement about how many decisions there are: while it is open, anything rendered
to that file is a revision and keeps the name, and a new name is for a session they have ended.**
Lavish reloads the revision in the window they are already looking at.

**A session the user ended from the browser is not reopened.** That same open call refuses and
explains why rather than reopening uninvited, so a refusal there is the tool working and never
something to retry. `--reopen` is for when they ask for further review or something needs their
eyes, and it is never a way around the refusal. **A new decision belongs on a new name, not on a
reopened path** - reopening is not inert, because the session carries its old side-chat history
and its untriaged layout warnings across, so they would open the second decision's page showing
the first one's conversation. Reach for `--reopen` only where a fresh name is not available.

`poll` long-polls and stays silent until they send. That is expected - do not treat a slow return
as a hang, do not kill it, and do not poll in a loop. Keep it in the foreground by default and let
it return the feedback directly to you. A background poll is allowed only through a harness-native
tracked background job whose completion is guaranteed to wake this same session, never through
`&`, `nohup`, `disown` or any detached process. **Do not tell the user the artifact is being
monitored until that wake path is live.**

### Reading a result is what shuts the surface down

**The instant a poll delivers anything, they are locked out of sending until you reply or
re-arm.** Their feedback, a fatal artifact failure, or both in one return - it makes no difference
which, because the surface reads any delivery as you having gone off to work. Both buttons go dead
on a page that otherwise looks entirely normal, with no banner saying why. That is the reported
symptom: not a message falling into a void, but a page they cannot type into. A poll that delivers
nothing - killed or timed out - is the other half and the only one where a message really is lost
on nobody: the buttons stay live and the banner tells them nobody is listening. Either way the fix
is the same, and it is the same instant: **re-arm at that instant, before you act on what the
result said** - not after the work is done, and not once you have something worth replying with.
One call does both:

```powershell
lavish-axi poll <file> --agent-reply "<your answer to what they just sent>"
```

That displays your answer in the side chat and waits again. **It answers what they just sent and
nothing else** - hard rule 6 [rule:claude/escalate-real-decisions] still forbids narrating
progress, and a running commentary in the
side chat is that rule broken on a different surface. A bare `poll` re-arms too but leaves them
looking at silence they sent into, which is the reported symptom rather than the fix. Where there
is work to do before they can answer again, that re-armed poll is the harness-native tracked
background job above; where there is nothing to do but wait, it is the foreground one.

**Re-arming stops once that decision is settled and its work is closed out.** The poll belongs to
one decision, so an answered one left armed is a job still waiting to wake this session over
something already done, and a fleet's worth of them accumulates one gate at a time. Stop the
background job it was running in - the session itself needs nothing done to it.

**A poll that was killed or timed out is just re-run - queued feedback is never lost.** So
anything they sent while nothing was watching is still waiting for the next poll to collect, and
re-running is the fix rather than asking them to send it again. A session restart is the ordinary
case: it takes the background job the poll was running in with it, and the answer is that same
re-run.

**`poll` needs the gate file's absolute path, and after a restart nothing has told you what it
is** - the gates render under a timestamped name, so there is no fixed one to type. Find it by
taking the newest `*-land.html` in `data\<id>\` for a landing gate, and the newest
`*-<ids>.html` in `data\_dispatch\` for the ids the backlog says are awaiting dispatch, then
re-run the poll on that path. Match on the ids rather than on the date alone: nothing clears that
directory, so with two gates outstanding the newest file is one of them and the other is stranded.
That search is for the surfaces the session-start digest cannot name. Its `RE-ARM:` section already
prints the absolute path of every one still holding something nobody collected, so where a surface
is named there, poll the path it gives rather than hunting for it - `CLAUDE.md`'s Recovery section
owns which ones it can name and which it cannot [rule:claude/recovery].

**A return whose session has ended is the one with nothing to re-arm**, and `Send & End` is only
the commonest way to reach that state - ending the review without sending anything reaches it too.
Whatever final feedback there was is still delivered once, and after that response polling stops.
Re-arming anyway is the mistake this rule invites: the reply is written into the chat of a closed
session nobody will read, the poll returns the same ended result at once, and the rule that just
fired says re-arm again. The session is not reopened uninvited to carry it either. **Where that
return carried no feedback at all, the decision is still open and now has no surface**, so put it
in chat rather than leaving it on a page nobody is watching.

**An `artifact_failures` return on a session that is still open is the surface failing, not the
session ending, and it is re-armed.** It is a delivery like any other, so it locks their sending
too, and the session being open is what makes re-arming worth doing: it unlocks them and gives the
poll something to wake on. Repair the artifact and re-arm on the same file - Lavish live-reloads
it once the repair is saved, so the session is not reopened and `lavish-axi <file>` is not run
again. Where the same failure arrives on a session that has ended, the rule above wins and polling
stops: repair the artifact, confirm it renders, and put the decision in chat. Chat is also where
it goes while the artifact cannot be repaired at all.

**Only the user's own sent feedback is an answer.** A return carrying none of it agreed to
nothing and settles nothing, whatever else it says. Read for the sent feedback being there rather
than for a field naming why the return arrived: a rule made of the non-answers somebody thought of
passes every one nobody did, and every field it would name belongs to a tool that owns its own
meaning.

**Their feedback being there is what makes a return readable, not what makes it a yes.** It has to
answer the question the gate asked before anything acts on it - they can send from that page for
reasons of their own, and none of those is approval.

The reverse is the one that costs a decision. **`ended_by: user` arrives alongside their feedback
whenever they answer and end in one go, and that is an answer** - so read it as one, rather than
dropping a decision because the session it came from is closed.

Lavish binds to 127.0.0.1, so every one of these surfaces is unreachable when the user is away
from the machine. If they say they cannot open the link, put short content directly in chat and
ask which surface they want for long content rather than rendering another unreachable page.

## Step 3 - Gate one: approve the dispatch

<!-- rule:muster/dispatch-gate -->
**This gate is skipped when the project is registered `+yolo`.** In that case write the brief,
say in one line what you are dispatching and why, and go straight to Step 4. With `yolo` off,
which is the default, render the gate and wait.

**The test is `$proj.yolo -eq 'on'`, and nothing else.** `yolo` is the string `'on'` or `'off'`.
`if ($proj.yolo)` is true for `'off'` as well, because a non-empty string is truthy in
PowerShell - it would skip this gate on every project and dispatch work no one approved.

**While `parley` is loaded, this gate is asked as a line in chat rather than rendered.** That is
hard rule 5's own exception [rule:claude/chat-short-render] and `parley` owns it in full: the line
names the project, the change
and what the worker will do, and only the user's answer to it is consent to dispatch. The gate is
not skipped and the approval is not assumed - what changes is the surface. A dispatch that cannot
be judged from one line is not quick, and `parley` says to end the mode and render under the rest
of this step rather than shrink the decision to fit.

Build one section per unit of work, one item per requirement, then render:

```powershell
$gate = "$env:KINGSHAND_HOME\data\_dispatch\$(Get-Date -Format 'yyyyMMdd-HHmmssfff')-<ids>.html"

$sections = @(
  @{ heading = '<id> - <repo>'; items = @(
      @{ id='R-001'; text='<requirement>'; detail='<source>'; badges=@(); flag=$false }
  )}
)
& $env:KINGSHAND_HOME\bin\Render-Review.ps1 -Title "Dispatch: <ids>" -Subtitle "<n> workers" `
    -Sections $sections -OutputPath $gate

$env:LAVISH_AXI_PORT = '4388'
lavish-axi $gate
lavish-axi poll $gate
```

**One file name per decision is `## The review surface` above, and this is what it looks like
here.** The stamp runs to milliseconds because two decisions raised in quick succession - two
unrelated ids gated one after the other - land inside the same second. The directory stays
`data\_dispatch\`; only the name varies.

**Both commands, in that order**, and everything that follows the first return - replying in the
surface, re-arming the poll, what an ended session means - is `## The review surface` above.

Only the user's own sent feedback is consent to dispatch.

When `$proj.yolo -eq 'off'`, dispatch nothing until they approve. If they change a brief, rewrite
it and **render again over the same `$gate` file while that session is still open** - Lavish
live-reloads it in the window they are already looking at, exactly as a repaired artifact is.
A new name is for a gate whose session they have ended, and only then: rendering a revision to a
new name beside a live one leaves them two gates for one decision, and an approval sent in the
stale window comes back as consent to a brief that no longer exists. None of this gate binds a
`+yolo` project - there the brief is written, the one line is said, and Step 4 follows.

## Step 4 - Dispatch

One worker per brief:

```powershell
$r = & $env:KINGSHAND_HOME\bin\Dispatch-Worker.ps1 `
        -RepoPath "<absolute repo path>" -Name "<id>" `
        -BriefPath "$env:KINGSHAND_HOME\data\<id>\brief.md" `
        -ReadPath "<original absolute path 1>", "<original absolute path 2>"
```

**`-ReadPath` takes the ORIGINALS of exactly the files that brief's `Read first` section names,
and nothing else.** It is a list: one quoted path per file, separated by commas. Two paths inside
one pair of quotes are one string naming no file, and dispatch refuses it.

Dispatch copies each one to `$env:KINGSHAND_HOME\data\<id>\read-first\`, which is the path the
brief already names, because that directory is the only place outside its worktree a worker can
read. Drop the parameter only when the section states there is nothing to read.

Every refusal comes before anything at all is created, so a mistake here costs nothing to fix.
There are thirteen, and each is refused by name: a usage window already past the threshold, a
`-Base` naming a `worktree-*` branch, a `-Base` git cannot resolve in the repository, a brief
with no `## Read first` section at all, a brief that passes no `-ReadPath` and does not say the
index was checked when anything at all is indexed - and neither the standing files this project
carries nor the browser procedure counts towards that one, per Step 2, which owns the rule - a
brief carrying a `## Browser checks` section that passes no `-ReadPath` for the browser procedure
or for the module it imports, a path that does not exist, a directory where a file was meant, a
`-ReadPath` naming the family's own shared file, which dispatch attaches itself, two different
files whose names would land on top of each other in the staging directory, a standing file that
exists and cannot be opened, a directory sitting where a standing file belongs, and a dispatch
file beside the brief that dispatch did not write or cannot write to. A dispatch with
`-InCheckout` adds the checkout's own refusals on top, all of them before anything is created
too, and the dispatcher's header lists them.

**The usage one is the only refusal here that can be absent rather than raised.** Every one of the
other twelve is about something this dispatch knows exactly - a path it was handed, or the base ref
it was told to use; that one is about a number a headless probe reports, and a reading that could
not be taken warns and dispatches rather than blocking. The one exception is a window held at its
limit, which refuses with no current reading behind it - `vigil` owns why
[rule:vigil/refusal-near-limit], and
relaying whichever of the two you get is the whole of what it asks of you.

**Dispatch confirms the worker has taken its start prompt** - its input box empty and the worker
working, within seconds - and `startPrompt` on its result names what it saw, `taken` on the
ordinary path. It refuses only for `(UNSENT)`, `(BLOCKED)` and `(GONE)`, with the outcome in
capitals, and that refusal comes after the worker and its worktree exist: read the worker's screen
and load `rally`. For `not-started` or `unreadable` it returns with a warning and `startPrompt`
naming the outcome, because the worker exists and may still start: record it and arm its watch as
usual, and name the outcome to the King in one line.
**Never send the brief again**: a second copy would be submitted as a second prompt.
`bin\Herdr.psm1` owns the outcomes and the one Enter it may resend.

**Dispatch attaches the standing files itself and names them in a file of its own - it never
edits your brief.** `data\done-<project>.md`, `data\rules-<project>.md` and
`data\checks-<project>.psd1` are staged whenever they exist, keyed off the project the registry
resolves from the repo path, and `data\families\<name>.md` with them where that project's entry
carries a `+family:` token. A line naming each copy goes under `Read first` in
`data\<id>\brief.dispatch.md`, the dispatch file beside the brief, which the worker's start prompt
names beside the brief - the family's last of the four, saying in so many words that the project's
own file wins where the two disagree. An `-InCheckout` dispatch puts its checkout warnings there
too, and every dispatch names the copy of the background-process wait it stages beside the brief
[rule:muster/background-wait] and the copy of the change classifier with the command line that runs
it [rule:muster/change-sized-checks]. It names the copy of the cold-review wait with its two
command lines as well [rule:muster/cold-review]. It writes no line for a file you passed
yourself - that one you already named - and the file is composed afresh on every dispatch, so
re-dispatching adds nothing. Retire one of those files and re-dispatch the same ticket, and its line
goes and dispatch deletes the copy, so removing a standing file is enough to stop it reaching a
worker; taking the `+family:` token off the entry retires the family's file the same way. Every
dispatch writes the file, because the wait is named on every one. **Do not read the dispatch
file and do not edit it**: the brief you wrote is exactly what you approved, and anything you open
is context you pay for again on every call.
<!-- rule:muster/dispatch-file -->

**Dispatch does not read the paths out of the brief's prose, and nothing may make it start.** An
earlier version did, comparing what it parsed there against `-ReadPath`, and it cost six review
rounds without reaching a last bug - a path in prose can be absolute or relative, forward or back
slashed, quoted or bare, contain spaces, sit inside a sentence or wrap across a line, and two of
those rounds refused correct briefs over paths nobody had written. You write the brief and you make
this call, so you already hold the list. Passing it here is the whole mechanism.

**A brief written before the `Read first` section existed will be refused**, which is the intended
behaviour rather than a migration problem: the un-dispatched briefs already on disk name no settled
file, and that is the fault, not the refusal. Add the section before dispatching one - one line of
`- Nothing beyond this brief - the index was checked and nothing in it applies.` where it turns up
nothing this task touches.

The staged copies and the dispatch file are not indexed, and that is deliberate rather than an
oversight: each is derived from files the index already lists at their own paths, so
`Get-IndexableFiles` excludes `read-first\` and a `.dispatch.md` beside its brief, and the drift
count stays about files nothing has recorded anywhere.

Then record it:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Crew.psm1 -Force
$s = Import-CrewState -Path $env:KINGSHAND_HOME\state\crew.json
Add-CrewWorker -State $s -WorkerId $r.id -Ticket "<id>" -Kind "<ticket|adhoc>" `
               -Repo "<repo>" -Worktree $r.worktree -Branch $r.branch -Base $r.base `
               -PaneId $r.paneId -Brief "$env:KINGSHAND_HOME\data\<id>\brief.md"
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

**A re-dispatch of a worker id already recorded is re-recorded with `Set-CrewRelaunch`, never
added** - `Add-CrewWorker` refuses the id and says so, and `bin\Crew.psm1` owns which base the
record keeps:

```powershell
Set-CrewRelaunch -State $s -WorkerId $r.id -Worktree $r.worktree -Branch $r.branch `
                 -Base $r.base -BranchCut $r.branchCut -PaneId $r.paneId
```

Then mark the backlog item started, so the queue and the workers agree on what is under way:

```powershell
Set-Location $env:KINGSHAND_HOME
tasks-axi start "<id>"
```

**`Start-RecordedWorker` in `bin\HandVerbs.psm1` runs this as one call** - Step 2's brief index,
the dispatch, the record or re-record, `tasks-axi start` and, while the King is away, the journal
entry - and stops at the first step that fails, naming it and the steps that ran. Its warnings
come back in `.warnings`, to relay as below.

**The worker id is now chosen, not discovered.** It is the `-Name` you passed, and `$r.id` gives
it back so the recording above does not change shape. There is no before-and-after listing to diff
and nothing to look up: use `$r.id` and never invent a second identifier for the same worker.

Pass `-Base $r.base` every time. It is the ref a first dispatch cut the worktree from, and the
landing gate in step 7 diffs against that same ref. **Which ref that is belongs to
`bin\Resolve-BaseRef.ps1`'s header, and nothing here restates it**; it is not always the default
branch, because a repository can declare a separate integration branch that every pull request
targets. The dispatcher confirms whatever it returns with `git rev-parse --verify` and refuses
rather than inventing a name that would resolve to nothing at the gate.

**Where a repository integrates on a feature branch, name the base for that task with `-Base` on
the dispatcher.** It is for the case the declaration cannot cover: an epic branch several tickets
land on before it merges, which nothing may write into the repository's own tracked file because
that line would be wrong the moment the branch merges. Pass it and the resolver is not consulted at
all; leave it off, which is the ordinary case and what you do unless the King has said otherwise,
and the base is resolved from the repository exactly as before. The value you pass is the branch
point and the base recorded for step 7, one string doing both jobs. Dispatch checks it before
anything is created and refuses two ways - a `worktree-*` name, on its name alone, because going
around the resolver must not go around its guard, and a ref `git rev-parse --verify` cannot confirm.
Neither creates anything, and both name the ref.

**On a re-dispatch the dispatcher's base and the branch point can disagree, and the record keeps
the branch point.** Re-dispatching a ticket whose branch survived does not branch again - the
branch point is whatever the earlier dispatch chose - while the base is resolved fresh, so
`$r.branchCut` comes back false and `Set-CrewRelaunch` keeps the base already recorded. Step 7's
`$w.base` is therefore the ref the branch was cut from, even after the repository has declared an
integration branch or a different `-Base` was passed the second time.

**Relay any warning that call prints.** Base resolution warns when it could not honour a
repository's declared integration branch, or honoured it only as a local copy, and each warning
says which ref the worker was based on and what to do - `bin\Resolve-BaseRef.ps1`'s header owns
what it may claim. On a `+yolo` project nothing else stops to show it, so an unrelayed warning is
work landed against a stale base. One line to the user naming the branch and what was used instead.

**A dispatch that names its own base warns every time, and that one is not about resolution at
all.** Naming a base skips the resolver, and with it the only thing that says out loud when the
branch point and the pull request target have come apart - so the dispatch most likely to have them
apart would otherwise be the quietest one. The warning fires whatever the repository declares,
because the target is decided from `pr.base_branch` on the default branch, or from that default
branch itself, and neither is the ref you named unless somebody has already pointed it there. Relay
it the same way, and say which branch the pull request has to target before step 7 lands anything.

The dispatcher passes the brief by path, not by value. Keep it that way. Long text does now
survive the trip intact - a 3,374-character prompt arrived whole - but a path is one line, it does
not have to survive anything, and the brief on disk stays readable after the worker is gone.

**Then arm a watch on that worker, before you say anything to the user.** Nothing else in this
skill wakes you when a worker finishes. Step 5 goes quiet and Step 6 tells you what a finished
worker looks like, but only this watch's completion brings you back to look:

```powershell
& $env:KINGSHAND_HOME\bin\Watch.ps1 delivery <worker id>
```
<!-- rule:muster/arm-watch -->

**Arm `delivery` on a worker whose brief runs the review gate, and `worker` on every other.**
`worker <id>` watches the worker until it needs you. `delivery <id>` does the same and then, when
the worker settles, reads the gate run on its branch: a run still going is watched to its park or
its end, because a worker that hands its run to a background shell and goes back to its prompt
reads settled within seconds while nothing watches the gate. `gate <id>` watches that run alone,
until it parks or ends. Each takes the worker's worktree and branch from `state\crew.json`, so the
command is one id long. **`report <id>` waits for the worker to write `data\<id>\report.md`** - the
file changing after the watch was armed, never what it says - so arm it instead of polling the file
by hand.

**The command prints nothing while it waits and exactly one line when it ends** - the outcome in
capitals, the evidence, and `Next:` with what to do. That line is the whole report, and
`bin\Watch.psm1` owns every outcome and its wording; nothing here restates it. **Never write the
wait out by hand again**: an inline script costs several hundred characters of your context per arm,
paid again on every later call, and the line carries every field the old script printed.

**The watch is built on a guarded wake, `Wait-HerdrAgentProgress`, and never on `Wait-HerdrAgent`
directly** - nor is any wait you write yourself outside it. The raw
wait returns on herdr's own classification, and that classification is wrong in both directions:
a worker sitting on an unanswered menu was measured reporting `idle`, then `done` minutes later
while a genuinely finished worker reported `idle`. Since the raw wait matches `idle`, `done` or
`blocked`, it wakes you claiming completion for a worker that is waiting on a person. Both guarded
wakes re-read that worker's live screen before they answer, so `awaitingInput` is the screen and
not herdr's word for it, and `settled`, `state` and `awaitingInput` mean the same thing in either.

**`Wait-HerdrAgentProgress` also watches whether the work is advancing, which is a different
question from whether the worker is alive.** Liveness answered both of last week's failures
wrongly: a worker that handed its work to a background pipeline and returned to its prompt read
`done` within seconds, so the wait fired on a completion that had not happened, and the same night
a worker whose work was genuinely finished read `working` because stray text sat in its input box.
The signal it watches instead is the worker's own screen with the elapsed timer and token counter
normalised out - which needs no knowledge of what the worker was sent to do, and still catches a
review gate parked on one step, because a gate prints its own step transitions onto that screen.

**That fixes the second failure and not the first, so read the wake rather than trusting it.** A
worker that stops advancing is now reported, whatever state word it carries. A worker that has
genuinely stopped and one that has handed its work away and gone quiet look identical to anything
watching from outside, and no wait can tell them apart - so this one carries the worker's final
screen out with the wake instead of pretending to. **`state=done` is a state word, not a delivery.**
Read `last:` before you report anything as finished, and where it does not show the work actually
done, read the screen with `Read-HerdrAgent` and check `report.md` on disk. Step 6 is where that
check belongs and it is not optional.

This is an event, not a poll. Both wakes block inside herdr until the worker stops,
and return the moment it does. Nothing here sleeps in a loop and nothing re-reads state on a
timer; if you find yourself writing a `while` loop around `Get-HerdrAgent`, you have rebuilt the
thing this replaced. The progress wake samples the screen once per minute between those blocks,
because "nothing happened" is not an event anything can push at you, and so does a worker watch
holding on a worker idle on its own background shells, because herdr's wait returns at once there.

- Run it as **one harness-tracked background job**, never with `&` and never as a detached process.
  Its completion is what wakes you; an untracked process wakes nothing and you will not notice it
  finish any more than you noticed the worker.
- Arm **one watch per dispatched worker**. Three workers means three watches, each with its own id.
  A brief carrying `## Cold review` adds its `review` watch beside that one, as the cold review
  below says.
- `BLOCKED` is a wake reason, not a working state. A worker that goes `blocked` is sitting on an
  interactive prompt it cannot get past on its own, and it needs the user - surface it immediately
  and load `rally`. This is the failure that cost five hours of silence, and catching it is the
  main thing herdr bought. The line says `BLOCKED` off the worker's own screen, whatever its state
  word says, and only for a prompt still up after a confirmation window `bin\Herdr.psm1` owns.
- **`STALLED` is a wake reason too, and it is not a completion.** It means nothing on that worker's
  screen has changed for the minutes the line names, against a threshold of twenty, which is long
  enough that a slow step is not it - a review pass on kingshand has legitimately taken 38 minutes
  while printing its progress the whole way. Tell the user what the work has stopped on, how long
  it has been there, and what it was last seen doing - the line's `Last seen:` carries that - then
  load `rally`, which owns what happens next. **Do not act on a stall on your own**: a wrong
  automatic action on a stalled worker is worse than a late human one, and nothing in the wait
  recovers anything by design. Raise the threshold with `-StallMinutes` on the watch for work
  genuinely quiet for longer; never lower it under fifteen, where slow steps start reporting as
  stalls and a false alarm reaching the King costs more than a silent one.
- **A line saying the watch was blind means exactly that, not that the worker is fine.** The
  screen could not be read - usually a pane too narrow to render, the same defect that blinds the
  blocked-worker guard - so no stall can be claimed either way. Check it with
  `Test-HerdrAgentReadable` and say plainly that you cannot see the worker rather than reporting it
  healthy.
- **A line quoting text in the input box is not the worker's output and not a question for you.**
  It is text sitting in that worker's input box that nothing here sent, and a bare Enter would
  submit it as though the Hand had written it. **Never submit it and never clear it** - quote it,
  say which worker it was on, and load `rally`, which owns what happens next.
- **`UNSENT` is a turn that ended over text the worker has not taken, and it is never a
  completion.** Its input box holds text, or a paste went in seconds ago - often the prompt you just
  sent, not yet started on. Re-arm the watch once; if the same text is still in the box after that,
  the bullet above applies.
- **`WAITING ON SHELL` is a turn that ended on background shells of the worker's own, and it is
  never a completion.** The worker parks on its own long run - a test suite, say - and carries on
  when it finishes, while herdr reads it `done`. The watch waits through that itself, so this line
  means its clock ran out with the shells still going. Re-arm the watch, or arm `report <id>`.
- **`GONE` means herdr has no such worker any more.** That is not a timeout and not a
  stall: the process is not there. It is confirmed by a second read and by the server still
  answering, so neither one transient error nor a server that is down produces it. Load `rally` and
  reconcile before anything else, and never remove its worktree first.
- **`WATCH FAILED` is the watch failing, not the worker.** Either herdr kept answering
  instantly instead of blocking for its slice, or the server stopped answering at all, so the wait
  gave up rather than spinning silently or claiming the worker had vanished. The worker is probably
  still alive and now unwatched: check the server with `Test-HerdrServer`, re-arm the watch, and say
  in one line that you lost sight of it rather than reporting it healthy.
- **Never arm the wait immediately after submitting a prompt without accounting for stale state.**
  A worker reads `idle` for a moment after its prompt is submitted, so a wait armed on `idle`
  alone can return instantly and report a completion that never happened. The dispatcher hands
  back a worker that has already been given its brief; if you submit anything further yourself,
  wait for `working` first - `Watch.ps1 steer` does both [rule:muster/steer-and-watch].
- If the watch comes back `NO OUTCOME`, re-arm it. A timeout says nothing about the worker;
  assuming it is fine is how the silence starts again - not settled is the absence of an outcome,
  never an outcome of its own.
- **Never promise to report back without arming this first.** Saying "I will report when they are
  done" with no armed watch is exactly the defect this exists to prevent - three workers reached
  their reports and nothing came back to read them. If for any reason the watch cannot be armed,
  tell the user plainly that they will need to ask.

Tell the user one line per worker that dispatch happened, then stop talking.

### The cold review

`muster`'s cold review rule above owns why and when [rule:muster/cold-review]; this is the doing.
**For a brief carrying `## Cold review`, arm `& $env:KINGSHAND_HOME\bin\Watch.ps1 review <id>`
beside its first watch.** It ends `REVIEW REQUESTED` once the helper records its commit, and then
the whole review is one call:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\ColdReview.psm1 -Force
$c = Start-ColdReview -Worker "<id>" -RepoPath "<repo>" -Base "<the base recorded for <id>>"
```

Add `-RequestPath` naming a file holding the ticket text where the work came in as a ticket, and
`-ServerPort` where a dev server for that repository is already running - the only server the
reviewer may use. Dispatch warns that the reviewer is based on the commit this call names; that is
expected, because a reviewer raises no pull request. `$c.line` says what happened. **`SKIPPED`**
means the skip and its reason are recorded where the helper's wait reads them, and there is nothing
more to do. **`DISPATCHED`** means a reviewer is running as `<id>-review`: record it from
`$c.dispatch` exactly as any worker is recorded above, with no backlog item of its own, and arm
`Watch.ps1 worker <id>-review`. **`Start-RecordedColdReview -Worker "<id>" -RepoPath "<repo>"`
from `bin\HandVerbs.psm1` makes the call above and that record in one**, reading the base
recorded for the helper. When it settles with its report written, hand the findings back to the
helper waiting on them:

```powershell
Complete-ColdReview -Worker "<id>" -Project "<project>"
```

Then clean the reviewer up as Step 8b cleans up `review-only` work, with `Remove-WorkerCopy` on
`<id>-review`, so it does not hold a dispatch slot while its helper gates. **Its helper's cleanup is
the backstop:** the helper's own cleanup at Step 8b, or close-out at Step 8a, cleans up a reviewer
still there, and `bin\Teardown.psm1`'s header owns when the reviewer is left alone instead. **Never
write the helper's
result yourself**: a report with no verdict line is refused by name, and the fix is to prompt the
reviewer to add one. A helper whose wait ended without a result has stopped by its brief, and reaches you as
a blocker at Step 6.

**The same review runs on a teammate's pull request**, and it delivers only its findings. Fetch the
pull request's branch, save its ticket text to a file, and call it with a review id of its own:

```powershell
$c = Start-ColdReview -Name "<review id>" -RepoPath "<repo>" -Base "<its target branch>" `
                      -Head "<the fetched head>" -RequestPath "<the ticket text file>"
```

It never skips - the King asked for it by name. Record it and arm its `worker` watch as above, and
when it settles relay `data\<review id>\report.md` as findings, then clean it up as Step 8b cleans
up `review-only` work - it has no helper to go with. Nothing is pushed, posted or
commented: putting any of it on the pull request is a separate action hard rule 2 gates.

**The reviewer's brief is composed from the block below and nothing else, and the checklist in it is
written here and nowhere else.** `bin\ColdReview.psm1` reads the fenced block under the marker line,
fills its `{{...}}` values, and writes it beside the staged request and diff, so editing this block
is how the checklist changes.

<!-- cold-review-brief -->
```markdown
## The review
Review one change cold, the way a careful colleague reviews a pull request, and write what you find
to one findings file. You review from what was asked and the diff alone: you are not given the
implementing helper's report, notes or reasoning, and you do not go looking for them.

## Read first
- `{{REQUEST}}` - what was asked: the ticket text, or the Goal and Requirements the change was made
  against. Read it in full.
- `{{DIFF}}` - the change, as git's diff from `{{BASE}}` to `{{HEAD}}`. Read it in full.
- The project's standing files the dispatch file beside this brief names. Read them in full.
- The repository's own contributor guidance, in your working copy - contributing notes, agent
  instructions, style guides and lint configuration, wherever it keeps them.
- Nothing beyond these: a cold review reads only what is staged for it, so the index was checked
  and nothing in it applies.

## Scope
Your working copy is the repository at `{{HEAD}}`, the commit under review. Read any file in it to
judge reuse and fit. Do not build, run tests or start a server - the implementing helper runs those
- and change nothing.

## The checklist
Work every line against the change, in this order.
1. **It does what was asked and nothing it was not.** Every requirement in the request is met by the
   diff, and every change in the diff traces back to the request.
2. **Reuse.** Where the change adds a service, component, helper or utility, look for one the
   repository already has that does the job, and name it.
3. **The project's own rules and contributor guidance** - the standing files and the repository's
   guidance above.
4. **The coding standards the project states** - naming, structure, error handling, tests - and not
   your own taste where it states none.
5. **Simplicity.** The least complex change that does the job: no layer, option, abstraction or
   generality nothing asked for.
6. **A browser check where something renders and the request has browser checks** - the line under
   this list says whether this review has one.
7. **Re-check every blocking finding independently before you raise it.** Read the code again from
   the other side - the caller, the test, the request line it answers - and drop a finding you
   cannot confirm rather than raising it as a maybe.

{{BROWSER}}

## Findings file
Write `{{REPORT}}`, and nothing else. Its first line is `verdict: clear` when you raise nothing, or
`verdict: findings` when you raise anything. Then one entry per finding:

    ### F-1 <one line>
    - Where: <file and line>
    - What: <what is wrong>
    - Why it matters: <the consequence>
    - Blocks: yes | no

After the findings, say in one line for each checklist item what you checked, so a clear verdict
cannot be mistaken for a review that never happened.

## What you deliver
- Review, and write the findings file. Nothing else is delivered: do not commit, do not push, do not
  open a pull request, do not comment anywhere, and do not create or update a work item.
- Leave the working copy exactly as you found it.
- Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of any
  kind. You are a background agent with nobody attached: there is no one to answer.
- Where something is unclear, state your assumption in the findings file and carry on.
- Never mention Claude, AI, or an assistant in any file.
- If you cannot read the request or the diff, write `verdict: findings` with one blocking finding
  saying so, and stop.
```

**A `fief` session's warm worker is dispatched with `-InCheckout -Branch` and recorded with
`-Session`**, and every later fix reaches it as a prompt rather than a dispatch - `fief` owns that
[rule:fief/warm-worker].

## Step 5 - Quiet, and status on request

Between dispatch and completion, say nothing unless a worker is blocked, a worker has stopped
advancing, something needs a decision only the user can make, or the user asks.

**Quiet means no narration, not no monitoring.** The Step 4 wait stays armed the whole time and
its wake is not narration - it is the completion you promised to report. Going quiet is never a
reason to skip arming it, cancel it, or ignore what it returns.

When they ask:

```powershell
& $env:KINGSHAND_HOME\bin\Get-CrewStatus.ps1 | Format-Table -AutoSize
```

This is an update, so it takes the update shape from `CLAUDE.md`'s Escalation and etiquette
section [rule:claude/message-shape]: current state, what the user owes, one concrete next action.
Keep it to what changed.
Render it only if they must choose between workers rather than simply read where things stand -
length alone is not the test.

## Step 6 - Completion

**No state is proof that a worker finished.** herdr's classification was measured on this machine
calling a worker sitting on an unanswered menu `idle`, and calling that same still-blocked worker
`done` minutes later while a genuinely finished worker read `idle`. A state read as completion is
how a worker waiting on a person gets told it is done, torn down, and reported as delivered.

**A worker is finished when all three of these hold, and never on fewer:**

1. the watch from Step 4 came back settled - its line opens `SETTLED`, or `IDLE WHILE GATE RUNS`
   for a worker whose gate run ended after it did;
2. it is not awaiting input - the line did not say `BLOCKED`, which is read off the worker's live
   screen rather than taken from herdr's word for it;
3. `$env:KINGSHAND_HOME\data\<id>\report.md` exists.
<!-- rule:muster/completion-test -->

The third is kingshand's own evidence and it is the one that carries the weight. Every brief
requires the worker to write that file before it finishes, and every brief forbids it from opening
an interactive question, so a worker that reached the end of its brief left a report behind. The
first two only say the worker stopped.

Re-read both before declaring anything, because the wake may be minutes old:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Herdr.psm1 -Force
Get-HerdrAgentState -Name "<worker id>"    # `blocked` when the screen shows a prompt, whatever herdr says
Test-Path "$env:KINGSHAND_HOME\data\<id>\report.md"
```

**A settled worker with no report is suspicious, not finished.** Do not advance it, do not tear it
down, and do not summarise it as complete. Read its screen, say plainly to the user that the one
instruction you can check the worker against was not followed, and treat the rest of what it
claims with the same suspicion.

**`blocked` is not finished, and it reaches the user immediately.** It means the worker is sitting
on an interactive prompt it cannot get past, which its brief forbade it from opening. Do not run
this step against it, and **never answer that prompt blindly** - the choice on it is the user's,
so tell them what the worker is asking and what the options are, and get their answer first -
surface it to the user now and load `rally`. The one exception is `regency`'s `A worker is blocked
on a prompt` [rule:regency/blocked-prompt], which alone says when a personal project's prompt is
answered while he is away.

**`idle` alone is not a completion signal, and neither is `done`.** Claude Code returns to its
prompt box when a turn ends, so a worker that has said everything it is going to say reads `idle`
- exactly like a worker that has just started and been given nothing, and exactly like one holding
a menu open that herdr failed to classify. Read the three facts above, never the word on its own.

**A worker parked on a decision passes all three and is not finished either.** Its turn ended
cleanly, so it has settled; nothing is drawn on its screen, so it is not awaiting input; and its
brief made it write the file, so the report exists. What separates it from a delivery is not in
that file at all - **it is `waiting_on` on the worker's own record:**

```powershell
$rec = Get-CrewWorker -State $s -WorkerId "<id>"
$rec.waiting_on        # the key of the hold carrying its decision, or $null
```
<!-- rule:muster/parked-route -->

**Inside this step the worker's record is `$rec` and never `$w`.** `$w` is the name a wake object
takes wherever one is still held in a script - a re-armed wait of your own, or one `rally` arms -
so binding the record over it leaves a later read of the wake returning `$null` under normal mode
and throwing under `Set-StrictMode`. Two objects, two names. The rule is this step's alone: Step 7
and Step 8 bind the record to `$w` with no wake object in scope, and neither is a collision to go
and tidy.

**The field is set or it is not, and there is no third value. A null means no park has been
recorded on this record, and never that there is nothing to answer; set means it parked, and the
field names the hold carrying what it parked on.**
`Import-CrewState` gives every record the field whether or not it was saved with one, so absent
and null are one case rather than two. **It is written on the turn the worker parks and never
cleared**, so it keeps naming that hold for the rest of the worker's life - a worker that was
answered and carried on still carries the key of the decision it was answered on.

**Whether that decision is still outstanding is not this field's to say, and nothing here restates
it.** The hold answers it, and the hold is the source of truth: open and the worker is waiting,
closed and it is answered, with the `answered:` or `declined:` note `decree` requires on the close
saying what was decided. Two sources, each owning its own half. `decree` owns the hold's lifecycle
and `petition` owns who may answer it:

```powershell
$key = $rec.waiting_on
if ($key) {
    Set-Location $env:KINGSHAND_HOME
    tasks-axi show $key --full
    Select-String -Path data\done-archive.md -ErrorAction SilentlyContinue `
      -Pattern "(?m)^\s*-\s*\[x\]\s*$([regex]::Escape($key))\s+-"
}
```

**The `if ($key)` is the same guard the other two copies of this lookup carry, and it is not
decoration.** A null pointer hands `show` an empty argument, and that is not a lookup that came back
empty - it is a command that never ran: `error: Missing id`, `code: VALIDATION_ERROR`. Read past the
guard it looks like a failed read of a key, when there was no key to read. A worker that has simply
never parked would send the Hand chasing a record that never existed, and the archive line beside it
matches nothing either, so nothing on screen says which of the two it was.

**`NOT_FOUND` from `show` is not an answer on its own - a closed hold gets pruned out of the
backlog.** `tasks-axi done` moves everything past `done_keep` into `data\done-archive.md`, which
the tool itself never reads back, so a decision answered long enough ago is missing from every
`tasks-axi` command while its record and its `answered:` note sit in that file. The archive is the
second line of the lookup for exactly that, and only a closed hold is ever archived - so a key
found there is answered, and a key in neither place is a record that has gone missing rather than
a decision nobody made.

**Every archive read is anchored to the whole key on its own entry, never a bare substring.** The
archive renders one entry per line, and a key the route looks up was a hold, so its entry carries
the hold suffixes too: `- [x] <key> - <title> (done <date>) (hold: <reason>) (hold-kind: <kind>)`,
with the `answered:` note on the continuation line below it. The anchor reaches none of that, and
a bare match for `t-100-copy` finds `t-100-copy-length` in it - so an unregistered decision reads
as answered, and at the teardown a record that has gone missing reads as one that is fine. That is
the same delimiter mistake the work-id enumeration below already refuses, and the anchor is what
refuses it here. `[regex]::Escape` is not decoration either: a key may carry a `.`, which is a
wildcard unescaped.

**So the order is fixed. After the three facts, read the pointer - and unless it names a hold that
is still open, read `$env:KINGSHAND_HOME\data\<id>\report.md` before you may treat that worker as
a delivery:**

```powershell
Get-Content "$env:KINGSHAND_HOME\data\<id>\report.md" -Raw
```

**A null says no park has been recorded on this record, and nothing more.** It does not say the
report names no decision - the field is only ever written by a Hand who read that report, so on a
first park it stays null until somebody looks. Skip that read and a parked worker passes the three
facts, takes `gating`, and is landed and torn down with its question answered nowhere.

**A pointer naming a closed hold does not excuse the read either.** It says the decision it names
was answered; it does not say this wake is a delivery, because a steered worker goes back to work
and can reach a second decision its brief does not settle just as easily as the first. The report
is what tells those apart. **The one wake that needs no report read is a pointer naming a hold
still open** - that worker is waiting rather than delivering, and the rest of this step is about
it.

**This replaced a heading the Hand used to read out of `report.md`, and the replacement was
deliberate.** `docs\2026-09-04-parked-decision-route.md` carries the evidence and what a future
change must not undo. The report still carries the question and the reasoning, which is what prose
is good for; it stopped being where the system reads whether.

**Where the report names a decision the worker's brief did not settle and no hold of this worker's
covers it, that is `decree`'s trigger and nobody has pulled it yet.** A first park reaches it with
a null pointer and a second with a pointer naming the closed hold of the decision before it; both
are the same trigger, and both end with the pointer naming the new hold. `decree` owns what never
becomes a hold at all, and a call the worker settled for itself inside `petition`'s reversibility
test is among them - filing that one asks the King about a choice nobody needed him for.

**Look up every hold this work already has before registering anything - the closed ones as much as
an open one.** Registering the hold and writing the pointer are two commands and a session can end
between them, so a null pointer over a report naming a decision has two causes: nobody registered
it, or somebody did and the pass ended before the pointer went in. And the pointer is a link to the
current decision rather than a log of them, so a worker parked twice names only its second while
the first stays durable as its own closed hold carrying the answer it was given. `decree` prefixes
every key with the work id precisely so the queue answers both, and the queue is the only place
they are answered - do not go back to the report for a key:

```powershell
Set-Location $env:KINGSHAND_HOME
$work = "<work id>"
$keep = "^tasks\[|^\s*$([regex]::Escape($work))-"

$held = tasks-axi list --state held --fields 'hold_kind,hold_reason'
if ($LASTEXITCODE -ne 0) {
  $held; throw "held lookup failed - establish why before registering anything"
}
$held | Select-String -Pattern $keep

$done = tasks-axi list --state done --fields 'closed'
if ($LASTEXITCODE -ne 0) {
  $done; throw "done lookup failed - establish why before registering anything"
}
$done | Select-String -Pattern $keep

Select-String -Path data\done-archive.md -ErrorAction SilentlyContinue `
  -Pattern "(?m)^\s*-\s*\[x\]\s*$([regex]::Escape($work))-"
```

**Quote the field list, and every field list.** PowerShell reads a bare `hold_kind,hold_reason` as
a two-element array and hands the native command one space-joined token, which `tasks-axi` refuses
with `VALIDATION_ERROR` and no rows at all - so the lookup returns nothing and the Hand reads it as
no hold covering the decision, then files a second one. `hold_reason` is the whole point of this
line, because `decree` makes that reason the thing that says whose question an open hold is.

**Capture each read and check its exit code before filtering, because a failed lookup must never
read as an empty one.** `tasks-axi` prints its error block on stdout, not stderr, and exits
non-zero, so a filter applied straight to the pipeline swallows the failure and leaves output
byte-identical to a queue that genuinely holds nothing. The paragraph above is then exactly what
happens: the Hand reads no hold covering the decision and files a second one, against a queue that
never answered. Surface the tool's own output and stop the lookup - a read that could not get its
evidence names the failure rather than passing for an answer.

**Let the `tasks[` header through with the matched rows.** The row is seven values - `id`, `state`,
`kind`, `repo`, `title`, `hold_kind`, `hold_reason` - and `kind` sits beside `hold_kind` while
`title` sits beside `hold_reason`, so a headerless row can only be read by counting commas.
Miscount once and `task` reads as the hold kind, so a captain hold looks like something else and the
open branch below is skipped, or `title` reads as the reason and `decree`'s test for whose question
the hold is [rule:decree/coverage-test] cannot be applied at all.

**The `N` in that header counts the whole listing for that state, not the rows matching this work
id.** It is computed before the filter runs, so a header with no rows beneath it means no hold under
this work whatever number it carries - `tasks[2]` over nothing is two holds in the queue and none of
them this work's. A state holding nothing at all prints no `tasks[` line either, so both an empty
listing and a filtered-out one are the same conclusion reached two ways, and neither is a hold.

**The archive line is not optional, for the reason the pointer read-back names**: a hold pruned out
of the backlog is invisible to `list` and still answered, and skipping it is how a decision the
King settled last month reads as one nobody ever made.

**Match on the work id followed by its delimiter - `<work-id>-`, never a bare prefix.** Keys are
composed `<work-id>-<slug>`, so a bare prefix match for `T-100` also returns every `T-1001-` hold,
which on the open branch below would point this worker at another work's live decision and steer it
on an answer that was never about it. The delimiter is already guaranteed by the composition
`decree` requires, so matching on it costs one character.

**Read from each hold what it covers.** A decision the report names that no hold under this work
covers is the trigger above. **A decision a closed hold already covers is answered** - however long
ago, and whoever gave it - so it is neither registered again nor read as a question the worker
answered itself. Filing it a second time puts it to the King twice and writes a second `answered:`
note asserting an authorisation nobody gave.

**Where an open `--kind captain` hold covers the decision the report names, point the record at that
same key rather than filing a second one.** What selects it is coverage and never its merely
existing under this work id: an open hold belonging to another of this work's decisions is not this
worker's, and pointing at it leaves this decision unregistered while steering an answer into a
worker that asked something else. `decree` owns that test [rule:decree/coverage-test] and what to
do where coverage cannot be
established. `add` under an existing key changes nothing, so replaying it is safe and the pointer
ends up naming the hold that already exists. File a second key and the King is asked the same
question twice, while the first is orphaned with no pointer naming it and nothing that will ever
close it.

**Do not replay `hold` on a hold that is already open.** It is a write, not a no-op - `decree`'s
mechanical facts say what it does [rule:decree/hold-replay] - and it overwrites the reason with
whatever the replay passes.
That reason is the only thing recording whose question the hold is, so a boilerplate replacement
leaves a correctly escalated decision looking like a pass nobody can classify, and it freezes until
somebody establishes why. The hold is open and its reason is already right: leave it alone. Where
something does have to be re-run on it, pass back both the reason and the `--kind` it already
carries rather than a new reason and no kind - an omitted kind is written as `-` rather than left
alone, and a captain hold that stops being one drops off the surface built to show him what needs
him.

Register the decision there, and record the key it was registered under in the same turn:

```powershell
Set-CrewWaitingOn -State $s -WorkerId "<id>" -HoldKey "<the key decree registered it under>"
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

**That read is a person reading a question rather than a check parsing a file, and it is the same
read the fixed order above requires - not a second one.** It is not counted, and it is not "once
per worker": a worker steered past one decision can reach another, so the rule is the condition the
order already states, which is every wake where the pointer does not name a hold still open. From
there the pointer and its hold carry the state between them, so a restart, a compaction or a
session that dispatched nothing reads two recorded values instead of re-deriving one from prose.

**Proceeding on a stated assumption is not a worker answering its own question - every brief grants
that hatch and tells it to record the assumption in `report.md` and carry on rather than stopping.**
So a report naming a decision the brief did not settle is not on its own a breach, and reading it
as one stalls delivered work by a worker that followed its instructions exactly. What decides it is
which side of `petition`'s reversibility test the call sat on. **That test is stated there and not
restated here**: a call whose being wrong is cheap to undo was the worker's to take on a stated
assumption, and one that was not - a delete, a cost, something security-sensitive, a material
widening of what the work was accepted to deliver - was never an assumption to make. That is a
park, and the worker should have stopped for it.

**A worker that resolved a call on the far side of that test, with no hold ever registered for it,
answered its own question - and its brief forbids that outright.** Establish that first, from what
the report actually claims: the two read identically on the page until the test is applied to the
call itself, so the test is the work rather than a formality. Then load `rally`, and read
everything else it claims with the same suspicion a missing report earns. Do not register that
answer afterwards to make the record tidy: filing it durably asserts that somebody with the
authority gave it.

**A worker waiting on an open hold is idle rather than hung**, and costs nothing where it is - the
review-gate run it left parked keeps the branch and every fix commit already made. **Do not set
`gating`, do not close the backlog item, and above all do not tear it down.** Teardown ends the
process holding that parked run, and the answer then has nowhere to go.

**Load `petition` before answering it - whatever the posture, and whether or not the King is at
the machine.** It owns who may decide this and by what test, including the test that applies when
he is away, and it is the only place that test is stated.

**`decree` owns the hold from its reason to its closing note, and nothing here restates any of
it.** Read the hold under the key the pointer names, and take it as that skill describes: what an
open hold with no note means and how its reason tells the two causes apart, what the closing note
has to carry, and that the dependent work is blocked before the hold closes. Both branches are
registered there - an answer he still owes and an answer you gave in his stead - because neither
survives this session in chat or in a return digest.

**Where you are answering it, the block and the closing note go in before the send, not after.**
An interruption is not a rare case here - the session can end at any point - and the order decides
what a later session finds. Close first and it finds a closed hold the worker has not been told
about, which sends the answer on once. Send first and it finds an open hold the worker has already
acted on, which puts the same question to the King a second time. `decree` owns the sequence
itself, block before close [rule:decree/operating-sequence].
<!-- rule:muster/answer-route -->

With the answer in hand and recorded, send it to the worker and watch it again, as one call, run
as one background job like every other watch:

```powershell
& $env:KINGSHAND_HOME\bin\Watch.ps1 steer <worker id> '<the decision, and the reason for it>'
```

**Steer a worker with `Watch.ps1 steer` and never as a send followed by a separately armed wait.**
It sends the text exactly as given through `Send-ConfirmedSteer` from `bin\HandVerbs.psm1`, and
only where that saw the text taken - the box empty and the worker read working - runs the same
wait as `Watch.ps1 worker` and prints that wait's one line. Where the text was not taken it prints
one line naming why and waits on nothing. **Add `-Delivery` wherever Step 4 would arm `delivery`**
- a worker whose brief runs the review gate - and the wait is `Watch.ps1 delivery`'s instead, so a
steer always ends in the watch Step 4 gives that worker. The pair was two acts, and the second went
missing repeatedly while this step said to arm it; one call cannot lose half of itself.
<!-- rule:muster/steer-and-watch -->

`rally` owns the steer itself [rule:rally/steer] and says why an unchecked one is not a steer at
all. Three things
about this one in particular. The send is refused outright when that worker's input box already
holds text this session did not write - the wake reported `promptBox`, so you already know, and
`rally` owns what to do about it [rule:rally/input-box-text] rather than `-AllowNonEmptyBox` being
reached for here. And **the
worker is working again the moment the answer lands, so the wait that woke you is spent** - the
steer's own wait is the re-armed Step 4 wait, and a worker resumed with nothing watching it is the
silence this whole layer exists to prevent.

**The steer's wait starts only once the confirmation has read the worker working.** Step 4's
`Never arm the wait immediately after submitting a prompt without accounting for stale state`
bullet owns why, and this steer is the case it names: the worker still reads `idle` for a moment,
so a wait armed on the send would come back at once claiming a completion over a worker that has
not started on the answer yet. **A `NOT STEERED` line is the answer not landing, or not knowably
landing - do not report either one as a delivered answer.** Read the screen and check what the
worker is actually doing, and load `rally` where the screen cannot tell you, rather than sending
the answer again or arming a wait over a worker that may never have taken it.

**The pointer is not cleared here, or anywhere, ever - there is no verb for it.** It named this
decision before the answer and it names it afterwards; the hold's own close is what records that
the answer was given, and that record outlives the worker. Clearing it would put two opposite
meanings on one null - a worker that never parked, and a worker that parked, was answered and
carried on - and those need opposite handling, so a route that cannot tell them apart either loses
a question nobody registered or refuses finished work and asks the King the same thing twice.

**A closed hold does not by itself say the worker was told.** The close goes in before the send, so
an interruption between the two leaves an answered decision the worker never heard - and the
report is what tells that from a steer that landed. Where it does not show the worker acting on
the decision, take the worker's condition from `rally` and send that note's answer once. Do not
decide it again: it is answered, and a worker told to decide the same thing twice does the work
twice.

**This pass ends at that re-armed wait, and nothing below it runs on this one.** The stage stays
exactly where it is - waiting was never a stage, so there is nothing to put back - you go quiet as
Step 5 describes, and the next wake re-enters this step from the top against the state as it is
then. Reading on from here would carry facts gathered before the answer was sent into a `gating`
the worker has not earned - it started working again seconds ago - and on a `+yolo` project Step 7
would then diff and land a worktree that is still being written to.

With all three confirmed and no hold of this worker's still open, **set its stage to `gating`** -
the implementation is done and the work is waiting on the landing gate at Step 7. Say so in chat as
an update: what finished, that the landing gate is now theirs, and the one next action. Keep it
short because there is little to say, not because a line count says so:

```powershell
Set-CrewStage -State $s -WorkerId "<id>" -Stage 'gating'
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

```
T-1001 gating - acme-web, 3 files, review clean
```

If the summary needs more than that, it is a gate rather than a notification - render it and
use lavish instead.

Do not set `ready` here. `ready` belongs to Step 8a's close-out and means something narrower:
the push is confirmed and the worker has been torn down. Keeping the two apart is what lets a
later status query tell "waiting on the landing gate" from "closed out", and stops it re-entering
Step 8a against a worktree that no longer exists.

**Read `$env:KINGSHAND_HOME\data\<id>\report.md` first. It is the primary record of what the worker
found**, and its brief required it. Unlike a chat message it is kingshand state, so it is still
there in a fresh session that dispatched nothing:

```powershell
Get-Content "$env:KINGSHAND_HOME\data\<id>\report.md" -Raw
```

**A missing report is itself worth reporting.** It means the worker did not follow its brief, so
say so to the user rather than quietly falling back - and treat everything else that worker
claims with the same suspicion, since the one instruction you can check it against was ignored.

**A brief that asked for browser checks needs a report that answers them.** Where you wrote a
`## Browser checks` section into this brief, the report has to carry a `## Browser verification`
block answering every check id that section listed. A report without one is the same failure as a
missing report and gets the same treatment: say it to the user and do not advance the work on the
worker's word. **Read the verdict on that block and relay it as a finding.** `failed` means the
change is broken in a browser and `not verified` means part of it was never exercised - neither is
a completion notice, both reach the user in this step whatever the project's posture, and only
`verified` across every declared check is a browser step that passed. The whole capability exists
so a change nobody exercised cannot read like one that was, and this is where that stops being
true if nobody reads it.

**Fold back what the standing criteria missed.** The worker's self-check block and the gate's
round-one findings are two readings of the same change, so compare them. **That comparison needs a
gate, and most projects have none.** On a `local-only`, `direct-PR` or `review-only` project -
including a `no-mistakes-prod-only` project whose task resolved to `direct-PR` - there is no gate
and no round to compare against, so this loop does not fire, and a report with no rounds in it is
the record that brief asked for rather than one to query. **What settles it is whether this task
ran a review gate, never how the project is registered**, so a task whose brief carried no gate
line is in that same case in full - it has no round to compare against whatever its entry says,
the loop does not fire, and its report having no rounds is right rather than a gap. Where this task
did run the review gate, both readings are in `report.md`: the `Repeated findings` section of the brief made the worker record
every round there as it landed, and the first pass as `round 1: no findings` where it raised none,
so a report carrying a self-check block and no rounds at all is one to ask about rather than one
with nothing to fold back. Read the self-check block either way, because a criterion the worker
could not check - one it could not tell whether this change met, for want of the line saying how -
is the same wording problem arriving from the other side. **Most `n/a`s are not that.** A criterion
whose subject this change does not touch is answered correctly by `n/a` - `- Every new component
has a Storybook story` against a task that fixes a CSS bug and adds no component - and so is one
this brief set aside. Both are the right answer, and neither is reworded nor recorded: most useful
criteria are conditional, so rewording every line a change happens not to touch would churn the
file this loop exists to build, on every unrelated dispatch. A criterion workers keep recording
`n/a` against for want of anything to check is the retire branch below, once it has happened more
than once - not a wording problem the first time. A section whose only line is `- Nothing standing
for this project yet.` is neither: there was nothing to check, the `n/a` against it is the only
answer available, and it is not a criterion to reword or a reason to create the file. A finding
that matches a criterion the worker recorded `pass` or `fixed` means that criterion did not end
the defect: written too vaguely to check, or skipped, or worked and still leaving the same class
of defect behind it. Either way the wording is what needs fixing, so rewrite that line in place
in the same turn you read the report, in the file's one `-` bullet form, and say what you changed.
`fixed` is in that branch deliberately - a criterion the worker acted on and the gate then caught
anyway is the clearest evidence there is that the line does not say enough. A criterion this brief
set aside is not that: the `n/a` is the correct answer and there is nothing to reword. A finding
that matches no criterion at all is a candidate line for
`$env:KINGSHAND_HOME\data\done-<project>.md`, and one test decides it: would it apply to the next
unrelated change to this project? A one-off defect in one function is a finding and belongs in the
report or a backlog item, however real it was - the file is pasted into every brief for the
project, so a line that does not generalise is one every future worker reads, works through and
records `n/a` against forever. Where it passes that test, add it in the same turn you read the
report, in that file's one form of a `-` bullet naming how it is checked, editing the file in place
where it already exists or writing it with `Write-DataFile -Project "<project>"` from
`bin\Index.psm1` where it does not - name the project, or the entry lands in kingshand's own
`data\index.md` and the next session reading `data\index\<project>.md` finds no trace of it. Where
the file holds only `- Nothing standing for this project yet.`, the first real criterion replaces
that line rather than joining it: the placeholder says there are no criteria, so a file holding
both says two contradictory things and leaves every future worker working a line it can only
record `n/a` against. Retire a line the same way you add one, in the turn the evidence arrives:
when the code it guarded is gone, when it has stopped discriminating because the practice is now
enforced by a test or a linter, or when workers keep recording it `n/a` on unrelated dispatches
for want of anything to check, delete it and say so. Where that was the file's last line, leave
`- Nothing standing for this project yet.` in its place rather than an empty file, so the next
brief pastes a decision somebody made instead of a blank section. This is the only thing that
makes the list grow from evidence instead of from invention, and a criterion learned at a gate
round and left sitting in a report is one somebody pays for again a dispatch later.
<!-- rule:muster/criteria-growth -->

**A cold review finding is learned from too, and offered rather than written.** When a finding of
the same kind is raised by cold reviews on two separate tasks for one project, it is a candidate
criterion for `data\done-<project>.md`: offer it to the King with both findings quoted, in the form
that file takes, and write it only on his yes. One task's finding stays in that task's report.

**A round tally in a report is a finding, not a completion notice.** Where the worker reports three
rounds of findings in one component or three failed attempts at one bug, escalate it with the tally
and the design question in the worker's own terms: what kept producing findings there, and what the
alternative was. It reaches the user immediately, like any other finding. Where the answer is a
design change nobody has made, file it as a backlog item and let `decree` own the decision from
there. It is never a reason to have capped the fixing.

**Before you treat this worker's work as complete, load `decree`.** A `report.md`
that names a decision the brief did not settle is exactly its trigger, and the Done-means block
above required the worker to write any such question there rather than ask. That skill owns
everything that follows: the stable key, the durable backlog item, and the declaration that says
either every unresolved decision from this report is registered or this report contained none.
A worker finishing is not an answer, and nothing here closes a decision.

**Record the outcome on the backlog item**, pointing at the report rather than restating it, and
**index the report in the same breath** - you have just read it, so this is the one moment its one
line can be written honestly, and a report no index lists is a finding the next brief will not
find:

```powershell
Set-Location $env:KINGSHAND_HOME
tasks-axi update "<id>" --report "data\<id>\report.md"

Import-Module $env:KINGSHAND_HOME\bin\Index.psm1 -Force
Add-IndexEntry -Project "<project>" -Path "data\<id>\report.md" -Summary "<one line of what it found>"
```

A report is indexed whenever it is first read, not only here. A worker that fails or goes
unresponsive never reaches this step - the Hand loads `rally` instead - and that path indexes it
too, so a torn-down worker's findings are never left listed nowhere.
<!-- rule:muster/index-report -->

Do not mark it done here. The item closes at Step 8 or Step 8a, when the work has actually landed,
or at Step 7 for work that delivers only a report.

Read the worker's own final message before summarising. If it reported that it could not build
or could not run the gate, say that plainly. Never translate a failure into a success - and set
the stage to `failed` rather than `gating`, because that work is not waiting on a gate and Step
8a must not take it.

herdr's agent record does **not** carry the final message - it holds a state, a pane, a cwd and
the window title, and nothing else. Read the worker's screen, which is the fallback when
`report.md` is missing or says less than the worker did:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Herdr.psm1 -Force
Read-HerdrAgent -Name "<worker id>" -Lines 60
```

That returns the worker's recent rendered output and is enough almost every time.

**When it is not, the transcript is the last resort, not a report.** Workers do write one: the
herdr server and each pane are started with `CLAUDE_CODE_CHILD_SESSION` cleared, so transcript
saving stays on, and the session lands under `~\.claude\projects\` in a folder named for the
worker's worktree path. It survives cleanup. It is raw session history, not findings, so read it
only to recover a final message that has scrolled away, and never report an empty or missing one
as an empty report - a herdr server kingshand did not start may still carry the marker and save
nothing. If the final message has scrolled out of reach, ask for more lines while the pane is still
alive first. That `report.md` is the one record a later session reliably reads is the whole reason
the brief demands it.

Workers report real problems in that message that no git command will show you. Treat it as
evidence and verify its claims yourself - it is a report, not a finding.

## Step 7 - Gate two: approve the landing

<!-- rule:muster/landing-gate -->
**This gate is skipped when the project is registered `+yolo`**, but only for work that is
green. Gather the evidence either way; with `+yolo` you may take the mode's route below without
asking, provided every check passes and the change stays inside the brief's accepted criteria.

**The test is `$proj.yolo -eq 'on'`, and nothing else.** `yolo` is the string `'on'` or `'off'`.
`if ($proj.yolo)` is true for `'off'` as well, because a non-empty string is truthy in
PowerShell - it would skip this gate on every project and land work no one approved.

These floors hold regardless of posture and `+yolo` never relaxes them:

- Never land red. A failing check is never routine.
- Never land a browser verdict that is not `verified`. A brief that asked for browser checks and
  came back `failed`, `not verified` or with no `## Browser verification` block at all goes to the
  user, on any posture.
- Never land work that materially expands the product or engineering contract beyond what the
  brief accepted. That goes back to the user.
- Destructive, irreversible and security-sensitive actions always go to the user.
- Merge on the forge only where this project's registry entry declares `+merge`, and never
  otherwise. The rest of this step owns that rule. **While night's watch is in force the token is
  `+watch-merge` instead** - see the paragraph on it below.
- Never push a project that is not registered with a push-capable posture.
- **Never merge on the forge a run whose brief or `report.md` carries the line
  `PARLEY DISPATCH - NO REVIEW GATE RAN.`**, on any posture and whatever that project's entry
  declares with `+merge`. **Read both files, and refuse the merge the moment the line appears in
  one of them** - one hit is the whole trigger, and finding it in both is the ordinary case rather
  than a different one. **Read both before deciding a merge**, because nothing earlier in this
  skill opens the brief:

  ```powershell
  Import-Module "$env:KINGSHAND_HOME\bin\NightsWatch.psm1"
  foreach ($kind in 'brief', 'report') {
      $f = "$env:KINGSHAND_HOME\data\<id>\$kind.md"
      "$(Test-WatchParleyMarker -Path $f -Kind $kind) $f"
  }
  ```

  **Three answers, and only `CLEAN` on both files clears this floor.** `MARKER` refuses the merge.
  **`UNREADABLE` refuses it too** - a file that is missing or that could not be opened has not been
  checked, so it says nothing about the marker and must never be read as the marker being absent.
  Say which path it was and say that the marker could not be checked, rather than reporting a run
  as unmarked, and the merge waits until both files have actually been read. That is why the
  reader tests each path before matching: a bare `Select-String` over two paths writes its error to
  stderr and returns nothing for a missing one, so no-hit and could-not-read arrive as the same
  empty output - and this floor only ever fired on a hit. It is the same direction `$proj.merge`
  takes on a registry it cannot read and the same one **Empty evidence is never clean evidence**
  takes below.

  **`brief.md` is the copy that does not depend on the worker**: the Hand wrote it before any
  worker existed and nothing the worker does can change it, so **this floor survives a restart and
  does not depend on knowing how the work was dispatched.** `report.md` is corroboration, and Step
  6 has already read it. **Match that exact line and nothing else** - not a sentence that means the
  same thing - because an ordinary gateless brief mentions having no review gate in passing all the
  time, and a floor firing on those would refuse merges nobody restricted. **Match it only where
  parley writes it: a line that opens with the token, bare or as a `-` bullet, under the brief's
  `## Requirements` or the report's `## No review gate`.** Any task that discusses parley quotes the
  token in prose, and a floor matching it anywhere refused those runs exactly as it refuses an
  ungated one. Narrowing where it looks narrows nothing it refuses: every parley brief carries the
  line in that position. **Say why rather than
  only refusing**: this run had no review gate, so nothing has established it is safe to merge, and
  that is what goes to the user. **It blocks the forge merge only**: landing on a branch and
  opening a pull request are unaffected.
  <!-- rule:muster/parley-merge-floor -->
- **Never land a worker whose pointer names a hold that is still open.** It is mid-run rather than
  delivered, whatever its branch shows, and Step 6 owns what to do with it. **Read the pointer, and
  where it names a key read that hold**: the field says which decision, and the hold says whether
  it is still owed. A closed one is answered rather than outstanding, and it is not on its own a
  reason to refuse a landing. **Nothing here is a delivery on the pointer alone** - a pointer that
  names nothing, and one naming a hold already closed, are both only as current as the last read of
  that worker's report, so the worker goes through Step 6's read first. Step 0 sends
  "land / merge / ship a worker" straight to this step, so a worker arriving that way has had no
  such read at all. **Do not try to work out whether one has already happened.** Neither the stage
  nor anything you remember can tell you - Step 6's parked path runs to completion and deliberately
  leaves the stage where it was, so `dispatched` and `implementing` are what a worker steered an
  hour ago still reads. The read is cheap and the mistake it prevents cannot be taken back.
  <!-- rule:muster/open-hold-floor -->

**Merging on the forge is a per-repository permission, and it is off unless declared.**
`$proj.merge` is `'on'` only when that project's entry in `data\projects.md` carries the `+merge`
token, and `'off'` everywhere else - including on an entry the parser could not read in full,
whichever way it failed. The two failures are not the same shape: an unknown mode drops the whole
annotation, while an unrecognised token keeps the mode and the `yolo` it did read and forces merge
off on its own. **`$proj.merge` reads `'off'` either way**, which is the only part of that this
step acts on. Where the registry cannot be read there is no value at all, because
`Get-ProjectEntry` throws rather than guessing. **Every one of
those means do not merge, and none of them ever means the other way.** Test it as
`$proj.merge -eq 'on'`, the same string comparison `yolo` takes and for the same reason.
<!-- rule:muster/merge-permission -->

**Night's watch merges under its own token, `+watch-merge`, and under no other.** While night's
watch is in force a green pull request is merged only on a project whose entry declares
`+watch-merge` - `$proj.watchMerge -eq 'on'`, read the same way and forced off by the same
failures - whether or not it declares `+merge`, and **`+merge` alone grants night's watch
nothing.** Outside night's watch `+watch-merge` grants nothing at all. Every floor in this step
still holds, and `Get-WatchMergeVerdict` in `bin\NightsWatch.psm1` checks each one that code can
hold and binds the merge to the live head; `nights-watch` owns the rest of the run.
<!-- rule:muster/watch-merge -->

**It is not a mode and not a posture of its own.** The modes decide how work ships and `yolo`
decides whether you ask first; this decides one thing only, whether you may merge that
repository's own green pull request. It is read per repository and never inferred from either of
the others - a `+yolo` project you may not merge is an ordinary combination, not a contradiction.
A project that says nothing is a project you do not merge, and `emgeelabs-site` is the worked
example of why the default runs that way: its `main` is what Cloudflare Pages publishes, so a
merge there is a live production release.

**The permission changes who may merge, never what may be merged.** Every floor above still holds
in full, and a run that meets none of them is not merged however the entry reads: never merge red,
never merge work that materially widens the brief, never merge anything destructive, irreversible
or security-sensitive, and on a `no-mistakes` project never merge a run whose gate did not
complete every step through `pr` with a clean attribution scan.

**This step decides whether, and Step 8a does it.** Read `$proj.merge` here and judge it against
the floors here, because this is the gate; the merge itself happens at Step 8a, once the push is
confirmed and the pull request exists. Never at this step - with `yolo` off this gate is held
before the push, so at this moment there is no pull request to merge, no gate outcome to call
green and nothing on the forge at all.

**Verify the base ref resolves before gathering anything.** This check is not optional and
nothing below it runs until it passes:

```powershell
$w = Get-CrewWorker -State $s -WorkerId "<id>"
$base = $w.base            # e.g. origin/main, or a local branch - recorded at dispatch
git -C $w.worktree rev-parse --verify --quiet "$base^{commit}"
```

**Empty output, or a non-zero exit, means the base does not resolve - refuse.** Report the
unresolvable base to the user and stop. Do not substitute another ref, do not fall back to
`HEAD`, and above all do not carry on and gather evidence against it.

The reason is that git fails *quietly on stdout* here. `git log "$base..HEAD"` and
`git diff "$base...HEAD"` against a ref that does not exist write `fatal:` to stderr and print
**nothing** to stdout. So the diff comes back as zero files and the attribution scan below comes
back with zero hits, and both look exactly like a clean pass. They are not.

**Empty evidence is never clean evidence.** A diff with no files and an attribution scan with no
hits are a pass only when the range was valid. If the range is invalid they mean the check never
ran, and treating that as green fast-forwards work no one inspected - in the case that found
this, a commit carrying a `Co-Authored-By: Claude` trailer, straight through the rule 3 check.
When you cannot tell which it is, it is not a pass.

With the base confirmed, gather the evidence:

```powershell
git -C $w.worktree --no-pager diff --stat "$base...HEAD"
git -C $w.worktree --no-pager log --oneline "$base..HEAD"
```

**Use `$w.base`, never the local default branch.** It is the ref recorded when this worker was
dispatched, which is usually a remote-tracking one and is not always the default branch. When a
local branch is behind - which is normal - diffing against it folds every upstream commit in that
gap into what looks like the worker's work. In the first real run this made a 1-file change appear
as 6 files across 3 commits. On a re-dispatched ticket it is the other way round, as Step 4 says:
the base is resolved fresh and the branch point is the older of the two, so re-resolving the base
finds it current and tells you nothing. A diff that carries commits this worker never made is a
bad base, not a finding about the worker.

Check the commits for attribution before showing anything:

```powershell
git -C $w.worktree --no-pager log --format='%B' "$base..HEAD" |
    Select-String -Pattern 'claude|assistant|co-authored' -CaseSensitive:$false
```

Any hit is a rule 3 violation - report it and do not land until it is fixed. A scan with no hits
counts as clean **only because the base was verified above**; an unverified base produces the
same empty output on a commit that plainly violates the rule.

Scope this to `$base..HEAD` for the same reason. Run against a stale local branch it reports
**colleagues' commits**, whose own co-author trailers are legitimate upstream history and are
none of the workers' business. A hit outside the worker's own commits is a bad diff base, not a
violation.

Everything above runs in every case. What the posture changes is only what happens next.

When `$proj.yolo -eq 'off'`, **render the evidence and wait**. Render it - do not summarise a diff
into chat and ask for a yes. This is a decision, and hard rule 5 [rule:claude/chat-short-render]
says every decision renders,
however short the summary looks:

```powershell
$gate = "$env:KINGSHAND_HOME\data\<id>\$(Get-Date -Format 'yyyyMMdd-HHmmssfff')-land.html"

$sections = @(
  @{ heading = 'What changed'; items = @(
      @{ id='F-001'; text='<file> - <what changed and why it matters>'; detail='<+n/-n>'; badges=@(); flag=$false }
  )}
  @{ heading = 'Checks'; items = @(
      @{ id='C-001'; text='<check> - <result>'; detail='<evidence>'; badges=@(); flag=$false }
  )}
  @{ heading = 'Open questions'; items = @(
      @{ id='Q-001'; text='<anything report.md left unresolved>'; detail=''; badges=@(); flag=$true }
  )}
)
& $env:KINGSHAND_HOME\bin\Render-Review.ps1 -Title "Land: <id>" -Subtitle "<repo> - <mode>" `
    -Sections $sections -OutputPath $gate

$env:LAVISH_AXI_PORT = '4388'
lavish-axi $gate
lavish-axi poll $gate
```

The parameter is `-OutputPath`. An earlier draft of this block abbreviated it, which would have
thrown the first time anyone reached the landing gate - a documented command nothing exercises. A
test pins the spelling for that reason.

**The one exception to rendering is `parley`, and it is hard rule 5's own.**
[rule:claude/chat-short-render] While that skill is
loaded nothing renders, so this gate is put as a line in chat instead: what changed, what the
checks say, and exactly what the approval authorises. "Do not summarise a diff into chat and ask
for a yes" forbids a chat summary standing in for a gate nobody rendered; it does not forbid the
gate itself being asked in chat while that mode is on. Everything else here is unchanged - the
evidence is still gathered and checked, the gate is still held before the push, every floor above
still holds, and only the user's own answer lands the work. A landing too big to judge from one
line is not quick: `parley` says to end the mode and render this block as written rather than
shrink the decision to fit.

**One name per decision, not one per unit of work** - the rule is `## The review surface` above,
and this gate is where it is easiest to miss. A rejected landing comes back here after the worker
fixes it, and **a fresh `$gate` name is for a landing whose session they have ended, and only
then**; while that session is still open the fixed work is rendered again over the same file and
Lavish reloads it in place. A new name beside a live one leaves them two gates for one landing,
and an approval sent in the stale window - still showing the diff from before the fix - comes back
as consent to land a version that no longer exists. The directory stays `data\<id>\`.

Sections carry what they need to judge it: the changed files, the diff, the check results, the base
ref the diff was taken against, and anything the worker's `report.md` left unresolved. Then say one
line in chat naming what is waiting and stop - the surface holds the detail, chat holds the pointer.

`lavish-axi poll` long-polls and stays silent until they answer, and the instant it delivers their
rejection they are locked out of sending until you reply or re-arm - `## The review surface` above
owns the foreground rule, the reply and the re-arm, and this gate changes none of it.

**On a push-capable project with `yolo` off, this gate is held before the push, and approving it
is the user's word for the outward step.** The worker stopped at the last local step because Step
2 told it to, so nothing has left the machine yet. Say that on the surface and name exactly what
the approval authorises: the branch pushed to `origin`, a pull request opened against the base
ref, and nothing else. An approval is never read as covering a comment, a work item or a merge
that was not on the surface they answered.

**On a project whose entry carries `+merge`, the merge is part of what this approval sets in
motion, so the surface names it.** Say the three things it ends in rather than two: the branch
pushed to `origin`, a pull request opened against the base ref, and that pull request merged to
the default branch at Step 8a once it is green. The permission is the user's own standing grant
and asking again is not the fix - understating the sequence is the defect, because a surface
promising a pull request and nothing more is answered by someone who does not know a merge
follows. Naming it is what keeps the sentence above true rather than worked around.

The worker is still alive at this point, so steer it to finish rather than doing the outward step
yourself - it holds the worktree, and where a gate ran it is the one that ran it. **There are two
steers and the brief's own Done-means block picks which, never the resolved mode**, because the
steer has to name a bullet that exists in the brief the worker is actually holding. Read that
block: **a brief carrying the push-approved bullet that names a gate line takes the `no-mistakes`
steer, and a brief with no such bullet took Step 2's `direct-PR` block and takes the `direct-PR`
steer**, whatever mode the task resolved to. The two blocks finish by different routes and sending
the wrong steer is not a wording slip.

**The two come apart on a quick dispatch.** A `parley` brief takes Step 2's `direct-PR` Done-means
block on a task resolved to `no-mistakes` and carries no gate line at all, so a steer picked by the
mode would send that worker after a bullet its brief does not contain - and a worker improvising a
gate line reinstates the review gate that dispatch was authorised to leave out. Keying on the block
is the same re-keying Step 6's fold-back takes, and it leaves every ordinary dispatch exactly where
it was, because there the block and the mode agree.

For a `direct-PR` worker - a brief with no push-approved bullet - which pushes and opens the pull
request itself:

```powershell
& $env:KINGSHAND_HOME\bin\Watch.ps1 steer <worker id> 'Approved. Push the branch and open the pull request against <base>, then report its full https:// URL. Change nothing else.' -Delivery
```

For a `no-mistakes` worker, which must re-enter the pipeline rather than push by hand - the brief
carrying the push-approved bullet:

```powershell
& $env:KINGSHAND_HOME\bin\Watch.ps1 steer <worker id> 'Approved. Run the gate line from the push-approved bullet in your brief, exactly as it is written there, so the pipeline pushes and opens the pull request, then report its full https:// URL. Change nothing else.' -Delivery
```

**The steer names the brief's own line rather than telling the worker to drop `--skip`.** On a
repository where nothing reports a check that line carries `--skip ci`, and "run it again without
`--skip`" would take that away with the push hold and put the worker back inside the wait Step 1b
removed. The brief already holds the right line for this repository; the steer's job is to say
which bullet it is.

**Sending the `direct-PR` steer to a `no-mistakes` worker pushes around the gate**, skipping its
own `push` and `pr` steps and everything they carry - the attribution scan, the pull request body
and the CI hand-off - on a project registered specifically to have them. That is the failure this
split prevents, and it looks like a delivered pull request either way. **The worker that failure
describes is one holding a brief with the gate line in it**, which is what the block test above
reads: a brief that never carried one has no pipeline to re-enter, so the `direct-PR` steer is the
only one it can take and nothing is being pushed around.

The re-run walks the local steps again against commits that have not changed, then pushes.
**That re-run is the price of holding the push back, and it is the intended one** - do not drop the
flags at dispatch to avoid it. A `NOT STEERED` line is the steer not landing, and where the worker
is gone or will not take it, `rally` owns the recovery.

**A steered worker is a working worker again, so arm a fresh Step 4 watch on it before going
quiet** - the `-Delivery` on each steer above is that watch, since a push runs the gate
[rule:muster/steer-and-watch]. The push is not done when the prompt is sent, and the watch on the
first run ended when that run did.

**When the steered run finishes, it goes back through Step 6 exactly as the first run did** - the
same three completion facts, the same parked-decision check - and only then to Step 8a, which
confirms the branch really is on the remote and records the URL exactly as it does on a `+yolo`
project. **The approved run is a full run, so it can park**: it reaches the review step, a finding
there can be `ask-user`, and the brief tells the worker to write that question into `report.md` and
stop. Step 6 is the only place a parked worker is seen, so a re-run routed straight to Step 8a
reads a decision owed to the user as a pull request that never got pushed.

When `$proj.yolo -eq 'on'`, the waiting is skipped and nothing else is: the evidence is
still gathered and still checked, and a red check, an attribution hit, a scope expansion or
anything destructive still goes to the user - rendered, because each of those is a decision.

**Then route on the resolved mode.** This routing is the same whether the gate was answered or
skipped by `+yolo`:

| Resolved mode | Where the work goes from here |
|---|---|
| `local-only` | Step 8 - merge locally, set `landed`, then Step 8b |
| `direct-PR` | **skip Step 8 entirely** - go to Step 8a, then Step 8b |
| `no-mistakes` | **skip Step 8 entirely** - go to Step 8a, then Step 8b |
| `no-mistakes-prod-only` | resolved at Step 1 to `direct-PR` or `no-mistakes` - take that row |
| `review-only` | **nothing lands** - skip Step 8 and Step 8a; relay the findings, set `reported`, close the backlog item, then Step 8b |

**`review-only` work is delivered when its report is read, and that is the whole of it.** There is
no branch to merge, no push and no pull request, so this gate has nothing to approve - with `yolo`
off it is the user reading the findings, and `+yolo` changes nothing but whether you wait for that.
Step 6 has already read the report, so relay what it found as findings rather than as a completion
notice, then `Set-CrewStage` to `reported` - delivered a report, nothing to land, and over like
`landed` without ever setting the landed flag - and `tasks-axi done "<id>"`, unless `decree` holds
the item open on a decision the report raised. Step 8b's rule that unlanded work is never torn
down is met here by the report: it is the work, and it lives outside the isolated copy.
`Remove-WorkerCopy` still keeps anything the worker left behind, and a review-only copy holding a
change is a worker that broke its brief - read it, never force past it.
<!-- rule:muster/review-only-delivery -->

```powershell
Set-CrewStage -State $s -WorkerId "<id>" -Stage 'reported'
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

**A read-only investigation closes out the same way, on any posture.** A dispatch whose brief
delivers only a report and no commits - an investigation, a diagnosis, an analysis - has nothing to
land either, so it takes the `review-only` row above rather than its project's own: relay the
findings, set `reported`, close the backlog item unless `decree` holds it, then Step 8b. Never set
`landed` for one - nothing was merged. **`Complete-ReadOnlyCloseOut` from `bin\HandVerbs.psm1`
runs this close-out as one call** - Step 6's report index and backlog link, `reported`, the closed
item, Step 8b's cleanup and the away journal - and refuses work whose branch carries a commit. It
always closes the item, so it is the call only where `decree` holds nothing open on it.
<!-- rule:muster/read-only-investigation-closeout -->

Step 8 is local merging, which push-capable work never does. Sending a `direct-PR` or
`no-mistakes` worker into Step 8 is a dead end - it disclaims them in its first sentence and the
worker would never reach a terminal stage or a teardown.

## Step 8 - Land

Only for a `local-only` project, and only as a local merge. `direct-PR` and `no-mistakes` work
ends at a pull request instead, and whether that may then be merged on the forge is Step 7's
per-repository permission rather than anything this step does. For those modes, do not run this
step at all - report the pull request's full https:// URL and go to Step 8a.

```powershell
git -C "<repo path>" merge --ff-only "<branch>"
```

If fast-forward is refused, the branch has diverged. Report that and stop. Do not force, do not
rebase, do not merge with a commit, without asking first.

If the local default branch is behind its remote, this fast-forward lands the worker's commits
**and** every upstream commit in the gap. That is a legitimate fast-forward, not a bug, but the
user asked to land one change and would be getting several. Check first and say so plainly:

```powershell
git -C "<repo path>" rev-list --left-right --count "<default>...origin/<default>"
```

A non-zero right-hand number means extra commits ride along. Name how many and whose before
merging.

Then:

```powershell
Set-CrewStage -State $s -WorkerId "<id>" -Stage 'landed'
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

The work has landed, so close the backlog item:

```powershell
Set-Location $env:KINGSHAND_HOME
tasks-axi done "<id>"
```

Then go to Step 8b and tear the worker down.

**Muster itself never pushes.** Pushing is the user's action or the worker's, never yours. A
*worker* pushes only when its project's mode is push-capable - `direct-PR`, `no-mistakes`, or a
`no-mistakes-prod-only` project resolved to one of those - because registering that mode is the
consent. Never for `local-only` or `review-only`, whose briefs forbid it outright, and never for a
project that is not registered at all.

## Step 8a - Close out push-capable work

Only for `direct-PR` and `no-mistakes` (including `no-mistakes-prod-only` resolved to either).
The pull request is the deliverable here. Whether it may then be merged on the forge is Step 7's
per-repository permission - this step neither grants it nor decides it - but where Step 7 said you
may, this is where it happens, because this is the first point at which a pull request exists.

**Load `decree` before closing this work out.** Close-out advances a stage and
records a pull request; it never closes a decision the user has not answered. A hold opened from
this work's report stays open through `gating`, through `ready`, through `landed`, and through the
teardown at Step 8b, because none of those events is an answer. That skill owns the only way it
may close.

**Check the stage first, and stop if this work is already closed out.** Read it before anything
else:

```powershell
$w = Get-CrewWorker -State $s -WorkerId "<id>"
$w.stage
```

**`ready`, `landed` or `reported` is the only hard stop.** It means the work has already closed
out - here, or at Step 7 for work that delivers only a report - and Step 8b has already torn the
worker down. The worktree is gone with the session, so `git -C $w.worktree
ls-remote` below would run against a deleted directory and fail for a reason that has nothing to
do with the push. Report the stage it is already at and stop - there is nothing left to close out.

**`failed` does not close out through Step 8a at all.** Step 6 sets that stage when the worker
reported it could not build or could not run the gate; that work is not waiting on a gate and
this step must not take it. Leave the stage where it is and report the failure as Step 6
describes.

**`dispatched` or `implementing` means Step 6 was skipped, which is normal here.** Step 0 routes
"land / merge / ship a worker" straight to Step 7, and Step 6 is the only place `gating` is ever
set - so a user returning in a fresh session and saying "land T-1001" arrives with the stage never
advanced. That is the direct-entry path working as designed, not a reason to refuse. **It does
mean the one check Step 6 owns has not run, so run it here: a worker whose pointer names a hold
that is still open is mid-run, and so is one whose report names a decision no hold covers.** Leave
the stage where it is, take it to Step 6, and close nothing out - a decision still owed is not a
delivery, however good the branch looks. Otherwise set the stage to `gating` and carry on with the
rest of this step:

```powershell
Set-CrewStage -State $s -WorkerId "<id>" -Stage 'gating'
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

Now confirm two things before recording anything:

1. The worker reported a pull request URL, and it is a full `https://` URL.
2. The branch really is on the remote - the PR URL is the worker's claim, not proof:

```powershell
git -C $w.worktree ls-remote --heads origin "<branch>"
```

Empty output means the push never landed. Leave the stage at `gating`, do not advance it to
`ready`, and do not tear anything down; report it and stop.

With both confirmed, the work is finished as far as this skill is concerned, but it is not merged,
so it moves from `gating` to `ready` rather than to `landed`. `ready` here is the close-out mark:
the push is confirmed and the worker is about to be torn down. Record it:

```powershell
Set-CrewStage -State $s -WorkerId "<id>" -Stage 'ready'
Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json
```

Record the outcome on the backlog item as well - the pull request is what this work produced:

```powershell
Set-Location $env:KINGSHAND_HOME
tasks-axi update "<id>" --pr "<full https:// URL>"
```

Leave the item open at `ready`. Nothing has landed yet, and an item closed here would report a
merge the user has not made.

**Where this work came in as a work item, load `writ` now and make its offer**
[rule:writ/offer-after-pr] - the pull request is confirmed on the remote, so this is the first
point it can be linked. Teardown at Step 8b does not wait on the answer.

### Merging it, where Step 7 said you may

**Only where `$proj.merge -eq 'on'`.** On every other project there is nothing to do here: the
item stays open at `ready`, the pull request waits for the user, and you say so and stop.

**Confirm green before anything else, and green is the whole of it** - and what it is made of
depends on the task's resolved mode, because a `direct-PR` task runs no review gate and Step 1b
never executed for it:

- **Resolved `no-mistakes`** - the gate completed every step through `pr` and the attribution scan
  came back clean, **and the run's own `ci` step came back green**. `ci` is the step *after* `pr`,
  so "every step through `pr`" says nothing about it: a run whose `pr` step opened the pull request
  and whose `ci` step was still waiting on pending checks satisfies that phrase entirely. Require
  the `ci` outcome from the run itself, and read the checks off the pull request the same way the
  limb below does, with every check passing:

  ```powershell
  gh pr checks "<full https:// URL>"
  ```

  Or Step 1b answered `no-ci`, in which case that brief's gate line carried `--skip ci` and the run
  has no `ci` outcome at all. **A skipped step has no outcome, and here that absence is the settled
  absent-check case rather than a missing green** - it is the only absence that counts as green, and
  demanding an outcome from a step nobody ran would strand every `no-ci` project on this line.
  **Read the pull request itself once before merging on that answer**, the same read the limb above
  and the `direct-PR` limb below already do:

  ```powershell
  gh pr checks "<full https:// URL>"
  ```

  **If that read reports checks, every one of them must pass.** A red or a pending check is not
  green and goes to the user, exactly as everywhere else in this step. **If it reports no checks at
  all, that is the settled absent-check case and the merge proceeds.** `gh pr checks` exits non-zero
  and prints that no checks were reported when a pull request has none, so **that exit code is not a
  failing check - tell the two apart by what it printed, never by the exit status alone.** Read as a
  failure it refuses every legitimate `no-ci` merge; read the other way round, a genuine red is
  merged as though nothing had reported.

  **This is one read of what the forge already knows: not a wait, not a poll, and not the `ci` step
  coming back.** Nothing here waits for a check to arrive - it asks only what has arrived already.
  It is here because **detection is never the last word on whether anything looked at CI.**
  `Get-RepoCiStatus` samples the default branch, so a provider that posts checks only on
  pull-request head commits settles `no-ci` wrongly, and on a `+merge` project that would merge with
  nothing having looked at CI at all. One read of the actual pull request closes that.

  **An `unknown` from that preflight is not the absent-check case**: its gate line carries no skip,
  so its run does have a `ci` step and that step's outcome is required like any other - and the
  answer itself says nothing was established, so it goes to the user like any other unestablished
  green.
- **Resolved `direct-PR`** - there is no gate to complete, so green is the attribution scan Step 7
  already ran coming back clean, plus CI green on the pull request. Step 1b never ran for this
  mode, so nothing has established whether anything reports a check here. Read it now rather than
  assuming either way:

  ```powershell
  Import-Module $env:KINGSHAND_HOME\bin\Ci.psm1 -Force
  $ci = Get-RepoCiStatus -RepoPath "<absolute repo path>"
  "$($ci.status) - $($ci.detail)"
  ```

  **All three answers mean something different here, and none of them may be collapsed:**

  - `has-ci` - checks exist, so they must actually be green before the merge. Read them off the
    pull request itself, and every check must pass:

    ```powershell
    gh pr checks "<full https:// URL>"
    ```

  - `no-ci` - **read the pull request once before merging on that answer**, the same read the
    `has-ci` bullet above and the `no-mistakes` limb already require:

    ```powershell
    gh pr checks "<full https:// URL>"
    ```

    **If that read reports checks, every one of them must pass.** A red or a pending check is not
    green and goes to the user. **If it reports no checks at all, that is the settled absent-check
    case and the merge proceeds** - the only absence that counts as green. `gh pr checks` exits
    non-zero and prints that no checks were reported when a pull request has none, so **that exit
    code is not a failing check - tell the two apart by what it printed, never by the exit status
    alone.** **This is one read of what the forge already knows: not a wait and not a poll.**

    **Both limbs carry this read, and they must agree.** Two limbs disagreeing about whether
    detection can be trusted is worse than either answer on its own, because a reader cannot tell
    which is the intended rule. This limb needs it at least as much as the other one does: Step 1b
    never runs for `direct-PR`, so the `Get-RepoCiStatus` call above is the only CI evidence
    anywhere in this flow.
  - `unknown` - **not green.** The lookup failed or the remote could not be read, so nothing was
    established. It goes to the user rather than being merged.

**`unknown` and `no-ci` both stop a worker at the pull request, and only one of them is green
here.** At Step 1b they end in the same place - the work delivered, nobody waiting on a check -
because stopping under uncertainty is safe. Merging under uncertainty is not, so the resemblance
ends at exactly this step. They already differ before it, in how they get there: `no-ci` skips the
`ci` step outright and `unknown` runs it with the wait bounded by a sentence. What must not travel
across is the one thing they still share, which is where the worker stops.

Anything red, anything that widened the brief, anything destructive, irreversible or
security-sensitive goes to the user instead, exactly as Step 7's floors say. This is the moment
those floors are spent, so re-read them rather than remembering them.

Then merge it, taking the strategy that repository already uses rather than a default invented
here - squash, merge commit or rebase is the repository's settled choice and not yours. Ask the
tool that owns that fact rather than guessing at it or eyeballing the forge:

```powershell
Push-Location "<absolute repo path>"
gh repo view --json mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed
Pop-Location
```

**The `Push-Location` is what makes that the right repository's answer.** The `tasks-axi` block
above leaves the working directory at `KINGSHAND_HOME`, and `gh repo view` with no repository named
resolves from the current directory's remotes - so run bare it reports kingshand's own merge
settings and the Hand takes them for the project's. `gh pr merge` below is unaffected either way: a
full `https://` URL names its own repository.

**Where exactly one is allowed, that is the repository's answer** - use it, and pass it
explicitly. The merge runs `gh pr merge` with that flag through one command, which reports only
whether the call succeeded:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\CloseOut.psm1 -Force
$m = Invoke-PullRequestMerge -PullRequest "<full https:// URL>" -Strategy squash   # or merge, or rebase
```

**Where more than one is allowed, the strategy is a standing per-project fact rather than a
per-merge decision** - GitHub enables all three by default, so asking every time would turn a
standing grant into a question every time. It belongs in `data\rules-<project>.md`: read it there
first, and only where that file does not answer it, put it to the user once and record their answer
there so the next merge does not ask again. `+merge` still answers whether you may merge and never
how, which is why the answer is the user's either way - it is just asked once per repository rather
than once per merge.

**Never invent a default strategy.** Squash, merge commit and rebase shape history differently, and
picking one here would override every repository's own choice at once.
<!-- rule:muster/merge-strategy -->

**Never run `gh pr merge` with no strategy flag.** It goes interactive, and a background prompt
nothing can answer is not a merge that failed safely.

**This whole procedure is GitHub-only.** `gh repo view` and `gh pr merge` are what it has, and
nothing restricts `+merge` to a GitHub-hosted project - an Azure DevOps or other origin registers
`[direct-PR +merge]` perfectly well. So it is bounded here rather than at registration: **where
`gh` cannot resolve the repository, the merge is the user's** - stop and report that. Do not
improvise another route, and in particular do not fall back to a web API or a raw git push to the
default branch.

**The read-back below is GitHub-only too.** Where `gh` cannot read the pull request - a forge
other than GitHub - `Complete-MergeCloseOut` comes back `unreadable` even when the user merged it,
**and close-out stops there and is reported as the user's to finish.** Do not set the stage, close
the item or clean up by hand on your own reading.

Then close it out exactly as the user-merged path below does, passing `-Merge $m`.

Close out to `landed` when the pull request has been merged on the forge - either the user tells
you so, or you merged it yourself just now under Step 7's `+merge` permission. **The pull request
read back from the forge as merged is the condition for `landed`, and nothing else is** - not the
merge command's exit code, not what it printed, and not the user's word alone. One command reads
it back and then, only on a confirmed merge, sets `landed`, closes the backlog item with the pull
request, and runs the cleanup:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\CloseOut.psm1 -Force
$c = Complete-MergeCloseOut -WorkerId "<id>" -PullRequest "<full https:// URL>" -Merge $m   # no -Merge where the user merged it
$c.outcome; $c.detail
```

**Any outcome but `landed` stops close-out where it is**: `merge-failed`, `still-open`,
`closed-unmerged` or `unreadable` has changed nothing - the stage, the item and the worker's copy
are exactly as they were. Report the outcome and its detail to the user and stop; never set the
stage, close the item or clean up by hand to finish what the command refused. `bin\CloseOut.psm1`'s
header owns what each outcome means.
<!-- rule:muster/merge-read-back -->

On `landed`, read `$c.itemError`, which names an item `tasks-axi` would not close, and
`$c.cleanup`, which is `Remove-WorkerCopy`'s own answer and is read exactly as Step 8b says.
Where `$c.cleanupSkipped` says the worker was already cleaned up, nothing more is owed here.
`$c.reviewer` says what happened to the worker's cold reviewer; where it is `left` or `kept`, report
its `.detail` with the rest of close-out. **The
command reads the hold a worker's pointer names exactly as Step 8b does
[rule:muster/teardown-open-hold], and cleans up only where that hold is closed** - a pointer is
never cleared once set, so a hold answered long ago still names itself. Where it says the worker is
parked on a hold still open, the worker goes to Step 6. Where it says the hold was not found or
could not be read, that is a cause to establish, as Step 8b says, never a pass.

Never decide from the forge on your own that a merge has happened, and never merge it to make it
true. **That is about deciding a merge has happened, never about reading a repository's own
settings** - the strategy probe above is a read of configuration, not a judgement about forge
state, and the two do not collide; nor is the read-back, which confirms a merge the user reported or
you just performed and never starts a close-out by itself. A merge under `+merge` is one the block
above performed against Step 7's floors and reported; a stage waiting to advance is never the
reason for one. The stages are exactly `dispatched`, `implementing`, `gating`, `ready`, `landed`,
`failed`, `paused`, `reported` - `Set-CrewStage` throws on anything else, so do not invent one for
this path.

Where no merge was attempted, go to Step 8b. The confirmed push is what makes teardown safe here -
waiting for the merge would leave the worktree and the live worker process sitting around until
the user gets to it.

## Step 8b - Tear the worker down

<!-- rule:muster/teardown -->
**A worker that reads `idle` is not a dead worker.** It is a live Claude Code process sitting at
its prompt in a live pane, and it holds an open handle on the worktree directory. Removing the
worktree while the worker lives fails on Windows with "being used by another process", leaving a
half-deleted directory and a stale git worktree registration.

**When to tear down depends on the mode**, because "the work is safe" means different things:

- `local-only` - after the merge in Step 8. The commits are on the default branch.
- `direct-PR`, `no-mistakes`, and `no-mistakes-prod-only` resolved to either - after the push is
  confirmed in Step 8a, at stage `ready`. The branch is on the remote, so removing the local
  worktree cannot lose the work. Do not wait for the pull request to be merged. A merge that was
  attempted and not confirmed stops close-out before this step, as Step 8a says.
- `review-only`, and a read-only investigation on any posture - after the findings are relayed in
  Step 7, at stage `reported`. The report under `data\` is the work, so removing the copy cannot
  lose it, and the copy must hold no change.

**Work that is neither landed nor pushed is never torn down**, unless it delivers only a report -
`review-only` work or a read-only investigation - and that report has been read: the one delivery
that lives outside the copy. If the merge did not happen and
the branch is not on the remote, the worktree is the only copy of the work and removing it
destroys it. Confirm one or the other first - teardown removes the worktree, and nothing puts it
back.

**A worker whose pointer names a hold that is still open is never torn down either, and a confirmed
push does not release that.** Teardown ends the live process, and that process is what the answer is
coming back to: kill it and the decision it is parked on can never be applied, while the gate run it
left parked keeps its fix commits somewhere nobody will look again. Read the field before you stop
anything, and where it names a key read that hold - still open, take the worker to Step 6 instead:

```powershell
$key = (Get-CrewWorker -State $s -WorkerId "<id>").waiting_on
if ($key) {
    Set-Location $env:KINGSHAND_HOME
    tasks-axi show $key --full
    Select-String -Path data\done-archive.md -ErrorAction SilentlyContinue `
      -Pattern "(?m)^\s*-\s*\[x\]\s*$([regex]::Escape($key))\s+-"
}
```
<!-- rule:muster/teardown-open-hold -->

**`NOT_FOUND` from `show` is not permission to tear down.** Only a closed hold is ever archived, so
a key the archive holds **on its own entry** is answered and this worker may be stopped. A key in
neither place is a record that has gone missing - a mistyped key, a queue file that moved - and at
the one guard that cannot be taken back that is a cause to establish, never a pass. Step 6's rules
are what read a missing record; nothing here decides it. The anchor in that pattern is doing that
work: matched as a bare substring, a longer key sharing this one's opening reads as this one's
answer, and the guard passes on a record nobody has actually found.

**Read those two and nothing else.** This is the one place where a wrong read cannot be taken
back, and neither of them can be malformed - which is exactly why the route stopped keeping this
state in the worker's own prose. Do not go looking through `report.md` for a heading, a marker or
a question that reads as unanswered: that read is Step 6's, and it is what did or did not put a
key in this field. This is the same shape as the floor above - both refuse an irreversible cleanup
over work that is not finished.

**`report.md` survives teardown, and must never be deleted as part of cleanup.** It lives at
`$env:KINGSHAND_HOME\data\<id>\report.md`, beside the brief and outside the worktree, so teardown
cannot reach it and nothing here should. Outliving the session is the entire reason the worker
was made to write it: the worktree, the pane and everything the worker said all go, and the
findings stay. Leave `data\<id>\` alone.

**Teardown is one command, `Remove-WorkerCopy` from `bin\Teardown.psm1`, and that module's header
owns the order and every safety rule** - the stop, the panes, the workspace, the worktree, the
folder check, the branch and the record. Never hand-write those steps: the hand-written version
closed nothing for a worker that had already exited, and left a hundred dead panes and sixty-four
folders behind. A worker recorded with `checkout` goes through the same command, which hands it to
`Stop-CheckoutWorker` with `-EndSession`; only `fief`'s relaunch of a wedged warm worker calls
`Stop-CheckoutWorker` itself, without it.

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Teardown.psm1 -Force
$t = Remove-WorkerCopy -WorkerId "<worker id>"
$t.outcome; $t.kept          # removed, or kept with the reason for each thing it left
$t.reviewer.status           # its cold reviewer, cleaned up with it unless the header says not
```

**`kept` is an answer to read, never one to force past.** Uncommitted changes, or a commit the
module's header cannot count as landed by hash or by content, is unlanded work: stop and read it.
A base that could not be fetched or read is unread, not unlanded - the same cleanup run again
once it can be read decides. `prompt-box-not-empty` means the worker's input
box holds text and nothing was sent - load `rally`. `locked` means something still holds the folder;
it is counted at the next session start and the sweep clears it once the lock is gone. Never reach
for the pid, for `--force`, or for a delete underneath git.

What earlier cleanups left behind is counted in one line of the session-start digest, and
`Invoke-WorkerSweep` from the same module clears it by the same rules. The Hand runs it; nothing
runs it on its own. A record left unfinished and not live for over a week is counted on its own
digest line instead - `bin\Crew.psm1`'s header owns which records those are and which move unasked.

## Step 9 - Report

One or two lines: what landed or is waiting as a pull request, what is still running, anything
needing the user next.
Do not reprint the diff. The surface was the report.
