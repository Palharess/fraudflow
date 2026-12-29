-- ===========================================================================
-- 21 · gold.fraud_analytics
--
-- Business intelligence layer: fraud aggregates by category, hour and state. This
-- is what a BI tool such as Looker Studio reads.
--
-- NO date in the GROUP BY, on purpose: with ~2,400 transactions a day for 17,136
-- possible combinations, grouping by day would leave almost one row per
-- transaction, and the fraud rate would be either 0% or 100%. Without the date
-- there are at most 17,136 rows with ~76 transactions each, and the rate becomes
-- meaningful.
--
-- It does not feed the model. Any aggregation is fine here, because nothing in
-- this table goes into the TRANSFORM.
-- ===========================================================================

CREATE OR REPLACE TABLE `${PROJECT_ID}.gold.fraud_analytics` AS
SELECT
  category,
  EXTRACT(HOUR FROM transaction_ts)                        AS hour,
  customer_state,

  COUNT(*)                                                 AS transactions,
  COUNTIF(is_fraud = 1)                                    AS frauds,
  ROUND(100 * SAFE_DIVIDE(COUNTIF(is_fraud = 1), COUNT(*)), 4)
                                                           AS fraud_rate_pct,
  ROUND(SUM(amount), 2)                                    AS total_amount,
  ROUND(SUM(IF(is_fraud = 1, amount, 0)), 2)               AS fraud_amount,
  ROUND(AVG(amount), 2)                                    AS avg_ticket,
  ROUND(AVG(IF(is_fraud = 1, amount, NULL)), 2)            AS avg_ticket_fraud
FROM `${PROJECT_ID}.silver.transactions`
GROUP BY category, hour, customer_state;
