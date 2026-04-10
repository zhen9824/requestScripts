create or replace table sandbox.dev_zhuang_dbt_public.bin_mig_pop as (
with coastal_migration_phase1_population as(
select distinct 
    cohort,
    TO_VARCHAR(CAST(DAVEUSERID as INTEGER)) as daveuserid,
    user_label,
    user_migrated_flag,
    opt_in_flag
from "SANDBOX"."DEV_ZHUANG_DBT_PUBLIC"."LAUNCHDARKLYCOASTALPHASE120260330"
order by 1,3,4
),
user_last_login AS (
--last time a user was given a refresh token which (lasts 10 minutes) needed to log into app via methods like otl, biometrics etc
    SELECT 
        refresh_token.user_id,
        MAX(COALESCE(TO_TIMESTAMP(refresh_token_usage.last_used),refresh_token_usage.created,refresh_token.created)) AS last_app_login
    FROM dave.sombra.refresh_token
    LEFT JOIN dave.sombra.refresh_token_usage ON refresh_token_usage.refresh_token_id = refresh_token.id
    GROUP BY 1
),
disbursement_transactions as(
select
    user_id as daveuserid,
    min(disbursement_ts_pst) as first_ec_ts,
    max(disbursement_ts_pst) as last_ec_ts
from ANALYTIC_DB.DBT_marts.disbursements
where PRODUCT in ('Extra Cash','Legacy Advances')
and DISBURSEMENT_DS_PST <= CURRENT_DATE() - 1
group by 1
),
dda_most_recent_transactions as (
-- for checking account 
select distinct
user_id,
TRANSACTION_TS as most_recent_transaction_ts,
DESCRIPTION as most_recent_transaction_description,
EXTERNAL_CODE as most_recent_transaction_code
from ANALYTIC_DB.DBT_MARTS.FCT_TRANSACTIONS
where DESCRIPTION != 'Inactivity Fee'  -- exclude inactivity fee transaction as meaningful transactions
and transaction_status = 'settled'
qualify row_number() over (partition by user_id order by TRANSACTION_TS desc) = 1  -- most_recent_transaction_ts
union all 
-- for goal account
select distinct 
user_id,
TRANSFER_CREATED_TS as most_recent_transaction_ts,
TRANSFER_CODE as most_recent_transaction_description,
TRANSFER_CODE as most_recent_transaction_code
from ANALYTIC_DB.DBT_marts.fct_goal_transfers
where transfer_code not in ('manual_allocation')-- exclude inactivity fee
qualify row_number() over (partition by user_id order by TRANSFER_CREATED_TS desc) = 1  -- most_recent_transaction_t
),
dda_transactions_combined as(
select *
from dda_most_recent_transactions
qualify row_number() over (partition by user_id order by most_recent_transaction_ts desc) = 1
),
pv_date as(
select 
    user_id,
    pv_ts
from ANALYTIC_DB.DBT_marts.new_user_reattribution 
qualify row_number() over (partition by user_id order by pv_ts asc) = 1  -- earliest pv ts
),
num_advances as(
select 
    user_id,
    ith_advance_taken
from ANALYTIC_DB.DBT_marts.disbursements
qualify row_number() over (partition by user_id order by disbursement_ts_pst desc) = 1  -- get total number of advances taken using the latest adv taken 
)select 
    base.*,
   ull.last_app_login,
    ec_t.first_ec_ts,
    ec_t.last_ec_ts,
    dda_t.most_recent_transaction_ts,
    greatest_ignore_nulls(ec_t.last_ec_ts, dda_t.most_recent_transaction_ts) as last_transaction_ts,
    case 
        when greatest_ignore_nulls(ec_t.last_ec_ts, dda_t.most_recent_transaction_ts) = ec_t.last_ec_ts then 'EC'
        when greatest_ignore_nulls(ec_t.last_ec_ts, dda_t.most_recent_transaction_ts) = dda_t.most_recent_transaction_ts  then 'Banking'
        else 'None'
    end as last_transaction_type,
    date(pvd.pv_ts) as pv_date,
    date(ec_t.first_ec_ts) as first_ec_date,
    nadv.ith_advance_taken as num_ec_taken
from coastal_migration_phase1_population as base
left join disbursement_transactions as ec_t
    on base.daveuserid = ec_t.daveuserid
left join dda_transactions_combined as dda_t
    on base.daveuserid = dda_t.user_id
left join pv_date as pvd
    on base.daveuserid = pvd.user_id
left join num_advances as nadv
    on base.daveuserid = nadv.user_id
left join user_last_login as ull
    on base.daveuserid = ull.user_id
)
