# relate — the Database facade.
#
# R3: commit admission, group commit, the commit gate, read-only and follower
# modes, the memory and workspace caps, and the open-time codec/format gates
# all meet in this crate. Every public Rust entry point a host embeds lives
# here.

import ael
import ael.impl
import ael.ref

ael.Component("database") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Database facade"
    statement = "The public `relate::Database`: open in writable, read-only, follower or ephemeral mode, connect, execute a statement or a transaction, checkpoint, clone and publish, with the commit path that admits a write against the WAL's serialization point, enforces commit-time uniqueness, forms commit groups and applies the group."
    rationale = "One facade is the embedding contract. It is also the only crate that may hold all four of the engine's hard problems at once — commit admission, the commit gate a folder codec occupies, the snapshot-pin budget, and the mode a store was opened in — so a change here is where a clean-looking diff can break durability, admission or isolation without touching the codec."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Configuration, limits, cancellation, namespaces and the preview set an open resolves." }
        ael.Use(ref.component("relate-model")) { purpose = "Result rows and typed values returned to the caller." }
        ael.Use(ref.component("relate-error")) { purpose = "The engine error a caller receives, with its class." }
        ael.Use(ref.component("relate-parser")) { purpose = "Parses a statement before the connection dispatches it." }
        ael.Use(ref.component("relate-splitter")) { purpose = "Splits a script into statements for `execute_script` and the REPL." }
        ael.Use(ref.component("relate-front")) { purpose = "Lowers a parsed statement to IR for the connection's plan cache and EXPLAIN." }
        ael.Use(ref.component("relate-ir")) { purpose = "Carries the algebraic statement form the plan cache keys on." }
        ael.Use(ref.component("relate-planner")) { purpose = "Plans, caches plans and classifies a statement's query type." }
        ael.Use(ref.component("relate-catalog")) { purpose = "Reports the catalog entries SHOW-shaped statements and the schema mirror need." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned names in the plan-byte and plan-footprint reports." }
        ael.Use(ref.component("relate-executor")) { purpose = "Executes on the pinned graph plus the statement's write overlay, and applies every committed group to the live graph." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "Binds the shared engine contracts the facade composes over." }
        ael.Use(ref.component("relate-storage")) { purpose = "The store, the WAL, the codecs and the container the facade opens and publishes through." }
        ael.Use(ref.component("relate-write-local")) { purpose = "The concrete durability-owning engine the facade drives." }
        ael.Use(ref.component("relate-ontology")) { purpose = "The committed ontology document and the graph-type admission a write is checked against." }
    ]
    satisfies = [ref.requirement("one-artifact-embedding"), ref.requirement("tck-language-floor")]
    preserves = [
        ref.invariant("wal-is-the-serialization-point")
        ref.invariant("no-silent-write-retry")
        ref.invariant("durable-before-ack")
        ref.invariant("namespace-set-is-fixed")
        ref.invariant("commit-gate-holds-across-admission")
        ref.invariant("read-only-never-writes")
    ]
}

# ---------------------------------------------------------------------------
# State.
# ---------------------------------------------------------------------------

ael.State(ref.component("database"), "commit-gate") {
    form = "model"
    persistence = "memory"
    access = "shared_write"
    concurrency = "mutex"
    consistency = "A ticket is entered before the pin and held through the WAL append, so the state a folder codec validated is the state that lands."
    title = "Commit gate"
    statement = "The admission turn a commit takes: unchecked for a codec that does not check, and a serialized turn for a folder store whose codec refuses at commit (the markdown vault's label and implicit-key guards)."
    rationale = "A codec that validates the graph before a write must validate against the state that will exist after it; taking the turn before the pin and holding it through the append is what makes 'validated' and 'landed' the same state."
    preserves = [ref.invariant("commit-gate-holds-across-admission")]
}

