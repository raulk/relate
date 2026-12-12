# Repo automation — the baseline gates and the conformance ratchet.
#
# Four gates that all compare a fresh measurement with a committed record: the
# loadtest envelope, the memory-shape envelope, the query-latency envelope and
# the spec-harness failing-id baseline. They share two properties — a pair is
# only comparable inside one environment class, and a gate that cannot read its
# inputs exits as an error rather than as a pass — and they differ in what they
# protect, which is why each is its own operation.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("an-envelope-is-frozen-from-one-class") {
    category = "consistency"
    title = "An envelope is frozen from one environment class and compared only inside it"
    statement = "A frozen envelope records the environment class it was frozen from — the build image, the run image, the runner label and the CPU model — and a comparison whose run report names a different class treats throughput and latency as not comparable: correctness and logical bytes still gate, and CI hard-fails the mismatch. The image pins live in exactly one file and carry their dated tags, so a re-pin is visible and deliberate."
    rationale = "The images and the runner are the machine; comparing an ops/s figure across a re-pinned image measures Debian's rebuild schedule. Recording the class in the envelope and refusing the comparison is the only arrangement where a re-pin reads as a re-pin and a regression still reads as a regression."
    scope = [ref.component("repo-scripts")]
}

ael.Invariant("a-gate-exit-code-names-the-remedy") {
    category = "safety"
    title = "A gate's exit code says which repair is needed"
    statement = "Every release gate distinguishes three exits: zero for a green verdict, one for a red one (a regression, a breach, a failing scenario main did not already carry), and two for an input it could not turn into a verdict — a missing baseline, a broken summary, a revision that does not match its pin. A gate never exits zero for a run it could not judge."
    rationale = "A one-exit gate collapses 'fix the code' and 'fix the checkout' into one red light, and the cheapest way to make a red light green is to widen the baseline. Reserving two for 'could not judge' is what stops a broken run from being repaired by editing the committed record."
    scope = [ref.component("repo-scripts")]
}

# ---------------------------------------------------------------------------
# Freeze
# ---------------------------------------------------------------------------

ael.Operation(ref.component("repo-scripts"), "freeze-baseline-envelope") {
    title = "Freeze a baseline envelope"
    statement = "Folds N repeated reports of one lane into a frozen envelope — the worst p50 and the widest memory figure per query for the latency envelope, a min/max band per control for the memory-controls envelope — after refusing reports whose environment classes disagree with each other."
    effects = { has = ["io"] }
    pre = [
        "Every input report is from the same lane and the same environment class; a mismatched pair is a refusal, not a fold."
        "The fingerprint that stamps the class is present in every report."
    ]
    post = [
        "The envelope records the class it was frozen from and, for each gated figure, the worst-of-N value the fold selected."
        "A fold of one report is allowed and records N = 1: a re-pin's first freeze has to be possible before a second run exists."
        "The write is atomic — an interrupted freeze leaves the previous envelope rather than a partial one."
    ]
    errors = {
        ClassMismatch = "Two input reports name different environment classes; refused with both classes named."
        MissingFingerprint = "A report carries no environment class; refused rather than folded as unknown."
    }
    preserves = [ref.invariant("an-envelope-is-frozen-from-one-class"), ref.invariant("a-gate-exit-code-names-the-remedy")]
}

# ---------------------------------------------------------------------------
# Compare
# ---------------------------------------------------------------------------

ael.Operation(ref.component("repo-scripts"), "compare-baseline") {
    title = "Compare a run against an envelope"
    statement = "Per gated field, compares a run report with a frozen envelope under its bands — errors exactly zero, throughput at or above the floor ratio, p99 at or below the ceiling ratio, logical bytes within its ratio — and produces the verdict, the itemized diagnostics and, on request, the markdown comparison table, all from one verdict layer so the gate and the renderer cannot disagree."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "Both documents carry the same `schema_version`; a frozen baseline is meaningless across a bump, so a mismatch is refused."
        "The pair's environment classes are known before the first band is applied."
    ]
    post = [
        "Exit 0 only when every gated field is inside its band and `errors == 0`; exit 1 on a breach; exit 2 when the envelope or the report cannot be read."
        "A class mismatch is INCOMPATIBLE, not a breach: CI hard-fails it, a local run skips the perf fields but still gates errors and logical bytes."
        "Render mode (`--render-only`) suppresses gating entirely and always exits 0, so CI can render a table for a pair the gate would fail — the render path produces no verdict and no failure."
        "Every band, verdict and prelude is computed once in the verdict layer; the die lines and the markdown rows are consumers of it, never parallel implementations."
    ]
    errors = {
        Breach = "A gated field is outside its band, or the run reported errors; exit 1 with the field and both figures."
        Incompatible = "The two environment classes differ; exit 1 in CI, a skip locally."
        SchemaMismatch = "The documents' schema versions differ; refused."
        UnreadableInput = "The envelope or the report cannot be read or parsed; exit 2."
    }
    preserves = [ref.invariant("an-envelope-is-frozen-from-one-class"), ref.invariant("a-gate-exit-code-names-the-remedy")]
}

