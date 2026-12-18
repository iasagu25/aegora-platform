-- documentos_recibidos.descargar: el enlace de descarga del archivo, para el botón
-- «Descargar» de la lista y de la ficha (display/interfaz field-actions). Sin él había que
-- buscar el archivo en la biblioteca de Archivos, que no tiene orden útil.
--
-- Enlace RELATIVO (/assets/<id>?download): se abre en el mismo panel y con la sesión de
-- quien pulsa, así que no hace falta saber el dominio del tenant ni hay token en el enlace.
-- Lo pone la base de datos, no n8n: vale también para las filas que ya existían.
-- Idempotente: lo reaplica apply-schema.sh en cada pasada.

CREATE OR REPLACE FUNCTION aegora_documentos_descargar() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.descargar := CASE WHEN NEW.archivo IS NULL THEN NULL
                        ELSE '/assets/' || NEW.archivo::text || '?download' END;
  RETURN NEW;
END;
$$;

-- En el PLAN la columna aún no existe (el SQL se valida antes de aplicar el esquema): se
-- salta, como en call-notes-minutos.sql.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'documentos_recibidos'
                AND column_name = 'descargar') THEN
    EXECUTE 'DROP TRIGGER IF EXISTS trg_documentos_descargar ON documentos_recibidos';
    EXECUTE 'CREATE TRIGGER trg_documentos_descargar
               BEFORE INSERT OR UPDATE OF archivo ON documentos_recibidos
               FOR EACH ROW EXECUTE FUNCTION aegora_documentos_descargar()';
    EXECUTE $q$UPDATE documentos_recibidos
                  SET descargar = '/assets/' || archivo::text || '?download'
                WHERE archivo IS NOT NULL
                  AND descargar IS DISTINCT FROM '/assets/' || archivo::text || '?download'$q$;
  END IF;
END;
$$;
