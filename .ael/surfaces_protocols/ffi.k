# The typed C ABI — relate-ffi.
#
# The one client boundary every language binding wraps (JS, Java, Go,
# Swift, .NET). It is an irreversible interface: after the first public
# release the surface freezes and only grows additively, so what crosses it
# is decided here rather than discovered per client.

import ael
import ael.impl
import ael.ref

ael.Component("relate-ffi") {
    parent = ref.component("surfaces")
    runtime = "in_process_ffi"
    title = "Typed C ABI"
    statement = "The raw FFI surface under `relate_*`: a tabular database/connection/result handle set, a value walker that reports each value's kind at every depth, a typed parameter builder, one structured error object travelling with the call that failed, and panic containment at every entry point."
    rationale = "A JSON value path cannot carry a nested path, a nested temporal, a duration past its seconds total or a NaN, and its entity tag collides with user data; a thread-local error slot is not async-safe. Every client had built its own repair for those, and the repairs disagreed — so the boundary is typed and the error rides the call."
    implements = [ref.interface("c-abi")]
    uses = [
        ael.Use(ref.component("database")) { purpose = "Opens stores, holds connections, runs statements and renders the engine's query result into the ABI frames." }
        ael.Use(ref.component("relate-model")) { purpose = "Maps every engine value shape onto the ABI's kind enum, and serializes result metadata through the canonical wire module." }
        ael.Use(ref.component("relate-core")) { purpose = "Temporal zone resolution and the value-depth cap the walker and the builder enforce." }
        ael.Use(ref.component("relate-codec-host")) { purpose = "Registers the installed folder codec provider at the first path open, so a store naming an installed codec opens through the ABI too.", via = [ref.interface("folder-codec-wire")] }
    ]
    preserves = [ref.invariant("abi-type-fidelity"), ref.invariant("error-class-single-source")]
    satisfies = [ref.requirement("clients-wrap-c-abi"), ref.requirement("one-artifact-embedding")]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-ffi"), "database-handle") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "atomic"
    phases = ["open", "poisoned", "freed"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "poisoned"
            via = [ref.component("relate-ffi").operation("run-statement")]
            condition = "a panic is caught while the handle is being operated on"
        }
        ael.Transition {
            from = "poisoned"
            to = "freed"
            via = [ref.component("relate-ffi").operation("open-store")]
            condition = "the caller closes the poisoned handle, which still frees it"
        }
        ael.Transition {
            from = "open"
            to = "freed"
            via = [ref.component("relate-ffi").operation("open-store")]
            condition = "the caller closes the handle after a normal run"
        }
    ]
    title = "Database handle"
    statement = "A caller-owned store handle: the open database plus the sticky poison flag a caught panic sets. A database handle may be shared across threads; its live state is the open store and nothing else."
    preserves = [ref.invariant("abi-panic-is-contained")]
}

ael.State(ref.component("relate-ffi"), "connection-handle") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["open", "poisoned", "freed"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "poisoned"
            via = [ref.component("relate-ffi").operation("run-statement")]
            condition = "a panic is caught while the connection is being operated on"
        }
        ael.Transition {
            from = "poisoned"
            to = "freed"
            via = [ref.component("relate-ffi").operation("connect")]
            condition = "the caller disconnects the poisoned connection, which still frees it"
        }
        ael.Transition {
            from = "open"
            to = "freed"
            via = [ref.component("relate-ffi").operation("connect")]
            condition = "the caller disconnects"
        }
    ]
    title = "Connection handle"
    statement = "A caller-owned session handle over one engine connection, with its own poison flag. Not safe for concurrent use: every call sharing a connection is serialized by the caller, while distinct connections may be used from distinct threads."
    preserves = [ref.invariant("abi-panic-is-contained")]
}

