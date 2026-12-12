# testing/labs — the crates that measure and the crates that only prove a seam.
#
# Four non-shipping crates. None of them is a product artifact: `publish =
# false` throughout, no release channel lists one, and the codec fixture and
# the vortex lab each exist to make a seam testable rather than to be used.
# They share one rule — a measurement that lost data or could not measure must
# fail, not report a number.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# relate-codec-fixture — the `lines` codec, the folder codec wire's e2e child.
# ---------------------------------------------------------------------------

ael.Component("relate-codec-fixture") {
    parent = ref.component("testing-harnesses")
    runtime = "subprocess"
    title = "Lines codec fixture"
    statement = "A test-only `kind: codec` extension child (ADR-0834) serving `relate-codec/1` over stdio through the wire kit: plain-text files as a `:File` / `:Line` graph, built, installed with `extension install --from` and spawned by the CLI's folder-codec end-to-end suite."
    rationale = "The codec seam needs an end-to-end consumer that is not a shipped codec: the fixture is installed, spawned and driven exactly as an installed codec child would be, so the wire, the manifest and the commit-time `check` are exercised by the same path a third-party codec would take."
    preserves = [ref.invariant("a-codec-encode-round-trips-its-decode")]
}

ael.Invariant("a-codec-encode-round-trips-its-decode") {
    category = "consistency"
    title = "A codec's encode round-trips its own decode"
    statement = "Encoding a graph writes files the same codec decodes back into that graph — an edited text, a created, renamed or deleted file, a created line and a deleted line — and every state a file encode could not write back (a non-UTF-8 text, a lone carriage return, a blank or multi-line text, a second label or property, two lines at one order, an order past the line cap) is refused as unsupported rather than encoded lossily."
    rationale = "A folder codec's whole contract is that the files are the store: a codec that encodes something it will not decode has silently dropped a commit, and the loss surfaces on the next open with no trace of where it happened."
    scope = [ref.component("relate-codec-fixture")]
}

impl.Bind(ref.component("relate-codec-fixture")) {
    owns = [impl.glob("testing/relate-codec-fixture/**")]
    code = [
        impl.symbol("LinesCodec", purpose = "The whole fixture: select, decode, encode and the commit-time `check`.")
        impl.symbol("LinesCodec::open", purpose = "The codec served through the wire kit — the same trait an installed codec child runs.")
    ]
}

impl.Bind(ref.invariant("a-codec-encode-round-trips-its-decode")) {
    verified_by = [
        impl.symbol("a_text_edit_rewrites_only_its_file", purpose = "An edit round-trips without rewriting its neighbours.")
        impl.symbol("a_created_line_gets_its_key_and_a_deleted_line_leaves_a_blank", purpose = "Line creation and deletion round-trip.")
        impl.symbol("files_are_created_renamed_and_deleted", purpose = "File-level creation, rename and deletion round-trip.")
        impl.symbol("states_the_files_cannot_hold_are_unsupported", purpose = "An unrepresentable state is refused, not encoded.")
        impl.symbol("a_file_encode_could_not_write_back_is_malformed", purpose = "The write-back refusal, named per case.")
        impl.symbol("a_check_refuses_what_encode_refuses_within_the_delta", purpose = "The commit-time `check` judges the pending delta by the same placement encode runs.")
    ]
}

# ---------------------------------------------------------------------------
# relate-codec-lab — measure every compiled codec on one graph.
# ---------------------------------------------------------------------------

ael.Component("relate-codec-lab") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Codec lab"
    statement = "A single-binary measurement harness: builds one graph from a fraud, pokec or LDBC source, then checkpoints and reloads it under every compiled snapshot codec and prints wall time and store bytes per codec, with the reload's content signature required to match the source graph's."
    rationale = "The numbers are only comparable if the rows are identical, which is why the run fails on a signature mismatch instead of publishing the time: a codec that loses data must not report a fast checkpoint. `RESULTS.md` records the last experimental run and its caveats rather than a claim."
    preserves = [ref.invariant("a-lab-run-fails-on-a-lost-row")]
}

# ---------------------------------------------------------------------------
# relate-vortex-lab — the columnar property-store measurement crate.
# ---------------------------------------------------------------------------

