-- 03_cleaning.sql
-- builds core.loans_clean: one clean, typed row per loan (2013-2015, 791,538 loans)
-- each rule refers back to the check in 02 that it comes from
-- step 1: job title mapping table
-- step 2: clean table in 3 steps -> typed (fix types and bad values), enriched (new columns), final (risk measures + bands)
-- step 3: checks


-- 1. job title synonyms (check 8)
-- case and spacing are fixed with trim/lower/initcap, but abbreviations need a mapping
drop table if exists core.ref_emp_title_map;

create table core.ref_emp_title_map as
select *
from (values
  ('rn', 'Registered Nurse'),
  ('r.n.', 'Registered Nurse'),
  ('registered nurse', 'Registered Nurse'),
  ('lpn', 'Licensed Practical Nurse'),
  ('cna', 'Certified Nursing Assistant'),
  ('vp', 'Vice President'),
  ('svp', 'Senior Vice President'),
  ('avp', 'Assistant Vice President'),
  ('ceo', 'Chief Executive Officer'),
  ('cfo', 'Chief Financial Officer'),
  ('cpa', 'Certified Public Accountant'),
  ('mgr', 'Manager'),
  ('asst manager', 'Assistant Manager'),
  ('asst. manager', 'Assistant Manager'),
  ('admin assistant', 'Administrative Assistant'),
  ('admin', 'Administrator'),
  ('sr. manager', 'Senior Manager'),
  ('sr manager', 'Senior Manager')
) as m(raw_title, standard_title);

alter table core.ref_emp_title_map add primary key (raw_title);


-- 2. build the clean table
drop table if exists core.loans_clean;

create table core.loans_clean as
with typed as (
  -- fix data types (check 2 showed every number is valid, so plain casts are safe)
  -- and null out bad values (checks 6 and 7)
  -- counts are stored like '0.0', so they go to numeric first, then integer
  select
    cast(b.id as bigint) as loan_id,

    -- loan details
    cast(b.loan_amnt as numeric) as loan_amount,
    cast(b.funded_amnt as numeric) as funded_amount,
    cast(regexp_replace(b.term, '[^0-9]', '', 'g') as integer) as term_months,  -- ' 36 months' -> 36 (check 4)
    cast(b.int_rate as numeric) as int_rate_pct,                                -- stored as a percent (check 6)
    cast(b.installment as numeric) as installment,
    b.grade,
    b.sub_grade,
    b.purpose as purpose_raw,
    to_date(b.issue_d, 'Mon-YYYY') as issue_date,                               -- 'Apr-2013' -> 2013-04-01 (check 5)
    b.application_type,

    -- borrower
    -- job title: use the mapping if there is one, otherwise clean up the case/spaces, blank -> 'Unknown'
    coalesce(
      m.standard_title,
      initcap(nullif(lower(trim(regexp_replace(b.emp_title, '\s+', ' ', 'g'))), '')),
      'Unknown'
    ) as emp_title,
    case
      when b.emp_length = '< 1 year' then 0
      when b.emp_length = '10+ years' then 10
      when b.emp_length ~ '^[0-9]' then cast(regexp_replace(b.emp_length, '[^0-9]', '', 'g') as integer)
    end as emp_length_years,                                                   -- blank stays null (check 1)
    case
      when b.home_ownership in ('MORTGAGE', 'RENT', 'OWN') then b.home_ownership
      else 'OTHER'                                                             -- 'ANY', 3 rows (check 4)
    end as home_ownership,
    case when cast(b.annual_inc as numeric) > 0 then cast(b.annual_inc as numeric) end as annual_income,  -- 0 -> null (check 7)
    b.verification_status,
    left(b.zip_code, 3) as zip3,                                               -- '770xx' -> '770'
    b.addr_state as state_code,

    -- credit history at application
    (cast(b.fico_range_low as numeric) + cast(b.fico_range_high as numeric)) / 2 as fico_score,
    case when cast(b.dti as numeric) between 0 and 100 then cast(b.dti as numeric) end as dti,  -- 999 -> null (checks 6, 7)
    to_date(b.earliest_cr_line, 'Mon-YYYY') as earliest_credit_line,
    cast(cast(b.delinq_2yrs as numeric) as integer) as delinq_2yrs,
    cast(cast(b.inq_last_6mths as numeric) as integer) as inq_last_6mths,
    cast(cast(b.open_acc as numeric) as integer) as open_accounts,
    cast(cast(b.total_acc as numeric) as integer) as total_accounts,
    cast(cast(b.pub_rec as numeric) as integer) as public_records,
    cast(cast(b.pub_rec_bankruptcies as numeric) as integer) as bankruptcies,
    cast(cast(b.mort_acc as numeric) as integer) as mortgage_accounts,
    cast(b.revol_bal as numeric) as revol_balance,
    cast(b.revol_util as numeric) as revol_util_pct,                           -- 365 nulls kept (check 1)

    -- outcome and payments: only known after the loan was given, never used to predict risk
    b.loan_status as loan_status_raw,
    cast(b.total_pymnt as numeric) as total_payment,
    cast(b.total_rec_prncp as numeric) as principal_received,
    cast(b.total_rec_int as numeric) as interest_received,
    cast(b.total_rec_late_fee as numeric) as late_fees_received,
    cast(b.recoveries as numeric) as recoveries,
    cast(b.collection_recovery_fee as numeric) as collection_fee,
    cast(b.out_prncp as numeric) as outstanding_principal,
    to_date(nullif(b.last_pymnt_d, ''), 'Mon-YYYY') as last_payment_date,
    b.hardship_flag = 'Y' as had_hardship_plan,                                -- leakage (check 4)
    b.debt_settlement_flag = 'Y' as had_debt_settlement                        -- leakage (check 4)

  from staging.v_loans_base b
  left join core.ref_emp_title_map m
    on m.raw_title = lower(trim(regexp_replace(b.emp_title, '\s+', ' ', 'g')))
),

