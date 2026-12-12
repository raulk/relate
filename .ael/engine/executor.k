# relate-executor — the live graph and the query engine.
#
# R3: MVCC visibility, a lock-free snapshot-pin table, the write overlay, the
# streaming operator pipeline and incremental version GC all meet here, and a
# clean-looking PR can pass every unit test while breaking one of them.

import ael
import ael.impl
import ael.ref

ael.Component("relate-executor") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Query engine and live graph"
    statement = "Executes a LogicalPlan against a pinned snapshot over the live MVCC graph: typed per-node adjacency, lazy label/equality/prefix/trigram postings, a pull stream of bounded row batches between operators, the private write overlay, and incremental version GC."
    rationale = "One crate owns the graph layout and the operator pipeline because the two are one contract: an operator that is allowed to materialize an unbounded intermediate result, or a layout that lets a reader see an uncommitted version, cannot be fixed from the other side."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Configuration, limits, cancellation, memory accounting and namespace facts for every execution." }
        ael.Use(ref.component("relate-model")) { purpose = "Produces the values a statement returns and materializes entities at the public boundary." }
        ael.Use(ref.component("relate-error")) { purpose = "Reports typed execution failures with their class." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned folded function names for registry lookup." }
        ael.Use(ref.component("relate-catalog")) { purpose = "Label, relationship-type and property-key interning shared with storage." }
        ael.Use(ref.component("relate-parser")) { purpose = "Reads statement text for the few operators that re-parse a fragment." }
        ael.Use(ref.component("relate-ir")) { purpose = "Consumes the planner IR used as the executor's algebraic form." }
        ael.Use(ref.component("relate-front")) { purpose = "Re-lowers a statement fragment into IR for subquery-shaped operators." }
        ael.Use(ref.component("relate-planner")) { purpose = "Consumes the LogicalPlan and the expression bindings the planner produced, and asks it whether a plan carries IN TRANSACTIONS." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "Implements the shared query-engine, write-engine and graph-export contracts a write engine talks to." }
        ael.Use(ref.component("relate-ontology")) { purpose = "Validates a write against the store's ontology and graph type before it is admitted." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-storage")) { reason = "A query engine owns execution; durability is the write engine's. Reaching into the storage toolkit makes the engine's error and lifecycle depend on a codec, which is the R8 inversion the boundary check refuses.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-write-local")) { reason = "The direction is write-engine to query-engine through relate-engine-api, never the reverse; an executor importing the local write engine closes the cycle." }
    ]
    preserves = [
        ref.invariant("snapshot-visibility")
        ref.invariant("bounded-streaming")
        ref.invariant("pin-table-bounded")
        ref.invariant("no-silent-write-retry")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-executor"), "live-graph") {
    form = "store"
    persistence = "memory"
    access = "shared_read"
    concurrency = "mvcc"
    consistency = "snapshot: a reader pins a timestamp and sees every version visible at it"
    title = "Live MVCC graph"
    statement = "The committed graph: per-node interned label ids and compact property lists, per-node typed adjacency chunks (interned type id to a sorted hop vector), and a version chain per element carrying xmin/xmax."
    rationale = "Records are interned and adjacency is per (node, type) so an expand walks one partition and a label scan walks one posting list; versions are chained so a delete is an xmax stamp rather than a hole punched into a shared list."
    preserves = [ref.invariant("snapshot-visibility")]
}

ael.State(ref.component("relate-executor"), "snapshot-pins") {
    form = "pool"
    persistence = "memory"
    access = "shared_write"
    concurrency = "atomic"
    consistency = "linearizable per slot; lock-free claim with a bounded retry budget"
    invalidation = "A slot is released when its reader drops the pin; GC's horizon is the minimum live pin."
    title = "Snapshot pin table"
    statement = "A process-wide table of 256 atomic slots holding the snapshot timestamp each in-flight statement reads at."
    rationale = "Readers must not take a database RwLock — a lock there serializes reads against a commit — so the snapshot timestamp lives in an atomic slot and GC reads the minimum rather than stopping readers."
    preserves = [ref.invariant("pin-table-bounded")]
}

ael.State(ref.component("relate-executor"), "write-overlay") {
    form = "store"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Read-your-own-writes inside one statement or transaction; discarded on abort."
    title = "Write overlay"
    statement = "A statement's private WriteScratch over the pinned snapshot: tentative versions and redo operations, with MATCH reading overlay first and then the snapshot."
    rationale = "Executing against a cloned graph would be one allocation per statement; executing against the shared graph would publish unlogged state. An overlay is neither."
    preserves = [ref.invariant("snapshot-visibility")]
}

# ---------------------------------------------------------------------------
# Operations — the two boundaries a future PR is most likely to break.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-executor"), "execute-plan") {
    title = "Execute a plan"
    statement = "Runs a LogicalPlan against a graph view (pinned snapshot, plus the caller's overlay for a write) and returns the result rows plus, for a write, the physical redo the overlay accumulated."
    calls = [
        ref.component("relate-executor").operation("pin-snapshot")
        ref.component("relate-executor").operation("stream-rows")
    ]
    reads = [ref.component("relate-executor").state("live-graph")]
    writes = [ref.component("relate-executor").state("write-overlay")]
    effects = ["allocates"]
    pre = ["The caller holds a snapshot pin and, for a write, a commit ticket from the commit gate."]
    post = [
        "Between operators the result is a pull stream of rows or bounded batches; no intermediate operator accumulates a Vec that grows with the input."
        "Only declared breakers (unlimited sort, collect, percentiles, a distinct set, a join build side) retain state proportional to input, and each charges it against a workspace budget."
        "A write that fails leaves the overlay to be aborted; nothing it touched is visible to any other reader."
    ]
    errors = {
        Capacity = "A growing intermediate result that would exceed a charged budget is refused before it is built."
        Conflict = "A statement admitted through the commit gate whose write set overlaps a concurrent commit returns write-write conflict; the overlay is dropped."
    }
    preserves = [ref.invariant("bounded-streaming"), ref.invariant("snapshot-visibility")]
}

