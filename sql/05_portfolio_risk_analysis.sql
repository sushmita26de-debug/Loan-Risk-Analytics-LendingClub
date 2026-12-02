-- 05_portfolio_risk_analysis.sql
-- Business questions 1-4: portfolio health, risk drivers, pricing vs risk, vintages
-- Note: default rates only use resolved loans. is_default is null for current/late loans, so avg(is_default) skips them automatically.


-- Q1. Headline KPIs for the whole portfolio
select
  count(*) as total_loans,
  round(sum(funded_amount) / 1000000, 1) as funded_m,
  round(avg(funded_amount), 0) as avg_loan,
  round(avg(int_rate_pct), 2) as avg_rate,
  sum(is_resolved) as resolved_loans,
  round(100.0 * avg(is_default), 2) as default_rate,
  round(sum(loss_amount) / 1000000, 1) as total_loss_m,
  -- loss and return only make sense on resolved loans
  round(100.0 * sum(loss_amount) / sum(case when is_resolved = 1 then funded_amount end), 2) as loss_rate,
  round(100.0 * sum(net_return) / sum(case when is_resolved = 1 then funded_amount end), 2) as net_return_pct
from core.fact_loans;

-- findings (Q1):
-- 791,538 loans, $11.9B lent, avg loan $15,039, avg rate 13.28%
-- default rate 18.81% (resolved), total loss after recoveries $1.3B
-- loss rate 12.07% of $ lent, lifetime net return 7.37% before costs
-- -> profitable overall, but ~12c of every $ lent was lost


-- Q2. Volume, pricing and default rate by year, with year-on-year growth in funded amount
with yearly as (
  select
    d.year,
    count(*) as loans,
    sum(f.funded_amount) as funded,
    avg(f.int_rate_pct) as avg_rate,
    avg(f.is_default) as default_rate
  from core.fact_loans f
  join core.dim_date d on d.date_key = f.issue_date_key
  group by 1
)
select
  year,
  loans,
  round(funded / 1000000, 1) as funded_m,
  round(100.0 * (funded - lag(funded) over (order by year)) / lag(funded) over (order by year), 1) as growth_pct,
  round(avg_rate, 2) as avg_rate,
  round(100.0 * default_rate, 2) as default_rate
from yearly
order by 1;

-- findings (Q2):
-- lending more than tripled: $2.0B (2013) -> $3.5B (2014, +77%) -> $6.4B (2015, +83%)
-- avg rate fell every year 14.53% -> 12.60%, default rate rose every year 15.60% -> 20.19%
-- (2015 slightly inflated by open 60m loans) -> same squeeze as Q7


-- Q3. Default rate for each segment of each borrower attribute
-- Only application-day fields here (no payment/settlement fields -> no leakage)
-- risk_index = segment default rate / overall default rate (1.0 = average)
create or replace view analytics.v_risk_drivers as
with base as (
  select
    f.is_default,
    f.term_months,
    p.purpose_group,
    b.home_ownership,
    b.income_band, b.income_band_order,
    b.emp_length_band, b.emp_length_band_order,
    b.verification_status,
    c.fico_band, c.fico_band_order,
    c.dti_band, c.dti_band_order,
    c.revol_util_band, c.revol_util_band_order
  from core.fact_loans f
  join core.dim_borrower b on b.borrower_key = f.borrower_key
  join core.dim_credit_profile c on c.credit_key = f.credit_key
  join core.dim_purpose p on p.purpose_key = f.purpose_key
  where f.is_resolved = 1
),

