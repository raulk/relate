# testing/relate-test-support — the shared test-only helpers.
#
# This crate is the one place the testing group is allowed to touch the rest
# of the workspace from: it is `publish = false`, it ships in no artifact, and
# the boundary check permits it as a dev dependency of engine, surface and
# extension crates while refusing every other testing crate in that position.
#
# It is also where four policies that several suites would otherwise restate
# live once: the big-stack worker, the pinned fail-closed data-set fetch, the
# merged-test-binary declared-module guard, and the nearest-rank percentile.

import ael
import ael.impl
import ael.ref

ael.Component("relate-test-support") {
    parent = ref.component("testing")
    runtime = "test_only"
    title = "Shared test support"
    statement = "The workspace's test-only helper crate: the bounded big-stack leg runner and the platform samplers, the pinned fail-closed data-set fetch kit, the loopback Query API and Bolt fixtures, the recording write engine, the merged-test-binary guard, the sampled-stack model behind the profilers, and the small shared fixtures (values, temporal controls, graph signatures, seeded RNG, committed-store matrices)."
    rationale = "Every suite that needed one of these grew its own: three big-stack spawns, two percentile policies, two HTTP fixtures. One crate with feature-gated modules is what makes 'the test helper' a thing a suite links instead of a thing it copies — and putting it in the testing group is what keeps the engine from depending on it in a normal edge."
    preserves = [ref.invariant("test-support-is-the-only-test-tie"), ref.invariant("a-big-stack-leg-answers-or-fails")]
}

ael.Invariant("test-support-is-the-only-test-tie") {
    category = "consistency"
    title = "relate-test-support is the only testing crate a product crate may reach"
    statement = "An engine or surface crate's dev dependency may name `testing/relate-test-support` and no other testing crate, and a normal or build dependency may name no testing crate at all; the crate itself is `publish = false` and appears in no released artifact."
    rationale = "The exception exists because the alternative is three copies of the same harness in three crates; the moment a second testing crate is reachable the exception becomes a route, and a normal edge along it ships harness code in a product binary."
    scope = [ref.component("relate-test-support"), ref.component("xtask")]
}

ael.Invariant("a-big-stack-leg-answers-or-fails") {
    category = "liveness"
    title = "A budgeted leg answers within its budget or fails naming the budget"
    statement = "A leg run through the budgeted runner executes on its own worker with the engine's per-query stack size and must hand back a result within the budget; an overrunning leg panics on the caller's thread naming the leg and the budget rather than blocking the suite."
    rationale = "The depth and unbounded-walk suites recurse past the default test-thread stack in debug builds, and the failure mode of a non-terminating walk is a hung test process, not a failing one — the budget is what turns a hang into a finding."
    scope = [ref.component("relate-test-support")]
}

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-test-support"), "run-leg-big-stack") {
    title = "Run a leg on a big stack"
    statement = "Spawns one worker thread sized to the engine's per-query stack, runs the caller's body there under `catch_unwind`, and hands the result back to the calling thread under a wall-clock budget — the three outcomes being the leg's value, the leg's error and the leg's panic."
    effects = { forbids = ["io"] }
    pre = ["The body is `Send + 'static`: it owns everything it reads, and nothing it borrows outlives the worker."]
    post = [
        "A leg that answers within its budget returns its value on the calling thread."
        "A leg that errors, panics or overruns panics on the calling thread naming the leg, so a failing body fails the test instead of being swallowed by the join."
        "Nothing is written to disk: the runner's only effect is a thread and a channel."
    ]
    errors = {
        OverBudget = "The worker did not answer in time — the non-terminating walk a regression declines to. Never retried and never extended."
        LegPanicked = "The body panicked on the worker; the payload is carried across the join and re-raised on the caller's thread."
    }
    preserves = [ref.invariant("a-big-stack-leg-answers-or-fails")]
}

ael.Operation(ref.component("relate-test-support"), "ensure-pinned-dataset") {
    title = "Ensure a pinned data set"
    statement = "Takes an exclusive per-data-set lock, then either accepts the stamp (the target exists in its declared kind and `.<name>.ok` holds the data set's pinned sha256) or downloads the archive, verifies it against the pin, extracts it and rewrites the stamp."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The pin table parses: every line is `<sha256> <name>` with a 64-lowercase-hex sha256, so a truncated or non-hex pin is a malformed table at parse time."
        "The workload supplies its own cache root, archive name, pin table, extraction and offline refusal text — the only parts it knows."
    ]
    post = [
        "A returned target is one the pin certified: a mismatch removes the archive and fails, it never yields a usable target."
        "The fast path's evidence is exactly the stamp plus the target's presence; a target rewritten behind its stamp is not re-hashed, and a different pin or a missing target sends the call back through the lock."
    ]
    errors = {
        PinMismatch = "The downloaded archive's sha256 differs from the pinned one; the archive is discarded and the fetch fails naming the data set."
        MalformedPinTable = "A pin line is not `<64 hex> <name>`; refused at parse time rather than surfacing as a permanent download mismatch."
        Offline = "The archive is absent and the download cannot run; the refusal carries the command the caller's user runs to fetch it by hand."
    }
    preserves = [ref.invariant("a-guard-never-greens-on-unreadable-input")]
}

