#!/usr/bin/env bash

set -Eeuo pipefail

# Espera única a los contenedores (ver el fichero): nunca sleep ni un healthy exigido sin esperar.
# shellcheck source=/dev/null
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/esperar-contenedor.sh"
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/registrar-despliegue.sh"
IFS=$'\n\t'

# =============================================================================
# Aegora · vistas por defecto de Directus (presets globales)
#
# Cuando abres una colección, Directus decide qué vista enseñar mirando
# directus_presets. Un preset con `user` y `role` a NULL es el DEFECTO GLOBAL:
# lo hereda todo el mundo, incluidos los usuarios que se creen mañana.
#
# Los presets que crea la UI al toquetear una vista llevan tu `user` puesto, así
# que solo te afectan a ti. Por eso el gestor veía la tabla aunque tú tuvieras
# configurado el calendario.
#
# Esto NO es esquema (no sale en base.yaml), así que va por API y hay que
# ejecutarlo por tenant.
#
# Los valores salen de la configuración real de `demo`, no inventados: se leyó
# lo que Directus había guardado y se quitó lo que no debe fijarse.
#
# Idempotente. Sin --apply solo enseña el plan.
# =============================================================================

readonly TENANTS_ROOT="/opt/aegora/tenants"

TENANT=""
APPLY=false

log() { printf '[%s] %s\n' "$(date --iso-8601=seconds)" "$*"; }
fail() { log "ERROR: $*" >&2; exit 1; }


usage() {
  cat <<'EOF'
Uso:
  configure-directus-presets.sh --tenant TENANT [--apply]

Sin --apply:  muestra el plan.
Con --apply:  crea/actualiza los presets globales.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tenant) [[ $# -ge 2 ]] || fail "Falta valor para --tenant."; TENANT="$2"; shift 2 ;;
    --apply)  APPLY=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) fail "Opción desconocida: $1" ;;
  esac
done

[[ -n "$TENANT" ]] || fail "Falta --tenant."
[[ "$TENANT" =~ ^[a-z][a-z0-9-]{2,30}$ ]] || fail "Tenant inválido: ${TENANT}"
command -v docker >/dev/null 2>&1 || fail "Falta docker."

TENANT_ROOT="${TENANTS_ROOT}/${TENANT}"
TENANT_CONFIG="${TENANT_ROOT}/config/tenant.env"
PROVISIONING_SECRET="${TENANT_ROOT}/secrets/directus-provisioning.env"

# Sin permiso para atravesar el directorio, "no existe" y "no puedo leerlo" son
# indistinguibles desde aquí -- y los secretos del tenant son de root. Así que se
# dicen las dos posibilidades en vez de mandar a buscar un fichero que sí está.
if [[ ! -r "$TENANT_CONFIG" ]]; then
  if [[ $EUID -eq 0 ]]; then
    fail "No existe ${TENANT_CONFIG}"
  fi
  fail "No se puede leer ${TENANT_CONFIG}
O no existe, o es cuestión de permisos (los secretos del tenant son de root).
Prueba con sudo."
fi
[[ -f "$PROVISIONING_SECRET" ]] ||
  fail "Falta la credencial técnica: ${PROVISIONING_SECRET}"

set -a
# shellcheck disable=SC1090
source "$TENANT_CONFIG"
# shellcheck disable=SC1090
source "$PROVISIONING_SECRET"
set +a

: "${TENANT_ID:?Falta TENANT_ID}"
: "${DIRECTUS_CONTAINER:?Falta DIRECTUS_CONTAINER}"
: "${DIRECTUS_PROVISIONING_TOKEN:?Falta DIRECTUS_PROVISIONING_TOKEN}"

[[ "$TENANT_ID" == "$TENANT" ]] ||
  fail "TENANT_ID (${TENANT_ID}) no coincide con --tenant (${TENANT})."

esperar_healthy "$DIRECTUS_CONTAINER"

cat <<EOF

============================================================
AEGORA · VISTAS POR DEFECTO
============================================================

Tenant:
  ${TENANT_ID}

Citas (appointments):
  vista            Calendario, semana, empezando en lunes
  evento           {{contact_id.first_name}} · {{status}}
  fechas           start_at -> end_at
  auto-refresco    30 s   (Lucía reserva en vivo)

