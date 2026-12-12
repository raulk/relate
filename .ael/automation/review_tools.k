# Repo automation — the PR and pre-merge tooling.
#
# Three tools that decide what a reviewer looks at and one that decides
# whether the merge is safe: the classifier, the review map, the digest, and
# the merged-tree check. The last one is the only one whose verdict the
# repository treats as a merge requirement, which is why it is modeled down to
# its exit statuses.

import ael
import ael.impl
import ael.ref

ael.Invariant("the-merge-bar-is-the-merged-tree") {
    category = "safety"
    title = "A green head does not mean a green merge"
    statement = "The pre-merge check decides the merge with `git merge-tree` against the base the branch would land on, exports that exact tree, and type-checks it; a conflict is reported as a conflict, and a tree that merges and does not compile is a failure. The verdict is about the tree the merge produces, never about CI's build of the head commit."
    rationale = "CI builds the head; the commit that lands is the head applied to `main` as it is at merge time, and the two differ whenever both sides touched a file. A rename is the sharp case — the branch renames every occurrence it forked with, `main`'s newer copy keeps mentions in regions the hunks never reach, the merge is textually clean and the definition is gone. Nothing conflicts, nothing compiles, and the head's green checks say nothing about it."
    scope = [ref.component("repo-scripts")]
}

ael.Operation(ref.component("repo-scripts"), "premerge-check") {
    title = "Pre-merge check"
    statement = "Takes a pull request (or a base/head pair), asks `git merge-tree` for the merge it would produce, reports a conflict as a conflict, exports the merged tree otherwise, and runs the type-checking gates against that exported tree."
    effects = { has = ["io", "blocking"], forbids = ["unsafe"] }
    pre = [
        "The base is resolvable and the head is fetched; a base that has moved since the branch forked is the case the check exists for, not an error."
    ]
    post = [
        "Three outcomes, distinguished: a conflict, a tree that does not compile, and a clean merge — a clean textual merge with a broken build is the middle one, never folded into a pass."
        "The exported tree is the merge result itself, so the check's build is of the tree the merge would create and not of a rebase the author might later do."
        "The check runs before the CI matrix finishes, so a conflicts-early failure is not paid for in runner minutes."
    ]
    errors = {
        Conflict = "The merge conflicts; reported as a conflict rather than as a build failure."
        MergedTreeDoesNotBuild = "The merge is textually clean and the exported tree fails to type-check; this is the case the check exists for."
        BaseUnresolvable = "The base revision does not resolve; the check cannot decide the merge and says so."
    }
    preserves = [ref.invariant("the-merge-bar-is-the-merged-tree")]
}

ael.Operation(ref.component("repo-scripts"), "merge-test-binaries") {
    title = "Merge a crate's test files"
    statement = "Folds a crate's shareable integration-test files into one binary: emits the directory's `main.rs` module list and the three-line guard test, and refuses a file whose test isolation depends on being its own binary."
    effects = { has = ["io"] }
    pre = [
        "Every candidate file parses as a Rust test module, and the crate's `tests/integration/` (or the crate's own binary name) is the target."
    ]
    post = [
        "The generated `main.rs` is the only writer of the module list; the crate's committed copy equals what the generator renders, so a hand edit is a diff the suite catches."
        "A file the isolation rules exempt — a test that needs its own process — is not folded: the generator's exemptions are the documented rule, and a folded file would silently change what the test proves."
        "The result is one link of the engine per crate instead of one per test file."
    ]
    errors = {
        IsolationRequired = "A file's test would be affected by sharing a binary; refused and named, so the exemption is a decision rather than an omission."
        UnparsableModule = "A candidate does not parse; refused rather than emitted into a `mod` line that will not compile."
    }
    rationale = "The generator and the declared-module guard in `relate-test-support` are the two halves of one contract: the generator renders the list, the guard proves the directory and the list agree. Neither half catches a dropped file alone."
}

ael.Operation(ref.component("repo-scripts"), "classify-pull-request") {
    title = "Classify a pull request"
    statement = "Labels a pull request's complexity, risk and changelog visibility from the diff, using the pinned decision model over a fixed contract: the label vocabulary, the choice ids, the probability thresholds and the changelog ordering are the script's own facts, not the model's."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The contract module pins the model, the endpoint and the choice set; a contract drift is a code change, never a runtime discovery."
    ]
    post = [
        "The label set is applied by the script, not by the model: the model returns choices and probabilities, and a low-confidence answer falls back to the mechanical rule rather than to a silent default."
        "The changelog label is a recommendation — the classification is a model read of untrusted PR text, so a disagreement is resolved by a reviewer, never by the label alone."
        "A transport failure is a distinct diagnosis; it never yields a `none` label."
    ]
    errors = {
        ContractDrift = "The manifest version does not match the contract; refused before any request."
        TransportFailure = "The request failed; reported as a failure rather than as a label."
    }
}

