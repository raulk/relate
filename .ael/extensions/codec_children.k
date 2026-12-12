# Folder codec children — the YAML span kit and the `structured` codec.
#
# R2: each owns state across a call sequence. The span kit holds a parsed
# document whose every node knows its byte range, and the structured codec
# holds the compiled view of a store ontology's data-source tables. Both
# write back into files a user owns, so "what the codec touched" is exactly
# what must stay true.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# relate-codec-yaml — the span kit.
# ---------------------------------------------------------------------------

ael.Component("relate-codec-yaml") {
    parent = ref.component("extensions")
    runtime = "in_process_rust_crate"
    title = "YAML/JSON span kit"
    statement = "A document as a tree of byte ranges: parse YAML or JSON into nodes that know their spans, type scalars through the core schema, render values back in their original style, and edit the text by byte-range splices so every byte the edit does not cover stays exactly as it was."
    description = "A library, not a child: it serves no wire itself. The operations below name the folder codec wire because they are what a relate-codec/1 codec's `decode` and `encode` answers are built on — the `structured` child links this crate for both, and the same functions are usable in process by a built-in codec. Keeping the grammar out of the codec is what lets one parser serve an installed child and an in-process implementation alike."
    rationale = "A codec child writes back into files under version control. Rewriting a document from a parsed tree reformats it, reorders its keys and drops its comments, so one changed property becomes a whole-file diff a reviewer cannot read. Byte-range edits are the only shape that makes a commit's diff its own change."
    uses = [
        ael.Use(ref.component("relate-markdown")) { purpose = "The YAML core-schema scalar toolkit the markdown vault's frontmatter shares, so both readers type a plain scalar the same way." }
        ael.Use(ref.component("relate-model")) { purpose = "The folder-codec exchange types and the values a decoded scalar becomes." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-storage")) { reason = "A span kit reads text, never a store. The codec's checkpoint gate, sidecar and journal are the host's, and a kit that referenced them could not be linked by an in-process codec and a child alike.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "The kit decodes files into values the host turns into a graph; knowing the graph layout would make it unusable from a child, which has no graph.", per = [ref.constraint("engine-leaf-purity")] }
    ]
    preserves = [ref.invariant("untouched-bytes-are-untouched"), ref.invariant("codec-refusal-keeps-its-kind"), ref.invariant("parse-cost-is-bounded")]
}

ael.State(ref.component("relate-codec-yaml"), "document-tree") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One tree per file text; a node's span indexes the text it was parsed from and is never valid against another."
    title = "Span tree"
    statement = "A parsed document as shared nodes, each carrying its byte range, its content start (after any anchor and tag), its scalar style, and the core-schema value it resolves to."
    rationale = "The span is the whole point: it is what lets an edit become a splice rather than a re-render. An anchored node is stored once and shared by its aliases, so the tree's size is the document's written size, not its expanded size."
    preserves = [ref.invariant("untouched-bytes-are-untouched"), ref.invariant("parse-cost-is-bounded")]
}

ael.Operation(ref.component("relate-codec-yaml"), "parse-document") {
    interface = ref.interface("folder-codec-wire")
    title = "Parse a document"
    statement = "Build the span tree from the parser's events and their span markers, resolving each scalar through the core schema and refusing a document whose expanded size, depth or key repetition is out of bounds."
    writes = [ref.component("relate-codec-yaml").state("document-tree")]
    effects = ["allocates"]
    pre = ["The text is already known to be the syntax the caller asked for; a JSON read is the JSON grammar's, never the YAML grammar's leniency."]
    post = [
        "A node's range starts at its properties and its content at `body`; a block collection's range runs from its first token to the end of its last descendant."
        "An anchored node is stored once and an alias shares it as a lazily built view, so a document whose aliases nest costs only what a reader visits."
        "The document's expanded size — every alias counted as the nodes it stands for — is checked against a budget at parse, so an alias bomb is refused rather than expanded."
        "A repeated key, malformed text and a depth past the limit are refusals naming the file and the key, never a partial tree."
    ]
    errors = {
        Malformed = "The text did not parse, or a key repeated; the refusal names the file and the offending key."
        NodeBudget = "The expanded size passed the document's node budget; refused at parse rather than while expanding an alias."
    }
    preserves = [ref.invariant("parse-cost-is-bounded"), ref.invariant("codec-refusal-keeps-its-kind")]
}

