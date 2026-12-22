# xDM to DM (SDP) Migration Guide

## Overview

This guide provides instructions to migrate data from a local xDM instance to a SDP instance, either in SaaS or on premise (Self Hosted SDP).

## What the toolkit does

The scripts move an xDM instance to the Semarchy Data Platform (SDP / DM) in two separate flows:

| Flow | Entry point | Scope |
|---|---|---|
| **Repository migration** | `migrateRepository` | Platform-wide configuration: roles, users, plugin bundles, image libraries, REST clients, variable providers, properties, notification servers, datasources, dashboards, translations, repository sequences. |
| **Data location migration** | `migrateDataLocation` | One data location at a time: model export/conversion/build, attaching the model to a new data location in SDP, data-location resources (notification policies, continuous loads, purge schedule, data notifications), integration load/batch history, sanitize (upgrade) and `DL_READY`. |

Run the repository migration first. The data location migration expects roles, datasources and the rest of the repository config to exist in SDP already.

> ⚠️ **Data migration:** the data must be migrated before you execute the import steps of the `migrateDataLocation` script.
>
> - For SDP SaaS the data must be migrated before you execute the import command within the `migrateDataLocation` script
> - For SDP Selfhosted, if you intend to migrate the data, same applies as above
> - Do not deploy your converted Data product on the target datasource before completing these scripts entirely. After the successful completion of these scripts your data location will be set to `DL_READY`. After this you can deploy your data product from VS Code or Design-CLI.

## Files at a glance

| File | Lines | Role | Called by |
|---|---|---|---|
| `migrateRepository.sh` | ~190 | **Orchestrator** for the repository flow. Defines the steps, keeps resume state, delegates the work. | Operator |
| `migrateDataLocation.sh` | ~325 | **Orchestrator** for the data-location flow. | Operator |
| `migrateCommons.sh` | ~190 | Shared helpers for the two orchestrators only (step and resume engine, prompts, sem auth checks, migration mode, run log and report). | Sourced by both orchestrators |
| `exportXdm.sh` | ~1630 | **Worker**: exports repository and data-location resources from xDM (REST API plus direct SQL on the repository DB) into the workspace. | Both orchestrators |
| `exportXdmModel.sh` | ~630 | **Worker**: exports one model edition (XML plus i18n zip) from xDM. | `migrateDataLocation` |
| `importXdm.sh` | ~2660 | **Worker**: imports workspace content into SDP via the `sem` CLI, Keycloak admin API and DM internal REST endpoints. | Both orchestrators |
| `setEnv.sh` | | Template of all environment variables, including `MIGRATION_MODE`. Fill it in and source it before running a script. | Operator |
| `README.md` | | Operator guide. | |

> **Naming:** the orchestrators load and call the other scripts by their `.sh` names from their own folder (`. ./migrateCommons.sh`, `run bash ./importXdm.sh …`). Keep all the scripts together in one folder; nothing needs to be on `PATH` or renamed. Run the orchestrators with `bash ./migrateRepository.sh` and `bash ./migrateDataLocation.sh`.

## Pre-requisites

