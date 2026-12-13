<img src="assets/banner.svg" alt="kingshand - you rule, it executes" width="100%">

[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-0078D4)](https://github.com/emgee-labs/kingshand)
[![PowerShell](https://img.shields.io/badge/PowerShell-7%2B-5391FE)](https://github.com/PowerShell/PowerShell)
[![Tests](https://img.shields.io/badge/tests-Pester-3fb950)](tests)
[![Licence](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

# You rule. It executes.

You can run one Claude Code session easily. The trouble starts when you want three things happening
at once - a fix here, an investigation there, a flaky test somebody has to actually sit with. You
end up as a tab-juggler: three terminals, three sets of context in your head, and no idea which one
went quiet an hour ago because it is waiting on a question nobody is there to answer.

Kingshand makes one session the only one you talk to. You describe the work; it writes the brief,
waits for your word, puts a worker in its own git worktree, and comes back when there is something
for you to decide.

## The model

**You are the King.** You decide, you approve, and one current word from you outranks any standing
rule in this repository.

**The tool is the Hand.** It acts in your name, never in its own, and never does the project work
itself.

**Workers are the King's men.** Each is called up for one task in one worktree, and released when
it is done.

Those words are for you. They never appear in a commit, a pull request, or anything anyone else
reads.

## What it gives you

- **Parallel workers.** One background agent per unit of work, each isolated in its own git
  worktree, so three tickets can be in flight without treading on each other.
- **Two gates.** You approve what is dispatched, and you approve what lands. Per project, you can
  turn both off.
- **Per-project delivery posture.** A project is registered `local-only`, `direct-PR` or
  `no-mistakes` - or `review-only`, where work is reviewed and reported and nothing lands. At
  registration it can also offer to draft the project's standing criteria from the convention files
  the repository already tracks, for you to approve line by line. Nothing is dispatched into a
  project that is not registered, and posture is read rather than inferred.
- **Checks sized to the change.** A worker's diff is sorted into style, logic or shared from the
  paths it touches, and the project can say which checks each runs - the typecheck at every one. A
  two-line style fix no longer waits on the full build; a project that says nothing keeps running
  everything.
- **A cold second review before anything leaves the machine.** Once a worker commits, a second
  worker reviews the change from what was asked and the diff alone - never from the first worker's
  own account of it - against one fixed checklist, while the first runs its own checks. The first
  then waits for that result before its review gate, a push or a pull request. A trivial change
  skips it, decided off the diff rather than by the worker. The same review can be pointed at a
  teammate's pull request, delivering only its findings.
- **A durable queue.** Work items, dependencies and held decisions survive a restart, because a
  decision that lives only in the conversation is a decision you will lose.
- **A session-start digest.** The version you are on, registered projects, live workers, what the
  last restart quietly killed and has to be picked back up, the queue, the index of everything the
  tool holds for you, your standing instructions and the curated memory, printed once at session
  open. A restart is meant to be a non-event.
- **A version, and one command to move it.** `/update` fast-forwards this installation to the
  latest tagged release, re-runs the installer, and tells you what you moved from, what you moved
  to, and what changed. It updates to a release rather than to whatever was pushed last, and it
  refuses outright while a worker is live or your tree is dirty. Once a day the session-start
  digest checks the release tags and tells you when a newer release exists; it never updates on its
  own.
- **Nothing settled goes unread.** Every durable file the tool keeps for you gets one line in an
  index, and every brief names the files its worker must read before it starts - so a decision you
  already made cannot sit in a file nobody opens while the work ships without it.
- **Replies are short by default, and what cannot be short gets rendered.** Next action first,
  numbered steps, lists capped at five, no preamble. Anything you have to decide on opens as a
  review surface in your browser rather than a wall of chat, because a choice buried in a paragraph
  is a choice you have to dig back out. Ask for the long version any time; `herald` owns the shape
  and is the switch. Say **`quick question`** and replies drop to a line or two with nothing
  rendered at all - `parley` owns that mode, it is off until you ask for it, and it changes how
  much gets written rather than what you get asked before anything ships.
- **Your preferences stay yours.** `instructions.md` is read every session and never written by the
  tool - enforced by the permission layer, not just asked for in prose.
- **Your other projects are untouched.** All twenty-one skills live in this repository's own
  `.claude\skills\`. Nothing is written into `~\.claude\`, so a session anywhere else on the machine
  behaves exactly as it did before.

## Quick start

### Requirements

Seven things. **Install the first two yourself** - you need Git to clone this and PowerShell 7 to
run the installer - and the installer fetches or names the other five.

| | Why | Install on Windows |
|---|---|---|
| PowerShell 7+ | every script targets it. Windows ships only Windows PowerShell 5.1, which will not run them | `winget install --id Microsoft.PowerShell` |
| Git | worktrees are the isolation | `winget install --id Git.Git` |
| Node.js | npm, which the next three install through | `winget install --id OpenJS.NodeJS.LTS` |
| Claude Code | the Hand and every worker | `npm install -g @anthropic-ai/claude-code` |
| `lavish-axi` | the review surface both gates render to | `npm install -g lavish-axi@<pin>` |
| `tasks-axi` | the durable backlog | `npm install -g tasks-axi@<pin>` |
| `herdr` | the terminal every worker is spawned and watched through | fetched by the installer, at its pinned version |

`<pin>` is the version `dependencies.json` names; the installer prints each command with it filled
in. On Windows, Node.js installs for the whole machine, so on an account without administrator
rights it needs someone who has them, or the installer from [nodejs.org](https://nodejs.org).

**On macOS and Linux** the npm rows and herdr are the same, and only the system packages differ.
PowerShell 7 comes from [aka.ms/powershell](https://aka.ms/powershell). On macOS the installer
uses Homebrew in place of winget - `brew install git`, `brew install node` - and runs it under
`-InstallMissing`; Homebrew does not ship with macOS, so install it from [brew.sh](https://brew.sh)
first. On Linux it recognises apt, dnf, pacman and zypper and prints the exact command for your
distribution - `sudo apt-get install -y nodejs npm`, say - but never runs it, because each needs
sudo and the installer never elevates.

Everything below this line is optional, and a run with none of it installed reports no failure.

**The GitHub CLI, only for pull requests.** `gh` is needed by the push-capable postures -
`direct-PR`, `no-mistakes`, `no-mistakes-prod-only` - because those end at a pull request. Work
that stops at a finished local branch never calls it. `-InstallMissing` installs it anyway, and
its absence is a note rather than a failure; `/annex` refuses to register a push-capable posture
without it and tells you the command. `winget install --id GitHub.cli` on Windows, `brew install
gh` on macOS, or the command the installer prints on Linux - then `gh auth login`.

**The review gate.** `no-mistakes` is needed only by projects you register `no-mistakes` or
`no-mistakes-prod-only`. `setup` asks whether you want it, and `.\install.ps1 -WithReviewGate`
adds it at any time - it fetches the build for your system from
[kunchenguid/no-mistakes](https://github.com/kunchenguid/no-mistakes) and checks it against the
published SHA-256 before extracting. Work that stops at a finished local branch never needs it.

> Do not run `npm install -g no-mistakes`. That name on npm belongs to a **different, unrelated
> tool**. It installs cleanly and then does not work, which is a slow way to find out.

**Azure DevOps, only if you work ADO tickets.** Kingshand can read a work item and its comments
straight into a brief, which needs the `ado-local-mcp` server configured in Claude Code plus an
organization and a token. Nothing here installs it and nothing here needs it. With it absent, the
Hand says so once and asks you to paste the ticket or describe the work, and handles it as adhoc -
which is the ordinary path and works exactly as well.

**Nothing extra for the usage reading.** How much of the current usage window is spent is read
from one small headless Claude Code turn, so it needs only Claude Code itself. Kingshand asks that
rather than reading a credential file or a transcript of its own. Where the turn cannot answer, the
pulse says the usage is not known and the refusal near the limit fails open on purpose, because a
reader that breaks must not make the tool undispatchable.

**Pester 6+, only to run this repository's own tests.** Nothing in `bin\` and no skill imports it,
so an installation without Pester dispatches, gates and lands identically. `Install-Module Pester
-MinimumVersion 6.0.0 -Force -SkipPublisherCheck -Scope CurrentUser`, or let `-InstallMissing`
do it.

The installer adds `.claude/worktrees/` and `.claude/settings.local.json` to your global gitignore.
Workers live inside your own repositories and would otherwise show up there as untracked changes,
and the permission grant written into each worker's own tree would leave that tree dirty before it
starts - which the review gate refuses to run in. It appends those two lines to the file
`git config --global core.excludesFile` names, creating that file and pointing the config at it
when the config is unset, and it never writes either line twice.

### Install and launch

Every command here runs in PowerShell 7 - start it with `pwsh` - and not in Windows PowerShell,
which refuses the scripts. One line installs it:

```powershell
irm https://raw.githubusercontent.com/emgee-labs/kingshand/main/bootstrap.ps1 | iex
```

That fetches `bootstrap.ps1`, which checks for PowerShell 7 and git, clones this repository into a
`kingshand` folder in your home directory, checks out the latest release, and runs `install.ps1`
there. It never overwrites anything: a folder that already exists must be empty or already a
kingshand clone, and anything else is refused with the reason. An existing clone is left on
whatever it has checked out, and when that is not a release it says so - `/update` is what moves
it to the latest release.

To choose the folder, or to have the installer install what is missing, download it and run it as
a file:

```powershell
irm https://raw.githubusercontent.com/emgee-labs/kingshand/main/bootstrap.ps1 -OutFile bootstrap.ps1
.\bootstrap.ps1 -Path D:\tools\kingshand -InstallMissing
```

The same parameters work piped, through a script block:
`& ([scriptblock]::Create((irm <that url>))) -InstallMissing`.

**Or clone it yourself.** Any drive, any folder, spaces in the path are fine - it works out its own
location and nothing here assumes otherwise:

```powershell
git clone https://github.com/emgee-labs/kingshand
```

Either way, start Claude Code in that folder - `~\kingshand` after the one-line install unless you
chose another, or wherever you cloned it:

```powershell
cd ~\kingshand
claude
```

Then type **`set it up`** - or `setup`, or `/setup`. Every skill ships inside the repository, so
they are readable in a fresh clone with nothing installed yet. The installer names what it found,
what it installed, and what still needs you.

**No Claude Code yet?** Then `claude` above has nothing to start, so run the installer by hand
first, from the same folder - the one-line install has already run it once. This is also the
manual equivalent of `set it up`:

```powershell
.\install.ps1 -InstallMissing
```

On macOS and Linux the installer names itself as `pwsh ./install.ps1`, so run
`pwsh ./install.ps1 -InstallMissing` there, and read every `.\install.ps1` in this README the same
way.

Then open a new `pwsh`, so it sees what was installed, and carry on from `claude`. The first time
Claude Code starts it asks you to sign in, to trust this folder, and to accept the permission mode
this repository ships with - [Permissions](#permissions-and-what-you-are-agreeing-to) below says
what that mode is.

**`-InstallMissing` is opt-in.** Without it, nothing is installed and each missing tool is reported
with the exact command that fixes it. Nothing self-elevates. `herdr` is the one thing fetched
directly: it is checked against the SHA-256 `dependencies.json` pins and the one published in
`https://herdr.dev/latest.json` before it is extracted, a mismatch deletes the download and
installs nothing, and an offline machine is told so in one line rather than shown a web exception.
On Windows, open a new shell afterwards so `KINGSHAND_HOME` is picked up. On macOS and Linux it is
written into this folder's own gitignored `.claude/settings.local.json` instead, which every Claude
Code session started here reads.

**Every dependency is pinned.** `dependencies.json` records the exact version of herdr, the review
gate, `lavish-axi` and `tasks-axi` that this release was verified with, and the
oldest Claude Code it needs. The installer reports each one against what you have, and
`.\install.ps1 -SyncPins` moves each to its pin - never past it, only the copies the installer
itself owns, and never herdr while its server is running. The review gate's background service is
stopped for its move and started again. While a gate run is in progress the move is refused rather
than breaking that run - let it finish, then run `.\install.ps1 -SyncPins` again.
`/update` runs that for you after it moves to a new release.

### Talk to it

```powershell
cd kingshand
claude
```

The screen will be empty. That is normal and not a failed install: the session-start digest is
handed to the Hand as context rather than printed, and Claude Code says nothing until you do. Say
anything - `hello` will do - and the first reply opens by telling you where things stand.

1. **Write your standing instructions** in `instructions.md` - how you want to be addressed, your
   delivery defaults, your conventions. Read every session, never written to, gitignored.
2. **Register a repository.** `/annex D:\code\your-repo` - any path on any drive. It records the
   posture, offers to note that project's standing rules - how its tickets are tagged, folders
   never to touch, where its login is kept - and never clones. Every worker sent into that project
   gets those rules attached to its instructions without anyone passing them. Where several
   repositories work the same way, it records them as a family, and one shared rules file reaches
   every worker sent into any of them.
3. **Give it work.** *"fix the flaky login test in your-repo"*. You get a brief to approve before
   anything is dispatched.
4. **Check in.** `/survey` for where everything stands, `/audience` for what you missed.
5. **Keep memory current.** `/chronicle` before a context reset.

## How it works

```
   you
    |  describe the work
    v
  the Hand  ---- writes a brief, waits for your word
    |
    |  git worktree add + settings + folder trust
    v
  herdr pane ---- a real terminal it owns
    |
    v
  worker (Claude Code)  ->  <repo>\.claude\worktrees\<ticket>
    |
    |  the Hand watches the screen, not just a status word
    v
  report.md  ->  the landing gate  ->  your approval
```

Every worker is an ordinary interactive Claude Code session in a terminal herdr owns. That is what
makes it possible to read a worker's state while it runs, and to send text into one that has gone
astray - neither of which a detached background session allows.

## Built-in skills

Twenty-one, all project-local. Fourteen you invoke; seven the Hand loads for itself.

| Skill | What it is for |
|---|---|
| `setup` | Install and configure kingshand on this machine |
| `update` | Move this installation to the latest release, and say what changed |
| `annex` | Register a repository and its delivery posture. Never clones |
| `muster` | Dispatch and supervise workers across tickets and repos |
| `survey` | Where everything stands - the catch-up digest |
| `herald` | Owns reply shape, which is on by default. Load it to turn it off |
| `vigil` | Owns the usage pulse, which is on by default. Load it to turn it off |
| `parley` | Quick mode for small work - one or two line replies, nothing rendered, no review gate on the dispatch. Off until you say `quick question` |
| `fief` | A session for one project - every request routes there, and one worker makes a run of fixes on one branch in your own checkout, committing and pushing only when you say. Off until you say `<project> session` |
| `regency` | Hold the fleet while you are away, and batch what does not need you - `petition` below says what may be decided in your stead. Also `/afk` |
| `nights-watch` | Work the queue while you sleep - only items the backlog proves are decided, merging only where a project declares `+watch-merge`, pausing across a usage-window reset. `/nights-watch` |
| `audience` | What happened while you were away from this session |
| `chronicle` | Curate durable memory before a context reset |
| `counsel` | Break a story or a whole feature into work, and find where the stories overlap |
| `rally` | A worker that has stopped making progress |
| `decree` | Finishing an investigation without losing a decision that is yours |
| `inquest` | Diagnosing a reported bug before writing its brief |
| `petition` | Deciding an ask-user finding from the review gate, including in your stead while you are away |
| `statute` | Changing kingshand's own tracked material |
| `witness` | Exercising a front-end change in a real browser, and recording what was seen |
| `writ` | After a pull request, offering to move its work item to in review and attach the pull request as a link |

## Permissions, and what you are agreeing to

`.claude\settings.json` ships with `defaultMode: bypassPermissions`, and every worker gets the same
grant written into its own worktree before it starts. **Neither the Hand nor its workers will ask
you to approve a tool call.** That is deliberate - the Hand reads diffs, runs git and merges locally
hundreds of times in a session - but it is a real decision, and better made knowingly now than
discovered later.

What still constrains it:

- Workers run inside their own git worktree, never in your checkout - except the one worker of a
  `fief` session, which runs in your checkout only because you asked for it, on the branch you
  already have checked out. Its settings file there is recorded before it is edited and put back
  exactly at cleanup.
- Each worktree is recorded as trusted in your own `~\.claude.json` before its worker starts, so an
  unattended worker does not stop on Claude Code's folder-trust dialog with nobody there to answer.
  That entry is exactly the worktree kingshand just created - never its parent repository, except
  the checkout a `fief` session's worker runs in, and never
  the machine. An entry Claude Code already holds for that folder with the dialog not accepted has
  its flag set and nothing else in it changed. Where trust cannot be recorded - no
  `~\.claude.json`, or one that cannot be read or written - nothing is written and the worker is
  not started, with the reason said.
- Each worker may edit files under its own worktree's `.claude` folder - a skill, an agent - with no
  prompt, so a brief that allows a skill edit does not stop on a menu. That grant never reaches
  `~\.claude` or another repository, and never covers the folder's own `settings.json` or
  `settings.local.json`, which hold permissions.
- Nothing is dispatched into a repository you have not registered.
- Nothing pushes unless that project is registered with a push-capable posture, and nothing is
  merged on the forge unless that project's registry entry declares `+merge` - or `+watch-merge`,
  which night's watch alone reads - each off unless you write it.
- With `yolo` off, nothing goes to a server until you say so - not a push, a pull request, a
  comment, or a work item.
- `deny` blocks reads of `~\.ssh`, AWS credentials and `config\credentials\`, and blocks edits to
  `instructions.md` - your standing instructions are protected by the permission layer, not just by
  prose asking nicely. It also denies six tools the Hand never calls - `Artifact`, `SendFeedback`,
  `ScheduleWakeup`, `ReportFindings`, `ShareOnboardingGuide` and `ListAgents` - because a tool
  denied by name is taken out of context entirely, and their schemas cost about 16k tokens on every
  call. Remove a name from the list to get that tool back.

If you would rather approve each call, remove `defaultMode` from `.claude\settings.json`. Expect a
great many prompts.

## Layout

```
CLAUDE.md               the Hand's always-loaded instructions - identity, hard rules, contracts
VERSION                 this installation's version, and the only place it is written down
dependencies.json       the exact version of each dependency this release was verified with
bin\                    dispatch, worker state, registry, snapshot, digest, herdr, workspace prep,
                        version, self-update, browser verification, the away journal, the usage
                        window, a gate run's state and the wait on it, night's watch's guards,
                        the dependency pins, the work item link after a pull request, the
                        wait every worker runs on a server it started in the background, the
                        classifier that sizes a worker's checks to its change, and the cold
                        second review a change gets before it leaves the machine
.claude\skills\         twenty-one project-local skills. They load only in this directory
tests\                  the Pester suite
tools\herdr\            herdr at its pinned version, SHA-256 verified by the installer - gitignored,
                        and deliberately not on PATH
docs\                   the architecture decisions worth keeping
.no-mistakes.yaml       the branch kingshand's own work integrates into - dev, which every pull
                        request targets and every worker branches from, deliberately not the
                        branch a fresh clone lands on - and the review gate's guidance for
                        tests\Docs.Tests.ps1
instructions.example.md the template install.ps1 copies to instructions.md
bootstrap.ps1           the one-line install: clones this repository, checks out the latest release
                        and runs install.ps1 there
install.ps1             prerequisites and config - writes at most four things outside this
                        repository: KINGSHAND_HOME, LAVISH_AXI_PORT, two lines in your global
                        gitignore, and claude.exe ahead of npm's wrapper on PATH when your
                        machine only has the wrapper
```

Everything a run produces - `data\`, `state\`, `config\`, `tools\` and `instructions.md` - is
gitignored. That is not tidiness. It is the difference between publishing this tool and publishing
your own project registry.

## Tests

```powershell
Invoke-Pester -Path .\tests
```

`tasks-axi` must be on PATH or the backlog cases skip with a reason. Nothing else in the suite has
an external dependency, and nothing in it reads or writes your live `data\` or `state\`.

## Credit

Kingshand began as a Windows-native rebuild of ideas from
[firstmate](https://github.com/kunchenguid/firstmate) by Kun Chen, which runs on macOS and Linux.
Kingshand itself now runs on Windows, macOS and Linux. Several skills, the delivery-posture and
knowledge-routing contracts, the registry line format and the startup-memory estimate all come from
there. Where a rule here reads well, it is usually because it was proven there first.

What differs is the layer underneath. Firstmate supervises workers itself, across six terminal
backends and roughly 56,000 lines of shell. Kingshand keeps about 16,000 lines of PowerShell -
everything in `bin\` plus the installer - over a single terminal runtime, which is why it runs on
Windows at all, and why it cannot do some of what firstmate does. `docs\` records that trade and
what would reverse it.

## Licence

MIT. See `LICENSE`, which also carries firstmate's copyright notice for the portions derived from
it.