ael.Operation(ref.component("repo-scripts"), "query-latency-gate") {
    title = "Query-latency gate"
    statement = "Compares a query-latency run report against the frozen SF0.1 envelope with the ADR-0245 bands — per-query p50 at or below the larger of 1.5× the baseline and the baseline plus a 0.5 ms floor, peak RSS at or below 1.15× — and freezes a new envelope as a worst-of-N fold of repeated runs."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "The report and the envelope name the same environment class and the same set of query ids."
    ]
    post = [
        "A per-query p50 breaching its band fails the run and names the query; a peak RSS over its ratio fails it too."
        "The absolute floor exists so a sub-millisecond query cannot be failed by jitter — the band is `max(1.5×, baseline + 0.5 ms)`, applied per query."
        "When no envelope exists yet the comparison is skipped, not passed: the freeze has to land before the gate can mean anything."
    ]
    errors = {
        BandBreach = "A query's p50 or the run's peak RSS exceeded its band."
        MissingEnvelope = "No frozen envelope for this lane; the compare reports the skip, and the gate does not read it as green."
    }
    preserves = [ref.invariant("an-envelope-is-frozen-from-one-class"), ref.invariant("a-gate-exit-code-names-the-remedy")]
    rationale = "The suite is the engine's only per-query timing signal at a fixed scale; a gate that fired on every 0.1 ms move would be turned off within a release, so the band is a ratio with an absolute floor."
}

ael.Operation(ref.component("repo-scripts"), "baseline-image-pin") {
    title = "Baseline image pins"
    statement = "Holds the baseline environment's build and run images as digest-pinned pairs with their dated tags in one file that every lane path reads, compares those pins against the registry to report drift, and refuses the 'pin without a re-freeze, re-freeze without a pin' states."
    effects = { has = ["io", "blocking"] }
    pre = ["The pin file parses: a name, a digest and a dated tag per image, with the build and run pair retrieved by name."]
    post = [
        "No other file spells an image reference: a lane that hard-codes one is the drift the file exists to prevent."
        "A pin change lands with its re-frozen envelopes in the same change, because a pin without a re-freeze leaves every compare lane INCOMPATIBLE."
        "Drift is reported per image as an issue, never auto-applied: a re-pin is deliberate."
    ]
    errors = {
        IncompatibleClass = "A pin landed without its re-freeze; every compare lane reports INCOMPATIBLE until both land."
        MalformedPin = "A pin line lacks its digest or its dated tag; refused rather than read as a floating spelling."
    }
    preserves = [ref.invariant("an-envelope-is-frozen-from-one-class")]
}

# ---------------------------------------------------------------------------
# The conformance ratchet
# ---------------------------------------------------------------------------

ael.Operation(ref.component("repo-scripts"), "spec-harness-gate") {
    title = "Spec-harness ratchet"
    statement = "Reads the spec harness's run summary, reduces it to scenario ids (the gate's baseline members only), and fails the run on a scenario `main` does not already carry as failing — the failing-id ratchet of ADR-0661 — while also writing a new baseline document on request."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "The summary parses and carries its ids; a broken summary is a refusal, not an empty set."
        "The PR run's harness revision matches the baseline's recorded revision; the baseline is pinned to it."
    ]
    post = [
        "Exit 0 only when the run's failing set is a subset of the baseline's; a newly failing scenario is red, a fixed one is a note."
        "The gate reports the counts and the status line; it never rewrites the baseline in gate mode."
        "A revision mismatch under the pin assertion is exit 2 — the comparison would be of two corpora, so it is refused instead of computed."
    ]
    errors = {
        RedRegression = "A scenario not in the baseline's failing set failed; exit 1 with the counts."
        RevisionMismatch = "The run's harness revision is not the baseline's; exit 2 under the pin assertion."
        BrokenSummary = "The summary cannot be parsed; exit 2 without a verdict."
        MissingBaseline = "No baseline document; exit 2 with the bootstrap remedy."
    }
    preserves = [ref.invariant("a-gate-exit-code-names-the-remedy")]
    rationale = "A fix-N-break-N swap has to be red or the gate measures churn; a failing-id ratchet against a machine-written baseline is the only shape that does that without an in-repo allowlist."
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("repo-scripts").operation("freeze-baseline-envelope")) {
    code = [
        impl.symbol("freeze-baseline-envelope::envelope")
        impl.symbol("freeze-baseline-envelope::check_compatible", purpose = "The class refusal before the fold.")
        impl.symbol("envelope_memory", purpose = "The memory-shape fold's min/max band.")
    ]
    verified_by = [impl.file("scripts/tests/test_freeze_baseline_envelope.py", purpose = "A single-report freeze is a freeze, so a re-pin's first envelope can land.")]
}

