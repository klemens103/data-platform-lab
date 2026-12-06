-- Gold: trips and revenue per day and pickup borough.
with trips as (
    select * from {{ ref('trips') }}
),

zones as (
    select * from {{ ref('zones') }}
)

select
    cast(t.pickup_at as date)                                       as trip_date,
    coalesce(z.borough, 'Unknown')                                  as borough,
    count(*)                                                        as trips,
    sum(t.passenger_count)                                          as passengers,
    round(sum(t.trip_distance_miles), 2)                            as distance_miles,
    round(sum(t.fare_amount), 2)                                    as fare_revenue,
    round(sum(t.tip_amount), 2)                                     as tip_revenue,
    round(sum(t.total_amount), 2)                                   as total_revenue,
    round(avg(t.total_amount), 2)                                   as avg_revenue_per_trip,
    round(100 * sum(t.tip_amount) / nullif(sum(t.fare_amount), 0), 2) as tip_pct_of_fare
from trips t
left join zones z
    on t.pickup_location_id = z.location_id
group by all
order by trip_date, borough
