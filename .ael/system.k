# Relate — system context.
#
# Relate is an embedded, in-memory labelled property graph with a durable
# local form (fsync'd WAL + one snapshot codec per store) and adapters that
# reach users: a CLI, a typed C ABI, network surfaces (Bolt / HTTP / MCP),
# language bindings and first-party extension children.
#
# This file holds what no single subsystem owns: the group containers, the
# named boundaries every subsystem meets (formats, wire protocols, the C
# ABI), the cross-cutting guarantees, and the decisions whose paper trail is
# in docs/adr/. Subsystem files under .ael/ hold their components,
# operations, states, configs and local invariants.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# Constraints — hard group/boundary facts the boundary check enforces in code
# (testing/xtask/src/boundaries.rs, ADR-0103, ADR-0434, ADR-0877).
# ---------------------------------------------------------------------------

ael.Constraint("dependency-groups") {
    category = "policy"
    title = "Four dependency groups"
    statement = "Every workspace member sits directly under relate/, surfaces/, testing/ or extensions/, and a dependency may only point down the group order: engine deps reach engine crates, surface deps reach engine or surfaces (plus the extensions wire kit), extension children reach engine leaf crates and extensions only, testing reaches anything."
    rationale = "The engine is the reusable core; surfaces are adapters; children are separate processes. A dependency pointing the other way makes one of those three claims false, and the crate graph — not a convention — is what keeps them true."
    scope = [ref.component("engine"), ref.component("surfaces"), ref.component("extensions"), ref.component("testing")]
}

ael.Constraint("engine-leaf-purity") {
    category = "policy"
    title = "Leaf engine crates stay leaves"
    statement = "relate-model, relate-names, relate-error, relate-core, relate-catalog, relate-splitter and relate-markdown take normal and build dependencies on engine crates only, and a built-in folder codec reaches relate-core, relate-model and relate-markdown only."
    rationale = "Leaf crates are what every other group may link — extension children, the codec crate, the WASM build. A leaf that grows a dependency on a heavier engine crate exports that weight to every consumer and is the first step to the layering inversion the boundary check exists to prevent."
    scope = [ref.component("relate-model"), ref.component("relate-core"), ref.component("relate-error"), ref.component("relate-names"), ref.component("relate-catalog"), ref.component("relate-splitter"), ref.component("relate-markdown"), ref.component("relate-codec-markdown")]
}

ael.Constraint("toolchain-pin") {
    category = "platform"
    title = "Pinned toolchain and edition"
    statement = "The workspace builds on Rust 1.99.1 (MSRV 1.99) in edition 2021, and CI lints with that exact toolchain so a newer local rustc cannot change which lints fire."
    rationale = "A lint set that depends on the reviewer's toolchain makes a clean local gate meaningless."
    scope = [ref.component("engine"), ref.component("surfaces"), ref.component("extensions"), ref.component("testing")]
}

ael.Constraint("public-record") {
    category = "policy"
    title = "Public decision record"
    statement = "Accepted ADRs under docs/adr/ are immutable public records: no internal ticket or tracker references, no person names, no credentials, no unreleased plans, and no CIP references in a PR title, PR body, commit message or code comment."
    rationale = "The corpus is public and is the vault agents query for intent; an internal identifier in it leaks a private process and poisons the published record."
    scope = [ref.component("repo-automation")]
}

# ---------------------------------------------------------------------------
# Interfaces — the named boundaries. Changing any of these is a breaking
# change to something a caller or an on-disk store already depends on.
# ---------------------------------------------------------------------------

ael.Interface("c-abi") {
    mechanism = "api"
    subtype = "ffi"
    compatibility = "typed C ABI v2; additive after the first public release (ADR-0502)"
    title = "Typed C ABI v2"
    statement = "One raw FFI surface under relate_*: a tabular database/connection/result handle set, a native value walker that reports each value's kind at every depth, a typed params builder, and one JSON error shape carried with each fallible call."
    rationale = "Every language client wraps this ABI and nothing else. A JSON value path cannot distinguish a user map carrying an entity tag from an entity, loses temporal nesting and NaN, and a thread-local error slot is not async-safe — so the ABI is typed and the error travels with the call."
    preserves = [ref.invariant("abi-type-fidelity")]
}