impl.Bind(ref.component("repo-scripts").operation("compare-baseline")) {
    code = [
        impl.symbol("compare_loadtest_verdict::Diag", purpose = "The one diagnostic vocabulary: fail, warn, mismatch.")
        impl.symbol("compare_loadtest_verdict::EnvMismatch")
        impl.symbol("compare_loadtest_verdict::p99_breach_message", purpose = "The p99 band's one message, shared by the gate and the table.")
        impl.symbol("bands")
        impl.symbol("render_file", purpose = "The markdown renderer, fed by the same verdict layer.")
        impl.symbol("loadtest_env::environment_from", purpose = "The environment class read, shared by every lane.")
    ]
    verified_by = [
        impl.symbol("CompareLoadtestTests::test_ci_hard_fails_environment_mismatch")
        impl.symbol("CompareLoadtestTests::test_local_skips_perf_on_mismatch_but_keeps_errors")
        impl.symbol("CompareLoadtestTests::test_legacy_baseline_missing_cpu_model_preserves_gating", purpose = "An older envelope without a CPU model still gates rather than silently comparing anything.")
        impl.symbol("CompareLoadtestTests::test_different_cpu_model_fails_closed_by_default")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("query-latency-gate")) {
    code = [
        impl.symbol("P50_RATIO", purpose = "The 1.5× ceiling.")
        impl.symbol("P50_FLOOR_MS", purpose = "The 0.5 ms absolute floor that keeps jitter from failing a sub-millisecond query.")
        impl.symbol("RSS_RATIO", purpose = "The 1.15× peak-RSS ceiling.")
        impl.symbol("bands")
    ]
    verified_by = [impl.file("scripts/tests/test_query_latency_gate.py", purpose = "The bands, the floor and the skip-when-unfrozen path are pinned by the script's own suite.")]
}

impl.Bind(ref.component("repo-scripts").operation("baseline-image-pin")) {
    code = [impl.file("scripts/baseline-env.sh", purpose = "The one home of the pinned pair; `--print-image build|run` is how a lane reads it.")]
    verified_by = [
        impl.file("scripts/tests/test_baseline_image_pins.sh")
        impl.file("scripts/tests/test_baseline_pin.sh")
        impl.file("scripts/tests/test_baseline_image_drift.sh")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("spec-harness-gate")) {
    code = [
        impl.symbol("spec-harness-gate::main")
        impl.symbol("Baseline::not_passing", purpose = "The baseline's failing set — the ratchet's whole comparison.")
        impl.symbol("ScenarioIds::from_summary", purpose = "The run reduced to ids; a summary that does not parse does not reduce to an empty set.")
        impl.symbol("Verdict")
    ]
    verified_by = [
        impl.symbol("ExitCodes::test_a_red_run_exits_one_with_the_counts_only")
        impl.symbol("ExitCodes::test_a_broken_summary_exits_two_without_a_verdict")
        impl.symbol("ExitCodes::test_a_missing_baseline_exits_two_with_the_bootstrap_remedy")
        impl.symbol("ExitCodes::test_a_revision_mismatch_under_the_pin_assertion_exits_two")
        impl.symbol("ExitCodes::test_a_green_run_exits_zero_with_the_table_and_status")
        impl.symbol("ExitCodes::test_mode_flags_are_mutually_exclusive", purpose = "Gate mode and writer mode cannot both be requested, so one run cannot judge and rewrite the record.")
    ]
}

impl.Bind(ref.invariant("an-envelope-is-frozen-from-one-class")) {
    verified_by = [
        impl.symbol("CompareLoadtestTests::test_ci_hard_fails_environment_mismatch")
        impl.symbol("CompareLoadtestTests::test_local_skips_perf_on_mismatch_but_keeps_errors")
        impl.symbol("CompareLoadtestTests::test_different_cpu_model_fails_closed_by_default")
        impl.file("scripts/tests/test_baseline_image_pins.sh")
    ]
}

impl.Bind(ref.invariant("a-gate-exit-code-names-the-remedy")) {
    verified_by = [
        impl.symbol("ExitCodes::test_a_broken_summary_exits_two_without_a_verdict")
        impl.symbol("ExitCodes::test_a_missing_baseline_exits_two_with_the_bootstrap_remedy")
        impl.symbol("ExitCodes::test_a_red_run_exits_one_with_the_counts_only")
        impl.symbol("PlacementRefused::test_a_fresh_changelog_is_refused", purpose = "The same separation in the changelog gate: an unreadable baseline is a refusal, not a clean diff.")
    ]
}
