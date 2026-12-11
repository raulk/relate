//! A closed `WHERE` conjunct that must fail fails the statement when its
//! filter starts (ADR-0895).
//!
//! The reference engine judges the closed conjuncts of a `WHERE`
//! predicate — no variable, no aggregate, nothing row-unstable — before it
//! reads a row, so `WHERE 1 <= 1999 / 0` raises even over an input that has
//! none. The executor asks the same question here with the evaluator that
//! judges the conjunct per row: the error class, text and status pair are
//! the ones the statement already raises with a row, and a conjunct that
//! evaluates to `false` or `null` changes nothing.
//!
//! The unit is the top-level conjunct ([`and_conjuncts`], the one split
//! policy, which keeps an `AND` with an absorbing `false` operand whole so
//! a dead operand never runs). `OR`, `CASE` and `coalesce` stay inside one
//! conjunct and evaluate with the engine's short-circuiting evaluator, so
//! only the taken branch is judged.
//!
//! When a clause's filter starts is decided once, by [`filter_starting`]: the
//! part-entry check and the `MATCH` arm both read it, so the two halves
//! cannot drift.

use relate_core::{Error, Result, Value};
use relate_ir::{is_agg_expr, Clause, Expr};

use crate::ctx::ExecCtx;
use crate::eval::eval_row_invariant;
use crate::exec::pushdown::and_conjuncts;

/// When a clause's `WHERE` filter starts.
#[derive(Clone, Copy, PartialEq, Eq)]
enum FilterStart {
    /// Whether or not an earlier clause produced a row: a plain `MATCH`, a
    /// `WITH … WHERE`, and an `OPTIONAL MATCH` that opens its part (which a
    /// subquery body enters once per outer row).
    AtPartEntry,
    /// When an outer row enters it: an `OPTIONAL MATCH` that follows other
    /// clauses.
    OnOuterRow,
}

/// The `WHERE` predicate `clause` (at index `i` of its part) owns when its
/// filter starts at `wanted`; `None` for a clause without one, or whose
/// filter starts at the other point. The one place the start is decided:
/// both callers ask it for their own half.
fn filter_starting(clause: &Clause, i: usize, wanted: FilterStart) -> Option<&Expr> {
    let (where_expr, start) = match clause {
        Clause::Match {
            optional,
            where_clause: Some(w),
            ..
        } => {
            let start = if *optional && i > 0 {
                FilterStart::OnOuterRow
            } else {
                FilterStart::AtPartEntry
            };
            (w, start)
        }
        Clause::With {
            where_clause: Some(w),
            ..
        } => (w, FilterStart::AtPartEntry),
        _ => return None,
    };
    (start == wanted).then_some(where_expr)
}

/// Judge the closed conjuncts of every filter in `clauses` that starts at
/// part entry, in clause order, and return the first error.
pub(in crate::exec) fn check_part_closed_conjuncts(
    ctx: ExecCtx<'_>,
    clauses: &[Clause],
) -> Result<()> {
    for (i, clause) in clauses.iter().enumerate() {
        if let Some(where_expr) = filter_starting(clause, i, FilterStart::AtPartEntry) {
            fail_on_closed_conjunct(ctx, where_expr)?;
        }
    }
    Ok(())
}

/// Judge the closed conjuncts of `clause` when an outer row enters it —
/// the filters [`check_part_closed_conjuncts`] leaves to the clause's own
/// arm. A clause whose filter starts at part entry judges nothing here.
pub(in crate::exec) fn check_entering_row_closed_conjuncts(
    ctx: ExecCtx<'_>,
    clause: &Clause,
    i: usize,
) -> Result<()> {
    filter_starting(clause, i, FilterStart::OnOuterRow).map_or(Ok(()), |where_expr| {
        fail_on_closed_conjunct(ctx, where_expr)
    })
}

/// The error of the first closed conjunct of `where_expr` that fails to
/// evaluate; `Ok` when none fails, none is closed, or a closed conjunct
/// evaluates to `false`. A constant `false` decides the conjunction before
/// its other sides are judged — whether it is written (`false AND x`) or
/// derived (`NOT true AND x`, `1 > 2 AND x`) — so an error a dead operand
/// would raise is never the statement's, as the reference engine answers
/// in either operand order. `null` decides nothing.
fn fail_on_closed_conjunct(ctx: ExecCtx<'_>, where_expr: &Expr) -> Result<()> {
    let mut conjuncts = Vec::new();
    and_conjuncts(where_expr, &mut conjuncts);
    let mut first_error = None;
    for conjunct in conjuncts {
        // A `WITH … WHERE` over an aggregation reads the group's
        // aggregate, which no evaluation outside the aggregation has.
        if is_agg_expr(conjunct) {
            continue;
        }
        match eval_row_invariant(conjunct, ctx.graph, ctx.params) {
            Ok(Some(Value::Bool(false))) => return Ok(()),
            // An argument of the wrong type stays lazy: it is not among
            // the data exceptions the reference raises at plan time
            // (ADR-0895), and a predicate over a zero-row match that
            // names one keeps its row answer.
            Err(error) if matches!(error.unlocated(), Error::InvalidArgumentType(_)) => {}
            Err(error) => {
                first_error.get_or_insert(error);
            }
            Ok(_) => {}
        }
    }
    first_error.map_or(Ok(()), Err)
}