ael.Interface("wal-record-format") {
    mechanism = "format"
    subtype = "durable-log"
    compatibility = "append-only physical redo frames; a reader may refuse an unknown op, never reinterpret one"
    title = "WAL record format"
    statement = "The durable commit unit: length-delimited redo frames (create/delete node and relationship, set/remove property, add/remove label, catalog and ontology ops), each stamped with its LSN and commit timestamp, in numbered segment files wal/NNNNNNNN.log."
    rationale = "The WAL is the only thing an acknowledged commit is guaranteed to have reached. Its frames are physical graph operations rather than Cypher text so replay does not depend on the parser, the planner or the language version."
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

ael.Interface("snapshot-manifest") {
    mechanism = "format"
    subtype = "checkpoint"
    compatibility = "one codec per directory, recorded in manifest.json; an absent codec means parquet"
    title = "Snapshot manifest"
    statement = "manifest.json plus codec-owned store files: the codec name, the checkpoint LSN the WAL may be recycled up to, and whatever the codec needs to reload the committed graph at that LSN."
    rationale = "Checkpoint LSN and codec identity must be one durable fact, or open cannot tell which records to replay or how to read the payload."
    preserves = [ref.invariant("one-codec-per-store")]
}

ael.Interface("bundle-format") {
    mechanism = "format"
    subtype = "single-file-store"
    compatibility = "an .rl bundle packs one store directory; a reader must refuse a bundle a newer engine wrote rather than half-read it"
    title = "Single-file .rl bundle"
    statement = "A store directory packed into one host file behind a virtual filesystem, so a whole graph can be moved, cloned or handed to WASM as bytes."
    preserves = [ref.invariant("one-codec-per-store")]
}

ael.Interface("bolt-wire") {
    mechanism = "wire"
    compatibility = "Bolt as transport (ADR-0057); no Neo4j feature parity promise"
    delivery = "one ordered message stream per connection"
    title = "Bolt transport"
    statement = "Packed-structured messages over a socket: HELLO/LOGON authentication, RUN with typed parameters, PULL streaming with failures raised at pull time, and transaction bookmarking."
}

ael.Interface("http-query-api") {
    mechanism = "wire"
    compatibility = "HTTP Query API v2 (ADR-0232, ADR-0386); managed transactions have an enforced lifecycle"
    delivery = "at-most-once per request; a statement timeout aborts server-side"
    title = "HTTP Query API v2"
    statement = "JSON request/response with chunked application/json streaming (ADR-0386) and typed {\"$type\",\"_value\"} negotiation, plus a managed transaction registry with idle reclaim and an open-transaction cap."
}

ael.Interface("mcp-tool-wire") {
    mechanism = "wire"
    compatibility = "MCP stdio, tools named <verb>_<object>; the hyphenated pre-v2 names are gone (ADR-0447)"
    delivery = "one JSON-RPC 2.0 message stream per connection"
    title = "MCP tool surface"
    statement = "The tool table both the product MCP server and the extension mount serve: get_schema, update_schema, read_cypher, write_cypher, batch_cypher, report_output."
}

ael.Interface("extension-mount") {
    mechanism = "plugin"
    compatibility = "a package manifest names the MCP revision it speaks; a manifest naming another revision is a usage refusal, not a partial load (ADR-0447)"
    title = "Extension mount"
    statement = "The host spawns a command-kind extension child over stdio pipes with no argv and no store path, drives it through the MCP handshake, and reads its writes back as commits under the host's own store."
}

ael.Interface("folder-codec-wire") {
    mechanism = "plugin"
    compatibility = "relate-codec/1: the built-in markdown codec and an installed codec child run the same trait, so a store's files are the contract (ADR-0834, ADR-0877)"
    title = "Folder codec wire"
    statement = "A folder store's codec is a provider behind one trait — load, checkpoint, check, views, walk scope, sidecar state — so the same implementation runs in process or as a child process over relate-codec/1 JSON-RPC."
}

# ---------------------------------------------------------------------------
# Assumptions — load-bearing premises with no test that could settle them.
# ---------------------------------------------------------------------------

ael.Assumption("platform-barrier-is-durable") {
    title = "The platform barrier is durable"
    statement = "fdatasync (Linux), fcntl(F_BARRIERFSYNC) (macOS) and FlushFileBuffers (Windows) place the appended bytes on stable media before they return."
    if_broken = "A commit acknowledged under durability_mode=full can vanish after a power loss, which is exactly the guarantee the mode sells."
}

ael.Assumption("rename-is-atomic") {
    title = "Rename publishes atomically"
    statement = "A rename over an existing file or directory on the store's own filesystem replaces it atomically, so a reader sees the old object or the new one and never a torn mix."
    if_broken = "A checkpoint publish can leave manifest.json pointing at part files that were not written together, and open fails or reads a mixed generation."
}

ael.Assumption("single-process-store") {
    title = "One process owns a store"
    statement = "At most one writer process has a durable store open at a time; concurrent access is threads inside that process."
    if_broken = "Two engines append to the same WAL segment from independent append offsets and interleave frames, so replay yields a graph neither process committed."
}

ael.Assumption("wall-clock-advances") {
    title = "Statement clocks advance"
    statement = "The system clock behind temporal values and statement timestamps does not run backwards across a statement, so a fixed transaction clock plus a monotonic commit sequence orders commits."
    if_broken = "A transaction's temporal functions can return a value earlier than a value the same transaction already returned, and commit timestamps stop ordering snapshots."
}

ael.Assumption("filesystem-honours-exclusive-open") {
    title = "Exclusive open is exclusive"
    statement = "The platform's advisory lock behind an exclusive store open is honoured by every other Relate process on the machine, including one started as a different user."
    if_broken = "The read-only and follower modes' safety — that a reader cannot share a directory with a live writer — degrades to a best-effort check."
}

# ---------------------------------------------------------------------------
# Requirements — externally depended-on capabilities.
# ---------------------------------------------------------------------------

ael.Requirement("tck-language-floor") {
    title = "openCypher TCK as the language floor"
    statement = "Cypher conformance is measured by the upstream openCypher TCK plus Neo4j's other Cypher suites, run by an out-of-repo spec harness against the release wheel, and a scenario main does not already carry as failing is a red regression."
    rationale = "The language contract is a published corpus, not a local allowlist; an in-repo pass count nobody else can reproduce is not evidence."
}

ael.Requirement("one-artifact-embedding") {
    title = "Single-artifact embedding"
    statement = "A caller can open a store and run Cypher in-process from the Rust crate, the Python wheel, the WASM module or the C ABI, with no server and no separate daemon."
    rationale = "The product claim is a database in a single binary; every surface that needs a sidecar process breaks it."
}

ael.Requirement("clients-wrap-c-abi") {
    title = "Clients wrap the C ABI"
    statement = "JavaScript, Java, Go, Swift and .NET reach the engine through the typed C ABI, and a new client language waits until the ABI for the feature it needs is documented."
    rationale = "A second protocol is a second set of semantics to keep aligned; the ABI is the one place a value's kind, an error's class and a handle's lifetime are decided."
}

ael.Requirement("agent-reachable") {
    title = "Agent-reachable without a client library"
    statement = "An agent drives Relate from a shell, from MCP, or from an installed agent skill, and every refusal names the mechanism, the knob that clears it and the workaround."
    rationale = "The primary users include coding agents that cannot read a stack trace into a Rust error enum; a refusal they cannot act on is a dead end."
}

# ---------------------------------------------------------------------------
# Invariants — cross-cutting. Subsystem-local invariants live in the
# subsystem file and carry a single-component scope.
# ---------------------------------------------------------------------------

ael.Invariant("wal-is-the-serialization-point") {
    category = "consistency"
    title = "The WAL append is the serialization point"
    statement = "Commit timestamps are assigned at WAL append, and an optimistic commit is conflict-checked against the WAL's committed state at that same point, so no two commits can be ordered differently by the log and by the graph."
    rationale = "Assigning the timestamp earlier lets two writers believe they committed first; assigning it later lets the live graph hold state the log has not ordered."
    scope = [ref.component("database"), ref.component("relate-storage"), ref.component("relate-write-local")]
}

ael.Invariant("no-silent-write-retry") {
    category = "safety"
    title = "A conflict is returned, never retried"
    statement = "A write-write overlap or a commit-time uniqueness rejection returns Error::Conflict to the caller; the engine does not retry, reorder or drop the statement."
    rationale = "A silent retry turns a lost-update bug in the caller into an invisible engine behaviour, and the caller can no longer reason about which of its writes committed."
    scope = [ref.component("database"), ref.component("relate-executor")]
}

ael.Invariant("abi-type-fidelity") {
    category = "safety"
    title = "Values keep their kind across the ABI"
    statement = "A value crossing the C ABI reports its own kind at every depth — a nested path is PATH, a user map carrying an entity-like key is MAP, temporals and durations arrive as components with full precision, and NaN/±Inf survive."
    rationale = "A client that re-types a value from a first-row column stamp or a tag key mis-hydrates data it cannot then detect; the ABI must not require that."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("error-class-single-source") {
    category = "consistency"
    title = "One error classification"
    statement = "The Neo4j status code, GQLSTATUS, stage and retryable flag for an engine error come from one exhaustive match in relate-error; Bolt, HTTP, the CLI classifier and the C ABI derive from it rather than carrying their own table."
    rationale = "Three drifting copies of the classification made every new error a three-way edit and made a driver's retry decision depend on which surface it talked to."
    scope = [ref.component("relate-error"), ref.component("relate-ffi"), ref.component("relate-bolt"), ref.component("relate-http"), ref.component("relate-cli")]
}

ael.Invariant("engine-never-reaches-surface") {
    category = "safety"
    title = "The engine never reaches an adapter"
    statement = "No engine crate imports a surface, an extension child or a testing crate in a normal or build dependency; the engine is the reusable core and knows no adapter."
    rationale = "An engine that knows a surface cannot be embedded by a new one, and the cycle it creates makes the adapter's lifecycle the engine's problem."
    scope = [ref.component("engine")]
}

ael.Invariant("namespace-set-is-fixed") {
    category = "safety"
    title = "The namespace set is fixed"
    statement = "A store has exactly the namespaces neo4j and system plus the hidden system_ontologies, from one table; USE of any other name fails 42N00 before execution and no input path — session connect, set_namespace, ALTER DATABASE — can reach the hidden one."
    rationale = "Namespace resolution runs before the plan exists, so a second source of names is a second routing rule, and hidden means hidden on every path or not at all."
    scope = [ref.component("relate-core"), ref.component("database")]
}

# ---------------------------------------------------------------------------
# Decisions — the durable why. Alternatives are the ones the ADRs actually
# recorded; none is invented here.
# ---------------------------------------------------------------------------

ael.Decision("single-write-path") {
    title = "One write path: WAL then apply"
    statement = "Every commit appends physical redo to the WAL and then applies it to the live graph; every open materializes the snapshot and then replays WAL records above the checkpoint LSN. There is no second write path and no empty-graph shortcut."
    rationale = "Multiple write paths meant two engines that disagreed, and a store whose contents depended on how it was opened. One path makes crash recovery and 'open an existing store' the same function."
    governs = [ref.component("database"), ref.component("relate-storage"), ref.component("relate-write-local"), ref.interface("wal-record-format")]
    rejected_alternatives = {
        "memory-no-wal-bypass" = "Skipping the WAL for :memory: saved an in-process append and created a second code path for loadtests and tests to disagree about; the in-process WAL keeps one path and stays process-ephemeral."
        "snapshot-on-every-commit" = "Writing snapshot codec output on every commit is true 'WAL then files' per statement and too slow for a dataset load; the checkpoint stays periodic and on close."
        "execute-against-the-live-graph" = "Mutating the shared graph during execution and logging afterwards lets a concurrent reader see unlogged state; execution computes redo on a private overlay and only WAL + apply reach the shared graph."
    }
    assumes = [ref.assumption("platform-barrier-is-durable")]
}

ael.Decision("rotate-dump-recycle") {
    title = "Checkpoint rotates, dumps, recycles"
    statement = "A checkpoint closes the open WAL segment, pins checkpoint_lsn at the closed segments' maximum and snapshot_ts at the graph's commit timestamp, dumps from that pin while writers continue on the new segment, then deletes closed segments at or below the pin."
    rationale = "POSIX cannot remove a prefix from a file that is being appended, so stop-the-world truncation made every commit in the process wait on checkpoint IO. Closing a segment is enough to make the prefix removable."
    governs = [ref.component("relate-storage"), ref.component("database"), ref.interface("snapshot-manifest")]
    rejected_alternatives = {
        "wipe-under-lock" = "Holding the WAL mutex and the exclusive graph lock across the dump blocks every commit for the duration of the snapshot write."
        "truncate-while-appending" = "Cutting the front off the live segment while another thread appends is undefined behaviour with concurrent writers."
        "copy-the-tail" = "Copying the un-checkpointed tail into a fresh file doubles the IO and adds a window in which neither file is authoritative."
        "dump-live-commit-ts" = "Dumping at the live commit timestamp instead of the pinned one mixes rows committed after the cut, so recovery no longer matches checkpoint_lsn."
    }
}

ael.Decision("one-codec-per-store") {
    title = "One snapshot codec per store"
    statement = "A snapshot codec owns the store's files and implements load and dump; one store names one codec in manifest.json and mixing a parquet store with graph.json is an error."
    rationale = "The codec's incremental-versus-full-rewrite behaviour is a property of the encoding, not of the engine, so the engine can carry several encodings — but a directory holding two of them has no defined load order."
    governs = [ref.interface("snapshot-manifest"), ref.component("relate-storage")]
    rejected_alternatives = {
        "replace-wal-with-json" = "A JSON snapshot per commit removes the log but also removes the append-only durability point that acknowledges a commit."
        "single-file-db-uri" = "Making a store a single .db file at this layer would fold the codec and the container together; the container question is answered by the bundle VFS instead."
        "share-graphstore" = "Reusing the withdrawn GraphStore document as the live graph brings back a layout the engine no longer executes against."
    }
}

ael.Decision("tiered-durability-modes") {
    title = "Durability is an explicit tier"
    statement = "durability_mode selects full (barrier before acknowledging), everysecond (a background barrier roughly once per second) or snapshot (only a completed checkpoint is durable); full is the default everywhere."
    rationale = "For an embedded engine the steady state is one writer and the barrier dominates commit latency, while some ingestion workloads knowingly trade a bounded loss window for throughput. Making the tier explicit keeps the default honest instead of silently weakening it."
    governs = [ref.component("database"), ref.component("relate-write-local"), ref.component("database").config("durability-mode"), ref.invariant("durable-before-ack")]
    assumes = [ref.assumption("platform-barrier-is-durable")]
    rejected_alternatives = {
        "full-only" = "Offering only full charges a network-filesystem barrier to workloads that explicitly accept bounded loss."
        "adaptive-wait-window" = "Measuring barrier latency and waiting up to half of it optimizes batch formation, which matters only under write concurrency — the exception for an embedded engine — and adds a tuning mechanism whose benefit is concentrated where the engine is least used."
        "call-relaxed-modes-eventual-consistency" = "Reads in the live process see applied commits immediately, so the weakened property is crash durability, not consistency or isolation; naming it eventual consistency would misdescribe both."
        "odsync-on-append" = "O_DSYNC adds a barrier per write rather than per committed group and is generally slower than an explicit barrier at commit."
    }
}

ael.Decision("typed-c-abi-over-json") {
    title = "The client boundary is a typed ABI"
    statement = "The C ABI carries typed value handles and a kind enum exhaustive over the engine's value variants, a typed params builder, and one structured error object per fallible call; the JSON value path, the JSON handle API, the column-type stamp and the thread-local last-error slot are gone."
    rationale = "A JSON boundary cannot express a nested path, a nested temporal, a duration past its seconds total or a NaN, and its entity tag is collideable with user data; the error slot is not async-safe, so a client on an event loop reads another thread's error. Every client had built a repair for these, and the repairs disagreed."
    governs = [ref.interface("c-abi"), ref.component("relate-ffi"), ref.invariant("abi-type-fidelity"), ref.invariant("error-class-single-source")]
    rejected_alternatives = {
        "keep-json-values-and-sniff" = "Re-typing values from the column stamp and sniffing kind/srid keys is the class of hack the ABI existed to stop, and a user map carrying the same key still mis-hydrates."
        "keep-thread-local-error" = "A thread-local error is unreadable from the event-loop thread that awaits an async call, so the client reports a failure with no message."
        "additive-v3-later" = "Every ABI consumer is first-party and in-repo, so one break now costs nothing; after the first public release the ABI freezes and the same break would need a compatibility story."
        "keep-json-handle-aliases" = "The older JSON handle set and the query/connect aliases duplicated the tabular entry points and had no consumer beyond the C docs examples."
    }
}

ael.Decision("mcp-stdio-only-mount") {
    title = "The extension mount speaks MCP stdio only"
    statement = "A command-kind extension child is spawned over stdio pipes and driven through the MCP handshake; the manifest's protocol field names the MCP revision the package speaks, and one tool table in the wire kit is served by both the extension mount and the product MCP server."
    rationale = "Two wires meant two record readers, two refusal vocabularies, two test lanes and two tool tables — different names and different argument names for the same operation, with the tool bodies implemented twice. One wire and one table make a tool bug one fix."
    governs = [ref.interface("extension-mount"), ref.interface("mcp-tool-wire"), ref.component("relate-wire")]
    rejected_alternatives = {
        "keep-both-wires" = "Nothing but the first-party importers spoke wire v1 and all of them can speak MCP, so the dual mount bought no user anything while costing a second reader and a vestigial protocol field."
        "tool-bodies-in-the-cli-host" = "The product MCP server needs the same bodies, so keeping them in the host recreates the second implementation with two gatings and two refusal vocabularies."
        "shared-bodies-behind-a-wire-kit-feature" = "The kit is what a child links and must stay engine-free; an engine-side tool implementation belongs to the surface that serves agents."
        "detect-the-wire-from-the-first-line" = "Unimplementable while a v1 child reads stdin to end-of-input before its first record — and moot once one wire exists."
        "keep-hyphenated-tool-aliases" = "Two spellings for one tool is the parallel vocabulary being removed, and an MCP client reads tools/list on connect."
    }
}

ael.Decision("markdown-is-a-codec-not-an-extension") {
    title = "The markdown vault is a built-in codec, not an extension"
    statement = "relate-codec-markdown implements the folder codec trait and links only relate-core, relate-model and relate-markdown, so the same implementation runs in the host's process or behind the codec wire; relate-storage links it as a built-in and the folder host keeps no markdown-specific branch."
    rationale = "Markdown is part of the product on every surface, including builds that load no extension child; and a codec that reaches engine internals would prove the trait is not the whole contract."
    governs = [ref.component("relate-codec-markdown"), ref.component("relate-markdown"), ref.interface("folder-codec-wire"), ref.constraint("engine-leaf-purity")]
    rejected_alternatives = {
        "markdown-as-an-installed-extension" = "The WASM and Python builds load no extension child, and markdown is part of the product on both."
        "keep-markdown-inside-relate-storage" = "It would reach engine internals no wire-served codec has, and the trait would stop being the whole contract."
        "shared-family-layer-under-two-implementations" = "Two loads, two checkpoints and two vocabularies for one job — every fix lands twice."
        "rewrite-every-older-sidecar-at-open" = "A read-only open writes nothing, and a dirty WAL must replay over the sidecar it was written against; reading the legacy identity once covers both."
    }
}

# ---------------------------------------------------------------------------
# Tradeoffs — structural tensions, not bugs.
# ---------------------------------------------------------------------------

ael.Tradeoff("memory-vs-durability") {
    title = "Resident working set versus out-of-core size"
    statement = "Keeping the whole graph in RAM makes every traversal a pointer walk and every index a resident structure; it also makes the storable graph size a function of process memory."
    rationale = "The workload the engine targets — an agent's or a service's working graph — is traversed far more than it is grown, and a buffer pool would put a disk latency inside every hop."
    sides = [
        ael.TradeoffSide {
            item = ref.invariant("no-silent-write-retry")
            direction = "improves"
            explanation = "Snapshot-pinned readers walk resident structures with no pin-held IO, so a read never blocks a commit on a page fault."
        }
        ael.TradeoffSide {
            item = ref.requirement("one-artifact-embedding")
            direction = "degrades"
            explanation = "A graph larger than the process can hold has no fallback: the logical size cap refuses the write instead of spilling."
        }
    ]
    assumes = [ref.assumption("single-process-store")]
}

ael.Tradeoff("barrier-latency-vs-loss-window") {
    title = "Commit latency versus the crash loss window"
    statement = "Barriering every accepted group costs one platform barrier on the one working thread's critical path; not barriering accepts a bounded or checkpoint-sized window of acknowledged-but-lost commits."
    rationale = "The embedded steady state is one writer, so the barrier — not batch size — is what a commit waits for, and the useful choice is where to put it."
    sides = [
        ael.TradeoffSide {
            item = ref.invariant("durable-before-ack")
            direction = "improves"
            explanation = "Under full, an acknowledged commit is covered by the platform barrier, so recovery never has to reconcile an acknowledged write."
        }
        ael.TradeoffSide {
            item = ref.requirement("one-artifact-embedding")
            direction = "degrades"
            explanation = "The same barrier sits on the single writer's commit path, so a slow or remote filesystem is felt as commit latency by an in-process caller."
        }
    ]
    assumes = [ref.assumption("platform-barrier-is-durable")]

}

ael.Decision("write-engine-isolated-from-executor") {
    title = "Write-engine crates stay isolated from the query executor"
    statement = "Write-engine crates (relate-storage, relate-write-local) take no normal or build dependency on relate-executor; they exchange snapshots and redo only through relate-engine-api (GraphExport, GraphImport, RedoOp). A dev-dependency on relate-executor is permitted in relate-storage only so its unit tests can materialize an in-memory graph, enforced by cargo xtask check-boundaries (Rule R8)."
    rationale = "Keeping durability decoupled from query execution lets a local or future clustered write engine evolve without pulling the executor, while keeping relate-storage's unit test fixtures lightweight."
    governs = [ref.component("relate-storage"), ref.component("relate-write-local"), ref.component("relate-engine-api")]
    rejected_alternatives = {
        "direct-executor-dep-in-storage" = "Importing relate-executor directly from relate-storage couples WAL/checkpoint durability to the live graph layout and blocks alternative write engines."
    }
}

# ---------------------------------------------------------------------------
# Group containers. Parents own no files; the subsystem files own them.
# ---------------------------------------------------------------------------

ael.Component("engine") {
    runtime = "in_process_rust_crate"
    title = "Engine"
    statement = "The property-graph engine: values and catalogue, parser and front-end, planner, executor with the live MVCC graph, the WAL and snapshot codecs, the local write engine, and the Database facade that composes them."
    forbids = [
        ael.Forbid(ref.component("surfaces")) { reason = "The engine is the reusable core; an engine crate importing an adapter makes the adapter's lifecycle the engine's problem and prevents a new surface from embedding it.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("extensions")) { reason = "Extension children are spawned by a host, never linked by the engine; the one exception is the built-in markdown codec, which lives inside this group.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("testing-harnesses")) { reason = "Testing harness and benchmark crates may depend on anything; an engine dependency on one inverts that and ships harness code in the engine. Shared test helpers live in relate-test-support (dev-only per boundaries.rs R2).", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("engine-never-reaches-surface")]
}

ael.Component("surfaces") {
    runtime = "in_process_and_process_boundary"
    title = "Surfaces"
    statement = "Adapters of the engine to users and hosts: the CLI, the typed C ABI, the Bolt / HTTP / MCP servers, the Python and WASM bindings, the result formatters, the loaders and the folder codec host."
    forbids = [
        ael.Forbid(ref.component("testing-harnesses")) { reason = "A surface dependency on a testing harness or benchmark crate ships harness code in a product binary; shared test helpers are a dev dependency on relate-test-support only (boundaries.rs R3).", per = [ref.constraint("dependency-groups")] }
    ]
}

ael.Component("extensions") {
    runtime = "subprocess"
    title = "First-party extension children"
    statement = "The child processes of the extension program, spawned by a host and never linked into a product binary, plus the wire kit both sides of a mount share."
    forbids = [
        ael.Forbid(ref.component("surfaces")) { reason = "The host is not linkable into a child: a child that links a surface could reach the engine, the store handle and the trust boundary the mount exists to hold.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("database")) { reason = "A first-party child carries no Database; its only power is the MCP calls it makes back to the host, which is what keeps the mount's envelope meaningful.", per = [ref.constraint("engine-leaf-purity")] }
    ]
}

ael.Component("clients") {
    runtime = "in_process_ffi"
    title = "Language clients"
    statement = "The JavaScript, Java, Go, Swift and .NET bindings: each wraps the typed C ABI and invents no protocol of its own."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
}

ael.Component("testing") {
    runtime = "test_only"
    title = "Testing and evaluation"
    statement = "Synthetic graph generators and loadtest binaries, shared test helpers, the query-latency benchmark suite, codec fixtures and labs, and the workspace maintenance command."
}

ael.Component("testing-harnesses") {
    parent = ref.component("testing")
    runtime = "test_only"
    title = "Testing harnesses and labs"
    statement = "All non-shared testing crates (xtask, datasets, query-latency, graph-examples, codec-fixture, codec-lab, vortex-lab, agentbench, expand-workload) that product crates are strictly forbidden to depend on even in dev-dependencies (boundaries.rs R2/R3)."
}

ael.Component("repo-automation") {
    runtime = "maintainer_tooling"
    title = "Repository automation"
    statement = "The maintainer scripts and agent skills that gate this repository: ADR minting and numbering, changelog fragments, boundary and package checks, baseline comparison, release-note collection and review-ledger tooling."
}
