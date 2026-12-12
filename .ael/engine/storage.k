# relate-storage — durability, formats and the store container.
#
# R4: the WAL frame format, the snapshot manifest, the codec trait, the .rl
# bundle container and the schema text mirror are all irreversible once a
# store exists on someone's disk. This file carries the compatibility
# promises, the crash-recovery flows and the corruption refusals.

import ael
import ael.impl
import ael.ref

ael.Component("relate-storage") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Storage toolkit"
    statement = "The durable half of the engine: segmented WAL append/preflight/rotate/recycle, the snapshot manifest and the store's schema text mirror, the codec trait with its parquet, JSON and markdown implementations, the virtual filesystem (native directory, in-memory and single-file .rl bundle), store open and info, and the write-engine contract implementation."
    rationale = "Durability, format and container are one secret. Splitting them lets a change keep the frames compatible while breaking the container, or keep the container while silently changing what a checkpoint means."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Errors, configuration, the logical-cap accounting a growing write is charged against, and the store's config document." }
        ael.Use(ref.component("relate-model")) { purpose = "Encodes and decodes graph records as model values inside the parquet and JSON codecs." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "Speaks the shared write-engine, graph-export and graph-import contracts a query engine or a local writer implements, so no concrete graph is named here." }
        ael.Use(ref.component("relate-catalog")) { purpose = "Persists and restores the interned catalog name tables." }
        ael.Use(ref.component("relate-ontology")) { purpose = "Stores and reloads the committed ontology document beside the snapshot." }
        ael.Use(ref.component("relate-markdown")) { purpose = "The vault grammar the built-in markdown codec is built on." }
        ael.Use(ref.component("relate-codec-markdown")) { purpose = "The built-in folder codec; a store whose snapshot format is markdown opens with it and needs no registry or provider.", via = [ref.interface("folder-codec-wire")] }
    ]
    forbids = [
        ael.Forbid(ref.component("surfaces")) { reason = "The storage toolkit is linked by every surface, so it may not reach one; a codec that reads a CLI flag or an HTTP header is a format that depends on its caller.", per = [ref.constraint("dependency-groups")] }
    ]
    implements = [ref.interface("snapshot-manifest"), ref.interface("wal-record-format"), ref.interface("bundle-format")]
    preserves = [
        ref.invariant("wal-is-the-serialization-point")
        ref.invariant("one-codec-per-store")
        ref.invariant("durable-before-ack")
        ref.invariant("recovery-fails-closed")
        ref.invariant("schema-mirror-matches-checkpoint")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-storage"), "wal-segments") {
    form = "log"
    persistence = "disk"
    access = "shared_read"
    concurrency = "append_only"
    consistency = "A reader sees whole frames up to the last durable LSN; a torn tail is trimmed, never reinterpreted."
    phases = ["open", "closed", "waiting-recycle", "recycled"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "closed"
            via = [ref.component("relate-storage").operation("rotate-wal")]
            condition = "the segment reaches 64 MiB or 10 000 commits, or a checkpoint or timed trigger fires while it holds records"
        }
        ael.Transition {
            from = "closed"
            to = "waiting-recycle"
            via = [ref.component("relate-storage").operation("dump-checkpoint")]
            condition = "checkpoint_lsn is pinned at the closed segment's maximum and a writer continues on a fresh open segment"
        }
        ael.Transition {
            from = "waiting-recycle"
            to = "recycled"
            via = [ref.component("relate-storage").operation("recycle-segments")]
            condition = "the manifest is durable and the segment's max LSN is at or below checkpoint_lsn"
        }
    ]
    title = "WAL segments"
    statement = "The numbered append-only segment files wal/NNNNNNNN.log, only one of which is open for appends at a time."
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

