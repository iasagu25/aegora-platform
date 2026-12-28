// Calcula las cifras del mes y compone el HTML del informe. Solo cifras: ningún dato de los
// clientes del negocio entra en el documento.
const per = $('Code · Periodo').first().json;
const marca = $('Code · Marca').first().json;
const txt = (v) => (v === undefined || v === null ? '' : String(v).trim());
const filas = (nodo) => {
  const r = $(nodo).first().json ?? {};
  // Si una consulta falla, el informe falla: uno montado sobre un 403 diría "cero".
  if (!(r.statusCode >= 200 && r.statusCode < 300)) {
    throw new Error(`${nodo} falló (${r.statusCode}): ${JSON.stringify(r.body || {}).slice(0, 200)}`);
  }
  return (r.body && r.body.data) || [];
};

const TZ = 'Europe/Madrid';
const fmt = new Intl.DateTimeFormat('en-GB', { timeZone: TZ, weekday: 'short', hour: 'numeric', minute: 'numeric', hourCycle: 'h23' });
const local = (iso) => {
  const p = Object.fromEntries(fmt.formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return { finde: p.weekday === 'Sat' || p.weekday === 'Sun', hora: Number(p.hour), min: Number(p.hour) * 60 + Number(p.minute) };
};

// "09:00-14:00,16:00-19:00", de lunes a viernes. Los festivos no se descuentan.
const aMin = (s) => { const [h, m] = s.split(':').map(Number); return h * 60 + (m || 0); };
const tramos = txt(per.horario_oficina).split(',').map((t) => t.trim()).filter(Boolean).map((t) => {
  const m = /^(\d{1,2}(?::\d{2})?)\s*-\s*(\d{1,2}(?::\d{2})?)$/.exec(t);
  if (!m || aMin(m[1]) >= aMin(m[2])) throw new Error(`HORARIO_OFICINA no se entiende: "${t}" (ejemplo: 09:00-14:00,16:00-19:00)`);
  return [aMin(m[1]), aMin(m[2])];
});
const enHorario = (iso) => { const l = local(iso); return !l.finde && tramos.some(([a, b]) => l.min >= a && l.min < b); };

// Los hilos de los empleados (sus avisos y órdenes) no son conversaciones con clientes.
const tel = (v) => { const d = txt(v).replace(/\D/g, '').replace(/^00/, ''); return /^[6-9]\d{8}$/.test(d) ? '34' + d : d; };
const empleados = new Set(filas('HTTP · Empleados').flatMap((e) => [tel(e.phone), tel(e.phone_normalized)]).filter(Boolean));
const esEmpleado = (clave) => { const [canal, id] = txt(clave).split(':'); return canal !== 'webchat' && empleados.has(tel(id)); };

const hilos = new Map();
for (const m of filas('HTTP · Mensajes')) {
  const clave = txt(m.session_id && m.session_id.session_key);
  if (!clave || m.canal === 'voz' || esEmpleado(clave)) continue;
  if (!hilos.has(clave)) hilos.set(clave, []);
  hilos.get(clave).push(m);
}
// Una conversación escrita: mensajes de un hilo sin más de 12 horas de hueco (el mismo
// criterio que el trato). Cuenta si el cliente escribió y Lucía contestó.
const HUECO = 12 * 3600 * 1000;
const escritas = [];
for (const ms of hilos.values()) {
  ms.sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at));
  let tanda = [];
  const cerrar = () => {
    const primero = tanda.find((m) => m.direccion === 'entrante' && m.autor === 'cliente');
    if (primero && tanda.some((m) => m.direccion === 'saliente' && m.autor === 'lucia')) {
      escritas.push({ cuando: primero.created_at, canal: primero.canal, persona: tanda.some((m) => m.autor === 'humano') });
    }
    tanda = [];
  };
  for (const m of ms) {
    if (tanda.length && Date.parse(m.created_at) - Date.parse(tanda[tanda.length - 1].created_at) > HUECO) cerrar();
    tanda.push(m);
  }
  if (tanda.length) cerrar();
}

