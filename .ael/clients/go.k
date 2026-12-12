# client-go — the Go binding.
#
# R2: the client owns a state it must get right across a call sequence —
# the native handle and its open/closed guard — and it decodes a live
# pointer tree the engine owns. A wrong edit here is a use-after-free or a
# silently re-typed value, not a wrong string.

import ael
import ael.impl
import ael.ref

ael.Component("client-go") {
    parent = ref.component("clients")
    runtime = "in_process_ffi"
    title = "Go client"
    statement = "The `relate` Go module: a cgo binding over the typed C ABI with an open/closed handle guard, a typed value walker, a reflection params binder, a typed error decode, closed result-metadata vocabularies, bundle-bytes open/clone, notification and stats decoding, and a scoped read-only mode."
    rationale = "Go reaches C through cgo, so the ABI is the only boundary: every value the engine produces is walked as a typed handle and every failure arrives as the ABI's one error shape. The module vendors its own copy of the C header because a module zip holds only its own directory — which is why the copy is checked byte-for-byte rather than trusted."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
    forbids = [
        ael.Forbid(ref.component("database")) { reason = "The client has no Rust dependency at all; it sees the engine only through the C ABI's handles, so a path to the crate would be a second, differently-versioned boundary beside the ABI.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("testing")) { reason = "A testing crate reachable from the client would make the shipped module depend on harness code; the client's own tests run against a built librelate_ffi instead.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [
        ref.invariant("client-reaches-only-the-c-abi")
        ref.invariant("handle-call-outlives-its-guard")
        ref.invariant("vendored-header-is-byte-equal")
        ref.invariant("closed-vocabulary-is-refused-not-passed-through")
        ref.invariant("error-classification-comes-from-the-abi")
        ref.invariant("untrusted-wire-text-is-escaped-before-it-is-echoed")
    ]
}

ael.State(ref.component("client-go"), "handle-lifecycle") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "rwlock"
    consistency = "A call holds the guard's mutex for its whole C call; Close takes the write side, so a handle is never freed under a call in flight."
    title = "Handle lifecycle guard"
    statement = "The one open/closed guard both handle kinds embed: the closed flag, a read-write mutex, and the acquire/release pair the handle kind chose once, so a Database admits overlapping calls and a Connection serialises them."
    rationale = "The C ABI hands out raw pointers and the Go garbage collector copies structs freely, so the lifetime cannot be a finalizer's. A guard the call itself holds is what makes Close-during-a-call safe, and a per-kind call mode with no usable zero value is what stops a new handle kind silently inheriting another's concurrency contract."
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-go"), "open-store") {
    interface = ref.interface("c-abi")
    title = "Open a store"
    statement = "Open a database from a URI, read-only, from bundle bytes, or clone bundle bytes into a durable destination — minting the guard and closing the handle on every failure path."
    writes = [ref.component("client-go").state("handle-lifecycle")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "The URI or destination string carries no interior NUL: the ABI takes these NUL-terminated, so a NUL is refused before the call rather than silently truncating the path.",
        "Bundle bytes arrive with an explicit length, so their NULs are data and are never run through the C-string policy."
    ]
    post = [
        "A failed open returns the ABI's typed error and leaves no handle behind.",
        "A clone that fails leaves no destination: the refusal is checked before the returned handle is constructed as writable.",
        "Opening read-only takes the ABI's read-only entry point, not a flag on the writable one, so the store's lock mode is the engine's decision."
    ]
    errors = {
        Error = "The ABI's own classification — code, GQLSTATUS, stage, retryable and kind — carried as `*Error` so a caller branches on the typed fields rather than on message text."
    }
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-go"), "connect-session") {
    interface = ref.interface("c-abi")
    title = "Connect a session"
    statement = "Connect a connection on a database — the `namespace`-taking entry point with an empty name being the one connect — and close it on every failure path."
    reads = [ref.component("client-go").state("handle-lifecycle")]
    effects = ["allocates", "blocking"]
    post = ["The connection's calls are serialised by its guard, because the C contract allows one call at a time per connection; the Database keeps admitting overlapping calls."]
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-go"), "query-statement") {
    interface = ref.interface("c-abi")
    title = "Run a statement"
    statement = "Bind a Go parameter map into the ABI's typed params builder, run one statement through the params entry point, and destroy the builder and the result on every path."
    reads = [
        ref.component("client-go").state("handle-lifecycle")
        ref.component("client-go").state("params-builder")
    ]
    calls = [ref.component("client-go").operation("bind-params")]
    effects = ["allocates", "blocking"]
    pre = [
        "Statement text carries no interior NUL: it crosses the ABI NUL-terminated and would be truncated.",
        "No parameter value nests deeper than the binder's depth bound; the descent is bounded before the call, not after a stack overflow."
    ]
    post = [
        "The params builder and the result are destroyed on every return path, including a refused call, so neither leaks a native allocation per statement.",
        "A statement failure is the ABI's typed error, never a client-side string."
    ]
    errors = {
        Error = "The ABI's classification for the statement's own failure."
        BindRefusal = "A parameter the binder cannot represent — a cyclic value, a nesting past the depth bound, an unsigned integer above `MaxInt64`, an entity type — is refused before the call with a typed error naming the parameter."
    }
    preserves = [ref.invariant("error-classification-comes-from-the-abi")]
}

