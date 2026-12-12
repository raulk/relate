# Repo automation — `.agents/skills/stellar-review/tools/`.
#
# The review-round tooling: facts extraction, the cross-round ledger, per-pass
# briefs, the poster, the night-shift planner and the economics reports. It is
# the one piece of the agent surface that keeps state across rounds, so it is
# the one piece with a document format of its own.

import ael
import ael.impl
import ael.ref

ael.Interface("stellar-review-ledger") {
    mechanism = "format"
    subtype = "round-ledger"
    compatibility = "one `VERSION` per document shape; a newer version is refused rather than partially read, and the legacy spelling is read but never written"
    delivery = "one JSON document, base64+zlib encoded when it round-trips through a PR comment"
    title = "Stellar review round ledger"
    statement = "The per-unit and per-finding state a review round hands to the next: each unit's content hash and open findings, each finding's lifecycle (open, resolved, waived), the rounds it was reported in, and the resolved tail the summary renders."
    rationale = "Round N+1 must re-review exactly what changed, never the whole diff again, and a finding that was fixed must stay fixed without being re-litigated. Both need a state document with a version, because the alternative — re-deriving the review scope from a diff with no memory — is what made every round a full review."
    preserves = [ref.invariant("a-resolved-finding-stays-resolved")]
}

ael.Invariant("a-resolved-finding-stays-resolved") {
    category = "consistency"
    title = "A finding's lifecycle is recorded, not re-derived"
    statement = "A finding enters the ledger as open and leaves it as resolved or waived, and a later round reads that lifecycle instead of re-reporting the finding as new; a waived finding carries the reason that waived it. The ledger's version is checked on read, and a document at an unknown version is refused."
    rationale = "The ledger is the only memory the review loop has. A re-derived lifecycle makes a fixed finding reappear every round (the loop never ends) and a resolved one count as open (the round's findings grow with history rather than with the diff)."
    scope = [ref.component("stellar-review-tools")]
}

ael.Component("stellar-review-tools") {
    parent = ref.component("repo-automation")
    runtime = "python_script"
    title = "Stellar review tooling"
    statement = "The review round's tools: the facts pack and unit extraction, the cross-round ledger (scope, update, brief), the per-pass brief generator, the poster and summary renderer, the per-pass model configuration, the night-shift autopilot planner, the Linear review-task queue, and the recurrence and model-economics reports."
    rationale = "These are the components the local review loop is made of, and the loop's cost is dominated by re-reviewing unchanged code. The ledger and the unit extraction are what bound a round to the changed area, which is why they are modeled and the thin renderers are not."
    implements = [ref.interface("stellar-review-ledger")]
    preserves = [ref.invariant("a-resolved-finding-stays-resolved")]
}

ael.Operation(ref.component("stellar-review-tools"), "append-ledger-round") {
    title = "Roll the ledger forward"
    statement = "Reads the round's facts and findings, computes the next round's review scope (the units whose content hash changed, plus the units whose dependencies changed), and rolls the ledger forward: findings that no longer appear resolve, a waived finding keeps its reason, and new findings open."
    effects = { has = ["io"] }
    pre = [
        "The facts document and the findings document come from the same head SHA; a mismatched pair is refused rather than merged."
        "An existing ledger parses and its `VERSION` is the one this tool writes; an unknown version is refused."
    ]
    post = [
        "The scope names only the units a round needs to look at — round 1 is a full review, every later round is the changed area plus its dependents."
        "A finding the round did not report is resolved rather than dropped: the ledger keeps the record so the summary can say what was fixed."
        "A waiver's reason is stored with it, so a waived finding is never confused with one nobody looked at."
    ]
    errors = {
        UnknownLedgerVersion = "The ledger's document version is not the one this tool writes; refused rather than partially read."
        HeadMismatch = "The facts and the findings name different head SHAs; refused."
        UnparseableFacts = "The facts document does not parse; refused, never folded into an empty round."
    }
    preserves = [ref.invariant("a-resolved-finding-stays-resolved")]
}

ael.Operation(ref.component("stellar-review-tools"), "write-facts-pack") {
    title = "Write the facts pack"
    statement = "Extracts the changed units per language, their signatures and content hashes, the intra-crate dependency edges, near-duplicate candidates and the carried ledger, into the facts document a pass reads."
    effects = { has = ["io", "allocates"] }
    pre = [
        "The diff and the base revision are readable; a missing base is a refusal."
        "The ledger, when present, is at a version this tool reads."
    ]
    post = [
        "The facts pack is a function of the diff and the base revision: the same pair yields the same pack, so a pass's input is reproducible."
        "A file whose language has no unit table contributes its whole content as one unit rather than being omitted — an unmodeled language must not silently leave the review scope."
        "Near-duplicate pairs are candidates for a judgement pass, never verdicts: this step only finds them."
    ]
    errors = {
        MissingBase = "The base revision does not resolve; refused rather than diffing against the empty tree."
        UnknownLedgerVersion = "An unreadable ledger is refused, not ignored — an ignored ledger turns the round into a full review silently."
    }
}