ael.State(ref.component("relate-ffi"), "result-frame") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "immutable"
    phases = ["populated", "freed"]
    transitions = [
        ael.Transition {
            from = "populated"
            to = "freed"
            via = [ref.component("relate-ffi").operation("walk-value")]
            condition = "the caller destroys the result"
        }
    ]
    title = "Result frame"
    statement = "One statement's outcome in exactly one of two modes: the rows frame (typed root value handles per cell, the metadata documents, the bookmark) or the error frame (the one error shape). The mode is a variant, so `is_error` derives from it rather than from a second flag."
    rationale = "A statement failure is an outcome, not a call failure; making it a variant of the result is what lets the caller read the failure's classification through the same handle it would have read rows from."
    preserves = [ref.invariant("abi-handles-are-root-owned")]
}

ael.State(ref.component("relate-ffi"), "params-builder") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["building", "lowered", "freed"]
    transitions = [
        ael.Transition {
            from = "building"
            to = "lowered"
            via = [ref.component("relate-ffi").operation("run-statement")]
            condition = "the statement lowers the tree as it stands, and the builder stays usable afterwards"
        }
        ael.Transition {
            from = "building"
            to = "freed"
            via = [ref.component("relate-ffi").operation("build-params")]
            condition = "the root is freed, which frees every child"
        }
    ]
    title = "Params builder"
    statement = "A MAP or LIST under construction: the root is the statement's parameter map, `put_list`/`put_map` hand back a child builder, and one tree has one owner. Each entry is lowered to the engine value at put time, with no JSON intermediate and no build step."
    preserves = [ref.invariant("abi-handles-are-root-owned"), ref.invariant("abi-boundary-bounds-are-fixed")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-ffi"), "internal-log") {
    set_at = "boot"
    values = ["0", "1"]
    default = "0"
    title = "Internal detail log"
    statement = "`RELATE_FFI_LOG=1` opts in to logging a caught panic's payload and an engine-internal original to the embedding host's stderr, for debugging. The default redacts: those texts are engine internals — type names, paths, assertion text — and the host's stderr, not the error shape, is the only channel that may carry them."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-ffi"), "open-store") {
    interface = ref.interface("c-abi")
    title = "Open a store"
    statement = "Opens a database handle — from a path, from a path read-only, from an in-memory bundle's bytes, or as a writable clone of those bytes — and, for the first path open in the process, registers the installed folder codec provider. Closing the handle is the same ownership boundary: `relate_database_close` frees it, poisoned or not."
    writes = [ref.component("relate-ffi").state("database-handle")]
    effects = ["io", "blocking", "allocates"]
    pre = ["Every `out` pointer is either NULL or points at storage the caller owns; the error out-param may be NULL to opt out of the shape."]
    post = [
        "On failure the handle out-param is set to NULL and the error out-param carries the one error shape; there is no half-open handle.",
        "A read-only open refuses writes at the engine, not by convention at the boundary, and leaves an older bundle byte-identical.",
        "A clone-from-bytes leaves no destination behind when it refuses.",
        "The handle owns the store; every connection, result and value minted from it is invalid once it is closed."
    ]
    errors = {
        OpenFailed = "The engine's refusal, rendered through the one error shape, with the handle out-param NULLed."
        Locked = "Another writer holds the store; a typed engine error, never a partially opened handle."
        InvalidUtf8Uri = "A boundary refusal: the URI is not UTF-8, so it cannot name a store."
    }
}

ael.Operation(ref.component("relate-ffi"), "connect") {
    interface = ref.interface("c-abi")
    title = "Connect and configure a session"
    statement = "Opens a connection on a database handle under a namespace, then applies the session settings a caller needs — namespace reselection between transactions, statement timeout, access mode — and disconnects when the caller is done."
    writes = [ref.component("relate-ffi").state("connection-handle")]
    reads = [ref.component("relate-ffi").state("database-handle")]
    effects = { has = ["allocates"], forbids = ["blocking", "io"] }
    pre = ["The database handle is open and not poisoned."]
    post = [
        "A NULL namespace selects the default namespace; an unknown one fails with the engine's 42N00 rather than connecting to nothing.",
        "The namespace name is matched case-insensitively; the resolved namespace is stamped on each result, not on the session.",
        "Access mode WRITE cannot lift a read-only open: the open's mode is the floor.",
        "A poisoned or NULL database handle refuses the connection and leaves the out-param NULL."
    ]
    errors = {
        NullOrPoisonedHandle = "A boundary refusal naming which handle was null or poisoned."
        UnknownNamespace = "The engine's 42N00, already resolved before any statement runs."
        UnknownAccessMode = "A value that is neither read nor write is refused rather than defaulted."
    }
    preserves = [ref.invariant("abi-panic-is-contained")]
}

