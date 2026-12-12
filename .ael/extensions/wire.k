# relate-wire — the one shared half of both extension wires.
#
# R4: this crate is a wire protocol. A child built against it is a process
# the host does not control, the folder codec wire is a published contract
# an installed codec child speaks, and every cap in here is the number a
# hostile child is measured against. A change to a method name, a JSON-RPC
# record's shape, a cap or a pinned refusal text is a breaking change to
# something outside this repository.

import ael
import ael.impl
import ael.ref

ael.Component("relate-wire") {
    parent = ref.component("extensions")
    runtime = "in_process_rust_crate"
    title = "Extension wire kit"
    statement = "The one shared half of the extension mount and the folder codec wire: the bounded-read mechanism (a cap plus a fixed buffer, one line at a time, on a deadline thread, and the writing twin), the mount's caps and commit-intent vocabulary, the MCP revision and its handshake facts, the one tool table both MCP surfaces serve, the child-side MCP client kit, and the relate-codec/1 records with the codec child's serve loop."
    rationale = "Two MCP surfaces and two codec hosts would otherwise carry two record readers, two cap tables, two tool spellings and two refusal vocabularies for one wire. The kit is what both sides of a pipe link and nothing else: it holds no Database, so a child cannot reach a store through it, and a surface can link it on the product path because it is engine-free."
    uses = [
        ael.Use(ref.component("relate-model")) { purpose = "The folder-codec exchange types relate-codec/1 serializes — CodecInfo, the Decode/Encode/Check inputs and answers, the typed CodecError and CodecState." }
    ]
    forbids = [
        ael.Forbid(ref.component("database")) { reason = "The kit is the child-visible half of the wire. A child links it and must carry no Database; a store handle reachable through the kit would hand a spawned process the power the mount's envelope exists to withhold.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "The kit reads and writes lines, never a graph. A record reader that knows the live graph would make the wire's memory bound depend on the store's size.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-storage")) { reason = "A cap in the kit bounds a pipe, not a store; the store's own caps and payload contract are the write engine's, and the kit has no business reading manifest or WAL state.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("surfaces")) { reason = "The host side of the mount — spawning, the request envelope, tool dispatch, the commit framing, the exit classification — stays in the surface that owns the store. Moving it here would drag a surface into the crate every child links.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("testing")) { reason = "A child that linked a testing crate would ship harness code into an installed package, and the wire's own tests are unit tests inside this crate.", per = [ref.constraint("dependency-groups")] }
    ]
    implements = [ref.interface("mcp-tool-wire"), ref.interface("extension-mount")]
    preserves = [
        ref.invariant("bounded-line-read")
        ref.invariant("one-tool-table")
        ref.invariant("wire-decode-fails-closed")
        ref.invariant("handshake-revision-is-one-fact")
        ref.invariant("whole-run-cap-is-whole-import-only")
        ref.invariant("codec-session-opens-on-initialize")
        ref.invariant("codec-refusal-keeps-its-kind")
        ref.invariant("outgoing-line-fit-is-checked")
        ref.invariant("deadline-read-never-stalls-the-host")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-wire"), "tool-table") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "One compile-time table; every mount derives its listing from it and adds nothing but a namespace prefix and its own policy."
    title = "Tool catalog"
    statement = "The one table of Relate MCP tool names, titles, descriptions, input schemas, capability annotations and served mounts that both the extension mount and the product MCP server list and dispatch from."
    rationale = "Two tables for one operation produced different names and different argument keys for the same tool, two implementations of the same gating, and two refusal strings — a rename was two edits that could disagree."
    preserves = [ref.invariant("one-tool-table")]
}

ael.State(ref.component("relate-wire"), "stream-budget") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Held by value and charged in place; never copied, so a session's whole-run accounting cannot fork."
    title = "Whole-run stream budget"
    statement = "A session's running charge of the JSON-RPC bytes it has written against the whole-run stream cap — or no accounting at all, which is the state a per-batch session exists in."
    rationale = "The per-call caps bound one request, not a run: an importer that retains every call in one transaction until its single commit is bounded by nothing else. Charging only under that framing keeps a long per-batch import from being refused for streaming exactly as it should."
    preserves = [ref.invariant("whole-run-cap-is-whole-import-only")]
}

ael.State(ref.component("relate-wire"), "codec-session") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["awaiting-initialize", "serving"]
    transitions = [
        ael.Transition {
            from = "awaiting-initialize"
            to = "serving"
            via = [ref.component("relate-wire").operation("answer-codec-request")]
            condition = "the first request names relate-codec/1 and the codec builds from the settings it carries"
        }
    ]
    title = "Codec session"
    statement = "A codec child's answered-method state: the pending open closure and the built codec, which exists only after one successful initialize on relate-codec/1."
    preserves = [ref.invariant("codec-session-opens-on-initialize")]
}

# ---------------------------------------------------------------------------
# Operations — where the wire's contract changes hands.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-wire"), "read-capped") {
    interface = ref.interface("mcp-tool-wire")
    title = "Read a source under a cap"
    statement = "Consume a reader to end under a caller's byte cap, buffered or streamed to a sink, refusing at the first byte past the cap and never reading a chunk past it."
    effects = ["blocking", "allocates"]
    post = [
        "At most `limit + 1` bytes are ever read from the source, so an oversized source costs one byte rather than its own size."
        "The streaming form checks the cap before writing a chunk, so the sink holds at most `limit` bytes and memory is bounded by the fixed buffer rather than by the source."
        "A `limit` of 0 accepts only an empty source; the `+ 1` saturates, so `u64::MAX` is an unlimited cap rather than an overflow."
        "An interrupted read is retried as `read_to_end` does; every other I/O failure is reported as a fact for the caller to word."
    ]
    errors = {
        Exceeded = "The source held the byte that would make the read `limit + 1`; at most `limit` bytes are buffered and the rest is unread — the caller maps it to its own wording."
        Source = "Reading the source failed; propagated unchanged, because only the caller knows what its source is called."
        Sink = "Writing the sink failed; reported distinctly from a source failure so a staging caller can tell a truncated disk from a hostile source."
    }
    preserves = [ref.invariant("bounded-line-read")]
}

