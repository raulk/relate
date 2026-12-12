# The client group's shared rules, and the three bindings AEL indexes no
# source file for.
#
# R1 for the shared rules — they are what a wrong edit to any client breaks.
# R0 for Java, Swift and .NET: AEL parses Rust, C, Go, Python and
# TypeScript, so a `.java`, a `.swift` or a `.cs` file is not a source file
# here. Those three are still real bindings with real platform rules, so
# each is declared with a whole-file anchor on the file that states its
# contract, and none claims an `owns` glob — an `owns` glob that matches no
# indexed source file is a broken anchor, not a quieter kind of ownership.

import ael
import ael.impl
import ael.ref

# ---------------------------------------------------------------------------
# Shared invariants.
# ---------------------------------------------------------------------------

ael.Invariant("client-reaches-only-the-c-abi") {
    category = "consistency"
    title = "A client speaks the C ABI and nothing else"
    statement = "Every language client — JavaScript, Java, Go, Swift and .NET — reaches the engine through the typed C ABI's exported symbols only: no client links an engine crate, loads a Rust library's private symbol, or speaks a surrogate protocol of its own, and a feature a client needs lands as ABI work first."
    rationale = "A second boundary is a second set of semantics for a value's kind, an error's class and a handle's lifetime. The ABI is where all three are decided once; a client that worked around it would disagree with every other client on exactly the cases the ABI exists to make unambiguous."
    scope = [
        ref.component("client-go")
        ref.component("client-javascript")
        ref.component("client-java")
        ref.component("client-swift")
        ref.component("client-dotnet")
    ]
}

ael.Invariant("handle-call-outlives-its-guard") {
    category = "safety"
    title = "A call holds its handle's guard for the whole call"
    statement = "A native handle is only ever touched while the call holds its lifecycle guard, and closing takes the guard exclusively: a handle is never freed under a call in flight, every method after close refuses without touching the pointer, and close is idempotent."
    rationale = "The ABI hands out raw pointers. Without the guard the two available failure modes are both memory corruption — a use-after-free when close races a call, and a double free when close runs twice. The guard turns both into a typed `ClosedError`, which is a bug a user reports instead of a crash they cannot explain."
    scope = [ref.component("client-go"), ref.component("client-javascript")]
}

ael.Invariant("closed-vocabulary-is-refused-not-passed-through") {
    category = "safety"
    title = "A closed vocabulary is refused, not carried through"
    statement = "The values the ABI defines as a closed set — a query type, a namespace, an error stage, a notification severity and category — decode through one refusal policy: a value outside the set is the client's typed contract violation naming the value, never a free string a caller then branches on."
    rationale = "A vocabulary exists so a caller can switch exhaustively. Passing an unknown value through as a string means the caller's switch silently falls to its default — a query type nobody classifies, a stage nobody retries on — and the engine's new classification is invisible to every client until each one is edited."
    scope = [ref.component("client-go"), ref.component("client-javascript")]
}

ael.Invariant("error-classification-comes-from-the-abi") {
    category = "consistency"
    title = "A failure carries the ABI's own classification"
    statement = "Every failure the engine or the boundary reported arrives with the ABI's classification — the Neo4j status code, GQLSTATUS, stage, retryable flag and binding kind — carried on a typed error object; a caller branches on those fields and never on the message text, and a call that never reached the engine is a separate client-side refusal with no classification."
    rationale = "A driver's retry decision is the retryable flag and nothing else. Matching on message text makes a reworded engine error a behaviour change in five clients; a thread-local error slot (the retired shape) makes an async caller read another thread's failure and report a reason the call never had."
    scope = [ref.component("client-go"), ref.component("client-javascript")]
}

ael.Invariant("untrusted-wire-text-is-escaped-before-it-is-echoed") {
    category = "security"
    title = "Wire text echoed into a message is escaped and bounded"
    statement = "Any value read off the native wire that is echoed into a refusal — a closed-vocabulary string, an unknown kind, a whole error payload — is escaped for non-printable and invalid UTF-8 bytes, has its own quote and backslash escaped where it is quoted, and is bounded to a fixed length before it is interpolated."
    rationale = "The native library is inside the process but its output is still untrusted text: an unescaped value lets a hostile or merely buggy `librelate_ffi` inject log lines, terminal control sequences or a forged refusal into a user's log (CWE-117). A bound is the other half — an echoed payload with no limit is an unbounded allocation charged to the error path."
    scope = [ref.component("client-go"), ref.component("client-javascript")]
    bounds = [ael.Bound { measure = ref.measure("wire-echo-bound"), op = "<=", limit = 256 }]
}

# ---------------------------------------------------------------------------
# Bindings AEL indexes no source file for.
# ---------------------------------------------------------------------------

