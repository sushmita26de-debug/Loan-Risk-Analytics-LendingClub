-- 07_dashboard_views.sql
-- views for the 2 new power bi visuals, plus a slim score table for the data model
-- 1. v_score_band      : score and band for each loan, joins 1:1 to fact_loans in power bi
-- 2. v_mispricing_map  : grade x score band -> do borrowers with the same grade earn us the same return?
--                        (B3 showed default rates differ inside a grade; this puts it in dollars)
-- 3. v_cutoff_strategy : one row per score cut-off -> what happens if we decline everyone below it?
-- outcome measures use resolved loans only, same as 05 and 06
-- run after 06 (all 3 views build on analytics.v_loan_scores)
-- note: re-running 04 drops these views (cascade), so re-run 05, 06 and 07 after it


-- 1. v_score_band: only the 3 columns power bi needs from the scorecard
-- v_loan_scores also repeats grade, rate, default etc. that are already in fact_loans
create or replace view analytics.v_score_band as
select
  loan_id,
  score,
  score_band
from analytics.v_loan_scores;

-- check: 5 bands of ~158,300 loans each, 791,538 in total
select
  score_band,
  count(*) as loans,
  min(score) as min_score,
  max(score) as max_score
from analytics.v_score_band
group by 1
order by 1;


-- 2. v_mispricing_map: return by grade x score band, resolved loans
-- same grade = roughly the same interest rate, so if the score finds different risk
-- inside a grade, it should also find different returns
-- all % are over the life of the loan and before costs (same as Q6)
-- pct_60m explains cells: band 1 is mostly 60m loans (-14 points)
-- is_small_cell flags cells under 1,000 loans so power bi can grey them out
create or replace view analytics.v_mispricing_map as
select
  s.grade,
  s.score_band,
  count(*) as loans,
  round(100.0 * avg(case when f.term_months = 60 then 1 else 0 end), 1) as pct_60m,
  round(avg(f.int_rate_pct), 2) as avg_rate,
  round(100.0 * avg(f.is_default), 2) as default_rate_pct,
  round(100.0 * sum(f.interest_received) / sum(f.funded_amount), 2) as interest_yield_pct,
  round(100.0 * sum(f.loss_amount) / sum(f.funded_amount), 2) as loss_rate_pct,
  round(100.0 * sum(f.net_return) / sum(f.funded_amount), 2) as net_return_pct,
  round(sum(f.net_return), 0) as net_return_usd,
  case when count(*) < 1000 then 1 else 0 end as is_small_cell
from analytics.v_loan_scores s
join core.fact_loans f on f.loan_id = s.loan_id
where f.is_resolved = 1
group by 1, 2;

-- 2a. net return % as a grade x band grid (same layout as B3)
select
  grade,
  max(case when score_band = 1 then net_return_pct end) as band_1,
  max(case when score_band = 2 then net_return_pct end) as band_2,
  max(case when score_band = 3 then net_return_pct end) as band_3,
  max(case when score_band = 4 then net_return_pct end) as band_4,
  max(case when score_band = 5 then net_return_pct end) as band_5,
  sum(loans) as loans
from analytics.v_mispricing_map
group by 1
order by 1;

