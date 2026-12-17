-- =============================================================================
-- Aegora · citas provisionales (servicios con «Requiere confirmación»)
--
-- POR QUÉ ESTO EXISTE
-- Hay servicios que el negocio no da por hechos al reservarlos: en `jca`, un estudio
-- de auditoría o concursal lo hace otra persona y Arturo tiene que confirmarlo antes
-- (17/dic/2026). El Booking API crea siempre las citas en `scheduled`, así que
-- «provisional» = `scheduled` + servicio con `requires_confirmation`, y «confirmada»
-- es pasarla a `confirmed` en el panel. Lo que hacía falta alrededor:
--
--   1. Que alguien se entere de que hay una que confirmar: al CREAR una cita
--      provisional desde Lucía (`source = 'ai'`), una nota «Confirmar cita: …» ligada
--      a ella (`tasks.cita_id`). Las que crea el propio negocio en el panel no la
--      necesitan: quien la crea ya lo sabe.
--   2. Que la nota no se quede abierta cuando ya está hecha: al salir la cita de
--      `scheduled` (confirmada, anulada…), su nota se cierra sola.
--   3. Que el cliente se entere: al pasar de `scheduled` a `confirmed`, se marca
--      `appointments.aviso_confirmacion`, y `AVISO · Cita confirmada` (n8n) le manda la
--      plantilla `aegora_cita_confirmada` y la desmarca.
--
-- POR QUÉ TRIGGERS Y NO EN EL WORKFLOW
-- La confirmación la hace una persona en el panel: n8n no se entera de un cambio de
-- estado si nadie se lo dice. Y las citas nacen por tres caminos (Lucía por escrito,
-- por voz y la web). Aquí cubre todos, es atómico con el cambio y viaja en el `pg_dump`.
--
-- FECHAS EN ESPAÑOL Y EN HORA DE MADRID: todos los tenants están en Europe/Madrid.
-- Si algún día uno no lo está, la zona tiene que salir de la configuración.
--
-- Idempotente: se puede aplicar tantas veces como haga falta.
-- =============================================================================

-- Fecha legible para la nota: "lunes 22 de diciembre a las 10:00".
CREATE OR REPLACE FUNCTION aegora_fecha_legible(t timestamptz)
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT (ARRAY['lunes','martes','miércoles','jueves','viernes','sábado','domingo'])
           [extract(isodow FROM t AT TIME ZONE 'Europe/Madrid')::int]
      || ' ' || extract(day FROM t AT TIME ZONE 'Europe/Madrid')::int
      || ' de ' || (ARRAY['enero','febrero','marzo','abril','mayo','junio','julio','agosto',
                          'septiembre','octubre','noviembre','diciembre'])
           [extract(month FROM t AT TIME ZONE 'Europe/Madrid')::int]
      || ' a las ' || to_char(t AT TIME ZONE 'Europe/Madrid', 'HH24:MI');
$$;

-- El siguiente envío agrupado de notas (`AVISO · Notas agrupadas`, 13:00 y 17:00 en
-- Madrid). La nota tiene que vencer DESPUÉS de él: ese envío deja fuera lo que vence
-- antes, porque da por hecho que ya salió al momento -- y una nota creada aquí no pasa
-- por el aviso inmediato de `anotar_tarea`. Si se cambian las horas del agrupado, aquí
-- también.
CREATE OR REPLACE FUNCTION aegora_siguiente_envio_notas()
RETURNS timestamptz
LANGUAGE sql
STABLE
AS $$
  SELECT min(c) AT TIME ZONE 'Europe/Madrid'
    FROM unnest(ARRAY[
           date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '13 hours',
           date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '17 hours',
           date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '1 day 13 hours'
         ]) AS c
   WHERE c > now() AT TIME ZONE 'Europe/Madrid';
$$;

-- 1. Al crear una cita provisional desde Lucía: la nota para confirmarla.
CREATE OR REPLACE FUNCTION aegora_cita_provisional_nota()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  srv record;
  quien text;
