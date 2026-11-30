Goal:
1. Easily remove a version or feature.
2. Ensure code traceability from deployed to version control.

> For any developper, be it human or LLMs

To do so:
- Each feature is a separate commit.
- Create one branch per batch of features, named clearly (e.g. `feature/user-export`, `fix/login-error`).
- Keep your branch up to date with the deploy branch before opening a pull request.
- Create a tag then deploying a version to track wich code is deployed (with a format `{project}/{environment}/v{version}`)
- A pull request is made to a dedicated deploy branch (main, production, ...) which allows, in the long run:
    - Automated tests.
    - Automated deployment.
    - Automated database migrations.
- Delete the branch once it is merged.