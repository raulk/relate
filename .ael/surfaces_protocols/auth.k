# Network authentication — relate-auth.
#
# Engine-neutral by design: Bolt HELLO/LOGON and every HTTP surface check
# their credential through this crate, so the comparison is constant-time
# and the challenge, realm and failure recipes are stated once.

import ael
import ael.impl
import ael.ref

ael.Component("relate-auth") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Network authentication"
    statement = "The shared credential story for the network surfaces: the resolved auth mode (none, one preset basic credential, or a host-supplied authenticator), the flag/environment/generated-token resolution, the RFC 7617 header parse, the constant-time check, the one 401/502 failure recipe and realm, and the transaction-owner resolution the managed-transaction registry binds."
    rationale = "Authentication is the one thing every network surface must agree on and the one thing a per-surface copy gets subtly wrong — a short-circuiting comparison, a second realm, a generated token one listener writes and another never finds."
    uses = [
        ael.Use(ref.component("relate-storage")) { purpose = "Classifies a store URI to its local path, so the generated token file is a sibling of a directory or a bundle and never a mis-pathed file for a remote scheme." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-bolt")) { reason = "The credential check is called by a surface, never aware of one: a Bolt type here would make the shared check moot for every other surface.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-http")) { reason = "An HTTP reply type here would move the failure recipe into the check; the recipe is returned as data so Bolt's FAILURE and MCP's 401 render the same decision.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-mcp")) { reason = "The MCP transport consumes this crate; a dependency upward would make the agent surface a build requirement of Bolt's auth check.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("database")) { reason = "Authentication decides whether a caller may reach the store, never what the store holds; reaching the engine from here would put a store handle in the credential check.", per = [ref.constraint("dependency-groups")] }
    ]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-auth"), "auth-config") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "resolved once at startup and never mutated: the same answer for the process's lifetime"
    title = "Resolved auth mode"
    statement = "The credential story the process started with — none, one preset basic credential, or a host-supplied authenticator — shared by every listener so one process has one answer to 'is this caller authenticated'."
    preserves = [ref.invariant("auth-comparison-is-constant-time")]
}

