# Shared server runtime — relate-serve.
#
# Protocol-free by construction: it owns the accept policy, the one
# shutdown-signal wait, the flag → environment → default ladder and the
# browser-Origin classification that every network surface runs, so those
# facts cannot drift between Bolt, HTTP and MCP.

import ael
import ael.impl
import ael.ref

ael.Component("relate-serve") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Shared network runtime"
    statement = "The one accept loop every network surface runs — thread-per-connection under a process-wide connection cap, accept-then-close over the cap, accept errors logged and retried — plus the one shutdown-signal policy, the flag/environment/default resolvers with their admission bounds, the browser-Origin classification, and the served process's allocator policy."
    rationale = "These are policy facts, not wire facts. Stating them once is what stops Bolt, the HTTP Query API and MCP from disagreeing about how many connections exist, when a header deadline starts, or which origin a browser may carry — and the crate takes no workspace dependency at all, so no surface can reach another through it."
    forbids = [
        ael.Forbid(ref.component("database")) { reason = "A protocol-free runtime that linked the engine would become an engine build dependency of every surface's server; the caller opens the store and hands the listener's handler in.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-bolt")) { reason = "The runtime must not know a wire: a Bolt type here would be the first of the per-surface branches the shared loop exists to remove.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-http")) { reason = "Same direction as Bolt: an HTTP reply type in the accept loop would make the loop's generic per-surface and put the admission policy back in each surface.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-mcp")) { reason = "The MCP transport consumes this crate, never the reverse; a tool type here would invert the dependency and drag the engine into a protocol-free loop.", per = [ref.constraint("dependency-groups")] }
    ]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-serve"), "connection-cap") {
    form = "pool"
    persistence = "memory"
    access = "shared_write"
    concurrency = "atomic"
    consistency = "strict count: a permit is held for exactly one connection's lifetime, released on drop whatever ended the connection"
    phases = ["available", "exhausted", "unlimited"]
    transitions = [
        ael.Transition {
            from = "available"
            to = "exhausted"
            via = [ref.component("relate-serve").operation("serve-accept-loop")]
            condition = "the last free permit is taken and another connection arrives"
        }
        ael.Transition {
            from = "exhausted"
            to = "available"
            via = [ref.component("relate-serve").operation("serve-accept-loop")]
            condition = "a served connection drops its permit"
        }
        ael.Transition {
            from = "available"
            to = "unlimited"
            via = [ref.component("relate-serve").operation("resolve-knob")]
            condition = "the resolved cap is the explicit unlimited spelling (0)"
        }
    ]
    title = "Connection cap"
    statement = "The process-wide permit pool every surface admits connections against: one permit per live connection, taken before the connection thread is spawned and released when it ends."
    preserves = [ref.invariant("serve-cap-is-hard-admission")]
}

ael.State(ref.component("relate-serve"), "shutdown-watcher") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    phases = ["unarmed", "armed", "fired"]
    transitions = [
        ael.Transition {
            from = "unarmed"
            to = "armed"
            via = [ref.component("relate-serve").operation("arm-shutdown-signals")]
            condition = "the platform signal source installs for SIGINT and SIGTERM (Ctrl-C where the platform delivers only that)"
        }
        ael.Transition {
            from = "armed"
            to = "fired"
            via = [ref.component("relate-serve").operation("await-shutdown")]
            condition = "a captured signal is consumed by the waiting main thread"
        }
    ]
    title = "Shutdown watcher"
    statement = "The armed signal source whose captured signal the process's main thread consumes exactly once: arming and waiting are separate steps, so a signal landing between bind and dispatch is captured rather than handled by the default disposition."
    rationale = "Teardown — a final checkpoint, child reaping — must run on the main thread, never inside a signal context; a watcher that arms only at the wait loses exactly the signals that arrive during startup."
    preserves = [ref.invariant("serve-shutdown-is-off-the-signal-context")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-serve"), "max-connections") {
    set_at = "boot"
    default = "128"
    title = "Connection cap"
    statement = "The process-wide cap on live connections shared by every listener in the process; one value, so a Bolt, HTTP and MCP listener on one process bound admission together rather than each with its own count. `0` is the explicit unlimited spelling and is reported by the startup warning when the bind is not loopback."
}

