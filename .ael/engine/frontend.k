# The query front-end: text to a physical plan.
#
# R2: parse → lower to IR → bind → plan. Each stage has its own visitor and
# its own refusal vocabulary, and the seams between them are where a new
# clause lands in the wrong place.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# relate-parser — the recursive-descent Cypher grammar.
# ---------------------------------------------------------------------------

ael.Component("relate-parser") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Cypher parser"
    statement = "The product lexer and recursive-descent openCypher grammar: statement text to an AST with source spans, plus the static input limits enforced before lexing."
    rationale = "A hand-written recursive-descent parser is what allows the authored refusal texts, precise positions and the static nesting bound a generated grammar cannot express."
    uses = [
        ael.Use(ref.component("relate-model")) { purpose = "Builds literal AST nodes from model values." }
        ael.Use(ref.component("relate-names")) { purpose = "Interns keywords and function names as folded names." }
    ]
    preserves = [ref.invariant("input-limits-are-static")]
}

ael.Operation(ref.component("relate-parser"), "parse-statement") {
    title = "Parse a statement"
    statement = "Lexes and parses one statement into an AST, reporting a syntax error with its position and refusing input over the static size or nesting limits before lexing begins."
    effects = { forbids = ["io", "blocking"] }
    pre = ["The input is one statement as produced by the splitter."]
    post = [
        "Syntax errors carry a source position and a typed class; the phase is compile, never runtime."
        "An explicit traversal bound above the admission limit is refused here as a syntax error, quoting the bound the query asked for."
    ]
    errors = {
        SyntaxError = "Reports the offending position; nothing downstream runs."
        TraversalDepthExceeded = "An explicit hop bound above max_traversal_depth is refused at admission, before planning."
        InputTooLarge = "Statement text over 4 MiB or static nesting over 500 levels fails before lexing."
    }
    preserves = [ref.invariant("input-limits-are-static")]
}

impl.Bind(ref.component("relate-parser")) {
    owns = [impl.glob("relate/relate-parser/**")]
    code = [impl.symbol("parse", purpose = "The one entry point from text to AST.")]
}

# ---------------------------------------------------------------------------
# relate-ir — the planner's algebraic IR.
# ---------------------------------------------------------------------------

ael.Component("relate-ir") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Planner IR"
    statement = "The engine's planner-side expression and clause IR with its typed expression forms, used as both the front-end's output and the executor's algebraic input."
    rationale = "The executor consumes an algebraic form rather than the parser AST, so a rewrite cannot change the grammar and a grammar change cannot change execution."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Uses core values and errors inside typed IR expressions." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned names for variables and function references." }
        ael.Use(ref.component("relate-parser")) { purpose = "Carries parser spans and literal forms into the IR." }
    ]
}

impl.Bind(ref.component("relate-ir")) {
    owns = [impl.glob("relate/relate-ir/**")]
}

# ---------------------------------------------------------------------------
# relate-front — parser AST to planner IR.
# ---------------------------------------------------------------------------

ael.Component("relate-front") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Front-end lowering"
    statement = "Lowers the parser's AST into planner IR and validates it: name scoping, type-shape rules for operands, clause legality per namespace, and the dialect gates a preview feature adds."
    rationale = "Validation belongs to the lowering pass because that is where the scope and the clause structure are both in hand; doing it in the planner means re-deriving scope from the plan."
    uses = [
        ael.Use(ref.component("relate-parser")) { purpose = "Consumes the AST this pass lowers." }
        ael.Use(ref.component("relate-ir")) { purpose = "Emits the IR the planner binds." }
        ael.Use(ref.component("relate-core")) { purpose = "Values, configuration, the preview set and namespace facts for the legality checks." }
        ael.Use(ref.component("relate-error")) { purpose = "Reports a semantic error with its class and position." }
        ael.Use(ref.component("relate-model")) { purpose = "Types literal and constant expressions with model values." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned names for variables, labels and functions." }
    ]
    preserves = [ref.invariant("namespace-set-is-fixed")]
}

ael.Operation(ref.component("relate-front"), "lower-statement") {
    title = "Lower and validate a statement"
    statement = "Walks the parser AST once, resolving names and scopes, checking operand shapes, enforcing the clause set the routed namespace allows, and emitting typed IR."
    calls = [ref.component("relate-front").operation("gate-preview-syntax")]
    reads = [ref.component("relate-core").state("preview-registry")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "An undefined variable, an ambiguous aggregation reference or a type-shape mismatch is a semantic error with a position, before any planning."
        "A clause the routed namespace forbids is refused here, so the planner never sees an illegal clause order."
    ]
    errors = {
        SemanticError = "Reports the position and the typed class; nothing downstream runs."
        PreviewFeatureMissing = "A syntax-extending feature invoked while its opt-in is off fails with the authored preview refusal."
    }
    preserves = [ref.invariant("preview-opt-in-is-explicit")]
}

