// FraudFlow dashboard. Fetches /api/painel every 5 s and redraws KPIs, charts and
// table. The "Send fraud" button publishes an actual fraud, and the trail follows
// the transaction through /api/transacao/{id} until the alert email.
'use strict';

const ATUALIZAR_MS = 5000;
const ACOMPANHAR_MS = 2000;
const DESISTIR_MS = 4 * 60 * 1000;
const FUSO = 'America/Sao_Paulo';

const estado = {
  janela: 30,
  pausado: false,
  filtro: 'todas',
  aberta: null,          // transaction with its details open
  dados: null,
  conhecidas: new Set(), // ids already drawn, to highlight new ones
  primeira: true,
  temporizador: null,
  demo: null,            // fraud sent by the button, while it is followed
};

const $ = (id) => document.getElementById(id);

// ------------------------------------------------------------------ formats
const numero = (v, casas = 0) =>
  v == null ? '–' : Number(v).toLocaleString('en-US', { minimumFractionDigits: casas, maximumFractionDigits: casas });
const dinheiro = (v) => (v == null ? '–' : Number(v).toLocaleString('en-US', { style: 'currency', currency: 'USD' }));
const pct = (v) => (v == null || !isFinite(v) ? '–' : `${(v * 100).toLocaleString('en-US', { maximumFractionDigits: 1 })}%`);
const hora = (iso, segundos = true) =>
  iso ? new Date(iso).toLocaleTimeString('en-GB', { timeZone: FUSO, hour: '2-digit', minute: '2-digit', ...(segundos && { second: '2-digit' }) }) : '–';
const dataDataset = (iso) =>
  iso ? new Date(iso).toLocaleString('en-GB', { timeZone: 'UTC', dateStyle: 'medium', timeStyle: 'medium' }) : '–';
const segundosEntre = (a, b) => (Date.parse(b) - Date.parse(a)) / 1000;
const esc = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
// Labels shown for the decision codes returned by the API.
const DECISOES = { APROVAR: 'APPROVE', REVISAR: 'REVIEW', BLOQUEAR: 'BLOCK' };
const selo = (decisao) =>
  decisao ? `<span class="selo ${decisao}">${DECISOES[decisao] ?? decisao}</span>` : '<span class="selo sem-score">NO SCORE</span>';

async function pedir(url, opcoes = {}) {
  const controle = new AbortController();
  const limite = setTimeout(() => controle.abort(), 20000);
  try {
    const resposta = await fetch(url, { ...opcoes, signal: controle.signal });
    const corpo = await resposta.json().catch(() => ({}));
    if (!resposta.ok) throw Object.assign(new Error(corpo.detail || `HTTP ${resposta.status}`), { status: resposta.status });
    return corpo;
  } finally {
    clearTimeout(limite);
  }
}

// ------------------------------------------------------------------ refresh cycle
async function atualizar() {
  clearTimeout(estado.temporizador);
  try {
    estado.dados = await pedir(`/api/painel?minutos=${estado.janela}`);
    $('aviso').hidden = true;
    desenhar();
    marcarEstado('vivo', `updated at ${hora(estado.dados.atualizado_em)}`);
  } catch (erro) {
    $('aviso').hidden = false;
    $('aviso').textContent = `Could not refresh (${erro.message}). Trying again in 5 s.`;
    marcarEstado('erro', 'no connection');
  }
  if (!estado.pausado && !document.hidden) estado.temporizador = setTimeout(atualizar, ATUALIZAR_MS);
}

function marcarEstado(classe, texto) {
  $('estado').className = `estado ${classe}`;
  $('estado-texto').textContent = estado.pausado ? 'paused' : texto;
}

function desenhar() {
  const { por_minuto: porMinuto, recentes } = estado.dados;
  const minutos = completarMinutos(porMinuto);
  desenharIndicadores(minutos, recentes);
  desenharGraficos(minutos);
  desenharTabela(recentes);
}

// One point per minute of the window, with zero where nothing arrived.
function completarMinutos(porMinuto) {
  const porChave = new Map(porMinuto.map((m) => [Date.parse(m.minuto), m]));
  const agora = Math.floor(Date.now() / 60000) * 60000;
  const lista = [];
  for (let t = agora - (estado.janela - 1) * 60000; t <= agora; t += 60000) {
    lista.push(porChave.get(t) ?? { minuto: new Date(t).toISOString(), transacoes: 0, aprovadas: 0, em_revisao: 0, bloqueadas: 0, sem_score: 0 });
  }
  lista.at(-1).parcial = true; // the current minute is still coming in
  return lista;
}