ael.Component("client-java") {
    parent = ref.component("clients")
    runtime = "in_process_ffi"
    external = False
    title = "Java client"
    statement = "The `ai.relatedb` Java binding: JNI-free access to `librelate_ffi` through a native-library loader with per-platform resolution, the typed value walker, the params builder, the plan and notification decoders, and a `ResultReader` over the ABI's tabular handles — built by Maven with a separate Android artifact."
    rationale = "Java reaches the ABI through FFI rather than JNI, so the binding's own job is the part the ABI does not do: find and load the right native library for the platform, then turn the walker's typed handles into Java values without a serialization step in between."
    description = "AEL indexes Rust, C, Go, Python and TypeScript; this binding's sources are `.java`, so it owns no indexed file and claims no `owns` glob. The component is declared because its platform rules — the loader's per-platform resolution, the closed plan-node and vocabulary sets, the shared wire-echo bounds — are what a change to the C ABI has to keep true, and a reader asking `ael contract` on the ABI needs to see who consumes it."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
    preserves = [ref.invariant("client-reaches-only-the-c-abi"), ref.invariant("closed-vocabulary-is-refused-not-passed-through")]
}

ael.Component("client-swift") {
    parent = ref.component("clients")
    runtime = "in_process_ffi"
    title = "Swift client"
    statement = "The `Relate` Swift package: a `CypherValue` model with typed accessors, encoder, decoder and walker, a `Database` with async, bundle-bytes and live-query forms, connection pooling, provisioning and observation — linked against a prebuilt XCFramework."
    rationale = "Swift links a prebuilt XCFramework rather than building the native library, so a new `relate_*` symbol needs that framework rebuilt before the client can wrap it. That is a release-ordering rule, not a code rule, which is exactly the kind of fact the spec has to hold."
    description = "AEL indexes Rust, C, Go, Python and TypeScript; this binding's sources are `.swift`, so it owns no indexed file and claims no `owns` glob. The Swift package manifest is the repository-root `Package.swift` shared with the release tooling, which is why it is anchored as a whole file rather than owned."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
    preserves = [ref.invariant("client-reaches-only-the-c-abi")]
}

ael.Component("client-dotnet") {
    parent = ref.component("clients")
    runtime = "in_process_ffi"
    title = ".NET client"
    statement = "The `Relate.Net` NuGet package: `RelateDatabase`, `RelateConnection`, `RelateTransaction` and a typed result and value model over the C ABI's handles, with `SafeHandle` ownership, a source-generated interop layer and xUnit and F# test projects."
    rationale = "Two of this binding's rules are the kind a rewrite silently loses. `[LibraryImport]` marshals a `ReadOnlySpan<byte>` as a bare pointer and drops a paired length parameter, so a `(ptr, len)` pair must be declared `byte*` plus `nuint` with manual pinning; and ECMA-335 attribute blobs serialize string arguments as UTF-8, so a lone surrogate in an `[InlineData]` row becomes U+FFFD and two rows silently dedupe."
    description = "AEL indexes Rust, C, Go, Python and TypeScript; this binding's sources are `.cs` and `.fs`, so it owns no indexed file and claims no `owns` glob. It is declared because those two marshalling rules are unenforceable anywhere but here, and because every `relate_*` symbol the interop layer declares is a C ABI consumer."
    consumes = [ref.interface("c-abi")]
    satisfies = [ref.requirement("clients-wrap-c-abi")]
    preserves = [ref.invariant("client-reaches-only-the-c-abi")]
}

# ---------------------------------------------------------------------------
# Measurements the bounds above refer to.
# ---------------------------------------------------------------------------

ael.Measure("wire-echo-bound") {
    scope = [ref.component("client-go"), ref.component("client-javascript")]
    unit = "bytes"
    title = "Wire echo bound"
    statement = "The most bytes of an untrusted wire value a client interpolates into one refusal message, before a truncation marker."
    rationale = "An escaped echo is bounded in bytes rather than characters so the message stays bounded however many bytes the value's UTF-8 encoding took."
}

# ---------------------------------------------------------------------------
# Assumptions and decisions.
# ---------------------------------------------------------------------------

ael.Assumption("native-geometry-matches-the-declared-abi") {
    title = "The loaded native library is the ABI this client was written against"
    statement = "Each client declares the C ABI's symbols, struct layouts and enum values itself and trusts that the `librelate_ffi` it loads at run time exports the same ones — the version symbol it checks at load is the only guard."
    if_broken = "Every client's declarations become a wrong guess about the library's memory layout, so a call returns a value of the wrong kind or corrupts the caller's stack, with no diagnostic between the caller and the crash."
}