ael.State(ref.component("database"), "shared-runtime") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "rwlock"
    consistency = "One publication read guard covers a graph version; a write guard is taken only to swap the graph or replace it on reload."
    title = "Shared runtime"
    statement = "The process-wide state behind a Database: the graph cell and its pin table, the WAL and its write lock, the commit gate, the next-id allocators, the plan cache, the workspace ledger, the health flag and the stop signal for the timer threads."
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("database"), "open") {
    interface = ref.interface("snapshot-manifest")
    title = "Open a store"
    statement = "Resolves every boot knob, takes the store's mode lock, installs the codec (built-in or provider), materializes the snapshot and replays the WAL, resolves the preview set, verifies the schema mirror, and starts the checkpoint and durability timers the mode allows."
    calls = [
        ref.component("relate-storage").operation("open-store")
        ref.component("relate-core").operation("resolve-preview-set")
    ]
    reads = [ref.component("relate-core").state("preview-registry"), ref.component("relate-core").state("namespace-table")]
    effects = ["io", "blocking"]
    pre = ["No other process holds a writer on this store unless the caller asked for read-only or follower mode."]
    post = [
        "A store opened read-only creates nothing, writes nothing and trims nothing."
        "A follower opens without taking the writer lock and refuses to accept a local write."
        "`:memory:` uses the same WAL and store types in process; its automatic checkpoints recycle without a dump."
        "A build without the parquet feature refuses a parquet store instead of falling back to another codec."
    ]
    errors = {
        StorageError = "A foreign engine's files, a mixed payload, a drifted schema mirror or an unknown format version fails the open naming the file."
        AuthModeError = "A malformed auth value is a loud startup error, never a silent fall-back to no authentication."
    }
    preserves = [ref.invariant("read-only-never-writes"), ref.invariant("namespace-set-is-fixed")]
}

ael.Operation(ref.component("database"), "commit-statement") {
    title = "Commit a statement"
    statement = "Enters the commit gate, pins the snapshot under the publication read guard, executes on a fresh write overlay, admits the resulting redo against commit-time uniqueness and the logical capacity cap, appends the group to the WAL — the serialization point that assigns the commit timestamp — barriers it under full durability, applies it to the live graph, then releases the workspace and checks store health."
    calls = [
        ref.component("relate-executor").operation("execute-plan")
        ref.component("relate-executor").operation("apply-redo")
        ref.component("relate-storage").operation("append-commit")
        ref.component("relate-write-local").operation("commit")
    ]
    writes = [ref.component("database").state("commit-gate")]
    effects = ["io", "allocates"]
    pre = [
        "The store is writable and healthy; a read-only or follower mode refuses before any work."
        "The statement has been planned and its query type is classified."
    ]
    post = [
        "The commit timestamp returned is the one the WAL boundary assigned; it doubles as the statement's bookmark."
        "A rejected commit leaves the overlay discarded and no trace in the WAL."
        "An independent waiting append may share the group's single durability barrier; the acknowledgement still follows the barrier under full."
        "The result stays resident until the surface consumes it: the reservation is taken before the WAL boundary so a committed write never turns into a retryable token-limit error."
    ]
    errors = {
        Conflict = "A write-write overlap or a commit-time uniqueness rejection returns Error::Conflict with no retry; the loser's ops are discarded and a retried statement sees the winner."
        Capacity = "A write that would exceed the logical graph size limit fails at WAL append; DELETE and a shrinking SET stay allowed."
        StorageError = "A failed append or barrier is sticky on the store: later writes and explicit checkpoints report the same error until reopen."
        CommitRefused = "A folder codec's commit-time check refuses the commit (missing label, colliding implicit key, reserved name) with a typed refusal before the WAL append."
    }
    preserves = [
        ref.invariant("wal-is-the-serialization-point")
        ref.invariant("no-silent-write-retry")
        ref.invariant("durable-before-ack")
        ref.invariant("commit-gate-holds-across-admission")
    ]
}