ael.Operation(ref.component("relate-codec-yaml"), "apply-edits") {
    interface = ref.interface("folder-codec-wire")
    title = "Apply byte-range edits"
    statement = "Collect the edits a checkpoint wants — set, replace, remove, append and list rewrites — as byte-range splices over the original text, refuse a batch with overlapping ranges, and produce the file's new text with every uncovered byte unchanged."
    reads = [ref.component("relate-codec-yaml").state("document-tree")]
    effects = ["allocates"]
    pre = [
        "Every range was derived from this text's own parse; a splice against a different text is meaningless."
        "A quoted scalar ends at its closing quote and a block scalar's trailing blank lines lie outside its range, so a rewrite cannot swallow a neighbour."
    ]
    post = [
        "Everything no splice covers stays byte-identical — the change's diff is its own change, comments and quoting included."
        "A set keeps the token's own quoting and its trailing comment unless the new value cannot be written that way."
        "A value an alias stands for is not edited, and removing an anchor an alias still refers to is refused."
        "A JSON renderer writes strings double-quoted, refuses a non-finite float, and edits its always-inline collections comma-aware."
    ]
    errors = {
        Unsupported = "The edit cannot be expressed in the text's own grammar — a JSON document cannot hold a non-finite float — refused as `unsupported`, never emitted as invalid text."
        Overlap = "Two splices covered the same byte; the whole batch refuses, so an edit never applies half of itself."
    }
    preserves = [ref.invariant("untouched-bytes-are-untouched")]
}

# ---------------------------------------------------------------------------
# relate-storage-codec-structured — CSV, line, JSON and YAML as a graph.
# ---------------------------------------------------------------------------

