# relate-python — the Python wheel.
#
# R2. Two layers in one package: the private `relate._native` extension
# module (pyo3) that owns the engine handle and the value conversion, and the
# public `relate` package that owns the DB-API 2.0 surface and the PEP 249
# exception tree. The thread model is the part a diff can break silently:
# connections are thread-affine while the engine calls release the GIL.

import ael
import ael.impl
import ael.ref

ael.Component("relate-python") {
    parent = ref.component("surfaces")
    runtime = "pyo3_extension_module"
    title = "Python bindings"
    statement = "The Python wheel: `relate._native` (a pyo3 module owning the engine handle, the typed value conversion and the Arrow IPC encoder) under the public `relate` package (DB-API 2.0 Connection and Cursor, the PEP 249 exception tree, the result summary and graph views), plus the library skill the wheel ships under `python/relate/.agents/skills/relate/` — the surface's own agent-facing contract, which an API change updates in the same change."
    rationale = "The engine handle must be in Rust (one in-process `Database`, no server) while the exception tree must be in Python (a client's `except IntegrityError` matches a class object, not a status code). Splitting exactly there is what lets both halves stay thin: the native module never invents a Python class hierarchy, and the package never re-derives an engine fact."
    uses = [
        ael.Use(ref.component("database")) { purpose = "Opens the store from a path, a URI or bundle bytes, runs statements, and reports the classification facts the exception mapping reads." }
        ael.Use(ref.component("relate-core")) { purpose = "The limits, cancellation and namespace values `connect` forwards into the open options." }
        ael.Use(ref.component("relate-model")) { purpose = "The value algebra every conversion into a Python object starts from." }
        ael.Use(ref.component("relate-arrow")) { purpose = "Encodes a result set as an Arrow IPC stream for `execute_arrow`." }
        ael.Use(ref.component("relate-codec-host")) { purpose = "Resolves an installed folder-codec child for a store whose manifest names one." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-executor")) { reason = "The wheel binds the Database facade; a direct executor dependency would export the engine's live-graph layout into a public wheel and make an internal layout change a client-visible one.", per = [ref.constraint("dependency-groups")] }
    ]
    satisfies = [ref.requirement("one-artifact-embedding")]
    preserves = [
        ref.invariant("connection-owns-its-thread")
        ref.invariant("python-engine-calls-release-the-gil")
        ref.invariant("python-values-keep-their-kind")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-python"), "native-handle") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    consistency = "One owning Python thread; the engine connection behind the handle is taken under a lock for each call, and a call from any other thread is refused before the lock is attempted."
    phases = ["open", "closed"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "closed"
            via = [ref.component("relate-python").operation("close-handle")]
            condition = "`close` / `reset` / the context manager's exit ran the final checkpoint, or the last Python reference was released and the drop hook checkpointed"
        }
    ]
    title = "Native database handle"
    statement = "The Python-visible `Database` object: the open engine `Database`, its one connection, the creating thread's id, the closing flag and the statement timeout the handle carries."
    rationale = "The handle is the one object whose lifetime decides when a store is checkpoointed, so its phases and its owner thread are a contract rather than an implementation detail: a checkpoint that a garbage collector races is a store a second process can open while the first still believes it owns the WAL."
    preserves = [ref.invariant("connection-owns-its-thread")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-python"), "connect") {
    title = "Connect"
    statement = "`relate.connect(target, ...)` opens `:memory:` or a store path, applies the namespace, read-only and preview arguments, and returns a Connection bound to the calling thread; a `.rl` bundle's bytes open through the native `open_bytes` classmethod as an ephemeral read-only view, and `clone_from_bytes` is the one way to a writable store from bytes."
    writes = [ref.component("relate-python").state("native-handle")]
    effects = ["io", "blocking"]
    pre = ["No live writer in this process holds the same directory exclusively."]
    post = [
        "The returned Connection records the creating thread; the handle is closed state from then on only through an explicit close or the interpreter's teardown."
        "An unknown keyword argument raises immediately, so a misspelt option never silently leaves the engine default in force."
        "A preview name the registry does not know fails the open loudly, naming the name and the source that supplied it."
        "A failure raises the mapped DB-API exception, not a bare pyo3 exception."
    ]
    errors = {
        OperationalError = "An unopenable or exclusively held store; the caller can retry once the other process exits."
        ProgrammingError = "An unknown keyword argument or an out-of-range option value."
    }
    satisfies = [ref.requirement("one-artifact-embedding")]
}

ael.Operation(ref.component("relate-python"), "execute") {
    title = "Execute"
    statement = "Runs one statement — or one statement per parameter set for `executemany` — on the handle's connection, converts each returned value into its rich Python object, and returns a Cursor carrying the rows, the description, the eleven mutation counters and the ResultSummary."
    reads = [ref.component("relate-python").state("native-handle")]
    writes = [ref.component("relate-python").state("native-handle")]
    effects = ["blocking"]
    pre = ["The calling thread is the handle's owner thread."]
    post = [
        "Every engine call runs with the GIL released, so other Python threads make progress while a statement or a whole-store operation runs."
        "A failure closes the cursor after attaching the engine's classification facts, so a partial result can never be read as a complete one."
        "A statement inside an explicit transaction leaves the transaction open; commit or rollback is the caller's act."
    ]
    errors = {
        Error = "The PEP 249 subclass the native `kind`/`tck_class` maps onto, carrying `neo4j_code`, `gql_status`, `stage` and `retryable` unchanged from the engine's classification."
    }
    preserves = [ref.invariant("connection-owns-its-thread"), ref.invariant("python-engine-calls-release-the-gil"), ref.invariant("python-values-keep-their-kind")]
}

ael.Operation(ref.component("relate-python"), "execute-arrow") {
    title = "Execute into an Arrow IPC stream"
    statement = "Runs one statement and returns the complete Arrow IPC stream bytes for its result set, with the schema inferred from every present value in each column."
    reads = [ref.component("relate-python").state("native-handle")]
    effects = ["blocking"]
    pre = ["The calling thread is the handle's owner thread."]
    post = [
        "The returned bytes are a self-contained IPC stream a page or a dataframe library reads without a Relate schema document."
        "A value a column's Arrow type cannot hold goes through the one absorbing typed-JSON fallback; it is never dropped or narrowed to a lossy type."
    ]
    errors = {
        DataError = "A parameter the Arrow path cannot encode raises before the statement runs."
    }
    preserves = [ref.invariant("python-engine-calls-release-the-gil")]
}

ael.Operation(ref.component("relate-python"), "map-error") {
    title = "Map a native error onto the DB-API tree"
    statement = "Maps a raised `RelateNativeError` onto the PEP 249 exception class for its binding kind and copies every classification attribute over, so a caller catching a DB-API class still has the engine's status code and retryable flag."
    effects = { forbids = ["io", "blocking"] }
    post = [
        "The mapping is a lookup on the vocabulary the native module emits; no layer re-derives a class from an error message."
        "Every mapped exception subclasses `relate.Error`, so one base clause catches everything the driver raises."
    ]
    preserves = [ref.invariant("python-error-tree-is-one-vocabulary")]
}

ael.Operation(ref.component("relate-python"), "close-handle") {
    title = "Close the handle"
    statement = "Checkpoints the store and drops the engine handle: on an explicit `close`/`reset`, on the context manager's exit, and from the last-reference drop hook — whichever happens first, exactly once."
    reads = [ref.component("relate-python").state("native-handle")]
    writes = [ref.component("relate-python").state("native-handle")]
    effects = ["io", "blocking"]
    pre = ["The handle is open and this call is the owner thread's, or it is the finalizer running on the interpreter's teardown path."]
    post = [
        "After a successful close every later statement raises `ProgrammingError`; the close itself is idempotent."
        "A non-owner thread releasing the last reference does not corrupt the handle and does not block on the owner's in-flight statement."
    ]
    errors = {
        OperationalError = "A failed checkpoint is raised to an explicit caller and recorded on the handle; the drop hook cannot raise."
    }
    preserves = [ref.invariant("connection-owns-its-thread")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("connection-owns-its-thread") {
    category = "safety"
    title = "A connection belongs to the thread that opened it"
    statement = "A Connection is usable only on its creating thread — the wheel advertises `threadsafety == 1` — and a call from another thread raises `ProgrammingError` before the engine is touched; releasing the last reference from another thread is safe and never blocks on the owner's in-flight statement."
    rationale = "The engine connection is a single mutable value with no internal locking, so a cross-thread call would either race two statements or deadlock on the handle's lock. A typed refusal keeps the failure in the application instead of inside the engine."
    scope = [ref.component("relate-python")]
}

ael.Invariant("python-engine-calls-release-the-gil") {
    category = "liveness"
    title = "Engine calls release the GIL"
    statement = "Every call that moves a whole store — the query engine, the store open, the checkpoint, and the in-memory graph teardown — runs with the GIL released, so another Python thread makes progress while it runs and no two such calls deadlock."
    rationale = "A daemon thread running a long query must not stop a web server thread from serving; keeping the GIL across an engine call turns one slow statement into a stalled interpreter, and taking two locks in the wrong order turns it into a hang."
    scope = [ref.component("relate-python")]
}

ael.Invariant("python-values-keep-their-kind") {
    category = "safety"
    title = "A value arrives as its own Python type"
    statement = "A node arrives as a Node with its element id and topology, a relationship as a Relationship carrying both endpoint ids, a path as a Path, a point, duration and vector as their own classes, and a temporal as a `datetime` only where that is lossless — never as a dict keyed by a tag a user map could also contain."
    rationale = "A dict boundary makes `len(row) == 1` ambiguous between a one-column row and a one-property node, and a re-typed map loses the distinction the caller needed. Rich classes are also what makes round-tripping a returned value back as a parameter exact."
    scope = [ref.component("relate-python")]
}

ael.Invariant("python-error-tree-is-one-vocabulary") {
    category = "consistency"
    title = "One error vocabulary for the Python tree"
    statement = "The native error attributes are declared once and consumed three ways — the native module attaches them, the `Error` base class derives its defaults from them, and the mapping function copies them onto the mapped DB-API class."
    rationale = "A second spelling of the kind vocabulary is a second mapping to keep in step, and the failure mode is silent: an error class that quietly stops carrying its retryable flag."
    scope = [ref.component("relate-python")]
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("dbapi-in-python-native-in-rust") {
    title = "The DB-API surface is Python; the engine handle is Rust"
    statement = "The public wheel is a Python package over one private `_native` extension module. The module exposes `Database`, the typed value classes and the engine's error facts; the package implements `Connection`, `Cursor`, the PEP 249 class tree and the mapping onto it."
    rationale = "A client writes `except relate.IntegrityError`. That is a class object identity the interpreter owns, so a tree built in Rust would either duplicate the class per call or invent a proxy no `except` clause matches. Conversely the handle cannot be in Python: the product claim is an in-process engine with no sidecar."
    governs = [
        ref.component("relate-python")
        ref.component("relate-python").operation("map-error")
        ref.component("relate-python").state("native-handle")
    ]
    rejected_alternatives = {
        "whole-api-in-rust" = "Building the exception classes from Rust means minting them at import time in a `_native` module, so `relate.Error` and the native base become two classes for one failure and users get whichever their import order produced."
        "whole-api-in-python-over-a-socket" = "A sidecar process per connection breaks the single-artifact embedding claim and doubles the failure modes of every call."
        "magic-key-dicts-for-values" = "Returning nodes as `{'__node__': …}` dicts collides with real user data and forces every caller through a re-parsing step."
        "re-derive-the-class-from-the-message" = "Matching an exception class against error text is the stringly-typed classification the engine's one `ErrorInfo` exists to replace."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-python")) {
    owns = [impl.glob("surfaces/relate-python/**")]
    code = [
        impl.symbol("Database", file = "surfaces/relate-python/src/lib.rs", purpose = "The pyo3 handle: owner-thread check, the lock around the engine connection, and the GIL released around every whole-store call.")
        impl.symbol("Database::execute_arrow", purpose = "The Arrow IPC encoder entry point.")
        impl.symbol("Connection", file = "surfaces/relate-python/python/relate/connection.py", purpose = "The DB-API connection the wheel documents: thread affinity, autocommit, and the transaction guard.")
        impl.symbol("NATIVE_ERROR_ATTRS", file = "surfaces/relate-python/python/relate/exceptions.py", purpose = "The one error-fact vocabulary the `Error` defaults and the mapping function both derive from.")
        impl.symbol("Cursor", file = "surfaces/relate-python/python/relate/cursor.py", purpose = "The DB-API cursor: rows, description, rowcount and the eleven mutation counters.")
        impl.file("surfaces/relate-python/python/relate/.agents/skills/relate/SKILL.md", purpose = "The library skill the wheel ships; a Python API change updates it in the same change, so an agent reading only the skill cannot describe an API this module no longer has.")
    ]
}

impl.Bind(ref.component("relate-python").operation("connect")) {
    code = [
        impl.symbol("connect", file = "surfaces/relate-python/python/relate/__init__.py")
        impl.symbol("Database::new", file = "surfaces/relate-python/src/lib.rs")
    ]
}

impl.Bind(ref.component("relate-python").operation("execute")) {
    code = [impl.symbol("Database::execute", file = "surfaces/relate-python/src/lib.rs")]
}

impl.Bind(ref.component("relate-python").operation("map-error")) {
    code = [
        impl.symbol("_map_native_error")
        impl.symbol("exception_for", file = "surfaces/relate-python/python/relate/exceptions.py")
    ]
}

impl.Bind(ref.component("relate-python").operation("close-handle")) {
    code = [
        impl.symbol("Database::close", purpose = "The explicit close and its checkpoint.")
        impl.symbol("Database::drop", purpose = "The last-reference hook that checkpoints when no explicit close ran.")
    ]
}

impl.Bind(ref.invariant("connection-owns-its-thread")) {
    verified_by = [
        impl.symbol("test_connection_used_on_other_thread_raises_programming_error")
        impl.symbol("test_connection_dropped_on_other_thread_is_safe")
        impl.symbol("test_non_owner_close_during_owner_query_preserves_connection")
        impl.symbol("test_concurrent_foreign_call_during_query_raises_programming_error")
    ]
}

impl.Bind(ref.invariant("python-engine-calls-release-the-gil")) {
    verified_by = [
        impl.symbol("test_background_query_does_not_block_main_thread")
        impl.symbol("test_open_and_close_let_other_threads_run")
        impl.symbol("test_concurrent_connections_complete")
    ]
}

impl.Bind(ref.invariant("python-values-keep-their-kind")) {
    verified_by = [
        impl.symbol("test_node_exposes_id", file = "surfaces/relate-python/python/tests/test_graph_objects.py")
        impl.symbol("test_datetime_microseconds_preserved")
        impl.symbol("test_execute_arrow_pyarrow_roundtrip")
    ]
}

impl.Bind(ref.invariant("python-error-tree-is-one-vocabulary")) {
    verified_by = [
        impl.symbol("test_error_fact_vocabulary_is_one_source")
        impl.symbol("test_mapped_exception_carries_the_same_facts")
        impl.symbol("test_isinstance_hierarchy")
    ]
}
