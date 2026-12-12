# relate-wasm — Relate in the browser.
#
# R2. The narrowest surface with the widest set of missing things: no
# filesystem, no threads, no process environment, no stack unwinding. Each
# absence turns into a contract here — the OPFS slot pool stands in for a
# directory, the options object stands in for the environment, and a panic is
# a trap the host has to classify because it cannot be caught.

import ael
import ael.impl
import ael.ref

ael.Component("relate-wasm") {
    parent = ref.component("surfaces")
    runtime = "wasm_bindgen_module"
    title = "Browser bindings"
    statement = "The browser artifact: a `wasm-bindgen` wrapper around `relate::Database` that opens `:memory:`, an OPFS-backed store or a `.rl` bundle, returns the canonical wire JSON envelope as a string, and renders envelopes as recordings; plus the JS halves shipped beside it — the exact-integer envelope parser, the OPFS sync-handle glue, and the trap classifier."
    rationale = "A browser has no directory to open, no environment to read and no way to catch a Rust panic. Every one of those gaps is filled here rather than in the engine, so the same `Database` the CLI and the wheel embed needs no wasm-shaped branch, and the host gets a typed refusal for each gap instead of a silently different engine."
    uses = [
        ael.Use(ref.component("database")) { purpose = "Opens the memory, bundle or OPFS-backed store and executes statements and scripts." }
        ael.Use(ref.component("relate-storage")) { purpose = "The virtual filesystem contract the OPFS slot pool implements, and the `.rl` bundle bytes the handle opens." }
        ael.Use(ref.component("relate-formatter")) { purpose = "Renders an envelope as a recording, the format the cookbook pages replay." }
        ael.Use(ref.component("relate-model")) { purpose = "The wire envelope's value shape and its integer rendering rules." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-cli")) { reason = "The browser build has no process, no terminal and no filesystem; a CLI dependency would drag all three into the artifact that exists because they are absent.", per = [ref.constraint("dependency-groups")] }
    ]
    satisfies = [ref.requirement("one-artifact-embedding")]
    preserves = [
        ref.invariant("wasm-lone-surrogates-are-refused")
        ref.invariant("opfs-catalog-is-a-prefix-family")
        ref.invariant("wasm-knobs-arrive-as-typed-options")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-wasm"), "opfs-slot-pool") {
    form = "pool"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "The JavaScript-allocated catalog is the directory index: a path maps to a slot id, directories are path prefixes, and a family rename moves every child of the prefix."
    phases = ["prepared", "mounted", "closed"]
    transitions = [
        ael.Transition {
            from = "prepared"
            to = "mounted"
            via = [ref.component("relate-wasm").operation("install-opfs-handles")]
            condition = "the page allocated the catalog and one sync access handle per slot and handed their ids to the module"
        }
        ael.Transition {
            from = "mounted"
            to = "closed"
            via = [ref.component("relate-wasm").operation("close-handle")]
            condition = "the handle's backing is released and every slot handle is closed in order"
        }
    ]
    title = "OPFS slot pool"
    statement = "The durable store's stand-in for a directory: a catalog document mapping paths to slot ids, plus one synchronous access handle per slot, driven from a dedicated worker because only a worker has them."
    rationale = "OPFS's synchronous access handles exist only off the main thread, so the pool cannot be a lazily-created file API. Allocating it up front is what makes every later `Vfs` call synchronous — and therefore what makes the engine's durable path identical in a page and on disk."
    preserves = [ref.invariant("opfs-catalog-is-a-prefix-family")]
}

ael.State(ref.component("relate-wasm"), "db-handle") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One engine handle per JS object; reopening replaces the handle rather than sharing it, and a poisoned handle is discarded by the host, never reused."
    title = "RelateDb handle"
    statement = "The JavaScript-visible database object: the open engine `Database`, the connection, which backing it uses (memory, OPFS or bundle bytes), the options it was opened with, the statement timeout and the cancel signal."
    preserves = [ref.invariant("wasm-lone-surrogates-are-refused")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-wasm"), "install-opfs-handles") {
    title = "Install the OPFS pool"
    statement = "Takes the page's allocated catalog text and slot handles, validates the path grammar, and mounts the pool so every later `Vfs` call is a synchronous access-handle operation."
    writes = [ref.component("relate-wasm").state("opfs-slot-pool")]
    effects = ["io"]
    pre = ["Running inside a dedicated worker; the page has already awaited `getDirectory` and each `createSyncAccessHandle`."]
    post = [
        "An unparseable catalog or an exhausted slot budget is a typed storage error naming the surface, never a panic that traps the module."
        "A rename of a directory entry moves every child whose path has that prefix; a rename of a name that is not in the catalog fails closed and leaves the catalog untouched."
    ]
    errors = {
        StorageError = "A slot-exhaustion or a catalog flush failure surfaces as the engine's storage error, so a host can report it like any other durable-store failure."
    }
    preserves = [ref.invariant("opfs-catalog-is-a-prefix-family")]
}

ael.Operation(ref.component("relate-wasm"), "open-database") {
    title = "Open a database"
    statement = "`new RelateDb()` opens `:memory:`; `open(name, options)` prepares and mounts an OPFS store; `openBundle(bytes)` opens a `.rl` bundle read-only and `cloneBundle` writes one into an OPFS slot; the `options` object supplies the limits the environment would otherwise carry."
    reads = [ref.component("relate-wasm").state("db-handle")]
    writes = [ref.component("relate-wasm").state("db-handle"), ref.component("relate-wasm").state("opfs-slot-pool")]
    effects = ["io"]
    pre = ["The page started the worker and passed its handles; without them only the memory and bundle backings are available."]
    post = [
        "Every accepted option maps onto one engine open option and is validated at open, so an out-of-range value is refused with the engine's own wording."
        "An unknown key in the options object is refused, so a misspelt limit never silently leaves the default in force."
        "A store whose manifest names a folder codec this build cannot provide refuses at open, naming the codec and the surface."
    ]
    errors = {
        JsError = "A refusal reaches JavaScript as a typed `Result` error carrying the engine's message, not as a rejected promise the caller cannot distinguish from a trap."
    }
    preserves = [ref.invariant("wasm-knobs-arrive-as-typed-options")]
}

ael.Operation(ref.component("relate-wasm"), "execute") {
    title = "Execute"
    statement = "Runs one statement, or a whole script, and returns the canonical wire JSON envelope as a string; the cancel signal and the statement timeout apply to the run, and a failing statement produces an envelope whose `error` member carries the classification rather than a thrown exception."
    reads = [ref.component("relate-wasm").state("db-handle")]
    writes = [ref.component("relate-wasm").state("db-handle")]
    effects = ["blocking"]
    pre = [
        "The query and the parameter JSON arrive as raw JavaScript strings, not as `&str`: `wasm-bindgen` would encode a `&str` through `TextEncoder` and replace a lone surrogate with U+FFFD before Rust ever sees it."
    ]
    post = [
        "A raw string carrying a lone surrogate is refused as an invalid value with the error envelope, and no statement runs."
        "A valid surrogate pair crosses untouched, so a payload the page could round-trip through `JSON.stringify` is not mangled."
        "A stall in a debugger, a `debugger` statement or a mistaken `loop {}` is a trap the host observes as a `WebAssembly.RuntimeError` and classifies with the shipped `isWasmTrap`; a latched poisoned engine is never reused."
    ]
    preserves = [ref.invariant("wasm-lone-surrogates-are-refused")]
}

ael.Operation(ref.component("relate-wasm"), "close-handle") {
    title = "Close the handle"
    statement = "Releases the open handle and its backing: `reset` discards the graph and reopens a fresh one on the same backing, a wipe reopens the OPFS slot pool from the catalog, and dropping the object closes every slot handle in order."
    reads = [ref.component("relate-wasm").state("db-handle")]
    writes = [ref.component("relate-wasm").state("db-handle"), ref.component("relate-wasm").state("opfs-slot-pool")]
    effects = ["io"]
    pre = ["The handle is open and belongs to the page's worker."]
    post = [
        "A committed node survives the close and reopens, so closing is a checkpoint and not a discard."
        "A reset discards the graph without touching the catalog, so the next open finds the same pool."
    ]
    preserves = [ref.invariant("opfs-catalog-is-a-prefix-family")]
}

ael.Operation(ref.component("relate-wasm"), "render-result") {
    title = "Render envelopes as a recording"
    statement = "Folds a batch of envelope strings into one recording — the compact, table-shaped transcript the cookbook pages replay sentence by sentence."
    effects = { forbids = ["io"] }
    post = [
        "The recording is derived only from the envelopes it is given, so a host cannot render a transcript the engine did not produce."
    ]
    preserves = [ref.invariant("recording-is-one-format")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("wasm-lone-surrogates-are-refused") {
    category = "safety"
    title = "A lone surrogate is refused, not replaced"
    statement = "A query or a params payload that contains an unpaired UTF-16 surrogate is answered with the invalid-value error envelope and no statement runs; a valid surrogate pair crosses unchanged, and a lone surrogate delivered inside JSON escapes reaches the engine's own refusal instead of being silently rewritten."
    rationale = "`wasm-bindgen` converts a `&str` argument through `TextEncoder`, which replaces every lone surrogate with U+FFFD. A user storing an emoji-truncated string would get a different string back with no error anywhere, and the corruption would be unattributable after the fact."
    scope = [ref.component("relate-wasm")]
}

ael.Invariant("opfs-catalog-is-a-prefix-family") {
    category = "consistency"
    title = "The OPFS catalog is the directory index"
    statement = "The catalog alone decides what exists: a path resolves to a slot, a directory is a path prefix, renaming an entry moves every child of the prefix, and a rename or open of a name the catalog does not hold fails closed without mutating it."
    rationale = "The store's durability is a rename, and a rename that moved only the directory entry would leave the children pointing at slots the catalog no longer names — a store that reopens empty after a checkpoint reported success."
    scope = [ref.component("relate-wasm")]
}

ael.Invariant("wasm-knobs-arrive-as-typed-options") {
    category = "safety"
    title = "Every engine knob arrives as a typed option"
    statement = "The limits and the preview opt-in a page can set arrive only through the `options` object, whose keys are an exhaustive set with `deny_unknown_fields`; there is no wasm path that reads a process environment, and an unknown key is a refusal rather than a default."
    rationale = "A host has no environment to set, so a knob with no option is a knob the browser cannot reach at all; an unknown key silently ignored means a page believes it raised a limit that is still at its default."
    scope = [ref.component("relate-wasm")]
}

ael.Invariant("recording-is-one-format") {
    category = "consistency"
    title = "The recording format has one implementation"
    statement = "A recording is produced by the formatter's `recording` module and handed out through this module's `renderResult`; no host re-implements the table, the entity markers or the truncation line, so every surface that shows a recording shows the same bytes."
    rationale = "The recording is a published artifact: pages replay saved transcripts and compare them against a fresh run. A second renderer would make a one-cell layout change a silent diff in every archived recipe."
    scope = [ref.component("relate-wasm"), ref.component("relate-formatter")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-wasm"), "open-options") {
    set_at = "boot"
    title = "Open options object"
    statement = "The `options` object a page passes to the constructor or `open`: the maximum traversal depth, the three memory limits (expression workspace, expression memo budget, logical graph size, concurrent logical workspace), and safe mode. Each maps 1:1 onto an engine open option and keeps its range and refusal."
    rationale = "This is the browser's only configuration channel, so it is also the only place an unknown key can be caught: `deny_unknown_fields` turns a typo into a refusal at the boundary instead of a limit that silently stayed at its default."
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("envelope-crosses-as-text") {
    title = "The result envelope crosses the boundary as text"
    statement = "`execute` and `executeScript` return the wire JSON envelope as a JavaScript string, and the shipped `parseEnvelope` decodes it with an integer-aware scanner that yields a `BigInt` for a digit run outside the safe range and a plain number otherwise."
    rationale = "The engine's integers are 64-bit and its floats are lossless; a JS object round-trip silently narrows an i64 past 2^53 and turns `-0` into `0`. Making the wire text the boundary keeps the engine's rendering authoritative and puts the one lossy step where it can be tested."
    governs = [
        ref.component("relate-wasm").operation("execute")
        ref.component("relate-wasm")
    ]
    motivated_by = [ref.invariant("abi-type-fidelity")]
    rejected_alternatives = {
        "return-deserialized-objects" = "`serde_wasm_bindgen` and `JSON.parse` both narrow an i64 past 2^53 to the nearest double, so a node id or a count would come back wrong with no error."
        "return-one-flat-array" = "A flat value array discards the column names and column types the envelope exists to carry, forcing every host to re-derive the schema."
        "parse-in-rust-to-a-js-map" = "Building the JS map in Rust needs one allocation and one property set per cell, which is slower than the string handoff and still needs the same integer rule."
    }
}

ael.Decision("recording-format-is-a-public-artifact") {
    title = "The recording format is a published artifact"
    statement = "`renderResult` and the formatter's `recording` module are a stable output contract: saved transcripts outlive the build that produced them, and the recorded shape changes only as a deliberate, announced format change."
    rationale = "Recordings are checked in outside this repository and replayed against a freshly built bundle. A format change is therefore not an internal refactor: it silently invalidates every archived page unless the change is one both sides can read."
    governs = [
        ref.component("relate-wasm").operation("render-result")
        ref.component("relate-formatter")
        ref.invariant("recording-is-one-format")
    ]
    rejected_alternatives = {
        "render-per-host" = "Every host rendering its own transcript makes a layout fix a per-site edit and lets two pages of the same query disagree."
        "version-the-recording-in-boolean" = "Two readable formats forever doubles the decoder and the test matrix for a format whose whole value is being one stable thing."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-wasm")) {
    owns = [impl.glob("surfaces/relate-wasm/**")]
    code = [
        impl.symbol("RelateDb", purpose = "The JS-visible handle: which backing, which options, and the one engine connection behind it.")
        impl.symbol("RelateDb::execute", purpose = "The statement entry point that takes raw `JsString` arguments and returns the wire envelope as text.")
        impl.symbol("parseEnvelope", file = "surfaces/relate-wasm/js/envelope.js", purpose = "The exact-integer envelope decoder: a `BigInt` outside the safe range, a plain number inside it, and one position in every error.")
        impl.symbol("prepareOpfs", file = "surfaces/relate-wasm/js/opfs.js", purpose = "The worker-side pool preparation: catalog plus one sync access handle per slot.")
        impl.symbol("isWasmTrap", file = "surfaces/relate-wasm/js/trap.js", purpose = "The trap classifier a host uses to latch a poisoned engine or discard its worker.")
        impl.symbol("render_result", purpose = "The recording renderer the cookbook pages replay.")
    ]
}

impl.Bind(ref.component("relate-wasm").operation("install-opfs-handles")) {
    code = [
        impl.symbol("prepareOpfs", file = "surfaces/relate-wasm/js/opfs.js")
        impl.symbol("RelateDb::install_handles", file = "surfaces/relate-wasm/src/bindings.rs")
    ]
}

impl.Bind(ref.component("relate-wasm").operation("open-database")) {
    code = [
        impl.symbol("RelateDb::open", file = "surfaces/relate-wasm/src/bindings.rs")
        impl.file("surfaces/relate-wasm/src/open_options.rs")
    ]
}

impl.Bind(ref.component("relate-wasm").operation("execute")) {
    code = [
        impl.symbol("RelateDb::execute", file = "surfaces/relate-wasm/src/bindings.rs")
        impl.symbol("RelateDb::set_cancel_signal", file = "surfaces/relate-wasm/src/bindings.rs")
    ]
}

impl.Bind(ref.component("relate-wasm").operation("close-handle")) {
    code = [
        impl.symbol("RelateDb::reset", file = "surfaces/relate-wasm/src/bindings.rs")
        impl.symbol("RelateDb::reopen_wiped", file = "surfaces/relate-wasm/src/bindings.rs")
    ]
}

impl.Bind(ref.component("relate-wasm").operation("render-result")) {
    code = [impl.symbol("render_result")]
}

impl.Bind(ref.component("relate-wasm").config("open-options")) {
    code = [impl.file("surfaces/relate-wasm/src/open_options.rs")]
}

impl.Bind(ref.invariant("wasm-lone-surrogates-are-refused")) {
    verified_by = [
        impl.symbol("a_lone_surrogate_query_refuses_with_the_error_envelope_and_runs_nothing")
        impl.symbol("a_raw_lone_surrogate_params_json_refuses_and_runs_nothing")
        impl.symbol("a_valid_surrogate_pair_crosses_untouched")
        impl.symbol("an_execute_script_refuses_a_lone_surrogate_with_one_envelope")
        impl.symbol("a_json_escaped_lone_surrogate_params_json_keeps_the_engine_refusal")
    ]
}

impl.Bind(ref.invariant("opfs-catalog-is-a-prefix-family")) {
    verified_by = [
        impl.symbol("a_directory_rename_moves_every_child_of_the_family")
        impl.symbol("a_failed_rename_leaves_the_catalog_untouched")
        impl.symbol("a_rename_of_a_missing_name_fails_closed")
        impl.symbol("reopen_replays_a_committed_node")
        impl.symbol("opfs_worker_reopens_a_committed_node")
        impl.symbol("pool_exhaustion_is_a_storage_error")
    ]
}

impl.Bind(ref.invariant("wasm-knobs-arrive-as-typed-options")) {
    verified_by = [
        impl.symbol("an_unknown_key_or_wrong_type_is_refused")
        impl.symbol("keys_land_on_the_matching_open_option")
        impl.symbol("the_engine_rejects_an_out_of_range_depth_at_open")
        impl.symbol("an_options_object_reaches_the_engine_and_a_bad_key_is_refused")
    ]
}

impl.Bind(ref.invariant("recording-is-one-format")) {
    verified_by = [
        impl.symbol("render_result_renders_a_recording")
        impl.file("surfaces/relate-formatter/src/recording/tests.rs")
        impl.file("surfaces/relate-wasm/tests/examples.mjs")
    ]
}