ael.Operation(ref.component("relate-ffi"), "run-statement") {
    interface = ref.interface("c-abi")
    title = "Run a statement"
    statement = "Runs one statement with the typed parameter tree under construction, or classifies it without running it, and packs the outcome into a fresh result frame — rows or the one error shape."
    calls = [ref.component("relate-ffi").operation("build-params")]
    reads = [ref.component("relate-ffi").state("params-builder"), ref.component("relate-ffi").state("connection-handle")]
    writes = [ref.component("relate-ffi").state("result-frame")]
    effects = ["blocking", "allocates", "io"]
    pre = ["The connection handle is open and not poisoned; the parameter tree is complete as it stands."]
    post = [
        "A statement failure returns `RELATE_OK` with an error result — the failure is an outcome, read through the result handle, not a call failure.",
        "A call failure (a bad handle, an undecodable parameter, an exhausted budget) returns `RELATE_ERROR` and fills the out-param, and the result out-param is overwritten rather than left dangling.",
        "Every cell of a rows frame is a result-owned root value handle; every child minted below it is owned by the same result.",
        "The result carries the statement's resolved namespace, query type, mutation counters, notifications, plan, bookmark and elapsed/phase timings, each stamped once at construction.",
        "A caught panic during the statement poisons the connection handle and reports the internal-class shape."
    ]
    errors = {
        StatementFailed = "Rides the result as the error frame, with the engine's classification and the authored message."
        ParameterRefused = "A lowering refusal — malformed name, out-of-range component, unknown zone, a dimension the dtype cannot hold — returned before the engine is asked."
        NullResultOut = "A NULL result out-param is a boundary refusal; the statement is not run."
    }
    preserves = [ref.invariant("abi-error-rides-the-call"), ref.invariant("abi-internal-text-never-crosses")]
}

ael.Operation(ref.component("relate-ffi"), "manage-transaction") {
    interface = ref.interface("c-abi")
    title = "Manage a transaction"
    statement = "Begins, commits, rolls back or checkpoints the connection's explicit transaction, and hands the caller the commit's bookmark through an out-param the caller owns."
    reads = [ref.component("relate-ffi").state("connection-handle")]
    effects = ["blocking", "allocates", "io"]
    pre = ["The connection handle is open and not poisoned."]
    post = [
        "A commit writes the bookmark into the caller's out-string; a NULL bookmark out-param is refused without committing, so a caller that asked for the bookmark never half-commits.",
        "A commit with no open transaction is a status error carrying the engine's classification, not an error result.",
        "Opting out of the error shape (a NULL error out-param) still discriminates success from failure through the status."
    ]
    errors = {
        NoTransaction = "Commit or rollback with nothing open: a call failure with the engine's message."
        NullBookmarkOut = "Refused before any effect on the store."
        Conflict = "A write-write overlap is returned with its retryable transient code; the boundary never retries."
    }
    preserves = [ref.invariant("abi-error-rides-the-call")]
}

ael.Operation(ref.component("relate-ffi"), "build-params") {
    interface = ref.interface("c-abi")
    title = "Build the parameter tree"
    statement = "Creates the root parameter map, inserts entries through the typed putters (scalars, temporals with their zone, duration, point, vector, and the nested list/map builders), and frees the whole tree from its root."
    writes = [ref.component("relate-ffi").state("params-builder")]
    effects = { has = ["allocates"], forbids = ["blocking", "io"] }
    pre = ["A putter's name is non-NULL and unique inside a MAP builder, and NULL inside a LIST builder, which appends."]
    post = [
        "Lowering is typed end to end: each putter builds the engine value from its components at put time, with no JSON intermediate.",
        "Freeing a child handle is a no-op; the root owns the tree, and the tree is read as it stands when a statement runs, then stays usable.",
        "A refusal leaves the builder unchanged and usable — a partial put never commits half an entry."
    ]
    errors = {
        MalformedName = "A NULL name in a MAP builder, a duplicate name, or a name past the bounded string cap."
        ComponentOutOfRange = "A calendar date, wall time, offset, srid or coordinate the destination cannot represent."
        UnknownZone = "A zone id the engine's temporal table does not know."
        BudgetExceeded = "The entry count, the per-argument byte cap or the builder-wide byte budget; the tree is otherwise untouched."
        DepthExceeded = "Nesting past the engine's value-depth cap."
    }
    preserves = [ref.invariant("abi-boundary-bounds-are-fixed"), ref.invariant("abi-handles-are-root-owned")]
}

