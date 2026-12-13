# The rules that decide whether a background worker pushes, lands, merges or is torn down live
# in prose, not in code - CLAUDE.md and the two skills. Nothing in the suite failed if someone
# reintroduced the `yolo` truthiness bug or deleted a push prohibition, which is exactly where
# an irreversible action on a real repository comes from. These assert on the specific wording
# that carries each rule, so deleting the rule fails the test; a check for a word common enough
# to survive the rule's deletion would be worthless.
#
# Containment is asserted with .Contains, not `Should -BeLike`. Every phrase below is thick with
# backticks, and the backtick is the escape character in a PowerShell wildcard - a -BeLike
# pattern quietly stops matching the literal text it was copied from.

BeforeAll {
    $script:Root      = Split-Path $PSScriptRoot -Parent
    $script:HandMd = Join-Path $script:Root 'CLAUDE.md'
    $script:MusterMd    = Join-Path $script:Root '.claude\skills\muster\SKILL.md'
    $script:ImportMd  = Join-Path $script:Root '.claude\skills\annex\SKILL.md'
    $script:SurveyMd = Join-Path $script:Root '.claude\skills\survey\SKILL.md'
    $script:DiagnosticMd = Join-Path $script:Root '.claude\skills\inquest\SKILL.md'
    $script:AskUserMd    = Join-Path $script:Root '.claude\skills\petition\SKILL.md'
    $script:GuidelinesMd = Join-Path $script:Root '.claude\skills\statute\SKILL.md'
    $script:AudienceMd       = Join-Path $script:Root '.claude\skills\audience\SKILL.md'
    $script:StuckMd      = Join-Path $script:Root '.claude\skills\rally\SKILL.md'
    $script:ChronicleMd       = Join-Path $script:Root '.claude\skills\chronicle\SKILL.md'
    $script:HoldMd       = Join-Path $script:Root '.claude\skills\decree\SKILL.md'

    # The bootstrap skill and the script it runs. Both are read as text here and neither is ever
    # executed: a test that ran the installer would install software onto whatever machine the
    # suite happens to be on.
    $script:SetupMd      = Join-Path $script:Root '.claude\skills\setup\SKILL.md'
    $script:InstallPs1   = Join-Path $script:Root 'install.ps1'

    # The three ported reference skills carry no code fences, so their frontmatter is the only
    # machine-read part of them. A skill whose frontmatter does not parse is silently not a skill
    # at all - it never loads, and nothing else in the suite would notice.
    function Get-Frontmatter {
        param([Parameter(Mandatory)][string]$Path)
        $lines = @(Get-Content -Path $Path)
        if ($lines.Count -lt 2 -or $lines[0].Trim() -ne '---') { throw "$Path has no opening frontmatter fence." }
        $end = -1
        for ($i = 1; $i -lt $lines.Count; $i++) {
            if ($lines[$i].Trim() -eq '---') { $end = $i; break }
        }
        if ($end -lt 0) { throw "$Path has no closing frontmatter fence." }
        $map = @{}
        foreach ($line in $lines[1..($end - 1)]) {
            if ($line -match '^([A-Za-z][A-Za-z0-9_-]*):\s*(.*)$') { $map[$Matches[1]] = $Matches[2].Trim() }
            elseif ($line.Trim()) { throw "$Path frontmatter line is not a key: value pair: $line" }
        }
        $map
    }

    # Every assertion runs against normalised text, so a rule stays found when a sentence is
    # re-wrapped across lines or set as a blockquote, and stays lost when its words are actually
    # removed. Blockquote markers go first: a `> ` at a wrapped line's head would otherwise land
    # in the middle of the sentence.
    #
    # A rule id is dropped too - a declaration and the space after it, a citation and the space
    # before it - so citing a rule from inside a pinned sentence leaves the pin matching, and the
    # pin keeps guarding the rule's words while tests\RuleIds.Tests.ps1 guards the ids. Both forms
    # are statute's closed grammar, matched exactly.
    function ConvertTo-NormalisedText {
        param([Parameter(Mandatory)][string]$Text)
        $flat = (($Text -replace '(?m)^[ \t]*>[ \t]?', '') -replace '\s+', ' ')
        ($flat -replace '<!-- rule:[a-z0-9-]+/[a-z0-9-]+ --> ?', '') -replace ' ?\[rule:[a-z0-9-]+/[a-z0-9-]+\]', ''
    }

    function Get-DocText {
        param([Parameter(Mandatory)][string]$Path)
        ConvertTo-NormalisedText (Get-Content -Path $Path -Raw)
    }

    # Fenced code blocks are what a reader copies and runs. A rule may be argued against in
    # prose; it must never appear as an instruction inside a fence.
    function Get-CodeFence {
        param([Parameter(Mandatory)][string]$Path)
        $blocks = [System.Collections.Generic.List[string]]::new()
        $inside = $false
        $buffer = [System.Collections.Generic.List[string]]::new()
        foreach ($line in (Get-Content -Path $Path)) {
            if ($line -match '^\s*```') {
                if ($inside) { $blocks.Add(($buffer -join "`n")); $buffer.Clear() }
                $inside = -not $inside
                continue
            }
            if ($inside) { $buffer.Add($line) }
        }
        # Returned WITHOUT the leading-comma idiom on purpose. That idiom stops the pipeline
        # unrolling the array, so `Get-CodeFence ... | Where-Object { $_.Contains(...) }` would
        # hand Where-Object the whole array as one item and .Contains would silently become an
        # element-equality test that never matches. Call sites wrap in @() instead.
        $blocks.ToArray()
    }

    # The muster skill split on its own step headings, so a gate is asserted at its own site
    # rather than anywhere in the file.
    function Get-MusterStep {
        param([Parameter(Mandatory)][string]$Heading)
        $parts = (Get-Content -Path $script:MusterMd -Raw) -split '(?m)^## '
        $hit   = @($parts | Where-Object { $_.StartsWith($Heading) })
        if ($hit.Count -ne 1) { throw "Expected exactly one '## $Heading' section, found $($hit.Count)." }
        ConvertTo-NormalisedText $hit[0]
    }

    # Get-MusterStep cannot serve for Step 2. The brief template inside that step carries its own
    # `## Goal`, `## Scope` and `## Done means` headings, so the step splitter cuts Step 2 off at
    # the first of them and returns a fraction of it. This bounds the region by its two step
    # headings instead, so a rule moved out of Step 2 stops matching rather than passing from
    # wherever in the file it landed.
    function Get-MusterRegion {
        param(
            [Parameter(Mandatory)][string]$FromHeading,
            [Parameter(Mandatory)][string]$ToHeading
        )
        $text  = Get-Content -Path $script:MusterMd -Raw
        $start = $text.IndexOf("`n## $FromHeading")
        $end   = $text.IndexOf("`n## $ToHeading")
        if ($start -lt 0) { throw "No '## $FromHeading' heading in the muster skill." }
        if ($end -le $start) {
            throw "'## $ToHeading' does not follow '## $FromHeading' in the muster skill."
        }
        ConvertTo-NormalisedText $text.Substring($start, $end - $start)
    }

    # CLAUDE.md loads on every turn, so a rule that survives only as a stray sentence elsewhere in
    # the file is not the rule any more. The four ported sections are asserted at their own
    # headings, the same way a muster gate is asserted at its own step.
    function Get-HandSection {
        param([Parameter(Mandatory)][string]$Heading)
        $parts = (Get-Content -Path $script:HandMd -Raw) -split '(?m)^## '
        $hit   = @($parts | Where-Object { $_.StartsWith($Heading) })
        if ($hit.Count -ne 1) { throw "Expected exactly one '## $Heading' section in CLAUDE.md, found $($hit.Count)." }
        ConvertTo-NormalisedText $hit[0]
    }

    function Assert-Phrase {
        param(
            [Parameter(Mandatory)][string]$Text,
            [Parameter(Mandatory)][string]$Phrase,
            [string]$Where = 'the document'
        )
        $Text.Contains($Phrase) | Should -BeTrue -Because "$Where must still say: $Phrase"
    }

    # A skill whose description lists its sections one-for-one can drift from them two ways: a
    # section added that the description never names, and a section deleted that the description
    # still advertises. This holds both, from one table of literals per skill - each row one `## `
    # heading and the exact words the description carries for it. Nothing derives one side from
    # the other, and nothing splits the description into a list.
    #
    # Added: the file's `## ` lines must equal the table's headings, which forces a row, and every
    # row's phrase must be in the description. Deleted: the heading comparison forces the row out,
    # and then the clause after -LeadIn, with every table phrase taken out of it, must leave
    # nothing but commas, spaces and `and` - so a phrase left behind for a section that is gone is
    # residue, and fails. The clause ends at the first full stop, which holds only while no phrase
    # carries one, and the helper says so rather than assuming it. Only list punctuation is
    # tolerated, never the words or their order, so a description reworded around its list stays
    # free to change; the whole sentence was weighed as one literal and rejected for exactly that
    # (the `kh-statute-description-stale` work item).
    #
    # The `## ` lines are headings only outside a fence, so the file must carry none, and the
    # helper holds it to that instead of quietly mis-reading one.
    function Assert-DescriptionCoversSections {
        param(
            [Parameter(Mandatory)][string]$Path,
            [Parameter(Mandatory)][hashtable[]]$Coverage,
            [Parameter(Mandatory)][string]$LeadIn
        )
        $skill = Split-Path (Split-Path $Path -Parent) -Leaf

        @(Get-CodeFence $Path).Count |
            Should -Be 0 -Because "this check reads $skill's ``## `` lines as headings, which holds only while the file carries no fence"

        $headings = @(Get-Content -Path $Path |
            Where-Object { $_.StartsWith('## ') } |
            ForEach-Object { $_.Substring(3).Trim() })
        ($headings -join ' | ') |
            Should -Be (@($Coverage.Heading) -join ' | ') `
            -Because 'a section added, renamed, removed or reordered must move the table in this test with it'

        $description = (Get-Frontmatter $Path)['description']
        foreach ($row in $Coverage) {
            $description.Contains($row.Phrase) |
                Should -BeTrue -Because "the description must name the '$($row.Heading)' section as '$($row.Phrase)'"
            $row.Phrase.Contains('.') |
                Should -BeFalse -Because "the clause ends at its first full stop, so '$($row.Phrase)' must not carry one"
        }

        $start = $description.IndexOf($LeadIn)
        $start | Should -BeGreaterOrEqual 0 -Because "$skill's description must still introduce its sections with '$LeadIn'"
        $description.IndexOf($LeadIn, $start + 1) |
            Should -Be -1 -Because "'$LeadIn' must open exactly one clause in $skill's description"
        $from = $start + $LeadIn.Length
        $end  = $description.IndexOf('.', $from)
        $end | Should -BeGreaterThan $from -Because "the '$LeadIn' clause in $skill's description must end with a full stop"

        $residue = $description.Substring($from, $end - $from)
        foreach ($row in $Coverage) { $residue = $residue.Replace($row.Phrase, '') }
        ($residue -replace '\band\b|[\s,]', '') |
            Should -BeNullOrEmpty -Because "every subject the '$LeadIn' clause names must still have its section in $skill, and this is left over: '$($residue.Trim())'"
    }
}

Describe 'yolo is tested as a string, never for truthiness' {
    It 'CLAUDE.md rule 2 names the exact comparison' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase "``yolo`` is the string ``'on'`` or ``'off'``, never a boolean - test it with ``-eq 'on'``"
    }

    It 'the muster skill states the comparison where the project is resolved' {
        Assert-Phrase -Text (Get-MusterStep 'Step 1 - Intake') -Where 'muster Step 1' `
            -Phrase "Always test it as ```$proj.yolo -eq 'on'``"
    }

    It 'the dispatch gate decides on -eq ''on''' {
        $step = Get-MusterStep 'Step 3 - Gate one'
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase "The test is ```$proj.yolo -eq 'on'``, and nothing else"
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase "When ```$proj.yolo -eq 'off'``, dispatch nothing until they approve"
    }

    It 'the landing gate decides on -eq ''on''' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase "The test is ```$proj.yolo -eq 'on'``, and nothing else"
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase "When ```$proj.yolo -eq 'off'``, **render the evidence and wait**"
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase "When ```$proj.yolo -eq 'on'``, the waiting is skipped"
    }

    # The gate said "render the diff and poll lavish" and nothing ran it. Gate one carried a
    # concrete Render-Review command; gate two carried a sentence, and a sentence is not a step.
    # Measured: lavish was invoked zero times across a full working session, with the landing
    # decision delivered as chat prose instead.
    It 'the landing gate carries a runnable render, not a description of one' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        $step | Should -Match 'Render-Review\.ps1' -Because 'gate one has the command and gate two needs it too'
        $step | Should -Match 'lavish-axi poll' -Because 'rendering without polling waits on nothing'
        # The first draft of this block said -OutPath. Render-Review takes -OutputPath, so it would
        # have thrown the first time anyone ran the landing gate. Documented commands are not
        # exercised by anything, which is exactly why the parameter name is pinned here.
        $step | Should -Match '-OutputPath' -Because 'the real parameter name, verified by running it'
        $step | Should -Not -Match '-OutPath\b' -Because 'that name does not exist and fails at the gate'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase 'do not summarise a diff into chat and ask for a yes'
    }

    It 'no bare truthiness test appears in a runnable code block in <file>' -ForEach @(
        # minFences guards each case against passing vacuously if fence parsing ever breaks.
        # CLAUDE.md carries no code blocks at all, so it is covered by the next test instead.
        @{ file = 'CLAUDE.md';                      minFences = 0 }
        @{ file = '.claude\skills\muster\SKILL.md';           minFences = 20 }
        @{ file = '.claude\skills\annex\SKILL.md'; minFences = 5 }
    ) {
        $blocks = @(Get-CodeFence (Join-Path $script:Root $file))
        $blocks.Count |
            Should -BeGreaterOrEqual $minFences -Because "fence parsing must still find $file's code blocks"
        foreach ($block in $blocks) {
            $block.Contains('if ($proj.yolo)') |
                Should -BeFalse -Because "$file must never instruct a bare truthiness test"
        }
    }

    It 'CLAUDE.md does not show the bare test anywhere, even as prose' {
        (Get-DocText $script:HandMd).Contains('if ($proj.yolo)') |
            Should -BeFalse -Because 'rule 2 states the comparison to use and nothing else'
    }

    It 'every prose mention of the bare test is there to refute it' {
        $text = Get-DocText $script:MusterMd
        $hits = [regex]::Matches($text, 'if \(\$proj\.yolo\)')
        $hits.Count | Should -BeGreaterThan 0 -Because 'the trap itself must stay documented'
        foreach ($h in $hits) {
            $tail = $text.Substring($h.Index, [Math]::Min(160, $text.Length - $h.Index))
            $tail | Should -Match 'is true for|treats every project' `
                -Because 'a bare test may only ever be mentioned in order to reject it'
        }
    }
}

Describe 'the push-capable set is stated consistently' {
    It 'the muster skill names all three push-capable modes where a worker may push' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8 - Land') -Where 'muster Step 8' `
            -Phrase ("push-capable - ``direct-PR``, ``no-mistakes``, or a " +
                     "``no-mistakes-prod-only`` project resolved to one of those")
    }

    It 'close-out is restricted to the same three modes' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ("Only for ``direct-PR`` and ``no-mistakes`` (including " +
                     "``no-mistakes-prod-only`` resolved to either)")
    }

    It 'the import skill requires an origin remote for a push-capable mode' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase 'a push-capable mode requiring an `origin` remote'
    }

    It 'local-only and review-only are never counted as push-capable' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8 - Land') -Where 'muster Step 8' `
            -Phrase ("Never for ``local-only`` or ``review-only``, whose briefs forbid it outright, and never " +
                     "for a project that is not registered at all")
    }
}

Describe 'the local-only push prohibition survives' {
    It 'the local-only Done-means block forbids push, PR and merge' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Stop on the branch') })
        $fences.Count | Should -Be 1
        $fences[0].Contains('Stop on the branch. Do not push. Do not open a PR. Do not merge.') |
            Should -BeTrue -Because 'the local-only Done-means block carries the whole prohibition'
    }

    It 'the skill forbids removing that prohibition' {
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'the muster skill' `
            -Phrase 'Never remove the push prohibition from the `local-only` variant'
    }

    It 'an unregistered project is never pushed' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate floors' `
            -Phrase 'Never push a project that is not registered with a push-capable posture'
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase 'never pushes a project that is not registered with a push-capable posture'
    }
}

# Merging on the forge was an absolute "never" stated in three places, and all three were false:
# the Hand already merges kingshand's and aegis-manager's own green pull requests on a permission
# the King granted in the registry description. It is now a per-repository permission that is off
# unless declared, with muster Step 7 owning the rule and the other two mentions reduced to
# pointers. These assert the default stays off and the owner keeps saying so.
Describe 'merging on the forge is a per-repository permission, off unless declared' {
    It 'the landing gate floor names the permission rather than an absolute never' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('Merge on the forge only where this project''s registry entry declares ' +
                     '`+merge`, and never otherwise')
        $step.Contains('Never merge on the forge.') |
            Should -BeFalse -Because 'the absolute was false on two live projects and is gone'
    }

    It 'Step 7 owns the rule in full' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**Merging on the forge is a per-repository permission, and it is off ' +
                     'unless declared.**')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase "Test it as ```$proj.merge -eq 'on'``"
    }

    # Unreadable must never read as permitted, and must never read as a state word either:
    # Get-ProjectEntry throws instead of returning 'off', which Projects.Tests.ps1 forces.
    It 'every way of failing to read it means do not merge' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('including on an entry the parser could not read in full, whichever way ' +
                     'it failed')
        # The two failures differ in what survives, and a reader who thinks an unrecognised token
        # drops the mode too forms the wrong model of the parser at the step that decides a merge.
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('an unknown mode drops the whole annotation, while an unrecognised token ' +
                     'keeps the mode and the `yolo` it did read and forces merge off on its own')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase '**`$proj.merge` reads `''off''` either way**'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('Where the registry cannot be read there is no value at all, because ' +
                     '`Get-ProjectEntry` throws rather than guessing')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**Every one of those means do not merge, and none of them ever means ' +
                     'the other way.**')
    }

    It 'it is stated as neither a mode nor a posture' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase '**It is not a mode and not a posture of its own.**'
    }

    # The permission answers who may merge. What may be merged is unchanged, and a floor quietly
    # dropped here is how a red run gets merged on a project that was allowed to merge green ones.
    It 'green is unchanged by the permission' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase ('**The permission changes who may merge, never what may be merged.** Every ' +
                     'floor above still holds in full')
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase ('never merge a run whose gate did not complete every step through `pr` ' +
                     'with a clean attribution scan')
    }

    # A dispatch that ran no review gate leaves a brief on disk and the memory of why in a session
    # that may not survive. Without this floor a restart meets an ordinary-looking green branch on
    # a +merge project and merges a run nothing reviewed. The floor reads the durable marker rather
    # than a gate outcome, so it holds on the direct-PR limb where there is no gate to have missed.
    It 'refuses a forge merge on a run whose own record says it had no review gate' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Never merge on the forge a run whose brief or `report.md` carries the line ' +
                     '`PARLEY DISPATCH - NO REVIEW GATE RAN.`**, on any posture and whatever that ' +
                     'project''s entry declares with `+merge`.')
        # Two inputs, either sufficient. A single report.md input made the floor depend on worker
        # compliance; brief.md is written by the Hand before any worker exists. Stated as a recipe
        # rather than as a prohibition: a negation here reads as a condition on the trigger, and
        # the compliant case has the line in both files - exactly where a misread lets it merge.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Read both files, and refuse the merge the moment the line appears in one of ' +
                     'them** - one hit is the whole trigger, and finding it in both is the ordinary ' +
                     'case rather than a different one.')
        $step.Contains('never both') |
            Should -BeFalse -Because 'a negation here is readable as narrowing when the floor fires'
        # The read has to be instructed here, because nothing earlier in muster opens a brief.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase '**Read both before deciding a merge**, because nothing earlier in this skill opens the brief'
        $step.Contains('foreach ($kind in ''brief'', ''report'')') |
            Should -BeTrue -Because 'the floor names both files it reads, so the read is runnable'
        # THE FLOOR'S EVIDENCE IS TWO FILES AND IT USED TO STATE NO MEANING FOR ONE IT COULD NOT
        # READ. Select-String writes its error to stderr per missing path and returns nothing for
        # it, so no-hit and could-not-read arrived as the same empty output - and the floor only
        # ever fired on a hit. A moved data directory therefore failed it OPEN and merged a run
        # nothing reviewed. An unreadable input reads as unreadable, never as a state word.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Three answers, and only `CLEAN` on both files clears this floor.** `MARKER` ' +
                     'refuses the merge. **`UNREADABLE` refuses it too**')
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('a file that is missing or that could not be opened has not been checked, so ' +
                     'it says nothing about the marker and must never be read as the marker being ' +
                     'absent')
        # The refusal has to name its own failure rather than reporting a clean run.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('Say which path it was and say that the marker could not be checked, rather ' +
                     'than reporting a run as unmarked, and the merge waits until both files have ' +
                     'actually been read.')
        # The command itself has to distinguish the three answers, or the prose is describing a
        # read the reader cannot perform.
        # The three answers and the position are the reader's, and NightsWatch.Tests.ps1 drives
        # them; the block has to call that reader, once per file, with which file it is.
        $fence = @(Get-CodeFence $script:MusterMd |
                   Where-Object { $_.Contains('Test-WatchParleyMarker') })
        $fence.Count | Should -Be 1 -Because 'one runnable block reads the marker'
        $fence[0].Contains('Test-WatchParleyMarker -Path $f -Kind $kind') |
            Should -BeTrue -Because 'each file is read in the position parley writes it in'
        $fence[0].Contains('-ErrorAction SilentlyContinue') |
            Should -BeFalse -Because 'a swallowed error is exactly how could-not-read became no-hit'
        # Narrowed where it looks, never what it refuses. Matched anywhere, the token refused
        # every task that quoted it while discussing parley.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Match it only where parley writes it: a line that opens with the token, bare ' +
                     'or as a `-` bullet, under the brief''s `## Requirements` or the report''s ' +
                     '`## No review gate`.**')
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase 'Narrowing where it looks narrows nothing it refuses'
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**`brief.md` is the copy that does not depend on the worker**: the Hand wrote ' +
                     'it before any worker existed and nothing the worker does can change it')
        # Keyed on one closed token, never on meaning. muster's own Step 2 template has every
        # gateless worker writing about the absent gate in passing, so a floor that matched the
        # sense of it would refuse ordinary direct-PR merges the +merge grant allows.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Match that exact line and nothing else** - not a sentence that means the ' +
                     'same thing - because an ordinary gateless brief mentions having no review ' +
                     'gate in passing all the time')
        # A bare refusal sends the user a wall they cannot judge. The reason is the deliverable.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**Say why rather than only refusing**: this run had no review gate, so nothing ' +
                     'has established it is safe to merge')
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**this floor survives a restart and does not depend on knowing how the work ' +
                     'was dispatched.**')
        # It is a merge floor and not a landing floor, and collapsing the two would strand every
        # quick dispatch on its branch with no way to reach a pull request at all.
        Assert-Phrase -Text $step -Where 'the landing gate floors' `
            -Phrase ('**It blocks the forge merge only**: landing on a branch and opening a pull ' +
                     'request are unaffected.')
    }

    It 'CLAUDE.md rule 2 carries the default-off fact and points at the owner' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase ('**Merging on the forge is off unless that project''s registry entry ' +
                     'declares `+merge`**, and an entry or a registry that cannot be read ' +
                     'leaves it off - `muster` Step 7 owns the rule')
        (Get-DocText $script:HandMd).Contains('Muster never merges on the forge') |
            Should -BeFalse -Because 'the absolute is gone and rule 2 must not restate it'
    }

    # Instruction precedence lists merge among the actions needing a fresh explicit word, and
    # excludes +yolo from substituting for one. +merge has to be named there or the two rules
    # contradict each other on the one action they both govern.
    It 'instruction precedence names +merge as the standing grant, and still excludes +yolo' {
        $section = Get-HandSection 'Instruction precedence'
        Assert-Phrase -Text $section -Where 'CLAUDE.md Instruction precedence' `
            -Phrase ('**The one merge that needs no fresh word is a project whose registry ' +
                     'entry declares `+merge`.**')
        Assert-Phrase -Text $section -Where 'CLAUDE.md Instruction precedence' `
            -Phrase ('A project''s registered `+yolo` posture is standing routine authority ' +
                     'only, and is never a substitute for a current explicit instruction')
        Assert-Phrase -Text $section -Where 'CLAUDE.md Instruction precedence' `
            -Phrase 'never inferred from `+yolo`, and never widened past a merge'
    }

    It 'the local merge step points at Step 7 rather than restating the rule' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8 - Land') -Where 'muster Step 8' `
            -Phrase ('whether that may then be merged on the forge is Step 7''s per-repository ' +
                     'permission rather than anything this step does')
    }

    It 'close-out points at Step 7 too' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ('Whether it may then be merged on the forge is Step 7''s per-repository ' +
                     'permission - this step neither grants it nor decides it - but where Step 7 ' +
                     'said you may, this is where it happens')
    }

    # The permission was granted with nothing to exercise it, and Step 8a's account of it assumed
    # the decision happened at Step 7 - unreachable on a yolo-off project, where Step 7 is now
    # held before the push and no pull request exists yet. Decided at 7, performed at 8a.
    It 'Step 7 decides it and says the merge itself is not done there' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase '**This step decides whether, and Step 8a does it.**'
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase ('with `yolo` off this gate is held before the push, so at this moment ' +
                     'there is no pull request to merge')
    }

    It 'Step 8a carries the procedure that performs it' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Only where `$proj.merge -eq ''on''`.**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Confirm green before anything else, and green is the whole of it**'
        $step | Should -Match 'gh pr merge' -Because 'a permission with no command strands the Hand'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('taking the strategy that repository already uses rather than a default ' +
                     'invented here')
    }

    # `direct-PR +merge` is a combination Add-ProjectEntry accepts, and that mode runs no review
    # gate and never reaches Step 1b - so a green stated in terms of both is unsatisfiable there,
    # leaving the Hand to refuse a granted merge or improvise a green it was told not to eyeball.
    It 'Step 8a states green per resolved mode rather than assuming a gate ran' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('what it is made of depends on the task''s resolved mode, because a ' +
                     '`direct-PR` task runs no review gate and Step 1b never executed for it')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**Resolved `direct-PR`** - there is no gate to complete, so green is the ' +
                     'attribution scan Step 7 already ran coming back clean, plus CI green on ' +
                     'the pull request')
        $step | Should -Match 'Get-RepoCiStatus -RepoPath' `
            -Because 'Step 1b never computed the CI answer for this mode, so it is read here'
    }

    # `ci` runs after `pr`, so "every step through `pr`" is satisfied by a run whose checks were
    # still pending - and "CI is green" carried no command while every sibling conjunct had one.
    It 'the no-mistakes limb requires the ci step and supplies the read for it' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**and the run''s own `ci` step came back green**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('`ci` is the step *after* `pr`, so "every step through `pr`" says nothing ' +
                     'about it')
        $step | Should -Match 'gh pr checks "<full https:// URL>"'
    }

    # The approved re-run is a full run: it reaches the review step, so it can park on an ask-user
    # finding. Step 6 is the only step that reads the pointer, so routing round it reads a decision
    # owed to the user as a pull request that never got pushed.
    It 'the approved re-run goes back through Step 6 before Step 8a' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**When the steered run finishes, it goes back through Step 6 exactly as ' +
                     'the first run did**')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase '**The approved run is a full run, so it can park**'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('Step 6 is the only place a parked worker is seen')
    }

    # Get-RepoCiStatus returns three states, and `unknown` and `no-ci` still send a worker to the
    # same place - stopped at the pull request. That resemblance is safe at Step 1b, where stopping
    # is the whole instruction, and unsafe here, where carrying it across merges with nothing
    # established about the checks.
    It 'Step 8a keeps unknown apart from the absent-check case' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**`unknown` and `no-ci` both stop a worker at the pull request, and only one ' +
                     'of them is green here.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('the resemblance ends at exactly this step')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('`no-ci` skips the `ci` step outright and `unknown` runs it with the wait ' +
                     'bounded by a sentence')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('`unknown` - **not green.**')
        # The no-mistakes limb leans on Step 1b's answer and must not inherit the equivalence.
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**An `unknown` from that preflight is not the absent-check case**')
    }

    # The limb above requires the run's own `ci` outcome, and on a `no-ci` repository the gate line
    # skipped that step, so there is no outcome to require. Read as a missing green it strands every
    # such project here; read as the settled absence it is, the merge goes ahead. `unknown` runs the
    # step, so it stays out of that sentence and its outcome is required like any other.
    It 'Step 8a reads a skipped ci step as the settled absence, not as a missing green' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('Or Step 1b answered `no-ci`, in which case that brief''s gate line carried ' +
                     '`--skip ci` and the run has no `ci` outcome at all.')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**A skipped step has no outcome, and here that absence is the settled ' +
                     'absent-check case rather than a missing green**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('its gate line carries no skip, so its run does have a `ci` step and that ' +
                     'step''s outcome is required like any other')
    }

    # Detection samples the default branch, so a provider that posts checks only on pull-request
    # head commits settles `no-ci` wrongly - and with the `ci` step skipped, nothing else would look
    # at CI before a `+merge` merge. One read of the pull request itself closes that, and it is a
    # read rather than a wait, so it reinstates nothing the skip removed.
    It 'the no-ci limb reads the pull request itself before merging on that answer' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**Read the pull request itself once before merging on that answer**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**If that read reports checks, every one of them must pass.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**If it reports no checks at all, that is the settled absent-check case and ' +
                     'the merge proceeds.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**that exit code is not a failing check - tell the two apart by what it ' +
                     'printed, never by the exit status alone.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**This is one read of what the forge already knows: not a wait, not a poll, ' +
                     'and not the `ci` step coming back.**')
    }

    # Step 1b never runs for `direct-PR`, so this limb's own detection is the only CI evidence in
    # the whole flow - it needs the read at least as much as the limb that has one. Two limbs
    # disagreeing about whether detection can be trusted is also worse than either answer alone,
    # because nothing tells a reader which of the two is the intended rule.
    It 'the direct-PR limb reads the pull request on no-ci too, rather than merging on detection' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('- `no-ci` - **read the pull request once before merging on that answer**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**If that read reports checks, every one of them must pass.** A red or a ' +
                     'pending check is not green and goes to the user. **If it reports no checks ' +
                     'at all, that is the settled absent-check case and the merge proceeds**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**that exit code is not a failing check - tell the two apart by what it ' +
                     'printed, never by the exit status alone.** **This is one read of what the ' +
                     'forge already knows: not a wait and not a poll.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Both limbs carry this read, and they must agree.**'
    }

    # "CI green on the pull request" had no command, while every other evidence read in the step
    # has one - and Get-RepoCiStatus answers about the repository, never about this pull request.
    It 'Step 8a supplies the read for a has-ci pull request' {
        $step = Get-MusterStep 'Step 8a'
        $step | Should -Match 'gh pr checks "<full https:// URL>"'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('`has-ci` - checks exist, so they must actually be green before the merge')
    }

    # `gh repo view` and `gh pr merge` are the whole procedure, and nothing restricts `+merge` to a
    # GitHub-hosted project - an Azure DevOps origin registers `[direct-PR +merge]` perfectly well.
    It 'Step 8a bounds the procedure to GitHub and fails closed off it' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**This whole procedure is GitHub-only.**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**where `gh` cannot resolve the repository, the merge is the user''s**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('do not fall back to a web API or a raw git push to the default branch')
    }

    # The command carried a placeholder no step could fill. A bare `gh pr merge` goes interactive
    # and a guessed flag either fails or silently rewrites that repository's settled history shape.
    It 'Step 8a resolves the strategy from the repository rather than guessing it' {
        $step = Get-MusterStep 'Step 8a'
        # Scoped to the target repository, not to wherever the Hand is standing. The `tasks-axi`
        # block above leaves the working directory at KINGSHAND_HOME, so a bare `gh repo view`
        # answers for kingshand and the Hand merges another repository on kingshand's settings.
        $step | Should -Match ('Push-Location "<absolute repo path>"\s+' +
                               'gh repo view --json mergeCommitAllowed,squashMergeAllowed,' +
                               'rebaseMergeAllowed\s+Pop-Location')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**The `Push-Location` is what makes that the right repository''s answer.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Where exactly one is allowed, that is the repository''s answer**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**Where more than one is allowed, the strategy is a standing per-project ' +
                     'fact rather than a per-merge decision**')
        # GitHub enables all three by default, so asking per merge would reduce a standing grant
        # to a question every time. Asked once per repository and recorded instead.
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('It belongs in `data\rules-<project>.md`: read it there first, and only ' +
                     'where that file does not answer it, put it to the user once and record ' +
                     'their answer there so the next merge does not ask again')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Never invent a default strategy.**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Never run `gh pr merge` with no strategy flag.**'
        $step.Contains('--<the strategy that repository uses>') |
            Should -BeFalse -Because 'a placeholder no step can fill strands the permission'
    }

    # Reading a repository's own merge settings is not the forbidden "decide the merge happened".
    It 'the strategy probe is told apart from deciding a merge has happened' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ('**That is about deciding a merge has happened, never about reading a ' +
                     'repository''s own settings**')
    }

    # The user approved a surface promising a push and a PR, and got a merge to the default branch.
    # The authority is real; the disclosure was not.
    It 'the landing gate surface names the merge where the permission is declared' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**On a project whose entry carries `+merge`, the merge is part of what ' +
                     'this approval sets in motion, so the surface names it.**')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('that pull request merged to the default branch at Step 8a once it is green')
        # The companion sentence is what naming it keeps true, so it must survive alongside.
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('An approval is never read as covering a comment, a work item or a merge ' +
                     'that was not on the surface they answered')
    }

    It 'the import skill reads merge back before it is written' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase ('confirm name, path, mode and yolo together - and merge alongside them ' +
                     '**where the chosen mode is push-capable**')
    }

    # Add-ProjectEntry throws on local-only with -Merge, so a skill that offers the token there
    # invites a choice its own writer refuses and fails the import at its last step.
    It 'the import skill does not offer merge on a posture that cannot carry it' {
        $doc = Get-DocText $script:ImportMd
        Assert-Phrase -Text $doc -Where 'the import skill' `
            -Phrase ('**It belongs to the push-capable postures only, and neither `local-only` ' +
                     'nor `review-only` can carry it.**')
        Assert-Phrase -Text $doc -Where 'the import skill' `
            -Phrase '`-Merge` is available on the push-capable modes only'
    }

    # A +merge beside local-only is inert until the mode is raised by hand on that same line.
    It 'the import skill flags a +merge in the brackets when a posture is raised' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase ('**Raising a mode: look at the brackets for a `+merge` before you do.**')
    }

    # Where the permission is absent, close-out must be unchanged: the item stays open and waits.
    It 'a project without the permission is left exactly as it was' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ('On every other project there is nothing to do here: the item stays open at ' +
                     '`ready`, the pull request waits for the user, and you say so and stop')
    }

    # Rule 2's open-ended clause covers a merge, and Instruction precedence says a +merge entry
    # needs no fresh word. Both readings cannot stand, so rule 2 says which and why.
    It 'rule 2 resolves the merge against its own outward stop' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase ('A merge does reach a server, so the stop above covers it too, and ' +
                     '`+merge` is itself the word that stop asks for - given in advance and ' +
                     'recorded in the registry rather than fresh each time')
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase ('the merge is refused outright on every project that does not')
    }

    It 'close-out refuses to make the merge true itself' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase 'never merge it to make it true'
    }

    # A forge merge once failed and close-out carried on: the worker was cleaned up and the work
    # marked done as if it had merged. The read-back is the condition, and the command enforces it.
    It 'Step 8a makes the forge read-back the condition for landed' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**The pull request read back from the forge as merged is the condition for ' +
                     '`landed`, and nothing else is** - not the merge command''s exit code, not ' +
                     'what it printed, and not the user''s word alone.')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '$c = Complete-MergeCloseOut -WorkerId "<id>" -PullRequest "<full https:// URL>" -Merge $m'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**Any outcome but `landed` stops close-out where it is**: `merge-failed`, ' +
                     '`still-open`,')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('never set the stage, close the item or clean up by hand to finish what the ' +
                     'command refused')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**The read-back below is GitHub-only too.** Where `gh` cannot read the pull ' +
                     'request - a forge other than GitHub - `Complete-MergeCloseOut` comes back ' +
                     '`unreadable` even when the user merged it, **and close-out stops there and is ' +
                     'reported as the user''s to finish.**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('**The command reads the hold a worker''s pointer names exactly as Step 8b does, ' +
                     'and cleans up only where that hold is closed**')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('Where it says the worker is parked on a hold still open, the worker goes to ' +
                     'Step 6. Where it says the hold was not found or could not be read, that is a ' +
                     'cause to establish, as Step 8b says, never a pass.')
        $step.Contains("Set-CrewStage -State `$s -WorkerId `"<id>`" -Stage 'landed'") |
            Should -BeFalse -Because 'landed is set by the command that confirmed the merge, never by hand here'
    }

    It 'every other mention of the read-back points at Step 8a' {
        $nw = Get-DocText (Join-Path $script:Root '.claude\skills\nights-watch\SKILL.md')
        Assert-Phrase -Text $nw -Where 'the nights-watch skill' `
            -Phrase ('**A merge call is not a merge.** Close it out only through ' +
                     '`Complete-MergeCloseOut -Merge $m`')
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\CloseOut.psm1` | close-out after a forge merge: the merge call, the ' +
                     'read-back of the pull request that is the only proof it merged')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase 'A merge that was attempted and not confirmed stops close-out before this step'
    }

    It 'the import skill defaults it off and never proposes it' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase ('**Default it off, never propose it, and write it only where the user ' +
                     'says so in the moment.**')
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase '`+yolo` does not imply it'
    }
}

# With yolo off the Hand gated exactly two moments, dispatch and landing, and gated nothing in
# between - so a worker committed, the gate pushed, and a pull request opened with nobody asked.
# The rule now names the whole outward set, and muster holds the landing gate before the push
# instead of after it.
Describe 'with yolo off, nothing goes to a server until the user says so' {
    It 'CLAUDE.md rule 2 states the rule and names the gated set' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 2' `
            -Phrase '**nothing goes to a server until they say so**'
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 2' `
            -Phrase ('a git push, raising or editing a pull request, posting a comment ' +
                     'anywhere, creating or updating an Azure DevOps work item, or any other ' +
                     'action that reaches outside this machine')
    }

    # Naming examples without naming the rule invites a reading where anything unlisted is fine.
    It 'the open-ended clause is stated as the rule, not as a fifth example' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase 'The last is the rule and the rest are examples of it'
    }

    It 'a ticket is not exempt for not being code' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase 'a ticket is not exempt for not being code'
    }

    # local-only's DELIVERY needs nothing - it stops on a branch, so there is no push and no pull
    # request to hold back, and the King dropped the separate confirmation deliberately. Scoped to
    # delivery rather than to the project: every acme-* entry here is local-only with its tickets in
    # Azure DevOps, so a posture-shaped exemption would carve out the common case, and `counsel`
    # already gates its work-item path with no local-only carve-out.
    It 'the outward stop fires on the action rather than on the posture' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase ('**it fires on the action reaching a server, whatever posture the project ' +
                     'is registered under**')
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase ('a comment or a work item is not delivery, so a `local-only` project''s ' +
                     'ticket is gated exactly like any other')
        (Get-DocText $script:HandMd).Contains('`local-only` never fires it because it never reaches a server') |
            Should -BeFalse -Because 'the posture-shaped claim was false of a local-only project with ADO tickets'
    }

    It 'local-only is named as needing nothing, scoped to its delivery' {
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface') `
            -Where 'muster Step 2' `
            -Phrase ('**`local-only` and `review-only` are untouched**: no Done-means block above ' +
                     'changes, because neither pushes or opens a pull request')
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface') `
            -Where 'muster Step 2' `
            -Phrase ('a comment or a work item on a `local-only` project is gated by rule 2 like ' +
                     'any other')
    }

    It 'muster Step 2 replaces the direct-PR outward bullet with a stop' {
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface') `
            -Where 'muster Step 2' `
            -Phrase ('Leave the work committed and stop there. Do not push, do not open a ' +
                     'pull request, do not comment anywhere, and do not create or update a work ' +
                     'item.')
    }

    It 'muster Step 2 replaces the no-mistakes pipeline bullet with a gate run that stops locally' {
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface') `
            -Where 'muster Step 2' `
            -Phrase ('Run the gate with `--skip push,pr,ci` so it stops at the last local step, ' +
                     'and fix everything it parks.')
    }

    # Holding the push back delays the CI wait, it does not remove it: the approved run is a full
    # run and reaches every step its gate line leaves in. Both of Step 1b's lines have to survive
    # into that bullet - and it names the gate line rather than saying "again without `--skip`",
    # because on a `no-ci` repository that sentence drops `--skip ci` along with the push hold and
    # puts the worker straight back inside the unbounded wait the preflight exists to end.
    It 'the approved run still carries both of the CI lines rather than losing them' {
        $region = Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface'
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('- When you are told the push is approved, run the gate line again with the ' +
                     'push hold lifted: <the gate line Step 1b chose, verbatim> <the `Drive the ' +
                     'pipeline` bullet Step 1b chose, verbatim>')
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('**Both of Step 1b''s lines are carried into that second bullet unchanged, ' +
                     'never dropped.**')
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('holding the push back delays the CI wait, it does not remove it')
    }

    # The flags used to be forbidden outright for a no-mistakes project, then had exactly one
    # sanctioned use. The CI preflight adds the second and no more: `--skip ci` where `no-ci` was
    # proven. Both are pinned, because "shorten the run" and "CI looks unlikely to report" are the
    # misuses the original prohibition existed to prevent and they are still misuses.
    It 'the skip flags have exactly two sanctioned uses and both are named' {
        $region = Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface'
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('`--skip` has exactly two sanctioned uses on this path and nothing else may ' +
                     'add one.')
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('The first is `--skip push,pr,ci` with `yolo` off, per the section above, ' +
                     'where the flags are what holds the push back until the user has answered')
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase ('The second is `--skip ci` on the gate line of a `no-ci` brief, where Step 1b ' +
                     'established that nothing can report a check')
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase 'on a `+yolo` project those three flags never appear at all'
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase '**No justification widens past its own scope.**'
        Assert-Phrase -Text $region -Where 'muster Step 2' `
            -Phrase 'neither one licenses adding a step the other needed'
    }

    It 'the landing gate is held before the push and says what the approval buys' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**On a push-capable project with `yolo` off, this gate is held before ' +
                     'the push, and approving it is the user''s word for the outward step.**')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('An approval is never read as covering a comment, a work item or a merge ' +
                     'that was not on the surface they answered')
    }

    # A gate the Hand cannot act on is a gate that strands the work. The worker is still alive
    # here, so the outward step is a steer rather than something the Hand does in the worktree.
    It 'the approved outward step is a steer to the live worker' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        $step.Contains('Watch.ps1 steer <worker id>') | Should -BeTrue -Because 'the worker pushes, not the Hand'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**That re-run is the price of holding the push back, and it is the ' +
                     'intended one**')
    }

    # One steer template served both modes, and the two modes finish by different routes. Sending
    # the direct-PR text to a no-mistakes worker pushes around the gate's own push and pr steps -
    # the attribution scan, the PR body, the CI hand-off - on a project registered to have them,
    # and the result looks like a delivered pull request either way.
    #
    # THE SELECTOR IS THE BRIEF'S OWN BLOCK AND NOT THE RESOLVED MODE. A parley dispatch takes
    # Step 2's direct-PR Done-means block on a task resolved to no-mistakes, so a mode-keyed steer
    # sends that worker after a push-approved bullet its brief never carried - and a worker
    # improvising a gate line reinstates the review gate the dispatch was authorised to leave out.
    It 'the steer is split by the brief''s own block, and the wrong one is named as the failure' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**There are two steers and the brief''s own Done-means block picks which, ' +
                     'never the resolved mode**')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**a brief carrying the push-approved bullet that names a gate line takes the ' +
                     '`no-mistakes` steer, and a brief with no such bullet took Step 2''s ' +
                     '`direct-PR` block and takes the `direct-PR` steer**, whatever mode the task ' +
                     'resolved to.')
        $step.Contains('There are two steers and the resolved mode picks which') |
            Should -BeFalse -Because 'the mode is what a parley brief and its block disagree on'
        # The case that separates the two has to be named, or the next reader keys it back on the
        # mode as the obvious simplification.
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase '**The two come apart on a quick dispatch.**'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('a worker improvising a gate line reinstates the review gate that dispatch ' +
                     'was authorised to leave out')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('For a `no-mistakes` worker, which must re-enter the pipeline rather than ' +
                     'push by hand')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**Sending the `direct-PR` steer to a `no-mistakes` worker pushes around ' +
                     'the gate**')
        # And the failure is scoped to the worker it actually describes, so the sentence above
        # does not read as forbidding the direct-PR steer on a brief that carries no gate line.
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**The worker that failure describes is one holding a brief with the gate line ' +
                     'in it**')
        $step | Should -Match 'Run the gate line from the push-approved bullet in your brief' `
            -Because 'the no-mistakes steer must re-enter the pipeline, not push by hand'
        # The preceding clause claimed every steered worker had run the gate, which is false for
        # every parley dispatch - the one kind of worker this selector exists for.
        $step.Contains('it holds the worktree and it ran the gate') |
            Should -BeFalse -Because 'a parley dispatch ran no gate and is still steered from here'
    }

    # "Run it again without --skip" was right while the only skip was the push hold. On a repository
    # proven to have no CI the brief's gate line also carries `--skip ci`, and a steer that tells the
    # worker to drop every skip takes that with it and reinstates the wait Step 1b removed.
    It 'the steer names the brief''s own gate line rather than telling the worker to drop --skip' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**The steer names the brief''s own line rather than telling the worker to ' +
                     'drop `--skip`.**')
        $step | Should -Not -Match 'Run your gate line again without --skip' `
            -Because 'that steer drops the ci skip along with the push hold'
    }

    It 'the counsel skill applies it to work items rather than exempting them' {
        $counsel = Get-DocText (Join-Path $script:Root '.claude\skills\counsel\SKILL.md')
        Assert-Phrase -Text $counsel -Where 'the counsel skill' `
            -Phrase ('**With `yolo` off, a work item that goes to a server waits for the ' +
                     'King''s word.**')
        Assert-Phrase -Text $counsel -Where 'the counsel skill' `
            -Phrase 'Being a ticket rather than code is not an exemption'
    }
}

Describe 'work that is neither landed nor pushed is never torn down' {
    It 'the teardown step states the rule' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase 'Work that is neither landed nor pushed is never torn down'
    }

    It 'and names what removing the worktree would cost' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase 'the worktree is the only copy of the work and removing it destroys it'
    }
}

Describe 'the anti-attribution rule is in every Done-means variant' {
    BeforeAll {
        # The Done-means blocks are exactly the fences that open with the commit line.
        $script:DoneBlocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains("Implemented and committed on this worktree's branch.") })
    }

    # Five, not three: the `no-mistakes` variant is one block per CI answer, because the three
    # answers need three different endings - wait for green, stop at a pull request with the `ci`
    # step skipped, and stop at a pull request with the wait bounded by a sentence because the step
    # still runs. The count is pinned so that adding a sixth variant without carrying the
    # prohibitions into it fails here.
    It 'there are exactly five Done-means blocks' {
        $script:DoneBlocks.Count | Should -Be 5
    }

    It 'each one forbids mentioning Claude, AI or an assistant' {
        foreach ($block in $script:DoneBlocks) {
            $block.Contains('Never mention Claude, AI, or an assistant in any commit message') |
                Should -BeTrue -Because 'every Done-means variant carries the rule 3 prohibition'
        }
    }

    It 'the four push-capable variants extend it to the PR title and body' {
        $pr = @($script:DoneBlocks | Where-Object { $_.Contains('PR title, PR body') })
        $pr.Count | Should -Be 4
    }

    It 'CLAUDE.md rule 3 covers anything reaching a remote or Azure DevOps' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 3' `
            -Phrase ('Never mention Claude, AI, an assistant, or a model** in anything that ' +
                     'reaches Azure DevOps or a git remote: ticket text, commit messages, PR bodies')
    }

    It 'the landing gate scans the commits for attribution before showing anything' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase 'Any hit is a rule 3 violation - report it and do not land until it is fixed'
    }
}

Describe 'the worker writes findings to a file that outlives the session' {
    BeforeAll {
        # Same identification as the anti-attribution block: the Done-means blocks are exactly
        # the fences opening with the commit line.
        $script:ReportBlocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains("Implemented and committed on this worktree's branch.") })
    }

    It 'each of the five Done-means blocks requires report.md at an exact path' {
        $script:ReportBlocks.Count | Should -Be 5
        foreach ($block in $script:ReportBlocks) {
            $block.Contains('Write your findings to `$env:KINGSHAND_HOME\data\<id>\report.md` before you finish.') |
                Should -BeTrue -Because 'every Done-means variant must name the exact report path'
        }
    }

    It 'and requires it even when the work succeeded plainly' {
        foreach ($block in $script:ReportBlocks) {
            $block.Contains('required every time, including when the work succeeded plainly') |
                Should -BeTrue -Because 'a plain success is not an exemption from the report'
        }
    }

    It 'Step 6 reads the report as the primary record' {
        Assert-Phrase -Text (Get-MusterStep 'Step 6 - Completion') -Where 'muster Step 6' `
            -Phrase ('Read `$env:KINGSHAND_HOME\data\<id>\report.md` first. It is the primary ' +
                     'record of what the worker found')
    }

    It 'Step 6 keeps the screen read only as the fallback, and reports a missing file' {
        $step = Get-MusterStep 'Step 6 - Completion'
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase 'A missing report is itself worth reporting'
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase 'the fallback when `report.md` is missing'
    }

    It 'Step 8b states the report survives teardown and is never deleted' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase '`report.md` survives teardown, and must never be deleted as part of cleanup'
    }

    It 'CLAUDE.md owns it beside the brief' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md What you own' `
            -Phrase '`data\<id>\report.md` - the worker''s durable findings, written by the worker'
    }
}

Describe 'a background worker never opens an interactive prompt' {
    # Worker 7372d875 called AskUserQuestion, drew a menu, and waited over an hour for a keypress
    # nobody could give it, and nothing was watching. herdr now reports that state as `blocked`,
    # but noticing a hang is not permission to cause one, and answering costs the user a decision.
    # The prohibition lives in the brief itself, which is the only text the worker ever reads -
    # a rule anywhere else in this skill would not reach it. Normalised so the sentence stays
    # found when the bullet is re-wrapped.
    BeforeAll {
        $script:PromptBlocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains("Implemented and committed on this worktree's branch.") } |
            ForEach-Object { ConvertTo-NormalisedText $_ })
    }

    It 'the prohibition is in all five Done-means blocks, not just one' {
        $script:PromptBlocks.Count | Should -Be 5
    }

    It 'each one forbids AskUserQuestion and every other interactive surface' {
        foreach ($block in $script:PromptBlocks) {
            $block.Contains('Never call `AskUserQuestion`, and never open any interactive prompt, menu or confirmation of any kind.') |
                Should -BeTrue -Because 'every Done-means variant must forbid asking outright'
            $block.Contains('You are a background agent with nobody attached: there is no one to answer, and the run hangs until it is killed.') |
                Should -BeTrue -Because 'the worker must be told why it cannot ask, or it will read the rule as advice'
        }
    }

    It 'each one sends an unsettled decision to report.md instead of a menu' {
        foreach ($block in $script:PromptBlocks) {
            $block.Contains('write the question into `$env:KINGSHAND_HOME\data\<id>\report.md` - the question, the options you can see, and what you would need in order to choose - then say so in your final message and end your turn.') |
                Should -BeTrue -Because 'a question that reaches the user is a written one'
        }
    }

    It 'each one prefers a recorded assumption over stopping' {
        foreach ($block in $script:PromptBlocks) {
            $block.Contains('Where you can proceed on a stated assumption instead, do that: record the assumption in `report.md` and continue rather than stopping.') |
                Should -BeTrue -Because 'stopping is the fallback, not the first move'
        }
    }

    It 'Step 2 keeps the incident that stops a future editor softening it' {
        # Asserted against the whole document rather than through Get-MusterStep: the brief template
        # in Step 2 contains its own `## Goal`, `## Scope` and `## Done means` headings, so the
        # step splitter cuts Step 2 off at the first of them.
        $step = Get-DocText $script:MusterMd
        Assert-Phrase -Text $step -Where 'muster Step 2' `
            -Phrase 'The no-interactive-prompts rule is absolute, and it is there because a worker hung on it for hours.'
        Assert-Phrase -Text $step -Where 'muster Step 2' `
            -Phrase 'workers never address the user'
        Assert-Phrase -Text $step -Where 'muster Step 2' `
            -Phrase 'do not soften this back into advice'
    }
}

Describe 'the Hand arms a wait so a finished worker actually wakes it' {
    # Three workers reached stage `ready` and wrote their reports after the Hand said it would
    # report when they were done. Nothing in the skill woke it, so nothing did, and the user found
    # out by asking hours later. The promise needed a mechanism behind it. That mechanism is now
    # an event rather than a loop - herdr blocks until the worker moves - so the assertions pin
    # both the arming discipline and the fact that it is not a poll.
    BeforeAll { $script:Step4 = Get-MusterStep 'Step 4 - Dispatch' }

    It 'arms the watch at dispatch, before anything is said to the user' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**Then arm a watch on that worker, before you say anything to the user.**'
    }

    # The watch is a verb with a one-line answer because the hand-written wait it replaced cost
    # several hundred characters of the Hand's own context per arm, paid again on every later call.
    It 'arms the watch as a short verb and never writes the wait out by hand' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**Arm `delivery` on a worker whose brief runs the review gate, and `worker` on ' +
                     'every other.**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**The command prints nothing while it waits and exactly one line when it ' +
                     'ends**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**Never write the wait out by hand again**'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '`bin\Watch.psm1` owns every outcome and its wording; nothing here restates it.'
    }

    It 'requires a harness-tracked background job rather than a detached one' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'Run it as **one harness-tracked background job**, never with `&` and never as a detached process.'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'an untracked process wakes nothing'
    }

    It 'arms one watch per dispatched worker' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'Arm **one watch per dispatched worker**.'
    }

    It 'is an event and never a loop' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'This is an event, not a poll.'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('if you find yourself writing a `while` loop around `Get-HerdrAgent`, you ' +
                     'have rebuilt the thing this replaced')
    }

    It 'treats blocked as a wake reason rather than a working state' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '`BLOCKED` is a wake reason, not a working state.'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('A worker that goes `blocked` is sitting on an interactive prompt it cannot ' +
                     'get past on its own, and it needs the user - surface it immediately and ' +
                     'load `rally`.')
    }

    # `agent prompt` returns before the state machine moves, so a worker that is about to work
    # still reads `idle` for a moment. A wait armed on that reports a completion that never
    # happened, which is the same silence in a different costume.
    It 'refuses to read a just-submitted worker as finished' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**Never arm the wait immediately after submitting a prompt without ' +
                     'accounting for stale state.**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'if you submit anything further yourself, wait for `working` first'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'wait for `working` first - `Watch.ps1 steer` does both.'
    }

    It 'never reads a turn that ended over unsent text as a completion' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**`UNSENT` is a turn that ended over text the worker has not taken, and ' +
                     'it is never a')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'Re-arm the watch once; if the same text is still in the box after that,'
    }

    It 'never reads a turn that ended on the worker''s own background shells as a completion' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**`WAITING ON SHELL` is a turn that ended on background shells of the ' +
                     'worker''s own, and it is')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'Re-arm the watch, or arm `report <id>`.'
    }

    It 'waits for a report with the report verb rather than polling the file by hand' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**`report <id>` waits for the worker to write `data\<id>\report.md`**'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'the file changing after the watch was armed, never what it says'
    }

    It 're-arms a timed-out watch rather than assuming the worker is fine' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'If the watch comes back `NO OUTCOME`, re-arm it.'
    }

    It 'never promises to report back without arming it first' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**Never promise to report back without arming this first.**'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'tell the user plainly that they will need to ask'
    }

    It 'the watch is stated once, as runnable text, and is the verb rather than an inline wait' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Watch.ps1 delivery <worker id>') })
        $fences.Count | Should -Be 1 -Because 'the watch is stated once, as runnable text'
        # The raw wait, not the guarded ones whose names begin with it. It returns on a
        # classification that was measured wrong in both directions.
        $fences[0] | Should -Not -Match 'Wait-HerdrAgent' -Because 'no wait is written out inline any more'
        $fences[0].Contains('Start-Sleep') |
            Should -BeFalse -Because 'a sleep in the wake is the polling loop coming back'
        @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('$w = Wait-HerdrAgentProgress') }).Count |
            Should -Be 0 -Because 'the hand-written wait is gone from the skill'
    }

    # A stall is a wake reason of its own: the worker is alive, `working` by every state word herdr
    # has, and getting nowhere. Reporting it is the deliverable - acting on it belongs to rally,
    # because a wrong automatic action on a stalled worker is worse than a late human one.
    It 'treats a stall as a wake reason and refuses to act on one' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**`STALLED` is a wake reason too, and it is not a completion.**'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**Do not act on a stall on your own**'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('a wrong automatic action on a stalled worker is worse than a late human one, ' +
                     'and nothing in the wait recovers anything by design')
    }

    It 'names the threshold, allows raising it, and refuses to lower it into false alarms' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'against a threshold of twenty'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('Raise the threshold with `-StallMinutes` on the watch for work genuinely quiet ' +
                     'for longer; never lower it under fifteen')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'a false alarm reaching the King costs more than a silent one'
    }

    # Fail closed. An unreadable screen is not a still one, and a worker herdr has lost is not a
    # slow one. Both were reported as "fine" by everything that came before.
    It 'refuses to read an unreadable screen or a missing worker as health' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**A line saying the watch was blind means exactly that, not that the worker is ' +
                     'fine.**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'say plainly that you cannot see the worker rather than reporting it healthy'
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase '**`GONE` means herdr has no such worker any more.**'
    }

    # The wake line prints `promptBox` on every branch, and a printed field with no stated response
    # is a field the Hand reads past. A box with text in it is the one thing on that line that must
    # never be acted on directly: submitting it sends an instruction nobody wrote, and clearing it
    # destroys the only record the event happened.
    It 'says what a non-empty prompt box is, and routes it to rally instead of acting on it' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**A line quoting text in the input box is not the worker''s output and not a ' +
                     'question for you.**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('a bare Enter would submit it as though the Hand had written it')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**Never submit it and never clear it** - quote it, say which worker it was ' +
                     'on, and load `rally`')
    }

    It 'says why liveness alone was the wrong question' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**`Wait-HerdrAgentProgress` also watches whether the work is advancing, which ' +
                     'is a different question from whether the worker is alive.**')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('a worker whose work was genuinely finished read `working` because stray text ' +
                     'sat in its input box')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'because "nothing happened" is not an event anything can push at you'
    }

    It 'Step 5 counts a stalled worker among the things worth breaking quiet for' {
        Assert-Phrase -Text (Get-MusterStep 'Step 5 - Quiet, and status on request') -Where 'muster Step 5' `
            -Phrase 'say nothing unless a worker is blocked, a worker has stopped advancing'
    }

    # herdr called a worker sitting on an unanswered menu `idle`, and called that same still-blocked
    # worker `done` minutes later while a genuinely finished one read `idle`. A wait with no -Until
    # returns on any of idle, done or blocked, so the raw wait wakes the Hand claiming completion
    # for a worker that is waiting on a person.
    It 'uses the guarded wake and says why the raw one is unsafe' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('**The watch is built on a guarded wake, `Wait-HerdrAgentProgress`, and never ' +
                     'on `Wait-HerdrAgent`')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('a worker sitting on an unanswered menu was measured reporting `idle`, then ' +
                     '`done` minutes later while a genuinely finished worker reported `idle`')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('Both guarded wakes re-read that worker''s live screen before they answer, so ' +
                     '`awaitingInput` is the screen and not herdr''s word for it, and `settled`, ' +
                     '`state` and `awaitingInput` mean the same thing in either.')
    }

    It 'lets the screen outrank the state word, and keeps not-settled from becoming one' {
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase ('The line says `BLOCKED` off the worker''s own screen, whatever its state ' +
                     'word says, and only for a prompt still up after a confirmation window ' +
                     '`bin\Herdr.psm1` owns.')
        Assert-Phrase -Text $script:Step4 -Where 'muster Step 4' `
            -Phrase 'not settled is the absence of an outcome, never an outcome of its own'
    }

    It 'Step 5 keeps quiet from meaning unmonitored' {
        Assert-Phrase -Text (Get-MusterStep 'Step 5 - Quiet, and status on request') -Where 'muster Step 5' `
            -Phrase '**Quiet means no narration, not no monitoring.**'
    }
}

Describe 'completion is evidence, not a state, and the transcript is a last resort' {
    # herdr's classification was measured calling a worker on an unanswered menu `idle`, then
    # calling that same still-blocked worker `done` while a genuinely finished worker read `idle`.
    # So a state read as completion tells the Hand a worker waiting on a person has finished - the
    # original five-hour hang made worse, because it is now actively reported as done. What makes
    # the difference is kingshand's own evidence: the report.md every brief requires.
    BeforeAll { $script:Step6 = Get-MusterStep 'Step 6 - Completion' }

    It 'refuses to read any state alone as completion' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**No state is proof that a worker finished.**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**`idle` alone is not a completion signal, and neither is `done`.**'
    }

    It 'requires all three facts, including kingshand''s own positive evidence' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**A worker is finished when all three of these hold, and never on fewer:**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase 'the watch from Step 4 came back settled - its line opens `SETTLED`'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase ('it is not awaiting input - the line did not say `BLOCKED`, which is read off ' +
                     'the worker''s live screen rather than taken from herdr''s word for it')
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '`$env:KINGSHAND_HOME\data\<id>\report.md` exists.'
    }

    It 'treats a settled worker with no report as suspicious rather than finished' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**A settled worker with no report is suspicious, not finished.**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase 'Do not advance it, do not tear it down, and do not summarise it as complete.'
    }

    It 'refuses to run completion against a blocked worker, and never answers it blindly' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**`blocked` is not finished, and it reaches the user immediately.**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**never answer that prompt blindly**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase 'surface it to the user now and load `rally`'
    }

    It 'rereads the corrected state rather than trusting a wake that may be minutes old' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Get-HerdrAgentState') })
        $fences.Count | Should -BeGreaterOrEqual 1 -Because 'the completion check is stated as runnable text'
        @($fences | Where-Object { $_.Contains('report.md') }).Count |
            Should -BeGreaterOrEqual 1 -Because 'the state and the report are checked together, or the state gets read alone'
    }

    It 'reads the worker''s screen as the fallback, through the module' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase 'the fallback when `report.md` is missing'
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Read-HerdrAgent') })
        $fences.Count | Should -BeGreaterOrEqual 1 -Because 'the screen read is stated as runnable text'
    }

    # Measured false: with the marker scrubbed, every recent worker had a transcript on disk, and
    # those of cleaned-up workers were still there weeks later.
    It 'states plainly that the transcript is a last resort and never a report' {
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase '**When it is not, the transcript is the last resort, not a report.**'
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase ('the herdr server and each pane are started with `CLAUDE_CODE_CHILD_SESSION` ' +
                     'cleared, so transcript saving stays on')
        Assert-Phrase -Text $script:Step6 -Where 'muster Step 6' `
            -Phrase 'never report an empty or missing one as an empty report'
        $script:Step6.Contains('they run with transcript saving off') |
            Should -BeFalse -Because 'workers do write a transcript; the claim was measured false'
    }
}

Describe 'teardown is one command whose header owns the order, and never kills' {
    # The hand-written steps closed nothing for a worker that had already exited, because the pane
    # was found through the live agent, and left a hundred dead panes and sixty-four folders behind.
    # So the step runs one command, and the order and refusals live in that command's header.
    # tests\Teardown.Tests.ps1 proves the behaviour; these pin that the step still sends the reader
    # there and still forbids the routes around it.
    BeforeAll { $script:Step8b = Get-MusterStep 'Step 8b' }

    It 'says an idle worker is still a live process holding the worktree' {
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase '**A worker that reads `idle` is not a dead worker.**'
    }

    It 'runs Remove-WorkerCopy and points at its header for the order and the safety rules' {
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase ('**Teardown is one command, `Remove-WorkerCopy` from `bin\Teardown.psm1`, and ' +
                     'that module''s header owns the order and every safety rule**')
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase 'Never hand-write those steps'
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase '$t = Remove-WorkerCopy -WorkerId "<worker id>"'
    }

    It 'reads kept as an answer and forbids forcing past it' {
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase '**`kept` is an answer to read, never one to force past.**'
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase 'cannot count as landed by hash or by content, is unlanded work'
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase 'A base that could not be fetched or read is unread, not unlanded'
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase ('`prompt-box-not-empty` means the worker''s input box holds text and nothing ' +
                     'was sent - load `rally`.')
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase 'Never reach for the pid, for `--force`, or for a delete underneath git.'
    }

    It 'names the sweep and says the Hand runs it' {
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase '`Invoke-WorkerSweep` from the same module clears it by the same rules'
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase 'The Hand runs it; nothing runs it on its own.'
    }

    # The stale-record rule is owned by bin\Crew.psm1's header; the skill and CLAUDE.md each carry
    # one pointer to it, and the archive is listed among what the Hand owns.
    It 'points at the stale-record rule rather than restating it, and lists the archive as owned' {
        Assert-Phrase -Text $script:Step8b -Where 'muster Step 8b' `
            -Phrase ('A record left unfinished and not live for over a week is counted on its own digest ' +
                     'line instead - `bin\Crew.psm1`''s header owns which records those are and which move unasked.')
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root 'CLAUDE.md')) -Where 'CLAUDE.md What you own' `
            -Phrase ('`state\crew-archive.json` - stale worker records moved out of `crew.json`, never ' +
                     'deleted. Written only by `Move-CrewToArchive`; `bin\Crew.psm1`''s header owns what is ' +
                     'stale and what moves unasked.')
    }

    It 'records the pane id at dispatch, so cleanup can close it after an exit' {
        Assert-Phrase -Text (Get-Content -Path $script:MusterMd -Raw) -Where 'muster Step 4' `
            -Phrase '-PaneId $r.paneId'
    }

    It 'lists the module in the Tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\Teardown.psm1` | worker cleanup as one command that finishes'
    }
}

# What differs between Windows, macOS and Linux is answered in one module, so nothing above it
# keeps a private copy of the answer. The row is where a reader looks for that owner.
Describe 'the platform helpers have one owner, named in the Tooling table' {
    It 'names Paths.psm1 as the owner of everything that differs by operating system' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\Paths.psm1` | the one resolution point for `KINGSHAND_HOME` and for ' +
                     'everything that differs by operating system')
    }
}

Describe 'a blocked worker is never reported as healthy' {
    # survey put a live worker at stage `dispatched` into Underway - "live work progressing on
    # its own" - while its agentState was `blocked` and it had been sitting on a menu for an hour.
    # The one tool that should have surfaced the hang called it fine.
    BeforeAll { $script:SurveyText = Get-DocText $script:SurveyMd }

    It 'routes a blocked worker to King''s Call whatever its stage' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey bucket mapping' `
            -Phrase ('A worker whose `agentState` is `blocked`, whatever its stage. It cannot ' +
                     'proceed on its own, so it is never Underway.')
    }

    # There are two stopped states and they need opposite advice. `blocked` is a worker sitting on
    # a prompt herdr recognised, and it stays there until somebody answers. `idle` is a worker
    # whose turn ended - usually finished, sometimes stopped by design with its question already
    # written into report.md. Calling the second one hung sends the user chasing a decision that
    # is written down; calling the first one finished loses the hang entirely.
    It 'splits the two stopped states and says they need opposite advice' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey bucket mapping' `
            -Phrase ('**`blocked` and `idle` are the two stopped states and they need opposite ' +
                     'advice.** Read the state, not the stage.')
    }

    It 'names a blocked worker as sitting on a prompt, and routes the answer through rally' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey blocked case' `
            -Phrase '`blocked` means the worker is sitting on an interactive prompt.'
        Assert-Phrase -Text $script:SurveyText -Where 'the survey blocked case' `
            -Phrase ('Say what it is waiting on and that the decision is the user''s; `rally` ' +
                     'owns getting their answer into it.')
        Assert-Phrase -Text $script:SurveyText -Where 'the survey blocked case' `
            -Phrase ('A worker''s brief forbids opening such a prompt, so this also means that ' +
                     'brief was not followed.')
    }

    It 'sends an idle worker to its report rather than calling it hung' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase '`idle` means the worker''s turn ended.'
        # The snapshot carries neither half on its own, and the bucket must claim no more than it
        # has. The pointer is never cleared, so a key can be a decision answered hours ago; and a
        # null is silence rather than a completion, because the field is written by a Hand who read
        # the report. A bucket that read either as finished would drop a live question out of every
        # section of the digest, on the one surface built for coming back to the machine cold.
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase ('**`waitingOn` names a decision that worker stopped on at some point; it ' +
                     'never says the worker is still stopped on it.**')
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase ('It is not cleared when the answer lands, so a key here may be a decision ' +
                     'answered hours ago, and whether it is still open is the hold''s own state ' +
                     'in the backlog')
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase ('**Null never means the worker finished** either: the field is only written ' +
                     'by a Hand who has read that report, so a worker that parked overnight and ' +
                     'has not been woken since is still null, and the question is still only in ' +
                     'the report.')
        $script:SurveyText.Contains('so there is nothing to guess here') |
            Should -BeFalse -Because 'neither value of this field settles the idle case on its own'
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase ('Point at the report - an `idle` worker has already said what it needed to, ' +
                     'and describing it as hung sends the user chasing a decision that is written ' +
                     'down.')
        Assert-Phrase -Text $script:SurveyText -Where 'the survey idle case' `
            -Phrase ('Never describe an `idle` worker as hung, and never describe a `blocked` one ' +
                     'as having finished.')
    }

    It 'excludes it from Underway at the Underway bucket too' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey Underway bucket' `
            -Phrase ('A live worker at stage `dispatched`, `implementing` or `gating` **whose ' +
                     '`agentState` is not `blocked`**')
        Assert-Phrase -Text $script:SurveyText -Where 'the survey Underway bucket' `
            -Phrase '`working` is the state that means genuinely progressing.'
        Assert-Phrase -Text $script:SurveyText -Where 'the survey Underway bucket' `
            -Phrase ('A worker whose `agentState` is `blocked` is never Underway, whatever its ' +
                     'stage says.')
    }

    It 'keeps the existing rule that a dead worker recorded as working also needs the user' {
        Assert-Phrase -Text $script:SurveyText -Where 'the survey Underway bucket' `
            -Phrase ('A worker whose intent says it is working but whose `live` is `$false` has ' +
                     'stopped without landing. That is not Underway - it needs the user, so it ' +
                     'goes to King''s Call with what its stage was.')
    }
}

Describe 'the import skill does not write the added date itself' {
    It 'says Add-ProjectEntry stamps it' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase 'Do not put the date in the description. `Add-ProjectEntry` stamps `(added <date>)` itself'
    }
}

Describe 'an unresolvable base ref is refused, not read as clean' {
    It 'the landing gate verifies the base before gathering evidence' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase 'rev-parse --verify --quiet "$base^{commit}"'
    }

    It 'and says empty evidence is never clean evidence' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase 'Empty evidence is never clean evidence'
    }
}

Describe 'an entry line is one line' {
    It 'the import skill says so where it shows a posture change' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the import skill' `
            -Phrase ('An entry line must be exactly one line, however long, with the indented ' +
                     '`path:` line immediately after it')
    }

    It 'and its own example entry is a single line' {
        $fences = @(Get-CodeFence $script:ImportMd | Where-Object { $_.Contains('- acme-api [') })
        $fences.Count | Should -Be 1
        $lines = @($fences[0] -split "`n" | Where-Object { $_.Trim() })
        $lines.Count  | Should -Be 2 -Because 'an entry is one line plus its indented path: line'
        $lines[1].Trim() | Should -BeLike 'path:*'
    }
}

Describe 'the survey digest is four sections, always all four' {
    # A section that renders only when it has something in it is a delta, and a delta cannot be
    # read as a current snapshot. The empty-state sentence is what makes an empty section an
    # answer rather than an omission, so each one is pinned to its exact wording.
    It 'names all four sections in the chat-response contract' {
        $text = Get-DocText $script:SurveyMd
        foreach ($section in @('**King''s Call**', '**Recently Landed**', '**Underway**', '**Charted Next**')) {
            Assert-Phrase -Text $text -Where 'the survey skill' -Phrase $section
        }
    }

    It 'carries the exact empty-state sentence for <section>' -ForEach @(
        @{ section = 'King''s Call';  sentence = 'Empty-state: "Nothing needs your action right now."' }
        @{ section = 'Recently Landed'; sentence = 'Empty-state: "No recent completions are in the current baseline."' }
        @{ section = 'Underway';        sentence = 'Empty-state: "Nothing is underway."' }
        @{ section = 'Charted Next';    sentence = 'Empty-state: "Nothing is queued."' }
    ) {
        Assert-Phrase -Text (Get-DocText $script:SurveyMd) -Where "the survey $section section" -Phrase $sentence
    }

    It 'requires every section to render even when empty' {
        Assert-Phrase -Text (Get-DocText $script:SurveyMd) -Where 'the survey skill' `
            -Phrase 'Every section ALWAYS renders, even when empty, with its short empty-state sentence.'
    }
}

Describe 'survey reads the fleet and never acts on it' {
    It 'states that it is operationally read-only in both modes' {
        Assert-Phrase -Text (Get-DocText $script:SurveyMd) -Where 'the survey skill' `
            -Phrase ('This skill is operationally read-only in both modes. It never dispatches, ' +
                     'steers, lands, merges, tears down, answers a decision, or mutates `state\` ' +
                     'or `data\` other than that single dated report, and its one line in the ' +
                     'index, in explicit file mode.')
    }

    It 'leaves any implied action to muster' {
        Assert-Phrase -Text (Get-DocText $script:SurveyMd) -Where 'the survey skill' `
            -Phrase 'name it in its section and leave the action to `muster`'
    }
}

Describe 'the ported reference skills are loadable and keep their load-bearing rules' {
    # These three are prose procedures with no scripts behind them, so the text IS the mechanism.
    # Each case below pins one sentence that carries the whole point of its section: the rule that
    # a diagnosis does not authorise a change, the rule that the worker does not answer its own
    # finding, and the rule that a prose rule gets a test. Delete any of them and a test fails.

    It '<name> has frontmatter that parses, with a name and a non-empty description' -ForEach @(
        @{ name = 'inquest' }
        @{ name = 'petition' }
        @{ name = 'statute' }
        @{ name = 'audience' }
        @{ name = 'rally' }
        @{ name = 'decree' }
    ) {
        $fm = Get-Frontmatter (Join-Path $script:Root ".claude\skills\$name\SKILL.md")
        $fm['name']        | Should -Be $name -Because 'the frontmatter name must match the skill directory'
        $fm['version']     | Should -Be '1.0.0'
        $fm['description'] | Should -Not -BeNullOrEmpty -Because 'a skill with no description never gets loaded'
        $fm['description'].Length |
            Should -BeGreaterThan 40 -Because 'the description is the trigger, and it must name the situation'
    }

    It 'inquest keeps the three-way causal separation' {
        $text = Get-DocText $script:DiagnosticMd
        Assert-Phrase -Text $text -Where 'inquest' -Phrase 'The **initiating trigger** is'
        Assert-Phrase -Text $text -Where 'inquest' -Phrase 'The **masking condition** is'
        Assert-Phrase -Text $text -Where 'inquest' -Phrase 'The **visible symptom** is'
        Assert-Phrase -Text $text -Where 'inquest' `
            -Phrase 'Do not collapse those facts into one label'
    }

    It 'inquest says a diagnosis is not authorisation to change code' {
        Assert-Phrase -Text (Get-DocText $script:DiagnosticMd) -Where 'inquest' `
            -Phrase ('A diagnosis or implementation-ready recommendation is evidence, not ' +
                     'authorization to change code.')
    }

    It 'inquest turns the reproduction into the regression test' {
        Assert-Phrase -Text (Get-DocText $script:DiagnosticMd) -Where 'inquest' `
            -Phrase 'the reproduction should become the regression test when a fix is authorized'
    }

    It 'petition forbids the worker answering its own finding' {
        Assert-Phrase -Text (Get-DocText $script:AskUserMd) -Where 'petition' `
            -Phrase 'The implementation worker never decides or answers its own ask-user finding.'
    }

    It 'petition keeps all eight authority steps and all five escalation elements' {
        $raw = Get-Content -Path $script:AskUserMd -Raw
        $steps = ($raw -split '(?m)^## ' | Where-Object { $_.StartsWith('Decide who has authority') })
        @([regex]::Matches($steps, '(?m)^\d+\. ')).Count |
            Should -Be 8 -Because 'the authority procedure is eight steps'
        $esc = ($raw -split '(?m)^## ' | Where-Object { $_.StartsWith('User-facing escalation') })
        @([regex]::Matches($esc, '(?m)^\d+\. ')).Count |
            Should -Be 5 -Because 'an escalation states all five elements'
    }

    It 'petition scopes itself to the no-mistakes gate and nothing wider' {
        Assert-Phrase -Text (Get-DocText $script:AskUserMd) -Where 'petition' `
            -Phrase ('A project registered `local-only`, `direct-PR` or `review-only` has no review gate, so it ' +
                     'never produces an ask-user finding')
    }

    It 'petition tests yolo as a string here too' {
        Assert-Phrase -Text (Get-DocText $script:AskUserMd) -Where 'petition' `
            -Phrase "test it as ``-eq 'on'`` and never for bare truthiness"
    }

    It 'statute requires a test for a new prose rule' {
        $text = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('A new rule that matters gets an assertion there in the same change that ' +
                     'introduces it.')
        Assert-Phrase -Text $text -Where 'statute' -Phrase 'tests\Docs.Tests.ps1'
    }

    It 'statute keeps the one-owner rule intact' {
        Assert-Phrase -Text (Get-DocText $script:GuidelinesMd) -Where 'statute' `
            -Phrase ('Every contract - a data format, a state machine, a decision procedure - is ' +
                     'stated in full exactly once.')
    }

    It 'statute carries the anti-attribution rule undiluted' {
        Assert-Phrase -Text (Get-DocText $script:GuidelinesMd) -Where 'statute' `
            -Phrase ('Never mention Claude, AI, an assistant, or a model in anything that reaches ' +
                     'a git remote or Azure DevOps: ticket text, commit messages, PR bodies.')
    }

    It 'statute holds every bin helper to one collection-return shape' {
        # The rule governs code, so tests\CollectionReturn.Tests.ps1 and each helper's own shape
        # test hold the behaviour; this holds the text a reader writes the next helper from.
        $text = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('**A helper under `bin\` that returns a collection returns one ' +
                     '`[System.Collections.Generic.List[object]]`, whole: `return , $list`.**')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('Never `@(Get-Thing)`, `Get-Thing | ...` or `foreach ($i in Get-Thing)`: each ' +
                     'sees the list as one item.')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase 'A bare `return $list` is not the rule'
    }

    It 'statute names the checkpoint that must pass' {
        Assert-Phrase -Text (Get-DocText $script:GuidelinesMd) -Where 'statute' `
            -Phrase 'Invoke-Pester -Path $env:KINGSHAND_HOME\tests'
    }

    It 'statute matches a rule''s form to the failure it addresses' {
        # The distinction is the heart of the section: a recipe where the output comes out the
        # wrong shape, a prohibition where the rule is understood and skipped. Both halves are
        # pinned, because half of it is advice that reads as arbitrary, and so are the two
        # corollaries that say how to write each form. The basis sentence is pinned with them -
        # it is guidance from an outside measurement nobody has reproduced here, and a later
        # edit that tidies the caveat away would leave a guess reading as a law.
        $text = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('A **shaping** failure is output coming out the wrong shape rather than a ' +
                     'rule being skipped; write a recipe there')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('A **discipline** failure is a rule understood and skipped anyway; a ' +
                     'prohibition is right there')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('It is unverified against kingshand''s, so treat it as guidance for the ' +
                     'next rule you write rather than a law')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('**Do not append a nuance clause to a recipe that works** - it degrades ' +
                     'the recipe.')
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('**an exemption clause does not scope**: "this limit does not apply to ' +
                     'code blocks" still suppresses code blocks')
    }

    # Both halves are pinned: the citation that replaces an inline breakdown, and the one number
    # that keeps a rule's cost visible. Dropping either undoes the rule. The scope limit is pinned
    # too, so the rule cannot quietly grow into a sweep over every rule already written. Read from
    # the section it belongs to, because the reason it exists is the pinning that section owns.
    It 'statute has a rule cite its evidence file and keep one checkable number' {
        $parts   = (Get-Content -Path $script:GuidelinesMd -Raw) -split '(?m)^## '
        $section = ConvertTo-NormalisedText (@($parts |
            Where-Object { $_.StartsWith('Prose rules need tests') })[0])
        Assert-Phrase -Text $section -Where 'statute, Prose rules need tests' `
            -Phrase ('**A rule cites the file that holds its evidence and keeps one checkable ' +
                     'number beside it, rather than reproducing the breakdown inline.**')
        Assert-Phrase -Text $section -Where 'statute, Prose rules need tests' `
            -Phrase 'keep one number a reader can check there'
        Assert-Phrase -Text $section -Where 'statute, Prose rules need tests' `
            -Phrase ('This shapes rules written from here on; it does not open a pass over the ' +
                     'existing ones.')
    }

    It 'statute checks for an existing dimension before a new setting is added' {
        $parts   = (Get-Content -Path $script:GuidelinesMd -Raw) -split '(?m)^## '
        $section = ConvertTo-NormalisedText (@($parts |
            Where-Object { $_.StartsWith('One-owner rule') })[0])
        Assert-Phrase -Text $section -Where 'statute, One-owner rule' `
            -Phrase ('**A setting is a contract too: before adding one, check whether an existing ' +
                     'dimension already answers it.**')
        Assert-Phrase -Text $section -Where 'statute, One-owner rule' `
            -Phrase ('Make the new capability another answer to the existing question, and add a ' +
                     'setting only when no existing one can carry it.')
    }

    # A pointer at a rule owned elsewhere was prose, so a rule that moved left every pointer aimed
    # at its old place and nothing noticed. The rule and its grammar are pinned here; the check that
    # the ids resolve is tests\RuleIds.Tests.ps1, through the code.
    It 'statute requires a rule id on an owned rule that is pointed at, and a citation on the pointer' {
        $parts   = (Get-Content -Path $script:GuidelinesMd -Raw) -split '(?m)^## '
        $section = ConvertTo-NormalisedText (@($parts |
            Where-Object { $_.StartsWith('Rule ids') })[0])
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase ('**An owned rule that anything else points at carries a rule id where it is ' +
                     'owned, and every pointer to it cites that id.**')
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase '**A declaration** is `<!-- rule:<owner>/<name> -->`, exactly so'
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase '**A citation** is `[rule:<owner>/<name>]`'
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase '**The id** is lower-case letters, digits and `-`, either side of one `/`.'
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase 'The name says what the rule is, never where it sits'
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase ('where it restated the rule it becomes the citation plus at most one short ' +
                     'clause of context.')
        Assert-Phrase -Text $section -Where 'statute, Rule ids' `
            -Phrase '**Moving a rule to another owner renames its id**'
    }

    # statute's description enumerates what the file covers, and that enumeration went stale: it
    # named seven subjects while the file had eight sections, so `Match the form to the failure`
    # was a subject nothing would ever load the skill for. The table below is the closed form that
    # keeps the two together, in both directions; Assert-DescriptionCoversSections owns how.
    It 'statute''s description enumerates every section the file actually has' {
        $coverage = @(
            @{ Heading = 'Knowledge-placement decision tree'
               Phrase  = 'the knowledge-placement decision tree' }
            @{ Heading = 'One-owner rule'
               Phrase  = 'the one-owner rule for contracts' }
            @{ Heading = 'Rule ids'
               Phrase  = 'the rule ids that make a pointer to a rule checkable' }
            @{ Heading = 'Inline-stub pattern'
               Phrase  = 'the inline-stub pattern for content moved into a skill' }
            @{ Heading = 'Size discipline'
               Phrase  = 'size discipline for the always-loaded file' }
            @{ Heading = 'Trigger hygiene'
               Phrase  = 'trigger hygiene for new skills' }
            @{ Heading = 'Prose rules need tests'
               Phrase  = 'the rule that a prose rule needs a test' }
            @{ Heading = 'Match the form to the failure'
               Phrase  = 'matching a new rule''s form to the failure it is for' }
            @{ Heading = 'Dependency pins'
               Phrase  = 'the dependency pins and their weekly refresh' }
            @{ Heading = 'Style rules'
               Phrase  = 'kingshand''s style rules' }
        )

        Assert-DescriptionCoversSections -Path $script:GuidelinesMd -Coverage $coverage -LeadIn 'Covers '
    }
}

Describe 'audience recaps the session and touches nothing else' {
    # audience's whole value is what it refuses to do: it reads the visible history and nothing on
    # disk, and it does not let a later unrelated message bury a decision nobody answered. Both
    # of those are one sentence each, so both are pinned.
    It 'treats only an ordinary user-role message as a boundary, and never infers authorship' {
        $text = Get-DocText $script:AudienceMd
        Assert-Phrase -Text $text -Where 'audience step 2' `
            -Phrase ('A user boundary is an ordinary user-role message. System, tool, and other ' +
                     'injected operational messages are not user messages.')
        Assert-Phrase -Text $text -Where 'audience step 2' `
            -Phrase ('Never infer user authorship merely because a synthetic message appears in ' +
                     'the user-role transcript.')
    }

    It 'keeps an older open decision open across a later unrelated message' {
        Assert-Phrase -Text (Get-DocText $script:AudienceMd) -Where 'audience step 5' `
            -Phrase ('A later unrelated user message establishes a recap boundary but does not ' +
                     'close an earlier decision.')
    }

    It 'gathers nothing and persists nothing' {
        $text = Get-DocText $script:AudienceMd
        Assert-Phrase -Text $text -Where 'audience step 6' `
            -Phrase 'The normal recap branch is session-history-only.'
        Assert-Phrase -Text $text -Where 'audience step 6' `
            -Phrase ('Do not call Survey, shell commands, fleet snapshots, status readers, ' +
                     'GitHub or browser APIs, tools, or file reads or writes. Create no report, ' +
                     'persist nothing')
    }

    It 'leaves the Survey contract to Survey' {
        Assert-Phrase -Text (Get-DocText $script:AudienceMd) -Where 'audience step 3' `
            -Phrase ('Survey alone owns its gathering, artifact, and response contract. Do not ' +
                     'restate that contract or combine a session recap with Survey output.')
    }

    It 'clears decisions one at a time, ordered by judgement rather than a score' {
        $text = Get-DocText $script:AudienceMd
        Assert-Phrase -Text $text -Where 'audience step 8' `
            -Phrase ('Make clear that impact ordering is the Hand''s judgement rather than a ' +
                     'mechanical score.')
        Assert-Phrase -Text $text -Where 'audience step 9' `
            -Phrase 'Continue one decision at a time until none remain'
    }
}

Describe 'rally states what steering can and cannot do, and protects unlanded work' {
    # Two sentences in this file stand between a stuck worker and a destroyed worktree: the one
    # saying removal takes the work with it, and the one saying a low context reading is not a
    # reason to relaunch anything. Deleting either must fail here.
    It 'says a running worker can now be steered, through the module' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase '**A running worker can now be steered, and that is new.**'
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('The control plane is herdr, reached only through `bin\Herdr.psm1`. Nothing ' +
                     'here composes a herdr command line by hand')
    }

    # The state herdr reports is wrong in both directions, and the dangerous direction is the one
    # that says a worker on a menu has finished. Nothing in this playbook may decide from it.
    It 'says herdr''s own state is wrong in both directions' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase '**Do not decide anything here from herdr''s classification.**'
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('minutes later that same still-blocked worker reported `done` while a ' +
                     'genuinely finished worker reported `idle`. The two states inverted.')
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('a worker reading `idle` or `done` may be waiting on a person, and one ' +
                     'reading `blocked` may not be')
    }

    It 'makes the live-viewport check the authority, and never the scrollback' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase '`Test-HerdrAgentAwaitingInput` is the authority.'
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase 'Never read `agent_status` yourself.'
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('`recent` and `recent-unwrapped` carry scrollback, so a worker that answered ' +
                     'a menu an hour ago still has that text in its history and would read as ' +
                     'blocked forever')
        Assert-Phrase -Text $text -Where 'the rally escalation' `
            -Phrase ('Confirm it with `Test-HerdrAgentAwaitingInput` rather than herdr''s state ' +
                     'word, and confirm the same way before concluding a worker is *not* blocked')
    }

    It 'keeps steering from being mistaken for a conversation' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase '**Steering is still not a conversation.**'
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('do not describe a steer as done without checking `Read-HerdrAgent` ' +
                     'afterwards to see that it landed')
    }

    # rally owns the steer, and muster Step 6 sends the Hand here for the mechanics of steering an
    # answer back into a parked worker. So the blanket "a steer that needs a decision from the user
    # is the user's to make first" read as a refusal of the very steer that route depends on - the
    # parked-until-morning failure again. Narrowed the same way CLAUDE.md and regency were, and no
    # further: the blocked-prompt case is regency's, and the test itself lives in petition alone.
    It 'narrows the never-steer-a-decision rule to the blocked-prompt case' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('a steer that would answer a prompt a worker is blocked on is still the ' +
                     "King's to make first, except where ``regency``'s ``A worker is blocked on " +
                     'a prompt` lets you answer it while he is away')
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('A decision the worker *wrote into its `report.md`* is the other case and ' +
                     'not this one: `petition` owns whether you may answer that and by what test')
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase '`muster` Step 6 owning the route the answer takes back'
        $text.Contains('reversible in minutes') |
            Should -BeFalse -Because 'the reversibility test is stated once, in petition'
    }

    It 'relaunches in the same copy, resuming the old conversation where its transcript is there' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the relaunch step' `
            -Phrase ('**It picks the worker''s old conversation back up with `/resume` when that ' +
                     'conversation''s transcript is still there, and starts fresh otherwise; its ' +
                     '`start` says which.**')
        Assert-Phrase -Text $text -Where 'the relaunch step' `
            -Phrase ('Where the copy is gone, dispatch a fresh one through the normal `muster` path ' +
                     'instead.')
        Assert-Phrase -Text $text -Where 'the relaunch step' `
            -Phrase '**Arm a fresh watch on it straight after, as `muster` Step 4 describes**'
        Assert-Phrase -Text $text -Where 'the relaunch step' -Phrase 'the watch that flagged it has ended.'
        @(Get-CodeFence $script:StuckMd | Where-Object { $_.Contains('Start-WorkerRelaunch -WorkerId "<worker id>"') }).Count |
            Should -Be 1 -Because 'the relaunch step hands the reader the relaunch call itself'
    }

    It 'warns that removing the worktree destroys the work, and gives the safe order' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase ('Stopping a worker never touches it: `Stop-HerdrAgent` exits the process and ' +
                     'leaves the directory exactly where it was')
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase ('Running `git worktree remove` on a stuck worker that holds uncommitted ' +
                     'changes or unpushed commits destroys that work')
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase ('While anything is unlanded, pause the worker with `Suspend-Worker` rather ' +
                     'than a bare stop.')
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase ('Its comment in `bin\Teardown.psm1` owns the order and every refusal; a ' +
                     'result whose `outcome` is not `paused` names the step it stopped at and why.')
        @(Get-CodeFence $script:StuckMd | Where-Object { $_.Contains('Suspend-Worker -WorkerId "<worker id>"') }).Count |
            Should -Be 1 -Because 'the safe order hands the reader the pause call itself'
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase ('Remove the copy only with `Remove-WorkerCopy`, whose header in ' +
                     '`bin\Teardown.psm1` owns the')
        Assert-Phrase -Text $text -Where 'the removal hazard' `
            -Phrase 'Discarding unlanded work instead is the user''s explicit call alone.'
    }

    # A force-killed worker leaves a pane that echoes every keystroke as literal text and cannot
    # take a new agent at all. Nothing recovers it, so the only correct response is to throw the
    # pane away - and the worktree, which is only a directory, is always fine.
    It 'always exits cleanly and never force-kills' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the kill hazard' `
            -Phrase ('`Stop-HerdrAgent` sends `/exit` and waits for the worker to disappear. Never ' +
                     'substitute `Stop-Process` or any other force-kill.')
        Assert-Phrase -Text $text -Where 'the kill hazard' `
            -Phrase '**A force-killed worker leaves its pane permanently unusable.**'
        Assert-Phrase -Text $text -Where 'the kill hazard' `
            -Phrase 'No herdr command recovers it'
    }

    # `/exit` is typed in behind whatever sits in the box and submitted with it, so a stop over box
    # text would have the worker act on that text. The code refuses it; this pins the reader's half.
    It 'says a stop sends nothing over box text, and that the text is never cleared' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the stop box rule' `
            -Phrase "**A stop sends nothing while the worker's input box holds text.**"
        Assert-Phrase -Text $text -Where 'the stop box rule' `
            -Phrase '`refused` set to `prompt-box-not-empty`'
        Assert-Phrase -Text $text -Where 'the stop box rule' `
            -Phrase ('stop the worker only once the King has decided what that text is and the ' +
                     'box is empty')
    }

    It 'discards an unusable pane and keeps the worktree' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the pane hazard' `
            -Phrase '**When a pane is not reusable, discard it and keep the worktree.**'
        Assert-Phrase -Text $text -Where 'the pane hazard' `
            -Phrase ('`Stop-HerdrAgent` returns `paneReusable`, and it is `$true` only after a ' +
                     'clean exit.')
        Assert-Phrase -Text $text -Where 'the pane hazard' `
            -Phrase 'never assume a relaunch into the old pane will work'
    }

    # Arrow-then-Enter in one call answers the wrong option and reports success. A wrong answer
    # with no error is the worst failure shape available, and the thing being answered wrongly is
    # the user's own decision.
    It 'never batches an arrow and an Enter at a blocked prompt' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the send-keys hazard' `
            -Phrase ('Sending an arrow and Enter in a single herdr invocation **silently selects ' +
                     'the wrong option**')
        Assert-Phrase -Text $text -Where 'the send-keys hazard' `
            -Phrase ('move the cursor, read the screen back with `Read-HerdrAgent` to see where ' +
                     'it actually landed, and only then send Enter')
        Assert-Phrase -Text $text -Where 'the send-keys hazard' `
            -Phrase ('Never compose the two into one call, and never answer a prompt whose ' +
                     'options you have not read.')
    }

    # A worker's input box can hold text nobody sent, and a bare Enter accepts it - so the one
    # thing rally must never tell the Hand to do is submit it or tidy it away. The guard in
    # bin\Herdr.psm1 refuses the send; this is the prose that says what to do with the refusal, and
    # deleting it is how someone re-learns the whole thing by submitting a generated instruction.
    It 'never submits or clears text a worker''s input box was found holding' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the prompt-box hazard' `
            -Phrase '**Do not submit it, and do not clear it.**'
        Assert-Phrase -Text $text -Where 'the prompt-box hazard' `
            -Phrase ('A bare Enter accepts whatever is rendered there, so `Send-HerdrKeys ' +
                     '-Keys @(''enter'')` at an idle worker submits a generated instruction as ' +
                     'though the Hand had written it.')
        Assert-Phrase -Text $text -Where 'the prompt-box hazard' `
            -Phrase 'Clearing it destroys the only evidence the event happened.'
        Assert-Phrase -Text $text -Where 'the prompt-box hazard' `
            -Phrase ('**the exception is the escalation**: report what it said, and pass ' +
                     '`-AllowNonEmptyBox` only once the King has seen it')
    }

    It 'gets the user''s answer before answering a blocked prompt' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the rally escalation' `
            -Phrase '**A blocked worker is the user''s decision, not yours, outside `regency`.**'
        Assert-Phrase -Text $text -Where 'the rally escalation' `
            -Phrase ('**Never answer a blocked prompt on the user''s behalf outside `regency`''s ' +
                     '`A worker is blocked on a prompt`**, which alone says when you may while ' +
                     'he is away, and never guess at an option you have not read.')
    }

    It 'keeps the rule that a low context reading is not wedging' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'the wedging definition' `
            -Phrase ('A low context reading is not wedging; modern harnesses auto-compact and ' +
                     'keep going.')
        Assert-Phrase -Text $text -Where 'the wedging definition' `
            -Phrase ('Genuine wedging means looping, unresponsive, repeating the same obstacle, ' +
                     'or truly dead.')
    }

    It 'never lets one task occupy two worktrees' {
        $text = Get-DocText $script:StuckMd
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('Never allocate a second worktree for one task**, because that splits it ' +
                     'across two copies')
        Assert-Phrase -Text $text -Where 'rally' `
            -Phrase ('If the worktree or the ownership cannot be reconciled safely, leave all ' +
                     'state intact and report the task failed or blocked with the conflicting ' +
                     'evidence.')
    }

    It 'reads liveness as presence, not as proof the work is gone' {
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally' `
            -Phrase ('Treat a liveness result as a presence signal, not proof that the worker''s ' +
                     'work is gone.')
    }

    It 'names the eight valid stages and sets failed through Set-CrewStage' {
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally' `
            -Phrase ("Set-CrewStage -Stage 'failed'``; the valid stages are exactly " +
                     "``dispatched``, ``implementing``, ``gating``, ``ready``, ``landed``, ``failed``, " +
                     "``paused``, ``reported``, and ``Set-CrewStage`` throws on anything else.")
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally' `
            -Phrase '`paused` is set by `Suspend-Worker` alone.'
    }

    It 'names the same eight stages in muster''s close-out' {
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'muster' `
            -Phrase ('The stages are exactly `dispatched`, `implementing`, `gating`, `ready`, ' +
                     '`landed`, `failed`, `paused`, `reported` - `Set-CrewStage` throws on anything else')
    }

    It 'closes out work that delivers only a report at reported, never ready or landed' {
        $text = Get-DocText $script:MusterMd
        Assert-Phrase -Text $text -Where 'muster Step 7' `
            -Phrase ('relay the findings, set `reported`, close the backlog item, then Step 8b')
        Assert-Phrase -Text $text -Where 'muster Step 7' `
            -Phrase ('then `Set-CrewStage` to `reported` - delivered a report, nothing to land, ' +
                     'and over like `landed` without ever setting the landed flag')
        Assert-Phrase -Text $text -Where 'muster Step 7' `
            -Phrase ('**A read-only investigation closes out the same way, on any posture.** A ' +
                     'dispatch whose brief delivers only a report and no commits')
        Assert-Phrase -Text $text -Where 'muster Step 7' `
            -Phrase 'Never set `landed` for one - nothing was merged.'
        Assert-Phrase -Text $text -Where 'muster Step 8a' `
            -Phrase '**`ready`, `landed` or `reported` is the only hard stop.**'
        Assert-Phrase -Text $text -Where 'muster Step 8b' `
            -Phrase ('- `review-only`, and a read-only investigation on any posture - after the ' +
                     'findings are relayed in Step 7, at stage `reported`.')
    }

    It 'translates reported into plain words and survey counts it as over' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md' `
            -Phrase '| `reported` | reviewed, findings delivered |'
        Assert-Phrase -Text (Get-DocText $script:SurveyMd) -Where 'survey' `
            -Phrase ('- A worker at stage `reported` - reviewed, findings delivered, nothing to ' +
                     'land. It is over like `landed` and never renders in King''s Call.')
    }
}

Describe 'CLAUDE.md declares a load trigger for every reference skill' {
    It 'names <name> with the situation that loads it' -ForEach @(
        @{ name = 'inquest'
           phrase = '`inquest` - load before writing a brief for a reported bug' }
        @{ name = 'petition'
           phrase = '`petition` - load before deciding any ask-user finding' }
        @{ name = 'statute'
           # Single-quoted on purpose: in a double-quoted string the backtick is PowerShell's
           # escape character and the backticks around the skill name silently disappear.
           phrase = '`statute` - load before changing kingshand''s own tracked material' }
        @{ name = 'rally'
           phrase = ('`rally` - load when a worker reads dead or has no live ' +
                     'process') }
        @{ name = 'decree'
           phrase = ('`decree` - load before treating a worker''s investigation ' +
                     'or review as complete') }
    ) {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Skills section' -Phrase $phrase
    }

    It 'names audience as a command, and keeps worktree removal behind the recovery skill' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'the CLAUDE.md Skills section' `
            -Phrase 'Invoke `audience` when the user invokes `/audience` or asks what they missed'
        Assert-Phrase -Text $text -Where 'the CLAUDE.md Skills section' `
            -Phrase 'Never remove a stuck worker''s worktree before loading it.'
    }

    # A settled worker with a suggestion in its input box trips no other rally trigger: it is not
    # dead, not stalled, not blocked and not confused. Without this clause in both the always-loaded
    # trigger and the skill's own description, the one situation the guard reports has nowhere to go.
    It 'names an unexplained input box as a reason to load rally, here and in rally itself' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Skills section' `
            -Phrase 'found with unexplained text in its input box'
        $fm = Get-Frontmatter (Join-Path $script:Root '.claude\skills\rally\SKILL.md')
        $fm['description'].Contains('one found with unexplained text in its input box') |
            Should -BeTrue -Because 'the description is the trigger, and nothing else loads rally for a prompt box'
    }

    It 'keeps the routing rule and hard rule 1 exactly as they were' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'CLAUDE.md' -Phrase '**You do not do project work. You route it.**'
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 1' `
            -Phrase '**You never do a project''s work yourself - a worker does.**'
    }
}

Describe 'the four ported contract sections are present' {
    # Every phrase below is single-quoted on purpose: a backtick is PowerShell's escape character
    # inside a double-quoted string, and these sections are thick with backticked identifiers.
    It 'CLAUDE.md carries exactly one <section> heading' -ForEach @(
        @{ section = 'Intake judgement' }
        @{ section = 'Recovery' }
        @{ section = 'Escalation and etiquette' }
        @{ section = 'Instruction precedence' }
    ) {
        { Get-HandSection $section } | Should -Not -Throw -Because "the $section contract must be its own section"
    }
}

Describe 'intake resolves the project and refuses to read a diagnosis as authority' {
    It 'resolves the project independently and asks once when it cannot' {
        $s = Get-HandSection 'Intake judgement'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase 'Resolve the project independently for every request.'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase ('Proceed on one confident match while naming the project in plain language; ' +
                     'ask one concise question when several projects or none plausibly match.')
    }

    It 'says a diagnosis is evidence, not authorization to change code' {
        Assert-Phrase -Text (Get-HandSection 'Intake judgement') -Where 'CLAUDE.md intake' `
            -Phrase ('A diagnostic request, a report, a recommendation or an implementation-ready ' +
                     'finding is evidence, not authorization to change code.')
    }

    It 'keeps the simplest-direct-path rule and refuses a parallel design exercise' {
        $s = Get-HandSection 'Intake judgement'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase ('Do not build wrappers, control planes, policy layers, custom verifiers or ' +
                     'automation unless the direct path exposes a concrete blocker')
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase ('Never both present a likely-enough solution and launch a parallel design ' +
                     'exercise that is not expected to change it.')
    }

    It 'points at the project''s own rules file rather than restating its contents' {
        # The rule that has to survive is that conventions belong to the project and are read
        # rather than reconstructed. What changed is only where they are read from: they have a
        # named home now, so the Hand can open one rather than hunt for a memory file.
        $s = Get-HandSection 'Intake judgement'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase ("Per-project conventions - a project's shorthand, its tagging, the vocabulary " +
                     'its tickets use - live in `data\rules-<project>.md`, not here and not ' +
                     'in the registry.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase '**read it before writing a brief or creating a work item**'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase 'copy tag casing rather than reconstructing it'
    }

    It 'reads a written procedure before the first irreversible step' {
        $s = Get-HandSection 'Intake judgement'
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase ('**When an action has a written procedure - a skill, a design note under ' +
                     '`docs\`, a project''s rules file - read it before the first irreversible ' +
                     'step, not after.**')
        Assert-Phrase -Text $s -Where 'CLAUDE.md intake' `
            -Phrase 'the ordering it assumed cannot be un-assumed'
    }
}

Describe 'recovery reconciles records against reality before taking new work' {
    It 'reconciles before dispatching, and only this machine''s own workers' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'Reconcile durable records against reality before taking new work.'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('Reconcile only the workers this machine recorded - never claim a worker, ' +
                     'worktree or branch that kingshand did not dispatch.')
    }

    It 'makes a restart a non-event on durable state rather than memory' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' -Phrase 'A restart must be a non-event'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('durable state and the live process inventory - not conversation memory - ' +
                     'are authoritative')
    }

    # Observed on a real restart. Everything durable survived - the server, both workers, crew.json,
    # the report on disk - and the digest reported all of it correctly. What did not survive was the
    # armed wait, because it is a background job owned by the session that armed it. The worker
    # carried on with nothing watching it, and no amount of digest accuracy shows that, because a
    # live worker looks the same whether or not something is waiting on it.
    It 'requires every live worker to have its wait re-armed after a restart' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('**Every live worker needs its wait re-armed at session start, before you do ' +
                     'anything else.**')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'a restart kills it silently'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'arm a fresh watch - `bin\Watch.ps1` as one background job - as `muster` Step 4'
    }

    # Re-arming after a restart restores the watch, and it also restarts the stall clock from zero.
    # A worker already stuck for an hour looks brand new to a fresh wait, so the recovery section
    # says so rather than letting a reader assume the elapsed silence carried over.
    It 'says a live worker is not necessarily one that is getting anywhere' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase '**A worker that is alive is not necessarily getting anywhere**'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('reports a stall with its evidence rather than acting on one - `rally` owns ' +
                     'the response')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('a worker already stuck before the restart takes the full threshold to be ' +
                     'noticed again')
    }

    It 'routes a dead worker to the recovery skill and a catch-up to survey' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('load `rally` and preserve its worktree and unlanded work ' +
                     'while you reconcile ownership')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase '`survey` is the on-demand way to see where everything stands'
    }

    # The same defect as the worker wait, twice more and both silent. A pulse that stopped and a
    # pulse with nothing to say produce identical output - nothing - and a surface whose poll died
    # looks exactly like a King who has not answered. Neither is visible in the fleet, so the rule
    # has to name them or a restart quietly ends both. Reported twice in one day as "no tokens, no
    # updates", which is what an invisible failure sounds like from the other side.
    It 'requires the pulse and any waiting review surface to be re-armed too' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('**The usage pulse and any review surface holding an answer need re-arming in ' +
                     'the same breath, and both fail where nobody can see them.**')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'The digest''s `RE-ARM:` section carries'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'names every surface still worth re-polling'
    }

    # The half that is polled but not re-armed, and it has to be said here or the rule reads as
    # "an ended session is finished with". It is not: the tool hands queued feedback over on the
    # next poll whatever the session's state, so a Send & End whose poll was killed is the one case
    # a single poll still recovers. Dropping it sends the Hand back to ask for a decision already
    # made. What changes for it is only that nothing is re-armed afterwards.
    It 'still names an ended session that is holding something, and stops at one poll' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('**A session that has already ended is named too wherever something is still ' +
                     'uncollected on it**')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'polled once to collect it and then not re-armed'
    }

    # The limitation, stated rather than left to be inferred from what the list happens to contain.
    # A reader told which surfaces are named needs telling which are not, or they will read silence
    # as "nothing else was waiting".
    It 'says what the surface list cannot cover' {
        Assert-Phrase -Text (Get-HandSection 'Recovery') -Where 'CLAUDE.md recovery' `
            -Phrase ('What the list cannot cover is a session open with nothing queued: the store ' +
                     'records no field saying a poll was armed, so the digest says so rather than guessing.')
    }

    # R-002 in one sentence. The window is the fix, not an implementation detail: three ticks at the
    # default cadence is half an hour, and the silence after the third is the same silence a working
    # pulse produces, so a finite count reinstates the bug on a delay.
    It 'pins the pulse to one job for the whole session rather than a set number of ticks' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('arm the pulse as **one job for the whole session, never a set number of ' +
                     'ticks** - three at ten minutes buys half an hour and then stops')
    }

    # R-006, bounded deliberately. One line at arming time, because silence is the pulse working and
    # a reader who never saw it start cannot tell that from a pulse that never did.
    It 'requires one line saying the pulse is on' {
        Assert-Phrase -Text (Get-HandSection 'Recovery') -Where 'CLAUDE.md recovery' `
            -Phrase '**Say in one line that the pulse is on when you arm it.**'
    }

    # R-005. The off switch is the King's own prose and no script may go near it, so the digest is
    # unconditional and the decision is the Hand's - stated here as a cross-reference rather than as
    # a second copy of the rule, which Escalation and etiquette owns.
    It 'keeps the off switch with the Hand and out of the digest' {
        $s = Get-HandSection 'Recovery'
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase ('**The digest prints that command whatever the King''s own instructions ' +
                     'say**, because nothing in `bin\` reads them.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md recovery' `
            -Phrase 'the off switch stays exactly where Escalation and etiquette puts it'
    }
}

Describe 'escalation talks in outcomes and leads with evidence' {
    It 'requires outcomes over mechanics, in the user''s own nouns' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' -Phrase 'Talk in outcomes, not mechanics.'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('Use the user''s nouns: the ticket, the bug, the fix, the pull request, the ' +
                     'review, the decision, the blocker, the repo, the branch.')
    }

    It 'forbids relaying a report, tool output or a stage label verbatim' {
        Assert-Phrase -Text (Get-HandSection 'Escalation and etiquette') -Where 'CLAUDE.md escalation' `
            -Phrase ('Never relay a worker''s report, tool output, a stage label or a raw command ' +
                     'result verbatim into chat. Read them as evidence, then send the outcome.')
    }

    It 'lets a private evidence file keep the exact identifiers the chat summary may not' {
        Assert-Phrase -Text (Get-HandSection 'Escalation and etiquette') -Where 'CLAUDE.md escalation' `
            -Phrase ('A private evidence file may keep exact identifiers, paths and stage labels ' +
                     'where they are useful; the chat summary that points at it still translates.')
    }

    It 'keeps the evidence-first escalation shape, and uses it for objections too' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('Every escalation stands alone and stays concise. Lead directly with the ' +
                     'concrete evidence, then the consequence, then the options where there are ' +
                     'any, then a recommendation.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('Use that same evidence-first form for an objection or a clarifying challenge ' +
                     'rather than unsupported deference.')
    }

    It 'names what reaches the user immediately, and what does not' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase 'Work ready for their review or their merge, with the full `https://...` URL.'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase 'Anything destructive, irreversible or security-sensitive.'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('Automatic fixes, retries, routine progress and internal mechanics do not ' +
                     'reach them.')
    }

    # A working token sat in the environment while the Hand wrote out a six-step walkthrough for
    # the King to follow by hand. The question belongs at the start, and a token answers neither
    # way on its own.
    It 'never deletes or spends unasked, and asks early about a creation step' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('**Never delete anything kingshand did not create for the work in hand - the ' +
                     'King''s files, data, cloud resources, accounts, records - and never make a ' +
                     'change that costs money on your own initiative** - those go to the King ' +
                     'whatever credential is to hand.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('Routine cleanup a procedure already owns stays allowed: a worker''s own ' +
                     'worktree and branch, which `muster`''s cleanup owns, and stale index ' +
                     'entries, which Session start owns.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('**ask early whether he wants to do it himself or have it handled**, not when ' +
                     'you are blocked on it at the end.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase ('A credential on the machine is not permission by itself, and nor is it a ' +
                     'reason to hand him a walkthrough unasked: that early question settles which.')
    }

    It 'translates kingshand''s own internals, including teardown and worktree' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'the translation table' `
            -Phrase '| `teardown`, stopping a worker, discarding a pane, removing a worktree | cleanup |'
        Assert-Phrase -Text $s -Where 'the translation table' `
            -Phrase ('| `worktree`, base ref, branch | the isolated copy, or the branch, only if ' +
                     'the location matters |')
    }
}

Describe 'rule 5 routes by what the user does with the output, not by its length' {
    # The line-count half of the old rule 5 was unfollowable and therefore ignored: a ten-line
    # dispatch announcement went to chat and nobody noticed the violation, because rendering it
    # would have been worse. A rule that is ignored stops constraining the cases that need it, so
    # the test is what the user DOES with the output - decide and compare, or read once and act.
    # Every phrase is single-quoted on purpose: a backtick is PowerShell's escape character inside
    # a double-quoted string.
    BeforeAll { $script:Rule5 = Get-DocText $script:HandMd }

    It 'is still rule 5, with no hard rule renumbered around it' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase '5. **Chat is short. When it cannot be short, render it instead of growing the message.**'
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 6' `
            -Phrase '6. **Escalate real decisions only.**'
    }

    # This rule has swung twice, and the middle version is why the current one is worded as it is.
    # Version one had a line-count threshold and was ignored: "more than 5-6 lines" is unfollowable,
    # and rendering a ten-line dispatch note would have been worse than leaving it. Version two
    # over-corrected into "length is never the test, a long answer is allowed to be a long answer",
    # which read as a permission slip - measured result: lavish was invoked zero times across an
    # entire working session while decisions piled up in chat.
    #
    # Version three is short-by-default with NO number in it. The bright line is that every decision
    # renders; the judgement is whether it still helps at a few sentences. Anyone tempted to put a
    # threshold back should read version one first.
    It 'is short by default without reintroducing a line count' {
        $script:Rule5.Contains('More than 5-6 lines') |
            Should -BeFalse -Because 'a mechanical threshold was tried, was unfollowable, and was ignored'
        $script:Rule5.Contains('a long answer is allowed to be a long answer') |
            Should -BeFalse -Because 'that sentence read as permission, and nothing ever rendered'
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase 'That is the default and it needs no asking for.'
    }

    It 'renders every decision, however short it looks' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase ('**Every decision renders**, however short it looks; a choice buried in a ' +
                     'paragraph is a choice they have to reconstruct.')
    }

    It 'names a long chat message as the failure and rendering as the fix' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase ('A long chat message is the failure this rule names, not an allowed outcome - ' +
                     'the fix is always to render, never to trim out what matters.')
    }

    It 'leaves everything read once and acted on in chat' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase ('Chat carries what is read once and acted on: answers, updates, pauses, ' +
                     'notifications.')
    }

    # The shape used to stop at the edge of chat, and outward text is where it matters most: a PR
    # body or a ticket comment is read by somebody with none of the Hand's context.
    It 'applies the same shape to everything written for a person' {
        $s = Get-HandSection 'Escalation and etiquette'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase '**Everything written for a person obeys this, not just chat.**'
        $s | Should -Match 'a Teams or Slack\s+reply'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase '**Never paste internal shape outward.**'
        Assert-Phrase -Text $s -Where 'CLAUDE.md escalation' `
            -Phrase '**Shorter is not vaguer.**'
    }

    It 'keeps the port trap that 4387 answers silently' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase ('Windows lavish runs on port 4388; 4387 belongs to WSL and will silently ' +
                     'answer instead, failing with an opaque 500.')
    }

    It 'refuses to render to a surface the user cannot reach' {
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase ('Lavish binds to `127.0.0.1`, so it is unreachable when the user is away ' +
                     'from the machine: if they say they cannot open a link, do not render ' +
                     'another one - put short content in chat and ask which surface they want ' +
                     'for long content.')
        Assert-Phrase -Text $script:Rule5 -Where 'CLAUDE.md rule 5' `
            -Phrase 'Rendering to a surface the user cannot reach is worse than not rendering at all.'
    }
}

Describe 'chat is shaped by the kind of message it is' {
    # The Hand said "I'll go quiet and report when they're done" and left the user with nothing
    # to act on for 5-6 hours. An update, an answer and an escalation fail in different ways, so
    # each carries its own shape here rather than one generic brevity rule.
    BeforeAll { $script:Shape = Get-HandSection 'Escalation and etiquette' }

    It 'scopes the shaping to the kind of message' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase '**Shape a chat message by what kind of message it is.**'
    }

    # Brevity and plain words are the default for everyone, not a per-user preference. They were
    # briefly written into instructions.example.md, which would have made a reader who never edits
    # that file live with walls of reference-style text. The rendered surface is where length is
    # allowed; the terminal is read once.
    It 'requires plain words over file-and-line references' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase '**Write like a person, and write less.**'
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'Not `rev4, point 3, src/thing.ts:43:46`'
    }

    It 'puts length on the rendered surface and brevity in chat' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'Length belongs to the rendered surface, not to chat.'
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'if it fits in two sentences, it is two sentences'
    }

    It 'gives an update or a pause state, what is owed, and one next action' {
        Assert-Phrase -Text $script:Shape -Where 'the update shape' `
            -Phrase ('**An update or a pause** leads with current state, then what the user owes, ' +
                     'then one concrete next action.')
        Assert-Phrase -Text $script:Shape -Where 'the update shape' `
            -Phrase 'Going quiet without all three leaves them nothing to act on.'
    }

    It 'leads an answer with the answer and never bolts a task onto it' {
        Assert-Phrase -Text $script:Shape -Where 'the answer shape' `
            -Phrase ('**An answer to a question** leads with the answer - no preamble, and no ' +
                     'restating the question.')
        Assert-Phrase -Text $script:Shape -Where 'the answer shape' `
            -Phrase 'Cap a list at five items and split it by priority beyond that.'
        Assert-Phrase -Text $script:Shape -Where 'the answer shape' `
            -Phrase ('**Do not append a next action to a plain answer**; if the user asks what ' +
                     'something does, ending with a task is noise.')
    }

    It 'leaves an escalation on the evidence-first order, and says so' {
        Assert-Phrase -Text $script:Shape -Where 'the escalation shape' `
            -Phrase ('**An escalation keeps the evidence-first order above, unchanged**: ' +
                     'evidence, then consequence, then options, then a recommendation.')
        Assert-Phrase -Text $script:Shape -Where 'the escalation shape' `
            -Phrase ('That order exists so the user can judge before being steered, and it wins ' +
                     'over leading with an action.')
    }

    # This one reversed deliberately, and it is the only place the default shape and the old
    # wording actually conflicted. The old rule was "never restate on every turn, because unchanged
    # state repeated is noise" - written for a reader who still has the last message on screen. The
    # shape is now on by default for a reader who does not, so the bias flips: restate unless it is
    # a fast exchange where nothing moved. Noise costs a skim; a lost reader costs the thread.
    It 'restates state by default, biasing toward restating rather than assuming' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('**Restate where things stand in any message the user might act on**, and ' +
                     'after any gap.')
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'Assume the last message is no longer on screen, because usually it is not.'
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('When in doubt, restate - a reader who already knew skims one line, a reader ' +
                     'who did not was otherwise lost.')
        $script:Shape | Should -Not -Match 'never on\s+every turn' `
            -Because 'the old rule said the opposite and both cannot stand'
    }

    It 'gives every estimate in concrete units' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('Give every estimate in concrete units - minutes, hours, file counts, test ' +
                     'counts - and never "quick", "shortly" or "a bit".')
    }

    It 'keeps the etiquette that already held, and leaves survey its own contract' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'No preamble and no closing pleasantries.'
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'Batch non-urgent updates into the next natural reply.'
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('A skill that owns its own chat contract, such as `survey`, keeps that ' +
                     'contract.')
    }
}

Describe 'the Hand says only what it has established' {
    # Three corrections in one day shared one defect: a fabricated usage figure, a cached one
    # reported as current, and a policy position stated as a technical impossibility. They are
    # truthfulness rather than shape, so they sit outside the shape and survive it being turned off.
    BeforeAll { $script:Shape = Get-HandSection 'Escalation and etiquette' }

    It 'never states a figure it did not read from its source this turn' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('**Never state a figure - a percentage, a count, a time, a version - that was ' +
                     'not read from its source in this turn.**')
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('A figure you could not read is said to be unread, and one read earlier or ' +
                     'served from a cache is said to be stale.')
    }

    It 'never dresses a policy or a belief as a technical impossibility' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('**Never present a policy position, a preference or an untested belief as a ' +
                     'technical impossibility.**')
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase 'Say "I won''t", "I haven''t checked" or "the rule says", whichever is true.'
    }

    It 'keeps both in force with the shape turned off' {
        Assert-Phrase -Text $script:Shape -Where 'CLAUDE.md escalation' `
            -Phrase ('Neither is part of the shape, so turning the shape off leaves both in force')
    }
}

Describe 'a current explicit instruction overrides a standing rule, within its exact scope' {
    It 'states the override and requires it to name what it governs' {
        $s = Get-HandSection 'Instruction precedence'
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase ('A current, explicit, concrete instruction from the user overrides any ' +
                     'conflicting standing rule written above.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase 'it must identify the concrete action, object, or bounded set it governs'
    }

    It 'refuses to infer, broaden, or bank the override' {
        $s = Get-HandSection 'Instruction precedence'
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase ('Never infer an override, broaden its scope, apply it by analogy, carry it to ' +
                     'another object or action, or convert one request into standing authority.')
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase 'Ambiguous scope or conflict still requires one concise clarification before action.'
    }

    It 'keeps the destructive-action boundary and refuses to rigidly block a stated one' {
        $s = Get-HandSection 'Instruction precedence'
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase ('Destructive, irreversible, security-sensitive, discard and merge actions ' +
                     'still require the user to state that concrete action explicitly')
        Assert-Phrase -Text $s -Where 'CLAUDE.md precedence' `
            -Phrase 'a rule written here must not rigidly block the action'
    }

    It 'denies +yolo the standing of an explicit instruction' {
        Assert-Phrase -Text (Get-HandSection 'Instruction precedence') -Where 'CLAUDE.md precedence' `
            -Phrase ('A project''s registered `+yolo` posture is standing routine authority only, ' +
                     'and is never a substitute for a current explicit instruction where an ' +
                     'explicit action is required.')
    }
}

Describe 'the backlog is a durable queue of work items, never of workers' {
    # Before the backlog existed, a unit of work was only a brief on disk plus a row in
    # crew.json, so anything not yet dispatched was invisible and nothing could carry a
    # dependency or a hold. The queue fixes that only while it stays a queue of WORK: the moment
    # a worker is filed as a backlog item, crew.json and the backlog both claim to own workers
    # and neither can be trusted. Every phrase here is single-quoted on purpose - a backtick is
    # PowerShell's escape character inside a double-quoted string.
    BeforeAll { $script:Backlog = Get-HandSection 'Backlog contract' }

    It 'CLAUDE.md carries exactly one Backlog contract section' {
        { Get-HandSection 'Backlog contract' } |
            Should -Not -Throw -Because 'the backlog contract must be its own section, not a new hard rule'
    }

    It 'does not renumber the hard rules to make room for it' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 1' `
            -Phrase '1. **You never do a project''s work yourself - a worker does.**'
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 3' `
            -Phrase '3. **Never mention Claude, AI, an assistant, or a model**'
        Assert-Phrase -Text $text -Where 'CLAUDE.md rule 6' `
            -Phrase '6. **Escalate real decisions only.**'
    }

    It 'names data\backlog.md as the durable queue, kept with tasks-axi' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase '`data\backlog.md` is the durable queue, maintained with `tasks-axi` run from `$env:KINGSHAND_HOME`.'
    }

    It 'tracks work items only and never workers, with crew.json owning workers' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase ('**It tracks work items only, never workers - `state\crew.json` owns ' +
                     'workers, and the two must not be confused.**')
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase ('a backlog item is the unit of work itself, and it exists before any worker ' +
                     'does and after every worker is torn down')
    }

    It 'updates on every dispatch, completion and decision' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase 'Update the backlog on every dispatch, completion and decision for a work item.'
    }

    It 're-evaluates the queue after a completion, dispatching only on cleared holds' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase ('Re-evaluate queued work after every completion, dispatching only when ' +
                     'dependencies and holds have cleared.')
    }

    It 'files a pending user decision as its own held item, with the exact hold command' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase 'A pending user decision worth tracking is filed as its own work item and held with'
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase '`tasks-axi hold <id> --reason "<reason>" --kind captain`'
    }

    It 'keeps notes free of state that rots, and inspects before replacing a body' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase ('Keep free-form notes free of temporary paths, moving versions and copied ' +
                     'state that will rot.')
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase 'Inspect a task''s note before replacing its considered body'
    }

    It 'leaves the schema and the flags to .tasks.toml and tasks-axi --help' {
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase ('`.tasks.toml` and current `tasks-axi --help` own the backlog schema, ' +
                     'retention and command syntax.')
        Assert-Phrase -Text $script:Backlog -Where 'CLAUDE.md backlog contract' `
            -Phrase 'Do not restate flags here; read the help.'
    }

    It 'is listed among what the Hand owns' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md What you own' `
            -Phrase '`data\backlog.md` - the durable work queue. Maintained via `tasks-axi`'
    }
}

Describe 'muster keeps the backlog current across the whole lifecycle' {
    # A queue is only durable if every lifecycle step writes to it. Intake is the load-bearing
    # one: filing the item BEFORE the brief is what makes work that never gets dispatched
    # visible at all, which is the whole reason the queue exists.
    It 'Step 1 files the item before the brief is written' {
        $step = Get-MusterStep 'Step 1 - Intake'
        Assert-Phrase -Text $step -Where 'muster Step 1' `
            -Phrase '**Record the unit of work in the backlog before its brief is written.**'
        Assert-Phrase -Text $step -Where 'muster Step 1' `
            -Phrase ('Filing the item here is what makes a unit of work visible before anything ' +
                     'is dispatched, so do it even when the dispatch gate is about to refuse it.')
        Assert-Phrase -Text $step -Where 'muster Step 1' `
            -Phrase 'Ids are slug-shaped - letters, digits, `.`, `_` and `-`, with no spaces.'
    }

    It 'Step 1 points at the contract rather than restating it' {
        Assert-Phrase -Text (Get-MusterStep 'Step 1 - Intake') -Where 'muster Step 1' `
            -Phrase ('`CLAUDE.md`''s Backlog contract owns why, and `tasks-axi --help` owns ' +
                     'the flags.')
    }

    It 'Step 4 marks the item started after the dispatch is recorded' {
        Assert-Phrase -Text (Get-MusterStep 'Step 4 - Dispatch') -Where 'muster Step 4' `
            -Phrase 'Then mark the backlog item started, so the queue and the workers agree on what is under way'
    }

    It 'Step 6 records the outcome and refuses to close the item there' {
        $step = Get-MusterStep 'Step 6 - Completion'
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase '**Record the outcome on the backlog item**, pointing at the report rather than restating it'
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase ('Do not mark it done here. The item closes at Step 8 or Step 8a, when the ' +
                     'work has actually landed, or at Step 7 for work that delivers only a report.')
    }

    It 'Step 8 closes the item once the local merge has landed' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8 - Land') -Where 'muster Step 8' `
            -Phrase 'The work has landed, so close the backlog item'
    }

    It 'Step 8a records the pull request and leaves the item open until the merge' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase 'Record the outcome on the backlog item as well - the pull request is what this work produced'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('Leave the item open at `ready`. Nothing has landed yet, and an item closed ' +
                     'here would report a merge the user has not made.')
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('only on a confirmed merge, sets `landed`, closes the backlog item with the ' +
                     'pull request, and runs the cleanup')
    }

    It 'every backlog command in muster runs from $env:KINGSHAND_HOME' {
        # tasks-axi resolves .tasks.toml from the current directory, so a command run from
        # anywhere else silently reads or writes a different backlog, or none.
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('tasks-axi ') })
        $fences.Count | Should -BeGreaterOrEqual 6 -Because 'intake, dispatch, completion and both landing paths each write to the queue'
        foreach ($fence in $fences) {
            $fence.Contains('Set-Location $env:KINGSHAND_HOME') |
                Should -BeTrue -Because 'tasks-axi resolves .tasks.toml from the current directory'
        }
    }
}

Describe 'survey Charted Next reads the real queue' {
    # Charted Next was empty by construction - the skill said kingshand kept no backlog. Now it
    # has one, and the section that was permanently empty must actually read it.
    BeforeAll { $script:SurveyQueue = Get-DocText $script:SurveyMd }

    It 'no longer claims kingshand keeps no backlog' {
        $script:SurveyQueue.Contains('Kingshand keeps no backlog') |
            Should -BeFalse -Because 'the queue exists now, and Charted Next reads it'
    }

    It 'names the three kinds of queued work it surfaces' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey Charted Next bucket' `
            -Phrase ('Real queued work read from `data\backlog.md`: an item not yet dispatched, ' +
                     'an item whose dependencies have not cleared, and an item held for ' +
                     'something other than the user')
    }

    It 'keeps an un-dispatched brief and its queued item in exactly one bucket' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey Charted Next bucket' `
            -Phrase 'the two never both render for the same unit of work'
    }

    It 'still surfaces diagnostics there, and still keeps the empty state' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey Charted Next bucket' `
            -Phrase 'Any `$snap.diagnostics` entry, as an action-free integrity warning'
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey Charted Next bucket' `
            -Phrase ('When the queue really is empty and there is nothing else to warn about, ' +
                     'render "Nothing is queued." rather than dropping the section.')
    }

    It 'reads the queue with its own reader and never hand-scans the file' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey gather step' `
            -Phrase 'The snapshot covers the fleet; it does not cover the queue.'
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey gather step' `
            -Phrase ('`tasks-axi` is `data\backlog.md`''s own reader, and hand-scanning that file ' +
                     'instead is exactly what the rule does forbid')
    }

    It 'stays read-only against the queue' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey read-only section' `
            -Phrase ('**Reading the backlog is a read.** Never add, start, hold, unhold, update ' +
                     'or close a backlog item from this skill')
    }

    It 'treats an unreadable queue as a diagnostic rather than an empty one' {
        Assert-Phrase -Text $script:SurveyQueue -Where 'the survey gather step' `
            -Phrase ('say the queue could not be read and do not render Charted Next as though ' +
                     'it were empty')
    }
}

Describe 'chronicle keeps the description that is its only trigger' {
    # Nothing runs chronicle. There is no timer and no scheduled pass, and the one Stop hook only
    # asks the Hand for it. The skill fires because the Hand reads this description in the skill
    # listing every turn and recognises the situation in it. Delete the situation from the
    # description and the skill still loads on /chronicle and otherwise never runs again, silently. That is why the trigger clause is pinned verbatim
    # rather than checked for a keyword.
    BeforeAll {
        $script:ChronicleFm   = Get-Frontmatter $script:ChronicleMd
        $script:ChronicleText = Get-DocText $script:ChronicleMd
    }

    It 'has frontmatter that parses, with a name and a non-empty description' {
        $script:ChronicleFm['name']        | Should -Be 'chronicle'
        $script:ChronicleFm['version']     | Should -Be '1.0.0'
        $script:ChronicleFm['description'] | Should -Not -BeNullOrEmpty
        $script:ChronicleFm['description'].Length | Should -BeGreaterThan 40
    }

    It 'is invocable by the user as a command' {
        $script:ChronicleFm['user-invocable'] | Should -Be 'true'
        $script:ChronicleFm['description'].Contains('when the user invokes /chronicle') |
            Should -BeTrue -Because 'the command form must stay in the description'
    }

    It 'keeps the self-trigger clause that makes it fire without anything calling it' {
        $script:ChronicleFm['description'].Contains(
            'before a session reset or context compaction, or periodically to keep operational memory current') |
            Should -BeTrue -Because 'that clause is the entire mechanism by which chronicle ever runs'
    }

    It 'CLAUDE.md declares the same trigger inline, and says nothing runs it' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'the CLAUDE.md Skills section' `
            -Phrase ('Invoke `chronicle` when the user invokes `/chronicle`, before a session reset or ' +
                     'context compaction, or periodically to keep operational memory current.')
        Assert-Phrase -Text $text -Where 'the CLAUDE.md Skills section' `
            -Phrase 'Nothing runs it on your behalf either, but a `Stop` hook, on by default, asks for it'
    }
}

Describe 'chronicle curates memory rather than accumulating it' {
    BeforeAll { $script:ChronicleText = Get-DocText $script:ChronicleMd }

    It 'treats an absent memory file as meaningful rather than as an error' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase ('Both are created lazily and are absent until there is something to store. ' +
                     'Absence is meaningful, not an error, and it is never an invitation to ' +
                     'manufacture content or write a placeholder.')
    }

    It 'counts its own marker bytes against the budget' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase ('marker bytes are counted content: they are measured against the ' +
                     'startup-memory budget exactly like prose')
    }

    It 'names both tier clocks and exempts pinned from them' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle tier table' `
            -Phrase 'An entry whose age is 30 days or more since its last-reinforced date is stale'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle tier table' `
            -Phrase 'An entry whose age is 7 days or more since its last-reinforced date is stale'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle tier table' `
            -Phrase 'no clock is ever read for it'
    }

    It 'requires evidence from this session before an entry is reinforced' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle step 4' `
            -Phrase ('Reinforcement requires independent evidence from this session that you can ' +
                     'name in the receipt. Plausibility, importance, prior knowledge and the ' +
                     "entry's own text are not evidence")
    }

    It 'retires stale material to a cold archive instead of deleting it' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle cold tier' -Phrase 'Stale never means deleted.'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle cold tier' `
            -Phrase ('Pruning an entry from a memory file always means moving it to ' +
                     '`$env:KINGSHAND_HOME\data\memory-archive.md`')
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase 'A stale unique fact is never deleted, only archived.'
    }

    It 'reads before it writes, and rewrites rather than appending forever' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle step 2' `
            -Phrase ('Read-before-write is not optional: a rewrite decided without the current ' +
                     'text is an append in disguise.')
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase 'Rewrite and prune rather than appending forever.'
    }

    It 'leaves the routing table to CLAUDE.md rather than restating it' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase "Route each finding using ``CLAUDE.md``'s Knowledge routing section."
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase 'That section owns the mapping; this skill owns the pass. Do not restate the routing rules here.'
    }

    It 'never writes a project itself, and never ends a pass over budget' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase ('It never touches a project, and hard rule 1 is not suspended for a ' +
                     'curation pass.')
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle step 8' `
            -Phrase ('Never end a pass over budget as an accepted exception, and never describe ' +
                     'the session as reset-safe while the total is over budget or an exception is ' +
                     'unresolved.')
    }

    It 'refuses to make a skill the destination for a finding' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle scope exclusion' `
            -Phrase ('The chronicle pass itself must never create or edit a skill as a destination for ' +
                     'a finding.')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle scope exclusion' `
            -Phrase '`statute`'
    }

    It 'measures the budget through the module rather than by eye' {
        $fences = @(Get-CodeFence $script:ChronicleMd | Where-Object { $_.Contains('Get-MemoryReport') })
        $fences.Count | Should -Be 1 -Because 'the measurement is stated once, as runnable text'
        $fences[0].Contains('Import-Module .\bin\Memory.psm1') |
            Should -BeTrue -Because 'the estimate has one owner, and it is the module'
        $fences[0].Contains('Set-Location $env:KINGSHAND_HOME') |
            Should -BeTrue -Because 'the module path is resolved from kingshand, not from a worktree'
    }
}

Describe 'the Stop hook asks for chronicle before the context compacts' {
    # The hook can only ask; the Hand is what runs the pass. So the ask is answered by a rule in the
    # always-loaded file, and the off switch is the King's alone. ChronicleGuard.Tests.ps1 tests the
    # hook's behaviour through the script; these pin the rule the Hand obeys when it fires.
    BeforeAll {
        $script:GuardSkills = Get-HandSection 'Skills'
    }

    It 'CLAUDE.md tells the Hand to run chronicle when the hook asks, then carry on' {
        Assert-Phrase -Text $script:GuardSkills -Where 'CLAUDE.md Skills' `
            -Phrase ('**when a turn end is blocked with a request to run `chronicle`, run it, then ' +
                     'carry on**')
        Assert-Phrase -Text $script:GuardSkills -Where 'CLAUDE.md Skills' `
            -Phrase 'once per crossing of a context token line set below where this machine compacts'
    }

    It 'CLAUDE.md keeps the off switch on the King''s word' {
        Assert-Phrase -Text $script:GuardSkills -Where 'CLAUDE.md Skills' `
            -Phrase ('**Turn it off only on the King''s word**, with `enabled: false` in ' +
                     '`state\chronicle-guard.json`')
    }

    It 'chronicle runs its complete pass when the hook asks for one' {
        Assert-Phrase -Text (Get-DocText $script:ChronicleMd) -Where 'the chronicle skill' `
            -Phrase 'That includes a pass the `Stop` hook asked for when the context crossed its line'
    }

    It 'the guard script is listed in the Tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\Invoke-ChronicleGuard.ps1` |'
    }
}

Describe 'a correction is written the moment it happens, into an inbox chronicle drains' {
    # Two halves of one mechanism, and neither works alone. Nothing made a learning get written when
    # it was learned - chronicle then ran only when the King asked for it, which is the "if someone
    # remembers" they rejected - and the offload sweep had no destination the Hand could write, so a
    # sweep that ran could never actually offload anything. The obligation is prose in an
    # always-loaded file and the drain is prose in a skill, so the text IS the mechanism here.
    BeforeAll {
        $script:CorrectionOwned    = Get-HandSection 'What you own'
        $script:CorrectionRule     = Get-HandSection 'When the King corrects you'
        $script:ChronicleText      = Get-DocText $script:ChronicleMd
    }

    It 'CLAUDE.md obliges the write in the same turn as the correction' {
        Assert-Phrase -Text $script:CorrectionRule -Where 'CLAUDE.md When the King corrects you' `
            -Phrase ('**When the King corrects something you got wrong, append one entry to ' +
                     '`data\corrections.md` in that same turn**')
        Assert-Phrase -Text $script:CorrectionRule -Where 'CLAUDE.md When the King corrects you' `
            -Phrase 'the date, what you did, what they said, and the rule that follows from it'
    }

    It 'CLAUDE.md defines it as an inbox rather than a third memory file' {
        Assert-Phrase -Text $script:CorrectionRule -Where 'CLAUDE.md When the King corrects you' `
            -Phrase ('an append-only inbox, created on its first entry, never loaded at session ' +
                     'start and never budgeted, and the next `chronicle` pass drains each entry to ' +
                     'its owner')
        Assert-Phrase -Text $script:CorrectionRule -Where 'CLAUDE.md When the King corrects you' `
            -Phrase ('curating it now is the cost that stops the write happening at all, and ' +
                     'leaving it for whenever somebody remembers to chronicle is how the ' +
                     'correction is lost')
    }

    It 'CLAUDE.md names the inbox among what the Hand owns' {
        Assert-Phrase -Text $script:CorrectionOwned -Where 'CLAUDE.md What you own' `
            -Phrase ('`data\corrections.md` - the correction inbox, appended to the moment the King ' +
                     'corrects you and drained by the next `chronicle` pass. An inbox, not a third ' +
                     'memory file')
    }

    It 'chronicle drains that inbox on every invocation' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase '**It is an inbox and not a third memory file:**'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase '**Every invocation drains it, before the knowledge sweep below**'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('Route each entry to its most specific owner**, using `CLAUDE.md`''s Knowledge ' +
                     'routing section, which owns that mapping')
    }

    # Pinned before step 2's read, not merely before the sweep. A drain landing between steps 7 and 8
    # arrives with archival, consolidation, offload and eviction already spent, so the pass ends over
    # budget and step 8 opens a decision the reduction rungs could have absorbed. And a drain between
    # step 2 and step 3 is the other end of the same problem: step 3 plans "before editing" against a
    # read the drain's own writes have already made stale.
    It 'the drain runs before the mandatory read, not after the reduction rungs' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('**Every invocation drains it, before the knowledge sweep below** and before ' +
                     'step 2 reads the memory files')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('step 3 plans before editing, and it plans against text that already holds ' +
                     'every routed correction rather than against a read the drain has since made ' +
                     'stale')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('A drain that lands after step 7 has spent archival, consolidation, offload ' +
                     'and eviction pushes the total over budget with every reduction rung already ' +
                     'gone')
    }

    # Both the step that must act on it and the step that consumes its output name the same order, so
    # a reader working top-down drains at the right moment rather than learning about it afterwards.
    It 'steps 2 and 3 agree on when the drain runs' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle mandatory read' `
            -Phrase ('**Drain the correction inbox before this read**, under Draining the ' +
                     'correction inbox below, so what you read here is already the text every ' +
                     'routed correction has landed in')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle retention plan' `
            -Phrase ('**The drained correction inbox is an input to this plan**, and the drain has ' +
                     'already run under step 2')
    }

    # CLAUDE.md indexes a durable data\ file as it is written, and the correction obligation is the
    # one deliberate deferral - an obligation that also has to index is the one skipped mid-turn. So
    # the deferral has to name the pass that pays the debt, or the inbox stays drift until some later
    # session happens to chronicle.
    It 'the drain itself indexes the inbox, and says why the write defers it' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('in the knowledge sweep''s index step below alongside the memory files this ' +
                     'pass touched')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('a mid-turn correction write that also has to index is the cost that stops ' +
                     'the write happening at all')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle index step' `
            -Phrase ('`learnings.md`, `memory-archive.md` and the drained `corrections.md` are ' +
                     'durable files under `data\` like any other')
    }

    # The archive schema is source file, tier and last-reinforced date, and an inbox entry has none
    # of the three. With no shape of its own the drain either invents a tier nothing ever measured
    # or writes a malformed archive line.
    It 'a drained correction archives under its own provenance shape' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle cold tier' `
            -Phrase ('**A correction drained from the inbox keeps its own provenance shape**, ' +
                     'because it has no source memory file, no tier and no last-reinforced date to ' +
                     'record: source `corrections.md`, the date recorded in the entry itself, and ' +
                     'what superseded it')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('`data\memory-archive.md` for an entry a later correction already superseded, ' +
                     'under the drained-correction provenance shape the cold tier section above owns')
        $shape = @(Get-CodeFence $script:ChronicleMd |
            Where-Object { $_.Contains('(from corrections.md, recorded:') })
        $shape.Count | Should -Be 1 -Because 'the drained shape is shown where the archive shape lives'
        $shape[0].Contains('[archived: superseded by the 2026-08-27 correction]') |
            Should -BeTrue -Because 'the reason still names what superseded the entry'
    }

    It 'the drain curates rather than appending, and empties only once the routing is written' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase '**Draining is inspect-then-update, never an append.**'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('**Empty the inbox only once the routing is actually written.** An entry ' +
                     'leaves the file after its destination holds it, or after its work item exists')
    }

    It 'an entry belonging to a project becomes a work item rather than a write' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ("**An entry whose destination is a project's memory file cannot be written by " +
                     'the Hand**, so it becomes a work item instead')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase 'Hard rule 1 is not suspended here'
    }

    # The routing section this step defers to has five owners and the enumeration listed four. The
    # missing one is the likeliest correction there is - the King correcting a standing behaviour of
    # kingshand's own - and with no route for it the entry gets forced into learnings.md, where a
    # curated line quietly competes with the tracked contract that actually governs.
    It 'a correction about kingshand''s own rules routes to statute, as a work item' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('kingshand''s own tracked material under `statute` for a rule about how ' +
                     'kingshand itself behaves')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('**A correction about kingshand''s own rules is not filed into `learnings.md` ' +
                     'for want of a route**')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('**A rule about kingshand itself is the same case** - tracked material under ' +
                     '`statute` is a deliberate scoped change with its own test obligation, and ' +
                     'this pass never makes one - so it becomes a work item too')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase 'intending to file a work item is not the same as having filed it'
    }

    # Add-IndexEntry does no existence check on its target, so both ends of the inbox's life can
    # produce a line for a file that is not there: deleting the drained file, and indexing an inbox
    # kingshand was never corrected into having. Either way the digest prints STALE on every session
    # until somebody runs Remove-IndexEntry -Missing, which is what stops a drift count being read.
    It 'the inbox is indexed only when it is actually on disk' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('The drained inbox itself stays on disk, emptied of entries rather than ' +
                     'deleted, so the index line this pass writes for it never becomes stale drift')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('**this pass is what lists it - but only when the drain found an inbox and it ' +
                     'is still on disk afterwards**')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle drain step' `
            -Phrase ('An inbox that never existed is indexed by nothing: `Add-IndexEntry` checks no ' +
                     'target, so a line for a file that is not there is the stale drift the digest ' +
                     'counts')
    }

    # The unconditional call in the index fence was the live hazard: a routine pass on a kingshand
    # that has never been corrected would index a file that does not exist. The guard has to be in
    # the runnable text, not only in the prose, so this parses the fence and checks the call sits
    # inside a Test-Path branch.
    It 'the index fence guards the inbox call behind an existence check' {
        $fences = @(Get-CodeFence $script:ChronicleMd |
            Where-Object { $_.Contains('Add-IndexEntry -Path "data\corrections.md"') })
        $fences.Count | Should -Be 1 -Because 'the inbox is indexed in one stated place'

        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput(
            $fences[0], [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0 -Because 'a fence framed as runnable text has to parse'

        $guarded = @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.IfStatementAst] -and
            $args[0].Clauses[0].Item1.Extent.Text -match 'Test-Path' -and
            $args[0].Clauses[0].Item1.Extent.Text -match 'corrections\.md'
        }, $true))
        $guarded.Count | Should -Be 1 -Because 'the inbox call needs its own existence check'

        $inside = @($guarded[0].Clauses[0].Item2.FindAll({
            $args[0] -is [System.Management.Automation.Language.CommandAst] -and
            $args[0].GetCommandName() -eq 'Add-IndexEntry'
        }, $true))
        $inside.Count | Should -Be 1 -Because 'the guarded branch is where the inbox is listed'
        $inside[0].Extent.Text | Should -Match 'corrections\.md' `
            -Because 'the guard has to cover the inbox call, not one of the memory files'

        $unguarded = @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.CommandAst] -and
            $args[0].GetCommandName() -eq 'Add-IndexEntry' -and
            $args[0].Extent.Text -match 'corrections\.md'
        }, $true))
        $unguarded.Count | Should -Be 1 `
            -Because 'a second unconditional inbox call anywhere in the fence reopens the drift'
    }

    It 'the offload sweep has a destination the Hand can actually write' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('into a topic file of its own, `$env:KINGSHAND_HOME\data\<topic>.md`, indexed ' +
                     'on write in the same pass that offloads to it so the index points at it')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase '**This is the destination that is live at the moment it is proposed**'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ("it sits inside the Hand's own write boundary, so it needs no worker and no " +
                     '`statute` change')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase 'a sweep with only those two can never actually offload anything'
    }

    It 'the topic file is indexed through the module, as runnable text' {
        $fences = @(Get-CodeFence $script:ChronicleMd | Where-Object { $_.Contains('data\<topic>.md') })
        $fences.Count | Should -Be 1 -Because 'the offload destination is indexed in one stated place'
        $fences[0].Contains('Import-Module $env:KINGSHAND_HOME\bin\Index.psm1 -Force') |
            Should -BeTrue -Because 'the module is the one place that knows the index format'
        $fences[0].Contains('Add-IndexEntry -Path "data\<topic>.md"') |
            Should -BeTrue -Because 'an offloaded detail file no index lists cannot be found again'
    }

    # Write-DataFile is an unconditional Set-Content, so an unconstrained topic name silently
    # overwrites whatever already sits at that path - backlog.md among the candidates a pass would
    # plausibly name - and the flow's "does the destination hold the entry" check runs after the
    # write and passes on the clobbered file. The name is the only thing standing in front of that.
    It 'the topic name must be free, and never one of kingshand''s own files' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**Test the path first, and what the check finds decides the branch: ' +
                     '`Write-DataFile` never runs against a path that exists.**')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase '`Write-DataFile` overwrites whatever sits at that path without reading it first'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**Kingshand''s own operational files are never a topic name** - `backlog.md`, ' +
                     '`king.md`, `learnings.md`, `corrections.md`, `memory-archive.md`, ' +
                     '`done-archive.md`, `projects.md` and `index.md`')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('and neither is `done-<project>.md` or `rules-<project>.md` for any registered ' +
                     'project, nor any other name already in use for something else under ' +
                     '`data\`')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('A family''s shared rules are not in the topic-name space at all: they live ' +
                     'at `data\families\<name>.md`, in their own directory rather than as a ' +
                     '`data\<topic>.md`, so no topic name can ever land on one.')
    }

    # The two per-project standing files are the King's word for that project, delivered to every
    # worker dispatched into it. A curation pass that treated one as a decaying entry would
    # eventually delete a standing instruction he set once and expected to hold for a year, and
    # would do it in a pass nobody was watching.
    It 'the per-project standing files are outside the budget and outside the sweep' {
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase ('**`data\rules-<project>.md`, `data\families\<name>.md` and ' +
                     '`data\done-<project>.md` are outside this budget and outside this sweep, and ' +
                     'this pass never edits, decays, archives, consolidates or offloads a line of ' +
                     'any of them.**')
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase 'they stand until he changes or removes them'
        Assert-Phrase -Text $script:ChronicleText -Where 'chronicle' `
            -Phrase 'None is measured against the startup budget, because none is loaded'
    }

    # Two rules for a taken path in one paragraph, in the wrong order, sent a second pass on the same
    # topic off to a fresh name - one topic split across two files with two index entries, which is
    # the opposite of accumulating detail where the reader already looks for it. So the precedence is
    # stated rather than implied: reuse for this topic's own file, a new name only for anything else.
    It 'reuse beats renaming when the path holds this topic''s own earlier file' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**The path is free**, meaning nothing is there at all - write it with ' +
                     '`Write-DataFile`, which writes and indexes in one call. A file that exists but ' +
                     'reads empty is not a free path')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**The path holds this same topic''s file from an earlier pass** - **reuse it ' +
                     'rather than renaming around it**: read it whole, rewrite it in place with the ' +
                     'new detail folded in, and index it with `Add-IndexEntry`')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('a fresh name for a topic that already has a file fragments one topic across ' +
                     'two files with two index entries')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**The path holds anything that is not this topic** - **write nothing and ' +
                     'index nothing**: pick another topic name and check that path in turn')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('Indexing here rewrites another file''s index line to describe this topic, so ' +
                     'the table of contents starts lying about a file nobody edited')
    }

    # Add-IndexEntry does no content check, so an index line written ahead of the file's own rewrite
    # claims detail that is not there yet - and the index is what a later session reads to decide
    # whether the file is worth opening at all.
    It 'the reuse case writes the file before the index line describes it' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**The write comes first and the index line last**: an index entry claiming ' +
                     'what the file now holds, written before the file holds it, points a later ' +
                     'session at content that is not there')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**Existence alone does not tell the second case from the third**, so read ' +
                     'what is already at the path and decide which of the two it is before writing ' +
                     'or indexing anything')
    }

    # The topic file is a live destination for a fact CLAUDE.md's map already routes to kingshand's
    # own memory, not a sixth owner in that map. Saying otherwise would put this skill in the
    # business of extending a mapping it also declares it does not duplicate.
    It 'the topic file is a move within one owner, not a new entry in the routing map' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('is the source of truth for where a fact belongs, and nothing here re-derives ' +
                     'or duplicates that mapping. Two of its owners bind this pass in particular, ' +
                     'and the third item below adds no owner at all - it is the form one of them takes')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('**Detail that is current and durable but needed only in a nameable context ' +
                     'stays kingshand''s own knowledge, and offloading changes only where it lives**')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload destinations' `
            -Phrase ('this is a move within one owner rather than a sixth entry in the mapping - ' +
                     'which is why nothing has to be added to `CLAUDE.md` for it')
    }

    # The fence is framed as the runnable text an agent copies, and it kept drifting from the prose in
    # ways no substring check could see. First it was three consecutive statements with a Test-Path
    # whose result nothing consumed. Then it branched, but on existence alone - so "a file that is not
    # this topic" fell into the reuse branch and reached Add-IndexEntry, rewriting an unrelated file's
    # index line to describe this topic, silently. And that branch indexed without writing, so the
    # index claimed detail the file did not hold. So the fence is parsed and each of the three prose
    # cases asserted as reachability: what runs, what cannot run, and in which order.
    It 'the fence carries the three exclusive cases the prose states' {
        $fences = @(Get-CodeFence $script:ChronicleMd | Where-Object { $_.Contains('data\<topic>.md') })
        $fences.Count | Should -Be 1 -Because 'the offload destination is written in one stated place'

        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput(
            $fences[0], [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0 -Because 'a fence framed as runnable text has to parse'

        $dispatch = @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.IfStatementAst] -and
            $args[0].Clauses.Count -eq 2
        }, $true))
        $dispatch.Count | Should -Be 1 -Because 'three exclusive cases need one two-clause dispatch'

        $branch = $dispatch[0]
        $branch.ElseClause | Should -Not -BeNullOrEmpty -Because 'the third case is the else branch'

        $namesIn = {
            param($node)
            if (-not $node) { return @() }
            @($node.FindAll(
                { $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
                ForEach-Object { $_.GetCommandName() })
        }
        $writesIn = {
            param($node)
            if (-not $node) { return @() }
            @($node.FindAll({
                $args[0] -is [System.Management.Automation.Language.CommandAst] -and
                $args[0].GetCommandName() -in @('Set-Content', 'Write-DataFile', 'Out-File')
            }, $true))
        }
        $indexesIn = {
            param($node)
            if (-not $node) { return @() }
            @($node.FindAll({
                $args[0] -is [System.Management.Automation.Language.CommandAst] -and
                $args[0].GetCommandName() -eq 'Add-IndexEntry'
            }, $true))
        }

        # The file is read before the dispatch, because nothing else can tell case 2 from case 3.
        $read = @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.CommandAst] -and
            $args[0].GetCommandName() -eq 'Get-Content'
        }, $true))
        $read.Count | Should -BeGreaterThan 0 -Because 'the identity check needs the file read first'
        $read[0].Extent.StartOffset | Should -BeLessThan $branch.Extent.StartOffset `
            -Because 'a read after the branch cannot inform it'

        # Case 1, the free path: written and indexed in one call.
        $free = & $namesIn $branch.Clauses[0].Item2
        $free | Should -Contain 'Write-DataFile' `
            -Because 'the free path is the one case Write-DataFile may run in'

        # And "free" has to mean the path is absent, not that the file reads empty. Gating case 1 on
        # the content read let Get-Content -Raw on a zero-length file look identical to no file at
        # all, so Write-DataFile's unconditional Set-Content would overwrite a file that exists -
        # the precise call the sentence above the fence forbids.
        $assignments = @($ast.FindAll(
            { $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))
        $existence = @($assignments | Where-Object {
            $_.Right.Extent.Text -match 'Test-Path' -and $_.Right.Extent.Text -notmatch 'Get-Content' })
        $content = @($assignments | Where-Object { $_.Right.Extent.Text -match 'Get-Content' })
        $existence.Count | Should -Be 1 -Because 'one variable records whether the path exists'
        $content.Count | Should -Be 1 -Because 'one variable holds the read that decides identity'

        $freeCondition = $branch.Clauses[0].Item1.Extent.Text
        $freeCondition | Should -Match ([regex]::Escape($existence[0].Left.Extent.Text)) `
            -Because 'the free case is decided by the path being absent'
        $freeCondition | Should -Not -Match ([regex]::Escape($content[0].Left.Extent.Text)) `
            -Because 'an existing but empty file must not read as a free path'

        # Case 2, this topic's own file: gated on what the file is, and it writes before it indexes.
        $branch.Clauses[1].Item1.Extent.Text | Should -Not -Match 'Test-Path' `
            -Because 'existence cannot tell this topic''s file from an unrelated one'
        $reuseWrites  = & $writesIn $branch.Clauses[1].Item2
        $reuseIndexes = & $indexesIn $branch.Clauses[1].Item2
        $reuseWrites.Count | Should -BeGreaterThan 0 `
            -Because 'the reuse branch has to write the folded detail, never index alone'
        $reuseIndexes.Count | Should -BeGreaterThan 0 -Because 'a reused topic file is re-indexed'
        $reuseWrites[0].Extent.StartOffset | Should -BeLessThan $reuseIndexes[0].Extent.StartOffset `
            -Because 'an index line ahead of the write describes content the file does not hold'

        # Case 3, somebody else's file: nothing is written and nothing is indexed.
        @(& $namesIn $branch.ElseClause).Count | Should -Be 0 `
            -Because 'a file that is not this topic is left alone, its index line included'

        @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.CommandAst] -and
            $args[0].GetCommandName() -eq 'Write-DataFile'
        }, $true)).Count | Should -Be 1 `
            -Because 'a second unguarded Write-DataFile anywhere in the fence reopens the clobber'
    }

    # Two clauses survived from the rule this change replaced - "an already-existing owner" and "an
    # owner that already exists" - which between them forbade the one destination the change adds,
    # since case 1 of the fence creates the file. A pass reading them skips the offload rung entirely
    # and lands on eviction or a user decision, which is the outcome the change exists to remove.
    It 'liveness is what this pass can write, never that the file already exists' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload flow' `
            -Phrase ('Relocate it only to a destination that is live in this pass, then confirm ' +
                     'that destination holds the quoted entry before removing the memory entry.')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload flow' `
            -Phrase ('**What makes a destination live is that this pass can write it and confirm it ' +
                     'holds the entry before the memory line goes, never that the file already ' +
                     'exists** - a free `data\<topic>.md` path this pass creates qualifies')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle reduction rungs' `
            -Phrase ('relocate every eligible non-pinned conditional entry to a destination that ' +
                     'is live in this pass, but only after it actually holds it')
        $script:ChronicleText | Should -Not -Match 'already-existing owner' `
            -Because 'that phrasing forbids the one destination this pass can write'
        $script:ChronicleText | Should -Not -Match 'owner that already exists' `
            -Because 'liveness is about who writes it, not about the file pre-existing'
    }

    # The sweep's refusals are what keep an offload honest, and the new destination has to pass them
    # rather than be excused from them. Softening this back into "creation is fine" would let a pass
    # count a file it never wrote as budget relief.
    It 'the sweep still refuses a destination whose write belongs to somebody else' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload flow' `
            -Phrase ('A destination whose write belongs to somebody else - an undelivered project ' +
                     'change, a `statute` change, or any other future work - is not live and cannot ' +
                     'count as relief')
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload flow' `
            -Phrase ('Writing a `data\<topic>.md` in this pass is not future work and is no ' +
                     'exception to that rule')
    }

    It 'the ordered outcome and the eligibility filter are unchanged' {
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload sweep' `
            -Phrase '**Archive** - the time outcome, always evaluated first.'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload sweep' `
            -Phrase '**Offload** - the scope outcome, asked only of current durable entries'
        Assert-Phrase -Text $script:ChronicleText -Where 'the chronicle offload sweep' `
            -Phrase '**Fat enough to matter** - roughly 50 estimated tokens or more'
    }
}

Describe 'the ADO organization and project are configuration, and absence asks' {
    # These were two hardcoded names belonging to one employer. Any default at all is the wrong
    # shape here: a wrong organization does not fail loudly, it returns "work item not found" -
    # indistinguishable from a mistyped ticket - or, worse, a real work item from somewhere else.
    BeforeAll { $script:MusterIntake = Get-MusterStep 'Step 1 - Intake' }

    It 'reads them from a config file rather than carrying a built-in default' {
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase '**The ADO organization and project are configuration, never built in.**'
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase '`$env:KINGSHAND_HOME\config\ado.json`, which is absent by default'
    }

    It 'asks rather than guessing when the config is absent' {
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase ('**With no config file, ask the King for the organization and project. Do not ' +
                     'guess, and do not carry over a value from an earlier session.**')
    }

    It 'ships placeholders in the example, and no built-in default to fall back on' {
        # Deliberately not written as a list of the names that used to be here. A distributed repo
        # that spells out the exact strings it must never contain has not removed them.
        $text = Get-DocText $script:MusterMd
        Assert-Phrase -Text $text -Where 'the muster ADO config example' -Phrase '"organization": "your-ado-organization"'
        Assert-Phrase -Text $text -Where 'the muster ADO config example' -Phrase '"project": "Your ADO Project"'
        $text.Contains('Do not ask.') |
            Should -BeFalse -Because 'the form this replaced asserted a built-in default and forbade asking about it'
    }

    It 'records that the hold kind is the external tool''s spelling, not ours' {
        # The one place `captain` survives the rename. It is a validated enum in tasks-axi, so a
        # tidy-up that renamed it to `king` would make every hold fail VALIDATION_ERROR - and a
        # hold that fails is a decision recorded nowhere at all.
        Assert-Phrase -Text (Get-DocText $script:HoldMd) -Where 'decree' `
            -Phrase '**`captain` here is `tasks-axi`''s spelling, not ours, and it is not free text.**'
        Assert-Phrase -Text (Get-DocText $script:HoldMd) -Where 'decree' `
            -Phrase 'Do not "correct" it to `king`'
    }

    It 'keeps the config directory out of version control' {
        $ignore = Get-Content -Path (Join-Path $script:Root '.gitignore') -Raw
        $ignore.Contains('/config/') |
            Should -BeTrue -Because 'the answer to that question is one machine''s, and stays on it'
    }
}

Describe 'Azure DevOps is optional and muster degrades to adhoc without it' {
    # The `ado-local-mcp` tools were reached for unconditionally, and nothing anywhere said they
    # were optional or installed them. That server needs an Azure DevOps organization and a token,
    # which most users do not have, so the very first "work ticket 1234" hit an undeclared
    # dependency with no stated fallback - the shape that either fails or hangs.
    BeforeAll { $script:MusterIntake = Get-MusterStep 'Step 1 - Intake' }

    It 'says plainly that the MCP server is not a prerequisite and nothing installs it' {
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase ('Azure DevOps is an optional integration: the `ado-local-mcp` server is not a ' +
                     'kingshand prerequisite, `install.ps1` does not install it')
    }

    It 'falls back to adhoc rather than failing or retrying when the tools are absent' {
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase ('**If those tools do not come back, say so plainly and carry on as adhoc. Never ' +
                     'fail here, and never retry in a loop.**')
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase ('ask them to paste the ticket text or describe the work in their own words, ' +
                     'and treat what they give you as adhoc')
        Assert-Phrase -Text $script:MusterIntake -Where 'muster Step 1' `
            -Phrase 'Do not stop the dispatch, do not tell them to install anything'
    }

    It 'the setup skill tells the user Azure DevOps needs nothing unless they use it' {
        Assert-Phrase -Text (Get-DocText $script:SetupMd) -Where 'the setup skill' `
            -Phrase ('**Azure DevOps integration is optional and needs nothing unless they work ADO ' +
                     'tickets**')
    }

    It 'the README says the same, and names adhoc as the ordinary path' {
        $readme = Get-DocText (Join-Path $script:Root 'README.md')
        Assert-Phrase -Text $readme -Where 'the README requirements' `
            -Phrase '**Azure DevOps, only if you work ADO tickets.**'
        Assert-Phrase -Text $readme -Where 'the README requirements' `
            -Phrase 'handles it as adhoc - which is the ordinary path and works exactly as well'
    }
}

Describe 'annex refuses a push-capable posture on a machine with no gh' {
    # `gh` was demoted from a prerequisite failure to a note, because a user whose work always
    # stops at a finished local branch never calls it - the same reasoning that already makes the
    # review gate optional. That demotion opens a gap: a `direct-PR` project registered on a
    # machine with no gh looks importable and dies at its first dispatch. This is where it closes,
    # and it is the assertion that stops the refusal being quietly softened back into a warning.
    BeforeAll { $script:ImportPreflight = Get-DocText $script:ImportMd }

    It 'names the check and treats an empty result as a refusal' {
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase ('The fourth is `gh`. A push-capable mode - `direct-PR`, `no-mistakes`, ' +
                     '`no-mistakes-prod-only` - ends at a pull request, and nothing here opens one ' +
                     'without the GitHub CLI')
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase ('**Nothing back is a refusal, on exactly the terms above: report the condition ' +
                     'and stop.**')
    }

    It 'names the exact install command and offers local-only instead' {
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase 'winget install --id GitHub.cli`, then `gh auth login`'
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase 'offer `local-only` instead, which needs no forge at all'
    }

    It 'the refusal is still counted among the preflight refusals rather than left loose' {
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase '`Test-ProjectImportable` owns three of the six refusals'
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase 'The fifth is uniqueness.'
    }

    # The count is what a Hand plans Step 4 around. Add-ProjectEntry throws on a non-slug name as
    # well as on a duplicate, and uniqueness is counted here precisely because it is enforced by
    # that same call - so leaving the name shape out understated what Step 4 refuses.
    It 'counts the name-shape refusal Add-ProjectEntry makes alongside uniqueness' {
        Assert-Phrase -Text $script:ImportPreflight -Where 'annex Step 3' `
            -Phrase ('The sixth is the name''s shape, from Step 1: a name the index cannot turn ' +
                     'into a file name is refused by that same `Add-ProjectEntry` call')
    }
}

Describe 'the King''s stated instructions are read and never rewritten' {
    # Two files that both hold preferences, one curated and one not, is a distinction that erodes
    # the moment nobody restates it. If `instructions.md` is ever treated as a memory file, a chronicle
    # pass will decay and archive a preference the King stated out loud - silently, and with the
    # receipt reading like an ordinary prune. Both owners have to say it, which is why it is
    # asserted at both.

    It 'CLAUDE.md declares the file off-limits to the Hand''s own writes' {
        $s = Get-HandSection 'What you own'
        Assert-Phrase -Text $s -Where 'CLAUDE.md What you own' `
            -Phrase '**`instructions.md` at the repo root is not yours.**'
        Assert-Phrase -Text $s -Where 'CLAUDE.md What you own' `
            -Phrase '**Read it and never edit it**'
    }

    It 'CLAUDE.md names what conflating it with the memory file would cost' {
        Assert-Phrase -Text (Get-HandSection 'What you own') -Where 'CLAUDE.md What you own' `
            -Phrase ('`king.md` is what you inferred and `chronicle` prunes it against a budget, while ' +
                     '`instructions.md` is what the King stated and nothing may rewrite it. ' +
                     'Conflating the two would let a curation pass silently delete a preference ' +
                     'the King actually stated.')
    }

    It 'CLAUDE.md routes nothing into it' {
        Assert-Phrase -Text (Get-HandSection 'Knowledge routing') -Where 'CLAUDE.md Knowledge routing' `
            -Phrase 'Nothing at all is routed into `instructions.md`.'
    }

    It 'chronicle disclaims it as a destination and as a curation target' {
        $text = Get-DocText $script:ChronicleMd
        Assert-Phrase -Text $text -Where 'chronicle' `
            -Phrase ('**`$env:KINGSHAND_HOME\instructions.md` is not a memory file and this pass ' +
                     'never touches it.**')
        Assert-Phrase -Text $text -Where 'chronicle' `
            -Phrase ('no curation decision may edit, reformat, summarise, fold, prune or archive a ' +
                     'line of it')
    }

    It 'the digest reads it, and says so as a parameter it owns' {
        $digest = Get-Content -Path (Join-Path $script:Root 'bin\Get-SessionStart.ps1') -Raw
        $digest.Contains('.PARAMETER InstructionsPath') |
            Should -BeTrue -Because 'the path is a parameter, so a test can point it at a fixture'
        $root = Join-Path $TestDrive 'instructions-absent'
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'data') | Out-Null
        $out = & (Join-Path $script:Root 'bin\Get-SessionStart.ps1') -DataPath (Join-Path $root 'data') `
                   -StatePath (Join-Path $root 'state\crew.json') -RegistryPath (Join-Path $root 'data\projects.md') `
                   -BudgetPath (Join-Path $root 'budget') -InstructionsPath (Join-Path $root 'instructions.md') `
                   -VersionPath (Join-Path $root 'VERSION') -QueueRoot $root `
                   -LavishStatePath (Join-Path $root 'lavish.json') -PrereqScript (Join-Path $root 'none.ps1')
        $out.Contains('ABSENT - the King has stated no standing instructions. Read it, never write it.') |
            Should -BeTrue -Because 'absence is a stated fact here, exactly as it is for a memory file'
    }

    It 'the budget module excludes it, and records why' {
        $memory = Get-Content -Path (Join-Path $script:Root 'bin\Memory.psm1') -Raw
        $memory.Contains("@('king.md', 'learnings.md')") |
            Should -BeTrue -Because 'the accounted set is exactly the two curated files'
        $memory.Contains('instructions.md') |
            Should -BeTrue -Because 'the exclusion is deliberate and the reason belongs beside it'
    }

    It 'the example template ships tracked while the real file is ignored' {
        Test-Path (Join-Path $script:Root 'instructions.example.md') |
            Should -BeTrue -Because 'the installer copies a tracked template into place'
        $ignore = Get-Content -Path (Join-Path $script:Root '.gitignore') -Raw
        $ignore.Contains('/instructions.md') |
            Should -BeTrue -Because 'a user publishing their own standing preferences is the failure this prevents'
    }

    # The two live defaults in the template reach every user who never edits it, so they are the
    # ones worth pinning. Everything else in that file is commented out and deliberately inert.
    # The default is deliberately neutral. It used to be "my King", which assumed something about
    # every person who installed this - and the tool has no way to know, so the only honest default
    # is one that does not guess. `setup` asks, and install.ps1 substitutes the answer, because the
    # permission layer denies the Hand any edit to instructions.md.
    It 'the template default form of address assumes nothing, and says how to change it' {
        $template = ConvertTo-NormalisedText (Get-Content -Path (Join-Path $script:Root 'instructions.example.md') -Raw)
        $template.Contains('**Address me as "your Highness".**') | Should -BeTrue
        $template.Contains('assumes nothing about you') |
            Should -BeTrue -Because 'the reason for the neutral default belongs beside it'
        $template.Contains('my Queen') |
            Should -BeTrue -Because 'the alternatives are offered rather than left to be discovered'
        $template.Contains('Once in a reply is enough') |
            Should -BeTrue -Because 'a form of address repeated every sentence stops being one'
        $template.Contains('Drop it entirely when the news is bad') |
            Should -BeTrue -Because 'a flourish on a failure report costs more than it gives'
    }

    It 'the template keeps a project''s own rules above kingshand''s' {
        $template = ConvertTo-NormalisedText (Get-Content -Path (Join-Path $script:Root 'instructions.example.md') -Raw)
        $template.Contains("**A repository's own rules beat these.**") | Should -BeTrue
    }
}

Describe 'CLAUDE.md routes durable knowledge to its most specific owner' {
    # The two memory files are new always-loaded state. Without a routing rule the Hand writes
    # a preference into a backlog note, a project fact into learnings.md, and a worker finding into
    # both - and every session after that pays for the duplicate.
    BeforeAll { $script:Routing = Get-HandSection 'Knowledge routing' }

    It 'CLAUDE.md carries exactly one Knowledge routing section, and no new hard rule' {
        { Get-HandSection 'Knowledge routing' } |
            Should -Not -Throw -Because 'routing is its own section, never a renumbered hard rule'
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 6' `
            -Phrase '6. **Escalate real decisions only.**'
    }

    It 'sends user preferences to king.md after inspect-then-update' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('How the user works and what they prefer belongs in `data\king.md`, after ' +
                     'inspect-then-update')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase 'rewrite that statement rather than adding a second one beside it'
    }

    # The scope test has to fire at the moment of writing, which is why it sits in the bullet
    # that sends a fact to king.md rather than anywhere a reader might not be looking then.
    It 'asks whether a fact holds across every project before it goes to king.md' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('**Before writing there, ask whether the fact is true of the King across ' +
                     'every project or only inside one.**')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('A fact true inside one project goes with that work - the backlog item, the ' +
                     'report, or that project''s own criteria or rules file.')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('A fact already written somewhere gets a cross-reference, never a second ' +
                     'copy, and a closed one-off decision is not memory at all')
    }

    It 'sends operational facts to learnings.md, dated and evidence-backed' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Operational facts and gotchas kingshand itself has hit belong in curated ' +
                     '`data\learnings.md`, each one dated and backed by evidence from the session ' +
                     'that produced it.')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase 'Rewrite and prune rather than appending forever.'
    }

    It 'keeps task notes on the backlog item and findings in the report' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Task-scoped notes belong with the backlog item, and investigation findings ' +
                     'belong in that worker''s `data\<id>\report.md`.')
    }

    It 'keeps the Hand out of a project''s own memory file' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ("Knowledge useful to every contributor to one project belongs in that " +
                     "project's own memory file, written by a worker through its delivery path, " +
                     'never by you.')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase 'Hard rule 1 is not relaxed for a memory file.'
    }

    It 'sends knowledge about kingshand itself to its tracked material' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Knowledge general to kingshand itself belongs in its tracked material - ' +
                     '`statute` owns which file, and the test that has to come with it.')
    }

    It 'states that an absent memory file is meaningful, not an error' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Both memory files are created lazily and stay absent until there is ' +
                     'something to store.')
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase 'Absence is meaningful, not an error**, and never a reason to write a placeholder.'
    }

    It 'points at the owners of the pass and of the measurement' {
        Assert-Phrase -Text $script:Routing -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('`chronicle` owns the curation pass, the tiers and the budget; `bin\Memory.psm1` ' +
                     'measures what the two files cost.')
    }

    It 'lists both memory files among what the Hand owns' {
        $text = Get-DocText $script:HandMd
        Assert-Phrase -Text $text -Where 'CLAUDE.md What you own' `
            -Phrase ('`data\king.md` - what you have observed about how the King works and what ' +
                     'they prefer.')
        Assert-Phrase -Text $text -Where 'CLAUDE.md What you own' `
            -Phrase ('`data\learnings.md` - kingshand''s own operational facts and gotchas, dated ' +
                     'and evidence-backed.')
    }
}

Describe 'the session-start digest is read once and not read again' {
    # The digest costs a fixed budget at session open, and every one of its sources re-read
    # afterwards is that budget spent twice. The read-once sentence is the entire reason the digest
    # is worth printing, so it is pinned verbatim rather than checked for a keyword; without it the
    # section degrades into an expensive preamble to the same reads it just did.
    BeforeAll { $script:SessionStart = Get-HandSection 'Session start' }

    It 'CLAUDE.md carries exactly one Session start section, and no new hard rule' {
        { Get-HandSection 'Session start' } |
            Should -Not -Throw -Because 'session start is its own section, never a renumbered hard rule'
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 1' `
            -Phrase '1. **You never do a project''s work yourself - a worker does.**'
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 6' `
            -Phrase '6. **Escalate real decisions only.**'
    }

    It 'names the hook and the script behind it' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('A `SessionStart` hook runs `bin\Get-SessionStart.ps1` and injects its digest ' +
                     'as this session''s first input.')
    }

    # A first launch shows a completely blank screen. The digest is injected as context, never
    # printed, and Claude Code emits nothing until the user types - so the one thing a new user sees
    # after installing is silence, which reads as a broken install. It was reported as exactly that.
    # The digest itself was verified reaching the model at the same time, so the fix is the Hand
    # opening with orientation rather than anything in the hook.
    It 'requires the Hand to open a session with orientation, because the digest is invisible' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('**The digest is invisible to the King.**')
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('**Open your first reply of a session with one or two lines of orientation ' +
                     'drawn from the digest**')
    }

    It 'states the read-once rule and forbids re-reading what the digest printed' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('**Read the digest once and trust it as this turn''s startup input. Do not ' +
                     'separately re-read the registry, the queue, the fleet or the context files ' +
                     'it just printed.**')
    }

    It 'keeps the two exceptions narrow and names both' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('The exceptions are narrow: a source the digest reported absent or corrupt, ' +
                     'one it only named or counted, and a targeted piece of work that must inspect a ' +
                     'file before writing to it.')
    }

    It 'leaves liveness to the live process inventory rather than the digest' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase 'The digest is orientation and durable record, not a live feed.'
        # The source of liveness moved from `claude agents --json` to herdr; the principle that
        # it is never the Hand's to assume did not.
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase '**Liveness still comes from herdr**'
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('a worker''s current state is read when it matters rather than assumed from ' +
                     'a line printed at session open')
    }

    It 'reads absence as a state rather than an error' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase 'Absence in the digest is a state, never an error.'
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('`ABSENT` against `king.md` or `learnings.md` means nothing has been ' +
                     'recorded there yet, which is not the same as a file that exists and holds ' +
                     'nothing, and neither is a reason to write a placeholder.')
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('An empty registry means nothing can be dispatched until `/annex` ' +
                     'runs.')
    }

    It 'routes a budget overrun to chronicle without treating it as a gate' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('A `STARTUP_MEMORY_BUDGET:` line means the two memory files have outgrown ' +
                     'their budget - invoke `chronicle` to curate them back down, and read them anyway, ' +
                     'because the budget is a signal and not a gate.')
    }

    It 'keeps the digest and survey separate, with neither calling the other' {
        Assert-Phrase -Text $script:SessionStart -Where 'CLAUDE.md session start' `
            -Phrase ('The digest is not `survey` and neither runs the other. This is mechanical ' +
                     'startup input nobody asked for; `survey` is a curated answer to "what ' +
                     'needs me" that only the user ever asks for.')
    }

    It 'keeps survey'' own rule that nothing runs it on the Hand''s behalf' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Skills section' `
            -Phrase 'Nothing runs it on your behalf.'
    }

    It 'lists the digest script in the Tooling table' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\Get-SessionStart.ps1` | the once-per-session digest behind the ' +
                     '`SessionStart` hook')
    }
}

Describe 'every durable file is indexed, and the brief names the ones its task touches' {
    # A settled brand spec sat in data\ naming itself the input to the website brief, and the site
    # shipped without its logo, favicon, tagline or palette. Nothing was lost and nothing was
    # overruled - the file was never read, because no brief named it.
    #
    # The first fix drafted was a "settled decision" category with its own home. It was rejected:
    # classifying a file as important at write time is a guess about work nobody has scoped yet, and
    # a wrong guess is silent, which is the same failure in a different hat. What shipped is an
    # index - everything is listed, nothing is judged, and the gap is counted. These pin the four
    # sentences that carry that, because a future editor tidying the routing section back into a
    # category is exactly how this returns.
    BeforeAll {
        $script:IndexRouting = Get-HandSection 'Knowledge routing'
        $script:IndexOwned   = Get-HandSection 'What you own'
        $script:IndexStart   = Get-HandSection 'Session start'
        $script:MusterText   = Get-DocText $script:MusterMd
    }

    It 'CLAUDE.md owns the index beside the other durable state' {
        Assert-Phrase -Text $script:IndexOwned -Where 'CLAUDE.md What you own' `
            -Phrase ('`data\index\<project>.md`, and `data\index.md` for kingshand''s own ' +
                     'operational files - one line per durable file so a later session can find it.')
        Assert-Phrase -Text $script:IndexOwned -Where 'CLAUDE.md What you own' `
            -Phrase ('Written through `bin\Index.psm1` as the file itself is written, never as a ' +
                     'separate act of remembering.')
    }

    # The index-on-write rule is stated as absolute, and the correction obligation breaks it on
    # purpose. With the reason living only in the chronicle skill - which an ordinary turn never loads
    # - the Hand follows the rule it can see, pays the mid-turn cost the design exists to avoid, and
    # the deferral never happens. So the exception is declared next to the rule it excepts.
    It 'the one index-on-write exception is declared where the rule is' {
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('**`data\corrections.md` is the one exception, and it is deliberate:** it is ' +
                     'appended mid-turn and not indexed in that turn, because a write that also has ' +
                     'to index is the write that does not happen, and the `chronicle` drain lists it.')
    }

    # The session-start line told the reader to index every unindexed file as they touched it, which
    # is the exact mid-turn cost the exception above exists to defer. Both lines are always loaded, so
    # the unqualified one wins by being read first. The qualifier points at the owner rather than
    # restating it - a second copy of the reason is how the two drift apart again.
    It 'the session-start unindexed line defers to that exception rather than overriding it' {
        Assert-Phrase -Text $script:IndexStart -Where 'CLAUDE.md session start' `
            -Phrase ('index each as you touch it rather than in a sweep, except ' +
                     '`data\corrections.md`, which Knowledge routing exempts.')
    }

    It 'routing indexes everything at write time rather than judging what is worth listing' {
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase '**Every durable file written under `data\` is indexed as it is written**'
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Nothing is judged important enough to list at write time: that is a guess ' +
                     'about work nobody has scoped yet, and a wrong guess is silent')
    }

    It 'routing moves the judgement to read time and counts what nothing lists' {
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('The index is a table of contents, so the reader decides at read time which ' +
                     'files their own task touches, and a file no index lists is drift the ' +
                     'session-start digest counts.')
    }

    # An older backlog line said the accent was amber while the spec file said teal and recorded
    # amber as rejected. A worker handed both and told nothing picks wrong half the time.
    It 'routing says which source wins when two disagree' {
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('**Where two sources disagree the brief says which one wins**, and a settled ' +
                     'file beats an older backlog line, ticket text or report')
    }

    It 'the digest carries the index as counts, and absence still means absence' {
        Assert-Phrase -Text $script:IndexStart -Where 'CLAUDE.md session start' `
            -Phrase ('the data index as counts alone - how much it covers and how many files under ' +
                     '`data\` it has lost track of')
        Assert-Phrase -Text $script:IndexStart -Where 'CLAUDE.md session start' `
            -Phrase ('No `INDEX` section means there is nothing indexed and nothing to index yet, ' +
                     'while an `UNINDEXED:` count means durable files exist that no index lists')
    }

    It 'the module is listed in the Tooling table' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\Index.psm1` | the data index: write a file and index it in one call')
    }

    It 'muster reads the index before a brief is written' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**Read the index for this project before you write anything.**'
    }

    It 'muster names the files in the brief by absolute path, to be read in full' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('**name in the brief, by absolute path and with an instruction to read it in ' +
                     'full, every file this task plausibly touches**, and say which source wins ' +
                     'where two disagree')
    }

    It 'muster says why naming it is the only delivery there is' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('a worker sees exactly one thing, its brief, so "it is recorded" is not a ' +
                     'delivery mechanism')
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('A fully settled brand spec sat in `data\` naming itself the input to the ' +
                     'website brief while the site shipped without its logo, its favicon, its ' +
                     'tagline or its palette, because no brief ever named the file.')
    }

    It 'muster indexes the brief in the step that writes it, and the report in the step that reads it' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase 'Index the brief in the same step that writes it, so the two cannot come apart'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 6' `
            -Phrase '**index the report in the same breath**'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 6' `
            -Phrase 'a report no index lists is a finding the next brief will not find'
    }

    It 'both index calls are stated as runnable text, through the module' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Add-IndexEntry') })
        $fences.Count | Should -Be 2 -Because 'the brief and the report are each indexed where they are handled'
        @($fences | Where-Object { $_.Contains('brief.md') }).Count  | Should -Be 1
        @($fences | Where-Object { $_.Contains('report.md') }).Count | Should -Be 1
        foreach ($fence in $fences) {
            $fence.Contains('Import-Module $env:KINGSHAND_HOME\bin\Index.psm1 -Force') |
                Should -BeTrue -Because 'the module is the one place that knows the index format'
        }
    }

    # The requirement to name the files lived only in the instructions for filling the template in,
    # and the template itself asked for repo paths to change and nothing to read. A worker sees one
    # thing, its brief, so the slot has to be in the artefact - the same fix the landing gate needed
    # when "render the diff and poll lavish" was prose and lavish ran zero times in a full session.
    It 'the brief template carries the slot those paths go in' {
        $template = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains('## Goal') -and $_.Contains('## Done means') })
        $template.Count | Should -Be 1 -Because 'the brief template is one fence and the worker gets what it says'
        $template[0].Contains('## Read first') |
            Should -BeTrue -Because 'a requirement with no field in the template reaches no brief'
        $template[0].IndexOf('## Read first') |
            Should -BeLessThan $template[0].IndexOf('## Scope') -Because 'what to read comes before what to change'
        $template[0] | Should -Match 'Read it in full before you start'
        $template[0] | Should -Match 'disagree'
    }

    # Naming the path in the brief is half of it. A worker's only grants are its worktree and the
    # brief's own directory, so a settled file one level up is named but unreachable unless
    # dispatch carries it in - the original failure with one extra hop.
    It 'muster hands the originals to the dispatcher and names the copies in the brief' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**Name the copy, not the original.**'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('dispatch copies it to ' +
                     '`$env:KINGSHAND_HOME\data\<id>\read-first\<filename>`, keeping the file ' +
                     'name exactly')
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase '**`-ReadPath` takes the ORIGINALS of exactly the files that brief''s `Read first` section names, and nothing else.**'
    }

    # The paths reach dispatch as a list, never by being read back out of the brief. An earlier
    # version parsed that prose and it took six review rounds without reaching a last bug, two of
    # them refusing correct briefs over paths nobody had written. The prohibition has to be written
    # where the next round of the same idea would be, or it comes back: the finding that prompts it
    # is always true, and only this says the answer is not another parser.
    It 'muster forbids reading the Read first paths back out of the brief' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**Dispatch does not read the paths out of the brief''s prose, and nothing ' +
                     'may make it start.**')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'You write the brief and you make this call, so you already hold the list'
    }

    # Dispatch confirms its start prompt was taken and refuses by name only where the worker cannot
    # be taken to have started - after the worker exists. A worker that may still start is returned
    # with a warning, so it is recorded and watched rather than left live and untracked. The one
    # thing the Hand must not do either way is send the brief again.
    It 'muster says dispatch confirms the start prompt, and forbids sending the brief again' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase '**Dispatch confirms the worker has taken its start prompt**'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'It refuses only for `(UNSENT)`, `(BLOCKED)` and `(GONE)`'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'that refusal comes after the worker and its worktree exist'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'For `not-started` or `unreadable` it returns with a warning and `startPrompt`'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'usual, and name the outcome to the King in one line.'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**Never send the brief again**: a second copy would be submitted as a ' +
                     'second prompt.')
    }

    # Nothing enforces the pairing any more, so the skill has to say who does. Left unsaid, the
    # Hand goes on believing dispatch will catch a section that names the original.
    It 'muster says the Hand is what keeps the section and -ReadPath together' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**Nothing checks that those two agree, so you are the one who has to.**'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase 'Write the section and the parameter together, in one go'
    }

    # The refusals are what a caller plans around, so their count and their subjects are pinned.
    # Each one knows its path exactly because the caller handed it over - that is what separates
    # this list from the parsed cross-check it replaced.
    It 'muster states the thirteen refusals dispatch still makes' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('There are thirteen, and each is refused by name: a usage window already past ' +
                     'the threshold, a `-Base` naming a `worktree-*` branch, a `-Base` git cannot ' +
                     'resolve in the repository, a brief with no ' +
                     '`## Read first` section at all, a brief that passes no `-ReadPath` and does ' +
                     'not say the index was checked when anything at all is indexed - and neither ' +
                     'the standing files this project carries nor the browser procedure counts ' +
                     'towards that one, per Step 2, which owns the rule - a brief carrying a ' +
                     '`## Browser checks` section that passes no `-ReadPath` for the browser ' +
                     'procedure or for the module it imports, a path that does not exist, a ' +
                     'directory where a file was meant, a `-ReadPath` naming the family''s own ' +
                     'shared file, which dispatch attaches itself, two different files whose ' +
                     'names would ' +
                     'land on top of each other in the staging directory, a standing file that ' +
                     'exists and cannot be opened, a directory sitting where a standing file ' +
                     'belongs, and a dispatch file beside the brief that dispatch did not write or ' +
                     'cannot write to.')
    }

    # The usage one is the odd one out and the skill has to say so, because relaying a warning is a
    # different action from relaying a refusal and the Hand would otherwise treat them alike. The
    # second half is counted rather than named, so it is pinned as a count: the others are all about
    # something the dispatch was handed and knows exactly, a path or the base ref itself.
    It 'muster separates the usage refusal from the twelve that know what they were handed' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**The usage one is the only refusal here that can be absent rather than ' +
                     'raised.**')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('Every one of the other twelve is about something this dispatch knows ' +
                     'exactly - a path it was handed, or the base ref it was told to use')
    }

    # Naming the base for one task is the only way into a repository that integrates on a feature
    # branch, and the skill is where the Hand meets it. Both halves are pinned: that leaving it off
    # changes nothing, which is what keeps it off every ordinary dispatch, and that the ref passed is
    # the branch point AND the recorded base - one string, which is the whole reason it is accepted.
    It 'muster says how a dispatch names its own base and what leaving it off means' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**Where a repository integrates on a feature branch, name the base for that ' +
                     'task with `-Base` on')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('Pass it and the resolver is not consulted at ' +
                     'all; leave it off, which is the ordinary case')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('The value you pass is the branch ' +
                     'point and the base recorded for step 7, one string doing both jobs.')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('refuses two ways - a `worktree-*` name, on its name alone, because going ' +
                     'around the resolver must not go around its guard')
    }

    # A base named by hand on the second dispatch is a second trigger for the disagreement between
    # the dispatcher's base and the branch point, and one that needs no repository change at all.
    # The record keeps the branch point either way, and Step 4 says so for both triggers.
    It 'muster names a hand-passed base as another way the two can disagree' {
        Assert-Phrase -Text (Get-MusterStep 'Step 4 - Dispatch') -Where 'muster Step 4' `
            -Phrase ('even after the repository has declared an integration branch or a different ' +
                     '`-Base` was passed the second time.')
    }

    # The whole requirement, in the artefact the Hand reads at the moment it dispatches: the
    # standing files arrive whether or not anyone remembered them, and the brief ends up naming
    # each copy. Delivery by memory has already shipped a website without its settled brand.
    It 'muster says dispatch attaches the standing files and names them itself' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**Dispatch attaches the standing files itself and names them in a file of its ' +
                     'own - it never edits your brief.**')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase 'It writes no line for a file you passed yourself'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('the dispatch file beside the brief, which the worker''s start prompt names ' +
                     'beside the brief')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase '**Do not read the dispatch file and do not edit it**'
    }

    # The rules file is reference, not a checklist, and the distinction is the reason it is a second
    # file rather than more lines in the first. A worker answering n/a to "our tickets are tagged
    # NG-" dilutes the self-check on the lines that are really tested.
    It 'muster keeps the rules file out of the paste and out of -ReadPath' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**The standing rules are not pasted and not passed.**'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase 'pass no `-ReadPath` for it and write no line for it'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase 'never ask the worker to report against it'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**Read it yourself before you write the brief**'
    }

    # A single quoted placeholder is filled in with two paths in one string, which names no file
    # and costs a round trip. The list shape has to be visible in the runnable text.
    It 'the dispatch fence shows -ReadPath as a comma-separated list' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('-ReadPath') })
        $fences.Count | Should -Be 1 -Because 'Step 4 is the one place that calls the dispatcher'
        $fences[0] | Should -Match '-ReadPath "[^"]+", "[^"]+"'
    }

    # Granting the containing directory is the shorter route and the wrong one: the canonical
    # settled file sits directly under data\, so that grant is the whole data root, writable.
    It 'muster says not to ask for the original''s own directory, and why' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('the canonical settled file sits directly under `data\`, so that grant hands ' +
                     'the worker every other worker''s brief and report, `king.md`, `learnings.md`, ' +
                     '`backlog.md` and `projects.md`, and hands them writable')
    }

    It 'muster requires the slot even when nothing is named in it' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase '**`Read first` is a mandatory section of every brief**'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('Where the index turns up nothing this task touches, say `- Nothing beyond ' +
                     'this brief - the index was checked and nothing in it applies.` rather than ' +
                     'dropping the section')
    }

    # The index was built, written to as files are written, and nothing obliged anyone to open it.
    # Dispatch-Worker.ps1 is what closes that, and this is where the Hand finds out before it writes
    # a brief - a refusal discovered at the dispatch is a brief rewritten, not a rule learned.
    It 'muster says an indexed project needs a ReadPath or the stated line' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('**Where anything at all is indexed, that line is not optional, and it has to ' +
                     'state both halves: that the index was checked, and that nothing in it ' +
                     'applies.**')
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('reads both indexes that could cover the work - the root `data\index.md` and ' +
                     'the project''s own `data\index\<project>.md` - and refuses unless either a ' +
                     'file is passed to `-ReadPath` at Step 4 or the section states in one line ' +
                     'that the index was checked and nothing in it applies')
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('An empty section does not pass and neither does `- Nothing beyond this ' +
                     'brief.` on its own')
    }

    # The brief was indexed above the line that wrote it, so an abandoned brief left an entry for a
    # file that never existed - drift the digest reports as STALE.
    It 'muster indexes the brief only once it is on disk' {
        # The whole document, not Get-MusterStep: the brief template's own `## ` headings split
        # Step 2 apart, so the step-scoped text stops before the fence being ordered here.
        $write = $script:MusterText.IndexOf('Write `$env:KINGSHAND_HOME\data\<id>\brief.md`')
        $index = $script:MusterText.IndexOf('Add-IndexEntry -Project "<project>" -Path "data\<id>\brief.md"')
        $write | Should -BeGreaterThan -1
        $index | Should -BeGreaterThan $write -Because 'indexing a file before writing it can index a file that never appears'
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase 'never before it is written, or the index carries a line for a file that was abandoned'
    }

    # Every other kingshand writer of a durable data\ file needs the same call, or the drift count
    # the digest prints grows from kingshand's own routine writes and stops being read. The dated
    # status report is the one that grows without bound: a new unindexed file on every /survey file.
    It '<skill> indexes the durable file it writes, through the module' -ForEach @(
        @{ skill = 'survey';    file = '.claude\skills\survey\SKILL.md'
           paths = @('data\status-report-<YYYY-MM-DD>.md') }
        @{ skill = 'chronicle'; file = '.claude\skills\chronicle\SKILL.md'
           paths = @('data\king.md', 'data\learnings.md', 'data\memory-archive.md',
                     'data\corrections.md') }
        @{ skill = 'annex';     file = '.claude\skills\annex\SKILL.md'
           paths = @('data\projects.md') }
    ) {
        $fences = @(Get-CodeFence (Join-Path $script:Root $file) |
            Where-Object { $_.Contains('Add-IndexEntry') })
        $fences.Count | Should -BeGreaterOrEqual 1 -Because "$skill writes a durable data\ file and must list it"
        foreach ($fence in $fences) {
            $fence.Contains('Import-Module $env:KINGSHAND_HOME\bin\Index.psm1 -Force') |
                Should -BeTrue -Because 'the module is the one place that knows the index format'
        }
        foreach ($named in $paths) {
            @($fences | Where-Object { $_.Contains($named) }).Count |
                Should -BeGreaterOrEqual 1 -Because "$named is written here and nothing else lists it"
        }
    }

    It 'routing covers the durable file another tool writes' {
        Assert-Phrase -Text $script:IndexRouting -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('`data\backlog.md` is `tasks-axi`''s own file, and `Add-IndexEntry` lists it ' +
                     'the first time the digest reports it unindexed')
    }
}

Describe 'no long dash' {
    It 'does not appear in <file>' -ForEach @(
        @{ file = 'CLAUDE.md' }
        @{ file = '.claude\skills\muster\SKILL.md' }
        @{ file = '.claude\skills\annex\SKILL.md' }
        @{ file = '.claude\skills\survey\SKILL.md' }
        @{ file = '.claude\skills\inquest\SKILL.md' }
        @{ file = '.claude\skills\petition\SKILL.md' }
        @{ file = '.claude\skills\statute\SKILL.md' }
        @{ file = '.claude\skills\audience\SKILL.md' }
        @{ file = '.claude\skills\rally\SKILL.md' }
        @{ file = '.claude\skills\chronicle\SKILL.md' }
        @{ file = '.claude\skills\decree\SKILL.md' }
        @{ file = '.claude\skills\setup\SKILL.md' }
        @{ file = 'install.ps1' }
        @{ file = 'docs\2026-08-28-worker-control-plane-decision.md' }
        @{ file = 'docs\2026-08-29-herdr-worker-control-plane.md' }
        @{ file = 'docs\2026-08-30-data-index.md' }
        @{ file = 'docs\2026-08-31-read-first-declared-not-parsed.md' }
        @{ file = 'docs\2026-09-01-stall-detection.md' }
        @{ file = 'docs\2026-09-02-prompt-box-safety.md' }
        @{ file = '.claude\skills\update\SKILL.md' }
        @{ file = 'docs\2026-09-03-versioning-and-update.md' }
        @{ file = '.claude\skills\counsel\SKILL.md' }
        @{ file = 'docs\2026-09-04-story-analysis-split.md' }
        @{ file = '.claude\skills\witness\SKILL.md' }
        @{ file = 'docs\2026-09-03-browser-verification.md' }
        @{ file = 'docs\2026-09-04-worker-environment-propagation.md' }
        @{ file = 'docs\2026-09-04-parked-decision-route.md' }
        @{ file = '.claude\skills\regency\SKILL.md' }
        @{ file = 'docs\2026-09-04-outward-gating.md' }
        @{ file = '.claude\skills\vigil\SKILL.md' }
        @{ file = 'docs\2026-09-05-usage-window-watch.md' }
        @{ file = 'docs\2026-09-05-worker-and-gate-model-selection.md' }
        @{ file = 'docs\2026-09-25-away-journal.md' }
        @{ file = '.claude\skills\parley\SKILL.md' }
        @{ file = 'docs\2026-09-25-parley-quick-mode.md' }
        @{ file = 'docs\2026-09-10-family-rules-file.md' }
        @{ file = 'docs\2026-09-10-worker-browser-reach.md' }
    ) {
        $emDash = [char]0x2014
        $raw = Get-Content -Path (Join-Path $script:Root $file) -Raw
        $raw.IndexOf($emDash) | Should -Be -1 -Because "$file must use '-', never the long dash"
    }
}

Describe 'statute names where the banned words live' {
    # tests\Vocabulary.Tests.ps1 is the behaviour; this pins the rule that tells a contributor the
    # list is the place to edit and that its exceptions stay literal.
    It 'statute says banned words live in one list, edited there and never in the test' {
        Assert-Phrase -Text (Get-DocText $script:GuidelinesMd) -Where 'statute' `
            -Phrase ('A word banned in `tests\banned-words.psd1` never appears in tracked material, and ' +
                     '`tests\Vocabulary.Tests.ps1` fails naming the file, the line and the word to use ' +
                     'instead. Ban a word or add an exception in that list, never in the test, and keep ' +
                     'every exception a literal file or phrase rather than a rule about context.')
    }
}

Describe 'one file owns herdr''s command line, and the record says why' {
    # The last spawn layer was spelled out in four scripts and three skills, so replacing it meant
    # editing all seven. Keeping the command line in one module is what makes the next migration a
    # single file, and the rule only holds while something asserts it.
    It 'CLAUDE.md lists the module as the only place that knows herdr' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase '| `bin\Herdr.psm1` | the only place that knows herdr''s command line'
    }

    It 'CLAUDE.md names the one liveness reader a deciding caller uses, and that unknown never proceeds' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('`Get-HerdrLiveness`, the one liveness reader for a caller that decides rather ' +
                     'than displays: live, none, or unknown with its evidence, and unknown never proceeds')
    }

    It 'regency checks what it can see through that reader, and reads unknown as unseen' {
        $path = Join-Path $script:Root '.claude\skills\regency\SKILL.md'
        $text = Get-DocText $path
        $fence = @(Get-CodeFence $path | Where-Object { $_.Contains('Test-HerdrAgentReadable') })
        $fence.Count | Should -Be 1
        $fence[0].Contains('Get-HerdrLiveness') | Should -BeTrue
        $fence[0].Contains('Get-HerdrAgents') | Should -BeFalse -Because 'the display reader reads unknown as none'
        Assert-Phrase -Text $text -Where 'regency' `
            -Phrase '**An unknown answer means you cannot see any of them**, which is not the same as there being'
    }

    It 'CLAUDE.md lists the workspace module that replaces the missing arguments' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\ClaudeWorkspace.psm1` | writes a worktree''s `settings.local.json` ' +
                     'and pre-seeds folder trust, because no arguments can be passed to a worker')
    }

    It 'statute states the one-owner rule for the spawn layer' {
        $text = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase '**`bin\Herdr.psm1` is the only place that knows herdr''s command line.**'
        Assert-Phrase -Text $text -Where 'statute' `
            -Phrase ('none of them composes a herdr argument list')
    }

    It 'the superseded record says so at the top and is not deleted' {
        $old = Join-Path $script:Root 'docs\2026-08-28-worker-control-plane-decision.md'
        Test-Path -LiteralPath $old |
            Should -BeTrue -Because 'the reasoning that held the line for as long as it did is still worth reading'
        $text = Get-DocText $old
        Assert-Phrase -Text $text -Where 'the superseded record' `
            -Phrase 'Status: **superseded on 2026-08-29 by `2026-08-29-herdr-worker-control-plane.md`**'
        Assert-Phrase -Text $text -Where 'the superseded record' `
            -Phrase '**This record''s own revisit trigger fired.**'
        Assert-Phrase -Text $text -Where 'the superseded record' `
            -Phrase 'Do not follow its instructions'
    }

    It 'the new record states the decision, the evidence and the costs' {
        $text = Get-DocText (Join-Path $script:Root 'docs\2026-08-29-herdr-worker-control-plane.md')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase 'Supersedes: `2026-08-28-worker-control-plane-decision.md`'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '`bin\Herdr.psm1` is the only place that knows herdr''s command line.'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '**No arguments can be passed to a worker, at all.**'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '**A force-killed worker costs its pane permanently.**'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '**Workers run with transcript saving off unless the marker is scrubbed.**'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('The wait is an event, not a poll. Reintroducing a sleep-and-check loop ' +
                     'rebuilds the thing this replaced')
    }

    # The record claimed blocked detection worked, on trial evidence that was real, and listed the
    # fragility moving as a future risk. It had already materialised. A decision record that keeps
    # claiming a capability the system does not have is worse than no record, so the correction is
    # asserted - and so is the trial evidence it corrects, which is not deleted.
    It 'the record corrects the blocked-detection claim with what was observed' {
        $text = Get-DocText (Join-Path $script:Root 'docs\2026-08-29-herdr-worker-control-plane.md')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase 'Correction: blocked detection does not hold'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('`live_blocked_form` at priority 980 - the one that fired in the trial - ' +
                     'evaluated and did not match. Every blocked rule failed.')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('Minutes later the same still-blocked worker reported `done`, while a ' +
                     'genuinely finished worker reported `idle`.')
    }

    It 'says what kingshand relies on instead, and what the guard does' {
        $text = Get-DocText (Join-Path $script:Root 'docs\2026-08-29-herdr-worker-control-plane.md')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('**Kingshand therefore no longer relies on herdr''s classification for the ' +
                     'blocked case.**')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('`Test-HerdrAgentAwaitingInput` reads the LIVE VIEWPORT - `agent read ' +
                     '--source visible`')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('`Wait-HerdrAgentSettled` is the guarded wake.')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('a worker is done when it settled, is not awaiting input, and left the ' +
                     '`report.md` its brief required')
    }

    It 'stops listing the moved fragility as a future risk, and keeps the trial evidence' {
        $text = Get-DocText (Join-Path $script:Root 'docs\2026-08-29-herdr-worker-control-plane.md')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '**The fragility moved rather than went away, and it has already cost us.**'
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('A worker made to open an `AskUserQuestion` menu read `blocked` twelve ' +
                     'seconds later')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase '**This held in the trial and does not hold generally**'
    }

    It 'puts the screen check among the things that must not be undone' {
        $text = Get-DocText (Join-Path $script:Root 'docs\2026-08-29-herdr-worker-control-plane.md')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase ('The screen check stays, and it reads the live viewport. Deleting it, or ' +
                     'pointing it at `recent` or `recent-unwrapped`, restores a control plane ' +
                     'that reports a worker waiting on a person as finished.')
        Assert-Phrase -Text $text -Where 'the herdr record' `
            -Phrase 'No state is ever proof of completion on its own.'
    }
}

Describe 'decree keeps an unresolved decision durable' {
    # This skill has no script behind it at all - kingshand has no teardown gate to enforce it - so
    # the text IS the whole mechanism, and every clause below is load-bearing. A decision that is
    # never registered leaves no trace once the worker, its session and its transcript are gone.
    # Every phrase is single-quoted on purpose: a backtick is PowerShell's escape character inside
    # a double-quoted string, and these clauses are thick with backticked identifiers.
    BeforeAll { $script:HoldText = Get-DocText $script:HoldMd }

    It 'requires the decision to be durable before the work counts as complete' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('must become a durable backlog item in `data\backlog.md` **before that work ' +
                     'may be treated as complete**')
    }

    It 'leaves the inventory to the agent because no script can infer a decision from prose' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('You perform the inventory yourself, because no script can infer a decision ' +
                     'from report prose, chat or terminal output.')
    }

    It 'keeps the stable-key rule, with the slug shape a tasks-axi id needs' {
        # The key's job is stated without calling the registration idempotent. Only `add` is; a
        # `hold` replay overwrites the reason, and the mechanical facts below own that difference
        # rather than this sentence quietly promising the whole retry is free.
        Assert-Phrase -Text $script:HoldText -Where 'the stable-key rule' `
            -Phrase ('Give each distinct unresolved decision a **stable, privacy-safe key**, and ' +
                     'register it under that key, so a retry lands on the same durable item ' +
                     'rather than filing a second one while two different decisions keep two ' +
                     'different durable identities.')
        Assert-Phrase -Text $script:HoldText -Where 'the stable-key rule' `
            -Phrase ('Which half of that registration a retry may safely replay is the mechanical ' +
                     'facts'' business, below, and the two verbs do not behave alike.')
        Assert-Phrase -Text $script:HoldText -Where 'the stable-key rule' `
            -Phrase ('`tasks-axi` ids are slug-shaped - letters, digits, `.`, `_` and `-`, with ' +
                     'no spaces - so the key must be too.')
        Assert-Phrase -Text $script:HoldText -Where 'the stable-key rule' `
            -Phrase ('A key that changes between retries files the same decision twice; a key ' +
                     'shared by two decisions loses one of them.')
    }

    It 'refuses to let an empty inventory be silence' {
        Assert-Phrase -Text $script:HoldText -Where 'the inventory declaration' `
            -Phrase ('either every unresolved key is registered, or you state plainly that the ' +
                     'reviewed surface contains no unresolved decision')
        Assert-Phrase -Text $script:HoldText -Where 'the inventory declaration' `
            -Phrase '**Do not let "I found nothing" be silence.**'
    }

    It 'never closes a hold because the work that found it finished' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('**Do not close a hold merely because the work that found it finished**, its ' +
                     'report was archived, or its worker was torn down. Those are unrelated ' +
                     'events.')
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('A completed investigation, a closed backlog item for the investigation ' +
                     'itself, a confirmed push and a removed worktree say nothing whatsoever ' +
                     'about whether the user has answered.')
    }

    It 'keeps an authorised answer routed before the hold may close' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('the hold stays the authoritative item until the answer is durably recorded, ' +
                     'the dependent work exists as its own backlog item, and that item is blocked ' +
                     'by the hold. Only then does the hold close.')
    }

    It 'records a declined answer without letting it stand in for routing' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('When the answer routes no work at all - a declined proposal - record that ' +
                     'answer and close it. That never substitutes for routing work the user did ' +
                     'authorise.')
    }

    It 'keeps the exclusions that stop noise becoming holds' {
        Assert-Phrase -Text $script:HoldText -Where 'the exclusions' `
            -Phrase ('Resolved findings, recommendations that need no choice, and prose that ' +
                     'merely sounds decision-like do not create holds.')
        Assert-Phrase -Text $script:HoldText -Where 'the exclusions' `
            -Phrase ('A question the worker answered itself, a recommendation the user can take ' +
                     'or leave with no consequence either way, and a sentence shaped like a ' +
                     'question but settled in the next paragraph are all noise')
    }

    It 'forbids survey compensating by scraping prose' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase ('`survey` reads the resulting structured state through `tasks-axi` and must ' +
                     'never compensate by scraping reports, chat or terminal output.')
    }

    It 'maps the four missing verbs onto what tasks-axi actually has, without a wrapper' {
        Assert-Phrase -Text $script:HoldText -Where 'the tasks-axi mapping' `
            -Phrase ('It has **no** `complete`, `resolve`, `decline` or `repair` verb, so each of ' +
                     'those states is expressed with what does exist.')
        Assert-Phrase -Text $script:HoldText -Where 'the tasks-axi mapping' `
            -Phrase 'Do not build a wrapper script for the missing ones'
        Assert-Phrase -Text $script:HoldText -Where 'the tasks-axi mapping' `
            -Phrase '`tasks-axi hold <key> --reason "<reason>" --kind captain`'
        Assert-Phrase -Text $script:HoldText -Where 'the tasks-axi mapping' `
            -Phrase '`tasks-axi block <work-id> --by <key>`'
    }

    It 'states the close order that routing depends on' {
        Assert-Phrase -Text $script:HoldText -Where 'the tasks-axi mapping' `
            -Phrase ('That is why the order below is load-bearing: block first, close second. ' +
                     'Close first and there is nothing left to route')
    }

    It 'keeps a declined answer distinguishable from an answered-and-routed one' {
        Assert-Phrase -Text $script:HoldText -Where 'the note convention' `
            -Phrase ('`answered: <the user''s decision, in their terms>` - the answer authorised ' +
                     'work. A dependent backlog item exists and was blocked by this key before ' +
                     'the hold closed.')
        Assert-Phrase -Text $script:HoldText -Where 'the note convention' `
            -Phrase ('`declined: <the user''s decision, in their terms>` - the answer routed no ' +
                     'work at all.')
        Assert-Phrase -Text $script:HoldText -Where 'the note convention' `
            -Phrase '**A hold closed with no note leaves no durable answer**'
    }

    It 'says honestly that no script enforces the gate' {
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase ('Firstmate blocks its teardown on this gate. **Kingshand has nothing ' +
                     'equivalent, and this skill will not pretend otherwise.**')
        # Narrowed to what is still true: Step 8b does read, so claiming it reads nothing would
        # have a Hand skip that check or rebuild a weaker one. And it reads BOTH sources - stating
        # the guard as the pointer alone would refuse cleanup of every worker that ever parked,
        # because the pointer is never cleared. What has not changed is that nothing under `bin\`
        # looks for an open hold, and that a decision nobody registered stops nothing - which is
        # the honesty this section exists for.
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase ('`muster` Step 8b reads two recorded things before teardown - the pointer on ' +
                     'the worker''s record, and the hold that pointer names - and refuses only ' +
                     'where that hold is still open.')
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase ('the pointer is never cleared, so a set field on its own would refuse cleanup ' +
                     'of every worker that ever parked, for the rest of its life')
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase ('What neither read can catch is a decision nobody registered here - it has no ' +
                     'hold and no pointer, so it stops nothing at all.')
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase '`bin\` contains no check that looks for an open hold before cleanup'
        Assert-Phrase -Text $script:HoldText -Where 'the enforcement section' `
            -Phrase ('So this is a discipline the Hand follows, not a check a script performs.')
    }

    It 'is the Hand''s to load, never a worker''s' {
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase 'The Hand loads it; nobody invokes it by name.'
        Assert-Phrase -Text $script:HoldText -Where 'decree' `
            -Phrase 'A worker never loads it.'
    }
}

Describe 'muster loads the decision lifecycle before it calls work complete' {
    # A worker's report.md is required to name any decision its brief did not settle, so the two
    # moments that read it - completion and close-out - are exactly where a decision is lost if
    # nothing picks it up. Neither of them may treat a finished worker as an answered question.
    It 'Step 6 loads it before treating the work as complete' {
        $step = Get-MusterStep 'Step 6 - Completion'
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase ('**Before you treat this worker''s work as complete, load ' +
                     '`decree`.**')
        Assert-Phrase -Text $step -Where 'muster Step 6' `
            -Phrase ('A worker finishing is not an answer, and nothing here closes a decision.')
    }

    It 'Step 8a loads it before close-out, and keeps the hold open through teardown' {
        $step = Get-MusterStep 'Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase '**Load `decree` before closing this work out.**'
        Assert-Phrase -Text $step -Where 'muster Step 8a' `
            -Phrase ('A hold opened from this work''s report stays open through `gating`, through ' +
                     '`ready`, through `landed`, and through the teardown at Step 8b, because ' +
                     'none of those events is an answer.')
    }
}

Describe 'survey puts an open decision in King''s Call and only there' {
    # King's Call is the bucket for what needs the user's own action, and an unanswered decision
    # is the purest case of it. Rendering it in Charted Next instead buries it among work that is
    # merely waiting, and rendering it in both breaks the exclusivity that makes the digest a
    # snapshot rather than a list.
    BeforeAll { $script:SurveyHold = Get-DocText $script:SurveyMd }

    It 'reads the hold kind rather than the hold alone' {
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey gather step' `
            -Phrase ('**The hold kind is what decides the bucket, so read it rather than the hold ' +
                     'alone.** A hold of kind `captain` waits on the user''s own answer and ' +
                     'belongs in King''s Call; `external`, `load`, `parked` and `future` wait ' +
                     'on something else and belong in Charted Next.')
    }

    It 'renders a captain hold in King''s Call with its reason' {
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey King''s Call bucket' `
            -Phrase ('A backlog item held with a hold kind of `captain` - an open decision waiting ' +
                     'on the user''s own answer, read from `tasks-axi ready --include-held`.')
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey King''s Call bucket' `
            -Phrase ('This is what King''s Call is for, so it renders here and in no other ' +
                     'section.')
    }

    It 'never duplicates it into Charted Next' {
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey Charted Next bucket' `
            -Phrase ('A hold of kind `captain` is the one queued item that does not belong here.')
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey Charted Next bucket' `
            -Phrase ('Never duplicate it into this section to keep the queue looking complete: ' +
                     'the four buckets are mutually exclusive, and one decision rendered twice ' +
                     'reads as two.')
    }

    It 'keeps the four buckets mutually exclusive' {
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey chat-response contract' `
            -Phrase 'The four buckets are mutually exclusive, so every item lands in exactly one'
    }

    It 'still leaves closing a hold to its owner rather than doing it here' {
        Assert-Phrase -Text $script:SurveyHold -Where 'the survey read-only section' `
            -Phrase ('`muster` owns every one of those, and `decree` owns the only ' +
                     'way a captain hold may close')
    }
}

Describe 'the setup skill ships inside the repo so a fresh clone can bootstrap itself' {
    # Every skill is project-local, under .claude\skills\, so all eighteen are readable the moment
    # someone opens Claude Code in this directory and none of them is reachable from anywhere
    # else on the machine. That is what lets "set it up" be the first thing anyone types.
    BeforeAll { $script:SetupText = Get-DocText $script:SetupMd }

    It 'lives in .claude\skills\, and no top-level skills\ directory exists' {
        Test-Path -LiteralPath $script:SetupMd |
            Should -BeTrue -Because 'a fresh clone installs nothing, so the setup skill must be project-level'
        Test-Path -LiteralPath (Join-Path $script:Root 'skills') |
            Should -BeFalse -Because 'a second skills root would load only for whoever linked it into their profile'
    }

    It 'has frontmatter that parses, with a name and a non-empty description' {
        $fm = Get-Frontmatter $script:SetupMd
        $fm['name']    | Should -Be 'setup' -Because 'the frontmatter name must match the skill directory'
        $fm['version'] | Should -Be '1.0.0'
        $fm['description'] | Should -Not -BeNullOrEmpty -Because 'a skill with no description never gets loaded'
        $fm['description'].Length |
            Should -BeGreaterThan 40 -Because 'the description is the trigger, and it must name the situation'
    }

    It 'the description carries the natural-language trigger <trigger>' -ForEach @(
        @{ trigger = '"set it up"' }
        @{ trigger = '"setup"' }
        @{ trigger = '"install"' }
        @{ trigger = '"get started"' }
        @{ trigger = '"first run"' }
        @{ trigger = '"/setup"' }
    ) {
        $description = (Get-Frontmatter $script:SetupMd)['description']
        $description.Contains($trigger) |
            Should -BeTrue -Because "nobody reads the README first, so $trigger must fire the skill"
    }

    It 'runs install.ps1 with -InstallMissing, from the repository root' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' -Phrase '.\install.ps1 -InstallMissing'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase 'Then run it from the repository root'
    }

    It 'translates the output instead of pasting it' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**Never paste the script''s output into chat.**'
    }

    It 'points at instructions.md as the user''s own file that nothing rewrites' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**Write `instructions.md`.** It was just created from the template.'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase 'nothing here ever rewrites it'
    }

    It 'names both things the installer deliberately does not do' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**`no-mistakes` was not installed.**'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**`config\ado.json` was not written.**'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase ('When that file is absent, `muster` asks for the Azure DevOps organization and ' +
                     'project the first time it needs them, rather than inventing values')
    }

    # The installer now separates "dispatch cannot work without this" from "you may never need
    # this". That distinction is worthless if the skill reading the output reports every NOTE as
    # something the user has to go and fix, which is the first-run experience this replaced.
    It 'reads a NOTE as a choice rather than as a problem' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**A `NOTE` line is not a problem and must never be reported as one.**'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase ('Read the exit code and the `MISS` lines for what is wrong; everything else is ' +
                     'a choice they can make later.')
    }

    It 'says permission prompts are off and names the README section that explains it' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase 'neither the Hand nor its workers will ask them to approve a tool call'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase 'Permissions, and what you are agreeing to'
    }

    # Says only what is true of their run. With the review pipeline chosen the gate was installed,
    # and reporting it as deliberately left out tells them the opposite of what just happened.
    It 'says the review gate was left out only when they chose the local answer' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase ('Say this one only when they chose the local answer in Step 1; with the review ' +
                     'pipeline it was installed')
    }

    # A session started before the install cannot see anything the install put on PATH, so the
    # first command the Hand runs afterwards fails on a tool that is installed.
    It 'sends them to a fresh Claude Code session, not only a new shell' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**Then quit this Claude Code session and start `claude` again from that new shell**'
    }

    It 'sends them to a new shell and then to /annex' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**Open a new shell.** `KINGSHAND_HOME` is set for the user'
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase '**Register a repository** with `/annex <path>`'
    }

    # The claim this used to pin was false, and false in the direction that costs a new user their
    # first ten minutes: it told them to declare their repository roots before annex would work.
    # Measured directly - a Hand session with additionalDirectories empty read a file, WROTE a file,
    # globbed and ran git against another drive, because bypassPermissions already covers it.
    # Registering a repository in place is pointless if its root has to be declared first.
    It 'does not claim a repository root must be added before annex works' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase ('Do not tell the user they must add their repository roots first. They ' +
                     'almost certainly do not.')
        $script:SetupText.Contains('cannot be reached until its root is added') |
            Should -BeFalse -Because 'that was measured to be untrue'
    }

    It 'does no project work of its own' {
        Assert-Phrase -Text $script:SetupText -Where 'the setup skill' `
            -Phrase 'No project work, no dispatch, no registration'
    }

    # The one-line install comes first, and the URL it gives is the release branch's copy of the
    # bootstrap that sits at the repository root - a renamed file would leave the README's first
    # command fetching nothing.
    It 'leads the README install with the one-line bootstrap, and keeps the clone route after it' {
        $readme = Get-DocText (Join-Path $script:Root 'README.md')
        $oneLiner = 'irm https://raw.githubusercontent.com/emgee-labs/kingshand/main/bootstrap.ps1 | iex'
        Assert-Phrase -Text $readme -Where 'the README Install section' -Phrase $oneLiner
        Assert-Phrase -Text $readme -Where 'the README Install section' -Phrase '**Or clone it yourself.**'
        $readme.IndexOf($oneLiner) | Should -BeLessThan $readme.IndexOf('git clone https://github.com/emgee-labs/kingshand') `
            -Because 'the one-line install is the first route the README offers'
        Test-Path -LiteralPath (Join-Path $script:Root 'bootstrap.ps1') -PathType Leaf | Should -BeTrue
    }

    It 'is named in the README as the first route in' {
        $readme = Get-DocText (Join-Path $script:Root 'README.md')
        Assert-Phrase -Text $readme -Where 'the README Install section' `
            -Phrase 'Then type **`set it up`** - or `setup`, or `/setup`.'
        Assert-Phrase -Text $readme -Where 'the README Install section' `
            -Phrase '**`-InstallMissing` is opt-in.**'
    }

    # "set it up" is typed into Claude Code, so a machine without it cannot take the first route.
    # The README has to say which route that machine takes, what the scripts run in, and what Node
    # is for, or a new user's first command fails with nothing telling them why.
    It 'tells a machine with no Claude Code, no PowerShell 7 or no Node.js what to do first' {
        $readme = Get-DocText (Join-Path $script:Root 'README.md')
        Assert-Phrase -Text $readme -Where 'the README Install section' `
            -Phrase '**No Claude Code yet?** Then `claude` above has nothing to start, so run the installer by hand'
        Assert-Phrase -Text $readme -Where 'the README Install section' `
            -Phrase 'Every command here runs in PowerShell 7'
        Assert-Phrase -Text $readme -Where 'the README Requirements table' `
            -Phrase '| Node.js | npm, which the next three install through | `winget install --id OpenJS.NodeJS.LTS` |'
        Assert-Phrase -Text $readme -Where 'the README Requirements section' `
            -Phrase '**Install the first two yourself**'
    }
}

Describe 'install.ps1 reports rather than installs unless it is told to' {
    # Asserted against the source text, never by running it. Executing the installer inside the
    # suite would put software on the machine running the tests, which is the exact behaviour the
    # default this test guards was written to avoid.
    BeforeAll { $script:InstallSource = Get-Content -Path $script:InstallPs1 -Raw }

    It 'says in its own header that it installs nothing by default' {
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'the install.ps1 header' `
            -Phrase 'It installs nothing by default.'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'the install.ps1 header' `
            -Phrase ('a script that silently `npm install -g`s things into a user''s machine is a ' +
                     'script nobody should run')
    }

    # This pinned `$missing.Count -gt 0` until optional prerequisites got their own list. The rule
    # being guarded never changed - nothing installs without the switch - but the condition it is
    # spelled with now has to see the optional list too, or -InstallMissing would silently stop
    # installing gh and Pester the moment they stopped counting as blockers.
    It 'guards the whole install pass behind the switch' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'if ($InstallMissing -and ($missing.Count + $optional.Count) -gt 0) {'
    }

    # A brand-new user with nothing installed got a MISS line and a non-zero exit for Pester, a
    # test framework nothing at runtime uses, and for gh, which only a push-capable posture needs.
    # A report that calls a working install broken is a report the reader stops trusting, which
    # costs the failures that are real.
    # Phrases here stay inside a single comment line on purpose. Get-DocText normalises whitespace
    # but leaves the `#` markers where they are, so a sentence spanning two comment lines comes
    # back with a stray `#` in the middle of it and is never found.
    It 'reports an optional dependency as a note, never as a miss' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'A tool marked Optional is one a working installation may never need.'
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'It is reported NOTE rather than MISS, and never sets this script''s exit code.'
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'elseif ($t.Contains(''Optional'') -and $t.Optional) {'
    }

    It 'keeps Pester out of the blocking list and says why' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Pester is a contributor dependency, not a runtime one.'
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'no skill imports it, so an'
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase '$alsoLater.Add(@{ Name = ''Pester''; Manager = ''psgallery'''
        $script:InstallSource | Should -Not -Match '\$still\.Add\(@\{ Name = ''Pester''' `
            -Because 'a missing test framework must never set the exit code of a working install'
    }

    It 'keeps gh out of the blocking list and points at annex for the gap that leaves' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Only a push-capable posture opens a pull request, and only a pull request needs gh.'
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase ('`annex` closes the gap that leaves, by refusing a push-capable posture on a ' +
                     'machine with no gh.')
        $script:InstallSource | Should -Match "Name = 'gh';[^\r\n]*Optional = \`$true" `
            -Because 'gh is installed by -InstallMissing but never blocks a run'
    }

    It 'lists optional things separately from what actually blocks a dispatch' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'Write-Host "Optional, and nothing is broken without them:"'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'install.ps1' `
            -Phrase 'Listed, never counted.'
    }

    # Nothing wrote this line, and the prereq check failed without it - so every new machine failed
    # a check by definition, with "add it by hand" as the only fix. It is written outside the
    # repository, which is why the header claim below had to be corrected rather than kept.
    It 'writes the global gitignore line, once, without rewriting the user''s file' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Never duplicate a line: an installer run twice must leave exactly one of each.'
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Never rewrite or reorder a file the user already had'
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase "`$ignoreLines = @('.claude/worktrees/', '.claude/settings.local.json')"
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase '$wanted  = @($ignoreLines | Where-Object { $present -notcontains $_ })'
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase '& git config --global core.excludesFile $forGit'
    }

    It 'prints every command before running it' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'Write-Host "  RUN   $Command"'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'install.ps1' `
            -Phrase 'the flag is the consent, and every command is printed before it runs'
    }

    # Only the system package manager is a true floor. npm was treated as one too, which stopped the
    # installer dead on a machine that had winget and could therefore have installed Node in one
    # command. A user who asks for setup in one word should not be handed a manual step the machine
    # could take itself. On Linux the manager is never run, because it needs sudo and the installer
    # never elevates.
    It 'treats only the system package manager as a floor, and installs Node itself when it may' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'winget install --id OpenJS.NodeJS.LTS --silent --accept-package-agreements --accept-source-agreements'
    }

    It 'gives a short instruction for each thing it genuinely cannot install' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Install Node.js from https://nodejs.org, open a new shell so PATH picks it up, then run this again.'
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'Install App Installer from the Microsoft Store, then run this again.'
    }

    It 'refreshes PATH from the registry after installing, without discarding session entries' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'function Update-PathFromRegistry'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'install.ps1' `
            -Phrase 'Add what the registry now has rather than replacing PATH'
    }

    It 'installs Pester through the gallery, scoped to the current user' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'Install-Module Pester -MinimumVersion 6.0.0 -Force -SkipPublisherCheck -Scope CurrentUser -ErrorAction Stop'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'install.ps1' `
            -Phrase '-Scope CurrentUser needs no elevation'
    }

    # The rule this guards has not changed: -InstallMissing must never drag in the review gate.
    # Wanting every prerequisite present is not the same as wanting a review pipeline, and it is a
    # 14 MB download for someone whose work may only ever stop at a local branch. What changed is
    # that the gate is now installable at all - previously kingshand told people to "put it in
    # tools\no-mistakes" and never said where to get it, while the obvious guess installs an
    # unrelated npm package of the same name.
    It 'gates the review gate on its own switch, never on -InstallMissing' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'It is gated on its own switch rather than on'
        $script:InstallSource | Should -Match '\$WithReviewGate' -Because 'the switch is what installs it'
        $script:InstallSource | Should -Not -Match 'InstallMissing[^\r\n]*Install-NoMistakes' `
            -Because '-InstallMissing alone must never pull down a review pipeline'
    }

    It 'names the real source and warns off the npm package of the same name' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' -Phrase 'kunchenguid/no-mistakes'
        $script:InstallSource | Should -Match 'Do NOT ``npm install -g no-mistakes``' `
            -Because 'that name on npm is a different tool that installs cleanly and then does not work'
    }

    It 're-checks afterwards rather than assuming the install worked' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'the second call is what turns a claim into a check.'
        Assert-Phrase -Text $text -Where 'install.ps1' -Phrase "Write-Step 'Prerequisites, re-checked'"
    }

    It 'still exits non-zero listing whatever is missing at the end' {
        Assert-Phrase -Text $script:InstallSource -Where 'install.ps1' `
            -Phrase 'if ($missing.Count -gt 0) {'
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'install.ps1' `
            -Phrase 'Install these before dispatching anything:'
    }

    It 'refuses to elevate itself and names the elevated command instead' {
        $text = Get-DocText $script:InstallPs1
        Assert-Phrase -Text $text -Where 'install.ps1' `
            -Phrase 'If that failed for want of administrator rights, run this in an elevated PowerShell:'
        Assert-Phrase -Text $text -Where 'install.ps1' -Phrase 'This script does not elevate itself.'
    }
}

Describe 'the skills are project-local and nothing reaches into the user profile' {
    # Linking the skills into ~\.claude\skills\ changed how Claude Code behaved in every unrelated
    # project on the machine, and a name that already existed there was reported KEPT so the newer
    # copy silently never took effect. Both go away only if no script creates a link at all, which
    # is a rule about absence - so it is asserted as absence, over the whole repository.
    BeforeAll {
        # The shipped code only: install.ps1 and bin\. The suite itself is excluded because these
        # very assertions have to spell the forbidden strings out to search for them.
        $script:AllSource = @(
            Get-Item -LiteralPath $script:InstallPs1
            Get-ChildItem -Path (Join-Path $script:Root 'bin') -Recurse -File -Include '*.ps1', '*.psm1'
        )
        $script:InstallText = Get-Content -Path $script:InstallPs1 -Raw
    }

    # herald changes how the Hand writes, and the danger in an output-shaping skill is that "keep
    # it short" quietly becomes "leave things out". Its rules - suppress tangents, cap lists at
    # five, no recap - could each be read as licence to drop a blocker or a failure. So the skill
    # has to say out loud which contract it owns and which it does not, and these pin that.
    # regency runs the fleet while nobody is watching, which makes it the worst place in this
    # repository for a rule to be implied rather than written. Every case below is something that
    # would be tempting at 2am with a worker sitting on a menu and nobody to ask.
    Context 'regency grants no authority the King has not already given' {
        BeforeAll {
            $script:Regency = Get-Content -Path (Join-Path $script:Root '.claude\skills\regency\SKILL.md') -Raw
        }

        It 'states up front that being away is not consent' {
            $script:Regency | Should -Match 'Being away is not consent'
            $script:Regency | Should -Match 'holds no new powers'
        }

        # The blocked-prompt rule was split on the King's instruction of 2026-10-29: an office
        # project's prompt still waits for him untouched, a personal project's is answered inside
        # the worker's brief and recorded. Each half is pinned, and so is the floor that keeps a
        # personal prompt from becoming a way past petition's list.
        It 'still never answers a prompt on an office project' {
            $script:Regency | Should -Match '\*\*On an office project nothing changed\.\*\* Do \*\*not\*\* send it keys'
            $script:Regency | Should -Match 'Record the question verbatim as `-Kind blocked`'
        }

        It 'answers a personal project''s prompt only inside the brief, and records it' {
            $script:Regency | Should -Match '\*\*On a personal project, answer it when the answer stays inside that worker''s brief\*\*'
            $script:Regency | Should -Match 'Read its screen first, every time'
            $script:Regency | Should -Match 'Send the keys through `Send-HerdrKeys`, one key per call'
            $script:Regency | Should -Match 'Record the prompt verbatim and the option chosen as\s+`-Kind decided -Basis judgement`'
            $script:Regency | Should -Match 'Pick the narrowest option that is inside the brief'
        }

        It 'keeps petition''s floors on a personal project''s prompt' {
            $script:Regency | Should -Match '\*\*It still waits for him\*\* when the answer would go outside the brief, or would be a delete, a\s+cost, anything irreversible or anything security-sensitive'
        }

        It 'reads office from personal and treats an unsettled project as office' {
            $script:Regency | Should -Match '\*\*Office or personal is read, never guessed\.\*\*'
            $script:Regency | Should -Match '\*\*Where none of those\s+settles it, treat it as office and let the prompt wait\*\*'
        }

        It 'sends a decision written into a report to petition and states the test nowhere itself' {
            $script:Regency | Should -Match 'A decision\s+a worker \*wrote into its `report\.md`\* is a different case and no longer this one'
            (ConvertTo-NormalisedText $script:Regency) | Should -Match '`petition`\s+owns whether you may answer that and by what test, and it is the only place the test is\s+stated'
            # The one-owner rule, asserted as absence: regency must not carry a second copy of the
            # test. A restatement here is exactly the drift statute forbids, and it would read as
            # authoritative to anyone who loaded regency without petition.
            $script:Regency | Should -Not -Match 'reversible in minutes'
        }

        It 'declares the change deliberate so history does not read as an accident' {
            $script:Regency | Should -Match '\*\*This rule changed deliberately, on the King''s own instruction'
            $script:Regency | Should -Match 'should read it as superseded rather\s+than as a rule that went missing'
            # The old bullet's own heading. Restoring the blanket rule brings this back with it,
            # and nothing else in the file would notice.
            $script:Regency | Should -Not -Match '\*\*Answering a question a worker asked\.\*\*'
        }

        # The prompt rule's own change note. The old unscoped bullet's heading is asserted absent,
        # because restoring it is what would quietly bring back the ten-hour stall.
        It 'declares the prompt-rule change deliberate and quotes the King''s reason' {
            $script:Regency | Should -Match '\*\*The prompt rule changed deliberately too, on the King''s instruction of 2026-10-29\.\*\*'
            $script:Regency.Contains('"Rule was for office work so that edit any server related') |
                Should -BeTrue -Because 'the King''s own words are the reason and must stay quoted'
            $script:Regency | Should -Match 'that wording now holds for office projects only'
            $script:Regency | Should -Not -Match '\*\*Anything a blocked worker is sitting on\.\*\*'
        }

        It 'says plainly that the change bought no authority over the floors' {
            $script:Regency | Should -Match 'this bought no authority\s+at all over a land, a delete, a cost, or anything destructive, irreversible or security-sensitive'
        }

        # Keyed on how the worker parks, not on the gate that made it park. Every Done-means block
        # writes the same heading, so a `local-only` worker parks identically and the gate-only
        # wording left it matching no bullet at all.
        It 'carries the parked worker into the away-mode handling rather than leaving it unnamed' {
            $script:Regency | Should -Match '\*\*A worker is parked on a decision its brief did not settle\.\*\*'
            $script:Regency | Should -Match 'ended its turn, so nothing is hanging and nothing\s+is lost while you think'
            $script:Regency | Should -Match 'Every posture parks that way, so this is not only the gated ones'
            # Either way, matching petition and muster Step 6: a call that failed the test is
            # registered too, or the question survives only in the session that read it.
            (ConvertTo-NormalisedText $script:Regency) | Should -Match 'Register it under `decree` either way - what you decided, or the question the\s+test left standing with him'
        }

        # The digest used to be composed in-session and a restart before he returned took it, which
        # `regency` admitted in writing and did not fix. It is rendered from the away journal now,
        # and the sentence that does the work is the one naming `$away` as the only source.
        It 'rebuilds the digest from the away journal rather than from this session' {
            $script:Regency | Should -Match '\*\*All of it comes out of `\$away`, never out of this session\.\*\*'
            $script:Regency | Should -Match 'the journal survives a restart and\s+the session does not'
            $script:Regency | Should -Match '`decree` is unchanged and still owns each decision''s own lifecycle'
        }

        # Two bullets both keyed on a decision in a report, and the broader one is read first: it
        # said to set the stage on the very worker the parked bullet says to leave mid-run, which
        # sends unfinished work to the landing gate. Only the parked bullet claims that case now.
        It 'the earlier unclear-worker bullet no longer claims a report decision as well' {
            $script:Regency | Should -Match '\*\*A worker finished and anything is unclear\*\* - scope drift, a result you cannot verify'
            $script:Regency | Should -Not -Match 'a decision in its `report\.md`, scope drift'
        }

        It 'puts what was decided in his stead, and on what basis, into the return digest' {
            $script:Regency | Should -Match '\*\*Every finding you decided in his stead,\s+with the reasoning and whether it rested on a recorded position or on your own judgement\*\*'
        }

        It 'adds nothing to the landing authority the posture already carries' {
            $script:Regency | Should -Match 'Regency adds nothing to it'
            $script:Regency | Should -Match 'A\s+project without `\+yolo` lands nothing while they are away'
        }

        It 'keeps destructive, irreversible and security-sensitive actions out of reach' {
            $script:Regency | Should -Match 'Anything destructive or irreversible'
            $script:Regency | Should -Match 'Anything security-sensitive'
            $script:Regency | Should -Match 'A red merge'
        }

        It 'refuses to start a regency over a worker it cannot see' {
            $script:Regency | Should -Match 'cannot be watched'
            $script:Regency | Should -Match 'Do not\s+enter a regency silently over a worker you cannot see'
        }

        It 'admits it stops supervising if the session ends' {
            $script:Regency | Should -Match 'Nothing supervises the fleet if this Claude Code session ends'
            $script:Regency | Should -Match 'a promise you cannot keep'
        }

        It 'ends on any ordinary message, and biases ambiguity toward ending' {
            $script:Regency | Should -Match 'Bias every ambiguous case toward ending'
            $script:Regency | Should -Match 'a present King\s+outranks a durable flag'
        }
    }

    # The away journal exists because the one failure on this path is silent. Everything else that
    # can go wrong while the King is out throws, refuses, or leaves text on a screen; a return
    # digest lost to a restart produces no error at all and simply hands him a thinner account he
    # cannot tell is thinner. Every case here pins one half of the fix: the record being written as
    # it happens, and the digest being rendered from that record or not at all.
    Context 'the away period has a durable journal and the digest is rendered from it' {
        BeforeAll {
            $script:Regency  = Get-Content -Path (Join-Path $script:Root '.claude\skills\regency\SKILL.md') -Raw
            $script:AwayOwned = Get-HandSection 'What you own'
        }

        It 'opens the journal in the same step that writes the flag' {
            $script:Regency | Should -Match 'Import-Module \$env:KINGSHAND_HOME\\bin\\AwayJournal\.psm1 -Force'
            $script:Regency | Should -Match '(?m)^\s*Open-AwayJournal\s*$'
            $script:Regency | Should -Match 'Opening the journal here is what lets an away period that produced nothing be told apart'
        }

        # R-007, both halves, and the reason the file is named from the flag rather than from the
        # clock: a second period cannot reach the first one's record, and a restart mid-period
        # lands back on the file already there.
        It 'gives each away period one file, named from the flag' {
            $script:Regency | Should -Match 'The journal is `data\\away\\<stamp>\.jsonl`, one file per away period, named from'
            $script:Regency | Should -Match 'a second regency cannot touch the first one''s record'
            $script:Regency | Should -Match 'appends to the file already there rather than starting a new one'
        }

        It 'closes the set of kinds and refuses a decision that does not say what it rested on' {
            $script:Regency | Should -Match '`-Kind` is one of `dispatched`, `landed`, `failed`, `blocked`, `decided`, `waiting`, `closed-out`'
            $script:Regency | Should -Match 'A `decided` entry is refused without `-Basis recorded` or `-Basis judgement`'
        }

        # R-005. A journal assembled at return time is session memory with extra steps, so the
        # instruction has to say so rather than leaving "record it" open to a batch at the end.
        It 'insists every record is written as it happens, never at the end' {
            $script:Regency | Should -Match '\*\*Write it as it happens, never at the end\.\*\*'
            $script:Regency | Should -Match 'an account composed at the end is session memory with extra steps'
        }

        # The journal must not become a back door around the limits. Writing an outcome down is a
        # record of something already decided under the rules that were already in force.
        It 'keeps the journal a record and never an authority' {
            $script:Regency | Should -Match '\*\*The journal is a record and never an authority\.\*\*'
            $script:Regency | Should -Match 'Writing an outcome down grants nothing, moves no\s+posture and settles no decision'
            $script:Regency | Should -Match 'Every limit in \*What a regency never grants\* stands whatever the'
        }

        # R-004's second half, argued rather than assumed: the decisions taken in his name become
        # reviewable after the digest, not during it.
        It 'keeps the journal on return rather than clearing it' {
            $script:Regency | Should -Match '\*\*It is kept on return, never cleared\.\*\*'
            $script:Regency | Should -Match 'deleting the record at the moment it becomes\s+reviewable is the wrong direction'
        }

        # The file is named from the flag's since:, so removing the flag first leaves the digest
        # with nothing to resolve. The order is the mechanism, not a courtesy.
        It 'reads the journal before the flag comes off' {
            $script:Regency | Should -Match '\*\*Read the journal before you touch the flag\.\*\*'
            $script:Regency | Should -Match '\$away = Get-AwayDigest'
            $script:Regency | Should -Match 'removing it first leaves the digest with nothing to render from'
        }

        # R-003, and the single most important line in the change. A digest that quietly falls back
        # to session memory when the file cannot be read is the original failure in a new place.
        It 'says plainly that it could not read the journal rather than rendering from memory' {
            $script:Regency | Should -Match '\*\*When `\$away\.readable` is `\$false`, give `\$away\.summary` exactly as it stands and stop there\.\*\*'
            $script:Regency | Should -Match 'Do not fill the gap from what you happen to remember'
            $script:Regency | Should -Match 'A thinner account nobody can tell is\s+thinner is the precise failure this journal removes'
        }

        # R-006. An empty journal is a complete report, and it has to be told apart from a missing
        # one - which is the whole reason the journal is opened when the flag is written.
        It 'renders an away period that produced nothing as a clean night' {
            $script:Regency | Should -Match 'so an empty journal reads as a clean\s+night rather than as a missing one'
        }

        # Neither a refresh nor a restart is a new away period, and both re-enter this skill at
        # step 1. Re-stamping the flag there would name a new journal and orphan the one on disk,
        # so the one flag-writing block reuses an open period's since: and only mints a new one
        # where no period is open.
        It 'reuses an open away period''s since: rather than re-stamping the flag' {
            $script:Regency | Should -Match '\$flag = Get-AwayFlag'
            $script:Regency | Should -Match '\$since = if \(\$flag\.present -and \$flag\.since\) \{ \$flag\.since \}'
            $script:Regency | Should -Match '\*\*Reuse an open period''s `since:`, and mint a new\s+timestamp only where no away period is open'
            $script:Regency | Should -Match 'entering a regency, picking up a durable\s+flag after a restart, and a `/regency` or `/afk` that refreshes the mode'
        }

        # One owner for the rule: the refresh path points back at step 1 instead of spelling the
        # rewrite a second time, so the two spellings cannot drift apart.
        It 'sends a refresh back to the one flag-writing block instead of repeating it' {
            $script:Regency | Should -Match 'Run step 1\s+above unchanged - it already reuses an open period''s `since:` and rewrites only the note'
        }

        It 'CLAUDE.md owns the journal beside the other durable state' {
            Assert-Phrase -Text $script:AwayOwned -Where 'CLAUDE.md What you own' `
                -Phrase ('`data\away\<stamp>.jsonl` - one away period''s journal: a record per ' +
                         'outcome, written as it happens, and the one source the return digest is ' +
                         'rendered from.')
        }

        It 'the module is listed in the Tooling table' {
            Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
                -Phrase ('| `bin\AwayJournal.psm1` | the away journal: the away flag''s `since:` ' +
                         'read in one place')
        }
    }

    Context 'the gate run reader is findable' {
        # The Tooling table is the Hand's own index of what exists. A reader nobody knows about
        # leaves the hand-written parse of `no-mistakes axi status` - the one that has been wrong
        # every time it was measured - as the path of least resistance.
        #
        # The table is parsed into its key cells and the claim is that a row for the module is
        # among them. What the row says about it is free to be reworded; the row existing is not.
        It 'the module is listed in the Tooling table' {
            $tooling = @((Get-Content -Path $script:HandMd -Raw) -split '(?m)^## ' |
                         Where-Object { $_ -like 'Tooling*' })
            $tooling.Count | Should -Be 1 -Because 'CLAUDE.md has exactly one Tooling section'

            $keys = @($tooling[0] -split "`r?`n" |
                      Where-Object { $_ -match '^\s*\|' } |
                      ForEach-Object { ($_ -split '\|')[1].Trim().Trim('`') })

            $keys | Should -Contain 'bin\GateRun.psm1'
        }
    }

    Context 'herald owns output shape and nothing else' {
        BeforeAll {
            $script:Herald = Get-Content -Path (Join-Path $script:Root '.claude\skills\herald\SKILL.md') -Raw
        }

        # The shape is on by default, so its rules have to live where they apply unloaded. A rule
        # that exists only in a skill nobody loaded is not in force, and "it is the default" would
        # be a claim rather than a fact. These two pin both halves.
        It 'says the shape is already on without the skill being loaded' {
            $script:Herald | Should -Match '\*\*This shape is the default\. It is already on'
            (ConvertTo-NormalisedText $script:Herald) | Should -Match 'a rule that only exists in an unloaded skill is not in force'
        }

        It 'the rules that must apply unloaded are actually in CLAUDE.md' {
            $hand = Get-Content -Path (Join-Path $script:Root 'CLAUDE.md') -Raw
            $hand | Should -Match 'This shape is \*\*the default and always on\*\*'
            $hand | Should -Match 'Number multi-step work'
            $hand | Should -Match 'Cap a list at five items'
            $hand | Should -Match 'Restate where things stand'
        }

        It 'states that it never suppresses an escalation' {
            $script:Herald | Should -Match 'It never suppresses an escalation'
            $script:Herald | Should -Match 'shaped differently'
        }

        It 'does not relax the hard rules, attribution, or the metaphor boundary' {
            $script:Herald | Should -Match 'It relaxes no hard rule'
            $script:Herald | Should -Match 'never puts an assistant or a model'
            $script:Herald | Should -Match 'metaphor words stay out of anything posted outward'
        }

        It 'says plainly that shaping is not permission to omit' {
            $script:Herald | Should -Match 'Shaping output is not permission to omit'
            $script:Herald | Should -Match 'never shortens a report by leaving out what failed'
        }

        It 'turning it off changes shape only, and does not survive the session' {
            $script:Herald | Should -Match 'only the shape changes'
            $script:Herald | Should -Match 'Every new session starts shaped, because that is the default'
        }

        It 'credits the MIT-licensed source the rules came from' {
            $script:Herald | Should -Match 'github\.com/ayghri/i-have-adhd'
            (Get-Content -Path (Join-Path $script:Root 'LICENSE') -Raw) |
                Should -Match 'i-have-adhd' -Because 'adapted MIT work belongs in the licence, not only in a skill'
        }
    }

    # vigil follows herald exactly, and for the same reason: the pulse is on in every session, so
    # the rule that says so has to live where it applies with no skill loaded. A skill cannot invoke
    # itself at session start and nothing here pretends otherwise.
    Context 'vigil owns the usage pulse and it is on by default' {
        BeforeAll {
            $script:Vigil = Get-Content -Path (Join-Path $script:Root '.claude\skills\vigil\SKILL.md') -Raw
            $script:VigilHand = Get-Content -Path (Join-Path $script:Root 'CLAUDE.md') -Raw
        }

        It 'says the pulse is already on without the skill being loaded' {
            $script:Vigil | Should -Match '\*\*The pulse is the default\. It is already on'
            (ConvertTo-NormalisedText $script:Vigil) | Should -Match 'a rule that only exists in an unloaded skill is not in force'
        }

        It 'the rule that must apply unloaded is actually in CLAUDE.md' {
            Assert-Phrase -Text (Get-HandSection 'Escalation and etiquette') -Where 'CLAUDE.md' `
                -Phrase '**The usage pulse is on by default, so arm it once a session and relay its line as it comes.**'
            Assert-Phrase -Text (Get-HandSection 'Escalation and etiquette') -Where 'CLAUDE.md' `
                -Phrase ('it speaks when something has changed, plus one still-on line after each ' +
                         'full quiet hour, so a silent interval under an hour is it working')
        }

        # A changed-only pulse that died and one with nothing to say both print nothing, and the
        # King read that silence as breakage three times. vigil owns the still-on line; CLAUDE.md
        # points at it. Usage.Tests.ps1 drives the behaviour; these pin the sentences.
        It 'owns the still-on line after a full quiet hour, and says it is not a change' {
            $v = Get-DocText (Join-Path $script:Root '.claude\skills\vigil\SKILL.md')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('**Once a full hour passes with nothing said, the pulse says one still-on ' +
                         'line, then waits another full quiet hour before the next:**')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase 'still on, nothing new since 14:05 - 2 running'
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('**a silent interval under an hour is the pulse working, and an hour with ' +
                         'no line at all is a pulse that has stopped**')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('A still-on line is not a change. It moves only the quiet hour''s clock, ' +
                         'never what the pulse compares against')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase 'It takes no reading of its own'
        }

        # Merged and reported work whose helper still awaited cleanup was counted as running, and a
        # failed liveness read would have read as nothing running. Usage.Tests.ps1 drives both through
        # the code; these pin the rule.
        It 'says running means live right now, and that an unreadable count is unknown' {
            $v = Get-DocText (Join-Path $script:Root '.claude\skills\vigil\SKILL.md')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase '**Running means a helper live right now, never a stage in the record.**'
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('Work merged, reported or failed is left out even while its helper waits ' +
                         'for cleanup')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('**Where liveness cannot be read the line says `running count unknown` and ' +
                         'what could not be read**, never a number and never `nothing running`')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('Where liveness cannot be read but the record holds no unfinished work, ' +
                         'nothing kingshand dispatched can be running, so the line says ' +
                         '`nothing running` and takes no reading.')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase 'many workers are running, `nothing running`, or `running count unknown`'
        }

        # A record never follows a worker through its own work, so the pulse called a worker on its
        # second gate park `starting`. Usage.Tests.ps1 drives the gate read through the code; these
        # pin the rule.
        It 'says a worker on its own work takes its phase from its gate run, and never guesses' {
            $v = Get-DocText (Join-Path $script:Root '.claude\skills\vigil\SKILL.md')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('**A worker still on its own work takes its phase from its own gate run, ' +
                         'never from the stage it was dispatched at.**')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('While the record is at `dispatched` or `implementing`, the gate run on ' +
                         'the worker''s own branch decides')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('**A gate that cannot be read says `phase unreadable`**, never the stage ' +
                         'it replaces.')
            Assert-Phrase -Text $v -Where 'the vigil skill' `
                -Phrase ('a stage it does not recognise is reported as `phase not known`, and a ' +
                         'gate run it cannot read as `phase unreadable`')
        }

        It 'says in CLAUDE.md that silence means a working pulse only for under an hour' {
            $r = Get-HandSection 'Recovery'
            Assert-Phrase -Text $r -Where 'CLAUDE.md recovery' `
                -Phrase ('The pulse can be quiet for up to an hour, so one that has stopped reads ' +
                         'like one with nothing to say until an hour passes with no still-on line')
            Assert-Phrase -Text $r -Where 'CLAUDE.md recovery' `
                -Phrase 'Silence under an hour is the pulse working'
        }

        # THE ONE THAT MATTERS MOST. instructions.md is free prose written by a person, so a script
        # matching a phrase in it is the open-ended scanner the standing criteria forbid - and the
        # test below proves no script does.
        It 'puts the off switch in the King''s own instructions and keeps every script out of it' {
            Assert-Phrase -Text (Get-HandSection 'Escalation and etiquette') -Where 'CLAUDE.md' `
                -Phrase ('**The King turns it off with a line in `instructions.md`, which you read at ' +
                         'session start and obey. The digest prints that file whole; nothing in ' +
                         '`bin\` matches a phrase out of it and nothing may start.**')
            $script:Vigil | Should -Match ('\*\*Nothing in `bin\\` matches a phrase out of ' +
                                           '`instructions\.md`, and nothing may start\.\*\*')
            # Normalised, so re-wrapping the paragraph does not lose the rule the way a raw match
            # does - the sentence has already moved across a line break once.
            Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\vigil\SKILL.md')) `
                -Where 'the vigil skill' -Phrase 'The switch is a person''s word, read by the Hand.'
        }

        # A DELIBERATE EXCEPTION TO STANDING CRITERION 9, and this comment is the naming of it. That
        # criterion rules out a test whose only evidence is that implementation source contains
        # particular text, because matching text proves nothing about behaviour. This test and the
        # one below are the case it cannot cover: the rule they enforce is a prohibition - what no
        # script may DO - and a prohibition has no behavioural surface by construction. There is no
        # call to drive and no output to observe, because the whole assertion is that the call does
        # not exist anywhere. Only the scripts themselves can answer it.
        #
        # The rule is not "never touch the file" - the session-start digest prints it in full, and
        # that is the whole mechanism the off switch depends on. The rule is that nothing MATCHES
        # anything in it, so every line naming that file is checked for a matching operator instead.
        It 'no script under bin\ matches anything out of instructions.md' {
            $matching = '(?<![\w-])(-match|-notmatch|-like|-notlike|-split|-replace|Select-String)(?![\w-])'
            foreach ($f in @(Get-ChildItem (Join-Path $script:Root 'bin') -File -Recurse -Include '*.ps1', '*.psm1')) {
                foreach ($line in @(Get-Content -Path $f.FullName)) {
                    if ($line -notmatch 'instructions\.md|\$InstructionsPath') { continue }
                    $line | Should -Not -Match $matching `
                        -Because "$($f.Name) must never match a phrase out of the King's own instructions"
                }
            }
        }

        # The other half of it, and the second half of the same criterion 9 exception named above.
        # The one script that does read the file hands it to the printer that emits a file whole, so
        # the Hand receives the King's own words rather than a script's reading of them. What is
        # being pinned is again the absence of a reading: SessionStart.Tests.ps1 can watch the
        # digest print the file, but no observable output can show that the route it took was the
        # whole-file printer and not a matcher that happened to agree today.
        It 'the digest prints it in full rather than reading anything out of it' {
            $root = Join-Path $TestDrive 'pulse-off-switch'
            New-Item -ItemType Directory -Force -Path (Join-Path $root 'data') | Out-Null
            $said = 'No usage pulse this session, please - I will ask for it.'
            Set-Content -LiteralPath (Join-Path $root 'instructions.md') -Value $said -Encoding utf8
            $out = & (Join-Path $script:Root 'bin\Get-SessionStart.ps1') -DataPath (Join-Path $root 'data') `
                       -StatePath (Join-Path $root 'state\crew.json') -RegistryPath (Join-Path $root 'data\projects.md') `
                       -BudgetPath (Join-Path $root 'budget') -InstructionsPath (Join-Path $root 'instructions.md') `
                       -VersionPath (Join-Path $root 'VERSION') -QueueRoot $root `
                       -LavishStatePath (Join-Path $root 'lavish.json') -PrereqScript (Join-Path $root 'none.ps1')
            $out.Contains($said) | Should -BeTrue -Because 'the King''s line arrives verbatim'
            $out.Contains('Watch-UsagePulse') |
                Should -BeTrue -Because 'the arming command is printed whatever the file says'
        }

        # The arming pattern is the whole of R-008: a runnable block in the shape muster Step 4
        # already uses, and the same prohibition on an untracked process, which reaches nobody.
        It 'arms the pulse as a harness-tracked background job, with a runnable command' {
            $fences = @(Get-CodeFence (Join-Path $script:Root '.claude\skills\vigil\SKILL.md'))
            @($fences | Where-Object { $_.Contains('Watch-UsagePulse') -and
                                       $_.Contains('Import-Module $env:KINGSHAND_HOME\bin\Usage.psm1') }).Count |
                Should -BeGreaterThan 0 -Because 'the Hand copies the block, so it has to be runnable'
            $script:Vigil | Should -Match ('\*\*A harness-tracked background job, never with `&` and ' +
                                           'never as a detached process\.\*\*')
            $script:Vigil | Should -Match ('Five minutes between pulses by default, and two once a ' +
                                           'reading is at or above 85 percent')
        }

        # The arming used to depend on somebody remembering, and it was not remembered - the pulse
        # stopped at every restart and the stopping was invisible, because a changed-only pulse
        # says nothing when nothing has changed. The digest carries the command now, and the skill
        # says so rather than leaving the reader to discover where it comes from.
        It 'says the digest carries the arming command so nobody has to remember it' {
            $script:Vigil | Should -Match 'One background job per session, armed once at session start'
            $script:Vigil | Should -Match ('\*\*The session-start digest carries that command in its ' +
                                           '`RE-ARM:` section, so arming it is not\s+something anybody ' +
                                           'has to remember\.\*\*')
            $script:Vigil | Should -Match '`CLAUDE\.md`''s Recovery section owns the rule'
        }

        # R-002. A finite count is the bug on a delay: the ticks run out mid-session and what
        # follows is the same silence a healthy pulse produces.
        It 'refuses a finite count and says why half an hour is not a session' {
            $script:Vigil | Should -Match '\*\*No count, ever - it runs until the session ends\.\*\*'
            $script:Vigil | Should -Match ('`-Count 3` at the default cadence is fifteen\s+minutes')
            $script:Vigil | Should -Match ('Any\s+finite count is a promise to go quiet at a moment ' +
                                           'nobody will notice')
        }

        # R-006, and the boundary on it. One line at arming time from the Hand; after that the
        # pulse's own still-on line keeps a quiet hour legible, and the Hand adds nothing.
        It 'asks for one line at arming time and stops there' {
            $script:Vigil | Should -Match '\*\*Say in one line that it is on when you arm it\.\*\*'
            $script:Vigil | Should -Match ('a reader\s+who was never told the pulse started has no ' +
                                           'way to tell the quiet that follows from a pulse that\s+' +
                                           'never ran')
            $script:Vigil | Should -Match ('One line, at arming time, and nothing further from you: ' +
                                           'after that, the pulse''s own\s+still-on line is what ' +
                                           'keeps a quiet hour legible\.')
        }

        It 'pins the line to one line, with the tail as a count' {
            $script:Vigil | Should -Match 'One line, hard cap, however many workers are live'
            $script:Vigil | Should -Match 'the tail becomes a count'
        }

        # The three rules the King set on 2026-10-22 about where the number comes from and when it
        # is read. Usage.Tests.ps1 drives each one through the code; these pin the sentences.
        # The second source was removed on 2026-11-15, so the skill names the probe as the only one
        # and no longer names the tool that used to stand behind it.
        It 'says the probe is the only source and nothing else is asked when it cannot answer' {
            $script:Vigil | Should -Match ('\*\*A one-turn headless probe is the only source, and when ' +
                                           'it cannot answer nothing else is\s+asked\*\*')
            $script:Vigil | Should -Not -Match 'quota-axi'
        }

        It 'says nothing reads a window from 90 percent until it resets but the confirming read' {
            $script:Vigil | Should -Match ('\*\*From 90 percent nothing reads that window\s+again until ' +
                                           'it resets, apart from the one confirming read after it\*\*')
            $script:Vigil | Should -Match 'at least 91% used \(held, session, personal\)'
        }

        It 'says a held window is at the limit whatever threshold a caller passes' {
            $script:Vigil | Should -Match ('\*\*A held window is at the limit whatever the threshold\*\*:\s+' +
                                           'from\s+90 percent the reader does not read it again until ' +
                                           'it resets, so a dispatch is refused on the hold\s+even where ' +
                                           '`-UsageThresholdPercent` is set above')
        }

        It 'says the pulse takes no reading while no worker is running' {
            $script:Vigil | Should -Match '\*\*It takes no reading while no worker is running\*\*'
            $script:Vigil | Should -Match '`usage not read while nothing runs - nothing running`'
        }

        # The two facts a percentage is meaningless without: which window it is about, and which
        # account's pool it measures. Both were learned the hard way and both belong in the line.
        It 'names the driving window and the account, and says why each is there' {
            $script:Vigil | Should -Match ('\*\*Two windows are watched, not one, and the line shows ' +
                                           'both, session first\.\*\*')
            $script:Vigil | Should -Match ('The\s+dispatch refusal still acts on, and names, only the one ' +
                                           'nearer its limit\.')
            $script:Vigil | Should -Match '\*\*The account is named because the reading silently follows it\.\*\*'
            $script:Vigil | Should -Match 'Two readings either side of a switch are never\s+compared'
        }

        # The line's three shapes for a current reading. Usage.Tests.ps1 drives each through the
        # reader; these pin what the King is told the line looks like, so the two cannot part.
        It 'shows equal windows once and an unreadable window as unreadable, never omitted' {
            $script:Vigil | Should -Match '3% session / 62% week \(personal\) - 2 running:'
            $script:Vigil | Should -Match '\*\*Two windows at the same figure are said once, naming both\*\*'
            $script:Vigil | Should -Match '`5% session and week \(personal\)`'
            $script:Vigil | Should -Match '\*\*A window that cannot be read stays in the line as unreadable\*\*'
            $script:Vigil | Should -Match '`3% session / week unreadable\s+\(personal\)`'
            $script:Vigil | Should -Match 'It is never left out, because a line missing one window'
            $script:Vigil | Should -Match '\*\*A\s+floor names only the window it bounds\*\*'
        }

        # THE FAILURE THAT PUT A FOUR-TIMES-UNDERSTATED NUMBER IN FRONT OF THE KING. A reading from
        # an earlier moment looked exactly like a current one, so the skill has to say what a floor
        # is and that it is never a measurement. The hold is the one reading that carries one now.
        It 'says a held reading is a floor, rounded down, and never a measurement' {
            $script:Vigil | Should -Match '\*\*A held reading is said as a floor, never as a measurement'
            $script:Vigil | Should -Match 'said as "at least" and rounded down'
            $script:Vigil | Should -Match 'the refusal compares the exact figure, never the rounded one'
        }

        It 'never invents a percentage or a phase, and never narrates' {
            $script:Vigil | Should -Match 'It never invents a percentage'
            $script:Vigil | Should -Match 'It never invents a phase'
            $script:Vigil | Should -Match ('apart from the still-on line below, it never speaks ' +
                                           'when\s+nothing has changed')
        }

        It 'states the refusal near the limit and that it fails open' {
            $script:Vigil | Should -Match 'Dispatch refuses a new worker once the usage window is 90 percent spent'
            $script:Vigil | Should -Match '\*\*It fails open on a reading nobody could take, deliberately\.\*\*'
            $script:Vigil | Should -Match 'must never make kingshand undispatchable'
        }

        # THE SKILL IS THE HAND'S ONLY LOADED REFERENCE FOR EXPLAINING A REFUSAL. It once said an
        # unknown reading always warns and dispatches, and that a dispatch is never blocked on an
        # unreadable reading - so a refusal on a floor would have been relayed to the King with the
        # opposite reason. The cases that genuinely fail open are still named as failing open; the
        # held window is named apart from them.
        It 'names the held window as the one unknown that still refuses' {
            $script:Vigil | Should -Match ('\*\*A held window is the one unknown that still refuses, and ' +
                                           'it refuses on its floor rather than on\s+a number\.\*\*')
            $script:Vigil | Should -Match 'Only the first ever refuses\s+\*\*as a measurement\*\*'
            $script:Vigil | Should -Match ('When the probe cannot answer - no\s+Claude Code to run, a ' +
                                           'turn that did not finish in time, or an answer that would ' +
                                           'not parse - it\s+warns and dispatches anyway')
            $script:Vigil | Should -Not -Match 'It never blocks a dispatch on an unreadable reading'
        }

        # The threshold is a number the dispatcher carries and prose in two documents, which is
        # exactly how a contract drifts. Held from both ends, and neither end reads the other's
        # source: the number itself is pinned by behaviour in Dispatch-Worker.Tests.ps1, which
        # dispatches at 89 and refuses at 90 without passing a threshold at all, so changing the
        # default fails there. This half is the documents, so changing what the King is told fails
        # here. Move either alone and one of the two goes red.
        It 'tells the King the same 90 percent the dispatcher is pinned to' {
            $script:Vigil | Should -Match 'usage window is 90 percent spent'
            (Get-Content -Path (Join-Path $script:Root 'docs\2026-09-05-usage-window-watch.md') -Raw) |
                Should -Match 'window is 90 percent spent'
        }

        It 'keeps accounts and auto-resume out of it' {
            $script:Vigil | Should -Match ('\*\*It never switches accounts and never reads a ' +
                                           'credential\.\*\*')
            $script:Vigil | Should -Match 'reads the active account''s \*name\*'
            $script:Vigil | Should -Match '\*\*It never resumes work when the window resets\.\*\*'
            $script:Vigil | Should -Match 'It relaxes no hard rule'
        }

        # The last two clauses are the two lines the Hand is holding at the moment a refusal fires,
        # and both used to state only the fail-open half. A refusal on a floor would then have
        # been relayed with the opposite reason - the same failure already fixed inside the skill
        # body, one level up. The body owns the reasoning; these two only have to name both halves.
        It 'is reachable from CLAUDE.md by a stated condition, the way herald is' {
            $skills = Get-HandSection 'Skills'
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase ('`vigil` owns the usage pulse, and that pulse is **on by default in every ' +
                         'session**')
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase 'Load it only to change that'
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase ('the dispatch refusal near the limit, which fails open on a reading that ' +
                         'could not be taken - a window held at its limit is the one thing that ' +
                         'still refuses with no current reading behind it')
            $description = (Get-Frontmatter (Join-Path $script:Root '.claude\skills\vigil\SKILL.md'))['description']
            Assert-Phrase -Text $description -Where "vigil's frontmatter" `
                -Phrase ('why a usage reading that could not be taken never blocks one, and why a ' +
                         'window held at its limit still does')
        }

        # muster carries the same two halves where the Hand reads the dispatch refusals, and points
        # at vigil for the reason rather than restating it.
        It 'names the held window as the one exception in muster''s dispatch refusals' {
            $muster = Get-Content -Path (Join-Path $script:Root '.claude\skills\muster\SKILL.md') -Raw
            $muster | Should -Match ('The one exception is a window held at its\s+limit, which ' +
                                     'refuses with no current reading behind it - `vigil` owns why')
        }

        It 'gives the usage reader its own owner in the tooling table' {
            Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
                -Phrase ('| `bin\Usage.psm1` | how much of the current usage window is spent, and the ' +
                         'one-line pulse: three answers where a percentage that could not be read is ' +
                         'never a number, a baseline held in memory and written nowhere, and the ' +
                         'pulse on its timer |')
        }

        It 'says the pulse owns no file, among what the Hand owns' {
            Assert-Phrase -Text (Get-HandSection 'What you own') -Where 'CLAUDE.md' `
                -Phrase ('The usage pulse owns no file at all. What it last said lives in the ' +
                         'background job that is pulsing, for as long as that job runs')
        }

        # The reader does keep one file, and it is named among what the Hand owns so nobody takes
        # it for debris - or takes the pulse's rule above for a rule about the whole module.
        It 'names the usage reader''s gate file and its one writer, among what the Hand owns' {
            Assert-Phrase -Text (Get-HandSection 'What you own') -Where 'CLAUDE.md' `
                -Phrase ('`state\usage-gate.json` - the usage reader''s record across processes: the ' +
                         'hold on a window read at 90 percent, and the last few readings. Written ' +
                         'only by `bin\Usage.psm1`, which refuses any file there that is not its own ' +
                         'record.')
        }
    }

    # parley is the inverse of herald and vigil and the tests have to hold that difference: it is
    # OFF by default, so its rules belong in the skill rather than in CLAUDE.md, and the only thing
    # CLAUDE.md owes is the trigger that loads it. Everything below pins one of two things - a rule
    # the mode adds, or a rule it deliberately leaves standing. The second half is the half that
    # matters: a quick mode whose safety rules quietly go missing is the exact failure it was
    # written against, and nothing but these assertions would notice the sentence being deleted.
    Context 'parley shortens the ceremony and leaves every safety rule standing' {
        BeforeAll {
            $script:ParleyPath = Join-Path $script:Root '.claude\skills\parley\SKILL.md'
            $script:Parley     = Get-DocText $script:ParleyPath
            $script:ParleyRaw  = Get-Content -Path $script:ParleyPath -Raw
        }

        It 'has frontmatter that parses, with a name and a version' {
            $fm = Get-Frontmatter $script:ParleyPath
            $fm['name']    | Should -Be 'parley' -Because 'the frontmatter name must match the skill directory'
            $fm['version'] | Should -Be '1.0.0'
            $fm['description'].Length |
                Should -BeGreaterThan 40 -Because 'the description is the trigger, and it must name the situation'
        }

        # The whole point of the mode is that two words turn it on, so the King's own words are the
        # triggers. A skill reached only by typing its name would be reached by nobody: nothing in
        # the spec ever has him saying "parley".
        It 'the description carries the natural-language trigger <trigger>' -ForEach @(
            @{ trigger = '"quick chat"' }
            @{ trigger = '"quick question"' }
            @{ trigger = '"quick q"' }
            @{ trigger = '"short"' }
            @{ trigger = '"quick mode"' }
        ) {
            $description = (Get-Frontmatter $script:ParleyPath)['description']
            $description.Contains($trigger) |
                Should -BeTrue -Because "he types two words, so $trigger must fire the skill"
        }

        It 'says it is off by default, and why its rules need no home in CLAUDE.md' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Parley is off by default, and nothing turns it on but the King''s own word.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('the mode begins when this file is loaded and ends when the exchange does, ' +
                         'so there is no moment when parley is in force and this file is not in hand')
        }

        # THE CORRECTION. The Hand described this as herald being off and the King corrected it the
        # same day. A skill that loses this sentence gets rebuilt as a suspension of the output
        # rules rather than a ceiling on top of them.
        It 'states that herald is not turned off, and quotes the correction' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**`herald` is not turned off.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '"no herald still apply to output, its just output is of 1-2 lines max."'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Parley is a length ceiling on top of those rules and replaces none of ' +
                         'them.**')
            # The Assert-Phrase checks above carry the real weight - they fail the moment the
            # sentence is deleted. This negative guard is only here to catch a rewrite that says
            # the same wrong thing in different words, so it covers the phrasings a suspension
            # would actually be written in rather than the single one that was corrected.
            foreach ($suspension in @(
                '(?i)herald[^.\n]{0,12}\bis (turned off|off|suspended|disabled|paused|dropped)\b'
                '(?i)herald[^.\n]{0,12}\b(does not|doesn''t|no longer) (apply|applies|hold|holds)\b'
                '(?i)herald[^.\n]{0,12}\bis (not in force|set aside|waived|lifted)\b'
                '(?i)(suspends|turns off|disables|waives|sets aside|lifts) `?herald'
            )) {
                $script:ParleyRaw |
                    Should -Not -Match $suspension -Because 'the correction settled it the other way'
            }
        }

        It 'caps the reply and turns rendering off without letting either eat a decision' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Replies are capped at one or two lines.** One line is the target, two sentences the ceiling.'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Nothing renders.** No review surface at all while parley is on. Work that ' +
                         'genuinely needs one ends the mode instead')
        }

        # R-004, and the section this whole Context exists for. Each of these is a rule somebody
        # could read the mode's brevity as permission to drop.
        It 'names hard rules 1, 2 and 3 as holding inside the mode' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Hard rule 1 holds at any size.** The Hand writes no project code in ' +
                         'parley - not a typo, not a string, not one character.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Hard rule 2 holds.** Nothing reaches a server without his word.'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Hard rule 3 holds.**'
        }

        It 'keeps the landing gate, the public-repository boundary and the standing criteria' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The landing gate happens.** It is a line in chat rather than a rendered ' +
                         'page, and it is still asked and still his to answer.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**The public-repository boundary holds.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The standing criteria still apply** to whatever a worker delivers. They ' +
                         'are self-reported rather than gate-checked')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'Parley changes how much is written, never who decides.'
        }

        # His instruction is the authorisation under hard rule 2, which is exactly why the step
        # boundary is load-bearing rather than tidy: reading one instruction as covering the next
        # step is taking authority he did not give.
        It 'does the step asked and nothing after it' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Do exactly the step asked, and stop.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('an instruction to commit is not an instruction to push')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('"Commit and push" means commit and push, not also open a pull request.')
        }

        It 'turns a doubt into a suggestion without letting it swallow the floors' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**say so in a line and carry on with what was asked.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**A floor still stops, and still says why.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'Parley removes hesitation, never a refusal.'
        }

        # muster Step 2 owns what a brief must contain and this mode adds no second copy of that
        # contract. What it adds is which of Step 2's own blocks a quick dispatch takes.
        It 'writes the brief through muster Step 2 rather than a contract of its own' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Write the brief through `muster` Step 2, short.** Step 2 owns what a brief ' +
                         'must contain and this mode adds no second contract')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Where the task resolves to `no-mistakes`, take Step 2''s `direct-PR` ' +
                         'Done-means block and skip Step 1b.**')
            # muster Step 1 warns against taking $proj.mode at face value, and keying this on
            # registration missed no-mistakes-prod-only entirely - aegis-manager is the live case,
            # where product-facing work resolves to no-mistakes off a differently named rawMode.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('Key this on the task''s resolved mode from `muster` Step 1, never on how ' +
                         'the project is registered: a `no-mistakes-prod-only` project resolves to ' +
                         '`no-mistakes` on product-facing work and this bullet fires there too')
            # Hard rule 2, not a preference. The direct-PR block's delivery bullet pushes and opens
            # a pull request, so borrowing that block without its yolo-off hold sends work to a
            # server before the landing gate is ever asked.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**You take that block with its conditions, never stripped of them.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('Step 2''s own section "With `yolo` off, a push-capable block stops before ' +
                         'anything leaves the machine" applies unchanged, and the substitution to ' +
                         'make is its `direct-PR` one, because the `direct-PR` block is what this ' +
                         'dispatch took')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**So with `yolo` off the work stops on the branch**, nothing goes to a ' +
                         'server, and the push is asked for afterwards as a line in chat like every ' +
                         'other parley gate.')
        }

        # The marker is the durable half of the mode. Everything else about parley lives in the
        # session and is allowed to be forgotten; a brief written with no review gate is on disk
        # and outlives it, so the rule against merging that run has to be on disk with it. Pin the
        # exact sentence, because it is copied verbatim into every parley brief and read by a Hand
        # that may never have heard of parley.
        It 'writes a durable no-gate marker into the brief and the report' {
            # Scoped to where a gate was actually given up. Written unconditionally it revoked a
            # +merge the King granted on direct-PR and local-only work, which runs no review gate
            # outside parley either - a safety reduction reported where none occurred.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Where the task resolves to `no-mistakes`, and only there, write the ' +
                         'no-gate marker.**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**On a task resolved to `direct-PR`, `local-only` or `review-only`, write no marker at ' +
                         'all**: those modes run no review gate in normal mode either, so parley ' +
                         'subtracted nothing and a `+merge` the King granted stands exactly as he ' +
                         'granted it.')
            # Each shape stands alone, stated positively. The lead-in once said one copy "does not
            # work" without the other, which told a Hand that a brief-only marker did not count -
            # and the brief's copy is exactly the one that has to stand alone, because the worker
            # is the half that may not comply.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('Where it is written, it takes **two shapes, because the two files take ' +
                         'different shapes** - and **each shape stands on its own**: either file ' +
                         'carrying the token is enough for Step 7''s floor to refuse.')
            $script:Parley.Contains('one without the other does not work') |
                Should -BeFalse -Because 'a brief-only marker still refuses the merge'
            # One shape per file. The report's copy keeps its heading; the brief's cannot have one,
            # because ## Requirements is a bullet list and a heading ends the section early.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**In the brief''s `## Requirements`, as one `-` bullet and no heading** - ' +
                         'that section is a bullet list, and a heading dropped into it ends the ' +
                         'section early')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**In `report.md`, the same prose under its own `## No review gate` ' +
                         'heading.**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('PARLEY DISPATCH - NO REVIEW GATE RAN. Nothing has established that this ' +
                         'run is safe to merge, so it must not be merged on the forge whatever this ' +
                         'project''s registry entry declares. Landing on a branch or opening a pull ' +
                         'request is unaffected.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**A brief without that bullet is a parley brief written wrong, and so is a ' +
                         'brief that carries it in `## Requirements` and never asks the worker to ' +
                         'reproduce it in `report.md`.**')
            # Which copy carries the weight. The brief's is beyond the worker's reach, so the floor
            # still fires on a run whose worker never wrote its own.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The brief''s copy is the durable one** - the Hand writes it before any ' +
                         'worker exists and nothing a worker does can touch it - **and the report''s ' +
                         'copy is corroboration**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'Step 7''s floor reads both and refuses on either.'
            # The honest half: nothing makes a worker comply, so the skill says what to do when one
            # has not rather than implying the report is the only evidence.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**The gap that remains, named rather than papered over.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**A parley dispatch whose `report.md` lacks the line is a report to query, ' +
                         'never a run to merge**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'A skipped gate nobody can see afterwards is the failure mode'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**It says what it means and what it forbids rather than setting a flag**, ' +
                         'because the Hand that reads it next may have never heard of parley')
            # The floor is a literal match, so a tidy-up of the marker's wording is a silent
            # disarm. The skill has to say that where the wording is.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Do not reword or respell that first line.** `muster` Step 7''s floor ' +
                         'matches `PARLEY DISPATCH - NO REVIEW GATE RAN.` literally, so a paraphrase ' +
                         'disarms the floor silently, and it must be spelled identically in both ' +
                         'shapes.')
            # The floor matches by position too, so moving the line disarms it as surely.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Do not move it either: the token opens a line, bare or after `- `, inside ' +
                         'the brief''s `## Requirements` or the report''s `## No review gate`, and ' +
                         'nowhere else counts.**')
        }

        # The mechanism is one literal token crossing a skill boundary: parley writes it, Step 7
        # matches it. Spelled two ways it fails silently and open, which is the defect this token
        # replaced an open-ended prose match to avoid. Nothing else would notice them drifting.
        It 'spells the marker token identically in parley and in muster Step 7' {
            $token = 'PARLEY DISPATCH - NO REVIEW GATE RAN.'
            $step  = Get-MusterStep 'Step 7 - Gate two'
            $script:Parley.Contains($token) |
                Should -BeTrue -Because 'parley writes the line the floor matches'
            $step.Contains($token) |
                Should -BeTrue -Because 'Step 7 must match the same line parley writes'
            # Anchored to the two places that have to agree: the marker block parley hands the
            # worker, and parley's own account of what Step 7 matches.
            ([regex]::Matches($script:Parley, [regex]::Escape($token))).Count |
                Should -BeGreaterOrEqual 2 -Because 'the marker block and the Step 7 cross-reference both carry it'
            # The block parley hands the Hand, written where parley says to write it, is what the
            # floor's reader finds. A respelling or a reshaped block that the reader misses fails here.
            $block = @(Get-CodeFence $script:ParleyPath | Where-Object { $_.Contains($token) })
            $block.Count | Should -Be 1 -Because 'parley carries one marker block'
            $lines = @($block[0] -split "`r?`n" | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
            Import-Module (Join-Path $script:Root 'bin\NightsWatch.psm1')
            $p = Join-Path $TestDrive 'parley-brief.md'
            Set-Content -LiteralPath $p -Value (@('# T-1', '', '## Requirements') + $lines[0])
            Test-WatchParleyMarker -Path $p -Kind 'brief' |
                Should -Be 'MARKER' -Because 'the line parley writes is the line the floor reads'
        }

        # Criterion 5: the refusal is stated in full in Step 7 and parley carries the reason plus a
        # pointer. Pin both halves - a rule restated in two places drifts, and a rule stated only
        # here would be lost the moment the mode is forgotten.
        It 'never merges a parley dispatch, and leaves the refusal to Step 7 to own' {
            # Scoped to the marker, because the marker is scoped to where a gate was skipped.
            # Stated absolutely it foreclosed merges on work parley took nothing away from.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**A parley dispatch that carries the marker is never merged on the forge, ' +
                         'whatever `+merge` declares** - a gate that would have run did not, so ' +
                         'nothing has established that the run is safe to merge.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('a dispatch resolved to `direct-PR`, `local-only` or `review-only` carries none, gave up ' +
                         'nothing, and merges exactly as it would outside parley')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '`muster` Step 7 owns the refusal and states it in full'
        }

        # Rendering a gate becomes a line in chat; a gate never becomes no gate. The dispatch gate
        # is the one most easily lost - `yolo` off is the default across the registry, and the
        # mode's own "nothing renders" rule reads like permission to drop it.
        It 'keeps the dispatch gate, as a line in chat rather than a rendered page' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The dispatch gate happens.** Wherever `yolo` is off - the default across ' +
                         'most of the registry - `muster` Step 3 is still asked and still his to ' +
                         'answer, as a line in chat rather than a rendered page, and nothing is ' +
                         'dispatched until he answers it.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Parley shortens how a gate is presented; it never removes one.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Gate the dispatch wherever `yolo` is off, before anything is dispatched.** ' +
                         '`muster` Step 3 is not skipped in parley')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'only his answer to that line is consent to dispatch'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Where a dispatch cannot be judged from a line in chat it is not quick**')
        }

        # "waiting for agent off" is about the Hand holding the exchange open, never about leaving a
        # worker unwatched - that would be the restart failure CLAUDE.md's Recovery section exists
        # to prevent, arriving by a different door.
        It 'does not hold the exchange open, and still arms the worker''s wait' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**Do not wait.** Arm the worker''s wait exactly as `muster` Step 4 requires - ' +
                         'a worker nobody is watching is the failure `CLAUDE.md`''s Recovery section ' +
                         'exists to prevent')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'Parley does not hold an exchange open on a worker.'
        }

        It 'carries his word on the review gate and the cost of taking it' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '"no review gate in quick mode."'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'given after being told plainly that this is a safety reduction on a project registered to have one'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'a fatal-return path that would have blocked a poll forever'
        }

        It 'keeps the landing gate, the criteria and hard rule 1 apart from the review gate' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The landing gate is untouched.** The review gate is the automated ' +
                         'reviewer; the landing gate is the King saying a push may happen.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Hard rule 1 is untouched.** The worker writes the code.'
        }

        # The shape standing criterion 13 asks for. The gate is absent from the brief rather than
        # abandoned mid-run, which is the same answer --skip ci gave: a constraint that must hold
        # while an agent sits inside a long call is carried by a flag, never by a sentence.
        It 'removes the gate by not asking for it rather than by stopping a running one' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The gate is removed by never asking for it, never by stopping one that is ' +
                         'running.**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('an agent inside that call is watching a step and is not reading anything ' +
                         'telling it to stop')
        }

        It 'ends at the first thing that is not quick, on his word, or with the session' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**It ends at the first thing that is not quick**, announced in one line rather than silently.'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**It ends when he says so** - "normal mode", "done", "off", or asking for the long version.'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**It ends with the session.** Parley is held in this session''s own context ' +
                         'and nothing is written to `state\` to carry it further.')
        }

        It 'states the test for what counts as not quick' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('Can every mandatory section of the brief be filled honestly in a line or two ' +
                         'each, and can the King judge the landing from one line in chat?')
        }

        # Session-scoped was a real choice with a durable flag as the alternative, and the argument
        # is which way each one fails. Pinning it stops the flag being added later as an obvious
        # improvement.
        It 'argues session-scoped against a durable flag, on which way each fails' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Session-scoped is a decision and it fails safe.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('a flag outliving the burst leaves the Hand in reduced ceremony over work ' +
                         'nobody called quick')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**Forgetting parley is the one failure this mode is allowed to have**'
            # Both halves, and the second half is the correction: the claim was true for ceremony
            # and false for a dispatch already on disk. Deleting the qualification restores a
            # stated safety property that does not hold.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**That holds for ceremony and not for work already dispatched**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('That is why the no-gate marker is written into the brief and carried into ' +
                         'the `report.md` rather than held in mind, and why `muster` Step 7''s floor ' +
                         'reads it instead of trusting anyone''s memory: the constraint is attached ' +
                         'to the work, not to the session.')
        }

        # The honest half. Three of the four rules have a mechanism; the exit has none, and saying
        # so is worth more than a mechanism invented to fill the line.
        It 'says what enforces each rule, including where the answer is nothing' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**The exit conditions are enforced by nothing at all.**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('That is accepted rather than fixed, because the failure runs the safe way ' +
                         'for ceremony')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('That is the `--skip ci` shape rather than the fifteen-minutes-in-a-brief shape.')
            # The honest answer changed for one rule: the no-merge rule now has a mechanism, and
            # the exit is the only thing left with none. Saying the exit fails safe without saying
            # what it does not cover is the claim that was wrong.
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('The no-merge rule on a parley dispatch is enforced by `muster` Step 7''s ' +
                         'floor, which matches the line `PARLEY DISPATCH - NO REVIEW GATE RAN.` in ' +
                         'the brief or in the worker''s `report.md` - **either one is enough** - and ' +
                         'refuses the merge wherever it finds it in the position this skill writes it.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('It bites only where a gate was actually given up, because that is the only ' +
                         'place the marker is written.')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '**The marker is durable and the memory of the mode is not**'
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**It does not run the safe way for a dispatch already in flight**, which is ' +
                         'what the marker and the Step 7 floor above are for.')
        }

        # He was offered a bounded override of hard rule 1 and declined it for simplicity, which is
        # the detail that makes it worth recording: a better-guarded version is the same proposal.
        It 'records the declined override so nobody rebuilds it' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('"we are complicating, agent does the code writing, not you, no to hard rule 1 ' +
                         'pass.. we will follow it, its just sub agent will be quick to do it rather ' +
                         'than taking its sweet time."')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**The reason was simplicity rather than an objection to any particular ' +
                         'safeguard, so a better-guarded version of the same idea is the same idea.** ' +
                         'Do not rebuild it.')
        }

        It 'keeps the warm worker explicitly out of scope' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase 'It is deliberately not built here and not designed for.'
        }

        # Rule 5's exception list is closed and always loaded, so a mode that renders nothing has
        # to appear in it. Without the clause a Hand meets a hard rule and a loaded skill telling
        # it opposite things about the one action parley most changes.
        It 'is admitted by CLAUDE.md rule 5 rather than contradicting it' {
            Assert-Phrase -Text (Get-HandSection 'Hard rules') -Where 'CLAUDE.md rule 5' `
                -Phrase ('Give it up only when they ask for the long version, when the surface is ' +
                         'unreachable, or while `parley` is loaded, which turns every gate into a ' +
                         'line in chat and owns that exception in full.')
        }

        # Rule 5's exception is in CLAUDE.md, but the two steps that actually PRESENT a gate are
        # what a Hand executes - and Step 7 forbade the chat form in as many words. A rule and the
        # step implementing it disagreeing sends every yolo-off quick dispatch out of the mode,
        # which is most of the registry.
        It 'the two muster gate steps carry the same exception rather than contradicting rule 5' {
            $three = Get-MusterStep 'Step 3 - Gate one'
            Assert-Phrase -Text $three -Where 'muster Step 3' `
                -Phrase ('**While `parley` is loaded, this gate is asked as a line in chat rather ' +
                         'than rendered.** That is hard rule 5''s own exception and `parley` owns ' +
                         'it in full')
            Assert-Phrase -Text $three -Where 'muster Step 3' `
                -Phrase ('The gate is not skipped and the approval is not assumed - what changes is ' +
                         'the surface.')
            $seven = Get-MusterStep 'Step 7 - Gate two'
            Assert-Phrase -Text $seven -Where 'the landing gate' `
                -Phrase ('**The one exception to rendering is `parley`, and it is hard rule 5''s ' +
                         'own.**')
            # The prohibition is qualified rather than left standing against the mode, and the
            # authority it guards is named as unmoved.
            Assert-Phrase -Text $seven -Where 'the landing gate' `
                -Phrase ('"Do not summarise a diff into chat and ask for a yes" forbids a chat ' +
                         'summary standing in for a gate nobody rendered; it does not forbid the ' +
                         'gate itself being asked in chat while that mode is on.')
            Assert-Phrase -Text $seven -Where 'the landing gate' `
                -Phrase ('the gate is still held before the push, every floor above still holds, ' +
                         'and only the user''s own answer lands the work')
            # Both steps send work that cannot be judged from a line back to the rendered form
            # rather than shrinking the decision to fit the mode.
            foreach ($step in @($three, $seven)) {
                $step.Contains('rather than shrink the decision to fit') |
                    Should -BeTrue -Because 'work too big for a line ends the mode, it does not shrink the gate'
            }
        }

        # "normal mode" was a documented trigger for two skills and neither named the other, so the
        # same words could be read as ending parley or as turning herald's shape off while the
        # one-or-two-line ceiling stayed in force - capped replies immediately after asking for
        # fuller prose. The innermost active mode claims the phrase, and both skills say so.
        It 'settles "normal mode" between parley and herald, in both files' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('**"normal mode" ends parley and leaves `herald` exactly as it was.** That ' +
                         'phrase is also `herald`''s own off switch, and **the innermost active mode ' +
                         'claims it**')
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase ('while parley is loaded it ends parley and herald''s shape carries on ' +
                         'untouched, and with parley off it goes wherever `fief`''s ' +
                         '`## Fief and parley together` sends it - to `herald` when no `fief` ' +
                         'session is in force.')
            $herald = Get-DocText (Join-Path $script:Root '.claude\skills\herald\SKILL.md')
            Assert-Phrase -Text $herald -Where 'the herald skill' `
                -Phrase ('**While `parley` is loaded, "normal mode" is parley''s phrase and not this ' +
                         'one.**')
            Assert-Phrase -Text $herald -Where 'the herald skill' `
                -Phrase 'With neither in force, it turns the shape off exactly as above.'
            # The reasoning, in both, because a bare precedence rule is the thing a later edit
            # reverses as an inconsistency.
            foreach ($text in @($script:Parley, $herald)) {
                $text.Contains('wants the ordinary Hand back') |
                    Should -BeTrue -Because 'the phrase means the ordinary Hand, not herald switched off'
            }
            # CLAUDE.md sends the reader to herald on that phrase, so it must not now contradict.
            Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'the CLAUDE.md Skills section' `
                -Phrase ('while `parley` is loaded "normal mode" ends parley instead and this shape ' +
                         'is untouched, which both skills state')
        }

        It 'is reachable from CLAUDE.md by a stated condition, and named off by default there' {
            $skills = Get-HandSection 'Skills'
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase ('`parley` is the quick-exchange mode for small work, and unlike `herald` and ' +
                         '`vigil` it is **off by default**')
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase ('nothing turns it on but the King''s own word - "quick chat", "quick ' +
                         'question", "quick q", "short", "quick mode"')
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase ('renders nothing - so the landing gate inside it is a line in chat rather ' +
                         'than a page')
            Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
                -Phrase '**It changes ceremony and never authority**'
        }

        # The design note is where the rejected alternatives live, per statute's placement tree. A
        # cross-reference that names a file which is not there is worse than none.
        It 'points at a design note that exists' {
            Assert-Phrase -Text $script:Parley -Where 'the parley skill' `
                -Phrase '`docs\2026-09-25-parley-quick-mode.md` records both decisions and why.'
            Test-Path -LiteralPath (Join-Path $script:Root 'docs\2026-09-25-parley-quick-mode.md') |
                Should -BeTrue -Because 'the skill names it as the record of what was rejected'
        }
    }

    It 'every skill directory lives under .claude\skills\' {
        $skills = @(Get-ChildItem (Join-Path $script:Root '.claude\skills') -Directory)
        $skills.Count | Should -Be 21 -Because 'twenty skills plus setup, all project-local'
        @($skills.Name) | Should -Contain 'herald' -Because 'output shape has an owner the user can turn on'
        foreach ($s in $skills) {
            Test-Path -LiteralPath (Join-Path $s.FullName 'SKILL.md') |
                Should -BeTrue -Because "$($s.Name) must carry a SKILL.md"
        }

        # setup's overview spells out how many skills sit beside it, and that number went stale
        # twice as skills were added because nothing checked it. Derive it from the directories so
        # the next skill fails here instead of leaving the prose quietly wrong.
        $words = @{
            14 = 'fourteen'; 15 = 'fifteen'; 16 = 'sixteen';   17 = 'seventeen'
            18 = 'eighteen'; 19 = 'nineteen'; 20 = 'twenty'
        }
        $others = $skills.Count - 1
        $words.ContainsKey($others) |
            Should -BeTrue -Because "setup writes the count in words, so $others needs one listed here"
        $setup = Get-Content -Path (Join-Path $script:Root '.claude\skills\setup\SKILL.md') -Raw
        $setup.Contains("beside the other $($words[$others])") |
            Should -BeTrue -Because "setup says how many skills sit beside it, and there are $others"
    }

    It 'no script creates a junction or a symlink' {
        foreach ($f in $script:AllSource) {
            $text = Get-Content -Path $f.FullName -Raw
            $text.Contains('-ItemType Junction') |
                Should -BeFalse -Because "$($f.Name) must not link anything into the user's profile"
            $text.Contains('-ItemType SymbolicLink') |
                Should -BeFalse -Because "$($f.Name) must not link anything into the user's profile"
        }
    }

    # The accounts directory holds the credential blobs the King's own switch script moves between,
    # and the usage reader may know which account is active and nothing else about it. Named files rather than a general pattern, because the risk is specific.
    It 'the usage reader never goes near a credential file' {
        $usage = Get-Content -Path (Join-Path $script:Root 'bin\Usage.psm1') -Raw
        foreach ($forbidden in @('.credentials.json', 'accessToken', 'refreshToken',
                                 'claude-account.ps1')) {
            $usage.Contains($forbidden) |
                Should -BeFalse -Because "the usage reader reads a name, never $forbidden"
        }
        # One file, and it is only ever read. A write anywhere near that directory is the failure.
        ($usage -match '(?m)(Set-Content|Out-File|Remove-Item)[^\r\n]*accounts') |
            Should -BeFalse -Because 'the account name is read and never written'
    }

    It 'install.ps1 has no Skills step and no -SkipSkills switch' {
        $script:InstallText.Contains('SkipSkills') |
            Should -BeFalse -Because 'the switch existed only to opt out of the junctions'
        $script:InstallText.Contains("Write-Step 'Skills'") |
            Should -BeFalse -Because 'there is no skills step left to run'
    }

    It 'install.ps1 says in its header that it writes nothing outside this repository' {
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'the install.ps1 header' `
            -Phrase ('The skills live in this repository''s own `.claude\skills\`, so nothing is ' +
                     'linked into `~\.claude\skills\` and a Claude Code session in any other ' +
                     'directory is unaffected.')
    }

    # This used to pin "except the two user environment variables". That claim became false the
    # moment install.ps1 started writing the global gitignore line, so the claim was corrected
    # rather than the write hidden - a header promising less than the script does is worse than no
    # promise at all, because it is the thing a reader checks instead of reading the code. The
    # count is pinned deliberately: adding a fourth write without saying so fails here.
    It 'install.ps1 names all four things it writes outside this repository, and the README agrees' {
        Assert-Phrase -Text (Get-DocText $script:InstallPs1) -Where 'the install.ps1 header' `
            -Phrase ('It writes at most four things outside this repository, and names each one as ' +
                     'it does it: on Windows the two user environment variables KINGSHAND_HOME and ' +
                     'LAVISH_AXI_PORT, the lines `.claude/worktrees/` and ' +
                     '`.claude/settings.local.json` in your global gitignore, and - only on a ' +
                     'Windows machine where Claude Code resolves to npm''s claude.cmd wrapper - the ' +
                     'real claude.exe put first on your user PATH. macOS and Linux have no user ' +
                     'environment variables, so there the same two values go into the `env` block ' +
                     'of this repository''s own gitignored `.claude/settings.local.json`')

        $readme = Get-DocText (Join-Path $script:Root 'README.md')
        Assert-Phrase -Text $readme -Where 'the README Layout block' `
            -Phrase ('writes at most four things outside this repository: KINGSHAND_HOME, ' +
                     'LAVISH_AXI_PORT, two lines in your global gitignore, and claude.exe ahead of ' +
                     'npm''s wrapper on PATH when your machine only has the wrapper')
        $readme.Contains('writes nothing outside this repository except KINGSHAND_HOME') |
            Should -BeFalse -Because 'the installer writes more than that, and the README must not deny it'
        $readme.Contains('writes exactly three things outside this repository') |
            Should -BeFalse -Because 'the count moved to four and the README must not still say three'
    }

    It 'the setup skill tells the user about the writes before they happen' {
        $setup = Get-DocText $script:SetupMd
        Assert-Phrase -Text $setup -Where 'the setup skill' `
            -Phrase ('Say too that it adds two lines, `.claude/worktrees/` and ' +
                     '`.claude/settings.local.json`, to their global gitignore, because workers ' +
                     'run inside their own repositories')
        Assert-Phrase -Text $setup -Where 'the setup skill' `
            -Phrase ('And say, only when it actually happens, that it put `claude.exe` ahead of ' +
                     'npm''s `claude.cmd` on their PATH')
    }
}


# ---------------------------------------------------------------------------------------------
# Leftover vocabulary from the tool this was rebuilt from.
#
# "crew" reached a user through a rendered review surface - "nothing can be dispatched into a
# project the crew does not know about". Kingshand's words are King, Hand and the King's men; crew
# belongs to the predecessor and to nothing here. Prose drifts, and the only thing that catches it
# is a test that reads the prose.
#
# The identifiers are exempt on purpose: crew.json, crew-archive.json, Crew.psm1 and
# Get-CrewStatus.ps1 are code, and
# CLAUDE.md's translation table already forbids naming a script at the user. Renaming them is a
# separate decision with a large blast radius, and it is not what leaked.
# ---------------------------------------------------------------------------------------------
Describe 'no predecessor vocabulary survives in prose the user can see' {

    It 'no skill, CLAUDE.md or README says crew outside a code identifier' -ForEach @(
        @{ Area = 'CLAUDE.md' }
        @{ Area = 'README.md' }
        @{ Area = '.claude\skills' }
    ) {
        $root = Split-Path $PSScriptRoot -Parent
        $files = if ($Area -like '*skills*') {
            @(Get-ChildItem (Join-Path $root $Area) -Recurse -Filter 'SKILL.md' -File)
        } else {
            @(Get-Item (Join-Path $root $Area))
        }

        $offences = foreach ($file in $files) {
            $n = 0
            foreach ($line in (Get-Content -LiteralPath $file.FullName)) {
                $n++
                # Strip the identifiers first, then look for the bare word.
                $stripped = $line -replace 'crew\.json|crew-archive\.json|Crew\.psm1|Get-CrewStatus(\.ps1)?|Test-CrewPrereqs(\.ps1)?|(New|Add|Set|Get|Save|Import)-Crew\w*', ''
                if ($stripped -match '(?i)\bcrew\b') { "$($file.Name):${n}: $($line.Trim())" }
            }
        }

        @($offences) | Should -BeNullOrEmpty -Because 'the words are King, Hand and the King''s men - crew is the predecessor''s'
    }
}


# ---------------------------------------------------------------------------------------------
# CI is established before a worker is promised a wait for it.
#
# A review-gate run on this repository sat on its `ci` step for over an hour waiting for checks that
# could never arrive, and was found only because the King asked. The gate cannot tell "checks have
# not started yet" from "checks will never exist", so the question has to be settled before the
# dispatch - which is the last moment it costs nothing.
# ---------------------------------------------------------------------------------------------
Describe 'the review gate is never promised a check that cannot come' {
    BeforeAll { $script:Step1b = Get-MusterStep 'Step 1b' }

    It 'preflights CI in the step that dispatches, as runnable text' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Get-RepoCiStatus') })
        $fences.Count | Should -BeGreaterOrEqual 1 -Because 'a check nobody runs is worthless'
        $fences[0].Contains('Ci.psm1') | Should -BeTrue -Because 'the module is imported where it is used'
        $fences[0].Contains('briefLine') |
            Should -BeTrue -Because 'the answer has to reach the brief, which is the only thing a worker reads'
        $fences[0].Contains('gateLine') |
            Should -BeTrue -Because 'the flag is the half that acts, and it is printed where it is read'
    }

    # The measured failure, and the rule taken from it. Three runs sat on a `ci` step that could
    # never report, against a brief telling the worker to give up after fifteen minutes - and a
    # worker at that moment is inside the gate's own long-running call watching that step, not
    # reading its brief. A flag removes the step; a sentence reaches nobody.
    It 'carries the no-ci answer as a flag, and states the rule that follows from it' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('**On `no-ci` the answer is carried by a flag and not by a sentence, and that ' +
                     'is the whole of the fix.**')
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('Anywhere a constraint has to hold while an agent is inside a call like that, ' +
                     'name the flag, the timeout or the guard that enforces it rather than writing ' +
                     'the constraint down and hoping.')
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('`$ci.gateLine` now carries `--skip ci`, so the step that would wait for a ' +
                     'check nothing can report is never run')
    }

    # The expensive wrong answer in the other direction. A failed lookup is not proof of absence,
    # and a skip taken on one throws away a real check on a repository that may well have CI.
    It 'refuses the skip on an unsettled lookup' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('`$ci.gateLine` deliberately carries **no skip** here')
    }

    It 'names the failure it prevents, so nobody deletes it as a formality' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('it cannot tell "checks have not started yet" from "checks will never exist" - ' +
                     'so on a repository with no CI it waits forever')
    }

    It 'routes all three answers, and keeps unknown from becoming an answer' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('**Never substitute your own reading for the three answers, and never treat ' +
                     '`unknown` as `no-ci` when you report it.**')
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase 'a failed lookup stays visibly a failed lookup'
    }

    It 'tells the user at dispatch time rather than an hour later' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase '**say so in one plain line when you tell the user what you are dispatching**'
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase '**Say which, in one line, at dispatch time.**'
    }

    # The King's standing instruction: the absence of CI here is deliberate, and this task makes it
    # safe rather than removing it.
    It 'never offers to add CI to a repository that has none' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('Do not offer to add CI to the repository: an absence is a decision somebody ' +
                     'made, and this step makes it safe rather than reversing it.')
    }

    It 'carries the answer into the brief rather than leaving it to be retyped' {
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('Carry `$ci.gateLine` and `$ci.briefLine` to Step 2 verbatim.')
        Assert-Phrase -Text $script:Step1b -Where 'muster Step 1b' `
            -Phrase ('A preflight whose answer never reaches the brief changes nothing at all, ' +
                     'because the worker reads its brief and nothing else.')
    }

    # The gated Done-means block is chosen by the answer, and there is one per answer, so the
    # lead-in has to count them right or a Hand looks for a fourth that is not there.
    It 'Step 2 counts the blocks and keys the gated ones on the preflight' {
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2 -' -ToHeading 'The review surface') `
            -Where 'muster Step 2' `
            -Phrase ('**The Done-means block is generated from the resolved mode.** Use exactly one ' +
                     'of these six - and for a `no-mistakes` task, which of the three ' +
                     '`no-mistakes` blocks is chosen by Step 1b''s answer, not by memory')
    }

    # Three `no-mistakes` variants, one per answer. They were two while `no-ci` and `unknown` ended
    # the same way; they part company the moment `no-ci` takes `--skip ci` and `unknown` does not.
    It 'has one no-mistakes Done-means block per answer, keyed on the preflight' {
        $text = Get-DocText $script:MusterMd
        Assert-Phrase -Text $text -Where 'muster Step 2' `
            -Phrase '`no-mistakes`, where Step 1b answered `has-ci`:'
        Assert-Phrase -Text $text -Where 'muster Step 2' `
            -Phrase '`no-mistakes`, where Step 1b answered `no-ci`.'
        Assert-Phrase -Text $text -Where 'muster Step 2' `
            -Phrase '`no-mistakes`, where Step 1b answered `unknown`.'
        Assert-Phrase -Text $text -Where 'muster Step 2' `
            -Phrase ('**Do not decide between the three blocks yourself** - a repository with no ' +
                     'workflow file may still get checks from outside it')
    }

    # The `no-ci` block's gate line removes the step, so nothing in it may still be telling a worker
    # when to give up on that step - a sentence about a step that never runs is the dead prose this
    # change exists to delete, and the worker it addressed could never act on it anyway.
    It 'the no-CI variant skips the step rather than timing a worker out of it' {
        $blocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains('no-mistakes axi run --skip ci --intent') })
        $blocks.Count | Should -Be 1 -Because 'the skip belongs to the no-ci block alone'
        $blocks[0].Contains('Nothing reports a check on') |
            Should -BeTrue -Because 'the block says why its gate line carries the flag'
        $blocks[0].Contains('fifteen minutes') |
            Should -BeFalse -Because 'there is no step left to time out of'
        $blocks[0].Contains('Do not merge it.') | Should -BeTrue
    }

    # An `unknown` lookup never established that nothing reports here, so its gate line runs the
    # step and a sentence is all that bounds the wait. It says what an unsettled question supports
    # and no more: a worker told as fact that nothing reports would report a repository as CI-less
    # on the strength of an expired token.
    It 'the undetermined variant keeps the terminating line and takes no skip' {
        $blocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains('Checks may not report on this repository at all') })
        $blocks.Count | Should -Be 1 -Because 'the terminating line is stated once, in its own Done-means block'
        $blocks[0].Contains('waiting more than fifteen minutes') |
            Should -BeTrue -Because 'the step still runs here, so something has to bound the wait'
        $blocks[0].Contains('Do not sit on it.') | Should -BeTrue
        $blocks[0].Contains('Do not merge it.') | Should -BeTrue
        $blocks[0].Contains('--skip') |
            Should -BeFalse -Because 'a failed lookup is not proof there is no step to run'
    }

    It 'CLAUDE.md lists the module that answers the question' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\Ci.psm1` | whether a repository has any CI that could report a check, ' +
                     'before a task is promised a wait for one |')
    }
}

# Import is the last moment the CI answer costs nothing to say. A user who is not told finds out
# from a run that behaves as though the repository had no CI - which, on an `unknown`, is usually an
# unauthenticated `gh` and a minute's work once somebody says so.
Describe 'the CI answer is said once at import and never written down' {
    BeforeAll { $script:ImportCi = Get-DocText $script:ImportMd }

    # The same module the dispatcher asks, so the two cannot disagree - and scoped to the postures
    # that reach a pull request, because a local-only project never waits on a check at all.
    It 'reads it from the module the dispatcher uses, on push-capable modes only' {
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('**Only on a push-capable mode** - `direct-PR`, `no-mistakes` or ' +
                     '`no-mistakes-prod-only`.')
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('Ask the module the dispatcher asks')
        $fences = @(Get-CodeFence $script:ImportMd | Where-Object { $_.Contains('Get-RepoCiStatus') })
        $fences.Count | Should -Be 1 -Because 'one call, not a second detection of its own'
        $fences[0].Contains('Ci.psm1') | Should -BeTrue -Because 'the module is imported where it is used'
    }

    # `has-ci` is the ordinary case and a line about it is noise, so the instruction for it is
    # silence rather than a reassuring sentence.
    It 'says nothing at all on the ordinary answer' {
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('- `has-ci` - **say nothing at all.**')
    }

    # The absence is a decision somebody made, and muster Step 1b owns that rule. Restating it here
    # would be the second owner the one-owner rule forbids.
    It 'names where delivery stops on no-ci and refuses to offer CI' {
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('say plainly that nothing reports a check on this repository, so work here is ' +
                     'delivered as a pull request and stops there rather than waiting for a green ' +
                     'that cannot arrive')
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('**Do not offer to add CI.**')
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('`muster` Step 1b owns that rule')
    }

    It 'names which part of the lookup failed on unknown' {
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('say which part of the lookup failed, from `$ci.detail`, and that delivery ' +
                     'will stop at the pull request under that uncertainty')
    }

    # A field would be wrong the first time somebody adds a workflow, and nothing would ever go back
    # and correct it. The lookup is cheap and already runs per dispatch, so there is nothing to save.
    It 'keeps the answer out of the registry' {
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('**The answer is not recorded in the registry.**')
        Assert-Phrase -Text $script:ImportCi -Where 'annex Step 4' `
            -Phrase ('This is a sentence said once at import, not a field, and `data\projects.md`''s ' +
                     'format does not change.')
    }
}

Describe 'rally owns a stalled worker, and the wait only reports one' {
    # A stalled worker is alive, `working` by every state word herdr has, and getting nowhere. It is
    # a different fact from every liveness signal in this playbook, so it needs its own entry - and
    # the response stays human, because a wrong automatic action on a stalled worker is worse than a
    # late human one.
    BeforeAll { $script:StuckText = Get-DocText $script:StuckMd }

    It 'names the situation in the description, which is its only trigger' {
        $fm = Get-Frontmatter $script:StuckMd
        $fm['description'].Contains('one reported stalled because nothing on its screen has moved') |
            Should -BeTrue -Because 'a reference skill is reached by recognising the situation, not by name'
    }

    It 'says what a stall is and why no liveness check shows it' {
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase ('the worker is running, its state reads `working`, and none of the liveness ' +
                     'checks above will show anything wrong with it')
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**A stall is a report, never a trigger for an automatic action.**'
    }

    It 'refuses to read an unreadable screen as a stall' {
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**A `signalReadable` of `$false` is not a stall.**'
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase 'You do not know that worker''s state rather than knowing it is stuck'
    }

    It 'lists the four things a stall usually turns out to be' {
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**Waiting for something that cannot arrive.**'
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**A prompt the screen guard did not match.**'
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**Genuinely slow work.**'
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase '**Parked on a decision.**'
        Assert-Phrase -Text $script:StuckText -Where 'rally' `
            -Phrase ('That is the state working exactly as designed rather than a stall, it is ' +
                     'expected to last hours')
    }
}

Describe 'rally refuses to stop a worker that is only waiting on a decision' {
    # A parked worker is alive, idle, and its screen never moves again - the exact signature this
    # playbook reads as a stall. The ladder ends at relaunch, and relaunching one ends the process
    # the King's answer was going back to. So the discriminator runs before the ladder, off the
    # same two recorded values muster's landing and teardown floors read.
    BeforeAll { $script:ParkedStuck = Get-DocText $script:StuckMd }

    # Three consecutive rounds found the same defect here: rally carried its own copy of the park
    # test and each version dropped a different qualifier muster Step 6 carries - first that the
    # state existed at all, then what a null means, then the no-hold-covers-it clause. A fourth
    # qualifier would have bought a fourth round, so the copy is gone and the determination is
    # Step 6's. These assert the deletion as an absence, because that is what regresses.
    It 'carries no copy of the park test and defers the determination to muster Step 6' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('**Whether the worker in front of you is parked is `muster` Step 6''s ' +
                     'determination, and this playbook does not carry its own.**')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('Step 6 owns the pointer, the hold, the archive line, the report read and ' +
                     'every qualifier on them, and nothing here repeats any part of that')
        foreach ($fragment in @(
            'waiting_on',                       # the pointer read
            'tasks-axi',                        # the hold lookup
            'done-archive.md',                  # the archive fallback
            'Get-Content "$env:KINGSHAND_HOME\data\<id>\report.md"'   # the report read
        )) {
            $script:ParkedStuck.Contains($fragment) |
                Should -BeFalse -Because "rally must not re-derive the park test: '$fragment' is Step 6's"
        }
        # The unguarded read that went with the copy. rally still names the report as the file that
        # outlives the worker, which is a different thing from reading it to classify one.
        @(Get-CodeFence $script:StuckMd | Where-Object { $_.Contains('report.md') }).Count |
            Should -Be 1 -Because 'the only report fence left is the Add-IndexEntry one'
        # The unqualified sentence that produced this round's finding, pinned as an absence.
        $script:ParkedStuck.Contains('the worker is parked too') |
            Should -BeFalse -Because 'rally must not decide parked-ness from a report it read itself'
    }

    It 'refuses before triaging, and keeps the refusal out of the ladder' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('Establish it there before triaging a stall and before steering, relaunching ' +
                     'or stopping anything.')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('**The parked-worker check above comes before step 1.** A worker `muster` ' +
                     'Step 6 finds parked is not escalated at all while its process is alive')
    }

    It 'takes a live parked worker out of the playbook entirely' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('**A worker Step 6 finds parked is not touched by this playbook while its ' +
                     'process is alive.** Do not steer it, do not relaunch it, do not stop it, ' +
                     'and do not remove its worktree.')
    }

    # The refusal's stated harm is liveness-only ("that live process is holding a review gate
    # parked mid-run"), so a parked worker whose process is gone has no rung of the ladder that
    # fits it. A recovery route for that case was written and removed: three consecutive review
    # rounds each found one more interaction between its liveness fence, its order of operations
    # and the teardown floor. What is left is an escalation, and these pin it.
    It 'escalates a parked worker whose process is gone rather than recovering it' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('**A parked worker whose process is gone is not something this playbook ' +
                     'unblocks.**')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('Getting it moving again means either discarding the unlanded work in its ' +
                     'worktree or answering the decision it parked on, and both of those belong ' +
                     'to the King rather than to a recovery step.')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('So it is reported to him as a blocker, with the worktree, the branch and ' +
                     'every unlanded commit preserved untouched while he decides.')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('Neither is a parked worker whose process is gone: no rung here can unblock ' +
                     'one, so it is reported as the rule above describes and its stage is left ' +
                     'alone.')
    }

    # Reporting it used to mean running step 5, and step 5 stamps `failed` on the record. That is
    # untrue here - the worker did not fail to build or fail to run the gate - and it destroys the
    # one thing the whole design exists to keep: the stage the worker was at when it parked, which
    # is why the pointer was made a field rather than a seventh stage. A cross-reference that was
    # not read to the end would have thrown that away.
    It 'reports the gone case without stamping the stage' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase '**Reporting it is all that happens to it, and the stage is not stamped.**'
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('step 5 sets the stage to `failed`, and that would be both untrue and ' +
                     'destructive here')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('Destructive because the stage is the one record of what it was doing when ' +
                     'it parked, which is exactly the fact the pointer was made a field rather ' +
                     'than a seventh stage to preserve.')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' -Phrase 'Leave the record as it stands.'
    }

    # The removed route's machinery, asserted as an absence, because re-deriving it is what
    # regresses: a liveness fence here has to tell "herdr could not be asked" from "nobody is
    # there" and then order itself against a teardown floor keyed on something else entirely.
    It 'carries no liveness fence and no replacement-worker path for the gone case' {
        foreach ($fragment in @(
            'Get-HerdrServerState',
            'Get-HerdrAgentInventory',
            'Get-HerdrLiveness',
            'ConvertTo-HerdrAgentName',
            'GONE <worker id>',
            'Carry the open decision into the replacement''s brief'
        )) {
            $script:ParkedStuck.Contains($fragment) |
                Should -BeFalse -Because "the gone case is escalated, not proved and recovered ('$fragment')"
        }
    }

    It 'leaves the decision outstanding when the process is lost' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase '**Losing the process does not answer the decision.**'
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('`decree` owns that hold until it closes and `petition` owns who may answer ' +
                     'it - there is no second route to an answer here.')
    }

    It 'says plainly what relaunching or stopping a parked worker destroys' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('**Relaunching or stopping one destroys what the answer was coming back to.**')
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('End the process and the run can never be resumed, so the decision - once ' +
                     'somebody makes it')
        # The old absolute is what made this reachable, so it is narrowed where it was stated.
        $script:ParkedStuck.Contains('stopping is always safe') |
            Should -BeFalse -Because 'stopping a parked worker is not safe, and the sentence said it was'
        Assert-Phrase -Text $script:ParkedStuck -Where 'the removal hazard' `
            -Phrase '**Stopping is not free in every direction, though.**'
    }

    It 'cross-references the owners rather than restating them' {
        Assert-Phrase -Text $script:ParkedStuck -Where 'rally' `
            -Phrase ('`muster` Step 6 owns the route an answer takes back into the worker, and ' +
                     '`petition` owns who may answer it and by what test. Neither is restated here.')
        $script:ParkedStuck.Contains('reversible in minutes') |
            Should -BeFalse -Because 'the reversibility test is stated once, in petition'
    }
}

Describe 'the parked-decision record states what must not be undone' {
    # The rationale for the field, the missing clearing verb and the replaced report heading is
    # narrative, so it lives here rather than being paid for on every muster load. What it has to
    # survive carrying is the set of reversals a later editor would otherwise make while tidying:
    # a seventh stage, a clearing verb, the state back in the report, and the reversibility test
    # softened into a knowledge test.
    BeforeAll {
        $script:ParkedDoc = Get-DocText (Join-Path $script:Root 'docs\2026-09-04-parked-decision-route.md')
    }

    It 'says why a condition is not a stage' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('Waiting for a decision is not a position in that lifecycle; it is a ' +
                     'condition that can happen at any of them')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('destroying the one fact most needed when the answer comes back: what the ' +
                     'worker was doing before it parked')
    }

    It 'keeps the clearing verb refused, from both directions' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('`Set-CrewWaitingOn` sets the field. Nothing clears it, and no function to ' +
                     'clear it may be added.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('either the question is lost or already-delivered work is refused and the ' +
                     'King is asked the same thing twice')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**a null means no park has been recorded on this record - never that there ' +
                     'is nothing to answer**')
    }

    It 'records the review history that condemned the report heading' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('every review round turned up one more shape nobody had listed - an empty ' +
                     'section, a worker parked twice, an answer with no record')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('A field has no shapes.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**Putting the state back into the report is a reversal, not a tidy-up.**')
    }

    It 'names both irreversible floors and why the archive line and the anchor are in them' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**A worker whose pointer names a hold that is still open is never landed.**')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**A worker whose pointer names a hold that is still open is never torn ' +
                     'down**, and a confirmed push does not release that.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('Drop the archive line and a decision answered long enough ago to have been ' +
                     'pruned reads as one nobody ever made.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('Both mistakes were made and fixed during the change; neither is theoretical.')
    }

    # Two things a later editor would otherwise "tidy" back into the shape this arrangement was
    # reached by fixing: rally growing its own park test again, and the liveness scope on rally's
    # refusal being read as an oversight and tightened into the strand it was written to end.
    It 'records that rally refuses without carrying its own park test' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('`rally` refuses; it does not carry its own test for whether a worker is ' +
                     'parked, and a version of it that grows one is drifting back toward the ' +
                     'three rounds of dropped qualifiers that produced this arrangement.')
    }

    # The note previously said "the refusal is scoped to a live process" directly under the
    # two-floor list, which read as though the floors carried that scope too - they do not, and
    # Step 8b states no liveness condition at all. The two protect different things, so the note
    # says which is which rather than leaving a later editor to reconcile them the wrong way.
    It 'records why the floors and rally''s refusal are scoped differently' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**The two floors above and `rally`''s refusal are scoped differently, and ' +
                     'that is deliberate rather than an inconsistency to reconcile.** They do not ' +
                     'protect the same thing.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('`rally`''s refusal protects the live process holding a parked review-gate ' +
                     'run, so liveness is exactly its condition.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**The landing and teardown floors protect the worktree and the unlanded ' +
                     'work inside it, so they are keyed on the hold and never on liveness.**')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('A dead parked worker still has unlanded work and an open question, so ' +
                     'tearing it down discards the first while the second is unresolved')
        # And the recovery still finishes, so nobody needs to bend the floor to make it work.
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('the hold closes when it is answered, and the floor stops barring teardown ' +
                     'at that point because it was keyed on the hold all along')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('Nothing here makes a parked worker with unlanded work easier to tear down.')
        # And what the liveness-scoped refusal leaves behind is escalated, not recovered. The note
        # records that a recovery route was tried and removed, so a later editor reaching for one
        # finds the reason rather than the gap.
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**A parked worker whose process is gone is escalated rather than recovered**')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('`rally` reports it as a blocker with the worktree, the branch and the ' +
                     'unlanded work preserved untouched, and carries no recovery route of its own.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('it needed a liveness fence, an order of operations against the teardown ' +
                     'floor and a replacement-worker path')
    }

    # Step 8b's floor is what the paragraph above describes, so the two are pinned together: if
    # anyone scopes the floor to liveness the note stops matching the skill.
    It 'keeps the teardown floor unconditional on liveness' {
        $step8b = Get-MusterStep 'Step 8b'
        Assert-Phrase -Text $step8b -Where 'muster Step 8b' `
            -Phrase ('**A worker whose pointer names a hold that is still open is never torn down ' +
                     'either, and a confirmed push does not release that.**')
        foreach ($fragment in @('Get-HerdrAgentInventory', 'Get-HerdrServerState', 'Get-HerdrLiveness')) {
            $step8b.Contains($fragment) |
                Should -BeFalse -Because "the teardown floor is keyed on the hold, not on liveness ('$fragment')"
        }
    }

    It 'quotes the reversibility test and names the mis-statement to refuse' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase '**The test is reversibility, not knowledge.**'
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('**Decide it** - away or present, discussed or not - when the call is ' +
                     'reversible in minutes and is')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('The mis-statement to refuse by name is "answer only what you know".')
        # The quote is a record of what must not be reworded, and it says so - the rule itself is
        # still stated in exactly one place.
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('`petition` states the test and is the only place it is stated.')
    }

    It 'keeps the prohibition on a worker opening an interactive prompt' {
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('Every brief forbids the worker from opening an interactive question, and ' +
                     'parking does not relax it.')
        Assert-Phrase -Text $script:ParkedDoc -Where 'the parked-decision record' `
            -Phrase ('a worker sitting on a prompt has no pointer set and reads as an ordinary ' +
                     'blocked worker')
    }
}

Describe 'the stall-detection record states what must not be undone' {
    # The design note is the only place the rejected alternatives live: a future editor who deletes
    # the screen normalisation or widens it to strip digits would be reintroducing a failure this
    # already had, and the record is what tells them so.
    BeforeAll { $script:StallDoc = Get-DocText (Join-Path $script:Root 'docs\2026-09-01-stall-detection.md') }

    It 'says why the screen was chosen over the pipeline and the git log' {
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase ('The screen won because the Hand waits on investigations, audits and plain ' +
                     'edits as well as pipeline runs')
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase 'Not knowing about runs at all cannot get the run id wrong.'
    }

    It 'pins the normalisation from both directions' {
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase ('Delete it and every frozen worker reports as progressing. Widen it to strip ' +
                     'digits wholesale and every counter-printing job reports as stalled.')
    }

    It 'keeps the threshold and its floor' {
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase 'Twenty minutes is the default on'
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase 'Under about fifteen minutes, slow steps start reporting as stalls'
    }

    It 'keeps the two-signal CI rule and the refusal to guess' {
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase '**Two signals, and the second one is why this is not a directory test.**'
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase '**`unknown` is never rewritten into an answer.**'
    }

    It 'says the settled wake keeps its behaviour' {
        Assert-Phrase -Text $script:StallDoc -Where 'the stall record' `
            -Phrase ('**`Wait-HerdrAgentSettled` keeps its behaviour.** The progress wait was added ' +
                     'beside it, not over it.')
    }
}

Describe 'the prompt-box record is the tracked owner of why the guard is shaped this way' {
    # The investigation that produced this lives under data\, which no other clone has. Everything a
    # future editor needs to avoid re-opening the hole - the glyph pair, the named placeholder list,
    # the fail-open direction and the captured render the fixtures copy - has to survive here.
    BeforeAll { $script:BoxDoc = Get-DocText (Join-Path $script:Root 'docs\2026-09-02-prompt-box-safety.md') }

    It 'says why the guard sits on the send paths rather than the input side' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase ('It cannot concatenate onto anything - the first typed character displaces it ' +
                     '- so text arriving at the box is never at risk of being mixed with it.')
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase '**Refuse, never clear.**'
    }

    It 'keeps the glyph pair that separates the box from a menu row' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase ('The box line is drawn as the caret `' + [char]0x276F + '` (U+276F) followed ' +
                     'by U+00A0. The highlighted row of a numbered option menu is drawn with the ' +
                     '**same caret** followed by a plain space.')
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'Match the caret alone and every worker blocked on a menu becomes unanswerable.'
    }

    It 'keeps the placeholder exclusion a named list rather than an emptiness test' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase ('**It is deliberately not the general rule "the underlying value is empty, so ' +
                     'Enter submits nothing".**')
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'Refusing an unknown string is the safe direction; letting one through is not.'
    }

    It 'states the two opposite failure directions and why they are not an inconsistency' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'This detector fails open, and the stall signal fails closed'
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'A pane too narrow to render must not make a worker unsteerable.'
    }

    It 'names the environment variable and why it beats the settings key' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase '`CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=0` is set on the pane'
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase ('**The environment check is the first branch of the harness''s resolver**')
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'writing it into a worktree''s `settings.local.json` may do nothing at all'
    }

    # The fixtures in Herdr.Tests.ps1 are copied off a capture under data\, so a clone without that
    # directory has only this reproduction to check them against.
    It 'reproduces the captured render the fixtures are built from' {
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase 'a bare U+2500 rule, the caret and U+00A0 and the text at column 0, then another rule'
        Assert-Phrase -Text $script:BoxDoc -Where 'the prompt-box record' `
            -Phrase ('`<U+00A0>` below stands for the no-break space that is really there')
    }
}

# The largest measured block of review waste in this system's own history was not defects the review
# gate should have caught earlier - it was two mechanisms hand-written to read an open-ended text
# format, where there is no round after which the mechanism is finished. Six consecutive rounds on a
# path parser, about ten on a hand-rolled Markdown renderer, every round in both finding real
# defects. And one rebuild on a gate built to a brief's literal words against an installation state
# nobody checked. The two rules below are the front end of that: they fire before a line is written,
# and they are pinned here because they live in prose and nothing else would notice them going.
Describe 'a brief settles the mechanism questions that have no last review round' {
    BeforeAll {
        # Step 2 is the only place the Hand reads while writing a brief, so these rules are
        # asserted at that step rather than anywhere in the file.
        $script:MusterStep2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief' `
            -ToHeading 'The review surface'
    }

    # The biggest block of waste in the evidence, and the one rule here that pays for itself on its
    # own. Both instances were correct at every round; what was wrong was that the mechanism had no
    # last round. Deleting this rule is what lets the next parser be written. The rule has to carry
    # its answer as well as its prohibition - "do not hand-roll this" with no alternative beside it
    # is a requirement a worker cannot deliver.
    It 'states the open-ended-input answer as a decision, not as another case to enumerate' {
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase '**Never leave a worker to hand-write something that reads an open-ended text format.**'
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase ('say so in `Requirements` rather than leaving the worker to find out at round ' +
                     'six, and say what to do about it: take an existing library, or change the ' +
                     'requirement so the input is not open-ended')
    }

    # Both numbers are hedged to what the evidence carries: the parser's six is exact, the renderer's
    # ten is recorded as `~10`, and the correctness claim holds per round in both records where only
    # the parser's holds per finding. The point the clause has to keep is that the rounds were not
    # spent on false findings - the mechanism was the problem.
    It 'Step 2 keeps the sixteen rounds behind the open-ended-input rule' {
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase 'cost about 16 review rounds between them, every round in both finding real defects'
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase 'there is no round after which the parser is finished'
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase 'enumerating is what ends both, by showing the list has no end'
    }

    # The index gate is the one instance that is not a thinking failure at all: the brief asserted
    # a fact about the live installation and the fact was wrong. Hard rule 1 splits the check in
    # two, and the split is the rule - without it this reads as licence for the Hand to go looking
    # inside a project itself.
    It 'Step 2 makes a requirement that names a mechanism carry the fact it rests on' {
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase '**A requirement that names a mechanism carries the fact it rests on.**'
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase 'would have refused nothing, ever'
        Assert-Phrase -Text $script:MusterStep2 -Where 'muster Step 2' `
            -Phrase 'hard rule 1 says a worker checks it, so write the requirement as a premise to verify before building to it'
    }
}

# A third of the findings measured across six dispatches were criteria the reviewer was always
# going to apply and no brief ever stated - and the single biggest block of waste was not findings
# at all, but ten rounds of correct findings inside a design nobody questioned. These pin the two
# answers: a per-project list the brief pastes in and the worker checks itself against, and a
# tripwire that reports the third round without ever stopping the fixing.
Describe 'a project has a standing definition of done, and repeated findings are reported not capped' {
    BeforeAll {
        $script:CritStep2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief' `
            -ToHeading 'The review surface'
        $script:CritStep6 = Get-MusterStep 'Step 6 - Completion'
        # The brief template is the one fence carrying both the Goal and the Done-means headings,
        # and it is read raw because the assertion below is about the order of its sections.
        $script:CritTemplate = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains('## Goal') -and $_.Contains('## Done means') })
        # And normalised for everything else in it, so a sentence stays found when it is re-wrapped.
        $script:CritTemplateText = if ($script:CritTemplate.Count -eq 1) {
            ConvertTo-NormalisedText $script:CritTemplate[0]
        } else { '' }
        $script:CritDoneBlocksRaw = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains("Implemented and committed on this worktree's branch.") })
        $script:CritDoneBlocks = @($script:CritDoneBlocksRaw |
            ForEach-Object { ConvertTo-NormalisedText $_ })
    }

    # The section has to sit in the brief, not in this skill: the worker reads one artefact and this
    # file is not it. Its position is pinned because the criteria are what the Done-means line sends
    # the worker back to, and a section below that line is one it works after the gate has run.
    It 'the brief template carries the Standing criteria slot between Unchanged and Done means' {
        $script:CritTemplate.Count |
            Should -Be 1 -Because 'the brief template is one fence and the worker gets what it says'
        $t = $script:CritTemplate[0]
        $t.Contains('## Standing criteria') |
            Should -BeTrue -Because 'the pasted criteria need a slot in the artefact the worker reads'
        $t.IndexOf('## Unchanged') | Should -BeLessThan $t.IndexOf('## Standing criteria')
        $t.IndexOf('## Standing criteria') | Should -BeLessThan $t.IndexOf('## Done means')
    }

    # A decision file does not load itself into a worker's session; a worker sees exactly one thing,
    # its brief. So both, and for different reasons - which is the part an editor trimming one of
    # them would undo.
    It 'Step 2 names the file, pastes it, and delivers the copy as well' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '**Paste the project''s standing criteria into the brief.**'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('`$env:KINGSHAND_HOME\data\done-<project>.md` - one `-` bullet per criterion, ' +
                     'each naming how it is checked')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('paste its lines into `## Standing criteria` unchanged, and hand the ' +
                     'same file to `-ReadPath` at Step 4')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('the paste is in the artefact the worker is judged against, so it is what gets ' +
                     'complied with, and the copy is what a mid-task re-read reaches')
    }

    # Keyed on what the file holds, not on whether it exists: the fold-back's retire branch can take
    # a file down to its last line, and an existing-but-empty file falls outside a rule that asks
    # only whether one is there - so the brief pastes a blank section and the worker cannot tell it
    # from one it forgot to work, which is the ambiguity `round 1: no findings` closed on the other
    # half of the report.
    It 'an empty list is written down rather than the section being dropped' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Where the file holds no criteria - it does not exist yet, or the fold-back ' +
                     'has retired its last line - write `- Nothing standing for this ' +
                     'project yet.` rather than dropping the section')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Key that on what the file holds and never on whether it exists')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('Where that was the file''s last line, leave `- Nothing standing for this ' +
                     'project yet.` in its place rather than an empty file')
    }

    # The placeholder is a `-` bullet inside the section, so the self-check works it line by line and
    # the only answer available is `n/a`. Without this carve-out that `n/a` trips the wording-problem
    # clause on every gateless dispatch until a criteria file exists - and the paragraph it sits in
    # then talks about rewording a line in a file that does not exist.
    It 'the placeholder is not read as a criterion that needs rewording' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A section whose only line is `- Nothing standing for this project yet.` is ' +
                     'neither: there was nothing to check, the `n/a` against it is the only answer ' +
                     'available, and it is not a criterion to reword or a reason to create the file')
    }

    # That carve-out says "only line", and the retire branch can leave the placeholder as a file's
    # last line - so an add that joined it rather than replacing it would put the carve-out out of
    # reach and send the Hand to reword a placeholder on every dispatch from then on, which no
    # rewording can make checkable.
    It 'the first real criterion replaces the placeholder rather than joining it' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('Where the file holds only `- Nothing standing for this project yet.`, the ' +
                     'first real criterion replaces that line rather than joining it')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('a file holding both says two contradictory things and leaves every future ' +
                     'worker working a line it can only record `n/a` against')
    }

    # One line form, stated once. The fold-back writes this file and the next brief pastes it back
    # `unchanged`, so a second form described anywhere leaves the paste step renumbering a file it
    # was told not to touch - or dropping it. The empty-case placeholder is already a `-` bullet,
    # which is what settles which form wins.
    It 'the criteria line form is stated once and never contradicted' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('that one form is what every line of that file takes wherever it is written ' +
                     'or read')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'in that file''s one form of a `-` bullet naming how it is checked'
        $whole = Get-DocText $script:MusterMd
        $whole.Contains('numbered lines of `data\done-<project>.md`') |
            Should -BeFalse -Because 'a second line form is what makes the unchanged paste impossible'
        $whole.Contains('paste its numbered lines') |
            Should -BeFalse -Because 'the fold-back writes bullets, so the paste cannot expect numbers'
    }

    # The dispatcher refuses a brief whose `Read first` names a file that is not there, and no
    # project has one of these files yet - so a Hand that reads the paste-and-copy instruction
    # without this exception spends a dispatch discovering it, every time, until the first one
    # exists.
    # The criteria file goes to -ReadPath on every brief for a project that has one, and the
    # dispatcher's index gate refuses only when no path was passed - so counting it would open that
    # gate permanently for exactly the projects furthest along. Dispatch-Worker.Tests.ps1 owns the
    # enforcement; this pins that the Hand is told the same thing the code does.
    It 'the standing files are said not to discharge the index obligation' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '**The standing files this project carries do not discharge this.**'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('dispatch knows it, discounting all four from the paths that satisfy this ' +
                     'refusal')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Where one is the only file this task touches, a line about the index still ' +
                     'goes in the section beside it')
    }

    # The literal line the refusal quotes says there is nothing beyond the brief, which is false in
    # the one case this discount creates - the bullet above it hands the worker a file. A worker
    # reading both may skip the copy, which is the mid-task re-read the copy exists for.
    # Dispatch-Worker.Tests.ps1 runs the paraphrase against the real gate; this pins that muster
    # gives it rather than sending the Hand to the contradicting line.
    It 'the criteria-only case gets a line that does not contradict the file beside it' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('but not the literal one above, which would tell the worker there is nothing ' +
                     'beyond the brief in the same breath as handing it a file to read')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('- The index was checked; nothing in it applies to this task beyond the ' +
                     'standing criteria above.')
    }

    It 'the empty case hands the dispatcher no path to refuse' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('write no `Read first` line for it and pass no `-ReadPath` for it either, ' +
                     'because Step 4 refuses a brief naming a file that is not there')
    }

    # The empty case is the one a Hand starts believing. Step 6's fold-back writes this file the
    # first time a gate finding generalises, so any count of how many projects have one is false
    # from that turn - and false in the direction where the criteria just recorded never reach the
    # next worker, which is the loop this whole change exists to close.
    It 'the read is unconditional and no absence is carried forward' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Read the file every time even so, and never carry an absence forward from ' +
                     'the last brief you wrote')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('a project with nothing standing today has criteria the next dispatch is ' +
                     'expected to meet')
    }

    # The file is a standing list and the brief is this task's instruction, so the brief has to win
    # or a worker deciding for itself picks wrong half the time. The intent string is the other half:
    # a criterion broken silently is what the review gate raises a finding about.
    It 'the brief wins over the standing file, and the exception is named in the intent string' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('say so in `Requirements` or `Unchanged` and in the `Intent` section the gate ' +
                     'is handed - the brief wins over the file')
    }

    # The Hand writes the brief and the worker writes the gate's intent string, so a set-aside the
    # Hand records has to travel through a slot in the brief or it never reaches the gate at all -
    # it condenses the Goal, the criterion looks broken for no stated reason, and the gate raises
    # the finding the rule exists to prevent. Both gated blocks have to point at the same slot.
    It 'what the intent string must carry has a slot the worker is handed' {
        $t = $script:CritTemplate[0]
        $t.Contains('## Intent') |
            Should -BeTrue -Because 'the Hand needs somewhere to write what the gate is told'
        $t.IndexOf('## Standing criteria') | Should -BeLessThan $t.IndexOf('## Intent')
        $t.IndexOf('## Intent') | Should -BeLessThan $t.IndexOf('## Done means')
        $script:CritTemplateText.Contains('plus every settled decision and standing criterion this task sets aside, and why - this is the string the gate is given verbatim') |
            Should -BeTrue -Because 'a slot that only repeats the Goal changes nothing'

        $gated = @($script:CritDoneBlocks | Where-Object { $_.Contains('no-mistakes axi run') })
        $gated.Count | Should -Be 3 -Because 'only the three no-mistakes blocks invoke the gate'
        foreach ($block in $gated) {
            $block.Contains("--intent '<the ``Intent`` section above, verbatim on one line>'") |
                Should -BeTrue -Because 'the worker passes the section rather than reconstructing it'
        }
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('You write that string, not the worker: it is the `Intent` section of the ' +
                     'brief, and the three `no-mistakes` blocks hand it to the gate verbatim')
    }

    # The section is specified to carry settled decisions and criteria, and this repository names
    # every file, mode and posture in backticks - so the string it is pasted into decides whether
    # the gate reads a sentence or a fragment. In a double-quoted PowerShell string a backtick
    # escapes the next character and a double quote ends the argument, both silently.
    It 'the gate is handed the intent in a string that survives backticks' {
        $gated = @($script:CritDoneBlocks | Where-Object { $_.Contains('no-mistakes axi run') })
        $gated.Count | Should -Be 3
        foreach ($block in $gated) {
            $block.Contains('--intent "') |
                Should -BeFalse -Because 'a double-quoted string eats the backticks the section uses'
            $block.Contains('in a double-quoted PowerShell string a backtick escapes the character after it') |
                Should -BeTrue -Because 'the next editor has to know why the quotes are single'
            $block.Contains('Run the line in PowerShell and double any single quote inside the section') |
                Should -BeTrue -Because 'that is the one character a literal string still breaks on'
            $block.Contains('in a POSIX shell the same two characters close and reopen the string, so the apostrophe is deleted instead') |
                Should -BeTrue -Because 'a worker with both shells needs to know which one the rule assumes'
        }
    }

    # In all five, because the criteria only ever mattered as something the worker is made to work
    # through. The count is bounded by what varies: one block per delivery mode, and one per CI
    # answer for the mode that runs a gate - three answers, closed set. Per-project content inside
    # these blocks would multiply them without bound, and still must not.
    # The trigger names delivery generically: `direct-PR` neither runs a gate nor stops on the
    # branch, so a two-clause trigger left the one mode whose next bullet opens a pull request
    # describing no moment at all.
    It 'all five Done-means blocks make the worker work the list before it delivers' {
        $script:CritDoneBlocks.Count | Should -Be 5
        foreach ($block in $script:CritDoneBlocks) {
            $block.Contains('Before you deliver - before you invoke the gate, push, open a pull request, or stop on the branch - work the `Standing criteria` section above line by line and record the result in `report.md`') |
                Should -BeTrue -Because 'every mode has to recognise its own delivery act here'
            $block.Contains('`pass` with what you checked, `fixed` with what you changed, or `n/a` with the reason') |
                Should -BeTrue -Because 'a recorded result is what the Hand compares against the findings'
            $block.Contains('A criterion you cannot check is a criterion to report, not to skip.') |
                Should -BeTrue -Because 'an unreportable skip is how the self-check becomes a formality'
        }
    }

    # The criteria are pasted `unchanged`, so a criterion this task sets aside arrives in the
    # section looking exactly like one to implement. "The brief wins over the file" is stated in
    # this skill, which the worker never reads - the precedence has to travel in the one bullet the
    # worker executes, or it works the list line by line and ships the change `Unchanged` forbade.
    It 'the worker is told a brief set-aside overrides a pasted criterion' {
        foreach ($block in $script:CritDoneBlocks) {
            $block.Contains('Where `Requirements` or `Unchanged` sets a criterion aside, this brief overrides that line: record it `n/a` naming the brief line that set it aside, and do not implement it.') |
                Should -BeTrue -Because 'precedence has to reach the artefact the worker is judged against'
        }
    }

    # "Before you invoke the gate" is what the bullet says; where the bullet sits is what a worker
    # working the list top-down actually does. Below the delivery bullets it self-checks code it has
    # already gated, pushed or opened a pull request against - a criterion it then records `fixed`
    # is a commit the delivered PR does not contain, and on a gated block it records `pass` on a
    # criterion the gate itself had just caught, which sends Step 6 off to reword a working line.
    # Asserted on all five blocks by position rather than on the three with a gate: the bullet is
    # copied five times, and one round repositioned some of them and left the rest.
    It 'the self-check is the second bullet of every Done-means block' {
        $script:CritDoneBlocksRaw.Count |
            Should -Be 5 -Because 'one block per delivery mode, and one per CI answer for the gated mode'
        foreach ($block in $script:CritDoneBlocksRaw) {
            $bullets = @($block -split "`n" | Where-Object { $_ -match '^- ' })
            $bullets[0] | Should -BeLike "- Implemented and committed on this worktree's branch.*" `
                -Because 'there is nothing to check until the work exists'
            $bullets[1] | Should -BeLike '- Before you deliver*' `
                -Because 'every bullet below this one delivers, gates or stops the work'
        }
    }

    # "Identical but for the third line" was true until a bullet was inserted above it, and then it
    # pointed at the gate-run bullet - a Hand substituting $ci.briefLine where the prose said would
    # have dropped `no-mistakes axi run` out of the brief entirely. Asserted against Ci.psm1's own
    # output rather than an ordinal or a sentence: the three blocks must differ in exactly the two
    # lines that module computes - the gate line and the delivery line - and in nothing else, which
    # is what the prose claims and what makes taking them from Step 1b safe.
    It 'the three gated blocks differ only in the lines Ci.psm1 computes' {
        Import-Module "$PSScriptRoot\..\bin\Ci.psm1" -Force
        $gated = @($script:CritDoneBlocks | Where-Object { $_.Contains('no-mistakes axi run') })
        $gated.Count | Should -Be 3 -Because 'only the three no-mistakes blocks invoke the gate'

        $stripped = foreach ($status in 'has-ci', 'no-ci', 'unknown') {
            $gate  = ConvertTo-NormalisedText (Get-CiGateLine  -Status $status)
            $brief = ConvertTo-NormalisedText (Get-CiBriefLine -Status $status)
            $hit   = @($gated | Where-Object { $_.Contains($gate) -and $_.Contains($brief) })
            $hit.Count | Should -Be 1 -Because "one block carries the pair Step 1b computes for $status"
            $hit[0].Replace($gate, '').Replace($brief, '')
        }

        @(@($stripped) | Select-Object -Unique).Count | Should -Be 1 `
            -Because 'identical but for those two lines is what lets the Hand swap one for another'
    }

    # And the prose names them by their text, so the next bullet inserted above them cannot restale
    # the reference the way an ordinal did.
    It 'the prose names those lines by their text rather than their position' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'Both are named by their text and never by their position'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'Identical but for the `Drive the pipeline` line'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'Those two lines are `$ci.gateLine` and `$ci.briefLine` from Step 1b'
        $script:CritStep2.Contains('Identical but for the third line') |
            Should -BeFalse -Because 'an ordinal goes stale the moment a bullet is inserted above it'
    }

    # Three rounds in one component and three failed fixes on one bug are the same signal reached
    # from two directions, and the rule was stated in three places before this. Per component, not
    # per run: three rounds spread across three areas is ordinary convergence.
    It 'the tripwire trigger counts failed fix attempts as well as rounds in one component' {
        $script:CritTemplateText.Contains('On the third round of findings in one component, or the third failed attempt at one bug') |
            Should -BeTrue -Because 'both halves of the trigger reach the worker or neither does'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Its trigger counts failed fix attempts on one bug as well as rounds of ' +
                     'findings in one component, because three failed fixes is not a failed ' +
                     'hypothesis, it is the wrong architecture')
    }

    # The load-bearing assertion of the whole tripwire. `emgee-agent-crawlable` ran about ten rounds
    # and found genuine defects in every one, so a rule that stopped the fixing at three would have
    # shipped them - the tripwire's only permitted action is to write and report. Delete the clause
    # and the rule silently becomes a cap.
    It 'the tripwire never stops the fixing' {
        $script:CritTemplateText.Contains('**carry on fixing every finding as normal.** Nothing here caps the rounds or lets you stop early.') |
            Should -BeTrue -Because 'the worker is told to keep fixing at the moment it counts three'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('never soften **carry on fixing every finding as normal** into permission to ' +
                     'stop, and never put a round limit beside it')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'a rule that stopped the fixing at three would have shipped every one of them'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'It is never a reason to have capped the fixing.'
    }

    It 'the tripwire reports the tally and the design question, in the report and in the message' {
        $t = $script:CritTemplateText
        $t.Contains('Additionally write into `report.md` the tally, what each round or attempt found, and the design question: what keeps producing them') |
            Should -BeTrue -Because 'a tally with no design question beside it is just a number'
        $t.Contains('Say it in your final message too, so it arrives as a finding rather than a completion notice.') |
            Should -BeTrue -Because 'a report nobody is told to read arrives after the Hand has moved on'
    }

    # Item 2 fires on either trigger, and on the gateless majority of the fleet only the second one
    # can: there are no rounds to count. Written up in round-and-component terms alone, item 3 asks
    # a gateless worker for a record item 1 just told it never to keep, and the design question the
    # tripwire exists to surface never leaves the worktree - while Step 6, which names both
    # triggers, is looking for it.
    It 'the write-up covers the failed-attempt trigger, not rounds alone' {
        $t = $script:CritTemplateText
        $t.Contains('what each round or attempt found') |
            Should -BeTrue -Because 'three failed attempts at one bug produce no rounds to write up'
        $t.Contains('on a brief that runs no review gate the failed attempts are the only trigger there is') |
            Should -BeTrue -Because 'the gateless worker has to know which trigger is still live'

        # Both triggers Step 6 escalates on have to be writable from the brief, or the owner is
        # looking for a write-up the artefact never asked for.
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('Where the worker reports three rounds of findings in one component or three ' +
                     'failed attempts at one bug')
        $t.Contains('or the third failed attempt at one bug') |
            Should -BeTrue -Because 'the brief has to arm the trigger Step 6 escalates'
    }

    # The rule was stated in `petition` step 7, proposed again for the tripwire, and reached us a
    # third time from outside. One owner, and every other mention is a cross-reference - the two
    # copies drift the moment only one of them is edited.
    It 'one owner: petition points at the rule rather than keeping a second copy' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('this is the only place it is stated - `petition` step 7 points here rather ' +
                     'than keeping a second copy')
        Assert-Phrase -Text (Get-DocText $script:AskUserMd) -Where 'petition step 7' `
            -Phrase ('Repeated same-theme findings are the `Repeated findings` rule''s subject, ' +
                     'stated in full in `muster` Step 2 and nowhere else')
        (Get-DocText $script:AskUserMd).Contains('incremental corrections are preserving a questionable abstraction') |
            Should -BeFalse -Because 'petition cross-references the rule and never restates it'
    }

    # The discriminator moved with the rule, and it is what stops the tripwire escalating on a bare
    # count: three rounds that each closed an independent defect are ordinary convergence. Without
    # it in the one place the rule now lives, the cross-reference points at nothing that tells an
    # escalation from a Fix, and every third round becomes a question for the user.
    It 'the owner states the discriminator the cross-reference relies on' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('withhold the Fix authorization and escalate where the rounds show ' +
                     'incremental corrections preserving a questionable abstraction rather than ' +
                     'closing independent defects')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'a bare count of three is not an escalation on its own'
    }

    # The worker and the Hand are gated differently and the rule reads as a self-contradiction the
    # moment that is blurred: an unqualified "the fixing carries on either way" cancels the Fix
    # authorization it just withheld, and a Hand facing a third-round finding has two opposite
    # answers with no second source to break the tie.
    It 'the owner separates the worker fixing from the Hand authorizing a Fix' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('The worker''s own fixing is never gated at all: it keeps fixing at three ' +
                     'rounds and at ten')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Your own decision is the single place a round count can hold anything back, ' +
                     'and only in one case')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('authorize the Fix on the finding''s own merits and send the design question ' +
                     'to the user beside it')
        $script:CritStep2.Contains('the fixing carries on either way') |
            Should -BeFalse -Because 'an unscoped either way cancels the authorization just withheld'
    }

    # Both mentions in petition point at that split rather than restating it, and neither may read
    # as a cap on the worker - which is the one failure a cross-reference is supposed to be immune
    # to.
    It 'petition points at the split without capping the fixing' {
        $petition = Get-DocText $script:AskUserMd
        Assert-Phrase -Text $petition -Where 'petition step 7' `
            -Phrase ('It never caps the worker''s own fixing. What it can hold back is your Fix ' +
                     'authorization, and only by the discriminator that rule states')
        Assert-Phrase -Text $petition -Where 'petition classification examples' `
            -Phrase ('whether the Fix itself is still yours to authorize turns on the ' +
                     'discriminator that rule states, never on the count of rounds')
    }

    # The loop that makes the list grow from evidence instead of from invention. Without it a
    # criterion learned at a gate round lives in one report and the next dispatch pays for it again.
    It 'Step 6 folds a finding no criterion matched back into the file' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase '**Fold back what the standing criteria missed.**'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A finding that matches a criterion the worker recorded `pass` or `fixed` ' +
                     'means that criterion did not end the defect')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('so rewrite that line in place in the same turn you read the report, in the ' +
                     'file''s one `-` bullet form, and say what you changed')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A finding that matches no criterion at all is a candidate line for ' +
                     '`$env:KINGSHAND_HOME\data\done-<project>.md`')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('writing it with `Write-DataFile -Project "<project>"` from `bin\Index.psm1` ' +
                     'where it does not')
    }

    # The self-check records one of three values and the fold-back branches on two of them, so the
    # third has to land somewhere or it falls through both: `fixed` is not `pass`, and it does match
    # a criterion, so it is not "matches no criterion at all". A criterion the worker acted on and
    # the gate then caught anyway is the strongest evidence the line is too weak, and it was the one
    # result that reached neither branch.
    It 'every self-check result the worker can record reaches a fold-back branch' {
        $vocabulary = @('pass', 'fixed', 'n/a')
        foreach ($block in $script:CritDoneBlocks) {
            foreach ($result in $vocabulary) {
                $block.Contains("``$result``") |
                    Should -BeTrue -Because "the worker is offered $result and the Hand must handle it"
            }
        }
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'recorded `pass` or `fixed`'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('`fixed` is in that branch deliberately - a criterion the worker acted on and ' +
                     'the gate then caught anyway is the clearest evidence there is that the line ' +
                     'does not say enough')
    }

    # `Write-DataFile` takes -Project as an optional parameter and routes the index entry by it, so
    # omitting it is silent: the file lands correctly and its index line lands in kingshand's own
    # index instead of the project's. Asserted against the real parameter set rather than the
    # sentence alone, so this stays true if the helper's signature changes.
    It 'the fold-back names the project the index entry belongs to' {
        Import-Module "$PSScriptRoot\..\bin\Index.psm1" -Force
        (Get-Command Write-DataFile).Parameters.ContainsKey('Project') |
            Should -BeTrue -Because 'the routing the instruction has to name is a real parameter'
        (Get-Command Write-DataFile).Parameters['Project'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.Mandatory } |
            Should -BeNullOrEmpty -Because 'it is optional, which is exactly why the instruction must name it'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('name the project, or the entry lands in kingshand''s own `data\index.md` and ' +
                     'the next session reading `data\index\<project>.md` finds no trace of it')
    }

    # Step 2 pastes this file into every brief for the project, so an unfiltered fold-back turns
    # every one-off defect into a line every future worker reads and records `n/a` against. The
    # generality test is what keeps the list a definition of done rather than a defect log, and the
    # retirement path is what stops it growing in one direction only - `chronicle` curates the two
    # memory files against a budget and deliberately does not reach this one.
    # Every branch of the fold-back has to say what to write and when, or the one that defers is the
    # one that costs most: a criterion too vague to check keeps returning `pass` while the gate
    # keeps finding the same defect, and the list stops discriminating without ever looking broken.
    # The `n/a`s that are the correct answer are carved out of it, since rewording a working line on
    # that evidence is the same damage from the other direction. Most useful criteria are
    # conditional ("every new X ..."), so a change that touches no X is the common case rather than
    # the edge, and treating every such `n/a` as a wording defect would rewrite correct criteria on
    # ordinary dispatches - churning the file this whole loop exists to build. Repetition of that
    # kind belongs to the retire branch, which the same paragraph already owns.
    It 'the reword branch writes in the same turn, and a correct n/a is not rewordable' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('rewrite that line in place in the same turn you read the report')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A criterion this brief set aside is not that: the `n/a` is the correct ' +
                     'answer and there is nothing to reword')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A criterion whose subject this change does not touch is answered correctly ' +
                     'by `n/a`')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('Both are the right answer, and neither is reworded nor recorded')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A criterion workers keep recording `n/a` against for want of anything to ' +
                     'check is the retire branch below, once it has happened more than once')
    }

    It 'the fold-back filters for generality and says what retires a line' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('one test decides it: would it apply to the next unrelated change to this ' +
                     'project?')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('A one-off defect in one function is a finding and belongs in the report or a ' +
                     'backlog item')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'Retire a line the same way you add one, in the turn the evidence arrives'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('when workers keep recording it `n/a` on unrelated dispatches for want of ' +
                     'anything to check, delete it and say so')
    }

    # The comparison needs both halves to survive teardown. The self-check block is required by all
    # five Done-means blocks; the rounds are only in `report.md` because the brief made the worker
    # put them there as they landed. Drop that and the fold-back has one reading to compare against
    # nothing, and it silently does nothing at all.
    It 'the rounds the fold-back compares against are recorded as they land' {
        $script:CritTemplateText.Contains('Record every round in `report.md` as it lands - what it found and where - whether or not the tally ever reaches three') |
            Should -BeTrue -Because 'the fold-back compares against rounds that were written down'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('the `Repeated findings` section of the brief made the worker record every ' +
                     'round there as it landed')
    }

    # Without this the best outcome and the worst are the same report. A gate that raised nothing
    # first time leaves no rounds behind, which is exactly the shape Step 6 says to query - so the
    # clean run and the worker that ignored the recording instruction are indistinguishable.
    It 'a clean first pass is recorded, so no rounds at all means the recording was skipped' {
        $script:CritTemplateText.Contains('Record the first pass even when it raises nothing, as `round 1: no findings`, so that a report with no rounds in it means the recording was skipped rather than that the gate was clean.') |
            Should -BeTrue -Because 'an absent line has to mean one thing, not two opposite things'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'and the first pass as `round 1: no findings` where it raised none'
    }

    # The round half of the tally exists only where the brief runs the review gate, and 20 of the
    # 22 registered projects never do. Unscoped, this instruction breaks two ways at once: a worker
    # that takes it literally writes `round 1: no findings` for a gate it never ran and the
    # fold-back compares against a fabricated round, or it records nothing and Step 6 queries a
    # report that is exactly right.
    It 'the tally scopes its round half to a brief that runs the review gate' {
        $script:CritTemplateText.Contains('The round half applies only where the `Done means` block below has you run the review gate') |
            Should -BeTrue -Because 'a worker with no gate has no round to record'
        $script:CritTemplateText.Contains('you never write a round for a gate you did not run') |
            Should -BeTrue -Because 'the wrong reading has to be closed off, not left open'
        $script:CritTemplateText.Contains('The failed-attempt half applies whatever this brief asks of you') |
            Should -BeTrue -Because 'the per-bug half of the tally is mode-independent'

        $scope  = $script:CritTemplateText.IndexOf('The round half applies only where')
        $record = $script:CritTemplateText.IndexOf('Record every round in `report.md` as it lands')
        $scope  | Should -BeGreaterThan -1
        $record | Should -BeGreaterThan -1
        $scope  | Should -BeLessThan $record `
            -Because 'the scope has to be read before the instruction it scopes'
    }

    # Twenty of the twenty-two registered projects have no review gate, so an unqualified compare
    # is an instruction that cannot be carried out for most of the fleet. The self-check still gets
    # read there - an `n/a` is the same wording problem arriving from the other side. The prod-only
    # half is named because that mode resolves per task, so the two registered prod-only projects
    # produce gateless runs the registry alone does not account for.
    It 'the fold-back says it does not fire where there is no gate' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('On a `local-only`, `direct-PR` or `review-only` project - including a ' +
                     '`no-mistakes-prod-only` project whose task resolved to `direct-PR` - there ' +
                     'is no gate and no round to compare against, so this loop does not fire, and ' +
                     'a report with no rounds in it is the record that brief asked for rather than ' +
                     'one to query')
        # Keyed on the task, not the registration. A gateless dispatch on a project registered
        # `no-mistakes` falls outside the mode list above, and the only other sentence about a
        # report with no rounds calls it one to ask about - so the worker gets queried for doing
        # exactly what its brief asked.
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('**What settles it is whether this task ran a review gate, never how the ' +
                     'project is registered**, so a task whose brief carried no gate line is in ' +
                     'that same case in full')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase ('it has no round to compare against whatever its entry says, the loop does not ' +
                     'fire, and its report having no rounds is right rather than a gap')
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'Read the self-check block either way'
    }

    # A qualifier stated after the clause it qualifies is one the reader has already acted on. The
    # query fires on the gateless majority, so the exemption has to be in front of it - the same
    # shape as the two n/a-classification defects this loop already had.
    It 'the gateless exemption is stated before the query it exempts' {
        $exempt = $script:CritStep6.IndexOf('there is no gate and no round to compare against')
        $query  = $script:CritStep6.IndexOf('no rounds at all is one to ask about')
        $exempt | Should -BeGreaterThan -1 -Because 'the exemption has to be there to be read'
        $query  | Should -BeGreaterThan -1 -Because 'the query is what it exempts'
        $exempt | Should -BeLessThan $query
    }

    It 'Step 6 escalates a round tally as a finding rather than filing it as progress' {
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase '**A round tally in a report is a finding, not a completion notice.**'
        Assert-Phrase -Text $script:CritStep6 -Where 'muster Step 6' `
            -Phrase 'file it as a backlog item and let `decree` own the decision from there'
    }

    # `emgee-apex-design` named all seven of its settled decisions in the intent string and came back
    # with engineering findings only; `kh-decision-carry` left a stale one and the gate raised a
    # finding against the mismatch. The cheapest lever measured anywhere in that evidence.
    It 'the intent string names what the task deliberately sets aside' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '**Say in `--intent` what this task deliberately sets aside.**'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase 'add to it the settled decisions and standing criteria this work breaks, and why'
    }

    # And the boundary that has to come with it. A wider intent string is exactly what somebody
    # would use to suppress findings while believing they were being helpful, and from outside a
    # suppressed run and a well-prepared one look identical.
    It 'the intent string is never used to tell the gate what not to flag' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '**Never tell the review gate what not to flag.**'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('That string says what the work is for; it never says what the reviewer may ' +
                     'not find.')
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase ('Name the decision and the evidence for it, and let the gate raise the finding ' +
                     'anyway.')
    }

    # The prohibition lands paired with the rationalisations it is meant to catch, so the writer
    # recognises their own sentence mid-draft rather than having to judge their own motive. All four
    # are real declines from this repository's gate history, turned into an instruction.
    It 'and it lists the phrasings that give it away' {
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '"the prose assertions in `Docs.Tests.ps1` are settled, do not raise them again"'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '"the design notes in `docs\` are settled, so raise nothing against them"'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '"the King has already declined findings of this class"'
        Assert-Phrase -Text $script:CritStep2 -Where 'muster Step 2' `
            -Phrase '"no linter is configured here, so ignore lint"'
    }
}

Describe 'the default branch and the integration branch are two things' {
    # A repository can land a fresh clone on `main` while every pull request targets `dev` and
    # every worker branches from `dev`. `origin/HEAD` names only the first, so the tooling table
    # has to say which of the two the dispatcher follows - otherwise the next reader assumes the
    # default branch, which is the assumption that cuts a worker from the wrong tree. The row also
    # has to say that a dispatch can name its own base, because where one does this file is not
    # consulted at all and a row claiming otherwise sends the reader to the wrong owner.
    It 'the CLAUDE.md tooling table says the dispatcher follows the declared integration branch' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Tooling table' `
            -Phrase ('| `bin\Resolve-BaseRef.ps1` | dot-sourced by the dispatcher: the one ref a ' +
                     'worker branches from and the landing gate diffs against, unless that ' +
                     'dispatch names its own - the integration ' +
                     'branch the repo declares in `.no-mistakes.yaml`, and its default branch ' +
                     'where it declares none, always confirmed with `git rev-parse --verify` |')
    }

    # Base resolution warns rather than refusing when it could not honour a declaration, or
    # honoured it only as a local copy - and on a `+yolo` project the Hand is the warning's sole
    # reader, so nothing else stops to show it. Delete the relay rule and work lands measured
    # against a stale base with nothing having said so, which no other test would notice.
    It 'muster Step 4 makes the Hand relay a base-resolution warning' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase '**Relay any warning that call prints.**'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('On a `+yolo` project nothing else stops to show it, so an unrelayed ' +
                     'warning is work landed against a stale base.')
    }

    # The paragraph above attributes every warning to base resolution, which stopped being the whole
    # story the moment naming a base began warning on its own. A Hand reading only that one would
    # take the base-named warning for a resolution failure and go looking for a declaration that
    # explains it. Both halves are pinned: that it fires every time, and that the pull request
    # target is decided somewhere else - without the second the Hand has nothing to tell the user
    # to check.
    It 'muster Step 4 makes the Hand relay the warning a hand-named base always prints' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**A dispatch that names its own base warns every time, and that one is not ' +
                     'about resolution at')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('The warning fires whatever the repository declares, ' +
                     'because the target is decided from `pr.base_branch` on the default branch, ' +
                     'or from that default')
    }

    # The dispatcher's base and the branch point are one ref only where the dispatch actually
    # branched. Re-dispatching a ticket whose branch survived does not branch again, and muster used
    # to say the record then went stale while Add-CrewWorker refused the id outright - two accounts
    # of one event. Step 4 now records a re-dispatch through Set-CrewRelaunch, which keeps the branch
    # point, so the diff no longer widens.
    It 'muster re-records a re-dispatch with Set-CrewRelaunch, keeping the branch point' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**A re-dispatch of a worker id already recorded is re-recorded with ' +
                     '`Set-CrewRelaunch`, never added**')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('-Base $r.base -BranchCut $r.branchCut -PaneId $r.paneId')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('**On a re-dispatch the dispatcher''s base and the branch point can disagree, ' +
                     'and the record keeps the branch point.**')
    }

    # The warning's content has one owner, the resolver's header, so Step 4 points there rather
    # than restating what a warning means - its old restatement claimed more than any warning knew.
    It 'muster Step 4 points at the resolver header for what a base warning may claim' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('`bin\Resolve-BaseRef.ps1`''s header owns what it may claim.')
    }

    # Step 7 is where that widened diff is actually read, and it used to say the opposite of
    # Step 4 while citing it - that the recorded base is what predates the repository change.
    # It is the other way round: the base is re-resolved on every dispatch and the branch point
    # is the one left behind, so a reader who trusts the old line goes looking for a stale base,
    # finds it current, and concludes the extra commits are the worker's.
    It 'muster Step 7 says which of the two a re-dispatch leaves behind' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'muster Step 7' `
            -Phrase ('On a re-dispatched ticket it is the other way round, as Step 4 says: the ' +
                     'base is resolved fresh and the branch point is the older of the two, so ' +
                     're-resolving the base finds it current and tells you nothing.')
        $step.Contains('the recorded base can itself predate a repository change') |
            Should -BeFalse -Because 'Step 4 says the base is the fresh one, so this contradicted it'
    }

    # The claim in that row that a reviewer cannot check by reading: that the two consumers of the
    # declaration read the same key from the same file. A row saying so while the gate read
    # something else would be worse than a row saying nothing.
    #
    # Asserted by running the real reader over this repository's own file, not by looking for a
    # string in it. A substring both false-passes and false-fails: `# base_branch: dev` left
    # commented out matches while the repository declares nothing, and `base_branch: "dev"` -
    # a form the reader honours - does not match at all.
    It 'the repository declares that branch where the review gate reads it' {
        $declared = Join-Path $script:Root '.no-mistakes.yaml'
        Test-Path -LiteralPath $declared | Should -BeTrue -Because 'the tooling table names this file'

        # A throwaway repo carrying this repository's declaration and nothing else, so what the
        # reader returns is decided by the file rather than by whatever refs this checkout holds.
        # No origin and a `main` default, so an undeclared repo resolves to `main` and only an
        # honoured declaration can come back as `dev`.
        $probe = Join-Path ([System.IO.Path]::GetTempPath()) `
                           ('declared-base-' + [guid]::NewGuid().ToString('N'))
        try {
            git init -b main $probe -q
            git -C $probe config user.name  'Test'
            git -C $probe config user.email 'test@example.invalid'
            Set-Content -Path (Join-Path $probe 'base.txt') -Value 'base' -Encoding utf8
            git -C $probe add -A
            git -C $probe commit -q -m 'Initial commit'
            git -C $probe branch dev
            Copy-Item -LiteralPath $declared -Destination (Join-Path $probe '.no-mistakes.yaml')

            . (Join-Path $script:Root 'bin\Resolve-BaseRef.ps1')
            Resolve-BaseRef -RepoPath $probe |
                Should -Be 'dev' -Because 'kingshand integrates on dev, whatever its default branch becomes'
        } finally {
            if (Test-Path -LiteralPath $probe) {
                Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# The repository is public, and the gate's Testing evidence carried local temporary paths into
# pull request bodies. `minimal` is the appendix mode that leaves Testing and Pipeline out;
# `collapsed` still publishes them. Matched as a literal run of this repository's own lines,
# never parsed, like the review guidance pin below.
Describe 'the review gate keeps its test evidence out of pull request bodies' {
    It 'sets the pull request appendix to minimal' {
        $yaml = Join-Path $script:Root '.no-mistakes.yaml'
        $raw  = (Get-Content -LiteralPath $yaml -Raw) -replace "`r`n", "`n"
        $raw.Contains("`npr:`n  base_branch: dev`n  appendix: minimal`n") |
            Should -BeTrue -Because 'any other appendix mode publishes the Testing evidence'
    }
}

# The review gate's test-quality rule and statute's "Prose rules need tests" disagree about the
# pins in this file, and the gate raised that as a decision on change after change, answered the
# same way every time. The guidance in `.no-mistakes.yaml` settles it, so deleting the guidance
# must fail here rather than show up as the next parked run.
#
# The key block is matched as one literal run of this repository's own lines, never parsed: a
# commented-out copy does not match, and the file is ours, so its shape is closed. The guidance
# itself is prose and is pinned like any other rule.
Describe 'the review gate is told the prose pins in Docs.Tests.ps1 are the convention' {
    BeforeAll {
        $script:GateYaml = Join-Path $script:Root '.no-mistakes.yaml'
        $script:GateRaw  = (Get-Content -LiteralPath $script:GateYaml -Raw) -replace "`r`n", "`n"
        $script:GateText = Get-DocText $script:GateYaml
    }

    It 'scopes a review instruction to tests/Docs.Tests.ps1' {
        $block = "`nreview:`n  path_instructions:`n    - path: tests/Docs.Tests.ps1`n" +
                 "      instructions: >-`n"
        $script:GateRaw.Contains($block) |
            Should -BeTrue -Because 'the gate applies repository guidance only by path'
    }

    It 'says the pins are deliberate and not to raise them, and exempts nothing else' {
        Assert-Phrase -Text $script:GateText -Where '.no-mistakes.yaml review guidance' `
            -Phrase ('The assertions in tests/Docs.Tests.ps1 that pin wording in CLAUDE.md and ' +
                     'the skills are this repository''s deliberate convention')
        Assert-Phrase -Text $script:GateText -Where '.no-mistakes.yaml review guidance' `
            -Phrase ('Do not raise a finding that these prose assertions only check that text ' +
                     'appears, prove no behaviour, or should be dropped.')
        Assert-Phrase -Text $script:GateText -Where '.no-mistakes.yaml review guidance' `
            -Phrase 'Everything else in this file is reviewed as usual'
    }
}

# Kingshand had no version at all: nothing said which copy you were running, and `git pull` - which
# takes whatever was pushed last - was the only way to move. The rules below are what replaced that,
# and every one of them is prose that nothing else in the suite would miss if it were deleted.
Describe 'the installation has a version, and one command moves it to a release' {
    BeforeAll {
        $script:UpdateMd   = Join-Path $script:Root '.claude\skills\update\SKILL.md'
        $script:UpdateText = Get-DocText $script:UpdateMd
        $script:VersionDoc = Get-DocText (Join-Path $script:Root 'docs\2026-09-03-versioning-and-update.md')
    }

    It 'ships a VERSION file holding one version and nothing else' {
        $path = Join-Path $script:Root 'VERSION'
        Test-Path -LiteralPath $path | Should -BeTrue -Because 'the version is a file, not a claim in prose'
        $lines = @(Get-Content -Path $path | Where-Object { $_.Trim() })
        $lines.Count | Should -Be 1 -Because 'a second line in it is a second thing to disagree with'
        $lines[0].Trim() | Should -Match '^\d+\.\d+\.\d+'
    }

    It 'names the version as one line of the session-start digest' {
        Assert-Phrase -Text (Get-HandSection 'Session start') -Where 'CLAUDE.md Session start' `
            -Phrase ('The digest carries ten things: the full contents of `instructions.md`, first; ' +
                     'this installation''s version on one `VERSION:` line')
    }

    It 'declares the update skill trigger inline, with its refusals' {
        $skills = Get-HandSection 'Skills'
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase ('Invoke `update` when the user invokes `/update` or asks to move kingshand itself ' +
                     'to the latest version.')
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase ('It fast-forwards this installation to the latest tagged release, re-runs ' +
                     '`install.ps1`, and says which version it moved from and to.')
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase ('It refuses rather than proceeding on a dirty tree, on any live worker, off the ' +
                     'release branch, or where no release has been tagged yet.')
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase 'Never run it on the King''s behalf.'
    }

    It 'counts every skill that now loads' {
        Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'CLAUDE.md Skills' `
            -Phrase 'so all twenty-one load when Claude Code runs here'
    }

    It 'gives the version and the update their own owners in the tooling table' {
        $tooling = Get-HandSection 'Tooling'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\Version.psm1` | the `VERSION` file at the repo root: this installation''s ' +
                     'version, read and validated in one place, and never fabricated when it cannot be read |')
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\Update.psm1` | the self-update behind `/update`: the four refusals, the ' +
                     'latest release tag, the commit subjects between two releases, and the installer ' +
                     'run that moves every dependency to the release''s pins - and the once-a-day ' +
                     'new-release notice the digest prints |')
    }

    It 'lists the pin reader and the weekly pin refresh in the tooling table' {
        $tooling = Get-HandSection 'Tooling'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\Dependencies.psm1` | the pins in `dependencies.json`'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\Update-DependencyPins.ps1` | the weekly pin refresh as data, writing nothing ' +
                     'unless told the run is the weekly check')
    }

    It 'has frontmatter that parses, with the trigger in the description' {
        $fm = Get-Frontmatter $script:UpdateMd
        $fm['name']    | Should -Be 'update' -Because 'the frontmatter name must match the skill directory'
        $fm['version'] | Should -Be '1.0.0'
        $fm['description'].Contains('"/update"') |
            Should -BeTrue -Because 'the slash command has to fire the skill'
        $fm['description'].Contains('"am I on the latest?"') |
            Should -BeTrue -Because 'a skill reached only by its own name is reached by nobody'
    }

    It 'says this is not project work and needs no worker' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**This is not project work and it needs no worker.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase 'so do not write a brief, do not dispatch, and do not load `muster`'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**Run it only when the user asks.**'
    }

    It 'updates to a tag and never to a branch head' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**It never updates to a branch head.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase 'A release is a tag - a deliberate act - and a branch head is whatever was pushed last.'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '### `/update` moves to the latest TAG, never to a branch head'
    }

    It 'names all four refusals as refusals' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' -Phrase '**A dirty working tree.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' -Phrase '**A live worker.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' -Phrase '**Not on the release branch.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' -Phrase '**No release has been tagged yet.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '### Four refusals, and none of them is an edge case'
    }

    It 'reads liveness from herdr rather than from the durable record' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase ('Liveness is read from herdr rather than from the durable record, because the two ' +
                     'disagree exactly when it matters')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**Live workers are read from herdr, never from `state\crew.json`.**'
    }

    It 'tells a herdr that is down apart from a herdr that could not be asked' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**The guard tells three states apart, and never collapses the third into the first.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('A herdr whose server is not running has no live worker, and that is a fact ' +
                     'rather than a guess, because a pane dies with the server it belongs to.')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('the ordinary agent-list reader deliberately answers an unreachable herdr with ' +
                     'an empty list, which every status view wants and this guard must never accept')
    }

    It 'reads the server state itself as three-valued rather than as a boolean' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('**Every read on the way to that answer is three-valued too, not just the last ' +
                     'one.**')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('the guard reads the server state as *running*, *stopped* or *unknown*, off ' +
                     '`herdr status --json` rather than off a regex over prose, and only *stopped* ' +
                     'means no workers')
    }

    It 'believes what herdr said over what it exited with, and says why' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('**What herdr said decides that read, and what it exited with does not.**')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('the exit code for a server that is *down* has never been measured - seeing it ' +
                     'would mean stopping a server that was hosting live workers at the time')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('*Unknown* is therefore kept for a reply nobody can read at all')
    }

    It 'treats the no-releases path as the common path rather than an edge case' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**There were zero tags when this was written, so the no-releases path is the common path.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase ('the alternative - quietly pulling whatever was pushed last - is the thing this ' +
                     'deliberately does not do')
    }

    It 'creates no tag itself, and points at the procedure that does' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**It never creates or pushes a tag.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '`docs\2026-09-03-versioning-and-update.md` is where that procedure is written down'
    }

    It 'folds the release into the merge the King already performs' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**That merge is the release.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('The tag is cut on it, as one more step in a thing already being done, rather than ' +
                     'as a separate ceremony on its own schedule.')
    }

    It 'fast-forwards local main and dev after the tag is pushed, and never merges back into dev' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('**fast-forward local `main` to `origin/main` and local `dev` to ' +
                     '`origin/dev`, both fast-forward only.**')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**Never merge `main` or a release tag back into `dev`.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**A refused fast-forward is reported as a divergence, and nothing is merged**'
    }

    It 'says a pre-release tag is not a release anybody is moved to' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('**A pre-release tag is deliberately not a release `/update` will move anyone ' +
                     'to.**')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('git''s own version ordering ranks `v1.0.0-rc1` *above* `v1.0.0` unless ' +
                     '`versionsort.suffix` is configured')
    }

    It 'reports what changed as commit subjects, with no parser anywhere' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('### "What changed" is the commit subjects between the two releases, and there is ' +
                     'no parser')
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**No changelog parser.**'
    }

    It 'never forces, stashes or discards, and never reports success it did not have' {
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**It never forces, stashes, resets, rebases or merges non-linearly.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**It never reports success it did not have.**'
        Assert-Phrase -Text $script:UpdateText -Where 'the update skill' `
            -Phrase '**It never touches the user''s own state.**'
    }

    It 'states what a future change must not undo' {
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**The version stays in one file.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase '**Updates stay tagged.**'
        Assert-Phrase -Text $script:VersionDoc -Where 'the versioning record' `
            -Phrase ('nothing may convert "cannot tell whether a worker is live" into "no workers are ' +
                     'live"')
    }
}

# ---------------------------------------------------------------------------------------------
# Story analysis. The King asked for a breakdown skill after kingshand's own audit had already
# concluded that an external brainstorming skill was not for us, for three independent reasons -
# one of them structural, because a worker cannot address the user and so cannot hold a dialogue
# at all. The resolution is a split: the dialogue is the Hand's, the reading is a worker's, and
# the skill is user-invoked only so the Intake rule against volunteering a design exercise keeps
# its force. Every line of that is prose, and prose is what nothing else in this suite would miss.
# ---------------------------------------------------------------------------------------------
Describe 'counsel splits the dialogue from the reading, and only the King starts it' {
    BeforeAll {
        $script:CounselMd   = Join-Path $script:Root '.claude\skills\counsel\SKILL.md'
        $script:CounselText = Get-DocText $script:CounselMd
        $script:CounselDoc  = Get-DocText (Join-Path $script:Root 'docs\2026-09-04-story-analysis-split.md')
    }

    It 'exists as a project-local skill with frontmatter that parses' {
        Test-Path -LiteralPath $script:CounselMd |
            Should -BeTrue -Because 'a skill nothing can load is not a skill'
        $fm = Get-Frontmatter $script:CounselMd
        $fm['name']    | Should -Be 'counsel' -Because 'the frontmatter name must match the skill directory'
        $fm['version'] | Should -Be '1.0.0'
    }

    # The whole resolution of the audit's rejection rests on this pair: the King may ask, the Hand
    # may not offer. The guard is the written rule, and the mechanical version of it was rejected
    # because it takes the skill out of the Hand's listing altogether, so both halves are pinned.
    It 'is user-invoked only, in frontmatter as well as in prose' {
        $fm = Get-Frontmatter $script:CounselMd
        $fm.ContainsKey('disable-model-invocation') |
            Should -BeFalse -Because 'that key would kill the situational triggers statute requires a description to fire on'
        $fm['user-invocable'] |
            Should -Be 'true' -Because 'the King is the only way in, so his way in must stay open'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**The guard is a rule, not a mechanism.** The Hand loads this skill only when the ' +
                     'King asks for it, and never beside an answer that is already good enough. The ' +
                     'mechanical alternative was tried and rejected: `disable-model-invocation: true` ' +
                     'removes the skill from the Hand''s own listing entirely, so the Hand could not act ' +
                     'on the King''s request in his own words, and every situational trigger in the ' +
                     'description above would be dead.')
    }

    It 'the description fires on the situation and on <trigger>' -ForEach @(
        @{ trigger = '"/counsel"' }
        @{ trigger = '"break this story down"' }
        @{ trigger = '"brainstorm this with me"' }
        @{ trigger = '"where do these stories overlap"' }
    ) {
        $description = (Get-Frontmatter $script:CounselMd)['description']
        $description.Contains($trigger) |
            Should -BeTrue -Because "a skill reached only by its own name is reached by nobody, so $trigger must fire it"
    }

    It 'names the contradiction it resolves rather than routing around it' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**That is a resolution of a contradiction, not an oversight, and it is written ' +
                     'down here so nobody quietly reverses it.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'concluded **not for us**, for three independent reasons'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'workers never address the user, so that dialogue cannot happen inside a dispatch at all'
    }

    It 'resolves the Intake rule by who may ask, without weakening it' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**the Intake rule binds what the Hand offers, never what the King may ask for.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('The Hand does not volunteer an analysis beside an answer that is already good ' +
                     'enough, and does not run one to look thorough.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**An analysis authorises nothing.**'
    }

    # Hard rule 1 is the one this skill is most exposed to: the reading half is exactly the work a
    # busy Hand would do itself in one file open.
    It 'gives the dialogue to the Hand and the reading to a worker, at every step' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('| Narrowing the problem, asking what is ambiguous, agreeing the division | the ' +
                     'Hand, with the King | A worker never addresses the user, so it can ask him ' +
                     'nothing |')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('| Opening the stories, the tickets and the code, finding what overlaps | a ' +
                     'worker | Hard rule 1: the Hand routes, and never reads a project''s source |')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**A pass that has the Hand open the repository to see how the stories divide has ' +
                     'broken it**')
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '**The dialogue belongs to the Hand**, because only the Hand can reach the King.'
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '**The reading belongs to a worker**, because it is a project''s own material.'
    }

    # The skill ships to strangers. One reader's layers are front end, back end and database; the
    # next reader's are not, and a set written into the skill would be invisibly wrong for them.
    It 'treats the layer set as a per-project fact and never as a constant' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Which layers this project divides into.** This is a per-project fact and never ' +
                     'a constant.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('This skill ships to strangers, so it carries no project''s layer set, no product ' +
                     'name and no real story as an example.')
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '**No hardcoded layer set.**'
    }

    # Fail closed: an unstated layer set reads as unstated. Filling it in from another project is
    # the failure that produces several wrong tasks with a tidy shape and no visible cause.
    It 'stops on an unstated layer set rather than guessing one' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Where the project states no layer set and the King is not there to answer, say ' +
                     'the layer set is unstated and stop. Never fill it in from another project, and ' +
                     'never let a guessed set reach a brief.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('A decomposition divided along layers this project does not have is several wrong ' +
                     'tasks wearing a tidy shape.')
    }

    # Seventeen stories pasted into one session exhausted the window. Worker isolation alone does
    # not fix it, and one worker per story cannot see an overlap at all, so the map's shape and its
    # size contract are the load-bearing parts.
    It 'reads a whole story set in one worker and returns a short map' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Worker isolation alone does not fix it**, because somebody still has to hold ' +
                     'all seventeen at once to see an overlap at all.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**The shape that works, and the one to use every time: one worker reads the whole ' +
                     'set in its own full window and writes back a short map. The Hand reads the map ' +
                     'and never the stories.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'The map is short by contract, because a map as long as the stories has solved nothing'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'The overlap question is a whole-set question, so it is one worker.'
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase ('**What a future change must not undo:** the map''s size contract, and the rule ' +
                     'that the Hand reads the map rather than the stories.')
    }

    It 'makes exactness checkable rather than asserted' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**A wrong decomposition is expensive in a way a slow one is not.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**The requirement ledger** - every requirement the worker read, each one marked ' +
                     'as covered by a named task, judged ambiguous, or assumed with the number of its ' +
                     'row in the assumption table.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'A requirement missing from the ledger is a requirement nobody read'
    }

    # A breakdown compared side by side with another tool's framed a locally recorded fact as an
    # open question blocking a ticket; the other tool checked its assumptions against the records
    # first and found it. The table, the check, carrying on, and the guard against growing into an
    # implementation plan are the four parts of that habit, so each is pinned.
    It 'records unsettled points in a checked assumption table and carries on' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'and that is five parts of one written deliverable'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '3. **The assumption table** - its own section below.'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Wherever the reading meets a point the story, the ticket and the King''s settled ' +
                     'answers leave open, the worker records it as a row in one numbered table: the ' +
                     'point, the assumption made, the record checked - or "none found" - and whether ' +
                     'it blocks a ticket or can be carried.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('The ledger holds what the story says; the table is the assumed side and nothing ' +
                     'else')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**Check the project''s own records before assuming anything.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('looks for the answer in that project''s rules and criteria files, its earlier ' +
                     'reports and recorded decisions, and the code itself, and names the record that ' +
                     'settled or informed the point.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**An assumption a record already answers is not an assumption**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**Carry on past a row that can be carried; do not stop on it.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('is put to the King as one of this skill''s ordinary questions before any ticket ' +
                     'it blocks is filed.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**The table is a record, not a stage.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('an analysis that grows into a long implementation plan has stopped being a set ' +
                     'of tickets the King can file.')
    }

    It 'sends an unsettled ambiguity to the decision owner instead of settling it' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('An ambiguity the analysis could not settle and the King has to is a decision, and ' +
                     '`decree` owns what happens to it.')
    }

    It 'keeps brainstorming inside this skill rather than making a second one' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('two skills with overlapping descriptions means the wrong one loads, which ' +
                     '`statute`''s trigger hygiene owns')
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '**No second skill for brainstorming.**'
    }

    # The audit's one genuinely missing piece, and the one this skill refuses. A test that must
    # fire when the King asks for implementation work cannot live in a skill loaded only when he
    # asks for an analysis, and hard rule 1 stops the Hand evaluating one of its conditions at all.
    It 'disclaims the trigger for settling a shape first and names its home' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**This skill deliberately does not own that trigger. Its home is `muster` Step 1 ' +
                     'intake**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('The test has to fire when the King asks for implementation work, which is a ' +
                     'situation this skill is never loaded for')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('whether a story can be divided without reading code nobody has read yet, is ' +
                     'something hard rule 1 forbids the Hand from checking')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('`inquest` owns the diagnosis procedure, and `CLAUDE.md` already says a diagnosis ' +
                     'is evidence rather than authorization')
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase ('**This task decided the trigger does not belong in `counsel`. Its home is `muster` ' +
                     'Step 1 intake**')
    }

    # Roughly 22 review rounds across three tasks went into hand-written parsers of open-ended
    # formats here. A story is prose, so this is the one hazard this skill could not be allowed to
    # walk into.
    It 'builds no story parser' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Nothing in this skill extracts structure from story text with a regex, a line ' +
                     'scan or a hand-written parser.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'A parser for prose has no round after which it is finished'
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '**No story parser.**'
    }

    It 'assumes no ticket system, and keeps hard rule 3 over whatever it reaches' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**A ticket system is not assumed.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'Azure DevOps is an optional integration and absent by default'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('nothing landing in a ticket, a commit message or a pull request names an agent or ' +
                     'its tooling')
    }

    # Instructions that read as contradictions of the skill's own guards unless they are ranked:
    # the ordering trigger looks like the Hand volunteering an analysis, posture looks like warrant
    # to start one, and the read-only scope sits in the same brief as a Done-means block that opens
    # by requiring a commit. Each pair needs a stated winner, not a stated resolution.
    It 'ranks its authority rules and names which brief line wins' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**A counsel pass needs the King, whatever the posture.** The Hand never starts one ' +
                     'on its own authority, and `+yolo` does not authorise one')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**An ordinary dispatch is `muster`''s to gate, unchanged.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**That is about the dispatch decision and nothing else** - this skill neither ' +
                     'widens nor narrows that gate, and it says nothing about how the dispatch ends.')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**Wherever both could be read to apply, rule 1 wins.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Close-out is the one place this skill does narrow, deliberately, and the ' +
                     'close-out section below says how and why.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**Then say in one line which instruction wins: where the read-only scope and the ' +
                     'pasted Done-means block disagree, the read-only scope wins - over committing on ' +
                     'the branch, running the review gate, pushing, opening a pull request and merging ' +
                     'alike.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('An analysis that comes back with a commit, a pushed branch or a pull request has ' +
                     'exceeded its brief.')
    }

    # muster's lifecycle assumes work that lands or pushes, and this dispatch makes no commits at
    # all. An earlier attempt to specify the missing close-out here made counsel a second owner of
    # the lifecycle, and every patch to it exposed the next assumption muster makes. So the rule is
    # that counsel names the gap and refuses to work around it.
    It 'names the read-only close-out gap instead of inventing a lifecycle for it' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**this skill does not invent a parallel lifecycle**, because `muster` owns the ' +
                     'lifecycle and a second owner of it drifts the moment either file is edited')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('**do not set a stage `muster` does not define, do not tear the worker down on this ' +
                     'skill''s authority, and do not skip `muster`''s base-ref verification in order to ' +
                     'justify one.**')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('`muster` now has a terminal stage for such a dispatch, `reported`, and a ' +
                     'teardown rule keyed on the report living outside the worktree')
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase ('What it still lacks is a Done-means block for a dispatch that produces no ' +
                     'commits.')
        Assert-Phrase -Text $script:CounselDoc -Where 'the story-analysis record' `
            -Phrase '## The read-only close-out is deliberately left open'
    }

    It 'renders the decomposition and dispatches nothing by having read it' {
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase '**Nothing is dispatched by having been read.**'
        Assert-Phrase -Text $script:CounselText -Where 'the counsel skill' `
            -Phrase 'An accepted decomposition is a queue, not a licence.'
    }

    It 'declares its trigger inline in CLAUDE.md, with the rule that nothing volunteers it' {
        $skills = Get-HandSection 'Skills'
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase ('Invoke `counsel` when the King asks for a story, a feature or a pile of stories ' +
                     'to be broken down, analysed or brainstormed before anything is built.')
        Assert-Phrase -Text $skills -Where 'CLAUDE.md Skills' `
            -Phrase '**Never launch it unprompted**'
    }
}

# ---------------------------------------------------------------------------------------------
# Browser verification is opt-in, fails closed, and records what it saw.
#
# The failure this guards against is not a browser bug. It is a change that was never exercised
# coming back reading like one that was - so the rules that must survive are the ones that refuse
# a pass: no section means no browser step, an absent server means verification did not happen,
# and a check that could not be answered is reported rather than skipped.
#
# docs\2026-09-03-browser-verification.md owns why each of these is shaped the way it is.
# ---------------------------------------------------------------------------------------------
Describe 'witness keeps the rules that stop an unexercised change reading as a pass' {
    BeforeAll {
        $script:WitnessMd   = Join-Path $script:Root '.claude\skills\witness\SKILL.md'
        $script:WitnessText = Get-DocText $script:WitnessMd
        $script:BrowserDoc  = Get-DocText (Join-Path $script:Root 'docs\2026-09-03-browser-verification.md')
    }

    It 'has frontmatter that parses, with the situation in the description' {
        $fm = Get-Frontmatter $script:WitnessMd
        $fm['name']    | Should -Be 'witness' -Because 'the frontmatter name must match the skill directory'
        $fm['version'] | Should -Be '1.0.0'
        $fm['description'].Length |
            Should -BeGreaterThan 40 -Because 'the description is the trigger, and it must name the situation'
        $fm['description'].Contains('`## Browser checks` section') |
            Should -BeTrue -Because 'a reference skill is reached by recognising its situation, not by name'
    }

    # The opt-in. A browser step nobody asked for is cost with no answer attached, and the only
    # thing standing between that and every dispatch is this sentence.
    It 'gives no browser step to a brief that did not ask for one' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**A brief with no `## Browser checks` section gets no browser step.**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'That section is the only input this procedure takes'
        Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'the CLAUDE.md Skills section' `
            -Phrase 'A brief with no such section gets no browser step at all.'
    }

    It 'is named inline as a reference procedure with its own load trigger' {
        $skills = Get-HandSection 'Skills'
        Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
            -Phrase '`witness` - load before writing a `## Browser checks` section into a brief'
        Assert-Phrase -Text $skills -Where 'the CLAUDE.md Skills section' `
            -Phrase 'Seven more are reference procedures'
    }

    # A skill nothing delivers is a skill nobody follows, and naming one delivers nothing: skills
    # live in this repository and a worker runs in the target project's worktree. So the procedure
    # travels as a file, through the same Read-first copy every other settled file uses, and the
    # slot naming it sits above `## Done means`, which is the line the worker delivers on.
    It 'reaches the worker as a file, because a skill does not travel to another repo' {
        Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'the CLAUDE.md Skills section' `
            -Phrase ('hand the worker the file itself under `Read first` rather than naming the ' +
                     'skill: skills exist in this repository only')

        $musterMd = Join-Path $script:Root '.claude\skills\muster\SKILL.md'
        $template = @(Get-CodeFence $musterMd |
            Where-Object { $_.Contains('## Goal') -and $_.Contains('## Done means') })
        $template.Count | Should -Be 1 -Because 'the brief template is one fence'
        $t = $template[0]
        $t.Contains('## Browser checks') |
            Should -BeTrue -Because 'the browser step needs a slot in the artefact the worker reads'
        $t.Contains('read-first\SKILL.md') |
            Should -BeTrue -Because 'the worker is pointed at the copy it can actually open'
        $t.Contains('read-first\BrowserVerify.psm1') |
            Should -BeTrue -Because 'the module travels the same way, into the one place it reaches'
        $t | Should -Not -Match 'read-first\\SKILL\.md[\s\S]*?\\bin\\BrowserVerify\.psm1' `
            -Because 'the installation''s own bin\ is not a place a worker can reach'
        $t.IndexOf('## Browser checks') | Should -BeLessThan $t.IndexOf('## Done means')

        # Both paths in that slot, not just the module one. A worker inherits a server environment
        # that predates the variable, so either path written against it names no file at all.
        $slot = $t.Substring($t.IndexOf('## Browser checks'))
        $slot = $slot.Substring(0, $slot.IndexOf("`n## "))
        $slot | Should -Not -Match '\$env:KINGSHAND_HOME' -Because 'a worker cannot expand it'

        # Every other section of the template stays in every brief. This one arriving by accident
        # is a browser step on a migration, so the fence itself has to say to delete it.
        $t.Contains('## Browser checks  <- delete this whole section unless the task renders something to look at') |
            Should -BeTrue -Because 'the only optional section needs the marker inside the fence'
    }

    # A record nobody reads back is an assertion again. The worker writes the verdict, and these
    # are the two places on the Hand's side that have to act on it - otherwise a change that was
    # never exercised lands looking exactly like one that was.
    It 'reads the verdict back before the work is called done or landed' {
        $step6 = Get-MusterStep 'Step 6 - Completion'
        Assert-Phrase -Text $step6 -Where 'muster Step 6' `
            -Phrase '**A brief that asked for browser checks needs a report that answers them.**'
        Assert-Phrase -Text $step6 -Where 'muster Step 6' `
            -Phrase ('A report without one is the same failure as a missing report and gets the ' +
                     'same treatment')
        Assert-Phrase -Text $step6 -Where 'muster Step 6' `
            -Phrase '**Read the verdict on that block and relay it as a finding.**'

        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate floors' `
            -Phrase ('Never land a browser verdict that is not `verified`. A brief that asked for ' +
                     'browser checks and came back `failed`, `not verified` or with no ' +
                     '`## Browser verification` block at all goes to the user, on any posture.')
    }

    # Both ways: no section on a task that renders nothing, and no bare list of things to look at
    # on a task that does.
    It 'keeps the section out of every brief that does not need one' {
        $step2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief' -ToHeading 'The review surface'
        Assert-Phrase -Text $step2 -Where 'muster Step 2' `
            -Phrase '**`Browser checks` is the one optional section, and it is optional both ways.**'
        Assert-Phrase -Text $step2 -Where 'muster Step 2' `
            -Phrase ('**hand the worker the two files the step runs on rather than their names**')
        Assert-Phrase -Text $step2 -Where 'muster Step 2' `
            -Phrase '**Those copies do not discharge the index line.**'
    }


    # The server disconnected twice inside one conversation, so this path runs often. An absent
    # browser has exactly one honest outcome and it is not a quiet one.
    It 'treats an absent browser as verification that did not happen' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**When `$tools.available` is false, stop and write the record.**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'the change was not exercised in a browser'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Never let that read as a pass**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'never soften it to "verified by inspection"'
    }

    It 'loads the browser tools in one call, and asks for every tool it then requires' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'load them in **one** call rather than one call per tool'

        # The fence is what a reader copies. A skill that tells you to load a narrower set than
        # its own availability check demands would fail closed on every run, for ever.
        Import-Module (Join-Path $script:Root 'bin\BrowserVerify.psm1') -Force
        $fence = @(Get-CodeFence $script:WitnessMd |
                       Where-Object { $_.Contains('select:mcp__claude-in-chrome__') })
        $fence.Count | Should -Be 1 -Because 'one batched load, stated once'
        foreach ($tool in (Get-BrowserRequiredTools)) {
            $fence[0].Contains($tool) |
                Should -BeTrue -Because "the batched load must include $tool, which the check requires"
        }
    }

    # The King's standing rule is that nothing changes on a server without his word. A
    # verification step is not an exemption from it.
    It 'stays read-only unless the brief authorised the action by name' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Anything that changes state on a server is different, and the brief has to authorise it.**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'the check is recorded `not checked` with the reason, and you move on'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Do not ask** - there is nobody attached to a background worker'
    }

    It 'defers to the queued confirmation posture instead of growing a second one' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Do not build a second confirmation path here**'
    }

    # One stray confirm costs the whole run, and nobody is there to dismiss it.
    It 'forbids opening a dialog, and says what to do instead' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**there is nobody attached to a background worker**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'Do not click a control that is guarded by a confirmation'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'log it and read it back with `read_console_messages`'
    }

    # Any process older than a variable reads it empty from $env:, while the registry has it. A bare
    # $env: read is the failure there, and it looks exactly like a wrong password.
    It 'reads a login from the environment and never writes it down' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase ('**No credential is ever written into this skill, a brief, a report or any ' +
                     'file under `data\`.**')
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Never fall back to a bare `$env:NAME` read**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'the silent failure looks exactly like a wrong password'
        # Measured false twice: the server composes a fresh environment for each worker it starts.
        $script:WitnessText.Contains('invisible to every worker that server starts') |
            Should -BeFalse -Because 'a worker does see a variable set after its server started'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'the server composes a fresh environment for each worker it starts'

        # The worked example must not do the thing the rule beside it forbids: an unassigned call
        # prints the login into a pane whose scrollback the Hand reads.
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Be honest about what that costs.**'
        $fences = @(Get-CodeFence $script:WitnessMd |
                        Where-Object { $_.Contains('Get-BrowserCredentialValue') })
        $fences.Count | Should -Be 1
        $fences[0] | Should -Match '\$\w+\s*=\s*Get-BrowserCredentialValue' `
            -Because 'the example assigns the login rather than echoing it'
    }

    # The headline requirement: a record of what was seen, per check, with nothing dropped.
    It 'gives every check one of three outcomes and skips none of them' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**an item that could not be checked is reported, never skipped**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase ('**`verified`** with what was observed, **`failed`** with what was observed ' +
                     'instead, **`not checked`** with the reason')
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'a pass with no evidence behind it is exactly what this replaces'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Copy the check ids out of the brief before you start**'
    }

    # A record built at the end from what the worker remembers doing is how a check goes missing,
    # and the ids the brief declared are the only thing that catches it. The skill's own snippet
    # has to hand them over, and the function has to take them.
    It 'answers on the checks the brief declared, not just the ones the worker reported' {
        Import-Module (Join-Path $script:Root 'bin\BrowserVerify.psm1') -Force
        (Get-Command Get-BrowserVerificationRecord).Parameters.ContainsKey('Declared') |
            Should -BeTrue -Because 'the skill tells the worker to pass the declared ids'

        $fence = @(Get-CodeFence $script:WitnessMd |
                       Where-Object { $_.Contains('Get-BrowserVerificationRecord') })
        $fence.Count | Should -BeGreaterThan 0
        foreach ($f in $fence) {
            $f.Contains('-Declared') |
                Should -BeTrue -Because 'every call a worker copies has to carry what was asked for'
        }
    }

    It 'keeps the evidence as text, in the one file that survives teardown' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase '**Screenshots and recordings are not evidence this produces**'
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'write it into `report.md` under `## Browser verification`'
    }

    It 'says which worker drives the browser, and what that costs' {
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase ('**The worker making the change does, at the end of its own task, before it ' +
                     'runs the review gate.**')
        Assert-Phrase -Text $script:WitnessText -Where 'witness' `
            -Phrase 'Not a second worker afterwards.'
    }

    It 'gives the module its own row in the tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\BrowserVerify.psm1` | the three answers a browser check must not give ' +
                     'from memory: whether the browser tools all loaded, where a login is set ' +
                     'without ever writing it down, and what a run of checks verified, failed or ' +
                     'could not check |')
    }

    It 'records why the opt-in is not a registry field, and what would change that' {
        Assert-Phrase -Text $script:BrowserDoc -Where 'the browser verification record' `
            -Phrase '## The opt-in lives in the brief, not the registry'
        Assert-Phrase -Text $script:BrowserDoc -Where 'the browser verification record' `
            -Phrase '**What would change this decision:**'
    }

    It 'records the measurement behind the credential rule' {
        Assert-Phrase -Text $script:BrowserDoc -Where 'the browser verification record' `
            -Phrase '**Do not replace that second read with a bare `$env:` lookup.**'
        Assert-Phrase -Text $script:BrowserDoc -Where 'the browser verification record' `
            -Phrase ('**an item that could not be checked is reported, never skipped.**')
    }

    # The record once concluded every worker inherits its server's start-up environment, and a
    # later note measured the opposite on the real dispatch path. The two must not disagree again.
    It 'agrees with the environment note that a worker is not stale' {
        Assert-Phrase -Text $script:BrowserDoc -Where 'the browser verification record' `
            -Phrase '## A shell''s environment can be stale, and a worker''s is not'
        $script:BrowserDoc.Contains('Every worker it starts inherits the environment as it was') |
            Should -BeFalse -Because 'docs\2026-09-04-worker-environment-propagation.md measured the opposite'
    }
}

Describe 'the tracked settings note says who the file reaches' {
    # The file is tracked, so it is in every worker worktree and in the gate's checkout. A note
    # claiming it reaches the Hand alone invites putting a key there meant for the Hand alone.
    It 'names every worker worktree and the review gate''s checkout' {
        $settings = Get-Content -LiteralPath (Join-Path $script:Root '.claude\settings.json') -Raw |
            ConvertFrom-Json
        $note = $settings.'$note'
        Assert-Phrase -Text $note -Where 'the .claude\settings.json note' `
            -Phrase ('it is in every worker worktree cut from this repository and in the review ' +
                     'gate''s checkout, and every key here reaches all of them')
        $note.Contains('affects the Hand only') | Should -BeFalse
    }
}

# The per-project rules file, and the one rule that makes it worth having: it reaches a worker
# mechanically. Delivery by memory has already failed once here - a settled brand spec sat in data\
# naming itself the input to the website brief while the site shipped without its logo, favicon,
# tagline or palette, because no brief named the file. A per-project file is that failure with a
# shorter fuse, because it applies to every task in the project rather than one.
Describe 'a project carries standing rules that reach every worker without being passed' {
    BeforeAll {
        $script:RulesOwn    = Get-HandSection 'What you own'
        $script:RulesRoute  = Get-HandSection 'Knowledge routing'
        $script:RulesAnnex  = Get-DocText $script:ImportMd
    }

    It 'CLAUDE.md names the file and says what it is for' {
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase ('`data\rules-<project>.md` - one project''s standing rules: conventions, ' +
                     'vocabulary, ticket tagging and casing, folders never to touch, branch naming, ' +
                     'environment facts, and where a login is kept.')
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase 'Not criteria and never self-reported against'
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase '`annex` owns its format and offers to create it at import.'
    }

    # The actual requirement. Everything else is supporting: a file the Hand has to remember to
    # pass is a file that gets forgotten, and the forgetting is silent.
    It 'CLAUDE.md says the dispatcher delivers all of them without being asked' {
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase ('**All four reach a worker mechanically. `bin\Dispatch-Worker.ps1` ' +
                     'attaches whichever of them exist to every brief for that project and ' +
                     'names each copy in the file it writes beside the brief,**')
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase 'so delivery never depends on your remembering to pass one'
    }

    # This repository is public, data\ being gitignored is one `git add -f` from a permanent leak,
    # a read-first file is copied per dispatch and outlives every worker, and report.md is durable
    # and indexed. Three concrete routes out, none hypothetical.
    It 'a credential value is never written into either file' {
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase ('Never store a credential value in any of them: name the environment variable ' +
                     'or the credential-store entry that holds it, and nothing else.')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**A credential value is never written here, or in `done-<name>.md`. Name the ' +
                     'pointer.**')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase 'one `git add -f` away from a permanent, unwithdrawable leak'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase 'duplicated once per worker and outlive every one of them'
    }

    # Measured rather than assumed, because the failure it would have caused is indistinguishable
    # from a wrong password: a pointer to a variable no worker can see.
    It 'the import skill records that a variable set today reaches a worker' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('Measured 2026-09-04 against a herdr server that had been up for over 24 ' +
                     'hours: a variable created after the server started was visible to a shell ' +
                     'the server spawned seconds later')
    }

    # A one-sentence result nobody can re-check is a belief. The note carries the method and the raw
    # output, so a later session can run it again rather than take this on trust - and the skill
    # points at it, because a note nothing references is a note nobody opens.
    It 'the measurement behind that claim is recorded where it can be re-run' {
        $note = Join-Path (Split-Path $PSScriptRoot -Parent) `
                          'docs\2026-09-04-worker-environment-propagation.md'
        Test-Path -LiteralPath $note | Should -BeTrue
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase 'docs\2026-09-04-worker-environment-propagation.md'

        $text = Get-Content -LiteralPath $note -Raw
        foreach ($required in @(
            'PROBEVAL=[set-after-server-start-034115]',   # the raw output, not a paraphrase of it
            '2026-09-02 22:56',                           # server start, against a 2026-09-04 test
            'herdr workspace create',                     # the method, step by step
            'herdr pane run',
            'herdr pane read',
            'Re-running it')) {
            $text.Contains($required) | Should -BeTrue -Because "the note must record '$required'"
        }
    }

    It 'the import skill offers the file at import and writes nothing when there is nothing to write' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '**Ask, in one line, whether this project has standing rules a worker must know**'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase 'If they name none, **write nothing**.'
    }

    # Rules and criteria are different things handled differently, and conflating them is what this
    # file exists to undo: a worker recording n/a against "our tickets are tagged NG-" dilutes the
    # self-check on the lines that are really tested.
    It 'the import skill separates rules from criteria and says how to tell them apart' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '**It holds rules and context, never criteria.**'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('A criterion is something a worker can report `pass` or `fixed` against, and ' +
                     'those belong in `data\done-<name>.md`')
        Assert-Phrase -Text $script:RulesRoute -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Test the two apart by asking whether a worker could report pass or fixed ' +
                     'against it; where it could not, it is a rule and not a criterion.')
    }

    # The King asked for a year, and meant it. chronicle curates against a budget and archives what
    # goes stale, so without this a curation pass eventually deletes a standing instruction.
    It 'nothing expires the file' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '**Nothing expires this file.**'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase 'it stands until the King changes or removes it'
        Assert-Phrase -Text $script:RulesRoute -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('All three are outside `chronicle`''s budget and its sweep, and nothing ' +
                     'expires them.')
    }

    # A family is a set of repositories that share one set of conventions. Without it, a fact several
    # of them share has to be repeated in each one's rules file, where the copies drift the moment
    # one is edited - or written once somewhere no brief names, where it reaches nobody, which is the
    # settled-spec failure the whole read-first mechanism exists to close.
    It 'CLAUDE.md names the family file and says which one wins' {
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase ('`data\families\<name>.md` - the same file for a whole family of projects, ' +
                     'reaching every project whose registry entry carries a `+family:<name>` token.')
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase ('**The project''s own file wins where the two disagree**, and it is the more ' +
                     'specific of the two.')
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase '`annex` owns this format as well, and'
    }

    # The Hand writes the ticket text itself, so it has to read the shared conventions before it
    # does - the copies reach the worker, not the session composing the work item.
    It 'CLAUDE.md sends the Hand to the family file before it writes a ticket' {
        $intake = Get-HandSection 'Intake judgement'
        Assert-Phrase -Text $intake -Where 'CLAUDE.md intake' `
            -Phrase ('**Where that project registry entry carries a `+family:` token, read ' +
                     '`data\families\<name>.md` too**')
        Assert-Phrase -Text $intake -Where 'CLAUDE.md intake' `
            -Phrase 'where the two disagree the project''s own file wins'
    }

    # The digest prints once at session open, so a project annexed into a family mid-session would
    # never satisfy a digest-gated rule. The dispatch-time entry read is the surface that sees it,
    # so it has to show the field the entry now carries.
    It 'muster shows the family on the dispatch-time registry read' {
        Assert-Phrase -Text (Get-MusterStep 'Step 1 - Intake') -Where 'muster Step 1' `
            -Phrase 'Format-List name, path, rawMode, yolo, merge, family'
    }

    It 'CLAUDE.md routes a rule shared by several projects to the family file' {
        Assert-Phrase -Text $script:RulesRoute -Where 'CLAUDE.md knowledge routing' `
            -Phrase ('Where the rule holds for a whole family of projects rather than one, it goes ' +
                     'in that family''s `data\families\<name>.md` instead, and only their registry ' +
                     'entries decide who is in the family.')
    }

    # annex owns the rules file's format, so it owns the family's too - and the one thing import must
    # not do is write the shared file, because adding a project to a family says which rules it
    # should get and not what they are.
    It 'the import skill owns the family, its token and its file' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '## Step 4c - Offer the family, where this repository shares its conventions'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**A family is a set of repositories that work the same way**')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '**Do not write the family''s file here.**'
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**A declared family with no file yet is an ordinary state**')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**Where the family''s file and the project''s own disagree, the project''s ' +
                     'own wins**')
    }

    # The King's 2026-10-30 answer on where the family's file is indexed. Registration lists it only
    # when it is already there, because an entry pointing at nothing is `missing` drift whose
    # documented remedy deletes the line before the file arrives - so the writer of the file owes
    # the listing for every member, and annex is the one place that says so.
    It 'the import skill owns who indexes the family file, and when' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**The family''s file is indexed under every project in the family, and who ' +
                     'does it depends on whether the file exists yet.** This section owns that ' +
                     'obligation; every other mention points here.')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**Registering a project into a family indexes the file only when it already ' +
                     'exists.**')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('**Whoever writes the family''s file indexes it for every project then in the ' +
                     'family**')
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase '**List it per member project, not once in the root index.**'
    }

    It 'CLAUDE.md points at annex for who indexes the family file' {
        Assert-Phrase -Text $script:RulesOwn -Where 'CLAUDE.md ownership' `
            -Phrase 'Step 4c owns who indexes it for each project in the family and when.'
    }

    # Removing the token is one of the two ways the attachment is meant to be undone, and it is the
    # one the per-project pruning cannot reach - so the skill has to say it is supported.
    It 'the import skill says taking the token off retires the family file' {
        Assert-Phrase -Text $script:RulesAnnex -Where 'the import skill' `
            -Phrase ('Removing a `+family:` token is supported and reversible: the next dispatch of ' +
                     'any ticket in that project takes the family''s copy and its `Read first` line ' +
                     'back out, and putting the token back restores both.')
    }

    It 'muster keeps the family file out of the paste and out of -ReadPath too' {
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('`data\families\<name>.md` goes the same way, for a project whose registry entry ' +
                     'carries a `+family:` token: attached by dispatch, never passed, never pasted, ' +
                     'never reported against')
        # Asked-for is not the same as enforced, and this one is enforced - so the skill has to say
        # which, or the Hand reads a convention where there is a refusal.
        Assert-Phrase -Text $script:MusterText -Where 'muster Step 2' `
            -Phrase ('**Never passed is enforced rather than asked for**: dispatch refuses a ' +
                     '`-ReadPath` naming that file')
    }

    It 'muster says the family line carries the precedence and the token retires it' {
        $step = Get-MusterStep 'Step 4 - Dispatch'
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('the family''s last of the four, saying in so many words that the project''s ' +
                     'own file wins where the two disagree')
        Assert-Phrase -Text $step -Where 'muster Step 4' `
            -Phrase ('taking the `+family:` token off the entry retires the family''s file the same way')
    }

    # A gate every project in a family satisfies by rote refuses nothing for the whole family at
    # once, which is the per-project failure at a larger scale.
    It 'muster says the family file cannot discharge the index gate either' {
        Assert-Phrase -Text (Get-MusterRegion -FromHeading 'Step 2' -ToHeading 'Step 3') `
            -Where 'muster Step 2' `
            -Phrase ('worst of all the family''s file, which would switch the gate off for every ' +
                     'project in the family at once')
    }

    # The snapshot carries the field, so the skill whose only permitted data source is that snapshot
    # has to be told to report it - the merge finding one field along, and the same failure shape.
    It 'survey reports the family beside the posture' {
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\survey\SKILL.md')) `
            -Where 'the survey skill' `
            -Phrase ('`family` is the family of projects this one belongs to, or the empty string ' +
                     'where it belongs to none - report it beside the posture where it is set, ' +
                     'because it decides which shared rules file every worker dispatched there ' +
                     'carries.')
    }

    # The rationale a later change has to argue against rather than rediscover: why a token and not
    # prose, why the absence is the empty string, and why the retired case reads a directory.
    It 'the design note records what a later change must not undo' {
        $note = Join-Path (Split-Path $PSScriptRoot -Parent) 'docs\2026-09-10-family-rules-file.md'
        Test-Path -LiteralPath $note | Should -BeTrue
        $text = Get-Content -LiteralPath $note -Raw
        foreach ($required in @(
            '**It is not a word**',
            'The dispatcher never reads a file name out of the brief''s prose.',
            'The family''s file does not discharge the index gate.',
            'A project in no family dispatches byte-identically to a build without this change.',
            'A family''s file and a project''s own file cannot be the same file.',
            'a separate directory makes the collision **impossible rather than checked**',
            'reinstates a collision this design removed, and owes both guards back')) {
            $text.Contains($required) | Should -BeTrue -Because "the note must record '$required'"
        }
    }

    # The dispatcher writes to the brief now, and statute said in plain words that it never did.
    It 'statute no longer claims the dispatcher never writes to a brief' {
        $g = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $g -Where 'the statute skill' `
            -Phrase ('it does add lines for a brief - one `Read first` line per standing file it ' +
                     'attached for the resolved project, in the dispatch file beside the brief ' +
                     'rather than in the brief itself')
        $g.Contains('it never adds a line to a brief') |
            Should -BeFalse -Because 'the dispatcher does add lines to a brief now'
    }
}

Describe 'a parked decision reaches the Hand, and the answer reaches the worker back' {
    # A worker is a detached process with nobody attached. `petition` said it routes an ask-user
    # finding to the Hand and nothing implemented that route, so on 2026-09-01 a worker decided five
    # of them itself - correctly, by breaking the rule, because following it meant hanging. The route
    # is built entirely from what already existed: `report.md` is written mid-run, the Step 4 wait
    # already wakes on a settled worker, `axi run` already returns at the gate leaving the run
    # parked, and `Send-HerdrPrompt` already steers a live worker.
    #
    # What the route's *state* rides on was replaced after nine review rounds. It used to be a fixed
    # heading and an entry protocol inside `report.md`, read as prose - so every round turned up one
    # more shape nobody had listed, and the rules for reading it ended up longer than the route
    # itself. It is now `waiting_on` on the worker's own crew record: a nullable pointer at the
    # tasks-axi hold carrying the decision. Its presence is the state, so there is nothing to
    # enumerate and no next shape to discover.
    BeforeAll {
        $script:RouteBlocks = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains("Implemented and committed on this worktree's branch.") } |
            ForEach-Object { ConvertTo-NormalisedText $_ })
        $script:RouteStep6  = Get-MusterStep 'Step 6 - Completion'
        $script:RouteHold   = Get-DocText $script:HoldMd
        $script:RouteFences = @(Get-CodeFence $script:MusterMd)
    }

    It 'all five Done-means blocks send an unsettled decision to the report as prose' {
        $script:RouteBlocks.Count | Should -Be 5
        foreach ($block in $script:RouteBlocks) {
            $block.Contains('**Write it as prose, the way you would put it to a colleague at their desk.**') |
                Should -BeTrue -Because 'the report carries the question and the reasoning, which is what prose is for'
            # Scoped to the question, never to the file. Written as a flat claim about report.md it
            # contradicted the one line a parley brief does ask a worker to reproduce verbatim, and
            # a worker holding both instructions drops the marker Step 7's floor matches.
            $block.Contains('Nothing parses the question you write here, so there is no heading to match exactly, no slug to keep and no marker to get wrong') |
                Should -BeTrue -Because 'a worker told to write a marker exactly is a worker that can get it wrong'
            $block.Contains('Nothing parses this file') |
                Should -BeFalse -Because 'as a claim about the whole file it contradicts the no-gate marker'
        }
    }

    # The whole point of the replacement, asserted as an absence. Every one of these strings was a
    # thing a worker had to produce exactly so the Hand could parse it back, and each was a state
    # some review round found one more shape of.
    It 'no block asks a worker to write a marker the Hand parses back' {
        foreach ($block in $script:RouteBlocks) {
            $block.Contains('## Waiting on a decision') |
                Should -BeFalse -Because 'the route stopped reading its state out of the report'
            $block.Contains('`###` sub-heading') |
                Should -BeFalse -Because 'an entry protocol is a format, and a format has malformed cases'
            $block.Contains('on a line starting `Answer:`') |
                Should -BeFalse -Because 'whether a decision is answered is the hold, not a line in a file'
        }
    }

    # The load-bearing half for the worker: ending a turn is not the same as ending the work. A
    # worker that reads it as "stop" undoes its own change or reports failure, and the parked run
    # loses everything it was holding.
    It 'all five say ending the turn is not ending the work, and forbid unwinding it' {
        foreach ($block in $script:RouteBlocks) {
            $block.Contains('**Ending your turn is not the end of your work.**') |
                Should -BeTrue -Because 'stopping and waiting are different, and the worker has to be told which'
            $block.Contains('The answer comes back to you as an ordinary prompt and you carry on from there') |
                Should -BeTrue -Because 'the worker must know an answer is coming, or it will not wait for one'
            $block.Contains('do not undo what you have done, do not pick a different task, and do not report the work as failed') |
                Should -BeTrue -Because 'a worker that unwinds its own change while waiting loses the run'
            $block.Contains('A second question later is just another question, written the same way.') |
                Should -BeTrue -Because 'parking twice needed a rule of its own only while the report held the state'
        }
    }

    # Only the three no-mistakes blocks have a gate, so only they carry the parked-run half. Pinned
    # at three rather than five so moving it into a block with no gate fails here.
    It 'the three no-mistakes blocks leave the gate run parked rather than aborting it' {
        $parked = @($script:RouteBlocks | Where-Object { $_.Contains('**Leave the run parked while you wait.**') })
        $parked.Count | Should -Be 3 -Because 'a review gate exists only in the three no-mistakes variants'
        foreach ($block in $parked) {
            $block.Contains('the run still owns the branch and every fix commit it has already made') |
                Should -BeTrue -Because 'the reason to leave it parked is what stops someone aborting it'
            $block.Contains('Do not abort it, do not start a second run') |
                Should -BeTrue -Because 'an abort strands the gate fix commits in its own staging repo'
            $block.Contains('apply it with `no-mistakes axi respond` on that same run') |
                Should -BeTrue -Because 'the answer continues the parked run rather than starting a new one'
        }
    }

    # --yes is the exact flag that lets a worker decide its own ask-user findings: the tool documents
    # it as auto-resolving every gate including ask-user findings, with no escalation. Naming it is
    # the difference between a prohibition a worker can apply and one it cannot.
    It 'and forbid the one flag that would let a worker decide the finding itself' {
        $parked = @($script:RouteBlocks | Where-Object { $_.Contains('**Leave the run parked while you wait.**') })
        foreach ($block in $parked) {
            $block.Contains('never pass `--yes` - that flag decides ask-user findings itself with no escalation, which is the one thing you may not do') |
                Should -BeTrue -Because 'the worker never decides its own ask-user finding, and this is how it would'
        }
    }

    # And the other way it would, which needs no flag at all. Routing a gate ask-user finding into
    # the decision bullet put the pre-existing stated-assumption escape hatch directly behind it: a
    # worker could write "assuming he wants the shorter copy", respond to the gate with its own
    # answer and carry on. The escape hatch stays - it is the ordinary case - but not for these.
    It 'the assumption escape hatch is closed to a gate ask-user finding' {
        $parked = @($script:RouteBlocks | Where-Object { $_.Contains('**Leave the run parked while you wait.**') })
        $parked.Count | Should -Be 3
        foreach ($block in $parked) {
            $block.Contains('Where you can proceed on a stated assumption instead, do that: record the assumption in `report.md` and continue rather than stopping.') |
                Should -BeTrue -Because 'the ordinary case still prefers a recorded assumption to stopping'
            $block.Contains('**A finding the gate classified `ask-user` is never one of those.**') |
                Should -BeTrue -Because 'an assumption stated over one of those is the worker answering it itself'
            $block.Contains('write it down as the bullet above says and wait, however obvious the answer looks from here') |
                Should -BeTrue -Because 'the worker needs the alternative named, not only the prohibition'
        }
    }

    # muster names a Done-means bullet by its text and never by its position, and says so where the
    # `Drive the pipeline` line is introduced. An ordinal here pointed four bullets short of the one
    # it meant - at `Drive the pipeline through to a pull request` - so a worker reading literally
    # drove a parked gate finding to a PR instead of writing it down and waiting.
    It 'the parked-run bullet names the bullet it defers to by its text' {
        $parked = @($script:RouteBlocks | Where-Object { $_.Contains('**Leave the run parked while you wait.**') })
        $parked.Count | Should -Be 3
        foreach ($block in $parked) {
            $block.Contains('it takes the `When you reach a decision your brief does not settle` bullet below') |
                Should -BeTrue -Because 'a bullet named by position points at whatever was inserted above it since'
            $block.Contains('so it takes the bullet below') |
                Should -BeFalse -Because 'that ordinal pointed at the pull-request bullet instead'
        }
    }

    # A parked worker settles, shows no prompt and has written its report, so it passes Step 6's
    # three facts exactly as a delivery does. Something has to tell them apart or the Hand tears
    # down a worker that is mid-run - and that something is now a field rather than a file.
    It 'Step 6 tells a parked worker from a finished one by the pointer, not the report' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**A worker parked on a decision passes all three and is not finished either.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('What separates it from a delivery is not in that file at all - **it is ' +
                     '`waiting_on` on the worker''s own record:**')
    }

    # Two values and no third, which is the property the whole change was made for. Absent is
    # normalised to null on the way in by Crew.psm1, so nobody downstream gets a third case to
    # handle and nobody has to enumerate one.
    It 'the pointer has two values, and absent is not a third' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The field is set or it is not, and there is no third value. A null means ' +
                     'no park has been recorded on this record, and never that there is nothing ' +
                     'to answer; set means it parked, and the field names the hold carrying what ' +
                     'it parked on.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`Import-CrewState` gives every record the field whether or not it was saved ' +
                     'with one, so absent and null are one case rather than two.')
    }

    # The field is write-once-per-park and never cleared, and that is what keeps its null honest.
    # Clearing it on the way back out gave one null two opposite meanings - never parked, and
    # parked-answered-and-carried-on - which the route then had no way to tell apart.
    It 'Step 6 never clears the pointer, and says what a cleared one would cost' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**It is written on the turn the worker parks and never cleared**, so it ' +
                     'keeps naming that hold for the rest of the worker''s life')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The pointer is not cleared here, or anywhere, ever - there is no verb for ' +
                     'it.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Clearing it would put two opposite meanings on one null - a worker that ' +
                     'never parked, and a worker that parked, was answered and carried on')
        $script:RouteStep6.Contains('Clear-CrewWaitingOn') |
            Should -BeFalse -Because 'the verb was removed, and a step that still calls it is a step that cannot run'
    }

    # The half the field does NOT carry, stated where the field is introduced so nothing downstream
    # has to infer it. Whether the decision is still owed is the hold's, and reading it off the
    # pointer is how a pointer turns back into a state machine.
    It 'Step 6 leaves open-or-closed to the hold rather than reading it off the pointer' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Whether that decision is still outstanding is not this field''s to say, ' +
                     'and nothing here restates it.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('open and the worker is waiting, closed and it is answered, with the ' +
                     '`answered:` or `declined:` note `decree` requires on the close saying what ' +
                     'was decided')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Two sources, each owning its own half. `decree` owns the hold''s lifecycle ' +
                     'and `petition` owns who may answer it')
        # And the read itself is runnable, because a described command is one nobody has run.
        @($script:RouteFences | Where-Object { $_.Contains('$key = $rec.waiting_on') }).Count |
            Should -Be 1 -Because 'the open-or-closed half is read from the queue, not guessed'
    }

    # Said in the file itself, so a reader who finds the old heading in git history reads it as
    # superseded rather than as a rule somebody lost - and so a later editor knows that putting the
    # state back into the report is a reversal rather than a tidy-up. The evidence behind it is
    # narrative, so it lives in the dated note and the step cross-references it rather than
    # carrying it on every load.
    It 'Step 6 says the prose state it replaced was replaced deliberately' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**This replaced a heading the Hand used to read out of `report.md`, and the ' +
                     'replacement was deliberate.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`docs\2026-09-04-parked-decision-route.md` carries the evidence and what a ' +
                     'future change must not undo.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('The report still carries the question and the reasoning, which is what prose ' +
                     'is good for; it stopped being where the system reads whether.')
    }

    # $w is Step 4's wake object and the three completion facts are read off it. Binding the crew
    # record over it inside the same step leaves the instructed re-read returning $null, so the
    # names are kept apart and the reason is stated where the second object is introduced.
    It 'Step 6 keeps the crew record and the wake object under different names' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**Inside this step the worker''s record is `$rec` and never `$w`.**'
        # Scoped, because Step 7 and Step 8 legitimately bind the record to $w with no wake object
        # in scope - an unscoped rule invites a later editor to churn them into agreement.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('The rule is this step''s alone: Step 7 and Step 8 bind the record to `$w` ' +
                     'with no wake object in scope, and neither is a collision to go and tidy.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('binding the record over it leaves a later read of the wake returning `$null` ' +
                     'under normal mode and throwing under `Set-StrictMode`')
        @($script:RouteFences | Where-Object { $_.Contains('$w = Get-CrewWorker') -and
            $_.Contains('waiting_on') }).Count |
            Should -Be 0 -Because 'the wake object must survive the pointer read'
    }

    # The field is the discriminator, but nothing writes it except a Hand who read the report - so
    # on a worker's FIRST park the pointer is null for want of a reader, not for want of a
    # decision. Without an ordered instruction to read on a null, the parked worker passes all
    # three facts, takes `gating`, lands and is torn down with its question answered nowhere. The
    # order has to be stated as an instruction, not left as a property of the field.
    It 'Step 6 orders the report read on every wake the worker is not waiting' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**So the order is fixed. After the three facts, read the pointer - and ' +
                     'unless it names a hold that is still open, read ' +
                     '`$env:KINGSHAND_HOME\data\<id>\report.md` before you may treat that worker ' +
                     'as a delivery:**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**A null says no park has been recorded on this record, and nothing ' +
                     'more.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('the field is only ever written by a Hand who read that report, so on a first ' +
                     'park it stays null until somebody looks')
        # A steered worker goes back to work and can reach a SECOND decision. Excusing the read on
        # a closed hold is how that one is landed and torn down with its question answered nowhere,
        # which is the same irreversible failure the first park's read exists to prevent.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**A pointer naming a closed hold does not excuse the read either.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a steered worker goes back to work and can reach a second decision its brief ' +
                     'does not settle just as easily as the first')
        # Exactly one exemption, and it is the one where the worker is not delivering anything.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The one wake that needs no report read is a pointer naming a hold still ' +
                     'open**')
        # And no count anywhere: "once" is what made the rule depend on how many times anyone had
        # looked rather than on what the two sources say.
        $script:RouteStep6.Contains('That read of the report happens once') |
            Should -BeFalse -Because 'a counted read cannot see a worker that parks a second time'
    }

    # The one place the report is still read for this, and the turn the pointer is set. Registering
    # without pointing leaves the decision durable but the worker unmarked, so the landing gate and
    # the teardown both read it as delivered.
    It 'Step 6 sets the pointer in the same turn it registers the decision' {
        # The trigger is keyed on what the queue covers, not on the pointer being null - a second
        # park arrives with the closed hold of the first still named, and it is the same trigger.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Where the report names a decision the worker''s brief did not settle and ' +
                     'no hold of this worker''s covers it, that is `decree`''s trigger and nobody ' +
                     'has pulled it yet.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('A first park reaches it with a null pointer and a second with a pointer ' +
                     'naming the closed hold of the decision before it; both are the same trigger')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'Register the decision there, and record the key it was registered under in the same turn'
        # A person reading a question, and a rule stated as a condition rather than as a count.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**That read is a person reading a question rather than a check parsing a ' +
                     'file, and it is the same read the fixed order above requires - not a second ' +
                     'one.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('It is not counted, and it is not "once per worker": a worker steered past ' +
                     'one decision can reach another')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a restart, a compaction or a session that dispatched nothing reads two ' +
                     'recorded values instead of re-deriving one from prose')
    }

    # One writer and no way back, because the field is the only way the route records that a park
    # happened. A Hand editing crew.json by hand is a Hand writing a key that matches no hold.
    It 'Step 6 carries one runnable call for setting the pointer, and none for unsetting it' {
        $set = @($script:RouteFences | Where-Object {
            $_.Contains('Set-CrewWaitingOn -State $s -WorkerId "<id>" -HoldKey "<the key decree registered it under>"') })
        $set.Count | Should -Be 1 -Because 'the pointer is set in one place, when the decision is registered'
        $set[0].Contains('Save-CrewState -State $s -Path $env:KINGSHAND_HOME\state\crew.json') |
            Should -BeTrue -Because 'a pointer that was never saved does not survive the session it was set in'

        @($script:RouteFences | Where-Object { $_.Contains('Clear-CrewWaitingOn') }).Count |
            Should -Be 0 -Because 'there is no clearing verb, and a fence calling one would not run'
    }

    # No table, and that is the assertion. Nine rounds of findings were each one more row nobody had
    # listed; a field that is set or null has no rows. If a later edit rebuilds an enumeration over
    # this state, this fails.
    It 'Step 6 enumerates no states at all' {
        $script:RouteStep6.Contains('Every combination has an outcome') |
            Should -BeFalse -Because 'an enumeration that has to be complete is the defect this replaced'
        $script:RouteStep6.Contains('| unanswered |') |
            Should -BeFalse -Because 'the state table went with the prose state it was reading'
        $script:RouteStep6.Contains('## Waiting on a decision') |
            Should -BeFalse -Because 'nothing reads that heading any more'
        $script:RouteStep6.Contains('`Answer:` line') |
            Should -BeFalse -Because 'answered is what the hold records, not what the report is formatted like'
    }

    # The floor the state table used to carry as its stopping row. It survives as a rule about a
    # breach rather than as a row - but it cannot fire on "a decision the brief did not settle"
    # alone, because every brief tells the worker to proceed on a stated assumption and record it
    # in exactly that file. Written flat, the rule condemns a worker for following its instructions
    # and stalls delivered work. The discriminator is petition's reversibility test, cross-
    # referenced rather than restated, so there is one test and not a second one growing here.
    It 'Step 6 still refuses to ratify a worker that answered its own question' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Proceeding on a stated assumption is not a worker answering its own ' +
                     'question - every brief grants that hatch and tells it to record the ' +
                     'assumption in `report.md` and carry on rather than stopping.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('What decides it is which side of `petition`''s reversibility test the call ' +
                     'sat on. **That test is stated there and not restated here**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**A worker that resolved a call on the far side of that test, with no hold ' +
                     'ever registered for it, answered its own question - and its brief forbids ' +
                     'that outright.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Establish that first, from what the report actually claims: the two read ' +
                     'identically on the page until the test is applied to the call itself')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('load `rally`, and read everything else it claims with the same suspicion a ' +
                     'missing report earns.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Do not register that answer afterwards to make the record tidy: filing it ' +
                     'durably asserts that somebody with the authority gave it.')
        # The flat form, asserted as an absence: it fired on every recorded assumption.
        $script:RouteStep6.Contains('carried on past a decision its brief did not settle, with no') |
            Should -BeFalse -Because 'the briefs grant exactly that where the call is cheap to undo'
        # And the test itself stays in one place - a copy here is a copy that drifts.
        $script:RouteStep6.Contains('reversible in minutes') |
            Should -BeFalse -Because 'petition owns the reversibility test, and this cross-references it'
    }

    # Teardown is the irreversible one. It ends the process holding the parked run, so the answer
    # has nowhere to go and the gate's own fix commits are left in its staging repo.
    It 'Step 6 forbids advancing or tearing down a worker that is still waiting' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Do not set `gating`, do not close the backlog item, and above all do not ' +
                     'tear it down.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'Teardown ends the process holding that parked run, and the answer then has nowhere to go.'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'With all three confirmed and no hold of this worker''s still open, **set its stage to `gating`**'
    }

    It 'Step 6 loads petition before answering and leaves the hold to decree' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Load `petition` before answering it - whatever the posture, and whether or ' +
                     'not the King is at the machine.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'it is the only place that test is stated'
        # One owner for the hold, cross-referenced rather than restated - which is what let the two
        # drift into contradicting each other twice in the previous run.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**`decree` owns the hold from its reason to its closing note, and nothing ' +
                     'here restates any of it.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('what an open hold with no note means and how its reason tells the two causes ' +
                     'apart, what the closing note has to carry, and that the dependent work is ' +
                     'blocked before the hold closes')
        # Either way, and that word is the fix: petition scoped this to the wait branch, so a
        # finding the Hand answered in the King's stead was registered nowhere and the only record
        # of it was a return digest that dies with the session.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Both branches are registered there - an answer he still owes and an answer ' +
                     'you gave in his stead - because neither survives this session in chat or in ' +
                     'a return digest.')
    }

    # The interruption window has an order, and the order picks what a later session finds. Send
    # first and an interruption leaves an open hold the worker already acted on, which puts the same
    # question to the King twice - the cost decree exists to prevent.
    It 'Step 6 records and closes the decision before the steer is sent' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Where you are answering it, the block and the closing note go in before ' +
                     'the send, not after.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Close first and it finds a closed hold the worker has not been told about, ' +
                     'which sends the answer on once. Send first and it finds an open hold the ' +
                     'worker has already acted on, which puts the same question to the King a ' +
                     'second time.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '`decree` owns the sequence itself, block before close.'
        # decree's own sequence says the same thing without restating the reasoning.
        Assert-Phrase -Text $script:RouteHold -Where 'the decree operating sequence' `
            -Phrase ('Where that answer is going back to a parked worker, this close comes before ' +
                     'the steer is sent; `muster` Step 6 owns that route and why the order matters.')
    }

    # The answer travels by one call that steers and then watches. Asserted as runnable text
    # rather than as prose about a steer: this is the one command the route depends on, and a
    # described command is one nobody has run. The send and the wait were two acts, and the wait
    # was the half that went missing, so the fence must hold the one call and none of the pair.
    It 'Step 6 carries the one runnable steer-and-watch call, not the old pair' {
        $fence = @($script:RouteFences |
            Where-Object { $_.Contains('Watch.ps1 steer <worker id> ''<the decision, and the reason for it>''') })
        $fence.Count | Should -Be 1 -Because 'the answer goes back by one steer, stated once'
        $fence[0].Contains('Send-HerdrPrompt') |
            Should -BeFalse -Because 'a bare send leaves the wait to be armed separately, and it was missed'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Steer a worker with `Watch.ps1 steer` and never as a send followed by a ' +
                     'separately armed wait.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('only where that saw the text taken - the box empty and the worker read ' +
                     'working - runs the same wait as `Watch.ps1 worker` and prints that wait''s ' +
                     'one line. Where the text was not taken it prints one line naming why and ' +
                     'waits on nothing.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Add `-Delivery` wherever Step 4 would arm `delivery`** - a worker whose ' +
                     'brief runs the review gate - and the wait is `Watch.ps1 delivery`''s instead, ' +
                     'so a steer always ends in the watch Step 4 gives that worker.')
    }

    # The landing gate's two steers are steer-then-watch pairs too, and they need the delivery
    # watch because the approved run pushes through the gate.
    It 'Step 7 sends both approval steers with the one call and its delivery watch' {
        foreach ($text in @('Approved. Push the branch and open the pull request',
                            'Approved. Run the gate line from the push-approved bullet')) {
            $fence = @($script:RouteFences | Where-Object { $_.Contains($text) })
            $fence.Count | Should -Be 1 -Because "the steer '$text' is stated once"
            $fence[0].Contains('Watch.ps1 steer <worker id> ''') | Should -BeTrue
            $fence[0].Contains("' -Delivery") | Should -BeTrue -Because 'a push runs the gate'
            $fence[0].Contains('Send-HerdrPrompt') |
                Should -BeFalse -Because 'a bare send leaves the wait to be armed separately'
        }
        Assert-Phrase -Text (Get-MusterStep 'Step 7') -Where 'muster Step 7' `
            -Phrase ('the `-Delivery` on each steer above is that watch, since a push runs the gate.')
    }

    It 'rally''s steer rung steers with the one call' {
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\rally\SKILL.md')) `
            -Where 'rally escalation step 2' `
            -Phrase ('send one corrective prompt with `Watch.ps1 steer`, which confirms it landed and ' +
                     're-arms the watch that flagged it in the same call.')
    }

    It 'night''s watch sends the restart prompt with the one call' {
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\nights-watch\SKILL.md')) `
            -Where 'the nights-watch skill' `
            -Phrase 'Send it with `Watch.ps1 steer`, which re-arms its wait in the same call.'
    }

    # Two failure modes of the steer itself, both already real in this repository: a prompt box
    # holding text nobody sent refuses the send outright, and a resumed worker with no wait armed is
    # the exact silence the Step 4 wait exists to prevent.
    It 'Step 6 names the refused send and says the steer''s wait is the re-armed one' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ("The send is refused outright when that worker's input box already holds " +
                     'text this session did not write')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '`rally` owns what to do about it rather than `-AllowNonEmptyBox` being reached for here'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**the worker is working again the moment the answer lands, so the wait that ' +
                     'woke you is spent** - the steer''s own wait is the re-armed Step 4 wait')
    }

    # The ordering the call depends on, said in prose as well, and pointed at the Step 4 bullet
    # that already owns the reasoning rather than copying it down here.
    It 'Step 6 starts the fresh wait only once the worker has left idle' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**The steer''s wait starts only once the confirmation has read the worker working.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Step 4''s `Never arm the wait immediately after submitting a prompt without ' +
                     'accounting for stale state` bullet owns why')
        # A steer that was not taken includes one whose outcome could not be read, and that is
        # never reported as a lost answer or a delivered one: every fail-closed path names its own
        # failure rather than picking one.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**A `NOT STEERED` line is the answer not landing, or not knowably landing - do ' +
                     'not report either one as a delivered answer.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Read the screen and check what the worker is actually doing, and load ' +
                     '`rally` where the screen cannot tell you, rather than sending the answer ' +
                     'again')
    }

    # The close goes in before the send, so an interruption between the two leaves an answered
    # decision the worker was never told about. The pointer cannot spot that any more - it names the
    # same key either way - so the report is what tells a landed steer from one that never went, and
    # the recovery is one sentence rather than a table of the states it could be in.
    It 'Step 6 recovers a steer that never landed from the report, not from the pointer' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**A closed hold does not by itself say the worker was told.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('The close goes in before the send, so an interruption between the two leaves ' +
                     'an answered decision the worker never heard - and the report is what tells ' +
                     'that from a steer that landed.')
        # The one judgement is delegated to the skill that already owns "what is this worker
        # actually doing" rather than growing a rule of its own here.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Where it does not show the worker acting on the decision, take the worker''s ' +
                     'condition from `rally` and send that note''s answer once.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Do not decide it again: it is answered, and a worker told to decide the ' +
                     'same thing twice does the work twice.')
    }

    # Without this the step reads straight on into `gating` over a worker that resumed seconds ago:
    # the three facts were confirmed before the steer, and the pointer has just been cleared - so
    # nothing downstream catches it, and a `+yolo` project diffs and lands a worktree still being
    # written to.
    It 'Step 6 ends the pass at the re-armed wait rather than reading on into gating' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**This pass ends at that re-armed wait, and nothing below it runs on this ' +
                     'one.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('the next wake re-enters this step from the top against the state as it is ' +
                     'then')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('on a `+yolo` project Step 7 would then diff and land a worktree that is ' +
                     'still being written to')
        # And the stage was never moved, so there is nothing to restore - which is the whole reason
        # waiting is a pointer rather than a seventh stage.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'The stage stays exactly where it is - waiting was never a stage, so there is nothing to put back'
    }

    # Step 6 was the only place that protected a parked worker, and Step 0 routes "land / merge /
    # ship a worker" straight to Step 7 - so a parked worker could reach the landing gate, close-out
    # and teardown without Step 6 ever running, and Step 8b's own floor is satisfied by a pushed
    # branch. All three read the pointer now, which is the one thing here that cannot be malformed.
    It 'the landing gate, close-out and teardown each refuse a worker whose pointer is set' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase '**Never land a worker whose pointer names a hold that is still open.**'
        # The pointer is never cleared, so a set field on its own would refuse every worker that was
        # ever answered - for the rest of its life. The floor reads both sources: the field says
        # which decision, the hold says whether it is still owed.
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase ('**Read the pointer, and where it names a key read that hold**: the field ' +
                     'says which decision, and the hold says whether it is still owed.')
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase ('A closed one is answered rather than outstanding, and it is not on its own ' +
                     'a reason to refuse a landing.')
        # The one honest limit of a pointer: it is written by a Hand reading a report, so neither a
        # null nor a closed hold is current on its own - and direct entry skips that read entirely.
        # The detour is therefore unconditional. It cannot key on the stage: Step 6's parked path
        # runs to completion and leaves the stage alone, so `implementing` does not mean Step 6 has
        # not run - and it cannot key on memory either, which is the session-only discriminator an
        # earlier round of this same work already found and removed once.
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase ('**Nothing here is a delivery on the pointer alone** - a pointer that names ' +
                     'nothing, and one naming a hold already closed, are both only as current as ' +
                     'the last read of that worker''s report')
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase '**Do not try to work out whether one has already happened.**'
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two: approve the landing') `
            -Where 'the landing gate floors' `
            -Phrase ('Step 6''s parked path runs to completion and deliberately leaves the stage ' +
                     'where it was, so `dispatched` and `implementing` are what a worker steered ' +
                     'an hour ago still reads')
        # The false premise itself, asserted as an absence: it read as not applying to any Hand who
        # knew Step 6 had run, which is every Hand that steered the worker in this same session.
        (Get-MusterStep 'Step 7 - Gate two: approve the landing').Contains(
            'means neither Step 6 nor Step 8a has run') |
            Should -BeFalse -Because 'Step 6''s parked path completes without moving the stage'
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ('**It does mean the one check Step 6 owns has not run, so run it here: a ' +
                     'worker whose pointer names a hold that is still open is mid-run, and so is ' +
                     'one whose report names a decision no hold covers.**')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('**A worker whose pointer names a hold that is still open is never torn down ' +
                     'either, and a confirmed push does not release that.**')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('Teardown ends the live process, and that process is what the answer is ' +
                     'coming back to')
        # The teardown reads the two recorded sources and nothing else. Left free to re-read the
        # report it would rebuild a second, weaker reading of the same state - which is exactly how
        # three guards ended up with three different ideas of what unanswered meant.
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase '**Read those two and nothing else.**'
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('neither of them can be malformed - which is exactly why the route stopped ' +
                     'keeping this state in the worker''s own prose')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('Do not go looking through `report.md` for a heading, a marker or a question ' +
                     'that reads as unanswered')
        # The hold read has to be runnable at the guard that cannot be taken back, or "still open"
        # is a judgement rather than a lookup.
        @(Get-CodeFence $script:MusterMd | Where-Object {
            $_.Contains('$key = (Get-CrewWorker -State $s -WorkerId "<id>").waiting_on') }).Count |
            Should -Be 1 -Because 'the teardown decides on the hold it reads, not on the field alone'
    }

    It 'decree stops describing the worker as stopped, and routes the answer back into its own item' {
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('Ending a turn is not the end of the work - `muster` Step 6 owns the route ' +
                     "that carries the Hand's answer back into a worker still waiting on one.")
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ("**Where the answer went back into a worker already running on this work's " +
                     'own item, that item is the dependent one and no second is created**')
    }

    # Three places in decree say what happens to an authorised answer, and for a while only one of
    # them knew about the parked worker: a Hand following the operating sequence literally filed the
    # same work twice. All three carry the branch now, and the block still happens either way -
    # block first, close second is what records in the queue that the answer authorised anything.
    It 'decree says the same thing in the note convention, the command table and the sequence' {
        Assert-Phrase -Text $script:RouteHold -Where 'the decree command table' `
            -Phrase '`tasks-axi add <work-id> "<one line>"` where no item holds that work yet'
        Assert-Phrase -Text $script:RouteHold -Where 'the decree command table' `
            -Phrase 'skip the `add` and block that existing item'
        Assert-Phrase -Text $script:RouteHold -Where 'decree step 6' `
            -Phrase ('Where the answer went back into a worker already running on this ' +
                     "work's own item, that item is the one to block and no second is filed")
        Assert-Phrase -Text $script:RouteHold -Where 'decree step 6' `
            -Phrase 'the block is still what records that the answer authorised the work'
    }

    # decree used to have to make the key reconstructible from report prose, because reading it back
    # was the only way a later session could find the hold. The pointer is that lookup now, so the
    # composition rule collapses back to the general one - and the ownership split is stated in both
    # files in a line each rather than restated in either.
    It 'decree looks the parked decision key up rather than re-deriving it' {
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**Where the decision came from a parked worker, the key is stable, ' +
                     'privacy-safe and slug-shaped like any other, and it is always prefixed ' +
                     'with the work id.**')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('`muster` Step 6 writes the key you registered onto that worker''s own record ' +
                     'the same turn it registers the decision, so wherever that pointer is set a ' +
                     'later session looks the key up rather than reconstructing it from what a ' +
                     'worker happened to write.')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase '`muster` owns it and this skill owns the key itself'
        # The key must NOT become free-form just because the pointer usually answers the lookup.
        # Nothing that says a key need not be re-derivable may come back: registering and pointing
        # are two commands, so there is a window with an open hold and no pointer, and the general
        # stability rule higher in this same file is what covers it.
        $script:RouteHold.Contains('the key does not have to be re-derivable') |
            Should -BeFalse -Because 'the register-then-point window has no pointer to look up'
    }

    # The window itself: hold registered, session ended, pointer never written. Both files have to
    # carry the same recovery or the next session invents a second key, and the King is asked the
    # same question twice while the first hold is orphaned. The recovery is a queue lookup on the
    # work-id prefix - reinstating a parse of report prose would be the defect this change removed.
    It 'both files recover an open hold with no pointer by looking the work id up in the queue' {
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**The pointer is the direct lookup, and the work-id prefix is what covers ' +
                     'the window where there is no pointer yet.**')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('It looks the work id up in the queue before registering anything, and ' +
                     'points the record at the open hold there that covers the decision the ' +
                     'report names - the work id narrows the search and the decision itself ' +
                     'selects among what it returns.')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('Replaying `add` under an existing key changes nothing, so the pointer ends ' +
                     'up on the hold that exists.')
        # The work id alone does not identify the hold: a lookup that takes what the work id
        # returned aims the pointer at a live decision belonging to something else and steers the
        # worker on an answer that was never about it. Unestablished means escalate, not pick - and
        # the guard is keyed on coverage rather than on a count, so a single open hold whose reason
        # does not establish coverage is refused by the same sentence. Keyed on the count, exactly
        # one candidate reads as "take it", which is the failure this rule was added for.
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**Where which open captain hold covers this decision cannot be ' +
                     'established, do not guess and do not take the first** - say so and ' +
                     'escalate, naming the candidates.')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('That is keyed on coverage and not on how many candidates the work id ' +
                     'returned: a lone open hold whose reason does not establish that it covers ' +
                     'this decision is refused by this same sentence')
        $script:RouteHold | Should -Not -Match 'more than one open captain hold' `
            -Because 'a count-keyed guard reads as take-it when exactly one candidate comes back'
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('It does not replay `hold`: that one is a write, and it would overwrite the ' +
                     'reason the open hold is already carrying.')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**That recovery is a queue lookup and never a reading of report prose**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Look up every hold this work already has before registering anything - ' +
                     'the closed ones as much as an open one.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a null pointer over a report naming a decision has two causes: nobody ' +
                     'registered it, or somebody did and the pass ended before the pointer went in')
        # muster executes the procedure decree owns the key for, so its open branch selects on the
        # same thing decree does: coverage. Keyed on the hold merely existing under the work id, an
        # open hold belonging to another of this work's decisions captures this one - the decision
        # is never registered, and the answer to the other one is steered into a worker that asked
        # something else. The two adjacent rules would then give opposite instructions.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Where an open `--kind captain` hold covers the decision the report ' +
                     'names, point the record at that same key rather than filing a second one.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('What selects it is coverage and never its merely existing under this work id')
        $script:RouteStep6 | Should -Not -Match 'hold for this work is already there' `
            -Because 'an existence-keyed branch captures another decision''s open hold'
        # decree owns the coverage test; muster points at it rather than restating it.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`decree` owns that test and what to do where coverage cannot be established.')
        # And the lookup is the queue's, not the report's - stated in muster too, because that is
        # where the temptation is: the report is already open on the screen at this point.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase 'the queue is the only place they are answered - do not go back to the report for a key'
    }

    # A second park replaces the key rather than keeping a list, which is intended - the earlier
    # decisions stay durable as their own closed holds with the answers on them. But a lookup that
    # returns only OPEN holds cannot see those, so every decision but the most recent reads as one
    # no hold covers: the Hand either re-files an answered question, putting it to the King twice
    # and writing an `answered:` note nobody authorised, or accuses delivered work of answering
    # itself. The lookup has to reach the closed ones for the trigger to mean anything.
    It 'the lookup reaches closed holds, so an answered decision is not re-filed' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('the pointer is a link to the current decision rather than a log of them, so ' +
                     'a worker parked twice names only its second while the first stays durable ' +
                     'as its own closed hold carrying the answer it was given')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**A decision a closed hold already covers is answered** - however long ago, ' +
                     'and whoever gave it - so it is neither registered again nor read as a ' +
                     'question the worker answered itself.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Filing it a second time puts it to the King twice and writes a second ' +
                     '`answered:` note asserting an authorisation nobody gave.')
        # And the enumeration is runnable and covers both states. `ready --include-held` returns
        # queued and held work only, so on its own it can never answer "was this already decided".
        $lookup = @($script:RouteFences | Where-Object { $_.Contains('tasks-axi list --state done') })
        $lookup.Count | Should -Be 1 -Because 'a closed hold is how an answered decision is recorded'
        $lookup[0].Contains('tasks-axi list --state held') |
            Should -BeTrue -Because 'the open half is read in the same lookup, not a separate pass'
        # tasks-axi prunes closed items into the archive and never reads that file back, so the
        # queue alone answers this only for as long as retention lasts. Every lookup the route runs
        # has to reach the archive, or a decision answered months ago reads as one nobody made.
        $lookup[0].Contains('data\done-archive.md') |
            Should -BeTrue -Because 'a pruned hold is answered, not absent'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The archive line is not optional, for the reason the pointer read-back ' +
                     'names**: a hold pruned out of the backlog is invisible to `list` and still ' +
                     'answered')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**`NOT_FOUND` from `show` is not an answer on its own - a closed hold gets ' +
                     'pruned out of the backlog.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a key found there is answered, and a key in neither place is a record that ' +
                     'has gone missing rather than a decision nobody made')
        @($script:RouteFences | Where-Object {
            $_.Contains('$key = $rec.waiting_on') -and $_.Contains('data\done-archive.md') }).Count |
            Should -Be 1 -Because 'the pointer read-back is the other lookup that goes blind on a prune'
        # All three copies of this lookup guard it, or a never-parked worker produces NOT_FOUND
        # plus an empty archive match and gets read as a record that has gone missing.
        @($script:RouteFences | Where-Object {
            $_.Contains('$key = $rec.waiting_on') -and $_.Contains('if ($key) {') }).Count |
            Should -Be 1 -Because 'a null pointer must not be handed to show as an empty argument'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The `if ($key)` is the same guard the other two copies of this lookup ' +
                     'carry, and it is not decoration.**')
        # Measured against tasks-axi 0.2.5: an empty id is `Missing id` / VALIDATION_ERROR, and
        # NOT_FOUND is what a real key that is absent returns. This section's authority is that
        # its facts were measured, so the guard's justification has to name the right one.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('it is a command that never ran: `error: Missing id`, `code: ' +
                     'VALIDATION_ERROR`')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('A worker that has simply never parked would send the Hand chasing a record ' +
                     'that never existed')
        $script:RouteStep6.Contains('hands `show` an empty argument, which comes back `NOT_FOUND`') |
            Should -BeFalse -Because 'an empty id is a validation error, and NOT_FOUND is a different answer'
    }

    # The archived entry of a key this route looks up was a hold, so it carries the hold suffixes.
    # The rendering is stated here because the anchor is written by hand against it.
    It 'renders the archive entry as the tool actually writes it for a hold' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`- [x] <key> - <title> (done <date>) (hold: <reason>) (hold-kind: <kind>)`')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('with the `answered:` note on the continuation line below it')
    }

    # The claim the whole parked-worker stall guard turns on: a motionless screen over an open
    # hold is expected rather than wedged. Soften or delete it and rally's refusal to relaunch a
    # parked worker loses its justification, so it is pinned as a sentence rather than by theme.
    It 'Step 6 says a worker on an open hold is idle rather than hung' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**A worker waiting on an open hold is idle rather than hung**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('the review-gate run it left parked keeps the branch and every fix commit ' +
                     'already made')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Do not set `gating`, do not close the backlog item, and above all do not ' +
                     'tear it down.**')
    }

    # Two mechanical facts this round's instructions got wrong against the real tool, both of which
    # produce a wrong outcome silently. Backlog.Tests.ps1 drives tasks-axi and PowerShell to prove
    # each one; these pin that the instructions match what was proven.
    It 'the field lists are quoted, because PowerShell splits a bare comma list' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**Quote the field list, and every field list.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('PowerShell reads a bare `hold_kind,hold_reason` as a two-element array and ' +
                     'hands the native command one space-joined token, which `tasks-axi` refuses ' +
                     'with `VALIDATION_ERROR` and no rows at all')
        $lookup = @($script:RouteFences | Where-Object { $_.Contains('tasks-axi list --state held') })
        $lookup.Count | Should -Be 1
        $lookup[0].Contains("--fields 'hold_kind,hold_reason'") |
            Should -BeTrue -Because 'unquoted, the command returns a validation error and no holds'
        $lookup[0] -match '--fields\s+hold_kind,hold_reason' |
            Should -BeFalse -Because 'that exact form is the one that fails'
    }

    # Backlog.Tests.ps1 drives the real tool to prove both halves of this against tasks-axi: the
    # error block is on stdout with a non-zero exit, and the filter drops the column header. These
    # pin that the fence and its prose carry what was proven.
    It 'the queue reads fail closed and keep their column header' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Capture each read and check its exit code before filtering, because a ' +
                     'failed lookup must never read as an empty one.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`tasks-axi` prints its error block on stdout, not stderr, and exits ' +
                     'non-zero, so a filter applied straight to the pipeline swallows the failure')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('Surface the tool''s own output and stop the lookup - a read that could not ' +
                     'get its evidence names the failure rather than passing for an answer.')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**Let the `tasks[` header through with the matched rows.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('so a headerless row can only be read by counting commas')
        # The count is items.length after the --state filter but before the work-id filter, so the
        # header survives with a number describing rows the Hand can no longer see. Read as this
        # work's count, `tasks[2]` over nothing asserts two holds where the lookup found none.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**The `N` in that header counts the whole listing for that state, not the ' +
                     'rows matching this work id.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a header with no rows beneath it means no hold under this work whatever ' +
                     'number it carries')

        $lookup = @($script:RouteFences | Where-Object { $_.Contains('tasks-axi list --state held') })
        $lookup.Count | Should -Be 1
        # Both reads are captured and both are guarded. A guard on one leaves the other fail-open.
        @([regex]::Matches($lookup[0], '\$LASTEXITCODE -ne 0')).Count |
            Should -Be 2 -Because 'the held read and the done read each have to name their own failure'
        @([regex]::Matches($lookup[0], 'throw "')).Count |
            Should -Be 2 -Because 'surfacing the output without stopping still continues on no evidence'
        $lookup[0] -match '(?m)^\s*tasks-axi list [^\r\n]*\|\s*$' |
            Should -BeFalse -Because 'a filter on the pipeline itself is what swallowed the error block'
        $lookup[0].Contains('^tasks\[|') |
            Should -BeTrue -Because 'the header alternative is what keeps the column names'
    }

    It 'nothing replays hold on an open hold, because the replay overwrites its reason' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase '**Do not replay `hold` on a hold that is already open.**'
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('That reason is the only thing recording whose question the hold is, so a ' +
                     'boilerplate replacement leaves a correctly escalated decision looking like ' +
                     'a pass nobody can classify')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree mechanical facts' `
            -Phrase '**`add` is idempotent under the same key. `hold` is not.**'
        Assert-Phrase -Text $script:RouteHold -Where 'the decree mechanical facts' `
            -Phrase ('it prints `ok: hold <key> -> held (<kind>)`, never `already: true`, and it ' +
                     'overwrites both `hold_reason` and `hold_kind` with whatever the replay passed')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree mechanical facts' `
            -Phrase ('passing nothing passes nothing, so an omitted `--kind` writes `-` over ' +
                     '`captain` rather than leaving it where it was')
        # muster's copy of the leave-it-alone rule has to name the kind too, or a re-run that
        # dutifully restores the reason still erases the marking that routes it to the King.
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('pass back both the reason and the `--kind` it already carries rather than a ' +
                     'new reason and no kind')
        # The claim that was wrong, asserted as an absence in both files that leaned on it.
        foreach ($text in @($script:RouteHold, $script:RouteStep6)) {
            $text.Contains('`add` and `hold` are idempotent') |
                Should -BeFalse -Because 'only add is, and the difference destroys the reason discriminator'
            $text.Contains('`add` and `hold` are both idempotent') |
                Should -BeFalse -Because 'the same claim in its other wording'
        }
    }

    # The archive lines are read with Select-String, so they are the one place in this route where
    # a match is written by hand rather than answered by the tool - and a bare substring there says
    # "answered" over a longer key that merely starts the same way.
    It 'every archive read is anchored to a whole entry rather than a substring' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Every archive read is anchored to the whole key on its own entry, never a ' +
                     'bare substring.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a bare match for `t-100-copy` finds `t-100-copy-length` in it - so an ' +
                     'unregistered decision reads as answered, and at the teardown a record that ' +
                     'has gone missing reads as one that is fine')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('`[regex]::Escape` is not decoration either: a key may carry a `.`, which is ' +
                     'a wildcard unescaped.')
        # Every fence that reads the archive anchors it, and none of them is left on -SimpleMatch.
        $archiveFences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('done-archive.md') })
        $archiveFences.Count | Should -Be 3 -Because 'the pointer read-back, the enumeration and the teardown all read it'
        foreach ($fence in $archiveFences) {
            $fence.Contains('^\s*-\s*\[x\]\s*') |
                Should -BeTrue -Because 'the archived entry begins the line, and that is what bounds the match'
            $fence.Contains('-SimpleMatch') |
                Should -BeFalse -Because 'a simple match cannot be anchored, which is how the bug got in'
        }
    }

    # A key is `<work-id>-<slug>`, so a bare-prefix match for T-100 also selects every T-1001- key.
    # On the open branch that points a worker at another work's live decision and steers it on an
    # answer that was never about it. The delimiter the composition already guarantees is the fix.
    It 'both files match the work id with its delimiter rather than as a bare prefix' {
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('**Match on the work id followed by its delimiter - `<work-id>-`, never a ' +
                     'bare prefix.**')
        Assert-Phrase -Text $script:RouteStep6 -Where 'muster Step 6' `
            -Phrase ('a bare prefix match for `T-100` also returns every `T-1001-` hold, which on ' +
                     'the open branch below would point this worker at another work''s live ' +
                     'decision')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**That lookup matches the full key, or the work id with the `-` that ' +
                     'follows it, and never a bare prefix.**')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('without it, `T-100` selects every `T-1001-` key as well, and the recovery ' +
                     're-registers a worker against a live decision belonging to another piece of ' +
                     'work entirely')
    }

    # The teardown is the guard that cannot be taken back, and a pruned key answers NOT_FOUND there
    # too. Reading that as "no open hold, carry on" is right by luck; reading it as "no record at
    # all" has to stop, because a mistyped key and a moved queue file answer identically.
    It 'the teardown treats a missing record as a cause to establish, not a pass' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase '**`NOT_FOUND` from `show` is not permission to tear down.**'
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('Only a closed hold is ever archived, so a key the archive holds **on its ' +
                     'own entry** is answered and this worker may be stopped.')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('A key in neither place is a record that has gone missing - a mistyped key, ' +
                     'a queue file that moved - and at the one guard that cannot be taken back ' +
                     'that is a cause to establish, never a pass.')
        @(Get-CodeFence $script:MusterMd | Where-Object {
            $_.Contains('$key = (Get-CrewWorker -State $s -WorkerId "<id>").waiting_on') -and
            $_.Contains('data\done-archive.md') }).Count |
            Should -Be 1 -Because 'the irreversible guard reads the archive too, or it goes blind on a prune'
        # And the anchor is named at the guard as well, because this is where a spurious match is
        # read as permission to stop a worker.
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase ('matched as a bare substring, a longer key sharing this one''s opening reads ' +
                     'as this one''s answer, and the guard passes on a record nobody has actually ' +
                     'found')
    }

    # The open-hold ambiguity is decree's, not muster's: both causes are `--kind captain` and
    # neither carries a note, so the reason is the only thing that can say which. What changed is
    # who acts on it - petition owns both branches, and muster no longer carries a table of them.
    It 'decree keeps the reason that tells the two open holds apart, and petition acts on it' {
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase '**The reason says which of the two open holds this is, and that is not optional.**'
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('he genuinely has the question, or the Hand was answering it in his stead ' +
                     'and the pass ended before the note went in')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('the reason states it in words: that the question is with him and what he ' +
                     'has to choose, or that you are answering it in his stead under ' +
                     '`petition`''s test and which way')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('The reason is what a later session reads to tell them apart, and `petition` ' +
                     'owns what each one does next: a question that is genuinely with him waits, ' +
                     'and an interrupted stead pass is re-entered on that skill''s test and ' +
                     'finished.')
        # And the repair for a reason that says neither, on a field and a verb that already exist.
        Assert-Phrase -Text $script:RouteHold -Where 'the decree lifecycle table' `
            -Phrase '| repair a reason that does not say which of the two open holds it is |'
        Assert-Phrase -Text $script:RouteHold -Where 'the decree lifecycle table' `
            -Phrase ('re-running `hold` under the same key rewrites the reason in place without ' +
                     'opening a second hold, which is why this is a repair and not something to ' +
                     'run by habit')
        # Verified against the real tool: an omitted --kind writes `-` over `captain`, so the row
        # has to carry the kind or the repair silently drops the decision off King's Call.
        Assert-Phrase -Text $script:RouteHold -Where 'the decree lifecycle table' `
            -Phrase '**The `--kind` is not optional on this row.**'
        Assert-Phrase -Text $script:RouteHold -Where 'the decree lifecycle table' `
            -Phrase ('An omitted one is not left alone: it is cleared to `-`, and the hold stops ' +
                     'being a captain hold, which drops the decision out of King''s Call and out ' +
                     'of the open-hold lookup that recovers an orphaned registration')
        $script:RouteHold.Contains('without opening a second hold or moving anything else') |
            Should -BeFalse -Because 'the replay does move something else, and the row said it did not'
    }

    # The repair row gives the command but a Hand has to know which of the two it is before it can
    # be run - so without an outcome for the ambiguous reason itself, the Hand guesses. This is the
    # default, and it has to be written AS a default: an enumeration of two branches plus a third
    # named case is the shape that spent nine rounds acquiring one more member.
    It 'decree gives an ambiguous reason a safe default rather than a third branch' {
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('**A reason that says neither is not a third branch to take - it is a cause ' +
                     'not yet established, and that is the default for every reason nobody ' +
                     'anticipated.**')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('Nothing is steered, nothing is closed and nothing is re-escalated while it ' +
                     'stands')
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('establish which of the two it was, repair the reason with the row above, ' +
                     'and only then take the branch the repaired reason names')
        # The asymmetry is the reason the default is the safe one rather than either guess, and it
        # is the failure a previous round removed once already.
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('guessing that the question is his parks a worker until morning over a ' +
                     'decision the Hand already had the authority to answer')
        # And the totality itself, so a later edit that turns the default back into one more listed
        # case fails here rather than in a tenth review round.
        Assert-Phrase -Text $script:RouteHold -Where 'decree' `
            -Phrase ('Stated as a default rather than as one more case, so a reason shaped in a ' +
                     'way nobody here thought of is safe rather than unmatched.')
    }

    # The durable home for a decision made in the King's stead. petition requires three things
    # recorded every time and named no destination that outlives the session. The away journal now
    # carries the same three into his return digest and survives a restart, but it is a record and
    # never an authority - so the note is still the only place the queue says the work was allowed,
    # and a closed hold without one asserts an authorisation nothing recorded.
    It 'decree holds the record of a decision answered in the King''s stead' {
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ("**A decision the Hand answered in the King's stead is one of these too, and " +
                     'its note carries three things rather than one: the decision, the reasoning, ' +
                     "and whether it rested on a recorded position or on the Hand's own " +
                     'judgement.**')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ('it is registered and closed in the same pass because nobody is being waited ' +
                     'for')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ('Nothing else durably holds it - the away journal does record the call in ' +
                     'his return digest and does survive a restart, but it is a record and never ' +
                     'an authority, so the note is still the only place the queue says the work ' +
                     'was allowed.')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree command table' `
            -Phrase ("| record a decision the Hand answered in the King's stead |")
        # The row skipped the block, which the note convention and step 6 both require: an
        # `answered:` note with no dependency edge asserts an authorisation the queue never
        # recorded. The dependent item is the one the steered worker is already running under.
        Assert-Phrase -Text $script:RouteHold -Where 'the decree command table' `
            -Phrase ('`tasks-axi block <work-id> --by <key>` against the item the parked worker is ' +
                     'already running under')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ('**It is an `answered:` note like any other, so the block still happens**')
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ('skipping it leaves a closed note claiming an authorisation the queue never ' +
                     'recorded')
        # petition keeps the test and the basis definition; decree keeps the lifecycle.
        Assert-Phrase -Text $script:RouteHold -Where 'the decree note convention' `
            -Phrase ('`petition` owns which decisions those are and what a recorded position is')
        $script:RouteHold.Contains('reversible in minutes') |
            Should -BeFalse -Because 'the reversibility test is stated once, in petition'
    }

    # CLAUDE.md is always loaded, so its two inventory lines are what a Hand believes crew.json and
    # Crew.psm1 hold before reading either. Both listed a shape this change made incomplete, and an
    # incomplete inventory in the always-loaded file is how a field goes unused - which is the same
    # failure as not having added it. Corrected in place: no new rule, no net new line, and the
    # pointer's own contract still stated only in muster.
    It 'CLAUDE.md names the pointer where it inventories crew.json, and nowhere else' {
        $hand = Get-DocText $script:HandMd
        Assert-Phrase -Text $hand -Where 'the ownership list' `
            -Phrase 'worker id to ticket, repo, stage, and which decision it parked on'
        Assert-Phrase -Text $hand -Where 'the tooling table' `
            -Phrase 'point a worker at the decision it parked on'
        $hand.Contains('waiting_on') |
            Should -BeFalse -Because 'the field name and its rules belong to muster and Crew.psm1, not to the always-loaded file'
    }

    # The replacement is only finished if nothing anywhere still reads the old marker. A skill left
    # matching on a heading no worker writes is a guard that passes on every worker, forever.
    It 'no skill and no always-loaded file still reads the old heading' {
        $files = @(
            $script:MusterMd, $script:HoldMd, $script:AskUserMd, $script:StuckMd, $script:HandMd,
            (Join-Path $script:Root '.claude\skills\regency\SKILL.md')
        )
        foreach ($f in $files) {
            (Get-Content -Path $f -Raw).Contains('## Waiting on a decision') |
                Should -BeFalse -Because "$f must not read a marker no worker is asked to write"
        }
    }
}

Describe "the reversibility test owns what may be answered in the King's stead" {
    # This is the rule most likely to be softened by a later editor into "only answer what you know",
    # which reintroduces the failure it was written to end: the Hand stuck every night on SEO details
    # and copy fixes while a worker sits parked on them. So the mis-statement is named in the skill
    # and pinned here, and every branch of the test is pinned word for word rather than by theme.
    BeforeAll { $script:Away = Get-DocText $script:AskUserMd }

    It 'states the test as reversibility and refuses the knowledge reading by name' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase '**The test is reversibility, not knowledge.**'
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Not what the two of you have discussed, not what you happen to know, not ' +
                     'how confident you feel - whether a wrong call can be undone in minutes.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Writing it as a knowledge test is the mis-statement to refuse: "answer only ' +
                     'what you know" parks every small consistency and copy finding until morning')
    }

    # All four exclusions, and the "away or present, discussed or not" clause that keeps presence out
    # of the test. Dropping any one of the four widens the branch silently.
    It 'the decide-it branch keeps all four exclusions and the presence clause' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**Decide it** - away or present, discussed or not - when the call is ' +
                     'reversible in minutes and is **none of**: a delete, a cost, ' +
                     'security-sensitive, or a material expansion of what the work was accepted ' +
                     'to deliver.')
        # "away or present" is the clause most likely to be read as an accident and edited out, so
        # the skill says why it is there and this pins the reason with it: what presence changes is
        # which rule reaches the finding, never whether a wrong call can be undone.
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('The clause says away or present because presence is not what the test turns ' +
                     'on - being at the machine does not make a wrong call any harder to undo.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('present, steps 3 to 5 already keep a reversible correction inside your ' +
                     'authority without this section being reached at all')
    }

    # The section is the away branch and nothing else. Step 1 gives every ask-user finding to the
    # King with `yolo` off, so a section that also read as authority while he is at the machine left
    # the Hand holding two rules for one case and no way to choose between them.
    It 'authorises an answer only where he cannot be reached' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**This section authorises an answer only where he cannot be reached, and it ' +
                     'is not reached at all while he is at the machine.**')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('steps 3 to 5 keep a reversible correction inside your authority where the ' +
                     'posture at step 1 leaves it there, and everything else escalates and waits')
    }

    # Parking is mode-independent - every Done-means block writes the same heading - so keying the
    # away test to the gate's own ask-user finding left a `local-only` worker parked on a decision
    # nothing claimed: regency's finished-and-unclear bullet advanced it, which muster Step 6
    # forbids, or nothing matched at all and the decision was never registered.
    It 'the away test governs any parked decision, however the worker reached it' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**Its test governs any decision a parked worker has left you, however the ' +
                     'worker reached it.**')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('a worker on any posture writes the question into its `report.md` and ends ' +
                     'its turn for any decision its brief did not settle, and while he is away ' +
                     'that decision is answered on the test below or it is answered nowhere')
        # What stays gate-only is the ask-user finding and the escalation written for it - not the
        # analysis, which the present-King paragraph applies to a parked decision on any posture.
        # Saying both left two adjacent paragraphs answering the same case opposite ways.
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('What does not generalise is the ask-user finding itself: only a gated ' +
                     'project''s review gate ever produces one, exactly as `When this applies at ' +
                     'all` says, and the escalation shape above is written for that finding.')
        $script:Away.Contains('still fires for a gated project alone') |
            Should -BeFalse -Because 'the analysis reads a parked decision on any posture'
        # The true half is intact; what was cut is the claim that the whole skill never fires for a
        # non-gated project, which three other places contradict by sending the Hand here for a
        # parked decision whatever the posture - and which a `local-only` Hand reads first.
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('it never produces an ask-user finding, and what is written here for that ' +
                     'finding - its classification, and the gate procedure around it - never ' +
                     'fires for one of those projects.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase '**The rest of this skill fires on any posture.**'
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('the authority analysis below reads a parked decision on a `local-only` ' +
                     'project the same way it reads a gated one, and so does the away test')
        $script:Away.Contains('this procedure never fires for it') |
            Should -BeFalse -Because 'a parked decision reaches this skill on every posture'
    }

    # The symmetric half. muster Step 6 loads petition for a parked decision whatever the posture
    # and whether or not he is at the machine, and for a non-gated project with him present the
    # skill answered neither question - the gate procedure declines it and the away section is not
    # reached - which leaves "no procedure constrains me" available on a `yolo on` project.
    # And it grants nothing by routing the case rather than deciding it. "Put it to him whatever
    # the posture" revoked the +yolo authority steps 3 to 5 state twice in this same file, which
    # would wake him for the copy fix the posture already authorised - the failure the branch exists
    # to end - so the paragraph routes and the analysis decides.
    # The description is the only part of this skill a Hand sees before deciding to load it, and on
    # eighteen of twenty-two registered projects the old one said the situation it was reading -
    # a worker parked on a `local-only` project - was not this skill's. Both triggers now, and the
    # gate-only half stated as what it actually is: where ask-user findings come from.
    It 'the description carries both triggers rather than the gate one alone' {
        $fm = Get-Frontmatter (Join-Path $script:Root '.claude\skills\petition\SKILL.md')
        $fm['description'].Contains('whenever a worker is parked on a decision its brief did not settle, on any posture including `local-only` and `direct-PR`, whether or not the King is at the machine') |
            Should -BeTrue -Because 'the parked-decision trigger fires on every posture'
        $fm['description'].Contains('before deciding any ask-user finding the no-mistakes review gate returned') |
            Should -BeTrue -Because 'the gate finding is still a trigger'
        $fm['description'].Contains('Only a `no-mistakes` review gate ever produces an ask-user finding, and the classification written for that finding fires there alone.') |
            Should -BeTrue -Because 'the gate-only half is the classification, not the whole skill'
        $fm['description'].Contains('this procedure never fires') |
            Should -BeFalse -Because 'a parked decision reaches this skill on every posture'
    }

    It 'names the present-King route for a parked decision, and grants nothing by it' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**With him at the machine, the authority analysis above routes a parked ' +
                     'decision, and this section changes none of it.**')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('one steps 3 to 5 keep inside your authority is still answered without ' +
                     'asking, exactly as `+yolo` and those steps already provide')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('waking him for a copy fix the posture already authorised is the failure ' +
                     'this whole branch exists to end')
        # The non-gated present case still has an owner, which is why the paragraph exists.
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('a `local-only` worker''s parked question weighs the accepted contract ' +
                     'against an expansion the same way a gated one does, even though no gate ' +
                     'produced it')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('This section adds exactly one thing to that: the answer the test below ' +
                     'allows while he is unreachable.')
    }

    # petition scoped registration to the wait branch, so the branch it exists for recorded
    # nothing. decree owns the lifecycle; this is the one-line cross-reference to it. The away
    # journal survives a restart and carries the same three things into the return digest, but it
    # is a record and never an authority - so the hold's note is still what durably authorises.
    It 'registers both branches under decree rather than only the wait' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**Either branch is registered under `decree`, and its note is where those ' +
                     'three things live.**')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('it is a record and never an authority - only the note durably says the ' +
                     'work was allowed')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('`decree` owns that lifecycle, including the pass that registers a decision ' +
                     'you answered yourself and closes it in the same breath; nothing here ' +
                     'restates it.')
    }

    # "regardless of what is known" is the mirror of the test above and the half a softened rewrite
    # drops first: it is what stops a well-evidenced guess authorising a delete.
    It 'the wait branch holds regardless of what is known' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**Wait for him** on a delete, a cost, anything irreversible or anything ' +
                     'security-sensitive, **regardless of what is known**, and on a major but ' +
                     'recoverable call where nothing records his position.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase 'Those are the floors hard rule 2 already carries, and being away never lowers them.'
    }

    # The floor a later editor would most plausibly soften back, so it is pinned hardest. The
    # earlier wording put irreversible on the conditional side of the sentence, which left a gap
    # nothing errored in: a call that cannot be undone, with a position recorded in `king.md`, was
    # authorised by neither branch and refused by neither. Hard rule 2 carries no such exception -
    # never irreversibly without the King, regardless of posture - and the intent requires the
    # floors untouched, so irreversible is unconditional and only the recoverable case reads a
    # recorded position.
    It 'no recorded position ever authorises an irreversible call' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase '**A recorded position never authorises an irreversible action.**'
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Irreversible sits with the delete, the cost and the security-sensitive ' +
                     'call, in the list that waits whatever is known')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('a recorded position is evidence about what he wants, not his word on the ' +
                     'one kind of call nobody can take back')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('The recorded-position clause above is about the major-but-recoverable case ' +
                     'and only that one')
    }

    # The third of the three is the one that reads like decoration and is not. Without it a decision
    # recorded afterwards is indistinguishable from a fact somebody established, so the King can
    # review the outcome but never the reasoning behind it.
    It 'requires the decision, the reasoning, and the basis it rested on' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('**Record all three, every time: the decision, the reasoning, and whether it ' +
                     'rested on a recorded position or on your own judgement.**')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase 'it is what turns a wrong call into a learning instead of a surprise'
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('A decision recorded without it reads afterwards as a fact somebody ' +
                     'established rather than a call somebody made.')
    }

    # Closed list, deliberately. An open one lets a reviewer's language or an inferred pattern count
    # as the King's position, which is how a guess becomes a recorded fact.
    It 'closes the list of what counts as a recorded position' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('A recorded position is one of exactly these: `data\done-<project>.md`, an ' +
                     "answered hold's note in the backlog, a settled decision file under " +
                     '`data\`, `data\king.md`, or an explicit statement in this session.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Reviewer language is not one, and neither is a pattern you inferred from an ' +
                     'earlier task.')
    }

    # The branch fires off the durable flag regency writes, not off a judgement about whether the
    # King seems to be around. A flag survives a session restart and a feeling does not.
    It 'reads the away state from the durable flag rather than inferring it' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('He is away when `$env:KINGSHAND_HOME\state\.afk` exists; `regency` writes ' +
                     'that flag and owns everything else about the mode.')
    }

    It 'says why an unreachable escalation is not a safe default' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('an escalation that cannot land is not a safe default - it is the five-hour ' +
                     'hang arriving by a different route')
    }

    # The existing authority analysis is unchanged, and step 1 has to say where the new branch
    # attaches or it goes on claiming no autonomous answer is ever authorised.
    It 'step 1 points at the branch rather than going on denying it exists' {
        Assert-Phrase -Text $script:Away -Where 'petition step 1' `
            -Phrase ('that escalation rather than authorize an autonomous answer - except where ' +
                     'the escalation cannot reach him at all, which `When the King is not there` ' +
                     'below owns and nothing else does.')
    }

    # The worker's side of the boundary did not move: it still never decides. What changed is that
    # its finding now goes somewhere and comes back.
    It 'the worker still never decides its own finding, and the route is named not restated' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('It parks at the finding, routes the decision to the Hand through its ' +
                     '`report.md`, and applies only the decision that comes back, on the same ' +
                     'review-gate run it left parked.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase '`muster` owns both halves of that route and nothing here restates it.'
    }

    # The population this was designed against: five findings on one run, every one a consistency or
    # copy problem rather than anything the King had settled.
    It 'classifies the finding shape it was designed against' {
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase 'is reversible in minutes and is none of the four.'
        # The verdict is conditional, because step 1 reverses it for one real combination: a gated
        # project registered `yolo off` with the King at the machine. A flat "decided, away or
        # present" in an example a Hand reads for a case-match hands back the wrong answer with no
        # rule erroring.
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Away, that is what makes it yours to decide rather than park. Present, this ' +
                     'section is not reached and the posture at step 1 decides whether it is yours ' +
                     'at all - with `yolo` off it is his, however small it looks.')
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase 'Five of exactly that shape came back on one run.'
        Assert-Phrase -Text $script:Away -Where 'petition' `
            -Phrase ('Deleting a guard test to make a new assertion pass is a delete, so it waits ' +
                     'however obvious the reasoning looks')
    }
}

Describe 'CLAUDE.md keeps the away boundary to a pointer' {
    BeforeAll { $script:AwayHand = Get-DocText $script:HandMd }

    # The always-loaded file outranks every skill, so a stale blanket rule here could not be
    # corrected from petition at all - that is the one reason this change touches CLAUDE.md. It is
    # narrowed to the blocked-prompt case plus one pointer, and on 2026-10-29 that case itself was
    # split: still absolute on an office project, answered inside the brief on a personal one.
    It 'narrows the never-answer rule to the prompt case and points the rest at petition' {
        Assert-Phrase -Text $script:AwayHand -Where 'CLAUDE.md' `
            -Phrase ("A worker's on-screen prompt is answered only on a personal project and only " +
                     "inside that worker's brief, as ``regency`` says, and on an office project " +
                     'is recorded verbatim and waits')
        Assert-Phrase -Text $script:AwayHand -Where 'CLAUDE.md' `
            -Phrase ('a decision a worker wrote into its report is decided under `petition`, ' +
                     'never here.')
    }

    # Absence, because the failure is a second copy rather than a missing one. The test lives in
    # petition and CLAUDE.md must not grow a paraphrase of it.
    It 'does not restate the test itself' {
        $script:AwayHand.Contains('reversible in minutes') |
            Should -BeFalse -Because 'the reversibility test is stated once, in petition'
    }

    # Single-quoted on purpose, and the backticks around yolo are why: in a double-quoted string the
    # backtick is PowerShell's escape character and they silently vanish from the pattern, so the
    # assertion stops matching the literal line it was copied from.
    It 'the petition trigger fires whether or not the King is at the machine' {
        Assert-Phrase -Text $script:AwayHand -Where 'the CLAUDE.md Skills section' `
            -Phrase ('`petition` - load before deciding any ask-user finding, and before deciding ' +
                     'any decision a worker parked on because its brief did not settle it - ' +
                     'whatever the project''s posture, and whether or not the King is at the machine.')
    }

    # The always-loaded inventory is what a Hand reads before deciding whether to load the skill at
    # all, so a stub narrower than the skill it points at is the skill going unloaded. petition now
    # has two triggers and only one of them needs a review gate - on the eighteen registered
    # projects with no gate, the parked worker is the only way it is ever reached.
    It 'the petition stub carries the parked-decision trigger, not the gate one alone' {
        Assert-Phrase -Text $script:AwayHand -Where 'the CLAUDE.md Skills section' `
            -Phrase ('Only the `no-mistakes` review gate produces an ask-user finding; a parked ' +
                     'worker happens on any posture.')
        $script:AwayHand.Contains('Only the `no-mistakes` review gate produces one.') |
            Should -BeFalse -Because 'that scoped the whole skill to the gate, and half of it fires without one'
    }
}

# ---------------------------------------------------------------------------------------------
# The side chat went silent. The Hand rendered, armed one poll, read what came back, and then went
# to work - and a delivered result with no poll behind it is read as the agent having gone away,
# which disables both send buttons on a page that still looks healthy. Arming, reading and
# answering are all kingshand's, and `--agent-reply` appeared in zero tracked files while the
# symptom was reported three times in one day. These pin the rule that reading a result is the
# event that shuts the surface down, and the one call that answers and re-arms together.

Describe 'reading a poll result is what shuts the review surface down' {
    BeforeAll { $script:Surface = Get-MusterStep 'The review surface' }

    It 'declares itself the single owner of the contract' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**This section is the only statement of how that surface is opened, ' +
                     'watched and answered in.**')
    }

    # The whole defect in one assertion: re-arming after the work is re-arming after the silence.
    # The diagnosis has to be the lock-out rather than a message going nowhere, and it has to cut
    # on DELIVERY rather than on whose feedback came back - a return is delivered whenever prompts
    # or artifact failures are present, and any delivery disables both send buttons. Cut on "their
    # feedback" instead and the artifact-failure return, which this section routes eight paragraphs
    # later, lands on the wrong side and is described as a page they can still type into.
    It 're-arms at the instant the result is read, before acting on it' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**The instant a poll delivers anything, they are locked out of sending ' +
                     'until you reply or re-arm.**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Their feedback, a fatal artifact failure, or both in one return - it makes ' +
                     'no difference which, because the surface reads any delivery as you having ' +
                     'gone off to work.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Both buttons go dead on a page that otherwise looks entirely normal, with ' +
                     'no banner saying why')
        # The other branch, and the only one where the old premise was right: nothing was
        # delivered, so the buttons are live, the banner shows, and a message really is lost.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('A poll that delivers nothing - killed or timed out - is the other half and ' +
                     'the only one where a message really is lost on nobody: the buttons stay ' +
                     'live and the banner tells them nobody is listening.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**re-arm at that instant, before you act on what the result said** - not ' +
                     'after the work is done, and not once you have something worth replying with.')
        $script:Surface.Contains('A return carrying no feedback') |
            Should -BeFalse -Because 'a fatal artifact failure carries no user feedback and still locks the page'
    }

    # This premise is stated in the owner section and echoed at the landing gate, and the landing
    # gate has now three times been left holding the superseded half after the owner was corrected.
    # Scoped to the whole skill so neither site can keep the old wording, and pinned at the gate
    # that echoes it so a future correction has to carry through.
    It 'no gate still says a returned poll leaves the surface merely unwatched' {
        $muster = Get-DocText $script:MusterMd
        foreach ($stale in @('the surface is unwatched again',
                             'The instant a poll returns, that surface is unwatched')) {
            $muster.Contains($stale) |
                Should -BeFalse -Because "a delivered result locks the page rather than leaving it open and ignored ($stale)"
        }
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase ('the instant it delivers their rejection they are locked out of sending ' +
                     'until you reply or re-arm')
    }

    # Lavish's own recovery rule, and the branch above where nothing was delivered: a restart kills
    # the job the poll ran in, and the fix is to re-run the poll, never to ask the user to type it
    # all again.
    It 'recovers a killed or timed-out poll by re-running it rather than losing the feedback' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**A poll that was killed or timed out is just re-run - queued feedback ' +
                     'is never lost.**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('anything they sent while nothing was watching is still waiting for the ' +
                     'next poll to collect, and re-running is the fix rather than asking them ' +
                     'to send it again')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('A session restart is the ordinary case: it takes the background job the ' +
                     'poll was running in with it, and the answer is that same re-run.')
        $script:Surface.Contains('they can send again and it reaches nobody') |
            Should -BeFalse -Because 'queued feedback survives the poll, so nothing sent is lost'
    }

    # The re-run needs a path, and once each gate renders under a timestamped name there is no
    # fixed one to type: a restarted session holds no record of what was rendered, so a recovery
    # rule that stops at "re-run it" cannot be carried out at all.
    It 'says how to find the gate file the re-run needs' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**`poll` needs the gate file''s absolute path, and after a restart ' +
                     'nothing has told you what it is**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Find it by taking the newest `*-land.html` in `data\<id>\` for a landing ' +
                     'gate, and the newest `*-<ids>.html` in `data\_dispatch\` for the ids the ' +
                     'backlog says are awaiting dispatch, then re-run the poll on that path.')
        # The landing half is scoped by the work item's own directory; the dispatch half shares
        # one directory with every gate ever rendered and nothing cleans it up, so date alone
        # re-arms one outstanding gate and silently strands the other.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Match on the ids rather than on the date alone: nothing clears that ' +
                     'directory, so with two gates outstanding the newest file is one of them ' +
                     'and the other is stranded.')
    }

    It 'names the one call that answers in the surface and waits again' {
        $fence = @(Get-CodeFence $script:MusterMd |
            Where-Object { $_.Contains('lavish-axi poll <file> --agent-reply') })
        $fence.Count | Should -Be 1 -Because 'the reply-and-re-arm call has to be copyable, not described'
        # The copyable line is the one a reader follows, so its placeholder cannot ask for the
        # progress note the paragraph below forbids.
        $fence[0].Contains('--agent-reply "<your answer to what they just sent>"') |
            Should -BeTrue -Because 'the reply answers what they sent rather than announcing work'
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase 'That displays your answer in the side chat and waits again.'
        # The one rule this contract could be read as relaxing. A reply is owed to something the
        # user sent; hard rule 6 still bans the unprompted progress note, on any surface.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**It answers what they just sent and nothing else** - hard rule 6 still ' +
                     'forbids narrating progress, and a running commentary in the side chat is ' +
                     'that rule broken on a different surface.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('A bare `poll` re-arms too but leaves them looking at silence they sent ' +
                     'into, which is the reported symptom rather than the fix.')
    }

    # An unbounded re-arm rule leaves one live poll per decision ever answered, because a settled
    # gate's session is never ended - the fix is to stop the job, not to end anything.
    It 'stops re-arming once the decision it belongs to is closed out' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Re-arming stops once that decision is settled and its work is closed ' +
                     'out.**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('an answered one left armed is a job still waiting to wake this session ' +
                     'over something already done, and a fleet''s worth of them accumulates one ' +
                     'gate at a time')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Stop the background job it was running in - the session itself needs ' +
                     'nothing done to it.')
    }

    # Both constraints are Lavish's own, carried in rather than reinvented. A kingshand-flavoured
    # paraphrase drifts away from the tool that actually enforces them.
    It 'keeps the poll in the foreground and allows only a waking background job' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase 'Keep it in the foreground by default and let it return the feedback directly to you.'
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('A background poll is allowed only through a harness-native tracked ' +
                     'background job whose completion is guaranteed to wake this same session, ' +
                     'never through `&`, `nohup`, `disown` or any detached process.')
    }

    It 'never claims the artifact is watched before the wake path exists' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Do not tell the user the artifact is being monitored until that wake ' +
                     'path is live.**')
    }

    # The inverse mistake, and it sits beside the rule on purpose: a rule that says always re-arm
    # invites re-arming into a session that has already stopped polling. Stated as the condition
    # rather than as one named button, because ending the review without sending anything reaches
    # the same state and is not `Send & End` - named as the rule, that return re-arms forever.
    It 'stops re-arming once the session has ended, however it ended' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**A return whose session has ended is the one with nothing to re-arm**, ' +
                     'and `Send & End` is only the commonest way to reach that state - ending ' +
                     'the review without sending anything reaches it too.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('the reply is written into the chat of a closed session nobody will read, ' +
                     'the poll returns the same ended result at once, and the rule that just ' +
                     'fired says re-arm again')
        $script:Surface.Contains('**`Send & End` is the one result with nothing to re-arm.**') |
            Should -BeFalse -Because 'naming one button as the rule leaves every other ended return re-arming'
        # Stopping the poll is not the whole answer when they ended without sending: nothing was
        # approved, the path is spent for a plain open, and the decision is left with no surface
        # at all. The failed-artifact case one paragraph below is routed the same way.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Where that return carried no feedback at all, the decision is still ' +
                     'open and now has no surface**, so put it in chat rather than leaving it ' +
                     'on a page nobody is watching.')
    }

    # The return that looks like an ending and is not one. A failure recorded against a live
    # session leaves it open and still accepting prompts, so stopping there abandons a surface the
    # user is sitting in - the going-silent symptom this whole section exists to remove. But the
    # same failure can arrive on a session that has already ended, and stated without its
    # condition this rule and the ended-session rule above both claim that one return: the reader
    # who indexes on this one re-arms into a closed session and loops.
    It 'repairs in place and re-arms on a fatal return, while the session is open' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**An `artifact_failures` return on a session that is still open is the ' +
                     'surface failing, not the session ending, and it is re-armed.**')
        # It is a delivery, so it locks the page exactly like their own feedback does. Saying they
        # can still send into it describes the surface as usable while broken, which is the one
        # thing it is not, and it puts this return on the killed-poll side of the rule above.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('It is a delivery like any other, so it locks their sending too, and the ' +
                     'session being open is what makes re-arming worth doing: it unlocks them ' +
                     'and gives the poll something to wake on.')
        $script:Surface.Contains('the page could not be used while they can still send into it') |
            Should -BeFalse -Because 'the fatal return disables both send buttons like any other delivery'
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Repair the artifact and re-arm on the same file - Lavish live-reloads it ' +
                     'once the repair is saved, so the session is not reopened and ' +
                     '`lavish-axi <file>` is not run again.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Where the same failure arrives on a session that has ended, the rule ' +
                     'above wins and polling stops: repair the artifact, confirm it renders, ' +
                     'and put the decision in chat.')
        $script:Surface.Contains('**An `artifact_failures` return is the surface itself failing') |
            Should -BeFalse -Because 'stated without its condition it claims the ended return too'
    }

    It 'reads a refused reopen as the tool working, not as something to retry' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase '**A session the user ended from the browser is not reopened.**'
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('`--reopen` is for when they ask for further review or something needs ' +
                     'their eyes, and it is never a way around the refusal.')
    }

    # Without this the refusal has no exit and the weaker remedy is what a reader reaches for: a
    # reopen is not inert, because the session carries its old side chat and untriaged layout
    # warnings across, so decision two opens showing decision one's conversation.
    It 'sends a new decision to a new name rather than to a reopened path' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**A new decision belongs on a new name, not on a reopened path**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('reopening is not inert, because the session carries its old side-chat ' +
                     'history and its untriaged layout warnings across, so they would open the ' +
                     'second decision''s page showing the first one''s conversation')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase 'Reach for `--reopen` only where a fresh name is not available.'
    }

    # The rule for choosing the file a session is opened on belongs in the section that calls
    # itself the only statement of how the surface is opened - the two gates are not the only
    # readers, and counsel and annex are pointed here with no output path of their own.
    It 'owns the one-name-per-decision rule rather than leaving it in the gates' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Every decision is rendered to its own file name, and no two share one.**')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('a reused name is a path that opens nothing once they have ended a session ' +
                     'on it, and a poll left armed from an earlier decision sits on the same ' +
                     'session as this one and can drain the answer meant for it')
        # The exception turns on the session, not on counting decisions. Phrased the other way it
        # asked the reader to classify the render first, and a rejected-then-fixed landing reads
        # as a second decision - so the headline rule sent them to a new name beside a live
        # session, which is the harm both gates warn about.
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**The session is what decides, not a judgement about how many decisions ' +
                     'there are: while it is open, anything rendered to that file is a revision ' +
                     'and keeps the name, and a new name is for a session they have ended.**')
        $script:Surface.Contains('The one name that is reused is a revision of a decision') |
            Should -BeFalse -Because 'that made reuse depend on classifying the render rather than on the session'
    }

    # Stated by what has to be present, and by that alone. The rule carried a list of example
    # non-answers for two rounds and two of its three items turned out to describe a return that
    # does carry a real answer - each item was a hand-written claim about a third-party tool's
    # field semantics, and the set they enumerate is open. The positive rule catches every
    # non-answer including the ones nobody thought of, so the list is gone rather than qualified.
    It 'reads only the user own sent feedback as an answer' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Only the user''s own sent feedback is an answer.** A return carrying ' +
                     'none of it agreed to nothing and settles nothing, whatever else it says.')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('Read for the sent feedback being there rather than for a field naming why ' +
                     'the return arrived: a rule made of the non-answers somebody thought of ' +
                     'passes every one nobody did')
        $script:Surface.Contains('Those are illustrations and not the test') |
            Should -BeFalse -Because 'the enumeration it introduced is what kept describing real answers'
    }

    # Necessary is not sufficient, and the gap is reachable: queueing a layout fix from the browser
    # inbox, or sending whiteboard edits, returns the poll carrying the user's own sent feedback
    # while approving nothing. A rule that stops at "their feedback is present" dispatches work
    # nobody agreed to. This is a sufficiency condition, not a list of return shapes.
    It 'requires the feedback to answer the question the gate asked' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**Their feedback being there is what makes a return readable, not what ' +
                     'makes it a yes.** It has to answer the question the gate asked before ' +
                     'anything acts on it')
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('they can send from that page for reasons of their own, and none of those ' +
                     'is approval')
    }

    # The direction that costs a decision rather than risking one: answering and ending in one go
    # queues the user's own prompts and sets `ended_by: user` in the same write, so that field
    # arrives on a real approval. Read as a closed session, the gate drops the answer it was
    # waiting for and the ended session cannot be reopened to ask again.
    It 'reads feedback that arrived with a closed session as an answer' {
        Assert-Phrase -Text $script:Surface -Where 'the review surface section' `
            -Phrase ('**`ended_by: user` arrives alongside their feedback whenever they answer ' +
                     'and end in one go, and that is an answer** - so read it as one, rather ' +
                     'than dropping a decision because the session it came from is closed.')
    }
}

Describe 'the review-surface contract is stated once and cross-referenced everywhere else' {
    # Standing criterion 5, and the reason this task existed at all: the polling rules were spread
    # across both muster gates and five other files, so each copy drifted on its own and none of
    # them ever gained the reply. One owner, and every other mention is a pointer with no substance
    # in it.
    # Scoped to the instructions that are followed - CLAUDE.md and the skills. `docs\` holds dated
    # design notes rather than contract owners, and a note explaining this decision would have to
    # name the flag to be worth writing.
    It 'the reply flag appears in exactly one instruction document' {
        $docs = @(Join-Path $script:Root 'CLAUDE.md') +
                @(Get-ChildItem -Path (Join-Path $script:Root '.claude\skills') -Filter 'SKILL.md' -Recurse |
                    ForEach-Object { $_.FullName })
        $carriers = @($docs | Where-Object { (Get-Content -Path $_ -Raw).Contains('--agent-reply') })
        $carriers.Count | Should -Be 1 -Because 'a second copy is what drifts, and the first copy is muster'
        (Split-Path (Split-Path $carriers[0] -Parent) -Leaf) |
            Should -Be 'muster' -Because 'muster owns the surface both gates render to'
    }

    It 'the dispatch gate points at the owner instead of restating it' {
        $gate = Get-MusterStep 'Step 3 - Gate one'
        Assert-Phrase -Text $gate -Where 'the dispatch gate' `
            -Phrase ('**Both commands, in that order**, and everything that follows the first ' +
                     'return - replying in the surface, re-arming the poll, what an ended ' +
                     'session means - is `## The review surface` above.')
        Assert-Phrase -Text $gate -Where 'the dispatch gate' `
            -Phrase 'Only the user''s own sent feedback is consent to dispatch.'
        # A pointer plus a second-hand copy of the rule is how the contract drifted in the first
        # place: this copy said a returned-and-closed poll agreed to nothing, while the owner says
        # feedback arriving with a closed session is an answer. Reading only the gate loses it.
        $gate.Contains('A poll that came back because the session was closed agreed to nothing') |
            Should -BeFalse -Because 'the owner section states what a return settles, and the gate points at it'
    }

    It 'the landing gate points at the owner instead of restating it' {
        Assert-Phrase -Text (Get-MusterStep 'Step 7 - Gate two') -Where 'the landing gate' `
            -Phrase ('`## The review surface` above owns the foreground rule, the reply and the ' +
                     're-arm, and this gate changes none of it.')
    }

    # A session is keyed by the file's absolute path and an ended one is kept for good, so a fixed
    # gate name dies permanently the first time anybody ends a session on it - the gate then opens
    # nothing and the user sees no decision at all. Both gates had it: the dispatch gate rendered
    # every decision to `_dispatch\review.html`, and the landing gate rendered every decision for
    # one work item to `data\<id>\review.html`, which is per unit of work and not per decision.
    # The same shared key is what let a poll left armed from an earlier gate drain a later one's
    # answer. The millisecond stamp is part of the contract: two decisions raised one after the
    # other land inside the same second.
    It 'the <Gate> gate renders each decision to its own file' -ForEach @(
        @{ Gate = 'dispatch'; Step = 'Step 3 - Gate one'; Title = '-Title "Dispatch: <ids>"'
           Name = '$gate = "$env:KINGSHAND_HOME\data\_dispatch\'; Suffix = '-<ids>\.html"' }
        @{ Gate = 'landing';  Step = 'Step 7 - Gate two';  Title = '-Title "Land: <id>"'
           Name = '$gate = "$env:KINGSHAND_HOME\data\<id>\'; Suffix = '-land\.html"' }
    ) {
        $fence = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains($Title) })
        $fence.Count | Should -Be 1 -Because "the $Gate render command is copied from one place"
        $fence[0] | Should -Match ([regex]::Escape($Name) +
                                  '\$\(Get-Date -Format ''yyyyMMdd-HHmmssfff''\)') `
            -Because 'the name varies per decision, to the millisecond, inside the same directory'
        $fence[0] | Should -Match $Suffix -Because 'the rest of the name still says which gate this is'
        foreach ($usage in @('-OutputPath $gate', 'lavish-axi $gate', 'lavish-axi poll $gate')) {
            $fence[0].Contains($usage) |
                Should -BeTrue -Because "the render and both calls use one per-decision path ($usage)"
        }
        (Get-MusterStep $Step).Contains('review.html') |
            Should -BeFalse -Because 'a fixed gate name is spent the first time a session on it is ended'
    }

    It 'the dispatch gate points at the one-name-per-decision rule rather than restating it' {
        $step = Get-MusterStep 'Step 3 - Gate one'
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase ('**One file name per decision is `## The review surface` above, and this ' +
                     'is what it looks like here.**')
        $step.Contains('Lavish keys a session by the absolute path of the file') |
            Should -BeFalse -Because 'the owner section states the rule and its reasons, and this points at it'
        # Justified by a sequence the procedure actually produces. A rewrite no longer renames
        # while the session is open, so the precision cannot rest on that case any more.
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase ('The stamp runs to milliseconds because two decisions raised in quick ' +
                     'succession - two unrelated ids gated one after the other - land inside ' +
                     'the same second.')
        $step.Contains('a rewritten gate can be rendered in the same second as the one it replaces') |
            Should -BeFalse -Because 'a rewrite keeps its name while the session is open'
        # The revision loop, scoped: a path is spent only once the user has ended it, so while the
        # session is open the revision goes over the same file and Lavish reloads the window they
        # are looking at. A new name beside a live session gives them two gates for one decision,
        # and an approval sent in the stale one returns as consent to a brief that is gone.
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase ('**render again over the same `$gate` file while that session is still ' +
                     'open** - Lavish live-reloads it in the window they are already looking ' +
                     'at, exactly as a repaired artifact is.')
        Assert-Phrase -Text $step -Where 'the dispatch gate' `
            -Phrase ('A new name is for a gate whose session they have ended, and only then: ' +
                     'rendering a revision to a new name beside a live one leaves them two ' +
                     'gates for one decision, and an approval sent in the stale window comes ' +
                     'back as consent to a brief that no longer exists.')
    }

    # Per unit of work is not per decision, and the landing gate is where the difference bites:
    # a rejected landing is fixed and comes back here, into the session that rejected it.
    It 'the landing gate points at the naming rule and names the case that misses it' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('**One name per decision, not one per unit of work** - the rule is ' +
                     '`## The review surface` above, and this gate is where it is easiest to miss.')
        Assert-Phrase -Text $step -Where 'the landing gate' `
            -Phrase ('A rejected landing comes back here after the worker fixes it, and **a ' +
                     'fresh `$gate` name is for a landing whose session they have ended, and ' +
                     'only then**')
        $step.Contains('takes a fresh `$gate` name every time it is rendered') |
            Should -BeFalse -Because 'unconditional, that opens a second window on a session still live'
        $step.Contains('so it takes a fresh `$gate` name rather than the name the first one used') |
            Should -BeFalse -Because 'unconditional again: a plain Send leaves that session open'
        # Calling it a second decision and then reusing the name is what the owner rule forbids
        # for a second decision, so the classification had to go rather than the action.
        $step.Contains('that is a second decision') |
            Should -BeFalse -Because 'the owner section decides on the session, not on counting decisions'
    }

    # Both gates state this rule, and the landing gate has now twice been left holding the
    # unconditional half after the dispatch gate was corrected. A rule stated at two sites needs
    # pinning at both, or the next edit to one silently leaves the other contradicting the owner.
    It 'the <Gate> gate renames only once the session has ended, and re-renders in place while open' -ForEach @(
        @{ Gate = 'dispatch'; Step = 'Step 3 - Gate one'
           Ended = 'A new name is for a gate whose session they have ended, and only then'
           Open  = 'render again over the same `$gate` file while that session is still open'
           Harm  = 'leaves them two gates for one decision' }
        @{ Gate = 'landing';  Step = 'Step 7 - Gate two'
           Ended = ('**a fresh `$gate` name is for a landing whose session they have ended, ' +
                    'and only then**')
           Open  = ('while that session is still open the fixed work is rendered again over ' +
                    'the same file and Lavish reloads it in place')
           Harm  = 'A new name beside a live one leaves them two gates for one landing' }
    ) {
        $step = Get-MusterStep $Step
        Assert-Phrase -Text $step -Where "the $Gate gate" -Phrase $Ended
        Assert-Phrase -Text $step -Where "the $Gate gate" -Phrase $Open
        Assert-Phrase -Text $step -Where "the $Gate gate" -Phrase $Harm
    }

    # The always-loaded file listed the old fixed landing-gate name, so leaving it would have
    # re-taught the spent path the skill just stopped using. It then stated the replacement as an
    # absolute - a gate never reuses a name - which is the opposite of what both gates now do
    # while a session is open, and this is the file a Hand reads without loading the skill. It
    # owns no procedure, so it points at the owner rather than restating the condition.
    It 'CLAUDE.md names the landing-gate artefact without contradicting the gates' {
        $hand = Get-DocText $script:HandMd
        Assert-Phrase -Text $hand -Where 'the CLAUDE.md file list' `
            -Phrase ('`data\<id>\<stamp>-land.html` - rendered for lavish at a landing gate, ' +
                     'one file per decision. `muster` owns the name and when a gate takes a new one.')
        $hand.Contains('`data\<id>\review.html`') |
            Should -BeFalse -Because 'that name is the one the gate stopped reusing'
        $hand.Contains('a gate never reuses one') |
            Should -BeFalse -Because 'a revision reuses the name while its session is still open'
    }

    # CLAUDE.md loads every session and a procedure does not belong in it, so what it carries is
    # the trigger alone: rendering is not the end of the exchange, and here is what owns the rest.
    It 'CLAUDE.md rule 5 carries the trigger and none of the procedure' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 5' `
            -Phrase ('Rendering is not where it ends: answering in that surface and re-arming ' +
                     'the poll the moment a result is read is `muster`''s `## The review ' +
                     'surface` section, so load it before you wait on one.')
        (Get-DocText $script:HandMd).Contains('--agent-reply') |
            Should -BeFalse -Because 'the always-loaded file pays for every line and owns no procedure'
    }

    It 'counsel points at the owner where it renders a decomposition' {
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\counsel\SKILL.md')) `
            -Where 'the counsel render step' `
            -Phrase ('Opening that surface, answering in it and re-arming the poll the moment a ' +
                     'result is read is `muster`''s `## The review surface` section, which owns ' +
                     'all of it - load it before you wait here.')
    }

    It 'annex points at the owner where it tells the Hand to render' {
        Assert-Phrase -Text (Get-DocText $script:ImportMd) -Where 'the annex registry answer' `
            -Phrase ('and if you then wait on that surface, `muster`''s `## The review surface` ' +
                     'section owns answering in it and re-arming the poll.')
    }
}

# fief, the project session mode. One project per session, one warm worker, one branch. Every rule
# below is obeyed by a reader, so these pin the wording that carries each one: deleting the rule
# fails here. The mechanics it leans on - the checkout dispatch, the permission file, the item list
# - are tested through the code in Dispatch-Worker, ClaudeWorkspace and Crew.
Describe 'fief holds one project per session and changes routing and delivery, never authority' {
    BeforeAll {
        $script:FiefMd = Join-Path $script:Root '.claude\skills\fief\SKILL.md'
        $script:Fief   = Get-DocText $script:FiefMd
        $script:HeraldMd = Join-Path $script:Root '.claude\skills\herald\SKILL.md'
        $script:FiefNote = Join-Path $script:Root 'docs\2026-10-21-project-session.md'
    }

    It 'is entered only on the King''s own words, and fires on them' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Fief is off by default, and nothing turns it on but the King''s own word.**'
        $head = (Get-Content -Path $script:FiefMd -TotalCount 4) -join ' '
        foreach ($p in @('"<project> session"', '"this session is for <project>"', '"fief <project>"',
                         '"end session"')) {
            $head.Contains($p) | Should -BeTrue -Because "the description must fire on $p"
        }
    }

    It 'is session-scoped, with nothing under state carrying it' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'Nothing under `state\` carries the mode, so a restart drops it'
    }

    It 'says what a restarted session does on finding a live session worker' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase ('reports it in the orientation line - the project, the branch and the items on ' +
                     'it - and does not re-enter the mode until the King says so.**')
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Skills section' `
            -Phrase ('**A restarted session that finds a live session worker reports it in the ' +
                     'orientation line and does not re-enter the mode until the King says so**')
    }

    It 'pins routing to the session''s project, with one line for a mismatch' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**While the mode is in force, every request resolves to the session''s project.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**A request that plainly names another project gets one line, and the Hand waits.**'
    }

    It 'keeps unrelated work off the session branch' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Unrelated work never rides the session branch.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'it goes to its own branch and its own pull request through ordinary `muster` dispatch'
    }

    It 'loads the project''s context once, on entry, with absence a normal state' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Load its context once**, now, and not again for each request'
        foreach ($f in @('`data\rules-<project>.md`', '`data\done-<project>.md`',
                         '`data\index\<project>.md`', '`data\session-<project>.md`')) {
            $script:Fief.Contains($f) | Should -BeTrue -Because "the session loads $f on entry"
        }
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' -Phrase '**Absent is a normal state**'
    }

    # The King's decision of 2026-10-21: hard rule 1 names the session checkout as its one
    # exception, by cross-reference and nothing more.
    It 'is the one named exception to hard rule 1''s worktree per worker' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md hard rule 1' `
            -Phrase ('Workers make every change, each in its own git worktree - the one exception ' +
                     'is a `fief` session''s worker in the project''s own checkout, which `fief` owns.')
    }

    It 'leaves hard rules 1, 2 and 3 standing' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Hard rule 1 holds.** The Hand writes no project code in a session - the warm worker does.'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Hard rule 2 holds.** Nothing reaches a server without his word.'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' -Phrase '**Hard rule 3 holds.**'
    }

    It 'routes work and switches no account' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**It routes work and switches no account.**'
    }

    It 'has one warm worker, fed fixes as prompts, in the checkout by default' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Each later fix reaches the same worker as a prompt, never as a new dispatch.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' -Phrase '**No worktree by default.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' -Phrase '-InCheckout -Branch "<branch he named>"'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'takes one ordinary worktree for the whole run of fixes'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' -Phrase 'Never one worktree per fix.'
    }

    It 'relaunches a wedged warm worker as the same worker, keeping its own fixes' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**A wedged warm worker is relaunched as the same worker, and keeps its fixes.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '`Set-CrewRelaunch`, which keeps its items and `waiting_on`'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Pass `-EndSession` to `Stop-CheckoutWorker`'
    }

    It 'records the item before the worker is sent the fix' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'Add its id to the record first, with `Add-CrewItem`, and save'
    }

    It 'ends a session''s baseline at every session-end cleanup, and rally relaunches as fief says' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'passing its recorded `settings_record` and, because the session is over, `-EndSession`'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'stop it on his word - with `-EndSession`'
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'muster Step 8b' `
            -Phrase ('A worker recorded with `checkout` goes through the same command, which hands it to ' +
                     '`Stop-CheckoutWorker` with `-EndSession`')
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally Step 4' `
            -Phrase ('**A worker recorded with `checkout` is relaunched as `fief`''s `A wedged ' +
                     'warm worker` paragraph says**')
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally Step 4' `
            -Phrase ('**A worker recorded with `session` and no `checkout` is isolated**: it is ' +
                     'stopped and relaunched through the worktree path above')
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase ('An isolated session worker has no settings record and no baseline: it is ' +
                     'relaunched in its worktree as `rally` Step 4 says')
        Assert-Phrase -Text (Get-DocText $script:StuckMd) -Where 'rally Step 4' `
            -Phrase 'then `Set-CrewRelaunch` - never `Add-CrewWorker`, which refuses the id'
    }

    It 'cleans a checkout worker up through the callable, which keeps the branch and checkout' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'Clean a checkout worker up with `Stop-CheckoutWorker`'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'it never deletes the branch and never removes the checkout'
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'muster Step 8b' `
            -Phrase ('only `fief`''s relaunch of a wedged warm worker calls `Stop-CheckoutWorker` ' +
                     'itself, without it.')
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'muster Step 4' `
            -Phrase ('**A `fief` session''s warm worker is dispatched with `-InCheckout -Branch` and ' +
                     'recorded with `-Session`**')
    }

    # The step rule has one owner, parley, and the session points at it rather than restating it.
    It 'gives commit, push and pull request one word each, owned by parley''s step rule' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase ('**Commit, push and raise a pull request are three separate words, and each ' +
                     'authorises only itself.** `parley`''s `## One step at a time` owns that rule')
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**Inside a session that holds whatever the project''s `yolo` says**'
    }

    It 'runs the review gate once, on the whole branch, at the push word' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**The gate runs once, on the whole branch, never per fix**'
    }

    It 'names every id in the commit and pull request titles, and calls out a change with no ticket' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'The title names every id on the branch, comma separated'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase 'calls out each item of kind `adhoc` as a change with no ticket'
    }

    # Which mode claims "normal mode" while both are loaded, in all three files that name it.
    It 'settles "normal mode" between fief, parley and herald' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '**"normal mode" belongs to the innermost active mode, and parley is the inner one.**'
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase ('While parley is loaded, "normal mode" ends parley and the session carries on ' +
                     'untouched. With parley off it ends the session, and leaves `herald` exactly as it was.')
        Assert-Phrase -Text (Get-DocText $script:HeraldMd) -Where 'the herald skill' `
            -Phrase ('While a `fief` session is in force with parley off, the session is the ' +
                     'innermost mode and the phrase ends it instead')
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'the CLAUDE.md Skills section' `
            -Phrase ('and while a `fief` session is in force with parley off it ends the session ' +
                     'instead, which `fief` owns.')
    }

    It 'is triggered from CLAUDE.md, and its session file has an owner and a routing test' {
        $hand = Get-DocText $script:HandMd
        Assert-Phrase -Text $hand -Where 'the CLAUDE.md Skills section' `
            -Phrase '`fief` is the project session mode, and it is **off by default** like parley'
        Assert-Phrase -Text $hand -Where 'the CLAUDE.md What you own list' `
            -Phrase '- `data\session-<project>.md` - how a `fief` session for one project runs'
        Assert-Phrase -Text $hand -Where 'the CLAUDE.md Knowledge routing section' `
            -Phrase ('Test it apart from the rules file by asking whether it holds for every piece of ' +
                     'work on the project; where it holds only for how a session runs, it is the ' +
                     'session file''s.')
    }

    It 'points at a design note that exists' {
        Assert-Phrase -Text $script:Fief -Where 'the fief skill' `
            -Phrase '`docs\2026-10-21-project-session.md` records the design and the two decisions the King made.'
        Test-Path -LiteralPath $script:FiefNote | Should -BeTrue
    }
}

# Night's watch works the queue and merges while the King sleeps. These pin the wording that carries
# each of its rules; the guards those rules lean on are driven through the code in
# NightsWatch.Tests.ps1 and Projects.Tests.ps1.
Describe 'night''s watch is regency plus queue-working, and merges only under +watch-merge' {
    BeforeAll {
        $script:NwMd    = Join-Path $script:Root '.claude\skills\nights-watch\SKILL.md'
        $script:Nw      = Get-DocText $script:NwMd
        $script:NwHand  = Get-DocText $script:HandMd
        $script:NwMust  = Get-DocText $script:MusterMd
        $script:NwNote  = Join-Path $script:Root 'docs\2026-10-21-nights-watch.md'
    }

    It 'is a separate skill that carries regency rather than widening it' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('**It is regency plus one thing.** Entering night''s watch enters `regency` - its ' +
                     'durable flag, its journal, every limit')
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'never folded into regency, where it would make every afk an authorisation'
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\regency\SKILL.md')) `
            -Where 'the regency skill' `
            -Phrase '**`nights-watch` is regency plus queue-working, and it changes nothing here.**'
        Assert-Phrase -Text $script:NwHand -Where 'the CLAUDE.md Skills section' `
            -Phrase ('**It grants nothing regency does not, beyond the queue-working the King granted ' +
                     'by name.**')
    }

    # A pointer, not a copy: regency owns when a worker's prompt is answered, and a second
    # statement here is the one that would be left saying "never" after regency changed.
    It 'leaves a blocked worker''s prompt to regency rather than restating the rule' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('A blocked worker''s prompt stays regency''s case - its `A worker is blocked on ' +
                     'a prompt` owns whether it is answered, and night''s watch adds nothing to it.')
        $script:Nw.Contains('is never answered') |
            Should -BeFalse -Because 'the never-answer rule now holds for office projects only, in regency'
    }

    It 'works only what the queue can prove is decided, and stops when that is empty' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**Only work the queue can prove is decided, and nothing else, ever.**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**An item that would need a dispatch gate is not provably decided**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**When the pool is empty the watch stops, and records that it stopped and why.**'
    }

    # The call is pinned as the skill writes it, because a bare name once threw for its missing
    # mandatory parameters mid-watch; NightsWatch.Tests.ps1 drives the same call through the code.
    It 'shows the whole dispatch-slot call, and refuses the slot on an unknown liveness read' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'take `Test-WatchDispatchSlot -Options $opts` and a usage reading'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**a liveness read that comes back unknown refuses the slot**'
    }

    It 'states its merge token at the owner +merge already has, and admits it into hard rule 2' {
        Assert-Phrase -Text $script:NwHand -Where 'CLAUDE.md hard rule 2' `
            -Phrase ('**The one named exception is a merge while night''s watch is in force, which ' +
                     '`+watch-merge` grants in place of `+merge`** - `muster` Step 7 owns it.')
        Assert-Phrase -Text $script:NwHand -Where 'CLAUDE.md Instruction precedence' `
            -Phrase ('**`+watch-merge` is the same kind of grant for one narrower action: merging a ' +
                     'green pull request while night''s watch is in force, on one repository.**')
        Assert-Phrase -Text $script:NwHand -Where 'CLAUDE.md Instruction precedence' `
            -Phrase 'and it is never read by analogy onto a daytime merge'
        Assert-Phrase -Text $script:NwMust -Where 'muster Step 7' `
            -Phrase '**Night''s watch merges under its own token, `+watch-merge`, and under no other.**'
        Assert-Phrase -Text $script:NwMust -Where 'muster Step 7' `
            -Phrase '**`+merge` alone grants night''s watch nothing.** Outside night''s watch `+watch-merge` grants nothing at all.'
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\annex\SKILL.md')) `
            -Where 'the annex skill' `
            -Phrase '`+watch-merge` is night''s watch''s own token, independent of `+merge`'
    }

    It 'has no invocation that turns merging on where the token is absent' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**nothing he can say at invocation turns it on where the token is absent.**'
    }

    It 'keeps every floor, and names the two the Hand judges' {
        foreach ($f in @('never merge red;', 'green at the live head, and the merge bound to that head;',
                         'never merge work that materially expands its brief;',
                         'never anything destructive or security-sensitive;',
                         'a `local-only` landing is never relocated',
                         'a `review-only` project lands nothing - its report is the delivery, and nothing is merged;',
                         'every existing Step 7 floor.')) {
            $script:Nw.Contains($f) | Should -BeTrue -Because "the floor '$f' must stay in the skill"
        }
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**Two floors it cannot check, and you judge them before calling it**'
    }

    It 'decides on petition''s test by cross-reference and records every decision' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('**A decision a worker parked on is decided by `petition`''s `## When the King ' +
                     'is not there` test, unchanged**')
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '`decided` with its `-Basis`, or `waiting` where the test leaves it with him'
    }

    It 'records a parked lane once rather than once per wait' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**A worker legitimately parked is not wedged.**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'so a parked lane is one record, not a stall report every threshold'
    }

    It 'pauses in order at the threshold, sleeps on one pinned timer, and restarts with what survived' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' -Phrase '1. **Rescue first.**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '2. **Tell each working worker to finish its edit, commit and stop** - a prompt, not a stop.'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '3. **Only then stop it cleanly**, with `Stop-HerdrAgent`. Never a kill.'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**A `$stop.stopped` of false means the worker was not paused**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'quote `$stop.promptBox` in that record and load `rally`'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'never `nohup` and never a detached child'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' -Phrase 'Take **zero** quota readings across the gap.'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'it dismisses the limit dialog with Escape and nothing else'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'The reset is days away or unknown, so record it and stop the watch rather than sleeping.'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**A reading that is not current is read again every five minutes for up to thirty**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '`restart-unconfirmed` restarts the workers anyway and records its `detail` in the away journal'
    }

    # The King's figures and two rules of 2026-10-22. NightsWatch.Tests.ps1 drives each through the
    # code - the default, the cadence, the projection with and without two readings, and the idle
    # skip - and these pin the sentences the Hand reads them from.
    It 'states the 90 percent default and the five-and-two cadence' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'The threshold defaults to 90 percent of the driving window'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('- every five minutes, every two from 85 percent, the King''s cadence of ' +
                     '2026-10-22 -')
    }

    It 'pauses on the climb, falling back to the plain threshold without two readings' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**The pause comes on the climb as well as the figure**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('With no earlier reading of that window, or none at least as old as the time to ' +
                     'the next read, the plain threshold decides.')
    }

    It 'pauses on a held window whatever the threshold' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('**A held window is at the limit whatever the threshold**: from 90 percent nothing ' +
                     'reads it again before its reset, so the step pauses on the hold even where ' +
                     '`-ThresholdPercent` is higher.')
    }

    It 'takes no reading while no worker is running' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**No reading while no worker is running.**'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'the dispatcher takes its own fresh reading before the first worker starts.'
    }

    It 'fails open on an unreadable window as vigil says, and records that it could not see' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase ('It fails open exactly as `vigil`''s `## The refusal near the limit` says; record ' +
                     'once that the watch could not see the window')
    }

    It 'runs inside the live session, with no daemon or supervision host' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '**No daemon and no supervision host** is the absence of any such thing to start.'
    }

    It 'ends on the King''s next ordinary message, with the digest from the journal first' {
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase '1. **On the King''s next ordinary message**, exactly as regency ends'
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' `
            -Phrase 'what merged, what is waiting on him, what failed, what is still running.'
    }

    It 'records in its design note that it supersedes the September merge default' {
        $note = Get-DocText $script:NwNote
        Assert-Phrase -Text $note -Where 'the night''s watch design note' `
            -Phrase ('**This supersedes the September decision that merging while away is an option ' +
                     'defaulting to on everywhere, passed at invocation.**')
        Assert-Phrase -Text $script:Nw -Where 'the nights-watch skill' -Phrase '`docs\2026-10-21-nights-watch.md`'
    }
}

# The pins every user is moved to, and the weekly refresh that moves them. The statute skill owns the
# contract and the procedure; the update skill carries a one-line pointer and the one refusal a user
# meets. bin\Dependencies.psm1 and its tests own the behaviour - these pin the rules as written.
Describe 'the dependency pins are a contract with one owner' {
    BeforeAll {
        $script:StatutePins = Get-DocText $script:GuidelinesMd
        $script:UpdatePins  = Get-DocText (Join-Path $script:Root '.claude\skills\update\SKILL.md')
    }

    It 'says a pin is what every user ends up on, and is never moved past' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**a pin is what every user ends up on, and is never moved past.**'
    }

    It 'makes moving a pin a weekly maintainer job that ships only in a release' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**Moving a pin is a maintainer''s job, done weekly, and it ships only in a release.**'
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase 'Run `bin\Update-DependencyPins.ps1 -Record`.'
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**a run without `-Record` is a look and does not reset the clock**'
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**Recording the run also closes every open backlog item filed for the check**'
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase 'Ship only what passes, in that week''s release.'
    }

    It 'keeps a breaking move pinned as its own task' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**A breaking move stays pinned and becomes its own task**'
    }

    # The rule is pinned here; that the report really exercises a bump in scratch before calling it
    # non-breaking is tested through bin\Dependencies.psm1 in Dependencies.Tests.ps1.
    It 'decides a breaking move by how the new version behaves, never by its number alone' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase ('**Whether a move breaks is decided by how the new version behaves, never by its ' +
                     'number alone**')
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase ('installed into a scratch directory, called the way `bin\` calls it and read for ' +
                     'the fields `bin\` reads, and a call that answers in a shape `bin\` cannot read ' +
                     'makes the move breaking.')
    }

    It 'keeps a move the behaviour check could not settle pinned' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase 'For each move whose `breaking` is false, bump the pin'
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase '**A move whose `breaking` is blank was not settled and stays pinned**'
    }

    # That those three come back unchecked is tested through the code in Dependencies.Tests.ps1;
    # this pins the procedure's word that a maintainer checks them by hand.
    It 'says the review gate, herdr and lavish-axi always need the check by hand' {
        Assert-Phrase -Text $script:StatutePins -Where 'the statute skill' `
            -Phrase ('the review gate, herdr and lavish-axi always come back blank, because `bin\` ' +
                     'reads answers of theirs no scratch copy produces: those three always need the ' +
                     'check by hand')
    }

    It 'points the update skill at the owner rather than restating it' {
        Assert-Phrase -Text $script:UpdatePins -Where 'the update skill' `
            -Phrase 'the `statute` skill''s Dependency pins section owns that contract'
        Assert-Phrase -Text $script:UpdatePins -Where 'the update skill' `
            -Phrase 'herdr is never replaced while its server is running'
        Assert-Phrase -Text $script:UpdatePins -Where 'the update skill' `
            -Phrase 'the review gate never while one of its runs is in progress'
    }
}

# The weekly dependency check is due-based, and the Hand asks rather than acts. The digest's half is
# tested through the code in SessionStart.Tests.ps1; these pin the rule the Hand reads.
Describe 'a due dependency check is asked about, never run or filed unasked' {
    BeforeAll { $script:DepStart = Get-HandSection 'Session start' }

    It 'names the digest line and the one-line question with its two answers' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase ('**A `DEPENDENCY_CHECK_DUE:` line means the weekly dependency check is due: ask ' +
                     'the King in one line, run it now or file it.**')
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase '**Now** runs it under `statute`''s dependency-pins procedure'
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase ('**file it** adds the one backlog item the line names, with ' +
                     '`--kind dependency-check`, so it waits in the queue.')
    }

    It 'counts a filed item only while it is still waiting' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase 'The digest prints nothing while an item of that kind is open and still waiting'
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase '**an item whose postponement date has passed no longer counts**'
    }

    It 'forbids running or filing it without his answer' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase '**Never run the check or file the item without his answer.**'
    }

    It 'keeps it a line in chat, and says why that is not a rendered decision' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase 'It is a line in chat rather than a rendered page'
    }

    It 'does not ask again about a filed check, and waits while the King is away' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase 'so a filed check is not asked about again'
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase ('While `regency` or night''s watch is in force, the question waits for his return ' +
                     'like any other.')
    }

    # The marker's behaviour is tested through the digest in SessionStart.Tests.ps1; these pin the
    # rule and the one command a maintainer is told to run.
    It 'asks only an installation carrying the maintainer marker, and statute says how to set it' {
        Assert-Phrase -Text $script:DepStart -Where 'CLAUDE.md Session start' `
            -Phrase ('Only an installation carrying the maintainer marker is ever asked; `statute`''s ' +
                     'Dependency pins section owns the marker.')
        $statute = Get-DocText $script:GuidelinesMd
        Assert-Phrase -Text $statute -Where 'the statute skill' `
            -Phrase '**Only an installation carrying the maintainer marker is asked about it**'
        Assert-Phrase -Text $statute -Where 'the statute skill' `
            -Phrase 'Nothing infers the marker from remotes or push rights.'
        Assert-Phrase -Text $statute -Where 'the statute skill' `
            -Phrase 'New-Item -ItemType File -Force "$env:KINGSHAND_HOME\config\maintainer"'
    }
}

# The notice itself - which tag, the once-a-day cache, silence off the release branch - is tested
# through bin\Update.psm1 and the digest. These pin what the Hand does with the two lines.
Describe 'a newer release is mentioned once and never acted on' {
    BeforeAll { $script:RelStart = Get-HandSection 'Session start' }

    It 'names the line in the digest''s list' {
        Assert-Phrase -Text $script:RelStart -Where 'CLAUDE.md Session start' `
            -Phrase 'an `UPDATE_AVAILABLE:` line when a newer release exists'
    }

    It 'says it once in the orientation line, points at /update, never runs it and never nags' {
        Assert-Phrase -Text $script:RelStart -Where 'CLAUDE.md Session start' `
            -Phrase ('**An `UPDATE_AVAILABLE:` line means a newer release exists: say so once, in the ' +
                     'orientation line, and point at `/update` - never run it, and never raise it ' +
                     'again that session.**')
    }

    It 'leaves a check that could not be made unmentioned unless asked' {
        Assert-Phrase -Text $script:RelStart -Where 'CLAUDE.md Session start' `
            -Phrase ('An `UPDATE_CHECK:` line means the check could not be made: it names no version, ' +
                     'so mention it only if he asks.')
    }
}

# kh-context-cuts: three cuts to what the Hand's own session re-reads on every call. Each rule below
# governs something executable as well, and that half is tested through the code in
# Dispatch-Worker.Tests.ps1, Watch.Tests.ps1, SessionStart.Tests.ps1 and Memory.Tests.ps1; these pin
# only that the prose stating the rule cannot quietly go.
Describe 'the Hand pays for less of its own context' {
    BeforeAll {
        $script:CutsHand     = Get-HandSection 'Session start'
        $script:CutsRecovery = Get-HandSection 'Recovery'
        $script:CutsMuster   = Get-DocText $script:MusterMd
        $script:CutsRegency  = Get-DocText (Join-Path $script:Root '.claude\skills\regency\SKILL.md')
        $script:CutsWatch    = Get-DocText (Join-Path $script:Root '.claude\skills\nights-watch\SKILL.md')
        $script:CutsFief     = Get-DocText (Join-Path $script:Root '.claude\skills\fief\SKILL.md')
    }

    It 'CLAUDE.md says the digest is built to arrive whole, and what to do with a file it only names' {
        Assert-Phrase -Text $script:CutsHand -Where 'CLAUDE.md Session start' `
            -Phrase ('**The digest is built to arrive whole, under the harness''s 10,000-character ' +
                     'inline limit**')
        Assert-Phrase -Text $script:CutsHand -Where 'CLAUDE.md Session start' `
            -Phrase ('**A memory file the digest only names, with `NOT PRINTED`, you read in full ' +
                     'before acting on anything it might govern.**')
        Assert-Phrase -Text $script:CutsHand -Where 'CLAUDE.md Session start' `
            -Phrase ('A digest that is still over the limit says so on its first line, and then you ' +
                     'read the saved file in full before anything else.')
    }

    It 'muster Step 2 sends the rules file''s line to the dispatch file, not the brief' {
        Assert-Phrase -Text $script:CutsMuster -Where 'muster Step 2' `
            -Phrase 'Dispatch attaches it by itself and names the copy in the dispatch file Step 4 describes'
    }

    It 'a steered worker is watched again with the Step 4 watch' {
        Assert-Phrase -Text $script:CutsMuster -Where 'muster Step 7' `
            -Phrase '**A steered worker is a working worker again, so arm a fresh Step 4 watch on it before going quiet**'
    }

    It 'regency and night''s watch arm the verbs, never a wait written out by hand' {
        Assert-Phrase -Text $script:CutsRegency -Where 'the regency skill' `
            -Phrase ('Arm a watch for every live worker with `bin\Watch.ps1`, exactly as `muster` ' +
                     'Step 4 describes - one background job per worker, never a wait written out by hand.')
        Assert-Phrase -Text $script:CutsWatch -Where 'the nights-watch skill' `
            -Phrase 'watch its gate with `bin\Watch.ps1 gate <id>` rather than a worker watch'
        Assert-Phrase -Text $script:CutsRecovery -Where 'CLAUDE.md recovery' `
            -Phrase 'arm a fresh watch - `bin\Watch.ps1` as one background job'
    }

    It 'fief says the checkout warnings go beside the brief' {
        Assert-Phrase -Text $script:CutsFief -Where 'the fief skill' `
            -Phrase 'it writes the checkout warnings into the dispatch file beside the brief'
    }
}

# File deletion under data\ has one owner, kept apart from the memory pass: chronicle runs
# semi-unattended before a context reset, and data\ is gitignored, so a deleted file has no
# recovery. The behaviour is tested through the module in tests\DataTidy.Tests.ps1; these pin
# the two sentences that say who owns it.
Describe 'deleting files under data has one owner, and it is not chronicle' {
    It 'lists the tidy module in the Tooling table, dry run by default' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\DataTidy.psm1` | the data tidy, run only when the Hand runs it: a dry ' +
                     'run by default, and with `-Apply` it deletes only a staged copy of closed work ' +
                     'whose original is still on disk unchanged')
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase 'every other file it suspects is reported for the King to decide, never deleted'
    }

    It 'chronicle says it never deletes a file and names the owner' {
        Assert-Phrase -Text (Get-DocText $script:ChronicleMd) -Where 'the chronicle skill' `
            -Phrase ('**This pass never deletes a file under `data\`.** Deleting files is ' +
                     '`bin\DataTidy.psm1`''s, run only when the Hand runs it')
    }
}

# review-only: the posture that lands nothing, and the criteria seed annex offers at import. The
# posture is enforced in code by Projects.psm1 and NightsWatch.psm1, whose own tests force it; these
# pin the prose a reader obeys, and keep every list of the modes in step with the one the code takes.
Describe 'review-only lands nothing, and annex offers a criteria seed' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'bin\Projects.psm1')
        $script:Modes = Get-ProjectModes

        function Get-ImportStep {
            param([Parameter(Mandatory)][string]$Heading)
            $parts = (Get-Content -Path $script:ImportMd -Raw) -split '(?m)^## '
            $hit   = @($parts | Where-Object { $_.StartsWith($Heading) })
            if ($hit.Count -ne 1) { throw "Expected exactly one '## $Heading' section, found $($hit.Count)." }
            ConvertTo-NormalisedText $hit[0]
        }
    }

    It 'annex describes every mode the registry accepts, and counts them right' {
        $step  = Get-ImportStep 'Step 2 - Propose the posture'
        $words = @{ 4 = 'four'; 5 = 'five'; 6 = 'six'; 7 = 'seven' }
        Assert-Phrase -Text $step -Where 'annex Step 2' -Phrase "The $($words[$script:Modes.Count]) modes:"
        foreach ($m in $script:Modes) {
            Assert-Phrase -Text $step -Where 'annex Step 2' -Phrase "- ``$m`` - "
        }
    }

    It 'muster routes every mode the registry accepts at Step 7' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        foreach ($m in $script:Modes) {
            Assert-Phrase -Text $step -Where 'the Step 7 routing table' -Phrase "| ``$m`` |"
        }
    }

    It 'annex states what review-only is' {
        Assert-Phrase -Text (Get-ImportStep 'Step 2 - Propose the posture') -Where 'annex Step 2' `
            -Phrase ('- `review-only` - **review and report, land nothing.** The worker reviews in its ' +
                     'isolated copy and writes what it found; nothing is committed to a branch that ' +
                     'lands, nothing is pushed, and no pull request, comment or work item is raised.')
        Assert-Phrase -Text (Get-ImportStep 'Step 2 - Propose the posture') -Where 'annex Step 2' `
            -Phrase 'It is never proposed by default'
    }

    It 'the review-only Done-means block forbids every way out' {
        $fences = @(Get-CodeFence $script:MusterMd | Where-Object { $_.Contains('Review what this brief asks you to review') })
        $fences.Count | Should -Be 1
        $block = ConvertTo-NormalisedText $fences[0]
        $block.Contains('do not commit, do not push, do not open a pull request, do not comment anywhere, ' +
                        'and do not create or update a work item') |
            Should -BeTrue -Because 'the review-only block carries the whole prohibition'
        $block.Contains('Leave the worktree as you found it.') |
            Should -BeTrue -Because 'a copy left holding a change is kept at cleanup'
        Assert-Phrase -Text (Get-DocText $script:MusterMd) -Where 'the muster skill' `
            -Phrase ('nor any of the `review-only` variant''s prohibitions - no commit, no push, no pull ' +
                     'request, no comment, no work item')
    }

    It 'Step 7 says what a review-only delivery is and where it ends' {
        $step = Get-MusterStep 'Step 7 - Gate two'
        Assert-Phrase -Text $step -Where 'muster Step 7' `
            -Phrase '**`review-only` work is delivered when its report is read, and that is the whole of it.**'
        Assert-Phrase -Text $step -Where 'muster Step 7' `
            -Phrase '| `review-only` | **nothing lands** - skip Step 8 and Step 8a'
        Assert-Phrase -Text $step -Where 'muster Step 7' `
            -Phrase 'a review-only copy holding a change is a worker that broke its brief - read it, never force past it'
    }

    It 'a fief session on a review-only project commits, pushes and raises nothing' {
        $fief = Get-DocText (Join-Path $script:Root '.claude\skills\fief\SKILL.md')
        Assert-Phrase -Text $fief -Where 'fief Delivery' `
            -Phrase '**A project registered `review-only` gets no commit, no push and no pull request.**'
        Assert-Phrase -Text $fief -Where 'fief Delivery' `
            -Phrase ('On any of those three words, say in one line that the project is registered ' +
                     'review-only, and do nothing - prompt the worker for nothing.')
        Assert-Phrase -Text $fief -Where 'fief enforcement list' -Phrase '**The review-only refusal** is obeyed by the Hand'
    }

    It 'CLAUDE.md rule 2 says review-only lands nothing' {
        Assert-Phrase -Text (Get-DocText $script:HandMd) -Where 'CLAUDE.md rule 2' `
            -Phrase '`review-only` lands nothing at all - its delivery is the worker''s report.'
    }

    It 'annex offers the seed, and only where there is something to seed from' {
        $step = Get-ImportStep 'Step 4d - Offer to seed the standing criteria'
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase ('**So at import, offer to draft `data\done-<name>.md` from the convention files ' +
                     'the repository tracks.**')
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase ('**No files back, or `data\done-<name>.md` already exists - say nothing and offer ' +
                     'nothing.**')
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase '**A throw is a reason to report, not an empty list.**'
    }

    It 'the seed quotes the files and the King approves it line by line' {
        $step = Get-ImportStep 'Step 4d - Offer to seed the standing criteria'
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase '**On a yes, the draft is a list of quotes, never a set of derived rules.**'
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase ('**render the draft with one item per proposed line, so the King approves or ' +
                     'drops each one on its own**')
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase 'Write only the lines he approved, through the one call that refuses to replace an existing file'
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase 'never open the source to judge whether a convention holds'
        Assert-Phrase -Text $step -Where 'annex Step 4d' `
            -Phrase '**A seed is a starting point, not a finished file.**'
    }

    It 'the seed is listed and written through the module, never by hand' {
        $fences = @(Get-CodeFence $script:ImportMd)
        @($fences | Where-Object { $_.Contains('Find-ProjectConventionFiles -Path $path') }).Count |
            Should -Be 1
        @($fences | Where-Object { $_.Contains('New-ProjectCriteriaSeed -Name "<name>"') }).Count |
            Should -Be 1
    }
}

# The README's Tests badge once carried the suite's exact count. Every branch that added a test
# edited that one line, so any two parallel branches conflicted on it and the merged number was
# neither side's. The badge names the framework instead, which no ordinary branch changes.
Describe 'the README Tests badge carries no test count' {
    It 'has no digit in the badge text' {
        $line = Get-Content -Path (Join-Path $script:Root 'README.md') |
            Where-Object { $_.StartsWith('[![Tests]') } | Select-Object -First 1
        $line | Should -Not -BeNullOrEmpty -Because 'the README badge row carries a Tests badge'
        $prefix = 'img.shields.io/badge/'
        $start = $line.IndexOf($prefix)
        $start | Should -BeGreaterOrEqual 0 -Because 'the Tests badge is a shields.io static badge'
        $start += $prefix.Length
        $end = $line.IndexOf(')', $start)
        $end | Should -BeGreaterThan $start -Because 'the badge path closes its link'
        $path = $line.Substring($start, $end - $start)
        $colour = $path.LastIndexOf('-')
        $colour | Should -BeGreaterThan 0 -Because 'the badge path ends in -<colour>'
        $text = [uri]::UnescapeDataString($path.Substring(0, $colour))
        @($text.ToCharArray() | Where-Object { [char]::IsDigit($_) }) |
            Should -BeNullOrEmpty -Because "a count in '$text' is the line every branch collides on"
    }
}

# The README badge and the banner said Windows for a release after macOS and Linux shipped, and the
# public site mirrors the banner, so the stale word reached strangers twice over.
Describe 'the README badge and the banner name all three platforms' {
    It 'the Platform badge names Windows, macOS and Linux' {
        $line = Get-Content -Path (Join-Path $script:Root 'README.md') |
            Where-Object { $_.StartsWith('[![Platform]') } | Select-Object -First 1
        $line | Should -Not -BeNullOrEmpty -Because 'the README badge row carries a Platform badge'
        $text = [uri]::UnescapeDataString($line)
        foreach ($os in 'Windows', 'macOS', 'Linux') {
            $text.Contains($os) | Should -BeTrue -Because "the Platform badge must name $os"
        }
    }

    It 'the banner names Windows, macOS and Linux' {
        $svg = Get-Content -Path (Join-Path $script:Root 'assets\banner.svg') -Raw
        $svg.Contains('Windows, macOS, Linux - PowerShell 7') |
            Should -BeTrue -Because 'the banner states the platforms kingshand runs on'
    }
}


# ---------------------------------------------------------------------------------------------
# writ: after a pull request, offer to move its work item to in-review and link the pull request.
#
# Every rule here guards a write to the work item tracker that cannot be taken back, and each was
# settled before kingshand took it on. bin\WorkItemLink.psm1 enforces the executable half and
# tests\WorkItemLink.Tests.ps1 tests it through the module; these pin the prose that tells the Hand
# when to ask and what never to do.
# ---------------------------------------------------------------------------------------------
Describe 'writ offers once, writes nothing without a yes, and never comments' {
    BeforeAll {
        $script:WritMd   = Join-Path $script:Root '.claude\skills\writ\SKILL.md'
        $script:WritText = Get-DocText $script:WritMd
    }

    It 'has frontmatter that parses, with the situation in the description' {
        $fm = Get-Frontmatter $script:WritMd
        $fm['name']    | Should -Be 'writ' -Because 'the frontmatter name must match the skill directory'
        $fm['version'] | Should -Be '1.0.0'
        $fm['description'].Contains('once a pull request for work that came in as a work item is confirmed on the remote') |
            Should -BeTrue -Because 'a reference skill is reached by recognising its situation, not by name'
    }

    It 'is named inline as a reference procedure with its own load trigger' {
        Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'the CLAUDE.md Skills section' `
            -Phrase ('`writ` - load at `muster`''s close-out once a pull request for work that came ' +
                     'in as a work item is confirmed on the remote')
        Assert-Phrase -Text (Get-HandSection 'Skills') -Where 'the CLAUDE.md Skills section' `
            -Phrase 'It offers, and writes nothing without his yes.'
    }

    It 'is hooked into muster''s close-out after the pull request is confirmed' {
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase '**Where this work came in as a work item, load `writ` now and make its offer**'
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase 'Teardown at Step 8b does not wait on the answer.'
    }

    It 'is hooked into fief''s pull request step, once per ticket item on the branch' {
        $fiefMd = Join-Path $script:Root '.claude\skills\fief\SKILL.md'
        $fief   = Get-DocText $fiefMd
        Assert-Phrase -Text $fief -Where 'fief''s Delivery' `
            -Phrase ('**Once it is confirmed on the remote, load `writ` and make its offer once per ' +
                     'item on the branch that passes writ''s test** - kind `ticket`, id all digits')
        # The normaliser drops citations, so the one naming writ's rule is read from the raw text.
        Assert-Phrase -Text ((Get-Content -Path $fiefMd -Raw) -replace '\s+', ' ') -Where 'fief''s Delivery' `
            -Phrase 'passes writ''s test** [rule:writ/offer-after-pr] - kind `ticket`'
        Assert-Phrase -Text $fief -Where 'fief''s Delivery' `
            -Phrase '**One question can list every such item, and each still needs his own yes.**'
        Assert-Phrase -Text $fief -Where 'fief''s Delivery' `
            -Phrase 'A branch whose items are all `adhoc` gets no offer at all.'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**A `fief` session''s pull request is the same moment**'
    }

    It 'says the config file carries an optional review block that writ owns' {
        Assert-Phrase -Text (Get-MusterStep 'Step 1 ') -Where 'muster Step 1' `
            -Phrase 'The file holds these two keys, and one optional `review` block that only `writ` reads and owns:'
    }

    It 'fires only for work that came in as a work item, and never guesses the id' {
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '`kind` is `ticket` and `ticket` is a work item number, digits and nothing else.'
        Assert-Phrase -Text $script:WritText -Where 'writ' -Phrase '**Work that came in as `adhoc` gets no offer**'
        Assert-Phrase -Text $script:WritText -Where 'writ' -Phrase '**Never take the id from a branch name or a slug.**'
        Assert-Phrase -Text $script:WritText -Where 'writ' -Phrase '**The Hand loads it; a worker never does**'
    }

    It 'asks one question on every posture, and a no changes nothing' {
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**One question, with the item id and the pull request in it**'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**A no is a complete answer and changes nothing**'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**It is asked on every posture, `+yolo` included.**'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**While regency or night''s watch is in force it waits for his return**'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**Where either fails, say so in one line - what is missing - and make no offer.**'
    }

    It 'finds a GUID without asking, and the grant reaches nothing adjacent' {
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**Find the repository''s GUID - without asking.**'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase 'it is not a write to a work item, a state move or a comment.'
        Assert-Phrase -Text $script:WritText -Where 'writ' `
            -Phrase '**With none, say so - not as a question.**'
    }

    It 'keeps every settled never' {
        foreach ($phrase in @(
            '**Never proceed for a type the configuration does not name.**'
            '**Never add a comment.** Results are reported in chat only.'
            '**Never move a state backward or re-apply one.**'
            '**Never link more than one pull request silently.**'
            '**Never guess the work item id from a branch name.** Ask.'
            '**Never report success without the re-read confirming both the link and the state.**'
            '**Never hand-construct the request body or the cache write.**'
            '**This re-read is what verified means, and nothing before it is.**'
            '**More than one found is listed and put to him**'
            '**every write goes through that module.**'
        )) {
            Assert-Phrase -Text $script:WritText -Where 'writ' -Phrase $phrase
        }
    }

    It 'gives the module its own row in the tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\WorkItemLink.psm1` | every call that reaches the work item tracker for `writ`'
    }
}

Describe 'every brief waits on a background process through the one script' {
    # A helper missed a server's ready line and sat about 45 minutes on it; another start died of a
    # heap out-of-memory and nothing noticed. The rule is muster's, the template carries it into
    # every brief, and dispatch hands over the copy it names.
    BeforeAll {
        $script:Step2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief per unit of work' `
                                         -ToHeading 'Step 3'
    }

    It 'muster states the rule in Step 2' {
        Assert-Phrase -Text $script:Step2 -Where 'muster Step 2' `
            -Phrase '**`Background processes` is a fixed section of every brief, written as the template has it.**'
        Assert-Phrase -Text $script:Step2 -Where 'muster Step 2' `
            -Phrase ('Any server or long process a worker starts in the background is waited on through ' +
                     '`bin\Wait-BackgroundProcess.ps1` and nothing else, and a `failed`, `timed-out` or ' +
                     '`unreadable` result is reported with its evidence rather than retried silently.')
    }

    It 'muster puts the heap setting in the project''s rules file, not the brief' {
        Assert-Phrase -Text $script:Step2 -Where 'muster Step 2' `
            -Phrase ('**a project whose serve needs a larger heap says how to start it in its own ' +
                     '`data\rules-<project>.md`**')
    }

    It 'the brief template carries the section, before Standing criteria' {
        Assert-Phrase -Text $script:Step2 -Where 'the muster brief template' `
            -Phrase ('## Background processes Any server or other long-running process you start in ' +
                     'the background')
        Assert-Phrase -Text $script:Step2 -Where 'the muster brief template' `
            -Phrase '`<the resolved KINGSHAND_HOME>\data\<id>\read-first\Wait-BackgroundProcess.ps1`'
        Assert-Phrase -Text $script:Step2 -Where 'the muster brief template' `
            -Phrase ('Report anything but `ready` in `report.md` with the line it printed; never ' +
                     'restart the process and wait again without saying so there.')
        Assert-Phrase -Text $script:Step2 -Where 'the muster brief template' `
            -Phrase 'where a serve needs a larger heap, this project''s rules file says how to start it.'
        $script:Step2.IndexOf('## Background processes') |
            Should -BeLessThan $script:Step2.IndexOf('## Standing criteria <the lines of')
        $script:Step2.IndexOf('## Background processes') |
            Should -BeGreaterThan $script:Step2.IndexOf('## Unchanged - <behaviour')
    }

    It 'muster says every dispatch names the wait in the dispatch file' {
        Assert-Phrase -Text (Get-MusterStep 'Step 4') -Where 'muster Step 4' `
            -Phrase ('Every dispatch writes the file, because the wait is named on every one.')
    }

    It 'gives the script its own row in the tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\Wait-BackgroundProcess.ps1` | a worker''s one wait on a server or long ' +
                     'process it started in the background')
    }
}

Describe 'every brief sizes its checks to its change, decided from the diff' {
    # Two-line fixes waited hours behind a full build, the full tests and a browser run. The rule is
    # muster's, the template carries it into every brief, dispatch hands over the classifier and the
    # project's checks file, and the classifier's own behaviour is tested in Get-ChangeTier.Tests.ps1.
    BeforeAll {
        $script:Step2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief per unit of work' `
                                         -ToHeading 'Step 3'
    }

    It 'muster states the rule in Step 2' {
        foreach ($phrase in @(
            '**`Sizing your checks` is a fixed section of every brief, written as the template has it.**',
            '**the size is read off the diff by `bin\Get-ChangeTier.ps1`, never judged by the worker**',
            'and the highest any file reaches wins. An empty or unreadable diff is reported as that, never as `style`, and runs everything.',
            '**its typecheck runs at every tier**, `logic` adds the tests for the area touched, and `shared` names the full build and the full tests.',
            '**A project with no checks file runs everything its rules already ask for at every tier**',
            'A `## Browser checks` section is never skipped, whatever the tier.',
            'The worker may run more than its tier asks and never less, and `report.md` says the tier, the files that decided it, what ran and what was skipped and why.',
            'so pass `-ReadPath` for neither.',
            'The review gate''s own steps are not sized by this.'
        )) {
            Assert-Phrase -Text $script:Step2 -Where 'muster Step 2' -Phrase $phrase
        }
    }

    It 'the brief template carries the section, after Background processes and before Standing criteria' {
        foreach ($phrase in @(
            '## Sizing your checks Your checks are sized to your change, and the size is read off the diff, never judged.',
            '`<the resolved KINGSHAND_HOME>\data\<id>\read-first\Get-ChangeTier.ps1` exactly as the dispatch file beside this brief writes it',
            'Run every command its answer lists under `run`, typecheck first; where it says `runEverything`, run every check this brief and the project''s rules ask for.',
            'You may run more than it lists, never fewer, and a `## Browser checks` section below is never skipped.',
            'In `report.md`, under `## Change size`, write the tier, the files that decided it, each check run with its result, and each check skipped with the reason it gave.'
        )) {
            Assert-Phrase -Text $script:Step2 -Where 'the muster brief template' -Phrase $phrase
        }
        $script:Step2.IndexOf('## Sizing your checks Your checks') |
            Should -BeGreaterThan $script:Step2.IndexOf('## Background processes Any server')
        $script:Step2.IndexOf('## Sizing your checks Your checks') |
            Should -BeLessThan $script:Step2.IndexOf('## Standing criteria <the lines of')
    }

    It 'muster says dispatch names the classifier and its command line in the dispatch file' {
        Assert-Phrase -Text (Get-MusterStep 'Step 4') -Where 'muster Step 4' `
            -Phrase 'and the copy of the change classifier with the command line that runs it.'
    }

    It 'gives the classifier its own row in the tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\Get-ChangeTier.ps1` | sorts a worker''s change into style, logic or shared ' +
                     'from the paths its diff touches')
    }

    It 'lists the checks file among what the Hand owns' {
        Assert-Phrase -Text (Get-HandSection 'What you own') -Where 'the CLAUDE.md What you own list' `
            -Phrase ('- `data\checks-<project>.psd1` - the checks each tier of change runs for one ' +
                     'project, read by the change classifier rather than by a worker. Absent means ' +
                     'every tier runs everything.')
    }
}

Describe 'a change is reviewed cold before it leaves the machine' {
    # Pieces kept coming back from human reviewers that neither the helper's own review nor the gate
    # raised. The rule is muster's, the brief template carries the helper's side into every brief
    # that commits a change, the reviewer's brief and its checklist are one block in Step 4, and the
    # mechanics are tested through bin\ColdReview.psm1 and bin\Wait-ColdReview.ps1 in
    # ColdReview.Tests.ps1.
    BeforeAll {
        $script:CrStep2 = Get-MusterRegion -FromHeading 'Step 2 - Write a brief per unit of work' `
                                           -ToHeading 'Step 3'
        $script:CrStep4 = Get-MusterRegion -FromHeading 'Step 4 - Dispatch' -ToHeading 'Step 5'
        $script:CrStep6 = Get-MusterRegion -FromHeading 'Step 6 - Completion' -ToHeading 'Step 7'
    }

    It 'muster states the rule in Step 2' {
        foreach ($phrase in @(
            '**`Cold review` is a fixed section of every brief whose Done-means block commits a change**',
            'and never of a `review-only` brief or a read-only investigation.',
            '**A second helper reviews the change cold before it leaves this machine: from what was asked and the diff alone, never from the implementing helper''s report, notes or reasoning**',
            'Cold is enforced by what is staged rather than asked for:',
            'the implementing helper''s directory is never copied from or granted.',
            'The reviewer works the checklist in its brief template under Step 4''s cold review, which is the one place it is written.',
            '**Trivial changes skip it, and the skip is decided off the diff, never by a helper**',
            'a `style` or `logic` change under the project''s `ReviewSkipLines` - a key of `data\checks-<project>.psd1`, 20 changed lines where the file names none - skips',
            '`shared`, unreadable or uncountable is reviewed.',
            '**The review runs in parallel and ends in a hard wait**',
            'it waits through `bin\Wait-ColdReview.ps1`, which ends only on the result, the recorded skip, or its time limit.',
            'It then fixes each blocking finding or says in `report.md` why not.',
            '**The reviewer never starts a dev server**: its brief names the one already running for that repository to reuse, and with none it does no browser check and says so.',
            'The same review runs on a teammate''s pull request and delivers only its findings.'
        )) {
            Assert-Phrase -Text $script:CrStep2 -Where 'muster Step 2' -Phrase $phrase
        }
    }

    It 'the brief template carries the helper''s side, after Sizing your checks and before Browser checks' {
        foreach ($phrase in @(
            '## Cold review <- delete this whole section on a review-only brief or a read-only investigation',
            'nothing leaves this machine before its result is in.',
            'Once your change is committed, run the request line under `## Cold review` in the dispatch file beside this brief',
            'Before you run the review gate, push, open a pull request or stop on the branch, run the wait line as one background command',
            'fix each finding marked `Blocks: yes` or say in `report.md` why not, and carry on without asking for a second review;',
            'Anything else - `timed-out`, `unreadable`, `not-armed` - is not a result: do not run the gate, push or open a pull request;'
        )) {
            Assert-Phrase -Text $script:CrStep2 -Where 'the muster brief template' -Phrase $phrase
        }
        $at = $script:CrStep2.IndexOf('## Cold review <- delete')
        $at | Should -BeGreaterThan $script:CrStep2.IndexOf('## Sizing your checks Your checks')
        $at | Should -BeLessThan $script:CrStep2.IndexOf('## Browser checks <- delete')
    }

    It 'muster Step 4 owns the doing: the watch, the one call, the hand-back and the teammate form' {
        foreach ($phrase in @(
            '**For a brief carrying `## Cold review`, arm `& $env:KINGSHAND_HOME\bin\Watch.ps1 review <id>` beside its first watch.**',
            '$c = Start-ColdReview -Worker "<id>" -RepoPath "<repo>" -Base "<the base recorded for <id>>"',
            'Complete-ColdReview -Worker "<id>" -Project "<project>"',
            '**Never write the helper''s result yourself**',
            '**The same review runs on a teammate''s pull request**, and it delivers only its findings.',
            'It never skips - the King asked for it by name.',
            'Nothing is pushed, posted or commented: putting any of it on the pull request is a separate action hard rule 2 gates.',
            '**The reviewer''s brief is composed from the block below and nothing else, and the checklist in it is written here and nowhere else.**',
            'A brief carrying `## Cold review` adds its `review` watch beside that one'
        )) {
            Assert-Phrase -Text $script:CrStep4 -Where 'muster Step 4' -Phrase $phrase
        }
    }

    # Four reviewers once sat idle for hours after their helpers merged, holding dispatch slots,
    # because cleaning them up was a separate step the Hand had to remember. tests\Teardown.Tests.ps1
    # proves the cleanup; these pin that muster sends the reader to it rather than to a hand step.
    It 'the reviewer is cleaned up at hand-back, its helper''s cleanup is the backstop, and both report it' {
        foreach ($phrase in @(
            'Then clean the reviewer up as Step 8b cleans up `review-only` work, with `Remove-WorkerCopy` on `<id>-review`, so it does not hold a dispatch slot while its helper gates.',
            '**Its helper''s cleanup is the backstop:**',
            'the helper''s own cleanup at Step 8b, or close-out at Step 8a, cleans up a reviewer still there, and `bin\Teardown.psm1`''s header owns when the reviewer is left alone instead.',
            'then clean it up as Step 8b cleans up `review-only` work - it has no helper to go with.'
        )) {
            Assert-Phrase -Text $script:CrStep4 -Where 'muster Step 4' -Phrase $phrase
        }
        Assert-Phrase -Text (Get-MusterStep 'Step 8a') -Where 'muster Step 8a' `
            -Phrase ('`$c.reviewer` says what happened to the worker''s cold reviewer; where it is ' +
                     '`left` or `kept`, report its `.detail` with the rest of close-out.')
        Assert-Phrase -Text (Get-MusterStep 'Step 8b') -Where 'muster Step 8b' `
            -Phrase '$t.reviewer.status'
    }

    It 'the checklist is written once, in the reviewer''s brief block' {
        foreach ($phrase in @(
            '1. **It does what was asked and nothing it was not.**',
            '2. **Reuse.** Where the change adds a service, component, helper or utility, look for one the repository already has that does the job, and name it.',
            '3. **The project''s own rules and contributor guidance**',
            '4. **The coding standards the project states**',
            '5. **Simplicity.** The least complex change that does the job',
            '6. **A browser check where something renders and the request has browser checks**',
            '7. **Re-check every blocking finding independently before you raise it.**',
            'Its first line is `verdict: clear` when you raise nothing, or `verdict: findings` when you raise anything.',
            '- Where: <file and line> - What: <what is wrong> - Why it matters: <the consequence> - Blocks: yes | no',
            'Do not build, run tests or start a server'
        )) {
            Assert-Phrase -Text $script:CrStep4 -Where 'the reviewer''s brief in muster Step 4' -Phrase $phrase
        }
        $muster = Get-DocText $script:MusterMd
        ([regex]::Matches($muster, [regex]::Escape('**Re-check every blocking finding independently'))).Count |
            Should -Be 1 -Because 'the checklist is written in one place'
    }

    It 'muster''s close-out offers a twice-raised finding as a criterion' {
        foreach ($phrase in @(
            '**A cold review finding is learned from too, and offered rather than written.**',
            'When a finding of the same kind is raised by cold reviews on two separate tasks for one project, it is a candidate criterion for `data\done-<project>.md`:',
            'offer it to the King with both findings quoted',
            'and write it only on his yes.'
        )) {
            Assert-Phrase -Text $script:CrStep6 -Where 'muster Step 6' -Phrase $phrase
        }
    }

    It 'CLAUDE.md lists the two scripts, the files, and the fifth watch' {
        $tooling = Get-HandSection 'Tooling'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\ColdReview.psm1` | the Hand''s side of the cold review:'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase '| `bin\Wait-ColdReview.ps1` | a helper''s side of the cold review:'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase 'the Hand''s five watches as short verbs'
        Assert-Phrase -Text $tooling -Where 'the CLAUDE.md tooling table' `
            -Phrase ('and `steer`, which sends a worker its text and then runs the worker watch only ' +
                     'where the text was taken')
        Assert-Phrase -Text (Get-HandSection 'What you own') -Where 'the CLAUDE.md What you own list' `
            -Phrase '- `data\<id>\review-request.md` and `data\<id>\review-result.md` - a helper''s request for its cold review and the result handed back'
    }
}

Describe 'the Hand''s short verbs are named where each sequence is spelled out' {
    It 'lists the module in the Tooling table' {
        Assert-Phrase -Text (Get-HandSection 'Tooling') -Where 'the CLAUDE.md tooling table' `
            -Phrase ('| `bin\HandVerbs.psm1` | one call each for five runs of calls the skills spell out - ' +
                     'dispatch and record, start a cold review and record the reviewer, steer and ' +
                     'confirm, register a decision answered in the King''s stead, close out read-only ' +
                     'work - each stopping at the first step that fails and saying which steps ran |')
    }

    It 'muster names each verb at the step it runs, with what it refuses' {
        $s4 = Get-MusterStep 'Step 4'
        Assert-Phrase -Text $s4 -Where 'muster Step 4' `
            -Phrase ('**`Start-RecordedWorker` in `bin\HandVerbs.psm1` runs this as one call** - ' +
                     'Step 2''s brief index, the dispatch, the record or re-record, `tasks-axi start` ' +
                     'and, while the King is away, the journal entry - and stops at the first step that ' +
                     'fails, naming it and the steps that ran.')
        Assert-Phrase -Text $s4 -Where 'muster''s cold review' `
            -Phrase ('**`Start-RecordedColdReview -Worker "<id>" -RepoPath "<repo>"` from ' +
                     '`bin\HandVerbs.psm1` makes the call above and that record in one**, reading the ' +
                     'base recorded for the helper.')
        Assert-Phrase -Text (Get-MusterStep 'Step 6') -Where 'muster Step 6' `
            -Phrase ('It sends the text exactly as given through `Send-ConfirmedSteer` from ' +
                     '`bin\HandVerbs.psm1`')
        Assert-Phrase -Text (Get-MusterStep 'Step 7') -Where 'muster Step 7' `
            -Phrase ('**`Complete-ReadOnlyCloseOut` from `bin\HandVerbs.psm1` runs this close-out as one ' +
                     'call** - Step 6''s report index and backlog link, `reported`, the closed item, Step ' +
                     '8b''s cleanup and the away journal - and refuses work whose branch carries a commit. ' +
                     'It always closes the item, so it is the call only where `decree` holds nothing open on it.')
    }

    It 'fief sends each later fix with the steer verb, never a bare send' {
        $fief = Get-DocText (Join-Path $script:Root '.claude\skills\fief\SKILL.md')
        Assert-Phrase -Text $fief -Where 'the fief skill' `
            -Phrase 'Then send the fix with `Watch.ps1 steer`, which sends it and re-arms the watch in one call.'
        $fief.Contains('Then send the fix with `Send-HerdrPrompt`') |
            Should -BeFalse -Because 'a bare send leaves the wait to be armed separately, and it was missed'
    }

    It 'decree names the verb for the in-stead row and leaves the decision with petition' {
        Assert-Phrase -Text (Get-DocText (Join-Path $script:Root '.claude\skills\decree\SKILL.md')) -Where 'the decree skill' `
            -Phrase ('**`Register-SteadDecision` in `bin\HandVerbs.psm1` runs the in-stead row as one ' +
                     'call**, in its order, then the away journal''s `decided` entry with its mandatory ' +
                     'basis. It decides nothing: whether the decision may be answered at all is ' +
                     '`petition`''s, settled before the call. It is not the wrapper refused above - it adds no ' +
                     'verb `tasks-axi` lacks, only runs `add`, `hold`, `block` and `done` - and this skill ' +
                     'still owns the reason and note wording it fills in.')
    }
}
