-- Gold must not lose or duplicate trips: totals have to match silver.
select g.total, s.total
from (select sum(trips) as total from {{ ref('daily_revenue_by_borough') }}) g,
     (select count(*)   as total from {{ ref('trips') }}) s
where g.total <> s.total
