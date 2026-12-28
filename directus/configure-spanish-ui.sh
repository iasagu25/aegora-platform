#!/usr/bin/env bash

set -Eeuo pipefail

# Espera única a los contenedores (ver el fichero): nunca sleep ni un healthy exigido sin esperar.
# shellcheck source=/dev/null
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/esperar-contenedor.sh"
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/registrar-despliegue.sh"
IFS=$'\n\t'

# =============================================================================
# Aegora - Configure Directus Data Studio in Spanish (Spain)
#
# Responsabilidad:
#   - añadir traducciones es-ES a collections y fields del schema Aegora;
#   - traducir las etiquetas visibles de los dropdowns manteniendo los values
#     internos en inglés;
#   - establecer es-ES como idioma por defecto del proyecto;
#   - establecer es-ES para el usuario administrador usado por este script.
#
# No modifica:
#   - nombres físicos de tablas/columnas;
#   - IDs;
#   - relaciones;
#   - valores almacenados de enums;
#   - contenido de negocio.
#
# Ejemplo:
#
#   contacts.status sigue almacenando:
#       active / inactive
#
#   pero Data Studio muestra:
#       Activo / Inactivo
#
# Seguridad:
#   - PLAN por defecto;
#   - --apply requerido para modificar Directus;
#   - solo opera sobre las collections base administradas por Aegora;
#   - conserva traducciones existentes de otros idiomas;
#   - conserva el resto de metadata/opciones de cada field;
#   - no imprime credenciales ni access tokens.
# =============================================================================

readonly PLATFORM_ROOT="/opt/aegora/platform"
readonly TENANTS_ROOT="/opt/aegora/tenants"
readonly TARGET_LANGUAGE="es-ES"

TENANT=""
APPLY=false

TENANT_ROOT=""
TENANT_CONFIG=""
DIRECTUS_PROVISIONING_SECRET=""
DIRECTUS_PROVISIONING_TOKEN=""

TENANT_ID=""
DIRECTUS_CONTAINER=""
DECLARED_DIRECTUS_VERSION=""
ACTUAL_DIRECTUS_VERSION=""
DIRECTUS_HEALTH=""

# =============================================================================
# Logging
# =============================================================================

log() {
  printf '[%s] %s\n' \
    "$(date --iso-8601=seconds)" \
    "$*"
}

fail() {

  log "ERROR: $*" >&2
  exit 1
}

# =============================================================================
# Help
# =============================================================================

usage() {
  cat <<'EOF'
Uso:

  configure-spanish-ui.sh \
    --tenant TENANT \
    [--apply]

Sin --apply:
  valida Directus y muestra el plan.

Con --apply:
  configura Data Studio en español de España (es-ES).

Ejemplo:

  sudo /usr/bin/bash \
    /opt/aegora/platform/directus/configure-spanish-ui.sh \
    --tenant demo \
    --apply
EOF
}

# =============================================================================
# Helpers
# =============================================================================

require_command() {
  command -v "$1" >/dev/null 2>&1 ||
    fail "Falta el comando requerido: $1"
}

require_file() {
  [[ -f "$1" ]] ||
    fail "Falta el fichero requerido: $1"
}

container_running() {
  [[ "$(
    docker inspect \
      --format '{{.State.Status}}' \
      "$1" \
      2>/dev/null
  )" == "running" ]]
}

container_health() {
  docker inspect \
    --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}not-configured{{end}}' \
    "$1" \
    2>/dev/null
}

# =============================================================================
# Arguments
# =============================================================================

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tenant)
      [[ $# -ge 2 ]] ||
        fail "Falta valor para --tenant."

      TENANT="$2"
      shift 2
      ;;

    --apply)
      APPLY=true
      shift
      ;;

    --help|-h)
      usage
      exit 0
      ;;

    *)
      fail "Opción desconocida: $1"
      ;;
  esac
done

# =============================================================================
# Preflight
# =============================================================================

[[ -n "$TENANT" ]] ||
  fail "Falta --tenant."

