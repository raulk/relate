# relate-feedback — the telemetry and feedback transport.
#
# R1, with the two privacy guarantees a change here can break. The crate owns
# no state of the process: it takes the config directory and an environment
# lookup as arguments, which is what lets the precedence matrix be tested
# without touching a real environment and lets the CLI keep its one
# config-directory rule.

import ael
import ael.impl
import ael.ref

ael.Component("relate-feedback") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Telemetry and feedback transport"
    statement = "The Mixpanel `/track` client (one endpoint allow-list, a short deadline, no retries, no redirects, `ip=0`), the layered opt-out and its deciding layer, the staged-write kit, the config-directory state files, and the person-consented feedback domain (report model, redaction policy, consent record, submit pipeline)."
    rationale = "Two very different payloads share one transport: an anonymous usage event and a report a person consented to send. Keeping the endpoint policy, the staging discipline and the state files in one crate is what makes 'there is exactly one place a byte leaves this process' checkable — and it is why the crate knows nothing about the CLI's process, only about the directory and the environment it is given."
    forbids = [
        ael.Forbid(ref.component("relate-cli")) { reason = "The crate takes the config directory and the environment lookup as arguments; reaching for the CLI instead would put the CLI's config-directory rule inside it and make the same transport unreachable from the feedback surface that also needs it.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [
        ref.invariant("telemetry-carries-no-user-data")
        ref.invariant("telemetry-opt-out-is-final")
    ]
}

# ---------------------------------------------------------------------------
# State it owns.
# ---------------------------------------------------------------------------

ael.State(ref.component("relate-feedback"), "config-state-files") {
    form = "store"
    persistence = "disk"
    access = "owner_only"
    concurrency = "single_owner"
    consistency = "Every write is an atomic replace from a private, non-predictable staging file; an unreadable or corrupt file reads as the safe value, so a damaged file can never re-enable telemetry or re-grant consent."
    title = "Config-directory state files"
    statement = "The install id, the one-time first-run-notice flag, the delivery backoff stamp, the persistent `telemetry` key, and the feedback consent record — each an atomically replaced file under a lock."
    rationale = "These files are the only durable memory of a consent decision. A partially written record would read as 'no decision' at best and as consent at worst, so the write is staged and replaced, and the read treats unreadable as the safe answer rather than as absence of an answer."
    preserves = [ref.invariant("telemetry-opt-out-is-final")]
}

# ---------------------------------------------------------------------------
# Operations.
# ---------------------------------------------------------------------------

ael.Operation(ref.component("relate-feedback"), "resolve-opt-out") {
    title = "Resolve the opt-out ladder"
    statement = "Answers whether telemetry is on and which layer decided it: `DO_NOT_TRACK=1|true`, then `RELATE_TELEMETRY` (0/false/off, 1/true/on), then the `telemetry` key in the config file, then enabled by default; an unrecognized environment value falls through to the next layer."
    reads = [ref.component("relate-feedback").state("config-state-files")]
    effects = { forbids = ["io"] }
    post = [
        "The verdict and the deciding layer are one answer, so the status line and the decision to send cannot disagree."
        "An unreadable config file reads as disabled, not as the default."
    ]
    preserves = [ref.invariant("telemetry-opt-out-is-final")]
}

ael.Operation(ref.component("relate-feedback"), "send-track") {
    title = "Send a track event"
    statement = "POSTs one event to the tracking endpoint: the endpoint is resolved against an allow-list (any `https` host, plaintext only for loopback), the request carries a short deadline, follows no redirect, and pins `ip=0` so the tracked address is not the user's."
    effects = ["io", "blocking"]
    pre = ["The resolved opt-out state is enabled; a disabled run does not reach this operation."]
    post = [
        "A non-2xx or empty reply is a classified failure the caller records as a delivery outcome; it is never retried inside the request."
    ]
    preserves = [ref.invariant("telemetry-carries-no-user-data")]
}

