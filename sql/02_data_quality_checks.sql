-- 02_data_quality_checks.sql
-- data quality checks on the raw data before cleaning
-- every cleaning rule in 03_cleaning.sql comes from a finding here
-- 0 scope | 1 missing values | 2 invalid numbers | 3 duplicates | 4 category values
-- 5 date formats | 6 outliers | 7 business rules | 8 job title spellings


-- 0a. which years to use: loans per issue year and % that have finished
-- default can only be measured on finished loans (fully paid or charged off)
select
  right(issue_d, 4) as issue_year,
  count(*) as loans,
  sum(case when loan_status like '%Fully Paid' or loan_status like '%Charged Off' or loan_status = 'Default'
      then 1 else 0 end) as resolved_loans,
  round(100.0 * sum(case when loan_status like '%Fully Paid' or loan_status like '%Charged Off' or loan_status = 'Default'
      then 1 else 0 end) / count(*), 1) as pct_resolved
from staging.loans_raw
where id ~ '^[0-9]+$'
group by 1
order by 1;

-- findings (0a):
-- 2007-2013 ~100% resolved, 2014 94.7%, 2015 89.2%, then drops to 67.5% (2016), 38.2% (2017), 11.4% (2018)
-- -> scope = 2013-2015: recent and mostly finished. 2016+ would understate default rates


-- 0. base view for everything after this: real loans only, issued 2013-2015
create or replace view staging.v_loans_base as
select *
from staging.loans_raw
where id ~ '^[0-9]+$'
  and right(issue_d, 4) in ('2013', '2014', '2015');

select count(*) as loans_in_scope
from staging.v_loans_base;
-- result: 791,538 loans in scope


-- 1. missing values per column (blank text counts as missing)
-- count(col) skips nulls, so count(*) - count(col) = number missing
select
  count(*) as total_rows,
  count(*) - count(nullif(trim(loan_amnt), '')) as loan_amnt,
  count(*) - count(nullif(trim(funded_amnt), '')) as funded_amnt,
  count(*) - count(nullif(trim(term), '')) as term,
  count(*) - count(nullif(trim(int_rate), '')) as int_rate,
  count(*) - count(nullif(trim(installment), '')) as installment,
  count(*) - count(nullif(trim(grade), '')) as grade,
  count(*) - count(nullif(trim(sub_grade), '')) as sub_grade,
  count(*) - count(nullif(trim(emp_title), '')) as emp_title,
  count(*) - count(nullif(trim(emp_length), '')) as emp_length,
  count(*) - count(nullif(trim(home_ownership), '')) as home_ownership,
  count(*) - count(nullif(trim(annual_inc), '')) as annual_inc,
  count(*) - count(nullif(trim(verification_status), '')) as verification_status,
  count(*) - count(nullif(trim(issue_d), '')) as issue_d,
  count(*) - count(nullif(trim(loan_status), '')) as loan_status,
  count(*) - count(nullif(trim(purpose), '')) as purpose,
  count(*) - count(nullif(trim(zip_code), '')) as zip_code,
  count(*) - count(nullif(trim(addr_state), '')) as addr_state,
  count(*) - count(nullif(trim(dti), '')) as dti,
  count(*) - count(nullif(trim(delinq_2yrs), '')) as delinq_2yrs,
  count(*) - count(nullif(trim(earliest_cr_line), '')) as earliest_cr_line,
  count(*) - count(nullif(trim(fico_range_low), '')) as fico_range_low,
  count(*) - count(nullif(trim(fico_range_high), '')) as fico_range_high,
  count(*) - count(nullif(trim(inq_last_6mths), '')) as inq_last_6mths,
  count(*) - count(nullif(trim(open_acc), '')) as open_acc,
  count(*) - count(nullif(trim(pub_rec), '')) as pub_rec,
  count(*) - count(nullif(trim(revol_bal), '')) as revol_bal,
  count(*) - count(nullif(trim(revol_util), '')) as revol_util,
  count(*) - count(nullif(trim(total_acc), '')) as total_acc,
  count(*) - count(nullif(trim(application_type), '')) as application_type,
  count(*) - count(nullif(trim(annual_inc_joint), '')) as annual_inc_joint,
  count(*) - count(nullif(trim(dti_joint), '')) as dti_joint,
  count(*) - count(nullif(trim(mort_acc), '')) as mort_acc,
  count(*) - count(nullif(trim(pub_rec_bankruptcies), '')) as pub_rec_bankruptcies,
  count(*) - count(nullif(trim(total_pymnt), '')) as total_pymnt,
  count(*) - count(nullif(trim(total_rec_prncp), '')) as total_rec_prncp,
  count(*) - count(nullif(trim(recoveries), '')) as recoveries,
  count(*) - count(nullif(trim(out_prncp), '')) as out_prncp