segments as (
  select 'FICO score' as driver, fico_band as segment, fico_band_order as sort_order,
         count(*) as loans, avg(is_default) as default_rate
  from base group by fico_band, fico_band_order

  union all
  select 'Debt-to-income', dti_band, dti_band_order, count(*), avg(is_default)
  from base group by dti_band, dti_band_order

  union all
  select 'Annual income', income_band, income_band_order, count(*), avg(is_default)
  from base group by income_band, income_band_order

  union all
  select 'Credit utilisation', revol_util_band, revol_util_band_order, count(*), avg(is_default)
  from base group by revol_util_band, revol_util_band_order

  union all
  select 'Employment length', emp_length_band, emp_length_band_order, count(*), avg(is_default)
  from base group by emp_length_band, emp_length_band_order

  union all
  select 'Home ownership', home_ownership, 0, count(*), avg(is_default)
  from base group by home_ownership

  union all
  select 'Income verification', verification_status, 0, count(*), avg(is_default)
  from base group by verification_status

  union all
  select 'Loan purpose', purpose_group, 0, count(*), avg(is_default)
  from base group by purpose_group

  union all
  select 'Loan term', cast(term_months as text) || ' months', 0, count(*), avg(is_default)
  from base group by term_months
)
select
  driver,
  segment,
  sort_order,
  loans,
  round(100.0 * default_rate, 2) as default_rate_pct,
  round(default_rate / (select avg(is_default) from base), 2) as risk_index
from segments;

-- results
select driver, segment, loans, default_rate_pct, risk_index
from analytics.v_risk_drivers
order by 1, 5 desc;

-- findings (Q3):
-- portfolio default rate 18.81%
-- term is the biggest separator: 60m 32.6% vs 36m 14.1% (60m slightly inflated, some still open)
-- fico: clear gradient, 660-679 = 23.4% down to 750+ = 7.6% (3x)
-- dti 30%+ = 28.0% vs 0-10% = 13.5%; income <40k = 22.2% vs 150k+ = 13.6%
-- utilisation 100%+ = 25.5% vs 0-30% = 15.2%
-- verification paradox: verified 21.8% vs not verified 13.6%
--   -> LC verified the riskier-looking applicants, so verification is a marker of risk not a cause
-- small business riskiest purpose (27.5%), car and credit card safest (14.6%, 15.8%)
-- renters 21.6% vs mortgage 16.5%
-- employment length barely matters (17.9-19.4%) BUT unknown = 23.9% -> missing is a risk signal
-- tiny segments (income unknown=2, dti unknown=10, home other=3) are noise, ignore


-- Q4. Which attributes separate good vs bad borrowers the most?
-- spread = riskiest segment minus safest segment (in percentage points)
-- ignoring tiny segments under 1000 loans
select
  driver,
  min(default_rate_pct) as safest_segment,
  max(default_rate_pct) as riskiest_segment,
  max(default_rate_pct) - min(default_rate_pct) as spread_pp,
  rank() over (order by max(default_rate_pct) - min(default_rate_pct) desc) as driver_rank
from analytics.v_risk_drivers
where loans >= 1000
group by 1
order by 5;

-- findings (Q4):
-- top drivers by spread: term (18.6pp), fico (15.7pp), dti (14.4pp) -> these 3 are the main risk levers and will go into the scorecard
-- purpose ranks 4th only because of small business (<1% of loans) -> for the other 99% of loans purpose only ranges 14.6-20.0%
-- employment length spread is all from 'Unknown'; without it only ~1.5pp
-- limitation: spread only compares the 2 extreme segments and ignores segment size


-- Q5. Riskiest and safest borrower profiles (FICO band x DTI band x term)
-- only profiles with 2000+ resolved loans so the rates are reliable
with profiles as (
  select
    c.fico_band,
    c.dti_band,
    f.term_months,
    count(*) as loans,
    avg(f.is_default) as default_rate
  from core.fact_loans f
  join core.dim_credit_profile c on c.credit_key = f.credit_key
  where f.is_resolved = 1
  group by 1,2,3
  having count(*) >= 2000
),
ranked as (
  select
    *,
    rank() over (order by default_rate desc) as risky_rank,
    rank() over (order by default_rate) as safe_rank
  from profiles
)
select
  case when risky_rank <= 5 then 'Riskiest 5' else 'Safest 5' end as bucket,
  fico_band,
  dti_band,
  term_months,
  loans,
  round(100.0 * default_rate, 2) as default_rate
from ranked
where risky_rank <= 5 or safe_rank <= 5
order by default_rate desc;

