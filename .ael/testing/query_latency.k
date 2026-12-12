# testing/relate-query-latency — the timed query suite.
#
# The suite answers two questions per query: how long did it take, and was the
# answer right. Both are contracts — the timing feeds a frozen envelope under
# `baselines/`, and the answer check is what stops a fast wrong plan from
# reading as an optimization. Neither is a benchmark in the "roughly this
# fast" sense: a run produces a report a comparator can gate on.

import ael
import ael.impl
import ael.ref

ael.Component("relate-query-latency") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Query latency suite"
    statement = "The graph-benchmark-ldbc query suite at its pinned scale factors: the workload files and their parameter literals, the index scripts, the answer oracle and its comparison rules, the per-query runner with its watchdog, the sampler-backed profiler, and the report the envelope comparator reads — plus the corpus lanes (fraud, pathdb, snbbi, ukrailway, equijoin, aggstress, nested bodies) and the shape matrix."
    rationale = "Latency without an answer check measures how fast the engine returns something; an envelope without a fixed workload measures the machine. Pinning the queries, their literals and their expected rows in the crate is what lets one p50 in one report mean the same thing as the p50 it is compared against."
    implements = [ref.interface("baseline-report")]
    uses = [
        ael.Use(ref.component("relate-test-support")) { purpose = "Fetches the pinned data sets fail-closed and shares the rank policy the report's percentiles index through." }
        ael.Use(ref.component("database")) { purpose = "Opens a store and runs the statements through the public facade, so a measured query is the query a user writes." }
    ]
    preserves = [ref.invariant("a-timed-query-is-also-answer-checked")]
}

ael.Invariant("a-timed-query-is-also-answer-checked") {
    category = "consistency"
    title = "A timed query's answer is checked, never only its clock"
    statement = "Every executed query in a timed lane is compared with its recorded expected answer before its timing is published: an order-sensitive answer compares as a list row by row, any other as a multiset of each row's `(column, value)` pairs, values compare by type and value so an integer never equals a boolean or a float, and the column names must match exactly."
    rationale = "The failure this prevents is the one that looks like a win: a plan change that returns a cheap wrong answer lowers p50 and passes every timing band. Comparison rules are upstream's, minus the Python `==` that would let `True == 1`, so a suite that greens upstream's corpus still fails a locally-typed mismatch."
    scope = [ref.component("relate-query-latency")]
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-query-latency"), "run-suite") {
    title = "Run the timed suite"
    statement = "Fetches and loads the pinned data set, applies the workload's index script, then runs each selected query a warm-up pass and a timed pass under a per-query watchdog, checks every answer against the oracle, and writes one report carrying the environment class, per-query p50 and the process's peak RSS."
    effects = { has = ["io", "blocking", "allocates"] }
    pre = [
        "The data set is present or fetchable and matches its committed sha256 pin."
        "The workload files parse: each query's statement, its parameter literals, its index script and its expected answer."
    ]
    post = [
        "A published p50 belongs to a query whose answer was checked first; a mismatched answer fails the run instead of being timed away."
        "The report names its schema and its environment class, so the comparator can refuse an incomparable pair instead of gating on it."
        "The watchdog arms per query and disarms on completion: one runaway query fails its own entry, not the whole suite as a hang."
    ]
    errors = {
        AnswerMismatch = "The executed rows differ from the oracle's under the comparison rules; the run fails naming the query and the differing rows."
        DataSetPinMismatch = "The data set's sha256 differs from its pin; the fetch refuses and names the data set."
        WatchdogExpired = "The query exceeded its per-query budget; reported as that query's outcome, not as a stall."
    }
    preserves = [ref.invariant("a-timed-query-is-also-answer-checked"), ref.invariant("a-baseline-compare-is-class-aware")]
}

ael.Operation(ref.component("relate-query-latency"), "profile-query") {
    title = "Profile one query"
    statement = "Runs one query in a timed loop with the in-process sampler armed and writes the sampled stacks — collapsed, folded and the per-group `top` rendering — beside the loop statistics, so an optimization starts from frames attributed to a crate rather than from a guess."
    effects = { has = ["io", "blocking", "allocates"] }
    pre = ["The in-process sampler is available on this platform and built in; a build without it refuses instead of reporting an empty profile."]
    post = [
        "Frames are attributed by source file when the line tables name one, else by symbol name, so an inlined frame is counted under its real crate rather than dropped."
        "The loop statistics (iterations, per-iteration time, sample count) travel with the stacks, so a profile of a query that never ran is not readable as a profile of a fast one."
    ]
    errors = {
        SamplerUnavailable = "The build or platform has no in-process sampler; refused with that reason rather than writing an empty profile."
    }
    rationale = "The documented loop is one hypothesis per change with the full suite re-run afterwards; a profile that cannot name the crate a frame belongs to turns that loop into guesswork."
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-query-latency")) {
    owns = [impl.glob("testing/relate-query-latency/**")]
    code = [
        impl.symbol("answers::compare", purpose = "The one answer comparison: order-sensitive list equality, otherwise multiset, strictly typed.")
        impl.symbol("answers::Norm", purpose = "The value reduction the comparison sees — a float keeps its bit pattern, a non-JSON value never equals an expected one.")
        impl.symbol("workload::Query", purpose = "One workload entry: statement, literals, index script and expected answer.")
        impl.symbol("workload::IndexScript", purpose = "The index set a query is measured under, so a p50 cannot silently move when the index profile changes.")
        impl.symbol("run::QueryOutcome", purpose = "One query's outcome: status, stats and the answer verdict.")
        impl.symbol("run::Watchdog", purpose = "The per-query budget that turns a runaway query into that query's failure.")
        impl.symbol("suite::run_suite", purpose = "The suite entry point the `query-latency` binary and the CI lane drive.")
        impl.symbol("profile::profile", purpose = "The sampled profile behind `--sample` (ADR-0244).")
        impl.symbol("fetch::ensure_dataset", purpose = "The pinned data-set fetch; a mismatched sha256 refuses.")
        impl.symbol("report::Report", purpose = "The report document the envelope comparator reads.")
        impl.symbol("shape::Cell", purpose = "One cell of the plan-shape matrix: starts, hops, typing, topology, direction and consumer.")
        impl.symbol("cli::PokecArgs", purpose = "The pokec-shaped suite's argument surface.")
    ]
}

impl.Bind(ref.component("relate-query-latency").operation("run-suite")) {
    code = [
        impl.symbol("suite::run_suite")
        impl.symbol("run::run_query")
        impl.symbol("answers::compare")
    ]
    verified_by = [impl.symbol("each_lanes_default_timeout_reads_its_own_facts", purpose = "Each lane's budget is its own fact, not a shared default.")]
}

impl.Bind(ref.invariant("a-timed-query-is-also-answer-checked")) {
    verified_by = [
        impl.symbol("integer_never_equals_bool_or_float", purpose = "The type strictness upstream's Python `==` would have hidden.")
        impl.symbol("column_names_must_match", purpose = "A renamed column is a different answer.")
        impl.symbol("unordered_answers_compare_as_multisets", purpose = "The default comparison is a multiset, so an ordering change is not a regression.")
        impl.symbol("order_sensitive_answers_compare_as_lists", purpose = "An ordered answer stays ordered.")
        impl.symbol("nested_values_compare_structurally", purpose = "Nested lists and maps compare structurally, not by debug text.")
        impl.symbol("empty_answers_match_only_empty_results", purpose = "An empty oracle cannot be satisfied by any non-empty result.")
        impl.symbol("diff_checks_one_executed_result", purpose = "The comparison judges exactly one executed result — no aggregation across retries.")
    ]
}
