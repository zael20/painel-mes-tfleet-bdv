// Monitor Frota — Otimização de rotas: MODO EDIÇÃO (simulação manual no mapa).
// Usa as variáveis do lotacao.html (oMap, otimRes, embL, ROT_SEL, CORES, api, esc, fmt, $, embPeriodo, embLoad, otimRender...).
// Nada aqui grava no banco nem muda a TFleet: é uma simulação, guardada só neste navegador.
(function () {
  "use strict";
  const LIM = 500;            // máximo a pé até a parada (m)
  const VEL_PAD = 25;         // km/h na cidade quando não há GPS do Monitor
  const PARADA_MIN = 0.5;     // minutos por parada (abre/fecha porta)
  const ED = window.OtimEd = { ativo: false, full: false, verSug: false, sugs: [] };
  let R = [];                 // rotas em edição
  let P = [];                 // pontos de embarque (da rota original) [{id, rota, dest, lat, lon, dia, pessoas, vezes, hora}]
  let ativa = null, modo = "linha", tmp = [], hist = [], chave = "", vivo = 0;
  const dist = (a, b) => Otim.dist(a, b);
  const km = pts => { let s = 0; for (let i = 1; i < pts.length; i++) s += dist(pts[i - 1], pts[i]); return s / 1000; };
  const f1 = n => (+n).toLocaleString("pt-BR", { maximumFractionDigits: 1 });
  const sinal = (n, u) => (n > 0 ? "+" : n < 0 ? "−" : "±") + f1(Math.abs(n)) + (u ? " " + u : "");
  const porId = id => R.find(r => r.id === id);
  // ---- tempo na cidade: percurso com trânsito + paradas + semáforos (pico 06–08 h e 17–18 h)
  const TRANS = { pico: { fator: 1.35, parada: 0.8, sem: 0.9, vel: 18 }, normal: { fator: 1.1, parada: PARADA_MIN, sem: 0.4, vel: VEL_PAD } };
  const hMin = h => { const m = /(\d{1,2}):(\d{2})/.exec(h || ""); return m ? +m[1] * 60 + +m[2] : null; };
  const ehPico = m => m != null && (m >= 360 && m < 480 || m >= 1020 && m < 1080);
  function horaRota(r) {
    const t = r.trilhas && r.trilhas[r.tSel];
    if (t && t.saida) { const d = new Date(t.saida); if (!isNaN(d)) return d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit", timeZone: "America/Belem" }); }
    const hs = r.orig.paradas.map(s => s.horario).filter(h => hMin(h) != null).sort();
    return hs[0] || null;
  }
  function transito(r) {
    const esc_ = ED.trans || "auto", h = horaRota(r);
    const pico = esc_ === "pico" || esc_ === "auto" && ehPico(hMin(h));
    return { pico, h, ...TRANS[pico ? "pico" : "normal"] };
  }
  // semáforos do OpenStreetMap (Paragominas), guardados 30 dias no navegador
  let SEM = null, semErro = "";
  async function carregaSemaforos() {
    try { const c = JSON.parse(localStorage.getItem("otim_semaforos") || "null"); if (c && Date.now() - c.t < 30 * 864e5 && c.pts) { SEM = c.pts; return; } } catch (e) { /* refaz */ }
    try {
      const q = '[out:json][timeout:40];(node["highway"="traffic_signals"](-3.12,-47.50,-2.86,-47.22);node["crossing"="traffic_signals"](-3.12,-47.50,-2.86,-47.22););out;';
      const rsp = await fetch("https://overpass-api.de/api/interpreter", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: "data=" + encodeURIComponent(q) });
      if (!rsp.ok) throw new Error("HTTP " + rsp.status);
      const pts = [];
      for (const e of (await rsp.json()).elements || []) { const p = [e.lat, e.lon]; if (!pts.some(x => dist(x, p) < 35)) pts.push(p); }   // mesmo cruzamento = 1 semáforo
      SEM = pts; semErro = ""; localStorage.setItem("otim_semaforos", JSON.stringify({ t: Date.now(), pts }));
    } catch (e) { SEM = null; semErro = "não carregou os semáforos do OpenStreetMap (" + e.message + ")"; }
  }
  const semNaRota = pts => !SEM || pts.length < 2 ? [] : SEM.filter(q => noTracado(pts, q).d <= 20);
  function minutosDe(r, pts, nPar, T) {
    const v = (r.velGps ? r.vel : T.vel), kmv = km(pts), nSem = semNaRota(pts).length;
    const perc = kmv / v * 60 * T.fator, par = nPar * T.parada, sem = nSem * T.sem;
    return { tot: perc + par + sem, perc, par, sem, nSem };
  }

  // ---- ponto mais perto numa polilinha: {k (segmento), p, d}
  function noTracado(pts, q) {
    let best = { k: 0, p: pts[0], d: 1e12 };
    for (let k = 0; k < pts.length - 1; k++) {
      const a = pts[k], b = pts[k + 1], ax = b[1] - a[1], ay = b[0] - a[0], L2 = ax * ax + ay * ay;
      let t = L2 ? ((q[1] - a[1]) * ax + (q[0] - a[0]) * ay) / L2 : 0; t = Math.max(0, Math.min(1, t));
      const p = [a[0] + ay * t, a[1] + ax * t], d = dist(p, q);
      if (d < best.d) best = { k, p, d };
    }
    return best;
  }
  function simplifica(pts, tol) {
    if (pts.length < 3) return pts.map(p => p.slice());
    const keep = new Uint8Array(pts.length); keep[0] = keep[pts.length - 1] = 1;
    const pilha = [[0, pts.length - 1]];
    while (pilha.length) {
      const [i, j] = pilha.pop(); let md = 0, mk = -1;
      for (let k = i + 1; k < j; k++) { const d = noTracado([pts[i], pts[j]], pts[k]).d; if (d > md) { md = d; mk = k; } }
      if (md > tol) { keep[mk] = 1; pilha.push([i, mk], [mk, j]); }
    }
    return pts.filter((_, k) => keep[k]).map(p => p.slice());
  }
  function prepLinha() {   // traçado vira pontos (vértices) editáveis: tira pontos repetidos/colineares (até 4 m)
    for (const r of R) if (!r.simpl) {
      const igual = JSON.stringify(r.pontos) === JSON.stringify(r.orig.pontos);
      r.orig.pontos = simplifica(r.orig.pontos, 4);
      r.pontos = igual ? r.orig.pontos.map(p => p.slice()) : simplifica(r.pontos, 4);
      r.simpl = true;
    }
  }
  function paradaPerto(r, q) {
    let b = null, bd = 1e12;
    for (const s of r.paradas) { const d = dist([s.lat, s.lon], q); if (d < bd) { bd = d; b = s; } }
    return b ? { s: b, d: bd } : null;
  }
  // a pé: até a parada mais perto da rota (sem parada cadastrada: até o traçado)
  function aPe(r, q) { const pp = paradaPerto(r, q); return pp ? pp : { s: null, d: noTracado(r.pontos, q).d }; }

  // ---- velocidade na cidade a partir do GPS do Monitor (mediana dos trechos entre 5 e 60 km/h)
  function velocidade(tr) {
    const v = [];
    for (const t of tr) for (let i = 1; i < t.pontos.length; i++) {
      const a = t.pontos[i - 1], b = t.pontos[i], dt = (b[2] - a[2]) / 3600; if (dt <= 0) continue;
      const kmh = dist(a, b) / 1000 / dt; if (kmh >= 5 && kmh <= 60) v.push(kmh);
    }
    if (v.length < 20) return null;
    v.sort((a, b) => a - b); return v[Math.floor(v.length / 2)];
  }
  function desvio(r, t) {   // % dos pontos do GPS a mais de 150 m do traçado programado (original)
    if (!t || t.pontos.length < 10) return null;
    const fora = t.pontos.filter(q => noTracado(r.orig.pontos, q).d > 150).length;
    return Math.round(fora / t.pontos.length * 100);
  }

  // ---- abrir / sair
  ED.abrir = async function (rts, sg) {
    if (!rts || !rts.length) { alert("Escolha de 1 a 6 rotas no filtro Rotas (ou abra uma sugestão) para entrar no modo edição."); return; }
    if (rts.length > 6) { alert(`São ${rts.length} rotas no filtro. Escolha até 6 no filtro Rotas para entrar no modo edição.`); return; }
    if (!$("#oSent").value) { alert("Escolha o Sentido (Ida ou Volta) para editar."); return; }
    ED.ativo = true; ED.aviso = ""; $("#oEdBt").classList.add("on"); $("#oEdBt").textContent = "✏️ Sair do modo edição";
    if (!otimEmb) { otimEmb = true; $("#oEmb").checked = true; $("#oEmbBar").hidden = false; }
    await embLoad();
    $("#oEmbInfo").textContent = embPerTxt() + ": embarques do período no modo edição (número no círculo = pessoas diferentes).";
    ED.per = embPeriodo().join("|");
    chave = "otim_ed|" + rts.map(r => r.id).sort().join(",") + "|" + embPeriodo().join("|");
    R = rts.map((rt, i) => ({ id: rt.id, linha: rt.linha, linhaBdv: rt.linhaBdv || rt.linha, sentido: rt.sentido, rt,
      cor: CORES[i % CORES.length], orig: { pontos: rt.pontos.map(p => [+p[0], +p[1]]), paradas: rt.paradas.map((s, n) => ({ lat: +s.lat, lon: +s.lon, endereco: s.endereco || "", horario: s.horario || "", n, o: [+s.lat, +s.lon] })) },
      pontos: rt.pontos.map(p => [+p[0], +p[1]]), paradas: rt.paradas.map((s, n) => ({ lat: +s.lat, lon: +s.lon, endereco: s.endereco || "", horario: s.horario || "", n, o: [+s.lat, +s.lon] })),
      trilhas: null, tSel: 0, vel: VEL_PAD, velGps: false, onibus: Math.max(1, (rt.occ && rt.occ.onibus) || 1), carga: rt.carga }));
    // pontos de embarque do período (otim_embarques), juntando as situações do mesmo ponto
    const M = new Map();
    for (const e of embL || []) {
      const r = R.find(x => Otim.solta(x.linhaBdv) === Otim.solta(e.linha) || Otim.solta(x.linha) === Otim.solta(e.linha)); if (!r || e.sentido !== r.sentido) continue;
      const k = r.id + "|" + Math.round(e.lat * 1000) + ":" + Math.round(e.lon * 1000);
      let p = M.get(k); if (!p) M.set(k, p = { id: k, rota: r.id, dest: r.id, linha: e.linha, sentido: r.sentido, lat: e.lat, lon: e.lon, pessoas: 0, vezes: 0, dias: 0, hora: e.hora, hmin: e.hora_min, hmax: e.hora_max, por: {}, _v: 0 });
      p.pessoas += e.pessoas; p.vezes += e.vezes; p.dias = Math.max(p.dias, e.dias); p.por[e.situacao] = (p.por[e.situacao] || 0) + e.pessoas;
      if (e.hora_min < p.hmin) p.hmin = e.hora_min; if (e.hora_max > p.hmax) p.hmax = e.hora_max;
      if (e.vezes > p._v) { p._v = e.vezes; p.lat = e.lat; p.lon = e.lon; p.hora = e.hora; }
    }
    P = [...M.values()];
    // embarque longe do bairro da rota (ex.: GPS lido na mina ou na estrada) não é ponto de coleta: fica fora do mapa
    for (const r of R) {
      const ps = P.filter(p => p.rota === r.id); r.foraArea = 0;
      if (ps.length < 3) continue;
      const md = k => ps.map(p => p[k]).sort((a, b) => a - b)[Math.floor(ps.length / 2)], c = [md("lat"), md("lon")];
      for (const p of ps) if (dist([p.lat, p.lon], c) > 8000) { p.fora = true; r.foraArea += p.pessoas; }
    }
    P = P.filter(p => !p.fora);
    for (const r of R) {
      const ps = P.filter(p => p.rota === r.id);
      r.dias = Math.max(1, ...ps.map(p => p.dias));
      ps.forEach(p => p.dia = p.vezes / r.dias);
      r.somaDia = ps.reduce((s, p) => s + p.dia, 0);
      if (r.carga == null) r.carga = r.somaDia / r.onibus;
    }
    hist = []; ativa = R[0].id; modo = "linha"; tmp = [];
    // simulação salva neste navegador
    try {
      const sv = JSON.parse(localStorage.getItem(chave) || "null");
      if (sv && !sg) { for (const x of sv.rotas || []) { const r = porId(x.id); if (r) { r.pontos = x.pontos; r.paradas = x.paradas; } } for (const [id, d] of sv.mov || []) { const p = P.find(q => q.id === id); if (p && porId(d)) p.dest = d; } ED.aviso = "Simulação salva neste navegador carregada. ⟲ volta ao original."; }
    } catch (e) { /* ignora */ }
    ED.sugs = (otimRes && otimRes.sug || []).filter(x => x.sentido === R[0].sentido && porId(x.principal) && sugMov(x).length);
    const sgs = [].concat(sg || []);
    sgs.forEach(aplicaSugestao);
    if (sgs.length > 1) ED.aviso = `${sgs.length} sugestões aplicadas como base: pessoas já movidas. Ajuste à vontade ou ⟲ volta ao original.`;
    $("#oKpis").hidden = true; $("#oLista").hidden = true; $("#oSugBox").hidden = true;
    render(true);
    carregaTrilhas();
    if (!SEM) carregaSemaforos().then(() => { if (ED.ativo) render(false); });
  };
  ED.sair = function () {
    ED.ativo = false; tmp = []; $("#oEdBt").classList.remove("on"); $("#oEdBt").textContent = "✏️ Modo edição";
    $("#oEd").innerHTML = ""; $("#oEdBar").innerHTML = ""; $("#oEdBar").hidden = true; $("#oKpis").hidden = false; $("#oLista").hidden = false; $("#oSugBox").hidden = false;
    ED.full = false; ED.verSug = false; ED.limpo = false; telaCheia();
    if (oMap) { oMap.off("click", clique); oMap.off("moveend", aoMover); oMap.getContainer().style.cursor = ""; }
    otimRender();
  };
  // sugestão da IA -> já começa com as pessoas movidas para a rota que recebe
  // quais pontos a sugestão move (sem aplicar): [{p, de, para}]
  function sugMov(sg) {
    const rec = Object.keys(sg.papel || {}).find(id => sg.papel[id] === "recebe") || Object.keys(sg.papel || {}).find(id => sg.papel[id] === "recebe2");
    const de = porId(sg.principal), para = rec && porId(rec);
    if (!de || !para || sg.tipo === "SOBREPOSTA" && sg.papel[sg.principal] !== "sai") return [];
    const alvo = sg.tipo === "LOTA_FIM" ? (sg.pontosFim || []) : (sg.pontos || []);
    return P.filter(p => p.rota === de.id && alvo.some(q => dist([p.lat, p.lon], q) < 130)).map(p => ({ p, de, para }));
  }
  function aplicaSugestao(sg) {
    const l = sugMov(sg); if (!l.length) return;
    l.forEach(x => x.p.dest = x.para.id);
    ED.aviso = `Sugestão aberta para mexer: pessoas da ${l[0].de.linha} já movidas para a ${l[0].para.linha}. Ajuste à vontade.`;
  }
  // tela cheia: mapa grande, ferramentas na lateral, cartões embaixo
  function telaCheia() {
    const sec = $("#oMapa").closest("section"); sec.classList.toggle("ed-full", ED.full && ED.ativo);
    document.body.style.overflow = ED.full && ED.ativo ? "hidden" : ""; document.body.classList.toggle("ed-full-on", ED.full && ED.ativo);
    if (oMap) setTimeout(() => oMap.invalidateSize(), 60);
  }
  document.addEventListener("keydown", e => { if (e.key === "Escape" && ED.full && ED.ativo) { ED.full = false; telaCheia(); render(false); } });
  async function carregaTrilhas() {
    const [d0, d1] = embPeriodo();
    await Promise.all(R.map(async r => {
      try { r.trilhas = await api("rpc/otim_trilha", { p_linha: r.linhaBdv, p_sentido: r.sentido, p_de: d0, p_ate: d1, p_max: 8 }); }
      catch (e) { r.trilhas = []; r.trilhaErro = /otim_trilha|404|function/i.test(e.message) ? "falta rodar o lotacao-v16-otim-trilha.sql" : e.message; }
      r.trilhas = (r.trilhas || []).filter(t => Array.isArray(t.pontos) && t.pontos.length > 1);
      r.tSel = Math.max(0, r.trilhas.findIndex(t => t.n >= 60));
      const v = velocidade(r.trilhas); if (v) { r.vel = v; r.velGps = true; }
    }));
    if (ED.ativo) render(false);
  }

  // ---- contas da simulação
  function contas() {
    const out = {};
    for (const r of R) {
      const kmO = km(r.orig.pontos), kmN = km(r.pontos);
      const T = transito(r), mO = minutosDe(r, r.orig.pontos, r.orig.paradas.length, T), mN = minutosDe(r, r.pontos, r.paradas.length, T), minO = mO.tot, minN = mN.tot;
      const sai = P.filter(p => p.rota === r.id && p.dest !== r.id).reduce((s, p) => s + p.dia, 0);
      const entra = P.filter(p => p.dest === r.id && p.rota !== r.id).reduce((s, p) => s + p.dia, 0);
      const carga = r.carga == null ? null : r.carga + (entra - sai) / r.onibus;
      const longe = P.filter(p => p.dest === r.id).map(p => ({ p, a: aPe(r, [p.lat, p.lon]) })).filter(x => x.a.d > LIM);
      const t = r.trilhas && r.trilhas[r.tSel];
      out[r.id] = { kmO, kmN, dMin: minN - minO, T, mO, mN, dKm: kmN - kmO, sai, entra, carga, vagas: carga == null ? null : Math.floor((+$("#fCap").value || 40) - carga),
        vagasO: r.carga == null ? null : Math.floor((+$("#fCap").value || 40) - r.carga), longe, longeDia: longe.reduce((s, x) => s + x.p.dia, 0),
        tri: t ? { min: t.minutos, km: km(t.pontos), dia: t.data_local, frota: t.frota, desvio: desvio(r, t), n: t.n } : null };
    }
    return out;
  }

  // ---- desenho
  function render(ajusta) {
    if (!oMap) return;
    if (oMap._camada) oMap.removeLayer(oMap._camada);
    const g = L.featureGroup().addTo(oMap); oMap._camada = g;
    oMap.off("click", clique); oMap.on("click", clique);
    oMap.getContainer().style.cursor = modo === "trecho" || modo === "parada" ? "crosshair" : "";
    if (modo === "linha") prepLinha();
    oMap.off("moveend", aoMover); if (modo === "linha") oMap.on("moveend", aoMover);
    const C = contas();
    let linhasAtiva = [];
    if (ED.limpo) {   // só as linhas das rotas, sem pontos, paradas nem GPS
      for (const r of R) {
        L.polyline(r.pontos, { color: "#fff", weight: 7, opacity: .6, interactive: false }).addTo(g);
        L.polyline(r.pontos, { color: r.cor, weight: 4 }).bindTooltip(`<b>${esc(r.linha)}</b>`, { sticky: true }).addTo(g);
      }
      painel(C);
      $("#oLeg").innerHTML = R.map(r => `<span><i style="background:${r.cor};height:4px"></i>${esc(r.linha)}</span>`).join("") + '<span class="muted">· só as linhas (🧹 de novo mostra tudo)</span>';
      if (ajusta) { const b = L.latLngBounds(R.flatMap(r => r.pontos)); if (b.isValid()) oMap.fitBounds(b.pad(.1), { animate: false }); }
      return;
    }
    for (const r of R) {
      const mexeu = JSON.stringify(r.pontos) !== JSON.stringify(r.orig.pontos);
      if (mexeu) L.polyline(r.orig.pontos, { color: "#9aa5b1", weight: 3, opacity: .8, dashArray: "6 6" }).bindTooltip(`${esc(r.linha)} · traçado original`).addTo(g);
      const t = r.trilhas && r.trilhas[r.tSel];
      if (t) L.polyline(t.pontos.map(q => [q[0], q[1]]), { color: r.cor, weight: 3, opacity: .9, dashArray: "1 7", lineCap: "round" })
        .bindTooltip(`${esc(r.linha)} · rota REALIZADA (GPS do Monitor) ${dBR(t.data_local)} carro ${esc(t.frota)}, ${t.minutos} min`).addTo(g);
      const lb = L.polyline(r.pontos, { color: "#fff", weight: r.id === ativa ? 8 : 6, opacity: .7, interactive: false }).addTo(g);
      const lt = L.polyline(r.pontos, { color: r.cor, weight: r.id === ativa ? 5 : 3, opacity: 1 });
      if (r.id === ativa) linhasAtiva = [lb, lt];
      lt
        .bindTooltip(`<b>${esc(r.linha)}</b> · ${mexeu ? "traçado SIMULADO" : "traçado programado"}<br>clique no cartão da rota para editar`, { sticky: true })
        .on("click", ev => { if ((modo === "mover" || modo === "linha") && r.id !== ativa) { L.DomEvent.stop(ev); ativa = r.id; render(false); } }).addTo(g);
      r.paradas.forEach((s, i) => {
        const ed = r.id === ativa;
        const m = L.marker([s.lat, s.lon], { draggable: ed && modo === "mover", interactive: modo === "mover", zIndexOffset: ed ? 500 : 0, icon: L.divIcon({ className: "", iconSize: [14, 14], iconAnchor: [7, 7],
          html: `<div style="width:12px;height:12px;border-radius:50%;background:#fff;border:3px solid ${r.cor};box-shadow:0 0 2px #000${s.nova ? ";outline:2px dashed #fff" : ""}"></div>` }) })
          .bindTooltip(`Parada ${esc(r.linha)}${s.horario ? " · " + esc(s.horario) : ""}${s.nova ? " · NOVA" : ""}<br>${esc(s.endereco || "")}${ed ? "<br><i>arraste para mudar · clique para remover</i>" : ""}`).addTo(g);
        if (ed) {
          m.on("dragstart", guarda);
          m.on("dragend", () => { const ll = m.getLatLng(); s.lat = ll.lat; s.lon = ll.lng; s.movida = true; salva(); render(false); });
          m.on("click", ev => { L.DomEvent.stop(ev); if (modo === "trecho") return; if (confirm(`Remover esta parada da ${r.linha}?`)) { guarda(); r.paradas.splice(i, 1); salva(); render(false); } });
        }
      });
    }
    if (modo === "linha") vertices(g, porId(ativa), linhasAtiva);
    // embarques: cor da rota onde a pessoa vai embarcar (destino); anel vermelho = mais de 500 m a pé
    for (const p of P.slice().sort((a, b) => a.dia - b.dia)) {
      const d = porId(p.dest), a = aPe(d, [p.lat, p.lon]), longe = a.d > LIM, movido = p.dest !== p.rota;
      if (movido && a.s) L.polyline([[p.lat, p.lon], [a.s.lat, a.s.lon]], { color: longe ? "#e5484d" : "#ff9f1a", weight: 2, dashArray: "5 5" }).addTo(g);
      const tam = Math.round(Math.min(20 + Math.sqrt(p.pessoas) * 6, 42));
      L.marker([p.lat, p.lon], { zIndexOffset: 1000, interactive: modo === "mover" || modo === "linha", icon: L.divIcon({ className: "", iconSize: [tam, tam], iconAnchor: [tam / 2, tam / 2],
        html: `<div class="emb-pt" style="width:${tam}px;height:${tam}px;background:${d.cor};${longe ? "border:3px solid #e5484d;" : ""}${movido ? "outline:2px dashed #ff9f1a;outline-offset:1px;" : ""}">${p.pessoas}</div>` }) })
        .bindPopup(() => popupPonto(p)).addTo(g);
    }
    if (SEM) for (const q of SEM) if (R.some(r => noTracado(r.pontos, q).d <= 20 || noTracado(r.orig.pontos, q).d <= 20))
      L.marker(q, { interactive: true, icon: L.divIcon({ className: "", iconSize: [16, 16], iconAnchor: [8, 8], html: '<div style="font-size:13px;line-height:16px;text-align:center;filter:drop-shadow(0 0 1px #000)">🚦</div>' }) }).bindTooltip("Semáforo (OpenStreetMap)").addTo(g);
    if (ED.verSug) for (const sg of ED.sugs) for (const { p, para } of sugMov(sg)) {
      if (p.dest === para.id) continue;
      const a = aPe(para, [p.lat, p.lon]); if (!a.s) continue;
      L.polyline([[p.lat, p.lon], [a.s.lat, a.s.lon]], { color: "#8e4ec6", weight: 3, dashArray: "2 6", lineCap: "round" })
        .bindTooltip(`💡 Sugestão: ${p.pessoas} pessoa(s) da ${esc(p.dest === p.rota ? porId(p.rota).linha : porId(p.dest).linha)} → <b>${esc(para.linha)}</b> (${Math.round(a.d)} m a pé)`).addTo(g);
      L.circleMarker([p.lat, p.lon], { radius: 18, color: "#8e4ec6", weight: 3, fill: false, interactive: false }).addTo(g);
    }
    if (tmp.length) {
      L.polyline(tmp, { color: "#ff9f1a", weight: 5, dashArray: "8 6" }).addTo(g);
      tmp.forEach(q => L.circleMarker(q, { radius: 5, color: "#ff9f1a", fillColor: "#fff", fillOpacity: 1, weight: 3 }).addTo(g));
    }
    painel(C);
    $("#oLeg").innerHTML = `<span><i style="background:#888;height:4px"></i>traçado (cor da rota; grosso = rota ativa)</span><span><i style="background:repeating-linear-gradient(90deg,#888 0 2px,transparent 2px 8px);height:4px"></i>rota REALIZADA (GPS do Monitor)</span>` +
      `<span><i style="background:repeating-linear-gradient(90deg,#9aa5b1 0 6px,transparent 6px 12px);height:4px"></i>traçado original (quando mexido)</span><span><i class="pt" style="background:#fff;border:3px solid #888"></i>parada</span>` +
      `<span><i class="pt" style="background:#888;border:2px solid #fff"></i>embarque (nº = pessoas diferentes no período, cor = rota onde vai embarcar)</span><span><i class="pt" style="background:#888;outline:2px dashed #ff9f1a"></i>movido na simulação</span><span><i class="pt" style="background:#888;border:3px solid #e5484d"></i>mais de ${LIM} m a pé</span>` +
      (ED.verSug ? `<span><i style="background:repeating-linear-gradient(90deg,#8e4ec6 0 3px,transparent 3px 8px);height:4px"></i>💡 sugestão (ainda não aplicada)</span>` : "");
    if (ajusta) {
      const alvo = embFoco([...P.map(p => [p.lat, p.lon]), ...R.flatMap(r => r.paradas.map(s => [s.lat, s.lon]))]);
      oMap.stop(); if (alvo.length) oMap.fitBounds(L.latLngBounds(alvo).pad(.15), { maxZoom: 16, animate: false });
    }
  }
  // ---- vértices arrastáveis da rota ativa (só os que aparecem na tela, com zoom >= 14)
  function aoMover() { if (ED.ativo && modo === "linha") render(false); }
  function vertices(g, r, linhas) {
    ED.avisoLinha = "";
    if (oMap.getZoom() < 14) { ED.avisoLinha = "Aproxime o mapa (zoom) para aparecerem os pontos da linha."; return; }
    const B = oMap.getBounds().pad(.1), vis = [];
    for (let i = 0; i < r.pontos.length; i++) if (B.contains(r.pontos[i])) vis.push(i);
    if (vis.length > 350) { ED.avisoLinha = `São ${vis.length} pontos nessa área: aproxime mais o mapa para mexer.`; return; }
    const atualiza = () => { linhas.forEach(l => l.setLatLngs(r.pontos)); clearTimeout(vivo); vivo = setTimeout(() => painel(contas()), 120); };
    const fim = () => { r.mexeu = true; salva(); render(false); };
    const ic = (cls) => L.divIcon({ className: "", iconSize: [16, 16], iconAnchor: [8, 8], html: `<div class="${cls}" style="--c:${r.cor}"></div>` });
    for (const i of vis) {
      const m = L.marker(r.pontos[i], { draggable: true, zIndexOffset: 2000, icon: ic("ed-vx") }).addTo(g)
        .bindTooltip("arraste · duplo clique apaga", { direction: "top", offset: [0, -6] });
      m.on("dragstart", guarda);
      m.on("drag", () => { const ll = m.getLatLng(); r.pontos[i] = [ll.lat, ll.lng]; atualiza(); });
      m.on("dragend", fim);
      const apaga = ev => { L.DomEvent.stop(ev); if (r.pontos.length <= 2) return; guarda(); r.pontos.splice(i, 1); fim(); };
      m.on("dblclick", apaga); m.on("contextmenu", apaga);
    }
    // meio de cada trecho que aparece na tela: "+" para criar ponto novo arrastando
    const ctr = oMap.getCenter(), cq = [ctr.lat, ctr.lng];
    for (let i = 0; i + 1 < r.pontos.length; i++) {
      const a = r.pontos[i], b = r.pontos[i + 1]; if (dist(a, b) < 25 || !B.intersects(L.latLngBounds([a, b]))) continue;
      let mid = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
      if (!B.contains(mid)) mid = noTracado([a, b], cq).p;   // trecho longo: "+" no ponto do trecho mais perto do centro da tela
      if (!B.contains(mid)) continue;
      const m = L.marker(mid, { draggable: true, zIndexOffset: 1900, icon: ic("ed-vx novo") }).addTo(g).bindTooltip("arraste para criar um ponto", { direction: "top", offset: [0, -6] });
      let k = -1;
      m.on("dragstart", () => { guarda(); r.pontos.splice(i + 1, 0, mid.slice()); k = i + 1; });
      m.on("drag", () => { const ll = m.getLatLng(); r.pontos[k] = [ll.lat, ll.lng]; atualiza(); });
      m.on("dragend", fim);
    }
  }
  function mudParadas(r) {
    const mov = [], novas = [], rem = [];
    for (const s of r.paradas) {
      if (s.nova || !s.o) { if (s.nova) novas.push(s); continue; }
      const m = dist(s.o, [s.lat, s.lon]); if (m > 10) mov.push({ s, m });
    }
    const ficou = new Set(r.paradas.filter(s => s.n != null).map(s => s.n));
    for (const s of r.orig.paradas) if (s.n != null && !ficou.has(s.n)) rem.push(s);
    return { mov, novas, rem };
  }
  function redefine(r) {
    guarda();
    r.pontos = r.orig.pontos.map(p => p.slice()); r.paradas = r.orig.paradas.map(s => ({ ...s })); r.mexeu = false;
    for (const p of P) if (p.rota === r.id || p.dest === r.id) p.dest = p.rota;
    salva(); render(false);
  }
  function popupPonto(p) {
    const div = document.createElement("div"), o = porId(p.rota), d = porId(p.dest);
    const SC = { rota: ["#3e9bff", "da rota"], fora: ["#ff9f1a", "fora de rota"], nao_cad: ["#b44be1", "não cadastrado"] };
    div.innerHTML = `<b>${p.pessoas} pessoa(s) diferentes</b> ${o.sentido === "VOLTA" ? "descem" : "embarcam"} aqui em ${embPerTxt()}<br>` +
      `${p.vezes} vez(es) em ${p.dias} dia(s) · ~${f1(p.dia)} por dia · horário ${esc(p.hora || "–")} (${esc(p.hmin || "")}–${esc(p.hmax || "")})<br>` +
      Object.keys(SC).filter(k => p.por[k]).map(k => `<span style="color:${SC[k][0]}">●</span> ${p.por[k]} ${SC[k][1]}`).join(" · ") +
      `<br><button type="button" class="btn" data-nomes="1" style="margin:4px 0;padding:3px 8px;font-size:12px">👥 Ver nomes</button><br>` +
      `Rota de hoje: <b style="color:${o.cor}">${esc(o.linha)}</b>${p.dest !== p.rota ? `<br>Simulação: vai para <b style="color:${d.cor}">${esc(d.linha)}</b>` : ""}<br><br><b>Mover para:</b><br>` +
      R.map(r => { const a = aPe(r, [p.lat, p.lon]), longe = a.d > LIM;
        return `<button type="button" class="btn" data-r="${esc(r.id)}" style="margin:2px 0;padding:3px 8px;font-size:12px;border-color:${r.cor}${r.id === p.dest ? ";font-weight:800" : ""}"${r.id === p.dest ? " disabled" : ""}>` +
          `<span style="color:${r.cor}">⬤</span> ${esc(r.linha)} · ${Math.round(a.d)} m a pé${longe ? " ⚠ passa de " + LIM + " m" : ""}</button>`; }).join("<br>") +
      `<br><a href="https://www.google.com/maps?q=${p.lat},${p.lon}" target="_blank" rel="noopener">Google Maps</a>`;
    div.querySelector("[data-nomes]").onclick = () => embNomes(p);
    div.querySelectorAll("button[data-r]").forEach(b => b.onclick = () => { guarda(); p.dest = b.dataset.r; salva(); oMap.closePopup(); render(false); });
    return div;
  }

  // ---- cliques no mapa
  function clique(ev) {
    const q = [ev.latlng.lat, ev.latlng.lng], r = porId(ativa); if (!r) return;
    if (modo === "parada") { guarda(); const t = noTracado(r.pontos, q);
      r.paradas.push({ lat: q[0], lon: q[1], endereco: "Parada nova (simulação)", nova: true, _s: t.k });
      r.paradas.sort((a, b) => noTracado(r.pontos, [a.lat, a.lon]).k - noTracado(r.pontos, [b.lat, b.lon]).k);
      salva(); render(false); return; }
    if (modo === "trecho") { tmp.push(q); render(false); return; }
  }
  function concluiTrecho() {
    const r = porId(ativa); if (!r || tmp.length < 2) { alert("Clique pelo menos no começo (em cima do traçado) e no fim do desvio (de volta no traçado)."); return; }
    const a = noTracado(r.pontos, tmp[0]), b = noTracado(r.pontos, tmp[tmp.length - 1]);
    let meio = tmp.slice(1, -1), ia = a, ib = b;
    if (b.k < a.k || (b.k === a.k && dist(r.pontos[a.k], b.p) < dist(r.pontos[a.k], a.p))) { ia = b; ib = a; meio = meio.reverse(); }
    guarda();
    r.pontos = [...r.pontos.slice(0, ia.k + 1), ia.p, ...meio, ib.p, ...r.pontos.slice(ib.k + 1)];
    tmp = []; modo = "linha"; porId(ativa).mexeu = true; salva(); render(false);
  }

  // ---- desfazer / salvar
  function foto() { return JSON.stringify({ r: R.map(r => ({ id: r.id, pontos: r.pontos, paradas: r.paradas })), m: P.map(p => [p.id, p.dest]) }); }
  function guarda() { hist.push(foto()); if (hist.length > 50) hist.shift(); }
  function volta(s) { const o = JSON.parse(s); for (const x of o.r) { const r = porId(x.id); r.pontos = x.pontos; r.paradas = x.paradas; } for (const [id, d] of o.m) { const p = P.find(q => q.id === id); if (p) p.dest = d; } }
  function salva() { try { localStorage.setItem(chave, JSON.stringify({ rotas: R.map(r => ({ id: r.id, pontos: r.pontos, paradas: r.paradas })), mov: P.filter(p => p.dest !== p.rota).map(p => [p.id, p.dest]) })); } catch (e) { /* cheio */ } }

  // ---- painel: ferramentas + cartões por rota + resumo
  function painel(C) {
    const bar = $("#oEdBar"); bar.hidden = false;
    const r = porId(ativa);
    const ins = modo === "linha" ? `<b>Mexer na linha da ${esc(r.linha)}:</b> arraste os pontos brancos da linha; o "+" no meio de cada trecho cria um ponto novo; duplo clique apaga um ponto. O cartão da rota muda na hora. Troque a rota ativa nos botões acima.${ED.avisoLinha ? ` <b style="color:#ff9f1a">${esc(ED.avisoLinha)}</b>` : ""}`
      : modo === "trecho" ? `<b>Mudar trecho da ${esc(r.linha)}:</b> 1) clique em cima do traçado onde o desvio começa · 2) clique nas ruas por onde deve passar · 3) clique de volta no traçado onde termina · 4) <b>Concluir trecho</b>. (${tmp.length} clique${tmp.length === 1 ? "" : "s"})`
      : modo === "parada" ? `<b>Nova parada na ${esc(r.linha)}:</b> clique no mapa onde fica o ponto. Para sair, clique em <b>Mover passageiros</b>.`
      : `<b>Mover passageiros:</b> clique num ponto (número = pessoas diferentes no período) e escolha a rota. Paradas da rota ativa: arraste para mudar, clique para remover.`;
    const sgl = !ED.verSug ? "" : `<div class="ed-sgl"><b>💡 Sugestão automática</b> <span class="muted">(linhas roxas no mapa, só para ver)</span>` +
      (ED.sugs.length ? ED.sugs.map((x, i) => `<div><span class="chip">${esc(TIPO_TXT[x.tipo] || x.tipo)}</span> ${x.resumo} <button type="button" class="btn" data-us="${i}">Usar esta</button></div>`).join("") +
        (ED.sugs.length > 1 ? `<div><button type="button" class="btn" data-us="todas">Usar todas</button></div>` : "")
        : `<div class="muted">Nenhuma sugestão para estas rotas neste sentido (nenhuma passa do ideal no caminho nem tem trecho sobrando).</div>`) + `</div>`;
    bar.innerHTML = `<div class="ed-bar">
      <button type="button" class="btn${ED.full ? " on" : ""}" data-a="tela" title="Esc também sai">${ED.full ? "🗗 Sair da tela cheia" : "⛶ Tela cheia"}</button>
      <button type="button" class="btn${ED.limpo ? " on" : ""}" data-a="limpo" title="Esconde pontos, paradas, GPS e passageiros">🧹 Só as linhas</button>
      <button type="button" class="btn${ED.verSug ? " on" : ""}" data-a="sug">💡 Sugestão${ED.sugs.length ? " (" + ED.sugs.length + ")" : ""}</button>
      <span class="ed-sep"></span>
      <span class="muted">Rota ativa:</span> ${R.map(x => `<button type="button" class="btn ed-r${x.id === ativa ? " on" : ""}" data-r="${esc(x.id)}" style="border-color:${x.cor}"><span style="color:${x.cor}">⬤</span> ${esc(x.linha)}</button>`).join("")}
      <span class="ed-sep"></span>
      <button type="button" class="btn${modo === "linha" ? " on" : ""}" data-m="linha">✋ Mexer na linha</button>
      <button type="button" class="btn${modo === "mover" ? " on" : ""}" data-m="mover">👥 Mover passageiros</button>
      <button type="button" class="btn${modo === "trecho" ? " on" : ""}" data-m="trecho">↔ Mudar trecho</button>
      ${modo === "trecho" ? `<button type="button" class="btn" data-a="conclui" style="background:#30a46c;color:#fff;border-color:#30a46c">✔ Concluir trecho</button><button type="button" class="btn" data-a="cancela">✖ Cancelar</button>` : ""}
      <button type="button" class="btn${modo === "parada" ? " on" : ""}" data-m="parada">➕ Parada</button>
      <button type="button" class="btn" data-a="desfaz"${hist.length ? "" : " disabled"}>↶ Desfazer</button>
      <button type="button" class="btn" data-a="red">↺ Redefinir rota ativa</button>
      <button type="button" class="btn" data-a="orig">⟲ Tudo ao original</button>
      <button type="button" class="btn" data-a="copia">📋 Copiar resumo</button></div>
      <label style="font-size:13px;display:block;margin-top:6px">Trânsito <select id="edTrans"><option value="auto"${(ED.trans || "auto") === "auto" ? " selected" : ""}>pelo horário da rota</option><option value="pico"${ED.trans === "pico" ? " selected" : ""}>horário de pico</option><option value="normal"${ED.trans === "normal" ? " selected" : ""}>fora do pico</option></select></label>
      <div class="ed-ins">${ins}${ED.aviso ? `<br><span style="color:#ff9f1a">${esc(ED.aviso)}</span>` : ""}</div>${sgl}`;
    bar.querySelector("#edTrans").onchange = e => { ED.trans = e.target.value; render(false); };
    bar.querySelectorAll("[data-us]").forEach(b => b.onclick = () => {
      guarda(); const l = b.dataset.us === "todas" ? ED.sugs : [ED.sugs[+b.dataset.us]];
      l.forEach(aplicaSugestao); if (l.length > 1) ED.aviso = `${l.length} sugestões aplicadas. ↶ Desfazer volta.`; salva(); render(false);
    });
    bar.querySelectorAll("[data-r]").forEach(b => b.onclick = () => { ativa = b.dataset.r; tmp = []; render(false); });
    bar.querySelectorAll("[data-m]").forEach(b => b.onclick = () => { modo = b.dataset.m; tmp = []; ED.aviso = ""; render(false); });
    bar.querySelectorAll("[data-a]").forEach(b => b.onclick = () => {
      const a = b.dataset.a;
      if (a === "tela") { ED.full = !ED.full; telaCheia(); return render(false); }
      if (a === "limpo") { ED.limpo = !ED.limpo; return render(false); }
      if (a === "sug") { ED.verSug = !ED.verSug; return render(false); }
      if (a === "conclui") return concluiTrecho();
      if (a === "cancela") { tmp = []; modo = "linha"; return render(false); }
      if (a === "red") return redefine(porId(ativa));
      if (a === "desfaz" && hist.length) { volta(hist.pop()); salva(); return render(false); }
      if (a === "orig" && confirm("Voltar tudo ao original (traçado, paradas e passageiros)?")) { guarda(); R.forEach(x => { x.pontos = x.orig.pontos.map(p => p.slice()); x.paradas = x.orig.paradas.map(s => ({ ...s })); x.mexeu = false; }); P.forEach(p => p.dest = p.rota); ED.aviso = ""; salva(); return render(false); }
      if (a === "copia") { const t = resumoTxt(contas()); (navigator.clipboard ? navigator.clipboard.writeText(t) : Promise.reject()).then(() => { b.textContent = "✔ Copiado"; }, () => prompt("Copie o resumo:", t)); }
    });
    const cap = +$("#fCap").value || 40;
    $("#oEd").innerHTML = `<div class="ed-cards">` + R.map(x => {
      const c = C[x.id], tri = c.tri;
      const linha = (rot, v) => `<div><span class="muted">${rot}</span> ${v}</div>`;
      return `<div class="ed-card${x.id === ativa ? " on" : ""}" data-r="${esc(x.id)}" style="border-top:4px solid ${x.cor}">
        <div class="tt">${esc(x.linha)} · ${x.sentido} <button type="button" class="btn" data-red="${esc(x.id)}" style="float:right;padding:1px 8px;font-size:12px">↺ Redefinir</button></div>
        ${linha("Traçado:", `${f1(c.kmO)} km → <b>${f1(c.kmN)} km</b> (${sinal(c.dKm, "km")}) · ${x.paradas.length} parada(s)`)}
        ${linha("Tempo estimado:", `<b style="color:${c.dMin < -0.4 ? "var(--good)" : c.dMin > 0.4 ? "var(--crit)" : "inherit"}">${Math.abs(c.dMin) < 0.5 ? "sem mudança" : (c.dMin < 0 ? Math.round(-c.dMin) + " min a menos" : Math.round(c.dMin) + " min a mais")}</b> <span class="chip" style="${c.T.pico ? "background:#fde2e1;color:#b42318" : ""}">${c.T.pico ? "🚦 pico" : "fora do pico"}${c.T.h ? " · " + esc(c.T.h) : ""}</span>
          <div class="muted" style="font-size:12px">${detTempo(c, x)}</div>`)}
        ${linha("Passageiros por viagem:", c.carga == null ? "sem viagem no período" : `${f1(x.carga)} → <b>${f1(c.carga)}</b>${c.sai ? ` · saem ~${f1(c.sai)}/dia` : ""}${c.entra ? ` · entram ~${f1(c.entra)}/dia` : ""}`)}
        ${linha(`Vagas até ${cap}:`, c.vagas == null ? "–" : `${c.vagasO} → <b style="color:${c.vagas < 0 ? "var(--crit)" : "var(--good)"}">${c.vagas}</b>${x.onibus > 1 ? ` <span class="muted">(${x.onibus} ônibus/dia)</span>` : ""}`)}
        ${(() => { const m = mudParadas(x); return m.mov.length || m.novas.length || m.rem.length ? linha("Paradas mudadas:", `<b>${[m.mov.length ? m.mov.length + " mudou(aram) de lugar" : "", m.novas.length ? m.novas.length + " nova(s)" : "", m.rem.length ? m.rem.length + " removida(s)" : ""].filter(Boolean).join(" · ")}</b>`) : ""; })()}
        ${x.foraArea ? linha("Fora do mapa:", `${x.foraArea} embarque(s) longe do bairro da rota (GPS na mina/estrada) não entram`) : ""}
        ${linha("A pé até a parada:", c.longe.length ? `<b style="color:var(--crit)">⚠ ~${f1(c.longeDia)} pessoa(s)/dia a mais de ${LIM} m</b>` : `<span style="color:var(--good)">todos até ${LIM} m</span>`)}
        <div class="ed-tri">${x.trilhas == null ? '<span class="muted">Carregando rota realizada (GPS)…</span>'
          : !x.trilhas.length ? `<span class="muted">Sem GPS do Monitor dessa rota no período${x.trilhaErro ? " (" + esc(x.trilhaErro) + ")" : ""}.</span>`
          : `<span class="muted">Rota realizada (pontilhada):</span> <select data-t="${esc(x.id)}">${x.trilhas.map((t, i) => `<option value="${i}"${i === x.tSel ? " selected" : ""}>${dBR(t.data_local)} · carro ${esc(t.frota)} · ${t.minutos} min${t.n < 60 ? " (GPS fraco)" : ""}</option>`).join("")}</select>` +
            (tri ? `<br>${f1(tri.km)} km de GPS${tri.desvio != null ? ` · <b style="color:${tri.desvio > 15 ? "var(--crit)" : "inherit"}">${tri.desvio}% do caminho fora do traçado</b>` : ""}` : "")}</div>
      </div>`;
    }).join("") + `</div><p class="note">Simulação: não muda nada na TFleet nem no banco, fica salva só neste navegador. Tempo = km ÷ velocidade (mediana do GPS do Monitor em movimento, ou ${VEL_PAD} km/h; ${TRANS.pico.vel} km/h no pico) + trânsito (+${Math.round((TRANS.normal.fator - 1) * 100)}% normal, +${Math.round((TRANS.pico.fator - 1) * 100)}% no pico 06–08 h e 17–18 h) + semáforos no caminho (~${Math.round(TRANS.normal.sem * 60)} s cada, ~${Math.round(TRANS.pico.sem * 60)} s no pico; mapa do OpenStreetMap${SEM ? ", " + SEM.length + " semáforos na cidade" : semErro ? ": " + esc(semErro) : ""}) + paradas (${Math.round(TRANS.normal.parada * 60)} s, ${Math.round(TRANS.pico.parada * 60)} s no pico). São estimativas: confira com uma viagem real. Passageiros por viagem = média do período ± pessoas/dia dos pontos movidos ÷ ônibus por dia. A pé = até a parada mais perto da rota (limite ${LIM} m).</p>
      <div class="ed-mail"><button type="button" class="btn" id="edMail" style="font-size:15px;padding:10px 18px">✉️ Enviar mudanças por e-mail</button>
      <span class="muted">Abre o seu e-mail com o resumo (antes → depois, paradas que mudaram) e um link do mapa com antes e depois.</span><div id="edMailOut"></div></div>`;
    $("#oEd").querySelectorAll(".ed-card").forEach(c => c.onclick = e => { if (e.target.closest("select")) return; ativa = c.dataset.r; render(false); });
    $("#edMail").onclick = enviaEmail;
    $("#oEd").querySelectorAll("[data-red]").forEach(b => b.onclick = e => { e.stopPropagation(); redefine(porId(b.dataset.red)); });
    $("#oEd").querySelectorAll("select[data-t]").forEach(s => s.onchange = () => { porId(s.dataset.t).tSel = +s.value; render(false); });
  }
  function detTempo(c, x) {
    const d = (a, b) => b - a, pz = (n, u) => (n > 0 ? "+" : n < 0 ? "−" : "±") + (u === "min" ? Math.round(Math.abs(n)) : f1(Math.abs(n))) + " " + u;
    const v = x.velGps ? `${f1(x.vel)} km/h do GPS do Monitor` : `${c.T.vel} km/h padrão`;
    return `Total ~${Math.round(c.mO.tot)} → ~${Math.round(c.mN.tot)} min · percurso ${pz(d(c.mO.perc, c.mN.perc), "min")} (${v}, +${Math.round((c.T.fator - 1) * 100)}% trânsito${c.T.pico ? " de pico" : ""})` +
      ` · semáforos ${SEM ? `${c.mO.nSem} → ${c.mN.nSem} (${pz(d(c.mO.sem, c.mN.sem), "min")}, ~${Math.round(c.T.sem * 60)} s cada)` : "–"}` +
      ` · paradas ${pz(d(c.mO.par, c.mN.par), "min")} (${Math.round(c.T.parada * 60)} s cada)`;
  }
  function resumoTxt(C) {
    const cap = +$("#fCap").value || 40, [d0, d1] = embPeriodo();
    const L = [`Simulação de rotas (${R[0].sentido}) · embarques de ${dBR(d0)} a ${dBR(d1)}`];
    for (const r of R) {
      const c = C[r.id];
      L.push(`\n${r.linha}:`);
      if (Math.abs(c.dKm) > 0.05) L.push(`- traçado ${f1(c.kmO)} km → ${f1(c.kmN)} km (${sinal(c.dKm, "km")}), ~${Math.round(Math.abs(c.dMin))} min ${c.dMin < 0 ? "a menos" : "a mais"}${c.T.pico ? " no horário de pico" : ""}${c.T.h ? " (saída ~" + c.T.h + ")" : ""}`);
      if (Math.abs(c.dMin) >= 0.5 || c.mO.nSem !== c.mN.nSem) L.push(`- tempo total ~${Math.round(c.mO.tot)} → ~${Math.round(c.mN.tot)} min${SEM ? ` · semáforos ${c.mO.nSem} → ${c.mN.nSem}` : ""}`);
      const mp = mudParadas(r), gm = q => `https://www.google.com/maps?q=${(+q[0]).toFixed(5)},${(+q[1]).toFixed(5)}`;
      if (mp.mov.length || mp.novas.length || mp.rem.length) L.push(`- paradas: ${r.orig.paradas.length} → ${r.paradas.length}`);
      for (const { s, m } of mp.mov) L.push(`  • MUDA DE LUGAR (${Math.round(m)} m): ${s.endereco || "parada"}${s.horario ? " (" + s.horario + ")" : ""}\n    antes: ${gm(s.o)}\n    depois: ${gm([s.lat, s.lon])}`);
      for (const s of mp.novas) L.push(`  • NOVA: ${gm([s.lat, s.lon])}`);
      for (const s of mp.rem) L.push(`  • REMOVIDA: ${s.endereco || "parada"}${s.horario ? " (" + s.horario + ")" : ""} ${gm([s.lat, s.lon])}`);
      if (c.sai) L.push(`- saem ~${f1(c.sai)} pessoa(s)/dia para: ${[...new Set(P.filter(p => p.rota === r.id && p.dest !== r.id).map(p => porId(p.dest).linha))].join(", ")}`);
      if (c.entra) L.push(`- entram ~${f1(c.entra)} pessoa(s)/dia`);
      if (c.carga != null) L.push(`- média por viagem ${f1(r.carga)} → ${f1(c.carga)} · vagas até ${cap}: ${c.vagasO} → ${c.vagas}`);
      if (c.longe.length) L.push(`- atenção: ~${f1(c.longeDia)} pessoa(s)/dia ficariam a mais de ${LIM} m a pé da parada`);
      if (c.tri && c.tri.desvio != null) L.push(`- rota realizada ${dBR(c.tri.dia)} (carro ${c.tri.frota}): ${c.tri.desvio}% do caminho fora do traçado programado`);
    }
    return L.join("\n");
  }
  // ---- e-mail: guarda a proposta (antes x depois) e abre o e-mail com o resumo + link do mapa
  async function enviaEmail() {
    const C = contas(), texto = resumoTxt(C), out = $("#edMailOut");
    const mud = R.some(r => JSON.stringify(r.pontos) !== JSON.stringify(r.orig.pontos) || (() => { const m = mudParadas(r); return m.mov.length + m.novas.length + m.rem.length; })()) || P.some(p => p.dest !== p.rota);
    if (!mud && !confirm("Ainda não tem nenhuma mudança na simulação. Enviar assim mesmo?")) return;
    out.innerHTML = '<p class="muted">Salvando a proposta…</p>';
    const r5 = q => [Math.round(q[0] * 1e5) / 1e5, Math.round(q[1] * 1e5) / 1e5];
    const par = s => ({ lat: Math.round(s.lat * 1e5) / 1e5, lon: Math.round(s.lon * 1e5) / 1e5, endereco: s.endereco || "", horario: s.horario || "", nova: !!s.nova, o: s.o ? r5(s.o) : null });
    const dados = { versao: 1, periodo: embPeriodo(), sentido: R[0].sentido, cap: +$("#fCap").value || 40, texto,
      rotas: R.map(r => { const c = C[r.id]; return { linha: r.linha, sentido: r.sentido, cor: r.cor,
        antes: { pontos: r.orig.pontos.map(r5), paradas: r.orig.paradas.map(par) }, depois: { pontos: r.pontos.map(r5), paradas: r.paradas.map(par) },
        km: [c.kmO, c.kmN], dMin: c.dMin, tempo: { pico: c.T.pico, hora: c.T.h, tot: [Math.round(c.mO.tot), Math.round(c.mN.tot)], sem: SEM ? [c.mO.nSem, c.mN.nSem] : null }, carga: [r.carga, c.carga], vagas: [c.vagasO, c.vagas], longeDia: c.longeDia }; }),
      movidos: P.filter(p => p.dest !== p.rota).map(p => { const d = porId(p.dest), a = aPe(d, [p.lat, p.lon]);
        return { lat: p.lat, lon: p.lon, pessoas: p.pessoas, dia: Math.round(p.dia * 10) / 10, de: porId(p.rota).linha, para: d.linha, cor: d.cor, ape: Math.round(a.d), parada: a.s ? r5([a.s.lat, a.s.lon]) : null }; }) };
    const titulo = "Proposta de mudança de rota: " + R.map(r => r.linha).join(", ");
    let id;
    try { id = await api("rpc/otim_proposta_salvar", { p_titulo: titulo, p_dados: dados }); }
    catch (e) { out.innerHTML = `<p style="color:var(--crit)">Não salvou: ${esc(/otim_proposta/.test(e.message) ? "falta rodar o lotacao-v17-otim-propostas.sql" : e.message)}</p>`; return; }
    const link = new URL("proposta-rota.html?id=" + id, location.href).href;
    const corpo = `Olá,\n\nSegue proposta de mudança de rota (simulação feita no painel de Ocupação dos ônibus).\n\nVer ANTES e DEPOIS no mapa:\n${link}\n\n${texto}\n\nObs.: estimativa para conferir com a operação antes de mudar.`;
    const mailto = "mailto:?subject=" + encodeURIComponent(titulo) + "&body=" + encodeURIComponent(corpo);
    out.innerHTML = `<p>Proposta salva. <a href="${esc(link)}" target="_blank" rel="noopener">Abrir antes e depois no mapa</a> · <a href="${esc(mailto)}">abrir o e-mail de novo</a> · <button type="button" class="btn" id="edCopia" style="padding:2px 10px;font-size:12px">📋 Copiar texto do e-mail</button></p>`;
    $("#edCopia").onclick = () => (navigator.clipboard ? navigator.clipboard.writeText(corpo) : Promise.reject()).then(() => { $("#edCopia").textContent = "✔ Copiado"; }, () => prompt("Copie o texto:", corpo));
    location.href = mailto;
  }
  ED.render = () => { if (ED.per && ED.per !== embPeriodo().join("|")) return ED.abrir(R.map(r => r.rt)); render(false); };
})();