-- findings (Q5):
-- riskiest profile: fico 660-679 + dti 30%+ + 60m = 51.4% default
-- safest profile: fico 750+ + dti 10-20% + 36m = 4.3% -> 12x gap from riskiest
-- all 5 riskiest are 60-month, all 5 safest are 36-month -> term confirmed as top driver
-- risk compounds: each factor alone is 23-33%, combined it's 51%
-- fico outweighs dti at the top: 750+ with dti 20-30% (6.5%) safer than 720-749 with dti 0-10% (6.9%)
-- riskiest 5 profiles = ~60k resolved loans (~8% of book) -> recommend lending to candidates for 36m-only, repricing or decline


-- Q6. Pricing vs risk: is the interest we earn enough to cover the losses?
-- all % are over the life of the loan (not per year), resolved loans only
-- interest_yield = interest received / amount lent
-- loss_rate      = loss after recoveries / amount lent
-- net_return     = everything we got back minus what we lent, / amount lent
-- caveat: resolved 60-month loans from 2014-15 are skewed (many still open)
select
  g.grade,
  f.term_months,
  count(*) as loans,
  round(avg(f.int_rate_pct), 2) as avg_rate,
  round(100.0 * avg(f.is_default), 2) as default_rate,
  round(100.0 * avg(f.lgd), 1) as avg_lgd,
  round(100.0 * sum(f.interest_received) / sum(f.funded_amount), 2) as interest_yield,
  round(100.0 * sum(f.loss_amount) / sum(f.funded_amount), 2) as loss_rate,
  round(100.0 * sum(f.net_return) / sum(f.funded_amount), 2) as net_return_pct,
  case when sum(f.net_return) < 0 then 'Loss-making' else 'Profitable' end as verdict
from core.fact_loans f
join core.dim_grade g on g.grade_key = f.grade_key
where f.is_resolved = 1
group by 1,2
order by 1,2;

-- findings (Q6):
-- every segment shows a positive LIFETIME return, but before costs (servicing ~1%,funding, operations) 
-- and not annualised -> 0.47% over 5 years is ~0.1%/year
-- best returns are in the middle: B-36 8.91%, C-60 8.74%
-- risk is NOT rewarded at the top: G-60 has 49% default for 0.47% return
--   G-60 loss rate (35.69%) is higher than its interest yield (35.30%)
--   -> E-G 60m are effectively loss-making after costs. riskiest grades are under-priced
-- term is not priced: same grade costs almost the same at 36m and 60m
--   (D: 17.19% vs 17.26%) but 60m defaults much more (D: 23.8% vs 36.2%)
--   -> recommend a term premium or 36m-only for E-G
-- LGD ~89-92% in every grade -> only ~10c per dollar recovered after default
-- caveat: 60m results slightly pessimistic (some still open)


-- Q7. Quarterly default trend, 36-month loans only
-- (all 36-month loans from 2013-2015 had finished by end of 2018, so quarters are comparable)
with quarterly as (
  select
    d.year_quarter,
    count(*) as loans,
    avg(f.int_rate_pct) as avg_rate,
    avg(f.is_default) as default_rate
  from core.fact_loans f
  join core.dim_date d on d.date_key = f.issue_date_key
  where f.term_months = 36
  group by 1
)

select
  year_quarter,
  loans,
  round(avg_rate, 2) as avg_rate,
  round(100.0 * default_rate, 2) as default_rate,
  -- change vs previous quarter, in percentage points
  round(100.0 * (default_rate - lag(default_rate) over (order by year_quarter)), 2) as change_pp
from quarterly
order by year_quarter;

-- Q7b. is it mix or real deterioration? default rate by grade by year (36m only)
select
  g.grade,
  round(100.0 * avg(case when d.year = 2013 then f.is_default end), 2) as dr_2013,
  round(100.0 * avg(case when d.year = 2014 then f.is_default end), 2) as dr_2014,
  round(100.0 * avg(case when d.year = 2015 then f.is_default end), 2) as dr_2015
from core.fact_loans f
join core.dim_grade g on g.grade_key = f.grade_key
join core.dim_date d on d.date_key = f.issue_date_key
where f.term_months = 36
group by 1
order by 1;

