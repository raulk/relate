# The MCP tool server — relate-mcp.
#
# An agent-facing wire: the tool names, schemas and refusal texts are the
# shared contract with the extension mount (the wire kit's one table), so
# this crate adds policy — namespace, read-only scope, result caps,
# admission — and never a second tool body.

import ael
import ael.impl
import ael.ref

ael.Component("relate-mcp") {
    parent = ref.component("surfaces")
    runtime = "subprocess"
    title = "MCP tool server"
    statement = "A Model Context Protocol server over hand-rolled JSON-RPC 2.0 on two transports — newline-delimited stdio and stateless streamable HTTP — serving the shared tool table (schema read and update, read/write/batch Cypher, report output) with one access gate per tool, the wire kit's pinned refusals, and result caps that bound rendering without bounding execution."
    rationale = "An agent reads a tool result into a model's context, so this surface's policy is about what leaves the engine, not what enters it: a read-only scope it cannot be talked out of, caps that truncate visibly, and a capability surface that is one table rather than one implementation per transport."
    implements = [ref.interface("mcp-tool-wire")]
    uses = [
        ael.Use(ref.component("database")) { purpose = "Runs each tool's statement and reads the store's schema, on a connection the host owns." }
        ael.Use(ref.component("relate-wire")) { purpose = "The one MCP tool table — names, titles, descriptions, input schemas, pinned refusals, per-call limits and the JSON-RPC error numbers." }
        ael.Use(ref.component("relate-auth")) { purpose = "Checks the HTTP transport's Basic credential and supplies the shared challenge; the stdio transport deliberately skips it." }
        ael.Use(ref.component("relate-http")) { purpose = "The shared minimal HTTP/1.1 stack — bounded head parse, capped body read, drain policy and response writer — so both HTTP surfaces admit a request identically." }
        ael.Use(ref.component("relate-serve")) { purpose = "Accepts HTTP connections under the process-wide cap with the shared admission defaults." }
        ael.Use(ref.component("relate-model")) { purpose = "Renders the wire envelope's column types, counters, notifications and row-cap marker." }
    ]
    preserves = [ref.invariant("error-class-single-source"), ref.invariant("mcp-tool-contract-is-shared")]
    satisfies = [ref.requirement("agent-reachable")]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-mcp"), "tool-table") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "derived from the wire kit's one table at start and never mutated: the served rows are a filter of that table, never a second table"
    title = "Served tool table"
    statement = "The rows this server lists and accepts: the wire kit's table filtered by the optional namespace prefix and by the read-only scope, which removes the writing tool from both the listing and the dispatch."
    rationale = "A tool an agent cannot see must also be a tool it cannot call, so listing and dispatch read the same filtered rows rather than each applying the scope rule."
    preserves = [ref.invariant("mcp-read-only-is-absent-not-refused-late")]
}

