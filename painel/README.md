# Painel em tempo real

Página web no Cloud Run (`fraudflow-painel`) que mostra as transações do
streaming conforme chegam ao BigQuery, já com o score e a decisão da API, e um
botão que manda uma fraude real pelo pipeline inteiro.

## O que a página mostra

- **Indicadores da janela** (15 min a 3 h): transações, ritmo por segundo,
  barradas (revisão + bloqueio) e o valor bloqueado, latência da API por lote,
  tempo da publicação até a decisão e transações sem score.
- **Decisões por minuto**: volume empilhado por decisão e, numa escala própria,
  as barradas (que são ~1% e sumiriam no gráfico de volume). Passar o mouse
  mostra o minuto em detalhe.
- **Últimas transações**: as 50 mais recentes, com filtro para as barradas e as
  bloqueadas da janela inteira. Clicar numa linha mostra o score num medidor com
  as faixas da decisão (aprovar, revisar, bloquear), lidas do `/health` da API.

A página se atualiza a cada 5 s (para quando a aba fica em segundo plano) e
pode ser pausada.

## O botão "Enviar fraude"

Sorteia uma fraude **confirmada** do conjunto de teste (rótulo em
`bronze.rotulos_holdout`) que já passou pelo streaming, de preferência uma que o
modelo bloqueou, e a publica de novo no Pub/Sub com um id novo (`demo-...`) e o
mesmo conteúdo. A página acompanha a transação por `/api/transacao/{id}`:

| Etapa | Onde | De onde vem o horário |
|---|---|---|
| Publicada | Pub/Sub | resposta do botão |
| Processada | Dataflow | `processed_at` |
| Pontuada | API no Cloud Run | `scored_at`, com decisão, score e latência |
| Gravada | BigQuery | quando a linha aparece na consulta |
| Alerta por e-mail | n8n (a cada minuto) | `ops.alertas_enviados.enviado_em` |

Um envio a cada 10 s, no máximo: é um botão de demonstração, não um gerador.

## Rotas

| Rota | O que faz |
|---|---|
| `GET /` | A página (`app/estatico/`) |
| `GET /api/painel?minutos=30` | Indicadores por minuto e últimas transações, em duas consultas paralelas |
| `GET /api/transacao/{id}` | Uma transação e, se já houve, o e-mail de alerta |
| `POST /api/fraude` | Reenvia uma fraude confirmada |
| `GET /health` | Saúde do serviço |

Todas as consultas são parametrizadas e leem as views de
[`sql/ops/51_gold_stream.sql`](../sql/ops/51_gold_stream.sql).

## Publicar e abrir

```bash
bash painel/deploy.sh
```

Cria a conta `fraudflow-painel` (só lê o BigQuery e só publica no tópico
`transactions`), constrói a imagem no Cloud Build e publica o serviço como
**privado**: o botão escreve no Pub/Sub, então o painel não fica aberto na
internet. Para abrir, o proxy do gcloud autentica com a sua conta:

```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```

No Cloud Shell, **Visualização na Web → Visualizar na porta 8080**.