-- findings (Q7 + Q7b): growth came at the cost of loan quality
-- 36m volume grew ~5x (17,988 loans in 2013-Q1 -> 88,810 in 2015-Q4)
-- at the same time avg interest rate fell 13.29% -> 10.96%
-- and default rate rose 12.59% -> 14.82% -> margin squeezed from both sides
-- Q7b shows this is real deterioration, not mix shift: default rose WITHIN every grade
-- grade drift: a 2015 'C' (19.4%) was as risky as a 2013 'D' (20.4%)
--   -> borrowers were under-graded and therefore under-priced
-- riskier grades drifted the most (A +19% relative, D +29%, F +58%), where returns were already thin (Q6)
-- recommendation: recalibrate grades on recent outcomes, monitor default by grade x vintage quarterly
-- (context, not from this data: LC raised rates and tightened standards in 2016)


-- Q8a. Vintage snapshot: % of each year's loans that had defaulted by month 6, 12, 18, 24 and by the end
-- months_paid = months from issue to last payment, i.e. roughly when they stopped paying
-- 36-month loans only
select
  d.year as vintage,
  count(*) as loans,
  round(100.0 * sum(case when f.is_default = 1 and coalesce(f.months_paid, 0) <= 6  then 1 else 0 end) / count(*), 2) as by_month_6,
  round(100.0 * sum(case when f.is_default = 1 and coalesce(f.months_paid, 0) <= 12 then 1 else 0 end) / count(*), 2) as by_month_12,
  round(100.0 * sum(case when f.is_default = 1 and coalesce(f.months_paid, 0) <= 18 then 1 else 0 end) / count(*), 2) as by_month_18,
  round(100.0 * sum(case when f.is_default = 1 and coalesce(f.months_paid, 0) <= 24 then 1 else 0 end) / count(*), 2) as by_month_24,
  round(100.0 * sum(case when f.is_default = 1 then 1 else 0 end) / count(*), 2) as by_end
from core.fact_loans f
join core.dim_date d on d.date_key = f.issue_date_key
where f.term_months = 36
group by 1
order by 1;


-- Q8b. Full vintage curve (month 0 to 36) for the Power BI line chart
-- step 1: count defaults per vintage per month they stopped paying
-- step 2: for every month 0-36, add up all defaults up to that month
--         (join on default_month <= month_on_book gives a running total)
create or replace view analytics.v_vintage_curve as

with vintage_size as (
  select d.year as vintage_year, count(*) as loans
  from core.fact_loans f
  join core.dim_date d on d.date_key = f.issue_date_key
  where f.term_months = 36
  group by 1
),

defaults_by_month as (
  select
    d.year as vintage_year,
    least(coalesce(f.months_paid, 0), 36) as default_month,  -- never paid = 0 months paid
    count(*) as defaults
  from core.fact_loans f
  join core.dim_date d on d.date_key = f.issue_date_key
  where f.term_months = 36
    and f.is_default = 1
  group by 1, 2
),
months as (
  select generate_series(0, 36) as month_on_book -- every month from 0 to 36
)
select
  v.vintage_year,
  m.month_on_book,
  v.loans,
  round(100.0 * coalesce(sum(dm.defaults), 0) / v.loans, 2) as cumulative_default_pct
from vintage_size v
cross join months m
left join defaults_by_month dm
  on dm.vintage_year = v.vintage_year
 and dm.default_month <= m.month_on_book
group by 1,2,3;

-- quick check of the curve
select *
from analytics.v_vintage_curve
where month_on_book in (6, 12, 24, 36)
order by vintage_year, month_on_book;

-- findings (Q8a + Q8b): vintage analysis, 36-month loans
-- every newer vintage is worse at every checkpoint
--   by end: 2013 12.33% -> 2014 13.73% -> 2015 14.88% (+21% relative)
-- early warning: 2015 was already 18% worse at month 6 (1.86 vs 1.57)
--   and 25% worse at month 12 (5.27 vs 4.23) -> visible ~2 years before the loans finished
-- months 0-3 almost identical across vintages; 2015 pulls ahead from month ~4-5 and the gap keeps widening 
-- timing: ~35% of defaults happen by month 12, ~78% by month 24
--   steepest part of the curve is months ~7-20, flattens after month 30 -> first 2 years are the danger zone
-- curve shape is the same each year, only the level rises -> problem is who got approved, not a change in borrower behaviour after approval
-- validation: Q8b curve matches Q8a exactly at months 6/12/18/24/36