[[ "$TENANT" =~ ^[a-z][a-z0-9-]{2,30}$ ]] ||
  fail "Tenant inválido: ${TENANT}"

[[ "$TENANT" != "aegora" ]] ||
  fail "El tenant legacy 'aegora' no se modifica con este script."

require_command docker

TENANT_ROOT="${TENANTS_ROOT}/${TENANT}"
TENANT_CONFIG="${TENANT_ROOT}/config/tenant.env"
DIRECTUS_PROVISIONING_SECRET="${TENANT_ROOT}/secrets/directus-provisioning.env"

require_file "$TENANT_CONFIG"
require_file "$DIRECTUS_PROVISIONING_SECRET"

set -a

# shellcheck disable=SC1090
source "$TENANT_CONFIG"

# shellcheck disable=SC1090
source "$DIRECTUS_PROVISIONING_SECRET"

set +a

: "${TENANT_ID:?Falta TENANT_ID}"
: "${DIRECTUS_CONTAINER:?Falta DIRECTUS_CONTAINER}"
: "${DIRECTUS_VERSION:?Falta DIRECTUS_VERSION}"
: "${DIRECTUS_PROVISIONING_TOKEN:?Falta DIRECTUS_PROVISIONING_TOKEN}"

[[ "$TENANT_ID" == "$TENANT" ]] ||
  fail \
    "TENANT_ID (${TENANT_ID}) no coincide con --tenant (${TENANT})."

DECLARED_DIRECTUS_VERSION="$DIRECTUS_VERSION"

docker inspect "$DIRECTUS_CONTAINER" >/dev/null 2>&1 ||
  fail "No existe el contenedor Directus: ${DIRECTUS_CONTAINER}"

esperar_healthy "$DIRECTUS_CONTAINER"

DIRECTUS_HEALTH="$(
  container_health "$DIRECTUS_CONTAINER"
)"

ACTUAL_DIRECTUS_VERSION="$(
  docker exec \
    "$DIRECTUS_CONTAINER" \
    node \
      -p \
      "require('/directus/package.json').version" |
    tr -d '\r\n'
)"


BOOTSTRAP_ADMIN_EMAIL="$(
  docker exec     "$DIRECTUS_CONTAINER"     sh -c 'printf "%s" "${ADMIN_EMAIL:-}"'
)"

[[ -n "$BOOTSTRAP_ADMIN_EMAIL" ]] ||
  fail "ADMIN_EMAIL no está disponible dentro de ${DIRECTUS_CONTAINER}."

[[ "$ACTUAL_DIRECTUS_VERSION" == "$DECLARED_DIRECTUS_VERSION" ]] ||
  fail \
    "Versión Directus inconsistente. Declarada=${DECLARED_DIRECTUS_VERSION}, contenedor=${ACTUAL_DIRECTUS_VERSION}"

# =============================================================================
# Plan
# =============================================================================

cat <<EOF

============================================================
AEGORA DIRECTUS · SPANISH UI
============================================================

Tenant:
  ${TENANT_ID}

Directus:
  container: ${DIRECTUS_CONTAINER}
  version:   ${ACTUAL_DIRECTUS_VERSION}
  health:    ${DIRECTUS_HEALTH}

Idioma:
  ${TARGET_LANGUAGE}

Collections:
  contacts       -> Contactos
  contact_phones -> Teléfonos
  employees      -> Empleados
  tasks          -> Tareas
  appointments   -> Citas

Project default language:
  ${TARGET_LANGUAGE}

Usuario bootstrap/admin:
  ${TARGET_LANGUAGE}

Identificadores físicos/API:
  SE MANTIENEN EN INGLÉS

Modo:
  $([[ "$APPLY" == true ]] && printf 'APPLY' || printf 'PLAN')

============================================================

EOF

if [[ "$APPLY" != true ]]; then
  log "PLAN ONLY. Directus no ha sido modificado."
  log "Añade --apply para configurar el frontend."
  exit 0
fi

[[ $EUID -eq 0 ]] ||
  fail "--apply debe ejecutarse como root."

