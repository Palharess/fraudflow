-- ===========================================================================
-- 53 · What the n8n service account can read and write in BigQuery
--
-- Reads the layers its routines query, and writes only where n8n keeps records:
-- the ops dataset and the daily evaluation table. The rest of Gold and Silver are
-- read-only. Run after scripts 50 to 52.
-- ===========================================================================

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.silver`
  TO "serviceAccount:${CONTA_N8N}";

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.gold`
  TO "serviceAccount:${CONTA_N8N}";

GRANT `roles/bigquery.dataViewer` ON TABLE `${PROJECT_ID}.bronze.rotulos_holdout`
  TO "serviceAccount:${CONTA_N8N}";

GRANT `roles/bigquery.dataEditor` ON SCHEMA `${PROJECT_ID}.ops`
  TO "serviceAccount:${CONTA_N8N}";

GRANT `roles/bigquery.dataEditor` ON TABLE `${PROJECT_ID}.gold.avaliacao_modelo_diaria`
  TO "serviceAccount:${CONTA_N8N}";
