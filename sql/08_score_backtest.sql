-- 08_score_backtest.sql
-- out-of-time test of the scorecard method in 06 B1
-- build: the same points rule as 06, but the numbers come from 2013-2014 loans only
-- test : apply those points, unchanged, to 2015 loans the build never saw
-- the dashboard keeps the 06 scorecard (built on 2013-2015); this file only proves the method works
-- outcome = defaulted within 24 months of issue (is_default = 1 and months_paid <= 24)
--   known for every 2013-2015 loan and covers ~78% of eventual defaults (Q8)
--   lifetime default can't be used: many 2015 60m loans were still open at the end of the data
-- bands = score cut-offs from 2013-2014 (5 equal groups), applied unchanged to 2015
-- run after 06; nothing in 01-07 changes
-- re-running 04 drops the views here (cascade), so re-run 08 after it


-- clean up previous runs (views first, they depend on the tables)
drop view if exists analytics.v_score_backtest;
drop view if exists analytics.v_backtest_loans;
drop table if exists core.score_backtest;
drop table if exists core.scorecard_points;


-- 1. v_loan_factors: the 8 scorecard factors for every loan, one row per loan per factor
-- same factors and bands as 06 B1 (grade and income verification left out, as in 06)
-- factor names match the driver names in v_risk_drivers
create or replace view analytics.v_loan_factors as
with base as (
  select
    f.loan_id,
    d.year,
    f.is_default,
    f.is_resolved,
    c.fico_band,
    cast(f.term_months as text) || ' months' as term,
    c.dti_band,
    c.revol_util_band,
    b.income_band,
    b.home_ownership,
    p.purpose_group,
    b.emp_length_band
  from core.fact_loans f
  join core.dim_date d on d.date_key = f.issue_date_key
  join core.dim_borrower b on b.borrower_key = f.borrower_key
  join core.dim_credit_profile c on c.credit_key = f.credit_key
  join core.dim_purpose p on p.purpose_key = f.purpose_key
)
select loan_id, year, is_default, is_resolved, 'FICO score' as factor, fico_band as segment from base
union all
select loan_id, year, is_default, is_resolved, 'Loan term', term from base
union all
select loan_id, year, is_default, is_resolved, 'Debt-to-income', dti_band from base
union all
select loan_id, year, is_default, is_resolved, 'Credit utilisation', revol_util_band from base
union all
select loan_id, year, is_default, is_resolved, 'Annual income', income_band from base
union all
select loan_id, year, is_default, is_resolved, 'Home ownership', home_ownership from base
union all
select loan_id, year, is_default, is_resolved, 'Loan purpose', purpose_group from base
union all
select loan_id, year, is_default, is_resolved, 'Employment length', emp_length_band from base;


-- 2. scorecard_points: the 06 points rule, calculated in sql instead of by hand
-- points = average default rate - segment default rate, in percentage points, rounded
-- (both rates rounded to 2 decimals first, the same way they were read off Q3 for 06)
-- segments under 100 resolved loans get 0 (06 did the same for dti unknown, income unknown, home other)
-- 2 builds:
--   'Dev 2013-14'  -> the points used for the test
--   'Full 2013-15' -> only to check this sql reproduces the hand-set points in 06 (check 2a)
create table core.scorecard_points as
with builds as (
  select 'Dev 2013-14' as build, 2013 as first_year, 2014 as last_year
  union all
  select 'Full 2013-15', 2013, 2015
),
resolved as (
  select b.build, lf.factor, lf.segment, lf.is_default
  from analytics.v_loan_factors lf
  join builds b on lf.year between b.first_year and b.last_year
  where lf.is_resolved = 1
),
overall as (
  -- every loan has exactly one row per factor, so any single factor gives the overall default rate
  select build, round(100.0 * avg(is_default), 2) as avg_default_pct
  from resolved
  where factor = 'Loan term'
  group by 1
),
segments as (
  select
    build,
    factor,
    segment,
    count(*) as loans,
    round(100.0 * avg(is_default), 2) as default_rate_pct
  from resolved
  group by 1, 2, 3
)
select
  s.build,
  s.factor,
  s.segment,
  s.loans,
  s.default_rate_pct,
  o.avg_default_pct,
  case
    when s.loans < 100 then 0
    else cast(round(o.avg_default_pct - s.default_rate_pct) as integer)
  end as points
from segments s
join overall o on o.build = s.build;

-- 2a. check: does the sql rule give the same points as 06 on the same 2013-2015 data?
-- expect difference = 0 for almost every segment
-- a 1-point difference is possible only where 06 simplified by hand
--   (purpose: debt consolidation / medical / other all set to -1; employment 1-9 yrs all set to 0)
-- anything bigger means the rule or a band doesn't match 06
with points_06 as (
  select distinct
    lf.factor,
    lf.segment,
    case lf.factor
      when 'FICO score' then s.fico_pts
      when 'Loan term' then s.term_pts
      when 'Debt-to-income' then s.dti_pts
      when 'Credit utilisation' then s.util_pts
      when 'Annual income' then s.income_pts
      when 'Home ownership' then s.home_pts
      when 'Loan purpose' then s.purpose_pts
      when 'Employment length' then s.emp_pts
    end as points_06
  from analytics.v_loan_factors lf
  join analytics.v_loan_scores s on s.loan_id = lf.loan_id
)
select
  p.factor,
  p.segment,
  p.loans,
  p.default_rate_pct,
  p.points as points_sql,
  o.points_06,
  p.points - o.points_06 as difference
