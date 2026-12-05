"""Verbindungstest: DuckDB <-> Azure Data Lake (ADLS Gen2).

Schreibt eine kleine Parquet-Datei nach bronze/_test/ und liest sie zurück.
Anmeldung über dein `az login` (credential_chain), keine Keys.

    uv run python scripts/test_duckdb_adls.py
"""

import duckdb

ACCOUNT = "stdplablake68qugw"
LAKE = f"abfss://lakehouse@{ACCOUNT}.dfs.core.windows.net"
TARGET = f"{LAKE}/bronze/_test/hello.parquet"

con = duckdb.connect()  # In-Memory: keine Datei, nur zum Testen

# 1. Azure-Extension laden (kann abfss:// lesen und schreiben)
con.sql("INSTALL azure; LOAD azure;")

# 2. Anmeldung: credential_chain mit 'cli' = Token aus `az login`
con.sql(f"""
    CREATE SECRET lake (
        TYPE azure,
        PROVIDER credential_chain,
        CHAIN 'cli',
        ACCOUNT_NAME '{ACCOUNT}'
    )
""")

# 3. Schreiben: ein paar Zeilen als Parquet in den Lake
con.sql(f"""
    COPY (
        SELECT i AS id, 'hello lakehouse ' || i AS msg, now() AS created_at
        FROM range(5) t(i)
    ) TO '{TARGET}' (FORMAT parquet)
""")
print(f"✅ geschrieben: {TARGET}")

# 4. Zurücklesen
print(con.sql(f"SELECT * FROM read_parquet('{TARGET}')"))
