# Dev standards
Language-agnostic development standards: how we write code, tests and documentation, whatever the stack.

Start with [coding](coding.md), the other standards build on it.

- [coding.md](coding.md) : Code organization, writing code, scope of features
- [tests.md](tests.md) : What to test, how to write a test, when to delete one, testing the UI
- [documentation.md](documentation.md) : What to document, how to write a doc, where docs live, when to update them
- [structure.md](structure.md) : Where each doc goes in a project: readme, `docs/` map, architecture, ADR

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
@standards/structure.md
@standards/coding.md
@standards/tests.md
@standards/documentation.md
```

## Contributing
- Keep every rule language-agnostic. Stack-specific rules belong in the project that uses them.
- Follow the [documentation](documentation.md) rules: short, answer first, one topic per file.
- Add any new file to the list above. A standard not linked here doesn't exist.
