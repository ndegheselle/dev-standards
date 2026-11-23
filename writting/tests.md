# Tests
Goal: catch what would hurt, at the lowest maintenance cost. Other [code](code.md) rules also apply for tests.

## What to test
- **Critical paths**: Business rules and anything hard to spot in production.
- **Skip the trivial**: getters, mappings, framework glue, plain UI layout.
- **Bug fixes**: add a test, reproduce the bug, then fix it.

## How to write a test
- **Test behavior, not implementation**
- **One behavior per test**: named after it (`rejects_order_when_stock_is_empty`).
- **Mock only the edges**: fake what's slow or external (network, payment).
- **Fast and deterministic**: no reliance on time, order, or shared state.
- **Tests as the spec**: lay out the expected behavior and rules in tests before using an AI.

## When to delete a test
- **It's unstable**: if it breaks often without catching real bugs, fix it or delete it.
- **It's unused**: it guards code or behavior that no longer matters.

## Testing the UI
- **Logic outside the UI**: tested with fast unit tests, with no rendering involved (see [Separate logic and UI](code.md#code)).
- **Component tests**: render the component, interact like a user would (click, type, select), and check what the user sees. Don't check internal state or implementation details.
- **Visual regression tests (optional)**: Review every diff before accepting it.