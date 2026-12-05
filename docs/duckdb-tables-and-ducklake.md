# DuckDB im Lakehouse: Parquet, `.duckdb`-Dateien und DuckLake

Wie bekommen wir **persistente Tabellen** in unseren Lake (ADLS Gen2), wenn DuckDB nur eine Engine im Prozess ist? Die Antwort in drei Schritten: Parquet, `.duckdb`-Datei hin- und herkopieren, DuckLake.

---

## 1. DuckDB als reine Processing Engine für Parquet-Dateien

DuckDB läuft **in-memory** im Python-Prozess (Mac, später K8s-Pod). Es hält keine Daten dauerhaft. Die Daten liegen als **Parquet-Dateien in ADLS**.

```
          Rechnen                              Speicher
 ┌─────────────────────────┐          ┌──────────────────────────┐
 │ DuckDB (in-memory)       │  HTTPS   │ Azure Data Lake           │
 │ - läuft im Prozess       │ ◀──────▶ │ lakehouse/                │
 │ - startet bei Bedarf     │          │  ├── bronze/trips/*.parquet│
 │ - hält keine Daten       │          │  ├── silver/…             │
 │ - wegwerfbar             │          │  └── gold/…               │
 └─────────────────────────┘          └──────────────────────────┘
```

```python
import duckdb

con = duckdb.connect()   # in-memory
con.sql("INSTALL azure; LOAD azure;")
con.sql("""CREATE SECRET lake (TYPE azure, PROVIDER credential_chain,
           CHAIN 'cli', ACCOUNT_NAME 'stdplablake68qugw')""")

# lesen
con.sql("SELECT * FROM read_parquet('abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/bronze/trips/*.parquet')")

# schreiben
con.sql("COPY (SELECT …) TO 'abfss://lakehouse@…/silver/trips.parquet' (FORMAT parquet)")
```

DuckDB liest dabei nur die Teile der Dateien, die die Abfrage braucht (Parquet-Footer, benötigte Spalten und Blöcke per HTTP-Range-Request).

### Was ist hier eine „Tabelle“?

Nur **ein Ordner mit Parquet-Dateien**. Es gibt keinen Katalog: DuckDB weiß nicht von selbst, dass `trips` existiert. Man gibt den Pfad an oder legt eine View an:

```python
con.sql("CREATE VIEW trips AS SELECT * FROM read_parquet('abfss://…/bronze/trips/*.parquet')")
```

### Und `CREATE TABLE`?

| Verbindung | `CREATE TABLE trips AS …` landet in | Persistiert? |
|---|---|---|
| `duckdb.connect()` | RAM | ❌ weg, wenn der Prozess endet |
| `duckdb.connect("lakehouse.duckdb")` | lokaler Datei | ✅ aber nur lokal, nicht im Lake |

Eine `.duckdb`-Datei **direkt in ADLS** kann DuckDB nur **lesend** anhängen (`ATTACH … (READ_ONLY)`), nicht beschreibbar öffnen.

**Grenzen von reinem Parquet:**
- kein `UPDATE` / `DELETE`, nur komplett neu schreiben
- keine Transaktionen: ein Absturz beim Schreiben kann halbe Dateien hinterlassen
- keine Versionen / Time Travel
- kein Katalog: Tabellen = Pfade

---

## 2. Idee: `.duckdb`-Datei herunterladen, ändern, wieder hochladen

```python
# 1. herunterladen
#    az storage blob download … --name lakehouse.duckdb --file lakehouse.duckdb

# 2. lokal öffnen und ändern
con = duckdb.connect("lakehouse.duckdb")
con.sql("CREATE TABLE trips AS SELECT …")
con.close()

# 3. wieder hochladen
#    az storage blob upload … --name lakehouse.duckdb --file lakehouse.duckdb --overwrite
```

**Das funktioniert technisch.** Für einen einzelnen Nutzer mit kleinen Daten ist es ein legitimes Muster. Für eine Datenplattform hat es aber grundlegende Probleme:

| Problem | Warum |
|---|---|
| **Concurrency** | Mehrere Schreiber überschreiben sich gegenseitig (siehe Abschnitt 3) |
| **Ganze Datei bewegen** | Die Datei enthält *alle* Tabellen. Eine kleine Änderung bedeutet die ganze DB runter und wieder hoch (50 GB → jedes Mal 50 GB). |
| **Absturz = Verlust** | Stirbt der Prozess vor dem Upload, sind alle Änderungen weg. Stirbt er *während* des Uploads, liegt evtl. eine kaputte Datei im Lake. |
| **Geschlossenes Format** | `.duckdb` kann nur DuckDB lesen. Parquet lesen Spark, Power BI, pandas, Polars, Snowflake, Databricks. Ein Lakehouse soll Daten **offen** halten. |

---

## 3. Das Concurrency-Problem

Lokal schützt DuckDB eine `.duckdb`-Datei mit einer **Dateisperre**: Nur ein Prozess darf schreiben. Diese Sperre gilt aber **nur auf einem Rechner**. Zwischen mehreren Kubernetes-Pods gibt es keine gemeinsame Sperre.

In Kubernetes startet Dagster jeden Run in einem **eigenen Pod**, und Runs laufen oft **parallel**:

```
10:00  Pod A (dbt run --select trips)   lädt lakehouse.duckdb herunter
10:01  Pod B (dbt run --select zones)   lädt lakehouse.duckdb herunter
10:05  Pod A schreibt Tabelle "trips"   lädt hoch
10:06  Pod B schreibt Tabelle "zones"   lädt hoch  ← überschreibt A
       → "trips" ist verloren, ohne Fehlermeldung ("last write wins")
```

Jeder Pod hat seine **eigene Kopie** der Datenbank. Keiner weiß vom anderen. Es fehlt eine **zentrale Stelle**, die koordiniert, wer gerade was ändert.

