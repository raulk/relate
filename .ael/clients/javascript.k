# client-javascript — the Node.js binding.
#
# R2: the client owns a state it must get right across a call sequence —
# the native handle, its closed flag and the one async call in flight on a
# connection — and it walks a live pointer tree the engine owns. Node has
# no finalizer it can rely on for a native pointer, so the guard is the
# lifetime.

import ael
import ael.impl
import ael.ref

ael.Component("client-javascript") {
    parent = ref.component("clients")
    runtime = "in_process_ffi"
    title = "JavaScript client"
    statement = "The `@relate/relate` npm package: a koffi FFI binding over the typed C ABI with a library-resolution ladder and an ABI version gate, a one-line-per-symbol FFI declaration table, synchronous and worker-thread query forms, a two-direction typed value codec, a typed error channel, closed result-metadata vocabularies, bundle-bytes open/clone, graph extraction and a scoped read-only mode."
    rationale = "The native library is resolved by a ladder — an explicit override, then the published platform package, then the repository build — because a wrong library is the failure this client can least afford: koffi binds a C prototype by name, so an older library answers with a signature the client's declarations do not describe. The version gate at load is what turns that into a startup error."
    description = "The package ships one module per concern — loader, abi, index, values, errors, metadata, graph, entity — and names them in `package.json`'s `files` list, so the published package and the source tree are the same set. `index.d.ts` is the declared TypeScript surface and is excluded from AEL's index by the repository's ignore list; the module docs are the contract it repeats."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
    forbids = [
        ael.Forbid(ref.component("database")) { reason = "The client is a pure FFI binding; it sees the engine only through the ABI's symbols, and a link to the crate would be a second boundary with its own version.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("testing")) { reason = "A testing crate reachable from the published package would ship harness code to users; the client's own suites run against a built librelate_ffi.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [
        ref.invariant("client-reaches-only-the-c-abi")
        ref.invariant("handle-call-outlives-its-guard")
        ref.invariant("closed-vocabulary-is-refused-not-passed-through")
        ref.invariant("error-classification-comes-from-the-abi")
        ref.invariant("untrusted-wire-text-is-escaped-before-it-is-echoed")
        ref.invariant("loaded-library-is-the-declared-abi")
        ref.invariant("one-declaration-per-abi-symbol")
        ref.invariant("value-round-trip-is-lossless")
        ref.invariant("sync-and-async-share-one-channel")
    ]
}

ael.State(ref.component("client-javascript"), "handle-guard") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One closed flag per handle; a synchronous call refuses while an async call is in flight on the same connection."
    title = "Handle guard"
    statement = "A handle's closed flag and, on a connection, the flag marking an async call in flight — the two facts every method checks before it touches the native pointer."
    rationale = "Node is single-threaded but an async query runs on koffi's worker thread. A synchronous call that started while one was in flight would be two calls on one connection, which the ABI's thread contract forbids, and a close during either would free the pointer under a running call. Two flags cover both, and refusing synchronously is a bug a user can see."
    preserves = [ref.invariant("handle-call-outlives-its-guard"), ref.invariant("sync-and-async-share-one-channel")]
}

ael.State(ref.component("client-javascript"), "ffi-declarations") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "One table of C prototypes, resolved once against the loaded library; no second table and no per-module copy."
    title = "FFI declaration table"
    statement = "The connection and result surface's `librelate_ffi` prototypes, declared once by their C names and exported by the same names, so a declaration and its export cannot drift apart."
    rationale = "koffi binds a prototype and returns a callable; a second declaration of the same symbol elsewhere in the package is a second prototype for one C function, and the one that runs is whichever module was required first. One table makes a signature change one line."
    preserves = [ref.invariant("one-declaration-per-abi-symbol")]
}

