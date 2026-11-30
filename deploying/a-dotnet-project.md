Goals : same as [a dev](../working/as-a-dev.md) but also damage control (easily restore an old version).

# Common rules
**Deploy file:** `{id}.deploy` (JSON), where `{id}` is the deployment identifier used in tags.
**Tag format:** `{id}/{environment}/v{version}`
`App.config` and `appsettings.json` hold dev values and are never deployed as-is.

## Types
- **`nuget`** (package)
    - Target: nuget feed
    - No config files
- **`application`** (local app or dlls)
    - Target: network share
    - Config files: `App.test.config`, `App.rec.config`, `App.prod.config`, copied over `App.config`
- **`service`** (remote Windows service)
    - Target: servers, through WinRM
    - Config files: `appsettings.test.json`, `appsettings.rec.json`, `appsettings.prod.json`, copied over `appsettings.json`
- **`iis`** (remote IIS site)
    - Target: servers, through WinRM
    - Config files: same as `service`

## Command parameters (same for all types)
- **`Environment`** (multiple values allowed)
    - Values: `test`, `rec`, `prod`
    - Each value must be defined in the `environments` section of the `.deploy` file, otherwise the run is refused.
- **`Change`** (optional, default `minor`)
    - Values: `major`, `minor`, `patch`
    - Bumps the corresponding part of the version, with rollover. See the version formats below.
- **`Overwrite`** (optional, default `false`)
    - Redeploys the current version: no bump, no commit, no tag
- **`NoTag`** (optional, default `false`)
    - Does not create or push tags

## Version format (set in the `.deploy` file)
The format is a property of the project, set by `dayVersionFormat` (default `false`):
- `false`: `{major}.{minor}.{patch}` (example: `1.4.2`)
- `true`: `{major}.{yy}.{MMdd}.{minor}` (example: `1.26.1119.0`)

# 2. Unified pipeline
1. **Bump** the version in the csproj, using the format given by `dayVersionFormat`
    - Skipped if `Overwrite`
2. **Build**
    - `nuget`: pack
    - `application`: build
    - `service` / `iis`: publish
3. **Stage**, once per environment. Skipped for `nuget`, and when the project has at most one config file.
    1. Copy the build output to a temp folder.
    2. Remove the other environments' config files.
    3. Copy the environment config over the active file.
    4. Check that the built version matches the csproj.
