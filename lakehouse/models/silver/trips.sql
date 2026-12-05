-- Cleaned yellow cab trips: consistent names, proper types, invalid rows removed.
with source as (
    select * from {{ source('bronze', 'yellow_trips') }}
),

renamed as (
    select
        "VendorID"::integer             as vendor_id,
        tpep_pickup_datetime            as pickup_at,
        tpep_dropoff_datetime           as dropoff_at,
        passenger_count::integer        as passenger_count,
        trip_distance                   as trip_distance_miles,
        "RatecodeID"::integer           as rate_code_id,
        "PULocationID"                  as pickup_location_id,
        "DOLocationID"                  as dropoff_location_id,
        payment_type::integer           as payment_type,
        fare_amount,
        tip_amount,
        tolls_amount,
        total_amount,
        congestion_surcharge,
        "Airport_fee"                   as airport_fee,
        year::integer                   as source_year,
        month::integer                  as source_month,
        _ingested_at
    from source
)

select *
from renamed
where
    -- trip must start inside the file's month (raw files contain stray dates)
    year(pickup_at) = source_year
    and month(pickup_at) = source_month
    and dropoff_at > pickup_at
    and trip_distance_miles > 0
    and fare_amount >= 0
    and total_amount >= 0
