with base as (

    select * 
    from {{ ref('stg_fivetran_platform__incremental_mar_tmp') }}
),

fields as (
    select
        {{
            fivetran_utils.fill_staging_columns(
                source_columns=adapter.get_columns_in_relation(ref('stg_fivetran_platform__incremental_mar_tmp')),
                staging_columns=get_incremental_mar_columns()
            )
        }}
    from base
),

transformed as (

    select
        {{ fivetran_log.coalesce_cast(['connection_name', 'connector_name', 'connector_id'], dbt.type_string()) }} as connection_name,
        destination_id,
        free_type,
        cast(measured_date as {{ dbt.type_timestamp() }}) as measured_date,
        schema_name,
        sync_type,
        table_name,
        updated_at,
        _fivetran_synced,
        incremental_rows
    from fields
),

-- The source may hold more than one record per measurement when the connection's
-- primary key changed and a re-sync reloaded history. Keep the most recently synced.
deduped as (

    select
        *,
        row_number() over (
            partition by
                connection_name,
                destination_id,
                schema_name,
                table_name,
                measured_date,
                free_type,
                sync_type
            order by _fivetran_synced desc
        ) as row_num
    from transformed
),

final as (

    select
        connection_name,
        destination_id,
        free_type,
        measured_date,
        schema_name,
        sync_type,
        table_name,
        updated_at,
        _fivetran_synced,
        incremental_rows
    from deduped
    where row_num = 1
)

select *
from final