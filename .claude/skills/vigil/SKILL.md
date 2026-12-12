---
name: vigil
description: Owns the usage pulse, and it is on by default - one line saying how much of the usage window is spent and what each live worker is doing, printed when something has changed, plus one still-on line after each full quiet hour. Load this only to change that: when the user asks what the pulse is, asks to turn it off or back on for this session, asks for a different cadence, asks why they have heard nothing, or invokes /vigil. Also holds why a dispatch is refused near the limit, why a usage reading that could not be taken never blocks one, and why a window held at its limit still does.
---

# Vigil

A vigil watches through the night and speaks only when something happens.

**The pulse is the default. It is already on, in every session, without this skill being loaded.**
The rule lives in `CLAUDE.md`'s Escalation and etiquette section [rule:claude/usage-pulse] so it
applies whether or not anyone reads this file - a rule that only exists in an unloaded skill is not
in force. Nothing here
auto-invokes at session start and nothing can: a skill loads when the Hand loads it, which is why
the standing behaviour is stated where it is rather than here. What does arrive unasked is the
session-start digest, which carries the arming command itself - see `## Arming it` below.

This skill exists for four things: what the line means, the switch that turns it off, the refusal
that fires near the limit, and why an unreadable reading never blocks work.

## The line

One line, hard cap, however many workers are live:

```
3% session / 62% week (personal) - 2 running: kh-usage-watch running checks, emgee-seo waiting on you
```

How much of each usage window is spent, the session first, which account they belong to, how many
workers are running, and a few words on each. Where more workers are live than fit,
the tail becomes a count - `+3 more` - rather than a second line.

**Two windows are watched, not one, and the line shows both, session first.** An overnight run sits
comfortably inside the five-hour session window while burning the week, and the weekly window
resets in days rather than hours, so tripping that one costs far more. One figure alone could not
be placed - a weekly 5 read against a session 3 looks like a wrong number - so both are said. The
dispatch refusal still acts on, and names, only the one nearer its limit.

**Two windows at the same figure are said once, naming both** - `5% session and week (personal)`.
**A window that cannot be read stays in the line as unreadable** - `3% session / week unreadable
(personal)` - whether the reading did not report it, its figure was not a number, or it has already
reset. It is never left out, because a line missing one window reads as a line about one window.

**The account is named because the reading silently follows it.** The percentage always describes
whichever account is active at the time, so a switch changes which pool it is about with nothing
otherwise visible. Two readings either side of a switch are never compared - the pulse speaks again
instead, because silence would say they were one quota sitting still.

**A held reading is said as a floor, never as a measurement:**

```
at least 91% used (held, session, personal) - 1 running: kh-usage-watch working
```

That is the shape of a window already read at or past 90 percent: the reader is not reading it
again until it resets, and the figure is the last one it read. **A
floor names only the window it bounds**, because it is a lower bound on that one window alone.
Consumption never falls inside a window, so the figure is a lower bound - true, but not current.
It is said as "at least" and rounded down, because rounding a lower bound up claims more than the
reading supports: at a true 91.2, "at least 92%" is a sentence the evidence does not carry.
Nothing is guarded by these digits - the refusal compares the exact figure, never the rounded one.

Three things it never does. It never invents a percentage: where nothing could be read at all the
line opens `usage unknown` and says nothing more confident than that - the Hand's own rule for any
figure [rule:claude/say-only-what-is-established]. It never invents a phase: a
stage it does not recognise is reported as `phase not known`, and a gate run it cannot read as
`phase unreadable`, rather than guessed at or quietly dropped. And it never narrates: apart from the still-on line below, it never speaks when
nothing has changed.

**It takes no reading while no worker is running**, and the line says so -
`usage not read while nothing runs - nothing running`. The number barely moves with nothing
spending it, and the first dispatch takes its own fresh reading before it starts.

