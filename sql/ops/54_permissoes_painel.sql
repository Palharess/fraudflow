-- ===========================================================================
-- 54 · What the dashboard service account can read in BigQuery
--
-- The dashboard only reads: the Gold views (which read the streaming Silver table),
-- the alerts already sent by n8n, and the holdout labels, from which the "Send
-- fraud" button picks a confirmed fraud. Nothing is written to BigQuery. Run by
-- painel/deploy.sh.
-- ===========================================================================

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.silver`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.gold`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON TABLE `${PROJECT_ID}.ops.alertas_enviados`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON TABLE `${PROJECT_ID}.bronze.rotulos_holdout`
  TO "serviceAccount:${CONTA_PAINEL}";
