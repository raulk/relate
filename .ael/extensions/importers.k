# First-party importer children — `fs-to-graph` and `git-to-graph`.
#
# R1/R2: each is a pure source reader plus a child binary. R2 because each
# owns a bounded working set (the walk's stack, the history's folded
# aggregates) whose size is the only thing standing between a directory
# tree or a git history and the host's memory. Neither opens a store: the
# bound is the whole contract, because the child cannot ask the store how
# much room it has.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# fs-to-graph — the directory walker.
# ---------------------------------------------------------------------------

ael.Component("relate-fs-to-graph") {
    parent = ref.component("extensions")
    runtime = "subprocess_cli"
    title = "fs-to-graph importer child"
    statement = "The `fs-to-graph` child: walks a directory tree iteratively without following symlinks and emits `:Folder` and `:File` nodes plus `CONTAINS` edges as capped `write_cypher` calls through the mount, then creates the `file_content` full-text index with one `update_schema` call."
    rationale = "A compiled-in importer shipped a directory walker in the product binary and needed the `lab` command namespace to reach it. As a child it is a package a user installs, and its three write phases are ordinary tool calls the host commits — the importer owns no store state and cannot corrupt one."
    uses = [
        ael.Use(ref.component("relate-wire")) { purpose = "The capped content read, the record writer and the one stored-path rendering both importers share." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-core")) { reason = "This child needs no engine crate at all; its rows are JSON values and its statements are strings. A dependency on an engine leaf would be the first step toward reading the store.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "The importer computes rows, the host executes them. A walker that planned or executed its own statements would bypass the caps the mount published.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("bounded-line-read"), ref.invariant("importer-working-set-is-bounded"), ref.invariant("importer-refuses-what-it-cannot-represent")]
}

ael.State(ref.component("relate-fs-to-graph"), "walk-cursor") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One cursor per walk; a row is complete before the next path is visited."
    title = "Walk cursor"
    statement = "The walk's explicit stack of open directories and the depth carried beside each one — the iterative traversal's whole working set, so nesting depth costs no call stack."
    rationale = "Recursion over `read_dir` makes the tree's depth a function of the process's stack, so a deeply nested checkout aborts the child with a stack overflow instead of a refusal. An explicit stack makes depth a heap number the walk itself controls."
    preserves = [ref.invariant("importer-working-set-is-bounded")]
}

ael.Operation(ref.component("relate-fs-to-graph"), "walk-tree") {
    interface = ref.interface("extension-mount")
    title = "Walk a directory tree"
    statement = "Traverse a root's entries depth-first over an explicit stack, skipping symlinks, applying the `--ignore-patterns` rules and the dotfile rule, and yielding the folder, file and edge rows the walk's three phases send."
    writes = [ref.component("relate-fs-to-graph").state("walk-cursor")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "The root is a directory the child can read; the resolved `DIR` already refused a path that is not one."
        "Every `--ignore-patterns` value is exactly one path component, already classified by its trailing slash."
    ]
    post = [
        "The walk is iterative, so a deeply nested tree costs heap rather than call stack."
        "A symlink is recorded as a file row and never followed, so a cycle in the tree cannot make the walk diverge."
        "A matched directory is pruned entirely rather than filtered after descending into it."
        "Content is captured only for a regular file whose leading probe decodes as text with no NUL byte; a binary file carries no `content` rather than a truncated or lossy one."
    ]
    errors = {
        Refused = "An unreadable directory, an ignored pattern that is not one path component, or an oversized content read fails the walk with the child's wording on stderr; the phases already committed stay committed under per-batch framing."
    }
    preserves = [ref.invariant("importer-working-set-is-bounded"), ref.invariant("importer-refuses-what-it-cannot-represent")]
}

ael.Operation(ref.component("relate-fs-to-graph"), "capture-content") {
    title = "Capture a file's text content"
    statement = "Read at most the configured content cap from a file's head, decide whether the bytes are text, and return the content or nothing — never a partial or replacement-character version of a binary file."
    effects = ["io", "blocking", "allocates"]
    post = [
        "The read is capped, so an arbitrarily large file costs the cap and not the file."
        "A file with a NUL byte, or one whose bytes are not valid UTF-8, carries no content rather than a lossy one — a node's `content` is either the file's text or absent."
        "A file past the cap carries no content: the importer refuses to store a prefix that would read as the whole file."
        "I/O failures propagate as the walk's failure, never as an empty content."
    ]
    preserves = [ref.invariant("importer-refuses-what-it-cannot-represent"), ref.invariant("bounded-line-read")]
}

# ---------------------------------------------------------------------------
# git-to-graph — the history reader.
# ---------------------------------------------------------------------------

ael.Component("relate-git-to-graph") {
    parent = ref.component("extensions")
    runtime = "subprocess_cli"
    title = "git-to-graph importer child"
    statement = "The `git-to-graph` child: runs one `git log` with a pinned argv, parses its `-z` output into typed commits, folds the history into bounded pre-write aggregates, and emits `:Person`, `:Commit` and `:File` nodes with `AUTHORED`, `TOUCHED` and `CO_CHANGED` edges as capped batches."
    rationale = "The history is read once and folded before the first write, because a per-batch import that discovered the `CO_CHANGED` pair count after the first batch had already committed could not refuse it. Bounding the fold makes the refusal land before any store state exists."
    uses = [
        ael.Use(ref.component("relate-wire")) { purpose = "The capped `git log` read, the bounded stderr drain and the shared stored-path rendering that joins the fs importer's `:File.path` keys." }
        ael.Use(ref.component("relate-core")) { purpose = "The temporal parser that turns a `%aI` author date into an instant, so two commits' author times compare across offsets instead of by their local spelling." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-executor")) { reason = "The child plans rows, the host executes them. A child that planned its own statements would choose its own batch sizes beside the caps the handshake published.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-planner")) { reason = "The importer's `plan` is a row plan — bounded aggregates and lazily generated batches — not a query plan; reaching the planner would pull a query engine into an installed package.", per = [ref.constraint("engine-leaf-purity")] }
    ]
    preserves = [ref.invariant("bounded-line-read"), ref.invariant("importer-working-set-is-bounded"), ref.invariant("importer-refuses-what-it-cannot-represent")]
}

ael.State(ref.component("relate-git-to-graph"), "history-plan") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Built entirely before the first write; the phases generate their rows from it lazily, one chunk at a time."
    title = "Pre-write plan"
    statement = "The bounded fold of a history into what the six write phases need — persons keyed by greatest author date, commits, files, authored and touched edges, and the distinct co-changed pairs — with each phase's rows generated on demand rather than materialised."
    rationale = "The pair set is the one thing a history cannot be streamed through, because a pair's first occurrence must be followed by every later commit to keep the count distinct. Folding it up front keeps the rest of the history streamed and puts the one refusal that needs the whole set before any write."
    preserves = [ref.invariant("importer-working-set-is-bounded")]
}

ael.Operation(ref.component("relate-git-to-graph"), "read-history") {
    title = "Read a checkout's history"
    statement = "Run `git log` once with the pinned argv and a null stdin, read its stdout under the log cap, drain its stderr under the bounded drain, and parse the `-z` records into typed commits."
    effects = ["io", "blocking", "allocates"]
    pre = [
        "The `DIR` positional resolved to a directory and `git` is on `PATH`.",
        "`--max-changeset` is at or below its accepted maximum; a larger value is a refusal, never a clamp."
    ]
    post = [
        "The parser is a pure function over the raw bytes: a malformed record is an error naming that record, never a dropped path or a fabricated default."
        "An author date outside the `%aI` shape, or one the engine's temporal parser rejects, is an error naming the value rather than a fabricated instant."
        "Output past the log cap is the typed `LogTooLarge` refusal, not a truncated history — half a history would silently under-count the pair set."
        "Nothing past the cap is parsed, so the cap bounds the parse as well as the read."
    ]
    errors = {
        LogTooLarge = "`git` wrote the byte that would exceed the stdout cap; the refusal names the cap in bytes and in MiB."
        MissingGit = "The `git` program was not found on `PATH` — a typed refusal, never an empty history."
        MalformedRecord = "A record did not have the pinned separators, or held a field the format does not allow; the refusal names the record."
        NonZeroExit = "`git` failed; its trimmed stderr rides the refusal so the user sees git's own message."
    }
    preserves = [ref.invariant("bounded-line-read"), ref.invariant("importer-refuses-what-it-cannot-represent")]
}

ael.Operation(ref.component("relate-git-to-graph"), "build-plan") {
    title = "Fold the history into a bounded plan"
    statement = "Re-root every git path at `DIR`, fold the commits into the six phases' aggregates, and count the distinct co-changed pairs — refusing past the pair cap before the range indexes and the first batch."
    writes = [ref.component("relate-git-to-graph").state("history-plan")]
    effects = ["allocates", "blocking"]
    pre = ["The history was read whole; a partial read never reaches the fold."]
    post = [
        "A git path that is not an ordinary relative path refuses with the commit record that carried it, so the refusal names where to look."
        "A changeset larger than `--max-changeset` contributes no pairs, so one merge commit cannot explode the pair set."
        "A commit listing one path twice plans one `TOUCHED` row, so the same edge is not counted twice."
        "The pair count is decided here and nowhere else: past the cap the import fails before any store state exists."
    ]
    errors = {
        TooManyPairs = "The distinct pair count passed the cap; the refusal names the cap, and no index was created and no batch was sent."
        UnsafePath = "A path held a component that is not an ordinary relative one; the refusal names the commit, the path as git rendered it, and which part of the rule refused it."
    }
    preserves = [ref.invariant("importer-working-set-is-bounded"), ref.invariant("importer-refuses-what-it-cannot-represent")]
}

ael.Operation(ref.component("relate-git-to-graph"), "emit-phases") {
    interface = ref.interface("extension-mount")
    title = "Emit the six write phases"
    statement = "Send the range indexes as one `update_schema` call, then the six parameterized `UNWIND $rows` phases as capped batches — each its own transaction under per-batch framing — and the subject index after the last write."
    reads = [ref.component("relate-git-to-graph").state("history-plan")]
    effects = ["io", "blocking", "allocates"]
    post = [
        "The range indexes are created before the first write and the full-text index after the last, each at the point in the session the child places it."
        "Every edge phase `MERGE`s, so a re-run over a partially imported store completes it rather than duplicating it."
        "Only one chunk is materialised at a time: a phase's rows are generated from the plan lazily, which is what lets the pair cap be raised without raising the transient memory."
        "Each batch is its own transaction, so one whole-import transaction cannot serialise the history's whole redo as a single WAL record past the store's per-commit payload cap."
    ]
    errors = {
        StreamTooLarge = "Under whole-import framing the run's request stream would cross the stream cap; the child refuses first with the importer-flavoured message, so the host is not left killing a child mid-call."
    }
    preserves = [ref.invariant("importer-working-set-is-bounded"), ref.invariant("whole-run-cap-is-whole-import-only")]
}

# ---------------------------------------------------------------------------
# The two importers' shared invariants.
# ---------------------------------------------------------------------------

ael.Invariant("importer-working-set-is-bounded") {
    category = "budget"
    title = "An importer's working set is bounded by its caps, not by the tree"
    statement = "Both importer children hold a working set bounded by named caps and never by the input's own size: the file walk's stack is per open directory and never the call stack, a file's content is capped, the git log is capped and nothing past the cap is parsed, the pair set is capped, and each write phase materialises one chunk at a time rather than the whole phase."
    rationale = "A child runs inside the host's process tree and cannot ask the store how much room is left, so the only defence against a hundred-gigabyte tree is that nothing in the importer grows with it. Every bound names its number so a raise is a deliberate, reviewable edit rather than an emergent one."
    scope = [ref.component("relate-fs-to-graph"), ref.component("relate-git-to-graph")]
}

ael.Invariant("importer-refuses-what-it-cannot-represent") {
    category = "safety",
    title = "An importer refuses rather than approximating"
    statement = "Neither importer stores a value it cannot represent faithfully: a binary or oversized file carries no `content` instead of a truncated or lossy one, a malformed git record or an unparsable author date is an error naming the record rather than a dropped path or fabricated instant, and a path that is not an ordinary relative one is refused naming the commit that carried it."
    rationale = "The imported graph is evidence a user queries as if it were the filesystem or the history. A dropped path or a defaulted timestamp is not a smaller answer — it is a wrong one the user has no way to detect, so the importer's failures have to be loud at the point they happen."
    scope = [ref.component("relate-fs-to-graph"), ref.component("relate-git-to-graph")]
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-fs-to-graph")) {
    owns = [impl.glob("extensions/relate-fs-to-graph/**")]
    code = [
        impl.symbol("walk")
        impl.symbol("Opts")
        impl.symbol("IgnorePattern")
        impl.symbol("DEFAULT_MAX_CONTENT_BYTES")
        impl.symbol("WRITE_FOLDERS")
        impl.symbol("WRITE_FILES")
        impl.symbol("WRITE_EDGES")
        impl.symbol("INDEX_FILE_CONTENT")
    ]
}

impl.Bind(ref.component("relate-fs-to-graph").state("walk-cursor")) {
    code = [impl.symbol("walk"), impl.symbol("walk_dir")]
    verified_by = [impl.symbol("walk_handles_a_deeply_nested_tree_without_recursion")]
}

impl.Bind(ref.component("relate-fs-to-graph").operation("walk-tree")) {
    code = [impl.symbol("walk")]
    verified_by = [
        impl.symbol("walk_skips_dotfiles_and_counts_edges")
        impl.symbol("walk_never_follows_symlinks")
        impl.symbol("walk_prunes_a_matched_directory_entirely")
        impl.symbol("walk_skips_a_bare_matched_file")
        impl.symbol("walk_ignore_patterns_compose_with_the_dotfile_rule")
        impl.symbol("walk_includes_dotfiles_when_asked")
        impl.symbol("ignore_pattern_parse_rejects_a_name_that_is_not_one_component")
        impl.symbol("ignore_pattern_matches_by_exact_name_only")
    ]
}

impl.Bind(ref.component("relate-fs-to-graph").operation("capture-content")) {
    code = [impl.symbol("capture_content")]
    verified_by = [
        impl.symbol("capture_content_keeps_valid_prefix_when_tail_is_binary")
        impl.symbol("capture_content_rejects_nul_bytes")
        impl.symbol("capture_content_rejects_invalid_utf8")
        impl.symbol("capture_content_rejects_oversized_files")
        impl.symbol("capture_content_can_be_disabled")
        impl.symbol("capture_content_propagates_io_errors")
    ]
}

impl.Bind(ref.component("relate-git-to-graph")) {
    owns = [impl.glob("extensions/relate-git-to-graph/**")]
    code = [
        impl.symbol("read_history")
        impl.symbol("parse_log")
        impl.symbol("build")
        impl.symbol("Plan")
        impl.symbol("ImportError")
        impl.symbol("PathRefusal")
        impl.symbol("MAX_LOG_BYTES")
        impl.symbol("MAX_CO_CHANGED_PAIRS")
        impl.symbol("MAX_CHANGESET")
        impl.symbol("RANGE_INDEXES")
    ]
}

impl.Bind(ref.component("relate-git-to-graph").state("history-plan")) {
    code = [impl.symbol("Plan"), impl.symbol("build"), impl.symbol("Plan::phases", file = "extensions/relate-git-to-graph/src/plan.rs")]
    verified_by = [
        impl.symbol("the_phases_carry_the_planned_rows_in_adr_0376s_order")
        impl.symbol("co_changed_pair_counts_skip_oversized_changesets")
        impl.symbol("a_commit_listing_one_path_twice_plans_one_touched_row")
    ]
}

impl.Bind(ref.component("relate-git-to-graph").operation("read-history")) {
    code = [impl.symbol("read_history"), impl.symbol("parse_log"), impl.symbol("GitCommit::authored_instant", file = "extensions/relate-git-to-graph/src/git_log.rs")]
    verified_by = [
        impl.symbol("read_history_maps_the_byte_past_the_cap_to_log_too_large")
        impl.symbol("run_command_reads_output_exactly_at_the_cap")
        impl.symbol("parser_names_a_malformed_record")
        impl.symbol("parser_rejects_output_that_does_not_start_with_a_record_separator")
        impl.symbol("a_missing_git_program_is_the_typed_refusal")
        impl.symbol("a_non_zero_exit_carries_trimmed_stderr")
        impl.symbol("authored_instant_rejects_malformed_dates")
        impl.symbol("authored_instant_orders_by_instant_not_by_local_spelling")
        impl.symbol("argv_pins_the_adr_invocation_and_appends_optional_filters")
    ]
}

impl.Bind(ref.component("relate-git-to-graph").operation("build-plan")) {
    code = [impl.symbol("build"), impl.symbol("ImportError"), impl.symbol("PathRefusal")]
    verified_by = [
        impl.symbol("too_many_pairs_fails_while_building_the_plan")
        impl.symbol("mapped_path_rejects_non_normal_components_naming_the_commit_record")
        impl.symbol("mapped_path_pushes_every_component_onto_dir")
        impl.symbol("person_name_is_the_greatest_author_date_across_a_rebase")
        impl.symbol("the_canonical_history_fixture_plans_the_documented_counts")
    ]
}

impl.Bind(ref.component("relate-git-to-graph").operation("emit-phases")) {
    code = [impl.symbol("Plan::phases", file = "extensions/relate-git-to-graph/src/plan.rs"), impl.symbol("RANGE_INDEXES"), impl.symbol("INDEX_COMMIT_SUBJECT")]
    verified_by = [impl.symbol("the_phases_carry_the_planned_rows_in_adr_0376s_order")]
}

impl.Bind(ref.invariant("importer-working-set-is-bounded")) {
    verified_by = [
        impl.symbol("walk_handles_a_deeply_nested_tree_without_recursion")
        impl.symbol("read_history_maps_the_byte_past_the_cap_to_log_too_large")
        impl.symbol("too_many_pairs_fails_while_building_the_plan")
    ]
}

impl.Bind(ref.invariant("importer-refuses-what-it-cannot-represent")) {
    verified_by = [
        impl.symbol("parser_names_a_malformed_record")
        impl.symbol("authored_instant_rejects_malformed_dates")
        impl.symbol("mapped_path_rejects_non_normal_components_naming_the_commit_record")
        impl.symbol("capture_content_rejects_oversized_files")
    ]
}
