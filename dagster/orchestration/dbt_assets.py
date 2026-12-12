"""dbt models as Dagster assets.

dagster-dbt reads dbt's manifest.json and creates one asset per model (and an
asset check per test). Dependencies come straight from ref()/source(), so the
dbt lineage IS the Dagster lineage - nothing is declared by hand here.

Asset keys (dagster-dbt defaults):
  source('bronze', 'yellow_trips')    -> bronze/yellow_trips   (= the Python asset in bronze.py)
  model trips  (+schema: silver)      -> silver/trips
  model daily_revenue_by_borough      -> gold/daily_revenue_by_borough
"""

import os
from pathlib import Path
from typing import Any, Mapping, Optional

import dagster as dg
from dagster_dbt import DagsterDbtTranslator, DbtCliResource, DbtProject, dbt_assets

# Repo layout: <root>/dagster/orchestration/dbt_assets.py -> <root>/lakehouse.
# Overridable for other layouts (e.g. in a container).
DBT_PROJECT_DIR = Path(os.getenv("DBT_PROJECT_DIR", Path(__file__).resolve().parents[2] / "lakehouse"))

lakehouse_project = DbtProject(
    project_dir=DBT_PROJECT_DIR,
    profiles_dir=DBT_PROJECT_DIR,  # profiles.yml lives in the project, no secrets in it
)
# In `dagster dev`: run `dbt parse` on load so the manifest is always current.
lakehouse_project.prepare_if_dev()


class LakehouseTranslator(DagsterDbtTranslator):
    """Group dbt assets by layer (silver/gold) instead of one big 'default' group."""

    def get_group_name(self, dbt_resource_props: Mapping[str, Any]) -> Optional[str]:
        return dbt_resource_props["config"].get("schema") or "dbt"


@dbt_assets(
    manifest=lakehouse_project.manifest_path,
    project=lakehouse_project,
    dagster_dbt_translator=LakehouseTranslator(),
)
def lakehouse_dbt_assets(context: dg.AssetExecutionContext, dbt: DbtCliResource):
    # Dagster passes --select for exactly the assets being materialized.
    yield from dbt.cli(["build"], context=context).stream()
