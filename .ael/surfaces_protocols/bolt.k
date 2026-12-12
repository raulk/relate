# The Bolt wire — relate-bolt.
#
# An irreversible wire protocol: a driver has already implemented it, so
# what the server answers — the gates a message passes, when a failure
# arrives, how many rows a pull may ask for — is a compatibility promise
# rather than an implementation detail.

import ael
import ael.impl
import ael.ref

ael.Component("relate-bolt") {
    parent = ref.component("surfaces")
    runtime = "subprocess"
    title = "Bolt server"
    statement = "The Bolt transport and session: the listener (one bind, one port for TLS, WebSocket and raw Bolt), the handshake and HELLO/LOGON authentication gates, RUN with typed parameters, PULL/DISCARD streaming with failures raised where they happen, transactions with bookmarks, RESET and the protocol-breach rules — all blocking I/O on the connection's own thread."
    rationale = "Bolt is transport, not a Neo4j feature-parity promise. What a driver depends on is the gate order and the failure timing, because that is what its state machine is built from — a failure that arrives one message late desynchronises a pipelined driver without failing visibly."
    implements = [ref.interface("bolt-wire")]
    uses = [
        ael.Use(ref.component("database")) { purpose = "Opens the served store, holds the session's connection, runs statements and streams their batches." }
        ael.Use(ref.component("relate-auth")) { purpose = "Checks the HELLO auth token and the 5.x LOGON password, and supplies the 401-style failure text." }
        ael.Use(ref.component("relate-serve")) { purpose = "Accepts connections under the process-wide cap, arms the shutdown watcher and classifies browser Origins for the WebSocket upgrade." }
        ael.Use(ref.component("relate-error")) { purpose = "Derives every FAILURE's status code, stage and retryable flag from the engine's one classification." }
        ael.Use(ref.component("relate-model")) { purpose = "Renders the canonical mutation counters and notifications the summary messages carry." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Renders a served plan's text for the PROFILE plan summary." }
        ael.Use(ref.component("relate-storage")) { purpose = "Recognizes a bundle path, so the container entrypoint derives each instance's URI with the engine's own predicate." }
        ael.Use(ref.component("relate-core")) { purpose = "Carries the statement deadline policy the session enforces through the engine's cancel token." }
    ]
    preserves = [ref.invariant("error-class-single-source"), ref.invariant("bolt-wire-encoding-is-lossless")]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-bolt"), "connection-gate") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["awaiting-hello", "hello-rejected", "awaiting-logon", "open", "failed", "breached", "closed"]
    transitions = [
        ael.Transition {
            from = "awaiting-hello"
            to = "awaiting-logon"
            via = [ref.component("relate-bolt").operation("negotiate-handshake")]
            condition = "a 5.x HELLO validated and answered SUCCESS without authenticating"
        }
        ael.Transition {
            from = "awaiting-hello"
            to = "open"
            via = [ref.component("relate-bolt").operation("negotiate-handshake")]
            condition = "a 4.4 HELLO authenticated in place, or the resolved auth mode is none"
        }
        ael.Transition {
            from = "awaiting-hello"
            to = "hello-rejected"
            via = [ref.component("relate-bolt").operation("negotiate-handshake")]
            condition = "the HELLO lacks `user_agent` (4.4) or a required 5.x field, or its credential is rejected"
        }
        ael.Transition {
            from = "awaiting-logon"
            to = "open"
            via = [ref.component("relate-bolt").operation("negotiate-handshake")]
            condition = "LOGON's credential is accepted"
        }
        ael.Transition {
            from = "open"
            to = "failed"
            via = [ref.component("relate-bolt").operation("run-statement")]
            condition = "a message is answered with FAILURE; until RESET the session ignores everything else"
        }
        ael.Transition {
            from = "open"
            to = "failed"
            via = [ref.component("relate-bolt").operation("pull-result")]
            condition = "a streamed statement fails at the pull that reached it"
        }
        ael.Transition {
            from = "failed"
            to = "open"
            via = [ref.component("relate-bolt").operation("reset-session")]
            condition = "RESET or ACK_FAILURE rolls back and clears the failed state"
        }
        ael.Transition {
            from = "open"
            to = "breached"
            via = [ref.component("relate-bolt").operation("reset-session")]
            condition = "a protocol breach — a second HELLO, a message outside the live state, an unknown fatal signature — ends the connection"
        }
        ael.Transition {
            from = "open"
            to = "closed"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "GOODBYE, a close frame, or end of stream"
        }
    ]
    title = "Connection gate"
    statement = "Where one connection stands with the handshake: before HELLO, after a rejected HELLO, in the 5.x AUTHENTICATION state, open, failed (a FAILURE was sent and only RESET is answered), breached (the connection is ending), or closed. Every message is admitted or refused by this gate before a handler sees it."
    rationale = "The gate is the driver's state machine, mirrored: it is what makes 'RUN before HELLO is unauthorized' and 'a second HELLO is a breach' true properties rather than conventions inside each handler."
    preserves = [ref.invariant("bolt-auth-gates-every-message")]
}

ael.State(ref.component("relate-bolt"), "transport-negotiation") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["accepted", "peeked", "tls", "websocket", "bolt", "closed"]
    transitions = [
        ael.Transition {
            from = "accepted"
            to = "peeked"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the first byte is read once and classified"
        }
        ael.Transition {
            from = "peeked"
            to = "tls"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the byte is a TLS ClientHello record"
        }
        ael.Transition {
            from = "peeked"
            to = "websocket"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the byte starts an HTTP upgrade and WebSocket is enabled"
        }
        ael.Transition {
            from = "tls"
            to = "websocket"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the decrypted first byte starts an HTTP upgrade"
        }
        ael.Transition {
            from = "peeked"
            to = "bolt"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the byte is a Bolt handshake signature"
        }
        ael.Transition {
            from = "bolt"
            to = "closed"
            via = [ref.component("relate-bolt").operation("serve-connection")]
            condition = "the session ends or the negotiation deadline expires"
        }
    ]
    title = "Transport negotiation"
    statement = "The per-connection routing decision made once from the first byte — raw Bolt, TLS (decrypt, then classify the inner byte the same way), or a WebSocket upgrade — under one negotiation deadline armed at accept."
    preserves = [ref.invariant("bolt-transport-routing-is-one-classification")]
}

