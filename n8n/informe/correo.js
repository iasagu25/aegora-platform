// El correo con el PDF adjunto. Sale de la cuenta de la credencial `Gmail` a INFORME_EMAIL.
const cfg = $('Config (editar por tenant)').first().json;
const inf = $('Code · Informe').first().json;
const txt = (v) => (v === undefined || v === null ? '' : String(v).trim());
const cab = (v) => txt(v).replace(/[\r\n]+/g, ' ');
const correoValido = (v) => /^[^\s@<>,;"]+@[^\s@<>,;"]+\.[^\s@<>,;"]{2,}$/.test(v);
const destinos = txt(cfg.informe_email).split(',').map((s) => s.trim()).filter(correoValido);
if (!destinos.length) throw new Error('INFORME_EMAIL no tiene ningún correo válido: ' + cfg.informe_email);
const pdf = txt($json.pdf_b64);
if (!pdf) throw new Error('El PDF llegó vacío');

const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');
const palabra = (s) => `=?UTF-8?B?${b64(s)}?=`;
const lineas76 = (s) => (s.match(/.{1,76}/g) || ['']).join('\r\n');
const frontera = 'aegora-' + Date.now().toString(36) + Math.random().toString(36).slice(2);
const cuerpo = [
  'Hola,',
  '',
  `Adjunto va el informe de lo que ha hecho Lucía en ${inf.nombre_mes} de ${inf.anio} para ${txt(cfg.tenant_nombre)}.`,
  '',
  'Un saludo,',
  'Aegora',
].join('\r\n');
const mime = [
  `To: ${destinos.join(', ')}`,
  `Subject: ${palabra(cab(inf.asunto))}`,
  'MIME-Version: 1.0',
  `Content-Type: multipart/mixed; boundary="${frontera}"`,
  '',
  `--${frontera}`,
  'Content-Type: text/plain; charset=UTF-8',
  'Content-Transfer-Encoding: base64',
  '',
  lineas76(b64(cuerpo)),
  `--${frontera}`,
  `Content-Type: application/pdf; name="${inf.fichero}"`,
  `Content-Disposition: attachment; filename="${inf.fichero}"`,
  'Content-Transfer-Encoding: base64',
  '',
  lineas76(pdf.replace(/\s+/g, '')),
  `--${frontera}--`,
  '',
].join('\r\n');
return [{ json: { mime, para: destinos, asunto: inf.asunto, resumen: inf.resumen } }];