ael.Operation(ref.component("relate-test-support"), "assert-test-binary-declared") {
    title = "Assert every test file is declared"
    statement = "Reads the `mod` lines of a merged integration-test binary's `main.rs` and asserts that the set of `.rs` files directly under the binary's directory is a subset of them, so a test file dropped in without a `mod` line fails the suite instead of silently never compiling."
    effects = { has = ["io"] }
    pre = ["The crate's shareable test files live in `tests/<binary>/` and bootstrap from `tests/<binary>/main.rs` (`docs/testing/test-binaries.md`)."]
    post = [
        "The declared set is derived as tokens — each line shaped like `mod <name>;` — so the check depends on the declared set, not on the generator's line layout or line endings."
        "A file present on disk with no `mod` line panics naming that file; the panic is the point, because a test that never compiles never reports."
    ]
    errors = {
        UndeclaredFile = "A `.rs` file in the binary's directory has no `mod` line in `main.rs`; panics naming the file."
    }
    rationale = "The generator and this guard are the two halves of one contract: `scripts/merge-test-binaries.py` renders `main.rs`, and this guard proves the rendered list still matches the directory. Neither half is useful alone."
}

# ---------------------------------------------------------------------------
# Bindings
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-test-support")) {
    owns = [impl.glob("testing/relate-test-support/**")]
    code = [
        impl.symbol("BIG_STACK_BYTES", purpose = "The one big-stack size every depth suite and the TCK runner share, mirroring the engine's per-query worker stack (ADR-0259).")
        impl.symbol("budgeted_leg", purpose = "The bounded big-stack leg runner: the three named failures live here once.")
        impl.symbol("run_with_big_stack", purpose = "The unbudgeted big-stack entry point for suites that only need the stack.")
        impl.symbol("nearest_rank", purpose = "The one percentile-rank policy; the timing suites index through it so the rank rule cannot drift between them.")
        impl.symbol("ensure", purpose = "The pinned, fail-closed data-set ensure (ADR-0243).")
        impl.symbol("SAMPLING_SUPPORTED", purpose = "The platform RSS/CPU samplers the loadtest and latency gates report.")
        impl.symbol("Stacks", purpose = "The sampled-stack model behind the profilers' `--sample` (ADR-0244).")
        impl.symbol("LOOPBACK_HOST", purpose = "The in-process Query API fixture; std::net only, no HTTP stack.")
        impl.symbol("RecordingWriteEngine", purpose = "The write-engine spy that records commits, checkpoints, polls and reloads.")
        impl.symbol("AttachHook", purpose = "The A/B property-store attach seam (ADR-0665) — one signature for every harness that injects a store.")
    ]
}

impl.Bind(ref.component("relate-test-support").operation("run-leg-big-stack")) {
    code = [
        impl.symbol("budgeted_leg")
        impl.symbol("run_with_big_stack")
        impl.symbol("LEG_BUDGET", purpose = "The fixed per-leg path budget: headroom on a loaded runner, still seconds — never a hang.")
    ]
}

impl.Bind(ref.component("relate-test-support").operation("ensure-pinned-dataset")) {
    code = [
        impl.symbol("ensure")
        impl.symbol("fetch::pins::is_sha256_hex", purpose = "The pin spelling validated at parse time, so a malformed pin is a table error and not a permanent mismatch.")
    ]
}

impl.Bind(ref.component("relate-test-support").operation("assert-test-binary-declared")) {
    code = [impl.file("testing/relate-test-support/src/test_binaries.rs", purpose = "The declared-module guard's one implementation.")]
    verified_by = [impl.symbol("assert_every_file_is_declared", purpose = "The guard's own unit suite pins the undeclared-file panic.")]
}

impl.Bind(ref.invariant("test-support-is-the-only-test-tie")) {
    verified_by = [
        impl.symbol("engine_dev_dep_on_test_support_is_allowed", purpose = "The permitted tie.")
        impl.symbol("engine_dev_dep_on_other_testing_package_is_rejected", purpose = "R2's refusal of every other testing crate.")
        impl.symbol("engine_build_dep_on_testing_is_rejected", purpose = "A build edge is not a test tie.")
        impl.symbol("surface_normal_dep_on_testing_is_rejected", purpose = "R3's refusal on the product path.")
    ]
}

impl.Bind(ref.invariant("a-big-stack-leg-answers-or-fails")) {
    verified_by = [impl.symbol("run_with_big_stack_returns_the_body_result", purpose = "The worker isolates the body and hands its value back across the join.")]
}