// ------------------------------------------------------------------ KPIs
function desenharIndicadores(minutos, recentes) {
  const soma = (campo) => minutos.reduce((s, m) => s + (m[campo] || 0), 0);
  const total = soma('transacoes');
  const barradas = soma('em_revisao') + soma('bloqueadas');
  const semScore = soma('sem_score');
  const valorBloqueado = soma('valor_bloqueado');
  // Percentiles do not add up: show the last full minute with traffic.
  const ultimo = [...minutos].reverse().find((m) => !m.parcial && m.transacoes > 0);

  const kpis = [
    { rotulo: 'Transactions', valor: numero(total), detalhe: `in the last ${estado.janela} min` },
    { rotulo: 'Rate', valor: ultimo ? `${numero(ultimo.transacoes / 60, 1)}/s` : '–', detalhe: ultimo ? `minute of ${hora(ultimo.minuto, false)}` : 'no traffic' },
    { rotulo: 'Flagged', valor: numero(barradas), detalhe: `${pct(total ? barradas / total : null)} · ${numero(soma('bloqueadas'))} blocked, ${dinheiro(valorBloqueado)}` },
    { rotulo: 'API latency (p95)', valor: ultimo?.latencia_api_p95_ms != null ? `${numero(ultimo.latencia_api_p95_ms)} ms` : '–', detalhe: 'per batch of up to 50, last minute' },
    { rotulo: 'Publish → decision (p95)', valor: ultimo?.atraso_p95_s != null ? `${numero(ultimo.atraso_p95_s, 1)} s` : '–', detalhe: 'Pub/Sub, Dataflow and API' },
    { rotulo: 'No score', valor: numero(semScore), detalhe: semScore ? 'the API did not answer: see the error table' : 'all scored by the API', alerta: semScore > 0 },
  ];
  $('kpis').innerHTML = kpis.map((k) => `
    <div class="kpi${k.alerta ? ' alerta' : ''}">
      <div class="rotulo">${k.rotulo}</div>
      <div class="valor">${k.valor}</div>
      <div class="detalhe">${esc(k.detalhe)}</div>
    </div>`).join('');
}

// ------------------------------------------------------------------ charts
const CAMADAS = [
  { campo: 'aprovadas', cor: 'var(--aprovar)', nome: 'Approved' },
  { campo: 'sem_score', cor: 'var(--sem-score)', nome: 'No score' },
  { campo: 'em_revisao', cor: 'var(--revisar)', nome: 'In review' },
  { campo: 'bloqueadas', cor: 'var(--bloquear)', nome: 'Blocked' },
];

function desenharGraficos(minutos) {
  barras($('grafico-volume'), minutos, CAMADAS, true);
  barras($('grafico-barradas'), minutos, CAMADAS.slice(2), false);
}

// Stacked bars in SVG, at the actual container width (so text is not distorted).
function barras(alvo, minutos, camadas, eixoX) {
  const largura = alvo.clientWidth;
  const altura = alvo.clientHeight;
  const margem = { esq: 36, dir: 4, topo: 6, base: eixoX ? 20 : 4 };
  const area = { l: largura - margem.esq - margem.dir, a: altura - margem.topo - margem.base };
  const totalDe = (m) => camadas.reduce((s, c) => s + (m[c.campo] || 0), 0);
  const maximo = Math.max(1, ...minutos.map(totalDe));
  const passo = area.l / minutos.length;
  const larguraBarra = Math.max(2, passo * 0.72);
  const y = (v) => margem.topo + area.a - (v / maximo) * area.a;

  const partes = [];
  for (const fracao of [0, 0.5, 1]) {
    const valor = Math.round(maximo * fracao);
    partes.push(`<line class="linha-grade" x1="${margem.esq}" x2="${largura - margem.dir}" y1="${y(valor)}" y2="${y(valor)}"/>`,
      `<text class="eixo" x="${margem.esq - 6}" y="${y(valor) + 4}" text-anchor="end">${numero(valor)}</text>`);
  }
  const rotularCada = Math.ceil(minutos.length / Math.max(2, Math.floor(area.l / 64)));
  minutos.forEach((m, i) => {
    const x = margem.esq + i * passo + (passo - larguraBarra) / 2;
    let base = 0;
    for (const c of camadas) {
      const v = m[c.campo] || 0;
      if (v) {
        partes.push(`<rect x="${x}" y="${y(base + v)}" width="${larguraBarra}" height="${y(base) - y(base + v)}" fill="${c.cor}"${m.parcial ? ' opacity=".5"' : ''}/>`);
        base += v;
      }
    }
    if (eixoX && i % rotularCada === 0) {
      partes.push(`<text class="eixo" x="${x + larguraBarra / 2}" y="${altura - 4}" text-anchor="middle">${hora(m.minuto, false)}</text>`);
    }
    partes.push(`<rect class="alvo" data-i="${i}" x="${margem.esq + i * passo}" y="${margem.topo}" width="${passo}" height="${area.a}"/>`);
  });
  alvo.innerHTML = `<svg role="img" aria-label="Decisions per minute">${partes.join('')}</svg>`;
  alvo.querySelectorAll('.alvo').forEach((r) => {
    r.addEventListener('mousemove', (e) => mostrarDica(e, minutos[r.dataset.i]));
    r.addEventListener('mouseleave', () => ($('dica').hidden = true));
  });
}

