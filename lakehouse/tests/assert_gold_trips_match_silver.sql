-- Attach this check to the gold asset in Dagster (it reads silver AND gold,
-- so dagster-dbt needs to be told which asset it belongs to).
{{ config(meta={'dagster': {'ref': {'name': 'daily_revenue_by_borough'}}}) }}

-- Gold must not lose or duplicate trips: totals have to match silver.
select g.total, s.total
from (select sum(trips) as total from {{ ref('daily_revenue_by_borough') }}) g,
     (select count(*)   as total from {{ ref('trips') }}) s
where g.total <> s.total