ael.Operation(ref.component("database"), "checkpoint") {
    interface = ref.interface("snapshot-manifest")
    title = "Checkpoint"
    statement = "Takes the checkpoint busy flag, freezes the pin, the snapshot pin and the store image under the publication write guard, dumps from that cut while commits proceed, publishes the new generation, then recycles segments and collects dead versions."
    calls = [
        ref.component("relate-storage").operation("dump-checkpoint")
        ref.component("relate-storage").operation("publish-snapshot")
        ref.component("relate-storage").operation("recycle-segments")
        ref.component("relate-executor").operation("collect-versions")
    ]
    reads = [ref.component("relate-executor").state("snapshot-pins")]
    effects = ["io", "blocking"]
    post = [
        "An explicit checkpoint waits until the snapshot is on disk; an automatic one does not hold the WAL mutex for the dump."
        "The dirty id set is taken at the cut, not cleared after the dump."
        "`:memory:` automatic checkpoints recycle without creating OS files; an explicit one still writes an in-process snapshot."
    ]
    preserves = [ref.invariant("checkpoint-publish-is-atomic")]
}

ael.Operation(ref.component("database"), "connect") {
    title = "Connect"
    statement = "Binds a Connection to one listed namespace of the store, with its access mode, principal, statement timeout and cancellation signal."
    reads = [ref.component("relate-core").state("namespace-table")]
    post = [
        "An unknown namespace fails 42N00; the hidden namespace is never connectable."
        "A read-only connection refuses a write inside an explicit transaction at the statement, not at commit."
    ]
    preserves = [ref.invariant("namespace-set-is-fixed")]
}

