# Architektur – data-platform-lab

Ein Lern-Lakehouse auf Azure: Infrastruktur mit **Terraform**, Transformationen mit **dbt + DuckDB**, Orchestrierung mit **Dagster**, Betrieb auf **Kubernetes**.

## Überblick

```
                        ┌──────────────────────────── Kubernetes ─────────────────────────────┐
                        │                                                                     │
                        │   ┌───────────────┐   startet   ┌──────────────────────────────┐    │
                        │   │ Dagster        │ ──────────▶ │ Run-Pod                       │    │
                        │   │ Webserver +    │             │  Ingestion (Python + DuckDB)  │    │
                        │   │ Daemon         │             │  dbt build (dbt-duckdb)       │    │
                        │   └───────┬───────┘             └──────────────┬───────────────┘    │
                        │           │ Run-Historie                        │                    │
                        │   ┌───────▼───────┐                             │                    │
                        │   │ PostgreSQL     │                             │                    │
                        │   └───────────────┘                             │                    │
                        └─────────────────────────────────────────────────┼────────────────────┘
                                                                          │ abfss:// (Parquet)
                                                                          ▼
┌──────────────────────────────── Azure (germanywestcentral) ───────────────────────────────────┐
│  Resource Group: rg-dplab-lakehouse                                                            │
│                                                                                                │
│   Storage Account: stdplablake68qugw  (StorageV2, ADLS Gen2 / HNS, LRS)                        │
│   └── Container: lakehouse                                                                     │
│        ├── bronze/   Rohdaten, unverändert                                                     │
│        ├── silver/   bereinigt, typisiert, dedupliziert                                        │
│        └── gold/     fachliche Modelle, fertig für Analyse                                     │
└────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Lake-URL: `abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/`

## Weitere Doku

- [docs/dbt-explained.md](docs/dbt-explained.md) – wie dbt funktioniert und warum es Python braucht
- [docs/dbt-run-internals.md](docs/dbt-run-internals.md) – `dbt run` Schritt für Schritt: Hook, Macros, Account-Name, Pfade (mit Dateien/Zeilen)
- [docs/duckdb-tables-and-ducklake.md](docs/duckdb-tables-and-ducklake.md) – Parquet vs. `.duckdb`-Datei vs. DuckLake, Concurrency mit mehreren Pods
- [docs/workload-identity.md](docs/workload-identity.md) – wie Dagster-Pods per Managed Identity + Federated Credential ohne Secret auf den Lake zugreifen
- [docs/rebuild-from-zero.md](docs/rebuild-from-zero.md) – AKS abreißen und Dagster neu aufbauen, jeder Befehl erklärt
- [docs/helm-explained.md](docs/helm-explained.md) – was Helm tut, Chart-Dateien, Herkunft der values-Schlüssel, erzeugte Kubernetes-Objekte
- [docs/helm-template-resolution.md](docs/helm-template-resolution.md) – `helm template` Schritt für Schritt: Values-Merge, Helper (`_helpers.tpl`), Auflösungsreihenfolge (am Beispiel-Chart `hello`)
- [docs/cli-cheatsheet.md](docs/cli-cheatsheet.md) – häufige Befehle (shell, git, terraform, az, dbt) mit Argumenten

## Komponenten

| Schicht | Werkzeug | Aufgabe | Ort im Repo |
|---|---|---|---|
| Infrastruktur | Terraform (`azurerm`, `random`) | Stacks nach Lebensdauer: `foundation` (Lake, Rolle, Budget – dauerhaft, `prevent_destroy`), `aks` (Cluster – rauf/runter), siehe `infra/README.md` | `infra/foundation/`, `infra/aks/` |
| Speicher | Azure Data Lake Storage Gen2 | Parquet-Dateien in bronze / silver / gold | (Azure) |
| Compute / SQL | DuckDB (`azure`-Extension) | Liest und schreibt Parquet direkt auf ADLS, läuft im Prozess, kein Server | – |
| Transformation | dbt-core + dbt-duckdb | SQL-Modelle bronze → silver → gold, Tests, Lineage | `lakehouse/` |
| Orchestrierung | Dagster (+ dagster-dbt) | Ingestion und dbt-Modelle als Assets, Zeitpläne, UI | `dagster/orchestration/` |
| Laufzeit | AKS + offizieller Dagster Helm Chart | Webserver, Daemon (offizielles Image), User-Code + Run-Pods (eigenes Image), PostgreSQL für Metadaten | `Dockerfile`, `deploy/`, `infra/aks/` |

## Datenfluss (Medallion)

```
Quelle ──Ingestion──▶ bronze/ ──dbt──▶ silver/ ──dbt──▶ gold/ ──▶ Analyse
         (Dagster-Asset)        (dbt-Modelle als Dagster-Assets)
