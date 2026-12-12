# Repo automation — the container lanes, the example checks and the channel smokes.
#
# Three families that all answer the same question from different angles: does
# the thing we publish actually work when a user gets it? The container lanes
# run a baseline inside the pinned images; the example checks compile and run
# what the docs promise; the smokes install from a package manager and run the
# installed binary.

import ael
import ael.impl
import ael.ref

ael.Invariant("every-published-example-is-compiled") {
    category = "consistency"
    title = "A documented example that cannot run is a broken doc"
    statement = "Every example a public surface's documentation shows is compiled and run by a check in `scripts/`: the C ABI samples through the FFI compile harness, the Go samples against the vendored header, the extension samples through the extension mount, and the doc examples through their own extractor. A check that finds nothing to compile fails rather than passing with an empty set."
    rationale = "Public-API examples are the only documentation a reader copies verbatim, and they rot silently — nothing consumes an example unless a check does. Compiling them is also what keeps the doc's claimed signature equal to the shipped one."
    scope = [ref.component("repo-scripts")]
}

ael.Operation(ref.component("repo-scripts"), "check-examples") {
    title = "Compile and run the published examples"
    statement = "Extracts and builds each surface's documented examples — the FFI samples against the C header, the Go samples against the vendored copy, the extension packages through the mount, the doc examples through their extractor — and runs the ones that produce output."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The example sources are present at the paths the surface's docs name; a missing example directory is a failure, not a skip."
    ]
    post = [
        "A sample that does not compile fails the check naming the sample, so a documented signature cannot drift from the shipped one unnoticed."
        "The Go samples link the vendored header, so the vendored copy's equality check and the sample's build fail together when the ABI moves."
    ]
    errors = {
        ExampleDoesNotCompile = "A documented sample failed to build; named with the compiler output."
        NoExamplesFound = "The extractor found nothing to build; treated as a failure, because an empty set is not a passing check."
    }
    preserves = [ref.invariant("every-published-example-is-compiled")]
}

ael.Operation(ref.component("repo-scripts"), "run-container-lane") {
    title = "Run a baseline container lane"
    statement = "Builds the lane's image from the one parameterised baseline Dockerfile in the pinned build image, runs the lane's binaries in the pinned run image under the standard 2 vCPU / 2 GB caps, and writes the reports and envelopes to the mounted `target/`."
    effects = { has = ["io", "blocking"], forbids = ["unsafe"] }
    pre = [
        "Both images resolve from the one pin file, by name, with their digests and dated tags."
        "Docker is available and the cargo cache id is set, so a lane's build is reproducible rather than incidental."
    ]
    post = [
        "Every lane path takes its image pair from `scripts/baseline-env.sh`; a lane that spells an image reference is the drift the file exists to prevent."
        "A host-native `cargo run` report is never compared: `BASELINE_ENV=host` is a debug escape and the aggregate target refuses it."
        "The report carries its environment class, so the comparator can refuse an incomparable pair instead of gating on it."
    ]
    errors = {
        PinUnreadable = "The pin file cannot be read or lacks a digest; the lane refuses rather than pulling a floating tag."
        HostEnvRefused = "The aggregate baseline target was asked for `host`; refused, because a host report must never be frozen."
    }
    preserves = [ref.invariant("an-envelope-is-frozen-from-one-class")]
}

ael.Operation(ref.component("repo-scripts"), "smoke-install-channel") {
    title = "Smoke an install channel"
    statement = "Installs one package manager's published package on its platform and asserts the installed binary runs — the shell installer, the PowerShell installer, the chocolatey package, the npm package — reporting the channel and the first failure."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The release that publishes this channel is staged, and the platform's package manager is available in the lane."
    ]
    post = [
        "The smoke proves the channel, not the build: it installs what a user would install and runs it, so a channel that publishes a broken or unsigned artifact fails here rather than in a bug report."
        "A missing package manager is a skip with that reason, never a pass."
    ]
    errors = {
        InstallFailed = "The package did not install; named with the package manager's output."
        BinaryDoesNotRun = "The installed binary failed to start or to answer a trivial statement."
        PackageManagerMissing = "The lane's package manager is absent; skipped with the reason, and the skip is visible in the report."
    }
    preserves = [ref.invariant("every-published-example-is-compiled")]
}

impl.Bind(ref.component("repo-scripts").operation("check-examples")) {
    code = [
        impl.file("scripts/ffi-compile-example.sh", purpose = "The C ABI samples compiled against the shipped header.")
        impl.file("scripts/ffi-lib.sh")
        impl.file("scripts/check-go-examples.sh")
        impl.file("scripts/check-go-standalone.sh", purpose = "The Go samples built against a released artifact, not the workspace.")
        impl.file("scripts/check-extension-examples.sh")
        impl.file("scripts/check-doc-examples.sh")
    ]
    verified_by = [impl.file(".github/scripts/tests/check-doc-examples.bats", purpose = "The doc-example extractor's own suite, including the empty-set case.")]
}

impl.Bind(ref.component("repo-scripts").operation("run-container-lane")) {
    code = [
        impl.file("scripts/baseline-container.sh", purpose = "The lane runner: build, run, mount, caps.")
        impl.file("scripts/baseline-docker-setup.sh")
        impl.file("scripts/baseline-env.sh", purpose = "The one home of the pinned image pair.")
        impl.file("scripts/memory-shape-docker.sh")
        impl.file("scripts/memory-controls-docker.sh")
        impl.file("scripts/free-disk.sh", purpose = "The runner's disk headroom, which the CI timing report also reads.")
    ]
    verified_by = [impl.file("scripts/tests/test_baseline_container.sh")]
}

impl.Bind(ref.component("repo-scripts").operation("smoke-install-channel")) {
    code = [
        impl.file("scripts/install_smoke.py", purpose = "One channel's install-and-run assertion.")
        impl.file("scripts/npm-smoke-test.sh")
        impl.file("distribution/install.sh", purpose = "The shell installer the smoke exercises — the same script a user pipes to a shell.")
    ]
    verified_by = [
        impl.file("scripts/tests/test_install_smoke.py")
        impl.file("scripts/tests/test_install_sh.sh")
        impl.file("scripts/tests/test_chocolatey_install.py")
    ]
}

impl.Bind(ref.invariant("every-published-example-is-compiled")) {
    verified_by = [
        impl.file(".github/scripts/tests/check-doc-examples.bats")
        impl.file("scripts/tests/test_install_smoke.py")
    ]
}