const llamadas = filas('HTTP · Llamadas');
const citas = filas('HTTP · Citas');
const notas = filas('HTTP · Notas');
const desde = Date.parse(per.desde);
const delMes = (iso) => Date.parse(iso) >= desde;
const cifras = (filtro) => {
  const e = escritas.filter((x) => filtro(x.cuando));
  const l = llamadas.filter((x) => filtro(x.start_at));
  const todas = [...e.map((x) => x.cuando), ...l.map((x) => x.start_at)];
  return {
    escritas: e.length,
    sin_persona: e.filter((x) => !x.persona).length,
    whatsapp: e.filter((x) => x.canal === 'whatsapp').length,
    webchat: e.filter((x) => x.canal === 'webchat').length,
    llamadas: l.length,
    minutos: l.reduce((s, x) => s + Number(x.duracion_minutos || 0), 0),
    total: todas.length,
    fuera: todas.filter((c) => !enHorario(c)).length,
    citas: citas.filter((x) => filtro(x.created_at)).length,
    cuando: todas,
  };
};
const c = cifras(delMes);
const ant = cifras((iso) => !delMes(iso));
// Solo se compara si el mes anterior está entero: si el negocio empezó a mitad, engaña.
const comparable = !per.parcial_hasta && filas('HTTP · Antes del mes anterior').length > 0;

const notasMes = notas.filter((x) => delMes(x.created_at));
const urgentes = notasMes.filter((x) => x.priority === 'urgent').length;
const documentos = filas('HTTP · Documentos').filter((d) => d.estado !== 'fallido' && d.estado !== 'subiendo').length;
const recordatorios = Number(((filas('HTTP · Recordatorios')[0] || {}).count) || 0);

if (!c.total && !c.citas && !notasMes.length) {
  return [{ json: { omitido: true, motivo: 'sin_actividad', anio: per.anio, mes: per.mes } }];
}

const MIN_CONVERSACION = 4;
const MIN_CITA = 3;
const ahorro = c.sin_persona * MIN_CONVERSACION + c.citas * MIN_CITA + c.minutos;
const horas = Math.round(ahorro / 60);
const jornadas = Math.round((ahorro / 480) * 2) / 2;
const num = (v) => String(v).replace(/\B(?=(\d{3})+(?!\d))/g, '.');
const dec = (v) => String(v).replace('.', ',');

