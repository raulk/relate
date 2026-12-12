# relate-write-local — the one local write engine.
#
# R3: this crate is the process-local log owner. It is intentionally tiny;
# everything that could go wrong here is durability or ordering.

import ael
import ael.impl
import ael.ref

ael.Component("relate-write-local") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Local write engine"
    statement = "Owns the process-local WAL behind a mutex and implements the shared WriteEngine contract: preflight a group, append records the facade already timestamped, report what each append wrote, checkpoint into the store, and poll the log for a follower."
    rationale = "Group-commit admission, conflict checking, apply and publication stay in the facade because they need the graph; the log lock and its preflight belong to one small crate so the durability contract has one implementation and no threads of its own — which is also what lets the whole engine compile for wasm32."
    uses = [
        ael.Use(ref.component("relate-storage")) { purpose = "The WAL, its preflight proofs, the store target and the checkpoint the engine publishes through." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "Implements WriteEngine, CommitGroup, CommittedSlot and FollowBatch for the facade." }
        ael.Use(ref.component("relate-core")) { purpose = "The workspace charge an admission reserves and the error type an append returns." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-executor")) { reason = "A write engine talks to a query engine only through relate-engine-api (GraphExport / GraphImport); a normal or build edge onto the executor is the R8 refusal the boundary check enforces, and it is what keeps the log's tests from depending on the graph's layout.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [
        ref.invariant("wal-is-the-serialization-point")
        ref.invariant("durable-before-ack")
        ref.invariant("payload-cap-is-per-handle")
    ]
}

ael.State(ref.component("relate-write-local"), "log-lock") {
    form = "pool"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    consistency = "One append group at a time; the durability barrier decision belongs to the caller that holds this lock."
    title = "Log lock"
    statement = "The mutex around the segment writer. Holding it is what makes a group's preflight and its appends one indivisible step."
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

ael.Operation(ref.component("relate-write-local"), "commit") {
    title = "Append an assigned group"
    statement = "Preflights a group of already-timestamped records against each other and the tip, then appends them in order, reporting each record's LSN and commit timestamp. It does not barrier."
    calls = [ref.component("relate-storage").operation("append-commit")]
    writes = [ref.component("relate-write-local").state("log-lock")]
    effects = ["io"]
    pre = [
        "The caller already holds the log lock and has assigned each record's commit timestamp."
        "Each record was encoded at admission, which is where its redo was validated."
    ]
    post = [
        "A group whose timestamps do not advance is refused before the first frame is written."
        "The barrier is the caller's decision: this operation never implies durability."
    ]
    errors = {
        Conflict = "A record whose base timestamp the tip no longer admits refuses the whole group before any frame is written."
        StorageError = "An append failure leaves the WAL's health sticky; later appends and checkpoints report it."
    }
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

ael.Operation(ref.component("relate-write-local"), "checkpoint") {
    title = "Checkpoint through the store"
    statement = "Delegates the checkpoint choreography to the storage toolkit, which pins, dumps, publishes and recycles."
    calls = [ref.component("relate-storage").operation("dump-checkpoint")]
    effects = ["io"]
}

ael.Operation(ref.component("relate-write-local"), "poll-follow") {
    title = "Poll the log for a follower"
    statement = "Reports the log's catch-up state to the facade's follow loop: nothing new, a batch to apply, or a gap the configured policy must resolve."
    reads = [ref.component("relate-storage").state("wal-segments")]
    effects = { forbids = ["blocking"] }
    post = ["A gap is reported, never silently skipped; the facade decides reload or yield."]
    preserves = [ref.invariant("recovery-fails-closed")]
}

ael.Invariant("payload-cap-is-per-handle") {
    category = "budget"
    title = "The payload cap is fixed per handle"
    statement = "The per-record WAL payload cap is copied once when the engine handle is constructed and is invariant for that handle's lifetime, so the commit path reads it without taking the log lock and every handle reachable from one open enforces the same cap."
    rationale = "Re-resolving the cap per append would let a handle's admission rule change under a concurrent commit; a cap that differs between the initial open, a promote and a reload is a cap an append can exceed."
    scope = [ref.component("relate-write-local")]
}

impl.Bind(ref.component("relate-write-local")) {
    owns = [impl.glob("relate/relate-write-local/**")]
    code = [
        impl.symbol("append_assigned", purpose = "The one append path; preflight and append are indivisible under the caller's lock.")
        impl.symbol("LocalWriteEngine::commit", purpose = "The shared write-engine commit the facade drives.")
    ]
}

impl.Bind(ref.invariant("payload-cap-is-per-handle")) {
    verified_by = [
        impl.file("relate/relate/tests/integration/wal_payload_limit.rs")
    ]
}
