// Aegora · «Nueva cita» desde el panel: la parte del servidor.
//
// El botón (interface `aegora-nueva-cita`, en la ficha del contacto y en la nota) habla con
// estas tres rutas, y ellas con el Booking API -- el mismo motor que usa Lucía, así que
// horario, antelación mínima, huecos ocupados y bloqueos de Google se respetan igual
// (decidido el 21/dic/2026; la «cita libre», sin servicio y a cualquier hora, quedó para
// más adelante).
//
//   GET  /aegora-cita/opciones?contacto=<id>              servicios, quién los da, el contacto
//   GET  /aegora-cita/huecos?servicio=&fecha=&recurso=    horas libres de ese día
//   POST /aegora-cita/reservar                            reserva (y deja marcado el aviso)
//
// POR QUÉ AQUÍ Y NO EN EL NAVEGADOR: el token del Booking API no puede salir al navegador.
// Vive en el entorno del contenedor de Directus (AEGORA_BOOKING_URL/AEGORA_BOOKING_TOKEN,
// de templates/tenant-stack/directus/.env.tpl).
//
// QUIÉN PUEDE: cualquier usuario con sesión en el panel que pueda LEER al contacto (se lee
// con sus permisos). El gestor no tiene `create` sobre `appointments` y no lo necesita: la
// cita la crea el Booking API, igual que cuando reserva Lucía. Va con `source: manual`, así
// que no genera la nota «Confirmar cita» (quien la crea ya lo sabe).
//
// EL AVISO AL CLIENTE no se manda desde aquí: se marca `appointments.aviso_confirmacion` y
// lo manda `AVISO · Cita confirmada` (n8n, cada minuto) con `aegora_cita_confirmada`, el
// mismo camino que al confirmar una cita provisional. Una provisional no se marca: el aviso
// sale cuando alguien la confirme.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const FECHA = /^\d{4}-\d{2}-\d{2}$/;
const INSTANTE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$/;

// Mismo criterio que el resto de la plataforma: 9 dígitos que empiezan por 6/7/8/9 son un
// número español sin el 34, y un fijo español no tiene WhatsApp salvo que la ficha lo diga.
const aE164 = (d) => (/^[6789]\d{8}$/.test(d) ? `34${d}` : d);
const esFijoEs = (d) => /^34[89]\d{8}$/.test(d);
const tieneMovil = (contacto) => ((contacto && contacto.phones) || []).some((p) => {
  const d = aE164(String(p.phone_normalized || p.phone_number || '').replace(/[^\d]/g, ''));
  return d && (p.can_whatsapp === true || !esFijoEs(d));
});

// Lo que dice el Booking API, en palabras del panel.
const MOTIVOS = {
  slot_conflict: 'Esa hora ya no está libre. Vuelve a mirar las horas.',
  slot_taken: 'Alguien acaba de coger esa hora. Vuelve a mirar las horas.',
  no_free_resource: 'No queda nadie libre a esa hora. Vuelve a mirar las horas.',
  service_not_found: 'Ese servicio ya no existe o no está activo.',
  no_resources_for_service: 'Ese servicio no tiene a nadie que lo dé.',
  contact_not_found: 'El contacto ya no existe.',
  invalid_date: 'La fecha no es válida.',
};

