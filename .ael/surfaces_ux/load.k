# relate-load — subgraph sync with Neo4j / Aura.
#
# R2. One HTTP Query API v2 client, two directions: `pull` reads a remote
# subgraph into a local store, `push` writes a local subgraph out. The
# contracts a diff can break are the ones a remote store makes expensive to
# undo: an additive push that never deletes, a typed wire that never
# downgrades a value, and credentials that never reach a line of output.

import ael
import ael.impl
import ael.ref

ael.Component("relate-load") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Subgraph sync"
    statement = "The Query API v2 client and both sync directions: `pull` streams a remote subgraph's rows into a local store under a source identity, and `push` reads a local scope, derives merge keys from the store's own uniqueness constraints, and sends batched parameterized writes to the remote."
    rationale = "Pull and push are mirrors over one client and one credential file, so a change to the wire version, the typed-value decoder or the redirect posture is one change for both directions. Splitting them would let the two halves disagree about what a remote value is."
    uses = [
        ael.Use(ref.component("database")) { purpose = "The local store both directions read and write, and the notification and stats facts the report carries." }
        ael.Use(ref.component("relate-core")) { purpose = "The engine errors a local write can raise while a batch of pulled elements is applied." }
        ael.Use(ref.component("relate-model")) { purpose = "The value algebra a pulled JSON or typed cell decodes into and a pushed value is rendered from." }
        ael.Use(ref.component("relate-parser")) { purpose = "Parses the remote's uniqueness-constraint statements so the push's merge keys come from the store rather than from a flag." }
        ael.Use(ref.component("relate-splitter")) { purpose = "Splits the remote side's multi-statement shape before parsing each statement." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Renders a pushed value as a Cypher literal for the report and for a dry run's statement preview." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-http")) { reason = "The loader is the client of the Query API, not a server of it; importing the HTTP surface would let one binary serve the API it is consuming and would put a server's request lifecycle inside a CLI subcommand.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [
        ref.invariant("push-is-additive-and-idempotent")
        ref.invariant("sync-credentials-never-reach-output")
        ref.invariant("sync-wire-never-downgrades-a-value")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-load"), "remote-credentials") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "immutable"
    consistency = "Resolved once per run from one source (an env file, a flag value, or the process environment); the values are never re-read and never written anywhere."
    title = "Remote credentials"
    statement = "The remote's URI, username, password and database name for one run, with the password excluded from the type's debug rendering."
    rationale = "Every failure path past this point can print something, so the only place the secret can be made unprintable is the type itself — a redaction applied at each printer is one forgotten printer away from a password in a CI log."
    preserves = [ref.invariant("sync-credentials-never-reach-output")]
}

ael.State(ref.component("relate-load"), "pull-id-map") {
    form = "cache"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    invalidation = "Lives exactly as long as one pull: the map is built as elements arrive and dropped with the run, so a later statement's relationship endpoints resolve through it and no run resolves through another's."
    title = "Pulled element map"
    statement = "The remote element id to local node id map for one pull, accumulated across every statement so a relationship arriving in a later batch still resolves its endpoints."
    rationale = "The remote hands out ids that mean nothing locally and may repeat across statements for the same element; without one run-scoped map the same remote node would be inserted once per statement that mentioned it."
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-load"), "read-credentials") {
    title = "Read the remote credentials"
    statement = "Resolves the remote's URI, user, password and database from an env file (`--from FILE` / `--to FILE`), a URI with userinfo, or the process environment, strips a pasted `KEY=` prefix, and warns when the env file is readable by others."
    writes = [ref.component("relate-load").state("remote-credentials")]
    effects = ["io"]
    pre = ["At most one credential source is named; a missing required field is a usage error naming the variable."]
    post = [
        "The password is redacted in the type's debug rendering, so no error path, report or trace can print it."
        "A world-readable env file is used and warned about, not refused — the warning names the path and the `chmod` that clears it."
    ]
    errors = {
        Io = "An unreadable env file; the message names the path and never the contents."
        Usage = "A missing URI, user, password or an invalid database name; the message names the missing key."
    }
    preserves = [ref.invariant("sync-credentials-never-reach-output")]
}

ael.Operation(ref.component("relate-load"), "pull-subgraph") {
    title = "Pull a subgraph"
    statement = "Runs the shape query over Query API v2, decodes each streamed row's typed values, extracts the subgraph (nodes and relationships, deduped across the whole load), and applies it to the local store in batches — one transaction per flush, under a source identity."
    reads = [ref.component("relate-load").state("remote-credentials")]
    writes = [ref.component("relate-load").state("pull-id-map")]
    effects = ["io", "blocking"]
    pre = [
        "The shape query returns a graph shape; a scalar- or map-returning query is refused before the load starts."
        "The destination is empty or was written by an earlier pull from the same source; a non-empty unrelated destination is refused."
    ]
    post = [
        "No statement's whole body and no extracted subgraph is held in memory: rows materialize in flush-sized batches and each flush is one transaction."
        "The dialect the remote reports is asserted on the first request; a remote that refuses the typed request fails with the dialect context rather than a generic HTTP error."
        "A value the engine cannot represent fails before it is written, so a partially typed node is never created."
        "The remote's uniqueness constraints and indexes travel with the pulled graph, so a later push derives the same merge keys the remote does."
    ]
    errors = {
        QueryApiError = "A refused, unauthorized or wrongly shaped request; the message carries the remote's own error text and the HTTP status."
        LoadError = "A decode or local-write failure; the elements applied before it are reported in the stats."
    }
    satisfies = [ref.requirement("one-artifact-embedding")]
}

ael.Operation(ref.component("relate-load"), "push-subgraph") {
    title = "Push a subgraph"
    statement = "Reads the requested local scope (a query, a label set, a relationship-type set, or the whole store), derives merge keys from the store's uniqueness constraints, pre-reads the remote's current keyed rows, classifies each entity, and sends batched parameterized `UNWIND` statements under the update policy."
    reads = [ref.component("relate-load").state("remote-credentials")]
    effects = ["io", "blocking"]
    pre = [
        "Exactly one scope is named; an empty label or type name is refused rather than matching everything."
        "A non-zero batch size; zero is refused before any work."
    ]
    post = [
        "Nothing is deleted on the remote: an unkeyed label is skipped and counted, or created on explicit opt-in; there is no delete policy in this version."
        "Every value travels as a bound parameter, never as text spliced into a statement, so a property value can never change the statement's shape."
        "A dry run reports the classified statements and sends no write at all."
        "A failed batch reports how many entities landed before it, so a caller can resume rather than guess."
    ]
    errors = {
        LoadError = "A pre-read, classification or write failure; the report names the entity kind, the batch and what had already landed."
        Usage = "A malformed policy word, key specification or batch size; refused before any remote request."
    }
    preserves = [ref.invariant("push-is-additive-and-idempotent")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("push-is-additive-and-idempotent") {
    category = "safety"
    title = "A push never deletes and never duplicates"
    statement = "A push creates and updates only: a second push of the same scope creates nothing and updates the existing rows, an unkeyed label is skipped and counted unless creation is opted into, and no flag in this version deletes a remote entity."
    rationale = "The remote is usually the system of record that other clients read. A push that removed what the local scope did not mention would delete rows the local store never knew about, and the only recovery is the remote's own backup — whose age the pushing side cannot see."
    scope = [ref.component("relate-load")]
}

ael.Invariant("sync-credentials-never-reach-output") {
    category = "security"
    title = "A remote password never reaches output"
    statement = "The password is excluded from the credentials type's debug rendering, is never included in an error message, a report or a warning, and an env file's path is named while its contents are not; a pasted `KEY=value` line is stripped so a quoted export file still parses."
    rationale = "Sync failures are read in CI logs and pasted into issues. A redaction applied at each printer is one forgotten printer away from publishing a credential, and the leak is permanent once the log is public."
    scope = [ref.component("relate-load")]
}

ael.Invariant("sync-wire-never-downgrades-a-value") {
    category = "consistency"
    title = "The sync wire carries typed values"
    statement = "Both directions ask for and send the lowest typed wire version the remote supports; a typed cell decodes into the engine's own value variant, and a refusal of the typed request fails the run with the dialect context instead of falling back to a lossy representation."
    rationale = "A JSON-only wire flattens temporals, durations and points into strings whose type is only reconstructable by guessing. Falling back quietly would make a pulled graph depend on which remote answered rather than on what the data was."
    scope = [ref.component("relate-load")]
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("push-sends-bound-parameters") {
    title = "A push sends bound parameters, never spliced text"
    statement = "Every pushed property value is carried as a query parameter of a batched `UNWIND row` statement; only identifiers the store's own catalog supplies (labels, relationship types, property keys) are rendered into statement text, and those through the one Cypher-identifier renderer."
    rationale = "The remote executes the statement, so a value spliced as text is remote code execution with the credentials of the push. Parameters also make the statement shape one compiled plan the remote can cache across batches, so the safe form is also the fast one."
    governs = [
        ref.component("relate-load").operation("push-subgraph")
        ref.component("relate-load")
    ]
    motivated_by = [ref.invariant("push-is-additive-and-idempotent")]
    rejected_alternatives = {
        "render-literals-into-the-statement" = "A property value holding a quote or a `}` changes the statement's shape; escaping it correctly is the same problem as parameter binding, solved worse."
        "send-one-statement-per-entity" = "One round trip per node makes a subgraph push latency-bound and hands the remote a different plan for every entity."
        "use-the-remote-s-dump-restore" = "A dump and restore replaces the remote's store wholesale, which is precisely the destructive capability this direction refuses to have."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-load")) {
    owns = [impl.glob("surfaces/relate-load/**")]
    code = [
        impl.symbol("StreamingLoad", purpose = "The streaming pull: rows off the HTTP stream, one run-scoped element map, flush-sized transactions.")
        impl.symbol("Credentials", purpose = "The remote connection fields whose debug rendering redacts the password.")
        impl.symbol("push", file = "surfaces/relate-load/src/push/mod.rs", purpose = "The push entry point: scope, keys, pre-read, classification and batched writes.")
        impl.symbol("UpdatePolicy", purpose = "The add / replace / skip policy vocabulary and its one flag spelling.")
        impl.symbol("load_streaming", purpose = "The pull entry point the CLI's `pull` verb calls.")
    ]
}

impl.Bind(ref.component("relate-load").operation("read-credentials")) {
    code = [
        impl.symbol("Credentials::from_env_file")
        impl.symbol("Credentials::fmt")
        impl.symbol("strip_assigned")
    ]
}

impl.Bind(ref.component("relate-load").operation("pull-subgraph")) {
    code = [
        impl.symbol("load_streaming")
        impl.symbol("StreamingLoad::push_rows")
        impl.symbol("assert_graph_shape")
    ]
}

impl.Bind(ref.component("relate-load").operation("push-subgraph")) {
    code = [
        impl.symbol("push", file = "surfaces/relate-load/src/push/mod.rs")
        impl.symbol("read_merge_keys")
        impl.symbol("send_batches")
    ]
}

impl.Bind(ref.invariant("push-is-additive-and-idempotent")) {
    verified_by = [
        impl.symbol("re_push_creates_nothing_and_updates_the_existing")
        impl.symbol("delta_push_creates_only_additions_and_updates_the_rest")
        impl.symbol("dry_run_never_touches_the_remote")
        impl.symbol("failed_batch_reports_what_landed")
        impl.symbol("unkeyed_labels_are_skipped_and_counted_then_created_on_opt_in")
        impl.symbol("replace_and_add_policies_differ_in_the_set_operator")
    ]
}

impl.Bind(ref.invariant("sync-credentials-never-reach-output")) {
    verified_by = [
        impl.symbol("debug_redacts_password")
        impl.symbol("from_env_file_strips_pasted_password_line")
        impl.symbol("permissive_env_file_warns_naming_path_and_chmod")
        impl.symbol("missing_file_is_io")
    ]
}

impl.Bind(ref.invariant("sync-wire-never-downgrades-a-value")) {
    verified_by = [
        impl.symbol("streaming_load_requests_typed_json_on_every_statement")
        impl.symbol("write_batches_send_the_lowest_typed_request_version")
        impl.symbol("a_415_on_the_typed_request_fails_with_the_dialect_context")
        impl.symbol("streaming_batches_dedupe_repeated_endpoints")
    ]
}
