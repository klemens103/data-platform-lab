"""Shared lake settings + DuckDB connection (in-memory, Azure login via credential chain).

Same env vars and defaults as lakehouse/profiles.yml, so Python assets and dbt
always point at the same storage account.
"""

import os

import duckdb

ACCOUNT = os.getenv("LAKE_STORAGE_ACCOUNT", "stdplablake68qugw")
CHAIN = os.getenv("AZURE_CREDENTIAL_CHAIN", "cli")
LAKE_ROOT = f"abfss://lakehouse@{ACCOUNT}.dfs.core.windows.net"


def connect() -> duckdb.DuckDBPyConnection:
    """Fresh in-memory DuckDB with azure + httpfs and the lake secret."""
    con = duckdb.connect()
    con.sql("INSTALL azure; LOAD azure; INSTALL httpfs; LOAD httpfs;")
    con.sql(f"""
        CREATE SECRET lake (
            TYPE azure,
            PROVIDER credential_chain,
            CHAIN '{CHAIN}',
            ACCOUNT_NAME '{ACCOUNT}'
        )
    """)
    return con
