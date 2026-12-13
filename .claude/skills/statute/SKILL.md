---
name: statute
description: Reference for changing kingshand's own tracked material - `CLAUDE.md`, `bin\`, `.claude\skills\`, `tests\`, `docs\`. Load it before editing any of that material, whether working as the Hand directly or as a worker briefed on a kingshand-repo task. Covers the knowledge-placement decision tree, the one-owner rule for contracts, the rule ids that make a pointer to a rule checkable, the inline-stub pattern for content moved into a skill, size discipline for the always-loaded file, trigger hygiene for new skills, the rule that a prose rule needs a test, matching a new rule's form to the failure it is for, the dependency pins and their weekly refresh, and kingshand's style rules. Also load it to run that weekly refresh.
version: 1.0.0
---

# Statute

Load this before changing kingshand's own tracked material: `$env:KINGSHAND_HOME\CLAUDE.md`,
`bin\`, `.claude\skills\`, `tests\`, and `docs\`.

Every skill is project-local: it lives in `$env:KINGSHAND_HOME\.claude\skills\<name>\SKILL.md` and
loads only while Claude Code runs in this directory. Nothing here creates a junction, a symlink or
any other entry under `~\.claude\`, and a change that reintroduces one is a change that alters how
Claude Code behaves in every unrelated project on the machine.

`CLAUDE.md` is always loaded. Every line in it is paid for by every session, whether or not that
session ever reaches the situation the line describes, and conditional detail added inline instead
of routed to its right home is what makes an always-loaded file grow without bound. Applying the
rules below on every change is what keeps that from happening.

## Knowledge-placement decision tree

Before writing a new fact anywhere in this repo, ask where it belongs, in this order.

1. Does the Hand need this on every session or every turn to operate?
   If yes: `CLAUDE.md`, inline.
2. Does the Hand or a worker need it only in a nameable situation - an intake, a gate, a
   dispatch, a landing, a teardown, a specific lifecycle step, a reported bug?
   If yes: a skill under `.claude\skills\`, plus a one-line trigger pointer left inline in
   `CLAUDE.md`'s Skills section [rule:claude/skill-triggers].
3. Is it design rationale - why kingshand is shaped the way it is, what was considered and
   rejected, what a future change must not undo?
   If yes: `docs\`, as a dated design note.
4. Is it mechanics - exact parameters, exact commands, exact paths for a script?
   If yes: the script's own header and comment-based help in `bin\`, not prose in `CLAUDE.md`, a
   skill, or a second documentation owner.
5. Is it task or incident evidence - chronology, transcripts, branches, temporary paths, failed
   hypotheses, or delivery proof?
   If yes: keep it in that task's `$env:KINGSHAND_HOME\data\<id>\report.md`, after distilling every
   unique durable fact into its authoritative owner.

Stop at the first tier that answers yes. Do not place a fact at a more convenient tier than the one
this tree gives you.

## One-owner rule

Every contract - a data format, a state machine, a decision procedure - is stated in full exactly
once. Every other mention of it is a one-line cross-reference, never a restatement. `muster` owns the
whole dispatch-to-teardown procedure and `CLAUDE.md` carries one line pointing at it; that is the
shape.

**`bin\Herdr.psm1` is the only place that knows herdr's command line.** Every skill, script and
test above it speaks in workers, panes and states; none of them composes a herdr argument list.
That boundary is the point - herdr replaced the previous spawn layer, something will replace
herdr, and the surface that has to be rewritten stays one file instead of scattering across four
scripts and three skills the way the last one did.

A single deliberate one-line reinforcement at a genuine risk point is allowed, for example a
"don't forget X" placed exactly where forgetting X is costly. Restating the contract's substance a
second time is not allowed: the two copies will drift the moment only one is edited.

When you touch a contract, patch, replace, or prune the owner's existing language rather than
appending a new clause or paragraph wherever possible, then grep the repo for its other mentions
and update the cross-references, not duplicate the change into a second full copy.

**A setting is a contract too: before adding one, check whether an existing dimension already
answers it.** A new flag beside a question kingshand already asks - how far work goes for a
project, say - is a second way of saying one thing, and the two drift exactly as two copies of a
contract do. Make the new capability another answer to the existing question, and add a setting
only when no existing one can carry it. "A separate flag is smaller and touches nothing else" is
the reasoning this catches: it moves the cost onto every reader, who now has two places to look.
One proposed flag was withdrawn on exactly this (the `kh-two-discipline-rules` work item).

## Rule ids

**An owned rule that anything else points at carries a rule id where it is owned, and every
pointer to it cites that id.** The one-owner rule is enforced by reading, and when a rule moves
nothing else enumerates the places that pointed at it; a rule id turns those places into a list the
suite hands you. Of fifteen review findings against one change, thirteen were a pointer left aimed
at a rule's old position (`data\kh-outward-gating\report.md`).

The grammar is closed and matched literally, never parsed:

- **A declaration** is `<!-- rule:<owner>/<name> -->`, exactly so - one space inside each end of
  the comment. It is an HTML comment, so it renders as nothing. Put it on a line of its own, under
  the owning heading or as the last line of the owning paragraph or bullet, indented to match -
  never in the middle of a paragraph, which it would split in two, and never on a heading line,
  which a test may read word for word.
- **A citation** is `[rule:<owner>/<name>]`, written where the pointer is, and it renders as that
  text. Never follow it directly with `(` or `[`, which would make Markdown read it as a link.
- **The id** is lower-case letters, digits and `-`, either side of one `/`. The owner names the one
  file a declaration may sit in: `claude` is `CLAUDE.md`, a skill's name is its `SKILL.md`, and a
  design note's dated name is that note under `docs\`. The name says what the rule is, never where
  it sits - not a step number and not a position.

A pointer keeps the words a reader navigates by - "`muster` Step 7 owns the rule" - and adds the
citation; where it restated the rule it becomes the citation plus at most one short clause of
context. A rule pointed at only from inside its own file needs no id, and a pointer at a whole
skill rather than a rule inside it cites nothing. **Moving a rule to another owner renames its id**,
which is the point: every citation of the old one then fails.

`tests\RuleIds.Tests.ps1` reads every tracked Markdown file and fails, naming the file and the
line, on a citation nobody declares, an id declared twice or outside its owner's file, a declared
id nothing outside its own file cites, and anything that opens like an id and is not a whole one.
A rule owned but not cited yet, or text that opens like an id on purpose, is a literal exception in
`tests\rule-ids.psd1` with its reason - never a change to the test.

## Inline-stub pattern

When content moves out of `CLAUDE.md` into a skill, decide what stays behind by asking one
question: what must survive with no skill loaded? That is the trigger condition for loading the
skill, plus any safety-critical fact that fires in a situation the skill itself is not loaded for.
Everything else - the procedure, the mechanism, the surrounding detail - moves out completely.

Do not leave a partial restatement behind "just in case". A partial copy is exactly the duplication
the one-owner rule forbids.

The model to copy is `CLAUDE.md`'s Skills section [rule:claude/skill-triggers]: it keeps only when
to invoke `muster`,
`annex`, and `survey`, plus the standing reminder that reading `CLAUDE.md` is not a
substitute for loading the skill, and points everything else at the skill itself.

## Size discipline

Apply the decision tree above to every line you are about to add to `CLAUDE.md`. If an addition
needs more than a few lines of conditional detail (detail that matters only in a specific
situation) or reference detail (a file format, an exact schema, historical rationale), you are
almost certainly adding it to the wrong file.

`CLAUDE.md`'s token cost is paid by every session, every time. A skill's cost is paid only by the
sessions that actually load it. When in doubt, write the fact into the skill or doc first by
patching that owner's existing language, and add only the one-line trigger to `CLAUDE.md`.

## Trigger hygiene

<!-- rule:statute/trigger-hygiene -->
A new skill is dead weight if nothing loads it. Every new skill needs its load trigger declared
inline in `CLAUDE.md`'s Skills section [rule:claude/skill-triggers], in one line. State the
trigger as a condition ("load before
X", "load when Y is reported"), never as a vague pointer. The skill's own `description` must fire
on the situation as well, not only on a slash command, because a reference procedure is reached by
recognising the situation rather than by the user typing its name.

A skill exposed to the Hand and to workers alike is reachable from inside a dispatch, so say in
the skill which of the two is meant to load it and when.

Briefs for tasks that touch kingshand's own tracked material should tell the worker to load this
skill. Nothing in the dispatcher acts on that case. `Dispatch-Worker.ps1` does match the repo path
against `data\projects.md`, and it does add lines for a brief - one `Read first` line per standing
file it attached for the resolved project, in the dispatch file beside the brief rather than in the
brief itself - but it composes those lines itself and knows nothing
about what a task touches. Add the instruction to kingshand-repo briefs by hand instead, or put it
in `data\rules-kingshand.md`, which reaches every worker dispatched here without anyone passing it.

## Prose rules need tests

Kingshand's load-bearing rules live in prose - `CLAUDE.md` and the skills - not in code. Nothing in
the suite fails when someone softens a push prohibition, reintroduces the `yolo` truthiness bug, or
quietly deletes a gate, and that is exactly where an irreversible action on a real repository comes
from.

`tests\Docs.Tests.ps1` is the answer: it asserts that the rules in `CLAUDE.md` and the skills
actually exist, by pinning the specific wording that carries each rule, so deleting the rule fails
a test. A new rule that matters gets an assertion there in the same change that introduces it.

Assert on wording specific enough that the rule's deletion breaks the test - a check for a word
common enough to survive the rule's removal is worthless. Follow the existing `Assert-Phrase`,
`Get-DocText`, and `Get-CodeFence` helpers rather than inventing a parallel mechanism, and note
that containment is asserted with `.Contains` and not `Should -BeLike`, because the backtick is
PowerShell's wildcard escape character and a `-BeLike` pattern quietly stops matching backtick-rich
text it was copied from.

**A rule cites the file that holds its evidence and keeps one checkable number beside it, rather
than reproducing the breakdown inline.** The number keeps the rule's cost visible, which is the
reason its wording is pinned at all: an editor who cannot see what a rule cost will delete it. The
breakdown is what goes stale - every count beside a rule is a claim nobody re-measures, so an
inline breakdown writes tomorrow's stale claim into the file whose job is to prevent one. Name the
source - a design note under `docs\`, a task's `data\<id>\report.md` or its work item - and keep
one number a reader can check there. Four of the six review findings against one change were
about the numbers quoted beside its rules and none about a rule (`data\kh-dev-skills\report.md`).
This shapes rules written from here on; it does not open a pass over the existing ones.

For critical safety, routing, and gating behavior generally, prefer deterministic enforcement over
relying on agent memory alone. Keep the prose as the authority and discovery layer, and make the
test the thing that notices when the prose is gone.

## Match the form to the failure

**Where this comes from:** an external project's measurements on its own skill material. It is
unverified against kingshand's, so treat it as guidance for the next rule you write rather than a
law, and do not reopen an existing rule to match it.

Name the failure before choosing the form. A **shaping** failure is output coming out the wrong
shape rather than a rule being skipped; write a recipe there, saying what the output should look
like, because a prohibition reportedly backfires - producing more of the unwanted thing than a
positive instruction, and trending worse than no guidance at all. A **discipline** failure is a
rule understood and skipped anyway; a prohibition is right there, and it lands better paired with
the rationalisations it is meant to catch, so the reader recognises their own reasoning
mid-sentence.

Two corollaries. **Do not append a nuance clause to a recipe that works** - it degrades the recipe.
And **an exemption clause does not scope**: "this limit does not apply to code blocks" still
suppresses code blocks, so say what to do in that case instead of carving it out. `CLAUDE.md` hard
rule 5 is the worked example on our own material, a length prohibition with two exemptions hung
off it - and it stays as written, because this guidance shapes the next rule rather than
reopening one already in force.

## Dependency pins

<!-- rule:statute/dependency-pins -->
`dependencies.json` at the repo root records the exact version of every dependency a release was
verified with - herdr with each platform's SHA-256, the review gate, and the npm tools - and a
minimum for Claude Code, which updates itself. `install.ps1 -SyncPins` moves a user to those pins
and `/update` runs it, so **a pin is what every user ends up on, and is never moved past.**
`bin\Dependencies.psm1` owns the manifest's fields and how each version is read.

**Moving a pin is a maintainer's job, done weekly, and it ships only in a release.** **Only an
installation carrying the maintainer marker is asked about it**: the session-start digest raises the
weekly check only where the gitignored file `config\maintainer` exists, and says nothing of it
anywhere else. Nothing infers the marker from remotes or push rights. A maintainer turns it on
once, with `New-Item -ItemType File -Force "$env:KINGSHAND_HOME\config\maintainer"`, and deleting
the file turns it off. The refresh:

1. Run `bin\Update-DependencyPins.ps1 -Record`. It lists each pin, the latest published version,
   and whether moving to it crosses a breaking line, and records that the weekly check ran - **a
   run without `-Record` is a look and does not reset the clock** the session-start digest reads.
   **Recording the run also closes every open backlog item filed for the check**, so none is left
   to silence the digest; if it warns that one would not close, close it with `tasks-axi done`.
   **Whether a move breaks is decided by how the new version behaves, never by its number
   alone**: a newer version the number calls non-breaking is installed into a scratch directory,
   called the way `bin\` calls it and read for the fields `bin\` reads, and a call that answers in
   a shape `bin\` cannot read makes the move breaking. The suite stands in for every tool, so it
   cannot catch that: one weekly check called all four of its bumps non-breaking by their
   numbers, and one of them still broke the usage reader (`data\kh-pin-check-behaviour\report.md`).
   `bin\Dependencies.psm1`'s behaviour check owns what it installs and calls.
2. For each move whose `breaking` is false, bump the pin in `dependencies.json` on a branch - for
   herdr, the version, the protocol and every platform's SHA-256, copied from
   `https://herdr.dev/latest.json`. **A move whose `breaking` is blank was not settled and stays
   pinned** - the new version could not be installed or run, or `bin\` reads something of it a
   scratch copy cannot produce, which its `behaviourDetail` names - until it is checked by hand
   against what `bin\` reads. A move that could not be installed or run may be settled by a later
   week's check, but the review gate, herdr and lavish-axi always come back blank, because `bin\`
   reads answers of theirs no scratch copy produces: those three always need the check by hand,
   for herdr with step 3's live checks against a test server.
3. Run the whole suite, and for herdr the live checks against a separate test server that
   `docs\2026-10-22-herdr-0-9-5.md` describes. Ship only what passes, in that week's release.
4. **A breaking move stays pinned and becomes its own task** - a herdr protocol change or a major
   version is re-verified on its own branch, never folded into the weekly bump.

## Style rules

- Use `-`, never the long dash (U+2014). `tests\Docs.Tests.ps1` asserts this for every skill and
  for `CLAUDE.md`.
- A word banned in `tests\banned-words.psd1` never appears in tracked material, and
  `tests\Vocabulary.Tests.ps1` fails naming the file, the line and the word to use instead. Ban a
  word or add an exception in that list, never in the test, and keep every exception a literal
  file or phrase rather than a rule about context.
- Never mention Claude, AI, an assistant, or a model in anything that reaches a git remote or Azure
  DevOps: ticket text, commit messages, PR bodies. This is hard rule 3
  [rule:claude/no-tool-names-outward] and it does not bend.
- Never add an agent name as a commit co-author.
- Wrap tracked Markdown to match the existing skills, at roughly 95 columns, and keep paragraphs
  as paragraphs rather than one sentence per line.
- Scripts under `bin\` are PowerShell 7: open with `#Requires -Version 7.0` and
  `Set-StrictMode -Version Latest`, as `Crew.psm1` and `Projects.psm1` do.
- A module under `bin\` imports a nested module **without** `-Force`; a script may force its own
  top-level imports. `-Force` removes the module before re-importing it, and the removal takes the
  copy the calling script already had, so that script silently loses the nested module's functions
  partway through and dies with "not recognized" from a module it never touched - which is how
  `Test-CrewPrereqs` printed every check OK and then lost `Get-KingshandHome`. `Herdr.psm1`,
  `Index.psm1`, `Memory.psm1` and `Projects.psm1` point their import line back here, and
  `tests\Index.Tests.ps1`, `tests\Memory.Tests.ps1` and `tests\Projects.Tests.ps1` pin the
  Index, Memory and Projects edges.
- **A helper under `bin\` that returns a collection returns one
  `[System.Collections.Generic.List[object]]`, whole: `return , $list`.** The caller assigns it -
  `$x = Get-Thing` - and counts, indexes, loops or pipes `$x`; a call used in place is
  parenthesised, as `(Get-Thing).Count` or `(Get-Thing) | ...`. Never `@(Get-Thing)`,
  `Get-Thing | ...` or `foreach ($i in Get-Thing)`: each sees the list as one item. A bare
  `return $list` is not the rule, because PowerShell enumerates a List on return exactly as it does
  an array and the caller gets `$null`, one item or an array by count. A helper relaying another's
  list returns the call itself or `return , $x`, never `return $x`.
  `tests\CollectionReturn.Tests.ps1` holds the measurement, and each such helper has a test of its
  shape at zero, one and many items.
- `yolo` is the string `'on'` or `'off'`, never a boolean. Test it as `-eq 'on'`; `if ($proj.yolo)`
  is true for `'off'` because every non-empty string is truthy in PowerShell.
- Tests live in `tests\` as Pester, named `<Subject>.Tests.ps1`. Extend an existing file rather
  than inventing a new runner.
- Tests must exercise behavior through a public interface and must never assert
  implementation-source bytes, with the deliberate exception of the prose assertions above, whose
  subject genuinely is the text.
- The whole suite must pass before a change is done: `Invoke-Pester -Path $env:KINGSHAND_HOME\tests`.
