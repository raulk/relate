# relate-formatter and relate-arrow — the two pure leaves of the surface
# group.
#
# R1 each: no state, no I/O, no workspace dependency above the leaves. What
# matters is that they stay leaves — every surface renders through the
# formatter and every columnar client converts through the Arrow bridge, so a
# dependency added here is exported to all of them.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# relate-formatter — the one renderer.
# ---------------------------------------------------------------------------

ael.Component("relate-formatter") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Result formatter"
    statement = "The output modes (table, CSV, JSON, JSONL, envelope, markdown, TOON, Cypher, speedscope) with their one vocabulary table, the shared grid layout both table modes use, the recording renderer, the plan-table and plan-wire composition, and the text sanitization every rendered string passes through."
    rationale = "Every surface that shows a result — the CLI, the WASM bundle, the loaders' reports — shows the same bytes, so the renderers and the mode vocabulary live below all of them. The sanitizer sits here for the same reason: a host that renders its own escaping is one terminal away from executing an escape sequence a query's data produced."
    uses = [
        ael.Use(ref.component("relate-model")) { purpose = "The values being rendered and the wire envelopes and notifications the machine modes emit." }
        ael.Use(ref.component("relate-core")) { purpose = "The result-set accessors and the row-cap record's shape." }
        ael.Use(ref.component("relate-parser")) { purpose = "Renders a plan tree's expressions through the parser's own printer, so EXPLAIN text and query text cannot disagree." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-cli")) { reason = "A renderer that reads a CLI flag is a renderer the WASM bundle cannot use; the mode and its knobs arrive as a struct from whichever surface is rendering.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("rendered-text-is-sanitized"), ref.invariant("recording-is-one-format")]
}

ael.Invariant("rendered-text-is-sanitized") {
    category = "security"
    title = "Rendered text cannot drive the terminal"
    statement = "Every error message and every echoed argument a surface prints passes one sanitizer that removes control bytes and Unicode bidi overrides before rendering, and a CSV field neutralizes control characters and guards a leading formula character, so a value the database returned cannot emit a terminal escape or a spreadsheet formula."
    rationale = "A query's data and a parser's error text are both attacker-influenced in an agent workflow: a property value can hold an escape sequence and an error can echo the statement. Rendering raw bytes lets a returned row move the cursor, rewrite the line or inject a title, and a CSV opened in a spreadsheet would evaluate the value as a formula."
    scope = [ref.component("relate-formatter")]
}

# ---------------------------------------------------------------------------
# relate-arrow — the columnar bridge.
# ---------------------------------------------------------------------------

ael.Component("relate-arrow") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Arrow conversion"
    statement = "Bidirectional conversion between a result set's values and an Arrow `RecordBatch`: full-column type inference with an absorbing typed-JSON fallback, the node and relationship struct encodings with their provenance keys, vector and spatial encodings, and the inverse decode."
    rationale = "Arrow is the boundary every columnar tool speaks, and it is lossy by default: a column of one type cannot hold a value of another and a float64 cannot hold an i64 past 2^53. Deciding the fallback and the refusal here keeps every client — the Python wheel, an Arrow-native consumer, a future C ABI fast path — from inventing its own lossy collapse."
    uses = [
        ael.Use(ref.component("relate-model")) { purpose = "The value algebra both directions convert, and the typed-JSON envelope a mixed column falls back to." }
    ]
    preserves = [ref.invariant("arrow-never-narrows-a-value")]
}

