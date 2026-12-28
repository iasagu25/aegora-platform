#!/usr/bin/env bash

set -Eeuo pipefail

# Espera única a los contenedores (ver el fichero): nunca sleep ni un healthy exigido sin esperar.
# shellcheck source=/dev/null
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/esperar-contenedor.sh"
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../scripts/lib/registrar-despliegue.sh"
IFS=$'\n\t'

# =============================================================================
# Aegora · lleva los workflows de Git a un tenant
#
# En Git los workflows llevan tokens (__DIRECTUS_BASE_URL__, __TENANT_ID__…).
# Aquí se resuelven contra `tenant.env` y se importan. El porqué de los tokens
# en vez de un nodo `Config` por workflow está en workflow-tokens.py.
#
# De paso sustituye la importación a mano de 41 JSON por la UI de n8n.
#
# Lo que NO hace, y hay que seguir haciendo una vez por tenant:
#   - Crear las credenciales (nunca están en Git). Este script las busca por
#     nombre en el n8n del tenant y mete su `id` en los workflows; si falta
#     alguna, se para y te dice cuáles con su nombre y su tipo. Los nombres ya
#     no llevan el tenant: cada uno tiene su propia instancia de n8n.
#     (la publicación sí la hace este script: importar no publica, y en n8n 2.x
#     un sub-workflow sin publicar no se puede llamar).
#
# La dirección inversa (del tenant a Git) es export-workflows.sh.
#
# Idempotente: importar por segunda vez actualiza por `id`, no duplica.
# Sin --apply solo enseña el plan.
# =============================================================================

readonly TENANTS_ROOT="/opt/aegora/tenants"
readonly PLATFORM_ROOT="/opt/aegora/platform"

TENANT=""
APPLY=false
OUT=""
# Selección parcial: subcadenas del nombre de fichero. Vacío = todos.
ONLY=()
# Importar y publicar todo aunque no haya cambiado (ver workflow-diff.py).
TODOS=false

