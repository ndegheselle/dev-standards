# Migration
Goal: schema changes are applied the same way to every environment, with no manual step.

Use the stack's migration tool (Flyway, DbUp, EF Core migrations, Liquibase...).

## How to write a migration
- **Never edit an applied migration**: write a new one instead.
- **Forward only**: no down scripts (ignore them if the tool generates some). A rollback is a new migration.
- **Backward compatible**: the previous version of the app must still work with the new schema.
Breaking changes take two releases (add the new column, then drop the old one later).
- **One change per script**: statements that can't run in a transaction (`ALTER DATABASE`, full-text...) get a script of their own.

## What the tool must do
- **Apply in order**: names sort in apply order (e.g. `yyyymmdd_hhmm_name.sql`).
- **Track what ran**: a journal table with the script name, its checksum and the date applied. Only pending scripts run.
  An applied script whose checksum changed stops the migration.
- **One transaction per script**, with its journal row: a failure rolls the script back and stops.
- **Run once per environment**: as a deploy step, before the new version is installed, with an account that has schema rights
  (the app's account doesn't need them). A lock prevents two runs at once.