4. **Deliver**, once per environment
    1. **Migrate** the database (TODO define how to do that)
    2. See [Deliver](#deliver-step-4)
5. **Commit and push** the bump (skipped if `Overwrite`)
    - Only if at least one environment was delivered
6. **Tag** (skipped if `Overwrite` or `NoTag`)
    - Create one tag per **successfully deployed** environment

## Deliver (step 4)
- Local (`nuget`, `application`):
    1. Resolve `deployPath`, replacing the `{version}` placeholder if present.
    2. Refuse if the version already exists, unless `Overwrite`.
    3. Copy or push.
- Remote (`service` / `iis`), per server, in order:
    1. Open a WinRM session as `user`.
    2. **Stop**
        - `service`: stop the service (90 s max). If a blocking process still runs from this folder, restart the service and refuse.
        - `iis`: stop the site, then the pool (90 s max).
    3. **Back up** the whole folder into `bak\` (7z, or .NET zip if 7-Zip is missing). Keep the last `backupsToKeep` backups.
    4. **Remove** the old files, excluding `bak\`.
    5. **Send**: compress the staged package, transfer it, uncompress it on the server.
    6. **Start and verify**
        - `service`: start, wait for Running, wait 10 s, check it is still Running. On failure, show the Application event log errors, the `logsPath` folder and the backup path.
        - `iis`: start the pool, then the site. Poll `healthUrl` (10 tries) until `etat = ok`. On failure, show the `logsPath` folder and the backup path.

# 3. Unified JSON schema
```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "deploy.schema.json",
  "title": "Deploy settings",
  "type": "object",
  "properties": {
    "$schema": {
      "description": "Optional reference to this schema, for editor support.",
      "type": "string"
    },
    "deployVersion": {
      "description": "Version of the deploy file format.",
      "type": "integer",
      "default": 1
    },
    "type": {
      "description": "'nuget' is a package; 'application' is a local app; 'service' and 'iis' are remote applications.",
      "enum": ["nuget", "application", "service", "iis"]
    },
    "targetPath": {
      "description": "Relative path to the target project (.csproj).",
      "type": "string",
      "minLength": 1
    },
    "dayVersionFormat": {
      "description": "false: {major}.{minor}.{patch}. true: {major}.{yy}.{MMdd}.{minor}.",
      "type": "boolean",
      "default": false
    },
    "environments": {
      "description": "Delivery settings per environment.",
      "type": "object",
      "propertyNames": { "enum": ["test", "rec", "prod"] },
      "minProperties": 1
    }
  },
  "required": ["type", "targetPath", "environments"],
  "additionalProperties": false,
  "allOf": [
    {
      "if": {
        "properties": { "type": { "enum": ["nuget", "application"] } },
        "required": ["type"]
      },
      "then": { "properties": { "environments": { "additionalProperties": { "$ref": "#/$defs/localEnvironment" } } } }
    },
    {
      "if": {
        "properties": { "type": { "const": "service" } },
        "required": ["type"]
      },
      "then": { "properties": { "environments": { "additionalProperties": { "$ref": "#/$defs/serviceEnvironment" } } } }
    },
    {
      "if": {
        "properties": { "type": { "const": "iis" } },
        "required": ["type"]
      },
      "then": { "properties": { "environments": { "additionalProperties": { "$ref": "#/$defs/iisEnvironment" } } } }
    }
  ],
  "$defs": {
    "localEnvironment": {
      "type": "object",
      "properties": {
        "deployPath": {
          "description": "Share or nuget feed. Can contain the {version} placeholder (application only).",
          "type": "string",
          "minLength": 1
        }
      },
      "required": ["deployPath"],
      "additionalProperties": false
    },
    "remoteEnvironment": {
      "type": "object",
      "properties": {
        "servers":   { "type": "array", "items": { "type": "string", "minLength": 1 }, "minItems": 1 },
        "deployPath": { "description": "Folder of the binaries on the server.", "type": "string", "minLength": 1 },
        "logsPath":   { "description": "Folder of the logs on the server. Shown when start or verification fails.", "type": "string", "minLength": 1 },
        "user":       { "description": "Account used to update and start. No password here.", "type": "string", "minLength": 1 },
        "backupsToKeep": { "type": "integer", "minimum": 1, "default": 5 }
      },
      "required": ["servers", "deployPath", "logsPath", "user"]
    },
    "serviceEnvironment": {
      "allOf": [{ "$ref": "#/$defs/remoteEnvironment" }],
      "properties": { "serviceName": { "type": "string", "minLength": 1 } },
      "required": ["serviceName"],
      "unevaluatedProperties": false
    },
    "iisEnvironment": {
      "allOf": [{ "$ref": "#/$defs/remoteEnvironment" }],
      "properties": {
        "siteName":    { "type": "string", "minLength": 1 },
        "appPoolName": { "type": "string", "minLength": 1 },
        "healthUrl":   { "type": "string", "format": "uri" }
      },
      "required": ["siteName", "appPoolName", "healthUrl"],
      "unevaluatedProperties": false
    }
  }
}
```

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
    "prod": { "deployPath": "\\\\fileserver\\apps\\Desktop\\prod\\{version}" }
  }
}
```

Version example: `1.26.1119.0`. Tag: `Company.Desktop/prod/v1.26.1119.0`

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
      "user": "DOMAIN\\svc-deploy-test",
      "backupsToKeep": 3
    },
    "prod": {
      "servers": ["srv-prod-01", "srv-prod-02"],
      "deployPath": "D:\\Services\\Worker",
      "logsPath": "D:\\Logs\\Worker",
      "serviceName": "CompanyWorker",
      "user": "DOMAIN\\svc-deploy-prod",
      "backupsToKeep": 5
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
      "user": "DOMAIN\\svc-deploy-prod",
      "backupsToKeep": 5
    }
  }
}
```

Version example: `3.1.0`. Tag: `Company.Api/prod/v3.1.0`