# =============================================================================
# Apply through Directus API
# =============================================================================

log "Configurando traducciones y locale mediante la API de Directus."

docker exec \
  -i \
  -e DIRECTUS_PROVISIONING_TOKEN="$DIRECTUS_PROVISIONING_TOKEN" \
  -e AEGORA_BOOTSTRAP_ADMIN_EMAIL="$BOOTSTRAP_ADMIN_EMAIL" \
  "$DIRECTUS_CONTAINER" \
  node - <<'NODE'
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
'use strict';

const BASE_URL = 'http://127.0.0.1:8055';
const LANGUAGE = 'es-ES';

const accessToken =
  process.env.DIRECTUS_PROVISIONING_TOKEN;

const bootstrapAdminEmail =
  process.env.AEGORA_BOOTSTRAP_ADMIN_EMAIL;

if (!accessToken) {
  throw new Error(
    'DIRECTUS_PROVISIONING_TOKEN no está disponible.'
  );
}

if (!bootstrapAdminEmail) {
  throw new Error(
    'AEGORA_BOOTSTRAP_ADMIN_EMAIL no está disponible.'
  );
}

// =============================================================================
// Desired translations
// =============================================================================

const collectionTranslations = {
  contacts: {
    singular: 'Contacto',
    plural: 'Contactos',
    translation: 'Contactos',
  },

  avisos_mensuales: {
    singular: 'Aviso del mes',
    plural: 'Avisos del mes',
    translation: 'Avisos del mes',
  },

  numeros_bloqueados: {
    singular: 'Número bloqueado',
    plural: 'Números bloqueados',
    translation: 'Números bloqueados',
  },

  contact_phones: {
    singular: 'Teléfono',
    plural: 'Teléfonos',
    translation: 'Teléfonos',
  },

  employees: {
    singular: 'Empleado',
    plural: 'Empleados',
    translation: 'Empleados',
  },

  tasks: {
    singular: 'Tarea',
    plural: 'Tareas',
    translation: 'Tareas',
  },

  appointments: {
    singular: 'Cita',
    plural: 'Citas',
    translation: 'Citas',
  },

  services: {
    singular: 'Servicio',
    plural: 'Servicios',
    translation: 'Servicios',
  },

  resources: {
    singular: 'Recurso',
    plural: 'Recursos',
    translation: 'Recursos',
  },

  locations: {
    singular: 'Ubicación',
    plural: 'Ubicaciones',
    translation: 'Ubicaciones',
  },

  calendars: {
    singular: 'Calendario',
    plural: 'Calendarios',
    translation: 'Calendarios',
  },

  // NO "Horarios de atención": estas reglas son POR RECURSO (y un recurso suele
  // ser un empleado), no el horario del negocio. Ese vive en la KB. Confundirlos
  // ya hizo que Lucía afirmara horarios que no eran; que no pase también aquí.
  availability_rules: {
    singular: 'Disponibilidad',
    plural: 'Disponibilidad',
    translation: 'Disponibilidad',
  },

  availability_exceptions: {
    // No son solo ausencias: la colección cubre cualquier desviación puntual del
    // horario habitual -- un festivo, un cierre por obras, una tarde que sí se
    // abre. "Ausencias" hacía pensar que era solo para bajas de un empleado.
    singular: 'Festivo o excepción',
    plural: 'Festivos y excepciones',
    translation: 'Festivos y excepciones',
  },

  knowledge: {
    singular: 'Información',
    plural: 'Información',
    translation: 'Información del negocio',
  },

  // Ocultas del menú, pero aparecen al editar su colección padre.
  service_resources: {
    singular: 'Recurso del servicio',
    plural: 'Recursos del servicio',
    translation: 'Recursos del servicio',
  },

  appointment_resources: {
    singular: 'Recurso de la cita',
    plural: 'Recursos de la cita',
    translation: 'Recursos de la cita',
  },

  conversation_sessions: {
    singular: 'Conversación',
    plural: 'Conversaciones',
    translation: 'Conversaciones',
  },

  conversation_messages: {
    singular: 'Mensaje',
    plural: 'Mensajes',
    translation: 'Mensajes de conversación',
  },

  call_notes: {
    singular: 'Resumen de llamada',
    plural: 'Resúmenes de llamada',
    translation: 'Resumen llamadas',
  },

  calendar_sync: {
    singular: 'Sincronización de calendario',
    plural: 'Sincronizaciones de calendario',
    translation: 'Sincronización de calendario',
  },

  conexiones_google: {
    singular: 'Conexión con Google',
    plural: 'Conexiones con Google',
    translation: 'Conexiones con Google',
  },

  documentos_recibidos: {
    singular: 'Documento recibido',
    plural: 'Documentos recibidos',
    translation: 'Documentos recibidos',
  },

  bloqueos_externos: {
    singular: 'Ocupado en Google',
    plural: 'Ocupado en Google',
    translation: 'Ocupado en Google',
  },

  languages: {
    singular: 'Idioma',
    plural: 'Idiomas',
    translation: 'Idiomas',
  },
};