**Running means a helper live right now, never a stage in the record.** A worker is counted and
named only while the liveness reader lists its helper and its work is not over. Work merged,
reported or failed is left out even while its helper waits for cleanup - counting it once printed
`8 running` with one helper working - and so is a record still saying it is working for a helper
that is gone. **Where liveness cannot be read the line says `running count unknown` and what could
not be read**, never a number and never `nothing running`, and it takes a reading, because a helper
may be spending. Where liveness cannot be read but the record holds no unfinished work, nothing
kingshand dispatched can be running, so the line says `nothing running` and takes no reading.
`Get-UsageRunning` in `bin\Usage.psm1` owns the join.

**A worker still on its own work takes its phase from its own gate run, never from the stage it
was dispatched at.** Nothing writes a worker's progress back to its record, so a record saying
`dispatched` once had the pulse call a worker on its second review-gate park `starting`. While the
record is at `dispatched` or `implementing`, the gate run on the worker's own branch decides:
`running checks` or `checks parked on a decision` while a run is in progress, and `working` where
its branch has no run in progress - a run that has finished is history, because the branch outlives
it. **A gate that cannot be read says `phase unreadable`**, never the stage it replaces.
Once the Hand has moved the record on, the record answers. `Get-WorkerPhrase` owns the mapping.

## The still-on line

<!-- rule:vigil/still-on-line -->
**Once a full hour passes with nothing said, the pulse says one still-on line, then waits another
full quiet hour before the next:**

```
still on, nothing new since 14:05 - 2 running
```

It names the local time of the last real line - with the day, where that was not today - and how
many workers are running, `nothing running`, or `running count unknown`. A pulse that has died
and a pulse with nothing to say both print nothing, and the King read that silence as breakage
three times; one line an hour is what tells them apart. So **a silent interval under an hour is
the pulse working, and an hour with no line at all is a pulse that has stopped** - re-arm it as
`## Arming it` says.

A still-on line is not a change. It moves only the quiet hour's clock, never what the pulse compares
against, so a real change after it still speaks at once - and every real change speaks at once
regardless of the hour. It takes no reading of its own: the tick that says it reads exactly what any
tick reads, which is nothing at all while nothing runs. Relay it like any other pulse line.

## Where the number comes from

**A one-turn headless probe is the only source, and when it cannot answer nothing else is
asked** - the reading is `usage unknown`. **From 90 percent nothing reads that window
again until it resets, apart from the one confirming read after it** - the last tenth keeps the
watch alive across the gap. `bin\Usage.psm1` owns the probe and the hold, and
`docs\2026-09-05-usage-window-watch.md` records what a probe costs.

**Relay it as it comes.** It is already written in the King's nouns, so it needs no translating, no
preamble and no sentence around it. A pulse the Hand paraphrases into a paragraph is the progress
narration hard rule 6 [rule:claude/escalate-real-decisions] forbids, arriving by the back door.

## Arming it

One background job per session, armed once at session start, in the shape `muster` Step 4 already
uses for worker waits [rule:muster/arm-watch]:

```powershell
Import-Module $env:KINGSHAND_HOME\bin\Usage.psm1
Watch-UsagePulse
```

**A harness-tracked background job, never with `&` and never as a detached process.** An untracked
process reaches nobody, which is the same failure as a wait nothing is watching.

**The session-start digest carries that command in its `RE-ARM:` section, so arming it is not
something anybody has to remember.** `CLAUDE.md`'s Recovery section owns the rule
[rule:claude/recovery]; this owns what
the job itself does. A restart kills the job along with every other one the last session armed, and
because the pulse can be quiet for up to an hour there is nothing to notice until that hour has gone
by with no still-on line - which is how "no tokens, no updates" was reported twice in one day.

**No count, ever - it runs until the session ends.** That is the default, and the reason is that
a session runs for hours: `-Count 3` at the default cadence is fifteen minutes, and
what follows the third tick is silence that no still-on line will ever break. Any
finite count is a promise to go quiet at a moment nobody will notice.

Five minutes between pulses by default, and two once a reading is at or above 85 percent - the
King's cadence, set on 2026-10-22, which `bin\Usage.psm1` owns for the pulse and night's watch
alike. `-IntervalMinutes` and `-CloseIntervalMinutes` change them for a session that wants a
different cadence, and `bin\Usage.psm1` owns every other parameter and what it does.

