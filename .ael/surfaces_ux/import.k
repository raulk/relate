# relate-import — bulk CSV / Parquet import into a new store.
#
# R2. The importer's contract is an ordering one: rows are read once, spilled
# to a temporary, and published as a checkpoint plus an empty WAL — so the
# engine never executes an import statement by statement and the destination
# is either a complete store or absent.

import ael
import ael.impl
import ael.ref

ael.Component("relate-import") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Bulk importer"
    statement = "Builds a new store from CSV and Parquet files: node files first (inferring or taking each column's type and building the id map), then relationship files resolved against that map, then one checkpoint and an empty WAL positioned at it."
    rationale = "A dataset load is one pass over input that produces one store. Routing it through the write engine as millions of statements would put a WAL frame and a barrier on every row and make the load's cost a function of the statement path rather than of the input, so the importer owns the bulk path and publishes through the storage toolkit's checkpoint."
    uses = [
        ael.Use(ref.component("relate-storage")) { purpose = "Exclusive destination creation, the checkpoint that publishes the spilled graph, and the empty WAL that positions recovery at it." }
        ael.Use(ref.component("relate-engine-api")) { purpose = "The graph-export contract the checkpoint dump consumes, so the importer names no concrete graph." }
        ael.Use(ref.component("relate-executor")) { purpose = "The in-memory graph the export implements, built up during the pass and handed to the checkpoint." }
        ael.Use(ref.component("relate-catalog")) { purpose = "The interned labels, relationship types and property keys the imported rows are written under, plus the index and constraint definitions a graph type body declares." }
        ael.Use(ref.component("relate-core")) { purpose = "The store URI grammar and the engine errors the destination rules report." }
        ael.Use(ref.component("relate-model")) { purpose = "The typed values an imported column coerces into." }
    ]
    preserves = [
        ref.invariant("import-publishes-a-complete-store")
        ref.invariant("import-peak-memory-is-bounded")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-import"), "import-spill") {
    form = "log"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Append-only for the pass, then read back near-sequentially by the checkpoint dump through a read-ahead window; the file is unlinked when the run ends, whatever the outcome."
    title = "Row spill"
    statement = "The run's temporary rows: each row written once as its encoded record during the pass, then read back through a megabyte read-ahead window by the checkpoint's parallel writers."
    rationale = "The alternative is holding the whole input in memory, which makes a dataset import's peak a function of the file rather than of the graph. A temporary file with one sequential writer and per-thread read windows keeps the pass streaming while still letting the dump read at disk speed."
}

