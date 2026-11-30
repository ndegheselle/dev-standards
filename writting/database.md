# Migration
Goal: schema changes can easily be applied to different environnements.

```
readme.md
db/
    migrations/
        20261130_1015_AddCustomerEmail.sql
```

## How to write a migration 
- **File name format**: `yyyymmdd_hhmm_name.sql`.
- **Never edit an applied migration**: write a new one instead, like you would for an accepted ADR.
- **Forward only**: no down scripts. A rollback is a new migration.
- **The database tracks what ran**: a journal table, so the deploy only runs pending scripts (with name of the file and date applied).

> During migration read the journal table, apply the missing scripts in order, insert a row for each success. 
