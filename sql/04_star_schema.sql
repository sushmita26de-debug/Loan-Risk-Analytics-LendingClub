-- 04_star_schema.sql
-- turns core.loans_clean into a star schema: 1 fact table + 6 dimension tables
-- merging:
--   1. external data: US state names + census regions/divisions (not in the lending club data)
--   2. the fact table joins each loan to every dimension to get its keys
--   3. checks that no loans were lost or left unmatched
--
--                 dim_date
--                    |
--  dim_geography - fact_loans - dim_grade
--                 /    |     \
--     dim_borrower dim_purpose dim_credit_profile


-- the fact table depends on the dims, so drop it first
-- cascade also drops the analysis views built on it (they need to be re-created after)
drop table if exists core.fact_loans cascade;


-- 1. dim_geography: state names and census regions added to the 2-letter state code
drop table if exists core.dim_geography;

create table core.dim_geography as
select
  row_number() over (order by state_code) as geo_key,
  state_code,
  state_name,
  region,
  division
from (values
  -- northeast
  ('CT','Connecticut','Northeast','New England'),
  ('ME','Maine','Northeast','New England'),
  ('MA','Massachusetts','Northeast','New England'),
  ('NH','New Hampshire','Northeast','New England'),
  ('RI','Rhode Island','Northeast','New England'),
  ('VT','Vermont','Northeast','New England'),
  ('NJ','New Jersey','Northeast','Middle Atlantic'),
  ('NY','New York','Northeast','Middle Atlantic'),
  ('PA','Pennsylvania','Northeast','Middle Atlantic'),
  -- midwest
  ('IL','Illinois','Midwest','East North Central'),
  ('IN','Indiana','Midwest','East North Central'),
  ('MI','Michigan','Midwest','East North Central'),
  ('OH','Ohio','Midwest','East North Central'),
  ('WI','Wisconsin','Midwest','East North Central'),
  ('IA','Iowa','Midwest','West North Central'),
  ('KS','Kansas','Midwest','West North Central'),
  ('MN','Minnesota','Midwest','West North Central'),
  ('MO','Missouri','Midwest','West North Central'),
  ('NE','Nebraska','Midwest','West North Central'),
  ('ND','North Dakota','Midwest','West North Central'),
  ('SD','South Dakota','Midwest','West North Central'),
  -- south
  ('DE','Delaware','South','South Atlantic'),
  ('DC','District of Columbia','South','South Atlantic'),
  ('FL','Florida','South','South Atlantic'),
  ('GA','Georgia','South','South Atlantic'),
  ('MD','Maryland','South','South Atlantic'),
  ('NC','North Carolina','South','South Atlantic'),
  ('SC','South Carolina','South','South Atlantic'),
  ('VA','Virginia','South','South Atlantic'),
  ('WV','West Virginia','South','South Atlantic'),
  ('AL','Alabama','South','East South Central'),
  ('KY','Kentucky','South','East South Central'),
  ('MS','Mississippi','South','East South Central'),
  ('TN','Tennessee','South','East South Central'),
  ('AR','Arkansas','South','West South Central'),
  ('LA','Louisiana','South','West South Central'),
  ('OK','Oklahoma','South','West South Central'),
  ('TX','Texas','South','West South Central'),
  -- west
  ('AZ','Arizona','West','Mountain'),
  ('CO','Colorado','West','Mountain'),
  ('ID','Idaho','West','Mountain'),
  ('MT','Montana','West','Mountain'),
  ('NV','Nevada','West','Mountain'),
  ('NM','New Mexico','West','Mountain'),
  ('UT','Utah','West','Mountain'),
  ('WY','Wyoming','West','Mountain'),
  ('AK','Alaska','West','Pacific'),
  ('CA','California','West','Pacific'),
  ('HI','Hawaii','West','Pacific'),
  ('OR','Oregon','West','Pacific'),
  ('WA','Washington','West','Pacific')
) as s(state_code, state_name, region, division);

alter table core.dim_geography add primary key (geo_key);

-- any loan states missing from the list? (expect 0 rows)
select l.state_code, count(*) as loans
from core.loans_clean l
left join core.dim_geography g on g.state_code = l.state_code
where g.geo_key is null
group by 1;
-- result: 0 rows, every loan's state matched


-- 2. dim_date: one row per month, jan 2013 to dec 2015
-- every month is included even if it had no loans, so time charts have no gaps
drop table if exists core.dim_date;