const fieldTranslations = {
  contacts: {
    id: 'ID',
    first_name: 'Nombre',
    last_name: 'Apellidos',
    company: 'Empresa',
    email: 'Correo electrónico',
    status: 'Estado',
    notes: 'Notas',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
    phones: 'Teléfonos',
    tasks: 'Tareas',
    appointments: 'Citas',
    trato: 'Trato',
    gestor_id: 'Gestor asignado',
    whatsapp: 'WhatsApp',
    nueva_cita: 'Nueva cita',
    es_cliente: 'Cliente',
    sin_avisos: 'Sin avisos mensuales',
  },

  avisos_mensuales: {
    id: 'ID',
    fecha_envio: 'Se envía el',
    mes: 'Mes',
    hito_1: 'Fecha clave 1',
    hito_2: 'Fecha clave 2',
    hito_3: 'Fecha clave 3',
    es_recordatorio: 'Es un recordatorio',
    revisado: 'Revisado',
    created_at: 'Creado el',
  },

  numeros_bloqueados: {
    id: 'ID',
    telefono: 'Teléfono',
    motivo: 'Motivo',
    created_at: 'Bloqueado el',
    user_created: 'Bloqueado por',
  },

  contact_phones: {
    id: 'ID',
    contact_id: 'Contacto',
    phone_number: 'Teléfono',
    phone_normalized: 'Teléfono normalizado',
    label: 'Tipo',
    is_primary: 'Principal',
    can_whatsapp: 'WhatsApp',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
  },

  employees: {
    id: 'ID',
    first_name: 'Nombre',
    last_name: 'Apellidos',
    email: 'Correo electrónico',
    phone: 'Teléfono',
    phone_normalized: 'Teléfono normalizado',
    whatsapp_notifications: 'Notificaciones por WhatsApp',
    sincronizar_calendario: 'Sincronizar calendario',
    calendario_token: 'Clave del calendario',
    calendario_url: 'Enlace del calendario',
    status: 'Estado',
    role: 'Puesto / función',
    directus_user_id: 'Usuario Directus',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
  },

  tasks: {
    id: 'ID',
    contact_id: 'Contacto',
    llamar: 'Llamar',
    nueva_cita: 'Nueva cita',
    assignee_id: 'Responsable',
    assigned_at: 'Fecha de asignación',
    cita_id: 'Cita',
    documentos: 'Documentos del cliente',
    title: 'Título',
    description: 'Descripción',
    status: 'Estado',
    priority: 'Prioridad',
    priority_order: 'Orden de prioridad',
    due_at: 'Fecha límite',
    completed_at: 'Fecha de finalización',
    source: 'Origen',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
  },

  appointments: {
    id: 'ID',
    contact_id: 'Contacto',
    title: 'Título',
    service_id: 'Servicio',
    location_id: 'Ubicación',
    calendar_id: 'Calendario',
    start_at: 'Inicio',
    end_at: 'Fin',
    status: 'Estado',
    recursos: 'Atendida por',
    notes: 'Notas',
    source: 'Origen',
    external_provider: 'Proveedor externo',
    external_event_id: 'ID del evento externo',
    calendario_pendiente: 'Pendiente de sincronizar',
    aviso_confirmacion: 'Aviso de confirmación pendiente',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
  },

  services: {
    id: 'ID',
    name: 'Nombre',
    description: 'Descripción',
    duration_minutes: 'Duración (minutos)',
    buffer_before_minutes: 'Margen antes (minutos)',
    buffer_after_minutes: 'Margen después (minutos)',
    booking_mode: 'Modo de reserva',
    minimum_notice_minutes: 'Antelación mínima (minutos)',
    maximum_booking_days: 'Se puede reservar con (días)',
    requires_confirmation: 'Requiere confirmación',
    solo_clientes: 'Solo para clientes',
    active: 'Activo',
    date_created: 'Fecha de creación',
    date_updated: 'Última modificación',
  },

  resources: {
    id: 'ID',
    name: 'Nombre',
    resource_type: 'Tipo',
    employee_id: 'Empleado',
    location_id: 'Ubicación',
    calendar_id: 'Calendario',
    capacity: 'Capacidad',
    active: 'Activo',
    date_created: 'Fecha de creación',
    date_updated: 'Última modificación',
  },

  locations: {
    id: 'ID',
    name: 'Nombre',
    code: 'Código',
    address: 'Dirección',
    phone: 'Teléfono',
    email: 'Correo electrónico',
    timezone: 'Zona horaria',
    active: 'Activa',
    calendars: 'Calendarios',
    resources: 'Recursos',
    date_created: 'Fecha de creación',
    date_updated: 'Última modificación',
  },

  calendars: {
    id: 'ID',
    name: 'Nombre',
    location_id: 'Ubicación',
    timezone: 'Zona horaria',
    active: 'Activo',
    resources: 'Recursos',
    date_created: 'Fecha de creación',
    date_updated: 'Última modificación',
  },

  availability_rules: {
    id: 'ID',
    resource_id: 'Recurso',
    day_of_week: 'Día de la semana',
    start_time: 'Hora de inicio',
    end_time: 'Hora de fin',
    valid_from: 'Vigente desde',
    valid_until: 'Vigente hasta',
    active: 'Activo',
  },

  availability_exceptions: {
    id: 'ID',
    resource_id: 'Recurso',
    exception_type: 'Tipo',
    start_at: 'Desde',
    end_at: 'Hasta',
    reason: 'Motivo',
    active: 'Activa',
  },

  knowledge: {
    id: 'ID',
    sort: 'Orden',
    title: 'Título',
    body: 'Contenido',
    active: 'Activa',
    uso: 'Uso',
  },

  service_resources: {
    id: 'ID',
    service_id: 'Servicio',
    resource_id: 'Recurso',
  },

  appointment_resources: {
    id: 'ID',
    appointment_id: 'Cita',
    resource_id: 'Recurso',
    role: 'Papel',
  },

  conversation_sessions: {
    id: 'ID',
    session_key: 'Identificador de sesión',
    canal: 'Canal',
    contact_id: 'Contacto',
    flujo_activo: 'Flujo activo',
    state: 'Estado interno',
    modo: 'Modo',
    ventana_hasta: 'Ventana abierta hasta',
    silencio_hasta: 'Lucía en silencio hasta',
    mensajes: 'Mensajes',
    created_at: 'Fecha de creación',
    updated_at: 'Última modificación',
  },

  call_notes: {
    id: 'ID',
    start_at: 'Fecha y hora',
    telefono: 'Teléfono',
    contact_id: 'Contacto',
    motivo: 'Motivo',
    resultado: 'Resultado',
    resumen: 'Resumen',
    requiere_seguimiento: 'Requiere seguimiento',
    duracion_segundos: 'Duración (s)',
    duracion_minutos: 'Duración (min)',
    direccion: 'Dirección',
    session_key: 'Conversación',
    call_id: 'ID de llamada',
    created_at: 'Fecha de creación',
  },

  calendar_sync: {
    id: 'ID',
    clave: 'Cita o clase',
    proveedor: 'Proveedor',
    buzon: 'Calendario (buzón)',
    external_event_id: 'ID del evento',
    estado: 'Estado',
    error: 'Último error',
    citas: 'Citas del evento',
    date_updated: 'Última sincronización',
  },

  conexiones_google: {
    id: 'ID',
    employee_id: 'Empleado',
    estado: 'Estado',
    enlace: 'Enlace para conectar',
    cuenta: 'Cuenta de Google',
    ultima_lectura: 'Última lectura',
    ultimo_error: 'Último error',
    clave: 'Clave del enlace',
    refresh_token: 'Permiso de Google',
    calendario_id: 'Calendario «Citas Aegora»',
    date_created: 'Fecha de creación',
    date_updated: 'Última modificación',
  },

  documentos_recibidos: {
    id: 'ID',
    archivo: 'Archivo',
    descargar: 'Descargar',
    nombre: 'Nombre',
    contact_id: 'Contacto',
    tarea_id: 'Nota',
    pie: 'Texto que lo acompañaba',
    telefono: 'Teléfono',
    tipo: 'Tipo',
    estado: 'Estado',
    motivo: 'Motivo del fallo',
    session_key: 'Conversación',
    wamid: 'ID de WhatsApp',
    listo_at: 'Guardado',
    procesado: 'Tanda procesada',
    created_at: 'Recibido',
  },

  bloqueos_externos: {
    id: 'ID',
    resource_id: 'Recurso',
    start_at: 'Desde',
    end_at: 'Hasta',
    origen: 'Origen',
    date_created: 'Leído',
  },

  conversation_messages: {
    id: 'ID',
    session_id: 'Conversación',
    contact_id: 'Contacto',
    canal: 'Canal',
    direccion: 'Dirección',
    autor: 'Autor',
    texto: 'Texto',
    estado_envio: 'Estado',
    error: 'Error',
    canal_message_id: 'ID del canal',
    created_at: 'Fecha de creación',
    plantilla: 'Plantilla',
    plantilla_parametros: 'Parámetros de la plantilla',
  },

  languages: {
    code: 'Código',
    name: 'Nombre',
    direction: 'Dirección del texto',
  },
};