ael.Config(ref.component("relate-serve"), "header-deadline") {
    set_at = "boot"
    default = "10"
    title = "Header deadline"
    statement = "Seconds from the start of a connection handler to a complete request header block, re-armed as the remaining budget before every header read; `0` disables it. A value above the library's admission ceiling is refused where it is resolved, so an accepted value is always renderable and enforceable."
}

ael.Config(ref.component("relate-serve"), "body-deadline") {
    set_at = "boot"
    default = "60"
    title = "Body deadline"
    statement = "Seconds from the start of the body read to a complete request body, re-armed per read like the header deadline; `0` disables it."
}

ael.Config(ref.component("relate-serve"), "statement-timeout") {
    set_at = "boot"
    default = "30"
    title = "Statement budget"
    statement = "The default budget of a statement a wire client sends without one, and the optional ceiling over the request's own: resolved once through the shared ladder into the engine's timeout policy, then handed to every served surface. `0` disables the default; a request above the ceiling is refused rather than silently shortened."
}

ael.Config(ref.component("relate-serve"), "statement-timeout-ceiling") {
    set_at = "boot"
    title = "Statement budget ceiling"
    statement = "The most a request's own timeout may ask for, and the substitute budget when a request asks for no timeout at all; unset means no ceiling. Because Bolt, the Query API and MCP each carry a request-level timeout, the ceiling is resolved here once so the three surfaces cannot answer the same request differently."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-serve"), "serve-accept-loop") {
    title = "Run the accept loop"
    statement = "Accepts connections from a listener the caller bound, admits each under the connection cap, and hands it to the surface's handler on its own explicitly sized thread; an over-cap connection is accepted and immediately closed, and an accept error is logged and retried after a backoff instead of ending the loop."
    writes = [ref.component("relate-serve").state("connection-cap")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The caller owns the listener's lifetime and binds it before calling; the loop has no shutdown condition of its own."]
    post = [
        "The permit taken at admission is released when the connection ends, on every path — handler error, panic and early close included."
        "An over-cap connection is closed rather than queued, so the cap bounds file descriptors and threads, not just concurrent handlers."
        "The loop never returns: process shutdown ends it, which is why the signal wait belongs to the caller."
    ]
    errors = {
        AcceptError = "Logged and retried after the backoff; a listener whose descriptor is gone keeps being retried rather than terminating the process, so the failure surfaces in logs, not as a crash."
    }
    preserves = [ref.invariant("serve-cap-is-hard-admission")]
}

ael.Operation(ref.component("relate-serve"), "resolve-knob") {
    title = "Resolve a serve knob"
    statement = "Resolves one knob through the shared flag → environment → default ladder and validates it against its own bound, so every surface and the container entrypoint read the same precedence and the same ceiling."
    reads = [ref.component("relate-serve").state("connection-cap")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "A blank environment value counts as omitted and yields the default — never an unlimited or disabled state."
        "A malformed value is a loud error naming the knob and the variable; there is no silent fallback."
        "A deadline above the library's admission ceiling is refused here, so an accepted value stays renderable and enforceable for the server's lifetime."
    ]
    errors = {
        MalformedValue = "Returned with the knob and the environment variable named; the caller renders it and exits rather than starting with a guessed value."
        OutOfRange = "Returned when a deadline exceeds the admission ceiling; the message names the ceiling."
    }
    preserves = [ref.invariant("serve-knob-ladder-has-no-silent-fallback"), ref.invariant("serve-admission-defaults-are-bounded")]
}

ael.Operation(ref.component("relate-serve"), "classify-origin") {
    title = "Classify a browser Origin"
    statement = "Parses a browser Origin header into its shape (scheme, host, port), classifies the loopback set and the hosted Neo4j web applications, and matches the wildcard or exact allowlist a surface was configured with."
    effects = { forbids = ["io", "blocking", "allocates"] }
    post = [
        "One parse feeds every projection, so the loopback decision, the canonical serialization and the allowlist match cannot disagree."
        "The loopback set and the hosted-app set are the crate's single declarations; a surface extends neither locally."
    ]
    errors = {
        OutsideTheShape = "A value that is not an Origin — userinfo, a query, a fragment, a non-numeric port, a non-ASCII host — is unparseable, and a surface treating it as untrusted fails closed."
    }
}

ael.Operation(ref.component("relate-serve"), "arm-shutdown-signals") {
    title = "Arm the shutdown watcher"
    statement = "Installs the platform signal source (SIGINT and SIGTERM on unix; the console's Ctrl-C elsewhere) before anything binds, so a signal arriving during startup is captured rather than delivered to the default disposition."
    writes = [ref.component("relate-serve").state("shutdown-watcher")]
    effects = { forbids = ["blocking"] }
    pre = ["Called before the first listener binds."]
    post = ["A signal that lands after arming and before the wait is retained and delivered at the wait."]
    errors = {
        InstallFailed = "Returned when the platform refuses the handler; the caller reports it rather than starting a server it cannot stop."
    }
    preserves = [ref.invariant("serve-shutdown-is-off-the-signal-context")]
}

ael.Operation(ref.component("relate-serve"), "await-shutdown") {
    title = "Wait for shutdown"
    statement = "Blocks the process's main thread until the armed watcher reports a captured signal, and returns so teardown — a final checkpoint, child reaping — runs outside the signal context."
    reads = [ref.component("relate-serve").state("shutdown-watcher")]
    effects = ["blocking"]
    pre = ["The watcher is armed; the surfaces' work is already dispatched."]
    post = ["The signal is consumed exactly once; the caller performs teardown on the returned path."]
    preserves = [ref.invariant("serve-shutdown-is-off-the-signal-context")]
}

ael.Operation(ref.component("relate-serve"), "pin-allocator") {
    title = "Pin the allocator policy"
    statement = "Pins glibc's mmap threshold so the large transient buffers a query builds are returned to the operating system on free instead of staying resident on the heap; a non-blank operator setting of the same knob stands, and a platform without the knob does nothing."
    effects = { forbids = ["blocking", "io"] }
    pre = ["Called once, before the store opens."]
    post = [
        "An operator-supplied threshold that glibc cannot parse is reported as a typed refusal rather than silently overriding the operator."
    ]
    errors = {
        UnparseableEnv = "The operator's own value is not an integer, so glibc applied neither it nor the pin; reported so resident memory growth is not mistaken for a leak."
        Refused = "glibc rejected the pin; the caller reports it and the process keeps the default policy."
    }
}

# ---------------------------------------------------------------------------
# Flow
# ---------------------------------------------------------------------------

ael.Flow("serve-startup") {
    mode = "pipeline"
    title = "Serve startup and shutdown"
    statement = "The one start-up order a served process runs: resolve the knobs and their bounds, pin the allocator, arm the shutdown watcher, let the caller bind, dispatch the accept loop, then block for shutdown and tear down."
    steps = [
        ref.component("relate-serve").operation("resolve-knob")
        ref.component("relate-serve").operation("pin-allocator")
        ael.Step(ref.component("relate-serve").operation("arm-shutdown-signals")) { action = "armed before any port is bound, so a startup signal is captured" }
        "The caller opens the store and binds its listener (one listener per surface, sharing the one cap)."
        ref.component("relate-serve").operation("serve-accept-loop")
        ael.Step(ref.component("relate-serve").operation("await-shutdown")) { action = "the main thread blocks here; the surfaces' work is already dispatched" }
        "Teardown on the main thread: the final checkpoint and the extension children's reap."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("serve-shutdown-is-off-the-signal-context"), ref.invariant("serve-cap-is-hard-admission")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("serve-cap-is-hard-admission") {
    category = "safety"
    title = "The connection cap is a hard admission bound"
    statement = "A connection beyond the resolved cap is accepted and immediately closed, never queued and never admitted; an unlimited cap is the explicit `0` spelling only; and a permit is released on every path a connection can end by."
    rationale = "The cap exists to bound unauthenticated admission — one thread and one file descriptor per connection before any credential is checked. A cap that queues, or that leaks a permit on a handler panic, bounds nothing."
    scope = [ref.component("relate-serve")]
}

ael.Invariant("serve-knob-ladder-has-no-silent-fallback") {
    category = "consistency"
    title = "One knob ladder, no silent fallback"
    statement = "Every serve knob resolves flag first, then its environment variable, then a stated default; a blank environment value counts as omitted, and a malformed value is a loud error naming the knob — never a quietly-defaulted server."
    rationale = "An operator who set a value and got a different one has no way to discover it; the ladder is the one place precedence is decided, and a surface reading its knob by hand is how the three listeners drifted."
    scope = [ref.component("relate-serve")]
}

ael.Invariant("serve-admission-defaults-are-bounded") {
    category = "safety"
    title = "Admission is bounded by default"
    statement = "An unconfigured listener has a non-zero connection cap and an absolute header and body deadline, and any configured deadline above the library's admission ceiling is refused where it is resolved."
    rationale = "An unbounded default admits as many unauthenticated connections as the descriptor limit allows, and a deadline that cannot be rendered on the wire cannot be enforced."
    scope = [ref.component("relate-serve")]
}

ael.Invariant("serve-shutdown-is-off-the-signal-context") {
    category = "liveness"
    description = "No test raises a real signal: the arming and waiting halves are exercised structurally, and the ordering — arm before bind, consume on the main thread — is a review claim stated by the flow. Recorded here so the gap is visible rather than assumed covered."
    title = "Shutdown is consumed on the main thread"
    statement = "The shutdown signal is captured from the moment the watcher is armed — before any listener binds — and is consumed exactly once by the process's main thread, so teardown work never runs inside a signal handler."
    rationale = "Teardown that checkpoints the store allocates and takes locks; doing that in a signal context is the class of bug that loses the last commit."
    scope = [ref.component("relate-serve")]
}

# ---------------------------------------------------------------------------
# Decision
# ---------------------------------------------------------------------------

ael.Decision("one-sync-accept-loop-for-every-surface") {
    title = "One synchronous accept loop for every surface"
    statement = "Every Relate network surface accepts through this crate's loop: blocking I/O, one thread per connection with an explicit stack size, a shared permit cap, and accept errors logged and retried — with the wire semantics left to the surface and no async runtime in the process."
    rationale = "Each surface's work is a statement against one writer, so the concurrency budget is connection count, not task count; and three hand-rolled loops drifted on the cap, the backoff and the over-cap answer, which is what a shared loop makes impossible."
    governs = [
        ref.component("relate-serve")
        ref.component("relate-serve").operation("serve-accept-loop")
        ref.component("relate-serve").state("connection-cap")
    ]
    rejected_alternatives = {
        "async-runtime-per-surface" = "A tokio stack per surface buys task-level multiplexing that a single-writer statement cannot use, and it puts an async runtime between a driver's byte stream and the session state machine that a thread already gives directly."
        "per-surface-accept-loops" = "Three loops meant three cap semantics, three backoff policies and three over-cap answers; the cap in particular stopped bounding the process and started bounding one listener."
        "queue-over-cap-connections" = "Queueing an over-cap connection keeps the descriptor and the client waiting for a slot it cannot see, so the operator's cap turns into an unbounded backlog instead of a refusal."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-serve")) {
    owns = [impl.glob("surfaces/relate-serve/**")]
    code = [
        impl.symbol("serve_capped", purpose = "The one accept policy: cap, resilient accept, explicitly stacked connection threads.")
        impl.symbol("ConnectionCap::try_acquire", purpose = "The permit decision over-cap refusal is defined by.")
        impl.symbol("ConnectionPermit::drop", purpose = "The release path that makes the cap a count rather than a rate.")
        impl.symbol("resolve_flag_or_env", purpose = "The one flag → environment → default ladder.")
        impl.symbol("OriginMatch::allows", purpose = "The wildcard/exact allowlist decision both browser-facing surfaces read.")
        impl.symbol("install_or_report", purpose = "The one shutdown-signal installation.")
    ]
}

impl.Bind(ref.component("relate-serve").state("connection-cap")) {
    code = [impl.symbol("ConnectionCap", purpose = "The atomic permit counter every listener shares.")]
}

impl.Bind(ref.component("relate-serve").state("shutdown-watcher")) {
    code = [impl.symbol("wait_or_exit", purpose = "The one-step arm-and-block form; the split form's wait half is the same watcher.")]
}

impl.Bind(ref.component("relate-serve").operation("serve-accept-loop")) {
    code = [impl.symbol("accept_resilient", purpose = "The log-and-retry half: an accept error never ends the process.")]
}

impl.Bind(ref.component("relate-serve").operation("resolve-knob")) {
    code = [
        impl.symbol("resolve_connection_cap")
        impl.symbol("resolve_header_deadline")
        impl.symbol("resolve_body_deadline")
        impl.symbol("validate_admission_deadlines", purpose = "The ceiling check that keeps an accepted deadline renderable.")
        impl.symbol("resolve_query_timeout_secs", purpose = "The statement budget's own rung of the same ladder.")
        impl.symbol("resolve_query_timeout_max_secs", purpose = "The ceiling's rung, so a request timeout cannot exceed what the operator allowed.")
    ]
}

impl.Bind(ref.component("relate-serve").operation("classify-origin")) {
    code = [impl.symbol("Origin::parse", purpose = "The one Origin shape parse every projection reads.")]
}

impl.Bind(ref.component("relate-serve").operation("pin-allocator")) {
    code = [impl.symbol("MmapPinError", purpose = "The typed refusal a reportable allocator policy needs.")]
}

impl.Bind(ref.component("relate-serve").operation("arm-shutdown-signals")) {
    code = [impl.symbol("install_or_report")]
}

impl.Bind(ref.component("relate-serve").operation("await-shutdown")) {
    code = [impl.symbol("wait_or_exit")]
}

impl.Bind(ref.invariant("serve-cap-is-hard-admission")) {
    verified_by = [
        impl.symbol("connection_cap_admits_up_to_max_then_refuses")
        impl.symbol("unlimited_connection_cap_never_refuses")
        impl.symbol("connection_cap_rejects_over_cap_and_recovers_e2e", purpose = "End to end: an over-cap connection is closed and the next one is served.")
        impl.symbol("the_cap_admits_a_legitimate_client_and_refuses_the_next_connection")
    ]
}

impl.Bind(ref.invariant("serve-knob-ladder-has-no-silent-fallback")) {
    verified_by = [
        impl.symbol("resolve_connection_cap_flag_then_env_then_default")
        impl.symbol("resolve_ws_connection_cap_unset_is_unlimited")
        impl.symbol("resolve_header_deadline_flag_then_env_then_default")
        impl.symbol("resolve_body_deadline_has_its_own_default_and_range")
    ]
}

impl.Bind(ref.invariant("serve-admission-defaults-are-bounded")) {
    verified_by = [
        impl.symbol("the_admission_defaults_are_non_zero")
        impl.symbol("the_defaults_are_bounded")
        impl.symbol("an_out_of_range_deadline_is_rejected_at_the_library_boundary", file = "surfaces/relate-http/tests/admission.rs", purpose = "A directly constructed config cannot carry an unenforceable deadline.")
    ]
}