create table core.dim_date as
select
  cast(to_char(d, 'YYYYMM') as integer) as date_key,   -- e.g. 201304
  cast(d as date) as month_start,
  cast(extract(year from d) as integer) as year,
  cast(extract(quarter from d) as integer) as quarter,
  to_char(d, 'YYYY-"Q"Q') as year_quarter,              -- e.g. 2013-Q2
  cast(extract(month from d) as integer) as month,
  to_char(d, 'Mon') as month_name,
  to_char(d, 'Mon YYYY') as month_label
from generate_series(date '2013-01-01', date '2015-12-01', interval '1 month') as d;

alter table core.dim_date add primary key (date_key);


-- 3. dim_grade: the 35 sub-grades (A1-G5) with a risk tier
drop table if exists core.dim_grade;

create table core.dim_grade as
select
  row_number() over (order by sub_grade) as grade_key,
  sub_grade,
  grade,
  case
    when grade in ('A', 'B') then 'Prime'
    when grade in ('C', 'D') then 'Near-Prime'
    else 'Subprime'
  end as risk_tier
from (select distinct grade, sub_grade from core.loans_clean) s;

alter table core.dim_grade add primary key (grade_key);


-- 4. dim_purpose: detailed purpose and its group
drop table if exists core.dim_purpose;

create table core.dim_purpose as
select
  row_number() over (order by purpose_group, purpose) as purpose_key,
  purpose,
  purpose_group
from (select distinct purpose, purpose_group from core.loans_clean) s;

alter table core.dim_purpose add primary key (purpose_key);


-- 5. dim_borrower: one key per combination of the borrower bands
-- the _order columns make the bands sort properly in power bi instead of alphabetically
drop table if exists core.dim_borrower;

create table core.dim_borrower as
select
  row_number() over (order by home_ownership, income_band, emp_length_band, verification_status) as borrower_key,
  home_ownership,
  income_band,
  case income_band
    when '< $40k' then 1
    when '$40k-60k' then 2
    when '$60k-80k' then 3
    when '$80k-100k' then 4
    when '$100k-150k' then 5
    when '$150k+' then 6
    else 7
  end as income_band_order,
  emp_length_band,
  case emp_length_band
    when '< 1 yr' then 1
    when '1-3 yrs' then 2
    when '4-6 yrs' then 3
    when '7-9 yrs' then 4
    when '10+ yrs' then 5
    else 6
  end as emp_length_band_order,
  verification_status,
  is_income_verified
from (
  select distinct home_ownership, income_band, emp_length_band, verification_status, is_income_verified
  from core.loans_clean
) s;

alter table core.dim_borrower add primary key (borrower_key);


-- 6. dim_credit_profile: one key per combination of the credit bands
drop table if exists core.dim_credit_profile;

create table core.dim_credit_profile as
select
  row_number() over (order by fico_band, dti_band, revol_util_band) as credit_key,
  fico_band,
  case fico_band
    when '660-679' then 1
    when '680-699' then 2
    when '700-719' then 3
    when '720-749' then 4
    else 5
  end as fico_band_order,
  dti_band,
  case dti_band
    when '0-10%' then 1
    when '10-20%' then 2
    when '20-30%' then 3
    when '30%+' then 4
    else 5
  end as dti_band_order,
  revol_util_band,
  case revol_util_band
    when '0-30%' then 1
    when '30-60%' then 2
    when '60-90%' then 3
    when '90-100%' then 4
    when '100%+' then 5
    else 6
  end as revol_util_band_order
from (
  select distinct fico_band, dti_band, revol_util_band
  from core.loans_clean
) s;

alter table core.dim_credit_profile add primary key (credit_key);


-- 7. fact_loans: each loan joined to every dimension to pick up its keys
-- left joins so an unmatched loan shows up with a null key (checked below)
-- instead of disappearing like it would with an inner join
create table core.fact_loans as
select
  -- keys
  l.loan_id,
  d.date_key as issue_date_key,
  g.geo_key,
  gr.grade_key,
  p.purpose_key,
  b.borrower_key,
  c.credit_key,

  -- loan details (known at application)
  l.term_months,
  l.loan_amount,
  l.funded_amount,
  l.int_rate_pct,
  l.installment,
  l.application_type,

  -- borrower details (known at application, ok to use for scoring)
  l.annual_income,
  l.annual_income_capped,
  l.emp_length_years,
  l.emp_title,
  l.zip3,
  l.dti,
  l.fico_score,
  l.revol_util_pct,
  l.revol_balance,
  l.credit_history_years,
  l.installment_to_income_pct,
  l.delinq_2yrs,
  l.inq_last_6mths,
  l.open_accounts,
  l.total_accounts,
  l.public_records,
  l.bankruptcies,
  l.mortgage_accounts,

  -- outcome and payments (only known after the loan was given, never used for scoring)
  l.loan_outcome,
  l.is_resolved,
  l.is_default,
  l.total_payment,
  l.principal_received,
  l.interest_received,
  l.late_fees_received,
  l.recoveries,
  l.collection_fee,
  l.outstanding_principal,
  l.ead,
  l.net_recovery,
  l.loss_amount,
  l.lgd,
  l.net_return,
  l.months_paid,
  l.had_hardship_plan,
  l.had_debt_settlement

