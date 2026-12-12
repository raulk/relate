# The folder codec host — relate-codec-host.
#
# The trust boundary between a store and an installed codec package: a
# store names a codec, a package on the machine implements it, and the
# package runs as a child process the host confines and re-checks.

import ael
import ael.impl
import ael.ref

ael.Component("relate-codec-host") {
    parent = ref.component("surfaces")
    runtime = "subprocess_host"
    title = "Folder codec host"
    statement = "The native hosts' folder codec provider: the installed `kind: codec` packages under the user's config directory, the strict codec-only registry walk, the isolated child spawn with its ownership, path and digest checks, and the `relate-codec/1` bridge that drives one package's child as the engine's folder codec."
    rationale = "A codec decides how a store's files are read and written, so it is the one extension that can corrupt data — which is why it runs behind a process boundary, is re-checked on every spawn, and a store names a codec it never supplies one."
    implements = [ref.interface("folder-codec-wire")]
    uses = [
        ael.Use(ref.component("database")) { purpose = "Implements the engine's folder codec trait and registers itself as the process's codec provider; the bridge speaks the same trait an in-process codec does." }
        ael.Use(ref.component("relate-wire")) { purpose = "The `relate-codec/1` message vocabulary, the bounded read helpers and the JSON-RPC error numbers both mounts share." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Sanitizes a child's stderr before any of it can reach a host's error text." }
    ]
    preserves = [ref.invariant("error-class-single-source")]
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-codec-host"), "codec-session") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "mutex"
    phases = ["absent", "starting", "ready", "broken", "latched"]
    transitions = [
        ael.Transition {
            from = "absent"
            to = "starting"
            via = [ref.component("relate-codec-host").operation("resolve-codec")]
            condition = "a store names a codec, the package passes its protocol and pin checks, and its child is spawned"
        }
        ael.Transition {
            from = "starting"
            to = "ready"
            via = [ref.component("relate-codec-host").operation("drive-session")]
            condition = "the initialize handshake declared every codec fact the host needs"
        }
        ael.Transition {
            from = "ready"
            to = "broken"
            via = [ref.component("relate-codec-host").operation("drive-session")]
            condition = "a transport failure, a deadline, or a child that exited between calls"
        }
        ael.Transition {
            from = "broken"
            to = "starting"
            via = [ref.component("relate-codec-host").operation("respawn-or-latch")]
            condition = "the next call spawns a fresh child, within the restart budget"
        }
        ael.Transition {
            from = "broken"
            to = "latched"
            via = [ref.component("relate-codec-host").operation("respawn-or-latch")]
            condition = "the restart budget was spent inside its window: every later call refuses until the store is reopened"
        }
    ]
    title = "Codec session"
    statement = "One codec session per store — the child process, its initialized facts and its restart history. `ready` serves every select, decode, encode and check; a codec refusal keeps the session, a transport failure breaks it, and a session that restarts too often latches until the store is reopened."
    rationale = "A codec is called once per open, per commit and per checkpoint, so re-spawning per call would pay process startup on the commit path; and a crash loop that re-spawns forever burns a CPU core while hiding the cause."
    preserves = [ref.invariant("codec-one-session-per-store"), ref.invariant("codec-failure-fails-closed")]
}

ael.State(ref.component("relate-codec-host"), "installed-codecs") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "the extensions directory is resolved once at registration and walked afresh at every resolve"
    title = "Installed codecs"
    statement = "The process's codec provider: the extensions directory the config-dir rule resolved when the provider was registered, the host's reserved word predicate, and the packages the current walk admitted."
    rationale = "Resolving the directory once makes what a host runs a property of the user's machine rather than of the directory a store happens to be opened in; walking it per resolve means a codec installed afterwards is found without a restart."
    preserves = [ref.invariant("codec-store-names-never-supplies")]
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-codec-host"), "config-dir-base") {
    set_at = "boot"
    values = ["xdg-config-home", "home-config", "appdata", "userprofile"]
    default = "xdg-config-home"
    title = "Config directory base"
    statement = "Which base the per-user config directory resolves from: `$XDG_CONFIG_HOME`, then `~/.config`, then `%APPDATA%`, then `%USERPROFILE%\\.config`. A base that is relative, empty, or contains `..` names no base at all — a registry resolved against the current working directory would make the codec a store runs depend on where it was opened."
}

