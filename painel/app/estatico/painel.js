// Painel do FraudFlow. Busca /api/painel a cada 5 s e redesenha indicadores,
// gráficos e tabela. O botão "Enviar fraude" publica uma fraude real e a
// trilha acompanha a transação por /api/transacao/{id} até o e-mail de alerta.
'use strict';

const ATUALIZAR_MS = 5000;
const ACOMPANHAR_MS = 2000;
const DESISTIR_MS = 4 * 60 * 1000;
const FUSO = 'America/Sao_Paulo';

const estado = {
  janela: 30,
  pausado: false,
  filtro: 'todas',
  aberta: null,          // transação com o detalhe aberto
  dados: null,
  conhecidas: new Set(), // ids já desenhados, para destacar as novas
  primeira: true,
  temporizador: null,
  demo: null,            // fraude enviada pelo botão, enquanto é acompanhada
};

const $ = (id) => document.getElementById(id);

// ------------------------------------------------------------------ formatos
const numero = (v, casas = 0) =>
  v == null ? '–' : Number(v).toLocaleString('pt-BR', { minimumFractionDigits: casas, maximumFractionDigits: casas });
const dinheiro = (v) => (v == null ? '–' : Number(v).toLocaleString('pt-BR', { style: 'currency', currency: 'USD' }));
const pct = (v) => (v == null || !isFinite(v) ? '–' : `${(v * 100).toLocaleString('pt-BR', { maximumFractionDigits: 1 })}%`);
const hora = (iso, segundos = true) =>
  iso ? new Date(iso).toLocaleTimeString('pt-BR', { timeZone: FUSO, hour: '2-digit', minute: '2-digit', ...(segundos && { second: '2-digit' }) }) : '–';
const dataDataset = (iso) =>
  iso ? new Date(iso).toLocaleString('pt-BR', { timeZone: 'UTC', dateStyle: 'short', timeStyle: 'medium' }) : '–';
const segundosEntre = (a, b) => (Date.parse(b) - Date.parse(a)) / 1000;
const esc = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const selo = (decisao) =>
  decisao ? `<span class="selo ${decisao}">${decisao}</span>` : '<span class="selo sem-score">SEM SCORE</span>';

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

// ------------------------------------------------------------------ ciclo de atualização
async function atualizar() {
  clearTimeout(estado.temporizador);
  try {
    estado.dados = await pedir(`/api/painel?minutos=${estado.janela}`);
    $('aviso').hidden = true;
    desenhar();
    marcarEstado('vivo', `atualizado às ${hora(estado.dados.atualizado_em)}`);
  } catch (erro) {
    $('aviso').hidden = false;
    $('aviso').textContent = `Não foi possível atualizar (${erro.message}). Tentando de novo em 5 s.`;
    marcarEstado('erro', 'sem conexão');
  }
  if (!estado.pausado && !document.hidden) estado.temporizador = setTimeout(atualizar, ATUALIZAR_MS);
}

function marcarEstado(classe, texto) {
  $('estado').className = `estado ${classe}`;
  $('estado-texto').textContent = estado.pausado ? 'pausado' : texto;
}

function desenhar() {
  const { por_minuto: porMinuto, recentes } = estado.dados;
  const minutos = completarMinutos(porMinuto);
  desenharIndicadores(minutos, recentes);
  desenharGraficos(minutos);
  desenharTabela(recentes);
}

// Um ponto por minuto da janela, com zero onde não chegou nada.
function completarMinutos(porMinuto) {
  const porChave = new Map(porMinuto.map((m) => [Date.parse(m.minuto), m]));
  const agora = Math.floor(Date.now() / 60000) * 60000;
  const lista = [];
  for (let t = agora - (estado.janela - 1) * 60000; t <= agora; t += 60000) {
    lista.push(porChave.get(t) ?? { minuto: new Date(t).toISOString(), transacoes: 0, aprovadas: 0, em_revisao: 0, bloqueadas: 0, sem_score: 0 });
  }
  lista.at(-1).parcial = true; // o minuto corrente ainda está chegando
  return lista;
}