Tareas (tasks):
  vista            Aegora Tasks, por prioridad y luego por fecha límite
  filtro           solo las pendientes
  auto-refresco    10 s
  La primera vez, el filtro se pone también en las vistas personales de Tareas que no
  tengan ninguno.

Contactos (contacts):
  vista            Tabla: nombre, apellidos, empresa, email, teléfonos

Marcadores (globales, en el menú de la colección):
  Citas · Por confirmar   las provisionales: «Programada» de un servicio con
                          «Requiere confirmación», de ahora en adelante,
                          la más próxima primero
  Tareas · Completadas    lo último cambiado, primero
  Tareas · Canceladas     lo último cambiado, primero

Alcance:
  presets GLOBALES (user y role a NULL): los hereda todo el mundo, también
  los usuarios que se creen después. No tocan los presets personales que
  cada uno ya tenga -- esos siguen ganando para esa persona.

Modo:
  $([[ "$APPLY" == true ]] && echo apply || echo plan)

============================================================

EOF

if [[ "$APPLY" != true ]]; then
  log "PLAN ONLY. No se ha modificado nada."
  exit 0
fi

docker exec -i \
  -e DIRECTUS_PROVISIONING_TOKEN="$DIRECTUS_PROVISIONING_TOKEN" \
  "$DIRECTUS_CONTAINER" \
  node --input-type=module <<'NODE'
// Directus contesta 503 "Under pressure" cuando salta su limitador de carga (pasa sobre todo
// recién reiniciado, con la caché en frío). Rechaza la petición ANTES de procesarla, así que
// repetirla es seguro también en un PATCH o un POST. Se reintenta aquí, para todos los fetch
// del script: hasta 6 veces, esperando 2, 4 ... 12 s. Cualquier otro error pasa tal cual.
{
  const fetchOriginal = globalThis.fetch;
  globalThis.fetch = async (...args) => {
    for (let intento = 1; ; intento += 1) {
      const res = await fetchOriginal(...args);
      if (res.status !== 503 || intento > 6) return res;
      await res.text().catch(() => {});
      console.error(`Directus 503 (reintento ${intento}/6 en ${2 * intento} s)`);
      await new Promise((r) => setTimeout(r, 2000 * intento));
    }
  };
}
const BASE = 'http://127.0.0.1:8055';
const token = process.env.DIRECTUS_PROVISIONING_TOKEN;

// Formas tomadas de lo que Directus guardó de verdad en demo, no inventadas.
// Se omite a propósito `viewInfo`: guarda la semana concreta que estabas mirando
// y fijarla dejaría a todo el mundo anclado a septiembre de 2026.
const SOLO_PENDIENTES = { _and: [{ status: { _eq: 'pending' } }] };