function mostrarDica(evento, m) {
  const dica = $('dica');
  dica.innerHTML = `<strong>${hora(m.minuto, false)}${m.parcial ? ' (in progress)' : ''}</strong>
    <div><span>Transactions</span><span>${numero(m.transacoes)}</span></div>
    ${CAMADAS.map((c) => `<div><span>${c.nome}</span><span>${numero(m[c.campo] || 0)}</span></div>`).join('')}
    <div><span>API latency p95</span><span>${m.latencia_api_p95_ms != null ? `${numero(m.latencia_api_p95_ms)} ms` : '–'}</span></div>
    <div><span>Delay p95</span><span>${m.atraso_p95_s != null ? `${numero(m.atraso_p95_s, 1)} s` : '–'}</span></div>`;
  dica.hidden = false;
  const x = Math.min(evento.clientX + 14, window.innerWidth - dica.offsetWidth - 8);
  dica.style.left = `${x}px`;
  dica.style.top = `${evento.clientY + 14}px`;
}

// ------------------------------------------------------------------ table
// The API sends the latest 50 flagged and the latest 50 of the rest. "All" shows the
// 50 most recent of the mix; the filters use the flagged ones of the whole window.
const barrada = (t) => t.decisao === 'REVISAR' || t.decisao === 'BLOQUEAR';
const LISTAS = {
  todas: (r) => r.slice(0, 50),
  barradas: (r) => r.filter(barrada),
  BLOQUEAR: (r) => r.filter((t) => t.decisao === 'BLOQUEAR'),
};

function desenharTabela(recentes) {
  const contagem = Object.fromEntries(Object.entries(LISTAS).map(([k, f]) => [k, f(recentes).length]));
  const nomes = { todas: 'All', barradas: 'Flagged', BLOQUEAR: 'Blocked' };
  document.querySelectorAll('#filtros button').forEach((b) => {
    b.textContent = `${nomes[b.dataset.filtro]} (${contagem[b.dataset.filtro]})`;
    b.classList.toggle('ativo', b.dataset.filtro === estado.filtro);
    b.setAttribute('aria-pressed', b.dataset.filtro === estado.filtro);
  });

  const visiveis = LISTAS[estado.filtro](recentes);
  $('vazio').hidden = visiveis.length > 0;
  const limiares = estado.dados.limiares;
  $('linhas').innerHTML = visiveis.map((t) => {
    const nova = !estado.primeira && !estado.conhecidas.has(t.transaction_id);
    const classes = ['linha', nova && 'nova', t.transaction_id === estado.demo?.id && 'demo'].filter(Boolean).join(' ');
    const linha = `
      <tr class="${classes}" data-id="${esc(t.transaction_id)}" tabindex="0" aria-expanded="${estado.aberta === t.transaction_id}">
        <td>${hora(t.processed_at)}</td>
        <td>${selo(t.decisao)}</td>
        <td class="num">${t.fraud_score != null ? numero(t.fraud_score, 4) : '–'}</td>
        <td class="num">${dinheiro(t.amount)}</td>
        <td>${esc(t.category)}</td>
        <td class="comerciante" title="${esc(t.merchant_name)}">${esc(t.merchant_name)}</td>
        <td>${esc(t.customer_state)}</td>
        <td>•••• ${esc(t.cartao_final)}</td>
        <td class="num">${t.latencia_api_ms != null ? `${numero(t.latencia_api_ms)} ms` : '–'}</td>
        <td class="num">${t.atraso_s != null ? `${numero(t.atraso_s, 1)} s` : '–'}</td>
      </tr>`;
    return estado.aberta === t.transaction_id ? linha + detalhe(t, limiares) : linha;
  }).join('');
  recentes.forEach((t) => estado.conhecidas.add(t.transaction_id));
  estado.primeira = false;
}

