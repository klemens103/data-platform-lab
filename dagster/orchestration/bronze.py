"""Bronze assets: raw NYC TLC data -> ADLS bronze/, unchanged.

The asset keys MUST equal the keys dagster-dbt gives the dbt sources in
lakehouse/models/bronze/_sources.yml: AssetKey([source_name, table_name]),
i.e. bronze/yellow_trips and bronze/zones. That is what links these Python
assets to the dbt models downstream in the lineage graph.
"""

import dagster as dg

from .lake import LAKE_ROOT, connect 

SOURCE = "https://d37ci6vzurychx.cloudfront.net"


class YellowTripsConfig(dg.Config):
    month: str = "2024-01"  # YYYY-MM


@dg.asset(
    key=["bronze", "yellow_trips"],
    group_name="bronze",
    kinds={"python", "duckdb", "azure"},
    description="Yellow cab trips from NYC TLC, raw, partitioned by year=/month= in ADLS.",
)
def bronze_yellow_trips(context: dg.AssetExecutionContext, config: YellowTripsConfig) -> dg.MaterializeResult:
    year, month = map(int, config.month.split("-"))
    src = f"{SOURCE}/trip-data/yellow_tripdata_{year}-{month:02d}.parquet"
    dst = f"{LAKE_ROOT}/bronze/nyc_taxi/yellow_trips/year={year}/month={month:02d}/data.parquet"

    con = connect()
    con.sql(f"""
        COPY (
            SELECT *, current_timestamp AS _ingested_at, '{src}' AS _source
            FROM read_parquet('{src}')
        ) TO '{dst}' (FORMAT parquet, COMPRESSION zstd)
    """)
    rows = con.sql(f"SELECT count(*) FROM read_parquet('{dst}')").fetchall()[0][0]
    context.log.info(f"{rows:,} rows -> {dst}")
    return dg.MaterializeResult(
        metadata={"rows": rows, "month": config.month, "path": dg.MetadataValue.path(dst), "source": dg.MetadataValue.url(src)}
    )


@dg.asset(
    key=["bronze", "zones"],
    group_name="bronze",
    kinds={"python", "duckdb", "azure"},
    description="Taxi zone lookup (LocationID -> borough/zone), raw.",
)
def bronze_zones(context: dg.AssetExecutionContext) -> dg.MaterializeResult:
    src = f"{SOURCE}/misc/taxi_zone_lookup.csv"
    dst = f"{LAKE_ROOT}/bronze/nyc_taxi/zones/data.parquet"

    con = connect()
    con.sql(f"""
        COPY (
            SELECT *, current_timestamp AS _ingested_at, '{src}' AS _source
            FROM read_csv('{src}', header = true)
        ) TO '{dst}' (FORMAT parquet)
    """)
    rows = con.sql(f"SELECT count(*) FROM read_parquet('{dst}')").fetchall()[0][0]
    context.log.info(f"{rows:,} rows -> {dst}")
    return dg.MaterializeResult(
        metadata={"rows": rows, "path": dg.MetadataValue.path(dst), "source": dg.MetadataValue.url(src)}
    )
