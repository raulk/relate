# Engine flows — the orderings a patch can get wrong while every unit test
# still passes. Each is one path through operations declared beside their
# components.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# Query pipeline.
# ---------------------------------------------------------------------------

ael.Flow("query-pipeline") {
    mode = "pipeline"
    trigger = ref.component("database").operation("connect")
    title = "Query pipeline"
    statement = "Statement text becomes a physical answer: split, parse, lower and validate, plan, then execute against a pinned snapshot."
    rationale = "Each stage refuses its own class of mistake, and the phase a refusal reports (compile versus runtime) is a promise every surface repeats to its client. Collapsing two stages moves an error's phase."
    steps = [
        ael.Step(ref.component("relate-splitter").operation("split-statements")) { action = "Split a script into single statements and answer completeness for a partial input." }
        ael.Step(ref.component("relate-parser").operation("parse-statement")) { action = "Lex and parse one statement, refusing input over the static limits before lexing." }
        ael.Step(ref.component("relate-front").operation("lower-statement")) { action = "Resolve names and scopes, check operand shapes and clause legality, emit typed IR." }
        ael.Step(ref.component("relate-planner").operation("plan-statement")) { action = "Bind against the catalog, rewrite MATCH, emit the LogicalPlan and the projection's fold-or-collect bound." }
        ael.Step(ref.component("relate-executor").operation("execute-plan")) { action = "Interpret the plan over the pinned snapshot as a pull stream of rows or bounded batches." }
    ]
    effects = ["blocking", "allocates"]
    satisfies = [ref.requirement("one-artifact-embedding"), ref.requirement("tck-language-floor")]
    preserves = [
        ref.invariant("bounded-streaming")
        ref.invariant("snapshot-visibility")
        ref.invariant("plan-shape-is-asserted")
        ref.invariant("input-limits-are-static")
    ]
}

# ---------------------------------------------------------------------------
# The commit path.
# ---------------------------------------------------------------------------

ael.Flow("commit-path") {
    mode = "pipeline"
    trigger = ref.component("database").operation("commit-statement")
    title = "Commit path"
    statement = "One statement's write: enter the commit gate, pin the snapshot under the publication read guard, execute on a private overlay, admit the resulting redo, append it to the WAL — the serialization point — barrier per durability mode, apply to the live graph, release the workspace, check health."
    rationale = "The order is the guarantee. The gate before the pin makes a codec's validation cover the state that lands; admission before the append makes the conflict decision at the same point that orders commits; the barrier before apply makes full durability a property of the acknowledgement rather than of a later flush."
    steps = [
        ael.Step(ref.component("database").operation("commit-statement")) { action = "Enter the commit gate and take the publication read guard." }
        ael.Step(ref.component("relate-executor").operation("pin-snapshot")) { action = "Claim a snapshot slot while the read guard is held." }
        ael.Step(ref.component("relate-executor").operation("execute-plan")) { action = "Execute over the pinned graph plus a fresh write overlay, accumulating physical redo." }
        ael.Step(ref.component("relate-storage").operation("append-commit")) { action = "Admit the group against commit-time uniqueness and capacity, assign its commit timestamp, append, and barrier under full." }
        ael.Step(ref.component("relate-executor").operation("apply-redo")) { action = "Install the committed versions and update postings and adjacency." }
    ]
    effects = ["io", "allocates", "blocking"]
    when = [ael.ConfigGate { config = ref.component("database").config("open-mode"), any_of = ["Writable"] }]
    preserves = [
        ref.invariant("wal-is-the-serialization-point")
        ref.invariant("durable-before-ack")
        ref.invariant("no-silent-write-retry")
        ref.invariant("commit-gate-holds-across-admission")
        ref.invariant("snapshot-visibility")
    ]
}

# ---------------------------------------------------------------------------
# Crash recovery.
# ---------------------------------------------------------------------------

