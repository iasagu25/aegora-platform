-- =============================================================================
-- Aegora · «Última modificación» de una conversación = su último mensaje
--
-- POR QUÉ ESTO EXISTE
-- `conversation_sessions.updated_at` es `date-updated` de Directus, que solo se rellena
-- cuando alguien MODIFICA la fila por la API, nunca al crearla. Las de WhatsApp y webchat
-- las toca Entry en cada turno, así que lo tenían. Las de voz se crean una vez por llamada
-- y no se vuelven a tocar: la bandeja enseñaba «--» en todas, y al ordenar por última
-- modificación quedaban fuera de sitio (22/dic/2026).
--
-- Así que lo pone la base de datos, que ve todas las vías:
--   - al crear una sesión, si viene vacío, su fecha de creación;
--   - al entrar un mensaje en `conversation_messages`, la hora de ese mensaje (nunca hacia
--     atrás). Para el gestor, que algo cambió en una conversación es que entró o salió un
--     mensaje, venga del canal que venga.
-- Directus sigue poniéndolo en cada PATCH, como antes.
--
-- Los triggers y el relleno van dentro de un DO que comprueba que las tablas existan: el
-- dry-run de apply-schema valida este fichero ANTES de crear el esquema en un tenant nuevo.
--
-- Idempotente.
-- =============================================================================

CREATE OR REPLACE FUNCTION aegora_sesion_alta_actividad()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.updated_at IS NULL THEN
    NEW.updated_at := COALESCE(NEW.created_at, now());
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION aegora_mensaje_actividad_sesion()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.session_id IS NOT NULL THEN
    UPDATE conversation_sessions
       SET updated_at = COALESCE(NEW.created_at, now())
     WHERE id = NEW.session_id
       AND (updated_at IS NULL OR updated_at < COALESCE(NEW.created_at, now()));
  END IF;
  RETURN NULL;
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.tables
              WHERE table_schema = 'public' AND table_name = 'conversation_sessions')
     AND EXISTS (SELECT 1 FROM information_schema.tables
              WHERE table_schema = 'public' AND table_name = 'conversation_messages') THEN

    EXECUTE 'DROP TRIGGER IF EXISTS aegora_sesion_alta_actividad ON conversation_sessions';
    EXECUTE 'CREATE TRIGGER aegora_sesion_alta_actividad
               BEFORE INSERT ON conversation_sessions
               FOR EACH ROW EXECUTE FUNCTION aegora_sesion_alta_actividad()';

    EXECUTE 'DROP TRIGGER IF EXISTS aegora_mensaje_actividad_sesion ON conversation_messages';
    EXECUTE 'CREATE TRIGGER aegora_mensaje_actividad_sesion
               AFTER INSERT ON conversation_messages
               FOR EACH ROW EXECUTE FUNCTION aegora_mensaje_actividad_sesion()';

    -- Las que ya existen: la más reciente entre lo que ya tenían, su creación y su último
    -- mensaje. Solo se tocan las que cambian.
    EXECUTE 'UPDATE conversation_sessions s
                SET updated_at = x.ultima
               FROM (SELECT s2.id,
                            GREATEST(s2.updated_at, s2.created_at,
                                     (SELECT max(m.created_at) FROM conversation_messages m
                                       WHERE m.session_id = s2.id)) AS ultima
                       FROM conversation_sessions s2) x
              WHERE x.id = s.id
                AND x.ultima IS NOT NULL
                AND s.updated_at IS DISTINCT FROM x.ultima';
  END IF;
END;
$$;