// The score on a gauge with the API policy bands. The scale is per band (approve
// 0–50%, review 50–80%, block 80–100% of the width): on a linear scale, the block
// band (0.9919 to 1) would take less than 1% of the width.
function detalhe(t, limiares) {
  const escala = (v) => {
    if (!limiares) return v * 100;
    const { revisar: r, bloquear: b } = limiares;
    if (v < r) return (v / r) * 50;
    if (v < b) return 50 + ((v - r) / (b - r)) * 30;
    return 80 + ((v - b) / (1 - b)) * 20;
  };
  const pos = (v) => `${Math.min(100, Math.max(0, escala(v)))}%`;
  const faixas = limiares ? `
      <div class="faixa revisar" style="left:50%;right:20%"></div>
      <div class="faixa bloquear" style="left:80%;right:0"></div>
      <div class="marca-limiar" style="left:${pos(limiares.revisar)}"><span>review ≥ ${numero(limiares.revisar, 3)}</span></div>
      <div class="marca-limiar" style="left:${pos(limiares.bloquear)}"><span>block ≥ ${numero(limiares.bloquear, 4)}</span></div>` : '';
  const ponteiro = t.fraud_score != null
    ? `<div class="ponteiro" style="left:${pos(t.fraud_score)}"><span>${numero(t.fraud_score, 4)}</span></div>` : '';
  return `
    <tr class="detalhe"><td colspan="10">
      <div class="detalhe-grade">
        <div>
          <div class="medidor" aria-label="Score ${t.fraud_score ?? 'missing'}">${faixas}${ponteiro}</div>
          <div class="medidor-legenda">Fraud score and the decision bands: approve, review, block. Each band has a fixed width, not to scale.</div>
        </div>
        <dl>
          <dt>Transaction</dt><dd>${esc(t.transaction_id)}</dd>
          <dt>Time in the dataset</dt><dd>${dataDataset(t.transaction_ts)} (UTC)</dd>
          <dt>Processed</dt><dd>${hora(t.processed_at)}</dd>
          <dt>Merchant</dt><dd>${esc(t.merchant_name)} · ${esc(t.category)}</dd>
        </dl>
      </div>
    </td></tr>`;
}

function alternarDetalhe(evento) {
  const linha = evento.target.closest('tr.linha');
  if (!linha) return;
  if (evento.type === 'keydown' && evento.key !== 'Enter' && evento.key !== ' ') return;
  evento.preventDefault();
  estado.aberta = estado.aberta === linha.dataset.id ? null : linha.dataset.id;
  desenharTabela(estado.dados.recentes);
}

// ------------------------------------------------------------------ send fraud
const ETAPAS = [
  { chave: 'publicada', titulo: 'Published', onde: 'Pub/Sub' },
  { chave: 'processada', titulo: 'Processed', onde: 'Dataflow' },
  { chave: 'pontuada', titulo: 'Scored', onde: 'API on Cloud Run' },
  { chave: 'gravada', titulo: 'Stored', onde: 'BigQuery (Silver)' },
  { chave: 'avisada', titulo: 'Email alert', onde: 'n8n, every minute' },
];

async function enviarFraude() {
  const botao = $('enviar');
  botao.disabled = true;
  botao.textContent = 'Sending…';
  try {
    const r = await pedir('/api/fraude', { method: 'POST' });
    estado.demo = { id: r.transaction_id, inicio: r.publicada_em, original: r, etapas: { publicada: r.publicada_em }, fim: false };
    $('trilha').hidden = false;
    $('trilha-resumo').innerHTML =
      `Confirmed fraud from the test set: <strong>${dinheiro(r.amount)}</strong> in ${esc(r.category)}, ${esc(r.merchant_name)} (${esc(r.customer_state)}). ` +
      `The first time through, the model decided ${selo(r.decisao_original)} with score ${numero(r.score_original, 4)}. ` +
      `New id: <code>${esc(r.transaction_id)}</code>.`;
    desenharTrilha();
    acompanhar();
  } catch (erro) {
    $('trilha').hidden = false;
    $('trilha-resumo').textContent = `Could not send: ${erro.message}`;
    $('etapas').innerHTML = '';
    botao.disabled = false;
  } finally {
    botao.textContent = 'Send fraud';
  }
}