ael.State(ref.component("client-go"), "params-builder") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One builder root per call, owned by the call, destroyed with it."
    title = "Params builder"
    statement = "The ABI's typed params builder as this client drives it: a root handle plus the child builders a container value mints, descended by reflection and freed after the call."
    rationale = "The ABI's params channel is a builder, not a JSON document, precisely so a value keeps its kind. Driving it by reflection with a depth bound is what lets a Go struct bind as a map without a cycle turning into a stack overflow, and without the client inventing a serialization of its own."
    preserves = [ref.invariant("client-reaches-only-the-c-abi")]
}

ael.Operation(ref.component("client-go"), "walk-value") {
    interface = ref.interface("c-abi")
    title = "Walk a result cell"
    statement = "Decode one cell's value handle into a Go value by its reported kind, recursing for containers and refusing a kind this client does not know."
    effects = ["allocates"]
    pre = ["Every handle the walk mints is owned by the result, so the whole result is decoded before it is destroyed."]
    post = [
        "The kind comes from the walker at every depth, so a nested path is a path, a user map carrying an entity-like key is a map, and a nested temporal keeps its components.",
        "No pointer the walker hands back is consumed unchecked: a NULL is refused with the cell it belongs to.",
        "A kind outside the walker's exhaustive set is a defined refusal naming it, never a zero value."
    ]
    errors = {
        AbiViolation = "A missing handle or a NULL pointer where the ABI promises one; refused with the cell coordinates, because the alternative is a panic in a binding."
        UnknownKind = "The walker reported a kind this client's build does not know; refused naming it rather than decoded as null."
    }
    preserves = [ref.invariant("client-reaches-only-the-c-abi")]
}

ael.Operation(ref.component("client-go"), "bind-params") {
    interface = ref.interface("c-abi")
    title = "Bind Go values as parameters"
    statement = "Map a Go value to the params builder's typed putters — nil and nil pointers, interfaces, slices and maps to null; the numeric kinds to INT or FLOAT; strings to STRING; slices and arrays to LIST; string-keyed maps and structs to MAP; this client's own scalar types to their engine kinds — refusing what it cannot carry."
    writes = [ref.component("client-go").state("params-builder")]
    effects = ["allocates"]
    pre = ["The reflection descent is bounded before it starts: a value nesting past the bound is refused, so a cyclic value cannot recurse to a stack overflow."]
    post = [
        "An unsigned integer above `MaxInt64` is refused rather than wrapped.",
        "An entity type (`Node`, `Relationship`, `Path`) is refused: a caller passing one must pass its properties explicitly, so a node is never silently re-created as a map.",
        "A `[]byte` binds as a list of INT, the engine's own reading, so the client invents no byte-string kind.",
        "A struct binds as a MAP keyed by its exported fields' `json` names, honouring `json:\"-\"` and `omitempty`, so one tag set drives both the binder and a caller's own marshalling."
    ]
    errors = {
        BindRefusal = "A value the builder cannot carry; refused naming the parameter, before any part of the builder is committed to a call."
    }
    preserves = [ref.invariant("client-reaches-only-the-c-abi")]
}

