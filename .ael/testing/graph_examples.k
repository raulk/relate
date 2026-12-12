# testing/relate-graph-examples — the Neo4j-docker differential suite.
#
# The one place Relate's answers are compared against another engine's on the
# same data (ADR-0144). The suite is excluded from `default-members` because it
# needs docker, network and the `relate` binary: it is run deliberately, so its
# contracts are about what a deliberate run may claim.

import ael
import ael.impl
import ael.ref

ael.Component("relate-graph-examples") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Neo4j differential suite"
    statement = "The neo4j-graph-examples differential harness: the dataset manifest, `[source,cypher]` extraction and statement classification, the sha-pinned dump/adoc cache, the Neo4j EE reference container, the real `relate pull` invocation, result normalization and comparison, the per-statement and per-pull timeboxes, and the run report."
    rationale = "ADR-0144's claim — that Relate runs a published walkthrough's queries and gets the published answers — is only testable against the engine the walkthrough was written for. Every layer here exists so that comparison is of results, not of two engines' error messages: statements the dialect cannot express are classified and skipped with a reason rather than counted as failures."
    uses = [
        ael.Use(ref.component("relate-test-support")) { purpose = "Shares the percentile rank the per-dataset timing statistics index through and the child-process wait ceremony." }
        ael.Use(ref.component("relate-datasets")) { purpose = "Resolves the committed store a dataset run opens instead of re-pulling one." }
    ]
    preserves = [ref.invariant("a-skipped-statement-carries-its-reason")]
}

ael.Invariant("a-skipped-statement-carries-its-reason") {
    category = "consistency"
    title = "A skipped statement is classified, never dropped"
    statement = "Every extracted Cypher block is classified before it runs — plain, or skipped for a named dialect reason (a `gds.`/`apoc.` namespace, a remote `LOAD CSV` URL, a parameter the walkthrough never binds) — and the classification's reason is carried into the report; a block is never silently omitted from either the run or the totals."
    rationale = "A differential suite that quietly runs 40 of 52 queries reports a pass it did not earn. Classifying first makes the denominator visible, and the reason is what lets a reviewer tell a dialect gap from a regression in the extractor."
    scope = [ref.component("relate-graph-examples")]
}

ael.Operation(ref.component("relate-graph-examples"), "run-differential-suite") {
    title = "Run one dataset differentially"
    statement = "Fetches the dataset's pinned dump and adoc, boots the Neo4j EE reference container, pulls the dump into a `relate::Database` through the real `relate pull` binary, then runs each extracted statement on both engines and compares the normalized results, recording one outcome per statement."
    effects = { has = ["io", "blocking"] }
    pre = [
        "Docker is available, `RELATE_BIN` names a built `relate` binary, and the network can reach the pinned artifacts — the run is gated on all three rather than degrading."
        "Every downloaded artifact matches its committed sha256 pin."
    ]
    post = [
        "Each statement's record names its classification and, when it ran, whether the two engines agreed: a mismatch carries both result shapes, not just a boolean."
        "Every statement and every pull page runs under a hard timebox; a child that does not answer is killed and reaped, so a hang is a recorded failure rather than a stuck suite."
        "The report renders per-dataset totals that add up to the extracted block count — skipped, failed and agreed."
    ]
    errors = {
        InfrastructureUnavailable = "Docker, `RELATE_BIN` or the network is missing; the suite reports the gate it did not clear instead of running a partial comparison."
        PullFailed = "The `relate pull` child failed; recorded as that dataset's failure with its stderr tail, so a pull break is not read as a query mismatch."
        StatementTimedOut = "A statement exceeded its timebox; that statement fails and the suite continues."
    }
    preserves = [ref.invariant("a-skipped-statement-carries-its-reason")]
}

impl.Bind(ref.component("relate-graph-examples")) {
    owns = [impl.glob("testing/relate-graph-examples/**")]
    code = [
        impl.symbol("adoc::classify", purpose = "The statement classification: plain, or skipped with one named reason.")
        impl.symbol("adoc::Classified::is_runnable", purpose = "The one predicate that decides whether a block runs.")
        impl.symbol("manifest::DATASETS", purpose = "The dataset manifest — core five, second and third waves — with each dataset's pinned artifacts.")
        impl.symbol("cache::ensure_artifact", purpose = "The sha-pinned download; a mismatched artifact refuses.")
        impl.file("testing/relate-graph-examples/src/pull.rs", purpose = "The real `relate pull` invocation — the store under test is produced by the shipped binary, not by a test-only path.")
        impl.file("testing/relate-graph-examples/src/diff.rs", purpose = "Result normalization and the differential comparison.")
        impl.symbol("timebox::run_timed", purpose = "The hard per-statement and per-pull-page budgets.")
        impl.symbol("child::wait_with_deadline", purpose = "The child-process wait, kill and reap ceremony.")
        impl.symbol("sandbox::run", purpose = "One whole sandbox run, shared by the docker-gated integration test and its A/B driver.")
        impl.symbol("record::Summary", purpose = "The per-dataset record model the report renders and the totals add up to.")
    ]
}

impl.Bind(ref.component("relate-graph-examples").operation("run-differential-suite")) {
    code = [
        impl.file("testing/relate-graph-examples/src/suite.rs", purpose = "One dataset's end-to-end differential run.")
        impl.symbol("sandbox::run")
        impl.symbol("config::env_or", purpose = "The shared env-knob policy: numeric parse-and-default, boolean flags, the dataset filter.")
    ]
}

impl.Bind(ref.invariant("a-skipped-statement-carries-its-reason")) {
    verified_by = [
        impl.symbol("dialect_prefixes_skip_with_reasons", purpose = "A dialect namespace is a skip with a reason, not a failure.")
        impl.symbol("parameterized_walkthrough_queries_skip", purpose = "An unbound parameter is classified, never run with a fabricated value.")
        impl.symbol("remote_load_csv_skip_is_word_bounded_and_dual_quoted", purpose = "The remote-URL skip is token-bounded, so a local path mentioning it is not skipped.")
        impl.symbol("classifies_plain_gds_and_apoc", purpose = "The three-way classification.")
        impl.symbol("extracts_only_cypher_blocks_with_line_ids", purpose = "The extracted set is the adoc's blocks, each with its line id.")
        impl.symbol("string_literals_do_not_misroute_classification", purpose = "A keyword inside a string literal cannot change a statement's class.")
    ]
}