**Say in one line that it is on when you arm it.** The first tick speaks whatever the reading is,
because there is nothing yet to compare it against, so that line arrives on its own - but a reader
who was never told the pulse started has no way to tell the quiet that follows from a pulse that
never ran. One line, at arming time, and nothing further from you: after that, the pulse's own
still-on line is what keeps a quiet hour legible.

This one polls on a timer, and that is not the worker-wait rule being broken. A wait on a worker is
an event and must never be a loop - `muster` Step 4 owns that [rule:muster/arm-watch]. "Nothing
has
changed for five minutes"
is not an event anything can push, so the pulse is the one thing here that is allowed a clock, and
it rides beside the waits rather than over them.

## Turning it off, and back on

Off when the user asks - "stop the pulse", "no usage updates", "quiet", `/vigil off`. Confirm in one
line and arm nothing for the rest of the session. Back on when they ask. Neither survives the
session, because the default is on.

**Permanently off is a line in `instructions.md`**, which is theirs to write and the Hand's to read.
That file is injected in full at session start, so honouring it is the Hand reading its own
instructions and arming nothing - it is not a setting, not a flag, and not a file anything greps.

**Nothing in `bin\` matches a phrase out of `instructions.md`, and nothing may start.** The
session-start digest prints that file whole, which is the entire mechanism and the only handling of
it there is. It is free prose written by a person and its case space is open, so a script matching a
phrase in it is exactly the open-ended scanner the standing criteria forbid - the kind of parser
that goes on producing review rounds because there is no round after which it is finished. The
switch is a person's word, read by the Hand.

The Hand cannot put that line there for them. Where a session teaches you it belongs there, say so
and let the King write it.

## The refusal near the limit

<!-- rule:vigil/refusal-near-limit -->
Dispatch refuses a new worker once the usage window is 90 percent spent, and says so by name so the
Hand can relay it. `bin\Dispatch-Worker.ps1` owns the threshold and the wording; the reason is that
a worker started into the last few percent of a window dies mid-run and leaves the work half done,
and that refusing before anything is created costs a message where refusing later costs a worktree,
a branch and a session.

**It fails open on a reading nobody could take, deliberately.** When the probe cannot answer - no
Claude Code to run, a turn that did not finish in time, or an answer that would not parse - it
warns and dispatches anyway. This is the same call the prompt-box guards already made for an
unreadable screen: a blind guard that blocks everything costs more than one that lets work through
and says it could not see. A reader that breaks must never make kingshand undispatchable.

So there are three answers and not two, and the third is the point: a percentage that was read, a
settled "nothing here reports this", and a lookup that did not settle. Only the first ever refuses
**as a measurement**.

**A held window is the one unknown that still refuses, and it refuses on its floor rather than on
a number.** The held figure is never passed off as current - a figure from an earlier moment
presented as a measurement is the failure that once put 10 percent in front of the King when the
truth was 42 - so it never becomes a percentage. But consumption never falls inside a window, so it
is a true lower bound, and the dispatch is refused with a message that says plainly it refused on
the hold and when the window clears. **A held window is at the limit whatever the threshold**: from
90 percent the reader does not read it again until it resets, so a dispatch is refused on the hold
even where `-UsageThresholdPercent` is set above the figure it was held at, and night's watch
pauses on it at any `-ThresholdPercent`.

## What it never does

- **It never blocks a dispatch because the reader broke.** A probe that could not run, did not
  finish or answered with something that would not parse warns and goes ahead. The one refusal
  without a current reading is a window held at its limit, which is a lower bound on the real figure
  rather than a guess at it. See above.
- **It never switches accounts and never reads a credential.** It reads the active account's *name*,
  from one file holding one word, because a percentage with no pool attached cannot be placed.
  Nothing here opens a credential file or calls the account-switch script, and no code path may be
  added that does.
- **It never resumes work when the window resets.** That belongs to other work and is not wired in
  here.
- **It never narrates progress.** A pulse that spoke every interval regardless would be exactly the
  thing hard rule 6 [rule:claude/escalate-real-decisions] forbids, which is why silence is its
  common case.
- **It relaxes no hard rule.** Nothing here touches delivery posture, landing authority, or what may
  be done without the user.
