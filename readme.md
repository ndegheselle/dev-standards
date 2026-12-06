# Dev standards
Language-agnostic development standards: how we write code, tests and documentation, whatever the stack.

Start with [code](writting/code.md), the other standards build on it.

- [structure.md](writting/structure.md) : Where each doc goes in a project: readme, `docs/` map, architecture, ADR
- [code.md](writting/code.md) : Code organization, writing code, scope of features
- [tests.md](writting/tests.md) : What to test, how to write a test, when to delete one, testing the UI
- [documentation.md](writting/documentation.md) : What to document, how to write a doc, where docs live, when to update them

## Using these standards in a project
Link this repository from the project's readme or `CLAUDE.md`. Don't copy the rules: one source of truth.

Reference the raw GitHub files, nothing to clone or update locally. In the project's `CLAUDE.md` :
```md
## Standards
Before writing code, tests or docs, fetch and follow the relevant standard:
- https://raw.githubusercontent.com/ndegheselle/dev-standards/main/writting/code.md
- https://raw.githubusercontent.com/ndegheselle/dev-standards/main/writting/structure.md
- https://raw.githubusercontent.com/ndegheselle/dev-standards/main/writting/tests.md
- https://raw.githubusercontent.com/ndegheselle/dev-standards/main/writting/documentation.md
```
These are plain links, not `@` imports: `@` only loads local files, so the agent fetches the URL when it needs it.

If you need the files loaded automatically and offline, use a submodule and `@` imports instead :
```bash
git submodule add https://github.com/ndegheselle/dev-standards.git standards
git submodule update --remote
```
```md
@standards/writting/code.md
@standards/writting/structure.md
@standards/writting/tests.md
@standards/writting/documentation.md
```