ael.State(ref.component("relate-bolt"), "result-store") {
    form = "pool"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "the cap bounds the sum of every open result's measured bytes, not each result separately"
    title = "Open results"
    statement = "The session's open results by query id, each either a buffered body or a live stream, plus the running total of their measured bytes: the fact the result cap is enforced against and the fact a commit or an auto-commit RUN drops."
    preserves = [ref.invariant("bolt-result-set-is-bounded")]
}

ael.State(ref.component("relate-bolt"), "stream-worker") {
    form = "stream"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    consistency = "one demand per batch: the worker produces the next batch only after the session asks for it"
    title = "Stream worker"
    statement = "The statement thread a streamed RUN starts: it owns the engine connection for the statement's lifetime and hands the session one bounded batch at a time over a channel, so a result never exists whole in memory whatever its row count."
    rationale = "The session thread must keep reading the wire while the statement runs — a driver pipelines — and the engine connection is moved to whoever is running. A worker plus a demand handshake gives both without a second connection."
    preserves = [ref.invariant("bolt-stream-never-materializes")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-bolt"), "max-result-bytes") {
    set_at = "boot"
    default = "268435456"
    title = "Result cap"
    statement = "Logical bytes the sum of a session's open results may hold; `0` disables the cap. An over-cap statement is refused with the transaction-out-of-memory code carrying the measured size, the limit and the spellings that raise it, so the session stays usable."
}

ael.Config(ref.component("relate-bolt"), "handshake-timeout") {
    set_at = "boot"
    default = "5"
    title = "Handshake deadline"
    statement = "Seconds a client may take to complete the magic/version handshake; `0` disables it. Armed at accept and shared by the TLS handshake and the WebSocket upgrade read, so a trickling client is dropped at one deadline rather than three."
}

ael.Config(ref.component("relate-bolt"), "idle-timeout") {
    set_at = "boot"
    default = "300"
    title = "Idle read deadline"
    statement = "Seconds a blocking read may wait for the next message or the next PULL; `0` disables it. Also the default for how long a streamed statement waits for demand before the worker stops it."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-bolt"), "serve-connection") {
    interface = ref.interface("bolt-wire")
    title = "Serve a connection"
    statement = "Takes an accepted connection, arms the one negotiation deadline, reads and classifies the first byte, terminates TLS when that byte is a ClientHello, routes to the WebSocket upgrade or the raw Bolt session, and answers a plain HTTP request or a disabled upgrade with the documented status instead of a hang."
    writes = [ref.component("relate-bolt").state("transport-negotiation")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The caller bound the listener and admitted the connection under the process-wide cap."]
    post = [
        "The routing decision is one classification applied identically before and after TLS, so `--no-websocket` behaves the same in both cases by construction.",
        "One deadline spans the TLS handshake and the upgrade read; a peer that trickles bytes is closed at it.",
        "An over-cap WebSocket session is closed with no HTTP response; a disallowed Origin is 403 and a malformed upgrade is 400.",
        "Plaintext on a TLS listener is served through the same peek path, and a non-loopback plaintext bind is refused at startup naming its remedies."
    ]
    errors = {
        HandshakeDeadline = "The connection is closed with no reply; the negotiation had not produced a request."
        DisabledUpgrade = "WebSocket disabled: the upgrade is closed with the same status before and after TLS."
        OriginRejected = "A browser Origin outside the allowlist is 403 with no upgrade; the rejection text is scrubbed and capped before it is echoed."
    }
    preserves = [ref.invariant("bolt-transport-routing-is-one-classification")]
}

ael.Operation(ref.component("relate-bolt"), "negotiate-handshake") {
    interface = ref.interface("bolt-wire")
    title = "Negotiate the session"
    statement = "Runs the magic/version negotiation (offering 4.4 and 5.4, 4.4 by omission and 5.x by range), then the HELLO gate — a string `user_agent`, and at 5.4 a `bolt_agent` map with the auth fields ignored — and at 5.4 the LOGON that authenticates, arriving at the open state or refusing."
    calls = [ref.component("relate-auth").operation("check-credential")]
    reads = [ref.component("relate-bolt").state("connection-gate")]
    writes = [ref.component("relate-bolt").state("connection-gate")]
    effects = ["io", "blocking", "allocates"]
    pre = ["No message has been answered on this connection yet."]
    post = [
        "A HELLO without a string `user_agent`, or a 5.x HELLO whose `bolt_agent` is not a string map, is a FAILURE and no session is opened.",
        "At 4.4 the HELLO's auth token is checked in place; at 5.4 the HELLO does not authenticate and the session waits for LOGON, answering nothing else but RESET and GOODBYE.",
        "A rejected HELLO is delayed before the failure and the connection closes, so the gate cannot be probed quickly.",
        "The HELLO SUCCESS carries the identity string, a per-listener unique connection id, the receive-timeout hint, and `patch_bolt` when the client asked for the utc patch.",
        "The pre-authentication decode budget is a small fraction of the open budget, so an unauthenticated peer cannot spend the session's memory."
    ]
    errors = {
        UserAgentRequired = "The pinned FAILURE text for a missing or non-string `user_agent`."
        BoltAgentRequired = "The pinned 5.x FAILURE text for a `bolt_agent` that is not a map of strings."
        Unauthorized = "A rejected credential: at 4.4 the HELLO failure's text, at 5.4 LOGON's own probed text."
        UnknownVersion = "No offered version is supported; the server answers with its supported range and closes."
    }
    preserves = [ref.invariant("bolt-auth-gates-every-message")]
}

ael.Operation(ref.component("relate-bolt"), "run-statement") {
    interface = ref.interface("bolt-wire")
    title = "Run a statement"
    statement = "Starts one statement under a query id with typed parameters and an optional timeout, in autocommit or inside the open transaction, and either answers with the run summary or registers a live stream the following pulls consume."
    reads = [ref.component("relate-bolt").state("connection-gate")]
    writes = [ref.component("relate-bolt").state("result-store"), ref.component("relate-bolt").state("stream-worker")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The gate is open; a statement arriving in any other state is refused by the gate, not by this handler."]
    post = [
        "A failure known before execution (a syntax error, a missing parameter, a refused shape) is a FAILURE at RUN, so the driver learns before it pulls.",
        "A statement that will be pulled starts a stream worker and returns immediately; the result is never materialized to announce it.",
        "An auto-commit RUN replaces the session's previous auto-commit result, and a pipelined batch runs its writes materialized rather than streamed.",
        "The run summary carries the fields this surface advertises, derived from the engine's one classification.",
        "The statement's budget is the shared `statement-timeout` policy resolved by the shared runtime, shortened or extended only by the request's own `tx_timeout` and never past its ceiling; a spent budget cancels through the engine's cancel token."
    ]
    errors = {
        StatementFailed = "A FAILURE carrying the engine's status code, stage and retryable flag; the session enters the failed state until RESET."
        ResultOverCap = "The new result would pass the result cap: the transaction-out-of-memory code with the measured size and the limit, and no bookmark."
        DecodeOverBudget = "A parameter payload past the open decode budget: a typed refusal naming the measured size, the limit and the remedy."
    }
    preserves = [ref.invariant("bolt-failure-lands-at-the-message-that-caused-it")]
}

ael.Operation(ref.component("relate-bolt"), "pull-result") {
    interface = ref.interface("bolt-wire")
    title = "Pull a result"
    statement = "Streams the next requested number of rows of one query id — bounded batches, one demand at a time — and ends the result with its summary; DISCARD discards the rest without transferring it. Failures that happen during execution are raised at the pull that reached them."
    reads = [ref.component("relate-bolt").state("result-store"), ref.component("relate-bolt").state("stream-worker")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The query id names a result this session opened, and the pull's `n` is a non-negative count."]
    post = [
        "The summary precedes any FAILURE on the same result, and the result is closed either way.",
        "Interleaved pulls each drain their own result; a new RUN replaces an unfinished streamed result rather than corrupting it.",
        "A consumer that stops pulling is ended by the pull idle deadline, and a statement that spends its budget while parked on its consumer ends too — the session stays usable in both cases.",
        "A failure after the first batch is delivered in band at the pull that reached it, never as a connection close."
    ]
    errors = {
        RequestInvalid = "An unknown or malformed query id, a malformed `n`, or an out-of-range `n`."
        StatementFailedWhilePulling = "The execution failure, with the engine's classification, at the pull that reached it."
        ResultOverCap = "A batch that would take the session's open results past the cap: the transaction-out-of-memory code."
        PullIdle = "No demand within the pull idle deadline: the worker stops the statement and the late pull answers FAILURE."
    }
    preserves = [ref.invariant("bolt-failure-lands-at-the-message-that-caused-it"), ref.invariant("bolt-stream-never-materializes")]
}

ael.Operation(ref.component("relate-bolt"), "manage-transaction") {
    interface = ref.interface("bolt-wire")
    title = "Manage a transaction"
    statement = "Opens an explicit transaction under the session's connection, runs statements inside it, and commits or rolls it back — carrying the transaction's metadata, its per-transaction settings and the commit's bookmark."
    reads = [ref.component("relate-bolt").state("connection-gate")]
    writes = [ref.component("relate-bolt").state("result-store")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The gate is open and no transaction is already open on this connection."]
    post = [
        "The commit's SUCCESS carries the bookmark; the session's bookmark advances only for a statement that actually committed, which is why an over-cap or failed run reports no bookmark.",
        "Commit drops every open result of the transaction; each RUN inside one keeps its own result until then.",
        "A rollback, a RESET and a disconnect each end the transaction, and none of them leaves a snapshot pin behind.",
        "The transaction's settings from BEGIN are one bundle, cleared at its end, so a transaction-ending path cannot partially reset them."
    ]
    errors = {
        TransactionOpen = "A second BEGIN while one is open is a request failure."
        CommitFailed = "The engine's classification; the transaction is not left half-open."
        TimedOut = "A transaction past its deadline answers the transaction-timed-out code."
    }
    preserves = [ref.invariant("bolt-failure-lands-at-the-message-that-caused-it")]
}

ael.Operation(ref.component("relate-bolt"), "reset-session") {
    interface = ref.interface("bolt-wire")
    title = "Reset the session"
    statement = "Answers RESET with IGNORED for the work queued ahead of it — rolling back any open transaction and dropping every open result — and clears the failed state; conversely, an out-of-state message is a protocol breach that ends the connection with its evidence."
    reads = [ref.component("relate-bolt").state("connection-gate")]
    writes = [ref.component("relate-bolt").state("connection-gate"), ref.component("relate-bolt").state("result-store")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The connection is in any live state except closed."]
    post = [
        "RESET has priority over queued work: the work ahead of it is answered IGNORED rather than run.",
        "The session returns to the open state with no transaction and no open results, usable by the same connection.",
        "A second HELLO, a message outside the live state, or an unknown fatal signature is answered as a breach and the connection closes."
    ]
    errors = {
        Breach = "The pinned breach text, then the connection closes; the session is not recoverable from a breach."
    }
    preserves = [ref.invariant("bolt-auth-gates-every-message"), ref.invariant("bolt-session-state-is-per-connection")]
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------

ael.Flow("bolt-session-run") {
    mode = "pipeline"
    title = "One Bolt session"
    statement = "The message order a driver expects: accept under the cap, negotiate the transport, negotiate the version, HELLO, LOGON where the version requires it, RUN, repeated PULL to the summary, then COMMIT or RESET and finally GOODBYE."
    steps = [
        ref.component("relate-bolt").operation("serve-connection")
        ael.Step(ref.component("relate-bolt").operation("negotiate-handshake")) { action = "version negotiation, then the HELLO gate, then LOGON at 5.4" }
        ref.component("relate-bolt").operation("run-statement")
        ael.Step(ref.component("relate-bolt").operation("pull-result")) { action = "repeated until the summary ends the result" }
        ael.Step(ref.component("relate-bolt").operation("manage-transaction")) { action = "only when the session opened an explicit transaction" }
        "The connection is released: GOODBYE or a close frame ends the session and the accept loop releases the connection permit."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("bolt-auth-gates-every-message"), ref.invariant("bolt-failure-lands-at-the-message-that-caused-it")]
}

ael.Flow("bolt-session-abort-recovery") {
    mode = "recovery"
    recovers = [ref.component("relate-bolt").state("connection-gate"), ref.component("relate-bolt").state("result-store")]
    title = "Recover a failed or abandoned session"
    statement = "How a session gets back to a usable state after a failure, and what happens when it cannot: RESET clears the failed state and the open results, an abandoned statement is stopped by its own deadlines, and a breach or a disconnect ends the connection with nothing left holding a pin."
    steps = [
        "A FAILURE put the session in the failed state; the client's RESET is the only message that resumes it."
        ael.Step(ref.component("relate-bolt").operation("reset-session")) { action = "queued work is answered IGNORED, the transaction rolls back, open results are dropped" }
        "A streamed statement whose consumer stopped pulling stops at the pull idle deadline and its worker is reaped; a spent statement budget ends it the same way."
        "A client that disconnects mid-statement frees its connection permit and its snapshot pin without affecting another session."
        "A protocol breach is not recoverable: the connection closes, and the client's retry is a new connection through the same gates."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("bolt-session-state-is-per-connection")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("bolt-auth-gates-every-message") {
    category = "security"
    title = "Authentication gates every message"
    statement = "Before the HELLO gate opens, no message but HELLO (and, in the 5.x AUTHENTICATION state, LOGON) plus RESET and GOODBYE is answered; a rejected HELLO is delayed and closes the connection; and the pre-authentication decode budget is a small fraction of the open budget."
    rationale = "A driver that reaches RUN without authenticating must be told why in the vocabulary it understands, and an unauthenticated peer must not be able to spend the session's memory before it presents a credential."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-failure-lands-at-the-message-that-caused-it") {
    category = "consistency"
    title = "A failure arrives at the message that caused it"
    statement = "A failure known before execution is a FAILURE at RUN, a failure during execution is a FAILURE at the PULL that reached it, a result's summary precedes any failure on the same result, and both orders leave the session in the failed state where only RESET is answered."
    rationale = "A pipelined driver correlates failures by query id at the pull it already sent; a failure delivered one message early or late desynchronises the driver's state machine without failing visibly, which is the hardest wire bug to attribute."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-result-set-is-bounded") {
    category = "budget"
    title = "The result set is bounded, and its refusal is typed"
    statement = "The sum of a session's open results is capped by the configured logical-byte limit (`0` disables it); a statement or batch that would pass the cap is refused with the transaction-out-of-memory code naming the measured size and the limit, the session stays usable, and such a run reports no bookmark."
    rationale = "An unbounded result set is the one place an untrusted client can grow server memory without a statement limit; a refusal that also left the session unusable would turn a budget into an outage."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-stream-never-materializes") {
    category = "budget"
    title = "A streamed result never exists whole"
    statement = "A pulled statement runs on its own worker and hands the session one bounded batch per demand, so peak memory is a function of the batch size rather than the row count; a consumer that stops pulling is ended by the pull idle deadline and a parked statement by its own budget."
    rationale = "Materialising a result to announce it makes the maximum result size a function of available memory and turns a well-behaved client with a large answer into an out-of-memory — the one shape this surface must not have."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-session-state-is-per-connection") {
    category = "safety"
    title = "Session state is per connection"
    statement = "The gate, the negotiated dialect, the open results and the transaction are private to one connection: parallel sessions never observe each other's results or bookmarks, and closing one releases only its own permit and pin."
    rationale = "A driver opens several connections on purpose and expects them independent; shared session state would make one client's RESET or commit visible to another's query id."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-transport-routing-is-one-classification") {
    category = "safety"
    title = "Transport routing is one classification"
    statement = "The first byte, decrypted first when it is a ClientHello, is classified by one function into raw Bolt, WebSocket upgrade or close, so a disabled WebSocket and a refused Origin answer identically before and after TLS."
    rationale = "Two classification paths — one for plaintext, one inside TLS — is how a deployment ends up refusing an upgrade on 7687 and accepting it on 7688; the shared function makes the TLS/plaintext difference unrepresentable."
    scope = [ref.component("relate-bolt")]
}

ael.Invariant("bolt-wire-encoding-is-lossless") {
    category = "consistency"
    title = "PackStream encoding round-trips or refuses"
    statement = "Every value the value codec encodes decodes back to the same value under the session's negotiated dialect — a path is the 0x50 struct with an unbound relationship shape and a signed relationship index per hop — and a value the encoding cannot carry is a typed refusal, never a silently truncated or subtly re-typed value."
    rationale = "A driver's decoder is written against the specification and cannot tell a lossy encoding from a correct one; the depth limit in particular is shared by encode and decode so a value the server wrote can always be read back."
    scope = [ref.component("relate-bolt")]
}

# ---------------------------------------------------------------------------
# Decisions
# ---------------------------------------------------------------------------

ael.Decision("bolt-streams-through-a-worker-thread") {
    title = "A pulled statement streams through its own worker"
    statement = "RUN starts the statement on its own thread with the engine connection moved to it, and the session asks for one bounded batch at a time; the session thread keeps reading the wire, and the result never exists whole."
    rationale = "The session thread must stay on the wire — a driver pipelines requests and correlates responses by query id — while the engine connection is single-threaded and moves with the statement. A channel with a demand handshake gives both properties, and it is the only shape in which peak memory depends on the batch size instead of the row count."
    governs = [
        ref.component("relate-bolt")
        ref.component("relate-bolt").operation("run-statement")
        ref.component("relate-bolt").operation("pull-result")
        ref.component("relate-bolt").state("stream-worker")
        ref.invariant("bolt-stream-never-materializes")
    ]
    rejected_alternatives = {
        "materialize-then-page" = "Collecting a result before announcing it makes the largest answer a function of available memory and turns a large legitimate read into an out-of-memory the client cannot avoid with a smaller pull."
        "run-on-the-session-thread" = "Blocking the session thread on the statement means the NOOP keep-alive cannot be written and a pipelined request cannot be read, so a slow statement looks like a dead connection to the driver's own timeouts."
        "async-task-per-statement" = "An async runtime would be introduced for one wait, and the engine connection is not `Send`-agile across tasks; a thread plus a bounded channel is the same shape without the runtime."
    }
}

ael.Decision("bolt-peeks-the-first-byte-to-route") {
    title = "One port routes by peeking the first byte"
    statement = "The listener reads exactly one byte, terminates TLS when it is a ClientHello, then classifies the (decrypted) byte as an HTTP upgrade or a Bolt handshake — one port serving raw Bolt, Bolt over TLS, and Bolt over a WebSocket, with WebSocket disablement and Origin policy applied at the same point in both cases."
    rationale = "Drivers, browsers and the single-port container entrypoint all connect to the same address, and the alternative — a TLS port and a plaintext port, or a WebSocket path guessed from a flag — multiplies the deployment matrix and lets the two paths drift on origin and upgrade policy. A one-byte peek costs one read and makes the routing decision a property of the byte, not of the configuration."
    governs = [
        ref.component("relate-bolt")
        ref.component("relate-bolt").operation("serve-connection")
        ref.component("relate-bolt").state("transport-negotiation")
        ref.invariant("bolt-transport-routing-is-one-classification")
    ]
    rejected_alternatives = {
        "separate-tls-and-plaintext-ports" = "Two binds per process double the listener, the cap accounting and the Origin policy, and a container then has to publish both; the peek gives the same reach with one address."
        "websocket-on-a-dedicated-path" = "A path-based upgrade decision moves the policy after the HTTP parse, so a client that upgrades differently than expected gets a different answer than the one the Origin policy was written for."
        "inspect-the-tls-record-version-instead-of-the-record-type" = "Classifying on anything but the record type means inferring the request from a version byte that Bolt's own signature also resembles; the record type is the one unambiguous fact."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-bolt")) {
    owns = [impl.glob("surfaces/relate-bolt/**")]
    code = [
        impl.symbol("handle_conn", purpose = "The session entry: framing, the gates and the dispatch loop.")
        impl.symbol("ConnConfig")
        impl.symbol("ConnLimits", purpose = "The served limits, single-sourced with the CLI flags' defaults.")
        impl.symbol("serve_listener_with_cap", purpose = "The listener the one product binary embeds.")
        impl.symbol("chunk_message", purpose = "The one message framing both directions share.")
        impl.symbol("Transport", purpose = "The transport enum the one classification produces.")
    ]
}

impl.Bind(ref.component("relate-bolt").state("connection-gate")) {
    code = [impl.symbol("Gate", purpose = "The gate enum every message is admitted by.")]
}

impl.Bind(ref.component("relate-bolt").state("transport-negotiation")) {
    code = [impl.symbol("classify", purpose = "The one first-byte classification.")]
}

impl.Bind(ref.component("relate-bolt").state("result-store")) {
    code = [
        impl.symbol("OpenResults::bytes", purpose = "The measured total the cap is enforced against.")
        impl.symbol("OverCap::fmt", purpose = "The typed over-cap refusal and its remedy text.")
    ]
}

impl.Bind(ref.component("relate-bolt").state("stream-worker")) {
    code = [
        impl.symbol("StreamHandle::send", purpose = "The session's demand: one batch is asked for, never pushed.")
        impl.symbol("StreamHandle::join", purpose = "The reap that returns the connection when the statement ends.")
    ]
}

impl.Bind(ref.component("relate-bolt").operation("serve-connection")) {
    code = [impl.symbol("serve_conn", purpose = "The peek, TLS and dispatch path under one negotiation deadline.")]
}

impl.Bind(ref.component("relate-bolt").operation("negotiate-handshake")) {
    code = [
        impl.symbol("negotiate_magic")
        impl.symbol("select_version", purpose = "The offered-range decision that gates the request vocabulary.")
        impl.symbol("Session::hello")
        impl.symbol("Session::authenticate", purpose = "The 5.x LOGON gate.")
    ]
}

impl.Bind(ref.component("relate-bolt").operation("run-statement")) {
    code = [
        impl.symbol("Session::run")
        impl.symbol("Session::over_budget_open", purpose = "The open decode budget a RUN's parameters are charged against.")
    ]
}

impl.Bind(ref.component("relate-bolt").operation("pull-result")) {
    code = [impl.symbol("OpenResults::find", purpose = "The query-id lookup every pull and discard goes through.")]
}
impl.Bind(ref.component("relate-bolt").operation("manage-transaction")) {
    code = [
        impl.symbol("Session::begin_tx")
        impl.symbol("Session::commit", purpose = "The bookmark handover.")
        impl.symbol("Session::rollback")
    ]
}

impl.Bind(ref.component("relate-bolt").operation("reset-session")) {
    code = [
        impl.symbol("Session::reset")
        impl.symbol("Session::send_breach", purpose = "The breach path that ends the connection.")
    ]
}

impl.Bind(ref.invariant("bolt-auth-gates-every-message")) {
    verified_by = [
        impl.symbol("run_without_hello_is_unauthorized_when_auth_is_on")
        impl.symbol("hello_without_user_agent_is_rejected")
        impl.symbol("a_5_4_connection_requires_hello_even_under_auth_none")
        impl.symbol("a_message_over_the_pre_auth_limit_is_refused_there_and_accepted_when_open")
    ]
}

impl.Bind(ref.invariant("bolt-failure-lands-at-the-message-that-caused-it")) {
    verified_by = [
        impl.symbol("a_failure_after_the_first_batch_lands_at_the_pull_that_reached_it")
        impl.symbol("result_cap_failure_is_transaction_out_of_memory")
        impl.symbol("a_streamed_batch_over_the_cap_leaves_the_session_usable")
    ]
}

impl.Bind(ref.invariant("bolt-result-set-is-bounded")) {
    verified_by = [
        impl.symbol("the_result_cap_bounds_the_sum_of_open_results")
        impl.symbol("an_over_cap_auto_commit_run_sends_no_bookmark_and_bolt_tracks_the_engine")
    ]
}

impl.Bind(ref.invariant("bolt-stream-never-materializes")) {
    verified_by = [
        impl.symbol("a_two_million_row_pull_sequence_passes_under_a_small_pool")
        impl.symbol("the_pull_idle_timeout_ends_a_stalled_statement")
        impl.symbol("a_spent_statement_budget_ends_a_statement_parked_on_its_consumer")
    ]
}

impl.Bind(ref.invariant("bolt-session-state-is-per-connection")) {
    verified_by = [
        impl.symbol("parallel_pipelined_sessions_are_isolated")
        impl.symbol("interleaved_pulls_get_each_result_its_own_rows")
        impl.symbol("each_run_in_a_transaction_keeps_its_own_result")
    ]
}

impl.Bind(ref.invariant("bolt-transport-routing-is-one-classification")) {
    verified_by = [
        impl.symbol("no_websocket_closes_0x47_identically_before_and_after_tls")
        impl.symbol("raw_tcp_bolt_multiplexes_with_ws_on_one_port")
        impl.symbol("wss_serves_bolt_over_tls")
    ]
}

impl.Bind(ref.invariant("bolt-wire-encoding-is-lossless")) {
    verified_by = [
        impl.symbol("path_single_forward_hop_is_struct_0x50_with_unbound_rel_0x72")
        impl.symbol("encode_depth_limit_matches_decode")
        impl.symbol("bytes_results_are_packstream_bytes")
    ]
}
