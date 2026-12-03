# Demonstração ao vivo · Trabalho Final

Roteiro da apresentação de 04/12/2026, em quatro fases:

| Fase | Quando | Duração |
|---|---|---|
| **1. Preparar** | 1 hora antes | ~25 min, quase tudo esperando |
| **2. Slides** | início da apresentação | ~5 min |
| **3. Demonstração ao vivo** | logo depois dos slides | ~4 min |
| **4. Desligar** | depois da apresentação | 5 min |

**Limite: 10 minutos** (fases 2 e 3). Passar disso zera a nota de apresentação.
O roteiro mira **9 minutos**: use um cronômetro visível.

A demonstração vale 60% da nota e tem duas partes, que o roteiro cobre nesta ordem:
- **fluxo em tempo real enriquecido (35%)**: eventos novos no Pub/Sub, o Dataflow
  chamando a API no Cloud Run e o resultado no BigQuery e no painel;
- **orquestração (25%)**: um workflow do n8n disparando o gerador, e os
  agendados rodando sozinhos (alerta, saúde).

**Quem apresenta precisa de:** acesso ao projeto `fraudflow-pdm-gps` no Cloud
Shell e o login do n8n (a conta de dono criada no primeiro acesso). Se for
apresentar de outro computador, testem os dois antes.

---

## 1. Antes da apresentação: preparar

Tudo roda no **Cloud Shell**. Ao fim desta fase, tudo já está ligado e aquecido:
na hora, você só **mostra** e clica.

**T − 60 min · Ligar tudo**

1. Atualize o repositório e ative o ambiente do Beam:
```bash
cd ~/fraudflow && git pull && source ~/venv-beam/bin/activate
```

2. Rode a preparação:
```bash
bash demo/preparar.sh
```

O script faz quatro coisas:
- liga a VM do n8n (os 5 workflows voltam a rodar sozinhos);
- liga uma instância fixa na API principal, para ela não responder fria;
- aquece as duas APIs;
- sobe o job no Dataflow e espera ficar `JOB_STATE_RUNNING`.

Com a VM ligada e o Dataflow ainda subindo, o workflow de saúde pode mandar um
e-mail "Falha: dataflow" e, quando o job subir, outro "Normalizado". É esperado.

**T − 45 min · Conferir o worker do Dataflow**

Console → **Dataflow** → `fraudflow-stream`. Na lateral do job, espere **1 worker
atual**. Se em 15 minutos não houver worker, use o plano B 1 (fim deste arquivo).

**T − 30 min · Abrir o painel e o n8n**

Cada um numa **aba nova do Cloud Shell**, e os dois ficam rodando até o fim.
Eles usam portas diferentes de propósito: as duas abas convivem.

1. Painel, na porta 8080:
```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```

2. n8n, na porta 8081:
```bash
gcloud compute ssh fraudflow-n8n --zone=us-central1-a --tunnel-through-iap -- -N -L 8081:localhost:5678
```

3. No Cloud Shell, **Visualização na Web → Visualizar na porta 8080** abre o
   painel. **Visualização na Web → Alterar porta → 8081** abre o n8n. Entre com
   o login do n8n.

**T − 15 min · Tráfego de aquecimento**

Para o painel e o BigQuery já terem dados na hora da apresentação:
```bash
cd ~/fraudflow && bash orquestracao/executar.sh 04
```

O gerador publica por 10 minutos e **termina antes da demonstração**. Assim, na
hora, o clique ao vivo no workflow 04 encontra o gerador livre e dispara de
verdade.

**T − 12 min · Conferir que tudo funciona**
```bash
bash demo/conferir.sh
```

O esperado:
- gerador **RODANDO**;
- job **JOB_STATE_RUNNING**;
- `validas_5min` com algumas centenas e a tabela de pontuação com APROVAR
  (e talvez REVISAR), **sem linha SEM SCORE**;
- VM do n8n **RUNNING**;
- API respondendo **200** em menos de 1 s.

**T − 10 min · Abrir as abas**, nesta ordem:

1. **Slides**, no PowerPoint, em modo apresentação.
2. **n8n**, na lista de workflows (os 5 com "Published").
3. **Dataflow** → `fraudflow-stream`, no grafo.
4. **Painel**, na janela de 30 min.
5. **BigQuery**, com as três consultas da seção [Consultas](#consultas) já
   coladas, uma por aba: **1, 2, 3**.
6. **Gmail** da conta que recebe os alertas.

Aumente o zoom do navegador (`Ctrl` + `+`) para a projeção.

---

## 2. Slides (~5 min)

As falas completas estão nas notas de cada slide.

| Slide | Tempo | O que dizer, em resumo |
|---|---|---|
| 1 · Capa | 0:30 | Do T1 (histórico e modelo) ao T2 (tempo real e API). No Final, o Dataflow pergunta à API a cada transação e o n8n opera o ciclo |
| 2 · Arquitetura | 1:15 | **Azul**: batch e modelo. **Verde**: gerador → Pub/Sub → Dataflow chamando a API em lote → Silver enriquecida → Gold. **Laranja**: API e painel. **Roxo**: n8n disparando, vigiando, avisando e avaliando |
| 3 · Caminho de uma transação | 0:45 | Os 5 passos. A decisão tem três faixas; os limiares saíram da curva de precisão e recall na validação |
| 4 · Chamar a API sem travar | 0:45 | Lote de até 50, conexão reaproveitada; 4 tentativas; se a API cair, a transação é gravada sem score e o erro registrado. 0 sem score, 43 ms por lote |
| 5 · Orquestração | 1:00 | VM pequena, sem chave e sem porta aberta; SQL versionado chamado pelo nome; os 5 workflows |
| 6 · Workflow por dentro | 0:15 | Só apontar: "este é o de alerta; vou mostrar ao vivo" |
| 7 · Painel e e-mail | 0:15 | Só apontar: "e este é o resultado; também ao vivo" |
| 8 · Problemas | 0:30 | Dois exemplos: o gerador que caía no Cloud Shell virou Cloud Run Job; o e-mail de erro por minuto ganhou limite |
| 9 · Resultados e demo | 0:15 | Os 4 números. **"Agora vamos ver funcionando."** |

Os slides 6 e 7 mostram o que a demonstração mostra ao vivo: passe rápido por
eles. Se algo falhar na demo, volte a eles.

---

## 3. Demonstração ao vivo (~4 min)

### A. Orquestração · 1:00 · n8n

| Fazer | Dizer |
|---|---|
| Mostrar a **lista de workflows** | "Os cinco workflows estão publicados e rodando sozinhos: o alerta a cada minuto, a saúde a cada 5 minutos, a avaliação às 6h." |
| Abrir o **04 · Gerar transações** e clicar em **Execute workflow** | "Este dispara o gerador. Ele pega o token da própria VM, confere se já há um gerador rodando e, se estiver livre, dispara o Cloud Run Job." |
| Apontar os nós ficando **verdes** até "Disparar gerador" | "Pronto: o gerador está publicando transações novas no Pub/Sub, 5 por segundo." |
| Aba **Executions** do n8n (opcional) | "E aqui as execuções agendadas: o alerta rodou a cada minuto." |

### B. Fluxo em tempo real · 2:30 · Dataflow, painel, BigQuery

| Fazer | Dizer |
|---|---|
| **Dataflow**, o grafo | "O Dataflow lê o Pub/Sub, limpa com as regras da Silver e, nesta etapa, chama a API no Cloud Run em lotes de até 50." |
| **Painel**: os indicadores e o gráfico | "O resultado aparece aqui, lido das views da Gold a cada 5 segundos: o volume, as decisões, a latência da API." |
| Clicar em **Enviar fraude** e narrar a trilha | "Uma fraude real, publicada agora com um id novo. Publicada… processada pelo Dataflow… pontuada pela API: BLOQUEAR… gravada no BigQuery. Falta o e-mail, que o n8n manda no próximo minuto." |
| **BigQuery**, consulta 1 | "No banco: cada transação com o score, a decisão, a versão do modelo e a latência da chamada à API, gravados pelo próprio Dataflow." |
| **BigQuery**, consulta 2 | "E a Gold: os indicadores por minuto, que o painel lê." |

### C. O alerta · 0:20 · Gmail

| Fazer | Dizer |
|---|---|
| Abrir o **e-mail** "[FraudFlow] Alerta de fraude" mais recente | "Este é o aviso do n8n com a fraude que enviamos: decisão, score, valor, comerciante e horário." |

### D. Fechamento · 0:10

> "O código, os workflows exportados do n8n, o SQL e o README com o diagrama
> estão no GitHub."

A consulta 3 (verificações de saúde) e a avaliação diária
(`bash orquestracao/executar.sh 03`) só entram se o professor perguntar.

---

## 4. Depois: desligar

```bash
cd ~/fraudflow && bash infra/teardown.sh
```

O script cancela o gerador, se ainda estiver rodando, drena o Dataflow, tira a
instância fixa da API e para a VM do n8n. Feche as abas do proxy do painel e do
túnel do n8n (`Ctrl` + `C`). No console, confira o job como **Drained**
("Reduzido").

---

## Consultas

Prontas para colar no BigQuery.

**1 · As últimas transações, já com a decisão da API**
```sql
SELECT
  FORMAT_TIMESTAMP('%H:%M:%S', processed_at, 'America/Sao_Paulo') AS chegou_as,
  transaction_id, category, ROUND(amount, 2) AS valor,
  ROUND(fraud_score, 4) AS score, decisao, ROUND(latencia_api_ms) AS api_ms, modelo
FROM `fraudflow-pdm-gps.silver.transactions_stream`
WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE)
ORDER BY processed_at DESC
LIMIT 15;
```

**2 · A Gold: indicadores por minuto**
```sql
SELECT
  FORMAT_TIMESTAMP('%H:%M', minuto, 'America/Sao_Paulo') AS minuto,
  transacoes, aprovadas, em_revisao, bloqueadas, sem_score,
  ROUND(latencia_api_p95_ms) AS api_p95_ms, ROUND(atraso_p95_s, 1) AS atraso_p95_s
FROM `fraudflow-pdm-gps.gold.vw_stream_por_minuto`
ORDER BY minuto DESC
LIMIT 10;
```

**3 · O que o n8n verificou (só se perguntarem)**
```sql
SELECT FORMAT_TIMESTAMP('%H:%M:%S', verificado_em, 'America/Sao_Paulo') AS hora, componente, ok, detalhe
FROM `fraudflow-pdm-gps.ops.verificacoes_saude`
ORDER BY verificado_em DESC
LIMIT 8;
```

---

## Scripts

| Script | O que faz |
|---|---|
| `demo/preparar.sh` | liga a VM do n8n, a instância fixa da API, aquece as APIs e sobe o Dataflow |
| `demo/conferir.sh` | gerador, job do Dataflow, chegadas e pontuação no BigQuery, VM do n8n e API |
| `demo/reiniciar_dataflow.sh` | plano B: cancela o job sem worker e sobe outro com outra máquina |
| `demo/testar_api.py` | requisições diretas à API: uma fraude, uma legítima e uma entrada inválida |
| `orquestracao/executar.sh NN` | executa o workflow NN do n8n pela linha de comando |
| `orquestracao/execucoes.sh` | últimas execuções do n8n |
| `infra/teardown.sh` | depois da apresentação: desliga tudo o que cobra por hora |

## Plano B

| Se acontecer | Fazer |
|---|---|
| 1. Dataflow sem worker depois de 15 min | `MAQUINA=e2-standard-2 bash demo/reiniciar_dataflow.sh` (com o ambiente do Beam ativo) |
| 2. O 04 para em "Gerador livre?" sem disparar | Um gerador ainda está rodando: é a proteção contra duplicar. Diga isso, e siga para o painel |
| 3. A interface do n8n não abre | Rodar o túnel de novo. Sem ela, disparar pelo Cloud Shell: `bash orquestracao/executar.sh 04`, que mostra cada nó |
| 4. O painel mostra o aviso vermelho | Rodar o proxy de novo (`Ctrl` + `C` e o mesmo comando) e recarregar a página |
| 5. A trilha da fraude não passa de "Publicada" | O Dataflow não está consumindo: `bash demo/conferir.sh`. Mostrar o slide 7, com a trilha registrada |
| 6. O e-mail não chega | Olhar o spam. Conferir com `bash orquestracao/execucoes.sh 5` e na tabela `ops.alertas_enviados` |
| 7. A API principal lenta ou fora | O workflow de saúde avisa. Mostrar a contingência: `python3 demo/testar_api.py --contingencia` |
| 8. Sem internet | Slides com os prints e os números; o código no GitHub fica para a avaliação |

**Nunca apresentar com a API fria:** depois de parada, a primeira requisição
leva cerca de um minuto. O `demo/preparar.sh` deixa uma instância ligada e faz
uma requisição de aquecimento.

## Custos do dia

Estimativas, para cerca de 2 horas ligadas:
- **Dataflow** (1 worker): na casa de US$ 0,50.
- **VM do n8n**: centavos.
- **Instância fixa do Cloud Run, gerador, painel, Pub/Sub e BigQuery:** centavos.

O `infra/teardown.sh` desliga o que cobra por hora e não apaga dados.
