-- ===========================================================================
-- Bronze layer: materialization with governance metadata
--
-- The raw CSV load (GCS -> bronze.transactions_stg) is a BigQuery LOAD JOB, free
-- and without SQL, started by notebook 01. This script is the next step: it adds
-- ingestion_timestamp and source_file, which record the file each row came from.
--
-- NOT partitioned, on purpose: the load happens only once, so partitioning by
-- ingestion date would create a single partition.
-- ===========================================================================

CREATE OR REPLACE TABLE `${PROJECT_ID}.bronze.transactions` AS
SELECT
  s.*,
  CURRENT_TIMESTAMP() AS ingestion_timestamp,
  'gs://${BUCKET_NAME}/raw/train/fraudTrain.csv'         AS source_file
FROM `${PROJECT_ID}.bronze.transactions_stg` AS s