ael.Decision("clients-wrap-the-c-abi-only") {
    title = "One boundary: the typed C ABI"
    statement = "JavaScript, Java, Go, Swift and .NET reach the engine through the typed C ABI and nothing else; a new client language waits until the ABI for the feature it needs is documented, and no client carries a surrogate protocol, a JSON value path of its own, or a private symbol import."
    rationale = "A value's kind, an error's class and a handle's lifetime are decided once in the ABI. Every earlier client had built a repair for the JSON boundary's gaps — a column stamp, a tag-key guess, a thread-local error — and because each repair lived in its own client they disagreed with each other and with the engine."
    governs = [
        ref.component("client-go")
        ref.component("client-javascript")
        ref.component("client-java")
        ref.component("client-swift")
        ref.component("client-dotnet")
        ref.interface("c-abi")
    ]
    motivated_by = [ref.requirement("clients-wrap-c-abi"), ref.invariant("abi-type-fidelity")]
    rejected_alternatives = {
        "each-client-its-own-json-value-path" = "Five clients re-typing a value from a first-row column stamp means five chances to mis-hydrate a user map carrying an entity-like key, and no place to fix it once."
        "client-loads-engine-crates-directly" = "A client that linked an engine crate would pin its own engine version, so two clients in one process could carry two engines and two ideas of what a committed graph is."
        "private-symbol-import-beside-the-abi" = "Reaching a symbol the ABI does not export gives a client a behaviour no spec covers and no test can gate; the ABI is the whole surface or it is not a boundary."
        "one-client-per-feature-release" = "A client released on its own schedule drifts from the ABI it wraps; the version gate at load is cheap and the drift it prevents is silent."
    }
}

impl.Bind(ref.component("client-java")) {
    code = [
        impl.file("clients/java/src/main/java/ai/relatedb/Database.java", purpose = "The binding's handle surface: open, connect and close over the ABI's handles.")
        impl.file("clients/java/src/main/java/ai/relatedb/NativeLoader.java", purpose = "The per-platform native-library resolution every call depends on.")
        impl.file("clients/java/src/main/java/ai/relatedb/ValueWalker.java", purpose = "The typed value walker's kind dispatch.")
    ]
}

impl.Bind(ref.component("client-swift")) {
    code = [
        impl.file("clients/swift/Sources/Relate/CABI.swift", purpose = "The C ABI declarations the package links against the prebuilt XCFramework.")
        impl.file("clients/swift/Sources/Relate/Database.swift", purpose = "The handle surface: open, async, bundle-bytes and close.")
        impl.file("clients/swift/Sources/Relate/CypherValue.swift", purpose = "The typed value model the walker decodes into.")
    ]
}

impl.Bind(ref.component("client-dotnet")) {
    code = [
        impl.file("clients/dotnet/src/Relate.Net/Interop/NativeMethods.cs", purpose = "The source-generated interop declarations: the (ptr, len) pairs and every `relate_*` symbol the binding consumes.")
        impl.file("clients/dotnet/src/Relate.Net/Interop/SafeHandles.cs", purpose = "Handle ownership: the SafeHandle set that makes close deterministic.")
        impl.file("clients/dotnet/src/Relate.Net/RelateDatabase.cs", purpose = "The handle surface: open, connect and clone.")
    ]
}

impl.Bind(ref.invariant("client-reaches-only-the-c-abi")) {
    verified_by = [impl.file("clients/go/header_test.go", purpose = "The Go module's declarations are checked against the ABI's own header, so a symbol the ABI does not export cannot silently enter the client.")]
}

impl.Bind(ref.invariant("handle-call-outlives-its-guard")) {
    verified_by = [
        impl.symbol("TestCloseIsIdempotent")
        impl.symbol("TestCloseRacesInFlightCalls")
        impl.file("clients/javascript/close_test.js", purpose = "The JavaScript sibling suite: close is idempotent, every method after it refuses with ClosedError, and a file store is reopenable once every handle is closed.")
    ]
}

impl.Bind(ref.invariant("closed-vocabulary-is-refused-not-passed-through")) {
    verified_by = [
        impl.symbol("TestQueryTypeVocabularyIsClosed")
        impl.symbol("TestNamespaceVocabularyIsClosed")
        impl.symbol("TestNotificationsDecodeContract")
        impl.file("clients/javascript/metadata.js", purpose = "The JavaScript side's one decodeClosed policy and its two frozen vocabularies; test.js pins both tables.")
    ]
}

impl.Bind(ref.invariant("error-classification-comes-from-the-abi")) {
    verified_by = [
        impl.symbol("TestErrorShapeIsTotal")
        impl.symbol("TestCommitFailureCarriesConflictClassification")
        impl.file("clients/javascript/classify_test.js", purpose = "The JavaScript sibling: the classification fields a failed call carries, sync and async.")
    ]
}

impl.Bind(ref.invariant("untrusted-wire-text-is-escaped-before-it-is-echoed")) {
    verified_by = [impl.symbol("requireErrorMentions")]
}

impl.Bind(ref.measure("wire-echo-bound")) {
    verified_by = [impl.symbol("requireErrorMentions")]
}
