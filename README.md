# FraudFlow

Detecção de fraude em transações de cartão na Google Cloud, do histórico ao
tempo real. Projeto da disciplina **Processamento de Dados Massivos**, em três
entregas que evoluem a mesma solução.

**Grupo:** Bruno Massahiro Watanabe · Gabriel Palhares Siqueira · Jonatas Kalebe
Machado de Freitas · Pedro Alano Vieira da Silva Potela

| Entrega | Escopo | Datas |
|---|---|---|
| Trabalho 1 | Arquitetura Medallion no BigQuery e modelo em BigQuery ML | apresentado em 11/09/2026 |
| Trabalho 2 | Streaming (Pub/Sub + Dataflow), modelo servido por uma API no Cloud Run | apresentado em 06/11/2026 |
| **Trabalho Final** | **Dataflow chamando a API em tempo real, orquestração com n8n e painel web** | entrega 02/12/2026 · apresentação 04/12/2026 |

## Links

| O quê | Endereço |
|---|---|
| API de pontuação | https://fraudflow-api-189235868606.us-central1.run.app |
| Contrato interativo da API (teste pelo navegador) | https://fraudflow-api-189235868606.us-central1.run.app/docs |
| API de contingência (`ML.PREDICT`) | https://fraudflow-api-bq-189235868606.us-central1.run.app |
| Painel em tempo real (privado: abrir pelo proxy do gcloud, ver [`painel/`](painel/README.md)) | https://fraudflow-painel-189235868606.us-central1.run.app |
| Repositório | https://github.com/Palharess/fraudflow |

## Onde está cada entregável do Trabalho Final

| Pedido no enunciado | Onde está |
|---|---|
| Dataflow chamando a API no Cloud Run e anexando score e decisão ao evento | [`streaming/pontuacao.py`](streaming/pontuacao.py) (cliente HTTP em lote) e [`streaming/pipeline.py`](streaming/pipeline.py) |
| Resultado persistido no BigQuery, coerente com Silver e Gold | [`sql/stream/40`](sql/stream/40_tabelas_stream.sql) (colunas do score na Silver) e [`sql/ops/51`](sql/ops/51_gold_stream.sql) (views da Gold) |
| Resultado entregue a um frontend | [`painel/`](painel/README.md): painel web em tempo real no Cloud Run |
| Orquestrador: disparo do gerador e do batch, checagens de saúde do Cloud Run e dos jobs | [`orquestracao/`](orquestracao/README.md): n8n numa VM, 5 workflows |
| Workflows do n8n exportados (JSON) | [`orquestracao/workflows/`](orquestracao/workflows/) |
| Código do pipeline, da API e do container | [`streaming/`](streaming/), [`api/`](api/README.md), [`producer/`](producer/) (gerador como Cloud Run Job) |
| SQL da Medallion e consultas finais | [`sql/`](sql/README.md): `bronze/`, `silver/`, `gold/`, `ml/` (incluindo os limiares da decisão), `stream/` e `ops/` |
| Diagrama da arquitetura | [`docs/arquitetura.png`](docs/arquitetura.png), abaixo |
| Slides em PDF | [`docs/slides/FraudFlow_TrabalhoFinal.pdf`](docs/slides/FraudFlow_TrabalhoFinal.pdf) (e o [`.pptx`](docs/slides/FraudFlow_TrabalhoFinal_slides.pptx) editável, com o roteiro de fala nas notas) |

---

## A arquitetura em uma imagem

![Arquitetura do FraudFlow no Trabalho Final](docs/arquitetura.png)

Versão vetorial em [`docs/arquitetura.svg`](docs/arquitetura.svg). As duas
imagens saem de [`docs/gerar_diagrama.py`](docs/gerar_diagrama.py).

São quatro partes, cada uma acrescentada por uma entrega:

- **Batch (Trabalho 1).** O histórico de 1,3 milhão de transações, de 2019 a
  junho de 2020, organizado em Bronze, Silver e Gold no BigQuery. É dele que sai
  o modelo.
- **Streaming (Trabalho 2 e Final).** Cada transação nova passa pelo Pub/Sub e
  pelo Dataflow, que a limpa com as regras da Silver e **pergunta à API qual é o
  score e a decisão**. A transação é gravada no BigQuery já enriquecida.
