-- ===========================================================================
-- 54 · O que a conta de serviço do painel pode ler no BigQuery
--
-- O painel só lê: as views da Gold (que leem a Silver do streaming), os
-- alertas já enviados pelo n8n e os rótulos do holdout, de onde o botão
-- "Enviar fraude" sorteia uma fraude confirmada. Nada é gravado no BigQuery.
-- Executado por painel/deploy.sh.
-- ===========================================================================

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.silver`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON SCHEMA `${PROJECT_ID}.gold`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON TABLE `${PROJECT_ID}.ops.alertas_enviados`
  TO "serviceAccount:${CONTA_PAINEL}";

GRANT `roles/bigquery.dataViewer` ON TABLE `${PROJECT_ID}.bronze.rotulos_holdout`
  TO "serviceAccount:${CONTA_PAINEL}";