ael.Operation(ref.component("relate-executor"), "pin-snapshot") {
    title = "Pin a snapshot"
    statement = "Claims a slot in the pin table for the caller's snapshot timestamp, retrying within a bounded budget, and returns a pin that keeps that version alive until it is dropped."
    writes = [ref.component("relate-executor").state("snapshot-pins")]
    effects = { forbids = ["blocking"] }
    post = [
        "The pin is claimed while the caller holds the store's publication read guard, so a graph swap cannot interleave between the visibility check and the replace."
        "A full table after the retry budget fails with the typed snapshot-pin error naming the table size, never a silent wait."
    ]
    preserves = [ref.invariant("pin-table-bounded")]
}

ael.Operation(ref.component("relate-executor"), "apply-redo") {
    title = "Apply redo"
    statement = "Installs a committed group of physical redo operations onto the live graph at the group's commit timestamp, creating the new version and stamping the superseded one, then updating postings and adjacency."
    writes = [ref.component("relate-executor").state("live-graph")]
    effects = ["allocates"]
    pre = ["The redo group has already been appended to the WAL and assigned its commit timestamp; it is never applied from an unsynced tentative state."]
    post = [
        "Every applied version is visible to a pin at or after the group's timestamp and invisible to an earlier one."
        "Postings stay a superset: a delete stamps the version, it does not remove the id from a shared list."
    ]
    preserves = [ref.invariant("snapshot-visibility")]
}

ael.Operation(ref.component("relate-executor"), "stream-rows") {
    title = "Stream rows between operators"
    statement = "Feeds each operator's output to its consumer as a pull stream of rows or of bounded batches, folding where the consumer declares it can fold."
    post = [
        "A generated UNWIND feed is never materialized into a consumer that can fold: the follower's own once-resolved bounds decide fold against collect."
        "Only the final page, a small closed result (catalog listing, procedure output) or a declared breaker may be held whole."
    ]
    effects = { forbids = ["io"] }
    preserves = [ref.invariant("bounded-streaming")]
}

ael.Operation(ref.component("relate-executor"), "collect-versions") {
    title = "Collect dead versions"
    statement = "Drops version-chain entries whose xmax is at or below the GC horizon — the minimum live snapshot pin — reclaiming property payloads without rebuilding the graph or taking an exclusive lock."
    writes = [ref.component("relate-executor").state("live-graph")]
    reads = [ref.component("relate-executor").state("snapshot-pins")]
    pre = ["A checkpoint has completed and its dump has drained the readers it needed."]
    post = [
        "No version a live pin can still see is dropped."
        "GC is incremental per element; it does not stop the world or rebuild indexes."
    ]
    preserves = [ref.invariant("snapshot-visibility")]
}