ael.Operation(ref.component("client-go"), "decode-error") {
    interface = ref.interface("c-abi")
    title = "Decode a failed call's error"
    statement = "Parse the error document the ABI returned with a failed call into the typed `*Error`, deriving the required wire keys from the struct's own tags and refusing a shape the ABI does not allow."
    effects = ["allocates"]
    post = [
        "The key set is derived from the type's tags rather than hand-listed, so a new wire field is one struct field and not a second spelling of the key set.",
        "`stage` decodes through a closed vocabulary: a value outside compile/runtime/internal is refused, not carried through as a free string.",
        "A closed-vocabulary value echoed into the refusal is escaped and bounded, so a hostile or buggy native library cannot inject log lines through an error message.",
        "A call that never reached the engine (a closed handle) is a plain sentinel, not an `*Error`: it has no classification to report."
    ]
    errors = {
        MalformedError = "The error document did not carry the ABI's keys, or a vocabulary value was outside its set; refused naming the key, because a partially-decoded classification is a wrong retry decision."
    }
    preserves = [ref.invariant("error-classification-comes-from-the-abi"), ref.invariant("untrusted-wire-text-is-escaped-before-it-is-echoed")]
}

ael.Operation(ref.component("client-go"), "close-handle") {
    interface = ref.interface("c-abi")
    title = "Close a handle"
    statement = "Take the guard's write side, mark the handle closed, release the native handle once, and make every later call and every later Close a no-op returning `ErrClosed`."
    writes = [ref.component("client-go").state("handle-lifecycle")]
    effects = ["blocking"]
    post = [
        "Close is idempotent and waits for in-flight calls to drain, so a handle is never released under a call.",
        "Every method after Close returns `ErrClosed` without touching the native pointer.",
        "Close is the one way a file store becomes reopenable in this process, so a test that reads back what it wrote closes every handle first."
    ]
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

ael.Operation(ref.component("client-go"), "read-only-scope") {
    interface = ref.interface("c-abi")
    title = "Run a scope read-only"
    statement = "Arm the connection's read access mode for the duration of a function, remembering the mode it found and restoring it, with overlapping and nested scopes sharing one arm."
    reads = [ref.component("client-go").state("handle-lifecycle")]
    effects = ["blocking"]
    post = [
        "The mode is connection-wide state, so a scope that finishes while another still runs never lifts the other's refusal.",
        "The raw setter and getter stay unexported: application code holds only the scoped form, which restores what it read rather than assuming the writable mode."
    ]
    errors = {
        Error = "Arming or restoring the mode failed at the ABI; surfaced rather than swallowed, because a restore that failed leaves the connection refusing writes."
    }
    preserves = [ref.invariant("handle-call-outlives-its-guard")]
}

impl.Bind(ref.component("client-go")) {
    owns = [impl.glob("clients/go/**")]
    code = [
        impl.symbol("Database")
        impl.symbol("Connection")
        impl.symbol("Error")
        impl.symbol("ErrClosed")
        impl.symbol("Stage")
        impl.symbol("QueryType")
        impl.symbol("Node")
        impl.symbol("Path")
        impl.symbol("bindParams")
        impl.symbol("maxBindDepth")
        impl.symbol("quotedWire")
        impl.symbol("wireValueMax")
        impl.symbol("decodeClosed")
    ]
}

impl.Bind(ref.component("client-go").state("handle-lifecycle")) {
    code = [
        impl.symbol("lifecycle")
        impl.symbol("lifecycle::use", file = "clients/go/relate.go")
        impl.symbol("lifecycle::shut", file = "clients/go/relate.go")
        impl.symbol("callMode")
    ]
    verified_by = [
        impl.symbol("TestCloseIsIdempotent")
        impl.symbol("TestCloseRacesInFlightCalls")
        impl.symbol("TestDatabaseMethodsAfterCloseReturnErrClosed")
        impl.symbol("TestConnectionMethodsAfterCloseReturnErrClosed")
    ]
}

impl.Bind(ref.component("client-go").state("params-builder")) {
    code = [impl.symbol("bindParams"), impl.symbol("maxBindDepth")]
    verified_by = [
        impl.symbol("requireParamRefusal")
        impl.symbol("TestStatementRefusals")
    ]
}

impl.Bind(ref.component("client-go").operation("open-store")) {
    code = [impl.symbol("newDatabase"), impl.symbol("OpenBytes"), impl.symbol("CloneFromBytes")]
    verified_by = [
        impl.symbol("TestOpenBytesQueriesAndRefusesWrites")
        impl.symbol("TestOpenBytesRefusesMalformedSources")
        impl.symbol("TestCloneFromBytesCreatesWritableStores")
        impl.symbol("TestCloneFromBytesRefusalsLeaveNoDestination")
    ]
}

impl.Bind(ref.component("client-go").operation("connect-session")) {
    code = [impl.symbol("Database::connect", file = "clients/go/relate.go")]
}

impl.Bind(ref.component("client-go").operation("query-statement")) {
    code = [impl.symbol("Connection::Query", file = "clients/go/relate.go")]
    verified_by = [
        impl.symbol("TestStatementErrorIsTyped")
        impl.symbol("TestCallErrorIsTyped")
        impl.symbol("TestBookmarks")
        impl.symbol("TestStatementRefusals")
    ]
}

impl.Bind(ref.component("client-go").operation("walk-value")) {
    code = [impl.symbol("decodeValue"), impl.symbol("decodeCell")]
    verified_by = [
        impl.symbol("TestWalkerScalarsAndContainers")
        impl.symbol("TestWalkerEntitiesAndPaths")
        impl.symbol("TestWalkerNumericEntityIDs")
        impl.symbol("TestWalkerTypedKinds")
        impl.symbol("TestWalkerVector")
    ]
}

impl.Bind(ref.component("client-go").operation("bind-params")) {
    code = [impl.symbol("bindParams"), impl.symbol("maxBindDepth")]
    verified_by = [impl.symbol("TestStatementRefusals")]
}

impl.Bind(ref.component("client-go").operation("decode-error")) {
    code = [impl.symbol("decodeError"), impl.symbol("errorKeys"), impl.symbol("Error")]
    verified_by = [
        impl.symbol("TestErrorShapeIsTotal")
        impl.symbol("TestErrorShapePosition")
        impl.symbol("TestErrorKeysDerivedFromTags")
        impl.symbol("TestLocatedErrorPositionFromTheEngine")
        impl.symbol("TestCommitFailureCarriesConflictClassification")
    ]
}

impl.Bind(ref.component("client-go").operation("close-handle")) {
    code = [impl.symbol("lifecycle::shut", file = "clients/go/relate.go")]
    verified_by = [
        impl.symbol("TestCloseIsIdempotent")
        impl.symbol("TestCloseRacesInFlightCalls")
    ]
}

impl.Bind(ref.component("client-go").operation("read-only-scope")) {
    code = [impl.symbol("Connection::ReadOnly", file = "clients/go/access_mode.go"), impl.symbol("readScope")]
}

impl.Bind(ref.invariant("vendored-header-is-byte-equal")) {
    verified_by = [impl.symbol("TestVendoredHeaderMatchesFFI")]
}

# ---------------------------------------------------------------------------
# The two rules the Go client alone carries.
# ---------------------------------------------------------------------------

ael.Invariant("vendored-header-is-byte-equal") {
    category = "safety"
    title = "The module's header copy is the ABI's header, byte for byte"
    statement = "`clients/go/include/relate.h` is a byte-equal copy of `surfaces/relate-ffi/include/relate.h`: the cgo declarations are the header's, and the copy is checked rather than regenerated, so a symbol, an enum value or a struct layout the ABI changes cannot leave the client's declarations behind."
    rationale = "The Go module ships its own copy because a module zip holds only its own directory — the canonical header is outside it. A copy nobody compares is a second declaration of the ABI's memory layout, and cgo will happily compile a call to a function whose signature the library changed."
    scope = [ref.component("client-go")]
}

ael.Invariant("report-schema-is-a-contract") {
    category = "safety"
    title = "A load report names the schema it was written under"
    statement = "Every load report carries its schema version, the engine version and the dataset description before any measurement; a reader refuses a report whose version it does not know rather than reading a field as a different measurement, and a percentile over an empty sample is absent rather than zero."
    rationale = "These reports decide a merge against a frozen baseline. A field whose meaning changed without the version changing makes the comparison read a regression as an improvement, and a zero for an unmeasured phase makes a run that measured nothing look fast — both are failures no later inspection can recover from."
    scope = [ref.component("client-go-loadtest"), ref.component("client-javascript-loadtest")]
}

# ---------------------------------------------------------------------------
# client-go-loadtest — the Go load lanes.
# ---------------------------------------------------------------------------

ael.Component("client-go-loadtest") {
    parent = ref.component("client-go")
    runtime = "subprocess_cli"
    title = "Go load lanes"
    statement = "The Go module's load-test packages and binaries: the fraud, identity and mixed workloads' graph generators and Cypher operations, the latency and throughput report writer, and the two `cmd/` entry points that drive them against a store."
    rationale = "A load lane is a workload, not a client API. Keeping it a child means the client's owned surface is the binding alone, so a change to a benchmark query cannot read as a change to the driver — and the report schema it writes is its own contract with the baseline comparison."
    uses = [
        ael.Use(ref.component("client-go")) { purpose = "The one exported client the workloads drive; a load lane that reached the ABI directly would measure a different binding than users have." }
    ]
    preserves = [ref.invariant("client-reaches-only-the-c-abi"), ref.invariant("report-schema-is-a-contract")]
}

ael.State(ref.component("client-go-loadtest"), "load-report") {
    form = "model"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One report per run, versioned by a schema number; a comparison reads the number before it reads a number from the report."
    title = "Load report"
    statement = "One run's measurements — per-operation records with their phase, percentiles, throughput, memory points and graph-memory deltas — serialized under a fixed schema version beside the engine version and dataset description."
    rationale = "The baseline comparison decides a merge. If a report could change shape without changing its schema number, a comparison would read a field as a different measurement and pass a run that regressed; the version is what makes the contract checkable."
    preserves = [ref.invariant("report-schema-is-a-contract")]
}

ael.Operation(ref.component("client-go-loadtest"), "run-workload") {
    title = "Run a load workload"
    statement = "Generate or adopt a graph, run the workload's read and write operations in an unmeasured warmup phase and a measured phase, and record each operation's latency under its phase and kind."
    writes = [ref.component("client-go-loadtest").state("load-report")]
    effects = ["io", "blocking", "allocates"]
    pre = ["A write workload retries a conflict a bounded number of times; an operation past that bound is recorded as an error and fails the run rather than being dropped from the sample."]
    post = [
        "Warmup operations are never counted in the measured phase's percentiles — the phase is what separates a cold-start cost from the workload's own.",
        "A retried operation is one record, not two, so the throughput number is the workload's and not the retry loop's.",
        "An operation that failed is recorded and surfaces, because a benchmark that drops its failures reports a latency for work that did not happen."
    ]
    errors = {
        Error = "A statement failure inside the loop; recorded on the operation and returned so the run exits non-zero."
    }
    preserves = [ref.invariant("report-schema-is-a-contract")]
}

ael.Operation(ref.component("client-go-loadtest"), "write-report") {
    title = "Write the run's report"
    statement = "Summarise the recorded operations into percentiles and throughput, add the memory points and graph-memory deltas, and write the versioned report the comparison reads."
    reads = [ref.component("client-go-loadtest").state("load-report")]
    effects = ["io", "blocking"]
    post = [
        "The schema version, the engine version and the dataset description are written before any measurement, so a comparison can refuse a report it does not understand instead of misreading one.",
        "A percentile over an empty or unmeasured sample is absent rather than zero, so an unmeasured run cannot look like a fast one."
    ]
    preserves = [ref.invariant("report-schema-is-a-contract")]
}

impl.Bind(ref.component("client-go-loadtest")) {
    owns = [impl.glob("clients/go/loadtest/**"), impl.glob("clients/go/cmd/**")]
    code = [
        impl.symbol("Report")
        impl.symbol("reportSchemaVersion")
        impl.symbol("writeReport", file = "clients/go/loadtest/report.go")
        impl.symbol("runMixedLoadtest")
        impl.symbol("main", file = "clients/go/cmd/fraud-loadtest/main.go")
    ]
}

impl.Bind(ref.component("client-go-loadtest").state("load-report")) {
    code = [impl.symbol("Report"), impl.symbol("OpRecord"), impl.symbol("reportSchemaVersion")]
}

impl.Bind(ref.component("client-go-loadtest").operation("run-workload")) {
    code = [impl.symbol("runMixedLoadtest"), impl.symbol("runWorkers")]
}

impl.Bind(ref.component("client-go-loadtest").operation("write-report")) {
    code = [impl.symbol("writeReport", file = "clients/go/loadtest/report.go"), impl.symbol("percentiles"), impl.symbol("summarize")]
}
