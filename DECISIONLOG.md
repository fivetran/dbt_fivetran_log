# Decision Log
In creating this package, which is meant for a wide range of use cases, we had to take opinionated stances on a few different questions we came across during development. We've consolidated significant choices we made here, and will continue to update as the package evolves.

## Usage Cost vs Credits Used Sources
This package takes into consideration that the Fivetran pricing model has adjusted over the years. In particular, this package considers the old credit model (captured within the `credits_used` source) and the newer usage model (captured within the `usage_cost` source). By default, this package will dynamically check the mentioned sources in your destination and generate the respective staging models if the source is found. If the source is not found, the package will create a single row of null records in order to imitate the schema structure and ensure downstream transformations succeed. See the [does_table_exist()](macros/does_table_exist.sql) macro for more information on this dynamic functionality.

The below variables control the respective behaviors and may be overridden if desired. If overridden and configured to `false`, the models will still be materialized, but it will return no rows. This ensures the package does not generate records from the source, but still materializes the schema to ensure there is no run failure. The intention is that these variables are not needed to be configured, but if necessary they are available.

```yml
vars:
  fivetran_platform__usage_pricing: true ## Dynamically checks the source at runtime to set as either true or false. May be overridden using this variable if desired.
  fivetran_platform__credits_pricing: false ## Dynamically checks the source at runtime to set as either true or false. May be overridden using this variable if desired.
```

## Transformation Runs
Not all customers have the `transformation_runs` source table, particularly if they are not using Fivetran Transformations. Therefore, we leverage `fivetran_platform_using_transformations` variable, which automatically checks for the table. If the table exists, the variable is set to True, which then persists the `transformation_runs` source table and related models and downstream fields. If the table doesn't exist, the staging `stg_fivetran_platform__transformation_runs` model persists as an empty model and the downstream `paid_model_runs`, `free_model_runs`, and `total_model_runs` fields in `fivetran_platform__usage_history` are null.

Setting the variable explicitly overrides the runtime check. If you set `fivetran_platform_using_transformations` to `true`, the `transformation_runs` table must exist in your schema. In the case you have the `transformation_runs` source table but still wish to disable it to prevent it from being populated in the package, you may set `fivetran_platform_using_transformations` to False in your project.yml:

```yml
vars:
  fivetran_platform_using_transformations: false ## Dynamically checks the source at runtime to set as either true or false. May be overridden using this variable if desired.
```

The `fivetran_platform__transformation_run_log` model is the exception to the runtime check. Where the staging model has no fixed default and falls back to `does_table_exist('transformation_runs')`, this model defaults to `false` outright and only builds when you explicitly set `fivetran_platform_using_transformations` to `true`. Quickstart sets this for you when the `transformation_runs` table is present in your schema. We chose an explicit opt-in here because the model reads transformation events from the `log` table, which are only present for accounts actively running Fivetran Transformations, so the presence of the `transformation_runs` table alone is not a reliable signal that the model returns useful rows.

We plan to remove the `does_table_exist()` runtime check in a future release so that every source-enablement variable has a fixed default. This affects the three variables that currently fall back to the check when unset: `fivetran_platform_using_transformations`, `fivetran_platform__usage_pricing`, and `fivetran_platform__credits_pricing`. To avoid a change in behavior when that release ships, set the variables you rely on explicitly in your root `dbt_project.yml` rather than depending on the runtime check.

## Records without a `connection_id` in `fivetran_platform__mar_table_history`
Some records in the `fivetran_platform__mar_table_history` model may lack an associated `connection_id`. This can occur for a few reasons. For example, the record may originate from a deleted connection or from HVR sources that do not populate this field.

Previously, we excluded these records under the assumption that they were erroneous. However, we've found cases where these rows provide valuable context, particularly for tracking metadata activity from legacy or nonstandard sources and now include them in the model. While this change will increase the number of rows returned, the added visibility supports more complete auditing and analysis.

## Connection recovery in `fivetran_platform__transformation_run_log`
The `connection_ids` and `connection_names` fields are primarily derived from the `schedule.integrations` array in the run log. This array is only populated for integrated schedules, so the majority of transformation runs (custom and cron schedules) leave it empty.

For Quickstart transformations (`project_type = 'QUICKSTART'`), the `job_name` in `transformation_runs` reliably follows the `<connector type>/<connection name>` format. When `schedule.integrations` is empty, we recover the single connection by parsing the connection name from `job_name` and matching it to a connection in the same destination. This is a best-effort, single-connection recovery: Quickstart runs that target multiple connections always populate `schedule.integrations`, so they are unaffected. We scope the fallback to Quickstart transformations only. Transformations from self-managed dbt projects (such as `project_type = 'DBT_CORE'`) use job names you define, which do not follow this format.