from core.scorecard_points p
join points_06 o on o.factor = p.factor and o.segment = p.segment
where p.build = 'Full 2013-15'
order by abs(p.points - o.points_06) desc, p.factor, p.segment;

-- 2b. the 2013-2014 points next to the 2013-2015 points
-- shows how much the points move when 2015 is left out
select
  d.factor,
  d.segment,
  d.loans as dev_loans,
  d.default_rate_pct as dev_default_pct,
  d.points as dev_points,
  f.points as full_points
from core.scorecard_points d
left join core.scorecard_points f
  on f.build = 'Full 2013-15'
 and f.factor = d.factor
 and f.segment = d.segment
where d.build = 'Dev 2013-14'
order by d.factor, d.default_rate_pct;


-- 3. score_backtest: every 2013-2015 loan scored with the 2013-2014 points
-- a segment that never appeared in 2013-2014 scores 0
create table core.score_backtest as
with dev_points as (
  select factor, segment, points
  from core.scorecard_points
  where build = 'Dev 2013-14'
),
scores as (
  select
    lf.loan_id,
    sum(coalesce(dp.points, 0)) as score
  from analytics.v_loan_factors lf
  left join dev_points dp on dp.factor = lf.factor and dp.segment = lf.segment
  group by 1
)
select
  f.loan_id,
  case when d.year = 2015 then 'Test 2015' else 'Train 2013-14' end as sample,
  d.year,
  g.grade,
  f.int_rate_pct,
  s.score,
  f.loan_outcome,
  f.months_paid,
  -- defaulted within 24 months: charged off and last payment by month 24 (same rule as Q8a)
  case when f.is_default = 1 and coalesce(f.months_paid, 0) <= 24 then 1 else 0 end as bad_24m
from scores s
join core.fact_loans f on f.loan_id = s.loan_id
join core.dim_date d on d.date_key = f.issue_date_key
join core.dim_grade g on g.grade_key = f.grade_key;

alter table core.score_backtest add primary key (loan_id);

-- 3a. check: loans per sample, and is the 24-month window complete?
-- train + test should add up to 791,538
-- late_not_yet_charged_off = stopped paying by month 24 but not charged off yet (would be missed)
-- expect it to be tiny next to bad_24m
select
  sample,
  count(*) as loans,
  sum(bad_24m) as bad_24m,
  round(100.0 * avg(bad_24m), 2) as default_24m_pct,
  sum(case when loan_outcome = 'Late' and coalesce(months_paid, 0) <= 24 then 1 else 0 end) as late_not_yet_charged_off
from core.score_backtest
group by 1
order by 1 desc;


-- 4. bands: fixed score cut-offs from 2013-2014, applied unchanged to 2015
-- 4a. v_backtest_loans: one row per loan with its band
-- cut-offs = highest score in bands 1-4 when 2013-2014 loans are split into 5 equal groups
-- loans tied on a cut-off score go to the lower band, so train bands are close to, not exactly, 20%
create or replace view analytics.v_backtest_loans as
with train_bands as (
  select
    score,
    ntile(5) over (order by score, loan_id) as score_band
  from core.score_backtest
  where sample = 'Train 2013-14'
),
edges as (
  select
    max(case when score_band = 1 then score end) as edge_1,
    max(case when score_band = 2 then score end) as edge_2,
    max(case when score_band = 3 then score end) as edge_3,
    max(case when score_band = 4 then score end) as edge_4
  from train_bands
)
select
  b.loan_id,
  b.sample,
  b.year,
  b.grade,
  b.int_rate_pct,
  b.score,
  case
    when b.score <= e.edge_1 then 1
    when b.score <= e.edge_2 then 2
    when b.score <= e.edge_3 then 3
    when b.score <= e.edge_4 then 4
    else 5
  end as score_band,
  b.bad_24m
from core.score_backtest b
cross join edges e;

-- 4b. v_score_backtest: sample x band summary (this one goes to power bi)
create or replace view analytics.v_score_backtest as
select
  sample,
  score_band,
  count(*) as loans,
  round(100.0 * count(*) / sum(count(*)) over (partition by sample), 2) as share_pct,
  round(100.0 * avg(bad_24m), 2) as default_24m_pct,
  round(avg(int_rate_pct), 2) as avg_rate
from analytics.v_backtest_loans
group by 1, 2;


-- 5. results