enriched as (
  -- new business columns
  select
    t.*,

    cast(extract(year from t.issue_date) as integer) as issue_year,
    to_char(t.issue_date, 'YYYY-"Q"Q') as issue_quarter,                       -- e.g. 2014-Q3

    -- readable purpose, and purposes with fewer than 5,000 loans grouped into 'Other' (check 4)
    initcap(replace(t.purpose_raw, '_', ' ')) as purpose,
    case
      when count(*) over (partition by t.purpose_raw) >= 5000 then initcap(replace(t.purpose_raw, '_', ' '))
      else 'Other'
    end as purpose_group,

    -- years of credit history when they applied (date minus date = days)
    round((t.issue_date - t.earliest_credit_line) / 365.25, 1) as credit_history_years,

    -- income capped at the 99th percentile so a few huge incomes don't skew averages (check 6)
    least(t.annual_income, 250000) as annual_income_capped,

    -- monthly payment as % of monthly income
    round(100 * t.installment / nullif(t.annual_income / 12, 0), 2) as installment_to_income_pct,

    t.verification_status in ('Verified', 'Source Verified') as is_income_verified,
    t.loan_status_raw not like 'Does not meet%' as meets_credit_policy,

    -- one clean outcome column
    case
      when t.loan_status_raw like '%Fully Paid' then 'Fully Paid'
      when t.loan_status_raw like '%Charged Off' or t.loan_status_raw = 'Default' then 'Charged Off'
      when t.loan_status_raw like 'Late%' then 'Late'
      else 'Current'                                                           -- current + in grace period
    end as loan_outcome

  from typed t
)

select
  e.*,

  -- outcome flags
  -- is_default is null for loans still running, so avg(is_default) = default rate on finished loans only
  case when e.loan_outcome in ('Fully Paid', 'Charged Off') then 1 else 0 end as is_resolved,
  case
    when e.loan_outcome = 'Charged Off' then 1
    when e.loan_outcome = 'Fully Paid' then 0
  end as is_default,

  -- loss measures, charged off loans only
  -- ead = still owed when they stopped paying
  -- net_recovery = collected afterwards, minus the collection agency fee
  -- loss = ead - net_recovery, lgd = loss as a share of ead
  case when e.loan_outcome = 'Charged Off' then e.funded_amount - e.principal_received end as ead,
  case when e.loan_outcome = 'Charged Off' then e.recoveries - e.collection_fee end as net_recovery,
  case
    when e.loan_outcome = 'Charged Off'
      then greatest(e.funded_amount - e.principal_received - (e.recoveries - e.collection_fee), 0)
    when e.loan_outcome = 'Fully Paid' then 0
  end as loss_amount,
  case
    when e.loan_outcome = 'Charged Off'
      then round(greatest(e.funded_amount - e.principal_received - (e.recoveries - e.collection_fee), 0)
                 / nullif(e.funded_amount - e.principal_received, 0), 4)
  end as lgd,

  -- profit or loss on finished loans: everything received minus what was lent
  case when e.loan_outcome in ('Fully Paid', 'Charged Off') then e.total_payment - e.funded_amount end as net_return,

  -- months from issue to last payment (roughly when they stopped paying)
  cast((extract(year from e.last_payment_date) - extract(year from e.issue_date)) * 12
     + (extract(month from e.last_payment_date) - extract(month from e.issue_date)) as integer) as months_paid,

  -- bands for analysis and power bi
  case
    when e.fico_score < 680 then '660-679'
    when e.fico_score < 700 then '680-699'
    when e.fico_score < 720 then '700-719'
    when e.fico_score < 750 then '720-749'
    else '750+'
  end as fico_band,
  case
    when e.annual_income is null then 'Unknown'
    when e.annual_income < 40000 then '< $40k'
    when e.annual_income < 60000 then '$40k-60k'
    when e.annual_income < 80000 then '$60k-80k'
    when e.annual_income < 100000 then '$80k-100k'
    when e.annual_income < 150000 then '$100k-150k'
    else '$150k+'
  end as income_band,
  case
    when e.dti is null then 'Unknown'
    when e.dti < 10 then '0-10%'
    when e.dti < 20 then '10-20%'
    when e.dti < 30 then '20-30%'
    else '30%+'
  end as dti_band,
  case
    when e.revol_util_pct is null then 'Unknown'
    when e.revol_util_pct < 30 then '0-30%'
    when e.revol_util_pct < 60 then '30-60%'
    when e.revol_util_pct < 90 then '60-90%'
    when e.revol_util_pct <= 100 then '90-100%'
    else '100%+'                                                               -- 3,468 rows (check 7)
  end as revol_util_band,
  case
    when e.emp_length_years is null then 'Unknown'
    when e.emp_length_years = 0 then '< 1 yr'
    when e.emp_length_years <= 3 then '1-3 yrs'
    when e.emp_length_years <= 6 then '4-6 yrs'
    when e.emp_length_years <= 9 then '7-9 yrs'
    else '10+ yrs'
  end as emp_length_band

