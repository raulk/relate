# The HTTP Query API v2 — relate-http.
#
# A wire protocol plus a lifecycle: drivers and HTTP clients depend on the
# envelope, and the managed-transaction routes add server-held state whose
# expiry, cap and ownership are the surface's own guarantees.

import ael
import ael.impl
import ael.ref

ael.Component("relate-http") {
    parent = ref.component("surfaces")
    runtime = "subprocess"
    title = "HTTP Query API v2"
    statement = "The Query API v2 statement route and the managed-transaction routes over a deliberately minimal HTTP/1.1 layer: bounded request admission with absolute deadlines, basic auth, the JSON and typed-JSON envelopes, one-shot or chunked (optionally gzip) replies, and the transaction registry with its idle reclaim, open-transaction cap and per-caller ownership."
    rationale = "The registry is the surface's real state: a client holds a transaction across requests, so the server must bound how many exist, when an abandoned one dies, and who may touch it — and those are decisions a framework cannot make for it."
    implements = [ref.interface("http-query-api")]
    uses = [
        ael.Use(ref.component("database")) { purpose = "Runs statements, opens and closes the transactions the registry holds, and streams a statement's batches as they are produced." }
        ael.Use(ref.component("relate-auth")) { purpose = "Checks the Authorization header and resolves the transaction owner a managed transaction is bound to." }
        ael.Use(ref.component("relate-serve")) { purpose = "Accepts connections under the process-wide cap and supplies the admission defaults and their resolvers." }
        ael.Use(ref.component("relate-error")) { purpose = "Derives each reply's status, code and retryable flag from the engine's one classification." }
        ael.Use(ref.component("relate-model")) { purpose = "Renders values, counters and notifications in the wire shapes the envelope carries." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Renders the served plan's text the plan field carries." }
    ]
    preserves = [ref.invariant("error-class-single-source")]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-http"), "managed-transaction-registry") {
    form = "store"
    persistence = "memory"
    access = "shared_write"
    concurrency = "mutex"
    consistency = "the registry lock is held for bookkeeping only, never across an engine statement"
    phases = ["open", "leased", "closing", "committed", "rolled-back", "expired"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "leased"
            via = [ref.component("relate-http").operation("run-transaction-statement")]
            condition = "a statement takes the entry out of the map and runs with the registry lock released"
        }
        ael.Transition {
            from = "leased"
            to = "open"
            via = [ref.component("relate-http").operation("run-transaction-statement")]
            condition = "the statement finished; the entry is put back with its activity stamp refreshed"
        }
        ael.Transition {
            from = "open"
            to = "closing"
            via = [ref.component("relate-http").operation("close-transaction")]
            condition = "commit or rollback takes the entry for its one-way close"
        }
        ael.Transition {
            from = "closing"
            to = "committed"
            via = [ref.component("relate-http").operation("close-transaction")]
            condition = "the engine commit succeeded and the bookmark is reported"
        }
        ael.Transition {
            from = "closing"
            to = "rolled-back"
            via = [ref.component("relate-http").operation("close-transaction")]
            condition = "the rollback ran, or a commit's closing statement failed"
        }
        ael.Transition {
            from = "open"
            to = "expired"
            via = [ref.component("relate-http").operation("begin-transaction")]
            condition = "the next registry operation sweeps an entry idle past the configured deadline"
        }
    ]
    title = "Managed transaction registry"
    statement = "The open managed transactions by id: each entry is the engine connection holding its transaction, the declared access mode, the caller that opened it, the request's execution-time budget, and the monotonic instant it last did something."
    rationale = "A transaction is the only long-lived thing this surface holds, so the registry is where 'still alive' has to be defined. Keeping the activity stamp monotonic and refreshing it after a statement — not before — is what makes a statement longer than the idle timeout safe."
    preserves = [ref.invariant("http-idle-transaction-is-reclaimed"), ref.invariant("http-tx-owner-isolation")]
}

