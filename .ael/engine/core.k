# Engine leaves and shared foundation.
#
# These crates are what every other group may link, so they are held to a
# stricter standard than the rest of the engine: no dependency that exports
# weight, no I/O they do not own, and one home per shared fact.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# relate-model — the data model. No workspace dependency at all.
# ---------------------------------------------------------------------------

ael.Component("relate-model") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Data model"
    statement = "The engine's value and record types: CypherValue and its full variant set (temporals, durations, points, vectors, paths, entities), the wire and plan documents, notifications, and the folder-codec exchange types."
    rationale = "A value's shape is the one fact every layer shares — parser, planner, executor, storage, formatter and every client. Putting it below all of them is what lets an adapter be added without touching the engine."
    preserves = [ref.invariant("leaf-crates-stay-leaves")]
}

impl.Bind(ref.component("relate-model")) {
    owns = [impl.glob("relate/relate-model/**")]
    code = [
        impl.symbol("CypherValue", purpose = "The exhaustive value algebra; a new variant is a compile error at every renderer and every ABI mapping.")
        impl.symbol("decode_props", file = "relate/relate-model/src/folder_codec/value_marker.rs", purpose = "The tagged property decoder shared across folder codecs.")
    ]
}

# ---------------------------------------------------------------------------
# relate-core — values, ids, config, errors, preview registry, namespaces.
# ---------------------------------------------------------------------------

ael.Component("relate-core") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Engine core"
    statement = "Cross-cutting engine primitives: configuration and limits, cancellation and deadlines, memory accounting, namespaces and element ids, the preview-feature registry, the namespace table, temporal arithmetic, and the error type."
    uses = [
        ael.Use(ref.component("relate-model")) { purpose = "Converts between the data model's values and the engine's internal forms." }
    ]
    preserves = [ref.invariant("leaf-crates-stay-leaves"), ref.invariant("namespace-set-is-fixed")]
}

ael.State(ref.component("relate-core"), "preview-registry") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "read-only after open: resolved once, never mutated at runtime"
    title = "Preview feature registry"
    statement = "The single table of preview feature names with, for each, the surface sources that may enable it and the gate sites it is allowed to gate at — including the three recorded gate-location exceptions."
    rationale = "A syntax-extending feature gated at an ad-hoc point is discovered only when a user finds the hole; one table makes 'is this feature on' and 'may it gate here' the same lookup."
    preserves = [ref.invariant("preview-opt-in-is-explicit")]
}

ael.Operation(ref.component("relate-core"), "resolve-preview-set") {
    title = "Resolve the preview set"
    statement = "Unions the three additive opt-in sources — the RELATE_PREVIEW environment value, the store's committed relate.yaml preview list, and the typed OpenOptions.preview field — into one immutable set for the store's lifetime."
    reads = [ref.component("relate-core").state("preview-registry")]
    pre = ["The caller has already parsed the store's relate.yaml, if one exists."]
    post = [
        "The returned set is immutable: no runtime surface reads or writes it afterwards."
        "`SHOW SETTINGS` reports the resolved rows, each naming the sources that enabled it."
    ]
    errors = {
        UnknownPreviewFeature = "An unrecognized name fails the open loudly, naming the name and the source that supplied it; an unknown key or format version in relate.yaml refuses the open naming the file."
    }
    preserves = [ref.invariant("preview-opt-in-is-explicit")]
}

ael.Operation(ref.component("relate-core"), "require-preview-feature") {
    title = "Require a preview feature at a gate"
    statement = "Answers whether a gated feature is enabled and, when it is not, produces the authored refusal that names the feature and the environment spelling that turns it on."
    reads = [ref.component("relate-core").state("preview-registry")]
    pre = ["The gate site is one the registry lists for this feature."]
    post = [
        "A name gate (a function or procedure the catalogue must not list) fails with the ordinary unknown-name rejection, never with the preview refusal."
    ]
    preserves = [ref.invariant("preview-opt-in-is-explicit")]
}

