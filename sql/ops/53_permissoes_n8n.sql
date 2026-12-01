-- ===========================================================================
-- 53 · O que a conta de serviço do n8n pode ler e gravar no BigQuery
--
-- Leitura das camadas que as rotinas consultam e gravação só onde o n8n
-- registra: o dataset ops e a tabela da avaliação diária. O resto da Gold e a
-- Silver ficam somente leitura. Rodar depois dos scripts 50 a 52.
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
