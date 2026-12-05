# Wie dbt funktioniert – und warum es Python braucht

Bezieht sich auf **dbt Core v1** (`dbt-core` 1.12 + `dbt-duckdb` 1.11) in diesem Repo.

## Kurzfassung

dbt ist im Kern ein **Python-Programm**. Du schreibst SQL + YAML, dbt (Python) übersetzt die SQL-Vorlagen in echtes SQL, bringt die Modelle in die richtige Reihenfolge und schickt das SQL an eine **Compute-Engine** (hier: DuckDB), die es ausrechnet.

> Python **orchestriert**, die Datenbank **rechnet**.

## Beweis: der `dbt`-Befehl ist ein Python-Skript

```bash
$ head .venv/bin/dbt
#!/…/data-platform-lab/.venv/bin/python      ← startet Python
import sys
from dbt.cli.main import cli                  ← dbt ist ein Python-Modul
...
sys.exit(cli())
```

Alle Bausteine sind Python-Pakete im `.venv`:

```
.venv (Python 3.12)
 ├── dbt-core       ← liest Projekt, löst Jinja auf, baut den DAG
 ├── dbt-duckdb     ← Adapter: verbindet dbt mit DuckDB
 ├── jinja2         ← Template-Engine für {{ ref() }}, {{ config() }}
 ├── duckdb         ← Python-Paket, Engine in C++ (rechnet)
 └── dagster        ← startet später dbt
```

## Was bei `dbt run` passiert

```
dbt run
 │
 ├─ 1. Projekt einlesen        dbt_project.yml, schema.yml       → Python (YAML-Parser)
 ├─ 2. Jinja auflösen          {{ ref('orders') }} → echtes SQL   → Python (Jinja2)
 ├─ 3. DAG bauen               welches Modell zuerst?            → Python
 ├─ 4. Verbindung öffnen       profiles.yml → Adapter            → Python (dbt-duckdb)
 │       └─ import duckdb      DuckDB startet im selben Prozess
 ├─ 5. SQL ausführen           DuckDB rechnet, liest/schreibt Parquet auf ADLS
 └─ 6. Ergebnisse              target/ (kompiliertes SQL, manifest.json), logs/
```

### Jinja: SQL-Vorlage → echtes SQL

Was du schreibst:

```sql
select * from {{ ref('bronze_orders') }}
```

Was dbt (Python + Jinja2) daraus macht und an DuckDB schickt:

```sql
select * from read_parquet('abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/bronze/orders/*.parquet')
```

Das kompilierte SQL kannst du dir nach `dbt compile` in `target/compiled/` ansehen.

## Wer macht was?

| Aufgabe | Wer |
|---|---|
| Projekt/YAML einlesen | Python (dbt-core) |
| `ref()`, `source()`, Jinja → fertiges SQL | Python (dbt-core + Jinja2) |
| Reihenfolge der Modelle (DAG) | Python (dbt-core) |
| Verbindung zur Engine öffnen | Python (Adapter) |
| **SQL ausrechnen** | **die Engine** – nicht Python |

Ausnahmen, bei denen Python selbst Daten anfasst:
- **Seeds** (`dbt seed`): Python liest kleine CSV-Dateien und lädt sie in die Datenbank.
- **Python-Modelle** (`.py` statt `.sql`): laufen bei dbt-duckdb tatsächlich in Python (z. B. mit pandas).

## Adapter: dieselbe Logik, verschiedene Engines

```
                   Python (dbt-core)
                        │  "führe dieses SQL aus"
          ┌─────────────┼──────────────────┐
          ▼             ▼                  ▼
   dbt-duckdb      dbt-postgres       dbt-snowflake
   import duckdb   psycopg2 (Treiber)  snowflake-connector
          │             │                  │
   DuckDB rechnet  Postgres-Server     Snowflake-Cloud
   im selben       rechnet             rechnet
   Prozess (C++)
```

## Die „Verbindung“ in `profiles.yml`

dbt braucht immer eine Datenbank. Bei Server-Datenbanken ist die Verbindung Host/User/Passwort:

```yaml
type: postgres
host: db.firma.de
port: 5432
user: ...
password: ...
```

Bei **DuckDB** gibt es keinen Server – DuckDB läuft im dbt-Prozess (wie SQLite). Die „Verbindung“ ist ein **Pfad** – in diesem Repo `:memory:`, also gar keine Datei – plus Azure-Login:

```yaml
lakehouse:
  target: dev
  outputs:
    dev:
      type: duckdb
      path: ":memory:"                # keine lokale DB-Datei: DuckDB im RAM, Daten in ADLS
      extensions: [azure]             # damit DuckDB abfss:// kann
      secrets:
        - type: azure
          provider: credential_chain  # nutzt az login (lokal) bzw. Service Principal (K8s)
          account_name: stdplablake68qugw
```

Die echten Daten schreibt dbt als **Parquet nach Azure**, über die `external`-Materialisierung:

```sql
{{ config(materialized='external',
          location='abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/silver/orders.parquet') }}

select ... from read_parquet('abfss://lakehouse@.../bronze/orders/*.parquet')
```

```
Dein Mac / später K8s-Pod                    Azure
┌─────────────────────────────┐
│ dbt (Python)                 │
│  └─ DuckDB (im Prozess)      │  ── liest bronze/ ───────▶  ┐
│      (in-memory, keine Datei)│                              │ Parquet
│                              │  ── schreibt silver/gold ──▶ │ in ADLS
└─────────────────────────────┘                              ┘
```

| | Klassisch (Postgres, Snowflake) | Lakehouse (DuckDB + ADLS) |
|---|---|---|
| Wo wird gerechnet? | auf dem DB-Server | im dbt-Prozess (Mac / K8s-Pod) |
| Wo liegen die Daten? | in der Datenbank | Parquet-Dateien in Azure Storage |
| „Verbindung“ | Host, User, Passwort | `:memory:` + Azure-Login |
| Kosten im Leerlauf | Server läuft | 0 € – nur Speicher |

### Warum `:memory:` und der `on-run-start`-Hook

dbt arbeitet mit **Relations** (Views/Tabellen mit Namen). Nach dem Bau von `silver.trips` legt dbt-duckdb neben der Parquet-Datei eine View `silver.trips` an, die auf die Datei zeigt. `dbt test`, `{{ ref('trips') }}` und Teil-Läufe (`--select gold`) brauchen diese View.

Mit `:memory:` ist die DuckDB nach jedem dbt-Befehl leer. Deshalb baut ein Hook am Anfang jedes Laufs die Views der vorgelagerten Modelle direkt aus den Parquet-Dateien im Lake neu auf:

```yaml
# dbt_project.yml
on-run-start:
  - "{{ register_upstream_external_models() }}"
```

Ergebnis: kein lokaler Zustand, der Lake ist die einzige Quelle der Wahrheit – genau das, was später in Kubernetes-Pods (bei jedem Run frisch) gebraucht wird.

## dbt aus Python aufrufen

Weil dbt ein Python-Paket ist, kann man es auch direkt aus einem Python-Skript starten. Wichtig: Das **Paket** heißt `dbt-core`, das **Modul** zum Importieren heißt `dbt`.

```python
from dbt.cli.main import dbtRunner, dbtRunnerResult

dbt = dbtRunner()
res: dbtRunnerResult = dbt.invoke(["run", "--select", "silver"])

print(res.success)               # True / False
for r in res.result or []:       # ein Ergebnis pro Modell
    print(r.node.name, r.status)
```

Regeln:
- `dbtRunner` ist die **einzige offiziell unterstützte** Python-API. Alles andere in `dbt.*` ist intern und kann sich zwischen Versionen ändern.
- Argumente sind dieselben wie auf der Kommandozeile (`["build", "--target", "prod"]`).
- Nicht mehrere dbt-Aufrufe **gleichzeitig** im selben Python-Prozess starten.

Wann sinnvoll? Für eigene Skripte oder Tests. Für die Orchestrierung nutzen wir **Dagster** (`dagster-dbt`), das dbt als Prozess startet und jedes dbt-Modell als eigenes Asset anzeigt – das muss man nicht selbst bauen.

## Hinweis: dbt v2

dbt meldet beim Start: *„dbt v2 is available, and is the default for new installations. This is dbt Core v1.“* Dieses Dokument beschreibt **dbt Core v1**, das wir hier bewusst nutzen (`dbt-duckdb`, `dagster-dbt`). Ob v2 ebenfalls auf Python basiert und mit DuckDB/Dagster funktioniert, ist für dieses Repo noch nicht geprüft.
