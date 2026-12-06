# What exactly happens during `dbt run`

From typing `dbt run` to Parquet files in Azure — step by step, with the exact files and line numbers involved.

Versions: dbt-core 1.12, dbt-duckdb 1.11, DuckDB 2.0. Line numbers refer to these versions.

**Abbreviation:** `PKG` = `.venv/lib/python3.12/site-packages/dbt` (installed packages, not part of the repo).

Project files referenced:

| File | Role |
|---|---|
| `lakehouse/profiles.yml` | connection: `:memory:`, `azure` extension, secret, `external_root` |
| `lakehouse/dbt_project.yml` | per-folder config (`+schema`, `+materialized: external`), `on-run-start` hook |
| `lakehouse/macros/external_location.sql` | **our** override: where models are written |
| `lakehouse/macros/generate_schema_name.sql` | `+schema: silver` stays `silver` (not `main_silver`) |
| `lakehouse/models/bronze/_sources.yml` | bronze sources point at Parquet files in ADLS |

---

## Overview: one database, one cursor per thread

| Thing | How many per `dbt run` | Where in code |
|---|---|---|
| DuckDB database `duckdb.connect(":memory:")` | **one**, shared by all models | `PKG/adapters/duckdb/environments/local.py:79` (created once, cached in `self.conn`) |
| `azure` extension installed + loaded | **once** | `PKG/adapters/duckdb/environments/__init__.py:170-171` |
| `CREATE SECRET` | **once** | `PKG/adapters/duckdb/environments/__init__.py:181` |
| Cursor `conn.cursor()` | **one per dbt thread** (`threads: 4` → up to 4 in parallel) | `PKG/adapters/duckdb/environments/local.py:82` |
| Database closed between models? | **no** – with `:memory:` it stays open for the whole run (`_keep_open`) | `PKG/adapters/duckdb/environments/local.py:56` |

A cursor is its own connection into the **same** in-memory database: all models see the same schemas, views and secret. When the `dbt` process exits, the database is gone. What remains: Parquet files in ADLS and the artifacts in `target/`.

---

## The steps

### Phase 1 – Python only, no DuckDB yet

**Step 1 – Start.** The shell runs `.venv/bin/dbt`, whose first line is `#!…/.venv/bin/python`. Python imports `dbt.cli.main` and calls `cli()`.

