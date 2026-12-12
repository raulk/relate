# testing/relate-datasets — synthetic graphs and the loadtest binaries.
#
# The datasets crate is where a run report is born, and the report is a
# cross-group boundary: `scripts/compare-loadtest.py` and the freeze scripts
# under `scripts/` judge it against a frozen envelope under `baselines/`. That
# makes the report document and its environment class a format contract, not
# a printf.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# The report boundary (produced here and by the query-latency suite, consumed
# by the baseline gates under `scripts/`).
# ---------------------------------------------------------------------------

ael.Interface("baseline-report") {
    mechanism = "format"
    subtype = "run-report"
    compatibility = "one `schema_version` per gated field set; a comparator refuses a pair whose schema versions differ rather than diffing across a bump (ADR-0071)"
    title = "Loadtest run report and frozen envelope"
    statement = "The JSON a dataset harness writes and the frozen worst-of-N envelope a release pins: a `schema_version`, an `environment` class (build image, run image, runner label and CPU model), the workload's own fields nested under `workload`, and the gated top-level facts — throughput, p99 latency, logical bytes and error count."
    rationale = "The number and its provenance have to travel together: an ops/s figure from a different image or CPU is not a weaker claim about the same thing, it is a claim about a different thing. Carrying the class in the document is what lets the comparator fail an incomparable pair as INCOMPATIBLE instead of silently reporting a regression."
    preserves = [ref.invariant("a-baseline-compare-is-class-aware")]
}

ael.Invariant("a-baseline-compare-is-class-aware") {
    category = "consistency"
    title = "A baseline pair is compared only inside one environment class"
    statement = "A run report names its environment class — the build image digest, the run image digest, the runner label and the CPU model — and a comparison across two different classes refuses the gated fields: correctness (errors) and logical bytes still gate, throughput and p99 are reported as not comparable, and CI hard-fails on the mismatch."
    rationale = "Baseline envelopes are frozen from one container image pair and one runner class; comparing across a drift measures the host, not the change. Making the refusal explicit is what keeps a re-pin from looking like a regression and a regression from being excused as a re-pin."
    scope = [ref.component("relate-datasets"), ref.component("repo-scripts")]
}

# ---------------------------------------------------------------------------
# The crate
# ---------------------------------------------------------------------------

ael.Component("relate-datasets") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Synthetic datasets and loadtests"
    statement = "The fraud and identity graph generators with their planted patterns, the loaders that write them into a store, the loadtest / checkpoint / bulk-loadtest / memory-shape / memory-controls runners and their `-generate` producer binaries, the codec prototype, and the benchmark harness that resolves a committed store for the graph-examples suite."
    rationale = "A baseline is only a gate if the workload behind it is reproducible: a seeded generator, a fixed batch ladder and one report writer are what make two runs of the same scale comparable at all, and the binaries are what the container lanes invoke."
    implements = [ref.interface("baseline-report")]
    uses = [
        ael.Use(ref.component("relate-test-support")) { purpose = "Indexes every percentile through the one rank policy and samples the platform through the shared samplers." }
        ael.Use(ref.component("database")) { purpose = "Loads a generated graph through the public facade, so the workload exercises the same write path a user does." }
    ]
    preserves = [ref.invariant("a-baseline-compare-is-class-aware")]
}

ael.Operation(ref.component("relate-datasets"), "generate-dataset") {
    title = "Generate a synthetic dataset"
    statement = "Builds the fraud or identity graph for a configuration — scale, seed and the planted patterns the workload's correctness checks look for — as a typed graph the loader and the checkpoint runner share."
    effects = { has = ["allocates"], forbids = ["io", "unsafe"] }
    pre = ["The configuration parses: a scale factor, a seed and the pattern counts the workload names."]
    post = [
        "The same configuration yields the same graph on every run and every platform: the generator's randomness is seeded, never taken from the process."
        "The planted patterns are addressable from the graph — the correctness checks read them by the identity the generator assigned, not by searching."
        "Nothing is written: generation is in-memory and the loader owns the store."
    ]
    errors = {
        InvalidConfig = "A non-positive scale, an unparsable count or an out-of-range seed is refused before any graph is built."
    }
    preserves = [ref.invariant("a-baseline-compare-is-class-aware")]
}