from enriched e;

-- loan_id is unique (check 3)
alter table core.loans_clean add primary key (loan_id);


-- 3. checks after cleaning

-- D1. no rows lost (expect 791,538)
select count(*) as rows_clean
from core.loans_clean;
-- result: 791,538 -> no rows lost


-- D2. outcomes and overall default rate
select
  loan_outcome,
  count(*) as loans,
  sum(is_resolved) as resolved,
  sum(is_default) as defaults
from core.loans_clean
group by 1
order by 2 desc;

select round(100.0 * avg(is_default), 2) as default_rate
from core.loans_clean;

-- result:
-- fully paid 595,463 | charged off 137,990 | current 56,037 | late 2,048
-- 733,453 finished loans (92.7%) are the base for default rates
-- overall default rate: 18.81%


-- D3. real date ranges now that they're dates (check 5)
select
  min(issue_date) as first_issue,
  max(issue_date) as last_issue,
  min(earliest_credit_line) as oldest_credit_line,
  max(credit_history_years) as max_history_years
from core.loans_clean;

-- result: issue dates 2013-01-01 to 2015-12-01 (matches the scope)
-- oldest credit line 1944 (71 years of history) -> extreme but possible


-- D4. did each cleaning rule do what it should?
select
  sum(case when annual_income is null then 1 else 0 end) as income_null,         -- expect 2
  sum(case when dti is null then 1 else 0 end) as dti_null,                      -- expect 11 (2 missing + 9 over 100)
  sum(case when emp_length_years is null then 1 else 0 end) as emp_length_null,  -- expect 41,798
  sum(case when emp_title = 'Unknown' then 1 else 0 end) as emp_title_unknown,   -- expect 45,675
  sum(case when home_ownership = 'OTHER' then 1 else 0 end) as home_other,       -- expect 3
  sum(case when not meets_credit_policy then 1 else 0 end) as outside_policy
from core.loans_clean;

-- result: 2 | 11 | 41,798 | 45,675 | 3 | 0 -> every rule applied as expected
-- outside_policy = 0: those loans were all issued 2007-2011, so the flag is always true here
--   and isn't carried into the star schema


-- D5. purpose groups
select purpose_group, count(*) as loans
from core.loans_clean
group by 1
order by 2 desc;

-- result: 14 purposes -> 8 groups
-- 'Other' 47,666 = original 'other' 35,418 + 6 small purposes 12,248
--   (moving, vacation, house, wedding, renewable energy, educational)
-- small business (7,000) stays separate because it's above 5,000 and is a key risk group
-- debt consolidation + credit card = 84% of loans -> mostly people refinancing existing debt


-- D6. job titles before and after cleaning
select
  (select count(distinct emp_title) from staging.v_loans_base) as distinct_before,
  (select count(distinct emp_title) from core.loans_clean) as distinct_after;

-- result: 244,596 -> 202,525 (-17.2%)
-- case/space fixes removed 41,423, the mapping table removed 648 more


-- D7. sense check: default rate should go up from grade A to G
select
  grade,
  count(*) as loans,
  round(100.0 * avg(is_default), 2) as default_rate,
  round(avg(int_rate_pct), 2) as avg_rate
from core.loans_clean
group by 1
order by 1;

-- result: default rate goes up every grade, A 5.39% -> G 48.18%, interest 7.2% -> 26.2%
-- -> cleaning and the default flag work; grade separates risk well (G ~9x riskier than A)
-- open question for the analysis: does the higher interest cover the losses in E-G?
