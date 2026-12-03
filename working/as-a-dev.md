Goal:
1. Easily remove a version or feature.
2. Ensure code traceability from deployed to version control.
3. Damage control (easily restore an old version).

> For any developper, be it human or LLMs

# Commit and branches
- Each feature is a separate commit.
- Create one branch per batch of features, named clearly (e.g. `feature/user-export`, `fix/login-error`).
- Keep your branch up to date with the deploy branch before opening a pull request.
- Delete the branch once it is merged.

# Deploying
Release (once per version):
1. Bump version and commit
2. Build and test
3. Publish artifact to the repository
4. Tag v{version} and push

Deploy (version X to an environment):
1. Check config keys against .env.example
2. Migrate the database (see [database.md](../writting/database.md))
3. Install on each server, then verify health

> Promote  = deploy X to the next environment
> Rollback = deploy the previous version