ael.Config(ref.component("relate-codec-host"), "call-deadline") {
    set_at = "compile"
    default = "120"
    title = "Codec call deadline"
    statement = "Seconds one codec call may take, from request to answer. A silent child is killed and reaped at it rather than waiting on a pipe forever; a compile-time constant because it is the last-resort bound on a misbehaving package, not a tuning knob."
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-codec-host"), "register-provider") {
    interface = ref.interface("folder-codec-wire")
    title = "Register the codec provider"
    statement = "Installs the process-wide folder codec provider once — resolving the extensions directory and taking the host's reserved-word predicate — and is idempotent, so each native surface can register at its own start point."
    writes = [ref.component("relate-codec-host").state("installed-codecs")]
    effects = { has = ["allocates"], forbids = ["blocking", "io"] }
    pre = ["Called at the surface's start: the CLI at startup, the Python module at import, the C ABI at its first path open, the Bolt entrypoint at start."]
    post = [
        "Only one provider exists per process; a second registration does not replace the first, so two surfaces starting in one process cannot install two registries.",
        "The WASM build has no provider at all: an in-process build cannot spawn a child, so the interface is absent rather than degraded there.",
        "The extensions directory is resolved here and not re-read afterwards, so a later change to the process's environment moves nothing."
    ]
}

