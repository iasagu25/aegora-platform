-- =============================================================================
-- Aegora · la prioridad de una nota, en número, para poder ordenar por ella
--
-- POR QUÉ ESTO EXISTE
-- La lista de Tareas sale por prioridad (urgente, alta, normal, baja) y, dentro de cada
-- una, por fecha límite. `tasks.priority` es texto, y por orden alfabético saldría
-- `high, low, normal, urgent`. Ordenar en el navegador tampoco vale: solo ordenaría la
-- página cargada. Así que el número lo tiene la base de datos y ordena el servidor.
--
-- `priority` sigue siendo la que se edita. `priority_order` va oculta y no se escribe a
-- mano: si alguien la cambia, el trigger la vuelve a calcular.
--
-- El trigger y el relleno van dentro de un DO que comprueba que la columna exista: el
-- dry-run de apply-schema valida este fichero ANTES de crearla.
--
-- Idempotente.
-- =============================================================================

CREATE OR REPLACE FUNCTION aegora_prioridad_orden(p text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE p WHEN 'urgent' THEN 1 WHEN 'high' THEN 2 WHEN 'low' THEN 4 ELSE 3 END;
$$;

CREATE OR REPLACE FUNCTION aegora_tasks_prioridad_orden()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.priority_order := aegora_prioridad_orden(NEW.priority);
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'tasks'
                AND column_name = 'priority_order') THEN
    EXECUTE 'DROP TRIGGER IF EXISTS aegora_tasks_prioridad_orden ON tasks';
    EXECUTE 'CREATE TRIGGER aegora_tasks_prioridad_orden
               BEFORE INSERT OR UPDATE OF priority, priority_order ON tasks
               FOR EACH ROW EXECUTE FUNCTION aegora_tasks_prioridad_orden()';
    EXECUTE 'UPDATE tasks
                SET priority_order = aegora_prioridad_orden(priority)
              WHERE priority_order IS DISTINCT FROM aegora_prioridad_orden(priority)';
  END IF;
END;
$$;
