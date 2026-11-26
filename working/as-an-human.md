Objective : ensure quality and maintainability during software development using LLMs.

# Mindset
You are accountable for every line you commit, whoever wrote it.

Stay sharp, train the skills you need to judge LLMs outputs :
- For non-trivial logic sketch your own approach before prompting (logic, steps, edge cases).
- Compare your approach with the AI's. Investigate every difference.
- Once in a while do a task without AI. Keep fluency with the codebase and ensure you are ok with the state of the code.

You don't need to know every class and function, but you must be able to explain why each design and architectural choice was made. This allows you to:
- Make sound decisions for future features.
- Write minimal prompts with relevant context.
- Keep ownership of, and meaning in, what you build.

# Before prompting: set the boundaries
Enforce rules automatically so the AI works inside them:
- Architecture: architecture tests and linters block forbidden dependencies.
- Behavior: define expected behavior through tests, written or reviewed by you.

# While prompting
- Ask for small, scoped changes. If a diff is too big to review, it's too big.
- Commit often so you can roll back.

# When reviewing: try to break it
Don't trust the AI. Treat AI output as a guess, try to break it.

Leave typos and syntax to linters. Run the code, don't just read it. Then attack it:
- Inputs: null, empty, huge, malformed, unicode, boundary values
- Failures: timeouts, unavailable dependencies, partial failures
- Concurrency: race conditions, retries, idempotency
- Security: injection, auth bypass, secrets, unsafe defaults
- Dependencies: does the package exist, is it maintained, is it needed?
- Tests: were existing tests modified or weakened? Do new tests assert something meaningful, and do they fail without the fix?

# How to do it

## Defining behavior before code (TDD)
- Design the contract first (signature, endpoint, types), then write tests against it.
- Tests fail until the AI implements the contract. The AI must not modify these tests.
- Prefer tests at a public boundary (API, handler) to constrain behavior without freezing internals.

## Existing codebase without tests
- Before changing code, add characterization tests that capture current behavior.
- Test what you touch: every change adds tests for the modified area.
- Isolate new logic in new testable units (sprout/wrap) rather than editing deep in legacy code.
- Baseline existing lint/architecture violations; block only new ones and reduce the baseline over time.