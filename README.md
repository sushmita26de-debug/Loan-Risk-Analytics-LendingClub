# LendingClub Loan Risk Analytics

SQL + Power BI portfolio project - Sushmita De

## 1. Project at a glance

LendingClub was a US peer-to-peer lending platform. It closed that platform at the end of 2020 and became a bank, LendingClub Bank, after buying Radius Bank in 2021. I analysed the 791,538 loans it issued in 2013-2015, a period when its lending tripled.

I set out to answer four questions:

- How did credit quality change as lending grew?
- Which borrower traits drive default?
- Is the risk priced?
- Can a simple scorecard find risk that the lender's own grade misses?

I built a SQL pipeline and a 3-page Power BI report that answers these from each loan's application details, pricing and repayment outcome.

<table>
  <tr>
    <td><b>Source data</b></td>
    <td>LendingClub's accepted-loans file from Kaggle (<a href="https://www.kaggle.com/datasets/wordsforthewise/lending-club">All Lending Club loan data</a>): 2.26M rows x 151 columns. 791,538 loans in scope, &#36;11.9B lent.</td>
  </tr>
  <tr>
    <td><b>What I built</b></td>
    <td>A PostgreSQL pipeline (staging, cleaning, a star schema with 6 dimensions, analysis views), an expected-loss breakdown, an 8-factor risk scorecard with an out-of-time backtest, and a 3-page Power BI report with a cutoff simulator</td>
  </tr>
  <tr>
    <td><b>Skills used</b></td>
    <td>SQL (PostgreSQL), data quality checks, data modelling, credit risk metrics (PD, EAD, LGD), DAX, Power BI, data storytelling</td>
  </tr>
</table>

## 2. Preparing the data

The raw file needed scoping and cleaning before any analysis. I did all of it in SQL, so every fix is a recorded step, with each check's result written as a comment next to it.

| Problem in the raw data | How I fixed it |
|---|---|
| Loans from 2016 onwards were mostly still running (2016: 67.5% finished) | Kept loans issued 2013-2015 (791,538), which are mostly finished, so default can be measured |
| Current and late loans have no final outcome | Default = charged off; running loans left out of default rates, leaving 733,453 finished loans |
| 33 summary rows at the end of the CSV | Removed, since their ID isn't a number |
| Placeholder values: DTI of 999, income of 0 | Set to null (11 values) |
| Extreme incomes, up to \$9.5M | Capped at \$250k for averages, with the raw value kept |
| Employment length missing for about 5% of loans | Labelled "Unknown", which turned out to be a risk signal of its own |
| Tiny purpose categories (educational: 1 loan) | Purposes with under 5,000 loans grouped into "Other" (14 purposes become 8 groups) |
| Settlement and hardship flags, known only after a loan was given | Never used for scoring, to avoid data leakage |
| Text that needed parsing: " 36 months", "10+ years", job titles spelt many ways | Converted to numbers; job titles trimmed, case-folded and mapped (244,596 down to 202,525) |

### Shaping the tables

- Loaded all 151 columns as text into a staging schema first, and cast them only after checking that all 25 numeric columns held valid numbers.
- Built one clean loan table in three steps (typed, enriched, final) and added the risk measures: exposure at default, loss, loss given default, net return and months paid.
- Added bands for FICO, debt-to-income, credit utilisation, income and employment length, each with a sort order for Power BI.
- Used 36-month loans for trend and vintage analysis, since all of them finished by 2018, and default within 24 months for the backtest, since every loan has it.

### The SQL pipeline

| File | What it does |
|---|---|
| [00_setup.sql](sql/00_setup.sql) | Schemas: staging, core, analytics |
| [01_create_staging.sql](sql/01_create_staging.sql) | Raw load as text, plus load checks |
| [02_data_quality_checks.sql](sql/02_data_quality_checks.sql) | Scope and 8 data quality checks |
| [03_cleaning.sql](sql/03_cleaning.sql) | Clean loan table with risk measures and bands |
| [04_star_schema.sql](sql/04_star_schema.sql) | fact_loans and 6 dimensions |
| [05_portfolio_risk_analysis.sql](sql/05_portfolio_risk_analysis.sql) | Business questions: KPIs, drivers, pricing, vintages |
| [06_expected_loss_and_scorecard.sql](sql/06_expected_loss_and_scorecard.sql) | Expected loss and the 8-factor scorecard |
| [07_dashboard_views.sql](sql/07_dashboard_views.sql) | Score band and cutoff strategy views |
| [08_score_backtest.sql](sql/08_score_backtest.sql) | Scorecard backtest, 2013-14 -> 2015 |

## 3. Data model and DAX

![Power BI model view: fact_loans in the centre, joined to dim_date, dim_geography, dim_grade, dim_purpose, dim_borrower and dim_credit_profile](images/star-schema.png)

*Star schema: one fact table at loan grain, joined to 6 dimensions.*

### Risk methods