ael.State(ref.component("relate-http"), "tx-admission-slots") {
    form = "pool"
    persistence = "memory"
    access = "shared_write"
    concurrency = "atomic"
    consistency = "a begin's slot is a reservation held from admission until its entry registers, so the cap holds under a burst"
    title = "Transaction admission slots"
    statement = "The reservation counter behind the open-transaction cap: a begin takes a slot before the engine is asked for a snapshot pin, and the slot is released when the entry registers or the begin fails."
    rationale = "Counting only registered entries lets a burst of concurrent begins pass the cap together and then all ask for pins; a reservation makes the cap true at the instant it is checked."
    preserves = [ref.invariant("http-tx-cap-is-a-reservation")]
}

ael.State(ref.component("relate-http"), "reply-framing") {
    form = "stream"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["measured", "one-shot", "chunked"]
    transitions = [
        ael.Transition {
            from = "measured"
            to = "one-shot"
            via = [ref.component("relate-http").operation("stream-reply")]
            condition = "the serialized body is below the streaming threshold and the exact bytes are already in hand"
        }
        ael.Transition {
            from = "measured"
            to = "chunked"
            via = [ref.component("relate-http").operation("stream-reply")]
            condition = "the body is at or above the threshold, or the statement streams as it executes"
        }
    ]
    title = "Reply framing"
    statement = "The framing decision taken before the head goes out, from one bounded counting pass: the exact bytes under `Content-Length` when the body fits, or a re-serialization straight into the chunked writer when it does not — never a body-sized copy."
    preserves = [ref.invariant("http-reply-never-materializes")]
}

