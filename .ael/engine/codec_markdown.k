# relate-codec-markdown — the built-in folder codec.
#
# R4: a vault's files are the contract. A user edits them, a git history
# diffs them, and an older engine must read them back. The compatibility
# surface is the file layout and the sidecar keys.

import ael
import ael.impl
import ael.ref

ael.Component("relate-codec-markdown") {
    parent = ref.component("engine")
    runtime = "in_process_rust_crate"
    title = "Markdown vault codec"
    statement = "The built-in folder codec: reads a folder of markdown files into a keyed graph (frontmatter and body properties, wikilink relationships, per-label key properties) and renders the graph back to files and links, with generated index.md / log.md views, a visible-only walk, implicit key constraints and legacy identity adoption."
    rationale = "Markdown is part of the product on every surface, including builds that load no extension child, so it cannot be an installed extension — and it links only the engine's leaf crates so the same implementation can also run behind the codec wire, which is the proof that the folder-codec trait is the whole contract."
    uses = [
        ael.Use(ref.component("relate-core")) { purpose = "Errors and the store's value encoding a document is written with." }
        ael.Use(ref.component("relate-model")) { purpose = "The folder-codec exchange types and the values a frontmatter key holds." }
        ael.Use(ref.component("relate-markdown")) { purpose = "The vault grammar: frontmatter, wikilinks, sanitized names and the YAML scalar toolkit." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-storage")) { reason = "A codec that reaches the store's internals would stop the folder-codec trait being the whole contract; that is exactly why markdown is its own crate rather than a module inside the storage toolkit.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-executor")) { reason = "A codec sees values through the trait, never a graph; a codec holding the graph layout cannot run behind relate-codec/1. R9 confines this crate to relate-core, relate-model and relate-markdown.", per = [ref.constraint("engine-leaf-purity")] }
        ael.Forbid(ref.component("relate-parser")) { reason = "R9: the built-in codec's normal and build dependencies are the three leaf crates only, so the same implementation runs in the host's process or as a child process byte-identically.", per = [ref.constraint("engine-leaf-purity")] }
    ]
    implements = [ref.interface("folder-codec-wire")]
    preserves = [
        ref.invariant("vault-roundtrip-is-byte-identical")
        ref.invariant("vault-refuses-what-it-cannot-express")
    ]
}

ael.State(ref.component("relate-codec-markdown"), "sidecar") {
    form = "store"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "One sidecar per store, keyed by codec name; a dirty WAL replays across an engine upgrade in either direction."
    title = "Store sidecar"
    statement = "The codec's recorded state beside the store: the learned schema, the body-property configuration, the vector-indexed properties, the exclusion list, the store's value encoding, and the relationship identities the files were keyed by."
    preserves = [ref.invariant("vault-roundtrip-is-byte-identical")]
}

ael.Operation(ref.component("relate-codec-markdown"), "load-vault") {
    interface = ref.interface("folder-codec-wire")
    title = "Load a vault"
    statement = "Walks the visible files the exclusion list leaves, parses each, resolves wikilinks to identities — the host's identity first, then once under the legacy codec identity — and returns nodes, relationships and the codec's state."
    reads = [ref.component("relate-codec-markdown").state("sidecar")]
    effects = ["io", "allocates"]
    pre = ["A read-only open of an unbootstrapped vault writes nothing: load must not bootstrap, adopt or repair."]
    post = [
        "Two links resolving to one relationship load as one relationship."
        "A file the codec cannot read refuses as malformed; a graph the files cannot express refuses as unsupported."
        "An older sidecar's relationship ids are adopted so a dirty WAL lands on the same relationships, and the next sidecar write records the host's identities."
    ]
    errors = {
        FolderCodecMalformed = "A file that cannot be parsed refuses the load with `folder codec 'markdown': malformed: …` (exit 1 on the CLI)."
        FolderCodecUnsupported = "A store whose sidecar or ontology this build cannot honour refuses rather than half-loading."
    }
    preserves = [ref.invariant("vault-roundtrip-is-byte-identical")]
}

ael.Operation(ref.component("relate-codec-markdown"), "check-commit") {
    interface = ref.interface("folder-codec-wire")
    title = "Check a pending commit"
    statement = "Validates the nodes a commit is about to write against the vault's expressible shapes — every node has a label, each label's key property is present and unique, no file name is reserved — before the WAL append."
    post = [
        "A refusal is `unsupported`, not a storage error: the CLI exits 6 and network clients see the constraint-validation status."
        "A node with no element to write is not checked."
        "A checkpoint-point codec refuses only at checkpoint; the markdown codec refuses at commit, so no unchecked commit is ever admitted."
    ]
    errors = {
        FolderCodecUnsupported = "Missing label, missing or colliding implicit key, or a reserved file name refuses the commit with the reason named."
    }
    preserves = [ref.invariant("vault-refuses-what-it-cannot-express")]
}

ael.Operation(ref.component("relate-codec-markdown"), "checkpoint-vault") {
    interface = ref.interface("folder-codec-wire")
    title = "Checkpoint a vault"
    statement = "Renders the graph back to files: one file per node at its planned path, frontmatter and body properties, link lists rebuilt from the graph, the generated views regenerated, and the sidecar written."
    reads = [ref.component("relate-codec-markdown").state("sidecar")]
    effects = ["io", "allocates"]
    post = [
        "Two parallel relationships of one source, type, target and properties refuse the checkpoint: a link list is a set.",
        "A patch writing an excluded path — by its spelling or its case-folded spelling — refuses the checkpoint.",
        "A vault's relate.yaml and committed ontology are guarded files: editing either while writes are pending refuses the open."
    ]
    errors = {
        FolderCodecUnsupported = "A graph the files cannot express refuses the checkpoint naming the cause."
    }
    preserves = [ref.invariant("vault-roundtrip-is-byte-identical"), ref.invariant("vault-refuses-what-it-cannot-express")]
}

ael.Invariant("vault-roundtrip-is-byte-identical") {
    category = "consistency"
    title = "A vault round-trips byte-identically"
    statement = "A vault's files read and checkpoint back to the same bytes for the same graph across engine versions, and the sidecar keeps its codec name and its learned / bodies / embeddings / exclude keys, adding new keys only in a form an older engine ignores."
    rationale = "A vault is a user's own git repository. A checkpoint that reorders frontmatter or renames a file turns every upgrade into a diff the user has to review and cannot safely discard."
    scope = [ref.component("relate-codec-markdown")]
}

ael.Invariant("vault-refuses-what-it-cannot-express") {
    category = "safety"
    title = "A vault refuses a graph it cannot express"
    statement = "A node with no label, a missing or colliding key value, a reserved file name, a duplicate parallel relationship or a write to an excluded path refuses the commit or the checkpoint with a typed refusal; none is silently dropped, merged or renamed."
    rationale = "The file is the record. Dropping a node or merging two links on the way out loses committed data with no error, and the user only discovers it when the next load returns a different graph."
    scope = [ref.component("relate-codec-markdown")]
}

impl.Bind(ref.component("relate-codec-markdown")) {
    owns = [impl.glob("relate/relate-codec-markdown/**")]
    code = [
        impl.symbol("MarkdownCodec::decode", purpose = "The load side of the vault format.")
        impl.symbol("MarkdownCodec::encode", purpose = "The checkpoint side of the vault format.")
        impl.symbol("MarkdownCodec::check", purpose = "The commit-time refusal markdown adds without giving the host a markdown branch.")
        impl.symbol("MarkdownCodec::implicit_keys", purpose = "The label-to-key pairs installed as uniqueness constraints.")
    ]
}

impl.Bind(ref.invariant("vault-roundtrip-is-byte-identical")) {
    verified_by = [
        impl.file("relate/relate/tests/integration/markdown_vault_e2e.rs")
        impl.file("relate/relate-storage/tests/markdown_public_vaults.rs")
        impl.file("relate/relate-storage/src/codec/markdown/tests/journal.rs")
    ]
}

impl.Bind(ref.invariant("vault-refuses-what-it-cannot-express")) {
    verified_by = [
        impl.symbol("a_collision_split_across_two_commits_is_refused", file = "relate/relate/tests/integration/folder_codec_gate.rs")
        impl.file("relate/relate/tests/integration/markdown_exclude_e2e.rs")
        impl.file("relate/relate/tests/integration/markdown_admission_e2e.rs")
        impl.file("relate/relate-storage/src/codec/markdown/tests/label_keys.rs")
    ]
}
