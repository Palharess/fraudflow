# Orquestração com n8n

O n8n roda numa VM do Compute Engine e automatiza as rotinas do FraudFlow. Os
workflows ficam versionados em [`workflows/`](workflows/), exportados do
próprio n8n.

| Workflow | Quando | O que faz |
|---|---|---|
| `00 · Avisar falhas de workflow` | quando outro workflow falha | Manda um e-mail com o workflow, o nó e o erro. É o *error workflow* de todos os outros. O mesmo erro repetido só é avisado de novo depois de 30 minutos, com a contagem das repetições |
| `01 · Saúde do FraudFlow` | a cada 5 min | Verifica as duas APIs (`/health`), o job do Dataflow e a pontuação do streaming. Grava cada verificação em `ops.verificacoes_saude` e avisa por e-mail quando um componente muda de estado |
| `02 · Alerta de fraude por e-mail` | a cada minuto | Busca as transações barradas (REVISAR e BLOQUEAR) ainda não avisadas, manda um e-mail com todas e registra o envio em `ops.alertas_enviados` |
| `03 · Avaliação diária do modelo` | todo dia às 6h | Batch: junta as decisões do dia aos rótulos do holdout, grava `gold.avaliacao_modelo_diaria` e manda o relatório |
| `04 · Gerar transações` | dias úteis às 9h, ou à mão | Dispara o Cloud Run Job `fraudflow-gerador` por 10 minutos a 5 transações/s, se não houver outra execução em andamento. Cada execução continua de onde a anterior parou (cursor no GCS) |

## Decisões

- **SQL fora do workflow.** Os workflows chamam objetos do BigQuery pelo nome
  (`ops.vw_saude_streaming`, `ops.alertas_pendentes(n)`, `ops.avaliar_dia(dia)`).
  A regra de negócio fica em [`sql/ops/`](../sql/ops/), versionada e testável
  no console. O workflow só orquestra.
- **Sem chave de conta de serviço.** O n8n pega o token de acesso da conta de
  serviço da VM no servidor de metadados (`Token do GCP`, primeiro nó de cada
  workflow) e chama as APIs REST do BigQuery e do Dataflow com ele. A conta
  `fraudflow-n8n` só lê as camadas e só grava no dataset `ops` e na tabela da
  avaliação diária ([`53_permissoes_n8n.sql`](../sql/ops/53_permissoes_n8n.sql)).
- **Sem porta aberta.** O n8n escuta só em `127.0.0.1` dentro da VM. A
  interface é acessada por túnel SSH via IAP, e o firewall só aceita SSH vindo
  da faixa do IAP.
- **Nomes completos no BigQuery.** As consultas usam `projeto.dataset.objeto`,
  com o projeto vindo da variável `FRAUDFLOW_PROJETO`. O dataset padrão da API
  não vale para função de tabela nem procedimento.
- **Consultas parametrizadas.** Valores como a janela de alertas e o dia
  avaliado vão como parâmetros do BigQuery (`@janela_minutos`, `@dia`), nunca
  concatenados no texto da consulta.
- **Tratamento de erro em duas camadas.** Falha de um componente monitorado é
  dado: a verificação de saúde registra e avisa. Falha do próprio workflow
  (BigQuery recusou a consulta, gravação rejeitada, SMTP fora) interrompe a
  execução e aciona o workflow `00`, que avisa com o detalhe do erro.
- **Alerta pelo menos uma vez.** O envio é registrado *depois* do e-mail: se o
  e-mail falhar, a transação continua pendente e sai no minuto seguinte. O
  `insertId` do registro é o `transaction_id`, então uma repetição não duplica
  a linha.
- **Um e-mail por rodada.** Todas as transações barradas desde o último aviso
  vão numa tabela só, ordenadas pelo score, com no máximo 50 por e-mail.
- **Aviso só na mudança.** A verificação de saúde guarda o último estado de
  cada componente e só manda e-mail quando ele muda (falhou ou normalizou).
  Um Dataflow desligado de propósito gera um aviso, não um a cada 5 minutos.

## Subir do zero

No Cloud Shell, da raiz do repositório:

```bash
EMAIL_REMETENTE=conta@gmail.com EMAIL_DESTINO=conta@gmail.com bash infra/setup_n8n.sh
```

Cria a conta de serviço, os objetos do BigQuery (`sql/ops/50` a `53`), a regra
de firewall e a VM. Espera o n8n responder. Rodar de novo atualiza a
configuração da VM e recria o contêiner, sem perder os dados do n8n.

Depois, a credencial do Gmail. A senha é uma **senha de app**
(myaccount.google.com/apppasswords, exige verificação em duas etapas). O script
pede a senha sem mostrá-la e a manda direto para o n8n:

```bash
bash orquestracao/credencial_gmail.sh
```

O gerador como Cloud Run Job (depois do `setup_n8n.sh`, que cria a conta do
n8n que vai dispará-lo). `INICIO` põe o cursor numa linha do fraudTest; sem
ele, o cursor existente é mantido:

```bash
INICIO=30000 bash producer/deploy.sh
```

Por fim, os workflows:

```bash
bash orquestracao/importar.sh
```

## Abrir a interface

O túnel liga a porta 8080 do Cloud Shell ao n8n da VM:

```bash
gcloud compute ssh fraudflow-n8n --zone=us-central1-a --tunnel-through-iap -- -N -L 8080:localhost:5678
```

Com ele aberto, use **Visualização na Web → Visualizar na porta 8080** no
Cloud Shell. No primeiro acesso, o n8n pede para criar a conta de dono da
instância.

## Editar um workflow

Edite pela interface, salve e publique. Depois traga a versão nova para o
repositório:

```bash
bash orquestracao/exportar.sh && git diff orquestracao/
```

## Arquivos

| Arquivo | O que é |
|---|---|
| [`vm/startup.sh`](vm/startup.sh) | Script de inicialização da VM: sobe o contêiner do n8n com a configuração dos metadados |
| [`credencial_gmail.sh`](credencial_gmail.sh) | Cria a credencial SMTP `Gmail FraudFlow` no n8n |
| [`importar.sh`](importar.sh) / [`exportar.sh`](exportar.sh) | Levam os workflows do repositório para o n8n e de volta |
| [`execucoes.sh`](execucoes.sh) | Últimas execuções do n8n (workflow, resultado, duração), sem abrir a interface |
| [`executar.sh`](executar.sh) | Executa um workflow agora pelo número (`executar.sh 04` dispara o gerador) e mostra cada nó |
| [`comum.sh`](comum.sh) | Nome da VM, zona e o atalho de SSH usados pelos scripts |