```

- **bronze**: Rohdaten genau so, wie sie aus der Quelle kommen. Wird nur angehängt, nie verändert.
- **silver**: bereinigt, korrekte Datentypen, Duplikate entfernt, einheitliche Namen.
- **gold**: aggregierte, fachliche Tabellen (z. B. Kennzahlen pro Tag/Kunde).

Die Schichten sind **Ordner in einem Container**, kein eigener Container pro Schicht. dbt und die Ingestion legen die Ordner beim Schreiben selbst an.

DuckDB ist nur die Rechen-Engine. Die Daten liegen dauerhaft als Parquet im Lake, nicht in einer `.duckdb`-Datei.

## Authentifizierung

Azure trennt zwei Ebenen:

| Ebene | Endpunkt | Wofür | Benötigte Rolle |
|---|---|---|---|
| Control Plane | `management.azure.com` | Ressourcen anlegen/ändern (Terraform) | Owner / Contributor |
| Data Plane | `<account>.dfs.core.windows.net` | Dateien lesen/schreiben (DuckDB, dbt, Dagster) | **Storage Blob Data Contributor** |

Owner auf der Subscription gibt **keinen** Datenzugriff mit dem Azure-AD-Login. Den gibt erst die Rolle *Storage Blob Data Contributor*, die Terraform pro Identität und nur für diesen Storage Account vergibt (`azurerm_role_assignment`).

| Wer | Identität | Wie |
|---|---|---|
| Terraform (lokal) | dein User | `az login` → Azure-CLI-Token |
| DuckDB / dbt (lokal) | dein User | `azure`-Extension mit `credential_chain` → `az login` |
| Dagster (AKS) | Managed Identity `id-dplab-dagster` über **Workload Identity** (ServiceAccount `dagster/dagster-user`) | `credential_chain` mit `CHAIN 'workload_identity'`, Rolle per Terraform in `infra/aks` – kein Secret |

Es werden keine Storage Access Keys in Dateien oder Konfigurationen abgelegt.

## Terraform

- **State:** lokal in `infra/foundation/terraform.tfstate` (kein Backend konfiguriert). Enthält Secrets wie Access Keys und wird **nicht** committet. Später möglich: `azurerm`-Remote-Backend.
- **Eindeutige Namen:** `random_string.suffix` hängt 6 Zeichen an den Storage-Account-Namen an (der muss global in Azure eindeutig sein).
- **Outputs:** `storage_account_name`, `container_name`, `lake_url`.

### Was ins Git gehört

| Committen | Nicht committen (`.gitignore`) |
|---|---|
| `*.tf`, `.terraform.lock.hcl`, `.gitignore` | `*.tfstate*`, `terraform.tfvars`, `.terraform/`, `tfplan` |

## Status

| # | Schritt | Status |
|---|---|---|
| 1 | Terraform: Resource Group, Storage Account, Container | ✅ angewendet |
| 2 | Terraform: Rolle *Storage Blob Data Contributor* für eigenen User | ✅ angewendet |
| 3 | DuckDB ↔ ADLS Verbindungstest (`scripts/test_duckdb_adls.py`) | ✅ erfolgreich |
| 4 | Ingestion von Rohdaten nach `bronze/` (`scripts/ingest_bronze.py`, NYC Taxi) | ✅ 2024-01 geladen |
| 5 | dbt-Projekt (silver, gold) mit dbt-duckdb | ✅ silver + gold (`lakehouse/`), Pipeline: `make all` |
| 6 | Dagster-Assets für Ingestion + dbt (`dagster/orchestration/`), Lineage bronze → silver → gold | ✅ lokal |
| 7 | Dagster auf Kubernetes (Helm), eigene Identität für ADLS (`infra/aks`, `Dockerfile`, `deploy/`) | 🟡 gebaut, noch nicht deployed – siehe `deploy/README.md` |

## Offene Entscheidungen

- ~~Kubernetes-Ziel~~ → AKS (Free Tier, 1× D2as_v4), entschieden.
- ~~Datenquelle für bronze~~ → NYC Taxi (TLC), entschieden.
- **Terraform-State:** lokal lassen oder Remote-Backend in Azure.
