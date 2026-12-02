-- 06_expected_loss_and_scorecard.sql
-- how much do we expect to lose, and can we spot risky borrowers at application?
-- part A: expected loss = PD x EAD x LGD, and a provision estimate for loans still open
-- part B: a points-based risk scorecard built from previous findings, then tested


-- ============ PART A: EXPECTED LOSS ============

-- A. loss broken into its 3 parts by grade (finished loans only)
-- PD  = share of loans that defaulted
-- EAD = what was still owed at default, as % of the original loan
-- LGD = share of that owed amount that was never recovered
-- PD x EAD x LGD = expected loss as % of the loan
with stats as (
  select
    g.grade,
    count(*) as loans,
    avg(f.is_default) as pd,
    sum(f.ead) / sum(case when f.is_default = 1 then f.funded_amount end) as ead_ratio,
    sum(case when f.is_default = 1 then f.loss_amount end) / sum(f.ead) as lgd,
    avg(f.funded_amount) as avg_loan,
    sum(f.loss_amount) / sum(f.funded_amount) as actual_loss_rate
  from core.fact_loans f
  join core.dim_grade g on g.grade_key = f.grade_key
  where f.is_resolved = 1
  group by 1
)
select
  grade,
  loans,
  round(100.0 * pd, 2) as pd_pct,
  round(100.0 * ead_ratio, 1) as ead_pct_of_loan,
  round(100.0 * lgd, 1) as lgd_pct,
  round(100.0 * pd * ead_ratio * lgd, 2) as expected_loss_pct,
  round(100.0 * actual_loss_rate, 2) as actual_loss_pct,
  round(pd * ead_ratio * lgd * avg_loan, 0) as expected_loss_per_loan
from stats
order by 1;

-- findings (A):
-- expected loss (PD x EAD x LGD) is within ~1pp of the actual loss for every grade -> breakdown checks out
-- LGD is flat at ~89-90% for every grade -> only ~10% recovered after default regardless of grade
--   (unsecured loans), so LGD doesn't explain the difference in losses
-- PD rises 9x (A 5.4% -> G 48.2%) AND EAD rises 51% -> 82% of the loan:
--   riskier borrowers default earlier, before repaying much
-- both together -> expected loss rises 14x (2.45% -> 35.17% of the loan), $359 -> $7,238 per loan (20x)
-- G expects to lose 35% of the loan while charging ~26% a year -> explains thin G returns in Q6


-- ============ PART B: RISK SCORECARD ============

--- B1. points for each loan, using only info known at application (no payment fields = no leakage)
-- points = how many percentage points the segment's default rate is below the
-- portfolio average of 18.81% (from Q3), rounded. safer than average = positive, riskier = negative
-- segments with very few loans (dti unknown 10, income unknown 2, home other 3) get 0
-- left out on purpose:
--   grade -> lending club's own model, used as the benchmark instead
--   income verification -> lending club chose who to verify, so it marks risk rather than causing it (Q3)
-- ntile(5) then splits all loans into 5 equal groups by score: 1 = riskiest, 5 = safest
create or replace view analytics.v_loan_scores as
with points as (
  select
    f.loan_id,
    f.is_default,
    f.is_resolved,
    f.int_rate_pct,
    g.grade,
    d.year,
    case c.fico_band                -- 23.35 / 19.97 / 15.91 / 12.12 / 7.64
      when '660-679' then -5
      when '680-699' then -1
      when '700-719' then 3
      when '720-749' then 7
      else 11
    end as fico_pts,
    case when f.term_months = 36    -- 14.07 / 32.63
      then 5 else -14
    end as term_pts,
    case c.dti_band                 -- 13.53 / 16.78 / 21.70 / 27.96
      when '0-10%' then 5
      when '10-20%' then 2
      when '20-30%' then -3
      when '30%+' then -9
      else 0
    end as dti_pts,
    case c.revol_util_band          -- 15.24 / 18.31 / 20.43 / 21.47 / 25.49 / 19.88
      when '0-30%' then 4
      when '30-60%' then 1
      when '60-90%' then -2
      when '90-100%' then -3
      when '100%+' then -7
      else -1
    end as util_pts,
    case b.income_band              -- 22.18 / 20.76 / 19.04 / 17.00 / 14.97 / 13.59
      when '< $40k' then -3
      when '$40k-60k' then -2
      when '$60k-80k' then 0
      when '$80k-100k' then 2
      when '$100k-150k' then 4
      when '$150k+' then 5
      else 0
    end as income_pts,
    case b.home_ownership           -- 16.53 / 19.29 / 21.56
      when 'MORTGAGE' then 2
      when 'OWN' then 0
      when 'RENT' then -3
      else 0
    end as home_pts,
    case p.purpose_group            -- small business 27.49 ... car 14.60
      when 'Small Business' then -9
      when 'Car' then 4
      when 'Credit Card' then 3
      when 'Home Improvement' then 2
      when 'Major Purchase' then 1
      else -1                        -- debt consolidation, medical, other (all 20.02)
    end as purpose_pts,
    case b.emp_length_band          -- unknown 23.90, < 1 yr 19.35, 10+ yrs 17.90, rest ~18.7
      when 'Unknown' then -5
      when '< 1 yr' then -1
      when '10+ yrs' then 1
      else 0
    end as emp_pts
  from core.fact_loans f
  join core.dim_grade g on g.grade_key = f.grade_key
  join core.dim_date d on d.date_key = f.issue_date_key
  join core.dim_borrower b on b.borrower_key = f.borrower_key
  join core.dim_credit_profile c on c.credit_key = f.credit_key
  join core.dim_purpose p on p.purpose_key = f.purpose_key
),
scored as (
  select
    *,
    fico_pts + term_pts + dti_pts + util_pts + income_pts + home_pts + purpose_pts + emp_pts as score
  from points
)
select
  *,
  ntile(5) over (order by score, loan_id) as score_band