ael.Operation(ref.component("relate-wire"), "read-line-capped") {
    interface = ref.interface("mcp-tool-wire")
    title = "Read one record line under a cap"
    statement = "Read the next line of a still-open stream under a byte cap — one `read_until` under a `take` of `limit + 1` — distinguishing a line, the stream's end, and a line that outgrew the cap."
    effects = ["blocking", "allocates"]
    post = [
        "The terminator is free: a line of `limit` content bytes plus its `\\n` reads `limit + 1` bytes and is still a line, so the cap bounds the record's own bytes."
        "A final unterminated line is a line, not a short read — the terminator is optional only at the end of the stream."
        "The stream is left positioned after the refused line's cap-plus-one bytes, never rewound, so a caller that refuses a record ends the session rather than resynchronising."
    ]
    errors = {
        Eof = "The source ended before any byte of the next line."
        Exceeded = "The line outgrew the cap; the caller's session ends on it rather than reading the remainder."
        Io = "Reading the stream failed; propagated unchanged."
    }
    preserves = [ref.invariant("bounded-line-read")]
}

ael.Operation(ref.component("relate-wire"), "deadline-read") {
    title = "Read records on a deadline"
    statement = "Move a capped line read onto its own thread so its owner bounds every arrival with a deadline, and so a child that holds its pipes and writes nothing stalls a read rather than the host."
    effects = ["blocking", "allocates"]
    post = [
        "A silent source is the deadline, not a hang: the owner reports the stall and kills its child without joining a blocked read."
        "The one-slot channel is the pipe's own backpressure — the reader blocks until the host consumes the arrival it already read, so a host busy in the store never lets the child's output pile up unbounded ahead of it."
        "The thread ends with the stream: a closed receiver or a terminal arrival stops it, and it is detached so a session that fails on the deadline is never held open."
        "The channel cannot deadlock the session: the host consumes an arrival before doing anything that would wait for another one."
    ]
    errors = {
        Stall = "No arrival within the caller's deadline — reported as `None`, never as an empty read, so a dead child is distinguishable from a quiet one."
        Failed = "Reading the stream failed; the I/O text is carried as an arrival so the session can render it in its own vocabulary."
    }
    preserves = [ref.invariant("deadline-read-never-stalls-the-host")]
}

ael.Operation(ref.component("relate-wire"), "drain-stderr") {
    title = "Drain a child's stderr under a cap"
    statement = "Consume a spawned child's stderr to end-of-stream — so the child never blocks on a full stderr pipe — while retaining at most the one shared cap of it for the error message."
    effects = ["blocking", "allocates"]
    post = [
        "The whole stream is read; only the retained prefix is bounded, so a verbose child cannot deadlock on a full pipe."
        "The truncation marker is derived from the cap it enforces and the caller's own noun, so the stated number and the enforced one cannot drift."
        "The retained message including its marker never exceeds the cap, on the whole domain the drain runs under."
    ]
    errors = {
        Io = "A drain failure propagates unchanged; the session decides whether the child's failure text or the drain failure is the one to report."
    }
    preserves = [ref.invariant("bounded-line-read")]
}

ael.Operation(ref.component("relate-wire"), "write-line") {
    title = "Write one record line"
    statement = "Write one payload, one `\\n` terminator and one flush: the shape every line both extension wires write shares, so the envelope write, the host's responses and the child's requests cannot each hand-roll it."
    effects = ["io", "blocking"]
    post = ["A caller that cannot flush sees the I/O refusal and maps it into its own vocabulary; the helper surfaces no policy of its own."]
    preserves = [ref.invariant("outgoing-line-fit-is-checked")]
}

ael.Operation(ref.component("relate-wire"), "list-tools") {
    interface = ref.interface("mcp-tool-wire")
    title = "List a mount's tools"
    statement = "Project the one tool table into a `tools/list` result for one mount — the extension mount's five rows as they are, the product server's three under its namespace prefix."
    reads = [ref.component("relate-wire").state("tool-table")]
    effects = { forbids = ["blocking", "io"] }
    post = [
        "Every listed row carries the table's own name, description, input schema and annotations; a mount adds a prefix and nothing else."
        "A row the table marks as another mount's is absent, never listed-and-refused — a client reads `tools/list` on connect and cannot be told later."
    ]
    preserves = [ref.invariant("one-tool-table")]
}

ael.Operation(ref.component("relate-wire"), "handshake") {
    interface = ref.interface("extension-mount")
    title = "Run the mount handshake"
    statement = "Decode the request envelope, send `initialize`, require the host's negotiated revision to be the one this child speaks, send `notifications/initialized`, and adopt the host's caps, commit policy and store capacity as the session's facts."
    reads = [ref.component("relate-wire").state("stream-budget")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "The child's stdin carries exactly one envelope line first; the host writes it before the handshake and never again."
        "The child speaks the revision the package manifest named, and the manifest names this crate's one constant."
    ]
    post = [
        "After a successful handshake every later call runs under the caps the host published, so a child that knows a call fits need not probe."
        "A `whole-import` handshake creates the stream budget and charges the handshake's own lines against it; a `per-batch` handshake creates no accounting at all."
        "The store capacity the handshake carries is the engine's own accounting, with an unlimited store published as `u64::MAX`, so `used == limit - remaining` holds either way."
    ]
    errors = {
        Envelope = "The envelope was absent, oversized, or did not decode as the child's envelope type — a pinned text on the child's stderr."
        ProtocolMismatch = "The host answered another MCP revision than the one this child speaks; the refusal names both revisions and the session ends."
        Rpc = "The host refused `initialize`; its code and message are carried verbatim and the session ends."
    }
    preserves = [ref.invariant("handshake-revision-is-one-fact")]
}