const presets = [
  {
    collection: 'appointments',
    layout: 'calendar',
    layout_query: null,
    layout_options: {
      calendar: {
        template: '{{contact_id.first_name}} · {{status}}',
        startDateField: 'start_at',
        endDateField: 'end_at',
        firstDay: 1,
      },
    },
    refresh_interval: 30,
  },
  {
    collection: 'tasks',
    layout: 'aegora-tasks-layout',
    layout_query: null,
    layout_options: null,
    // Solo lo que queda por hacer. Lo demás está en los marcadores de abajo.
    filter: SOLO_PENDIENTES,
    refresh_interval: 10,
  },
  {
    collection: 'contacts',
    layout: 'tabular',
    layout_query: {
      tabular: { fields: ['first_name', 'last_name', 'company', 'email', 'phones'] },
    },
    layout_options: { tabular: { spacing: 'compact' } },
    refresh_interval: null,
  },
  // La bandeja: los hilos con actividad más reciente arriba. Es la pantalla a la
  // que llega alguien que quiere ver qué está pasando, así que se refresca sola.
  {
    collection: 'conversation_sessions',
    layout: 'tabular',
    layout_query: {
      tabular: {
        // Primero DE QUIÉN es, que es lo que busca el ojo al abrir la bandeja.
        // session_key va el último y no se quita: en WhatsApp es el teléfono, y
        // es lo único que identifica el hilo de alguien que todavía no está en
        // Contactos -- o sea, un cliente nuevo, que es el caso que más importa.
        fields: ['contact_id', 'canal', 'modo', 'updated_at', 'session_key'],
        sort: ['-updated_at'],
      },
    },
    layout_options: { tabular: { spacing: 'compact' } },
    refresh_interval: 30,
  },
  // Los mensajes sueltos, lo último primero. Sin columna de texto esta pantalla
  // no dice absolutamente nada: por defecto Directus elige las primeras columnas
  // de la colección y el contenido del mensaje se queda fuera.
  // Una lista de llamadas sin el motivo son filas de teléfonos y horas. Y el orden
  // es la última primero: lo que acaba de pasar es lo que se mira.
  // Los avisos del mes, en el orden en que salen: se ve de un vistazo cuál falta revisar.
  {
    collection: 'avisos_mensuales',
    layout: 'tabular',
    layout_query: { tabular: { fields: ['fecha_envio', 'mes', 'revisado', 'hito_1'], sort: ['fecha_envio'] } },
  },

  {
    collection: 'numeros_bloqueados',
    layout: 'tabular',
    layout_query: { tabular: { fields: ['telefono', 'motivo', 'created_at'], sort: ['-created_at'] } },
  },

  {
    collection: 'call_notes',
    layout: 'tabular',
    layout_query: {
      tabular: {
        fields: ['start_at', 'contact_id', 'telefono', 'motivo', 'resultado', 'requiere_seguimiento'],
        sort: ['-start_at'],
      },
    },
  },

  // Lo que mandan por WhatsApp, lo último arriba, con quién lo mandó y su nota.
  {
    collection: 'documentos_recibidos',
    layout: 'tabular',
    layout_query: {
      tabular: {
        fields: ['created_at', 'contact_id', 'telefono', 'nombre', 'descargar', 'tarea_id'],
        sort: ['-created_at'],
      },
    },
  },

  // El Google Calendar de los empleados: primero de quién es y si funciona. El enlace al
  // final, que es largo y solo hace falta para mandárselo.
  {
    collection: 'conexiones_google',
    layout: 'tabular',
    layout_query: {
      tabular: { fields: ['employee_id', 'estado', 'cuenta', 'ultima_lectura', 'ultimo_error', 'enlace'] },
    },
  },
  // La base de conocimiento, en el orden en que la recibe Lucía, con su uso a la vista:
  // una instrucción y una información se escriben distinto y conviene ver cuál es cuál.
  {
    collection: 'knowledge',
    layout: 'tabular',
    layout_query: {
      tabular: { fields: ['title', 'uso', 'active'], sort: ['sort'] },
    },
  },

  // Lo ocupado, por orden de hora: es lo que se compara con la agenda.
  {
    collection: 'bloqueos_externos',
    layout: 'tabular',
    layout_query: {
      tabular: { fields: ['resource_id', 'start_at', 'end_at'], sort: ['start_at'] },
    },
  },

  {
    collection: 'conversation_messages',
    layout: 'tabular',
    layout_query: {
      tabular: {
        fields: ['created_at', 'autor', 'texto', 'canal', 'session_id'],
        sort: ['-created_at'],
      },
    },
    layout_options: { tabular: { spacing: 'compact' } },
    refresh_interval: 30,
  },
];

async function api(method, path, body) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: {
      Accept: 'application/json',
      Authorization: `Bearer ${token}`,
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${path} -> ${res.status}: ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : null;
}