from core.loans_clean l
left join core.dim_date d on d.month_start = l.issue_date
left join core.dim_geography g on g.state_code = l.state_code
left join core.dim_grade gr on gr.sub_grade = l.sub_grade
left join core.dim_purpose p on p.purpose = l.purpose
left join core.dim_borrower b
  on b.home_ownership = l.home_ownership
 and b.income_band = l.income_band
 and b.emp_length_band = l.emp_length_band
 and b.verification_status = l.verification_status
left join core.dim_credit_profile c
  on c.fico_band = l.fico_band
 and c.dti_band = l.dti_band
 and c.revol_util_band = l.revol_util_band;


-- 8. keys and indexes
-- foreign keys: every key in the fact table must exist in its dimension,
-- so these fail if any loan points to a key that doesn't exist
alter table core.fact_loans add primary key (loan_id);

alter table core.fact_loans add foreign key (issue_date_key) references core.dim_date (date_key);
alter table core.fact_loans add foreign key (geo_key) references core.dim_geography (geo_key);
alter table core.fact_loans add foreign key (grade_key) references core.dim_grade (grade_key);
alter table core.fact_loans add foreign key (purpose_key) references core.dim_purpose (purpose_key);
alter table core.fact_loans add foreign key (borrower_key) references core.dim_borrower (borrower_key);
alter table core.fact_loans add foreign key (credit_key) references core.dim_credit_profile (credit_key);

-- indexes on the join columns to speed up joins and filters
create index on core.fact_loans (issue_date_key);
create index on core.fact_loans (geo_key);
create index on core.fact_loans (grade_key);
create index on core.fact_loans (purpose_key);
create index on core.fact_loans (borrower_key);
create index on core.fact_loans (credit_key);

-- refresh table statistics after loading
analyze core.fact_loans;


-- 9. checks after the merge

-- row counts (fact should be 791,538)
select 'fact_loans' as table_name, count(*) as row_count from core.fact_loans
union all select 'dim_date', count(*) from core.dim_date
union all select 'dim_geography', count(*) from core.dim_geography
union all select 'dim_grade', count(*) from core.dim_grade
union all select 'dim_purpose', count(*) from core.dim_purpose
union all select 'dim_borrower', count(*) from core.dim_borrower
union all select 'dim_credit_profile', count(*) from core.dim_credit_profile;

-- loans that didn't match a dimension (expect all 0)
select
  sum(case when issue_date_key is null then 1 else 0 end) as missing_date,
  sum(case when geo_key is null then 1 else 0 end) as missing_geo,
  sum(case when grade_key is null then 1 else 0 end) as missing_grade,
  sum(case when purpose_key is null then 1 else 0 end) as missing_purpose,
  sum(case when borrower_key is null then 1 else 0 end) as missing_borrower,
  sum(case when credit_key is null then 1 else 0 end) as missing_credit
from core.fact_loans;

-- totals before and after the merge (should be identical)
select 'loans_clean' as source, count(*) as loans, sum(funded_amount) as funded,
       sum(is_default) as defaults, round(sum(loss_amount), 2) as total_loss
from core.loans_clean
union all
select 'fact_loans', count(*), sum(funded_amount), sum(is_default), round(sum(loss_amount), 2)
from core.fact_loans;

-- result: fact_loans = 791,538 rows, 0 unmatched keys, loans/funded/defaults/loss match exactly
-- -> merge is complete and correct


-- default rate by region
select
  g.region,
  count(*) as loans,
  round(sum(f.funded_amount) / 1000000, 1) as funded_m,
  round(100.0 * avg(f.is_default), 2) as default_rate
from core.fact_loans f
join core.dim_geography g on g.geo_key = f.geo_key
group by 1
order by 4 desc;