ael.Invariant("preview-opt-in-is-explicit") {
    category = "safety"
    title = "Preview features are opt-in and fail closed"
    statement = "A preview feature is off unless one of its three sources enables it, and invoking a gated syntax while it is off fails with the authored preview refusal; no surface and no runtime path can flip the set after the store is open."
    rationale = "A preview feature shipped on by default silently widens the dialect every existing store sees, and the failure has to name the knob or the user cannot act on it."
    scope = [ref.component("relate-core")]
}

ael.State(ref.component("relate-core"), "namespace-table") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "static: the listed set and the hidden set are the same table"
    title = "Namespace table"
    statement = "The fixed namespace set — neo4j and system listed, system_ontologies hidden always — with, per namespace, its element-id segment and its admissible administration commands."
    preserves = [ref.invariant("namespace-set-is-fixed")]
}

ael.Operation(ref.component("relate-core"), "resolve-namespace") {
    title = "Resolve a namespace name"
    statement = "Maps a name supplied by any input path — USE, session connect, set_namespace, ALTER DATABASE, a surface's namespace argument — to a listed namespace, or refuses it as unknown."
    reads = [ref.component("relate-core").state("namespace-table")]
    post = [
        "An unknown name fails 42N00 before execution, so `USE <unknown> RETURN 1` fails too."
        "The hidden namespace is unreachable on every input path and has no element-id segment."
    ]
    preserves = [ref.invariant("namespace-set-is-fixed")]
}

impl.Bind(ref.component("relate-core")) {
    owns = [impl.glob("relate/relate-core/**")]
    code = [
        impl.symbol("PreviewFeatures", purpose = "The resolved preview set every gated feature consults.")
        impl.symbol("Namespace", purpose = "The one namespace table; listing and visibility derive from it.")
        impl.symbol("CancelToken", purpose = "The statement cancellation signal every operator samples.")
    ]
}

# ---------------------------------------------------------------------------
# relate-error — the error algebra and the single classification.
# ---------------------------------------------------------------------------

ael.Component("relate-error") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Engine errors"
    statement = "The typed EngineError algebra, the Neo4j status code / GQLSTATUS / stage / retryable classification derived from it by one exhaustive match, and the authored refusal texts."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Carries engine-wide error and cancellation types." }
        ael.Use(ref.component("relate-model")) { purpose = "Reports value-shape failures with the model's types." }
        ael.Use(ref.component("relate-parser")) { purpose = "Carries source positions from the parser's spans on syntax and semantic errors." }
    ]
    preserves = [ref.invariant("error-class-single-source"), ref.invariant("leaf-crates-stay-leaves")]
}

ael.Operation(ref.component("relate-error"), "classify") {
    interface = ref.interface("c-abi")
    title = "Classify an error"
    statement = "Derives an ErrorInfo — Neo4j status code, GQLSTATUS, compile/runtime/internal stage, retryable flag — from an engine error with one exhaustive match over the error variants."
    effects = { forbids = ["io", "blocking"] }
    post = [
        "Every surface that reports a class (Bolt, HTTP, the CLI classifier, the C ABI error object) reads this function rather than carrying its own table."
        "A new error variant fails to compile here until it is classified."
    ]
    preserves = [ref.invariant("error-class-single-source")]
}

impl.Bind(ref.component("relate-error")) {
    owns = [impl.glob("relate/relate-error/**")]
    code = [
        impl.symbol("ErrorInfo", purpose = "The classification shape the C ABI error object, Bolt failures and HTTP statuses all derive from.")
        impl.symbol("EngineError", purpose = "The typed error algebra; a variant carries its own authored refusal text.")
    ]
}

# ---------------------------------------------------------------------------
# relate-names / relate-catalog / relate-splitter — small, sharp leaves.
# ---------------------------------------------------------------------------

ael.Component("relate-names") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Interned names"
    statement = "Small, allocation-free name types — SmallName, NamedToken, FunctionName — with ASCII-case-insensitive equality that preserves the spelling a user wrote."
    preserves = [ref.invariant("leaf-crates-stay-leaves")]
}

impl.Bind(ref.component("relate-names")) {
    owns = [impl.glob("relate/relate-names/**")]
    code = [impl.symbol("FunctionName", purpose = "The folded-name type whose hash/eq contract the function registry's lookup depends on.")]
}