// Marcadores globales: vistas con nombre que salen bajo la colección en el menú, para
// todo el mundo. Se encuentran por colección + nombre, así que renombrar uno aquí deja
// el viejo (se borra a mano en el panel).
const marcadores = [
  // Las citas provisionales (servicio con «Requiere confirmación», aún «Programada»):
  // lo que alguien tiene que confirmar o anular. Cada una tiene además su nota
  // «Confirmar cita», que es lo que avisa; esto es para verlas todas juntas.
  {
    collection: 'appointments',
    bookmark: 'Por confirmar',
    icon: 'pending_actions',
    layout: 'tabular',
    layout_query: {
      tabular: { fields: ['start_at', 'contact_id', 'service_id', 'status'], sort: ['start_at'] },
    },
    layout_options: { tabular: { spacing: 'compact' } },
    filter: { _and: [
      { status: { _eq: 'scheduled' } },
      { service_id: { requires_confirmation: { _eq: true } } },
      // Una cita que ya pasó no se puede confirmar: se quedaría aquí para siempre.
      { start_at: { _gte: '$NOW' } },
    ] },
  },
  // Lo que ya no está en la lista de Tareas, que solo enseña las pendientes. Las mismas
  // tarjetas, pero por último cambio: aquí se viene a buscar algo que ya está cerrado.
  ...[['Completadas', 'completed', 'task_alt'], ['Canceladas', 'cancelled', 'block']].map(
    ([bookmark, estado, icon]) => ({
      collection: 'tasks',
      bookmark,
      icon,
      layout: 'aegora-tasks-layout',
      layout_query: { 'aegora-tasks-layout': { sort: ['-updated_at'] } },
      layout_options: null,
      filter: { _and: [{ status: { _eq: estado } }] },
    })
  ),
];

const todos = (await api('GET', '/presets?limit=-1&fields=id,user,role,collection,bookmark,filter')).data ?? [];

for (const preset of presets) {
  // El global es el que no tiene dueño: ni usuario, ni rol, ni marcador.
  const actual = todos.find(
    p => p.collection === preset.collection && !p.user && !p.role && !p.bookmark
  );

  if (actual) {
    await api('PATCH', `/presets/${actual.id}`, preset);
    console.log(`Actualizado  ${preset.collection} -> ${preset.layout}`);
  } else {
    await api('POST', '/presets', { ...preset, user: null, role: null, bookmark: null });
    console.log(`Creado       ${preset.collection} -> ${preset.layout}`);
  }
}

// Una vista personal gana a la global, y casi todo el que ha usado Tareas tiene una (Directus
// la guarda sola). Sin esto, los que ya estaban seguirían viendo las completadas. Solo la
// PRIMERA vez, cuando la global aún no tenía filtro: si después alguien lo quita, se respeta.
const vacio = f => !f || Object.keys(f).length === 0 || (Array.isArray(f._and) && f._and.length === 0);
const globalTareas = todos.find(p => p.collection === 'tasks' && !p.user && !p.role && !p.bookmark);
if (!globalTareas || vacio(globalTareas.filter)) {
  for (const p of todos.filter(x => x.collection === 'tasks' && x.user && !x.bookmark && vacio(x.filter))) {
    await api('PATCH', `/presets/${p.id}`, { filter: SOLO_PENDIENTES });
    console.log('Actualizado  tasks -> una vista personal sin filtro, ahora solo pendientes');
  }
}

for (const m of marcadores) {
  const actual = todos.find(
    p => p.collection === m.collection && !p.user && !p.role && p.bookmark === m.bookmark
  );
  if (actual) {
    await api('PATCH', `/presets/${actual.id}`, m);
    console.log(`Actualizado  ${m.collection} · marcador «${m.bookmark}»`);
  } else {
    await api('POST', '/presets', { ...m, user: null, role: null });
    console.log(`Creado       ${m.collection} · marcador «${m.bookmark}»`);
  }
}

const personales = todos.filter(p => p.user && presets.some(x => x.collection === p.collection));
if (personales.length) {
  console.log('');
  console.log(`AVISO: hay ${personales.length} presets personales sobre estas colecciones.`);
  console.log('Quien los tenga seguirá viendo SU vista, no la global. Para comprobar el');
  console.log('defecto, entra con un usuario que no haya tocado nunca esa colección.');
}
NODE

cat <<EOF

============================================================
HECHO
============================================================

Para comprobarlo: entra con un usuario nuevo (rol Aegora · Gestor) y abre
Citas y Tareas. Debe salir el calendario y la vista Aegora Tasks sin tocar
nada. Con tu propio usuario NO se nota: tus presets personales mandan.

============================================================

EOF

# Registro de lo aplicado al tenant (docs/VERSIONADO.md). Solo con --apply y solo si se
# llega hasta aquí: un fallo antes no deja rastro de versión.
if [[ "$APPLY" == true ]]; then
  registrar_despliegue "$TENANT" presets "" ""
fi
