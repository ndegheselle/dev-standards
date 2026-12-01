# Documentation structure
Goal: every doc has one obvious place, so readers find it and writers know where to put it.

> Stay simple, efficient and concise.

```
readme.md            → what the project is, how to start, links to everything below
docs/
    adr/             → architecture decisions
    analyses/        → Pending analysis
    vendors/         → Vendors documentation
    architecture.md  → how components interact
    business.md      → business rules, no technical terms
    deploying.md     → how to deploy / publish
    resources.md     → where to find external resources (servers, shared folders, tools, contacts)
    setup.md         → how to setup the project (tool to install, resources to create, ...)
    user.md          → how to use the app, for end users
```

## Rules
- **Organized by reader**: each folder targets one audience. Inside a folder, organize by feature.
- **Start with a file, split when it grows**: `business.md` becomes `business/` once it covers several features.
- **One source of truth**: link instead of duplicating.
- **Readme is the index**: a doc not linked from the readme doesn't exist.

# Documentation content
Goal: give readers the context the code can't, at the lowest maintenance cost. Other [coding](coding.md) rules also apply to docs.

## What to document
- **The why, not the what**: decisions, trade-offs, constraints. The code already says what it does.
- **Entry points**: how to run, build, test and deploy. A newcomer should start in minutes.
- **Non-obvious behavior**: business rules, edge cases, known pitfalls.
- **Only what's needed**: don't create empty docs. A small app may only have a readme and `deploying.md`.
- **No secrets**: link to where credentials are stored or requested. Add example of the expected values (like `.env.example`).

## How to write a doc
- **Answer first**: lead with the conclusion or the command, details after.
- **One topic per doc**: named after it (`deploying.md`, not `notes.md`).
- **Short sentences, plain words**: if a sentence needs rereading, split it.
- **Show, don't describe**: a working example beats a paragraph.

### Architecture
- **One diagram per question**: flowchart for "what talks to what", sequence diagram for "what happens when X".
- **Component level only**: no classes or functions, they change too often.

### ADR
- **Write one when a decision is hard to reverse**, or likely to be questioned later.
- **Format**: `NNNN-short-title.md` with *Context*, *Decision*, *Consequences*.
- **Never edit an accepted ADR**: write a new one that supersedes it.

## When to update or delete a doc
- **Code changes, doc changes**: update the doc in the same commit as the behavior it describes.
- **It's wrong or obsolete**: a doc that misleads is worse than no doc. Fix it or delete it.