## Redshift connection limit in `fivetran_platform__transformation_run_log`
The `connection_ids` and `connection_names` fields are derived by unnesting the `schedule.integrations` array from the run log. Most warehouses use a native lateral-unnest function with no cap, but Redshift has no such primitive, so the `fivetran_log_connection_ids_unnested` macro iterates the array indices with a generated numbers table that produces `0-99` — capping connections per transformation job at **100 on Redshift only**. A job referencing more than 100 connections has the overflow silently dropped (the run still appears, just with an incomplete connection list). We chose 100 as this should leave comfortable headroom.

## Truncated run logs on Redshift in `fivetran_platform__transformation_run_log`
Redshift limits a `varchar` value to 65,535 bytes. When a transformation run writes a longer log, `message_data` is cut off at that limit and is no longer valid JSON. These JSONs are read as null to prevent the model from failing.

For these runs, `log_id`, `full_run_log` (cut off), and `transformation_status` are populated, and `transformation_status` comes from the log event type. Fields that come from the JSON, such as `transformation_id`, `transformation_name`, `started_at`, `ended_at`, and the model run counts, are null. The connection and destination fields are also null, because the `transformation_id` is needed to look them up. Anything after the cut is missing from the source table and also returns null.

## Null `started_at` for older transformation runs
The `started_at` and `ended_at` fields in `fivetran_platform__transformation_run_log` are parsed from the top-level `startTime` and `endTime` keys in the run log. Older transformation run events do not include these top-level keys; instead, the timestamps are nested under `result.stepResults[0]`. For those older runs, `started_at` (and therefore `duration`) may be null, even though the run did capture a start time. We have chosen not to address this for now, since it only affects older/stale data.

## Severity values in `fivetran_platform__connection_errors_and_warnings`
The `fivetran_platform__connection_errors_and_warnings` model unions error and warning events from two sources: the `log` table (standard connections) and the `connector_sdk_log` table (Connector SDK connections). We keep every severity level except `INFO`, `DEBUG`, and `FINE`, rather than listing the levels to keep, so a new level the source adds still comes through. Both sources report `WARNING` and `SEVERE`, while `ERROR` and `CRITICAL` are reported only by the `connector_sdk_log` source. We pass each source's `severity_level` through as its raw value rather than normalizing or remapping it, so each event reflects exactly what its source reported. The `is_custom_connector` boolean column identifies which source a row came from: `false` for the `log` table and `true` for the `connector_sdk_log` table.

We exclude events that are not attributable to a connection (where `connection_id` is null). The `log` table records some warning- and error-level events that are not connector events — for example, the dbt run output of a transformation job — and these carry no `connection_id`. The goal is for customers to monitor the severity of warnings and errors raised by their connectors, not warnings raised by the transformation jobs recorded in the log, so we require a non-null `connection_id` in both sources.

## Resolving connection names in `fivetran_platform__audit_trail_enriched`
The `audit_trail` source identifies connections by `connection_id`, but `stg_fivetran_platform__connection` is unique on `(connection_name, destination_id)`, so one `connection_id` can span multiple rows (e.g. after a rename or move). We deduplicate the connection lookup to the active, most recently set up record per `connection_id` to avoid fanning out audit events. A connection therefore resolves to its current name; no history is lost, as renames are still captured in `old_values`/`new_values`.

## Variable materialization of `stg_fivetran_platform__log`
Staging models in this package are materialized as views. `stg_fivetran_platform__log` is the exception: it materializes as a table when you set `fivetran_platform_log_start_date`, and stays a view when the variable is unset.

The start date filter is applied at the end of the staging model, after the column transformations. As a view, that filter is inlined into each downstream model at run time, so every end model still scans the full log history and the variable saves nothing. A table applies the filter once and persists only the narrowed window. We keep the materialization conditional so users who do not limit the scan window avoid the added storage and build time.

Because the table reflects whichever start date was in effect when it was last built, run `dbt run --full-refresh` after setting or changing the variable.

## `rows_extracted` attribution in `fivetran_platform__audit_table`
When a sync writes a table in several write cycles, `records_extracted` events don't map to a single cycle. The `rows_extracted` total for the sync is correct, but the split across cycle rows is approximate, and `write_to_table_end` may come before `write_to_table_start` on those rows.

The same limit applies when a connection has tables with the same name in different schemas. Write events don't record a schema, so we can't tell which write cycle belongs to which schema. Each schema gets its own row with correct row counts, but the schemas share the same `write_to_table_start` and `write_to_table_end` values.