ael.Flow("crash-recovery") {
    mode = "recovery"
    trigger = ref.component("database").operation("open")
    recovers = [
        ref.component("relate-storage").state("snapshot")
        ref.component("relate-storage").state("wal-segments")
        ref.component("relate-executor").state("live-graph")
        ref.component("relate-storage").state("schema-mirror")
    ]
    title = "Crash recovery"
    statement = "Open is the recovery path: select the codec from the manifest, materialize the snapshot at its checkpoint LSN, replay WAL frames above it, install the recorded catalog image, and verify the store's derived text against the result — refusing rather than repairing anything it cannot decode."
    rationale = "There is one way to obtain a live graph, so opening an existing store and recovering from a crash are the same function. A separate repair path would be the path nobody exercises."
    steps = [
        ael.Step(ref.component("relate-storage").operation("open-store")) { action = "Resolve the codec, take the mode's lock, and load the published generation." }
        ael.Step(ref.component("relate-storage").operation("scan-wal")) { action = "Replay whole frames above checkpoint_lsn; trim an incomplete tail on a writable open; refuse an undecodable frame." }
        ael.Step(ref.component("relate-executor").operation("adopt-checkpoint-theater")) { action = "Install the catalog image — graph type, constraints, indexes — the checkpoint recorded." }
        ael.Step(ref.component("relate-storage").operation("write-schema-mirror")) { action = "Compare the store's derived schema text with the recovered state and fail closed on drift." }
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [
        ref.invariant("recovery-fails-closed")
        ref.invariant("one-codec-per-store")
        ref.invariant("schema-mirror-matches-checkpoint")
        ref.invariant("read-only-never-writes")
    ]
}

# ---------------------------------------------------------------------------
# Checkpoint: rotate, pin, dump, publish, recycle, collect.
# ---------------------------------------------------------------------------

ael.Flow("checkpoint-cycle") {
    mode = "loop"
    trigger = ref.component("database").operation("checkpoint")
    watches = [
        ref.component("relate-storage").state("wal-segments")
        ref.component("relate-executor").state("snapshot-pins")
    ]
    title = "Checkpoint cycle"
    statement = "Rotate the open segment, pin checkpoint_lsn and snapshot_ts, dump from that cut while commits proceed, publish the new generation by rename with the manifest last, recycle closed segments at or below the pin, then collect versions no live pin needs."
    rationale = "POSIX cannot cut a prefix out of a file that is still being appended, so the segment close is what makes recycling possible; publishing before recycling and collecting last is what keeps every step recoverable if the process dies inside the cycle."
    steps = [
        ael.Step(ref.component("relate-storage").operation("rotate-wal")) { action = "Close the open segment with a barrier and open the next number." }
        ael.Step(ref.component("relate-storage").operation("dump-checkpoint")) { action = "Write the rows visible at the pinned snapshot_ts under staged names." }
        ael.Step(ref.component("relate-storage").operation("publish-snapshot")) { action = "Rename the staged objects into place, then the manifest — the publish point." }
        ael.Step(ref.component("relate-storage").operation("recycle-segments")) { action = "Delete closed segments whose maximum LSN is at or below checkpoint_lsn." }
        ael.Step(ref.component("relate-executor").operation("collect-versions")) { action = "Drop version chains at or below the GC horizon without stopping readers." }
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [
        ref.invariant("checkpoint-publish-is-atomic")
        ref.invariant("snapshot-visibility")
        ref.invariant("schema-mirror-matches-checkpoint")
    ]
}

# ---------------------------------------------------------------------------
# Follower apply.
# ---------------------------------------------------------------------------

ael.Flow("follower-catch-up") {
    mode = "loop"
    trigger = ref.component("database").operation("follow")
    watches = [ref.component("relate-storage").state("wal-segments")]
    title = "Follower catch-up"
    statement = "A follower polls the writer's WAL, applies newly committed groups through the same apply path a local commit uses, and resolves a gap — a writer that recycled past the follower's cursor — by the configured policy: reload the store, or yield for reopen."
    rationale = "A follower that skipped a gap would answer reads from a graph the writer never had; applying through the same path as a local commit is what keeps one apply implementation."
    steps = [
        ael.Step(ref.component("relate-write-local").operation("poll-follow")) { action = "Report nothing new, a batch to apply, or a gap." }
        ael.Step(ref.component("relate-executor").operation("apply-redo")) { action = "Install the committed groups at their recorded timestamps." }
    ]
    effects = ["io", "allocates", "blocking"]
    when = [ael.ConfigGate { config = ref.component("database").config("open-mode"), any_of = ["Follow"] }]
    preserves = [ref.invariant("snapshot-visibility"), ref.invariant("recovery-fails-closed")]
}