ael.Component("relate-catalog") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Catalog of interned identifiers"
    statement = "Interned label ids, relationship-type ids and property-key ids, with the reverse lookup and ordering the executor's typed adjacency and the storage codecs' name tables depend on."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Uses the core's error type for an exhausted or duplicate intern." }
        ael.Use(ref.component("relate-model")) { purpose = "Renders catalog entries as model values for SHOW output." }
    ]
    preserves = [ref.invariant("leaf-crates-stay-leaves")]
}

impl.Bind(ref.component("relate-catalog")) {
    owns = [impl.glob("relate/relate-catalog/**")]
    code = [impl.symbol("Catalog", purpose = "The one intern table both the executor and the codecs index by.")]
}

ael.Component("relate-splitter") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Statement splitter"
    statement = "Splits a script into statements and answers whether a partial input is complete, honouring string and comment state, dot commands and a leading byte-order mark, so a REPL, a CLI script and a wire client split identically."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Uses the core error type when a piece cannot be classified." }
    ]
    preserves = [ref.invariant("leaf-crates-stay-leaves")]
}

ael.Operation(ref.component("relate-splitter"), "split-statements") {
    title = "Split statements"
    statement = "Scans a script once, tracking string and comment state, and yields the executable statements plus a completeness answer for the trailing unterminated piece."
    effects = { forbids = ["io"] }
    post = [
        "A semicolon inside a string, a line comment or a block comment does not split."
        "Completeness agrees with execution: an input reported incomplete would not parse as one statement."
    ]
}

impl.Bind(ref.component("relate-splitter")) {
    owns = [impl.glob("relate/relate-splitter/**")]
    code = [
        impl.symbol("split_statements", purpose = "The one splitter the CLI, the REPL and the wire client share.")
        impl.symbol("input_is_complete", purpose = "The REPL's completeness predicate.")
    ]
}

# ---------------------------------------------------------------------------
# relate-markdown — the vault grammar, a leaf.
# ---------------------------------------------------------------------------

ael.Component("relate-markdown") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Markdown vault grammar"
    statement = "The markdown vault's grammar: YAML frontmatter parse and emit, wikilinks, sanitization of generated names, and the YAML core-schema scalar toolkit."
    rationale = "The grammar is a leaf because two very different consumers need it — the built-in codec inside this group and an extension child outside it — and neither may pull the engine in to parse a file."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Reports a malformed document through the core error type." }
        ael.Use(ref.component("relate-model")) { purpose = "Turns a parsed scalar into a model value, and a model value into its canonical scalar text." }
    ]
    preserves = [ref.invariant("leaf-crates-stay-leaves")]
}

impl.Bind(ref.component("relate-markdown")) {
    owns = [impl.glob("relate/relate-markdown/**")]
}

# ---------------------------------------------------------------------------
# The leaf-purity invariant every component above scopes.
# ---------------------------------------------------------------------------

impl.Bind(ref.invariant("leaf-crates-stay-leaves")) {
    verified_by = [
        impl.file("testing/xtask/src/boundaries.rs", purpose = "`cargo xtask check-boundaries` refuses a leaf crate's cross-group dependency edge in CI.")
    ]
}

impl.Bind(ref.invariant("preview-opt-in-is-explicit")) {
    verified_by = [
        impl.symbol("parse_unknown_name_fails_closed_naming_known_names")
        impl.symbol("parse_empty_and_unset_value_enable_nothing")
        impl.symbol("hidden_names_resolve_through_no_source")
        impl.file("relate/relate/tests/integration/cypher_annotations_gate.rs")
    ]
}

ael.Invariant("leaf-crates-stay-leaves") {
    category = "safety"
    title = "Leaf crates stay leaves"
    statement = "relate-model has no workspace dependency; relate-names, relate-core, relate-catalog, relate-splitter, relate-error and relate-markdown depend only on other engine leaf crates, never on a surface, a testing crate or an adapter."
    rationale = "These crates are the public floor: an extension child, the built-in codec and the WASM build all link them. One dependency upward exports an adapter into every one of those builds."
    scope = [ref.component("relate-model"), ref.component("relate-names"), ref.component("relate-core"), ref.component("relate-catalog"), ref.component("relate-splitter"), ref.component("relate-error"), ref.component("relate-markdown")]
}
