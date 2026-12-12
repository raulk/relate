# relate-cli — the `relate` binary.
#
# R3. The CLI is where four things a diff can quietly break meet: the argv
# grammar (a lifecycle verb versus a statement session), the agent contract
# (a capped, machine-parseable run), the extension mount (a spawned child
# that writes into a store it cannot name) and the release channel (an
# upgrade that must verify before it replaces the running binary).
#
# The binary's own halves are the hand-written flag parser in `flags`, the
# session in `exec_query`, the exit-after verbs in `lifecycle`, the mount in
# `extensions`, and the channel in `release_channel`/`upgrade_cmd`.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# The component.
# ---------------------------------------------------------------------------

ael.Component("relate-cli") {
    parent = ref.component("surfaces")
    runtime = "product_cli_binary"
    title = "The relate command line"
    statement = "The product command line: one binary whose argv is either an exit-after lifecycle verb (`skill`, `upgrade`, `telemetry`, `pull`, `push`, `clone`, `info`, `import`, `extension …`, `run`, `lab …`, `serve`) or a statement session (`relate query [STATEMENT]`), with hand-written flag parsing, the query engine's run configuration, the extension mount host, the release channel, and the agent skill bundle."
    rationale = "An agent and a person drive the same binary, and each needs a different thing from a failure: a person a sentence, an agent an exit class and a parseable line. Keeping argv classification, the run's shape and every refusal in one crate is what lets the two contracts be decided together instead of drifting between a wrapper script and the shell."
    uses = [
        ael.Use(ref.component("database")) { purpose = "Opens the run's store, executes statements, returns the result stream with its column types and stats, and supplies the one error classification every rendered failure reads." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Renders each result set in the selected mode and carries the one `RowCap` record the cut is reported through." }
        ael.Use(ref.component("relate-splitter")) { purpose = "Splits a script into statements and decides whether a partial REPL input is complete." }
        ael.Use(ref.component("relate-core")) { purpose = "The engine limits, cancellation and preview names a session flag maps onto." }
        ael.Use(ref.component("relate-model")) { purpose = "The wire value shape the envelope and recording renderers emit." }
        ael.Use(ref.component("relate-storage")) { purpose = "Store info, the `.rl` bundle export and clone paths, and the manifest facts `info` and `clone` report." }
        ael.Use(ref.component("relate-catalog")) { purpose = "Renders the SHOW-shaped catalog listings `info` prints." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "The graph export contract the clone and import verbs consume." }
        ael.Use(ref.component("relate-import")) { purpose = "The bulk loader behind `--import`, behind the `import` feature." }
        ael.Use(ref.component("relate-load")) { purpose = "The Query API v2 client behind `pull` and `push`, behind the `pull`/`push` features." }
        ael.Use(ref.component("relate-feedback")) { purpose = "The one `/track` client, the layered telemetry opt-out, and the consent record both feedback surfaces share." }
        ael.Use(ref.component("relate-eggs")) { purpose = "The hidden dot-command table the interactive shell dispatches, behind the `eggs` feature." }
        ael.Use(ref.component("relate-wire")) { purpose = "The bounded reads, the caps and the MCP handshake facts the extension mount and the served MCP surface share." }
        ael.Use(ref.component("relate-mcp")) { purpose = "The one tool-body implementation the extension mount runs against the host-owned store, and the MCP stdio surface `serve` exposes." }
        ael.Use(ref.component("relate-serve")) { purpose = "The shared accept loop behind the `serve` verb." }
        ael.Use(ref.component("relate-http")) { purpose = "The HTTP Query API surface `relate serve --http` starts." }
        ael.Use(ref.component("relate-bolt")) { purpose = "The Bolt surface `relate serve --bolt` starts." }
        ael.Use(ref.component("relate-auth")) { purpose = "The generated-token basic auth `serve` installs on its network surfaces." }
        ael.Use(ref.component("relate-codec-host")) { purpose = "Resolves an installed folder-codec child for a store whose manifest names one." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-executor")) { reason = "The CLI runs statements through the Database facade. A direct executor dependency would let a flag change what the engine executes while the spec still claimed the facade was the boundary.", per = [ref.constraint("dependency-groups")] }
    ]
    implements = [ref.interface("extension-mount")]
    satisfies = [ref.requirement("agent-reachable")]
    preserves = [
        ref.invariant("error-class-single-source")
        ref.invariant("upgrade-verifies-before-replacing")
        ref.invariant("remote-csv-source-is-granted-not-implied")
        ref.invariant("extension-host-owns-the-store")
        ref.invariant("agent-mode-caps-the-output")
        ref.invariant("telemetry-carries-no-user-data")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-cli"), "run-invocation") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "immutable"
    consistency = "Resolved once, before any store opens: the lifecycle command or the statement session, the store target, and the session knobs are decided together and never re-read."
    title = "Parsed invocation"
    statement = "The argv classification for one run: the exit-after lifecycle command (with its own action and flags) or the statement session, the store target after the `--database`/`-d` and end-of-options rules, the output mode and the run's knobs."
    rationale = "Two parsers — one for verbs, one for the session — would each need the `--database` collision rule, the `--` rule and the reserved-word table; deciding all of it in one pass is what keeps `relate --database skill` and `relate query -- skill` the two documented spellings."
    preserves = [ref.invariant("one-argv-grammar")]
}

ael.State(ref.component("relate-cli"), "store-session") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One open store handle per run; every statement in the run serializes through it, and the durability tier the run advertised is the one the engine was opened with."
    phases = ["unopened", "open", "closed"]
    transitions = [
        ael.Transition {
            from = "unopened"
            to = "open"
            via = [ref.component("relate-cli").operation("run-statements")]
            condition = "the store target resolved (`:memory:` by default) and the engine admitted the open with the run's durability tier and limits"
        }
        ael.Transition {
            from = "open"
            to = "closed"
            via = [ref.component("relate-cli").operation("run-statements")]
            condition = "the last statement ran and the run's checkpoint completed, or the run failed and the handle is being dropped"
        }
    ]
    title = "Store session"
    statement = "The run's open store: the `Database` and its connection, the resolved store target, the open mode (writable or read-only) and the durability tier forward to the engine."
    preserves = [ref.invariant("durable-before-ack")]
}

ael.State(ref.component("relate-cli"), "extension-mount-session") {
    form = "stream"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Line-delimited JSON-RPC 2.0 over the child's two std pipes: the host answers, the child requests, and a line that is neither is fatal."
    phases = ["spawned", "handshaken", "serving", "ended"]
    transitions = [
        ael.Transition {
            from = "spawned"
            to = "handshaken"
            via = [ref.component("relate-cli").operation("run-extension")]
            condition = "the child's `initialize` arrived within the read deadline and the host answered with the negotiated protocol version, the caps and the host facts"
        }
        ael.Transition {
            from = "handshaken"
            to = "serving"
            via = [ref.component("relate-cli").operation("run-extension")]
            condition = "a `tools/list` or `tools/call` request arrived and the route table admitted it"
        }
        ael.Transition {
            from = "serving"
            to = "ended"
            via = [ref.component("relate-cli").operation("run-extension")]
            condition = "the child closed its request stream, exceeded a cap, or the end hook classified its exit"
        }
    ]
    title = "Extension mount session"
    statement = "One spawned command-kind extension's MCP session: its pipes, the handshake state, the per-call caps, the commit framing, and the summary the child reports through `report_output`."
    rationale = "The child is the MCP client and the host is the server, so the state machine has exactly one legal first request; spelling the phases out is what makes 'a child that never handshakes fails closed' a property of the mount rather than a habit of one reader."
    preserves = [ref.invariant("extension-host-owns-the-store")]
}

# ---------------------------------------------------------------------------
# Operations — the places a contract changes.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-cli"), "parse-invocation") {
    title = "Parse the invocation"
    statement = "Walks argv once: takes the first argument as a lifecycle command word when it is one, resolves a leading `-h`/`--help`/`--version` ahead of everything else, applies the `--database`/`-d` and `--` rules, accumulates the repeatable flags, and leaves the rest as the statement."
    reads = [ref.component("relate-cli").state("run-invocation")]
    writes = [ref.component("relate-cli").state("run-invocation")]
    effects = { forbids = ["io"] }
    pre = ["No store has been opened and nothing has been written; argv classification is the run's first act."]
    post = [
        "A flag after `--` is statement text, and the first argument after `--database` is a path even when it spells a command word."
        "A lifecycle verb's shape is `<verb> [action] [--flags]`; a second positional is a usage error unless that verb declares it."
        "An unknown flag is a generic unknown-flag usage error, with a did-you-mean when a known flag is close — removed spellings get no migration hint."
        "A help or version request wins over every other conflict in the same argv."
    ]
    errors = {
        UsageError = "Exit class 2, rendered on stderr with the owning command's synopsis; no store is opened."
    }
    preserves = [ref.invariant("one-argv-grammar")]
}

ael.Operation(ref.component("relate-cli"), "run-statements") {
    title = "Run a statement session"
    statement = "Opens the run's store at the resolved target, executes each statement through the Database facade, hands every result set to the formatter under the run's row and byte cap, folds the statement-effect ledger, and checkpoints before the handle closes."
    reads = [ref.component("relate-cli").state("run-invocation")]
    writes = [ref.component("relate-cli").state("store-session")]
    effects = ["io"]
    pre = [
        "The invocation is parsed and the store target resolved."
        "The `--load-csv-remote` grant is the only way a remote fetch hook is installed; absent it the engine denies every non-local source."
    ]
    post = [
        "In agent mode the rendered rows stop at whichever of the row cap and the byte budget binds first, and the cut is reported in-band for a machine mode (the `RowCap` record) and on stderr for a human one."
        "A failed statement reports the engine's classification facts (status code, GQL status, stage, retryable) rather than a re-derived table."
        "In a machine-readable mode a failure also emits the error envelope on stdout, so a redirected run carries the failure in the same stream as its rows."
        "The run's checkpoint completes before the process exits with the run's exit class; a failed checkpoint is reported, not swallowed."
    ]
    errors = {
        UsageError = "A bad flag value (a SIZE, a duration, a mode, an agent variable that is not 0 or 1) is exit class 2 and is refused before any store opens."
        EngineError = "Exit class 1 unless the classification marks the failure as a client-side usage fault."
    }
    preserves = [ref.invariant("agent-mode-caps-the-output"), ref.invariant("remote-csv-source-is-granted-not-implied"), ref.invariant("error-class-single-source"), ref.invariant("durable-before-ack")]
}

ael.Operation(ref.component("relate-cli"), "dispatch-lifecycle-verb") {
    title = "Dispatch a lifecycle verb"
    statement = "Runs one exit-after verb — `skill install|remove`, `upgrade`, `telemetry on|off|status`, `pull`, `push`, `clone`, `info`, `import`, `extension …`, `lab …`, `serve` — through the parsed command, and exits with its status code."
    reads = [ref.component("relate-cli").state("run-invocation")]
    effects = ["io"]
    pre = ["The verb and its own flags parsed; a verb this build does not carry fails as not-included rather than as unknown."]
    post = [
        "The `RELATE-CLI_COMMAND` telemetry event is emitted for the run, before the process exits."
        "A verb that needs a store resolves it through the same rules the statement session uses."
    ]
    errors = {
        NotIncluded = "Exit class 2 with a refusal naming the build's surface and the feature that would carry the verb."
        UsageError = "Exit class 2 for the verb's own grammar."
    }
}

ael.Operation(ref.component("relate-cli"), "run-extension") {
    interface = ref.interface("extension-mount")
    title = "Run a command-kind extension"
    statement = "Dispatches `relate run <name>`: parses argv from the manifest's flag table, spawns the child over stdio pipes with no argv and no store path, drives it through the MCP handshake as its server, runs the shared tool bodies against the host-owned store under the manifest's commit policy, prints the child's summary, and checkpoints."
    calls = [ref.component("relate-cli").operation("parse-invocation")]
    reads = [ref.component("relate-cli").state("run-invocation")]
    writes = [ref.component("relate-cli").state("extension-mount-session")]
    effects = ["io", "blocking"]
    pre = [
        "The manifest named this host's MCP revision; a manifest naming another revision is a usage refusal, never a partial load."
        "The store target came from the host's own `-d`/`--database`; the value never enters the child's request envelope."
    ]
    post = [
        "The child's writing calls commit under the manifest's policy: each call under `per-batch`, the whole session under `whole-import`, and a failure under `whole-import` ends the run rather than promising a partial continuation."
        "A child that closes its request stream and exits non-zero fails the run inside the framed import, so an exit is never a silent success."
        "A cap the wire kit sets is answered as a per-call refusal the child can react to, or a fatal end; the host never truncates a call silently."
    ]
    errors = {
        UsageError = "Exit class 2 for an argv the manifest's flag table does not admit, including a flag the host owns (the store target) and a reserved word."
        HostError = "Exit 1 with the one pinned line naming what failed (spawn, handshake, deadline, cap, child exit); the store keeps whatever committed."
    }
    preserves = [ref.invariant("extension-host-owns-the-store")]
}

ael.Operation(ref.component("relate-cli"), "upgrade-release") {
    title = "Upgrade the binary"
    statement = "Checks the release channel for a newer version, downloads `SHA256SUMS` and its SSHSIG, verifies the signature against the release key pinned in source under the release namespace, binds the signed manifest to the version being installed, downloads the platform asset and checks its digest, and only then replaces the running executable."
    reads = [ref.component("relate-cli").state("run-invocation")]
    effects = ["io", "blocking"]
    pre = [
        "The installation is unmanaged; a package-manager marker refuses and names the package's own command instead."
        "The release key is the constant compiled into this source tree — never fetched from the release it authenticates."
    ]
    post = [
        "Any failure before the replacement leaves the installed binary byte-identical; the failure names the artifact that did not verify."
        "A restored or replayed manifest for another version is refused, so the signature covers the version actually installed."
    ]
    errors = {
        SigningError = "Exit 1 with the pinned wording naming the artifact and the key; nothing is written over the installed binary."
        UpgradeError = "Exit 1 for a network, digest, or replacement failure; a partially written staging file is discarded."
    }
    preserves = [ref.invariant("upgrade-verifies-before-replacing")]
}

ael.Operation(ref.component("relate-cli"), "manage-skill-bundle") {
    title = "Manage the agent skill bundle"
    statement = "Installs, removes, or reports the agent skill bundle: writes the shipped `SKILL.md` and its reference files into the surface's skill directory with the binary's version injected, and refuses an install over a bundle a different mechanism owns."
    reads = [ref.component("relate-cli").state("run-invocation")]
    effects = ["io"]
    pre = ["The bundle's file list is the one declared by the crate; a file added to the bundle without its listing is a build-time drift failure, not a silently uninstalled reference."]
    post = [
        "The installed tree is exactly the bundle's files with the run's version stamped, so `skill install` twice is idempotent."
        "A refusal names the directory, what is there, and the action that clears it."
    ]
    errors = {
        SkillError = "Exit 1 for an install or removal that cannot proceed; the exit class and the message come from the one error type."
    }
    satisfies = [ref.requirement("agent-reachable")]
}

# ---------------------------------------------------------------------------
# Flows.
# ---------------------------------------------------------------------------

ael.Flow("extension-mount-run") {
    mode = "pipeline"
    title = "Run a command-kind extension"
    statement = "From typed argv to a checkpointed store: classify the invocation, spawn the child over stdio with no store path, handshake as its MCP server, run the shared tool bodies against the host-owned store under the manifest's commit policy, print the reported summary, and checkpoint."
    trigger = ref.component("relate-cli").operation("run-extension")
    steps = [
        ref.component("relate-cli").operation("parse-invocation")
        ael.Step(ref.component("relate-cli").operation("run-extension")) {
            action = "spawn the child, handshake over the MCP stdio pipes, run the shared tool bodies under the manifest's commit policy"
            on_error = ref.component("relate-cli").operation("run-extension")
        }
        "print the summary the child reported, then checkpoint the host-owned store"
    ]
    effects = ["io", "blocking"]
    preserves = [ref.invariant("extension-host-owns-the-store")]
}

ael.Flow("release-upgrade") {
    mode = "pipeline"
    title = "Upgrade from the release channel"
    statement = "From the version check to a replaced executable: fetch the release metadata, fetch `SHA256SUMS` and its SSHSIG, verify under the pinned key and the release namespace, bind the manifest to the version, fetch the asset and check its digest, then replace the running binary."
    trigger = ref.component("relate-cli").operation("dispatch-lifecycle-verb")
    steps = [
        ref.component("relate-cli").operation("parse-invocation")
        ref.component("relate-cli").operation("upgrade-release")
        "replace the running executable from the verified staging copy"
    ]
    effects = ["io", "blocking"]
    preserves = [ref.invariant("upgrade-verifies-before-replacing")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-cli"), "agent-mode") {
    set_at = "boot"
    values = ["off", "on", "auto"]
    default = "auto"
    title = "Agent mode"
    statement = "Whether the run is an agent's: `off` from `--no-agent-mode` or `RELATE_AGENT_MODE=0`, `on` from `--agent-mode` or `RELATE_AGENT_MODE=1`, and `auto` (the default) from detection of a known agent harness on a non-terminal stdout."
    rationale = "The default has to be detection: an agent's first run is the one nobody configures. Gating detection on a non-terminal is what keeps a person's shell from silently changing its output shape, and an explicit act overrides that gate so an agent on a terminal can still ask."
}

ael.Config(ref.component("relate-cli"), "max-rows") {
    set_at = "dynamic"
    title = "Row cap"
    statement = "The per-statement cap on returned rows: `--max-rows N`, then `RELATE_MAX_ROWS`, then — under agent mode only — the default agent cap; `0` always means unlimited, and it also lifts the byte budget."
    rationale = "An agent pays for every token it reads, so a query that happens to match a million rows must not be the first thing it learns; a person's terminal has no such cost and gets no cap."
}

ael.Config(ref.component("relate-cli"), "load-csv-dir") {
    set_at = "boot"
    title = "LOAD CSV root"
    statement = "The one directory a local `LOAD CSV` file may be read from (`--load-csv-dir`, `RELATE_LOAD_CSV_DIR`); unset grants no local file at all."
    rationale = "A statement is data an agent may have produced from an untrusted prompt. Granting a root explicitly is the difference between 'this run may read these files' and 'any file the process can read is a table'."
}

ael.Config(ref.component("relate-cli"), "load-csv-remote") {
    set_at = "boot"
    values = ["off", "on"]
    default = "off"
    title = "LOAD CSV remote sources"
    statement = "Whether this process installs the remote fetch hook behind a URL `LOAD CSV` source (`--load-csv-remote`); `off` denies every non-local source, and the flag never grants local files."
    rationale = "The engine asks a host-supplied hook for remote bytes; a build without the feature, or a run without the flag, has no hook at all — so the denial is the absence of a capability rather than a check that a later edit could drop."
}

ael.Config(ref.component("relate-cli"), "session-durability") {
    set_at = "boot"
    values = ["full", "everysecond", "snapshot"]
    default = "full"
    title = "Session durability tier"
    statement = "The tier a session or served store opens with (`--durability-mode`, `RELATE_DURABILITY_MODE`): the value is parsed and validated against the engine's list before any store opens, then forwarded unchanged as the engine's durability mode."
    rationale = "This row records a forwarding contract, not a second policy: the CLI names the tier, refuses a misspelling as a usage error, and never substitutes one tier for another — so a reader cannot conclude the CLI has a durability rule of its own."
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("one-argv-grammar") {
    category = "consistency"
    title = "One argv grammar per build"
    statement = "Every run classifies its argv with the same parser and the same rules — the reserved words, the `--database` collision rule, the end-of-options rule and the help-wins rule — so a command word is a command word only for the build that carries it, and a flag never encodes a lifecycle action."
    rationale = "A second parser for the served or extension surface would decide the `--database` collision differently, and the two spellings users read in the docs would mean different things."
    scope = [ref.component("relate-cli")]
}

ael.Invariant("upgrade-verifies-before-replacing") {
    category = "security"
    title = "An upgrade verifies before it replaces"
    statement = "The CLI replaces its own executable only after `SHA256SUMS` verified as an SSHSIG under the release key pinned in source and the release namespace, and after the signed manifest bound the version being installed; every earlier failure leaves the installed binary untouched."
    rationale = "The upgrade path is the one place a network document becomes executable code on the user's machine. A manifest fetched over TLS and hashed into nothing is an attacker with a compromised CDN or a hostile network in the position of choosing which binary runs next."
    scope = [ref.component("relate-cli")]
}

ael.Invariant("remote-csv-source-is-granted-not-implied") {
    category = "security"
    title = "A remote CSV source is granted, never implied"
    statement = "A URL `LOAD CSV` source is fetched only when the run's own `--load-csv-remote` flag installed the fetcher, with the per-file byte cap and one request timeout; the flag never opens local files, a local root never opens URLs, and a served store — Bolt, HTTP or MCP — can never reach a fetcher at all."
    rationale = "Three separate escalations share one syntax: a statement read from an agent's output can name an arbitrary host and an arbitrary path. Each grant is a distinct capability with a distinct flag, so a reader of a statement cannot learn what the process is allowed to fetch."
    scope = [ref.component("relate-cli")]
    when = [ael.ConfigGate { config = ref.component("relate-cli").config("load-csv-remote"), any_of = ["off"] }]
}

ael.Invariant("extension-host-owns-the-store") {
    category = "safety"
    title = "The mount's host owns the store"
    statement = "A spawned extension child never receives the store path, never opens the store, and never observes a commit policy other than its manifest's: every write it asks for is executed by the host against the host's own `Database`, and its argv is built by the host from the manifest's flag table."
    rationale = "A child process with a store path is a second engine writing a directory the host believes it owns, outside the framing, the caps and the checkpoint the mount exists to guarantee."
    scope = [ref.component("relate-cli")]
}

ael.Invariant("agent-mode-caps-the-output") {
    category = "budget"
    title = "Agent mode bounds what a run prints"
    statement = "Under agent mode a statement's rendered rows stop at whichever of the row cap and the byte budget binds first; the cut is recorded in the result (the row cap's total and dimension) for a machine mode and on stderr for a human one, and an explicitly unlimited cap lifts both."
    rationale = "A cap that only counted rows would still let one row carrying a large property print megabytes, and a cap that dropped the total would let an agent believe it had the whole answer."
    scope = [ref.component("relate-cli")]
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("verbs-exit-flags-configure") {
    title = "Lifecycle verbs are positionals; flags configure a query run"
    statement = "An exit-after action is the first positional argument (`skill install`, `upgrade`, `telemetry off`, `pull`, `push`, `info`, `serve`, `extension check`, `run <name>`); every flag configures the run — output mode, params, storage knobs — and none encodes an action. A database path that collides with a command word is reached with `--database`, and after `--` the word is a statement."
    rationale = "Flags that perform actions turn one argv into two grammars and make `--skill` and `skill` both true names for one thing. One positional word is greppable in a shell history and in an agent's transcript, and a command table can then be enumerated, suggested and refused as a set."
    governs = [
        ref.component("relate-cli")
        ref.component("relate-cli").operation("parse-invocation")
        ref.component("relate-cli").state("run-invocation")
    ]
    rejected_alternatives = {
        "action-flags" = "`--skill install` and `--upgrade` made every action a flag, so an unknown action was an unknown flag and the command list could not be enumerated by a `--help` reader or a suggestion engine."
        "migration-alias-for-removed-spellings" = "Hinting at `--skill`/`--agent` from the new spellings keeps two names alive for one action, and the hint is the only thing that made the old name look supported."
        "single-dash-long-flags" = "`-json`/`-mode` were legacy spellings; keeping them as the pattern makes `-d` ambiguous with a word's first letter."
    }
}

ael.Decision("host-owns-store-and-grammar") {
    title = "The extension host owns the store and the argv grammar"
    statement = "For a command-kind extension the host — not the child — parses `run <name>` argv from the manifest's flag table, resolves the store, owns the `Database`, frames the child's writing calls under the manifest's commit policy, and serves the product MCP server's one set of tool bodies."
    rationale = "A child that parsed its own flags would need its own help, its own suggestion and its own usage-error class, and one that owned the store would need the durability, checkpoint and capacity rules too. Both are host property precisely so every CLI convention, and every store guarantee, reaches extensions for free."
    governs = [
        ref.component("relate-cli").operation("run-extension")
        ref.component("relate-cli").state("extension-mount-session")
        ref.interface("extension-mount")
        ref.component("relate-cli")
    ]
    motivated_by = [ref.invariant("extension-host-owns-the-store")]
    rejected_alternatives = {
        "child-parses-its-own-argv" = "A child parsing its own argv fragments the CLI's usage-error class, its did-you-mean suggestions and its help rendering into one implementation per package."
        "child-owns-the-store" = "Handing the child a store path makes the host's commit framing, caps and final checkpoint advisory: the child can append to the directory the host believes it owns."
        "second-tool-implementation-in-the-host" = "The product MCP server needs the same bodies, so a host-private copy is the second implementation the wire kit exists to prevent."
    }
}

ael.Decision("upgrade-verifies-with-a-pinned-key") {
    title = "The release channel is authenticated by a key pinned in source"
    statement = "One Ed25519 key compiled into the source tree, one SSHSIG namespace, verifies both the `SHA256SUMS` an upgrade installs from and the extension channel index; the key is never fetched, and a manifest is bound to the version being installed."
    rationale = "A key delivered alongside the document it signs authenticates nothing. Pinning it in source means compromising the channel requires compromising the repository, and one namespace means the two channel flows cannot disagree about what a signature covers."
    governs = [
        ref.component("relate-cli").operation("upgrade-release")
        ref.flow("release-upgrade")
        ref.component("relate-cli")
    ]
    motivated_by = [ref.invariant("upgrade-verifies-before-replacing")]
    rejected_alternatives = {
        "fetch-the-key-from-the-release" = "Serving the public key from the same release asset store means one compromised origin can substitute both the document and its signature."
        "trust-tls-and-a-digest-in-source" = "A digest pinned per release needs a source change per release, so it is either a release-time commit to the repository or no pin at all."
        "one-key-per-artifact" = "Separate keys for the CLI manifest and the extension index double the rotation surface and let the two flows verify under different namespaces for the same publisher."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-cli")) {
    owns = [impl.glob("surfaces/relate-cli/**")]
    code = [
        impl.symbol("Flags", purpose = "The parsed invocation: the lifecycle command, the statement, the store target and every session knob, decided in one pass.")
        impl.symbol("parse", file = "surfaces/relate-cli/src/flags.rs", purpose = "The argv walk: help-wins pre-scan, verbs as first positional, the `--database` and `--` rules, and the usage-error class.")
        impl.symbol("LifecycleCommand", purpose = "The exit-after command table: one variant per verb, so an added verb is a compile error at the dispatcher.")
        impl.symbol("DEFAULT_DB_TARGET", purpose = "The `:memory:` default a run with no store target takes.")
        impl.symbol("cut_to_byte_budget", purpose = "The byte cut beside the row cap; the row cap's one record carries which of the two bound.")
        impl.symbol("Session", file = "surfaces/relate-cli/src/extensions/mcp.rs", purpose = "The mount's MCP server half: the handshake, the route table, the caps and the commit framing.")
        impl.symbol("verify_with_key", purpose = "The one SSHSIG verification both channel flows run.")
        impl.symbol("run", file = "surfaces/relate-cli/src/upgrade_cmd/mod.rs", purpose = "The upgrade sequence: version check, signature, manifest binding, digest, replacement.")
        impl.symbol("install_bundle", purpose = "The skill bundle install, whose file list the drift guard pins.")
        impl.file("surfaces/relate-cli/src/skill/bundle/SKILL.md", purpose = "The agent skill bundle's entry file: the surface-selection table and the reference list a client-API change updates in the same change.")
    ]
}

impl.Bind(ref.component("relate-cli").operation("parse-invocation")) {
    code = [
        impl.symbol("parse", file = "surfaces/relate-cli/src/flags.rs")
        impl.symbol("resolve_db_target")
    ]
}

impl.Bind(ref.component("relate-cli").operation("run-statements")) {
    code = [
        impl.symbol("exec_relate_query")
        impl.symbol("effective_max_bytes")
        impl.symbol("from_flag", file = "surfaces/relate-cli/src/csv_remote.rs")
    ]
}

impl.Bind(ref.component("relate-cli").operation("run-extension")) {
    code = [
        impl.symbol("run_action", file = "surfaces/relate-cli/src/extensions/host/run.rs")
        impl.symbol("Session::drive", file = "surfaces/relate-cli/src/extensions/mcp.rs")
    ]
}

impl.Bind(ref.component("relate-cli").operation("upgrade-release")) {
    code = [
        impl.symbol("verify_sums_signature")
        impl.symbol("bind_signed_version")
    ]
}

impl.Bind(ref.component("relate-cli").operation("manage-skill-bundle")) {
    code = [
        impl.symbol("bundle_drift")
        impl.symbol("ensure_installable")
    ]
}

impl.Bind(ref.invariant("one-argv-grammar")) {
    verified_by = [
        impl.symbol("every_compiled_in_command_word_is_a_command_word")
        impl.symbol("database_flag_names_a_store_even_when_the_path_is_a_command_word")
        impl.symbol("end_of_options_keeps_a_command_word_as_a_statement")
        impl.symbol("format_is_an_alias_of_mode_and_toon_is_a_shortcut")
    ]
}

impl.Bind(ref.invariant("upgrade-verifies-before-replacing")) {
    verified_by = [
        impl.symbol("verify_rejects_the_wrong_key")
        impl.symbol("verify_rejects_a_tampered_message")
        impl.symbol("bind_signed_version_rejects_a_mismatched_or_replayed_manifest")
        impl.symbol("test_list_available_fails_closed_on_a_signature_that_does_not_verify")
        impl.symbol("test_upgrade_fails_closed_on_malformed_releases_json")
    ]
}

impl.Bind(ref.invariant("remote-csv-source-is-granted-not-implied")) {
    verified_by = [
        impl.symbol("load_csv_opt_in_default_denial_and_flag_precedence")
        impl.symbol("without_the_flag_a_url_is_denied_and_the_message_says_why")
        impl.symbol("the_flag_does_not_enable_local_files")
        impl.symbol("serve_does_not_accept_the_flag")
        impl.symbol("a_source_over_the_byte_limit_is_refused_not_truncated")
        impl.symbol("an_https_source_pins_every_redirect_hop_and_an_http_source_does_not")
    ]
}

impl.Bind(ref.invariant("extension-host-owns-the-store")) {
    verified_by = [
        impl.symbol("the_mcp_child_runs_every_tool_under_each_commit_policy")
        impl.symbol("an_mcp_child_without_a_handshake_fails_closed")
        impl.symbol("a_clean_stream_then_a_failed_exit_fails_the_run_and_rolls_back_whole_import")
        impl.symbol("the_pinned_refusals_are_answered_over_the_real_pipes")
    ]
}

impl.Bind(ref.invariant("agent-mode-caps-the-output")) {
    verified_by = [
        impl.symbol("test_max_rows_zero_lifts_the_agent_cap")
        impl.symbol("test_output_bytes_cuts_before_the_row_cap_and_marks_it")
        impl.symbol("test_bad_values_exit_2_before_running")
        impl.symbol("the_byte_cut_keeps_a_prefix_and_never_fewer_than_one_row")
    ]
}
