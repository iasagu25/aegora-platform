// El mes del informe, en hora de Madrid. Programado (día 1): el mes anterior, entero.
// Ejecutado a mano desde el editor: el mes en curso hasta ahora, para probar.
const cfg = $('Config (editar por tenant)').first().json;
const TZ = 'Europe/Madrid';
const partes = (d) => Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
  timeZone: TZ, year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', hourCycle: 'h23',
}).formatToParts(d).map((p) => [p.type, Number(p.value)]));
// Medianoche de Madrid del día 1 de un mes (m de 1 a 12; admite 0 o 13), en UTC.
const inicio = (y, m) => {
  const supuesto = Date.UTC(y, m - 1, 1);
  const p = partes(new Date(supuesto));
  return new Date(supuesto - (Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute) - supuesto));
};
const ahora = new Date();
const hoy = partes(ahora);
const aMano = $execution.mode === 'test';
const base = new Date(Date.UTC(hoy.year, hoy.month - 1 - (aMano ? 0 : 1), 1));
const anio = base.getUTCFullYear();
const mes = base.getUTCMonth() + 1;
return [{ json: {
  ...cfg,
  anio, mes,
  parcial_hasta: aMano ? hoy.day : null,
  desde: inicio(anio, mes).toISOString(),
  hasta: aMano ? ahora.toISOString() : inicio(anio, mes + 1).toISOString(),
  desde_anterior: inicio(anio, mes - 1).toISOString(),
} }];