log() { printf '[%s] %s\n' "$(date --iso-8601=seconds)" "$*"; }
fail() { log "ERROR: $*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Uso:
  render-workflows.sh --tenant TENANT [--only TEXTO] [--todos] [--out DIR] [--apply]

Sin --apply:  renderiza, enseña el plan y deja los ficheros para inspección.
Con --apply:  además los importa en el n8n del tenant.

Solo se importa y publica lo que difiere del n8n del tenant (nodos, conexiones,
ajustes o nombre), más lo que esté sin publicar en su última versión. El resto ya
está como en Git y no se toca. Si no cambia nada, ni se reinicia n8n.

  --todos        Importa y publica todos, hayan cambiado o no. Para cuando la
                 comparación no sea de fiar (y entonces hay que mirar por qué).

  --only TEXTO   Solo los workflows cuyo NOMBRE DE FICHERO contenga TEXTO.
                 Se puede repetir o separar por comas: --only Entry,WHATSAPP
                 Renderiza igualmente los 41 (los controles de secretos y de
                 residuos miran el conjunto entero, no la selección) pero solo
                 importa y publica los elegidos.
                 OJO: da por hecho que sus sub-workflows YA están publicados en
                 ese tenant. En uno recién creado, la primera pasada va sin
                 --only o el publish fallará por dependencias.

Por defecto renderiza en /tmp/aegora-workflows-<tenant>.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tenant) [[ $# -ge 2 ]] || fail "Falta valor para --tenant."; TENANT="$2"; shift 2 ;;
    --out)    [[ $# -ge 2 ]] || fail "Falta valor para --out.";    OUT="$2";    shift 2 ;;
    --only)   [[ $# -ge 2 ]] || fail "Falta valor para --only."
              IFS=',' read -r -a _trozos <<<"$2"
              for _t in "${_trozos[@]}"; do
                _t="${_t#"${_t%%[![:space:]]*}"}"; _t="${_t%"${_t##*[![:space:]]}"}"
                [[ -n "$_t" ]] && ONLY+=("$_t")
              done
              shift 2 ;;
    --apply)  APPLY=true; shift ;;
    --todos)  TODOS=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) fail "Opción desconocida: $1" ;;
  esac
done

[[ -n "$TENANT" ]] || fail "Falta --tenant."
[[ "$TENANT" =~ ^[a-z][a-z0-9-]{2,30}$ ]] || fail "Tenant inválido: ${TENANT}"
command -v docker >/dev/null 2>&1 || fail "Falta docker."
command -v python3 >/dev/null 2>&1 || fail "Falta python3."

OUT="${OUT:-/tmp/aegora-workflows-${TENANT}}"

TENANT_CONFIG="${TENANTS_ROOT}/${TENANT}/config/tenant.env"
SRC="${PLATFORM_ROOT}/n8n/workflows"
TOKENS="${PLATFORM_ROOT}/n8n/workflow-tokens.py"
ORDER="${PLATFORM_ROOT}/n8n/workflow-order.py"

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
[[ -d "$SRC" ]] || fail "No existe ${SRC}"
[[ -f "$TOKENS" ]] || fail "No existe ${TOKENS}"
[[ -f "$ORDER" ]] || fail "No existe ${ORDER}"

set -a
# shellcheck disable=SC1090
source "$TENANT_CONFIG"
set +a

: "${TENANT_ID:?Falta TENANT_ID}"
: "${DIRECTUS_CONTAINER:?Falta DIRECTUS_CONTAINER}"
: "${BOOKING_CONTAINER:?Falta BOOKING_CONTAINER}"
: "${N8N_CONTAINER:?Falta N8N_CONTAINER}"

[[ "$TENANT_ID" == "$TENANT" ]] ||
  fail "TENANT_ID (${TENANT_ID}) no coincide con --tenant (${TENANT})."

# Los hosts salen del nombre del contenedor, no de una convención repetida aquí:
# si un tenant tiene un contenedor con otro nombre, esto lo sigue.
export DIRECTUS_BASE_URL="http://${DIRECTUS_CONTAINER}:8055"
export BOOKING_BASE_URL="http://${BOOKING_CONTAINER}:3000"
# La política de Aegora, que hoy vale para todos los tenants. Sigue siendo un
# token y no un literal porque es plausible que un negocio acabe teniendo la
# suya: entonces basta con poner PRIVACY_POLICY_URL en su tenant.env.
export PRIVACY_POLICY_URL="${PRIVACY_POLICY_URL:-https://aegora.es/politica-privacidad}"
# Con lo que Lucía se presenta: "soy la asistente de ...". Sale de TENANT_NAME.
export TENANT_DISPLAY_NAME="${TENANT_NAME:?Falta TENANT_NAME en tenant.env}"
# Dónde se ven los webhooks desde fuera: el enlace .ics que se suscribe en el calendario.
export WEBHOOK_PUBLIC_URL="https://${WEBHOOK_HOST:?Falta WEBHOOK_HOST en tenant.env}"

# Los secretos de WhatsApp. En Git el adapter lleva REPLACE_*, así que
# importarlo sin esto dejaría el WhatsApp del tenant sin configurar -- antes se
# reescribían a mano en la UI después de cada import.
# Desde que `require_signature` es `true`, faltar el App Secret no deja WhatsApp
# "sin configurar": lo deja MUDO. La firma no valida, el adapter descarta el
# evento y no hay error a la vista. Por eso el aviso es explícito.
WHATSAPP_SECRETS="${TENANT_ROOT}/secrets/whatsapp.env"
WHATSAPP_ESTADO="NO ENCONTRADO -> WhatsApp quedará MUDO (sin App Secret la firma no valida y se descarta todo)"
if [[ -r "$WHATSAPP_SECRETS" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$WHATSAPP_SECRETS"
  set +a
  faltan=()
  for v in WHATSAPP_PHONE_NUMBER_ID WHATSAPP_VERIFY_TOKEN WHATSAPP_APP_SECRET; do
    [[ -n "${!v:-}" ]] || faltan+=("$v")
  done
  if [[ ${#faltan[@]} -eq 0 ]]; then
    WHATSAPP_ESTADO="se rellenan desde ${WHATSAPP_SECRETS}"
  else
    WHATSAPP_ESTADO="INCOMPLETO en ${WHATSAPP_SECRETS}: faltan ${faltan[*]}"
    for v in "${faltan[@]}"; do
      if [[ "$v" == "WHATSAPP_APP_SECRET" ]]; then
        WHATSAPP_ESTADO+="
                        ^ sin este, WhatsApp queda MUDO: la firma no valida y
                          el adapter descarta todos los eventos, sin error."
      fi
    done
  fi
elif [[ -e "$WHATSAPP_SECRETS" ]]; then
  WHATSAPP_ESTADO="sin permiso para leer ${WHATSAPP_SECRETS} (¿sudo?)"
fi

# La API key de Retell, que es también el secreto con el que firma sus webhooks
# (la que lleva el distintivo de webhook en el panel: las otras claves de la
# cuenta no verifican nada). Desde que `require_signature` es `true`, faltar aquí
# NO deja la voz "sin verificar": la deja MUDA. Sin secreto la firma no puede
# validar, el webhook descarta el evento y las llamadas dejan de dejar rastro en
# Directus sin un solo error a la vista. Mismo caso que el App Secret de WhatsApp,
# mismo aviso explícito.
RETELL_SECRETS="${TENANT_ROOT}/secrets/retell.env"
RETELL_ESTADO="NO ENCONTRADO -> las llamadas NO dejarán nota (sin la clave la firma no valida y se descarta todo)"
if [[ -r "$RETELL_SECRETS" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$RETELL_SECRETS"
  set +a
  if [[ -n "${RETELL_API_KEY:-}" ]]; then
    RETELL_ESTADO="se rellena desde ${RETELL_SECRETS}"
  else
    RETELL_ESTADO="INCOMPLETO en ${RETELL_SECRETS}: falta RETELL_API_KEY
                        ^ sin esta, las llamadas no dejan nota: la firma no
                          valida y el webhook descarta el evento."
  fi
elif [[ -e "$RETELL_SECRETS" ]]; then
  RETELL_ESTADO="sin permiso para leer ${RETELL_SECRETS} (¿sudo?)"
fi

# La app OAuth de Google de Aegora, para conectar el Google Calendar de cada empleado.
# Sin ella no se rompe nada: el enlace para conectar contesta que no está configurado y
# no se lee ningún calendario.
GOOGLE_SECRETS="${TENANT_ROOT}/secrets/google.env"
GOOGLE_ESTADO="no encontrado -> nadie podrá conectar su Google Calendar (opcional)"
if [[ -r "$GOOGLE_SECRETS" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$GOOGLE_SECRETS"
  set +a
  if [[ -n "${GOOGLE_CLIENT_ID:-}" && -n "${GOOGLE_CLIENT_SECRET:-}" ]]; then
    GOOGLE_ESTADO="se rellenan desde ${GOOGLE_SECRETS}"
  else
    GOOGLE_ESTADO="INCOMPLETO en ${GOOGLE_SECRETS}: hacen falta GOOGLE_CLIENT_ID y GOOGLE_CLIENT_SECRET"
  fi
elif [[ -e "$GOOGLE_SECRETS" ]]; then
  GOOGLE_ESTADO="sin permiso para leer ${GOOGLE_SECRETS} (¿sudo?)"
fi

# Los `id` de credencial del tenant. n8n resuelve las credenciales por id y NO
# por nombre (el README heredado decía lo contrario y es falso: falla con
# "Credential with ID ... does not exist" aunque exista una con ese nombre), así
# que el id tiene que ser el bueno de ESTE n8n. Se lee de su propio export, del
# que solo se sacan id y nombre -- el blob cifrado no sale del contenedor.
AEGORA_CREDENTIALS='{}'
CREDS_ESTADO="n8n no consultado (solo en --apply se necesita)"
# Si existe, se espera a que esté sano: recién reiniciado por otro script, leer sus
# credenciales ahora daría un "no se pudieron leer" que no es verdad.
if docker inspect "$N8N_CONTAINER" >/dev/null 2>&1; then
  esperar_healthy "$N8N_CONTAINER"
fi
if [[ "$(docker inspect --format '{{.State.Status}}' "$N8N_CONTAINER" 2>/dev/null)" == "running" ]]; then
  if AEGORA_CREDENTIALS="$(
      docker exec "$N8N_CONTAINER" sh -c '
        rm -f /tmp/aegora-creds.json
        n8n export:credentials --all --output=/tmp/aegora-creds.json >/dev/null 2>&1 || exit 1
        node -e "
          const c = require(\"/tmp/aegora-creds.json\");
          const m = {};
          for (const x of c) m[x.name] = x.id;
          console.log(JSON.stringify(m));
        "
        rm -f /tmp/aegora-creds.json
      ' 2>/dev/null)"; then
    CREDS_ESTADO="$(printf '%s' "$AEGORA_CREDENTIALS" | python3 -c \
      'import json,sys; d=json.load(sys.stdin); print(", ".join(sorted(d)) or "(ninguna)")')"
  else
    AEGORA_CREDENTIALS='{}'
    CREDS_ESTADO="ERROR: no se pudieron leer de ${N8N_CONTAINER}"
  fi
fi
export AEGORA_CREDENTIALS

TOTAL="$(find "$SRC" -maxdepth 1 -name '*.json' | wc -l | tr -d ' ')"

# Qué ficheros entran. Con --only se comprueba AQUÍ, antes de tocar nada: un
# patrón que no casa con ninguno es casi siempre una errata, y descubrirlo
# después de importar cero workflows no ayuda.
coincide() {
  local nombre="$1" pat
  [[ ${#ONLY[@]} -eq 0 ]] && return 0
  for pat in "${ONLY[@]}"; do
    [[ "$nombre" == *"$pat"* ]] && return 0
  done
  return 1
}

SELECCION=()
while IFS= read -r f; do
  coincide "$(basename "$f")" && SELECCION+=("$(basename "$f")")
done < <(find "$SRC" -maxdepth 1 -name '*.json' | sort)

if [[ ${#ONLY[@]} -gt 0 ]]; then
  [[ ${#SELECCION[@]} -gt 0 ]] ||
    fail "--only ${ONLY[*]} no casa con ningún workflow de ${SRC}.
Los nombres son los del repo, p.ej. AGENT-Lucia-Entry.json o WHATSAPP-Adapter.json."
  ALCANCE="${#SELECCION[@]} de ${TOTAL}:
  $(printf '%s\n  ' "${SELECCION[@]}" | sed 's/[[:space:]]*$//')
  (el resto NO se importa ni se publica: se da por hecho que ya están)"
else
  ALCANCE="${TOTAL} (todos)"
fi

cat <<PLAN

============================================================
AEGORA · WORKFLOWS DE n8n -> TENANT
============================================================

Tenant:
  ${TENANT_ID}   (${N8N_CONTAINER})

Workflows:
  ${ALCANCE}
  desde ${SRC}

Tokens que se resuelven:
  __TENANT_ID__           ${TENANT_ID}
  __DIRECTUS_BASE_URL__   ${DIRECTUS_BASE_URL}
  __BOOKING_BASE_URL__    ${BOOKING_BASE_URL}
  __PRIVACY_POLICY_URL__  ${PRIVACY_POLICY_URL}
  __WEBHOOK_PUBLIC_URL__  ${WEBHOOK_PUBLIC_URL}

Ajustes del tenant (de tenant.env; el valor por defecto si no está):
  CONTACTO_PEDIR_EMPRESA  ${CONTACTO_PEDIR_EMPRESA:-false}
  TRATO_CLIENTE           ${TRATO_CLIENTE:-tu (por defecto: Lucía tutea)}  (tu | usted | contacto)
  RETELL_AGENTE_PASARELA  ${RETELL_AGENTE_PASARELA:-(vacío: los VIP los atiende Lucía, no se desvían)}
  WEB_SERVICIO            ${WEB_SERVICIO:-(vacío: reservas desde la web desactivadas)}
  WEB_ORIGENES            ${WEB_ORIGENES:-https://aegora.es,https://www.aegora.es,https://web.dev.aegora.es (por defecto)}
  WEBCHAT_ORIGENES        ${WEBCHAT_ORIGENES:-* (por defecto: cualquier origen)}
  RECORDATORIO_CITAS      ${RECORDATORIO_CITAS:-false (por defecto: sin recordatorio de la víspera)}
  AVISO_RESERVAS_EMAIL    ${AVISO_RESERVAS_EMAIL:-(vacío: sin correo al equipo por reserva web)}
  EMPLEADO_CITAS          ${EMPLEADO_CITAS:-false (por defecto: el empleado solo gestiona notas por WhatsApp)}  (premium)
  DOCUMENTOS_EMAIL        ${DOCUMENTOS_EMAIL:-(vacío: sin copia por correo de lo que mandan por WhatsApp)}
  INFORME_EMAIL           ${INFORME_EMAIL:-(vacío: sin informe mensual)}
  HORARIO_OFICINA         ${HORARIO_OFICINA:-09:00-18:00 (por defecto, de lunes a viernes)}

Credenciales en su n8n:
  ${CREDS_ESTADO}

Secretos de WhatsApp:
  ${WHATSAPP_ESTADO}

Secreto de Retell (firma del webhook de voz):
  ${RETELL_ESTADO}

App de Google (conectar el Google Calendar de los empleados):
  ${GOOGLE_ESTADO}

Publicación:
  $([[ "$TODOS" == true ]] && echo "--todos: se importan y publican todos los seleccionados" \
    || echo "solo lo que difiere del tenant o está sin publicar (abajo, tras comparar)")
  En orden de dependencias (n8n no publica un workflow cuyos sub-workflows no lo
  estén), menos: SESSION · Cleanup.
  Si se importa o publica algo, se REINICIA ${N8N_CONTAINER}: el CLI no afecta al
  proceso en marcha.

Salida:
  ${OUT}   (modo 700: puede contener secretos)

Modo:
  $([[ "$APPLY" == true ]] && echo apply || echo plan)

============================================================

PLAN

rm -rf "$OUT"
mkdir -p "$OUT"
# Lo renderizado lleva los secretos de WhatsApp en claro: no es un /tmp público.
chmod 700 "$OUT"
# Se renderiza SIEMPRE el conjunto entero aunque solo se vaya a importar parte:
# los controles de workflow-tokens.py (secretos con forma de EAA…/sk-…, residuo
# del id del tenant) valen precisamente porque miran todos los ficheros. Filtrar
# antes sería dejar de mirar lo que no toca hoy.
python3 "$TOKENS" render "$SRC" "$OUT"

if [[ ${#ONLY[@]} -gt 0 ]]; then
  descartados=0
  while IFS= read -r f; do
    if ! coincide "$(basename "$f")"; then
      rm -f "$f"
      descartados=$((descartados + 1))
    fi
  done < <(find "$OUT" -maxdepth 1 -name '*.json')
  log "Selección --only: se quedan ${#SELECCION[@]}, se descartan ${descartados} renderizados."
fi

# -----------------------------------------------------------------------------
# Qué difiere del tenant. Publicar es un arranque del CLI de n8n por workflow, en
# serie (~6 s cada uno): reimportar los 45 eran 5 minutos para un release que
# tocaba dos. Comparando con lo que ya tiene, el tenant queda igual de entero que
# reimportándolo todo -- que es lo que importa al promocionar, y por lo que
# `--only` no vale para eso. La regla de qué cuenta como cambio, en workflow-diff.py.
# -----------------------------------------------------------------------------
NO_PUBLICAR=(aegoraSessionCleanup)
DIFF="${PLATFORM_ROOT}/n8n/workflow-diff.py"
[[ -f "$DIFF" ]] || fail "No existe ${DIFF}"

no_publicar() {
  local id="$1" x
  for x in "${NO_PUBLICAR[@]}"; do [[ "$id" == "$x" ]] && return 0; done
  return 1
}

# El export del tenant trae los secretos de los nodos Config en claro, igual que lo
# renderizado: a un directorio 700 y fuera en cuanto se ha comparado.
# Devuelve 1 si no se pudo exportar, 2 si se exportó pero no se pudo comparar.
comparar_con_tenant() {
  local dir rc=0
  dir="$(mktemp -d)"
  chmod 700 "$dir"
  if docker exec "$N8N_CONTAINER" sh -c '
        rm -f /tmp/aegora-actual.json
        n8n export:workflow --all --output=/tmp/aegora-actual.json >/dev/null 2>&1' &&
     docker cp "${N8N_CONTAINER}:/tmp/aegora-actual.json" "${dir}/actual.json" >/dev/null; then
    python3 "$DIFF" "$OUT" "${dir}/actual.json" || rc=2
  else
    rc=1
  fi
  docker exec "$N8N_CONTAINER" rm -f /tmp/aegora-actual.json || true
  rm -rf "$dir"
  return "$rc"
}

COMPARACION=""
if [[ "$TODOS" != true ]] &&
   [[ "$(docker inspect --format '{{.State.Status}}' "$N8N_CONTAINER" 2>/dev/null)" == "running" ]]; then
  rc=0
  COMPARACION="$(comparar_con_tenant)" || rc=$?
  case "$rc" in
    0) ;;
    1) COMPARACION=""; log "AVISO: no se pudo exportar lo que tiene ${N8N_CONTAINER}; se importa y publica todo." ;;
    *) fail "No se pudo comparar con lo que tiene ${N8N_CONTAINER}. Con --todos se importa todo sin comparar." ;;
  esac
fi
# Sin comparación (--todos, n8n parado o tenant nuevo): todo cuenta como cambio.
if [[ -z "$COMPARACION" ]]; then
  COMPARACION="$(python3 - "$OUT" <<'PY2'
import json, sys
from pathlib import Path
for f in sorted(Path(sys.argv[1]).glob("*.json")):
    print(f"cambia\t{json.loads(f.read_text())['id']}\t{f.name}\tsin comparar")
PY2
)"
fi

IMPORTAR=()       # ficheros
PUBLICAR_IDS=()   # ids (el orden lo pone workflow-order.py más abajo)
IGUALES=0
RESUMEN=""
while IFS=$'\t' read -r estado wid fichero detalle; do
  [[ -n "$estado" ]] || continue
  case "$estado" in
    igual) IGUALES=$((IGUALES + 1)); continue ;;
    cambia|nuevo) IMPORTAR+=("$fichero") ;;
    sin_publicar) no_publicar "$wid" && { IGUALES=$((IGUALES + 1)); continue; } ;;
    *) fail "Estado desconocido de workflow-diff.py: ${estado}" ;;
  esac
  no_publicar "$wid" || PUBLICAR_IDS+=("$wid")
  RESUMEN+="  ${estado}  ${fichero}${detalle:+  (${detalle})}"$'\n'
done <<<"$COMPARACION"

cat <<CAMBIOS

Comparado con ${N8N_CONTAINER}: ${#IMPORTAR[@]} a importar, ${#PUBLICAR_IDS[@]} a publicar, ${IGUALES} ya iguales.
${RESUMEN:-  (nada que cambiar: el tenant ya tiene estos workflows tal cual y publicados)
}
CAMBIOS

if [[ "$APPLY" != true ]]; then
  log "PLAN ONLY. Los ficheros renderizados están en ${OUT}; no se ha importado nada."
  log "Revisa uno antes de aplicar, p.ej.: grep -n 'http://' ${OUT}/06-CONTACT-Get.json"
  exit 0
fi

esperar_healthy "$N8N_CONTAINER"

# Lo renderizado lleva los secretos de WhatsApp y Retell en claro. En PLAN se deja para
# poder revisarlo; con --apply ya no hace falta en cuanto se ha copiado al contenedor, y se
# borra al salir, también si algo falla a medias (volver a renderizar lo regenera).
trap 'rm -rf "$OUT"' EXIT

# Si no se pudieron leer, el render fallaría diciendo que faltan las cinco
# credenciales -- que es falso y manda a crear duplicados. Mejor parar aquí.
[[ "$CREDS_ESTADO" != ERROR:* ]] ||
  fail "No se pudieron leer las credenciales de ${N8N_CONTAINER}.
Sin sus 'id' los workflows quedarían apuntando a credenciales inexistentes.
Comprueba: docker exec ${N8N_CONTAINER} n8n export:credentials --all --output=/tmp/c.json"

# Los flags del CLI de n8n cambian entre versiones y la doc heredada ya nos ha
# mentido otras veces: se comprueban contra el binario real antes de usarlos.
log "Comprobando los flags de 'n8n import:workflow' en ${N8N_CONTAINER}…"
IMPORT_HELP="$(docker exec "$N8N_CONTAINER" n8n import:workflow --help 2>&1 || true)"
for flag in --separate --input; do
  grep -q -- "$flag" <<<"$IMPORT_HELP" ||
    fail "'n8n import:workflow' no reconoce ${flag} en esta versión. Salida de --help:
${IMPORT_HELP}"
done

if [[ ${#IMPORTAR[@]} -eq 0 && ${#PUBLICAR_IDS[@]} -eq 0 ]]; then
  log "Nada que importar ni publicar: ${N8N_CONTAINER} ya está como Git. No se reinicia."
  registrar_despliegue "$TENANT" workflows "$(IFS=,; echo "${ONLY[*]:-}")" ""
  exit 0
fi

if [[ ${#IMPORTAR[@]} -gt 0 ]]; then
  log "Copiando ${#IMPORTAR[@]} workflows a ${N8N_CONTAINER}…"
  docker exec "$N8N_CONTAINER" sh -c 'rm -rf /tmp/aegora-import && mkdir -p /tmp/aegora-import'
  for f in "${IMPORTAR[@]}"; do
    docker cp "${OUT}/${f}" "${N8N_CONTAINER}:/tmp/aegora-import/${f}"
  done

  log "Importando…"
  docker exec "$N8N_CONTAINER" n8n import:workflow --separate --input=/tmp/aegora-import
  docker exec "$N8N_CONTAINER" rm -rf /tmp/aegora-import
fi

# -----------------------------------------------------------------------------
# Publicar. En n8n 2.x importar NO publica, y un workflow sin publicar no se
# ejecuta ni registra su webhook ("Workflow is not active and cannot be
# executed") -- así que esto no es cosmética: sin ello Lucía se queda sin
# herramientas y WhatsApp deja de entrar.
#
# Dos detalles que costaron un rato:
#   - `publish:workflow --all` está deprecado ("no longer supported"), así que
#     va uno a uno por --id. (`update:workflow --active=true` es ya solo un
#     alias de publish; también deprecado.)
#   - **El orden importa**: n8n no publica un workflow cuyos sub-workflows no lo
#     estén. Por nombre de fichero sale mal (`AGENT-Lucia-Core-v2` va antes que
#     `LUCIA-TOOL-*` y depende de las siete), así que el orden lo calcula
#     workflow-order.py con el grafo real de llamadas.
#
# Menos los de NO_PUBLICAR: SESSION · Cleanup tiene un trigger de schedule que
# borra sesiones y nunca se ha probado.
# -----------------------------------------------------------------------------
# El orden se calcula sobre todo lo renderizado y luego se filtra: así un workflow
# que cambia sale detrás de sus sub-workflows aunque ellos no cambien.
mapfile -t IDS < <(python3 "$ORDER" "$OUT")
[[ ${#IDS[@]} -gt 0 ]] || fail "No se pudo calcular el orden de publicación."

toca_publicar() {
  local id="$1" x
  for x in "${PUBLICAR_IDS[@]}"; do [[ "$id" == "$x" ]] && return 0; done
  return 1
}

log "Publicando ${#PUBLICAR_IDS[@]} workflows en orden de dependencias…"
PUBLICADOS=0
SALTADOS=()
FALLIDOS=()
for fila in "${IDS[@]}"; do
  wid="${fila%%$'\t'*}"
  wname="${fila#*$'\t'}"
  if no_publicar "$wid"; then
    SALTADOS+=("$wname")
    continue
  fi
  toca_publicar "$wid" || continue
  # La salida se guarda, no se tira: la primera versión de esto la mandaba a
  # /dev/null y escondió justo el aviso que hacía falta leer.
  if salida="$(docker exec "$N8N_CONTAINER" n8n publish:workflow --id="$wid" 2>&1)"; then
    PUBLICADOS=$((PUBLICADOS + 1))
  else
    FALLIDOS+=("${wname} (${wid}): ${salida}")
  fi
done

log "Publicados: ${PUBLICADOS}"
if [[ ${#SALTADOS[@]} -gt 0 ]]; then
  log "Sin publicar a propósito: ${SALTADOS[*]}"
fi
if [[ ${#FALLIDOS[@]} -gt 0 ]]; then
  log "ERROR: no se pudieron publicar:"
  for x in "${FALLIDOS[@]}"; do log "    ${x}"; done
  fail "Quedan workflows sin publicar. Uno sin publicar no se ejecuta ni registra su webhook."
fi

# -----------------------------------------------------------------------------
# Reiniciar. El CLI escribe en la base de datos, pero el proceso en marcha no se
# entera: lo dice él mismo ("Changes will not take effect if n8n is running").
# Sin esto el import parece correcto y el webhook sigue devolviendo 404.
# -----------------------------------------------------------------------------
log "Reiniciando ${N8N_CONTAINER} (el CLI no afecta al proceso en marcha)…"
reiniciar_y_esperar "$N8N_CONTAINER"
log "n8n responde."

# -----------------------------------------------------------------------------
# Comprobar que lo publicado ESTÁ publicado. El 15/dic/2026 `publish:workflow` acabó
# bien (salida 0, "Publicados: 1") y GOOGLE · Citas se quedó sin publicar tras el import
# ("Deactivating workflow"): un temporizador que no corre no da ningún error, y se notó
# porque las citas no llegaban a Google. Así que no se cree al CLI: se vuelve a exportar
# y cada workflow que se publicó tiene que salir `igual` (mismo contenido y publicado en
# su última versión). Si no, se publica otra vez, se reinicia y se mira de nuevo.
# -----------------------------------------------------------------------------
no_quedaron() {
  local comp="$1" estado wid fichero detalle
  while IFS=$'\t' read -r estado wid fichero detalle; do
    [[ -n "$estado" && "$estado" != igual ]] || continue
    if toca_publicar "$wid"; then
      printf '%s\t%s\t%s\n' "$wid" "$fichero" "${estado}${detalle:+: ${detalle}}"
    fi
  done <<<"$comp"
  return 0
}
if [[ ${#PUBLICAR_IDS[@]} -gt 0 ]]; then
  for intento in 1 2; do
    VERIF="$(comparar_con_tenant)" ||
      fail "No se pudo volver a exportar ${N8N_CONTAINER} para comprobar la publicación. Míralo en el editor."
    PENDIENTES="$(no_quedaron "$VERIF")"
    if [[ -z "$PENDIENTES" ]]; then
      log "Comprobado: los ${#PUBLICAR_IDS[@]} workflows están publicados en su última versión."
      break
    fi
    if [[ "$intento" == 2 ]]; then
      log "ERROR: siguen sin publicar (o distintos de lo renderizado) tras reintentarlo:"
      while IFS=$'\t' read -r wid fichero motivo; do log "    ${fichero} (${wid}): ${motivo}"; done <<<"$PENDIENTES"
      fail "Quedan workflows sin publicar. Publícalos desde el editor y vuelve a lanzar este comando para comprobarlo."
    fi
    log "AVISO: n8n dio por publicados workflows que no lo están; se publican otra vez:"
    while IFS=$'\t' read -r wid fichero motivo; do
      log "    ${fichero}: ${motivo}"
      docker exec "$N8N_CONTAINER" n8n publish:workflow --id="$wid" 2>&1 | sed 's/^/      /' || true
    done <<<"$PENDIENTES"
    reiniciar_y_esperar "$N8N_CONTAINER"
  done
fi

cat <<DONE

============================================================
IMPORTADO
============================================================

Comprueba que el webhook quedó registrado (404 = no):

  docker exec ${N8N_CONTAINER} node -e "fetch('http://127.0.0.1:5678/webhook/whatsapp',\\
    {method:'POST',headers:{'content-type':'application/json'},body:'{}'})\\
    .then(r=>console.log('status',r.status))"

${OUT} ya está borrado: llevaba los secretos de WhatsApp y Retell en claro.

============================================================

DONE

# Registro de lo aplicado al tenant (docs/VERSIONADO.md). Solo con --apply y solo si se
# llega hasta aquí: un fallo antes no deja rastro de versión.
if [[ "$APPLY" == true ]]; then
  registrar_despliegue "$TENANT" workflows "$(IFS=,; echo "${ONLY[*]:-}")" ""
fi
