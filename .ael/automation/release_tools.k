# Repo automation — the release cut and the channels.
#
# A release is one asset manifest and five channels rendered from it. The
# scripts here exist because every channel is a different artifact format
# (formula, bucket manifest, winget's three-file set, RPM repo, apt repo) and
# each one must carry the same bytes, so the manifest is the only input.

import ael
import ael.impl
import ael.ref

ael.Invariant("every-channel-renders-from-the-asset-manifest") {
    category = "consistency"
    title = "A channel is rendered from the release asset manifest, never re-hashed"
    statement = "The release emits one asset manifest — every attached asset's name, sha256 and size — and every channel's generated artifact (the Homebrew formula's URLs and checksums, the Scoop manifest, the winget three-file set, the RPM and apt repository metadata) reads its digests from that manifest rather than computing or restating them; the release fails when a staged asset would ship without a manifest entry."
    rationale = "A checksum restated in a second generator is a checksum that goes stale the day the asset is rebuilt, and the artifact it breaks is the one a user's package manager refuses to install. One manifest plus a completeness gate makes the digest a single fact, and makes 'an asset nobody listed' a release failure instead of an uninstallable package."
    scope = [ref.component("repo-scripts")]
}

ael.Operation(ref.component("repo-scripts"), "release-cut") {
    title = "Cut a release"
    statement = "Advances the version across every manifest the workspace carries (Cargo, npm, csproj, pom, the platform packages), collects the fragment pool into the changelog and rotates the released section, and produces the release commit and tag."
    effects = { has = ["io", "blocking"] }
    pre = [
        "The fragment pool passed the pool check: a release never collects a fragment it could not parse."
        "The current version tokens are readable in every manifest the workspace owns; an unknown token is a refusal, not a skip."
    ]
    post = [
        "Every manifest the workspace owns is advanced to the same version, and the sweep is idempotent — a re-run on the same target version changes nothing."
        "The changelog's `[Unreleased]` entries land in the new version's section and the released sections below are untouched by the rotation."
        "The version-token rule is one module: the cut and the per-channel generators cannot disagree about what a version looks like."
    ]
    errors = {
        UnknownVersionToken = "A manifest carries a version spelling no rule matches; the cut stops rather than leaving one channel behind."
        PoolInvalid = "The fragment pool failed its check; the cut refuses before touching the changelog."
    }
    preserves = [ref.invariant("every-channel-renders-from-the-asset-manifest")]
}

ael.Operation(ref.component("repo-scripts"), "emit-asset-manifest") {
    title = "Emit the release asset manifest"
    statement = "Walks the staged release assets, records each one's name, sha256 and size into the manifest document, and fails the release when a staged asset has no entry — or an entry names no staged asset."
    effects = { has = ["io"] }
    pre = ["Every asset is staged and its checksum file is present."]
    post = [
        "The manifest is the only place an asset's digest is decided for a release."
        "The gate is two-directional: an unlisted asset and an entry with no asset both fail, so a rename cannot leave a dangling digest."
    ]
    errors = {
        UnlistedAsset = "A staged asset has no manifest entry; the release fails naming it."
        DanglingEntry = "An entry names an asset that was not staged."
    }
    preserves = [ref.invariant("every-channel-renders-from-the-asset-manifest")]
}

ael.Operation(ref.component("repo-scripts"), "render-release-channel") {
    title = "Render a release channel"
    statement = "Renders one distribution channel's artifact from the asset manifest and the release version: the Homebrew formula with per-platform URLs and checksums, the Scoop bucket manifest, the winget three-file manifest set, the signed RPM/DNF repository tree, or the apt repository tree with its metadata."
    effects = { has = ["io"] }
    pre = [
        "The asset manifest is present and complete for this release.",
        "The release tag resolves to a version under the one tag-to-version policy."
    ]
    post = [
        "Every digest in the rendered artifact came from the manifest; the channel computes none of its own."
        "A render that cannot find an asset for a platform fails naming the platform, rather than emitting an artifact with no source."
    ]
    errors = {
        MissingAsset = "The manifest has no asset for a platform the channel publishes; refused."
        BadAssetDigest = "A manifest entry's digest is not a sha256 spelling; refused."
    }
    preserves = [ref.invariant("every-channel-renders-from-the-asset-manifest")]
}