---

## 4. DuckLake: die Lösung

DuckLake teilt die Datenbank in zwei Teile:

```
                         DuckLake
          ┌─────────────────┴──────────────────┐
   Katalog (Metadaten)                     Daten
   - welche Tabellen gibt es               Parquet-Dateien in ADLS
   - welche Parquet-Dateien gehören dazu   abfss://lakehouse@…/
   - Schema, Versionen, Snapshots          (offen, jede Engine kann lesen)
   - Transaktionen                         
          │
   eine SQL-Datenbank:
   - DuckDB-Datei   → nur 1 Schreiber (lokal)
   - SQLite         → nur 1 Schreiber (lokal)
   - PostgreSQL     → viele Schreiber gleichzeitig ✅
```

```sql
INSTALL ducklake;
ATTACH 'ducklake:postgres:host=… dbname=ducklake' AS lake
  (DATA_PATH 'abfss://lakehouse@stdplablake68qugw.dfs.core.windows.net/');
USE lake;

CREATE TABLE trips AS SELECT …;           -- Daten → Parquet in ADLS, Metadaten → Postgres
UPDATE trips SET … WHERE …;               -- geht jetzt
DELETE FROM trips WHERE …;                -- geht jetzt
SELECT * FROM trips AT (VERSION => 3);    -- Time Travel
```

Die DuckDB, die rechnet, bleibt **in-memory und wegwerfbar**. Der gesamte Zustand liegt in Postgres (Metadaten) und ADLS (Daten).

### Wie DuckLake das Concurrency-Problem löst

Ja, genau dafür ist der **Postgres-Katalog** da:

```
   Pod A (DuckDB in-memory)        Pod B (DuckDB in-memory)
          │                                │
          │  ATTACH ducklake:postgres:…    │  ATTACH ducklake:postgres:…
          ▼                                ▼
   ┌──────────────────────────────────────────────┐
   │ PostgreSQL – Katalog (EINE zentrale Wahrheit) │
   │ Transaktionen + Sperren                        │
   └──────────────────────────────────────────────┘
          │                                │
          ▼ schreibt neue Parquet-Dateien  ▼
   ┌──────────────────────────────────────────────┐
   │ ADLS: lakehouse/…/*.parquet                    │
   └──────────────────────────────────────────────┘
```

Ablauf eines Schreibvorgangs:
1. Der Pod schreibt **neue** Parquet-Dateien nach ADLS. Bestehende Dateien werden nie überschrieben, also kein Konflikt auf Dateiebene.
2. Dann trägt er in **einer Postgres-Transaktion** ein: „Tabelle `trips` besteht ab Version 7 aus diesen Dateien.“
3. Erst nach diesem Commit sehen andere die neuen Daten. Das ist **atomar**: ganz oder gar nicht. Stirbt der Pod vor dem Commit, bleiben nur unbenutzte Dateien liegen, die Tabelle ist unverändert.

Was bei parallelen Pods passiert:

| Situation | Ergebnis |
|---|---|
| Pod A schreibt `trips`, Pod B schreibt `zones` | ✅ beide erfolgreich, unabhängige Änderungen |
| Pod A und Pod B **lesen** gleichzeitig | ✅ jeder sieht einen konsistenten Snapshot |
| Pod A und Pod B ändern **dieselbe** Tabelle gleichzeitig | ⚠️ Konflikt wird **erkannt**: einer committet, der andere bekommt einen Fehler und muss neu versuchen. Kein stilles Überschreiben. |

> Mit einem **DuckDB- oder SQLite-Katalog** wäre das Problem *nicht* gelöst. Das ist wieder eine Datei auf einem Rechner. Für mehrere Pods braucht es einen **Katalog-Server**, auf den alle zugreifen: Postgres (oder MySQL).

### Voraussetzungen in Kubernetes

- Alle Pods erreichen **dieselbe Postgres-Datenbank** (Dagster braucht in K8s sowieso ein Postgres für seine Run-Historie; eine eigene Datenbank `ducklake` darin kann der Katalog sein).
- Alle Pods haben **Datenzugriff auf ADLS** (eigene Identität + Rolle *Storage Blob Data Contributor*).

---

## Vergleich

| | 1. Parquet + DuckDB in-memory | 2. `.duckdb`-Datei kopieren | 4. DuckLake (Postgres-Katalog) |
|---|---|---|---|
| Echte Tabellen, Katalog | ❌ nur Pfade/Views | ✅ | ✅ |
| `UPDATE` / `DELETE` | ❌ | ✅ | ✅ |
| Transaktionen / atomar | ❌ | ❌ (Upload kann scheitern) | ✅ |
| Mehrere Pods gleichzeitig | ⚠️ nur wenn sie verschiedene Dateien schreiben | ❌ last write wins | ✅ |
| Änderung schreiben | neue Dateien | ganze DB hoch/runter | neue Dateien + Metadaten |
| Andere Engines können Daten lesen | ✅ Parquet | ❌ nur DuckDB | ✅ Parquet |
| Zusätzliche Infrastruktur | keine | keine | Postgres |

## Plan für dieses Repo

1. **bronze**: reine Parquet-Dateien (Rohdaten, nur anhängen) – Variante 1.
2. **dbt silver/gold**: zuerst mit `materialized='external'` als Parquet – Variante 1.
3. Danach Umstieg silver/gold auf **DuckLake**: erst mit lokalem Katalog (DuckDB-Datei) zum Lernen, dann mit **Postgres in Kubernetes** für parallele Dagster-Runs.

> Noch nicht getestet: DuckLake mit `abfss://` als `DATA_PATH` in diesem Setup. Wird beim Umstieg als Erstes geprüft.