ael.State(ref.component("relate-storage"), "snapshot") {
    form = "store"
    persistence = "disk"
    access = "shared_read"
    concurrency = "single_owner"
    consistency = "A published snapshot is a complete, self-describing generation at one checkpoint LSN; a half-written generation is never published."
    phases = ["absent", "publishing", "published"]
    transitions = [
        ael.Transition {
            from = "absent"
            to = "publishing"
            via = [ref.component("relate-storage").operation("dump-checkpoint")]
            condition = "the codec writes its objects under staged names"
        }
        ael.Transition {
            from = "publishing"
            to = "published"
            via = [ref.component("relate-storage").operation("publish-snapshot")]
            condition = "every staged object and the new manifest are durable and the rename replaced the previous generation"
        }
    ]
    title = "Snapshot generation"
    statement = "manifest.json plus the codec's own objects, self-describing enough that open can tell which codec wrote it and up to which LSN the graph is already materialized."
    preserves = [ref.invariant("one-codec-per-store"), ref.invariant("checkpoint-publish-is-atomic")]
}

ael.State(ref.component("relate-storage"), "schema-mirror") {
    form = "store"
    persistence = "disk"
    access = "shared_read"
    concurrency = "single_owner"
    consistency = "Derived: rewritten by every checkpoint of every codec and verified against the checkpointed state at open."
    derived_from = ref.component("relate-storage").state("snapshot")
    invalidation = "Overwritten in full by each successful checkpoint; never read as an authority, only compared."
    title = "Schema text mirror"
    statement = "The store's .relate/schema/ folder: the canonical graph-type body, the verbatim ontology document, and one SHOW-rendered CREATE statement per renderable catalog entry in catalog name order."
    rationale = "A store's schema should be readable and diffable as text without opening the database, but text a user can edit must never become the authority — so the manifest and WAL stay authoritative and the mirror is verified, not trusted."
    preserves = [ref.invariant("schema-mirror-matches-checkpoint")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-storage"), "append-commit") {
    interface = ref.interface("wal-record-format")
    title = "Append a commit"
    statement = "Encodes a group's physical redo into frames, preflights them against the payload cap and the tip's LSN/commit-ts contract, appends to the open segment and — under full durability — barriers the accepted group before returning."
    writes = [ref.component("relate-storage").state("wal-segments")]
    effects = ["io"]
    pre = [
        "The caller holds the WAL write lock and has already passed commit admission at this serialization point."
        "The group's commit timestamp advances the tip's: a non-advancing or replayed timestamp is refused."
    ]
    post = [
        "Under durability_mode=full the frames are on stable media before the caller learns the commit timestamp."
        "Under everysecond the append is acknowledged immediately and the background barrier covers it roughly once per second; under snapshot only a completed checkpoint is durable."
        "A group whose encoded payload exceeds the cap is refused before any byte is written."
    ]
    errors = {
        StorageError = "A write or barrier failure is returned and made sticky on the store: later writes and explicit checkpoints report the same error until reopen."
        Conflict = "Refused when the tip no longer admits the group's base timestamp — the concurrent writer won and this group must be retried by the caller."
        Capacity = "Refused when the growing write would exceed the logical graph size cap."
    }
    preserves = [ref.invariant("wal-is-the-serialization-point"), ref.invariant("durable-before-ack")]
}

ael.Operation(ref.component("relate-storage"), "scan-wal") {
    interface = ref.interface("wal-record-format")
    title = "Scan and replay the WAL"
    statement = "Reads segments in id order, decoding frames above the checkpoint LSN, trimming an incomplete tail on the active segment, and refusing anything it cannot decode."
    reads = [ref.component("relate-storage").state("wal-segments")]
    effects = { forbids = ["blocking"] }
    post = [
        "An incomplete final frame on the active segment is trimmed on a writable open and left untouched on a read-only open."
        "A checksum-valid frame that cannot be decoded fails the open; corruption before the tail, or a corrupt final frame in a closed segment, is always fatal."
        "Follow mode re-scans from where it stopped and never rewinds a committed record."
    ]
    errors = {
        StorageError = "Recovery fails closed, naming the segment and offset; it never skips an undecodable record to open anyway."
        FormatGate = "A store whose recorded format version or value encoding this build does not know opens read-only and unmodified, or fails; it is not rewritten."
    }
    preserves = [ref.invariant("recovery-fails-closed")]
}

ael.Operation(ref.component("relate-storage"), "rotate-wal") {
    title = "Rotate the WAL"
    statement = "Closes the open segment with a barrier and opens the next number, so the closed prefix becomes recyclable while writers continue."
    writes = [ref.component("relate-storage").state("wal-segments")]
    post = [
        "The rotation skips a redundant second barrier after a synced group flush: one barrier per group."
        "The new segment's magic is written before it is appended to, and a torn short magic is repaired rather than accepted."
    ]
}

ael.Operation(ref.component("relate-storage"), "dump-checkpoint") {
    interface = ref.interface("snapshot-manifest")
    title = "Dump a checkpoint"
    statement = "Pins checkpoint_lsn at the closed segments' maximum and snapshot_ts at the graph's commit timestamp, then has the store's codec write the rows visible at that pin."
    calls = [
        ref.component("relate-storage").operation("rotate-wal")
        ref.component("relate-storage").operation("write-schema-mirror")
    ]
    reads = [ref.component("relate-storage").state("wal-segments")]
    writes = [ref.component("relate-storage").state("snapshot")]
    effects = ["io", "allocates"]
    pre = ["The checkpoint holds the store's publication write guard long enough to freeze its pin, its snapshot pin and its store image, then dumps from that cut while commits proceed."]
    post = [
        "Every stored object is written under a staged name; nothing visible changes until publish."
        "An automatic checkpoint rewrites only the dirty id ranges; an explicit one may coalesce a rewritten range with undersized neighbours into byte-budgeted shards."
        "A codec that refuses at commit (the folder codecs) has already refused; a dump never validates state the commit path should have rejected."
    ]
    preserves = [ref.invariant("checkpoint-publish-is-atomic"), ref.invariant("one-codec-per-store")]
}

ael.Operation(ref.component("relate-storage"), "publish-snapshot") {
    interface = ref.interface("snapshot-manifest")
    title = "Publish a snapshot generation"
    statement = "Makes a dumped generation the store's state: the codec's objects replace their predecessors by rename, then the new manifest replaces the old one, and only then may segments be recycled."
    writes = [ref.component("relate-storage").state("snapshot")]
    effects = ["io"]
    post = [
        "A reader sees the previous generation or the new one, never a mix; the manifest write is the publish point."
        "If publication fails after objects were swapped, the previous objects are restored and the store keeps its former checkpoint LSN."
        "Two codecs' object names never coexist as the selected codec's payload."
    ]
    errors = {
        StorageError = "A failed publication is rolled back from the recorded backup names; the store is left on its previous generation and the error names what could not be restored."
    }
    preserves = [ref.invariant("checkpoint-publish-is-atomic")]
}

ael.Operation(ref.component("relate-storage"), "recycle-segments") {
    title = "Recycle closed segments"
    statement = "Deletes closed segments whose maximum LSN is at or below checkpoint_lsn, after the manifest recording that LSN is durable."
    writes = [ref.component("relate-storage").state("wal-segments")]
    effects = ["io"]
    pre = ["The published manifest already records checkpoint_lsn."]
    post = ["The open segment is never deleted or rewritten in place."]
    preserves = [ref.invariant("checkpoint-publish-is-atomic")]
}

ael.Operation(ref.component("relate-storage"), "write-schema-mirror") {
    title = "Write the schema text mirror"
    statement = "Rewrites .relate/schema/ from the checkpointed catalog: the canonical graph-type body, the verbatim ontology document, and one SHOW-rendered CREATE statement per renderable entry in catalog name order."
    calls = [ref.component("relate-storage").operation("publish-snapshot")]
    writes = [ref.component("relate-storage").state("schema-mirror")]
    effects = ["io"]
    post = [
        "The mirror is derived: at open it is compared with the checkpointed state and any drift fails closed naming the file."
        "A store that was never checkpointed has no mirror."
    ]
    preserves = [ref.invariant("schema-mirror-matches-checkpoint")]
}

ael.Operation(ref.component("relate-storage"), "open-store") {
    interface = ref.interface("snapshot-manifest")
    title = "Open a store"
    statement = "Selects the codec from the manifest (an absent codec means parquet), materializes the snapshot at its checkpoint LSN, replays WAL records above it, and verifies the store's derived text against the result."
    calls = [
        ref.component("relate-storage").operation("scan-wal")
        ref.component("relate-storage").operation("write-schema-mirror")
    ]
    reads = [ref.component("relate-storage").state("snapshot"), ref.component("relate-storage").state("wal-segments")]
    effects = ["io"]
    post = [
        "A build without the parquet feature refuses a parquet store and a parquet request with a typed storage error; it never falls back to JSON."
        "A flag or environment codec that disagrees with the manifest is an error, not a coercion."
        "A read-only open creates nothing, trims no torn tail, and rewrites no legacy encoding."
    ]
    errors = {
        StorageError = "A foreign engine's manifest, a mixed payload, a drifted mirror, an unknown format version or a missing required object fails the open naming the file."
    }
    preserves = [ref.invariant("one-codec-per-store"), ref.invariant("recovery-fails-closed"), ref.invariant("schema-mirror-matches-checkpoint")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("durable-before-ack") {
    category = "consistency"
    title = "Full durability barriers before acknowledgement"
    statement = "Under durability_mode=full a commit's WAL frames are on stable media before the caller receives its commit timestamp; independent waiting appends may share one barrier, but no acknowledgement precedes it."
    rationale = "The mode's whole value is that an acknowledged write survives a power loss. An acknowledgement that races the barrier silently downgrades every caller to the everysecond loss window."
    scope = [ref.component("relate-storage"), ref.component("relate-write-local"), ref.component("database")]
    when = [ael.ConfigGate { config = ref.component("database").config("durability-mode"), any_of = ["full"] }]
    assumes = [ref.assumption("platform-barrier-is-durable")]
}

ael.Invariant("one-codec-per-store") {
    category = "consistency"
    title = "One codec per store directory"
    statement = "A store directory names exactly one snapshot codec in its manifest, and no load path can interpret one codec's objects through another's reader."
    rationale = "Two encodings in one directory have no defined load order; picking one by inspection is how a store silently loses the half written by the other."
    scope = [ref.component("relate-storage")]
}

ael.Invariant("checkpoint-publish-is-atomic") {
    category = "safety"
    title = "A checkpoint publishes atomically"
    statement = "A checkpoint's objects are staged and then published by rename with the manifest last, so at every instant the store holds one complete generation and recycling never outruns the record of what is durable."
    rationale = "A crash between writing objects and writing the manifest must leave the previous generation intact; recycling a segment before the manifest that supersedes it is durable destroys the only copy of those commits."
    scope = [ref.component("relate-storage")]
    assumes = [ref.assumption("rename-is-atomic")]
}

ael.Invariant("recovery-fails-closed") {
    category = "safety"
    title = "Recovery refuses what it cannot decode"
    statement = "Open either replays whole, decodable frames or fails; it never skips an undecodable record, and it rewrites nothing it did not write."
    rationale = "Skipping a frame opens a graph that is missing committed operations while reporting success — the one outcome worse than a refusal, because the caller then writes on top of it."
    scope = [ref.component("relate-storage")]
}

ael.Invariant("schema-mirror-matches-checkpoint") {
    category = "consistency"
    title = "The schema mirror matches the checkpoint"
    statement = "Every checkpoint of every codec rewrites .relate/schema/ from the checkpointed catalog, and open compares the mirror with the materialized state and fails closed on any drift."
    rationale = "Text a user can edit must never become the authority for a store's types or constraints; deriving it and verifying it keeps it readable without making it load-bearing."
    scope = [ref.component("relate-storage")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-storage"), "snapshot-codec") {
    set_at = "boot"
    values = ["parquet", "json", "markdown"]
    title = "Snapshot codec"
    statement = "Selects the codec a new store is created with; an existing store takes its codec from its manifest and a disagreeing request is refused."
    rationale = "Absent a manifest the choice cannot be inferred, and once a manifest exists the choice is already made — so this knob only ever decides a new store."
}

ael.Config(ref.component("relate-storage"), "checkpoint-interval") {
    set_at = "dynamic"
    values = ["0", "300"]
    default = "300"
    title = "Checkpoint interval"
    statement = "Seconds between timed checkpoint attempts; zero disables only the clock, leaving the 64 MiB and 10 000-commit thresholds and the close checkpoint in force."
    rationale = "The timer is what bounds the snapshot-mode loss window, so disabling it must be an explicit act that leaves the other triggers in place."
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-storage")) {
    owns = [impl.glob("relate/relate-storage/**")]
    code = [
        impl.symbol("Wal::append_commit", purpose = "The committed-group append and the mode's durability boundary.")
        impl.symbol("Wal::preflight_group", purpose = "The tip contract a group must satisfy before a byte is written.")
        impl.symbol("checkpoint_at_image", purpose = "The pinned dump a checkpoint performs.")
        impl.symbol("Wal::rotate", purpose = "The segment close that makes the checked prefix recyclable.")
        impl.symbol("load_with_checkpoint_lsn", file = "relate/relate-storage/src/codec/vortex.rs", purpose = "The parquet snapshot load.")
    ]
}

impl.Bind(ref.invariant("durable-before-ack")) {
    verified_by = [
        impl.file("relate/relate/tests/integration/wal_payload_limit.rs")
        impl.file("relate/relate-storage/tests/open_adjacency.rs")
    ]
}

impl.Bind(ref.invariant("recovery-fails-closed")) {
    verified_by = [
        impl.symbol("native_parquet_store_rejects_undecodable_wal_record", file = "relate/relate/tests/integration/recovery_fails_closed.rs")
        impl.symbol("native_json_store_rejects_undecodable_wal_record", file = "relate/relate/tests/integration/recovery_fails_closed.rs")
        impl.symbol("bundle_store_rejects_undecodable_wal_record", file = "relate/relate/tests/integration/recovery_fails_closed.rs")
        impl.symbol("gate_precedes_wal_recovery", file = "relate/relate/tests/integration/recovery_fails_closed.rs")
        impl.symbol("database_open_rejects_corrupt_json_snapshot_without_rewriting_it", file = "relate/relate/tests/integration/json_snapshot_recovery.rs")
    ]
}

impl.Bind(ref.invariant("one-codec-per-store")) {
    verified_by = [
        impl.symbol("database_open_rejects_valid_geometry_in_v1_v2_snapshots", file = "relate/relate/tests/integration/json_snapshot_recovery.rs")
        impl.file("relate/relate-storage/src/codec/json/tests/roundtrip.rs")
    ]
}

impl.Bind(ref.invariant("checkpoint-publish-is-atomic")) {
    verified_by = [
        impl.file("relate/relate-storage/src/codec/json/tests/failed_writes.rs")
        impl.file("relate/relate-storage/src/codec/folder/tests/patch.rs")
    ]
}

impl.Bind(ref.invariant("schema-mirror-matches-checkpoint")) {
    verified_by = [
        impl.symbol("write_ontology_mirror", file = "relate/relate/tests/integration/recovery_fails_closed.rs")
        impl.file("relate/relate-storage/src/codec/folder/tests/journal.rs")
    ]
}
