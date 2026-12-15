-- =============================================================================
-- Aegora · clave del enlace para conectar el calendario de Google de un empleado
--
-- POR QUÉ ESTO EXISTE
-- Para conectar su Google Calendar, el empleado abre un enlace
-- (`https://lucia.<dominio>/webhook/google/conectar?k=<clave>`) que le lleva a la
-- pantalla de permisos de Google. Ese enlace no lleva usuario ni contraseña, así que
-- lo único que lo protege es que la clave no se pueda adivinar: la pone la base de
-- datos con `gen_random_uuid()`, igual que la del calendario .ics (en los Code node
-- de n8n no hay criptografía). Vaciarla invalida el enlace y pone otra.
--
-- La clave es también el `state` del OAuth: al volver de Google, es lo que dice a qué
-- empleado pertenece el permiso.
--
-- La tabla es nueva, y el dry-run de apply-schema valida este fichero ANTES de
-- crearla: por eso el trigger se crea dentro de un DO que comprueba que exista.
-- Idempotente.
-- =============================================================================

CREATE OR REPLACE FUNCTION aegora_conexion_google_clave()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.clave IS NULL OR btrim(NEW.clave) = '' THEN
    NEW.clave := replace(gen_random_uuid()::text, '-', '');
    -- Con otra clave, el enlace viejo deja de valer: n8n escribe el nuevo.
    NEW.enlace := NULL;
  END IF;
  RETURN NEW;
END;
$$;

-- Al conectar (o reconectar, o cambiar de calendario) se marcan las citas futuras del
-- empleado para que `GOOGLE · Citas` las lleve a «Citas Aegora». Sin esto, un empleado
-- que conecta hoy solo vería las citas que cambien a partir de ahora. Las anuladas
-- también: si se anularon mientras estaba desconectado, hay que quitarlas.
CREATE OR REPLACE FUNCTION aegora_conexion_google_marcar_citas()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.estado = 'conectada'
     AND (TG_OP = 'INSERT' OR (NEW.estado, NEW.calendario_id) IS DISTINCT FROM (OLD.estado, OLD.calendario_id)) THEN
    UPDATE appointments a
       SET calendario_pendiente = true
      FROM appointment_resources ar
      JOIN resources r ON r.id = ar.resource_id
     WHERE ar.appointment_id = a.id
       AND ar.role = 'primary'
       AND r.employee_id = NEW.employee_id
       AND a.end_at > now();
  END IF;
  RETURN NULL;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.conexiones_google') IS NOT NULL THEN
    EXECUTE 'DROP TRIGGER IF EXISTS aegora_conexiones_google_clave ON conexiones_google';
    EXECUTE 'CREATE TRIGGER aegora_conexiones_google_clave
               BEFORE INSERT OR UPDATE ON conexiones_google
               FOR EACH ROW EXECUTE FUNCTION aegora_conexion_google_clave()';
    EXECUTE 'DROP TRIGGER IF EXISTS aegora_conexiones_google_citas ON conexiones_google';
    EXECUTE 'CREATE TRIGGER aegora_conexiones_google_citas
               AFTER INSERT OR UPDATE ON conexiones_google
               FOR EACH ROW EXECUTE FUNCTION aegora_conexion_google_marcar_citas()';
    UPDATE conexiones_google SET clave = NULL WHERE clave IS NULL OR btrim(clave) = '';
  END IF;
END;
$$;