ael.Operation(ref.component("relate-wire"), "call-tool") {
    interface = ref.interface("mcp-tool-wire")
    title = "Call one tool"
    statement = "Issue one `tools/call` for a named tool with its argument object, correlate the response id, and unwrap the tool's own result — or its failure text — from the MCP content envelope."
    reads = [ref.component("relate-wire").state("stream-budget")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The handshake has completed and its published caps are in force."]
    post = [
        "The response's id must be the one this call sent; a mismatched id is a pinned refusal rather than a guess at correlation."
        "A result carrying more than one content item is refused, not truncated: the wire's one-item envelope is a contract, and dropping the rest would silently lose output."
        "The call's own bytes are charged against the stream budget when one exists, before the write, so the refusal lands before an oversize line reaches the pipe."
    ]
    errors = {
        IdMismatch = "The host answered a different id; the refusal names both, since a stale response silently applied is worse than a failed session."
        MalformedResponse = "The line did not decode as a JSON-RPC 2.0 response."
        Tool = "The tool ran and failed; its text is surfaced as the failure, not as an empty result."
        Rpc = "The host refused the call at the protocol layer; the code and message travel with the failure."
    }
    preserves = [ref.invariant("wire-decode-fails-closed")]
}

ael.Operation(ref.component("relate-wire"), "write-rows") {
    interface = ref.interface("mcp-tool-wire")
    title = "Write rows in capped chunks"
    statement = "Turn a phase's rows into the fewest `write_cypher` calls that fit: chunk at the rows-per-statement cap and at the statement byte cap, joining a chunk's rows into the one statement a call carries."
    reads = [ref.component("relate-wire").state("stream-budget")]
    effects = ["io", "blocking", "allocates"]
    pre = ["Every row is already a value the host's `$rows` parameter can take."]
    post = [
        "The rows counted against a chunk are exactly the rows written in it, so a child's progress report and its effect agree."
        "An empty phase writes nothing rather than an empty `UNWIND`."
        "The chunker counts a chunk's framing bytes without serializing it, from one stated constant rather than from two string lengths that were never written."
    ]
    errors = {
        RowTooLarge = "One row's serialized bytes alone fill a call past the statement cap, so no chunking can carry it — refused naming the cap, never truncated."
        StreamTooLarge = "The whole-import budget would be crossed; refused naming the cap and the two remedies, so a legitimate but oversized import fails before the host kills the child mid-call."
    }
    preserves = [ref.invariant("whole-run-cap-is-whole-import-only")]
}

ael.Operation(ref.component("relate-wire"), "charge-stream") {
    title = "Charge a line against the run budget"
    statement = "Add one written or read line's cost to the session's budget, or to nothing when the session is a per-batch one, and refuse when the charge would cross the cap."
    writes = [ref.component("relate-wire").state("stream-budget")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "One construction decides which state exists at all, so a capped session and an uncapped one cannot both be built for one handshake."
        "The state is private and the budget is not `Copy`: only a charge can move it, so the accounting cannot be preset or forked from outside."
        "The one line-cost rule is shared by the host's reader and the child's writer, so both sides count the same bytes for the same line."
    ]
    errors = {
        StreamCapExceeded = "The charge would cross the cap; one typed payload both sides name in their own words."
    }
    preserves = [ref.invariant("whole-run-cap-is-whole-import-only")]
}

ael.Operation(ref.component("relate-wire"), "answer-codec-request") {
    interface = ref.interface("folder-codec-wire")
    title = "Answer one codec request"
    statement = "Decode one request line strictly, require `initialize` on relate-codec/1 to come first and build the codec from the settings it carries, then answer each of the six later methods with the trait's typed result or its typed refusal."
    writes = [ref.component("relate-wire").state("codec-session")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "The wire has no notifications: a line without an id is refused, because the host would wait for an answer that never comes."
        "A codec's own settings arrive only on `initialize`; a codec that refuses them never opens."
    ]
    post = [
        "A refused request ends the session with its JSON-RPC code; a codec's own refusal or failure is answered and the session continues, so one unreadable file does not abandon a checkpoint."
        "An optional method a child does not serve answers `-32601`, which the host reads as that method's empty answer — one spelling, so an older codec keeps working."
        "Every answer is one line under the message cap; an answer that would cross it is refused rather than written in pieces."
    ]
    errors = {
        Malformed = "The line was not JSON-RPC 2.0, or its params did not decode; answered `-32600`/`-32602` with the offending member named."
        ForeignProtocol = "The first request named another protocol; the refusal names both and the session ends."
        CodecRefusal = "A codec's `malformed` or `unsupported` refusal rides a JSON-RPC error whose code names the refusal kind, so the host keeps the kind rather than re-deriving it from text."
        Internal = "A codec failure that is not a refusal answers `-32603`; the session continues."
    }
    preserves = [ref.invariant("codec-session-opens-on-initialize"), ref.invariant("codec-refusal-keeps-its-kind")]
}

ael.Operation(ref.component("relate-wire"), "encode-outgoing-line") {
    title = "Encode and fit one outgoing line"
    statement = "Serialize one record through the kit's one encoder and check the result against the message cap, so a frame that cannot encode or encodes past the cap is a typed refusal rather than a panic or an oversized line."
    effects = { forbids = ["io", "blocking"] }
    post = [
        "Both wire directions and both wire kinds (the mount's MCP records and the codec's relate-codec/1 records) run through the same fit check, so one cap has one spelling."
        "A failed serialization is a typed error, never an `expect` beside a handled form of the same failure."
    ]
    errors = {
        OutgoingLineError = "The record did not encode, or its line exceeds the cap; the caller answers with a JSON-RPC error it can still fit, or ends the session."
    }
    preserves = [ref.invariant("outgoing-line-fit-is-checked")]
}

ael.Operation(ref.component("relate-wire"), "decode-incoming-line") {
    title = "Decode one incoming record"
    statement = "Decode a request or response line with `deny_unknown_fields` strictness, reading a payload the wire knows the type of straight from the line instead of through a whole-message JSON tree."
    effects = ["allocates"]
    post = [
        "An unknown field, a missing `method`, a non-string `jsonrpc` or a foreign protocol version fails loudly naming what it saw — never a skipped message."
        "A response carries exactly one of `result` and `error`; both or neither is a refusal."
        "A large payload never builds a whole-message JSON tree first, so the message cap bounds the decoded value rather than the parse."
    ]
    errors = {
        ParseError = "The line was not valid JSON."
        InvalidRequest = "Valid JSON that is not a request this transport accepts."
        InvalidParams = "The payload did not decode as the method's params."
    }
    preserves = [ref.invariant("wire-decode-fails-closed")]
}

ael.Operation(ref.component("relate-wire"), "resolve-envelope-dir") {
    interface = ref.interface("extension-mount")
    title = "Resolve the envelope's DIR"
    statement = "Resolve the `DIR` positional every first-party child declares: absent means the current directory the host left the child in, and a path that is not a directory is a refusal in the pair's one wording."
    effects = ["io"]
    post = ["The positional's semantics live in one place rather than being re-authored per child, so both importers refuse the same spelling the same way."]
    errors = {
        NotADirectory = "The positional resolved to a file or a missing path; refused with the pair's single wording, which is part of the child's stderr contract."
    }
}

# ---------------------------------------------------------------------------
# Flows.
# ---------------------------------------------------------------------------

ael.Flow("extension-mount-session") {
    mode = "pipeline"
    trigger = ref.component("relate-wire").operation("handshake")
    title = "Extension mount session"
    statement = "A spawned child's whole life: one envelope line, the MCP handshake, then the capped `tools/call` sequence that is the import, ending in a non-zero exit with its text on stderr or a clean zero."
    rationale = "The host owns the store and the child owns only the calls, so the session is also the trust boundary: everything the child can do is one of six tools under caps the handshake published, and everything it can say is on stdout as a record or on stderr as its failure."
    steps = [
        ael.Step(ref.component("relate-wire").operation("resolve-envelope-dir")) { action = "Resolve the envelope's `DIR` positional before anything else: the host spawned the child with no argv and handed it the resolved flags on one line." }
        ael.Step(ref.component("relate-wire").operation("handshake")) { action = "Initialize, require the host's revision, confirm, and adopt the published caps, commit policy and store capacity." }
        ael.Step(ref.component("relate-wire").operation("list-tools")) { action = "The child may list the mount's catalog; the listing is the table's, never a per-child spelling." }
        ael.Step(ref.component("relate-wire").operation("write-rows")) { action = "The child emits its work as capped `write_cypher` and `batch_cypher` calls, charging each line against the run budget when the handshake framed the session as a whole import." }
        ael.Step(ref.component("relate-wire").operation("call-tool")) { action = "The child reports its summary through `report_output`." }
        ael.Step(ref.component("relate-wire").operation("drain-stderr")) { action = "The host drains the child's stderr under its bounded cap as the child exits; a non-zero exit with that text is the one failure channel, rendered under the host's `Error:` line." }
    ]
    effects = ["io", "blocking", "allocates"]
    satisfies = [ref.requirement("agent-reachable")]
    preserves = [ref.invariant("handshake-revision-is-one-fact"), ref.invariant("whole-run-cap-is-whole-import-only")]
}

ael.Flow("codec-child-session") {
    mode = "loop"
    trigger = ref.component("relate-wire").operation("answer-codec-request")
    title = "Folder codec child session"
    statement = "An installed codec child's whole life: one `initialize` on relate-codec/1 builds the codec from the store's settings, then `select`, `decode`, `encode` and `check` alternate for as long as the host keeps the store open."
    rationale = "The host drives a codec the way it drives an in-process one, so the session is a loop over the trait's methods and nothing else. A refusal answers and continues — one unreadable file must not abandon a checkpoint — while a protocol refusal ends the session, because the host has already lost the framing it needs to interpret the answer."
    steps = [
        ael.Step(ref.component("relate-wire").operation("decode-incoming-line")) { action = "Decode the request line strictly, reading the params typed straight from the line rather than through a whole-message JSON tree." }
        ael.Step(ref.component("relate-wire").operation("answer-codec-request")) { action = "Build the codec on the first `initialize`, then answer `select`, `decode`, `encode` and `check`, each answer carrying the codec's state both ways." }
        ael.Step(ref.component("relate-wire").operation("encode-outgoing-line")) { action = "Fit every answer against the message cap before it is written, so an oversized answer is a refusal the host can still read." }
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("codec-session-opens-on-initialize"), ref.invariant("outgoing-line-fit-is-checked")]
}

# ---------------------------------------------------------------------------
# Config — the wire's two closed vocabularies and the framing choice.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-wire"), "mcp-protocol-version") {
    set_at = "compile"
    values = ["2025-06-18"]
    default = "2025-06-18"
    title = "MCP revision this mount serves"
    statement = "The published MCP specification revision whose handshake, `tools/list` and `tools/call` shapes both sides of the mount speak — the same value the package manifest's `protocol` field carries and the `initialize` result's `protocolVersion` answers."
    rationale = "Two protocol facts for one wire is how the retired v1 mount ended up with a `protocol: 1` field that meant nothing to an MCP author. One constant is the manifest's fact and the handshake's fact at once."
}