async function acompanhar() {
  const demo = estado.demo;
  if (!demo || demo.fim) return;
  try {
    const t = await pedir(`/api/transacao/${encodeURIComponent(demo.id)}`);
    if (t.encontrada) {
      demo.etapas.processada = t.processed_at;
      demo.etapas.pontuada = t.scored_at;
      demo.etapas.gravada ??= new Date().toISOString(); // when it became visible to the query
      demo.decisao = t.decisao;
      demo.score = t.fraud_score;
      demo.latencia = t.latencia_api_ms;
      if (t.alerta_enviado_em) demo.etapas.avisada = t.alerta_enviado_em;
      // Approved transactions raise no alert: the trail ends at BigQuery.
      demo.fim = Boolean(t.alerta_enviado_em) || t.decisao === 'APROVAR' || !t.decisao;
    }
  } catch { /* one failed query does not end the follow-up */ }
  if (!demo.fim && Date.now() - Date.parse(demo.inicio) > DESISTIR_MS) {
    demo.fim = true;
    demo.esgotado = true;
  }
  desenharTrilha();
  if (demo.fim) {
    $('enviar').disabled = false;
    atualizar();
  } else {
    setTimeout(acompanhar, ACOMPANHAR_MS);
  }
}

function desenharTrilha() {
  const demo = estado.demo;
  if (!demo) return;
  const atual = ETAPAS.findIndex((e) => !demo.etapas[e.chave]);
  $('etapas').innerHTML = ETAPAS.map((e, i) => {
    const quando = demo.etapas[e.chave];
    let classe = quando ? 'feita' : i === atual && !demo.fim ? 'atual' : '';
    let texto = e.onde;
    if (quando && i > 0) texto += ` · <span class="tempo">+${numero(segundosEntre(demo.inicio, quando), 1)} s</span>`;
    if (quando && i === 0) texto += ` · ${hora(quando)}`;
    if (e.chave === 'pontuada' && quando) texto += `<br>${selo(demo.decisao)} ${numero(demo.score, 4)} · ${numero(demo.latencia)} ms`;
    if (e.chave === 'avisada' && demo.fim && !quando) {
      texto = demo.decisao === 'APROVAR' ? 'approved: no alert' : demo.decisao ? 'not alerted yet' : 'no score: see the error table';
      classe = demo.esgotado ? 'falhou' : '';
    }
    if (i === atual && !demo.fim) texto += ` · <span class="tempo">${numero(segundosEntre(demo.inicio, new Date().toISOString()), 0)} s</span>`;
    return `<li class="etapa ${classe}"><strong>${e.titulo}</strong>${texto}</li>`;
  }).join('');
  if (demo.esgotado) {
    $('trilha-resumo').insertAdjacentHTML('beforeend',
      '<br>4 minutes went by and the transaction did not reach the end: check whether Dataflow and n8n are running.');
    demo.esgotado = false;
  }
}

// Updates the timer of the current stage while the fraud is followed.
setInterval(() => { if (estado.demo && !estado.demo.fim) desenharTrilha(); }, 1000);

// ------------------------------------------------------------------ controls
$('janela').addEventListener('change', (e) => {
  estado.janela = Number(e.target.value);
  atualizar();
});
$('pausar').addEventListener('click', () => {
  estado.pausado = !estado.pausado;
  $('pausar').textContent = estado.pausado ? 'Resume' : 'Pause';
  if (estado.pausado) {
    clearTimeout(estado.temporizador);
    marcarEstado('pausado', 'paused');
  } else {
    atualizar();
  }
});
$('filtros').addEventListener('click', (e) => {
  const botao = e.target.closest('button');
  if (!botao || !estado.dados) return;
  estado.filtro = botao.dataset.filtro;
  desenharTabela(estado.dados.recentes);
});
$('linhas').addEventListener('click', alternarDetalhe);
$('linhas').addEventListener('keydown', alternarDetalhe);
$('enviar').addEventListener('click', enviarFraude);
document.addEventListener('visibilitychange', () => { if (!document.hidden && !estado.pausado) atualizar(); });
let redimensionar;
window.addEventListener('resize', () => {
  clearTimeout(redimensionar);
  redimensionar = setTimeout(() => estado.dados && desenharGraficos(completarMinutos(estado.dados.por_minuto)), 150);
});

atualizar();