from staging.v_loans_base;

-- findings (1):
-- annual_inc_joint 791,027 and dti_joint 791,029 missing (99.94%) -> only for joint apps (511 loans), drop
-- emp_title 45,675 (5.77%) and emp_length 41,798 (5.28%) missing -> label 'Unknown', keep the rows
-- revol_util 365 and dti 2 missing -> leave as null, don't fill in
-- every other column is 100% complete


-- 2. numeric columns with values that aren't numbers (would break a cast)
-- pattern = optional minus, digits, optional decimals
select
  sum(case when loan_amnt !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as loan_amnt,
  sum(case when funded_amnt !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as funded_amnt,
  sum(case when int_rate !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as int_rate,
  sum(case when installment !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as installment,
  sum(case when annual_inc !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as annual_inc,
  sum(case when dti !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as dti,
  sum(case when delinq_2yrs !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as delinq_2yrs,
  sum(case when fico_range_low !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as fico_range_low,
  sum(case when fico_range_high !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as fico_range_high,
  sum(case when inq_last_6mths !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as inq_last_6mths,
  sum(case when open_acc !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as open_acc,
  sum(case when pub_rec !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as pub_rec,
  sum(case when revol_bal !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as revol_bal,
  sum(case when revol_util !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as revol_util,
  sum(case when total_acc !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as total_acc,
  sum(case when annual_inc_joint !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as annual_inc_joint,
  sum(case when dti_joint !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as dti_joint,
  sum(case when mort_acc !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as mort_acc,
  sum(case when pub_rec_bankruptcies !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as pub_rec_bankruptcies,
  sum(case when total_pymnt !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as total_pymnt,
  sum(case when total_rec_prncp !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as total_rec_prncp,
  sum(case when total_rec_int !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as total_rec_int,
  sum(case when recoveries !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as recoveries,
  sum(case when collection_recovery_fee !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as collection_recovery_fee,
  sum(case when out_prncp !~ '^-?[0-9]+(\.[0-9]+)?$' then 1 else 0 end) as out_prncp
from staging.v_loans_base;

-- findings (2):
-- 0 invalid values in all 25 numeric columns -> safe to cast straight to numbers in cleaning


-- 3. duplicates: is id unique?
select
  count(*) as total_rows,
  count(distinct id) as distinct_ids,
  count(*) - count(distinct id) as duplicate_rows
from staging.v_loans_base;

-- findings (3):
-- 791,538 rows, 791,538 distinct ids -> no duplicates, id can be the primary key


-- 4. every value in the category columns, with counts
select 'term' as column_name, term as value, count(*) as loans from staging.v_loans_base group by 1, 2
union all
select 'grade', grade, count(*) from staging.v_loans_base group by 1, 2
union all
select 'emp_length', emp_length, count(*) from staging.v_loans_base group by 1, 2
union all
select 'home_ownership', home_ownership, count(*) from staging.v_loans_base group by 1, 2
union all
select 'verification_status', verification_status, count(*) from staging.v_loans_base group by 1, 2
union all
select 'purpose', purpose, count(*) from staging.v_loans_base group by 1, 2
union all
select 'application_type', application_type, count(*) from staging.v_loans_base group by 1, 2
union all
select 'hardship_flag', hardship_flag, count(*) from staging.v_loans_base group by 1, 2
union all
select 'debt_settlement_flag', debt_settlement_flag, count(*) from staging.v_loans_base group by 1, 2
order by 1, 3 desc;

-- findings (4):
-- term has a leading space (' 36 months') -> pull out the number as term_months
-- emp_length is text ('< 1 year', '10+ years'); 10+ is the biggest group (34%) because it's capped
--   -> convert to 0-10, blanks become null / 'Unknown'
-- home_ownership 'ANY' only 3 rows -> group into 'OTHER'
-- purpose has small categories (educational = 1 row) -> readable labels + purpose_group
--   where purposes with fewer than 5,000 loans go into 'Other'
-- 'Verified' and 'Source Verified' both mean income was checked -> add is_income_verified flag
-- debt_settlement_flag (17,455 Y) and hardship_flag (63 Y) are only known after the loan was given
--   -> ok to describe, never use to predict risk (leakage)


-- 5. date format: swap digits for 9 and letters for A to see the shape of the values
select
  'issue_d' as column_name,
  regexp_replace(regexp_replace(issue_d, '[0-9]', '9', 'g'), '[A-Za-z]', 'A', 'g') as pattern,
  count(*) as loans
from staging.v_loans_base
group by 1, 2
union all
select
  'earliest_cr_line',
  regexp_replace(regexp_replace(earliest_cr_line, '[0-9]', '9', 'g'), '[A-Za-z]', 'A', 'g'),
  count(*)
from staging.v_loans_base
group by 1, 2
order by 1, 3 desc;

-- findings (5):
-- both columns are 'AAA-9999' (e.g. Apr-2013) on 100% of rows
-- -> convert with to_date(col, 'Mon-YYYY'); no day in the data so every date becomes the 1st of the month


-- 6. outliers: min, 1st percentile, median, 99th percentile, max
-- a max way above the 99th percentile = outliers
select 'annual_inc' as column_name,
  min(cast(annual_inc as numeric)) as min_val,
  percentile_cont(0.01) within group (order by cast(annual_inc as numeric)) as p01,
  percentile_cont(0.50) within group (order by cast(annual_inc as numeric)) as median,
  percentile_cont(0.99) within group (order by cast(annual_inc as numeric)) as p99,
  max(cast(annual_inc as numeric)) as max_val
from staging.v_loans_base
union all
select 'dti', min(cast(dti as numeric)),
  percentile_cont(0.01) within group (order by cast(dti as numeric)),
  percentile_cont(0.50) within group (order by cast(dti as numeric)),
  percentile_cont(0.99) within group (order by cast(dti as numeric)),
  max(cast(dti as numeric))
from staging.v_loans_base
union all
select 'fico_range_low', min(cast(fico_range_low as numeric)),
  percentile_cont(0.01) within group (order by cast(fico_range_low as numeric)),
  percentile_cont(0.50) within group (order by cast(fico_range_low as numeric)),
  percentile_cont(0.99) within group (order by cast(fico_range_low as numeric)),
  max(cast(fico_range_low as numeric))
from staging.v_loans_base
union all
select 'installment', min(cast(installment as numeric)),
  percentile_cont(0.01) within group (order by cast(installment as numeric)),
  percentile_cont(0.50) within group (order by cast(installment as numeric)),
  percentile_cont(0.99) within group (order by cast(installment as numeric)),
  max(cast(installment as numeric))
from staging.v_loans_base
union all
select 'int_rate', min(cast(int_rate as numeric)),
  percentile_cont(0.01) within group (order by cast(int_rate as numeric)),
  percentile_cont(0.50) within group (order by cast(int_rate as numeric)),
  percentile_cont(0.99) within group (order by cast(int_rate as numeric)),
  max(cast(int_rate as numeric))
from staging.v_loans_base
union all
select 'loan_amnt', min(cast(loan_amnt as numeric)),
  percentile_cont(0.01) within group (order by cast(loan_amnt as numeric)),
  percentile_cont(0.50) within group (order by cast(loan_amnt as numeric)),
  percentile_cont(0.99) within group (order by cast(loan_amnt as numeric)),
  max(cast(loan_amnt as numeric))
from staging.v_loans_base
union all
select 'open_acc', min(cast(open_acc as numeric)),
  percentile_cont(0.01) within group (order by cast(open_acc as numeric)),
  percentile_cont(0.50) within group (order by cast(open_acc as numeric)),
  percentile_cont(0.99) within group (order by cast(open_acc as numeric)),
  max(cast(open_acc as numeric))
from staging.v_loans_base
union all
select 'revol_bal', min(cast(revol_bal as numeric)),
  percentile_cont(0.01) within group (order by cast(revol_bal as numeric)),
  percentile_cont(0.50) within group (order by cast(revol_bal as numeric)),
  percentile_cont(0.99) within group (order by cast(revol_bal as numeric)),
  max(cast(revol_bal as numeric))
from staging.v_loans_base
union all
select 'revol_util', min(cast(revol_util as numeric)),
  percentile_cont(0.01) within group (order by cast(revol_util as numeric)),
  percentile_cont(0.50) within group (order by cast(revol_util as numeric)),
  percentile_cont(0.99) within group (order by cast(revol_util as numeric)),
  max(cast(revol_util as numeric))
from staging.v_loans_base
order by 1;

-- findings (6):
-- annual_inc: min 0 (not valid), median 65k, p99 250k, max 9.5M (extreme outlier)
--   -> income <= 0 becomes null; add annual_income_capped (capped at 250k) for averages, keep the raw value
-- dti: p99 37.7 but max 999 -> 999 is a placeholder, not a real ratio -> dti < 0 or > 100 becomes null
-- revol_util: max 892% -> can be over 100% if the card limit was cut; keep it, band as '100%+'
-- fico_range_low: min is exactly 660 -> lending club only approved fico 660+, so this data is approved
--   borrowers only (selection bias)
-- int_rate is stored as a percent (12.99 = 12.99%)
-- loan_amnt 1k-35k (platform limits); installment, open_acc, revol_bal have long but believable tails


-- 7. business rules that should always be true (each column = rows breaking the rule)
select
  sum(case when cast(funded_amnt as numeric) > cast(loan_amnt as numeric) then 1 else 0 end) as funded_more_than_requested,
  sum(case when cast(fico_range_low as numeric) > cast(fico_range_high as numeric) then 1 else 0 end) as fico_low_above_high,
  sum(case when to_date(earliest_cr_line, 'Mon-YYYY') > to_date(issue_d, 'Mon-YYYY') then 1 else 0 end) as credit_line_after_issue,
  sum(case when cast(annual_inc as numeric) <= 0 then 1 else 0 end) as income_zero_or_less,
  sum(case when cast(dti as numeric) < 0 then 1 else 0 end) as dti_negative,
  sum(case when cast(dti as numeric) > 100 then 1 else 0 end) as dti_over_100,
  sum(case when cast(revol_util as numeric) > 100 then 1 else 0 end) as revol_util_over_100,
  sum(case when loan_status like '%Fully Paid' and cast(out_prncp as numeric) > 0 then 1 else 0 end) as fully_paid_with_balance,
  sum(case when cast(total_rec_prncp as numeric) > cast(funded_amnt as numeric) + 1 then 1 else 0 end) as repaid_more_than_lent,
  sum(case when application_type = 'Joint App' and annual_inc_joint is null then 1 else 0 end) as joint_app_no_joint_income
from staging.v_loans_base;

-- findings (7):
-- 7 of 10 rules hold on every row (amounts, fico ranges, dates, outcome vs balance all consistent)
-- income <= 0: 2 rows -> null
-- dti > 100: 9 rows (the 999 placeholder) -> null
-- revol_util > 100: 3,468 rows (0.4%) -> real (limit cuts), keep and band as '100%+'
-- -> data is very consistent, only 11 values need to be nulled


-- 8. job titles: how many are just different spellings of the same thing?
select
  count(distinct emp_title) as distinct_raw,
  count(distinct lower(trim(emp_title))) as distinct_trim_lower
from staging.v_loans_base;

select
  lower(trim(emp_title)) as emp_title_clean,
  count(*) as loans,
  count(distinct emp_title) as spellings
from staging.v_loans_base
where emp_title is not null
group by 1
order by 2 desc
limit 25;

-- findings (8):
-- 244,596 distinct titles raw vs 203,173 after trim + lower (-17%) -> differences in case/spaces only
-- the same title is spelled up to 16 ways (e.g. manager)
-- some are the same job in different words ('rn' = 'registered nurse') -> small mapping table in cleaning
-- still ~200k distinct titles after cleaning (free text) -> only the top titles are useful for analysis