ael.Operation(ref.component("relate-datasets"), "run-loadtest") {
    title = "Run a loadtest"
    statement = "Loads the generated graph through the public facade, runs the workload's use cases against it under the configured batch ladder, and writes one report: per-use-case p50/p95/p99, throughput, logical bytes, error count and the environment class."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The store is fresh or explicitly reusable; a checkpoint run continues from the loaded store rather than reloading it."
        "The environment class is known — read from the container pair and the runner — before the first sample is taken."
    ]
    post = [
        "The report names its `schema_version` and its environment class, and nests the workload's fields under `workload`."
        "Every percentile indexes through the one rank policy, so two reports never disagree about which sample p99 is."
        "A run that errored still writes a report with `errors > 0`: the comparator fails it, rather than the harness dying with no document."
    ]
    errors = {
        LoadFailed = "The store could not be written or opened; the run stops before timing, so a load failure is never reported as a latency regression."
    }
    preserves = [ref.invariant("a-baseline-compare-is-class-aware")]
}

ael.Operation(ref.component("relate-datasets"), "run-memory-shape") {
    title = "Run the memory-shape suite"
    statement = "Builds each logical shape at the configured logical size — with the requested attribute count and index mix — while the platform sampler records peak resident bytes, and reports the shape matrix's logical-versus-resident figures against the declared cap."
    effects = { has = ["io", "blocking", "allocates"] }
    pre = [
        "The memory cap is set and the platform sampler is available; a platform without the sampler is refused rather than silently reporting no measurement."
    ]
    post = [
        "Each shape reports its logical size, the resident peak it reached and the cap it was measured under, so the figure is reproducible from the report alone."
        "The suite is excluded from the CI compare set: the freeze workflow and the local target remain, and no lane silently starts gating on it."
    ]
    errors = {
        SamplerUnavailable = "The platform's resident-memory sampler is missing; refused at preflight, never replaced with a zero."
    }
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-datasets")) {
    owns = [impl.glob("testing/relate-datasets/**")]
    code = [
        impl.symbol("fraud::generate", purpose = "The fraud graph and its planted patterns.")
        impl.symbol("identity::generate", purpose = "The identity graph: users, groups, roles, permissions, apps, devices, grants.")
        impl.symbol("loadtest::run_fraud", purpose = "The fraud loadtest runner behind the `fraud-loadtest` binary.")
        impl.symbol("loadtest::run_identity", purpose = "The identity loadtest runner behind the `identity-loadtest` binary.")
        impl.symbol("checkpoint::run", purpose = "The checkpoint lane: load, checkpoint, reload and report.")
        impl.symbol("bulk::run_bulk", purpose = "The bulk-loadtest runner and its documented batch ladder.")
        impl.symbol("memory_shape::run", purpose = "The memory-shape suite and its cap.")
        impl.symbol("CaseReport", purpose = "The memory-controls scenario matrix behind the frozen envelope.")
        impl.symbol("report::Rank", purpose = "The two rank policies: the canonical one and the frozen-envelope index `baselines/` was published against.")
        impl.symbol("report::write_report", purpose = "The one place a report becomes pretty JSON on disk or as a body.")
        impl.symbol("harness::resolve_stores", purpose = "Resolves the committed store a graph-examples dataset run opens.")
        impl.symbol("ServeChild", purpose = "The child-process lifecycle the Bolt/HTTP lanes drive.")
        impl.symbol("shapes::fill::FillCursor", purpose = "The ring/fanout/dense/ladder shape emitter — the memory-shape and RSS matrix's one statement generator.")
    ]
}

impl.Bind(ref.component("relate-datasets").operation("generate-dataset")) {
    code = [
        impl.symbol("fraud::FraudConfig")
        impl.symbol("identity::IdentityConfig")
        impl.symbol("identity::IdentityPlanted", purpose = "The addressable planted patterns the correctness checks read by identity.")
    ]
}

impl.Bind(ref.component("relate-datasets").operation("run-loadtest")) {
    code = [
        impl.symbol("loadtest::LoadtestConfig")
        impl.symbol("LoadtestReport")
        impl.symbol("report::write_report")
        impl.symbol("report::Rank", purpose = "The pre-canonical index the committed envelopes were published with — kept as its own policy so a frozen baseline is not quietly reindexed.")
    ]
}

impl.Bind(ref.component("relate-datasets").operation("run-memory-shape")) {
    code = [
        impl.symbol("memory_shape::run")
        impl.symbol("memory::require_sampling_available", purpose = "The preflight that refuses a platform with no resident-memory sampler.")
    ]
}

impl.Bind(ref.interface("baseline-report")) {
    code = [
        impl.symbol("LoadtestReport", purpose = "The document: schema version, environment class, workload fields and the gated top-level facts.")
        impl.symbol("report::write_report", purpose = "The one writer, so the gate and the markdown renderer read the same shape.")
    ]
}
