# Apresentação do Trabalho Final · sexta, 04/12/2026

Guia de bolso: só os comandos e a ordem. O roteiro completo, com as falas e o
plano B, está em [`README.md`](README.md). Limite de **10 minutos**; a meta é
**9 minutos**, com cronômetro visível.

Tudo roda no **Cloud Shell** do projeto `fraudflow-pdm-gps`.

## Antes

**T − 60 min**, na aba 1 do Cloud Shell:
```bash
cd ~/fraudflow && git pull && source ~/venv-beam/bin/activate
```
```bash
bash demo/preparar.sh
```

**T − 45 min:** console → Dataflow → `fraudflow-stream` com **1 worker atual**.

**T − 30 min**, cada um numa aba nova do Cloud Shell:
```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```
```bash
gcloud compute ssh fraudflow-n8n --zone=us-central1-a --tunnel-through-iap -- -N -L 8081:localhost:5678
```
Visualização na Web: porta **8080** = painel; **Alterar porta → 8081** = n8n (fazer login).

**T − 15 min**, na aba 1:
```bash
bash orquestracao/executar.sh 04
```

**T − 12 min**, na aba 1:
```bash
bash demo/conferir.sh
```

**T − 10 min:** abas abertas na ordem: slides · n8n · Dataflow · painel ·
BigQuery (consultas 1, 2, 3 do README) · Gmail.

## Durante (~9 min)

| Bloco | Tempo | O quê |
|---|---|---|
| Slides 1 a 9 | ~5 min | 6 e 7 só apontar: vão aparecer ao vivo |
| n8n | 1:00 | lista dos workflows · abrir o 04 · **Execute workflow** · nós verdes |
| Dataflow | 0:20 | o grafo: limpa e chama a API em lote |
| Painel | 1:15 | indicadores · **Enviar fraude** · narrar a trilha |
| BigQuery | 0:45 | consulta 1 (score e decisão em cada linha) · consulta 2 (Gold por minuto) |
| Gmail | 0:20 | o alerta da fraude enviada |
| Fechamento | 0:10 | "Código, workflows, SQL e README no GitHub." |

## Depois

```bash
cd ~/fraudflow && bash infra/teardown.sh
```
Fechar as abas do proxy e do túnel (`Ctrl` + `C`). Conferir o job como **Drained**.
