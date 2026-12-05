{# Where `materialized: external` writes: <lake>/<layer>/<model>.parquet
   e.g. abfss://lakehouse@…/silver/trips.parquet
   (overrides dbt-duckdb's default, which puts every model in the lake root) #}
{%- macro external_location(relation, config) -%}
    {%- set format = config.get('format', 'parquet') -%}
    {{- adapter.external_root() }}/{{ relation.schema }}/{{ relation.identifier }}.{{ format }}
{%- endmacro -%}