ael.State(ref.component("relate-http"), "streamed-statement") {
    form = "stream"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    consistency = "the statement holds the connection while it serializes; a failed write cancels it"
    title = "Streamed statement"
    statement = "A statement whose rows are serialized into the reply as they are produced: it holds the connection for its duration, and its head is already committed, so a failure after the first row is reported in band rather than as a status."
    preserves = [ref.invariant("http-reply-never-materializes")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-http"), "tx-idle-timeout") {
    set_at = "boot"
    default = "60"
    title = "Transaction idle timeout"
    statement = "Seconds an open managed transaction may stay idle before the next registry operation reclaims it; `0` disables expiry, and the reply then omits the deadline instead of printing an absent one. A value the reply cannot render as a wall-clock deadline is refused where it is resolved."
}

ael.Config(ref.component("relate-http"), "max-open-transactions") {
    set_at = "boot"
    default = "128"
    title = "Open transaction cap"
    statement = "The cap on open managed transactions — half the engine's snapshot-pin slots by default, so auto-commit statements and other pin consumers keep headroom; `0` is unlimited. A begin past the cap is refused before the engine is asked for a pin."
}

ael.Config(ref.component("relate-http"), "max-body-bytes") {
    set_at = "boot"
    default = "16777216"
    title = "Request body cap"
    statement = "Largest accepted request body, shared with the MCP transport's default. An over-cap body is rejected from its declared length before it is read, so the allocation is refused rather than avoided after the fact."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-http"), "admit-request") {
    interface = ref.interface("http-query-api")
    title = "Admit a request"
    statement = "Reads one request head and body under an absolute header deadline and an absolute body deadline — each per-read timeout re-armed to the remaining budget — checks the credential and the browser Origin, and answers the refusals the admission itself decides: 400 for a malformed request, 401 with the shared challenge, 403 for a foreign Origin, and a drop with no reply at an expired deadline."
    effects = ["io", "blocking", "allocates"]
    pre = ["The connection was admitted under the process-wide cap by the shared runtime."]
    post = [
        "The credential is checked before the body is read, so an unauthenticated over-cap post is refused without spending its body.",
        "The body cap is enforced from the declared length before the allocation, and a malformed `Content-Length` is never read as zero.",
        "A rejected request's posted body is drained under its own absolute bound, so closing does not turn a rejection into a reset.",
        "An HTTP/1.0 request is a parsed 400, never an answer with chunked framing it cannot read."
    ]
    errors = {
        Malformed = "Answered 400 with the reason; the caller drains per its plan."
        Deadline = "The connection is dropped with no reply — the peer never finished a phase."
        Unauthorized = "401 with the shared realm challenge and the shared body message."
        ForeignOrigin = "403 with no answer beyond the status; a non-ASCII Origin fails closed the same way."
        BodyOverCap = "400 from the declared length, before the body is read."
    }
    preserves = [ref.invariant("http-admission-is-bounded")]
}

ael.Operation(ref.component("relate-http"), "run-statement") {
    interface = ref.interface("http-query-api")
    title = "Run an auto-commit statement"
    statement = "Runs one statement in autocommit on the `query/v2` route with its parameters and the requested counters, and answers the success envelope or the errors array; a result large enough to stream is serialized as it is produced."
    reads = [ref.component("relate-http").state("reply-framing")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The request was admitted and its body parsed; the statement is non-empty."]
    post = [
        "The envelope carries `data.fields`, `data.values`, `bookmarks` and `counters` on success, and `errors[{code,message}]` on failure, with the classification derived from the engine rather than a table here.",
        "Values follow the Query API v2 encoding — plain JSON, or the negotiated typed `{\"$type\",\"_value\"}` form — chosen by the request's `Accept`.",
        "A body at or above the streaming threshold is framed chunked and written through a fixed-size frame buffer, so peak memory follows the batch rather than the result.",
        "The reply advertises `Vary: Accept-Encoding` and negotiates gzip by weight, threshold and whether it actually shrinks the body.",
        "The statement's budget is the shared `statement-timeout` policy resolved by the shared runtime: the request's `maxExecutionTime` may shorten or extend it, an over-ceiling request is a 400, and a spent budget cancels the statement server-side."
    ]
    errors = {
        StatementFailed = "The `errors` array with the engine's code and message; the HTTP status follows the classification's stage."
        BadParameters = "An undecodable parameter set answers 400 with the general code, never a partially bound statement."
        StatementTimeout = "408 with the classification; the statement is cancelled server-side, not left running."
    }
    preserves = [ref.invariant("http-reply-never-materializes")]
}

ael.Operation(ref.component("relate-http"), "begin-transaction") {
    interface = ref.interface("http-query-api")
    title = "Begin a managed transaction"
    statement = "Takes an admission slot, sweeps entries idle past the deadline, and — if the cap still allows it — opens a transaction under the caller's access mode and execution budget, registers it under a fresh id, and answers the transaction block with its deadline."
    writes = [ref.component("relate-http").state("managed-transaction-registry"), ref.component("relate-http").state("tx-admission-slots")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The request was admitted and its credential resolved to a caller (or to no owner, when the mode does not scope transactions)."]
    post = [
        "The cap is checked against registered entries plus outstanding reservations, and a begin that fails after taking its slot returns the slot.",
        "The sweep runs in the same critical section the begin acts in — there is no background reaper — and a swept connection is dropped after the registry lock is released, which rolls the transaction back and frees its pin.",
        "The reply's `expires` is the configured idle window rendered as a wall-clock deadline, and is omitted when expiry is disabled.",
        "The entry's activity stamp starts at the open, so a begin that runs no statement is already on the deadline."
    ]
    errors = {
        CapReached = "429 with 42N91 and the cap, before the engine is asked for a pin."
        UnknownAccessMode = "400 — an unrecognized mode is never treated as a writable transaction."
        EngineRefused = "The engine's classification; the slot is returned and no entry is registered."
    }
    preserves = [ref.invariant("http-tx-cap-is-a-reservation"), ref.invariant("http-idle-transaction-is-reclaimed")]
}

ael.Operation(ref.component("relate-http"), "run-transaction-statement") {
    interface = ref.interface("http-query-api")
    title = "Run a statement inside a managed transaction"
    statement = "Leases the transaction out of the registry, runs one statement through the entry's connection with the registry lock released, then puts the entry back with its activity stamp refreshed — or answers the not-found, expired or wrong-owner refusal without disclosing that the transaction exists."
    reads = [ref.component("relate-http").state("managed-transaction-registry")]
    writes = [ref.component("relate-http").state("managed-transaction-registry")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The transaction id names an entry this caller may use."]
    post = [
        "The registry lock is never held across an engine statement, so a slow statement in one transaction does not block another transaction's begin or commit.",
        "The activity stamp is refreshed after the statement completes — a failure included — so a statement longer than the idle timeout cannot expire a client that is demonstrably working.",
        "A second observer of an expired transaction answers 42N90 exactly once, and a commit or rollback of one answers 42N90 too.",
        "A transaction leased out for a running statement still counts against the cap."
    ]
    errors = {
        NotFound = "An unknown id, or an id leased by a concurrent request of the same caller: the generic not-found, never a hint about which."
        Expired = "42N90 to the request that first observed the expiry."
        WrongOwner = "Indistinguishable from not-found, so transaction ids cannot be probed across callers."
        StatementFailed = "The engine's classification inside the transaction's envelope; the transaction stays open unless the failure ends it."
    }
    preserves = [ref.invariant("http-tx-owner-isolation"), ref.invariant("http-tx-statement-holds-no-registry-lock")]
}

ael.Operation(ref.component("relate-http"), "close-transaction") {
    interface = ref.interface("http-query-api")
    title = "Commit or roll back"
    statement = "Takes the transaction out of the registry for its one-way close, commits (reporting the bookmark) or rolls back, and answers the transaction-ending block; a commit whose final statement fails rolls the transaction back rather than leaving it open."
    writes = [ref.component("relate-http").state("managed-transaction-registry")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The entry is open and owned by the caller; a leased entry is not closable until its statement finishes."]
    post = [
        "The close is one-way: an entry taken for commit or rollback never returns to the map.",
        "The commit's reply carries the bookmark; a rollback's carries none.",
        "A failed closing statement rolls the transaction back, so a client never sees a commit reply over a transaction that is still open."
    ]
    errors = {
        NotFound = "Unknown, already closed, expired (42N90), or leased — the generic not-found for the first, third and fourth."
        StatementFailed = "The final statement's failure, with the rollback that follows it."
    }
    preserves = [ref.invariant("http-idle-transaction-is-reclaimed"), ref.invariant("http-tx-owner-isolation")]
}

ael.Operation(ref.component("relate-http"), "stream-reply") {
    interface = ref.interface("http-query-api")
    title = "Frame and write a reply"
    statement = "Decides the framing from one bounded counting pass and writes the reply: one-shot under `Content-Length` from the counted bytes, or straight into the chunked writer through a fixed-size frame buffer with optional gzip, and reports a failure after the head in band."
    reads = [ref.component("relate-http").state("reply-framing")]
    writes = [ref.component("relate-http").state("streamed-statement")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The framing decision precedes the first head byte; nothing may change it afterwards."]
    post = [
        "No frame payload exceeds the frame buffer, so a chunk boundary is a buffer flush or a slice edge and never a row boundary clients could depend on.",
        "A body that fits is written from exactly the bytes the counting pass measured, so the length is never recomputed.",
        "A peer that stops reading fails its write at the write timeout, which cancels the running statement instead of pinning the connection thread and the engine behind it.",
        "A failure after the head — including a spent statement budget — is the in-band `errors` member, because the status is already committed."
    ]
    errors = {
        WriteTimeout = "The peer stopped reading: the statement is cancelled and the connection dropped."
        FailureAfterHead = "The in-band errors member of the envelope; the 200 head cannot be recalled."
    }
    preserves = [ref.invariant("http-reply-never-materializes")]
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------

ael.Flow("http-managed-transaction") {
    mode = "pipeline"
    title = "Managed transaction lifecycle"
    statement = "The route family a transaction client drives: begin under the cap, run any number of statements inside it, then commit or roll back — with the idle sweep and the ownership check applied at every step that touches the registry."
    steps = [
        ref.component("relate-http").operation("admit-request")
        ref.component("relate-http").operation("begin-transaction")
        ael.Step(ref.component("relate-http").operation("run-transaction-statement")) { action = "repeated; each run leases the entry, runs with the lock released, and refreshes the activity stamp" }
        ael.Step(ref.component("relate-http").operation("close-transaction")) { action = "commit reports the bookmark; rollback reports none" }
        ref.component("relate-http").operation("stream-reply")
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("http-tx-cap-is-a-reservation"), ref.invariant("http-tx-owner-isolation")]
}

ael.Flow("http-idle-sweep") {
    mode = "loop"
    trigger = "any registry operation"
    watches = [ref.component("relate-http").state("managed-transaction-registry")]
    title = "Idle transaction sweep"
    statement = "The loop that reclaims abandoned transactions without a background thread: every registry operation sweeps, in the one critical section it already holds, taking its own target first and dropping each swept connection only after the lock is released."
    steps = [
        "A registry operation acquires the registry lock for bookkeeping."
        "It takes its own target entry (if it has one) before sweeping, so its target is never reclaimed underneath it."
        "Every other entry whose activity stamp is older than the idle deadline is removed and collected for drop."
        "The lock is released, then each collected connection is dropped — which rolls its transaction back and frees its snapshot pin."
    ]
    effects = ["blocking", "allocates"]
    preserves = [ref.invariant("http-idle-transaction-is-reclaimed")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("http-tx-owner-isolation") {
    category = "security"
    title = "A transaction is visible only to its owner"
    statement = "A transaction id is usable only by the caller the credential resolved at begin; any other caller — and any id that does not exist, is already closed, or is currently leased — gets the same generic not-found, and an expired transaction answers 42N90 to its first observer only."
    rationale = "Transaction ids are the one bearer-shaped value this surface hands out: a distinguishing answer turns a guessable id space into an oracle, and an ownership check that leaks which ids exist defeats the per-caller scoping it was added for."
    scope = [ref.component("relate-http")]
}

ael.Invariant("http-tx-cap-is-a-reservation") {
    category = "budget"
    title = "The transaction cap is a reservation, not a census"
    statement = "A begin's cap slot is a reservation held from admission until its entry registers, released if the begin fails, and counted alongside registered entries — including entries currently leased out for a running statement or a commit."
    rationale = "Counting only registered entries lets a burst of concurrent begins all pass the check together and then all ask for snapshot pins, which is the resource the cap exists to protect."
    scope = [ref.component("relate-http")]
}

ael.Invariant("http-idle-transaction-is-reclaimed") {
    category = "liveness"
    title = "An abandoned transaction is reclaimed by the next operation"
    statement = "While expiry is enabled, every registry operation sweeps entries idle past the configured deadline in the critical section it already holds; the swept connection is dropped after the lock is released, so its transaction rolls back and its snapshot pin is freed; and activity is stamped after a statement completes, never before it starts."
    rationale = "A client that vanishes leaves a snapshot pin and an open transaction behind, and a pin leak is a slow server death; stamping activity at entry instead would expire exactly the clients running the longest statements."
    scope = [ref.component("relate-http")]
}

ael.Invariant("http-tx-statement-holds-no-registry-lock") {
    category = "liveness"
    title = "No engine statement runs under the registry lock"
    statement = "The registry mutex is held only for bookkeeping; a statement runs on a leased entry with the lock released, so one transaction's slow statement cannot block another transaction's begin, run or commit."
    rationale = "A registry-wide lock across statement execution would make every concurrent transaction serialize on the slowest statement in the process — the cap and the expiry would then measure the lock, not the work."
    scope = [ref.component("relate-http")]
}

ael.Invariant("http-reply-never-materializes") {
    category = "budget"
    title = "A reply is never built as one body-sized buffer"
    statement = "A reply at or above the streaming threshold is serialized straight into the chunked writer through a fixed-size frame buffer — gzip included — with no body-sized copy, and a statement may stream as it executes; a failure after the head is reported in band rather than as a status."
    rationale = "Buffering a reply makes the largest answer a function of available memory, so a well-behaved client asking for a large result becomes the server's out-of-memory; and the head is already committed once any byte is written, which is why the failure has to travel inside the envelope."
    scope = [ref.component("relate-http")]
}

ael.Invariant("http-admission-is-bounded") {
    category = "safety"
    title = "Admission is bounded in every phase"
    statement = "The header block and the body each have an absolute deadline re-armed per read, the body is refused from its declared length before allocation, the credential is checked before the body is read, and a rejected request's body is drained under its own bound."
    rationale = "One request per connection with `Connection: close` means an unfinished phase holds a worker thread and a descriptor; an absolute deadline is the only bound a byte-at-a-time peer cannot stretch, and draining under a bound is what keeps a rejection from becoming a reset the client cannot read."
    scope = [ref.component("relate-http")]
}

# ---------------------------------------------------------------------------
# Decisions
# ---------------------------------------------------------------------------

ael.Decision("http-tx-expiry-is-inline-not-a-reaper") {
    title = "Expiry runs inside the registry operation, with no reaper"
    statement = "There is no background reaper thread: every registry operation sweeps expired entries in the critical section it already holds, after taking its own target, and drops the swept connections once the lock is released."
    rationale = "A reaper is a second writer to the same map on a timer nobody observes, and its correctness — that it does not reclaim an entry mid-statement — has to be argued against every route. Sweeping in the operation that already holds the lock makes 'expired' and 'touched' the same decision, costs nothing when transactions are being used, and needs no shutdown path of its own."
    governs = [
        ref.component("relate-http")
        ref.component("relate-http").state("managed-transaction-registry")
        ref.component("relate-http").operation("begin-transaction")
        ref.component("relate-http").operation("run-transaction-statement")
    ]
    rejected_alternatives = {
        "background-reaper-thread" = "A timer thread mutating the registry races every route: it can reclaim an entry a statement is about to lease, and its lifetime becomes another thing shutdown must drain."
        "no-expiry-at-all" = "An abandoned client then holds a snapshot pin until the process restarts, so a handful of dropped connections takes the store's pin table and every later reader with it."
        "expiry-checked-only-on-the-target-id" = "Sweeping only the requested id reclaims nothing when the abandoned transactions are exactly the ones nobody asks about again — which is what abandonment means."
    }
}

ael.Decision("http-reply-streams-above-a-threshold") {
    title = "A reply switches framing at a measured threshold"
    statement = "One bounded counting pass decides the framing before the head: the exact bytes under `Content-Length` when the body fits, and otherwise a re-serialization straight into the chunked writer through a fixed-size frame buffer, gzip included."
    rationale = "A single framing rule has to serve both a small reply — where the extra copy is at most a few tens of kilobytes per connection — and a two-million-row answer — where buffering it is the difference between working and an out-of-memory. Counting first keeps the length trustworthy for the small case and costs one bounded pass, and the frame buffer makes a chunk boundary a transport detail rather than a row boundary a client could encode against."
    governs = [
        ref.component("relate-http")
        ref.component("relate-http").state("reply-framing")
        ref.component("relate-http").state("streamed-statement")
        ref.component("relate-http").operation("stream-reply")
        ref.invariant("http-reply-never-materializes")
    ]
    rejected_alternatives = {
        "buffer-every-reply" = "Buffering is simpler and correct for small answers, but it makes the largest result a function of available memory — the reported failure mode is a legitimate large read taking the server out."
        "always-chunk" = "Chunked framing for every reply loses the cheap exact `Content-Length` path that almost every query uses, and HTTP/1.0 clients cannot read it at all."
        "stream-as-ndjson-only" = "A separate streaming content type splits the envelope contract in two and forces every client to implement both shapes to read a large result."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-http")) {
    owns = [impl.glob("surfaces/relate-http/**")]
    code = [
        impl.symbol("serve_handler", purpose = "The one request handler an embedding host or the CLI node calls.")
        impl.symbol("serve_connection", purpose = "The per-connection admission-and-dispatch path.")
        impl.symbol("HttpConfig", purpose = "The served knobs, each defaulted from the shared runtime's constants.")
        impl.symbol("TxLimits", purpose = "The typed limits whose off states are the wire's zero spelling, converted at one boundary.")
        impl.symbol("Reply", purpose = "The reply value the route family builds and the writer frames.")
    ]
}

impl.Bind(ref.component("relate-http").state("managed-transaction-registry")) {
    code = [
        impl.symbol("TxRegistry", purpose = "The registry core; the route family reaches it and nothing else.")
        impl.symbol("TxEntry", purpose = "One entry: connection, access mode, owner, execution budget and the monotonic activity stamp.")
    ]
}

impl.Bind(ref.component("relate-http").state("tx-admission-slots")) {
    code = [impl.symbol("Admission::drop", purpose = "The reservation's release path, which keeps the cap true when a begin fails.")]
}

impl.Bind(ref.component("relate-http").state("reply-framing")) {
    code = [impl.symbol("CountingWriter", purpose = "The bounded counting pass that decides the framing.")]
}

impl.Bind(ref.component("relate-http").state("streamed-statement")) {
    code = [
        impl.symbol("Gate::failed", purpose = "The in-band failure the already-committed head requires.")
        impl.symbol("STATE_HELD", purpose = "The statement-held state the cancel-on-write-timeout path reads.")
    ]
}

impl.Bind(ref.component("relate-http").operation("admit-request")) {
    code = [
        impl.symbol("ReadBudget::arm_remaining", purpose = "The re-arm that makes a deadline absolute rather than per-read.")
        impl.symbol("GatedHead::into_admitted", purpose = "The credential-and-origin gate before the body read.")
        impl.symbol("DrainPlan::for_head", purpose = "The bounded drain a rejection runs under.")
    ]
}

impl.Bind(ref.component("relate-http").operation("run-statement")) {
    code = [
        impl.symbol("route", purpose = "The one statement-route dispatch.")
        impl.symbol("resolve_dialect", purpose = "The request's declared dialect, which decides the parameter and value decoding.")
    ]
}

impl.Bind(ref.component("relate-http").operation("begin-transaction")) {
    code = [
        impl.symbol("TxRegistry::reached_cap", purpose = "The cap check against entries plus reservations.")
        impl.symbol("TxRegistry::release_slot", purpose = "The reservation's release when the begin fails.")
        impl.symbol("expires_at", purpose = "The deadline rendering whose arithmetic the limits constructor validates.")
    ]
}

impl.Bind(ref.component("relate-http").operation("run-transaction-statement")) {
    code = [
        impl.symbol("TxRegistry::take_leased", purpose = "The lease that runs a statement with the registry lock released.")
        impl.symbol("TxRegistry::return_lease", purpose = "The put-back that refreshes the activity stamp.")
        impl.symbol("lease_or_reply", purpose = "The not-found and expired renderings, kept indistinguishable by owner.")
    ]
}

impl.Bind(ref.component("relate-http").operation("close-transaction")) {
    code = [impl.symbol("roll_back", purpose = "The one-way close, and the rollback a failed closing statement forces.")]
}

impl.Bind(ref.component("relate-http").operation("stream-reply")) {
    code = [
        impl.symbol("ChunkWriter", purpose = "The fixed-size frame buffer every chunked body passes through.")
        impl.symbol("count_json", purpose = "The one bounded counting pass the framing decision reads.")
    ]
}

impl.Bind(ref.invariant("http-tx-owner-isolation")) {
    verified_by = [
        impl.symbol("expiry_never_discloses_another_callers_transaction")
        impl.symbol("a_different_owner_cannot_see_the_transaction")
        impl.symbol("a_leased_transaction_answers_a_generic_not_found_and_survives")
    ]
}

impl.Bind(ref.invariant("http-tx-cap-is-a-reservation")) {
    verified_by = [
        impl.symbol("a_burst_of_admitted_begins_cannot_overshoot_the_cap")
        impl.symbol("the_cap_refuses_a_begin_with_429_42n91_and_a_sweep_frees_room")
        impl.symbol("the_cap_counts_transactions_leased_out_for_a_running_statement")
        impl.symbol("a_begin_that_fails_after_its_reservation_returns_the_slot")
    ]
}

impl.Bind(ref.invariant("http-idle-transaction-is-reclaimed")) {
    verified_by = [
        impl.symbol("the_sweep_drops_the_expired_connection_and_frees_its_pin")
        impl.symbol("an_expired_transaction_answers_42n90_to_its_first_observer_only")
        impl.symbol("commit_and_rollback_of_an_expired_transaction_answer_42n90")
    ]
}

impl.Bind(ref.invariant("http-tx-statement-holds-no-registry-lock")) {
    verified_by = [impl.symbol("a_slow_statement_does_not_block_another_transactions_begin_and_commit")]
}

impl.Bind(ref.invariant("http-reply-never-materializes")) {
    verified_by = [
        impl.symbol("two_million_rows_stream_under_a_small_pool")
        impl.symbol("a_large_result_streams_chunk_frames_that_reassemble_to_the_envelope")
        impl.symbol("an_error_after_the_head_is_the_in_band_errors_member")
    ]
}

impl.Bind(ref.invariant("http-admission-is-bounded")) {
    verified_by = [
        impl.symbol("unauthenticated_over_cap_post_is_401_before_the_body_is_read", file = "surfaces/relate-http/src/server_tests.rs")
        impl.symbol("a_trickled_header_block_is_dropped_at_the_absolute_deadline")
        impl.symbol("a_rejected_requests_post_body_drain_is_absolutely_bounded")
        impl.symbol("body_over_the_cap_is_a_400_rejection")
    ]
}