ael.Operation(ref.component("repo-scripts"), "post-review-map") {
    title = "Post the review map"
    statement = "Projects the diff onto the workspace's module graph, classifies each touched Rust module, and posts or updates one sticky Mermaid architecture comment on the pull request — the same comment each time, keyed by the bot's login."
    effects = { has = ["io", "blocking"] }
    pre = ["The PR's changed files, its head SHA and the workspace manifests are readable."]
    post = [
        "The comment is sticky: it is discovered by the bot's own login and edited, so a re-run updates it instead of appending a second map."
        "The map renders from the pure model and renderer layers; the graph projection and the `use` analysis are pure and separately tested, so a render diff is never a parsing bug in disguise."
    ]
    errors = {
        MissingHeadSha = "The head SHA cannot be resolved; the map is not posted rather than posted stale."
    }
}

ael.Operation(ref.component("repo-scripts"), "digest-pr-reviews") {
    title = "Digest PR reviews"
    statement = "Fetches a pull request's review comments and prints them newest first, marking the ones a newer round superseded, with a `last-comment-id` footer that feeds the next digest's `--since-id`."
    effects = { has = ["io", "blocking"] }
    pre = ["The repository and PR resolve through the shared `gh` policy."]
    post = [
        "Only the latest round is current: a finding covered by a newer round's still-open list is marked superseded rather than left to be re-fixed."
        "The footer makes the read incremental, so a round after the first fetches only what it has not seen."
    ]
    errors = {
        DigestError = "The comments cannot be fetched or a comment's body cannot be read; reported rather than printing an empty digest."
    }
}

impl.Bind(ref.component("repo-scripts").operation("premerge-check")) {
    code = [impl.file("scripts/premerge-check.sh", purpose = "The merged-tree check: merge-tree, export, type-check.")]
    verified_by = [impl.file("scripts/tests/test_premerge_check_cli.sh", purpose = "The check's three kinds of verdict are pinned, including the clean-merge-that-does-not-build case.")]
}

impl.Bind(ref.component("repo-scripts").operation("merge-test-binaries")) {
    code = [
        impl.file("scripts/merge-test-binaries.py")
        impl.symbol("Plan")
        impl.symbol("isolation_reason", purpose = "The exemption rule — why a file must stay its own binary.")
    ]
    verified_by = [
        impl.file("scripts/tests/test_merge_test_binaries.py", purpose = "The generated `main.rs` equals what the generator renders.")
        impl.symbol("assert_every_file_is_declared", purpose = "The other half of the contract: the directory and the declared module list agree.")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("classify-pull-request")) {
    code = [
        impl.file("scripts/pr_classify.py")
        impl.file("scripts/pr_classify_contract.py", purpose = "The pinned model contract: the endpoint, the choice ids, the thresholds, the label vocabulary.")
        impl.file("scripts/pr_classify_diff.py")
        impl.file("scripts/pr_classify_io.py", purpose = "The transport layer — every network and `gh` edge.")
        impl.file("scripts/pr_classify_state.py")
        impl.symbol("MechanicalMode", purpose = "The rule a low-confidence answer falls back to.")
    ]
    verified_by = [
        impl.file("scripts/tests/test_pr_classify.py")
        impl.file("scripts/tests/test_pr_classify_contract.py")
        impl.file("scripts/tests/test_pr_classify_diff.py")
        impl.file("scripts/tests/test_pr_classify_io.py")
        impl.file("scripts/tests/test_pr_classify_state.py")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("post-review-map")) {
    code = [
        impl.file("scripts/pr_review_map.py")
        impl.file("scripts/pr_review_map_model.py", purpose = "The pure data model.")
        impl.file("scripts/pr_review_map_render.py", purpose = "The pure Mermaid and Markdown renderer.")
        impl.file("scripts/pr_review_map_graph.py", purpose = "The diff-to-graph projection.")
        impl.file("scripts/pr_review_map_rust.py", purpose = "The Rust module classification and intra-crate `use` analysis.")
        impl.file("scripts/pr_review_map_workspace.py", purpose = "The workspace manifest parser.")
        impl.symbol("BOT_LOGIN", purpose = "The sticky comment's identity — how a re-run finds the comment it updates.")
    ]
    verified_by = [impl.file("scripts/tests/test_pr_review_map.py")]
}

impl.Bind(ref.component("repo-scripts").operation("digest-pr-reviews")) {
    code = [
        impl.file("scripts/pr_review_digest.py")
        impl.symbol("digest_lines", purpose = "The newest-first rendering with the superseded markers.")
    ]
    verified_by = [impl.file("scripts/tests/test_pr_review_digest.py")]
}

impl.Bind(ref.invariant("the-merge-bar-is-the-merged-tree")) {
    verified_by = [impl.file("scripts/tests/test_premerge_check_cli.sh")]
}
