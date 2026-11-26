# Documentation structure
Goal: every doc has one obvious place, so readers find it and writers know where to put it.

> Stay simple, efficient and concise.

## The map
```
readme.md            → what the project is, how to start, links to everything below
docs/
    resources.md     → where to find external resources (servers, shared folders, tools, contacts)
    architecture.md  → how components interact
    deploying.md     → how to deploy / publish
    adr/             → architecture decisions
    analyses/        → Pending analysis
    business/        → business rules, no technical terms
    user/            → how to use the app, for end users
    vendors/         → Vendors documentation
```

## Rules
- **Organized by reader**: each folder targets one audience. Inside a folder, organize by feature.
- **Readme is the index**: a doc not linked from the readme doesn't exist.
- **Only what's needed**: don't create empty docs. A small app may only have a readme and `deploying.md`.
- **Start with a file, split when it grows**: `business.md` becomes `business/` once it covers several features.
- **No secrets**: link to where credentials are stored or requested, never the values.

## Architecture
- **One diagram per question**: flowchart for "what talks to what", sequence diagram for "what happens when X".
- **Component level only**: no classes or functions, they change too often.

## ADR
- **Write one when a decision is hard to reverse**, or likely to be questioned later.
- **Format**: `NNNN-short-title.md` with *Context*, *Decision*, *Consequences*.
- **Never edit an accepted ADR**: write a new one that supersedes it.