-- 2b. robustness: the same grid on the 2013 vintage only
-- resolved 60m loans from 2014-15 lean towards defaults (the ones still paying aren't counted yet),
-- and band 1 is mostly 60m, which could make band 1 look worse than it really is
-- 2013 loans had all finished by the end of 2018 (36m and 60m), so this grid has no such bias
-- if band 1 still trails band 5 inside each grade here, the finding holds
select
  s.grade,
  round(100.0 * sum(case when s.score_band = 1 then f.net_return end)
              / sum(case when s.score_band = 1 then f.funded_amount end), 2) as band_1,
  round(100.0 * sum(case when s.score_band = 2 then f.net_return end)
              / sum(case when s.score_band = 2 then f.funded_amount end), 2) as band_2,
  round(100.0 * sum(case when s.score_band = 3 then f.net_return end)
              / sum(case when s.score_band = 3 then f.funded_amount end), 2) as band_3,
  round(100.0 * sum(case when s.score_band = 4 then f.net_return end)
              / sum(case when s.score_band = 4 then f.funded_amount end), 2) as band_4,
  round(100.0 * sum(case when s.score_band = 5 then f.net_return end)
              / sum(case when s.score_band = 5 then f.funded_amount end), 2) as band_5,
  count(*) as loans
from analytics.v_loan_scores s
join core.fact_loans f on f.loan_id = s.loan_id
where f.is_resolved = 1
  and s.year = 2013
group by 1
order by 1;

-- findings (2):
-- 2a (all years): band 1 earns the least inside grades B-F (e.g. D 3.77% vs 7.46% for band 5, E 1.61% vs 5.81%)
-- 2b (2013 only, every loan finished): the pattern reverses in grades B-F (e.g. D 18.28% vs 15.13%)
--   -> 2a is driven by unfinished loans, not by the score:
--      band 1 is mostly 60m loans; the 2014-15 60m loans that have finished are mostly early defaults,
--      while the ones still paying aren't counted yet
--   -> in finished data, lifetime return also favours 60m loans (5 years of interest instead of 3)
-- grade a is the exception: band 1 earns far less than band 5 in 2013 too (1.69% vs 8.43%)
-- -> lifetime return can't be compared fairly across bands with different term mixes;
--    "same grade, different return" does not hold up, so this view is not robust enough for the dashboard
--    (08 compares bands on 24-month default instead, which every loan has)


-- 3. v_cutoff_strategy: what if we only approved loans scoring at or above a cut-off?
-- one row per score that appears in the data; the lowest score = approve everyone = today's book
-- step 1: totals per score
-- step 2: running totals from the best score down = the approved book at each cut-off
-- step 3: compare each approved book with the full book
-- resolved loans only, because outcome, loss and return are only known once a loan has finished
-- net_return_change: positive = the smaller book earns more in total (the declined loans were losing money)
--                    negative = profit given up by declining them
-- caveats: assumes declined borrowers would have behaved the same,
--          and the points were set on this same data (in-sample)
create or replace view analytics.v_cutoff_strategy as
with by_score as (
  select
    s.score,
    count(*) as loans,
    sum(f.funded_amount) as funded,
    sum(f.is_default) as defaults,
    sum(f.loss_amount) as loss,
    sum(f.net_return) as net_return
  from analytics.v_loan_scores s
  join core.fact_loans f on f.loan_id = s.loan_id
  where f.is_resolved = 1
  group by 1
),
approved as (
  select
    score as min_score,
    sum(loans) over w as loans,
    sum(funded) over w as funded,
    sum(defaults) over w as defaults,
    sum(loss) over w as loss,
    sum(net_return) over w as net_return
  from by_score
  window w as (order by score desc)
),
full_book as (
  select
    sum(loans) as loans,
    sum(funded) as funded,
    sum(defaults) as defaults,
    sum(loss) as loss,
    sum(net_return) as net_return
  from by_score
)
select
  a.min_score,
  round(100.0 * a.loans / b.loans, 2) as approval_rate_pct,
  a.loans as approved_loans,
  b.loans - a.loans as declined_loans,
  round(b.funded - a.funded, 0) as funded_declined,
  round(100.0 * a.defaults / a.loans, 2) as default_rate_pct,
  round(100.0 * a.defaults / a.loans - 100.0 * b.defaults / b.loans, 2) as default_rate_change_pp,
  round(100.0 * a.loss / a.funded, 2) as loss_rate_pct,
  round(100.0 * a.net_return / a.funded, 2) as net_return_pct,
  round(b.loss - a.loss, 0) as losses_avoided,
  round(a.net_return - b.net_return, 0) as net_return_change
from approved a
cross join full_book b;

-- 3a. check: the lowest cut-off approves everyone, so it should match Q1
-- expect approval 100%, default 18.81%, loss rate 12.07%, net return 7.37%, 0 avoided
select *
from analytics.v_cutoff_strategy
order by min_score
limit 1;

-- 3b. the trade-off between 60% and 100% approval, $ in millions
-- ~80% approval is roughly "decline score band 1"
select
  min_score,
  approval_rate_pct,
  default_rate_pct,
  default_rate_change_pp,
  loss_rate_pct,
  net_return_pct,
  round(losses_avoided / 1000000, 1) as losses_avoided_m,
  round(net_return_change / 1000000, 1) as net_return_change_m
from analytics.v_cutoff_strategy
where approval_rate_pct >= 60
order by min_score;

-- findings (3):
-- 3a: approving everyone reproduces Q1 exactly (733,453 resolved loans, 18.81% default, 12.07% loss, 7.37% return)
-- the best cut-off for total return (before costs) is very shallow:
--   declining scores below -25 (2.6% of loans) avoids $114M of losses and adds $13M of net return
--   total net return peaks there, and falls below today's level from -19 (92.7% approval)
-- deeper cuts trade profit for safety, e.g. ~80% approval (score -10 and up):
--   default 18.81% -> 14.44% (-4.4pp), losses avoided $631M, net return given up $105M,
--   but return per $ lent rises 7.37% -> 8.43%
--   -> once funding and servicing costs are counted, the best cut-off would move deeper than -25
-- caveat: returns are lifetime and before costs; 60m loans still open are left out (same caveat as Q6)
