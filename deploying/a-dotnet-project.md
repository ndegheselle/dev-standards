Goals : same as [a dev](../working/as-a-dev.md) but also damage control (easily restore an old version).

Script: [Deployeur.ps1](Deployeur.ps1). Settings format: [deploy.schema.json](deploy.schema.json).

```powershell
.\Deployeur.ps1                                   # menus for everything
.\Deployeur.ps1 doctor                            # check before the first deploy
.\Deployeur.ps1 deploy -Environment rec
.\Deployeur.ps1 deploy Company.Api.deploy,Company.Worker.deploy -Environment rec   # several files
.\Deployeur.ps1 restore -Environment prod -Backup latest
.\Deployeur.ps1 -h                                # every option
```

# Common rules
**Deploy file:** `{id}.deploy` (JSON), where `{id}` is the deployment identifier used in tags.
**Tag format:** `{id}/{environment}/v{version}`
`App.config` and `appsettings.json` hold dev values and are never deployed as-is.

## Types
- **`nuget`** (package)
    - Target: nuget feed
    - No config files
- **`application`** (app, tool or dlls)
    - Target: network share; or, with `servers`, a folder on each server through WinRM, like a `service` with nothing to stop or start (tools run on several servers, by scheduled tasks for example)
    - Config files: `App.test.config`, `App.rec.config`, `App.prod.config`, copied over `App.config`
    - Self-contained (optional): `"selfContained": true` ships the .NET runtime with the app, so the machines running it need no .NET install. `runtime` picks the target (default `win-x64`). SDK-style projects only.
- **`service`** (remote Windows service)
    - Target: servers, through WinRM
    - Config files: `appsettings.test.json`, `appsettings.rec.json`, `appsettings.prod.json`, copied over `appsettings.json`
- **`iis`** (remote IIS site)
    - Target: servers, through WinRM
    - Config files: same as `service`

## Commands
A missing argument (command, `.deploy` file, environment, server, backup) is asked through a menu. Without a console (CI), it is refused instead. `Change` is never asked: it defaults to `minor`.