ael.State(ref.component("relate-import"), "import-destination") {
    form = "store"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "The destination either holds one complete store at the requested path, or does not exist; there is no reachable state where a partial store is present."
    phases = ["absent", "creating", "published", "aborted"]
    transitions = [
        ael.Transition {
            from = "absent"
            to = "creating"
            via = [ref.component("relate-import").operation("publish-store")]
            condition = "the destination was created exclusively; an existing path is a conflict refused before any row is read"
        }
        ael.Transition {
            from = "creating"
            to = "published"
            via = [ref.component("relate-import").operation("publish-store")]
            condition = "the checkpoint is durable and the empty WAL is positioned at its LSN"
        }
        ael.Transition {
            from = "creating"
            to = "aborted"
            via = [ref.component("relate-import").operation("publish-store")]
            condition = "the checkpoint or the WAL write failed, or the run was interrupted"
        }
    ]
    title = "Import destination"
    statement = "The store this run creates: a new directory the run owns exclusively, whose manifest and checkpoint appear only when the dump completed."
    preserves = [ref.invariant("import-publishes-a-complete-store")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-import"), "plan-inputs") {
    title = "Plan the input groups"
    statement = "Turns each `TAG=FILE[,FILE...]` argument into a resolved group: expands a glob or a remote URL, reads the first file's header to decide column roles and types, resolves the inline or file-supplied mapping, and refuses a group whose header cannot serve the role it was given."
    effects = ["io"]
    pre = ["No destination was created yet; `--check` runs stop here and write nothing."]
    post = [
        "A group whose header is incompatible with a later file of the same group is a structural error naming both files, not a silently reinterpreted second header."
        "A column role the file cannot carry — a `:TYPE` column in a node file — is refused rather than ignored."
        "A mapping that names a column the file does not have is a usage error before any row is read."
    ]
    errors = {
        Validation = "A structural refusal (a missing id group, a mismatched header, an unknown column in the mapping); exit class 6 at the CLI."
        Usage = "A malformed `TAG=FILE` argument or a missing literal path; exit class 2."
        Conflict = "An existing destination path; exit class 5, and nothing at that path is read or written."
    }
}

ael.Operation(ref.component("relate-import"), "run-import") {
    title = "Run the import"
    statement = "Streams every node file into the spill and the id map, then resolves every relationship file against that map, applying the `fail` or `skip` policy to a bad row and collecting the rejects and their locations for the report."
    writes = [ref.component("relate-import").state("import-spill")]
    effects = ["io", "allocates"]
    pre = [
        "Every group is planned and the destination was created exclusively.",
        "Rows sampled for type inference are the first thousand of a file; a later row that the inferred type cannot hold is a rejected row, not a re-typed column."
    ]
    post = [
        "One row is written to the spill once and never rewritten, so the pass's memory is the id map and the spill's read window rather than the input."
        "Under `fail` the first rejected row ends the run and reports its file and line; under `skip` the row is rejected and counted, and the run continues."
        "A relationship whose endpoint id no node group declared is a structural error before any relationship is written."
    ]
    errors = {
        Validation = "A row the column type cannot hold, or a relationship naming an undeclared id group; the report names file, line and reason."
    }
    preserves = [ref.invariant("import-peak-memory-is-bounded")]
}

ael.Operation(ref.component("relate-import"), "publish-store") {
    interface = ref.interface("snapshot-manifest")
    title = "Publish the store"
    statement = "Dumps the spilled graph as the destination's first checkpoint, writes an empty WAL whose position is that checkpoint's LSN, and — on any failure — removes everything the run created so the requested path is left as it was found."
    writes = [ref.component("relate-import").state("import-destination")]
    effects = ["io"]
    pre = ["The destination directory was created by this run, exclusively."]
    post = [
        "A published store opens with no WAL replay: its snapshot already holds every imported row and its WAL starts at the checkpoint."
        "A failure removes whatever this run created, so a retry with the same path sees a fresh destination or the conflict of a completed earlier run — never a half store."
    ]
    errors = {
        Conflict = "The path existed before the run; nothing was created and nothing is removed."
        Fatal = "A checkpoint or WAL failure; the partial destination is removed and the error names the file."
    }
    preserves = [ref.invariant("import-publishes-a-complete-store")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-import"), "on-error") {
    set_at = "boot"
    values = ["fail", "skip"]
    default = "fail"
    title = "Bad-row policy"
    statement = "Whether a row the inferred column type cannot hold ends the run (`fail`, the default) or is rejected, counted and skipped (`skip`); the report lists the rejects either way."
    rationale = "A load that silently drops a row is a graph missing a record nobody can find later, so the quiet option has to be asked for; and the option that continues must still name every row it dropped."
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("import-publishes-a-complete-store") {
    category = "safety"
    title = "The destination is a complete store or absent"
    statement = "An import creates its destination exclusively and publishes it only through a completed checkpoint plus an empty WAL positioned at that checkpoint; any failure before publication removes everything the run created, so no reachable state leaves a partially written store at the requested path."
    rationale = "A half-published directory is worse than no directory: it opens, it replays a WAL the checkpoint does not cover, and the caller reads a graph that is missing rows it believes it imported."
    scope = [ref.component("relate-import")]
}

ael.Invariant("import-peak-memory-is-bounded") {
    category = "budget"
    description = "Bound: the spill and its one-megabyte read window per reading thread, plus the interning tables the id map and the catalog need. What is not bounded by this claim is the id map itself, which is proportional to the imported node count by construction — a relationship file's endpoints must be resolvable. No automated peak-RSS check binds this invariant yet; the claim is reviewed against `spill.rs` and the checkpoint's sharded writers."
    title = "Import memory does not scale with input bytes"
    statement = "The pass writes each row once to the spill and reads it back through a bounded window, so peak memory is a function of the id map and the read window rather than of the input's size."
    rationale = "The alternative — materializing the input, the graph and the dump at once — makes the importer refuse exactly the datasets it exists for, and its failure would arrive as an allocation abort after an hour of reading."
    scope = [ref.component("relate-import")]
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("import-publishes-a-checkpoint-not-statements") {
    title = "An import publishes a checkpoint, not a statement stream"
    statement = "The importer reads rows once, spills them, and publishes the destination as one checkpoint plus an empty WAL positioned at it, writing through the storage toolkit and the graph-export contract rather than through a `Database`."
    rationale = "Statement-by-statement loading charges a WAL frame, a commit timestamp and — under the default durability tier — a barrier per row, so the load's cost is set by the commit path instead of the input. Owning the ordering here also makes 'complete store or nothing' a property of one function."
    governs = [
        ref.component("relate-import")
        ref.component("relate-import").operation("publish-store")
        ref.component("relate-import").state("import-destination")
    ]
    motivated_by = [ref.invariant("import-publishes-a-complete-store")]
    rejected_alternatives = {
        "load-through-the-facade" = "Executing generated CREATE statements through a `Database` puts a WAL append and a durability barrier on every row and makes an interrupted load leave a store that replays half a file."
        "hold-the-graph-in-memory" = "Keeping the whole import in memory makes the peak a function of the input file and turns a large dataset into an allocation abort after the read."
        "append-directly-to-a-preexisting-store" = "Writing into a store that already exists means the import's rows interleave with live commits and its failure leaves the destination neither the old store nor the new one."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-import")) {
    owns = [impl.glob("surfaces/relate-import/**")]
    code = [
        impl.symbol("run", file = "surfaces/relate-import/src/run.rs", purpose = "One import run: groups planned, nodes then relationships, the report at the end.")
        impl.symbol("publish", file = "surfaces/relate-import/src/store.rs", purpose = "Exclusive create, checkpoint, empty WAL, and the removal of everything a failed run created.")
        impl.symbol("SpillWriter", purpose = "The append-only spill the pass writes and the checkpoint dump reads back.")
        impl.symbol("ImportError", purpose = "The typed refusal set and its exit classes (usage, conflict, validation, fatal).")
    ]
}

impl.Bind(ref.component("relate-import").operation("plan-inputs")) {
    code = [
        impl.symbol("parse_group")
        impl.symbol("resolve_mapping")
    ]
}

impl.Bind(ref.component("relate-import").operation("run-import")) {
    code = [
        impl.symbol("run", file = "surfaces/relate-import/src/run.rs")
        impl.symbol("GraphBuilder::add_rel")
    ]
}

impl.Bind(ref.component("relate-import").operation("publish-store")) {
    code = [
        impl.symbol("publish", file = "surfaces/relate-import/src/store.rs")
        impl.symbol("remove_created")
    ]
}

impl.Bind(ref.invariant("import-publishes-a-complete-store")) {
    verified_by = [
        impl.symbol("an_existing_target_is_a_conflict_and_check_writes_nothing")
        impl.symbol("a_relationship_header_naming_an_undeclared_id_group_is_one_structural_error")
        impl.symbol("a_later_csv_file_with_a_different_header_is_refused_not_read_as_data")
        impl.symbol("bad_rows_fail_or_skip_with_file_and_line")
    ]
}
