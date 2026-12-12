# Repo automation — the decision log and the changelog pool gates.
#
# The decision log is a markdown vault and the changelog is a fragment pool;
# neither is edited in place any more. These operations are the four places
# where "edited in place" would be visible: a minted number, a claimed ledger
# row, an acceptance status and a fragment's placement.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# ADR number and claim proof
# ---------------------------------------------------------------------------

ael.Operation(ref.component("repo-scripts"), "adr-number-gate") {
    title = "ADR number and claim-proof gate"
    statement = "Diffs the change against its base, decomposes renames into an add plus a delete by similarity, and fails when an added ADR's number collides with one already in the base, when two added ADRs share a number, when the frontmatter `claim:` proof does not name a commit that minted that number, or when the change — into `docs/adr/` or anywhere as a proposal-detail marker — introduces an internal reference."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "A base revision is resolvable; an unresolvable or dash-leading base is a usage error, never a pass."
        "The claim ledger and the minting counter are readable from the repository and the counter branch."
    ]
    post = [
        "Exit 0 with no findings only when every added ADR carries a number no base ADR holds and a claim proof naming its minting commit, and no added line carries an internal reference."
        "A rename is judged as an add plus a delete: renaming an ADR without a claim, or into a taken number, fails exactly as adding one does."
        "The remedy line names the minting command, so a failure is actionable rather than a refusal."
    ]
    errors = {
        UnprovenNumber = "An added ADR has no claim proof, a proof naming an unknown commit, or a proof whose subject names another number."
        TakenNumber = "The number is already held on the base, or two added files share one."
        InternalReference = "An added line carries an internal ticket, tracker or person reference; `MARKER_EXEMPT_PATHS` is the only exemption."
        UnresolvableBase = "The base revision does not resolve — a usage error, so a broken checkout cannot read as a clean change."
    }
    satisfies = [ref.requirement("one-artifact-embedding")]
    preserves = [ref.invariant("a-record-gate-refuses")]
}

ael.Operation(ref.component("repo-scripts"), "adr-mint") {
    title = "Mint the next ADR number"
    statement = "Claims the next number from the shared counter branch — fetching the counter, reading the next value, pushing the incremented value with a bounded retry, and building the claim commit whose subject carries the number — so two authors minting at once cannot take the same number."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The counter ref and its branch are reachable, and the ADR text is already written: the number is minted once the file lands in the same change, not before."
    ]
    post = [
        "The minted number is above both the counter's value and every ADR prefix already in the tree, so a tree that outran its counter cannot mint a duplicate."
        "The retry is bounded: a counter that moves under every attempt fails the mint instead of spinning."
        "The claim proof it writes is exactly what the number gate verifies, so the two cannot disagree about what a mint looks like."
    ]
    errors = {
        CounterUnreachable = "The counter ref cannot be read or advanced; the mint refuses and names the ref."
        RetryExhausted = "The counter moved on every bounded attempt; the mint fails rather than reusing a value it read before the last race."
    }
    preserves = [ref.invariant("a-record-gate-refuses")]
}

ael.Operation(ref.component("repo-scripts"), "adr-merge-gate") {
    title = "ADR acceptance merge gate"
    statement = "Fails a change that lands implementation beside an ADR it adds unless that ADR is already `accepted` (or `superseded`), and fails a PR title that cites an `ADR-NNNN` which is not accepted-or-superseded — while leaving a prose-only change free to land a `proposed` ADR ahead of its implementation."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "The change's added ADR paths and their frontmatter `status:` values are readable, and a PR title is supplied or explicitly absent."
    ]
    post = [
        "A code change co-landing an ADR it adds requires that ADR's status to be `accepted` or `superseded`; a `proposed` ADR lands alone."
        "Every `ADR-NNNN` in the title must name an accepted or superseded ADR that exists in the tree."
        "The title rule is skipped only when the change is prose-only or the title is absent — both recorded exceptions, each with its own test."
    ]
    errors = {
        UnacceptedCoLand = "Implementation merged beside a `proposed` ADR it adds."
        UnacceptedCitation = "The title cites an ADR that is not accepted or superseded."
        UnknownCitation = "The title cites a number no ADR in the tree holds."
    }
    preserves = [ref.invariant("a-record-gate-refuses")]
}

# ---------------------------------------------------------------------------
# The changelog fragment pool (ADR-0627)
# ---------------------------------------------------------------------------

ael.Operation(ref.component("repo-scripts"), "check-fragment-pool") {
    title = "Check the fragment pool"
    statement = "Validates `.changes/` against the pool grammar — one fragment per pull request, the `<number>-<slug>.md` name, the declared section kinds, the required shape of each section — and reports every disposition without writing anything to `CHANGELOG.md` or to the pool."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = ["`CHANGELOG.md` exists and the pool directory is present (an empty pool is valid)."]
    post = [
        "A valid pool passes; an invalid one fails naming each offending fragment, and the tree is byte-identical afterwards."
        "A fragment whose name or section the grammar rejects is an error, not a skip — a fragment silently ignored is a release note silently lost."
    ]
    errors = {
        InvalidFragment = "A name, section kind or section body the grammar rejects."
        MissingChangelog = "`CHANGELOG.md` is absent; the pool cannot be collected into anything."
    }
    preserves = [ref.invariant("a-record-gate-refuses")]
}