ael.Operation(ref.component("relate-ffi"), "walk-value") {
    interface = ref.interface("c-abi")
    title = "Walk a result value"
    statement = "Reads a result cell as a value handle, reports its kind, and descends one level at a time through the kind-specific accessors — scalars, entity and element ids, list and map containers, path elements, temporal components, duration, point and vector components."
    reads = [ref.component("relate-ffi").state("result-frame")]
    effects = { has = ["allocates"], forbids = ["blocking", "io"] }
    pre = ["The handle is a value previously obtained from the owning result, directly or by descent."]
    post = [
        "Discrimination is structural at every depth: a user map is MAP, an entity is NODE or RELATIONSHIP, and a nested path is PATH wherever it sits.",
        "Children are minted lazily, one level per descent, and owned by the result — there is no per-value free.",
        "Strings and temporals cross as owned C strings and components, so a value's kind never has to be inferred from a sibling field."
    ]
    errors = {
        OutOfKind = "A defined refusal in the form the return type allows: NULL from a pointer accessor, -1 from a count accessor, `RELATE_ERROR` from a scalar read with its out-params untouched."
        NullHandle = "Refused identically to an out-of-kind access; a Cypher null is a handle of kind NULL, never a NULL handle."
        UncarriedKind = "A value shape this ABI version carries no kind for reports -1 and refuses every accessor rather than guessing a kind."
    }
    preserves = [ref.invariant("abi-type-fidelity"), ref.invariant("abi-out-of-kind-access-is-defined")]
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------

ael.Flow("abi-statement-round-trip") {
    mode = "pipeline"
    trigger = ref.component("relate-ffi").operation("run-statement")
    title = "Statement round trip"
    statement = "The one path a client's statement takes: open a store, connect under a namespace, build the typed parameters, run the statement into a result frame, walk the cells, then release the result and the handles."
    steps = [
        ref.component("relate-ffi").operation("open-store")
        ref.component("relate-ffi").operation("connect")
        ref.component("relate-ffi").operation("build-params")
        ref.component("relate-ffi").operation("run-statement")
        ael.Step(ref.component("relate-ffi").operation("walk-value")) { action = "one level per descent; the result owns every handle minted" }
        "The caller destroys the result (freeing every value handle), frees the parameter tree from its root, disconnects and closes the store."
    ]
    effects = ["allocates", "blocking", "io"]
    preserves = [ref.invariant("abi-type-fidelity"), ref.invariant("abi-handles-are-root-owned")]
}

ael.Flow("abi-poison-recovery") {
    mode = "recovery"
    recovers = [ref.component("relate-ffi").state("database-handle"), ref.component("relate-ffi").state("connection-handle")]
    title = "Recover from a poisoned handle"
    statement = "What a caller does after a caught panic poisoned a handle: the handle keeps answering a defined refusal, is closed rather than retried, and a fresh open-or-connect restores service — no call attempts to un-poison a handle in place."
    steps = [
        "A later call on the poisoned handle returns `RELATE_ERROR` with the internal-class shape (or NULL from a result accessor)."
        "The caller stops treating the handle as usable: its engine state is the state the panic left behind."
        ael.Step(ref.component("relate-ffi").operation("open-store")) { action = "close the poisoned database handle — close frees a poisoned handle — then open a fresh one" }
        ael.Step(ref.component("relate-ffi").operation("connect")) { action = "disconnect the poisoned connection, then connect again on the fresh database" }
        "The engine's store is untouched by the recovery: the poison is a boundary fact, not a store fact."
    ]
    effects = ["allocates", "io", "blocking"]
    preserves = [ref.invariant("abi-panic-is-contained")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("abi-error-rides-the-call") {
    category = "safety"
    title = "The error travels with the call that failed"
    statement = "There is no thread-local error slot: a statement failure is an error result returned with success status, every other failure returns the error status and fills that call's own trailing `error_json` out-param, and a call that opts out of the shape still discriminates failure through its status."
    rationale = "A thread-local slot is unreadable from the event-loop thread that awaits an async call, so a client reports a failure with no message — and two concurrent calls on one thread overwrite each other's error."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("abi-panic-is-contained") {
    category = "safety"
    title = "A panic never unwinds across the boundary"
    statement = "Every entry point runs its work — argument decoding included — inside a catch, so no Rust panic unwinds into C; a caught panic poisons the handle it was operating on, every later call on that handle answers a defined refusal, and close/destroy still free it."
    rationale = "Unwinding into C is undefined behaviour, and continuing to use a handle whose invariants were interrupted is the same hazard one call later."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("abi-handles-are-root-owned") {
    category = "safety"
    title = "One tree, one owner"
    statement = "Value handles are owned by their result — the cell's root is minted with the result, children are minted lazily on first descent, and destroying the result frees all of them — while parameter builders are owned by their root, children are borrowed, and freeing a child is a no-op."
    rationale = "A per-value free would need the ABI to know whether two accessors returned the same node; deriving ownership from the one root makes that question unaskable, and it matches how each client already scopes a result or a request."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("abi-out-of-kind-access-is-defined") {
    category = "safety"
    title = "Out-of-kind and null access is a defined refusal"
    statement = "Calling an accessor on a value of another kind, or on a NULL handle or out-param, is defined behaviour with a per-return-type refusal: NULL from a pointer accessor, -1 from a count accessor, `RELATE_ERROR` from a scalar read whose out-params stay untouched. A Cypher null is a handle of kind NULL, never a NULL handle."
    rationale = "The alternative — undefined behaviour on a mismatched call — puts a client-language mistake in the same class as a use-after-free, and the ABI is the only layer that can rule it out for every client at once."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("abi-boundary-bounds-are-fixed") {
    category = "budget"
    title = "Boundary bounds are fixed and refused typed"
    statement = "The parameter builder's entry count, bounded string length, aggregate byte budget and nesting depth are fixed constants with one refusal path each, and a refusal leaves the builder unchanged; the same depth cap bounds value encoding in both directions."
    rationale = "An unbounded putter loop is a client-side accident that becomes a host out-of-memory, and a cap that is a CLI knob invites a deployment that turns the protection off."
    scope = [ref.component("relate-ffi")]
}

ael.Invariant("abi-internal-text-never-crosses") {
    category = "safety"
    title = "Engine internals never ride the error shape"
    statement = "A panic payload and the engine-internal error variant's original text never cross the boundary: the shape carries the fixed internal-class message, and the original is logged to the host's stderr only when the host opts in."
    rationale = "A panic payload names types, paths and assertions — a disclosure to every remote client of a served deployment, and useless to the client that cannot act on it."
    scope = [ref.component("relate-ffi")]
}

# ---------------------------------------------------------------------------
# Decisions
# ---------------------------------------------------------------------------

ael.Decision("abi-panic-poisons-the-handle") {
    title = "A caught panic poisons its handle"
    statement = "A panic caught inside an entry point leaves the handle allocated but poisoned: every later operation answers a defined refusal and close/destroy still frees it. Nothing retries, and nothing un-poisons a handle in place."
    rationale = "The panic interrupted the engine at an unknown point, so the handle's invariants — an open transaction, a snapshot pin, a partially applied write — are exactly what cannot be trusted. Freeing inside the catch would hand a live pointer back to a client that may still use it, and leaving the handle usable converts one contained panic into a second, uncontained fault."
    governs = [
        ref.component("relate-ffi")
        ref.component("relate-ffi").state("database-handle")
        ref.component("relate-ffi").state("connection-handle")
        ref.component("relate-ffi").operation("run-statement")
    ]
    rejected_alternatives = {
        "free-the-handle-on-panic" = "The client still holds the pointer it passed in, so freeing turns a contained panic into a use-after-free on the next call — the one class of bug the ABI cannot make recoverable."
        "abort-the-process" = "An embedded engine that kills its host on a library bug takes the host's unrelated work with it, and the caller loses even the error shape that would have named what happened."
        "un-poison-on-success" = "A successful call says nothing about the state a previous panic left behind; clearing the flag would make the second failure appear at a point unrelated to its cause."
    }
}

ael.Decision("abi-params-are-a-builder-tree") {
    title = "Parameters arrive as a typed builder tree"
    statement = "Parameters cross as a mutable MAP/LIST tree with one owner, lowered to engine values at put time, read as it stands when a statement runs, and reusable afterwards."
    rationale = "The alternative shapes all re-type at the boundary: a JSON string needs a parser in the client and loses the same kinds the result path refuses to lose, and a caller-supplied array of tagged values makes the client responsible for the tag vocabulary and its own depth and size bounds. A builder keeps both directions of the boundary the same algebra and puts the bounds on the host side where they can be enforced."
    governs = [
        ref.component("relate-ffi")
        ref.component("relate-ffi").operation("build-params")
        ref.component("relate-ffi").state("params-builder")
    ]
    rejected_alternatives = {
        "json-string-parameters" = "A JSON parameter string re-types on both sides: a map with an entity-like key becomes indistinguishable from an entity, temporals lose their zone, and NaN has no spelling — the identical class of loss the typed result path exists to remove."
        "caller-tagged-value-array" = "Handing the ABI an array of pre-tagged values moves the tag vocabulary, the depth limit and the aggregate byte bound into every client, which is where they would drift."
        "build-step-copies-the-tree" = "A build step that returns an immutable buffer doubles the allocation and adds a state the caller must not forget to close; reading the tree as it stands costs nothing and keeps the builder reusable."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-ffi")) {
    owns = [impl.glob("surfaces/relate-ffi/**")]
    code = [
        impl.symbol("relate_status", file = "surfaces/relate-ffi/src/abi.rs", purpose = "The two-value status every fallible entry point returns.")
        impl.symbol("relate_value_kind", file = "surfaces/relate-ffi/include/relate.h", purpose = "The public kind enum; the Rust side maps onto it with one exhaustive match.")
        impl.symbol("relate_database", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The store handle and its poison flag.")
        impl.symbol("relate_connection", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The session handle and its poison flag.")
        impl.symbol("relate_query_result", file = "surfaces/relate-ffi/src/result.rs", purpose = "The result handle, whose two modes are one variant.")
        impl.symbol("relate_params", file = "surfaces/relate-ffi/src/params.rs", purpose = "The parameter builder, opaque to C.")
        impl.symbol("contain", purpose = "The shared catch-and-poison wrapper every entry point runs under.")
    ]
}

impl.Bind(ref.component("relate-ffi").state("result-frame")) {
    code = [impl.symbol("relate_result_is_error", file = "surfaces/relate-ffi/src/result.rs", purpose = "The mode read, derived from the variant.")]
}

impl.Bind(ref.component("relate-ffi").state("database-handle")) {
    code = [impl.symbol("relate_database_close", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The one free, which still frees a poisoned handle.")]
}

impl.Bind(ref.component("relate-ffi").operation("open-store")) {
    code = [impl.symbol("relate_database_open", file = "surfaces/relate-ffi/src/tabular.rs")]
}

impl.Bind(ref.component("relate-ffi").operation("connect")) {
    code = [
        impl.symbol("relate_connect_namespace", file = "surfaces/relate-ffi/src/tabular.rs")
        impl.symbol("relate_conn_set_access_mode", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The access floor a WRITE request cannot lift.")
    ]
}

impl.Bind(ref.component("relate-ffi").operation("run-statement")) {
    code = [
        impl.symbol("relate_query_params", file = "surfaces/relate-ffi/src/tabular.rs")
        impl.symbol("relate_classify_params", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The same statement without execution, for a plan-only answer.")
    ]
}

impl.Bind(ref.component("relate-ffi").operation("manage-transaction")) {
    code = [impl.symbol("relate_conn_commit", file = "surfaces/relate-ffi/src/tabular.rs", purpose = "The bookmark handover and the NULL-out refusal.")]
}

impl.Bind(ref.component("relate-ffi").operation("build-params")) {
    code = [
        impl.symbol("relate_params_new", file = "surfaces/relate-ffi/src/params.rs")
        impl.symbol("relate_params_put_map", file = "surfaces/relate-ffi/src/params.rs", purpose = "The container rule: a MAP takes a unique non-NULL name, a LIST takes NULL and appends.")
        impl.symbol("MAX_PARAM_TOTAL_BYTES", purpose = "The builder-wide aggregate budget shared by root and children.")
        impl.symbol("MAX_PARAM_ENTRIES", purpose = "The per-container entry cap.")
    ]
}

impl.Bind(ref.component("relate-ffi").operation("walk-value")) {
    code = [
        impl.symbol("relate_value_at", file = "surfaces/relate-ffi/src/result.rs")
        impl.symbol("relate_value_map_get", file = "surfaces/relate-ffi/src/value.rs", purpose = "A pointer accessor: NULL is its defined out-of-kind refusal.")
        impl.symbol("relate_value", file = "surfaces/relate-ffi/src/value.rs", purpose = "The result-owned handle: root stored, children minted lazily.")
    ]
}

impl.Bind(ref.invariant("abi-type-fidelity")) {
    verified_by = [
        impl.symbol("walker_round_trips_kinds_at_every_depth")
        impl.symbol("header_kind_enum_mirrors_the_rust_enum", purpose = "The public kind enum and the Rust mirror cannot drift.")
        impl.symbol("walker_reads_every_temporal_kind_as_components", purpose = "Temporals cross as components, not as a formatted string.")
    ]
}

impl.Bind(ref.invariant("abi-error-rides-the-call")) {
    verified_by = [
        impl.symbol("ffi_statement_failure_rides_the_result_with_the_engine_classification")
        impl.symbol("ffi_good_result_is_not_an_error_result")
        impl.symbol("ffi_query_connection_failure_is_a_status_error_not_an_error_result")
        impl.symbol("error_shape_json_renders_the_documented_keys_and_escapes_the_message")
    ]
}

impl.Bind(ref.invariant("abi-panic-is-contained")) {
    verified_by = [
        impl.symbol("ffi_tabular_panic_is_caught_poisons_and_fills_the_error_shape")
        impl.symbol("ffi_connect_on_poisoned_db_nulls_out_param")
        impl.symbol("ffi_query_on_poisoned_conn_nulls_out_param")
    ]
}

impl.Bind(ref.invariant("abi-handles-are-root-owned")) {
    verified_by = [
        impl.symbol("walker_handles_are_result_owned_and_stable")
        impl.symbol("ffi_params_refusals_leave_the_builder_unchanged_and_usable")
        impl.symbol("ffi_params_scalars_maps_and_reuse")
    ]
}

impl.Bind(ref.invariant("abi-out-of-kind-access-is-defined")) {
    verified_by = [
        impl.symbol("walker_out_of_kind_access_is_a_defined_refusal")
        impl.symbol("ffi_commit_null_bookmark_out_is_refused_without_committing", purpose = "The NULL-out-param half, checked where it costs a write.")
    ]
}

impl.Bind(ref.invariant("abi-boundary-bounds-are-fixed")) {
    verified_by = [
        impl.symbol("ffi_params_builder_caps_accept_the_limit_and_refuse_one_past")
        impl.symbol("ffi_params_malformed_names_and_strings_are_defined_refusals")
    ]
}

impl.Bind(ref.invariant("abi-internal-text-never-crosses")) {
    verified_by = [
        impl.symbol("engine_internal_text_and_panic_payloads_never_ride_the_shape")
        impl.symbol("internal_stage_storage_messages_cross_with_their_kind", purpose = "The internal class still carries its kind, so redaction is not the same thing as erasure.")
    ]
}
