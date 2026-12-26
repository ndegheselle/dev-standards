# Coding guidelines
Goal: minimize the mental overhead needed to read, change and trust the code.

> When a rule hurts readability in a specific case, readability wins. Explain the exception in a comment.

## Code structure
- **Feature first**: group code by feature, not by technical layer. A feature's UI, logic and data access live together.
- **Shallow call paths**: from a feature's entry point, the actual implementation should be 2-3 hops away maximum. No pass-through layers that add nothing.
- **Locality**: code that changes together lives together.

## Code
- **Separate logic and UI**: the UI should only display state and forward user actions to functions.
- **Flat control flow**: prefer early returns over nested `if` / loops, prevent `if() {if() {foreach() {}}}`.
- **No deep nested calls**: name intermediate result when it has a meaningful name or when nesting goes past one level, prevent `a(b(c(x)))`.
- **Self-explanatory names**: if a name needs a comment, rename it.
- **Explicit over implicit**: no hidden side effects, no clever tricks.
- **Comments explain why**, not what.
- **Reuse before writing**: search for an existing function or component first.
- **Deduplicate knowledge, not lookalikes**: a business rule lives in one place. Code that only looks alike but changes for different reasons stays separate.
- **Extract on the third use**: two copies are fine, unless they must always change together.

## Scope
- **Every feature has a cost**: code to maintain, test and understand. Before adding or changing one, check that it serves the project's goals.
- **Removing is progress**: delete unused code and features.
- **Challenge decisions**: question whether a new functionality is relevant to the project.

## Error handling
- **Validation**: checks external input on entry, then trust it.
- **Assertions**: things that can only be false if the code has a bug and must stop.
- **Exceptions**: for the unexpected, never for normal control flow. Bugs, broken invariants (database down, disk full).
- **Result pattern**: for expected failures (not found, payment declined), return a result holding either the value or the error.
- **Add context, keep the cause**: when rethrowing, add the current context and keep the original error attached.