During the migration process, either for a repository migration or a data location migration, the scripts first extract data from the source xDM instance, store them temporarily on disk in the migration workspace (`<user-dir>/.migrate`), and then push them to the target SDP instance.  
By default (`MIGRATION_MODE=both`), the machine executing the migration scripts must have access to both the source xDM instance and the target SDP instance.
If no single machine has both, run the export on a machine with xDM access (`MIGRATION_MODE=export`), copy the migration workspace to a machine with SDP access, and run the import there (`MIGRATION_MODE=import`). See [Migration mode](#migration-mode-export--import--both).

### Tools

The migration scripts require the following tools to be installed on the machine executing them:
* **zip**/**unzip**
* **jq** for JSON processing
* **curl** for HTTP requests
* **psql** for accessing the xDM repository database (if using PostgreSQL)
* **sqlcmd** for accessing the xDM repository database (if using MS SQL Server)
* **sqlplus** for accessing the xDM repository database (if using Oracle Database)
* **sem** and **sem-design** CLIs for interacting with DM (only needed, and only checked, when `MIGRATION_MODE` is `import` or `both`)
* **VS Code** with **DXP extension** (optional, for editing generated model files, but this can be done on another host)

> Note: **sem-design** CLI and **DXP extension** must be in the same version.

### Access to xDM

To export data, the scripts of this folder must be executed on a machine that has access to the xDM instance and the xDM repository.

Required inputs:
* xDM base URL
* xDM API Key with `semarchyConnect` and `semarchyAdmin` roles
* xDM database connection details (host, port, username, password)

### Access to DM REST API in SDP

To import data, the scripts of this folder must be executed on a machine that has access to the SDP instance.

Required inputs:
* SDP tenant base URL
* SDP keycloak base URL

In addition, the `sem` CLI must be authenticated against the target SDP instance with a user (or client) having the 'Site Admin', 'System Admin' and 'xDM Admin' roles.  
⚠️ Migration scripts do not support sem authentication base on API Key. The session must be started using a service account or the device authorization flow.

## Manual Steps

Every script interactively prompts for confirmation before executing any step of the migration process.  
The process can be interrupted at any time (CTRL+C) and restarted later; already executed steps won't be re-executed (current status persisted in `<user-dir>/.migrate/.../status-<xxx>`).  
Some steps are manual (the script prompts for confirmation that the manual step has been completed) and must be performed by the user.

Exemple of manual steps:
* Review and eventually modify exported data files before importing them into SDP
* Review and eventually modify generated model files in the DXP workspace
* Fix secrets in SDP after migration (passwords are not migrated)
* Migrate all Data Location data (SaaS migration)

## Migration mode (export / import / both)

The environment variable `MIGRATION_MODE` tells both scripts which phases to run on the current machine. Set it in `setEnv.sh` (or `export MIGRATION_MODE=...`) before running a script. The value is case-insensitive.

| `MIGRATION_MODE` | Use it when the machine has access to | Export steps | Import steps | SDP checks at start (`SDP_URL`, `sem`/`sem-design`, `sem` authentication) |
|---|---|---|---|---|
| `both` (default, also used when unset or empty) | xDM **and** SDP | Run | Run | Yes |
| `export` | xDM only | Run | Skipped, with a warning | No |
| `import` | SDP only | Skipped, with a warning | Run | Yes |

Any other value stops the script with `FATAL: MIGRATION_MODE must be export, import or both`.

**What counts as export and import steps**

| Script | Export steps | Import steps |
|---|---|---|
| `migrateRepository.sh` | Export repository resources, Fix exported resources, Export repository sequences | Import repository resources, Fix imported resources, Import users, Import repository sequences |
| `migrateDataLocation.sh` | "Data location must be frozen" confirmation, Export data location resources, Fix exported resources, Export data location loads, Export data location batches, Export data location model | Migrate data, Convert data location model, Fix data location model, Build data location model payload, Create data location, Import data location resources, Fix imported resources, Import data location loads, Import data location batches, Sanitize data location, Set data location ready |

> The model conversion and build steps (`sem-design`) count as import steps: they run on the machine where `sem-design` and the DXP workspace are available.

**Inputs needed per mode**

| Mode | Needed | Not used |
|---|---|---|
| `export` | `XDM_URL`, `XDM_API_KEY`, `XDM_DB_*`, `SEQUENCE_INCREMENT` (repository); also `DATA_LOCATION`, `MODEL_NAME`, `MODEL_EDITION_KEY` (data location) | `SDP_URL`, `SDP_KEYCLOAK_URL`, `SDP_TENANT_NAME`, `SEM_CLIENT_*`: leave them as placeholders or empty |
| `import` | `XDM_URL` (same value as on the export machine, see below), `SDP_URL`, `SDP_KEYCLOAK_URL`, `SDP_TENANT_NAME`; also `DATA_LOCATION`, `DATASOURCE`, `MODEL_NAME`, `MODEL_ROOT_FOLDER`, and `MODEL_EDITION_KEY` to convert the exported model (not needed if the converted model is already in `MODEL_ROOT_FOLDER`) (data location) | `XDM_API_KEY`, `XDM_DB_*` |
| `both` | All of the above | |

When a phase is skipped, the script prints an orange banner such as:

```
################################################################################
#  MIGRATION_MODE is 'export': IMPORT steps are skipped in this run.
#  If you intend to only export in this environment, this is fine.
#  Run again with MIGRATION_MODE=import (or both) where that access is available.
################################################################################
```

Skipped steps are **not** recorded in the status file, so a later run in the other mode runs them, and steps already executed are not repeated.

### Running export and import on different machines

1. **On the machine with xDM access**, in `setEnv.sh` set `MIGRATION_MODE="export"` and the xDM variables, then:
   ```bash
   source ./setEnv.sh
   bash ./migrateRepository.sh
   bash ./migrateDataLocation.sh      # once per data location, changing DATA_LOCATION each time
   ```
2. **Copy the whole workspace folder** to the machine with SDP access, to the same location under the user's home directory: `~/.migrate/<xdm-url-folder>/`.
   The folder name is `XDM_URL` with `:` and `/` replaced by `_`; for example `http://localhost:8088/semarchy` gives `~/.migrate/http___localhost_8088_semarchy/`.
   Copy everything in it, including the `status-*` files: they record which steps are done.
3. **On the machine with SDP access**, in `setEnv.sh` set `MIGRATION_MODE="import"`, `XDM_URL` to **exactly the same value** as on the export machine (it is only used to find the workspace folder; xDM is not contacted), and the SDP variables. Authenticate the `sem` CLI (or set `SEM_CLIENT_ID` / `SEM_CLIENT_SECRET`), then:
   ```bash
   source ./setEnv.sh
   bash ./migrateRepository.sh
   bash ./migrateDataLocation.sh      # once per data location
   ```
4. For the data location model steps, make sure `MODEL_ROOT_FOLDER` points to the DXP workspace on the import machine.

> ⚠️ Run `migrateRepository.sh` in import mode **before** importing any data location, as in a single-machine migration.

### Logs and reports

Each run writes, inside the workspace folder:
- `logs/<script>-<timestamp>.log`: everything the run printed, including the migration mode and any skipped-phase banner;
- `reports/<script>-<timestamp>.md`: steps completed, exported files with item counts, and the import results of that run.

In `export` mode the report's "Imported" section is empty by design.

## Migration of the Repository

To migrate the repository from xDM to SDP, execute the `migrateRepository` script with the required inputs.  
Inputs can be provided as command line options or as environment variables (recommended for sensitive inputs such as API Keys and passwords to avoid exposing them in command line history).  
They are checked only when the script executes the corresponding step. To only extract data from xDM, set `MIGRATION_MODE=export`: SDP related inputs are then not needed (see [Migration mode](#migration-mode-export--import--both)).

| Option name            | Environment Variable | Description                                                          |
|------------------------|----------------------|----------------------------------------------------------------------|
| `--xdm-api-key`        | `XDM_API_KEY`        | API Key for accessing xDM REST API                                   |
| `--xdm-url`            | `XDM_URL`            | Base URL of the xDM instance                                         |
| `--xdm-db-host`        | `XDM_DB_HOST`        | Host of the xDM repository schema                                    |
| `--xdm-db-port`        | `XDM_DB_PORT`        | Port of the xDM repository schema                                    |
| `--xdm-db-username`    | `XDM_DB_USERNAME`    | Username for accessing the xDM repository schema                     |
| `--xdm-db-password`    | `XDM_DB_PASSWORD`    | Password for accessing the xDM repository schema                     |
| `--sdp-url`            | `SDP_URL`            | Base URL of the SDP instance (`import`/`both` modes only)            |
| `--sdp-tenant-name`    | `SDP_TENANT_NAME`    | Name of the target SDP tenant (`import`/`both` modes only)           |
| `--sdp-keycloak-url`   | `SDP_KEYCLOAK_URL`   | Base URL of the Keycloak instance used by the target SDP tenant (`import`/`both` modes only) |
| (none)                 | `MIGRATION_MODE`     | Phases to run: `export`, `import` or `both` (default)               |
| `--sequence-increment` | `SEQUENCE_INCREMENT` | Increment to apply to sequences during migration to avoid collisions |
| `--self-hosted`        | `SELF_HOSTED`        | Set this flag if the target SDP instance is Self Hosted (on premise) |
| `--client-id`          | `SEM_CLIENT_ID`      | Client ID used for service account authentication                    |  
| `--client-secret`      | `SEM_CLIENT_SECRET`  | Client Secret used for service account authentication                |  

> **Tip:** instead of exporting each variable by hand, fill in `setEnv.sh` and source it once per shell session (`source ./setEnv.sh`) before running the script.

Examples:

To only export the repository from xDM:
```bash
$ export MIGRATION_MODE=export
$ bash ./migrateRepository.sh \
    --xdm-api-key "<API_KEY>" \
    --xdm-db-host "localhost" \
    --xdm-db-port "5432" \
    --xdm-db-username "semarchy_repository" \
    --xdm-db-password "semarchy_repository" \
    --xdm-url "http://localhost:8088/semarchy" \
    --sequence-increment 1000000
```

> **Note:**  
> Here, the `--sequence-increment` is set to `1000000`, which means that all sequences will be incremented by `1,000,000` during the migration.  
> But it's possible to specify a different increment for each sequence with the notation `--sequence-increment batchId:1000000,dataNotifLogId:500000,loadId:1000000,revision:10000000`.
>
> Before importing roles, review the roles.json and remove DISCOVERY_MANAGEMENT, PLATFORM_ADMIN since they don't exist in SDP

To import the exported repository data into SDP (assuming the export steps have already been executed, and the workspace copied if this is another machine):
```bash
$ export MIGRATION_MODE=import
$ export XDM_URL="http://localhost:8088/semarchy"   # same value as for the export
$ export SDP_URL="https://dm-migration.selfhosted.net"
$ export SDP_TENANT_NAME="dm-migration"
$ export SDP_KEYCLOAK_URL="https://selfhosted.net/auth"
$ bash ./migrateRepository.sh
```

## Migration of a Data Location

To migrate a data location from xDM to SDP, execute the `migrateDataLocation` script with the required inputs.  
Inputs can be provided as command line options or as environment variables (recommended for sensitive inputs such as API Keys and passwords to avoid exposing them in command line history).
They are checked only when the script executes the corresponding step. To only extract data from xDM, set `MIGRATION_MODE=export`: SDP related inputs are then not needed (see [Migration mode](#migration-mode-export--import--both)).

| Option name           | Environment Variable | Description                                                          |
|-----------------------|----------------------|----------------------------------------------------------------------|
| `--xdm-api-key`       | `XDM_API_KEY`        | API Key for accessing xDM REST API                                   |
| `--xdm-url`           | `XDM_URL`            | Base URL of the xDM instance                                         |
| `--xdm-db-host`       | `XDM_DB_HOST`        | Host of the xDM repository schema                                    |
| `--xdm-db-port`       | `XDM_DB_PORT`        | Port of the xDM repository schema                                    |
| `--xdm-db-username`   | `XDM_DB_USERNAME`    | Username for accessing the xDM repository schema                     |
| `--xdm-db-password`   | `XDM_DB_PASSWORD`    | Password for accessing the xDM repository schema                     |
| `--sdp-url`           | `SDP_URL`            | Base URL of the SDP instance (`import`/`both` modes only)            |
| `--sdp-tenant-name`   | `SDP_TENANT_NAME`    | Name of the target SDP tenant (`import`/`both` modes only)           |
| `--sdp-keycloak-url`  | `SDP_KEYCLOAK_URL`   | Base URL of the Keycloak instance used by the target SDP tenant (`import`/`both` modes only) |
| (none)                | `MIGRATION_MODE`     | Phases to run: `export`, `import` or `both` (default)               |
| `--legacy-keycloak`   | `LEGACY_KEYCLOAK`    | Set this flag to use legacy keycloak APIs                            |
| `--data-location`     | `DATA_LOCATION`      | Name of the data location to migrate                                 |
| `--datasource`        | `DATASOURCE`         | Name of the datasource to use for the data location                  |
| `--model-name`        | `MODEL_NAME`         | Name of the model to export/convert/import                           |
| `--model-edition-key` | `MODEL_EDITION_KEY`  | Edition key of the model to export (optional)                        |
| `--model-root-folder` | `MODEL_ROOT_FOLDER`  | Model root folder in DXP                                             |
| `--self-hosted`       | `SELF_HOSTED`        | Set this flag if the target SDP instance is Self Hosted (on premise) |
| `--client-id`         | `SEM_CLIENT_ID`      | Client ID used for service account authentication                    |  
| `--client-secret`     | `SEM_CLIENT_SECRET`  | Client Secret used for service account authentication                |  

> Notes:
> - The `--model-edition-key` is only necessary if the script needs to export and convert the model from xDM.  
> If the model is already present in the model root folder (converted by another mean), the script will use it directly.
> - `--client-id` and `--client-secret` should both be provided only if the sem CLI is not already authenticated (session, profile) against the target SDP platform.
> - With `MIGRATION_MODE=both`, the "Migrate data" pause comes after the export steps and before "Convert data location model": migrate the data at that point. With `MIGRATION_MODE=import`, it is the first step of the run.

> **Tip:** instead of exporting each variable by hand, fill in `setEnv.sh` and source it once per shell session (`source ./setEnv.sh`) before running the script.

Example of a full migration (`MIGRATION_MODE` unset or `both`), on a machine with access to xDM and SDP:

```bash
bash ./migrateDataLocation.sh \
  --xdm-api-key "<API_KEY>" \
  --xdm-url "http://localhost:8088/semarchy" \
  --xdm-db-host "localhost" \
  --xdm-db-port "5433" \
  --xdm-db-username "semarchy_repository" \
  --xdm-db-password "semarchy_repository" \
  --sdp-url "https://dm-migration.selfhosted.net" \
  --sdp-tenant-name "dm-migration" \
  --sdp-keycloak-url "https://sefhosted.net/auth" \
  --data-location "ProductRetailDemo" \
  --datasource "SEMARCHY_PRODUCT_RETAIL_MDM" \
  --model-name "ProductRetailDemo" \
  --model-edition-key "0.0" \
  --model-root-folder "$HOME/DXP/ProductRetailDemo"
```