from scored;

-- notes (b1)
-- highest possible score: +37
--   36m, fico 750+, dti under 10%, utilisation under 30%, income $150k+, mortgage, car loan, 10+ yrs employed
-- lowest possible score: -55
--   60m, fico 660-679, dti 30%+, utilisation over 100%, income under $40k, renting, small business,
--   employment unknown
-- the score is a ranking, not a probability; ntile(5) splits loans into 5 equal groups (1 = riskiest, 5 = safest)
-- loans with the same score can end up in neighbouring bands at the cut-off points (ntile keeps groups equal size)
--   loan_id breaks those ties, so every run puts the same loans in the same band (sql and power bi always match)
-- out-of-time check in 08: the same points rule run on 2013-2014 only, then tested on 2015


-- B2. does it work? default rate should drop steadily from band 1 to band 5
select
  score_band,
  count(*) as loans,
  min(score) as min_score,
  max(score) as max_score,
  round(100.0 * avg(is_default), 2) as default_rate,
  round(avg(int_rate_pct), 2) as avg_rate
from analytics.v_loan_scores
group by 1
order by 1;

-- findings (B2): (B2-B5 numbers updated after the loan_id tie-break; they moved by less than 0.1pp)
-- default rate drops every band: 37.57% -> 23.43% -> 16.99% -> 12.83% -> 7.60%
-- band 1 defaults ~5x more than band 5 -> the score ranks risk correctly
-- band 3 (16.99%) is close to the 18.81% average, as expected (0 points = average)
-- pricing: band 1 defaults 5x more than band 5 but pays only 1.8x the interest (17.13% vs 9.53%)
--   band 1 defaults like grade E (~37.7%) but is priced like grade D (~17.2%) -> under-priced


-- B3. does the score find risk that lending club's grade missed?
-- if default still drops from band 1 to 5 inside the same grade, the score adds new information
select
  grade,
  round(100.0 * avg(case when score_band = 1 then is_default end), 2) as band_1,
  round(100.0 * avg(case when score_band = 2 then is_default end), 2) as band_2,
  round(100.0 * avg(case when score_band = 3 then is_default end), 2) as band_3,
  round(100.0 * avg(case when score_band = 4 then is_default end), 2) as band_4,
  round(100.0 * avg(case when score_band = 5 then is_default end), 2) as band_5,
  round((100.0 * avg(case when score_band = 1 then is_default end))/(100.0 * avg(case when score_band = 5 then is_default end)),1) as band_1vs5
from analytics.v_loan_scores
group by 1
order by 1;

-- findings (B3):
-- inside every grade A-F, default drops steadily from band 1 to band 5
--   -> the score finds risk the grade misses (borrowers with the same grade and int rate have very different risk)
-- grade c band 1 (30.2%) is riskier than grade e band 5 (23.2%), but c pays ~14% interest vs ~20% for e
--   -> the riskier borrower got the cheaper loan
-- grade a band 1 (12.4%) is riskier than grade b band 5 (8.3%)
-- band 1 vs band 5 gap is biggest in the better grades (A 3.0x, B 2.8x) and smaller in F (1.6x)
--   -> the score is most useful for finding hidden risk inside "safe" grades
-- grade g is too small to be reliable (bands don't fall steadily)
-- recommendation: use the score as an overlay on grade: reprice/decline band 1, offer better rates to band 5


-- B5. is the score stable over time? (same pattern every year = not a one-off)
select
  year,
  round(100.0 * avg(case when score_band = 1 then is_default end), 2) as band_1,
  round(100.0 * avg(case when score_band = 2 then is_default end), 2) as band_2,
  round(100.0 * avg(case when score_band = 3 then is_default end), 2) as band_3,
  round(100.0 * avg(case when score_band = 4 then is_default end), 2) as band_4,
  round(100.0 * avg(case when score_band = 5 then is_default end), 2) as band_5
from analytics.v_loan_scores
group by 1
order by 1;

-- findings (B5):
-- default drops from band 1 to band 5 in every year -> the score is stable, not a one-off
-- every band got worse 2013 -> 2015 
-- the riskiest got much worse: band 1 29.2% -> 41.7% (+43%) vs band 5 6.5% -> 8.2% (+27%)
--   -> loosening let in weaker borrowers; lift grows from 4.5x to 5.1x, so the score matters more over time

