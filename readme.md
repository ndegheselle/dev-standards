# Dev standards
Language-agnostic development standards: how we write code, tests and documentation, whatever the stack.

Start with [code](writting/code.md), the other standards build on it.

- [structure.md](writting/structure.md) : Where each doc goes in a project: readme, `docs/` map, architecture, ADR
- [code.md](writting/code.md) : Code organization, writing code, scope of features
- [tests.md](writting/tests.md) : What to test, how to write a test, when to delete one, testing the UI
- [documentation.md](writting/documentation.md) : What to document, how to write a doc, where docs live, when to update them

## Using these standards in a project
Link this repository from the project's readme or `CLAUDE.md`. Don't copy the rules: one source of truth.

As a submodule :
```bash
git submodule add https://github.com/ndegheselle/dev-standards.git standards
git clone --recurse-submodules
git submodule update --remote
git submodule update --init
```

Then in the project's `CLAUDE.MD` :
```md
## Standards
Follow these standards then you write code, documentation or more generally do changes in this repo :
@standards/working/as-a-dev.md
@standards/writting/code.md
@standards/writting/database.md
@standards/writting/documentation.md
@standards/writting/tests.md
```