# relate-ontology — the ontology document and the graph type.
#
# R2: the document is a user-authored input with its own schema, canonical
# form and versioning, and it is the source the graph type is derived from.
# A permissive parse here is a store that accepts a graph it cannot express.

import ael
import ael.impl
import ael.ref

ael.Interface("graph-type-document") {
    mechanism = "format"
    subtype = "schema"
    compatibility = "a stored canonical document re-parses to byte-identical text; a document naming a shape this build cannot express is refused, never downgraded"
    title = "Graph type document"
    statement = "The ontology document and its SHOW-rendered DDL form: one canonical byte form describing node and relationship kinds, property keys and their value types, keys, uniqueness constraints and indexes."
    rationale = "The document is both the user's authored file and the store's committed artifact, so its canonical form is the format — a serializer that reorders members turns every upgrade into an unreviewable diff."
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.Component("relate-ontology") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Ontology and graph type"
    statement = "The ontology document model, its parser, validator, canonicalizer and serializer, and the converter that derives a graph type — node and relationship kinds, property keys, key and uniqueness constraints, indexes — from a document."
    rationale = "A document that round-trips to a different canonical form is a document whose bytes cannot be a store's committed artifact; canonicalization is therefore part of the format, not a formatting nicety."
    uses = [
        ael.Use(ref.component("relate-names")) { purpose = "Interned label and property-key names from a document." }
        ael.Use(ref.component("relate-parser")) { purpose = "Renders and re-parses the DDL text a graph type is shown as, so the SHOW form and the stored form stay one grammar." }
    ]
    implements = [ref.interface("graph-type-document")]
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.State(ref.component("relate-ontology"), "ontology-document") {
    form = "model"
    persistence = "disk"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "One canonical byte form per document; a re-serialization of a parsed document is byte-identical."
    title = "Ontology document"
    statement = "The store's committed ontology text: parsed, validated, canonicalized, and stored verbatim beside the snapshot so a later open can verify it against the graph it describes."
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.State(ref.component("relate-ontology"), "graph-type") {
    form = "model"
    persistence = "memory"
    access = "shared_read"
    concurrency = "immutable"
    consistency = "Derived: a graph type is a pure function of the committed document plus the catalog's own DDL."
    derived_from = ref.component("relate-ontology").state("ontology-document")
    invalidation = "Rebuilt whenever the committed document changes; never edited in place."
    title = "Graph type"
    statement = "The node and relationship types, property keys and their value types, key and uniqueness constraints and indexes the engine enforces — derived from the ontology document, or created directly by graph-type DDL."
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.Operation(ref.component("relate-ontology"), "parse-document") {
    title = "Parse and validate an ontology document"
    statement = "Parses a document in any accepted form, validates it against the document schema, reports every issue with its location, and refuses a document that names a shape the engine cannot express."
    effects = { forbids = ["io", "blocking"] }
    post = [
        "Every issue is reported with a library message and a location, not a bare 'invalid'."
        "A non-object root, a conflicting label pair or a flag-generated constraint id colliding with an explicit one is a reported issue, not a silently repaired document."
    ]
    errors = {
        OntologyInvalid = "Reports each issue with its path; the document is not installed and nothing is derived from it."
    }
}

ael.Operation(ref.component("relate-ontology"), "canonicalize-document") {
    interface = ref.interface("graph-type-document")
    title = "Canonicalize a document"
    statement = "Serializes a parsed document into its one canonical byte form: fixed header, ordered members, and every derived value materialized."
    post = ["Parsing and re-serializing a canonical document is byte-identical, which is what lets the canonical bytes be a store's committed artifact."]
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.Operation(ref.component("relate-ontology"), "derive-graph-type") {
    interface = ref.interface("graph-type-document")
    title = "Derive a graph type"
    statement = "Converts a validated document into the graph type the executor enforces: node and relationship kinds, property keys with their admitted value types, key and uniqueness constraints, and the indexes the document asks for."
    reads = [ref.component("relate-ontology").state("ontology-document")]
    writes = [ref.component("relate-ontology").state("graph-type")]
    post = [
        "A derived constraint or index is nameable and shows up in SHOW before any data is written."
        "A document that derives nothing is not an error: a graph type is optional, and labels need no DDL."
    ]
    preserves = [ref.invariant("ontology-canonical-form")]
}

ael.Invariant("ontology-canonical-form") {
    category = "consistency"
    title = "The ontology document has one canonical form"
    statement = "The document is parsed, validated and canonicalized before it is stored, and a stored canonical document re-parses to byte-identical text; a document this build cannot express is refused rather than stored in a lossy form."
    rationale = "The stored document is a committed, user-visible file and the source of a stored graph type; a lossy round trip means the file a user reads describes a different graph than the one the store enforces."
    scope = [ref.component("relate-ontology")]
}

impl.Bind(ref.component("relate-ontology")) {
    owns = [impl.glob("relate/relate-ontology/**")]
    code = [
        impl.symbol("parse_stored_ontology_document", purpose = "The one reader a stored document comes back through.")
        impl.symbol("canonicalize_ontology_document", purpose = "The one canonicalizer; the stored byte form's definition.")
    ]
}

impl.Bind(ref.invariant("ontology-canonical-form")) {
    verified_by = [
        impl.symbol("issues_document")
    ]
}