ael.Operation(ref.component("client-javascript"), "load-library") {
    interface = ref.interface("c-abi")
    title = "Resolve and gate the native library"
    statement = "Resolve `librelate_ffi` — an explicit `RELATE_LIB` override, then the platform's optional dependency, then the repository build — and refuse at load unless the library reports ABI version 2."
    effects = ["io", "allocates"]
    pre = [
        "A missing platform package is not an error: resolution continues down the ladder.",
        "An installed package that is broken — a corrupt manifest, a permissions failure — is rethrown, never masked by the repository build."
    ]
    post = [
        "A library with no `relate_abi_version` symbol, or one reporting another version, fails at load with both versions named, so no call is ever attempted against a mismatched ABI.",
        "The published platform package name is derived from the platform/arch key, so a new platform is one row in the table plus one published package.",
        "A stale repository build never impersonates the published library: only a genuinely absent package falls through to it."
    ]
    errors = {
        IncompatibleAbi = "The loaded library reported a version this client does not speak, or exports no version symbol; refused at load."
        BrokenPlatformPackage = "The platform package resolved but could not be read; rethrown rather than falling back."
    }
    preserves = [ref.invariant("loaded-library-is-the-declared-abi")]
}

ael.Operation(ref.component("client-javascript"), "open-store") {
    interface = ref.interface("c-abi")
    title = "Open or clone a store"
    statement = "Open a database from a URI or read-only, open bundle bytes as an ephemeral read-only view, or clone bundle bytes into a new durable store, closing the handle on every failure path."
    writes = [ref.component("client-javascript").state("handle-guard")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "A bundle-bytes source is an `ArrayBuffer`-shaped value, checked before the crossing: the buffer and its length cross as a trusted-length pair, so a byte count is never inferred from a NUL terminator.",
        "The clone destination follows the store-suffix rule and must not already exist."
    ]
    post = [
        "`openBytes` keeps nothing of the source buffer: the snapshot loads, an in-bundle WAL replays, and the bytes are released — writes and checkpoints then refuse exactly as a read-only open does.",
        "A refused clone source never creates the destination, and a clone that fails after creating it removes it.",
        "A failed open throws the ABI's typed error and leaves no handle."
    ]
    errors = {
        Error = "The ABI's own classification, on a typed exception rather than a string."
        TypeError = "A malformed argument — a URI that is not a string, a bundle source that is not bytes; refused before the crossing."
    }
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-javascript"), "query-statement") {
    interface = ref.interface("c-abi")
    title = "Run a statement synchronously"
    statement = "Resolve the two documented call shapes — statement plus params object, or tagged template — into text and params, build the typed params tree, run one statement, and destroy the builder and the result on every path."
    reads = [
        ref.component("client-javascript").state("handle-guard")
        ref.component("client-javascript").state("ffi-declarations")
    ]
    effects = ["blocking", "allocates"]
    pre = [
        "No async call is in flight on this connection: a synchronous call that overlapped one would be two calls on one connection.",
        "The handle is not closed."
    ]
    post = [
        "An argument refusal happens before the crossing, so a bad parameter costs no native call.",
        "The builder root and the result are destroyed on every return path, including a refused statement, so neither leaks a native allocation per statement.",
        "A statement failure throws the ABI's typed error, never a client-assembled one."
    ]
    errors = {
        ClosedError = "The handle was closed; a client-side refusal with no classification, because the call never reached the engine."
        SyncRefusalError = "An async call was in flight on this connection."
        Error = "The ABI's classification of the statement's own failure."
    }
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-javascript"), "query-statement-async") {
    interface = ref.interface("c-abi")
    title = "Run a statement on the worker thread"
    statement = "Run one statement through koffi's async form, rejecting the returned promise with whatever the call produced — its typed error from the result handle, or a connection failure from the error out-array."
    reads = [ref.component("client-javascript").state("handle-guard")]
    effects = ["allocates", "blocking"]
    pre = ["Overlapping async calls on one connection are queued, because the ABI allows one call at a time per connection."]
    post = [
        "A failing statement's classification rides the result handle back from the worker thread, so the rejection carries the code, GQLSTATUS, stage and retryable flag on the thread the caller awaits on.",
        "An argument refusal — the text gate and the params builder's refusals alike — rejects the promise and never throws synchronously: one argument-refusal channel, and an async call never throws before returning its promise.",
        "A synchronous call started while this one is queued is refused, so the two forms cannot interleave on one connection."
    ]
    errors = {
        Error = "The ABI's classification, carried from the worker thread rather than read from a slot on the wrong one."
        TypeError = "A malformed argument, surfaced as a rejection."
    }
    preserves = [ref.invariant("sync-and-async-share-one-channel"), ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-javascript"), "encode-value") {
    interface = ref.interface("c-abi")
    title = "Encode parameters"
    statement = "Turn a plain JavaScript params object into the ABI's params-builder tree, one putter per value class, with a container becoming a child builder the root owns."
    effects = ["allocates"]
    post = [
        "A value class is chosen by the value, not by a tag: a `BigInt` outside the safe-integer window stays an exact integer, so a 64-bit id survives the round trip.",
        "The same value classes decode produces bind back unchanged — one vocabulary for both directions.",
        "A value the builder cannot carry is refused with a typed error naming the parameter, before any part of the tree is committed to a call."
    ]
    errors = {
        BuilderRefusal = "A parameter the ABI's putters cannot carry; refused before the crossing."
    }
    preserves = [ref.invariant("value-round-trip-is-lossless")]
}

ael.Operation(ref.component("client-javascript"), "decode-value") {
    interface = ref.interface("c-abi")
    title = "Decode a result cell"
    statement = "Walk one cell's value handle into a JavaScript value by the kind the walker reports at every depth, recursing for containers and refusing a kind this client does not know."
    effects = ["allocates"]
    post = [
        "The kind comes from the walker, so a nested path is a path, a user map carrying an entity-like key is a map, and a nested temporal keeps its components rather than flattening to a string.",
        "An integer is a `number` when it is exactly representable and a `BigInt` otherwise — deterministic by value, never koffi's per-call choice, so a caller's `typeof` never depends on the magnitude of the data.",
        "A decoded entity is marked as one by a shape no user map can forge, so `result.graph`'s extraction cannot mistake a user's map for a node.",
        "A kind outside this client's set is a defined error naming it, never `undefined`."
    ]
    errors = {
        AbiViolation = "The walker reported a kind or a shape the client does not know; refused naming it, because silently decoding it as null is a wrong value a caller cannot detect."
    }
    preserves = [ref.invariant("value-round-trip-is-lossless"), ref.invariant("client-reaches-only-the-c-abi")]
}

ael.Operation(ref.component("client-javascript"), "decode-error") {
    interface = ref.interface("c-abi")
    title = "Decode a failed call's error"
    statement = "Parse the error document the ABI returned into a typed exception through the one field table that also drives the client-side refusal constructor, and free the native string on every path."
    effects = ["allocates"]
    post = [
        "The field table is the single vocabulary: it validates the wire document, assigns the exception's properties, and builds the client-side refusal's facts, so a new wire field is one edit and never a second hand-maintained key set.",
        "A client-side refusal (a closed handle, a sync refusal) carries the no-classification shape — null for every classified field but a real `false` for `retryable` — so a caller's branch never mistakes the absence of a classification for a classification.",
        "A closed-vocabulary value echoed into a refusal is escaped and bounded, so a hostile native library cannot inject log lines through an error message."
    ]
    errors = {
        AbiViolation = "The error document did not carry the ABI's fields, or a vocabulary value was outside its set; refused naming the field."
    }
    preserves = [ref.invariant("error-classification-comes-from-the-abi"), ref.invariant("untrusted-wire-text-is-escaped-before-it-is-echoed")]
}

ael.Operation(ref.component("client-javascript"), "close-handle") {
    interface = ref.interface("c-abi")
    title = "Close a handle"
    statement = "Mark the handle closed, release the native handle once, and make every later method throw `ClosedError` and every later `close()` a no-op."
    writes = [ref.component("client-javascript").state("handle-guard")]
    effects = ["blocking", "allocates"]
    post = [
        "Close is idempotent and refuses nothing, so a `finally` that closes twice is not an error.",
        "No method after close touches the native pointer; each refuses with `ClosedError`, a client-side refusal carrying no classification.",
        "Close is the one way a file store becomes reopenable in this process: a caller that writes, closes every handle and reopens reads back what it wrote."
    ]
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-javascript"), "read-only-scope") {
    interface = ref.interface("c-abi")
    title = "Run a scope read-only"
    statement = "Arm the connection's read access mode for the duration of a function — sync or async — remembering the mode it found and restoring it, with overlapping and nested scopes sharing one arm."
    reads = [ref.component("client-javascript").state("handle-guard")]
    effects = ["blocking", "allocates"]
    post = [
        "A write inside the scope is refused at admission with the engine's access-mode classification, and nothing is written.",
        "The scope resolves with the function's result, sync or async, so a caller cannot tell the two forms apart by the scope's return.",
        "The raw setter and getter stay internal: application code holds only the scoped form, which restores what it read."
    ]
    errors = {
        Error = "Arming or restoring the mode failed at the ABI; surfaced rather than swallowed, because a failed restore leaves the connection refusing writes."
    }
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-javascript"), "extract-graph") {
    title = "Extract the result's graph"
    statement = "Collect the unique nodes and relationships from a materialized result's decoded values, de-duplicated by element id and kept in first-seen order."
    effects = ["allocates"]
    post = [
        "Only values the walker marked as entities are collected, so a user's map that happens to carry element-id-shaped keys is not a node.",
        "De-duplication is by element id, so a node reached by two paths appears once, and the order is first-seen so a caller's output is stable."
    ]
    preserves = [ref.invariant("value-round-trip-is-lossless")]
}

# ---------------------------------------------------------------------------
# client-javascript-loadtest — the Node load lanes.
# ---------------------------------------------------------------------------

ael.Component("client-javascript-loadtest") {
    parent = ref.component("client-javascript")
    runtime = "subprocess_cli"
    title = "Node load lanes"
    statement = "The package's `loadtest/` workloads and `bin/` entry points: the synthetic fraud and identity graph generators, their read and write use-cases, the flag parser and help text, the writing retry loop and the latency report they print."
    rationale = "A load lane is a workload, not a client API. Keeping it a child means a change to a benchmark query cannot read as a change to the driver, and the report's shape — the one thing a comparison depends on — is owned beside the workloads that produce it rather than in the package entry module."
    uses = [
        ael.Use(ref.component("client-javascript")) { purpose = "The one exported client the workloads drive; a lane that reached the loaded library directly would measure a different binding than users have." }
    ]
    preserves = [ref.invariant("client-reaches-only-the-c-abi"), ref.invariant("report-schema-is-a-contract")]
}

ael.Operation(ref.component("client-javascript-loadtest"), "run-node-workload") {
    title = "Run a Node load workload"
    statement = "Generate the synthetic graph, run the workload's reading and writing use-cases with a bounded write-retry loop, and print the latency summary the run measured."
    effects = ["io", "blocking", "allocates"]
    pre = [
        "A conflict in a write use-case is retried a bounded number of times; past the bound the operation's failure is recorded and the run exits non-zero.",
        "Node runs the workload on one thread, so a flag the native lanes honour and this one cannot is accepted for flag parity and reported as ignored rather than silently dropped."
    ]
    post = [
        "The engine version and the report schema version are printed with the measurements, so a report read later names the contract it was written under.",
        "A retried operation is one record, not two, so the throughput number is the workload's and not the retry loop's.",
        "An operation that failed surfaces rather than being dropped from the sample."
    ]
    preserves = [ref.invariant("report-schema-is-a-contract")]
}

# ---------------------------------------------------------------------------
# The JavaScript client's own invariants.
# ---------------------------------------------------------------------------

ael.Invariant("loaded-library-is-the-declared-abi") {
    category = "safety"
    title = "The library a client loads is the ABI it declared"
    statement = "Before any symbol is bound for a call, the client resolves `librelate_ffi` through its one ladder and refuses to load a library whose `relate_abi_version` is not 2 or is absent; a broken platform package is rethrown rather than masked by the repository build."
    rationale = "koffi binds a C prototype by name and does not check it. A library that predates a symbol answers `MODULE_NOT_FOUND`-style or binds a function with a different arity, and the failure surfaces as wrong data or a crash in a user's process. One version check at load converts all of it into a startup error naming both versions."
    scope = [ref.component("client-javascript")]
}

ael.Invariant("one-declaration-per-abi-symbol") {
    category = "consistency"
    title = "Each ABI symbol is declared once"
    statement = "Every `relate_*` symbol the package calls is declared exactly once, in one table, on the line that also exports it; no second module carries its own prototype for the same C function."
    rationale = "Two prototypes for one C function means the one that runs is whichever module was required first — a behaviour that depends on import order and cannot be reviewed. Declaring and exporting on one line makes drift a syntax-level impossibility rather than a test result."
    scope = [ref.component("client-javascript")]
}

ael.Invariant("value-round-trip-is-lossless") {
    category = "safety"
    title = "A parameter binds back as the value it was"
    statement = "A value decoded from a result and bound back as a parameter is the same value: an integer is a `number` when it is exactly representable and a `BigInt` otherwise, determined by the value and never by the call; a path stays a path, a user map stays a map, a nested temporal keeps its components, and a decoded entity is marked by a shape a user value cannot forge."
    rationale = "The JavaScript number type holds 53 bits and Cypher's INTEGER holds 64, so a per-call choice between them makes a client's `typeof` depend on the data — a 64-bit element id from an entity read becomes a different value than the same id written. Deciding by value makes the two directions one function."
    scope = [ref.component("client-javascript")]
}

ael.Invariant("sync-and-async-share-one-channel") {
    category = "consistency"
    title = "Both call forms report the same way"
    statement = "The synchronous and the worker-thread forms of a statement resolve arguments, build parameters and surface failures identically: an argument refusal rejects a promise and throws synchronously in the same case, a statement failure carries the ABI's classification either way, and a synchronous call starting while an async one is in flight is refused rather than allowed to interleave."
    rationale = "The retired thread-local error slot made exactly this asymmetry invisible: an async caller read the slot on the event-loop thread and reported a failure with no message, while the sync caller read the right one. One channel means a caller can switch forms without changing its error handling."
    scope = [ref.component("client-javascript")]
}

# ---------------------------------------------------------------------------
# A config and the one assumption.
# ---------------------------------------------------------------------------

ael.Config(ref.component("client-javascript"), "library-source") {
    set_at = "dynamic"
    values = ["override", "platform-package", "repo-target"]
    default = "platform-package"
    title = "Which library the client loads"
    statement = "The rung of the resolution ladder that supplied `librelate_ffi`: `RELATE_LIB` names a path outright, the published per-platform optional dependency provides the shipped library, and the repository build is the fall-through for development."
    rationale = "The three rungs answer different questions — an operator pinning a library, a user installing a package, a developer running a tree — and a client that probed them in a different order would either shadow a user's pin or ship a stale repository build. Naming the rung makes a wrong-library report diagnosable."
}

ael.Assumption("platform-package-ships-a-matching-library") {
    title = "The published platform package's library matches the package version"
    statement = "The npm release publishes each platform's `librelate_ffi` into a package whose version moves with the client, so the library a published install resolves exports exactly the ABI the client's declarations describe."
    if_broken = "A client and its library version-skew with no local symptom; the ABI version gate catches a major mismatch, but a symbol added within one version would arrive missing and fail only when that call is made."
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("client-javascript")) {
    owns = [impl.glob("clients/javascript/**")]
    code = [
        impl.symbol("findLib")
        impl.symbol("PLATFORMS")
        impl.symbol("Database", file = "clients/javascript/index.js")
        impl.symbol("Connection", file = "clients/javascript/index.js")
        impl.symbol("Database::open")
        impl.symbol("Database::openBytes")
        impl.symbol("Database::cloneFromBytes")
        impl.symbol("Connection::query")
        impl.symbol("Connection::queryAsync")
        impl.symbol("Connection::readOnly")
        impl.symbol("Connection::close")
        impl.symbol("RelateError")
        impl.symbol("decodeClosed")
    ]
}

impl.Bind(ref.component("client-javascript").state("handle-guard")) {
    code = [impl.symbol("Connection::_refuseSync"), impl.symbol("Connection::_refuseWhileAsyncInFlight")]
    verified_by = [
        impl.file("clients/javascript/close_test.js", purpose = "Close is idempotent, every method after it refuses with ClosedError, and a store is reopenable once every handle is closed.")
        impl.file("clients/javascript/async_test.js", purpose = "The sync refusal while an async call is in flight, and the rejection carrying the ABI's classification.")
    ]
}

impl.Bind(ref.component("client-javascript").state("ffi-declarations")) {
    code = [impl.file("clients/javascript/abi.js")]
    verified_by = [impl.file("clients/javascript/test.js", purpose = "The whole package's contract suite, which drives every declared symbol through a real library.")]
}

impl.Bind(ref.component("client-javascript").operation("load-library")) {
    code = [impl.symbol("findLib"), impl.symbol("PLATFORMS"), impl.symbol("lib")]
    verified_by = [impl.file("clients/javascript/test.js", purpose = "The suite loads the library through the real resolution ladder before any other case runs.")]
}

impl.Bind(ref.component("client-javascript").operation("open-store")) {
    code = [impl.symbol("Database::open"), impl.symbol("Database::openBytes"), impl.symbol("Database::cloneFromBytes")]
    verified_by = [
        impl.file("clients/javascript/bundle_bytes_test.js", purpose = "The bundle-bytes grammars: open as a read-only view, clone into a durable store, and no destination left behind by a refusal.")
        impl.file("clients/javascript/test.js", purpose = "Open, read-only and reopen-in-one-process cases.")
    ]
}

impl.Bind(ref.component("client-javascript").operation("query-statement")) {
    code = [impl.symbol("Connection::query"), impl.symbol("Connection::classify"), impl.symbol("Connection::_dispatchSync")]
    verified_by = [
        impl.file("clients/javascript/test.js", purpose = "Both call shapes, typed values, and the statement-failure classification.")
        impl.file("clients/javascript/classify_test.js", purpose = "The classification suite, sync and async.")
    ]
}

impl.Bind(ref.component("client-javascript").operation("query-statement-async")) {
    code = [impl.symbol("Connection::queryAsync"), impl.symbol("Connection::_dispatchAsync"), impl.symbol("Connection::_callAsync")]
    verified_by = [impl.file("clients/javascript/async_test.js", purpose = "The async form: the classification rides the result handle back from the worker thread, and an argument refusal rejects instead of throwing.")]
}

impl.Bind(ref.component("client-javascript").operation("encode-value")) {
    code = [impl.symbol("asInt64"), impl.symbol("isPlainParamsObject")]
    verified_by = [impl.file("clients/javascript/test.js", purpose = "Params of every value class, including a 64-bit integer bound as a BigInt.")]
}

impl.Bind(ref.component("client-javascript").operation("decode-value")) {
    code = [impl.symbol("createValueCodec"), impl.symbol("jsInt")]
    verified_by = [
        impl.file("clients/javascript/test.js", purpose = "The typed value channel in both directions.")
        impl.file("clients/javascript/async_test.js", purpose = "The lossless int64 round trip on the async path.")
    ]
}

impl.Bind(ref.component("client-javascript").operation("decode-error")) {
    code = [impl.symbol("RelateError"), impl.symbol("clientRefusalError"), impl.symbol("errorFromJson")]
    verified_by = [
        impl.file("clients/javascript/classify_test.js", purpose = "The error classification fields and the client-side refusal's no-classification shape.")
        impl.file("clients/javascript/test.js", purpose = "The one error channel across the whole package.")
    ]
}

impl.Bind(ref.component("client-javascript").operation("close-handle")) {
    code = [impl.symbol("Database::close"), impl.symbol("Connection::close")]
    verified_by = [impl.file("clients/javascript/close_test.js", purpose = "The close contract in one file: idempotence, refusal after close, and reopen.")]
}

impl.Bind(ref.component("client-javascript").operation("read-only-scope")) {
    code = [impl.symbol("Connection::readOnly"), impl.symbol("Connection::_setAccessMode")]
    verified_by = [impl.file("clients/javascript/access_mode_test.js", purpose = "A write inside the scope is refused at admission with the engine's access-mode code and nothing is written.")]
}

impl.Bind(ref.component("client-javascript").operation("extract-graph")) {
    code = [impl.symbol("ResultGraph"), impl.symbol("collectGraphEntities")]
    verified_by = [impl.file("clients/javascript/test.js", purpose = "Graph extraction's de-duplication by element id.")]
}

impl.Bind(ref.component("client-javascript-loadtest")) {
    owns = [impl.glob("clients/javascript/loadtest/**"), impl.glob("clients/javascript/bin/**")]
    code = [
        impl.symbol("runFraud")
        impl.symbol("runIdentity")
        impl.symbol("parseArgs")
        impl.symbol("REPORT_SCHEMA_VERSION")
    ]
}

impl.Bind(ref.component("client-javascript-loadtest").operation("run-node-workload")) {
    code = [impl.symbol("runFraud"), impl.symbol("runIdentity"), impl.symbol("writeQuery")]
}

impl.Bind(ref.invariant("loaded-library-is-the-declared-abi")) {
    verified_by = [impl.file("clients/javascript/test.js", purpose = "Every case runs against a library resolved through the ladder, so the gate is exercised before any call.")]
}

impl.Bind(ref.invariant("one-declaration-per-abi-symbol")) {
    verified_by = [impl.file("clients/javascript/abi.js", purpose = "The single declaration table; each entry declares and exports on one line, so a duplicate is a visible second key rather than a second prototype.")]
}

impl.Bind(ref.invariant("value-round-trip-is-lossless")) {
    verified_by = [
        impl.file("clients/javascript/test.js", purpose = "The typed value channel in both directions.")
        impl.file("clients/javascript/async_test.js", purpose = "A 9007199254740993n round trip on the async path.")
    ]
}

impl.Bind(ref.invariant("sync-and-async-share-one-channel")) {
    verified_by = [
        impl.file("clients/javascript/async_test.js", purpose = "The async form's rejection channel and its argument refusals.")
        impl.file("clients/javascript/close_test.js", purpose = "The same refusals in the synchronous form.")
    ]
}

impl.Bind(ref.invariant("report-schema-is-a-contract")) {
    verified_by = [
        impl.symbol("writeReport", file = "clients/go/loadtest/report.go", purpose = "The Go lanes' versioned writer.")
        impl.symbol("printMix", purpose = "The Node lanes' summary, which prints the schema and engine versions with the measurements.")
    ]
}

impl.Bind(ref.invariant("client-reaches-only-the-c-abi")) {
    verified_by = [impl.file("clients/javascript/abi.js", purpose = "The package's whole native surface is this one table of `relate_*` prototypes.")]
}