ael.Component("relate-vortex-lab") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Vortex property-store lab"
    statement = "The experimental in-memory columnar property-store harness: the `PropStore` seam, its sorted and unsorted arms, and one module per operation class (point, seek, filter, agg, join, sets, memory, vfs, concurrency, probe) measured against the engine's own store, plus an A/B binary."
    rationale = "ADR-0677 keeps this crate and its vortex dependency outside the root workspace — it carries a `[workspace]` root of its own, its own lock file and a `publish = false`, builds standalone in a report-only CI lane, and no published manifest, `cargo metadata`, `cargo package` or the root lock ever names the fork. The measurement is the point; nothing here is a candidate to ship without its own ADR."
    preserves = [ref.invariant("a-lab-run-fails-on-a-lost-row")]
}

ael.Invariant("a-lab-run-fails-on-a-lost-row") {
    category = "consistency"
    title = "A lab measurement that lost a row fails instead of reporting"
    statement = "Every lab run reloads what it wrote and requires the reloaded content to match the source graph's signature; a mismatch fails the run rather than publishing its timings, sizes or memory figures."
    rationale = "A measurement harness is quoted out of context the moment it prints, so its failure mode has to be a failure and not a footnote — a fast wrong number is indistinguishable from a win in a table."
    scope = [ref.component("relate-codec-lab"), ref.component("relate-vortex-lab")]
}

impl.Bind(ref.component("relate-codec-lab")) {
    owns = [impl.glob("testing/relate-codec-lab/**")]
    code = [
        impl.symbol("main", purpose = "The one binary: build the graph, run every codec, compare signatures, print the table.")
        impl.file("testing/relate-codec-lab/RESULTS.md", purpose = "The last experimental run, with its reproduction command and its caveats.")
    ]
}

impl.Bind(ref.component("relate-vortex-lab")) {
    owns = [impl.glob("testing/relate-vortex-lab/**")]
    code = [
        impl.symbol("seam::PropStore", purpose = "The property-store seam under measurement — the only interface the A/B arm compares.")
        impl.symbol("seam::Kind", purpose = "The value-kind vocabulary the sorted arm stores, so a type-generic comparison is not a string comparison.")
        impl.symbol("engine::install_codec", purpose = "The attach hook that installs the experimental store into a freshly opened database (ADR-0665).")
        impl.symbol("bench::measure", purpose = "The measurement loop and its resident/live byte accounting.")
        impl.symbol("ops::concurrency::run", purpose = "The concurrent-reader op class, the one measurement whose correctness is a race rather than a signature.")
    ]
}

# ---------------------------------------------------------------------------
# relate-agentbench — the agent output-mode A/B.
# ---------------------------------------------------------------------------

ael.Component("relate-agentbench") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Agent A/B harness"
    statement = "A headless agent harness (ADR-0404 principle 5): runs a fixed question set through `claude -p` sessions, one arm per Relate output mode injected only through a PATH wrapper, and measures the tokens the agent reads from tool output plus turns, wall time and answer correctness, rendered as a p25/median/p75 distribution table."
    rationale = "The claim that one output mode is kinder to an agent than another is unfalsifiable without a measurement of the bytes the agent actually reads. The arm is injected through the `relate` the session resolves to, so the agent never sees a flag the harness added and the measurement is of the real output."
    preserves = [ref.invariant("the-agent-never-sees-the-arm")]
}

ael.Invariant("the-agent-never-sees-the-arm") {
    category = "consistency"
    title = "The arm is invisible to the agent under test"
    statement = "Every arm differs only in the PATH wrapper the session's `relate` resolves to, each wrapper injecting exactly one output-mode flag; the prompt, the question set and the session command are identical across arms, and the baseline arm pins the pre-change default rather than the current one."
    rationale = "An arm the agent can observe — a flag in its prompt, a different tool name — measures the agent's reaction to the experiment instead of the output's effect, and pinning the baseline to the old default is what keeps the comparison meaningful after the default changes."
    scope = [ref.component("relate-agentbench")]
}

impl.Bind(ref.component("relate-agentbench")) {
    owns = [impl.glob("testing/relate-agentbench/**")]
    code = [
        impl.symbol("arms::Arm", purpose = "The arm vocabulary — the baseline's pinned default and one comparison arm per mode — and its PATH wrappers.")
        impl.symbol("harness::Bench", purpose = "Seed, run the session, measure: one arm's whole run.")
        impl.symbol("transcript::Event", purpose = "The session stream's typed contract; the token counts are read from it, not from the raw text.")
        impl.symbol("questions::Question", purpose = "The fixed question set and its correctness gate.")
        impl.symbol("report::report", purpose = "The distribution table — the whole output of a run.")
    ]
}