ael.Operation(ref.component("relate-executor"), "adopt-checkpoint-theater") {
    title = "Adopt a checkpoint's catalog image"
    statement = "Installs the catalog image a checkpoint recorded — graph type, constraints, indexes and their enforcement state — so a freshly materialized graph carries the same admission rules the recorded one did."
    writes = [ref.component("relate-executor").state("live-graph")]
    pre = ["The checkpoint's own identity has been verified against the store's manifest."]
    errors = {
        TheaterMismatch = "A catalog image that does not match the checkpointed state fails the open, naming what drifted; it is never partially installed."
    }
}

# ---------------------------------------------------------------------------
# Invariants — subsystem-local, single-component scope.
# ---------------------------------------------------------------------------

ael.Invariant("snapshot-visibility") {
    category = "consistency"
    title = "A reader sees exactly its snapshot's versions"
    statement = "A version is visible to a reader pinned at snapshot_ts exactly when xmin <= snapshot_ts and (xmax == 0 or xmax > snapshot_ts); a write's overlay is visible only to that write."
    rationale = "Postings and adjacency lists are deliberately a superset, so visibility is decided at read time by one predicate; a second place that filters versions makes the two disagree and a deleted edge reappears."
    scope = [ref.component("relate-executor")]
}

ael.Measure("row-batch-size") {
    scope = [ref.component("relate-executor")]
    unit = "rows"
    title = "Row-batch size"
    statement = "The upper bound on rows in one batch crossing an operator boundary, asserted at compaction."
}

ael.Invariant("bounded-streaming") {
    category = "budget"
    title = "No operator accumulates an unbounded result"
    statement = "The boundary between operators is a pull stream of rows or of batches bounded by a small constant; only a declared breaker may hold state proportional to its input, and each charges that state against a budget."
    rationale = "An operator that collects its input passes every unit test and then turns a 2M-row window into an out-of-memory kill under the pool it was supposed to be admitted into."
    scope = [ref.component("relate-executor")]
    bounds = [
        ael.Bound { measure = ref.measure("row-batch-size"), op = "<=", limit = 1024, workload = "any operator boundary" }
    ]
}

ael.Invariant("pin-table-bounded") {
    category = "budget"
    title = "Concurrent readers are bounded by the pin table"
    statement = "At most 256 statements across the whole process hold a snapshot pin at once, and a statement that cannot claim a slot within the retry budget fails with a typed error instead of waiting."
    rationale = "An unbounded pin table is unbounded retained version state, and a blocking claim turns a busy process into a hang a caller cannot diagnose."
    scope = [ref.component("relate-executor")]
}

impl.Bind(ref.component("relate-executor")) {
    owns = [impl.glob("relate/relate-executor/**")]
    code = [
        impl.symbol("Graph::apply_redo", purpose = "The only place committed redo becomes visible state.")
        impl.symbol("Graph::pin_now", purpose = "The lock-free snapshot claim every read and write takes.")
        impl.symbol("Graph::gc_horizon", purpose = "The minimum live pin; the one input to version reclamation.")
        impl.symbol("ExecGraph", purpose = "The read/write view an operator executes against; the overlay is reached only through it.")
    ]
}

impl.Bind(ref.invariant("snapshot-visibility")) {
    verified_by = [
        impl.symbol("reopening_a_checkpointed_store_keeps_the_folded_chunks", file = "relate/relate/tests/integration/sealed_adjacency_reopen.rs")
        impl.symbol("read_only_does_not_trim_a_torn_wal_tail", file = "relate/relate/tests/integration/read_only.rs")
    ]
}

impl.Bind(ref.measure("row-batch-size")) {
    verified_by = [
        impl.symbol("streaming_all_nodes_scan_bounds_limit_db_hits_and_matches_walker")
        impl.symbol("selection_mask_empty_and_all_set", file = "relate/relate-executor/src/eval/bytecode/tests.rs")
    ]
}

impl.Bind(ref.invariant("bounded-streaming")) {
    verified_by = [
        impl.symbol("an_unwind_feed_streams_into_the_window_whatever_the_input_count", file = "relate/relate/tests/integration/order_by_top_k_bounds.rs")
        impl.symbol("a_match_fed_window_holds_only_its_page", file = "relate/relate/tests/integration/order_by_top_k_bounds.rs")
    ]
}