ael.Operation(ref.component("relate-front"), "gate-preview-syntax") {
    title = "Gate preview syntax"
    statement = "Consults the resolved preview set at the parse or lowering point a syntax-extending feature adds, and refuses the invocation when the feature is off."
    reads = [ref.component("relate-core").state("preview-registry")]
    post = ["A name gate hides the name (ordinary unknown-name rejection) rather than advertising it with the preview refusal."]
    preserves = [ref.invariant("preview-opt-in-is-explicit")]
}

impl.Bind(ref.component("relate-front")) {
    owns = [impl.glob("relate/relate-front/**")]
}

# ---------------------------------------------------------------------------
# relate-planner — bind and logical plan.
# ---------------------------------------------------------------------------

ael.Component("relate-planner") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Planner"
    statement = "Binds IR against the catalog and emits a LogicalPlan, rewriting MATCH and OPTIONAL MATCH only — fold equalities and labels into the node, orient a connected path toward the more selective end, order disconnected comma patterns — with no cost model."
    rationale = "A rewrite pass over a real plan is the smallest thing that makes index seeks possible; a cost model would need statistics the embedded engine does not collect and would make plan shape depend on store size."
    uses = [
        ael.Use(ref.component("relate-ir")) { purpose = "Consumes and rewrites the IR." }
        ael.Use(ref.component("relate-front")) { purpose = "Re-lowers and re-validates a rewritten fragment before it is emitted as a plan." }
        ael.Use(ref.component("relate-core")) { purpose = "Values, configuration and the limits a plan is admitted under." }
        ael.Use(ref.component("relate-model")) { purpose = "Types constant foldings with model values." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned names on plan nodes and columns." }
        ael.Use(ref.component("relate-parser")) { purpose = "Carries the positional information the bound plan reports." }
    ]
}

ael.State(ref.component("relate-planner"), "logical-plan") {
    form = "ir"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "A plan is fully bound before execution and never mutated while a statement runs."
    title = "Logical plan"
    statement = "The bound operator tree the executor interprets: scan / seek / expand / join / aggregate / projection nodes with typed expressions and once-resolved bounds."
    preserves = [ref.invariant("plan-shape-is-asserted")]
}

ael.Operation(ref.component("relate-planner"), "plan-statement") {
    title = "Plan a statement"
    statement = "Binds names and types against the catalog, applies the MATCH rewrite, resolves each projection's fold-or-collect decision from its own bounds, and emits the LogicalPlan the executor consumes."
    reads = [ref.component("relate-planner").state("logical-plan")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "The plan is the executor's only input for MATCH: a rewrite never changes the parser."
        "A projection's fold-or-collect decision is made from its own once-resolved bounds, so an UNWIND feed is never collected for a folding consumer."
        "A plan that would require an unbounded intermediate result is rejected or declared as a breaker with a charge, not silently collected."
    ]
    preserves = [ref.invariant("plan-shape-is-asserted"), ref.invariant("bounded-streaming")]
}

ael.Operation(ref.component("relate-planner"), "rewrite-match") {
    title = "Rewrite MATCH"
    statement = "Folds top-level AND-equality predicates and labels into the node they constrain, orients a connected path toward the more selective endpoint, and stable-sorts disconnected comma patterns most-selective first."
    pre = ["The pattern is bound and every name it mentions resolves."]
    post = [
        "Every syntactic perturbation of one predicate class lands on the same operator: inline WHERE versus clause WHERE, OR/NOT/mirrored/2-property predicates, a parameter versus a literal, a reversed direction, a 1-hop quantified-path interior filter."
        "A rewrite that would change the answer is not a rewrite; plan-shape assertions in PROFILE tests are the guard."
    ]
    preserves = [ref.invariant("plan-shape-is-asserted")]
}

ael.Invariant("plan-shape-is-asserted") {
    category = "consistency"
    title = "An optimization is held to its plan shape"
    statement = "Every query-engine optimization or operator capability ships PROFILE plan-shape assertions beside its differential correctness tests, proving the base query and its syntactic perturbations land on the same operator and do not silently decline to the row walker."
    rationale = "A rewrite that answers correctly through the fallback walker is indistinguishable from one that works until a larger store makes it quadratic; the plan assertion is what tells the two apart."
    scope = [ref.component("relate-planner"), ref.component("relate-executor")]
}

