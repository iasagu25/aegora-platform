-- =============================================================================
-- Aegora · si el negocio tiene UN solo empleado activo, las tareas son suyas
--
-- POR QUÉ ESTO EXISTE
-- Una tarea solo se asignaba cuando alguien lo decía: el cliente nombrando a una
-- persona ("que me llame Juan") o el gestor eligiéndola en el panel. Lo normal era
-- que quedara sin asignar. En un negocio de una sola persona eso no tiene sentido
-- -- no hay a quién más dársela -- y además se nota: la tarjeta sale "sin asignar"
-- y parece que nadie la lleva. (Detectado el 1/dic/2026.)
--
-- LA REGLA
-- Al CREAR una tarea sin `assignee_id`, si hay exactamente UN empleado con
-- `status = 'active'`, se le asigna a él. Con cero o con dos o más no se toca:
-- elegir entre varios es una decisión, no un valor por defecto.
-- Solo en el alta (INSERT): si alguien la desasigna después, se respeta.
--
-- POR QUÉ UN TRIGGER Y NO EN EL WORKFLOW
-- Las tareas nacen en muchos sitios: `anotar_tarea` de Lucía (WhatsApp, webchat,
-- voz por el despachador), el Core v1 por `19`, y el gestor desde el panel. Ponerlo
-- en uno deja fuera a los demás. Aquí cubre todos, y viaja en el `pg_dump`.
--
-- Con un solo empleado el aviso (`AVISO · Tarea al equipo`) y el resumen de las
-- 8:00 llegan a la misma persona que antes: solo cambia que la tarea dice de quién es.
--
-- Idempotente: se puede aplicar tantas veces como haga falta.
-- =============================================================================

CREATE OR REPLACE FUNCTION aegora_tarea_unico_empleado()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
  -- NULL salvo que haya exactamente uno. `lower` por si quedara algún `Active`
  -- de antes de employees-status.sql.
  SELECT CASE WHEN count(*) = 1 THEN min(id::text)::uuid END
    FROM employees
   WHERE lower(status) = 'active';
$$;

CREATE OR REPLACE FUNCTION aegora_tasks_asignar_por_defecto()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.assignee_id IS NULL THEN
    NEW.assignee_id := aegora_tarea_unico_empleado();
    -- `assigned_at` no lo rellenaba nadie hasta ahora; aquí sí sabemos cuándo.
    IF NEW.assignee_id IS NOT NULL AND NEW.assigned_at IS NULL THEN
      NEW.assigned_at := now();
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS aegora_tasks_before_insert_asignar ON tasks;

CREATE TRIGGER aegora_tasks_before_insert_asignar
  BEFORE INSERT ON tasks
  FOR EACH ROW
  EXECUTE FUNCTION aegora_tasks_asignar_por_defecto();

-- Las que ya están abiertas y sin asignar, también. Solo `pending`: las completadas
-- y canceladas son historia. Con 0 o 2+ empleados no toca ninguna fila.
UPDATE tasks
   SET assignee_id = aegora_tarea_unico_empleado(),
       assigned_at = COALESCE(assigned_at, now()),
       updated_at  = now()
 WHERE assignee_id IS NULL
   AND status = 'pending'
   AND aegora_tarea_unico_empleado() IS NOT NULL;