ael.Config(ref.component("relate-wire"), "codec-protocol") {
    set_at = "compile"
    values = ["relate-codec/1"]
    default = "relate-codec/1"
    title = "Folder codec wire protocol"
    statement = "The protocol string both sides of the folder codec wire name in `initialize`; a codec child answering another value is the host's typed refusal, never a partial load."
    rationale = "relate-codec/1 is the same seven methods, the same exchange types and the same refusal kinds in process and behind a pipe — the wire version is the trait's version, so a codec's identity and its protocol cannot disagree."
}

ael.Config(ref.component("relate-wire"), "commit-policy") {
    set_at = "boot"
    values = ["whole-import", "per-batch"]
    default = "whole-import"
    title = "Import commit framing"
    statement = "Whether the run commits once around the whole import (`whole-import`, retaining every call in one transaction) or as each batch lands (`per-batch`); the handshake publishes it and it alone decides whether a whole-run stream cap applies."
    rationale = "The framing is the manifest's declaration, not the child's guess: the same child kit must charge a cap under one and stream freely under the other, and only the host knows which promise it made the store."
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("bounded-line-read") {
    category = "safety"
    title = "A read costs one byte past its cap, never more"
    statement = "Every bounded read in the kit reads at most `limit + 1` bytes from its source before refusing, buffered or streamed, whole or line at a time; the streaming form checks the cap before writing a chunk, so neither the buffer nor the sink ever holds more than the cap."
    rationale = "A cap that is enforced after the read is not a cap: a hostile or growing source allocates its own size before the refusal. `take(limit + 1)` makes the bound the read itself, so the refusal costs one byte by construction and not by an arithmetic check per chunk."
    scope = [
        ref.component("relate-wire")
        ref.component("relate-fs-to-graph")
        ref.component("relate-git-to-graph")
    ]
}

ael.Invariant("one-tool-table") {
    category = "consistency"
    title = "One table of tools, one spelling each"
    statement = "Every MCP tool's name, description, input schema, annotations and served mounts come from one table; a mount adds a namespace prefix and its own policy and nothing else — no second table, no per-mount description, no parallel refusal string."
    rationale = "The two implementations of the same three tools had different names and different argument keys for one operation. A client that learned one mount's spelling called the other mount's tool with the wrong argument, and nothing in either surface said so."
    scope = [ref.component("relate-wire")]
}

ael.Invariant("wire-decode-fails-closed") {
    category = "safety"
    title = "A wire record is refused whole or accepted whole"
    statement = "Both extension wires decode with unknown fields rejected: a message with an unknown field, a missing `method`, a non-string `jsonrpc`, a foreign protocol version, or a response carrying both or neither of `result` and `error` is refused naming what it saw — never skipped, partially applied, or trimmed to fit."
    rationale = "A lenient reader is how a child silently ignores the one field a newer host added to narrow its behaviour, and how a half-decoded response is applied as if it were complete. Fail-closed costs a loud session end instead of a quiet wrong graph."
    scope = [ref.component("relate-wire")]
}

ael.Invariant("handshake-revision-is-one-fact") {
    category = "consistency"
    title = "The manifest protocol and the handshake revision are one value"
    statement = "The MCP revision a package manifest's `protocol` field names, the value the child requires in the `initialize` result, and the `protocolVersion` the host answers are all one constant; a mismatch is the mount's usage refusal naming both revisions, never a partial load."
    rationale = "A manifest field that names a wire number the handshake never mentions is a field no author can act on. One value means a package either speaks this host's wire or is refused before it runs."
    scope = [ref.component("relate-wire")]
}

ael.Invariant("whole-run-cap-is-whole-import-only") {
    category = "budget"
    title = "The whole-run cap bounds the framing that retains the run"
    statement = "A session's request stream answers to the whole-run byte cap only under `whole-import` framing; under `per-batch` no whole-run budget exists, and the session's bounds are the per-call caps and the store's live-graph limit."
    rationale = "The cap exists because whole-import framing retains every call in one transaction until its single commit. A per-batch import commits as it goes and holds nothing, so charging it the same cap refuses a long legitimate import for streaming exactly as it should."
    scope = [ref.component("relate-wire")]
    when = [ael.ConfigGate { config = ref.component("relate-wire").config("commit-policy"), any_of = ["whole-import"] }]
}

ael.Invariant("codec-session-opens-on-initialize") {
    category = "safety"
    title = "A codec is built by initialize and by nothing else"
    statement = "A codec child answers exactly one `initialize`, first, and builds its codec from the settings that request carries; any other method before it, a second `initialize`, or an `initialize` naming another protocol ends the session instead of answering."
    rationale = "A codec's settings are what the store declared, and answering a decode before them would decode against defaults the store never chose — a checkpoint written through a codec nobody configured."
    scope = [ref.component("relate-wire")]
}

ael.Invariant("codec-refusal-keeps-its-kind") {
    category = "consistency"
    title = "A codec's refusal kind survives the wire"
    statement = "A codec's `malformed` or `unsupported` refusal crosses the wire as a JSON-RPC error whose code names that kind, and a transport failure crosses as a wire failure; the host never re-derives a refusal's kind from its text."
    rationale = "The engine's error class decides whether a user sees 'this file is broken' or 'this graph cannot be expressed' — two different fixes. Reconstructing that from wording makes one reworded message a change in the engine's typed error."
    scope = [ref.component("relate-wire"), ref.component("relate-storage-codec-structured")]
}

ael.Invariant("outgoing-line-fit-is-checked") {
    category = "safety"
    title = "A written line either encodes under the cap or is a typed refusal"
    statement = "Every line both wires write goes through one encoder that checks the message cap; a record that does not serialize, or whose line exceeds the cap, is a typed error the caller answers with a refusal it can still fit — never a panic, never a truncated or oversized line."
    rationale = "A host that writes an oversized answer has already lost: the other side refuses mid-record and the session desynchronises. Checking before the write turns an unrecoverable framing failure into a JSON-RPC error that still fits."
    scope = [ref.component("relate-wire")]
}

ael.Invariant("deadline-read-never-stalls-the-host") {
    category = "liveness"
    title = "A silent child is a deadline, not a hang"
    statement = "The mount's record read runs on its own thread, so a child that holds its pipes and writes nothing produces the caller's deadline — never a blocked host — and the session kills the child without joining that read."
    rationale = "A child is a process the host does not control. Reading its pipe inline makes every handshake, every `check` stage and every shutdown a potential indefinite wait inside a product binary that has nothing else to do."
    scope = [ref.component("relate-wire")]
}

# ---------------------------------------------------------------------------
# Assumptions.
# ---------------------------------------------------------------------------

ael.Assumption("child-stdio-is-line-delimited") {
    title = "A child's stdio is a private, line-delimited byte stream"
    statement = "The pipes the host gives a child carry only that child's writes, no other writer shares them, and a `\\n` on the stream ends exactly one record."
    if_broken = "A capped line read would refuse or mis-split records it should admit, and the kit's whole decoding story — one record per line, fail-closed — would be a guess about framing rather than a fact."
}

ael.Assumption("a-killed-child-reaches-eof") {
    title = "A killed child's pipes reach end-of-stream"
    statement = "Once the host terminates a child, that child's stdout and stderr eventually report end-of-stream rather than blocking forever on a read."
    if_broken = "A reader thread parked on a dead child's pipe is never released, and a session that failed on its deadline leaks that thread for the life of the process."
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("wire-kit-is-the-child-visible-half") {
    title = "The shared half is the child-visible half"
    statement = "`relate-wire` holds exactly what both sides of a pipe need and no host execution: the bounded reads, the caps, the tool table, the MCP records, the child client kit and the codec wire. Spawning, the request envelope, tool dispatch against a `Connection`, the commit framing and the exit classification stay in the host surface that owns the store."
    rationale = "A child links this crate, so anything here is code an installed package runs. Put host execution in it and the crate stops being engine-free — which is also why it is the one extensions-group member a surface may link on the product path."
    governs = [
        ref.component("relate-wire")
        ref.interface("extension-mount")
        ref.interface("mcp-tool-wire")
        ref.interface("folder-codec-wire")
    ]
    motivated_by = [ref.constraint("dependency-groups")]
    rejected_alternatives = {
        "host-side-kit-in-the-cli" = "The kit began in the CLI and the importers' own emission logic forked from it; a file reader's cap and the host's cap drifted, and a child could not be built against the host's records at all."
        "per-child-emission-logic" = "Two importer children, a game and an idea store each writing their own `tools/call` frames meant four spellings of the handshake and four places a cap could be forgotten. A third-party child still needs none of it — the wire is printable JSON-RPC."
        "engine-linked-tool-bodies" = "Putting the tool bodies in the kit would make a Database reachable from every child. They live once in the MCP surface, which both mounts call."
        "host-execution-in-the-kit" = "Moving spawn and dispatch here would drag a surface into the crate every child links, and would give an installed package the store handle the mount's envelope withholds."
    }
}

ael.Decision("codec-wire-reuses-the-mounts-jsonrpc") {
    title = "The codec wire reuses the mount's JSON-RPC records"
    statement = "The folder codec wire speaks the same JSON-RPC 2.0 request/response records, strict decode and base error codes as the extension mount, in its own module beside them; a codec's refusals add two application codes that name the refusal kind."
    rationale = "Two line-framed JSON-RPC dialects in one repository is two decoders, two error tables and two sets of tests for one framing. What differs between the wires is the method table and the payload types, and those live in one module each."
    governs = [
        ref.component("relate-wire")
        ref.interface("folder-codec-wire")
        ref.interface("mcp-tool-wire")
    ]
    rejected_alternatives = {
        "codec-wire-its-own-framing" = "A length-prefixed or NDJSON codec framing would need its own bounded read and its own refusal vocabulary, and an installed codec could then not share one record reader with the mount it ships beside."
        "codec-refusal-as-plain-error-text" = "Answering every codec failure with one generic error code forces the host to parse the message to learn `malformed` from `unsupported`, which is exactly the stringly-typed discrimination the engine's typed errors exist to end."
        "codec-wire-versioned-by-the-trait" = "Dropping the protocol string and inferring compatibility from the trait would make an older child silently answer methods it does not implement; `-32601` is the one signal the host can act on."
    }
}

ael.Decision("tool-catalog-in-the-wire-kit") {
    title = "The tool catalog lives in the wire kit, the tool bodies in the MCP surface"
    statement = "The names, descriptions, schemas, annotations and served-mount rows of every Relate MCP tool are one `const` table in the wire kit; the implementations that execute them are one set in the MCP surface, which both the extension host and the product server call."
    rationale = "The table is what a child lists and what a client reads on connect, so the child-visible crate has to own it. The bodies need a `Connection`, so they cannot. Splitting by what a caller links rather than by what a tool does keeps each half in exactly one home."
    governs = [ref.component("relate-wire"), ref.component("relate-wire").state("tool-table"), ref.interface("mcp-tool-wire")]
    rejected_alternatives = {
        "one-table-per-mount" = "The two mounts' own tables drifted on names and argument keys for the same operation, and a rename was two edits that could disagree."
        "tool-bodies-behind-a-wire-kit-feature" = "A feature gate would still compile the bodies' engine reach into the crate a child links, and a child needs no tool implementation — it only calls them."
    }
}

ael.Decision("children-link-the-wire-kit-and-leaf-crates-only") {
    title = "A first-party child links the kit and engine leaves, nothing else"
    statement = "Every child under `extensions/` takes normal and build dependencies on the kit and the engine's leaf crates only. Three of them reach `relate-core` for the temporal parser and one reaches `relate-markdown` for the YAML scalar toolkit; none reaches the `Database`, the executor, the storage toolkit, a surface or a testing crate."
    rationale = "A child that could open a store would not need the mount, and the envelope's whole point — the host owns the store, the child's only power is the calls it makes — would become a convention. The group rule makes the trust shape a compile error."
    governs = [
        ref.component("relate-wire")
        ref.component("relate-fs-to-graph")
        ref.component("relate-git-to-graph")
        ref.component("relate-dungeon")
        ref.component("relate-ideas")
        ref.component("relate-codec-yaml")
        ref.component("relate-storage-codec-structured")
    ]
    motivated_by = [ref.constraint("dependency-groups"), ref.constraint("engine-leaf-purity")]
    rejected_alternatives = {
        "importer-inside-the-cli" = "The compiled-in importer put a store walker in the product binary, so every user shipped a directory walker and the `lab` command namespace that existed only to reach it."
        "child-links-relate-database" = "A child holding a `Database` could open, query and checkpoint the store the host owns, which turns the mount into an advisory wrapper around a second writer."
        "child-vendors-its-own-caps" = "Before the kit moved out of the CLI each child had its own row and byte caps; a fix to one left the other refusing at a different size for the same call."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-wire")) {
    owns = [impl.glob("extensions/relate-wire/**")]
    code = [
        impl.symbol("MAX_STATEMENT_BYTES")
        impl.symbol("MAX_ROWS_PER_STATEMENT")
        impl.symbol("MAX_STATEMENTS")
        impl.symbol("MAX_STREAM_BYTES")
        impl.symbol("WHOLE_IMPORT")
        impl.symbol("PER_BATCH")
        impl.symbol("MCP_PROTOCOL_VERSION")
        impl.symbol("CODEC_PROTOCOL")
        impl.symbol("TOOL_TABLE")
        impl.symbol("read_capped")
        impl.symbol("read_line_capped")
        impl.symbol("DeadlineReader")
        impl.symbol("drain_stderr")
        impl.symbol("write_line")
        impl.symbol("StreamBudget")
        impl.symbol("McpChild")
        impl.symbol("McpChildError")
        impl.symbol("serve", file = "extensions/relate-wire/src/codec/session.rs")
        impl.symbol("Session")
        impl.symbol("request_bytes_cap")
        impl.symbol("Capacity")
    ]
}

impl.Bind(ref.component("relate-wire").state("tool-table")) {
    code = [impl.symbol("TOOL_TABLE"), impl.symbol("tools_for")]
    verified_by = [
        impl.symbol("the_shared_tool_vocabulary_is_spelled_once")
        impl.symbol("each_mount_lists_its_own_rows")
    ]
}

impl.Bind(ref.component("relate-wire").state("stream-budget")) {
    code = [
        impl.symbol("StreamBudget")
        impl.symbol("StreamBudget::charge_written_line", file = "extensions/relate-wire/src/mcp/budget.rs")
        impl.symbol("StreamBudget::charge_read_line", file = "extensions/relate-wire/src/mcp/budget.rs")
    ]
    verified_by = [
        impl.symbol("a_whole_import_child_refuses_past_the_published_stream_cap")
        impl.symbol("a_per_batch_child_streams_past_the_published_stream_cap")
    ]
}

impl.Bind(ref.component("relate-wire").state("codec-session")) {
    code = [impl.symbol("Session")]
    verified_by = [
        impl.symbol("a_request_before_initialize_or_a_foreign_protocol_ends_the_session")
        impl.symbol("settings_the_codec_refuses_end_the_session_typed")
    ]
}

impl.Bind(ref.component("relate-wire").operation("read-capped")) {
    code = [impl.symbol("read_capped"), impl.symbol("read_capped_into")]
    verified_by = [
        impl.symbol("a_zero_cap_accepts_only_an_empty_source")
        impl.symbol("the_streaming_refusal_costs_one_byte_past_the_cap")
        impl.symbol("a_max_shaped_cap_does_not_overflow_the_bound")
        impl.symbol("an_interrupted_read_is_retried_not_surfaced")
        impl.symbol("propagates_io_errors_unchanged")
    ]
}

impl.Bind(ref.component("relate-wire").operation("read-line-capped")) {
    code = [impl.symbol("read_line_capped")]
    verified_by = [
        impl.symbol("a_line_reports_the_byte_past_the_cap")
        impl.symbol("reads_a_line_at_the_cap_whole")
        impl.symbol("a_final_line_the_source_never_terminated_is_a_line")
        impl.symbol("a_source_that_ended_before_the_next_line_is_eof")
    ]
}

impl.Bind(ref.component("relate-wire").operation("deadline-read")) {
    code = [
        impl.symbol("DeadlineReader")
        impl.symbol("DeadlineReader::next", file = "extensions/relate-wire/src/read_cap.rs")
        impl.symbol("DeadlineReader::next_blocked", file = "extensions/relate-wire/src/read_cap.rs")
    ]
    verified_by = [
        impl.symbol("a_silent_source_is_the_deadline_not_a_hang")
        impl.symbol("the_deadline_reader_reports_a_line_over_the_cap")
        impl.symbol("streams_one_line_per_call")
    ]
}

impl.Bind(ref.component("relate-wire").operation("drain-stderr")) {
    code = [impl.symbol("drain_stderr"), impl.symbol("STDERR_DRAIN_CAP")]
    verified_by = [
        impl.symbol("stderr_drain_bounds_memory_but_reads_to_eof")
        impl.symbol("the_truncation_marker_states_the_cap_it_enforces")
        impl.symbol("a_drain_io_error_propagates_unchanged")
    ]
}

impl.Bind(ref.component("relate-wire").operation("write-line")) {
    code = [impl.symbol("write_line")]
}

impl.Bind(ref.component("relate-wire").operation("list-tools")) {
    code = [impl.symbol("tools_list"), impl.symbol("tools_for"), impl.symbol("extension_tools_list")]
    verified_by = [
        impl.symbol("the_extension_catalog_is_the_mounts_five")
        impl.symbol("a_prefixed_catalog_prefixes_every_name")
    ]
}

impl.Bind(ref.component("relate-wire").operation("handshake")) {
    code = [impl.symbol("McpChild::start", file = "extensions/relate-wire/src/mcp/child.rs"), impl.symbol("ServerFacts"), impl.symbol("CommitFacts")]
    verified_by = [
        impl.symbol("the_child_reads_the_envelope_then_initializes_and_calls")
        impl.symbol("a_protocol_mismatch_is_a_pinned_refusal")
        impl.symbol("a_missing_envelope_is_a_pinned_refusal")
        impl.symbol("the_server_facts_decode_the_initialize_result")
        impl.symbol("the_capacity_triple_bounds_an_unlimited_store_with_u64_max")
    ]
}

impl.Bind(ref.component("relate-wire").operation("call-tool")) {
    code = [impl.symbol("McpChild::call", file = "extensions/relate-wire/src/mcp/child.rs"), impl.symbol("McpChildError")]
    verified_by = [
        impl.symbol("an_id_mismatch_is_a_pinned_refusal")
        impl.symbol("a_tool_error_surfaces_its_text")
        impl.symbol("a_second_content_item_is_refused_not_dropped")
        impl.symbol("the_tool_result_round_trips_through_the_typed_decode")
    ]
}

impl.Bind(ref.component("relate-wire").operation("write-rows")) {
    code = [impl.symbol("McpChild::write_rows", file = "extensions/relate-wire/src/mcp/child.rs")]
    verified_by = [
        impl.symbol("write_rows_chunks_at_the_row_cap")
        impl.symbol("a_single_row_over_the_statement_cap_refuses")
        impl.symbol("write_rows_writes_nothing_for_an_empty_phase")
        impl.symbol("the_counted_chunk_is_the_written_chunk")
    ]
}

impl.Bind(ref.component("relate-wire").operation("charge-stream")) {
    code = [
        impl.symbol("StreamBudget::charge_written_line", file = "extensions/relate-wire/src/mcp/budget.rs")
        impl.symbol("StreamBudget::charge_read_line", file = "extensions/relate-wire/src/mcp/budget.rs")
    ]
    verified_by = [impl.symbol("the_counted_chunk_is_the_written_chunk")]
}

impl.Bind(ref.component("relate-wire").operation("answer-codec-request")) {
    code = [
        impl.symbol("answer")
        impl.symbol("CodecRequest")
        impl.symbol("CodecMethod")
        impl.symbol("MAX_CODEC_MESSAGE_BYTES")
        impl.symbol("MAX_CODEC_ANSWER_VALUES")
    ]
    verified_by = [
        impl.symbol("a_session_answers_every_method_with_its_typed_result")
        impl.symbol("malformed_and_idless_lines_are_refused")
        impl.symbol("a_refusal_ends_the_session_with_its_code")
        impl.symbol("a_codec_refusal_reaches_the_host_typed_and_the_session_continues")
        impl.symbol("a_codec_failure_answers_an_internal_error_and_the_session_continues")
        impl.symbol("codec_error_codes_are_one_table")
        impl.symbol("the_message_cap_bounds_both_directions")
        impl.symbol("a_dense_answer_past_the_value_budget_is_refused_before_decoding")
    ]
}

impl.Bind(ref.component("relate-wire").operation("encode-outgoing-line")) {
    code = [impl.symbol("OutgoingLineError"), impl.symbol("CodecRequest::to_line", file = "extensions/relate-wire/src/codec.rs")]
    verified_by = [
        impl.symbol("an_outgoing_line_is_typed_when_it_cannot_encode_or_is_past_the_cap")
        impl.symbol("an_oversized_codec_refusal_answers_a_capped_refusal")
        impl.symbol("an_oversized_session_refusal_keeps_its_code_under_the_cap")
    ]
}

impl.Bind(ref.component("relate-wire").operation("decode-incoming-line")) {
    code = [
        impl.symbol("decode_request")
        impl.symbol("Request")
        impl.symbol("Response")
        impl.symbol("RequestError")
    ]
    verified_by = [
        impl.symbol("a_request_decodes_strictly_and_correlates_its_id")
        impl.symbol("a_request_without_the_jsonrpc_member_is_refused_with_the_pinned_text")
        impl.symbol("a_response_enforces_exactly_one_outcome")
        impl.symbol("the_host_refuses_a_foreign_id_a_foreign_protocol_and_a_wrong_shape")
    ]
}

impl.Bind(ref.component("relate-wire").operation("resolve-envelope-dir")) {
    code = [impl.symbol("resolve_dir")]
    verified_by = [impl.symbol("a_directory_resolves_and_a_non_directory_refuses")]
}

impl.Bind(ref.invariant("bounded-line-read")) {
    verified_by = [
        impl.symbol("the_streaming_refusal_costs_one_byte_past_the_cap")
        impl.symbol("a_line_reports_the_byte_past_the_cap")
    ]
}

impl.Bind(ref.invariant("one-tool-table")) {
    verified_by = [impl.symbol("the_shared_tool_vocabulary_is_spelled_once")]
}

impl.Bind(ref.invariant("wire-decode-fails-closed")) {
    verified_by = [
        impl.symbol("a_request_decodes_strictly_and_correlates_its_id")
        impl.symbol("a_response_enforces_exactly_one_outcome")
    ]
}

impl.Bind(ref.invariant("handshake-revision-is-one-fact")) {
    verified_by = [
        impl.symbol("a_protocol_mismatch_is_a_pinned_refusal")
        impl.symbol("the_server_facts_spell_the_mcp_handshake")
    ]
}

impl.Bind(ref.invariant("whole-run-cap-is-whole-import-only")) {
    verified_by = [
        impl.symbol("a_whole_import_child_refuses_past_the_published_stream_cap")
        impl.symbol("a_per_batch_child_streams_past_the_published_stream_cap")
    ]
}

impl.Bind(ref.invariant("codec-session-opens-on-initialize")) {
    verified_by = [impl.symbol("a_request_before_initialize_or_a_foreign_protocol_ends_the_session")]
}

impl.Bind(ref.invariant("codec-refusal-keeps-its-kind")) {
    verified_by = [
        impl.symbol("a_wire_failure_is_a_folder_codec_failure_keeping_a_refusal_typed")
        impl.symbol("codec_error_codes_are_one_table")
    ]
}

impl.Bind(ref.invariant("outgoing-line-fit-is-checked")) {
    verified_by = [impl.symbol("an_outgoing_line_is_typed_when_it_cannot_encode_or_is_past_the_cap")]
}

impl.Bind(ref.invariant("deadline-read-never-stalls-the-host")) {
    verified_by = [impl.symbol("a_silent_source_is_the_deadline_not_a_hang")]
}