**Step 2 – Read config and render Jinja in the profile.** dbt reads `lakehouse/dbt_project.yml` and `lakehouse/profiles.yml`. The Jinja in `profiles.yml` is rendered **once**, here — `env_var('LAKE_STORAGE_ACCOUNT', 'stdplablake68qugw')` becomes `stdplablake68qugw` (see [Q3](#q3-where-does-the-account-name-come-from)). The results are stored in a `DuckDBCredentials` object.

**Step 3 – Parse.** Every `.sql` / `.yml` in `models/`, `macros/`, `tests/` is parsed. Macros from three places are loaded into one namespace (see [Q2](#q2-where-is-register_upstream_external_models-defined)). Result: the **manifest** (`target/manifest.json`).

**Step 4 – Build the DAG** from `ref()` and `source()`:
```
source bronze.zones ──▶ silver.zones ──┐
source bronze.yellow_trips ──▶ silver.trips ──┴──▶ gold.daily_revenue_by_borough
```

**Step 5 – Apply `--select`** → the set of selected nodes (`selected_resources`).

**Step 6 – Load the adapter.** dbt-duckdb creates a `LocalEnvironment`. **Still no database.**

### Phase 2 – Open the database (once)

**Step 7 – `before_run` opens the DB, then runs the hook.** `PKG/task/run.py:1308`:

```
PKG/task/run.py:1309  with adapter.connection_named("master"):
PKG/task/run.py:1313      create_schemas(...)              ← first SQL of the run → needs a handle
                           └─ local.py:75   handle()
                               └─ local.py:79   self.conn = self.initialize_db(...)   (only if not yet open)
                                   ├─ __init__.py:164   conn = duckdb.connect(":memory:")
                                   ├─ __init__.py:170   conn.install_extension("azure")
                                   ├─ __init__.py:171   conn.load_extension("azure")
                                   └─ __init__.py:181   conn.execute("CREATE SECRET (TYPE azure, PROVIDER credential_chain,
                                                                    CHAIN 'cli', ACCOUNT_NAME 'stdplablake68qugw')")
                               └─ local.py:82   initialize_cursor(..., self.conn.cursor())
PKG/task/run.py:1314      populate_adapter_cache(...)      ← lists relations (empty: fresh DB)
PKG/task/run.py:1318      safe_run_hooks(adapter, RunHookType.Start, {})   ← Step 8
```

Note: `CREATE SECRET` only stores **how** to log in. No call to Azure has happened yet.

**Step 8 – `on-run-start` hook: `register_upstream_external_models()`.** Details in [Q1](#q1-where-is-the-on-run-start-hook-defined-and-who-calls-it) and [Q2](#q2-where-is-register_upstream_external_models-defined). For every **selected** model, each **unselected** `external` parent gets a view on its Parquet file:

```sql
create schema if not exists silver;
create or replace view silver.trips as (select * from 'abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/silver/trips.parquet');
```

- `dbt run` (everything selected) → no unselected parents → nothing to do.
- `make gold` → views `silver.trips`, `silver.zones` are created (the ~0.6 s in the log).

### Phase 3 – Run the models (thread pool, DAG order)

`silver.zones` and `silver.trips` don't depend on each other → they run **in parallel** on two threads. `gold.daily_revenue_by_borough` waits for both.

For **each** model, on its thread:

**Step 9 – Get a cursor** on the shared database (`local.py:75` → `:82`; `handle_count` +1 at `local.py:80`).

**Step 10 – Compile** (Python + Jinja → plain SQL, written to `target/compiled/…`):
- `{{ source('bronze','yellow_trips') }}` → `read_parquet('abfss://…/bronze/nyc_taxi/yellow_trips/**/*.parquet', hive_partitioning = true)` (from `meta.external_location` in `_sources.yml:8`)
- `{{ ref('trips') }}` → `"memory"."silver"."trips"` (a view)

**Step 11 – Materialization `external`** – `PKG/include/duckdb/macros/materializations/external.sql`. Every statement is a `cursor.execute(...)`.

| | Line | SQL | What happens |
|---|---|---|---|
| **11.0** | `3` | – | **Resolve the target path:** `config.get('location', default=external_location(this, config))` → see [Q4](#q4-how-materialized-external-decides-where-to-write) |
| **11a** | `66-67` | `create table silver.trips__dbt_tmp as (<model SQL>)` | **Read + compute.** The full result is built as a temp table **in RAM** (see below) |
| **11b** | `72` | `select count(*) from silver.trips__dbt_tmp` | row count for the log |
| **11c** | `88` → `PKG/include/duckdb/macros/adapters.sql:382` `write_to_file` | `copy silver.trips__dbt_tmp to 'abfss://…/silver/trips.parquet' (format parquet)` | **Write to Azure.** Parquet is encoded and uploaded to the DFS endpoint. Missing folders are created automatically; an existing file is **overwritten** |
| **11d** | `113-114` | `create or replace view silver.trips__dbt_int as (select * from read_parquet('abfss://…/silver/trips.parquet'))` | a view on the freshly written file |
| **11e** | `157`, `160` | rename existing `silver.trips` → `…__dbt_backup`; rename `…__dbt_int` → `silver.trips` | swap names (atomic **inside DuckDB only**) |
| **11f** | `173-174` | drop `…__dbt_backup`, drop `…__dbt_tmp` | clean up, frees the RAM |

**What happens on the wire in 11a** (reading from Azure):
1. DuckDB needs `abfss://…` → the `azure` extension resolves the secret. `CHAIN 'cli'` → it gets an **access token from the Azure CLI** (your `az login`), issued by Microsoft Entra ID for Azure Storage. The token is reused while valid (~1 h).
2. **LIST** – which files match `bronze/nyc_taxi/yellow_trips/**/*.parquet`; `year=2024/month=01` in the path become columns.
3. **Footer** – an HTTP range request reads the end of each Parquet file: schema, row groups, min/max per column.
4. **Data** – range requests fetch only the needed columns / row groups, with `Authorization: Bearer <token>` against `stdplablake68qugw.dfs.core.windows.net`.
5. Azure checks the token → your user → role *Storage Blob Data Contributor* on the account → returns data.
6. DuckDB (C++) filters, renames, casts in parallel and stores the result in the temp table.

For gold the reads go through the views `silver.trips` / `silver.zones` → `silver/*.parquet` in ADLS — same mechanism.

**Step 12 – Done.** Log: `OK created sql external model silver.trips`. Downstream models can start; their `ref('trips')` hits the view, which reads `silver/trips.parquet` **back from Azure**.

**Step 13 – Release the cursor.** `handle_count` −1. The database stays open (`_keep_open`).

### Phase 4 – End

**Step 14 – Artifacts.** dbt writes `target/run_results.json`, `target/manifest.json`, logs.

**Step 15 – Exit.** The Python process ends → the in-memory database disappears with all views, the secret and leftovers. **Only the Parquet files in ADLS remain.**

---

## Q1: Where is the `on-run-start` hook defined, and who calls it?

**Defined in our project** – `lakehouse/dbt_project.yml`, lines 13–14:

```yaml
on-run-start:
  - "{{ register_upstream_external_models() }}"
```

A hook is just a **string of Jinja/SQL**. dbt renders it and executes the result.

**Called by dbt-core** – `PKG/task/run.py`:

| Line | What |
|---|---|
| `1308` | `RunTask.before_run(...)` – once per `dbt run` / `dbt build`, before any model |
| `1309` | opens the connection named `"master"` |
| `1313` | `create_schemas(...)` – first SQL → opens the DuckDB database (Step 7) |
| `1314` | `populate_adapter_cache(...)` |
| `1318` | `safe_run_hooks(adapter, RunHookType.Start, {})` |
| `1157` | `safe_run_hooks` – renders each hook string with Jinja and executes it on the master connection |

`RunHookType.Start` is literally the string `"on-run-start"` (`PKG/artifacts/resources/types.py:51`) – that's how the YAML key is linked to this step.

## Q2: Where is `register_upstream_external_models()` defined?

**Not in our project.** It ships with the **dbt-duckdb adapter**:

```
PKG/include/duckdb/macros/utils/upstream.sql:1
{%- macro register_upstream_external_models() -%}
```

**How dbt finds it.** At parse time (Step 3) dbt loads macros from three places into one namespace:

1. our project – `lakehouse/macros/`  ← **highest priority**
2. the adapter – `PKG/include/duckdb/macros/`
3. dbt-core's global macros

The hook calls `register_upstream_external_models()` → found in the adapter. A macro with the same name in `lakehouse/macros/` would win – that's exactly how our `external_location` override works (Q4).

**What it does:**
1. Loop over every selected node (`selected_resources`).
2. For each parent in `depends_on.nodes` that is **not selected** and is a model/seed with `materialized == 'external'`:
   - compute the parent's path: `upstream.config.get('location', external_location(...))` (`upstream.sql:20`) → **our** macro
   - `create schema if not exists <schema>`
   - `create or replace view <schema>.<name> as (select * from '<abfss path>')`
3. `adapter.commit()`.

It runs the SQL itself via `{% call statement(...) %}` and **returns an empty string**, so the hook renders to nothing extra.

**Why we need it:** with `path: ":memory:"` every dbt command starts with an empty database. Without the hook, `make gold` or `dbt test` would fail because `silver.trips` doesn't exist as a relation.

**Pitfall we hit:** a test that reads silver **and** gold (`tests/assert_gold_trips_match_silver.sql`) was selected during the silver run by default ("eager" indirect selection) → the hook tried to register gold, which didn't exist yet → `No files found`. Fix in the `Makefile`: `--indirect-selection buildable` (run a test only once all models it reads are built or upstream of the selection).

## Q3: Where does the account name come from?

### Origin

1. **Terraform** generated it – `infra/foundation/main.tf`: `name = "stdplablake${random_string.suffix.result}"`; `random_string.suffix` produced `68qugw`. Stored in `infra/foundation/terraform.tfstate`, shown by `terraform output storage_account_name`.
2. It was **copied by hand** as the default into `lakehouse/profiles.yml`. **dbt does not read Terraform.** If the storage account is recreated, update the default or set the env var.

### Resolution at runtime

`lakehouse/profiles.yml`:

```yaml
10  external_root: "abfss://lakehouse@{{ env_var('LAKE_STORAGE_ACCOUNT', 'stdplablake68qugw') }}.dfs.core.windows.net"
15  account_name:  "{{ env_var('LAKE_STORAGE_ACCOUNT', 'stdplablake68qugw') }}"
```

`env_var(name, default)`: if the process has the environment variable `LAKE_STORAGE_ACCOUNT`, use it; otherwise the literal `'stdplablake68qugw'`. Locally it is **not set** → the default is used. Rendered **once** in Step 2.

Environment variables come from the process that starts dbt: shell (`export`), `~/.zshrc`, `make`, later Dagster / Kubernetes pod spec. dbt does **not** load `.env` files by itself.

### Where the value ends up

**a) `account_name` (line 15) → the Azure secret**

```
profiles.yml:15
 → DuckDBCredentials.secrets
 → PKG/adapters/duckdb/credentials.py:365     secrets_sql() → [secret.to_sql() …]
 → PKG/adapters/duckdb/secrets.py:65          to_sql() builds the statement
 → PKG/adapters/duckdb/environments/__init__.py:181   conn.execute(sql)
   = CREATE SECRET (TYPE azure, PROVIDER credential_chain, CHAIN 'cli', ACCOUNT_NAME 'stdplablake68qugw')
```

**b) `external_root` (line 10) → every file path**, read via `PKG/adapters/duckdb/impl.py:261`:

```python
def external_root(self) -> str:
    return self.config.credentials.external_root
```

| Used in | Expression | Result |
|---|---|---|
| `lakehouse/macros/external_location.sql:6` – where models are **written** | `adapter.external_root()` | `abfss://lakehouse@stdplablake68qugw…/silver/trips.parquet` |
| `lakehouse/models/bronze/_sources.yml:8` – where sources are **read** | `target.external_root` | `read_parquet('abfss://lakehouse@stdplablake68qugw…/bronze/nyc_taxi/yellow_trips/**/*.parquet', …)` |
| `PKG/include/duckdb/macros/utils/upstream.sql:20` – the hook | `external_location(...)` | same path as when written |

`target.external_root` (Jinja, in YAML) and `adapter.external_root()` (Python) read the **same** field.

The account name is in the **paths** and in the **secret** – both must match, hence the same `env_var` in both lines.

## Q4: How `materialized: external` decides where to write

`PKG/include/duckdb/macros/materializations/external.sql:3`:

```jinja
{%- set location = render(config.get('location', default=external_location(this, config))) -%}
```

Priority:
1. **`location` in the model config** (`{{ config(location='abfss://…') }}` or `+location:` in `dbt_project.yml`) – no macro involved.
2. Otherwise the macro **`external_location(this, config)`**.

There are two macros with that name; dbt uses **ours** (project macros win, see Q2):

| | File | Path |
|---|---|---|
| Default (dbt-duckdb) | `PKG/include/duckdb/macros/utils/external_location.sql` | `<external_root>/<model>.parquet` → every model in the **lake root** |
| **Ours** (override) | `lakehouse/macros/external_location.sql` | `<external_root>/<schema>/<model>.parquet` → `silver/trips.parquet`, `gold/…` |

```jinja
{# ours #}
{{- adapter.external_root() }}/{{ relation.schema }}/{{ relation.identifier }}.{{ format }}
     ↑ profiles.yml:10           ↑ +schema (dbt_project.yml)  ↑ model file name   ↑ parquet (default)
```

The hook (Q2) calls the same macro, so **writing and re-reading use the same path**.

**Known gap:** the default macro has a branch for `options={'partition_by': …}` (writes a folder instead of a single file). Our override dropped it. No model partitions today; if one does, add the branch back.

---

## Things worth knowing

- **Full model result in RAM** (11a) before writing. Fine for 2.9 M rows; for big models this is where memory is needed (relevant for K8s pod sizing).
- **Gold re-reads silver from Azure**, not from RAM – the temp table is dropped in 11f; the view points at the file.
- **The overwrite in ADLS is not transactional.** 11e is atomic only inside DuckDB. If the upload in 11c dies halfway, `silver/trips.parquet` can be broken. DuckLake closes this gap (see [duckdb-tables-and-ducklake.md](duckdb-tables-and-ducklake.md)).
- **`dbt build`** adds tests after each model: plain `select … where …` queries on a cursor, reading the file back from Azure.