impl.Bind(ref.component("relate-planner")) {
    owns = [impl.glob("relate/relate-planner/**")]
    code = [
        impl.symbol("LogicalPlan", purpose = "The one plan type the executor interprets.")
        impl.symbol("plan_contains_in_transactions", purpose = "The predicate that decides whether a statement commits its own batches mid-execution.")
    ]
}

impl.Bind(ref.invariant("plan-shape-is-asserted")) {
    verified_by = [
        impl.symbol("ldbc_q14_inline_where_matches_base_and_uses_index_seek", file = "relate/relate/tests/integration/inline_where_index_seek.rs")
        impl.symbol("explain_names_the_keyed_union_not_a_scan", file = "relate/relate/tests/integration/label_disjunction_seek_labs1083.rs")
        impl.symbol("with_projected_match_compiles_where_into_node_bytecode_and_perturbations", file = "relate/relate/tests/integration/hash_join_where_plan_shape.rs")
    ]
}

# ---------------------------------------------------------------------------
# relate-engine-api — the seam between a query engine and a write engine.
# ---------------------------------------------------------------------------

ael.Component("relate-engine-api") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Engine contracts"
    statement = "The traits and records a query engine and a write engine share: QueryEngine / WritableQueryEngine, WriteEngine with its commit groups and follow batches, GraphExport / GraphImport / SnapshotGraph, the physical RedoOp algebra, the checkpoint catalog image, and the engine identity tags."
    rationale = "Write-engine crates must not depend on a query-engine crate. Naming no concrete graph and no concrete log here is what makes that rule expressible instead of aspirational."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Shared configuration, ids and error types across the seam." }
        ael.Use(ref.component("relate-model")) { purpose = "Redo property payloads and graph-type documents ride the model's types." }
        ael.Use(ref.component("relate-error")) { purpose = "The seam reports engine errors rather than a private error type." }
        ael.Use(ref.component("relate-catalog")) { purpose = "The catalog image a checkpoint carries names interned entries." }
        ael.Use(ref.component("relate-names")) { purpose = "Interned names on redo catalog operations." }
        ael.Use(ref.component("relate-parser")) { purpose = "The graph-type document's DDL text is parsed through the engine parser." }
        ael.Use(ref.component("relate-planner")) { purpose = "Carries the plan's query-type classification across the seam." }
    ]
    preserves = [ref.invariant("engine-never-reaches-surface")]
}

ael.State(ref.component("relate-engine-api"), "redo-op") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "A committed redo group is ordered, total and self-describing; replay is exactly a fold of it."
    title = "Physical redo"
    statement = "The committed write unit: create/delete node and relationship, set/remove property, add/remove label, plus catalog, index, constraint, graph-type and ontology operations."
    preserves = [ref.invariant("wal-is-the-serialization-point")]
}

impl.Bind(ref.component("relate-engine-api")) {
    owns = [impl.glob("relate/relate-engine-api/**")]
    code = [
        impl.symbol("RedoOp", purpose = "The durable and replicated write unit; the WAL encodes exactly this algebra.")
        impl.symbol("GraphExport", purpose = "What a write engine may read from a query engine during a checkpoint.")
        impl.symbol("WriteEngine", purpose = "The trait a durability-owning engine implements for the Database facade.")
    ]
}

impl.Bind(ref.invariant("input-limits-are-static")) {
    verified_by = [
        impl.symbol("a_huge_explicit_hop_bound_fails_at_admission_and_never_runs", file = "relate/relate/tests/integration/labs610_traversal_depth.rs")
        impl.symbol("invalid_unicode_hyphen_reports_decoded_character", file = "relate/relate/tests/integration/invalid_unicode_character.rs")
    ]
}

ael.Invariant("input-limits-are-static") {
    category = "budget"
    title = "Query input limits are static"
    statement = "Query text is capped at 4 MiB, static nesting at 500 levels, runtime value nesting at 500 levels and nested evaluations at 1 000 000 passes per statement, with no option or environment override, and each refusal is a typed error before the work it bounds begins."
    rationale = "A limit a caller can raise is a limit an attacker raises too; these bound the parser, the value walker and the nested-evaluation engine against inputs that would otherwise be unbounded work for one statement."
    scope = [ref.component("relate-parser"), ref.component("relate-front"), ref.component("relate-model")]
}