ael.Component("relate-storage-codec-structured") {
    parent = ref.component("extensions")
    runtime = "subprocess_cli"
    title = "structured folder codec child"
    statement = "The `storage-codec-structured` child: every table is a view over the files a glob selects and every node and relationship mapping is declared in the store ontology's `extensions.data_source_tables` and `extensions.data_source_mappings`, so one codec reads and writes CSV, line-oriented files, JSON and YAML as a keyed graph."
    rationale = "The engine may not link a parser per format, and a folder codec is the one seam that lets a user's own file layout become a live store. The mapping lives in the store's ontology rather than in the codec because it describes the store's data, not the codec's behaviour — one codec child covers every folder whose shape its ontology declares."
    uses = [
        ael.Use(ref.component("relate-wire")) { purpose = "The relate-codec/1 serve loop and its typed refusal vocabulary — the codec child's whole process." }
        ael.Use(ref.component("relate-codec-yaml")) { purpose = "The span kit the YAML and JSON documents are read and written through: byte-range edits, scalar typing, styled rendering." }
        ael.Use(ref.component("relate-model")) { purpose = "The folder-codec trait, the exchange types and the values a decoded cell becomes." }
        ael.Use(ref.component("relate-core")) { purpose = "The temporal parser a declared temporal property's ISO text is read with and rendered by." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-storage")) { reason = "The codec sees files and a graph delta through the trait; reaching the store's sidecar or journal would make the same implementation unable to run behind relate-codec/1 as a child.", per = [ref.constraint("dependency-groups")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "A codec decodes into keyed nodes and relationships, never into the live graph; a codec holding the graph layout cannot be a child and cannot be swapped for the built-in one.", per = [ref.constraint("engine-leaf-purity")] }
    ]
    implements = [ref.interface("folder-codec-wire")]
    preserves = [
        ref.invariant("untouched-bytes-are-untouched")
        ref.invariant("codec-refusal-keeps-its-kind")
        ref.invariant("commit-check-precedes-the-write")
        ref.invariant("mapping-is-the-ontology")
    ]
}

ael.State(ref.component("relate-storage-codec-structured"), "compiled-mapping") {
    form = "ir"
    persistence = "memory"
    access = "owner_only"
    concurrency = "immutable"
    consistency = "Compiled once per call from the ontology the host sends; the codec keeps no state between answers."
    title = "Compiled data-source mapping"
    statement = "The store ontology's data-source tables and mappings compiled into table views, node maps with their key properties, and relationship maps with their joins — with the spec's `mappable` rules applied before the codec's own checks."
    rationale = "The spec model is a document and the codec needs an index: which column is which property, which columns key a node, which columns join a relationship. Compiling it is where an unmappable declaration is refused, before a file is read, so a bad ontology costs no I/O."
    preserves = [ref.invariant("mapping-is-the-ontology")]
}

ael.Operation(ref.component("relate-storage-codec-structured"), "select-files") {
    interface = ref.interface("folder-codec-wire")
    title = "Select the folder's files"
    statement = "Declare the extensions the codec reads, ask for hidden files (a `.env` is one of its line formats), and narrow a walked folder to the files the compiled tables' globs select."
    reads = [ref.component("relate-storage-codec-structured").state("compiled-mapping")]
    effects = { forbids = ["io", "blocking"] }
    post = [
        "Selection is a pure function of the walked paths and the compiled globs: two calls over one folder select the same files."
        "A hidden file is offered by the declaration rather than special-cased per format."
    ]
    preserves = [ref.invariant("mapping-is-the-ontology")]
}

ael.Operation(ref.component("relate-storage-codec-structured"), "decode-files") {
    interface = ref.interface("folder-codec-wire")
    title = "Decode files into a keyed graph"
    statement = "Read the selected files in their declared syntax, turn each row into a node or relationship through its mapping, join relationship ends by foreign key or join table, and return the keyed graph plus the codec's (empty) state."
    reads = [ref.component("relate-storage-codec-structured").state("compiled-mapping")]
    calls = [ref.component("relate-codec-yaml").operation("parse-document")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The store's ontology declares at least one table and one mapping; an ontology with neither yields no files and no rows."]
    post = [
        "A key is a node's identity: a multi-column key joins its values escaped, and a single key value never spells a composite key or a document path, so one node has one spelling."
        "A CSV cell is a string unless the ontology declares a type, and a cell its declared type cannot read refuses naming its line rather than defaulting."
        "A refusal never quotes the cell it refuses, so a file's content does not leak into an error message a user pastes elsewhere."
        "A relationship end that does not cover the end node's key refuses; a partly empty end key refuses rather than joining by a prefix."
        "Two tables reading one document in two syntaxes is a refusal, not a race over which one wins."
    ]
    errors = {
        Malformed = "A file did not parse in its declared syntax, a cell its declared type cannot read, or a row's key was missing; the refusal names the file, the line and the field."
        Unsupported = "The ontology's declarations cannot be satisfied — an unmappable rule, a key naming no node or several — refused before any file is read."
    }
    preserves = [ref.invariant("mapping-is-the-ontology"), ref.invariant("codec-refusal-keeps-its-kind")]
}

ael.Operation(ref.component("relate-storage-codec-structured"), "encode-checkpoint") {
    interface = ref.interface("folder-codec-wire")
    title = "Encode a checkpoint as a patch"
    statement = "Lay the graph's delta over the original files the tables read and produce the patch: appended rows, in-place cell edits, repointed foreign keys and join-row changes, each spliced into the file it belongs to."
    reads = [ref.component("relate-storage-codec-structured").state("compiled-mapping")]
    calls = [ref.component("relate-codec-yaml").operation("apply-edits")]
    effects = ["io", "blocking", "allocates"]
    pre = ["The commit check admitted this delta; an unadmitted delta never reaches encode."]
    post = [
        "An unchanged graph leaves every document and every text view exactly as it was — a checkpoint over no change writes no bytes."
        "A cell keeps its quoting and gains it only when it must; a CSV append keeps the file's line break, its byte-order mark and a missing last break."
        "A changed key rekeys its node and follows into every reference, so a rename is one edit and not a dangling foreign key."
        "Two tables appending to one file separate its last line once, so concurrent appends do not fuse two rows."
        "A document change the rows cannot hold refuses as `unsupported`; an edit the template cannot read back refuses rather than writing text it could not re-decode."
    ]
    errors = {
        Unsupported = "The delta names something the files cannot express — an unmapped property, a removed anchor an alias still refers to; refused so the commit does not land a half-representable change."
        Malformed = "A write produced text the codec cannot read back; refused rather than committed."
    }
    preserves = [ref.invariant("untouched-bytes-are-untouched"), ref.invariant("codec-refusal-keeps-its-kind")]
}

ael.Operation(ref.component("relate-storage-codec-structured"), "check-commit") {
    interface = ref.interface("folder-codec-wire")
    title = "Check a commit before it lands"
    statement = "For a pending delta, name the files it touches so the host can send them back, then encode the delta laid over those files and answer admit or refuse — before anything is written."
    reads = [ref.component("relate-storage-codec-structured").state("compiled-mapping")]
    effects = { forbids = ["io", "blocking"] }
    pre = ["The first call carries no files: the answer names the ones the delta reaches, and the host sends exactly those on the next call."]
    post = [
        "The answer is `need` until every file the delta reaches has been sent, then `admit` or a typed refusal — the host never commits an unchecked delta."
        "A new node's row and a relationship mapped from its own table go in the file the table's placement names; with none, the check refuses because no file it can read decides the row."
        "A key in the sent files naming a node in an unread file joins nothing, so a partially read folder cannot produce a wrong join."
        "The check is the codec's declared refusal point: a delta it cannot express is refused here, never discovered during the write."
    ]
    errors = {
        Need = "Not a failure: the answer names the files the check needs next."
        Unsupported = "The delta names a row no table can place, or a new node of an unmapped label; refused before any file is read."
    }
    preserves = [ref.invariant("commit-check-precedes-the-write")]
}

# ---------------------------------------------------------------------------
# What the two codec children share.
# ---------------------------------------------------------------------------

ael.Invariant("untouched-bytes-are-untouched") {
    category = "safety"
    title = "A checkpoint writes only the bytes it changed"
    statement = "Every write back into a user's file is a byte-range edit over the original text: the bytes no edit covers are byte-identical afterwards, including comments, quoting style, key order, line endings and a missing final newline. An unchanged graph writes nothing at all."
    rationale = "These folders live in version control and are edited by people. A codec that re-renders a document turns one changed property into a whole-file diff, and the reviewer can no longer see the change the commit is about — which is the one thing the folder-as-store model has to keep."
    scope = [ref.component("relate-codec-yaml"), ref.component("relate-storage-codec-structured")]
}

ael.Invariant("commit-check-precedes-the-write") {
    category = "safety"
    title = "A folder commit is admitted before a byte is written"
    statement = "A commit's delta is checked against the codec's own encoding — over the files it touches — and refused there if the files cannot express it; a refusal leaves every file byte-identical, and an admitted delta's encode cannot fail on a representability ground."
    rationale = "The host's commit gate calls the check once and then writes. If the unrepresentable case were only discovered during encode, the host would be holding a delta it has already admitted and part of a patch it cannot complete — a store that half-committed into a user's working tree."
    scope = [ref.component("relate-storage-codec-structured")]
}

ael.Invariant("mapping-is-the-ontology") {
    category = "consistency"
    title = "The mapping is the store's declaration, not the codec's"
    statement = "Every table's file glob, every node's label and key, every property's column and declared type, and every relationship's join come from the store ontology's data-source declarations; the codec adds no table, no label and no column of its own."
    rationale = "The codec is generic over folders by design. A default table or a fallback mapping compiled into it would silently decode a folder the store never declared, and the graph would hold labels whose meaning came from the binary rather than from the store."
    scope = [ref.component("relate-storage-codec-structured")]
}

ael.Invariant("parse-cost-is-bounded") {
    category = "budget"
    title = "A document's cost is its written size plus what a reader visits"
    statement = "A YAML document is refused when its expanded size — every alias counted as the nodes it stands for — passes a budget derived from the text's own length, and an alias's content is a view built one level at a time; nesting depth and repeated keys are refused at the same parse."
    rationale = "An alias bomb is a hundred-byte document that expands to more nodes than memory holds, so a reader that expands an alias into a copy has a denial of service for one user's file. Making the alias a lazy view means the bound is what the reader actually visits, and the expanded-size budget makes even that a refusal rather than a slow death."
    scope = [ref.component("relate-codec-yaml")]
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-codec-yaml")) {
    owns = [impl.glob("extensions/relate-codec-yaml/**")]
    code = [
        impl.symbol("parse")
        impl.symbol("Node")
        impl.symbol("MapEntry")
        impl.symbol("Edits")
        impl.symbol("Splices")
        impl.symbol("Syntax")
        impl.symbol("ListItem")
        impl.symbol("MAX_DEPTH")
        impl.symbol("MIN_NODE_BUDGET")
    ]
}

impl.Bind(ref.component("relate-codec-yaml").state("document-tree")) {
    code = [impl.symbol("Node"), impl.symbol("MapEntry")]
    verified_by = [
        impl.symbol("nested_anchors_over_a_big_list_are_stored_once")
        impl.symbol("an_anchored_scalar_keeps_its_anchor_in_every_context")
    ]
}

impl.Bind(ref.component("relate-codec-yaml").operation("parse-document")) {
    code = [impl.symbol("parse"), impl.symbol("Builder::scalar", file = "extensions/relate-codec-yaml/src/yaml.rs")]
    verified_by = [
        impl.symbol("malformed_documents_are_refused_naming_the_file")
        impl.symbol("a_repeated_key_is_refused_naming_it")
        impl.symbol("an_alias_bomb_is_refused_by_the_node_budget")
        impl.symbol("plain_scalars_take_core_schema_types")
        impl.symbol("aliased_flow_collections_are_not_edited")
    ]
}

impl.Bind(ref.component("relate-codec-yaml").operation("apply-edits")) {
    code = [impl.symbol("Edits"), impl.symbol("Splices"), impl.symbol("Splices::apply", file = "extensions/relate-codec-yaml/src/splice.rs")]
    verified_by = [
        impl.symbol("a_splice_edits_raw_bytes_and_refuses_an_overlap")
        impl.symbol("a_set_keeps_the_quoting_the_comment_and_every_other_byte")
        impl.symbol("renaming_every_name_in_a_real_yaml_corpus_touches_only_those_values")
        impl.symbol("multibyte_text_edits_at_byte_offsets")
        impl.symbol("json_refuses_non_finite_floats")
        impl.symbol("json_object_entries_insert_and_remove_comma_aware")
        impl.symbol("block_mappings_append_and_remove_whole_lines")
        impl.symbol("a_block_scalar_is_rewritten_as_a_block")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured")) {
    owns = [impl.glob("extensions/relate-storage-codec-structured/**")]
    code = [
        impl.symbol("StructuredCodec")
        impl.symbol("StructuredCodec::open", file = "extensions/relate-storage-codec-structured/src/lib.rs")
        impl.symbol("info")
        impl.symbol("refuse")
        impl.symbol("Mapping")
        impl.symbol("decode")
        impl.symbol("encode")
        impl.symbol("check")
        impl.symbol("parse_template")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured").state("compiled-mapping")) {
    code = [impl.symbol("Mapping"), impl.symbol("compile"), impl.symbol("Declared", file = "extensions/relate-storage-codec-structured/src/declared.rs")]
    verified_by = [
        impl.symbol("a_key_naming_no_node_or_several_refuses")
        impl.symbol("only_strings_and_integers_key_a_node")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured").operation("select-files")) {
    code = [impl.symbol("Mapping::claims", file = "extensions/relate-storage-codec-structured/src/mapping.rs"), impl.symbol("sources")]
    verified_by = [
        impl.symbol("a_new_row_in_a_wildcard_table_naming_no_file_refuses")
        impl.symbol("env_and_codeowners_lines_are_rows")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured").operation("decode-files")) {
    code = [impl.symbol("decode"), impl.symbol("Model::group", file = "extensions/relate-storage-codec-structured/src/decode.rs"), impl.symbol("place")]
    verified_by = [
        impl.symbol("csv_files_join_through_foreign_keys_and_join_tables")
        impl.symbol("a_csv_cell_its_declared_type_cannot_read_refuses_with_its_line")
        impl.symbol("a_multi_column_key_joins_its_values_escaped")
        impl.symbol("a_single_key_value_never_spells_a_composite_key_or_a_document_path")
        impl.symbol("a_refusal_never_quotes_the_cell_it_refuses")
        impl.symbol("relationship_ends_must_cover_the_end_node_key")
        impl.symbol("a_partly_empty_end_key_refuses")
        impl.symbol("tables_reading_one_document_in_two_syntaxes_are_refused")
        impl.symbol("document_rows_decode_with_their_bindings")
        impl.symbol("the_scanner_refuses_what_rfc_4180_does_not_spell")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured").operation("encode-checkpoint")) {
    code = [impl.symbol("encode"), impl.symbol("same_props")]
    verified_by = [
        impl.symbol("an_unchanged_graph_leaves_every_document_as_it_is")
        impl.symbol("an_unchanged_graph_leaves_every_text_view_as_it_is")
        impl.symbol("a_csv_cell_keeps_its_quoting_and_gains_it_only_when_needed")
        impl.symbol("a_changed_key_rekeys_its_node_and_follows_into_every_reference")
        impl.symbol("two_tables_appending_to_one_file_separate_its_last_line_once")
        impl.symbol("csv_appends_keep_the_line_break_the_bom_and_a_missing_last_break")
        impl.symbol("document_changes_the_rows_cannot_hold_refuse")
        impl.symbol("line_edits_the_template_cannot_read_back_refuse")
    ]
}

impl.Bind(ref.component("relate-storage-codec-structured").operation("check-commit")) {
    code = [impl.symbol("check"), impl.symbol("reach")]
    verified_by = [
        impl.symbol("the_codec_refuses_at_commit")
        impl.symbol("an_expressible_delta_needs_its_files_once_and_is_admitted")
        impl.symbol("a_new_node_of_an_unmapped_label_refuses_before_any_file_is_read")
        impl.symbol("a_duplicate_key_refuses_at_commit")
        impl.symbol("an_unmapped_property_refuses_at_commit")
        impl.symbol("a_new_row_whose_literal_file_is_absent_refuses")
        impl.symbol("a_relationship_in_a_one_file_join_table_is_admitted")
    ]
}

impl.Bind(ref.invariant("untouched-bytes-are-untouched")) {
    verified_by = [
        impl.symbol("renaming_every_name_in_a_real_yaml_corpus_touches_only_those_values")
        impl.symbol("an_unchanged_graph_leaves_every_document_as_it_is")
        impl.symbol("an_unchanged_graph_leaves_every_text_view_as_it_is")
    ]
}

impl.Bind(ref.invariant("commit-check-precedes-the-write")) {
    verified_by = [
        impl.symbol("the_codec_refuses_at_commit")
        impl.symbol("an_expressible_delta_needs_its_files_once_and_is_admitted")
    ]
}

impl.Bind(ref.invariant("mapping-is-the-ontology")) {
    verified_by = [
        impl.symbol("a_new_node_of_an_unmapped_label_refuses_before_any_file_is_read")
        impl.symbol("a_relationship_naming_its_file_needs_that_file")
    ]
}

impl.Bind(ref.invariant("parse-cost-is-bounded")) {
    verified_by = [
        impl.symbol("an_alias_bomb_is_refused_by_the_node_budget")
        impl.symbol("nested_anchors_over_a_big_list_are_stored_once")
    ]
}