ael.Operation(ref.component("database"), "follow") {
    title = "Follow a store"
    statement = "In follower mode, polls the writer's WAL, applies newly committed groups locally, and on a gap either reloads the store or yields for reopen according to the gap policy."
    calls = [ref.component("relate-executor").operation("apply-redo")]
    reads = [ref.component("relate-storage").state("wal-segments")]
    effects = ["io", "blocking"]
    post = [
        "A follower never accepts a local write."
        "A partial apply is recovered rather than left half-applied."
        "A reload swaps the graph under the publication write guard only when no snapshot is pinned."
    ]
    errors = {
        Conflict = "A follower whose writer trimmed past its cursor takes the configured FollowGapPolicy — reload or yield — and never silently skips commits."
    }
    preserves = [ref.invariant("snapshot-visibility")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("commit-gate-holds-across-admission") {
    category = "consistency"
    title = "A commit's gate turn spans its own admission"
    statement = "The commit gate is entered before the snapshot pin and released only after the WAL append, so a codec check that validated the graph is always validating the state the commit lands on."
    rationale = "Taking the turn after the pin lets another commit land between validation and append, and the codec's refusal becomes a check of a graph the write never saw."
    scope = [ref.component("database")]
}

ael.Invariant("read-only-never-writes") {
    category = "safety"
    title = "A read-only open writes nothing"
    statement = "Opening read-only creates no file, writes no sidecar, rewrites no legacy encoding and trims no torn WAL tail; a write is refused at the statement."
    rationale = "A reader that performs housekeeping behind the caller's back corrupts a store that a live writer — or a copy being moved between machines — simultaneously owns."
    scope = [ref.component("database")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("database"), "durability-mode") {
    set_at = "boot"
    values = ["full", "everysecond", "snapshot"]
    default = "full"
    title = "Durability mode"
    statement = "Selects the commit durability boundary: barrier before acknowledgement, a background barrier roughly once per second, or only a completed checkpoint."
    rationale = "The tier is explicit because the default must stay honest: an embedded caller's write is durable unless it said otherwise, at open, once."
}

ael.Config(ref.component("database"), "open-mode") {
    set_at = "boot"
    values = ["Writable", "ReadOnly", "Follow", "Ephemeral"]
    default = "Writable"
    title = "Open mode"
    statement = "Selects whether the store is writable, read-only, followed from another writer, or ephemeral in memory."
    rationale = "The mode decides the store lock, the timer set, the write admission and the checkpoint behaviour, so it cannot change after open."
}

ael.Config(ref.component("database"), "logical-graph-size-limit") {
    set_at = "boot"
    title = "Logical graph size limit"
    statement = "An optional cap on the live graph and data-dependent index bytes, in bytes; unset or zero is unlimited."
    rationale = "The cap is on logical bytes, not process RSS, so it can be charged deterministically at WAL append instead of discovered as an allocation failure."
}

ael.Config(ref.component("database"), "concurrent-logical-workspace-limit") {
    set_at = "boot"
    title = "Concurrent logical workspace limit"
    statement = "An optional shared pool of logical workspace admitted to concurrently executing queries; a positive size turns admission on, unset leaves it off."
    rationale = "Per-statement caps do not bound a server's aggregate; a shared pool is the only shape that refuses the query that would exhaust the process."
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("database")) {
    owns = [impl.glob("relate/relate/**")]
    code = [
        impl.symbol("Database::open", purpose = "The one open path: mode, codec, replay, preview resolution and mirror verification.")
        impl.symbol("commit_write", purpose = "Auto-commit's dispatch between the bulk-batch path and the single optimistic commit.")
        impl.symbol("commit_optimistic", purpose = "The gate-then-pin-then-execute-then-append order a commit must keep.")
        impl.symbol("try_wal_commit", purpose = "The WAL boundary that assigns the commit timestamp and barriers the group.")
        impl.symbol("Connection::execute", purpose = "The statement entry every surface reaches the engine through.")
        impl.symbol("Connection::set_namespace", purpose = "One of the input paths the namespace table must resolve.")
    ]
}

impl.Bind(ref.invariant("wal-is-the-serialization-point")) {
    verified_by = [
        impl.file("relate/relate/tests/integration/publish_race.rs")
        impl.symbol("transaction_clock_is_constant_across_statements_of_one_transaction", file = "relate/relate/tests/integration/transaction_clock.rs")
    ]
}

impl.Bind(ref.invariant("no-silent-write-retry")) {
    verified_by = [
        impl.symbol("a_new_transaction_gets_a_new_instant_after_commit_and_rollback", file = "relate/relate/tests/integration/transaction_clock.rs")
        impl.symbol("explicit_transaction_statement_fails_at_the_write", file = "relate/relate/tests/integration/unique_constraint_write_time.rs")
        impl.file("relate/relate/tests/constraint_validation/concurrency.rs")
    ]
}

impl.Bind(ref.invariant("commit-gate-holds-across-admission")) {
    verified_by = [
        impl.symbol("a_commit_writing_no_element_is_not_checked", file = "relate/relate/tests/integration/folder_codec_gate.rs")
        impl.symbol("a_collision_split_across_two_commits_is_refused", file = "relate/relate/tests/integration/folder_codec_gate.rs")
        impl.symbol("a_commit_past_the_pending_bound_asks_for_a_checkpoint", file = "relate/relate/tests/integration/folder_codec_gate.rs")
    ]
}

impl.Bind(ref.invariant("read-only-never-writes")) {
    verified_by = [
        impl.symbol("read_only_does_not_trim_a_torn_wal_tail", file = "relate/relate/tests/integration/read_only.rs")
        impl.symbol("read_only_refuses_a_missing_path_without_creating_it", file = "relate/relate/tests/integration/read_only.rs")
        impl.symbol("read_only_json_legacy_encoding_is_not_rewritten", file = "relate/relate/tests/integration/read_only.rs")
    ]
}

impl.Bind(ref.invariant("namespace-set-is-fixed")) {
    verified_by = [
        impl.file("relate/relate/tests/integration/namespace.rs")
        impl.file("relate/relate/tests/integration/use_routing.rs")
    ]
}

impl.Bind(ref.invariant("engine-never-reaches-surface")) {
    verified_by = [
        impl.file("testing/xtask/src/boundaries.rs", purpose = "The boundary check that fails CI on a cross-group dependency edge.")
    ]
}