- **`deploy`**: the [pipeline](#2-unified-pipeline).
- **`migrate`**: applies the pending [database migrations](#database-migrations) only.
- **`doctor`**: checks everything a deploy needs and shows what it would do. Changes nothing. All environments by default.
    - Local: `.deploy` file, project and version, build tool, git (version file clean, tags free), config files, target folders, migration scripts.
    - Servers (`service` / `iis` / `application` with `servers`): WinRM, session with the account, deploy and logs folders, service or site and pool pointing to the deploy folder, health URL, processes running from the folder (`application`), backups, 7-Zip, free space, running version.
    - Databases: connection, pending migrations, applied scripts missing from the folder.
- **`restore`** (environments with servers only: `service`, `iis`, `application` with `servers`): puts a backup of `bak\` back. Same steps as a remote [deliver](#deliver-step-4b), with the backup as package: the current files are backed up first, so a restore can itself be undone. The database is **not** rolled back (forward-only migrations).

## Command parameters
- **`DeployFile`** (multiple values allowed)
    - Run one after the other, each with its own version, commit and tags.
    - A failure is reported and the next file still runs. A summary ends the run, which fails if any file failed.
    - Passwords and the PROD confirmation are asked once for the whole run. Cancelling stops every file.
- **`Environment`** (multiple values allowed, one for `restore`)
    - Values: `test`, `rec`, `prod`
    - Each value must be defined in the `environments` section of the `.deploy` file, otherwise the run is refused.
- **`Change`** (`deploy`, `doctor`; default `minor`)
    - Values: `major`, `minor`, `patch`, `overwrite`
    - `major`, `minor`, `patch`: bumps the corresponding part of the version, with rollover. See the version formats below.
    - `overwrite`: redeploys the current version: no bump, no commit, no tag
- **`NoTag`** (`deploy`; default `false`)
    - Does not create or push tags
- **`Backup`** (`restore`): a backup file name, or `latest` for each server
- **`Server`**: restricts to some servers of the environment
- **`Yes`**: skips the prod confirmation

## Version format (set in the `.deploy` file)
The format is a property of the project, set by `dayVersionFormat` (default `false`):
- `false`: `{major}.{minor}.{patch}` (example: `1.4.2`)
- `true`: `{major}.{yy}.{MMdd}.{minor}` (example: `1.26.1119.0`)

# 2. Unified pipeline
1. **Bump** the version in the csproj, using the format given by `dayVersionFormat`
    - Skipped if `Change` is `overwrite`
2. **Build**
    - `nuget`: pack
    - `application`: build, or publish `--self-contained -r {runtime}` when `selfContained`
    - `service` / `iis`: publish
3. **Stage**, once per environment. Skipped for `nuget`, and when the project has at most one config file.
    1. Copy the build output to a temp folder.
    2. Remove the other environments' config files.
    3. Copy the environment config over the active file.
    4. Check that the built version matches the csproj.
4. Once per environment, stop at the first failure:
    1. **Migrate** the database, when the environment has one. See [Database migrations](#database-migrations).
    2. **Deliver**. See [Deliver](#deliver-step-4b).
5. **Commit and push** the bump (skipped if `Change` is `overwrite`)
    - Only if at least one environment was delivered
6. **Tag** (skipped if `Change` is `overwrite`, or `NoTag`)
    - Create one tag per **successfully deployed** environment

## Deliver (step 4.b)
- Local (`nuget`, `application` without `servers`):
    1. Resolve `deployPath`, replacing `{version}`.
    2. Refuse if the version already exists, unless `Change` is `overwrite`.
    3. Copy or push.
- Remote (`service`, `iis`, `application` with `servers`), per server, in order:
    1. Open a WinRM session as `user`.
    2. **Stop**
        - `service`: stop the service (90 s max). If a process still runs from this folder 15 s later, restart the service and refuse (`KillBlocking` kills it instead).
        - `iis`: stop the site, then the pool (90 s max).
        - `application`: nothing to stop. If a process runs from this folder 15 s later, refuse (`KillBlocking` kills it instead). The folder is created on the first deploy.
    3. **Back up** the whole folder into `bak\backup_{date}_v{running version}` (7z, or .NET zip if 7-Zip is missing). Keep the last 10 backups.
    4. **Remove** the old files, excluding `bak\`.
    5. **Send**: compress the staged package, transfer it, uncompress it on the server.
    6. **Start and verify**
        - `application`: nothing to start.
        - `service`: start, wait for Running, wait 10 s, check it is still Running. On failure, show the Application event log errors, the `logsPath` folder and the backup path.
        - `iis`: start the pool, then the site. Poll `healthUrl` (10 tries) until `etat = ok`. On failure, show the `logsPath` folder and the backup path.

## Database migrations
Follows the [database standard](../writting/database.md). SQL Server only.

- An environment with a `database` (`server`, `name`, optional `user`) is migrated by `deploy` (before delivering) and `migrate`.
- Scripts: `migrationsPath` (default `db/migrations`, relative to the `.deploy` file), named `yyyymmdd_hhmm_name.sql`, applied in name order.
- Journal: `dbo.MigrationJournal` (`ScriptName`, `AppliedAt`), created on the first run. Only scripts missing from it run.
- Each script is split on `GO` lines and runs in **one transaction** with its journal row: a failure rolls the script back and stops.
    - Statements that can't run in a transaction (`ALTER DATABASE`, full-text...) go in a script of their own, run by hand.
- Connection: from the machine running the script.
    - With `user` (a SQL login): its password is asked once at run time, never stored.
    - Without `user`: the current Windows identity (integrated security).
- Migrations run before the new version is delivered: write them so that the **previous version still works** with the new schema. This is also what makes a `restore` safe.

# 3. JSON schema
See [deploy.schema.json](deploy.schema.json). Reference it from the `.deploy` file (`"$schema"`) for editor completion.

# 4. Examples

## NuGet package (`Company.Core.deploy`)

```json
{
  "deployVersion": 1,
  "type": "nuget",
  "targetPath": "src/Company.Core/Company.Core.csproj",
  "environments": {
    "test": { "deployPath": "\\\\nas\\nuget\\test" },
    "prod": { "deployPath": "\\\\nas\\nuget\\prod" }
  }
}
```

Version example: `1.4.2`. Tag: `Company.Core/prod/v1.4.2`

## Local application (`Company.Desktop.deploy`)

```json
{
  "deployVersion": 1,
  "type": "application",
  "targetPath": "src/Company.Desktop/Company.Desktop.csproj",
  "dayVersionFormat": true,
  "environments": {
    "test": { "deployPath": "\\\\fileserver\\apps\\Desktop\\test\\{version}" },
    "rec":  { "deployPath": "\\\\fileserver\\apps\\Desktop\\rec\\{version}" },
    "prod": {
      "deployPath": "\\\\fileserver\\apps\\Desktop\\prod\\{version}",
      "database": { "server": "sql-prod-01", "name": "Desktop" }
    }
  }
}
```

Version example: `1.26.1119.0`. Tag: `Company.Desktop/prod/v1.26.1119.0`

## Application on several servers (`Company.Tools.deploy`)

```json
{
  "deployVersion": 1,
  "type": "application",
  "targetPath": "src/Company.Tools/Company.Tools.csproj",
  "selfContained": true,
  "environments": {
    "rec": {
      "servers": ["srv-rec-01"],
      "deployPath": "D:\\Tools\\Company.Tools",
      "user": "DOMAIN\\svc-deploy-rec"
    },
    "prod": {
      "servers": ["srv-prod-01", "srv-prod-02"],
      "deployPath": "D:\\Tools\\Company.Tools",
      "logsPath": "D:\\Logs\\Company.Tools",
      "user": "DOMAIN\\svc-deploy-prod"
    }
  }
}
```

Published self-contained for `win-x64` (the servers need no .NET install), then delivered to `D:\Tools\Company.Tools` on `srv-prod-01`, then `srv-prod-02`, with a backup in `bak\` on each. Refused while the tool runs from that folder (a scheduled task, for example): wait for it, or use `KillBlocking`.

## Windows service (`Company.Worker.deploy`)

```json
{
  "deployVersion": 1,
  "type": "service",
  "targetPath": "src/Company.Worker/Company.Worker.csproj",
  "environments": {
    "test": {
      "servers": ["srv-test-01"],
      "deployPath": "D:\\Services\\Worker",
      "logsPath": "D:\\Logs\\Worker",
      "serviceName": "CompanyWorker",
      "user": "DOMAIN\\svc-deploy-test"
    },
    "prod": {
      "servers": ["srv-prod-01", "srv-prod-02"],
      "deployPath": "D:\\Services\\Worker",
      "logsPath": "D:\\Logs\\Worker",
      "serviceName": "CompanyWorker",
      "user": "DOMAIN\\svc-deploy-prod",
      "database": { "server": "sql-prod-01", "name": "Worker", "user": "deploy_worker" }
    }
  }
}
```

Version example (`dayVersionFormat` omitted, so `false`): `2.0.3`. Tag: `Company.Worker/prod/v2.0.3`

## IIS site (`Company.Api.deploy`)

```json
{
  "deployVersion": 1,
  "type": "iis",
  "targetPath": "src/Company.Api/Company.Api.csproj",
  "environments": {
    "rec": {
      "servers": ["srv-rec-01"],
      "deployPath": "D:\\Web\\Api",
      "logsPath": "D:\\Logs\\Api",
      "siteName": "Company.Api",
      "appPoolName": "Company.Api",
      "healthUrl": "https://api-rec.company.local/health",
      "user": "DOMAIN\\svc-deploy-rec"
    },
    "prod": {
      "servers": ["srv-prod-01", "srv-prod-02"],
      "deployPath": "D:\\Web\\Api",
      "logsPath": "D:\\Logs\\Api",
      "siteName": "Company.Api",
      "appPoolName": "Company.Api",
      "healthUrl": "https://api.company.local/health",
      "user": "DOMAIN\\svc-deploy-prod"
    }
  }
}
```

Version example: `3.1.0`. Tag: `Company.Api/prod/v3.1.0`