export default {
  id: 'aegora-cita',
  handler: (router, { services, database, getSchema, logger }) => {
    const { ItemsService } = services;

    const booking = () => ({
      url: String(process.env.AEGORA_BOOKING_URL || '').replace(/\/+$/, ''),
      token: String(process.env.AEGORA_BOOKING_TOKEN || ''),
    });

    const responder = (res, status, cuerpo) => res.status(status).json(cuerpo);
    const fallo = (res, status, motivo, mensaje) =>
      responder(res, status, { ok: false, motivo, mensaje: mensaje || MOTIVOS[motivo] || motivo });

    // Sin sesión no se entra. El permiso de verdad lo da leer al contacto con SUS permisos.
    const conSesion = (fn) => async (req, res) => {
      if (!req.accountability || !req.accountability.user) {
        return fallo(res, 401, 'sin_sesion', 'Tienes que entrar en el panel.');
      }
      try {
        await fn(req, res);
      } catch (e) {
        logger.error(`[aegora-cita] ${e && e.stack ? e.stack : e}`);
        if (e && (e.status === 403 || e.code === 'FORBIDDEN')) {
          return fallo(res, 403, 'sin_permiso', 'No tienes permiso para ver este contacto.');
        }
        return fallo(res, 500, 'error_interno', 'Algo ha fallado. Prueba otra vez en un momento.');
      }
    };

    async function leerContacto(req, id) {
      const contactos = new ItemsService('contacts', {
        schema: await getSchema(),
        accountability: req.accountability,
      });
      const filas = await contactos.readByQuery({
        filter: { id: { _eq: id } },
        fields: ['id', 'first_name', 'last_name', 'company', 'es_cliente',
          'phones.phone_normalized', 'phones.phone_number', 'phones.can_whatsapp'],
        limit: 1,
      });
      return filas[0] || null;
    }

    async function llamarBooking(metodo, ruta, cuerpo) {
      const { url, token } = booking();
      if (!url || !token) {
        const e = new Error('sin_booking');
        e.sinBooking = true;
        throw e;
      }
      const r = await fetch(`${url}${ruta}`, {
        method: metodo,
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: cuerpo ? JSON.stringify(cuerpo) : undefined,
        signal: AbortSignal.timeout(15000),
      });
      let datos = null;
      try { datos = await r.json(); } catch (e) { datos = null; }
      return { status: r.status, datos: datos || {} };
    }

    const sinBooking = (res) => fallo(res, 503, 'sin_booking',
      'El panel no tiene configurado el acceso a las reservas. Avisa a Aegora.');

    // --- Servicios activos con quién los da, y lo que hace falta saber del contacto.
    router.get('/opciones', conSesion(async (req, res) => {
      const id = String(req.query.contacto || '');
      if (!UUID.test(id)) return fallo(res, 400, 'sin_contacto', 'Falta el contacto.');
      const contacto = await leerContacto(req, id);
      if (!contacto) return fallo(res, 404, 'contact_not_found');

      // Por la base de datos y no con los permisos del usuario: el gestor no lee
      // `service_resources` (la configuración la mantiene Aegora), y aquí solo sale el
      // nombre de cada servicio y de quién lo da.
      const servicios = await database('services')
        .select('id', 'name', 'duration_minutes', 'requires_confirmation', 'solo_clientes')
        .where('active', true)
        .orderBy('name');
      const enlaces = await database('service_resources as sr')
        .join('resources as r', 'r.id', 'sr.resource_id')
        .select('sr.service_id', 'r.id', 'r.name')
        .where('r.active', true)
        .orderBy('r.name');

      const porServicio = new Map();
      for (const e of enlaces) {
        if (!porServicio.has(e.service_id)) porServicio.set(e.service_id, []);
        porServicio.get(e.service_id).push({ id: e.id, nombre: e.name });
      }

      responder(res, 200, {
        ok: true,
        reservas: !!(booking().url && booking().token),
        contacto: {
          nombre: [contacto.first_name, contacto.last_name].filter(Boolean).join(' ').trim()
            || contacto.company || 'Este contacto',
          es_cliente: contacto.es_cliente === true,
          movil: tieneMovil(contacto),
        },
        servicios: servicios
          .filter((s) => porServicio.has(s.id))
          .map((s) => ({
            id: s.id,
            nombre: s.name,
            duracion: s.duration_minutes,
            provisional: s.requires_confirmation === true,
            solo_clientes: s.solo_clientes === true,
            recursos: porServicio.get(s.id),
          })),
      });
    }));

    // --- Horas libres de un servicio un día (en la zona del negocio, como las da el API).
    router.get('/huecos', conSesion(async (req, res) => {
      const servicio = String(req.query.servicio || '');
      const fecha = String(req.query.fecha || '');
      const recurso = String(req.query.recurso || '');
      if (!UUID.test(servicio)) return fallo(res, 400, 'sin_servicio', 'Elige un servicio.');
      if (!FECHA.test(fecha)) return fallo(res, 400, 'invalid_date');
      if (recurso && !UUID.test(recurso)) return fallo(res, 400, 'sin_recurso', 'Persona no válida.');

      const q = new URLSearchParams({ service_id: servicio, date: fecha });
      if (recurso) q.set('resource_id', recurso);
      let r;
      try {
        r = await llamarBooking('GET', `/api/availability?${q}`);
      } catch (e) {
        if (e.sinBooking) return sinBooking(res);
        throw e;
      }
      if (r.status !== 200 || r.datos.ok === false) {
        return fallo(res, 400, r.datos.error || 'error_booking',
          MOTIVOS[r.datos.error] || 'No se han podido leer las horas libres.');
      }

      const slots = Array.isArray(r.datos.slots) ? r.datos.slots : [];
      const ids = [...new Set(slots.flatMap((s) => s.resource_ids || []))];
      const nombres = new Map(ids.length
        ? (await database('resources').select('id', 'name').whereIn('id', ids)).map((x) => [x.id, x.name])
        : []);

      responder(res, 200, {
        ok: true,
        duracion: r.datos.duration_minutes || null,
        huecos: slots.map((s) => ({
          start_at: s.start_at,
          // El API devuelve la hora con el desfase del negocio: "2026-12-22T10:00:00+01:00".
          hora: String(s.start_at).slice(11, 16),
          quienes: (s.resource_ids || []).map((id) => nombres.get(id) || '').filter(Boolean),
          plazas: s.group ? (s.seats_left ?? null) : null,
        })),
      });
    }));

    // --- Reservar. Lo comprueba todo otra vez el Booking API, bajo bloqueo.
    router.post('/reservar', conSesion(async (req, res) => {
      const b = req.body || {};
      const contactoId = String(b.contacto || '');
      const servicioId = String(b.servicio || '');
      const recursoId = String(b.recurso || '');
      const startAt = String(b.start_at || '');
      const notas = String(b.notas || '').trim().slice(0, 2000);
      if (!UUID.test(contactoId)) return fallo(res, 400, 'sin_contacto', 'Falta el contacto.');
      if (!UUID.test(servicioId)) return fallo(res, 400, 'sin_servicio', 'Elige un servicio.');
      if (recursoId && !UUID.test(recursoId)) return fallo(res, 400, 'sin_recurso', 'Persona no válida.');
      if (!INSTANTE.test(startAt)) return fallo(res, 400, 'sin_hora', 'Elige una hora.');

      const contacto = await leerContacto(req, contactoId);
      if (!contacto) return fallo(res, 404, 'contact_not_found');
      const servicio = await database('services')
        .select('id', 'name', 'requires_confirmation').where('id', servicioId).first();
      if (!servicio) return fallo(res, 400, 'service_not_found');

      let r;
      try {
        r = await llamarBooking('POST', '/api/book', {
          service_id: servicioId,
          start_at: startAt,
          contact_id: contactoId,
          primary_resource_id: recursoId || null,
          notes: notas || null,
          source: 'manual',
          // Un doble clic no crea dos citas: el API devuelve la misma.
          idempotency_key: `panel:${contactoId}:${servicioId}:${startAt}`,
        });
      } catch (e) {
        if (e.sinBooking) return sinBooking(res);
        throw e;
      }
      if (r.status !== 200 || r.datos.ok !== true) {
        const motivo = r.datos.error || 'error_booking';
        return fallo(res, r.status === 409 ? 409 : 400, motivo,
          MOTIVOS[motivo] || 'No se ha podido reservar.');
      }

      const cita = r.datos;
      const provisional = servicio.requires_confirmation === true;
      const atiende = cita.primary_resource_id
        ? ((await database('resources').select('name').where('id', cita.primary_resource_id).first()) || {}).name || null
        : null;

      // El aviso: solo si se pidió, si la cita es nueva (una repetida ya tuvo el suyo), si
      // no es provisional (sale al confirmarla) y si hay un móvil al que mandarlo.
      let aviso = 'no';
      if (b.avisar === true && !cita.idempotent) {
        if (provisional) aviso = 'provisional';
        else if (!tieneMovil(contacto)) aviso = 'sin_movil';
        else {
          await database('appointments').where('id', cita.appointment_id).update({ aviso_confirmacion: true });
          aviso = 'programado';
        }
      }

      logger.info(`[aegora-cita] ${req.accountability.user} reservó ${cita.appointment_id} (${servicio.name}, ${cita.start_at}, aviso ${aviso})`);
      responder(res, 200, {
        ok: true,
        cita_id: cita.appointment_id,
        start_at: cita.start_at,
        hora: String(cita.start_at || '').slice(11, 16),
        fecha: String(cita.start_at || '').slice(0, 10),
        servicio: servicio.name,
        atiende,
        provisional,
        ya_existia: cita.idempotent === true,
        aviso,
      });
    }));
  },
};