ael.State(ref.component("relate-auth"), "generated-token") {
    form = "store"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    phases = ["absent", "persisted", "loaded", "unconfigured"]
    transitions = [
        ael.Transition {
            from = "absent"
            to = "persisted"
            via = [ref.component("relate-auth").operation("generate-token")]
            condition = "no preset credential was supplied and the store URI is a persistent path"
        }
        ael.Transition {
            from = "absent"
            to = "loaded"
            via = [ref.component("relate-auth").operation("resolve-credential")]
            condition = "a sibling token file already exists and parses as user:password"
        }
        ael.Transition {
            from = "absent"
            to = "unconfigured"
            via = [ref.component("relate-auth").operation("resolve-credential")]
            condition = "the store is in memory, so there is no sibling file and the token is fresh per start"
        }
    ]
    title = "Generated token file"
    statement = "The `<store path>.auth-token` sibling holding the generated `user:password` line, created owner-only and published by rename, written once per persistent store and reused on the next start; a memory store has no such file."
    rationale = "A server that can be reached from the network must not be reachable without a credential, and the token has to survive a restart or every client reconnects with a stale one. It is a sibling, never inside the store, because the engine rejects a storage directory holding foreign files."
    preserves = [ref.invariant("auth-token-is-owner-only-and-atomic"), ref.invariant("auth-generated-token-is-fresh")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-auth"), "auth-source") {
    set_at = "boot"
    values = ["flag", "env", "generated"]
    default = "generated"
    title = "Credential source"
    statement = "Which of the three additive sources supplied the credential: the `--auth` flag, the `RELATE_AUTH` environment variable, or a generated token. The order is fixed — a preset always wins — so the source is a fact about the run, and the generated arm is the only one that touches the filesystem."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-auth"), "resolve-credential") {
    title = "Resolve the credential"
    statement = "Resolves the auth configuration through the fixed order — `--auth` flag, then `RELATE_AUTH`, then a generated token — and returns it with the startup banner lines describing the outcome, so the caller prints and the resolution stays testable."
    writes = [ref.component("relate-auth").state("auth-config")]
    reads = [ref.component("relate-auth").state("generated-token")]
    effects = ["io"]
    pre = ["The environment value is passed in by the binary's edge, not read here, so the resolution is a pure function of its inputs."]
    post = [
        "A preset (flag or environment) is used verbatim and the filesystem is not touched at all."
        "`none` disables authentication; a present-but-malformed value (no colon, an empty side) is a loud startup error, never a silent fallback to a generated token."
        "A blank environment value counts as omitted."
        "The banner lines name the source, redact the password, and print the generated token once so an operator can read it from the log."
    ]
    errors = {
        MalformedPreset = "Returned naming the source (`--auth` or `RELATE_AUTH`) and the expected `user:password` or `none` form."
        NonUtf8Environment = "A present-but-non-UTF-8 `RELATE_AUTH` is malformed input, not 'unset' — reported rather than silently generating a different credential."
        MalformedTokenFile = "A sibling token file that does not parse is a loud error, so a half-written or hand-edited file cannot silently become a fresh credential."
    }
    preserves = [ref.invariant("auth-misconfiguration-is-loud")]
}

ael.Operation(ref.component("relate-auth"), "generate-token") {
    title = "Generate and persist a token"
    statement = "Draws a 128-bit random password, pairs it with the fixed user, writes it to the store's sibling token file owner-only and atomically, and returns it with the banner line that prints it."
    writes = [ref.component("relate-auth").state("generated-token")]
    effects = ["io", "allocates"]
    pre = ["No `--auth` flag and no `RELATE_AUTH` value were supplied."]
    post = [
        "The file's mode is owner-only at creation — there is no create-then-chmod window — and the publish is a rename, so a partial write never becomes half a token."
        "A persistent store reuses the token file on the next start; a memory store generates a fresh token per start, because there is no path to make a sibling of."
        "A remote store URI is an error rather than a silently mis-pathed token file."
    ]
    errors = {
        RemoteStoreUri = "The URI names a remote scheme, so there is no local sibling to write; refused instead of writing a token somewhere unrelated."
        Io = "The token could not be staged or published; refused, because starting without a persisted credential would let the next restart invalidate every client."
    }
    preserves = [ref.invariant("auth-token-is-owner-only-and-atomic"), ref.invariant("auth-generated-token-is-fresh")]
}

ael.Operation(ref.component("relate-auth"), "check-credential") {
    interface = ref.interface("bolt-wire")
    title = "Check a principal and credential"
    statement = "Answers whether a principal and credential pair is accepted — Bolt's HELLO auth token and its 5.x LOGON password both arrive this way — under whichever mode was resolved."
    reads = [ref.component("relate-auth").state("auth-config")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "The preset comparison runs in constant time with respect to both the content and the length of the presented value."
        "`none` accepts any credential, including none, which is the explicit opt-out and never a default."
    ]
    preserves = [ref.invariant("auth-comparison-is-constant-time")]
}

ael.Operation(ref.component("relate-auth"), "check-authorization") {
    interface = ref.interface("http-query-api")
    title = "Check an Authorization header"
    statement = "Parses an RFC 7617 `Authorization: Basic` header and answers the shared decision — accepted, rejected, or the check could not be completed — which every HTTP surface renders through the one failure recipe."
    reads = [ref.component("relate-auth").state("auth-config")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "A rejected credential answers 401 with the shared realm challenge; an incomplete check answers 502 and deliberately does not challenge, because retrying the same credential cannot help."
        "The challenge header name, realm and both body messages are this crate's single declarations; a surface adds none."
    ]
    errors = {
        Rejected = "The credential is absent or not accepted. HTTP answers 401 with `WWW-Authenticate: Basic realm=\"relate\"`."
        Unavailable = "The check could not be completed (a host-supplied authenticator failed). HTTP answers 502 with the shared message and no challenge."
    }
    preserves = [ref.invariant("auth-comparison-is-constant-time")]
}

ael.Operation(ref.component("relate-auth"), "resolve-transaction-owner") {
    interface = ref.interface("http-query-api")
    title = "Resolve the transaction owner"
    statement = "Derives the opaque caller id a managed transaction is bound to, from the credential the check just accepted, and asks a host-supplied authenticator for an owner header only when it declares one."
    reads = [ref.component("relate-auth").state("auth-config")]
    effects = { forbids = ["io", "blocking"] }
    pre = ["The credential has already been accepted by the same request's check; the owner is never resolved for an unverified caller."]
    post = [
        "The owner is derived from the accepted credential. A header value is returned only for a host authenticator that declares the header, and only a host may declare it: a client-choosable header must never become the owner, or one caller could open, run and roll back another's transaction."
        "`Ok(None)` records no owner, which is the unscoped mode, not the empty-string owner."
        "The owner is an opaque caller id, never an engine principal."
    ]
    errors = {
        Rejected = "The credential the owner would be derived from is not accepted."
        Unavailable = "The owner could not be resolved; the request fails as an incomplete check rather than falling back to no owner."
    }
}

# ---------------------------------------------------------------------------
# Flow
# ---------------------------------------------------------------------------

ael.Flow("auth-startup-resolution") {
    mode = "pipeline"
    title = "Startup credential resolution"
    statement = "The one start-up order: read the environment at the binary's edge, resolve flag → environment → generated, persist or load the sibling token when the generated arm applies, print the banner lines, then hand the immutable configuration to every listener the process starts."
    steps = [
        "The binary's edge reads `RELATE_AUTH` (a non-UTF-8 value is an error, not 'unset')."
        ref.component("relate-auth").operation("resolve-credential")
        ael.Step(ref.component("relate-auth").operation("generate-token")) { action = "only on the generated arm: the token is drawn, persisted owner-only, and acknowledged on the banner" }
        "The banner lines are printed and the password is redacted everywhere it is not the generated token itself."
        "Every listener the process starts shares the one resolved configuration; no surface resolves its own."
    ]
    effects = ["io", "allocates"]
    preserves = [ref.invariant("auth-misconfiguration-is-loud"), ref.invariant("auth-token-is-owner-only-and-atomic")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("auth-comparison-is-constant-time") {
    category = "security"
    title = "Credential comparison is constant-time"
    statement = "A presented credential is compared against the preset by hashing both sides to a fixed 32 bytes and folding the whole digest, so neither the position of the first mismatch nor the length of the presented value is observable from the timing."
    rationale = "A short-circuiting comparison leaks the first mismatching byte and a variable-length loop leaks the secret's length; against a network surface that is an oracle, not a nuisance."
    scope = [ref.component("relate-auth")]
}

ael.Invariant("auth-misconfiguration-is-loud") {
    category = "security"
    title = "A misconfiguration stops the server, it never degrades it"
    statement = "A present-but-malformed credential value, a non-UTF-8 environment value and a malformed or unreadable token file are each a startup error that names its source; none of them falls back to an unauthenticated or freshly-generated server."
    rationale = "Falling back from a value the operator set is how a server the operator believes is authenticated runs open, and it is the one failure mode nobody looks for because the banner says something plausible."
    scope = [ref.component("relate-auth")]
}

ael.Invariant("auth-token-is-owner-only-and-atomic") {
    category = "security"
    title = "The generated token file is owner-only and atomically published"
    statement = "The token file is created with owner-only permissions at creation time, written through a staging file in the same directory, and published by rename, so it is never readable by another account and never exists half-written; its path is always the store's sibling and `:memory:` has none."
    rationale = "A token that is world-readable for the microseconds between create and chmod is a token that is already out, and a half-written file that parses as `user:` with an empty password is worse than no file."
    scope = [ref.component("relate-auth")]
}

ael.Invariant("auth-generated-token-is-fresh") {
    category = "security"
    title = "A generated token is unpredictable and survives a restart on purpose"
    statement = "The generated password is 128 bits from the platform's cryptographic source, never derived from the store path, the host or the clock; a persistent store reuses its persisted token across restarts and a memory store draws a fresh one per start."
    rationale = "A token derived from something an attacker can guess is a fixed credential with extra steps; and a token that changed on every restart of a persistent store would invalidate every client at every deploy."
    scope = [ref.component("relate-auth")]
    when = [
        ael.ConfigGate { config = ref.component("relate-auth").config("auth-source"), any_of = ["generated"] }
    ]
}

# ---------------------------------------------------------------------------
# Decision
# ---------------------------------------------------------------------------

ael.Decision("auth-is-generated-not-open-by-default") {
    title = "An unconfigured server generates a credential"
    statement = "A network surface with no `--auth` flag and no `RELATE_AUTH` value does not run open: it draws a random token, persists it as the store's sibling, and prints it once at startup."
    rationale = "The two alternatives both fail the install-time user: running open is a listening server anyone on the network can write to, and refusing to start makes the first run of every container and every `relate serve` a credential-setup exercise before anything works. Generating one secret and printing it once is the only option that is both safe by default and usable with no configuration."
    governs = [
        ref.component("relate-auth")
        ref.component("relate-auth").operation("resolve-credential")
        ref.component("relate-auth").state("generated-token")
        ref.requirement("agent-reachable")
    ]
    rejected_alternatives = {
        "open-by-default" = "A listening Bolt or HTTP port with no credential is a write-capable endpoint on whatever network the host is on; the default would be safe only on a loopback bind, and the product's containers bind wider than that."
        "refuse-to-start-without-a-credential" = "Every first run then needs a setup step before a client can connect, and a container that exits on start is indistinguishable from a broken image."
        "environment-only" = "An environment-only credential cannot be printed back to the operator and dies with the container's environment, so a restarted store invalidates clients with no recoverable path."
        "generate-per-start-always" = "A token that changes on every start of a persistent store means every restart breaks every configured client, which trains operators to disable auth."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-auth")) {
    owns = [impl.glob("surfaces/relate-auth/**")]
    code = [
        impl.symbol("AuthConfig", purpose = "The one resolved credential story every surface consults.")
        impl.symbol("ct_eq", purpose = "The constant-time comparison, the security invariant's whole implementation.")
        impl.symbol("token_path", purpose = "The one owner of the sibling-token-path fact.")
        impl.symbol("basic_challenge", purpose = "The one challenge-header constructor, so no surface spells a realm.")
    ]
}

impl.Bind(ref.component("relate-auth").state("auth-config")) {
    code = [impl.symbol("AuthConfig::is_enabled", purpose = "Whether the resolved mode checks a credential at all.")]
}

impl.Bind(ref.component("relate-auth").state("generated-token")) {
    code = [
        impl.symbol("read_persisted", purpose = "The reuse half: a persistent store's token is read back, never regenerated.")
        impl.symbol("write_token", purpose = "The owner-only staging and atomic publish.")
    ]
}

impl.Bind(ref.component("relate-auth").operation("resolve-credential")) {
    code = [impl.symbol("resolve", purpose = "The fixed flag → environment → generated order.")]
}

impl.Bind(ref.component("relate-auth").operation("generate-token")) {
    code = [impl.symbol("generate", purpose = "The 128-bit draw, undated and underived.")]
}

impl.Bind(ref.component("relate-auth").operation("check-credential")) {
    code = [impl.symbol("AuthConfig::check")]
}

impl.Bind(ref.component("relate-auth").operation("check-authorization")) {
    code = [
        impl.symbol("AuthConfig::check_authorization")
        impl.symbol("AuthConfig::http_failure", purpose = "The one 401/502 recipe and its challenge decision.")
        impl.symbol("parse_basic_header")
    ]
}

impl.Bind(ref.component("relate-auth").operation("resolve-transaction-owner")) {
    code = [impl.symbol("AuthConfig::transaction_owner", purpose = "The owner derivation, with the trusted-proxy rule stated on the trait.")]
}

impl.Bind(ref.invariant("auth-comparison-is-constant-time")) {
    verified_by = [impl.symbol("ct_eq_is_exact_regardless_of_length_or_content")]
}

impl.Bind(ref.invariant("auth-misconfiguration-is-loud")) {
    verified_by = [
        impl.symbol("parse_none_and_credential_forms")
        impl.symbol("malformed_persisted_token_is_a_loud_error")
        impl.symbol("env_string_is_loud_on_non_utf8_and_quiet_when_unset")
        impl.symbol("malformed_auth_flags_are_startup_errors", purpose = "End to end: a malformed flag stops the server instead of starting it open.")
    ]
}

impl.Bind(ref.invariant("auth-token-is-owner-only-and-atomic")) {
    verified_by = [
        impl.symbol("token_path_forms")
        impl.symbol("generated_tokens_persist_and_reuse_for_persistent_uris")
    ]
}

impl.Bind(ref.invariant("auth-generated-token-is-fresh")) {
    verified_by = [
        impl.symbol("memory_generates_fresh_each_time")
        impl.symbol("generated_config_validates_its_own_printed_token")
    ]
}
