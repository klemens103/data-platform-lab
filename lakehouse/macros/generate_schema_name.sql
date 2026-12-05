{# Use "+schema: silver" as-is (dbt's default would make it "main_silver"). #}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {{ custom_schema_name | trim if custom_schema_name else target.schema }}
{%- endmacro %}
