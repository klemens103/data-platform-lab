select
    "LocationID"::integer as location_id,
    "Borough"             as borough,
    "Zone"                as zone,
    service_zone
from {{ source('bronze', 'zones') }}