ael.Operation(ref.component("relate-feedback"), "submit-feedback") {
    title = "Submit a feedback report"
    statement = "Validates a person-consented report against the redaction policy, refuses it before any send if a detector matches a secret, an identifier or pasted data, then sends it and writes a local receipt of the outcome."
    reads = [ref.component("relate-feedback").state("config-state-files")]
    effects = ["io"]
    pre = ["A current consent record authorizes the destination the report is going to."]
    post = [
        "A report is only ever sent with a live authorization for that destination; an expired or mismatched one is no authorization."
        "A redaction match refuses the report locally, so the user's text is not the thing that decides what leaves the machine."
    ]
    errors = {
        Violation = "The detector that matched; the refusal names what was found, never the matched text."
    }
    preserves = [ref.invariant("telemetry-carries-no-user-data")]
}

ael.Operation(ref.component("relate-feedback"), "write-state") {
    title = "Write a state file"
    statement = "Writes one config-directory file: a private staging name that is not predictable from the process id, an exclusive private create, then an atomic replace of the target."
    writes = [ref.component("relate-feedback").state("config-state-files")]
    effects = ["io"]
    post = [
        "A concurrent reader sees the previous contents or the new ones, never a partial file, and no staging file is left behind on success."
    ]
    preserves = [ref.invariant("telemetry-opt-out-is-final")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("telemetry-carries-no-user-data") {
    category = "security"
    title = "A telemetry payload carries no user data"
    statement = "A usage event is a closed key set per event name — no field exists for a statement, a database path, a parameter value, a hostname or a user name — and the only identifier is a random install id; a feedback report's free text passes a redaction policy that refuses secrets, identifiers and pasted data before anything is sent."
    rationale = "A database tool sees its user's schema, their data and their file layout, and the payload leaves without being asked about again. Making the fields a compile error is the only version of this rule that survives a later feature: a policy can be forgotten at a call site, a missing struct field cannot."
    scope = [ref.component("relate-feedback"), ref.component("relate-cli")]
}

ael.Invariant("telemetry-opt-out-is-final") {
    category = "security"
    title = "Any opt-out layer wins"
    statement = "`DO_NOT_TRACK=1|true` disables, then `RELATE_TELEMETRY=0|false|off`, then `telemetry: false` in the config file; the first decisive layer wins and names itself, an unrecognized value falls through, a corrupt config file reads as disabled, and a disabled run neither sends, nor drains a queued spool, nor writes a state file of its own."
    rationale = "A user who sets `DO_NOT_TRACK` has made a decision the tool has already been told about. Falling back to 'enabled' because one layer was unreadable turns a damaged file into a privacy regression, and draining a backlog while disabled would send exactly what the run was asked not to send."
    scope = [ref.component("relate-feedback")]
}

# ---------------------------------------------------------------------------
# Configuration.
# ---------------------------------------------------------------------------

ael.Config(ref.component("relate-feedback"), "telemetry") {
    set_at = "dynamic"
    values = ["enabled", "disabled"]
    default = "enabled"
    title = "Persistent telemetry consent"
    statement = "The `telemetry` key in the config file: the third layer of the opt-out ladder, set by `relate telemetry on|off`, which writes the file and clears or keeps the queued spool accordingly."
    rationale = "This is the layer a person sets once and expects to hold. It is `dynamic` because each run resolves it fresh from the file, so a change takes effect without reinstalling — and it is reported with the layer that decided it, so `telemetry status` can explain a surprise."
}

# ---------------------------------------------------------------------------
# Decisions.
# ---------------------------------------------------------------------------

ael.Decision("feedback-takes-its-environment-as-arguments") {
    title = "The transport takes its environment as arguments"
    statement = "The crate reads no environment variable and computes no directory of its own: the config directory and an environment lookup function are passed in, and the CLI keeps the one rule that decides where that directory is."
    rationale = "The precedence matrix is the whole privacy contract, and a matrix that reads the real process environment can only be tested by mutating global state — which makes the tests order-dependent and the matrix untestable in parallel. Injection is also what keeps a second caller from inventing a second config directory."
    governs = [
        ref.component("relate-feedback")
        ref.component("relate-feedback").operation("resolve-opt-out")
    ]
    motivated_by = [ref.invariant("telemetry-opt-out-is-final")]
    rejected_alternatives = {
        "read-the-process-environment" = "A resolver that calls `std::env::var` cannot be exercised for a layer without mutating the process, so the precedence tests become serial and the matrix is only ever half covered."
        "compute-the-config-directory-here" = "Two copies of the config-directory rule mean the state written by one tool version is invisible to the other, and an opt-out silently stops being found."
        "one-file-for-all-state" = "A single state document makes every write touch the consent record, so a crash while stamping a delivery backoff can lose the record that disabled telemetry."
    }
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-feedback")) {
    owns = [impl.glob("surfaces/relate-feedback/**")]
    code = [
        impl.symbol("resolve", file = "surfaces/relate-feedback/src/opt_out.rs", purpose = "The layered ladder and the layer that decided, in one answer.")
        impl.symbol("EffectiveState", purpose = "The three decidable states plus the default, each carrying the layer that produced it.")
        impl.symbol("Client::post", purpose = "The one `/track` POST: endpoint allow-list, short deadline, no redirect, `ip=0`.")
        impl.symbol("write_atomic", file = "surfaces/relate-feedback/src/atomic_file.rs", purpose = "The staged-write kit every state file shares: private exclusive create, then atomic replace.")
        impl.symbol("State::update_locked", purpose = "The locked read-modify-write that keeps one state file consistent across concurrent runs.")
        impl.symbol("keep_or_drop", purpose = "The redaction policy's verdict on one piece of a report's text.")
        impl.symbol("FeedbackConsent::authorization", purpose = "The consent record and its expiry, which decide whether a report may leave.")
    ]
}

impl.Bind(ref.component("relate-feedback").operation("resolve-opt-out")) {
    code = [impl.symbol("resolve", file = "surfaces/relate-feedback/src/opt_out.rs")]
}

impl.Bind(ref.component("relate-feedback").operation("send-track")) {
    code = [
        impl.symbol("Client::post")
        impl.symbol("with_ip_pinned_off")
        impl.symbol("endpoint_allowed", file = "surfaces/relate-feedback/src/client.rs")
    ]
}

impl.Bind(ref.component("relate-feedback").operation("write-state")) {
    code = [impl.symbol("write_atomic", file = "surfaces/relate-feedback/src/atomic_file.rs")]
}

impl.Bind(ref.invariant("telemetry-carries-no-user-data")) {
    verified_by = [
        impl.symbol("test_query_event_property_keys_match_taxonomy")
        impl.symbol("test_startup_event_property_keys_match_taxonomy")
        impl.symbol("test_command_event_reaches_mock_with_documented_keys")
        impl.symbol("the_post_url_always_pins_ip_off")
        impl.symbol("secrets_are_rejected")
        impl.symbol("a_redaction_hit_is_rejected_before_any_send")
    ]
}

impl.Bind(ref.invariant("telemetry-opt-out-is-final")) {
    verified_by = [
        impl.symbol("do_not_track_beats_relate_telemetry_on")
        impl.symbol("do_not_track_beats_config_true")
        impl.symbol("do_not_track_other_values_fall_through")
        impl.symbol("a_corrupt_config_cannot_re_enable_telemetry")
        impl.symbol("test_no_requests_when_an_env_opt_out_layer_is_set")
        impl.symbol("test_an_opted_out_run_neither_drains_nor_clears_the_spool")
        impl.symbol("test_telemetry_off_clears_a_seeded_spool_and_records_nothing_of_its_own")
    ]
}