ael.Operation(ref.component("repo-scripts"), "collect-fragments") {
    title = "Collect the fragment pool"
    statement = "Splices every fragment's entries into `CHANGELOG.md`'s `[Unreleased]` section in the pool's declared order, leaves the released sections untouched, and clears the collected fragments — the release cut's one write."
    effects = { has = ["io"] }
    pre = [
        "The pool passed the check: collection never repairs a fragment it could not parse."
        "The target section headings exist; collection does not invent a section."
    ]
    post = [
        "An entry lands under `[Unreleased]` adjacent to its section's siblings, and the released sections are byte-identical afterwards."
        "A re-collect after a crashed deletion adds nothing: collection is idempotent in its effect on the changelog."
        "`### Notes` fragments ride the collection as maintainer record and are rendered as internal-rollup source only, never as release-notes material."
    ]
    errors = {
        CollectorCrashed = "A partial write is never left behind: the write is atomic, so a crash leaves the pre-collection document."
    }
    preserves = [ref.invariant("a-record-gate-refuses")]
}

ael.Operation(ref.component("repo-scripts"), "changelog-placement-guard") {
    title = "Changelog placement guard"
    statement = "Classifies the document into preamble, `[Unreleased]`, released sections and other link refs, and refuses any change that adds, removes or reorders a line outside `[Unreleased]` — including a pull request that diffs `CHANGELOG.md` at all, which is the shape the fragment pool exists to replace."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = ["Both revisions of `CHANGELOG.md` are readable; a fresh file is refused rather than compared against nothing."]
    post = [
        "A change under `[Unreleased]` is refused too: entries arrive as fragments and are spliced by the release cut."
        "A blank line inside a released section is a change, so the guard cannot be satisfied by a whitespace edit."
        "The one labeled escape (`changelog-repair`) exists for correcting the published record and is the only way through."
    ]
    errors = {
        PlacementViolation = "A line outside `[Unreleased]` changed."
        FreshChangelog = "The document is new; there is no placement to compare, so the change is refused."
        OtherRef = "A link reference other than `[Unreleased]` changed; refused with its own message."
    }
    preserves = [ref.invariant("a-record-gate-refuses")]
}

ael.Operation(ref.component("repo-scripts"), "changelog-presence-warning") {
    title = "Changelog presence warning"
    statement = "Warns when a change keeps a non-empty *User-facing impact* section but adds no changelog fragment — the coverage gap, not a gate."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = ["The change's body and its fragment pool delta are readable."]
    post = [
        "The result is advisory and the exit status is unchanged: reviewer judgment stays in charge of whether the change is user-facing."
        "An empty *User-facing impact* is not a warning at all — the changelog is curated, not an audit log."
    ]
    rationale = "This is the one place the tooling deliberately does not refuse, and it is worth modeling for that reason alone: the classification it would otherwise have to trust is a model read of untrusted PR text, so the decision is escalated to a reviewer rather than automated into a block."
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("repo-scripts").operation("adr-number-gate")) {
    code = [
        impl.symbol("added_adrs")
        impl.symbol("internal_marker_failures", purpose = "The `public-record` rule's one implementation over added lines.")
        impl.symbol("claim_sha", purpose = "The claim proof read from the added ADR's frontmatter.")
        impl.symbol("changed_adr_paths", purpose = "The rename decomposition into add plus delete by similarity.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("adr-mint")) {
    code = [
        impl.symbol("mint")
        impl.symbol("max_adr_prefix", purpose = "The floor: the minted number clears every prefix already in the tree as well as the counter.")
        impl.symbol("build_claim_commit", purpose = "The claim commit the number gate verifies.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("adr-merge-gate")) {
    code = [
        impl.symbol("merge_gate_failures")
        impl.symbol("co_land_failures")
        impl.symbol("title_citation_failures")
        impl.symbol("status_value", purpose = "The frontmatter status read — the only source of an ADR's acceptance.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("check-fragment-pool")) {
    code = [
        impl.symbol("changes_collect::check")
        impl.symbol("validated_pool")
        impl.symbol("pool_disposition", purpose = "The per-fragment verdict; a disposition is never guessed from a name alone.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("collect-fragments")) {
    code = [
        impl.symbol("collect")
        impl.symbol("splice_unreleased")
        impl.symbol("fragment_sort_key", purpose = "The declared in-section order, so a collect is deterministic.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("changelog-placement-guard")) {
    code = [
        impl.symbol("check_changelog_placement::classify", purpose = "The document's section classification — the guard's whole input.")
        impl.symbol("finding_for")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("changelog-presence-warning")) {
    code = [impl.symbol("check_changelog_presence::main")]
}
