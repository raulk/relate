# testing/xtask — the workspace maintenance command.
#
# `cargo xtask` is the one place the repository's dependency rules become a
# verdict instead of a review opinion: it reads `cargo metadata`, classifies
# every member by its directory and judges every internal edge. The three
# repo-local guards it runs beside the boundary verdict (the executor
# `Vec<Row>` allowlist, the facade fixture copy, the wasm npm manifest) share
# one property with it — each one either names the file it could not read or
# names the item it rejects, and neither reports clean.

import ael
import ael.impl
import ael.ref

ael.Component("xtask") {
    parent = ref.component("testing-harnesses")
    runtime = "in_process_rust_crate"
    title = "Workspace maintenance command"
    statement = "`cargo xtask`: the boundary checker over `cargo metadata` — placement (R5) and the dependency rules R1, R2, R3, R7, R8, R9 — plus the package-drift check for the `relate` facade, the executor `Vec<Row>` allowlist (ADR-0555), the facade fixture-copy drift guard and the wasm npm-package manifest guard."
    rationale = "Every rule about which crate may depend on which is a fact about `Cargo.toml`, and a fact about `Cargo.toml` is only enforced by something that reads it. The checker is deliberately outside `default-members` and declares no workspace crate: a checker that is also a node in the graph it judges makes its own manifest part of the verdict, so a boundary break can hide behind the checker's build order or disappear when the checker is dropped."
    forbids = [
        ael.Forbid(ref.component("engine")) { reason = "The boundary checker must not be a node in the graph it judges: linking an engine crate puts the checker's own manifest inside the verdict it prints.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("surfaces")) { reason = "A surface dependency would make the checker a product binary's sibling and give it a reason to grow a runtime dependency the maintenance path must not have.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("extensions")) { reason = "The extension children are spawned, never linked; the checker reads their manifests as text and must stay outside that trust boundary.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("one-boundary-rule-per-dependency"), ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

# ---------------------------------------------------------------------------
# Operations — one per caller contract. `check-boundaries` runs the three
# repo-local guards under its own verdict, so its exit status covers all four.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("xtask"), "check-boundaries") {
    title = "Check workspace boundaries"
    statement = "Reads `cargo metadata --format-version 1 --no-deps`, classifies every workspace member by its directory as engine / surface / testing / extensions, and judges every workspace-internal dependency edge by kind (normal, dev, build) against rules R1, R2, R3, R5, R7, R8 and R9 — then folds the three repo-local guards into the same verdict and exit status."
    calls = [
        ref.component("xtask").operation("check-row-vec")
        ref.component("xtask").operation("check-fixture-sync")
        ref.component("xtask").operation("check-wasm-package")
    ]
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "`cargo` (or `$CARGO`) resolves and `cargo metadata --no-deps` succeeds at the workspace root."
        "Every member sits directly under `relate/`, `surfaces/`, `testing/` or `extensions/`; a member outside them is itself a finding rather than an error."
    ]
    post = [
        "Exit 0 with no output only when every member is placed at depth two under one of the four groups and every internal edge satisfies its rule."
        "Each violation prints one line — `<from> -> <to> (<kind>): <rule>` for an edge, `<pkg> (<dir>): R5` for a misplaced member — and the run exits 1 after printing all of them."
        "A dev edge between two workspace members is a real edge: the rules judge it, so a test-only tie cannot become the route a forbidden normal edge takes."
        "Duplicate edges (the same pair at the same kind, through two manifest spellings) count once."
    ]
    errors = {
        Violation = "At least one violation; exit 1. The itemized lines are the whole report."
        UnreadableGraph = "Usage error or `cargo metadata` failure; exit 2. Deliberately distinct from 1, so a broken toolchain is never read as a boundary break and a boundary break is never read as a toolchain failure."
    }
    preserves = [ref.invariant("one-boundary-rule-per-dependency"), ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

ael.Operation(ref.component("xtask"), "check-package") {
    title = "Check the packaged facade"
    statement = "Packages `relate` with `cargo package --no-verify`, extracts the `.crate` tarball, appends a `[patch.crates-io]` table mapping every member of the facade's transitive workspace closure to its workspace path, and builds the extracted lib and all its examples under that patch — then verifies from the typed cargo build records that every closure member and the extracted facade produced a compiler artifact whose manifest is the workspace one."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = [
        "The workspace contains the `relate` facade and the facade's closure resolves from the workspace manifests' normal and build edges."
        "`tar` is on PATH to extract the tarball, and the system temp dir is writable; nothing is written inside the repository."
    ]
    post = [
        "Exit 0 only when the extracted lib and every extracted example built, and every closure member's compiler artifact names the workspace manifest."
        "A patch entry cargo silently replaced with a registry copy is a failure: the verdict comes from the build records, not from the exit status of the build."
        "The scratch directory is removed on every exit path, a panic included."
    ]
    errors = {
        BuildFailed = "Packaging, extraction or the patched build failed; exit 1 with the compiler diagnostics on stderr."
        CouldNotRun = "A `cargo metadata` failure, a workspace without the facade, an unresolvable root or an unusable scratch dir; exit 2."
    }
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

ael.Operation(ref.component("xtask"), "check-row-vec") {
    title = "Check the unbounded-row allowlist"
    statement = "Scans non-test functions under `relate/relate-executor/src` whose return type is `Vec<Row>` or `Result<Vec<Row>>` and fails any that `testing/xtask/row_vec_allowlist.txt` does not list with a reason — and fails a listed function that no longer exists, so an exemption cannot outlive the code it exempted."
    effects = { has = ["io"], forbids = ["unsafe", "allocates"] }
    pre = ["The allowlist file parses: one `path::fn reason` entry per line, the reason non-empty."]
    post = [
        "Every violation prints as `<file>::<fn>: <reason>` and exits 1."
        "An allowlist entry naming a function the scan no longer finds is itself a violation: the list is a live exemption, not a historical record."
    ]
    errors = {
        Violation = "An unlisted carrier or a stale entry; exit 1."
        UnreadableInput = "The allowlist or the executor source tree cannot be read; exit 2."
    }
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

ael.Operation(ref.component("xtask"), "check-fixture-sync") {
    title = "Check the facade fixture copy"
    statement = "Compares the crate-local tree at `relate/relate/tests/fixtures/pre_adr0084_default_wal/` with the tree `relate-storage` owns at `relate/relate-storage/tests/fixtures/pre_adr0084_default_wal/`, file for file and byte for byte, and reports either side's missing, extra or drifted file."
    effects = { has = ["io"], forbids = ["unsafe", "allocates"] }
    pre = ["Both trees exist; the storage-owned tree is the source and the facade's copy is the duplicate."]
    post = [
        "Identical trees are clean; a missing file, an extra file or one drifted byte prints as `<tree>/<rel-path>: <reason>` and exits 1."
        "A missing *source* tree is exit 2, not clean — the guard has nothing to compare and says so."
    ]
    errors = {
        Drift = "A file is missing, extra or differs; exit 1."
        UnreadableInput = "Either tree cannot be read; exit 2."
    }
    rationale = "A golden store copied into a second crate drifts silently the moment one side is regenerated; the bytes are the fixture, so the comparison has to be byte-level and both directions."
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

ael.Operation(ref.component("xtask"), "check-wasm-package") {
    title = "Check the wasm npm manifest"
    statement = "Cross-checks the wasm bundle's npm `package.json.template` against the files its build produces: every emitted file (the copied `js/` directory, the wasm-bindgen output, `snippets/`, the README stamped from `npm/README.md`) must be listed in `files`, every `files` entry must name something the build produces, and every `exports` subpath must point at a `files` entry."
    effects = { has = ["io"], forbids = ["unsafe", "allocates"] }
    pre = ["The template parses as JSON and the `js/` tree is present at its build location."]
    post = [
        "A disagreement — in either direction — prints as `<path>: <reason>` and exits 1."
        "An unreadable or unparsable template, an absent `js/` tree or a missing `npm/README.md` exits 2 rather than reporting the resulting empty set as agreement."
    ]
    errors = {
        Disagreement = "The manifest and the build output disagree; exit 1."
        UnreadableInput = "The template, the `js/` tree or the README cannot be read or parsed; exit 2."
    }
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

# ---------------------------------------------------------------------------
# Invariants — the two properties every future rule and guard has to keep.
# ---------------------------------------------------------------------------

ael.Invariant("one-boundary-rule-per-dependency") {
    category = "consistency"
    title = "Every dependency rule is one arm of one function"
    statement = "The R1/R2/R3/R5/R7/R8/R9 verdicts are produced by one classification of a member's directory and one `(group, dependency kind, target placement)` function; a new group, a new dependency kind or a new special-cased crate extends those two, and no rule is spelled as a per-crate allowlist, a CI job or a comment anywhere else."
    rationale = "A rule written as an allowlist drifts the first time a crate is added, and the drift is invisible: the checker still exits 0 and the reviewer still reads a green run. Written as one function over directions, a new crate is judged by where it sits, not by whether someone remembered it."
    scope = [ref.component("xtask")]
}

ael.Invariant("a-guard-never-greens-on-unreadable-input") {
    category = "safety"
    title = "A guard never reports clean when it could not read"
    statement = "Every xtask guard separates a violation, which is exit 1 and itemized per file, from an input it could not read — an unparsable template, a missing tree, a non-JSON build line, a registry-compiled closure member — which is exit 2. No guard skips, folds, defaults or filters an entry it failed to parse, and no guard treats an empty scan result as a clean one."
    rationale = "A guard whose unreadable-input path returns 0 is a guard that has silently stopped guarding, and nothing in a green run distinguishes it from one that works. The two exit codes are what keeps a repair (fix the input) distinguishable from a regression (fix the edge)."
    scope = [ref.component("xtask")]
}

# ---------------------------------------------------------------------------
# Decision — why the checker reads metadata rather than manifests.
# ---------------------------------------------------------------------------

ael.Decision("boundaries-read-cargo-metadata") {
    title = "Boundaries are judged from cargo metadata"
    statement = "The boundary check derives packages, directories and dependency kinds from `cargo metadata --no-deps` at the workspace root, and derives nothing from parsing `Cargo.toml` files itself."
    rationale = "Cargo's own resolution is the authority on whether an edge exists: workspace inheritance, feature-forwarded optional dependencies, path dependencies spelled relatively and target-conditional tables all change the answer, and a second reader of the manifests is a second opinion that disagrees exactly when the edge is unusual."
    governs = [ref.component("xtask"), ref.constraint("dependency-groups")]
    rejected_alternatives = {
        "parse-the-manifests" = "A hand-written TOML reader re-derives dependency kinds the resolver already decided and drifts on workspace inheritance and target tables — the cases where a violation is most likely."
        "hand-maintained-crate-list" = "A list of crates and their groups in the checker is the allowlist the rules exist to replace: it is correct until a crate is added, and it fails silently."
        "one-ci-job-per-rule" = "Nine jobs that each grep a manifest put the rule and its evidence in different places; the verdict and the failure message stop being the same artifact."
        "a-cargo-deny-style-rule-file" = "An external rule format makes the rules configurable, and a configurable boundary is one a PR can relax in the same commit that breaks it."
    }
}

ael.Config(ref.component("xtask"), "cargo") {
    set_at = "dynamic"
    title = "Cargo executable"
    statement = "`$CARGO` names the cargo binary the boundary and package checks invoke; when unset the checks use `cargo` from PATH, so an invocation through a wrapper or a pinned toolchain keeps using the cargo that started it."
}

# ---------------------------------------------------------------------------
# Bindings. The checker's verdict table, its three guards and the one test
# per rule arm — the arms are exhaustive, so a new rule kind without a test
# shows up as an untested arm rather than as a silent pass.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("xtask")) {
    owns = [impl.glob("testing/xtask/**")]
    code = [
        impl.symbol("boundaries::check", purpose = "The verdict: placement, then one rule arm per (group, kind, target).")
        impl.symbol("boundaries::rule_for", purpose = "The whole rule table; the one place a dependency rule is spelled.")
        impl.symbol("boundaries::classify", purpose = "Placement by directory — the R5 rule and the input to every other rule.")
        impl.symbol("workspace::workspace_graph", purpose = "The `cargo metadata` read every rule consumes; the checker links no workspace crate to get it.")
        impl.symbol("main", purpose = "The command surface: `check-boundaries` and `check-package`, with exit 2 reserved for 'could not run'.")
        impl.symbol("row_vec::check", purpose = "The unbounded-row allowlist guard (ADR-0555).")
        impl.symbol("fixture_sync::check", purpose = "The facade fixture-copy byte comparison.")
        impl.symbol("wasm_pkg::check", purpose = "The wasm npm manifest / build-output cross-check.")
        impl.symbol("package_check::check", purpose = "The facade package-drift check's entry point.")
        impl.symbol("package_check::evidence::verify_workspace_sources", purpose = "The verdict from the typed build records: a registry-compiled closure member fails by name.")
    ]
}

impl.Bind(ref.invariant("one-boundary-rule-per-dependency")) {
    verified_by = [
        impl.symbol("engine_normal_dep_on_surface_is_rejected", purpose = "R1 on a normal edge.")
        impl.symbol("engine_dev_dep_on_surface_is_rejected", purpose = "R2 on a dev edge.")
        impl.symbol("surface_normal_dep_on_testing_is_rejected", purpose = "R3, including the test-support carve-out's other half.")
        impl.symbol("member_outside_the_three_folders_is_rejected", purpose = "R5 placement.")
        impl.symbol("member_nested_too_deep_is_rejected", purpose = "R5 depth.")
        impl.symbol("extension_children_never_link_surfaces_or_testing", purpose = "R7's table of refused targets.")
        impl.symbol("write_engine_normal_dep_on_query_engine_is_rejected", purpose = "R8.")
        impl.symbol("a_codec_crate_linking_any_other_engine_crate_is_rejected", purpose = "R9 at both normal and build kind.")
        impl.symbol("surfaces_link_only_the_wire_kit_from_the_extensions_group", purpose = "R3's one extensions-member carve-out, at every kind.")
        impl.symbol("duplicate_edges_are_counted_once", purpose = "The edge set, so a duplicated manifest spelling cannot double-report or double-hide.")
    ]
}

impl.Bind(ref.invariant("a-guard-never-greens-on-unreadable-input")) {
    verified_by = [
        impl.symbol("a_missing_source_tree_is_an_error_not_clean", purpose = "A guard with nothing to compare exits as an unreadable input, never as clean.")
        impl.symbol("a_non_json_line_is_refused_never_skipped", purpose = "The package check's build-record parser refuses rather than filters.")
        impl.symbol("an_unknown_reason_is_refused_not_folded", purpose = "An unrecognized verdict is an error, not a default.")
        impl.symbol("a_source_compiled_from_the_registry_fails_by_name", purpose = "A patch cargo did not apply is a named failure, not a green build.")
        impl.symbol("stale_extra_file_in_the_copy_is_a_violation", purpose = "The guard's clean case requires both directions to agree.")
    ]
}

impl.Bind(ref.component("xtask").operation("check-boundaries")) {
    code = [
        impl.symbol("boundaries::check")
        impl.symbol("boundaries::rule_for")
        impl.symbol("boundaries::Violation::fmt", purpose = "The one line a violation prints as — the form the docs and the tests both quote.")
    ]
}