ael.Operation(ref.component("stellar-review-tools"), "plan-nightshift") {
    title = "Plan the night shift"
    statement = "Ranks the open review-task backlog into a night's work: clusters the findings by crate and area, weights them by recency and recurrence, keeps only the tickets whose paths are safe to touch unattended, and writes the ordered plan."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "The backlog is readable from the tracker and every ticket carries its project and its one Area label."
    ]
    post = [
        "A ticket naming no workspace path is skipped: an unscoped ticket cannot be executed unattended."
        "The plan is a ranking, not a queue — it names what a pass may pick, and picking stays the executor's decision."
        "The window is the configured time zone's, so the plan is not re-cut by a runner's clock."
    ]
    errors = {
        UnscopedTicket = "A ticket with no workspace path is skipped with its reason, never guessed at."
        TrackerUnavailable = "The tracker cannot be read; the plan is not written, rather than written empty."
    }
}

impl.Bind(ref.component("stellar-review-tools")) {
    owns = [impl.glob(".agents/skills/stellar-review/tools/**")]
    code = [
        impl.file(".agents/skills/stellar-review/tools/ledger.py", purpose = "The cross-round ledger: scope, update and brief.")
        impl.symbol("ledger::VERSION", purpose = "The ledger's document version — the one number a reader checks before trusting the rest.")
        impl.symbol("LEDGER_RE", purpose = "The ledger's spelling inside the PR comment it round-trips through.")
        impl.symbol("RESOLVED_TAIL_CAP", purpose = "The cap on the resolved tail the summary renders, so the comment stays bounded.")
        impl.file(".agents/skills/stellar-review/tools/units.py", purpose = "Language-aware unit extraction: the per-language tables, scope-stack context and signature/content hashing.")
        impl.file(".agents/skills/stellar-review/tools/facts.py", purpose = "The facts pack extractor.")
        impl.file(".agents/skills/stellar-review/tools/briefs.py", purpose = "Per-pass brief generation.")
        impl.file(".agents/skills/stellar-review/tools/post.py", purpose = "The one canonical posting core — shared by import with the CI poster.")
        impl.symbol("merged_config", purpose = "The per-pass model configuration's one merge, with its override precedence.")
        impl.symbol("cluster", purpose = "The night-shift clustering by crate and area.")
        impl.symbol("count", purpose = "The recurrence histogram: one finding id's count across PRs and rounds.")
        impl.file(".agents/skills/stellar-review/tools/linear_queue.py", purpose = "The Linear-backed review-task queue.")
        impl.file(".agents/skills/stellar-review/tools/incremental.py", purpose = "The stale-ledger-proof incremental diff.")
    ]
}

impl.Bind(ref.interface("stellar-review-ledger")) {
    code = [
        impl.file(".agents/skills/stellar-review/tools/ledger.py")
        impl.symbol("ledger::VERSION")
    ]
}

impl.Bind(ref.component("stellar-review-tools").operation("append-ledger-round")) {
    code = [
        impl.file(".agents/skills/stellar-review/tools/ledger.py")
        impl.symbol("ledger::VERSION")
        impl.symbol("RESOLVED_TAIL_CAP")
    ]
    verified_by = [impl.file(".agents/skills/stellar-review/tools/tests/test_ledger.py", purpose = "The ledger's suite: the scope computation, the update and the version refusal.")]
}

impl.Bind(ref.component("stellar-review-tools").operation("write-facts-pack")) {
    code = [impl.file(".agents/skills/stellar-review/tools/facts.py")]
    verified_by = [
        impl.file(".agents/skills/stellar-review/tools/tests/test_facts.py", purpose = "The facts pack's suite.")
        impl.file(".agents/skills/stellar-review/tools/tests/test_briefs.py", purpose = "The brief generator's suite.")
        impl.file(".agents/skills/stellar-review/tools/tests/test_model_env_drift.py", purpose = "The pass-model configuration must not drift from the environment commands it is read with.")
    ]
}

impl.Bind(ref.component("stellar-review-tools").operation("plan-nightshift")) {
    code = [
        impl.file(".agents/skills/stellar-review/tools/nightshift.py")
        impl.symbol("cluster")
    ]
    verified_by = [impl.file(".agents/skills/stellar-review/tools/tests/test_nightshift.py")]
}

impl.Bind(ref.invariant("a-resolved-finding-stays-resolved")) {
    verified_by = [
        impl.file(".agents/skills/stellar-review/tools/tests/test_ledger.py")
        impl.file(".agents/skills/stellar-review/tools/tests/test_ledger_codec.py", purpose = "The ledger encodes to the comment and decodes back without losing a lifecycle.")
        impl.file(".agents/skills/stellar-review/tools/tests/test_last_head_fetch_guard.py", purpose = "A round's facts and findings must name the same head.")
    ]
}
