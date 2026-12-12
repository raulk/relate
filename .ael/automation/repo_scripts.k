# Repo automation — `scripts/`.
#
# The maintainer scripts are the repository's own gates: the public decision
# record, the changelog fragment pool, the frozen baselines, the spec-harness
# ratchet, the release channels and the pre-merge checks are all enforced here
# and nowhere else. `scripts/` is one flat directory that grows by adding
# siblings, so it is one component with one glob; the contracts inside it are
# modeled as operations, which is where a rule actually changes.
#
# The property that holds for every script in the directory: a gate refuses.
# None of them warns on the condition it exists to catch, and none of them
# imports the engine, a surface or an extension — a checker that links the
# thing it checks can be made green by the change it is checking.

import ael
import ael.impl
import ael.ref

ael.Component("repo-scripts") {
    parent = ref.component("repo-automation")
    runtime = "python_and_shell"
    title = "Maintainer script collection"
    statement = "`scripts/`: the ADR number, claim-proof and acceptance gates, the changelog fragment pool and its placement guards, the loadtest / memory-shape / query-latency freeze and comparison tools with their environment-class model, the spec-harness ratchet, the release cut and every release channel renderer, the PR classification and review-map tooling, the container and CI environment scripts, and their shared `scripts/lib` policies."
    rationale = "These scripts are the repository's enforcement: a rule that lives only in a review checklist is a rule that a busy round skips. They are a separate component from `system.k`'s `repo-automation` container because they carry their own dependency rule — a gate may read the tree and may not link it — and because their one real failure mode is a gate that stops gating."
    forbids = [
        ael.Forbid(ref.component("engine")) { reason = "A gate that links the engine can be made green by the change it is checking, and a release script that pulls a workspace crate can no longer run against a released artifact.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("surfaces")) { reason = "The scripts drive released binaries by path and argv, so a surface dependency would replace the artifact under test with the workspace one and hide exactly the packaging break the release legs exist to find.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("extensions")) { reason = "The extension children are spawned by a host over a wire; a maintainer script that linked one would make the child's packaging part of the scripts' own.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("a-record-gate-refuses"), ref.invariant("a-baseline-compare-is-class-aware")]
}

# ---------------------------------------------------------------------------
# The public record's enforcement (system.k's Constraint("public-record")).
# The constraint states the policy; this one states what makes it true.
# ---------------------------------------------------------------------------

ael.Invariant("a-record-gate-refuses") {
    category = "safety"
    title = "The record gates refuse; they never warn"
    statement = "A change that adds an ADR whose number is already taken, whose `claim:` proof does not name the minting commit, that carries an internal tracker or person reference, that cites a non-accepted ADR in its PR title, that diffs `CHANGELOG.md` directly, or that adds a fragment the pool grammar rejects, fails the check with a non-zero exit. No condition a gate exists to catch is downgraded to a warning, and no gate reports success for a change it could not read."
    rationale = "The decision log is a public record and the release notes are built from the fragment pool, so each of these is a publish-time fact that cannot be reviewed back out of a merged commit. A warning here is a rule with an opt-out that nobody has to type."
    scope = [ref.component("repo-scripts")]
}

impl.Bind(ref.constraint("public-record")) {
    verified_by = [
        impl.symbol("CheckAdrNumbersTests::test_added_prefix_already_on_base_fails", purpose = "A taken number fails.")
        impl.symbol("CheckAdrNumbersTests::test_two_added_files_sharing_a_prefix_fail", purpose = "Two ADRs minted the same number fail.")
        impl.symbol("ClaimProofTests::test_absent_ledger_fails_every_added_adr", purpose = "An added ADR with no claim proof fails.")
        impl.symbol("ClaimProofTests::test_claim_sha_off_the_ledger_fails", purpose = "A claim proof naming a commit off the ledger fails.")
        impl.symbol("ClaimProofTests::test_claim_subject_for_another_number_fails", purpose = "A claim proof for another number fails.")
        impl.symbol("MergeGateTests::test_title_citation_outcomes_by_status", purpose = "A PR title citing a non-accepted ADR fails the acceptance gate.")
        impl.symbol("MergeGateTests::test_co_landing_outcomes_by_status", purpose = "Implementation beside a `proposed` ADR fails.")
        impl.symbol("PlacementRefused::test_a_fresh_changelog_is_refused", purpose = "A direct `CHANGELOG.md` diff is refused.")
    ]
}

impl.Bind(ref.invariant("a-record-gate-refuses")) {
    verified_by = [
        impl.symbol("CheckAdrNumbersTests::test_added_prefix_already_on_base_fails")
        impl.symbol("CheckAdrNumbersTests::test_rename_without_a_claim_still_fails_the_claim_proof")
        impl.symbol("ClaimProofTests::test_claim_outside_the_frontmatter_fails")
        impl.symbol("MergeGateTests::test_prose_only_change_may_land_a_proposed_adr", purpose = "The one recorded exception: a prose-only change may land a `proposed` ADR, and that exception is itself tested.")
        impl.symbol("MergeGateTests::test_implementation_without_added_adrs_is_untouched_by_the_gate")
        impl.symbol("PlacementClean::test_empty_before_and_after_is_clean", purpose = "The clean case, so the refusal is not a blanket.")
        impl.symbol("PlacementRefused::test_entry_added_under_unreleased_is_refused")
        impl.symbol("CheckMode::test_an_invalid_pool_fails_and_touches_nothing", purpose = "The fragment pool check refuses without rewriting the pool.")
        impl.symbol("CheckMode::test_a_valid_pool_passes", purpose = "The pool check's clean case.")
    ]
}

# ---------------------------------------------------------------------------
# Decisions
# ---------------------------------------------------------------------------

ael.Decision("record-rules-are-code-gates") {
    title = "The record's rules are code gates, not review prose"
    statement = "Every rule about the decision log and the changelog pool that a machine can decide — a taken number, an unproven claim, an internal reference, a cited non-accepted ADR, a direct `CHANGELOG.md` edit, a malformed fragment — is decided by a script in `scripts/` with a non-zero exit, and the rules that remain prose are the ones no script can settle (whether the rationale is true)."
    rationale = "The record is the artifact agents query for intent, and a leaked internal identifier cannot be edited back out once the corpus is public. Splitting the machine-decidable rules out of the prose guidance is also what makes the guidance short enough to read."
    governs = [ref.component("repo-scripts"), ref.constraint("public-record")]
    rejected_alternatives = {
        "review-checklist-only" = "A rule only a reviewer holds is skipped in exactly the round where the change is urgent, and the corpus is public by then."
        "ci-yaml-inline-checks" = "A `run:` block cannot be unit-tested, cannot be run locally before a push, and drifts from the docs that describe it."
        "one-gate-script-per-rule-file-in-the-workflow" = "A `.github/workflows` matrix of one job per rule puts the rule and its evidence in two places; the pytest suites over these scripts are what keep each rule's cases together."
    }
}

ael.Decision("one-policy-module-per-shared-fact") {
    title = "A shared fact lives in `scripts/lib`, not in each script"
    statement = "The changelog grammar, the environment-class model, the comparison bands and verdicts, the atomic sidecar write, the `gh` invocation policy, the release version policy and the step-summary append each live in exactly one module under `scripts/lib/` (or one `_`-suffixed sibling for a hyphenated script), and every script that needs the fact imports it."
    rationale = "These scripts are copied between release legs and CI jobs, so a fact restated is a fact that drifts in the copy nobody re-reads — the comparison bands in particular decide whether a release gates or ships. Three comment-synchronized copies of the changelog grammar had already drifted before the module existed."
    governs = [ref.component("repo-scripts")]
    rejected_alternatives = {
        "comment-synchronized-copies" = "The changelog grammar was maintained as matching comments across four scripts and the copies disagreed; a comment cannot be imported."
        "one-shared-package-for-everything" = "A single `scripts/lib/common.py` turns every script into a consumer of every policy and makes one addition a rebase conflict for every other."
    }
}

# ---------------------------------------------------------------------------
# Bindings — the components' entry points and the shared policy modules.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("repo-scripts")) {
    owns = [impl.glob("scripts/**")]
    code = [
        impl.file("scripts/adr_lib.py", purpose = "The ADR scripts' shared plumbing: the corpus directory, the counter ref, frontmatter reads and the git invocation.")
        impl.file("scripts/changes_collect.py", purpose = "The changelog fragment pool's one grammar and collector (ADR-0627).")
        impl.file("scripts/changelog_rotate.py", purpose = "The Keep-a-Changelog rotation policy behind the release cut.")
        impl.file("scripts/loadtest_env.py", purpose = "The ADR-0071 environment-class model every loadtest script compares through.")
        impl.file("scripts/compare_loadtest_verdict.py", purpose = "Every comparison verdict, band and per-kind policy, defined once for the gate and the renderer.")
        impl.file("scripts/lib/atomic_write.py", purpose = "The one atomic sidecar-write policy for the release scripts.")
        impl.file("scripts/lib/gh.py", purpose = "The one `gh` invocation policy shared by every gh-wrapping script.")
        impl.file("scripts/lib/changelog.py", purpose = "The changelog document grammar, imported rather than restated.")
        impl.file("scripts/lib/release_version.py", purpose = "The one release tag-to-version policy every channel generator consults.")
        impl.file("scripts/version_tokens.py", purpose = "The one standalone version-token rule behind the release cut.")
        impl.file("scripts/baseline-env.sh", purpose = "The single home of the digest-pinned baseline image pair (REL8-2081) — no other file spells an image reference.")
        impl.file("scripts/premerge-check.sh", purpose = "The merged-tree check: exports the `merge-tree` result and type-checks it, because the merge bar is the merged tree and not the head.")
        impl.file("scripts/re-squash.sh", purpose = "The only sanctioned re-squash: it builds the commit in object space off `origin/main` and aborts on a foreign or main-moved intended path.")
        impl.file("scripts/release-bump.sh", purpose = "The release cut that collects the fragment pool, rotates the changelog and advances every channel's version.")
    ]
}