ael.Invariant("arrow-never-narrows-a-value") {
    category = "safety"
    title = "An Arrow column never silently loses a value"
    statement = "A column's Arrow type is inferred from every present value rather than the first row; a genuinely incompatible mix or an out-of-range temporal goes through the one self-describing typed-JSON fallback instead of being dropped, and a numeric coordinate or vertex id outside the representable range is refused at write rather than rounded."
    rationale = "A null first cell decides nothing about a column, and an i64 coordinate past 2^53 rounded to the nearest float is a wrong geometry that no caller can detect afterwards. Both failures are silent in the Arrow model, so the refusal has to be the converter's."
    scope = [ref.component("relate-arrow")]
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("one-mode-vocabulary-table") {
    title = "The output modes are one table"
    statement = "A mode is one row — its variant, its canonical name, its aliases and whether it is machine-readable JSON. The `--mode` parser, the `expected one of` text, the help line, `is_json`, the telemetry conversion and the render dispatch all read that row; the dispatch `match` is exhaustive so a new variant fails to compile until it is rendered."
    rationale = "Four listings of one vocabulary — the parser, the error text, the help and the JSON test — drift the moment a mode is added, and the drift is invisible: a mode that parses but is not listed in the error message, or listed but not marked JSON, so a failure prints a human line into a redirected stream."
    governs = [
        ref.component("relate-formatter")
        ref.component("relate-wasm").operation("execute")
        ref.component("relate-cli").operation("run-statements")
    ]
    rejected_alternatives = {
        "match-per-consumer" = "A `match` in each consumer is exhaustiveness the compiler cannot check across crates; adding a mode compiles cleanly and renders nothing."
        "stringly-typed-modes" = "Comparing mode names as strings loses the exhaustive dispatch and turns a typo into a silently unimplemented render."
    }
}

ael.Decision("typed-json-is-the-absorbing-fallback") {
    title = "One absorbing fallback instead of per-type widening"
    statement = "A column whose values cannot share one Arrow type is encoded as `Utf8` text carrying a self-describing typed-JSON-v1 envelope that names each member's kind; the decoder rejects an untagged legacy composite instead of guessing whether a list of maps is a path."
    rationale = "Arrow has no union of everything, so a mixed column needs exactly one escape hatch. Making it self-describing means the decode is a table lookup rather than a shape sniff, and making it single means a client cannot meet two fallbacks in one result set and handle one of them."
    governs = [
        ref.component("relate-arrow")
        ref.invariant("arrow-never-narrows-a-value")
    ]
    rejected_alternatives = {
        "widening-per-family" = "A separate fallback per family (one for temporals, one for composites) means a column mixing a temporal and a map has no defined encoding, and each fallback needs its own decoder and its own tests."
        "guess-from-the-shape" = "Reconstructing an untagged map as a node because it carries an `id` key is the collision the typed marker exists to prevent; a user map with that key decodes as the wrong type."
        "drop-incompatible-rows" = "Dropping the rows a column cannot hold makes a result set's row count depend on its types, which no caller can detect."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-formatter")) {
    owns = [impl.glob("surfaces/relate-formatter/**")]
    code = [
        impl.symbol("Mode", purpose = "The one mode vocabulary table the parser, the help text, `is_json` and the dispatch all derive from.")
        impl.symbol("Formatter::format", purpose = "The render dispatch: exhaustive over the mode vocabulary.")
        impl.symbol("sanitize_error_text", purpose = "The one sanitizer for a message a surface prints.")
        impl.symbol("strip_unsafe_output_chars", purpose = "The control-byte and bidi-override stripper the sanitizer and the CSV escape share.")
        impl.symbol("render", file = "surfaces/relate-formatter/src/recording/mod.rs", purpose = "The recording renderer the cookbook pages replay.")
        impl.symbol("RowCap", purpose = "The cut record a truncated result carries: total rows and which bound cut them.")
    ]
}

impl.Bind(ref.invariant("rendered-text-is-sanitized")) {
    verified_by = [
        impl.symbol("test_csv_stdout_neutralizes_control_bytes")
        impl.symbol("test_argv_error_echoes_are_sanitized")
        impl.symbol("test_query_parse_error_does_not_echo_raw_escape")
        impl.symbol("test_multiline_engine_error_renders_legibly_on_one_line")
        impl.file("surfaces/relate-formatter/src/tests/escape.rs")
    ]
}

impl.Bind(ref.component("relate-arrow")) {
    owns = [impl.glob("surfaces/relate-arrow/**")]
    code = [
        impl.symbol("result_to_record_batch", purpose = "The full-column inference and encode entry point.")
        impl.symbol("infer_column_type", purpose = "The per-column merge that decides promotion, fallback and refusal.")
        impl.symbol("record_batch_to_rows", purpose = "The inverse decode, driven by field provenance rather than by cell shape.")
    ]
}

impl.Bind(ref.invariant("arrow-never-narrows-a-value")) {
    verified_by = [
        impl.symbol("int_family_coordinates_past_2_pow_53_are_refused_not_narrowed")
        impl.symbol("inexact_int_family_coordinate_under_a_half_kind_is_refused_at_write")
        impl.symbol("golden_scalars_and_structures_round_trip")
        impl.symbol("mixed_column_node_preserves_node_variant")
        impl.file("surfaces/relate-arrow/tests/golden_schema.rs")
    ]
}