- Expected loss: each grade's loss is split into probability of default (PD), exposure at default (EAD) and loss given default (LGD). PD x EAD x LGD lands within about 1 pp of actual losses. LGD is flat at about 90%, so PD and EAD drive the 14x rise in losses from grade A to G.
- Scorecard: 8 factors known at application. Each band's points are the portfolio default rate minus that band's own, in percentage points, and loans fall into 5 equal score bands. LendingClub's grade is kept as the benchmark.
- Backtest: the same rule applied to 2013-14 loans only, frozen, then used to score 2015 loans with the 2013-14 band cut-offs, and judged on ranking, lift and PSI.

### DAX highlights

| Measure | How it works |
|---|---|
| Default Rate | AVERAGE over is_default, which is blank for loans still running, so only finished loans count |
| Loss Rate and Net Return % | Losses or net return divided by the amount lent on finished loans only |
| PSI | SUMX over the score bands, comparing each band's share of 2015 loans with its share of 2013-14 loans |
| Cutoff simulator | A what-if slider sets the minimum score, and REMOVEFILTERS finds the matching cutoff row, so the cards and charts always agree |
| Dynamic title | A text measure rewrites the simulator chart's title with the approval rate, default rate and losses avoided as the slider moves |

## 4. The dashboard, page by page

Each page answers one business question. Every chart title states its finding, a footnote states the data scope, and colours keep one meaning across pages: brown for default and loss, green for interest and return, grey for earlier years.

### Portfolio Risk Overview

![Portfolio Risk Overview page: KPI cards, loan volume against interest and default rates by quarter, vintage default curves, default rate by grade and year, and a FICO by term by DTI heatmap](images/page1-portfolio-risk-overview.jpg)

**Answers:** How did credit quality change as lending tripled?

**Shows:** KPI cards, loans vs interest rate vs default rate by quarter, vintage curves with month 6 and month 12 markers, default rate by grade and year, and a FICO x term x DTI heatmap, with Region, Purpose and Grade slicers.

### Pricing & Scorecard

![Pricing and Scorecard page: interest earned vs amount lost by grade and term, PD, EAD and LGD cards, default rate vs interest rate by score band, and the backtest with lift and PSI](images/page2-pricing-and-scorecard.jpg)

**Answers:** Is the risk priced, and can a simple score find it?

**Shows:** interest earned vs amount lost by grade for 36- and 60-month loans, PD, EAD and LGD cards, default rate vs interest rate by score band, and the 2013-14 vs 2015 backtest with lift and PSI, with Region and Purpose slicers.

### Cut-off Simulator

![Cut-off Simulator page: minimum-score slider, cards for approval rate, default rate, losses avoided and change in net return, and the trade-off charts](images/page3-cutoff-simulator.jpg)

**Answers:** What if we declined the riskiest borrowers?

**Shows:** a minimum-score slider, cards for approval rate, default rate, losses avoided and change in net return, the default-rate trade-off curve, and losses avoided vs change in return.

## 5. What the analysis found

Six findings, each with the action it supports. All figures cover loans issued 2013-2015.

| Insights | Recommended actions |
|---|---|
| **Growth hurt credit quality.** Lending tripled while 36-month rates fell from 13.3% to 11.0% and defaults rose from 12.6% to 14.8%, inside every grade. By month 12, 2015 loans were already 25% worse than 2013 loans. | Recalibrate grades on recent outcomes, and track default by grade and vintage every quarter from month 6 |
| **Risk compounds.** Term, FICO and debt-to-income matter most: the safest profile defaults at 4.3%, the riskiest at 51.4%. | Offer only 36-month terms, or reprice, for borrowers with low FICO and high debt-to-income |
| **The riskiest loans are under-priced.** 60-month grade G loans lost 35.7% of the amount lent and earned 35.3%. A grade D loan costs about the same at 36 and 60 months (17.2% vs 17.3%) but defaults far more often (23.8% vs 36.2%). | Add a term premium to 60-month loans and offer grades E-G only at 36 months |
| **The scorecard ranks risk 5x, but pricing moves only 1.8x.** Default falls from 37.6% to 7.6% across the score bands, while rates only fall from 17.1% to 9.5%. | Use the score alongside grade: reprice band 1 and offer better rates to band 5 |
| **It holds up on unseen loans.** Built on 2013-14 loans, it still ranked 2015 loans (lift 3.4x vs 3.6x, PSI 0.006), and 2015 borrowers in the same band defaulted more while paying less. | Monitor band default rates and PSI every quarter, and recalibrate the points when bands drift |
| **Acting on it is a trade-off.** Declining the riskiest 2.6% of loans avoids \$114M of losses and adds \$13M of return. Declining the riskiest 20% cuts the default rate from 18.8% to 14.4% and avoids \$631M of losses, but gives up \$105M of return. | Decline the lowest-scoring 2-3% now, and set any deeper cutoff against funding costs |

## Files in this repo

| File | What it is |
|---|---|
| [README.pdf](README.pdf) | This write-up as a PDF |
| [Dashboard_Snapshots.pdf](Dashboard_Snapshots.pdf) | Screenshots of the 3 dashboard pages |
| [LendingClub_Dashboard_Loan_Risk_Analytics.pbit](LendingClub_Dashboard_Loan_Risk_Analytics.pbit) | Power BI template (report and data model, no data) |
| [sql/](sql) | 9 SQL scripts, numbered 00-08 in run order |
