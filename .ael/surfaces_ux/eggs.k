# relate-eggs — the hidden REPL easter eggs.
#
# R0/R1. No state, no durability, no protocol: a table of dot-command names,
# a gate, and one module per egg. It is in the spec for one reason — the gate
# and the "engine only, never the CLI" rule are both invariants a plausible
# edit would violate, and a hidden command that leaks into agent mode or into
# a piped run is a bug nobody would look for.

import ael
import ael.impl
import ael.ref

ael.Component("relate-eggs") {
    parent = ref.component("surfaces")
    runtime = "in_process_rust_crate"
    title = "Hidden REPL commands"
    statement = "The easter-egg dot commands the interactive shell can dispatch (`.cowsay`, `.fortune`, `.lolwut`, `.matrix`, `.explain-art`, `.graph` and the games), their one registry table, the terminal-capability probe they degrade through, and the gate that decides whether any of them exists for a run."
    rationale = "An egg is a toy with the same privileges as the session — it draws a graph, reads a statement, writes to the terminal — so it lives beside the REPL's contract rather than inside the CLI. Keeping it in its own crate is what makes 'the CLI links it behind one feature and it links nothing but the engine' a fact of the crate graph instead of a convention."
    uses = [
        ael.Use(ref.component("database")) { purpose = "The open session an egg reads from, so a drawing describes the graph the user is looking at." }
    ]
    forbids = [
        ael.Forbid(ref.component("relate-cli")) { reason = "This crate depends on the engine only; an egg that reached the CLI would need the CLI's flag state, its exit classes and its terminal probing, and could then run outside a REPL by accident.", per = [ref.constraint("dependency-groups")] }
    ]
    preserves = [ref.invariant("eggs-need-an-open-human-repl")]
}

# ---------------------------------------------------------------------------
# Invariants.
# ---------------------------------------------------------------------------

ael.Invariant("eggs-need-an-open-human-repl") {
    category = "safety"
    description = "The gate is deliberately closed rather than refused: `try_dispatch` returns `None`, so the caller's ordinary unknown-command error stands and a hidden name is indistinguishable from a missing one wherever it is unavailable. That is a behaviour a test asserts, not an implementation detail — an egg that answered 'not available here' would advertise itself to an agent that never asked."
    title = "An egg runs only in an interactive, non-agent shell on a terminal"
    statement = "An egg's name is an ordinary unknown command unless the session is the human REPL — never agent mode — and stdout is a terminal; with the gate open the egg still degrades through the terminal-capability probe (plain output without colour, or a typed refusal where it cannot draw at all), and no egg's name appears in any help listing."
    rationale = "An agent's run is one-shot and its stdout is a pipe: drawing a banner there costs tokens and makes a machine stream unparseable, and a game would block a run that has no terminal to press a key on. The gate is what makes all of that impossible rather than merely discouraged."
    scope = [ref.component("relate-eggs")]
}

# ---------------------------------------------------------------------------
# Bindings.
# ---------------------------------------------------------------------------

impl.Bind(ref.component("relate-eggs")) {
    owns = [impl.glob("surfaces/relate-eggs/**")]
    code = [
        impl.symbol("EGGS", purpose = "The one registry table: a new egg is one row and one module.")
        impl.symbol("gate_open", purpose = "The gate every egg surface shares: the human REPL, on a terminal.")
        impl.symbol("try_dispatch", purpose = "The session hook: `None` means 'not an egg', so a hidden name stays unknown wherever it is unavailable.")
        impl.symbol("Caps", purpose = "The terminal-capability probe an egg degrades through.")
    ]
}

impl.Bind(ref.invariant("eggs-need-an-open-human-repl")) {
    verified_by = [
        impl.symbol("test_egg_names_are_unknown_commands_off_a_terminal")
        impl.symbol("test_text_egg_names_are_unknown_commands_off_a_terminal")
        impl.symbol("test_eggs_are_not_listed_in_help")
        impl.symbol("test_one_shot_runs_print_no_banner_art_even_when_forced")
        impl.symbol("registry_names_are_unique_dot_commands")
    ]
}