ael.State(ref.component("relate-mcp"), "stdio-session") {
    form = "stream"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["open", "closed"]
    transitions = [
        ael.Transition {
            from = "open"
            to = "closed"
            via = [ref.component("relate-mcp").operation("serve-stdio")]
            condition = "the host closes the child's stdin, ending the session"
        }
    ]
    title = "Stdio session"
    statement = "One newline-delimited JSON-RPC stream over the process's stdin/stdout: one response line per request line, no line for a notification, blank lines ignored, and the session ends at end of input."
    preserves = [ref.invariant("mcp-http-session-is-stateless")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-mcp"), "read-only") {
    set_at = "boot"
    values = ["off", "on"]
    default = "off"
    title = "Read-only scope"
    statement = "When on, the writing tool is neither listed nor callable and the schema-update and batch tools are refused — the reference server's read-only scope. Off by default, because a server started against a writable store is expected to write."
}

ael.Config(ref.component("relate-mcp"), "max-rows") {
    set_at = "boot"
    default = "100"
    title = "Result row cap"
    statement = "The most rows a Cypher tool returns; `0` lifts the bound. It bounds the returned rows only — aggregates, ordering and a write's effect are computed over every row — and a call's own `max_rows` may only lower it."
}

ael.Config(ref.component("relate-mcp"), "max-output-bytes") {
    set_at = "boot"
    default = "65536"
    title = "Result byte budget"
    statement = "The most bytes of rendered row JSON a Cypher tool returns, whichever binds first with the row cap; at least one row is always kept, `0` lifts the bound, and a cut result says so in its envelope so it never reads as complete."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-mcp"), "handle-message") {
    interface = ref.interface("mcp-tool-wire")
    title = "Handle a JSON-RPC message"
    statement = "Decodes one JSON-RPC 2.0 message, answers the protocol methods — initialize, tools/list, tools/call, ping — and returns nothing for a notification; a protocol error gets the JSON-RPC error envelope rather than a tool result."
    reads = [ref.component("relate-mcp").state("tool-table")]
    effects = { has = ["allocates"], forbids = ["io", "blocking"] }
    pre = ["The message is one complete JSON-RPC message; the HTTP transport guarantees this per request, the stdio transport per line."]
    post = [
        "`initialize` answers with capabilities and server information, so a host reads the protocol revision it is speaking.",
        "`tools/list` answers the filtered rows of the tool table — the same rows dispatch accepts.",
        "A notification gets no response at all, not an empty one.",
        "A malformed tools call is refused in the wire kit's pinned words, so a host sees the same text from this server and from the extension mount."
    ]
    errors = {
        MethodNotFound = "The wire kit's JSON-RPC number for a method this server does not serve."
        InvalidParams = "The pinned refusal naming what is missing, never a bare 'invalid arguments'."
        ParseError = "The wire kit's parse-error number; a body without the `jsonrpc` member is refused in the pinned text."
    }
    satisfies = [ref.requirement("agent-reachable")]
    preserves = [ref.invariant("mcp-tool-contract-is-shared")]
}

ael.Operation(ref.component("relate-mcp"), "call-tool") {
    interface = ref.interface("mcp-tool-wire")
    title = "Call a tool"
    statement = "Runs one tool through the one access gate for its class — schema read and update, read-only Cypher, writing Cypher, batch, report output — after the per-call limits are checked, and returns the tool's outcome or its typed refusal."
    calls = [ref.component("relate-mcp").operation("render-result")]
    reads = [ref.component("relate-mcp").state("tool-table")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The tool name is one of the served rows and the arguments satisfy the tool's schema."]
    post = [
        "The gate is checked before the engine is asked: a statement past the byte cap, a batch past the statement count or a write past the row cap is refused without executing anything.",
        "A read tool refuses a writing statement and a write tool refuses a pure read, in the pinned vocabulary — never by silently downgrading.",
        "A host-owned connection carries the statement, so a tool call runs under the same access and namespace rules as any other statement on that store.",
        "A call's own `timeout_seconds` and `max_rows` may only tighten what the server allows."
    ]
    errors = {
        AccessDenied = "The pinned read-only or write-only rejection text for the tool's class."
        OverCap = "A payload past the wire kit's statement-byte, row or statement-count limit, refused before the engine."
        UnknownTool = "The pinned unknown-tool refusal, listing no rows the server would not accept."
        InvalidParams = "The pinned missing-or-malformed argument text."
    }
}

ael.Operation(ref.component("relate-mcp"), "render-result") {
    interface = ref.interface("mcp-tool-wire")
    title = "Render a tool result"
    statement = "Renders the canonical wire envelope — columns and engine-stamped column types, rows, mutation counters, notifications, elapsed and its parse/plan/execute split, the structured plan — under the result cap, and marks a truncated result with the cap it hit and the total it had."
    effects = { has = ["allocates"], forbids = ["io", "blocking"] }
    pre = ["The statement already ran to completion; the rows handed here are its full result or a streaming batch of it."]
    post = [
        "A result within the cap carries no truncation marker; a cut one carries `truncated` and the row-cap record, with `by: bytes` when the byte budget was what bound — so a capped result never reads as complete.",
        "The cap bounds rendering only: an aggregate, an ordering and a write's effect are unchanged, and a plan is never cut.",
        "Optional members are absent when they are absent, never present as null — a null row set is omitted, not emitted.",
        "An engine-internal failure is genericized before it reaches the model, keeping the classification the client needs and none of the engine's text."
    ]
    errors = {
        ToolError = "A typed tool failure rendered as the tool result's error, with the pinned text."
    }
}

ael.Operation(ref.component("relate-mcp"), "serve-stdio") {
    interface = ref.interface("mcp-tool-wire")
    title = "Serve over stdio"
    statement = "Serves newline-delimited JSON-RPC 2.0 over a reader and a writer until end of input: one response line per request, none for a notification, blank lines skipped, flushing after each answer."
    writes = [ref.component("relate-mcp").state("stdio-session")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The host spawned this server as a child process; there is no trust boundary to cross."]
    post = [
        "No authentication challenge is issued: the parent process spawned the server, so a credential would be checked against nothing.",
        "The generic reader and writer let an embedding host and the tests drive the same framing over pipes as over the real stdio.",
        "The session ends at end of input, which is the child's only shutdown signal."
    ]
    errors = {
        Io = "A read or write failure ends the session with the transport's error; the process exits and the host observes a closed child."
    }
}

ael.Operation(ref.component("relate-mcp"), "serve-http") {
    interface = ref.interface("mcp-tool-wire")
    title = "Serve over streamable HTTP"
    statement = "Serves the same messages as one `POST` per complete JSON-RPC message, answered `application/json`, with the Basic credential checked on every request and the shared admission bounds applied — no session id is issued and no per-client state is kept."
    calls = [ref.component("relate-mcp").operation("handle-message")]
    reads = [ref.component("relate-auth").state("auth-config")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The caller bound the listener; connections are admitted under the process-wide cap."]
    post = [
        "The credential is checked before the body is read, and a missing or wrong one is 401 with the shared realm challenge.",
        "A non-POST is refused 405; a notification is acknowledged 202 with an empty body; a request is answered with one JSON body.",
        "The shared HTTP stack decides the version floor, the header and body caps and the drain policy, so this transport cannot admit differently from the Query API."
    ]
    errors = {
        Unauthorized = "401 with `WWW-Authenticate: Basic realm=\"relate\"` and the shared body message."
    }
    preserves = [ref.invariant("mcp-http-admission-is-bounded")]
}

# ---------------------------------------------------------------------------
# Flow
# ---------------------------------------------------------------------------

ael.Flow("mcp-tool-call") {
    mode = "pipeline"
    trigger = ref.component("relate-mcp").operation("handle-message")
    title = "One tool call"
    statement = "The path an agent's tool call takes on either transport: the transport frames and admits the message, the JSON-RPC layer dispatches it, the tool's access gate and per-call limits run before the engine, the statement executes on the host's connection, and the result is rendered under the cap."
    steps = [
        ael.Step(ref.component("relate-mcp").operation("serve-stdio")) { action = "stdio: one line per message, no credential, ends at end of input" }
        ael.Step(ref.component("relate-mcp").operation("serve-http")) { action = "HTTP: one POST per message, credential per request, stateless" }
        ref.component("relate-mcp").operation("handle-message")
        ael.Step(ref.component("relate-mcp").operation("call-tool")) { action = "the access gate and the per-call limits run before the engine is asked" }
        ref.component("relate-mcp").operation("render-result")
        "The transport returns exactly one response line or one JSON body; a notification produced none."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("mcp-caps-refuse-before-the-engine"), ref.invariant("mcp-result-cap-bounds-rendering-only")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("mcp-tool-contract-is-shared") {
    category = "consistency"
    title = "The tool contract is one table, served twice"
    statement = "The tool names, titles, descriptions, input schemas, pinned refusal texts, JSON-RPC error numbers and per-call limits come from the wire kit's single table; this surface adds its namespace prefix, read-only scope, result caps and transport, and implements no tool body of its own."
    rationale = "The extension mount serves the same tools to the same class of caller; two tables meant different names and argument names for one operation, with the bodies implemented twice and every tool bug fixed twice."
    scope = [ref.component("relate-mcp")]
}

ael.Invariant("mcp-read-only-is-absent-not-refused-late") {
    category = "security"
    title = "A read-only scope removes a tool; it never negotiates one"
    statement = "Under the read-only scope the writing tool is absent from the listing and refused at dispatch, the schema-update and batch tools are refused, and the read tool refuses a writing statement — the scope is applied to the same rows that listing and dispatch both read."
    rationale = "An agent that can call a tool it cannot see has been told the scope is advisory; and a scope applied only at dispatch leaves the capability discoverable, which is what an agent plans around."
    scope = [ref.component("relate-mcp")]
    when = [
        ael.ConfigGate { config = ref.component("relate-mcp").config("read-only"), any_of = ["on"] }
    ]
}

ael.Invariant("mcp-caps-refuse-before-the-engine") {
    category = "safety"
    title = "Per-call caps are refused before execution"
    statement = "The statement byte cap, the rows one write call may carry and the statements one batch call may carry are checked before the engine is asked; an over-cap payload is a typed refusal, never a partially executed batch or a truncated statement."
    rationale = "A batch checked statement by statement executes its first half and then refuses, which is the one outcome a caller cannot reconcile from the refusal alone."
    scope = [ref.component("relate-mcp")]
}

ael.Invariant("mcp-result-cap-bounds-rendering-only") {
    category = "budget"
    title = "The result cap bounds what is rendered, not what ran"
    statement = "The row cap and the byte budget cut the rows a result returns — at least one row is always kept — and a cut result carries the truncation record naming what bound it and the total it had; aggregates, ordering and a write's effect are computed over every row, and a call's own limit may only lower the server's."
    rationale = "A cap that also cut execution would silently change an aggregate, so an agent reading a truncated count would report a wrong number as a right one; and a per-call limit that could raise the server's would make the operator's bound advisory."
    scope = [ref.component("relate-mcp")]
}

ael.Invariant("mcp-http-admission-is-bounded") {
    category = "safety"
    title = "The HTTP transport admits under the shared bounds"
    statement = "The HTTP transport checks the credential before the body is read, applies the shared header and body deadlines and the shared body cap, and refuses the HTTP versions and methods it cannot answer — all through the same HTTP stack the Query API uses."
    rationale = "An agent transport reachable from a browser is an unauthenticated write endpoint the moment the credential check moves after the body, and a second HTTP implementation is exactly how that ordering differs between two surfaces."
    scope = [ref.component("relate-mcp")]
}

ael.Invariant("mcp-http-session-is-stateless") {
    category = "consistency"
    title = "The HTTP transport holds no per-client state"
    statement = "Every HTTP POST carries one complete JSON-RPC message and is answered independently: no session id is issued, no per-client state is kept beyond the store itself, and only the stdio transport has a session — the child process's stream."
    rationale = "Session state on the HTTP transport would be a second place a client's identity and progress live, with its own expiry and its own failure mode; the reference server's stateless mode is the same choice for the same reason."
    scope = [ref.component("relate-mcp")]
}

# ---------------------------------------------------------------------------
# Decision
# ---------------------------------------------------------------------------

ael.Decision("mcp-http-session-is-stateless") {
    title = "The streamable HTTP transport is stateless per request"
    statement = "The MCP HTTP transport serves one complete JSON-RPC message per POST, answers `application/json`, and issues no session id; the store is the only state, and the only stateful transport is the stdio child process."
    rationale = "A session id buys resumability the reference server does not offer either, at the cost of a registry with its own expiry, a second identity to bind, and a failure mode where a client's next request lands on a server that no longer knows it. Statelessness makes every request authenticatable on its own and makes a restart invisible to the protocol."
    governs = [
        ref.component("relate-mcp")
        ref.component("relate-mcp").operation("serve-http")
        ref.component("relate-mcp").state("stdio-session")
        ref.invariant("mcp-http-session-is-stateless")
    ]
    rejected_alternatives = {
        "sse-transport" = "The legacy SSE transport was superseded in the protocol and needs a long-lived connection and a session identity to say anything useful; implementing it would be a second transport to keep aligned for no reader."
        "session-id-correlation" = "An `Mcp-Session-Id` header requires server-side state with an expiry and a cap — a smaller version of the transaction registry — to recover nothing a client cannot re-establish with one more request."
        "one-server-instance-per-client" = "Binding a client to a process makes a restart a broken client and puts the store's single-writer model behind a per-client fan-out it does not have."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-mcp")) {
    owns = [impl.glob("surfaces/relate-mcp/**")]
    code = [
        impl.symbol("McpServer", purpose = "The protocol dispatch plus the two policies this surface adds.")
        impl.symbol("McpServerConfig", purpose = "Transport, auth, namespace, read-only scope, caps and admission knobs.")
        impl.symbol("ServeError", purpose = "The one transport-configuration refusal an embedding host renders.")
        impl.symbol("Tools", purpose = "The one implementation of each tool body, shared with the extension mount's host.")
        impl.symbol("ResultCap", purpose = "The shipped caps and the lower-only per-call rule.")
    ]
}

impl.Bind(ref.component("relate-mcp").state("tool-table")) {
    code = [
        impl.symbol("McpServer::namespace_prefix", purpose = "The prefix the served rows are namespaced with.")
        impl.symbol("McpServer::read_only", purpose = "The scope that removes the writing row from the same filtered set dispatch reads.")
    ]
}

impl.Bind(ref.component("relate-mcp").state("stdio-session")) {
    code = [impl.symbol("serve_stdio")]
}

impl.Bind(ref.component("relate-mcp").operation("handle-message")) {
    code = [impl.symbol("McpServer::handle_message", purpose = "The one message entry: decode, dispatch, answer or stay silent.")]
}

impl.Bind(ref.component("relate-mcp").operation("call-tool")) {
    code = [
        impl.symbol("Tools::call", purpose = "The one tool dispatch behind both surfaces.")
        impl.symbol("Tools::gate", purpose = "The read/write/schema access gate, one per class.")
        impl.symbol("Tools::batch_cypher", purpose = "The batch body whose per-call limits are checked before the first statement.")
    ]
}

impl.Bind(ref.component("relate-mcp").operation("render-result")) {
    code = [
        impl.symbol("cap_rows", purpose = "The row and byte cap with its truncation record.")
        impl.symbol("Capped", purpose = "The truncated-or-whole outcome the envelope member derives from.")
    ]
}

impl.Bind(ref.component("relate-mcp").operation("serve-http")) {
    code = [
        impl.symbol("handle_http", purpose = "The transport handler, exposed so the admission bounds are testable without a socket.")
        impl.symbol("HttpResponse::error", purpose = "The one error envelope constructor, built by the serializer rather than by interpolation.")
    ]
}

impl.Bind(ref.invariant("mcp-tool-contract-is-shared")) {
    verified_by = [
        impl.symbol("writes_reads_the_one_tool_table")
        impl.symbol("the_refusal_texts_are_the_pinned_vocabulary")
        impl.symbol("the_shipped_limits_are_the_kit_numbers")
    ]
}

impl.Bind(ref.invariant("mcp-read-only-is-absent-not-refused-late")) {
    verified_by = [
        impl.symbol("a_read_only_server_hides_and_rejects_the_writing_tool")
        impl.symbol("stdio_read_only_disables_write_cypher")
        impl.symbol("stdio_read_cypher_rejects_a_write_statement")
    ]
}

impl.Bind(ref.invariant("mcp-caps-refuse-before-the-engine")) {
    verified_by = [impl.symbol("the_caps_refuse_before_the_engine")]
}

impl.Bind(ref.invariant("mcp-result-cap-bounds-rendering-only")) {
    verified_by = [
        impl.symbol("the_cap_bounds_rendering_never_execution")
        impl.symbol("a_write_applies_in_full_when_its_return_rows_are_cut")
        impl.symbol("a_per_call_max_rows_only_lowers_the_server_cap")
        impl.symbol("a_result_over_the_default_cap_returns_the_cap_and_the_marker")
    ]
}

impl.Bind(ref.invariant("mcp-http-admission-is-bounded")) {
    verified_by = [
        impl.symbol("unauthenticated_over_cap_post_is_401_before_the_body_is_read", file = "surfaces/relate-mcp/tests/http_protections.rs")
        impl.symbol("oversized_body_is_rejected_before_allocation")
        impl.symbol("a_trickled_header_block_is_dropped_at_the_absolute_header_deadline")
    ]
}

impl.Bind(ref.invariant("mcp-http-session-is-stateless")) {
    verified_by = [
        impl.symbol("notifications_get_202_with_empty_body")
        impl.symbol("http_authenticated_roundtrip_covers_the_tools")
    ]
}
