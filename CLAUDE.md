# CLAUDE.md
This repository holds language-agnostic development standards. It contains no code: only Markdown rules.

## Index
Read the file that matches the task before acting:

- [coding.md](coding.md): writing or reviewing code, organizing a codebase, deciding whether a feature is worth adding.
- [tests.md](tests.md): writing, reviewing or deleting tests, including UI tests.
- [documentation.md](documentation.md): writing, updating or deleting docs.
- [structure.md](structure.md): deciding where a doc lives in a project (readme, `docs/`, ADR).

## Editing these standards
- **Keep the format**: a `# Title`, a `Goal:` line, then *italic* sub-sections with bullets as `**Rule name**: explanation`.
- **Language-agnostic only**: no framework, tool or language-specific rule.
- **One source of truth**: a rule lives in one file. Link to it from others (`[coding](coding.md)`) instead of copying it.
- **Short over complete**: one line per rule. If a rule needs a paragraph, it's probably two rules.
- **Keep the index in sync**: a new or renamed file must be added to [README.md](README.md) and to the index above.
