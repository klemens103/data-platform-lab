"""Entry point: `dagster dev` loads `orchestration.definitions` (see pyproject.toml)."""

import dagster as dg
from dagster_dbt import DbtCliResource

from .bronze import bronze_yellow_trips, bronze_zones
from .dbt_assets import lakehouse_dbt_assets, lakehouse_project

all_assets_job = dg.define_asset_job(
    name="lakehouse_full_refresh",
    selection=dg.AssetSelection.all(),
    description="bronze -> silver -> gold",
)

defs = dg.Definitions(
    assets=[bronze_yellow_trips, bronze_zones, lakehouse_dbt_assets],
    jobs=[all_assets_job],
    resources={"dbt": DbtCliResource(project_dir=lakehouse_project)},
)