-- 5a. ranking and drift
-- pass = test_default_24m falls from band 1 to band 5 (the score still ranks loans it never saw)
-- drift_pp = how much worse 2015 was than 2013-2014 inside the same band
select
  score_band,
  max(case when sample = 'Train 2013-14' then share_pct end) as train_share,
  max(case when sample = 'Test 2015' then share_pct end) as test_share,
  max(case when sample = 'Train 2013-14' then default_24m_pct end) as train_default_24m,
  max(case when sample = 'Test 2015' then default_24m_pct end) as test_default_24m,
  max(case when sample = 'Test 2015' then default_24m_pct end)
    - max(case when sample = 'Train 2013-14' then default_24m_pct end) as drift_pp,
  max(case when sample = 'Train 2013-14' then avg_rate end) as train_rate,
  max(case when sample = 'Test 2015' then avg_rate end) as test_rate
from analytics.v_score_backtest
group by 1
order by 1;

-- 5b. lift: how many times more band 1 defaults than band 5, train vs test
select
  sample,
  max(case when score_band = 1 then default_24m_pct end) as band_1,
  max(case when score_band = 5 then default_24m_pct end) as band_5,
  round(max(case when score_band = 1 then default_24m_pct end)
      / max(case when score_band = 5 then default_24m_pct end), 1) as lift_1_vs_5
from analytics.v_score_backtest
group by 1
order by 1 desc;

-- 5c. psi: did more 2015 borrowers land in the risky bands?
-- psi = sum over bands of (test share - train share) x ln(test share / train share)
-- rule of thumb: under 0.10 stable, 0.10-0.25 moderate shift, over 0.25 large shift
with counts as (
  select
    score_band,
    sum(case when sample = 'Train 2013-14' then loans else 0 end) as n_train,
    sum(case when sample = 'Test 2015' then loans else 0 end) as n_test
  from analytics.v_score_backtest
  group by 1
),
shares as (
  select
    score_band,
    1.0 * n_train / sum(n_train) over () as p_train,
    1.0 * n_test / sum(n_test) over () as p_test
  from counts
)
select
  score_band,
  round(100 * p_train, 2) as train_share_pct,
  round(100 * p_test, 2) as test_share_pct,
  round((p_test - p_train) * ln(p_test / p_train), 4) as psi_contribution,
  round(sum((p_test - p_train) * ln(p_test / p_train)) over (), 4) as psi_total
from shares
order by score_band;

-- 5d. does a score built without 2015 still find hidden risk inside each grade in 2015? (B3, out-of-time)
-- pass = band 1 defaults more than band 5 inside each grade
-- grade g is small, treat with care
select
  grade,
  round(100.0 * avg(case when score_band = 1 then bad_24m end), 2) as band_1,
  round(100.0 * avg(case when score_band = 2 then bad_24m end), 2) as band_2,
  round(100.0 * avg(case when score_band = 3 then bad_24m end), 2) as band_3,
  round(100.0 * avg(case when score_band = 4 then bad_24m end), 2) as band_4,
  round(100.0 * avg(case when score_band = 5 then bad_24m end), 2) as band_5,
  round(avg(case when score_band = 1 then bad_24m end)
      / nullif(avg(case when score_band = 5 then bad_24m end), 0), 1) as band_1_vs_5,
  count(*) as loans
from analytics.v_backtest_loans
where sample = 'Test 2015'
group by 1
order by 1;

-- findings (08):
-- 2a: the sql rule reproduces all 43 hand-set points in 06 exactly (0 differences)
-- 2b: leaving 2015 out moves the points by 2 at most (60m -12 vs -14, dti 30%+ -7 vs -9); most are identical
--   -> the points are stable, not tuned to one year
-- 3a: train 370,443 loans, test 421,095; 24-month default 11.48% vs 13.38%
--   0 loans still waiting to be charged off -> the 24-month window is complete
-- 5a/5b: the score still ranks loans it never saw:
--   2015 default falls every band 20.61% -> 15.29% -> 12.49% -> 9.63% -> 5.98%
--   lift 3.4x in 2015 vs 3.6x in 2013-14 -> almost no loss of power out-of-time
--   (not comparable with B2's ~5x: that is lifetime default with the 06 bands)
-- drift: 2015 defaulted more in every band (+1.0 to +2.7pp, most in band 1)
--   while paying 1.2-1.8pp less interest in every band (band 1: 17.84% -> 16.20%)
--   -> borrowers with the same risk score defaulted more and paid less: the Q7 squeeze, with the score held constant
-- 5c: psi 0.006 -> stable; band 1 grew from 21.3% to 24.4% of loans, the rest barely moved
--   split of the +1.90pp rise in 24-month default (11.48% -> 13.38%):
--     +1.57pp (~83%) from higher default inside the same bands (2015 rates on 2013-14 band shares = 13.05%)
--     +0.33pp (~17%) from more loans in the risky bands
--   -> mostly deterioration, not mix (matches Q7b)
-- 5d: inside every grade A-F band 1 still defaults more than band 5 in 2015, but the gap is smaller out-of-time:
--   A 2.1x, B 1.4x, C-F 1.1-1.2x (in-sample B3: 1.6-3.0x, lifetime)
--   -> the extra information beyond grade holds up mainly in the safest grades A-B; grade g too small
-- resume line: points built on 2013-14 ranked unseen 2015 loans with 3.4x lift (3.6x in-sample), psi 0.006
