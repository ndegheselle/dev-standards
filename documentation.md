# Documentation
Goal: give readers the context the code can't, at the lowest maintenance cost. Other [coding](coding.md) rules also apply to docs.

*What to document* :
- **The why, not the what**: decisions, trade-offs, constraints. The code already says what it does.
- **Entry points**: how to run, build, test and deploy. A newcomer should start in minutes.
- **Non-obvious behavior**: business rules, edge cases, known pitfalls.

*How to write a doc* :
- **Answer first**: lead with the conclusion or the command, details after.
- **One topic per doc**: named after it (`deploying.md`, not `notes.md`).
- **Short sentences, plain words**: if a sentence needs rereading, split it.
- **Show, don't describe**: a working example beats a paragraph.

*Where docs live* :
- **Feature first**: organize docs by feature, not by type (see [Feature first](coding.md#code-organization)).
- **One source of truth**: link instead of duplicating.

*When to update or delete a doc* :
- **Code changes, doc changes**: update the doc in the same commit as the behavior it describes.
- **It's wrong or obsolete**: a doc that misleads is worse than no doc. Fix it or delete it.