// ------------------------------------------------------------------ indicadores
function desenharIndicadores(minutos, recentes) {
  const soma = (campo) => minutos.reduce((s, m) => s + (m[campo] || 0), 0);
  const total = soma('transacoes');
  const barradas = soma('em_revisao') + soma('bloqueadas');
  const semScore = soma('sem_score');
  const valorBloqueado = soma('valor_bloqueado');
  // Percentis não se somam: mostra o último minuto completo com tráfego.
  const ultimo = [...minutos].reverse().find((m) => !m.parcial && m.transacoes > 0);

  const kpis = [
    { rotulo: 'Transações', valor: numero(total), detalhe: `na janela de ${estado.janela} min` },
    { rotulo: 'Ritmo', valor: ultimo ? `${numero(ultimo.transacoes / 60, 1)}/s` : '–', detalhe: ultimo ? `minuto das ${hora(ultimo.minuto, false)}` : 'sem tráfego' },
    { rotulo: 'Barradas', valor: numero(barradas), detalhe: `${pct(total ? barradas / total : null)} · ${numero(soma('bloqueadas'))} bloqueadas, ${dinheiro(valorBloqueado)}` },
    { rotulo: 'Latência da API (p95)', valor: ultimo?.latencia_api_p95_ms != null ? `${numero(ultimo.latencia_api_p95_ms)} ms` : '–', detalhe: 'por lote de até 50, último minuto' },
    { rotulo: 'Publicação → decisão (p95)', valor: ultimo?.atraso_p95_s != null ? `${numero(ultimo.atraso_p95_s, 1)} s` : '–', detalhe: 'Pub/Sub, Dataflow e API' },
    { rotulo: 'Sem score', valor: numero(semScore), detalhe: semScore ? 'a API não respondeu: ver tabela de erros' : 'todas pontuadas pela API', alerta: semScore > 0 },
  ];
  $('kpis').innerHTML = kpis.map((k) => `
    <div class="kpi${k.alerta ? ' alerta' : ''}">
      <div class="rotulo">${k.rotulo}</div>
      <div class="valor">${k.valor}</div>
      <div class="detalhe">${esc(k.detalhe)}</div>
    </div>`).join('');
}

// ------------------------------------------------------------------ gráficos
const CAMADAS = [
  { campo: 'aprovadas', cor: 'var(--aprovar)', nome: 'Aprovadas' },
  { campo: 'sem_score', cor: 'var(--sem-score)', nome: 'Sem score' },
  { campo: 'em_revisao', cor: 'var(--revisar)', nome: 'Em revisão' },
  { campo: 'bloqueadas', cor: 'var(--bloquear)', nome: 'Bloqueadas' },
];

function desenharGraficos(minutos) {
  barras($('grafico-volume'), minutos, CAMADAS, true);
  barras($('grafico-barradas'), minutos, CAMADAS.slice(2), false);
}

// Barras empilhadas em SVG, na largura real do contêiner (o texto não distorce).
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
  alvo.innerHTML = `<svg role="img" aria-label="Decisões por minuto">${partes.join('')}</svg>`;
  alvo.querySelectorAll('.alvo').forEach((r) => {
    r.addEventListener('mousemove', (e) => mostrarDica(e, minutos[r.dataset.i]));
    r.addEventListener('mouseleave', () => ($('dica').hidden = true));
  });
}

function mostrarDica(evento, m) {
  const dica = $('dica');
  dica.innerHTML = `<strong>${hora(m.minuto, false)}${m.parcial ? ' (em andamento)' : ''}</strong>
    <div><span>Transações</span><span>${numero(m.transacoes)}</span></div>
    ${CAMADAS.map((c) => `<div><span>${c.nome}</span><span>${numero(m[c.campo] || 0)}</span></div>`).join('')}
    <div><span>Latência API p95</span><span>${m.latencia_api_p95_ms != null ? `${numero(m.latencia_api_p95_ms)} ms` : '–'}</span></div>
    <div><span>Atraso p95</span><span>${m.atraso_p95_s != null ? `${numero(m.atraso_p95_s, 1)} s` : '–'}</span></div>`;
  dica.hidden = false;
  const x = Math.min(evento.clientX + 14, window.innerWidth - dica.offsetWidth - 8);
  dica.style.left = `${x}px`;
  dica.style.top = `${evento.clientY + 14}px`;
}

// ------------------------------------------------------------------ tabela
// A API manda as 50 últimas barradas e as 50 últimas das demais. "Todas" são
// as 50 mais recentes da mistura; os filtros usam as barradas da janela inteira.
const barrada = (t) => t.decisao === 'REVISAR' || t.decisao === 'BLOQUEAR';
const LISTAS = {
  todas: (r) => r.slice(0, 50),
  barradas: (r) => r.filter(barrada),
  BLOQUEAR: (r) => r.filter((t) => t.decisao === 'BLOQUEAR'),
};

