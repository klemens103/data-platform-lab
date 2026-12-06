-- Grain check: exactly one row per (trip_date, borough). Returns offending rows.
select trip_date, borough, count(*) as n
from {{ ref('daily_revenue_by_borough') }}
group by all
having count(*) > 1