- **Modelo e serviços.** O modelo do BigQuery ML, exportado e servido por uma
  API no Cloud Run, que devolve o score e a decisão: aprovar, revisar ou
  bloquear. Um painel web mostra o tempo real e permite mandar uma fraude pelo
  pipeline.
- **Orquestração (Trabalho Final).** O n8n, numa VM, dispara o gerador, verifica
  a saúde de cada peça, avisa por e-mail as transações barradas e avalia o
  modelo todo dia.

O tempo real é um **replay**: as transações de 2020 do `fraudTest.csv`, que o
modelo nunca viu, são publicadas agora, uma a uma, como se estivessem
acontecendo. Cada uma mantém o horário original; o horário da publicação fica
registrado à parte. O histórico vai até **21/06/2020 12:13:37**, e o tempo real
começa em **21/06/2020 12:14:25**, a transação seguinte do dataset.

---

## O caminho de uma transação

Para entender o sistema, vale seguir uma transação do começo ao fim.

**1. O gerador publica o evento.** O gerador ([`producer/publisher.py`](producer/publisher.py)),
um Cloud Run Job que o n8n dispara, lê o `fraudTest.csv` na ordem do arquivo e
publica cada linha no Pub/Sub. O evento leva os campos de origem, com os nomes
e o formato de texto do CSV:

```json
{"trans_num": "2da90c7d74bd46a0caf3777415b3ebd3", "trans_date_trans_time": "2020-06-21 12:14:25",
 "cc_num": "2291163933867244", "merchant": "fraud_Kirlin and Sons", "category": "personal_care",
 "amt": "2.86", "lat": "33.9659", "long": "-80.9355", "state": "SC", "city_pop": "333497",
 "dob": "1968-03-19", "merch_lat": "33.986391", "merch_long": "-81.200714",
 "published_at": "2026-11-03T15:01:42.186+00:00"}
```

O rótulo `is_fraud` **não** vai no evento: na vida real, ninguém sabe na hora
da compra se ela é fraude. Também ficam de fora nome, endereço, gênero e
profissão, que o projeto decidiu não usar desde o Trabalho 1.

**2. O Dataflow limpa.** O pipeline ([`streaming/pipeline.py`](streaming/pipeline.py))
aplica as mesmas regras da Silver ([`streaming/limpeza.py`](streaming/limpeza.py)):
renomeia, converte os tipos, tira o prefixo `fraud_` dos comerciantes e valida
valor, coordenadas e data de nascimento. Um evento inválido vai para
`silver.transactions_stream_errors`, com o motivo, e não para o pipeline.

**3. O Dataflow pergunta à API.** As transações válidas são agrupadas em lotes de
até 50 e enviadas numa só chamada a `POST /v1/score/lote`. A API devolve, para
cada uma, o score e a decisão:

| Decisão | Score | O que significa |
|---|---|---|
| APROVAR | abaixo de 0,725 | segue sem intervenção |
| REVISAR | de 0,725 a 0,9919 | vai para análise humana |
| BLOQUEAR | a partir de 0,9919 | barrada na hora |

**4. A transação é gravada enriquecida.** Em `silver.transactions_stream`, com o
score, a decisão, a versão do modelo, a latência da chamada e o horário da
resposta. Se a API não responder, a transação é gravada **mesmo assim**, sem
score, e o motivo vai para a tabela de erros: nenhuma transação se perde.

**5. A Gold resume.** As views de [`sql/ops/51`](sql/ops/51_gold_stream.sql)
mostram cada transação uma vez só (o Pub/Sub entrega pelo menos uma vez), as
barradas e os indicadores por minuto. É o que o painel e o n8n leem.

**6. O n8n avisa.** A cada minuto, o workflow de alerta procura transações
barradas ainda não avisadas e manda um e-mail com todas elas.

**7. O rótulo chega depois.** Todo dia, a avaliação junta as decisões do dia aos
rótulos reais do `fraudTest` (que na vida real chegariam com a contestação da
compra) e mede o modelo em produção.

---

## O dataset