BEGIN
  IF NEW.status IS DISTINCT FROM 'scheduled' OR NEW.source IS DISTINCT FROM 'ai'
     OR NEW.service_id IS NULL THEN
    RETURN NEW;
  END IF;
  SELECT name, requires_confirmation INTO srv FROM services WHERE id = NEW.service_id;
  IF NOT FOUND OR srv.requires_confirmation IS NOT TRUE THEN
    RETURN NEW;
  END IF;

  SELECT nullif(btrim(concat_ws(' ', first_name, last_name)), '')
         || CASE WHEN nullif(btrim(company), '') IS NOT NULL
                 THEN ' (' || btrim(company) || ')' ELSE '' END
    INTO quien
    FROM contacts WHERE id = NEW.contact_id;

  INSERT INTO tasks (id, contact_id, cita_id, title, description, status, priority,
                     due_at, source, created_at, updated_at)
  VALUES (
    gen_random_uuid(), NEW.contact_id, NEW.id,
    'Confirmar cita: ' || srv.name,
    coalesce(quien, 'Un cliente') || ' ha pedido «' || srv.name || '» para el '
      || aegora_fecha_legible(NEW.start_at) || '. Está provisional.' || E'\n\n'
      || 'Para confirmarla, abre la cita y pon el estado «Confirmada»: el cliente recibe '
      || 'la confirmación por WhatsApp y esta nota se cierra sola. Si no se puede, '
      || 'anúlala y llámale.',
    'pending', 'high',
    -- Un día antes de la cita, pero nunca antes del siguiente envío agrupado (ver arriba).
    GREATEST(NEW.start_at - interval '1 day', aegora_siguiente_envio_notas() + interval '1 minute'),
    'ai', now(), now()
  );
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS aegora_appointments_provisional_nota ON appointments;
CREATE TRIGGER aegora_appointments_provisional_nota
  AFTER INSERT ON appointments
  FOR EACH ROW
  EXECUTE FUNCTION aegora_cita_provisional_nota();

-- 3. Al confirmarla: la marca para el WhatsApp al cliente.
CREATE OR REPLACE FUNCTION aegora_cita_marcar_aviso_confirmacion()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.status = 'scheduled' AND NEW.status = 'confirmed'
     AND EXISTS (SELECT 1 FROM services
                  WHERE id = NEW.service_id AND requires_confirmation IS TRUE) THEN
    NEW.aviso_confirmacion := true;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS aegora_appointments_aviso_confirmacion ON appointments;
CREATE TRIGGER aegora_appointments_aviso_confirmacion
  BEFORE UPDATE OF status ON appointments
  FOR EACH ROW
  EXECUTE FUNCTION aegora_cita_marcar_aviso_confirmacion();

-- 2. Al salir de `scheduled`: su nota de confirmar se cierra. Confirmada -> hecha;
-- anulada o cualquier otro estado -> cancelada (ya no hay nada que confirmar).
CREATE OR REPLACE FUNCTION aegora_cita_cerrar_nota_confirmar()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.status = 'scheduled' AND NEW.status IS DISTINCT FROM 'scheduled' THEN
    UPDATE tasks
       SET status = CASE WHEN NEW.status = 'confirmed' THEN 'completed' ELSE 'cancelled' END,
           completed_at = now(),
           updated_at = now()
     WHERE cita_id = NEW.id
       AND status = 'pending'
       AND title LIKE 'Confirmar cita:%';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS aegora_appointments_cerrar_nota_confirmar ON appointments;
CREATE TRIGGER aegora_appointments_cerrar_nota_confirmar
  AFTER UPDATE OF status ON appointments
  FOR EACH ROW
  EXECUTE FUNCTION aegora_cita_cerrar_nota_confirmar();

-- Una cita provisional que se mueve (Lucía la reprograma: el Booking API cambia la hora sin
-- tocar el estado) sigue provisional, y su nota tiene que decir la hora NUEVA: quien la
-- confirma mira la nota. Se rehace la fecha del texto y el plazo; el resto no se toca.
CREATE OR REPLACE FUNCTION aegora_cita_mover_nota_confirmar()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.status = 'scheduled' AND NEW.start_at IS DISTINCT FROM OLD.start_at THEN
    UPDATE tasks
       SET description = regexp_replace(description,
                           'para el .*? a las [0-9]{2}:[0-9]{2}',
                           'para el ' || aegora_fecha_legible(NEW.start_at)),
           due_at = GREATEST(NEW.start_at - interval '1 day',
                             aegora_siguiente_envio_notas() + interval '1 minute'),
           updated_at = now()
     WHERE cita_id = NEW.id
       AND status = 'pending'
       AND title LIKE 'Confirmar cita:%';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS aegora_appointments_mover_nota_confirmar ON appointments;
CREATE TRIGGER aegora_appointments_mover_nota_confirmar
  AFTER UPDATE OF start_at ON appointments
  FOR EACH ROW
  EXECUTE FUNCTION aegora_cita_mover_nota_confirmar();