const MESES = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];
const nombreMes = MESES[per.mes - 1];
const nombreAnterior = MESES[(per.mes + 10) % 12];
const dias = per.parcial_hasta || new Date(Date.UTC(per.anio, per.mes, 0)).getUTCDate();
const esc = (v) => txt(v).replace(/[&<>"]/g, (x) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[x]));
const negocio = esc(per.tenant_nombre);

const NAVY = '#15364a', ACC = '#1c8f9e', GRIS = '#c5ced3';
const porHora = (dentro) => {
  const h = new Array(24).fill(0);
  for (const i of c.cuando) if (enHorario(i) === dentro) h[local(i).hora] += 1;
  return h;
};
const grafica = () => {
  const d = porHora(true), f = porHora(false);
  const conDatos = [...Array(24).keys()].filter((h) => d[h] + f[h] > 0);
  const h0 = Math.min(7, ...conDatos), h1 = Math.max(22, ...conDatos);
  const horasEje = [...Array(h1 - h0 + 1).keys()].map((i) => h0 + i);
  const W = 680, H = 170, L = 30, B = 22, T = 14;
  const paso = (W - L) / horasEje.length, ancho = Math.min(22, paso - 4);
  const pico = Math.max(...horasEje.map((h) => d[h] + f[h]), 1);
  const escalon = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000].find((s) => s * 3 >= pico) || Math.ceil(pico / 3);
  const max = escalon * 3;
  const y = (v) => (H - B) - (v * (H - B - T)) / max;
  const barra = (x, y0, y1, color, redonda) => {
    if (y0 - y1 <= 0) return '';
    const r = redonda ? Math.min(4, y0 - y1) : 0;
    return `<path d="M${x},${y0} V${y1 + r} Q${x},${y1} ${x + r},${y1} H${x + ancho - r} Q${x + ancho},${y1} ${x + ancho},${y1 + r} V${y0} Z" fill="${color}"/>`;
  };
  let s = `<svg viewBox="0 0 ${W} ${H}" width="100%">`;
  for (let i = 0; i <= 3; i++) {
    const v = i * escalon;
    s += `<line x1="${L}" x2="${W}" y1="${y(v)}" y2="${y(v)}" stroke="#e5eaed"/><text x="${L - 6}" y="${y(v) + 3}" text-anchor="end" class="ax">${v}</text>`;
  }
  horasEje.forEach((h, i) => {
    const x = L + i * paso + (paso - ancho) / 2;
    if (d[h]) s += barra(x, y(0), y(d[h]), GRIS, !f[h]);
    if (f[h]) s += barra(x, y(d[h]) - (d[h] ? 2 : 0), y(d[h] + f[h]), ACC, true);
    s += `<text x="${x + ancho / 2}" y="${H - 6}" text-anchor="middle" class="ax">${h}h</text>`;
  });
  return s + '</svg>';
};
const canales = () => {
  const l = [['WhatsApp', c.whatsapp], ['Teléfono', c.llamadas], ['Chat de tu web', c.webchat]].filter(([, v]) => v > 0);
  const max = Math.max(...l.map(([, v]) => v), 1);
  return l.map(([n, v]) => `<div class="fila"><span class="et">${n}</span><span class="pista"><i style="width:${((v / max) * 82).toFixed(1)}%"></i><b>${num(v)}</b></span></div>`).join('');
};
const ficha = (v, et, sub) => `<div class="ficha"><div class="v">${v}</div><div class="et">${et}</div><div class="sub">${sub}</div></div>`;
const pl = (n, uno, varios) => (n === 1 ? uno : varios);

let subTotal = 'Por escrito y por teléfono';
if (comparable && ant.total > 0) {
  const p = Math.round(((c.total - ant.total) / ant.total) * 100);
  subTotal = p === 0 ? `Igual que en ${nombreAnterior}` : `${p > 0 ? '▲' : '▼'} ${Math.abs(p)} % ${p > 0 ? 'más' : 'menos'} que en ${nombreAnterior}`;
}
let subCitas = 'Apuntadas solas en tu agenda';
if (comparable && ant.citas > 0) {
  const p = c.citas - ant.citas;
  subCitas = p === 0 ? `Las mismas que en ${nombreAnterior}` : `${p > 0 ? '▲' : '▼'} ${Math.abs(p)} ${p > 0 ? 'más' : 'menos'} que en ${nombreAnterior}`;
}
const fichas = [
  ficha(num(c.total), pl(c.total, 'conversación atendida', 'conversaciones atendidas'), subTotal),
  ficha(num(c.fuera), 'con la oficina cerrada', c.total ? `El ${Math.round((c.fuera / c.total) * 100)} % del total` : 'Fuera de tu horario'),
  ficha(num(c.citas), pl(c.citas, 'cita reservada por Lucía', 'citas reservadas por Lucía'), subCitas),
  ficha(ahorro < 90 ? `${ahorro} min` : `${num(horas)} h`, 'de trabajo ahorradas',
    jornadas >= 1 ? `Estimación: unas ${dec(jornadas)} ${jornadas === 1 ? 'jornada' : 'jornadas'}*` : 'Estimación*'),
].join('');

const hechos = [
  c.sin_persona && [c.sin_persona, `${pl(c.sin_persona, 'conversación escrita', 'conversaciones escritas')} en las que nadie de tu equipo tuvo que contestar (${Math.round((c.sin_persona / c.escritas) * 100)} %)`],
  c.llamadas && [c.llamadas, `${pl(c.llamadas, 'llamada atendida', 'llamadas atendidas')}: ${num(c.minutos)} minutos al teléfono`],
  notasMes.length && [notasMes.length, `${pl(notasMes.length, 'nota preparada', 'notas preparadas')} para tu equipo, con quién y qué${urgentes ? `; ${urgentes} ${pl(urgentes, 'urgente', 'urgentes')}` : ''}`],
  documentos && [documentos, `${pl(documentos, 'archivo recibido y guardado', 'archivos recibidos y guardados')} en tu panel`],
  recordatorios && [recordatorios, `${pl(recordatorios, 'recordatorio de cita enviado', 'recordatorios de cita enviados')} la víspera`],
].filter(Boolean).map(([n, t]) => `<li><b>${num(n)}</b><span>${t}</span></li>`).join('');

const destacado = c.fuera
  ? `<div class="destacado"><b>${num(c.fuera)} ${pl(c.fuera, 'conversación empezó', 'conversaciones empezaron')} fuera de tu horario.</b> Sin Lucía ${pl(c.fuera, 'habría sido una llamada perdida o un mensaje', 'habrían sido llamadas perdidas o mensajes')} esperando a que alguien abriera la oficina.</div>`
  : '';
const horarioTexto = tramos.map(([a, b]) => {
  const h = (m) => `${Math.floor(m / 60)}:${String(m % 60).padStart(2, '0')}`;
  return `de ${h(a)} a ${h(b)}`;
}).join(' y ');
const periodo = per.parcial_hasta
  ? `Del 1 al ${dias} de ${nombreMes} (mes en curso)`
  : `Del 1 al ${dias} de ${nombreMes}`;

const logo = Buffer.from(marca.logo, 'base64').toString('utf8').replace('<svg ', '<svg width="42" height="42" ');
const html = `<!doctype html><html lang="es"><head><meta charset="utf-8"><title>Informe de Lucía</title><style>
@font-face{font-family:C;src:url(data:font/woff2;base64,${marca.comfortaa}) format('woff2');font-weight:300 700}
@font-face{font-family:R;src:url(data:font/woff2;base64,${marca.raleway}) format('woff2');font-weight:100 900}
@page{size:A4;margin:0}
*{margin:0;padding:0;box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}
body{font-family:R,sans-serif;color:${NAVY};width:210mm;height:297mm;overflow:hidden;position:relative;font-variant-numeric:lining-nums}
header{background:${NAVY};color:#fff;padding:9mm 14mm 8mm}
.marca{display:flex;align-items:center;gap:10px}
.marca span{font-family:C;font-size:19px;font-weight:700}
h1{font-family:C;font-size:23px;margin-top:7mm;line-height:1.25}
header p{font-size:12.5px;color:#d4e6e9;margin-top:4px}
main{padding:7mm 14mm 0}
.fichas{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}
.ficha{border:1px solid #dbe3e7;border-radius:10px;padding:11px 12px}
.ficha .v{font-family:C;font-size:30px;font-weight:700}
.ficha .et{font-size:11.5px;font-weight:700;margin-top:2px;line-height:1.3}
.ficha .sub{font-size:10.5px;color:#3f5868;margin-top:4px;line-height:1.35}
.destacado{background:#e8f2f4;border-left:4px solid ${ACC};border-radius:6px;padding:10px 14px;margin-top:6mm;font-size:13.5px;line-height:1.45}
h2{font-family:C;font-size:14px;margin:7mm 0 2mm}
.ley{display:flex;gap:16px;font-size:10.5px;color:#3f5868;margin-bottom:2mm}
.ley i{display:inline-block;width:9px;height:9px;border-radius:2px;margin-right:5px}
.ax{font:9px R;fill:#5d7482}
.dos{display:grid;grid-template-columns:1fr 1.15fr;gap:10mm}
.fila{display:flex;align-items:center;gap:8px;font-size:11.5px;margin-top:9px}
.fila .et{width:92px}
.pista{flex:1;display:flex;align-items:center;gap:6px}
.pista i{display:block;height:13px;background:${ACC};border-radius:0 4px 4px 0}
ul{list-style:none}
li{display:flex;gap:10px;align-items:baseline;padding:6px 0;border-bottom:1px solid #e5eaed;font-size:11.5px;line-height:1.35}
li b{font-family:C;font-size:17px;width:44px;text-align:right;flex:none}
footer{position:absolute;bottom:8mm;left:14mm;right:14mm;font-size:9px;color:#5d7482;line-height:1.5;border-top:1px solid #dbe3e7;padding-top:3mm}
</style></head><body>
<header><div class="marca">${logo}<span>Aegora</span></div>
<h1>Lo que Lucía ha hecho por ${negocio}<br>en ${nombreMes} de ${per.anio}</h1>
<p>${periodo}</p></header>
<main>
<div class="fichas">${fichas}</div>
${destacado}
${c.total ? `<h2>Cuándo te han contactado</h2>
<div class="ley"><span><i style="background:${ACC}"></i>Fuera de horario (incluye fines de semana): ${num(c.fuera)}</span><span><i style="background:${GRIS}"></i>En horario de oficina: ${num(c.total - c.fuera)}</span></div>
${grafica()}` : ''}
<div class="dos"><section>${c.total ? `<h2>Por dónde</h2>${canales()}` : ''}</section>
<section>${hechos ? `<h2>Trabajo que tu equipo no ha tenido que hacer</h2><ul>${hechos}</ul>` : ''}</section></div>
</main>
<footer>* Tiempo ahorrado, estimado: ${MIN_CONVERSACION} minutos por cada conversación escrita sin intervención de tu equipo (${num(c.sin_persona)}), ${MIN_CITA} por cada cita reservada (${num(c.citas)}) y los minutos de las llamadas que atendió Lucía (${num(c.minutos)}). Horario de oficina considerado: lunes a viernes ${horarioTexto}. El informe solo contiene cifras: ningún dato de tus clientes.</footer>
</body></html>`;

return [{ json: {
  omitido: false,
  html,
  anio: per.anio, mes: per.mes, nombre_mes: nombreMes,
  fichero: `informe-lucia-${per.anio}-${String(per.mes).padStart(2, '0')}.pdf`,
  asunto: `Informe de Lucía: ${nombreMes} de ${per.anio} · ${txt(per.tenant_nombre)}${per.parcial_hasta ? ' (mes en curso)' : ''}`,
  resumen: { conversaciones: c.total, fuera: c.fuera, citas: c.citas, minutos_ahorrados: ahorro },
} }];