[Credit Card Transactions Fraud Detection](https://www.kaggle.com/datasets/kartik2112/fraud-detection),
gerado pelo simulador Sparkov: 1.852.394 transações entre 2019 e 2020, com 9.651
fraudes (0,52%). O dataset já vem dividido em dois arquivos, e a divisão é
**temporal**:

| Arquivo | Período | Uso |
|---|---|---|
| `fraudTrain.csv` (1.296.675 linhas) | 01/01/2019 → 21/06/2020 12:13:37 | camada batch: treino e validação do modelo |
| `fraudTest.csv` (555.719 linhas) | 21/06/2020 12:14:25 em diante | camada streaming: reproduzido como tempo real |

O `fraudTest` nunca foi usado para treinar nem para escolher parâmetros do
modelo. No Trabalho 2, ele vira o "futuro": transações que o modelo nunca viu,
chegando uma a uma.

**Uma armadilha do dataset.** As duas colunas de tempo discordam em exatamente
sete anos: `trans_date_trans_time` diz 2019–2020, e `unix_time`, na mesma linha,
diz 2012–2013. O projeto usa só a primeira. Calcular a idade pela coluna errada
deixaria todo cliente sete anos mais novo, sem dar erro nenhum.

---

## Camada batch (Trabalho 1)

```
GCS raw/train/  →  BRONZE (texto, como chegou)  →  SILVER (tipada, limpa, sem duplicatas)
                                                       ├→ GOLD ml_input         → BigQuery ML
                                                       └→ GOLD fraud_analytics  → agregados para BI
```

- **Bronze:** o CSV carregado como texto, com a data da carga e o arquivo de origem.
- **Silver:** tipagem, limpeza, deduplicação e nomes canônicos. Particionada pela
  data da transação e agrupada (*cluster*) por categoria.
- **Gold:** a entrada do modelo e os agregados de negócio.
- **Modelo:** todas as features nascem dentro da cláusula `TRANSFORM` do
  `CREATE MODEL`. A transformação é salva junto com o modelo, então a mesma
  fórmula vale no treino e na API. Não existe uma segunda implementação em
  Python que poderia divergir.

| Feature | Como é calculada |
|---|---|
| `amount`, `log_amount` | valor da compra e seu logaritmo |
| `category` | categoria do comerciante |
| `hour`, `day_of_week`, `is_night` | a partir do horário da transação; madrugada = 22h às 3h |
| `age` | idade completa no dia da compra |
| `distance_km` | distância entre cliente e comerciante (fórmula de Haversine) |
| `city_pop` | população da cidade do cliente |

**Resultados**, nos 20% finais do histórico, que o modelo não viu no treino
(limiar 0,5):

| Modelo | Recall | Precision | F1 | ROC AUC |
|---|---|---|---|---|
| v1 · regressão logística | 0,867 | 0,041 | 0,079 | 0,949 |
| v2 · boosted tree | **0,970** | **0,307** | **0,466** | **0,998** |

O v2 encontra 97 de cada 100 fraudes, marcando 1,31% das transações legítimas
para revisão. Ele é o modelo servido pela API. Acurácia não é usada: responder
"não é fraude" para tudo daria 99,41%.

O passo a passo do Trabalho 1 está nos notebooks `00` a `04` e em [`sql/`](sql/README.md).

---

## Camada streaming (Trabalho 2)

| Peça | Onde | O que faz |
|---|---|---|
| Gerador | [`producer/publisher.py`](producer/publisher.py) | reproduz o `fraudTest.csv` no Pub/Sub em ritmo constante (`--taxa`) |
| Fila | Pub/Sub, tópico `transactions` | recebe os eventos; a assinatura guarda por 1 dia o que ainda não foi lido |
| Pipeline | [`streaming/pipeline.py`](streaming/pipeline.py) | lê, limpa e grava, rodando no Dataflow |
| Regras | [`streaming/limpeza.py`](streaming/limpeza.py) | as regras da Silver em Python puro, testáveis sem nuvem |
| Tabelas | [`sql/stream/40`](sql/stream/40_tabelas_stream.sql) | válidas e erros |
| View | [`sql/stream/41`](sql/stream/41_vw_transactions_unified.sql) | histórico + tempo real |
| Consultas da demo | [`sql/stream/42`](sql/stream/42_consultas_demo.sql) | contagens, emenda, atraso, erros, duplicatas |

### Decisões e por quê

**Horário do evento, não horário de chegada.** Cada transação mantém o horário
original, de 2020. O horário em que foi publicada (`published_at`) e o horário
em que foi processada (`processed_at`) ficam em colunas separadas. Trocar pelo
horário atual estragaria o modelo: `hour`, `is_night` e `age` saem do horário
da transação, e a madrugada concentra 18 vezes mais fraude. Numa demonstração
às 10h, toda fraude pareceria diurna. Em streaming, essa diferença tem nome:
*event time* contra *processing time*.

**Mesma partição e mesmo cluster da Silver.** `transactions_stream` é
particionada pela data da transação e agrupada por categoria, como a
`silver.transactions`. Consultas por período leem só as partições do período,
e filtros por categoria leem menos blocos. Como as duas tabelas têm o mesmo
formato, a view funciona como uma tabela só.

**Erros numa tabela, não no chão.** Evento inválido não para o pipeline e não
some: vai para `transactions_stream_errors` com o motivo e o conteúdo original.
A tabela de erros é particionada pela data de processamento, que é como a
operação a consulta, e apaga partições com mais de 30 dias.

**Duplicatas em duas camadas.** O Pub/Sub garante entrega *pelo menos uma vez*,
então a mesma mensagem pode chegar duas vezes.
- O Dataflow descarta reenvios com o mesmo `transaction_id` publicados dentro
  de 10 minutos.
- A view mantém só a primeira chegada de cada transação, em qualquer intervalo.
- A tabela física guarda tudo o que chegou, para auditoria.

**Eventos inválidos de teste, sem estragar os reais.** O dataset é limpo: a
Silver não descartou nenhuma das 1,3 milhão de linhas. Para demonstrar a
limpeza, o gerador intercala eventos estragados sintéticos (`--invalidos N`),
com ids próprios (`teste-invalido-...`). As transações reais nunca são
alteradas.

**Um worker fixo.** O volume da demonstração (dezenas de eventos por segundo)
cabe numa máquina, e o custo fica previsível.

---

## Camada de serviço (Trabalho 2)

### O modelo

O `fraud_boosted` está registrado no **Vertex AI Model Registry**
(`fraudflow-boosted`, versão 2) e exportado para o Cloud Storage. A exportação
tem duas partes:

- **`transform/`:** o `TRANSFORM`, salvo como modelo TensorFlow;
- **`model.bst`:** o XGBoost, com os vocabulários das variáveis categóricas.

### A API

FastAPI empacotada em Docker e publicada no Cloud Run. O mesmo código roda em
dois serviços:

| Serviço | Como pontua | Latência mediana | Papel |
|---|---|---|---|
| `fraudflow-api` | modelo exportado carregado no próprio container | **51 ms** | principal |
| `fraudflow-api-bq` | consulta o `ML.PREDICT` do BigQuery | 613 ms | contingência, com URL própria |

Latência medida do Cloud Shell, de ponta a ponta (HTTP), em 50 chamadas: a
contingência foi cerca de 12 vezes mais lenta nesse teste. A troca é manual:
se a principal falhar, quem chama passa a usar a URL da contingência.

- **Validação da entrada:** as mesmas regras da Silver, mais a lista das 14
  categorias que o modelo conhece. Entrada inválida recebe **erro 422**,
  explicando o campo.
- **Inicialização:** o modelo é carregado uma vez, quando o servidor sobe. A
  instância só recebe tráfego depois disso.
- **Contas de serviço próprias:** a API principal não tem permissão nenhuma no
  GCP, porque o modelo está dentro da imagem. A contingência só pode consultar o
  BigQuery.
- **Imagem:** Python 3.11, usuário sem privilégios de administrador, versões das
  bibliotecas fixadas.

Detalhes em [`api/README.md`](api/README.md).

### Por que o modelo dentro do container, e não um endpoint do Vertex AI

O plano inicial era a API consultar um endpoint do Vertex AI. As tentativas de
implantação falharam com *Machine type temporarily unavailable* nos três tipos
de máquina testados, com a cota do projeto sobrando (24 CPUs). O Google estava
sem máquina disponível na região naquele momento. E modelos do BigQuery ML não
podem ser copiados para outra região.

O enunciado aceita que a API **carregue o modelo**. Com o modelo exportado
dentro da imagem:

- a API **não depende** de máquina reservada no Vertex no dia da apresentação;
- **não custa nada parada**. Um endpoint cobra por hora, mesmo sem tráfego;
- **responde mais rápido**, porque não há uma segunda chamada pela rede.

O modelo continua registrado no Vertex AI, e o endpoint segue possível no
futuro.

---

## Tempo real enriquecido (Trabalho Final)

| Peça | Onde | O que faz |
|---|---|---|
| Faixas de decisão | [`api/app/politica.py`](api/app/politica.py) | score → APROVAR / REVISAR / BLOQUEAR, com os limiares vindos do deploy |
| Pontuação em lote | `POST /v1/score/lote` em [`api/app/main.py`](api/app/main.py) | até 500 transações por chamada; uma inválida recebe erro próprio sem derrubar as outras |
| Cliente da API no Dataflow | [`streaming/pontuacao.py`](streaming/pontuacao.py) | sessão HTTP reaproveitada, timeout, 4 tentativas com espera crescente em 429 e 5xx |
| Etapa do pipeline | `PontuarNaAPI` em [`streaming/pipeline.py`](streaming/pipeline.py) | agrupa até 50 transações (`BatchElements`) e anexa o resultado a cada uma |
| Limiares | [`sql/ml/34_limiares_decisao.sql`](sql/ml/34_limiares_decisao.sql) | curva de precisão e recall numa grade fina, na janela de validação |

### Decisões e por quê

**Uma chamada por lote, não por transação.** A 5 transações por segundo, uma
chamada por transação seria um ida e volta HTTP para cada uma. O lote divide o
custo da rede e da inferência entre até 50 transações, e o `BatchElements` do
Beam ajusta o tamanho ao ritmo de chegada: com pouco tráfego, o lote sai menor
e não espera encher.

**Falha da API não perde transação.** Se a API não responder depois das
retentativas, a transação é gravada sem score e uma linha com
`falha_api:<motivo>` vai para a tabela de erros. Uma transação que a API recusa
(entrada inválida) recebe `api_recusou:<motivo>`. O workflow de saúde do n8n
acompanha as duas.

**Limiares escolhidos por critério de negócio.** Na janela de validação (os 20%
finais do histórico, que o modelo não viu no treino):

| Faixa | Limiar | Critério | Resultado na validação |
|---|---|---|---|
| REVISAR | 0,725 | o maior limiar que ainda manda à revisão 95% das fraudes | recall de 95% |
| BLOQUEAR | 0,9919 | o menor limiar em que 95% dos bloqueios são fraude de verdade | precisão de 95%, recall de 73% |

Os limiares entram como variáveis do deploy da API e aparecem no `/health`.
Mudar a política não exige retreinar o modelo nem mexer no pipeline.

---

## Orquestração com n8n (Trabalho Final)

O n8n roda em Docker numa VM pequena do Compute Engine. Detalhes, decisões e
como subir do zero em [`orquestracao/README.md`](orquestracao/README.md).

| Workflow | Quando | O que faz |
|---|---|---|
| 00 · Avisar falhas | quando outro workflow falha | e-mail com o workflow, o nó e o erro; o mesmo erro só é repetido a cada 30 min |
| 01 · Saúde | a cada 5 min | `/health` das duas APIs, estado do job do Dataflow e pontuação dos últimos 5 min; grava em `ops.verificacoes_saude` e avisa quando algo muda de estado |
| 02 · Alerta de fraude | a cada minuto | e-mail com as transações barradas ainda não avisadas; registra em `ops.alertas_enviados` |
| 03 · Avaliação diária | todo dia às 6h | batch: junta as decisões do dia aos rótulos reais e grava `gold.avaliacao_modelo_diaria`; manda o relatório |
| 04 · Gerar transações | dias úteis às 9h, ou à mão | dispara o Cloud Run Job do gerador, se não houver outra execução em andamento |

- **SQL fora do workflow:** os workflows chamam objetos versionados em
  [`sql/ops/`](sql/ops/) (uma view, uma função de tabela e um procedimento), com
  parâmetros, nunca texto concatenado.
- **Sem chave e sem porta aberta:** o token do GCP vem do servidor de metadados
  da VM, e a interface do n8n só é acessível por túnel SSH via IAP.
- **Gerador fora do Cloud Shell:** o gerador virou um Cloud Run Job com cursor
  no Cloud Storage. Cada execução publica por um tempo fixo e continua de onde a
  anterior parou; o cursor só avança sobre o que o Pub/Sub confirmou.

---

## Painel em tempo real (Trabalho Final)

Página web no Cloud Run com as transações chegando, os indicadores por minuto
(volume, decisões, latência da API, tempo até a decisão) e um botão **Enviar
fraude**: ele publica de novo uma fraude real do conjunto de teste, com um id
novo, e acompanha a transação por cada etapa até o e-mail de alerta. Detalhes em
[`painel/README.md`](painel/README.md).

---

## Testes e evidências

Cada etapa só avançou com um teste de critério objetivo. As saídas completas
estão em [`docs/evidencias.md`](docs/evidencias.md).

| Teste | Critério | Resultado |
|---|---|---|
| Exportação do modelo (notebook 05) | o BigQuery exporta o modelo com o `TRANSFORM` | exportado: `model.bst` + `transform/` |
| Paridade dentro da imagem ([`api/scripts/paridade.py`](api/scripts/paridade.py)) | as 9 features iguais às do `ML.TRANSFORM` e o score igual ao do `ML.PREDICT`, em 50 transações | features iguais; diferença de score **0**; inferência de 2,2 ms (mediana) |
| API publicada por HTTP ([`api/scripts/paridade_http.py`](api/scripts/paridade_http.py)) | 50 respostas iguais ao `ML.PREDICT`, 422 para entrada inválida | aprovada nos dois serviços |
| Limpeza do streaming | cada tipo de evento inválido no motivo certo | 6 de 6 motivos corretos |
| Emenda batch → stream | linha do tempo contínua na view | 12:13:37 (batch) → 12:14:25 (stream) |
| Atraso do pipeline no Dataflow | da publicação no Pub/Sub até o início do processamento no Beam (`processed_at`) | **560 ms** em média, 3,2 s no percentil 95, em 1.050 eventos |
| Duplicatas | republicar 50 transações já gravadas | 1.250 linhas na tabela, **1.200 na view** |
| **Final ·** API, lote e retentativas (local) | decisão certa nas três faixas, erro por item no lote, 3 chamadas para 2 falhas seguidas de sucesso | aprovados |
| **Final ·** Dataflow chamando a API (local, Beam) | API saudável: linhas com score; API fora: linhas gravadas sem score + `falha_api` | aprovados |
| **Final ·** Fluxo enriquecido no GCP | 5 min de tráfego a 5 transações/s | 895 pontuadas, **0 sem score**, lote de 43 ms (p50) e 103 ms (p95) |
| **Final ·** Workflows do n8n (local, contra um GCP simulado) | e-mails, caminho sem alerta, aviso de falha em produção, limite de 30 min | aprovados |
| **Final ·** Orquestração no GCP | n8n dispara o gerador; alerta por e-mail | job disparado pela conta do n8n; e-mails com 4 bloqueadas e 3 em revisão, cada uma avisada uma vez |
| **Final ·** Painel no GCP | fraude enviada pelo botão, do Pub/Sub ao BigQuery | processada em 0,7 s, BLOQUEAR (0,9973) com a API em 16 ms, no BigQuery 5,6 s após a publicação |

---

## Problemas que encontramos e como resolvemos

**1. O modelo não exportava.** A mensagem dizia que o operador `<` só aceita
números na exportação. A documentação lista o `<` como suportado e não menciona
essa restrição. O culpado era o cálculo da idade, que comparava aniversários
como texto (`'0315' < '0702'`).

Para ter certeza, treinamos modelos de teste mínimos: o com a idade antiga
falhou, e o com a idade nova exportou.

A correção compara `mês × 100 + dia` como número. Antes de trocar, conferimos
que a idade dá a mesma nas 1.296.675 linhas. O v1 retreinado saiu idêntico; o
v2 variou menos de um ponto, por causa da amostragem aleatória do treino.

**2. O Vertex AI ficou sem máquina.** Descrito acima. Levou à decisão de
carregar o modelo no container.

**3. Um erro silencioso na biblioteca do Google.** Para rodar o modelo
exportado, usamos a biblioteca oficial `bigquery-ml-utils`. O primeiro teste de
paridade deu scores até 0,86 diferentes do BigQuery, sem nenhum erro.

A biblioteca entregava `is_night` ao XGBoost como `True`/`False`, mas o
vocabulário do modelo guarda `true`/`false`. Fora do vocabulário, a feature mais
importante do modelo virava "ausente" em todas as transações.

A correção converte o valor antes do XGBoost ([`api/app/modelo.py`](api/app/modelo.py)).
Depois dela, a diferença caiu para zero. Sem o teste de paridade, a API teria
funcionado, errando, sem nenhum aviso.

**4. Detalhes de ambiente.**
- **Python:** a biblioteca do modelo só roda em Python 3.10 ou 3.11, então o
  teste foi feito na imagem Docker, e não no Colab.
- **Leitura do arquivo:** a leitura do GCS em blocos de 40 MB atrasava o
  primeiro evento, e agora usa blocos de 1 MB.
- **Envio para o Dataflow:** o ambiente Python 3.12 do Cloud Shell não trazia o
  `setuptools`, necessário para enviar o pipeline. E, por padrão, o Beam espera o
  job terminar antes de devolver o terminal, o que nunca acontece num job de
  streaming; o envio passou a usar `--no_wait_until_finish`.

**5. No Trabalho Final.** Alguns problemas só apareceram no GCP de verdade:
- **Gerador no Cloud Shell:** caiu três vezes por instabilidade de rede
  (`TimeoutError` no Pub/Sub, `Read timed out` no Storage). Virou um Cloud Run
  Job, que lê o Storage de dentro da região.
- **Tabela externa sem acesso ao bucket:** o BigQuery não conseguiu ler o
  `fraudTest.csv` como tabela externa. Os rótulos passaram a ser carregados numa
  tabela própria, só com `transaction_id` e `is_fraud`.
- **Nome incompleto no BigQuery:** a API REST não procura função de tabela nem
  procedimento no dataset padrão; as consultas do n8n passaram a usar o nome
  completo (`projeto.dataset.objeto`).
- **Um e-mail de erro por minuto:** um workflow agendado a cada minuto que quebra
  avisava a cada minuto. O workflow de falhas passou a repetir o mesmo erro só a
  cada 30 minutos, com a contagem.
- **Permissão para rodar o job com outros argumentos:** o papel `run.invoker`
  não inclui `run.jobs.runWithOverrides`; o n8n recebeu `run.developer` só no
  job do gerador.

---

## Como executar

Pré-requisitos:
- um projeto no Google Cloud com faturamento ativo;
- o Trabalho 1 executado: notebooks `00` a `04`, que criam as tabelas e o modelo;
- o Cloud Shell, que já tem `gcloud`, `bq`, Docker e Python autenticados.

Os scripts usam `fraudflow-pdm-gps` como projeto padrão. Para usar outro
projeto, defina a variável `PROJECT_ID` antes de rodar.

**1. Modelo.** O notebook [`05_validacao_modelo`](Notebooks/05_validacao_modelo.ipynb)
confere o registro e exporta o modelo para o Cloud Storage.

**2. API.** Na pasta `api/` ([detalhes](api/README.md)):

1. Baixe a exportação do modelo:
```bash
bash scripts/baixar_modelo.sh
```

2. Gere as 50 transações de teste com a referência do BigQuery:
```bash
bash scripts/gerar_amostra.sh
```

3. Construa a imagem:
```bash
docker build -t fraudflow-api:local .
```

4. Confira a paridade dentro da imagem:
```bash
docker run --rm -v "$PWD/scripts:/app/scripts:ro" -v "$PWD/teste:/teste:ro" fraudflow-api:local python scripts/paridade.py /teste/amostra.json
```

5. Publique a API principal:
```bash
bash deploy.sh local
```

6. Publique a contingência:
```bash
bash deploy.sh bigquery
```

**3. Streaming.** Na raiz do repositório:

1. Crie o tópico, a assinatura, as tabelas, a view e a conta do Dataflow:
```bash
bash infra/setup_streaming.sh
```

2. Crie os dois ambientes Python, um para o gerador e outro para o Beam:
```bash
python3 -m venv ~/venv-gerador && ~/venv-gerador/bin/pip install -r producer/requirements.txt
```
```bash
python3 -m venv ~/venv-beam && ~/venv-beam/bin/pip install -r streaming/requirements.txt
```

3. Ligue o pipeline no Dataflow (para testar sem custo de máquina, use `local` no lugar de `dataflow`):
```bash
source ~/venv-beam/bin/activate && bash streaming/run.sh dataflow
```

4. Com o job em execução, publique as transações. O `--inicio` diz de qual
   linha do `fraudTest.csv` começar; as 1.200 primeiras já foram processadas,
   então transações novas começam em 1200. Republicar linhas antigas só faz a
   tabela física crescer: a view continua igual, porque remove as duplicatas.
```bash
~/venv-gerador/bin/python producer/publisher.py --inicio 1200 --taxa 20 --limite 1000 --invalidos 6
```

**4. Consultas.** Rode as de [`sql/stream/42_consultas_demo.sql`](sql/stream/42_consultas_demo.sql)
no console do BigQuery.

**5. Trabalho Final.** Depois dos passos acima:

1. Limiares da decisão e deploy das duas APIs com eles:
```bash
bq query --use_legacy_sql=false < <(sed "s/\${PROJECT_ID}/fraudflow-pdm-gps/g" sql/ml/34_limiares_decisao.sql)
```
```bash
cd api && LIMIAR_REVISAR=0.725 LIMIAR_BLOQUEAR=0.9919 bash deploy.sh local && LIMIAR_REVISAR=0.725 LIMIAR_BLOQUEAR=0.9919 bash deploy.sh bigquery; cd ..
```

2. Colunas do score na Silver (o `setup_streaming.sh` aplica o `ALTER`) e o
   Dataflow chamando a API:
```bash
bash infra/setup_streaming.sh && source ~/venv-beam/bin/activate && bash demo/preparar.sh
```

3. Orquestração: VM do n8n, credencial do Gmail e workflows ([detalhes](orquestracao/README.md)):
```bash
EMAIL_REMETENTE=conta@gmail.com EMAIL_DESTINO=conta@gmail.com bash infra/setup_n8n.sh
```
```bash
bash orquestracao/credencial_gmail.sh && bash orquestracao/importar.sh
```

4. Gerador como Cloud Run Job e painel:
```bash
INICIO=30000 bash producer/deploy.sh && bash painel/deploy.sh
```

5. Tráfego, disparado pelo n8n, e o painel:
```bash
bash orquestracao/executar.sh 04
```
```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```

**6. Desligar.**
```bash
bash infra/teardown.sh
```

Para a demonstração ao vivo, com a ordem de preparação, as consultas e o plano B,
veja [`demo/README.md`](demo/README.md).

---

## Custos

| Recurso | Quando cobra | Ordem de grandeza |
|---|---|---|
| Dataflow | enquanto o job está ligado | ~US$ 0,20–0,30 por hora com 1 worker (estimativa) |
| Cloud Run | só durante as requisições; parado, não cobra | centavos |
| Pub/Sub, BigQuery (gravação e consultas), Cloud Build | por uso | centavos |
| Armazenamento (GCS, imagens, tabelas) | por mês | centavos |
| Endpoint do Vertex AI | não usado | — |
| VM do n8n (e2-small) | enquanto ligada; parada, só o disco | ~US$ 0,02 por hora (estimativa) |
| Gerador (Cloud Run Job) e painel (Cloud Run) | só enquanto rodam ou atendem | centavos |

Com a configuração do projeto, o único recurso que cobra por hora é o
Dataflow. Uma instância mínima no Cloud Run, se for ligada para a apresentação,
também passa a cobrar enquanto existir, e o armazenamento é cobrado sempre, em
centavos. O [`infra/teardown.sh`](infra/teardown.sh) desliga o que cobra por
hora, do mais caro ao mais barato:
- drena o job do Dataflow;
- apaga endpoints do Vertex AI;
- remove a instância mínima das revisões do Cloud Run, que é como o `deploy.sh` a configura;
- cancela o gerador, se estiver rodando, e para a VM do n8n.

Ele não apaga dados.

---

## Estrutura do repositório

```
Notebooks/     00–04  pipeline batch e modelo (Trabalho 1) · 05 validação e exportação (Trabalho 2)
sql/           bronze/ silver/ gold/ ml/ (Trabalho 1) · stream/ (Trabalho 2) · ops/ e ml/34 (Final)
producer/      gerador de eventos; Dockerfile e deploy como Cloud Run Job (Final)
streaming/     pipeline Apache Beam no Dataflow, com a chamada à API (Final)
api/           API FastAPI: código, Dockerfiles, deploy no Cloud Run e testes de paridade
orquestracao/  n8n: workflows exportados, script de boot da VM, importar/exportar/executar (Final)
painel/        painel web em tempo real com o botão de enviar fraude (Final)
infra/         preparar o streaming e o n8n, e desligar o que cobra
docs/          diagrama da arquitetura (imagem e o script que a gera), evidências dos testes e os slides
demo/          roteiro da apresentação ao vivo e scripts de preparação e conferência
```
