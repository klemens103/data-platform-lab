"""Ingestion: NYC-Taxi-Rohdaten -> bronze/ in ADLS.

Liest direkt von der öffentlichen NYC-TLC-Quelle (HTTPS) und schreibt
unverändert als Parquet in den Lake. Die Daten laufen durch DuckDB,
werden aber nicht lokal gespeichert.

    uv run python scripts/ingest_bronze.py              # 2024-01
    uv run python scripts/ingest_bronze.py 2024-02      # anderer Monat

Später wird daraus ein Dagster-Asset.
"""

import sys

import duckdb

ACCOUNT = "stdplablake68qugw"
LAKE = f"abfss://lakehouse@{ACCOUNT}.dfs.core.windows.net"
SOURCE = "https://d37ci6vzurychx.cloudfront.net"


def connect() -> duckdb.DuckDBPyConnection:
    con = duckdb.connect()  # in-memory
    con.sql("INSTALL azure; LOAD azure; INSTALL httpfs; LOAD httpfs;")
    con.sql(f"""
        CREATE SECRET lake (
            TYPE azure,
            PROVIDER credential_chain,
            CHAIN 'cli',
            ACCOUNT_NAME '{ACCOUNT}'
        )
    """)
    return con


def ingest_yellow_trips(con: duckdb.DuckDBPyConnection, year: int, month: int) -> None:
    src = f"{SOURCE}/trip-data/yellow_tripdata_{year}-{month:02d}.parquet"
    # Hive-Partitionierung: year=/month= im Pfad -> später gezielt lesbar
    dst = f"{LAKE}/bronze/nyc_taxi/yellow_trips/year={year}/month={month:02d}/data.parquet"
    con.sql(f"""
        COPY (
            SELECT *, current_timestamp AS _ingested_at, '{src}' AS _source
            FROM read_parquet('{src}')
        ) TO '{dst}' (FORMAT parquet, COMPRESSION zstd)
    """)
    n = con.sql(f"SELECT count(*) FROM read_parquet('{dst}')").fetchall()[0][0]
    print(f"✅ yellow_trips {year}-{month:02d}: {n:,} Zeilen -> {dst}")


def ingest_zones(con: duckdb.DuckDBPyConnection) -> None:
    src = f"{SOURCE}/misc/taxi_zone_lookup.csv"
    dst = f"{LAKE}/bronze/nyc_taxi/zones/data.parquet"
    con.sql(f"""
        COPY (
            SELECT *, current_timestamp AS _ingested_at, '{src}' AS _source
            FROM read_csv('{src}', header = true)
        ) TO '{dst}' (FORMAT parquet)
    """)
    n = con.sql(f"SELECT count(*) FROM read_parquet('{dst}')").fetchall()[0][0]
    print(f"✅ zones: {n:,} Zeilen -> {dst}")


if __name__ == "__main__":
    year, month = map(int, (sys.argv[1] if len(sys.argv) > 1 else "2024-01").split("-"))
    con = connect()
    ingest_zones(con)
    ingest_yellow_trips(con, year, month)