ael.Operation(ref.component("repo-scripts"), "validate-release-notes") {
    title = "Validate the release notes"
    statement = "Guards the output boundary of the release-notes pipeline: the agent's publishable artifacts — `notes.md` and `slack-payload.json` — are checked for a code block, an execution line, an encoded payload, a bare destination and a connect scheme before they can reach the release body or the channel."
    effects = { has = ["io"], forbids = ["unsafe"] }
    pre = ["The two artifacts parse: the markdown reads as text, the payload as JSON."]
    post = [
        "The allowed URL list is the only set of destinations a note may link; anything else is refused, not sanitized into something different."
        "A refusal names the construct and its line, because untrusted pull-request prose is the input and the reviewer has to see what it said."
    ]
    errors = {
        DisallowedConstruct = "A fenced block, an execution line, an encoded material blob, a bare destination or a scheme outside the allowed set."
        UnparseablePayload = "The JSON payload does not parse; refused rather than posted."
    }
}

impl.Bind(ref.component("repo-scripts").operation("release-cut")) {
    code = [
        impl.file("scripts/release-bump.sh", purpose = "The cut: version sweep, changelog collection, rotation.")
        impl.file("scripts/release-next-version.sh")
        impl.file("scripts/version_tokens.py", purpose = "The one version-token rule.")
        impl.file("scripts/changelog_rotate.py", purpose = "The rotation policy.")
        impl.file("scripts/lib/version_element.py", purpose = "The one accessor machine behind the XML version sweep.")
        impl.file("scripts/lib/csproj.py")
        impl.file("scripts/lib/pom.py")
        impl.file("scripts/lib/npm_json.py")
    ]
    verified_by = [
        impl.file("scripts/tests/test_release_bump.sh")
        impl.file("scripts/tests/test_release_advance.sh")
        impl.file("scripts/tests/test_version_tokens.py")
        impl.file("scripts/tests/test_changelog_rotate.py")
        impl.file("scripts/tests/test_version_element.py")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("emit-asset-manifest")) {
    code = [
        impl.file("scripts/release_asset_manifest.py")
        impl.file("scripts/lib/release_assets.py", purpose = "The one read of a manifest entry's digest for one asset.")
    ]
    verified_by = [impl.file("scripts/tests/test_release_asset_manifest.py")]
}

impl.Bind(ref.component("repo-scripts").operation("render-release-channel")) {
    code = [
        impl.file("scripts/homebrew_formula.py")
        impl.file("scripts/scoop_manifest.py")
        impl.file("scripts/winget_manifests.py")
        impl.file("scripts/build_rpm_repo.py")
        impl.file("scripts/build-apt-repo.sh")
        impl.file("scripts/lib/release_version.py", purpose = "The one tag-to-version policy every channel consults.")
        impl.file("scripts/lib/atomic_write.py", purpose = "The one atomic sidecar write; a half-written metadata file is a broken channel.")
    ]
    verified_by = [
        impl.file("scripts/tests/test_homebrew_formula.py")
        impl.file("scripts/tests/test_scoop_manifest.py")
        impl.file("scripts/tests/test_winget_manifests.py")
        impl.file("scripts/tests/test_build_rpm_repo.py")
        impl.file("scripts/tests/test_build_apt_repo.sh")
    ]
}

impl.Bind(ref.component("repo-scripts").operation("validate-release-notes")) {
    code = [
        impl.file("scripts/release_notes_validate.py")
        impl.symbol("ALLOWED_URLS", purpose = "The only destinations a note may link.")
        impl.symbol("ENCODED_MATERIAL", purpose = "The encoded-payload detector.")
        impl.symbol("EXEC_LINE", purpose = "The execution-line detector.")
    ]
    verified_by = [impl.file("scripts/tests/test_release_notes_validate.py")]
}

impl.Bind(ref.invariant("every-channel-renders-from-the-asset-manifest")) {
    verified_by = [
        impl.file("scripts/tests/test_release_asset_manifest.py")
        impl.file("scripts/tests/test_homebrew_formula.py")
        impl.file("scripts/tests/test_scoop_manifest.py")
        impl.file("scripts/tests/test_winget_manifests.py")
    ]
}
