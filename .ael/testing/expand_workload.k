# testing/expand-workload — the Python workload skill.
#
# The repository's one agent skill that is *fed by* the tree and *writes back*
# an artifact: it mines the Cypher corpus and the docs for seed patterns,
# mutates them into syntactically perturbed entries, renders them as an adoc
# walkthrough, and validates a round by running every entry against Relate and,
# where the expectation is a comparator, against Neo4j.
#
# Not a crate: `testing/expand-workload` is excluded from the cargo workspace
# (no `Cargo.toml`) and is owned here for its scripts.

import ael
import ael.impl
import ael.ref

ael.Component("expand-workload") {
    parent = ref.component("testing-harnesses")
    runtime = "python_script"
    title = "Workload expansion skill"
    statement = "The `expand-workload` agent skill's scripts: corpus mining into an area/tier taxonomy (`mine_tck.py`), the micro mutation operators that turn one entry into its syntactic perturbations (`mutate_queries.py`), the `workload.jsonl` to asciidoc renderer (`workload_to_adoc.py`), the StackOverflow store builder (`build_so_store.py`), and the round validator that runs every entry against the wheel, the CLI or Neo4j and classifies its verdict (`run_workload.py`)."
    rationale = "The skill's product is evidence a reviewer can re-run: each round adds entries whose expectation was decided at generation, so the validator's job is to settle each entry — pass, fail, skip with a reason — against a server it did not build. Keeping the tooling in the testing group is what marks it as harness code rather than a shipped CLI."
    preserves = [ref.invariant("an-entry-settles-or-says-why")]
}

ael.Invariant("an-entry-settles-or-says-why") {
    category = "consistency"
    title = "Every entry settles against a named engine or is skipped with its reason"
    statement = "The round validator runs each entry against the engine the entry names (the release wheel, the CLI, or the Neo4j reference) and records one verdict — pass, fail, or skip with the reason — and a round's report is built from those records alone; an entry that could not run never counts as a pass."
    rationale = "A workload that grows by silently dropping the entries it could not execute produces a coverage claim nobody can reproduce. Recording the skip with its reason is what lets a later round pick the entry up, and it keeps the pass count honest in the same table."
    scope = [ref.component("expand-workload")]
}

ael.Operation(ref.component("expand-workload"), "validate-round") {
    title = "Validate a workload round"
    statement = "Reads a round's `workload.jsonl` and the adoc it renders to, runs every entry against the engine it names, classifies each result against the entry's declared expectation, and writes the round report: per-entry verdicts, the round's perf capture, the diff against the previous round and any protocol defects."
    effects = { has = ["io", "blocking"] }
    pre = [
        "Every entry parses and carries its attributes: the query, the engine it targets, its expectation and its provenance note."
        "The engine under test is startable — a wheel in a fresh clone store, a CLI binary, or a reachable Neo4j — and the validator refuses rather than skipping the whole round when it is not."
    ]
    post = [
        "Each entry's verdict is one of pass, fail or skip-with-reason, decided by its declared expectation and never reclassified after the fact."
        "The report's totals are derived from the per-entry records, so the round cannot claim more entries than it settled."
        "A protocol violation — a statement that hangs past the timeout, a store mutated out of order — is reported as a defect beside the verdicts, not folded into a failure count."
    ]
    errors = {
        EntryMalformed = "An entry's attributes are missing or its expectation is unreadable; refused at load, before any engine starts."
        EngineUnavailable = "The named engine cannot be started; the round fails rather than reporting every entry as skipped."
        ProtocolViolation = "A statement exceeded the timeout or the store was mutated out of order; recorded as a defect."
    }
    preserves = [ref.invariant("an-entry-settles-or-says-why")]
}

impl.Bind(ref.component("expand-workload")) {
    owns = [impl.glob("testing/expand-workload/skill/scripts/**")]
    code = [
        impl.file("testing/expand-workload/skill/scripts/run_workload.py", purpose = "The round validator: engine selection, per-entry verdict and the report.")
        impl.symbol("classify", purpose = "The one place an entry's result becomes a verdict from its declared expectation.")
        impl.symbol("protocol_violations", purpose = "The defect channel — a hang or an out-of-order store stays separate from the failure count.")
        impl.symbol("RelateWheelEngine", purpose = "The release-wheel arm: a fresh clone store per entry, so entries cannot contaminate each other.")
        impl.symbol("RelateCliEngine", purpose = "The CLI arm — the same statements through the shipped binary.")
        impl.symbol("Neo4jEngine", purpose = "The reference arm the comparator expectations are settled against.")
        impl.file("testing/expand-workload/skill/scripts/mutate_queries.py", purpose = "`OPERATORS`: the syntactic perturbation set (`flip_direction`, `opt_wrap`, `distinct`, `agg_swap`, `limit_page`, `param_lift`, `with_split`, `order_expr`).")
        impl.file("testing/expand-workload/skill/scripts/mine_tck.py", purpose = "The corpus miner — `AREA_BY_DIR`, `AREA_BY_STEM`, `WRITE_AREAS` and the scenario grammar it fills.")
        impl.file("testing/expand-workload/skill/scripts/workload_to_adoc.py", purpose = "The `workload.jsonl` renderer and its mutation notes.")
        impl.file("testing/expand-workload/skill/scripts/build_so_store.py", purpose = "The StackOverflow store builder the walkthrough entries run against.")
    ]
}

impl.Bind(ref.component("expand-workload").operation("validate-round")) {
    code = [
        impl.file("testing/expand-workload/skill/scripts/run_workload.py")
        impl.symbol("classify")
        impl.symbol("build_report", purpose = "The round report: verdicts, perf capture and the previous round's diff.")
        impl.symbol("TIMEOUT_S", purpose = "The one per-statement budget; a hang is a recorded violation, never a stuck round.")
    ]
}
