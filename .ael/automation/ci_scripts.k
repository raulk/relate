# Repo automation — `.github/scripts/`.
#
# The shell scripts here are CI plumbing (usage, not modeled). The one Python
# script is a contract worth its own component: it is where a review lane's
# findings become a posted review and a verdict, and it is the only place a
# model's text reaches a public PR surface.

import ael
import ael.impl
import ael.ref

ael.Component("ci-scripts") {
    parent = ref.component("repo-automation")
    runtime = "python_script"
    title = "CI review poster"
    statement = "`.github/scripts/opencode-review-post.py`: the per-kind review poster (ADR-0603) — it validates the model's findings document, posts every inline comment in one review request, upserts the single summary comment, derives the verdict from ADR-0258's severity gate (Critical/High/Medium fail) and writes the verdict file the fail-closed chain reads."
    rationale = "The model step runs with no GitHub token: its only output is the findings document. Keeping every `gh` call on this side is what makes the posting path auditable and the verdict a function of the findings rather than of the model's prose — and it is why the two lanes share one poster instead of one script each."
    uses = [
        ael.Use(ref.component("stellar-review-tools")) { purpose = "Imports the one canonical posting core (`post.py`) and the facts reader (`facts.py`); a second copy of the review POST is the duplication ADR-0603 removed." }
    ]
    preserves = [ref.invariant("a-review-verdict-follows-the-severity-gate")]
}

ael.Invariant("a-review-verdict-follows-the-severity-gate") {
    category = "safety"
    title = "A lane's verdict is derived from its findings, never stated by the model"
    statement = "The poster computes the verdict from the validated findings under ADR-0258's severity gate — any Critical, High or Medium finding fails — writes it to the verdict file, and the fail-closed chain refuses a run with no verdict. A findings document that is missing, empty, unparseable or shaped wrongly is a distinct diagnosis, never a pass."
    rationale = "A model that both reports findings and declares its own verdict can declare a pass beside a Critical finding; the gate belongs to code that cannot be talked into it. The distinct diagnoses are what let a broken lane be repaired rather than mistaken for a clean one."
    scope = [ref.component("ci-scripts")]
}

ael.Operation(ref.component("ci-scripts"), "post-review") {
    title = "Post a review lane's findings"
    statement = "Validates the findings document, then posts the inline comments in one review request, upserts the summary comment by discovering it first, and writes the verdict file — with a degrade policy that posts the summary without the inline set rather than losing the round entirely."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The findings document is valid: the required fields are present and each finding's severity is in the vocabulary."
        "The repo, the PR number and the head SHA are supplied; the head SHA is what makes a re-run's comments attributable to a round."
    ]
    post = [
        "Inline comments arrive in one POST; the summary comment is discovered then edited, so a re-run updates rather than duplicates."
        "The verdict file is written from the severity table, and no path writes a pass beside a failing finding."
        "Model-derived text crosses one sanitize boundary before it reaches the body — the poster's only public surface."
    ]
    errors = {
        MissingFindings = "The findings document is absent or empty; a distinct diagnosis and exit 1, never a pass."
        UnparseableFindings = "The document does not parse or its shape is wrong; refused with the reason."
        BadFindingField = "A finding omits a required field or names a severity outside the vocabulary; refused."
        VerdictMissing = "The verdict file was not written; the fail-closed chain refuses the run."
    }
    preserves = [ref.invariant("a-review-verdict-follows-the-severity-gate")]
}

impl.Bind(ref.component("ci-scripts")) {
    owns = [impl.glob(".github/scripts/**")]
    code = [
        impl.file(".github/scripts/opencode-review-post.py", purpose = "The poster itself: gate, check, noop, post and fail.")
        impl.symbol("SEVERITY_RANK", purpose = "ADR-0258's severity vocabulary and rank — the one spelling the marker, the verdict and the inline bodies read.")
        impl.symbol("FAIL_SEVERITIES", purpose = "The gate: which severities fail a lane.")
        impl.symbol("REQUIRED_FIELDS", purpose = "The findings document's shape, validated before any `gh` call.")
        impl.symbol("KindSpec", purpose = "One lane's spec: its name, its relevant paths and its facts source.")
    ]
}

impl.Bind(ref.component("ci-scripts").operation("post-review")) {
    code = [
        impl.file(".github/scripts/opencode-review-post.py")
        impl.symbol("SEVERITY_RANK")
        impl.symbol("FAIL_SEVERITIES")
    ]
}

impl.Bind(ref.invariant("a-review-verdict-follows-the-severity-gate")) {
    verified_by = [impl.file("scripts/tests/test_opencode_review_post.py", purpose = "The poster's suite: the severity gate, the distinct diagnoses and the verdict write.")]
}