ael.Operation(ref.component("relate-codec-host"), "resolve-codec") {
    interface = ref.interface("folder-codec-wire")
    title = "Resolve a codec by name"
    statement = "Walks the installed packages, admits only `kind: codec` ones under the strict codec rules — a valid format that shadows no built-in codec, no reserved word, no name or format claimed twice, an executable inside its package — and then checks the package's protocol and the store's pin before any child spawns."
    reads = [ref.component("relate-codec-host").state("installed-codecs")]
    writes = [ref.component("relate-codec-host").state("codec-session")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The provider is registered and a store named a codec in its configuration or its sidecar."]
    post = [
        "A package of another kind is skipped, so an unrelated broken extension never blocks a store's open; a codec package is judged strictly and refused naming the offender.",
        "A format that is no codec name, spells a built-in snapshot codec, collides with another package, or is a reserved word refuses the walk rather than being shadowed.",
        "A manifest that does not speak this host's protocol is a usage refusal before the spawn, naming the package and its version — never a partial load.",
        "A version pin the package misses refuses before the spawn; a name no installed package declares is unavailable, not attempted."
    ]
    errors = {
        Unavailable = "No installed package declares that codec name."
        ProtocolMismatch = "The manifest names another revision of the codec protocol; the refusal names the package, its version and both revisions."
        PinMismatch = "The package's version does not satisfy the store's pin."
        MalformedPackage = "A codec manifest that cannot be read, spells a key twice, or declares an escaping executable: the walk names the package and stops."
        Refused = "The child could not be started; the message names the package and its version, never a host path."
    }
    preserves = [ref.invariant("codec-walk-is-strict-or-skipped"), ref.invariant("codec-store-names-never-supplies")]
}

ael.Operation(ref.component("relate-codec-host"), "spawn-child") {
    interface = ref.interface("folder-codec-wire")
    title = "Spawn the codec child"
    statement = "Resolves the package directory and executable through their links, checks that the executable sits inside its package and that the extensions directory, the package and the executable are each owned by the running user (or root) and writable by their owner alone, digests the executable when the store pinned one, then spawns it isolated over stdio pipes."
    effects = ["io", "blocking", "allocates", "unsafe"]
    pre = ["The package passed its manifest, protocol and version checks."]
    post = [
        "The child runs with its environment cleared to the variables it needs to start, its working directory set to its package directory, and — on unix — its own process group, which is killed whole when the session breaks.",
        "Its stderr is drained from the first instant, so a chatty child cannot deadlock on a full pipe, and what it says reaches the host's own stderr sanitized.",
        "No shell, no argv and no store path: the child's arguments come from its manifest, and its only power is the codec calls the host makes."
    ]
    errors = {
        NotExecutable = "The declared executable is missing or not executable; the refusal names it."
        SpawnFailed = "The process could not be started, for any other reason."
        PinMismatch = "The resolved executable's digest is not the pinned one."
        InsecureInstall = "The package, its directory or the extensions directory is group- or world-writable, or owned by another account."
    }
    preserves = [ref.invariant("codec-child-runs-isolated"), ref.invariant("codec-pin-is-rechecked-every-spawn")]
}

ael.Operation(ref.component("relate-codec-host"), "drive-session") {
    interface = ref.interface("folder-codec-wire")
    title = "Drive one codec call"
    statement = "Sends one `relate-codec/1` request — initialize, select, decode, encode, check, or one of the optional facts — under the message cap and one deadline, and decodes the answer; a refusal keeps the session, a transport failure kills and reaps the child."
    reads = [ref.component("relate-codec-host").state("codec-session")]
    writes = [ref.component("relate-codec-host").state("codec-session")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The session is not latched."]
    post = [
        "A codec refusal reaches the engine as a codec error with its kind kept, and the session stays usable — a codec that rejects a document is doing its job.",
        "A request the bridge cannot send (past the message cap, or not encodable) is refused before it reaches the child, and the session survives.",
        "Any other failure kills and reaps the child and is the transport's; the next call spawns a fresh one, as it does when the child exited between calls.",
        "A fresh session's handshake must declare every fact the first one did, or the call refuses — a codec that changes its story mid-store is not the codec the store was opened with.",
        "The optional facts read a `-32601` as their empty answer; a required method that is unserved breaks the session."
    ]
    errors = {
        Codec = "The codec's own refusal, typed, with its kind preserved — the store's open, commit or checkpoint fails closed before a file is touched."
        Transport = "A broken pipe, an exited child, a frame past the message cap or an expired deadline: the child is killed and reaped."
        HandshakeDrift = "A respawned child declaring different facts than the first session."
    }
    preserves = [ref.invariant("codec-failure-fails-closed")]
}

ael.Operation(ref.component("relate-codec-host"), "respawn-or-latch") {
    interface = ref.interface("folder-codec-wire")
    title = "Respawn or latch"
    statement = "After a broken session, decides between spawning a fresh child — with the same ownership, path and digest checks the first spawn ran — and latching the bridge failed, when the restart budget has been spent inside its window."
    writes = [ref.component("relate-codec-host").state("codec-session")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The previous session broke on a transport failure, not on a codec refusal."]
    post = [
        "A latch is terminal for the store's lifetime: every later call refuses with the latched message until the store is reopened, so a crash loop cannot be mistaken for a slow codec.",
        "A respawn re-runs the whole check set — the package's links, its owners and permissions, and the pinned digest when the store pinned one — so a package changed under a running store never serves it.",
        "The residual race is stated rather than closed: an account that can already write the owner-only package directory can swap the file between the checks and the exec."
    ]
    errors = {
        Latched = "The restart budget is spent; the refusal names the package and version and says the store must be reopened."
        PinMismatch = "A respawn whose executable no longer matches the store's digest."
    }
    preserves = [ref.invariant("codec-pin-is-rechecked-every-spawn"), ref.invariant("codec-failure-fails-closed")]
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------

ael.Flow("codec-store-open") {
    mode = "pipeline"
    trigger = ref.component("relate-codec-host").operation("resolve-codec")
    title = "Open a store through an installed codec"
    statement = "What happens when a store names an installed codec: the provider resolves the name to a package, checks it against the store's pin, spawns and initializes its child, then serves the load — and every later commit and checkpoint — over the same session."
    steps = [
        ref.component("relate-codec-host").operation("register-provider")
        "The store's `relate.yaml` or its sidecar names a codec format; the engine asks the provider to resolve it."
        ref.component("relate-codec-host").operation("resolve-codec")
        ref.component("relate-codec-host").operation("spawn-child")
        ael.Step(ref.component("relate-codec-host").operation("drive-session")) { action = "initialize first: the handshake's declared facts are what the store is opened against" }
        ael.Step(ref.component("relate-codec-host").operation("drive-session")) { action = "select, then decode; on a write store, encode and check at each commit" }
        "The engine loads the decoded graph; every failure along this path fails the open, the commit or the checkpoint closed before a file is touched."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("codec-walk-is-strict-or-skipped"), ref.invariant("codec-one-session-per-store")]
}

ael.Flow("codec-session-recovery") {
    mode = "recovery"
    recovers = [ref.component("relate-codec-host").state("codec-session")]
    title = "Recover a broken codec session"
    statement = "How a broken session is replaced, and when it stops being replaced: the child is killed and reaped, the next call re-runs every check and spawns a fresh child, and a codec that keeps dying latches the bridge until the store is reopened."
    steps = [
        "A transport failure — a broken pipe, an exited child, a silent child at the deadline — breaks the session and the child is killed and reaped."
        ael.Step(ref.component("relate-codec-host").operation("respawn-or-latch")) { action = "the restart budget decides between a fresh child and a latch" }
        "A codec refusal never reaches this flow: the session survives a refusal, because a codec rejecting a document is the codec working."
        "A latch ends the flow for the store's lifetime; recovery is reopening the store, which starts a new session with a new budget."
    ]
    effects = ["io", "blocking", "allocates"]
    preserves = [ref.invariant("codec-failure-fails-closed")]
}

# ---------------------------------------------------------------------------
# Invariants
# ---------------------------------------------------------------------------

ael.Invariant("codec-store-names-never-supplies") {
    category = "security"
    title = "A store names a codec; it never supplies one"
    statement = "The provider reads only the `kind: codec` packages installed under the user's config directory — never the current working directory, never a project-local directory — and the engine reaches a codec only by the name a store recorded."
    rationale = "A store that could bring its own codec would turn opening a downloaded graph into running the downloader's program: the drive-by-execution shape the config-dir rule exists to rule out."
    scope = [ref.component("relate-codec-host")]
}

ael.Invariant("codec-child-runs-isolated") {
    category = "security"
    title = "The codec child runs isolated and its words stay out of client errors"
    statement = "The child is spawned with a cleared environment allowlist, its package directory as its working directory and its own process group; its stderr is drained from the first instant, sanitized, and can only reach the host's own stderr — never an error text a remote client reads."
    rationale = "A codec is third-party code by construction, so its environment and its process group are the container it runs in; and a codec's stderr names host paths and package internals, which a refusal that a remote client reads would disclose."
    scope = [ref.component("relate-codec-host")]
}

ael.Invariant("codec-pin-is-rechecked-every-spawn") {
    category = "security"
    title = "The pin and the install's permissions are re-checked on every spawn"
    statement = "Before every spawn — the first and each respawn — the package directory and executable are resolved through their links, checked to be inside the package, checked for owner-only permissions and the running user's ownership, and digested against the store's pin when one is recorded."
    rationale = "Checking once at open would let a package changed under a running store serve the rest of the session; re-checking at each spawn bounds the window to the exec itself, and that residual race is stated rather than assumed away."
    scope = [ref.component("relate-codec-host")]
}

ael.Invariant("codec-failure-fails-closed") {
    category = "safety"
    title = "A codec failure fails the operation closed"
    statement = "A codec refusal is a typed error that fails the open, the commit or the checkpoint before a file is touched; a transport failure kills and reaps the child and is not reported as a codec refusal; and a session that restarts past its budget latches every later call until the store is reopened."
    rationale = "A codec sits between the engine and the store's only durable form, so an error that was retried, swallowed or downgraded to a warning is a write that reported success over files it did not write."
    scope = [ref.component("relate-codec-host")]
}

ael.Invariant("codec-walk-is-strict-or-skipped") {
    category = "consistency"
    title = "The walk is strict with codecs and blind to everything else"
    statement = "A package whose kind is not codec — or whose manifest cannot be read, is past the read cap, or does not spell its kind — is skipped rather than judged; a codec package is judged strictly, and a defect in one refuses the walk naming the offender instead of shadowing it."
    rationale = "The registry is read on the path that opens a store: a broken importer must not stop a graph from opening, and a broken codec must not be quietly replaced by whatever else claims its name."
    scope = [ref.component("relate-codec-host")]
}

ael.Invariant("codec-one-session-per-store") {
    category = "consistency"
    title = "One codec session per store, for the store's lifetime"
    statement = "A store's codec is spawned and initialized once and serves every select, decode, encode and check of that store; a respawn is the only way a second child exists, and it must declare the facts the first session declared."
    rationale = "The handshake's declared facts — file extensions, view names, whether it wants the ontology — are what the store's files and sidecar were written against; a mid-store session with different facts would write files the next open cannot read."
    scope = [ref.component("relate-codec-host")]
}

# ---------------------------------------------------------------------------
# Decisions
# ---------------------------------------------------------------------------

ael.Decision("codec-runs-as-a-child-process") {
    title = "A codec runs behind a process boundary"
    statement = "An installed codec is spawned as a child process and driven over `relate-codec/1` JSON-RPC, exactly as the built-in markdown codec implements the same trait in process. No codec is loaded into the host's address space."
    rationale = "A codec is the one extension whose bugs corrupt data, and a dynamic library would run it inside the store's process: a crash takes the engine with it, a leak is permanent, and the manifest's version pin could only be checked before the load, not per spawn. A process boundary makes kill, reap, restart budget, environment clearing and the pin re-check expressible, and it is the same wire the tests drive."
    governs = [
        ref.component("relate-codec-host")
        ref.component("relate-codec-host").state("codec-session")
        ref.component("relate-codec-host").operation("spawn-child")
        ref.interface("folder-codec-wire")
    ]
    rejected_alternatives = {
        "dlopen-a-shared-library" = "An in-process codec needs a stable ABI across Rust versions the host cannot promise, and its fault is the host's fault: no kill, no reap, no environment clearing, and a panic or a segfault is indistinguishable from an engine crash."
        "link-every-installed-codec" = "Linking codecs into the product binary makes the installed set part of the build, so installing a codec would require rebuilding the engine and the WASM build could never have one."
        "compile-the-codec-with-a-feature-flag" = "A feature flag makes the codec set a build-time decision, which is exactly what a per-user installed package is not; and it cannot express a store that names a codec the running binary has no feature for."
    }
}

ael.Decision("codec-restart-budget-latches") {
    title = "A restart budget latches a broken codec"
    statement = "A broken session is respawned on the next call, but a codec that needs more fresh sessions than the budget allows within its window latches the bridge failed: every later call refuses until the store is reopened."
    rationale = "Codec calls sit on the commit path, so an unlimited respawn turns a codec that dies on every call into a process-spawn loop on the writer's critical path — the store gets slower and the cause never surfaces in an error. Latching converts a crash loop into one actionable refusal, while still recovering from the transient case (an out-of-memory kill, an operating-system restart) that a fail-fast rule would turn into a dead store."
    governs = [
        ref.component("relate-codec-host")
        ref.component("relate-codec-host").state("codec-session")
        ref.component("relate-codec-host").operation("respawn-or-latch")
    ]
    rejected_alternatives = {
        "respawn-forever" = "An unbounded respawn makes each call pay a process start, so a codec that dies deterministically turns every commit into a fork-and-exit and the store appears merely slow rather than broken."
        "fail-fast-on-first-break" = "One out-of-memory kill or one operating-system restart would permanently fail a store whose next spawn would have worked; the budget exists to distinguish a transient death from a crash loop."
        "never-respawn" = "A session that is never replaced makes any single transport hiccup permanent for the store's lifetime, which is a worse availability trade than the latch."
    }
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-codec-host")) {
    owns = [impl.glob("surfaces/relate-codec-host/**")]
    code = [
        impl.symbol("register", purpose = "The one process-wide registration every native host calls.")
        impl.symbol("InstalledCodecs", purpose = "The provider: a directory resolved once, walked afresh per resolve.")
        impl.symbol("CodecRegistry", purpose = "The codec-only walk and its strict refusals.")
        impl.symbol("CodecManifest", purpose = "The package's declared facts and the protocol it must speak.")
        impl.symbol("CodecBridge::connect", purpose = "The one construction of a session's child, checks included.")
    ]
}

impl.Bind(ref.component("relate-codec-host").state("codec-session")) {
    code = [
        impl.symbol("CodecBridge::session_usable", purpose = "Whether a call may proceed: ready, or broken and about to respawn.")
        impl.symbol("CodecBridge::latched_message", purpose = "The terminal refusal a latched session answers.")
    ]
}

impl.Bind(ref.component("relate-codec-host").state("installed-codecs")) {
    code = [
        impl.symbol("extensions_dir", purpose = "The one extensions-directory fact.")
        impl.symbol("InstalledCodecs::new", purpose = "The registration-time resolution of that directory.")
    ]
}

impl.Bind(ref.component("relate-codec-host").operation("register-provider")) {
    code = [impl.symbol("InstalledCodecs::resolve")]
}

impl.Bind(ref.component("relate-codec-host").operation("resolve-codec")) {
    code = [
        impl.symbol("CodecRegistry::admit", purpose = "The strict per-package judgement.")
        impl.symbol("launch", purpose = "The protocol, version and digest checks that precede a spawn.")
        impl.symbol("PackagePayload::check_protocol", purpose = "The one served-protocol check every mount point shares.")
    ]
}

impl.Bind(ref.component("relate-codec-host").operation("spawn-child")) {
    code = [
        impl.symbol("spawn_piped", purpose = "The no-shell, no-argv spawn with its stderr drain.")
        impl.symbol("kill_and_reap", purpose = "The process group's kill and the one reap.")
        impl.symbol("Drain::join", purpose = "The stderr drain's single join, so the child's words arrive exactly once.")
    ]
}

impl.Bind(ref.component("relate-codec-host").operation("drive-session")) {
    code = [
        impl.symbol("CodecBridge::call", purpose = "One request, one deadline, one answer.")
        impl.symbol("CODEC_DEADLINE", purpose = "The one last-resort bound on a misbehaving package.")
    ]
}

impl.Bind(ref.component("relate-codec-host").operation("respawn-or-latch")) {
    code = [impl.symbol("CodecBridge::respawn", purpose = "The re-checked fresh spawn, and the latch when the budget is spent.")]
}

impl.Bind(ref.invariant("codec-store-names-never-supplies")) {
    verified_by = [
        impl.symbol("the_walk_reads_codecs_and_skips_every_other_package")
        impl.symbol("the_config_dir_is_resolved_once_at_register")
        impl.symbol("a_codec_no_installed_package_declares_is_unavailable")
        impl.symbol("a_store_naming_an_installed_codec_under_its_pin_opens_with_no_codec_argument")
    ]
}

impl.Bind(ref.invariant("codec-child-runs-isolated")) {
    verified_by = [
        impl.symbol("the_child_runs_in_its_package_directory_with_a_cleared_environment")
        impl.symbol("the_kept_environment_is_the_allowlist_and_the_locale")
        impl.symbol("a_dying_childs_stderr_reaches_the_host_sanitized")
        impl.symbol("a_child_that_dies_mid_call_keeps_its_stderr_out_of_the_error")
    ]
}

impl.Bind(ref.invariant("codec-pin-is-rechecked-every-spawn")) {
    verified_by = [
        impl.symbol("a_pinned_digest_admits_its_executable_and_refuses_another")
        impl.symbol("a_respawn_of_a_changed_executable_is_refused_by_its_pin")
        impl.symbol("a_version_pin_the_package_misses_refuses_before_the_spawn")
    ]
}

impl.Bind(ref.invariant("codec-failure-fails-closed")) {
    verified_by = [
        impl.symbol("a_codec_refusal_fails_the_call_typed_with_its_kind")
        impl.symbol("a_transport_failure_is_not_a_codec_refusal")
        impl.symbol("a_silent_child_fails_at_the_deadline_and_is_reaped")
        impl.symbol("a_codec_restarting_past_its_budget_latches_until_the_store_reopens")
    ]
}

impl.Bind(ref.invariant("codec-walk-is-strict-or-skipped")) {
    verified_by = [
        impl.symbol("a_broken_package_of_another_or_unknown_kind_never_blocks_the_walk")
        impl.symbol("a_malformed_codec_manifest_refuses_the_walk_naming_the_package")
        impl.symbol("two_codecs_claiming_one_name_or_format_refuse_the_walk")
        impl.symbol("an_escaping_executable_refuses_the_walk")
    ]
}

impl.Bind(ref.invariant("codec-one-session-per-store")) {
    verified_by = [
        impl.symbol("one_child_serves_every_call_of_the_store")
        impl.symbol("a_child_that_exits_between_calls_is_respawned")
        impl.symbol("a_respawned_child_declaring_other_facts_is_refused")
    ]
}