// Choice texts are presentation labels only.
// Stored values remain unchanged in English.
const choiceTranslations = {
  'contacts.status': {
    active: 'Activo',
    inactive: 'Inactivo',
  },

  'contact_phones.label': {
    mobile: 'Móvil',
    work: 'Trabajo',
    home: 'Casa',
    other: 'Otro',
  },

  'employees.status': {
    active: 'Activo',
    inactive: 'Inactivo',
  },

  'tasks.status': {
    pending: 'Pendiente',
    completed: 'Completada',
    cancelled: 'Cancelada',
  },

  'tasks.priority': {
    low: 'Baja',
    normal: 'Normal',
    high: 'Alta',
    urgent: 'Urgente',
  },

  'tasks.source': {
    manual: 'Manual',
    ai: 'IA',
    system: 'Sistema',
  },

  'appointments.status': {
    scheduled: 'Programada',
    confirmed: 'Confirmada',
    cancelled: 'Cancelada',
    completed: 'Completada',
    no_show: 'No presentado',
  },

  'appointments.source': {
    manual: 'Manual',
    ai: 'IA',
    system: 'Sistema',
  },
};

// =============================================================================
// HTTP helpers
// =============================================================================

async function rawRequest(method, path, body = undefined, authenticated = true) {
  const headers = {
    Accept: 'application/json',
  };

  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
  }

  if (authenticated) {
    if (!accessToken) {
      throw new Error(`No hay access token para ${method} ${path}`);
    }

    headers.Authorization = `Bearer ${accessToken}`;
  }

  const response = await fetch(`${BASE_URL}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });

  const text = await response.text();

  let payload = null;

  if (text.length > 0) {
    try {
      payload = JSON.parse(text);
    } catch {
      payload = text;
    }
  }

  return {
    response,
    payload,
  };
}

async function request(method, path, body = undefined) {
  const { response, payload } = await rawRequest(
    method,
    path,
    body,
    true
  );

  if (!response.ok) {
    const rendered =
      typeof payload === 'string'
        ? payload
        : JSON.stringify(payload);

    throw new Error(
      `${method} ${path} -> HTTP ${response.status}: ${rendered}`
    );
  }

  return payload;
}

// =============================================================================
// Authentication
// =============================================================================

async function verifyProvisioningAuth() {
  const { response, payload } = await rawRequest(
    'GET',
    '/users/me?fields=id,email,status',
    undefined,
    true
  );

  if (!response.ok) {
    throw new Error(
      `Credencial técnica Directus inválida: HTTP ${response.status}`
    );
  }

  if (payload?.data?.status !== 'active') {
    throw new Error(
      'El usuario técnico Directus no está activo.'
    );
  }

  console.log(
    `Autenticación técnica Directus: OK (${payload.data.email})`
  );
}

// =============================================================================
// Translation helpers
// =============================================================================

function upsertLanguageTranslation(existing, spanish) {
  const translations =
    Array.isArray(existing)
      ? existing.filter(
          (entry) =>
            entry &&
            entry.language &&
            entry.language !== LANGUAGE
        )
      : [];

  translations.push({
    language: LANGUAGE,
    ...spanish,
  });

  return translations;
}

function translateChoices(options, mapping) {
  if (!options || !Array.isArray(options.choices)) {
    throw new Error(
      'El field esperado no contiene options.choices.'
    );
  }

  return {
    ...options,

    choices: options.choices.map((choice) => {
      if (!choice || typeof choice !== 'object') {
        return choice;
      }

      const translatedText =
        Object.prototype.hasOwnProperty.call(mapping, choice.value)
          ? mapping[choice.value]
          : choice.text;

      return {
        ...choice,
        text: translatedText,
      };
    }),
  };
}

// =============================================================================
// Collections
// =============================================================================

async function configureCollectionTranslations() {
  for (const [collection, spanish] of Object.entries(collectionTranslations)) {
    const current = await request(
      'GET',
      `/collections/${encodeURIComponent(collection)}`
    );

    const meta = current?.data?.meta;

    if (!meta) {
      throw new Error(
        `No se pudo leer metadata de collection ${collection}.`
      );
    }

    const translations = upsertLanguageTranslation(
      meta.translations,
      spanish
    );

    await request(
      'PATCH',
      `/collections/${encodeURIComponent(collection)}`,
      {
        meta: {
          translations,
        },
      }
    );

    console.log(
      `Collection traducida: ${collection} -> ${spanish.plural}`
    );
  }
}

// =============================================================================
// Fields
// =============================================================================

async function configureFieldTranslations() {
  for (const [collection, fields] of Object.entries(fieldTranslations)) {
    for (const [field, translation] of Object.entries(fields)) {
      const current = await request(
        'GET',
        `/fields/${encodeURIComponent(collection)}/${encodeURIComponent(field)}`
      );

      const meta = current?.data?.meta;

      if (!meta) {
        throw new Error(
          `No se pudo leer metadata de ${collection}.${field}.`
        );
      }

      const translations = upsertLanguageTranslation(
        meta.translations,
        {
          translation,
        }
      );

      const metaPatch = {
        translations,
      };

      const choiceKey = `${collection}.${field}`;

      if (
        Object.prototype.hasOwnProperty.call(
          choiceTranslations,
          choiceKey
        )
      ) {
        metaPatch.options = translateChoices(
          meta.options,
          choiceTranslations[choiceKey]
        );
      }

      await request(
        'PATCH',
        `/fields/${encodeURIComponent(collection)}/${encodeURIComponent(field)}`,
        {
          meta: metaPatch,
        }
      );

      console.log(
        `Field traducido: ${collection}.${field} -> ${translation}`
      );
    }
  }
}

// =============================================================================
// Project/User locale
// =============================================================================

async function configureProjectLocale() {
  await request(
    'PATCH',
    '/settings',
    {
      default_language: LANGUAGE,
    }
  );

  console.log(
    `Project default language: ${LANGUAGE}`
  );
}

async function getBootstrapAdmin() {
  const result = await request(
    'GET',
    `/users?filter[email][_eq]=${encodeURIComponent(bootstrapAdminEmail)}&fields=id,email,status,language`
  );

  const users = Array.isArray(result?.data)
    ? result.data
    : [];

  if (users.length !== 1) {
    throw new Error(
      `Se esperaba exactamente un usuario bootstrap/admin con email ${bootstrapAdminEmail}; encontrados=${users.length}.`
    );
  }

  return users[0];
}

async function configureBootstrapAdminLocale() {
  const admin = await getBootstrapAdmin();

  await request(
    'PATCH',
    `/users/${encodeURIComponent(admin.id)}`,
    {
      language: LANGUAGE,
    }
  );

  console.log(
    `Bootstrap/admin language: ${LANGUAGE} (${admin.email})`
  );
}

// =============================================================================
// Verification
// =============================================================================

async function verify() {
  const settings = await request(
    'GET',
    '/settings'
  );

  if (settings?.data?.default_language !== LANGUAGE) {
    throw new Error(
      `default_language no quedó en ${LANGUAGE}.`
    );
  }

  const admin = await getBootstrapAdmin();

  if (admin?.language !== LANGUAGE) {
    throw new Error(
      `El usuario bootstrap/admin no quedó en ${LANGUAGE}.`
    );
  }

  for (const [collection, spanish] of Object.entries(collectionTranslations)) {
    const result = await request(
      'GET',
      `/collections/${encodeURIComponent(collection)}`
    );

    const translations =
      result?.data?.meta?.translations ?? [];

    const entry = translations.find(
      (item) => item?.language === LANGUAGE
    );

    if (
      !entry ||
      entry.translation !== spanish.translation
    ) {
      throw new Error(
        `No se pudo verificar traducción de collection ${collection}.`
      );
    }
  }

  for (const [collection, fields] of Object.entries(fieldTranslations)) {
    for (const [field, expected] of Object.entries(fields)) {
      const result = await request(
        'GET',
        `/fields/${encodeURIComponent(collection)}/${encodeURIComponent(field)}`
      );

      const translations =
        result?.data?.meta?.translations ?? [];

      const entry = translations.find(
        (item) => item?.language === LANGUAGE
      );

      if (
        !entry ||
        entry.translation !== expected
      ) {
        throw new Error(
          `No se pudo verificar traducción de ${collection}.${field}.`
        );
      }
    }
  }

  console.log('Verificación de traducciones: OK');
  console.log('Verificación de locale: OK');
}

// =============================================================================
// Main
// =============================================================================

async function main() {
  await verifyProvisioningAuth();

  await configureCollectionTranslations();
  await configureFieldTranslations();
  await configureProjectLocale();
  await configureBootstrapAdminLocale();

  await verify();

  console.log('');
  console.log('==============================================');
  console.log('DIRECTUS DATA STUDIO CONFIGURADO EN ES-ES');
  console.log('==============================================');
}

main().catch((error) => {
  console.error('');
  console.error(`ERROR: ${error.message}`);
  process.exitCode = 1;
});
NODE

log "Configuración española de Directus finalizada correctamente."

cat <<EOF

============================================================
DIRECTUS SPANISH UI CONFIGURADO
============================================================

Tenant:
  ${TENANT_ID}

Idioma:
  ${TARGET_LANGUAGE}

Collections:
  Contactos
  Teléfonos
  Empleados
  Tareas
  Citas

Estado:
  OK

============================================================
EOF

# Registro de lo aplicado al tenant (docs/VERSIONADO.md). Solo con --apply y solo si se
# llega hasta aquí: un fallo antes no deja rastro de versión.
if [[ "$APPLY" == true ]]; then
  registrar_despliegue "$TENANT" espanol "" ""
fi
