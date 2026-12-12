# Demonstration and utility children — `dungeon` and `ideas`.
#
# R1: both are pure verb tables over a host-session seam. They hold no
# store and no state of their own — every fact they act on is a row the
# host returned — so what a wrong edit breaks is a vocabulary, a validation
# rule or a statement's shape, not a durable invariant.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# dungeon — the keep.
# ---------------------------------------------------------------------------

ael.Component("relate-dungeon") {
    parent = ref.component("extensions")
    runtime = "subprocess_cli"
    title = "dungeon child"
    statement = "The `dungeon` child: one `--command` flag per turn, all game state in the host's store, every verb composed of `read_cypher` and `write_cypher` calls — the keep's content tables, a pure explored-map renderer, and the compass vocabulary the graph type declares."
    rationale = "The whole game is the demonstration that a child needs no store: the keep, the player, the rooms and the items are all rows the host returns, so a turn is a handful of tool calls and the process may exit after each one. What the crate owns is the vocabulary — directions, relationship types and glyphs — because those are the strings a change to the game's graph shape has to keep consistent."
    uses = [
        ael.Use(ref.component("relate-wire")) { purpose = "The MCP child glue — `serve`, `McpChild` and the typed refusals — both sides of the mount share." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-core")) { reason = "A turn's values are JSON, never engine values; the game reaches the engine only through its tool calls, so no engine crate may appear in this package.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "The child issues statements; it does not run them. A planner or executor here would mean the game decided its own transaction boundaries beside the framing the manifest declared.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("child-declares-no-state-of-its-own"), ref.invariant("one-vocabulary-per-graph-shape")]
}

ael.State(ref.component("relate-dungeon"), "keep-tables") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "One compile-time set of tables; the seed batch is generated from them and the renderer reads the legend they declare."
    title = "Keep content tables"
    statement = "The keep's authored content — rooms, exits, occupants and items, the start room, the legend, the intro text and the shell wrapper — as immutable tables the seed batch and the renderer both read."
    rationale = "The content and the graph type are the same fact twice: a room the tables place at a coordinate no exit reaches is a broken keep, and a glyph the legend never names is a map a user cannot read. One table each, so a test can assert the derivations agree."
    preserves = [ref.invariant("one-vocabulary-per-graph-shape")]
}

ael.Operation(ref.component("relate-dungeon"), "seed-keep") {
    title = "Seed the keep"
    statement = "Create the graph type, the rooms, the exits and the starting inventory — all of it in one atomic batch, so a seed that fails halfway leaves no half-built keep for the next turn to walk into."
    effects = ["io", "blocking", "allocates"]
    pre = ["The store is a fresh one; the manifest declares no `requires-fresh-store`, so the batch's own idempotence is what makes a re-seed safe."]
    post = [
        "The seed is one `batch_cypher` call: it commits entirely or not at all, because a partially seeded keep is a graph no turn's assumptions hold for."
        "The seed refuses to overwrite a keep that already has rooms; a second run reports the existing keep rather than doubling its content."
    ]
    errors = {
        Seeded = "The host refused the batch (a conflict or a schema error); the child prints the host's message and exits non-zero, so the user sees the store's own wording."
    }
    preserves = [ref.invariant("child-declares-no-state-of-its-own")]
}

ael.Operation(ref.component("relate-dungeon"), "play-turn") {
    interface = ref.interface("extension-mount")
    title = "Play one turn"
    statement = "Read the player's room and inventory with `read_cypher`, apply the verb the `--command` flag named against the keep's tables, write what changed with `write_cypher`, and render the turn's text plus the explored map."
    reads = [ref.component("relate-dungeon").state("keep-tables")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "`--command` names one of the declared verbs; an unknown one is refused with the vocabulary rather than treated as `look`."
        "Every value the turn acts on came from a row the host returned; the child fabricates no position, occupant or item."
    ]
    post = [
        "A row the child cannot decode fails the turn loudly, naming the row — a defaulted field would move the player to a room that does not exist."
        "A refused action (a locked way without the key, an item that is not here) reports the refusal in the game's voice and writes nothing."
        "The turn's writes are per-batch commits, so a failure after one call leaves a graph the next turn can still be played from."
    ]
    errors = {
        MalformedRow = "A column the verb needs was absent or the wrong type; the turn fails loudly rather than substituting a default."
        Refused = "The keep refused the action; reported in the game's voice with no write."
    }
    preserves = [ref.invariant("child-declares-no-state-of-its-own")]
}

# ---------------------------------------------------------------------------
# ideas — the linked idea store.
# ---------------------------------------------------------------------------

ael.Component("relate-ideas") {
    parent = ref.component("extensions")
    runtime = "subprocess_cli"
    title = "ideas child"
    statement = "The `ideas` child: a small linked idea store where every verb is a few `read_cypher` or `batch_cypher` calls — a bounded, normalised title and tag model, a closed link vocabulary, an embedded seed set adopted by one atomic batch, and a `hidden` package manifest."
    rationale = "The child exists to show the smallest useful extension: the model, the validators and the seed are a library a test can drive through a recording seam, and the binary adds only the manifest's flags. Keeping validation in the library rather than in the child means a refusal is tested without spawning a process."
    uses = [
        ael.Use(ref.component("relate-wire")) { purpose = "The MCP child glue the verbs call through, and the caps every batch is chunked against." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-core")) { reason = "The idea store's model is plain JSON and trimmed strings; nothing here needs an engine value type, and a leaf dependency would be the first step toward reading the store directly.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "Every fact the verbs act on is a row the host returned through a tool call; a query engine in this package would let the child answer from its own copy of the graph.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("child-declares-no-state-of-its-own"), ref.invariant("one-vocabulary-per-graph-shape")]
}

ael.State(ref.component("relate-ideas"), "seed-set") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "Parsed once from the embedded JSON; the same set seeds every store."
    title = "Embedded seed set"
    statement = "The starter ideas and their typed links, embedded in the binary as one JSON document parsed at first use — the content a store starts with, adopted by one atomic batch."
    rationale = "An embedded seed is the only content a first run has, so a malformed one would give every new user an empty store with no explanation. Parsing it strictly, and failing loudly when it does not decode, makes a broken seed a build-time-ish failure instead of a silent zero."
    preserves = [ref.invariant("child-declares-no-state-of-its-own")]
}

ael.Operation(ref.component("relate-ideas"), "run-verb") {
    interface = ref.interface("extension-mount")
    title = "Run one verb"
    statement = "Validate the manifest's flags and the `idea` positional against the model's bounds, then run the named verb — add, link, list, show, related, seed — as the few `read_cypher` or `batch_cypher` calls it needs."
    reads = [ref.component("relate-ideas").state("seed-set")]
    effects = ["io", "blocking", "allocates"]
    pre = [
        "`--command` names one of the declared verbs; an unknown one is refused naming the vocabulary rather than silently listing."
        "A title is trimmed, bounded and carries no control characters; a tag is normalised and refused when it is odd input."
    ]
    post = [
        "Input refusals happen before any tool call, so a bad title costs no round trip and leaves no row."
        "`add` of an existing title neither duplicates nor rewrites its case — the stored spelling wins, and a case variant is adopted rather than re-created."
        "`link` splices only a type from the closed vocabulary and refuses a missing target, a self-link and an off-vocabulary type, so a typo cannot invent a relationship type the graph type never declared."
        "`related` lists both directions, one line each, and says so when it truncates rather than silently bounding its output."
    ]
    errors = {
        RefusedInput = "A title, tag or link the model refuses; reported before any call."
        MalformedRow = "A returned row did not carry the columns the verb needs; the turn fails loudly rather than printing a partial answer."
        UnknownVerb = "The verb was not in the vocabulary; the refusal names the vocabulary."
    }
    preserves = [ref.invariant("one-vocabulary-per-graph-shape")]
}

# ---------------------------------------------------------------------------
# What the two children share.
# ---------------------------------------------------------------------------

ael.Invariant("child-declares-no-state-of-its-own") {
    category = "safety"
    title = "A child holds no durable state of its own"
    statement = "Neither child writes a file, keeps a database handle or carries state between runs: everything they act on arrives as a row from a `read_cypher`/`tools/call` result, everything they change leaves as a `write_cypher`/`batch_cypher` call, and a process that exits loses nothing the store does not already hold."
    rationale = "The mount spawns a child per run and gives it no argv and no store path. A child that kept its own state would be a second source of truth for a graph the host owns, and a user would see two answers that disagree with no way to tell which one the store has."
    scope = [ref.component("relate-dungeon"), ref.component("relate-ideas")]
}

ael.Invariant("one-vocabulary-per-graph-shape") {
    category = "consistency"
    title = "A graph shape is spelled once"
    statement = "The strings a child's graph shape depends on — relationship types, direction words, compass deltas, glyphs, link kinds — come from one table each, and every derivation (the DDL, the legend, the renderer, the parser) reads that table rather than carrying a copy."
    rationale = "A relationship type spelled in the DDL and again in a verb's statement is two facts that a rename splits. The dungeon's compass and the idea store's link kinds are exactly the vocabularies a user's queries name, so a divergence is a query that stops matching rather than a compile error."
    scope = [ref.component("relate-dungeon"), ref.component("relate-ideas")]
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-dungeon")) {
    owns = [impl.glob("extensions/relate-dungeon/**")]
    code = [
        impl.symbol("run", file = "extensions/relate-dungeon/src/dispatch.rs")
        impl.symbol("Game")
        impl.symbol("HostSession")
        impl.symbol("Direction")
        impl.symbol("ROOMS", file = "extensions/relate-dungeon/src/keep.rs")
        impl.symbol("EXITS", file = "extensions/relate-dungeon/src/keep.rs")
        impl.symbol("LEGEND", file = "extensions/relate-dungeon/src/data.rs")
        impl.symbol("render_map")
    ]
}

impl.Bind(ref.component("relate-dungeon").state("keep-tables")) {
    code = [
        impl.symbol("ROOMS", file = "extensions/relate-dungeon/src/keep.rs")
        impl.symbol("EXITS", file = "extensions/relate-dungeon/src/keep.rs")
        impl.symbol("LEGEND", file = "extensions/relate-dungeon/src/data.rs")
    ]
    verified_by = [
        impl.symbol("layout_is_consistent")
        impl.symbol("legend_names_every_glyph_the_renderer_draws")
        impl.symbol("graph_type_declares_every_compass_rel")
    ]
}

impl.Bind(ref.component("relate-dungeon").operation("seed-keep")) {
    code = [impl.symbol("Game::seed", file = "extensions/relate-dungeon/src/game.rs")]
    verified_by = [impl.symbol("seed_is_one_atomic_batch")]
}

impl.Bind(ref.component("relate-dungeon").operation("play-turn")) {
    code = [
        impl.symbol("run", file = "extensions/relate-dungeon/src/dispatch.rs")
        impl.symbol("Game")
        impl.symbol("Game::play", file = "extensions/relate-dungeon/src/game.rs")
    ]
    verified_by = [
        impl.symbol("a_malformed_row_fails_loudly")
        impl.symbol("locked_way_refuses_without_the_key")
        impl.symbol("move_forms_share_one_policy")
        impl.symbol("render_map_windows_and_grows_with_exploration")
        impl.symbol("report_is_the_single_newline_boundary")
        impl.symbol("unknown_topic_gets_the_in_voice_deflection")
    ]
}

impl.Bind(ref.component("relate-ideas")) {
    owns = [impl.glob("extensions/relate-ideas/**")]
    code = [
        impl.symbol("run")
        impl.symbol("Envelope")
        impl.symbol("HostSession")
        impl.symbol("LinkKind")
        impl.symbol("MAX_TITLE")
        impl.symbol("MAX_ROWS")
        impl.symbol("load")
    ]
}

impl.Bind(ref.component("relate-ideas").state("seed-set")) {
    code = [impl.symbol("load"), impl.symbol("Seed")]
    verified_by = [
        impl.symbol("the_embedded_seed_parses_and_is_clean")
        impl.symbol("a_malformed_seed_fails_loudly")
    ]
}

impl.Bind(ref.component("relate-ideas").operation("run-verb")) {
    code = [impl.symbol("run", file = "extensions/relate-ideas/src/verbs.rs"), impl.symbol("LinkKind")]
    verified_by = [
        impl.symbol("titles_are_trimmed_bounded_and_control_free")
        impl.symbol("tags_normalise_and_refuse_odd_input")
        impl.symbol("link_refuses_missing_targets_self_links_and_off_vocabulary_types")
        impl.symbol("add_of_an_existing_title_neither_duplicates_nor_rewrites_case")
        impl.symbol("related_lists_both_directions_one_line_each")
        impl.symbol("an_unknown_verb_names_the_vocabulary")
        impl.symbol("a_malformed_row_fails_the_turn")
        impl.symbol("seed_is_one_atomic_idempotent_batch")
    ]
}

impl.Bind(ref.invariant("child-declares-no-state-of-its-own")) {
    verified_by = [
        impl.symbol("seed_is_one_atomic_batch")
        impl.symbol("seed_is_one_atomic_idempotent_batch")
    ]
}

impl.Bind(ref.invariant("one-vocabulary-per-graph-shape")) {
    verified_by = [
        impl.symbol("compass_one_table_derivations_agree")
        impl.symbol("graph_type_declares_every_compass_rel")
        impl.symbol("link_kinds_parse_from_the_one_table")
    ]
}