function desenharTabela(recentes) {
  const contagem = Object.fromEntries(Object.entries(LISTAS).map(([k, f]) => [k, f(recentes).length]));
  const nomes = { todas: 'Todas', barradas: 'Barradas', BLOQUEAR: 'Bloqueadas' };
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

// O score num medidor com as faixas da política da API. A escala é por faixa
// (aprovar 0–50%, revisar 50–80%, bloquear 80–100% da largura): numa escala
// linear, a faixa de bloqueio (0,9919 a 1) teria menos de 1% da largura.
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
      <div class="marca-limiar" style="left:${pos(limiares.revisar)}"><span>revisar ≥ ${numero(limiares.revisar, 3)}</span></div>
      <div class="marca-limiar" style="left:${pos(limiares.bloquear)}"><span>bloquear ≥ ${numero(limiares.bloquear, 4)}</span></div>` : '';
  const ponteiro = t.fraud_score != null
    ? `<div class="ponteiro" style="left:${pos(t.fraud_score)}"><span>${numero(t.fraud_score, 4)}</span></div>` : '';
  return `
    <tr class="detalhe"><td colspan="10">
      <div class="detalhe-grade">
        <div>
          <div class="medidor" aria-label="Score ${t.fraud_score ?? 'ausente'}">${faixas}${ponteiro}</div>
          <div class="medidor-legenda">Score de fraude e as faixas da decisão: aprovar, revisar, bloquear. Cada faixa tem largura fixa, fora de escala.</div>
        </div>
        <dl>
          <dt>Transação</dt><dd>${esc(t.transaction_id)}</dd>
          <dt>Horário no dataset</dt><dd>${dataDataset(t.transaction_ts)} (UTC)</dd>
          <dt>Processada</dt><dd>${hora(t.processed_at)}</dd>
          <dt>Comerciante</dt><dd>${esc(t.merchant_name)} · ${esc(t.category)}</dd>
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

// ------------------------------------------------------------------ enviar fraude
const ETAPAS = [
  { chave: 'publicada', titulo: 'Publicada', onde: 'Pub/Sub' },
  { chave: 'processada', titulo: 'Processada', onde: 'Dataflow' },
  { chave: 'pontuada', titulo: 'Pontuada', onde: 'API no Cloud Run' },
  { chave: 'gravada', titulo: 'Gravada', onde: 'BigQuery (Silver)' },
  { chave: 'avisada', titulo: 'Alerta por e-mail', onde: 'n8n, a cada minuto' },
];

async function enviarFraude() {
  const botao = $('enviar');
  botao.disabled = true;
  botao.textContent = 'Enviando…';
  try {
    const r = await pedir('/api/fraude', { method: 'POST' });
    estado.demo = { id: r.transaction_id, inicio: r.publicada_em, original: r, etapas: { publicada: r.publicada_em }, fim: false };
    $('trilha').hidden = false;
    $('trilha-resumo').innerHTML =
      `Fraude real do conjunto de teste: <strong>${dinheiro(r.amount)}</strong> em ${esc(r.category)}, ${esc(r.merchant_name)} (${esc(r.customer_state)}). ` +
      `Na primeira passagem, o modelo decidiu ${selo(r.decisao_original)} com score ${numero(r.score_original, 4)}. ` +
      `Novo id: <code>${esc(r.transaction_id)}</code>.`;
    desenharTrilha();
    acompanhar();
  } catch (erro) {
    $('trilha').hidden = false;
    $('trilha-resumo').textContent = `Não foi possível enviar: ${erro.message}`;
    $('etapas').innerHTML = '';
    botao.disabled = false;
  } finally {
    botao.textContent = 'Enviar fraude';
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
      demo.etapas.gravada ??= new Date().toISOString(); // quando ficou visível na consulta
      demo.decisao = t.decisao;
      demo.score = t.fraud_score;
      demo.latencia = t.latencia_api_ms;
      if (t.alerta_enviado_em) demo.etapas.avisada = t.alerta_enviado_em;
      // Aprovada não gera alerta: a trilha termina no BigQuery.
      demo.fim = Boolean(t.alerta_enviado_em) || t.decisao === 'APROVAR' || !t.decisao;
    }
  } catch { /* uma falha de consulta não encerra o acompanhamento */ }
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
      texto = demo.decisao === 'APROVAR' ? 'aprovada: não gera alerta' : demo.decisao ? 'ainda não avisada' : 'sem score: ver tabela de erros';
      classe = demo.esgotado ? 'falhou' : '';
    }
    if (i === atual && !demo.fim) texto += ` · <span class="tempo">${numero(segundosEntre(demo.inicio, new Date().toISOString()), 0)} s</span>`;
    return `<li class="etapa ${classe}"><strong>${e.titulo}</strong>${texto}</li>`;
  }).join('');
  if (demo.esgotado) {
    $('trilha-resumo').insertAdjacentHTML('beforeend',
      '<br>Passaram 4 minutos sem a transação chegar ao fim: confira se o Dataflow e o n8n estão ligados.');
    demo.esgotado = false;
  }
}

// Atualiza o cronômetro da etapa atual enquanto a fraude é acompanhada.
setInterval(() => { if (estado.demo && !estado.demo.fim) desenharTrilha(); }, 1000);

// ------------------------------------------------------------------ controles
$('janela').addEventListener('change', (e) => {
  estado.janela = Number(e.target.value);
  atualizar();
});
$('pausar').addEventListener('click', () => {
  estado.pausado = !estado.pausado;
  $('pausar').textContent = estado.pausado ? 'Continuar' : 'Pausar';
  if (estado.pausado) {
    clearTimeout(estado.temporizador);
    marcarEstado('pausado', 'pausado');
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
