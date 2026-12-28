# Aegora — Contexto para Claude Code

## Qué es esto
Plataforma multi-tenant (pequeños negocios): Directus (CRM/config visible),
n8n (orquestación + agente conversacional "Lucía"), Booking API (futuro
componente autoritativo de disponibilidad). PostgreSQL y Caddy compartidos
a nivel de plataforma; cada tenant tiene su propio Directus + n8n.

Handover técnico completo (arquitectura, backups, runbooks): ver
`docs/AEGORA_handover_tecnico_post_Lumadock.md` (conversión versionada del
`.docx` original, que es la copia de referencia y no se versiona).

## Contexto crítico: reconstrucción post-incidente
En abril/2026 el proveedor VPS (LumaDock) sufrió un fallo de disco sin
backup contratado. La infraestructura se reconstruyó desde cero sobre un
nuevo VPS. **La documentación heredada (handover, comentarios de scripts)
puede no coincidir con la realidad actual** — varias rutas y secretos ya
han demostrado estar desincronizados. Regla de oro: verificar con
`--help`, `find`, o consultas directas (API/DB) antes de asumir que algo
documentado sigue siendo cierto.

## Git
- Remoto (GitHub) es la fuente canónica. Rama de trabajo: **`main`** (desde el 26/nov/2026;
  antes `feature/backup`, que se quedó en el mismo commit y ya no se usa).
- El VPS **nunca hace push** — solo `git fetch` + `git reset --hard origin/...`
  tras confirmar que no hay cambios locales que conservar.
- Todo commit final sale de local.

## Versiones: releases y registro de despliegues (26/nov/2026)
Estrategia completa en `docs/VERSIONADO.md`; cortar y desplegar un release, en
`releases/README.md`. Lo que hay que tener presente siempre:
- **Un release es un tag `vAAAA.MM.DD` sobre `main`** con su nota en `releases/`. `dev` va
  por la rama; **`demo`, `ops` y los clientes solo reciben tags, enteros** (nada de
  `--only`), y todos al mismo.
- **La versión de aegora-booking la fija `release.env` (`BOOKING_REF`)**: `deploy-booking.sh`
  sin `--ref` despliega esa, no `main`. Para probar otra en `dev`, `--ref <sha>`; para que
  llegue a los demás, se sube `BOOKING_REF` en un commit.
- **Cada script que modifica un tenant anota lo aplicado** en
  `/opt/aegora/tenants/<t>/state/despliegues.jsonl` (`scripts/lib/registrar-despliegue.sh`,
  al terminar bien un `--apply`). **`scripts/aegora-estado.sh`** pinta qué versión tiene
  cada tenant en cada capa y marca parciales y desfases (con `sudo`: los directorios de los tenants son de root). Un script nuevo que toque un tenant
  **tiene que registrarse**, o su capa no existe para el estado.
- **Un tenant se actualiza con UN comando** (27/nov/2026):
  `sudo provisioning/tenant/actualizar-tenant.sh --tenant X [--apply]`. Es la cadena de
  siempre en su orden (backup, config, extensiones, esquema, reinicio, configure-*,
  reinicio, booking, workflows completos, plantillas, humo) y para en el primer fallo.
  Antes de tocar nada ejecuta el PLAN de todos los pasos y **se niega** si: el tenant no es
  `dev` y el checkout no está en un tag limpio, el release no consta entero en `dev`, el
  esquema borra algo (`--permitir-borrados`) o cambia la configuración (`--recrear`).
  **Ya no se encadenan los scripts a mano para promocionar**: el 26/nov, a mano, `demo` se
  quedó con el esquema sin aplicar y `jca` sin insights ni reinicio, y nadie lo vio hasta
  mirar el estado. Los scripts sueltos siguen sirviendo para iterar en `dev`.

## Infraestructura
- VPS: `vm7423` (LumaDock), IP `185.200.244.81`, usuario `aegora`, EPYC VPS.P5.
- Repo en VPS: `/opt/aegora/platform`. Tenants en `/opt/aegora/tenants/<tenant>`.
- Tenants activos: `demo` (demos a clientes), `dev` (desarrollo), `jca` (primer cliente, 13/oct;
  WhatsApp con su propio número y WABA desde el 30/nov/2026)
  y `ops` (la operación de Aegora, `ops.aegora.es`, creado el 22/oct/2026 con clave S3 propia;
  de momento solo recibe las reservas de demo de la web). `aegora-internal` se borró el
  20/sep/2026. Ver "Tres tenants con alcances separados". El id `aegora` está reservado, no
  usar para tenants nuevos.
- Contenedores: `<tenant>-directus`, `<tenant>-n8n`, `<tenant>-booking`. Postgres
  compartido: `aegora-postgres`. BD por tenant: `directus_<tenant>` (que usa también el
  Booking API) y `n8n_<tenant>`. `demo` conserva además un `booking_<tenant>` vacío de
  antes de Booking V1 (ver "Ojo con `booking_<tenant>`").
- **Una web AJENA a Aegora comparte el VPS y el Caddy** (30/nov/2026): `nomedalavidakids.com`,
  contenedor `nmdlvk-web` (repo en `~aegora/nmdlvk-web`, rama `astro-migration`, sin puertos
  publicados, en la red `aegora_proxy`, `--memory 128m`). Su sitio es
  `/opt/aegora/data/caddy/sites/externo-nomedalavidakids.caddy`, fuera de Git **a propósito**
  (no es de la plataforma): está en la carpeta de los tenants pero **no es un tenant, no se
  borra**. Los scripts de tenants solo tocan `<tenant>.caddy`, así que no la pisan. Un
  proxy de Caddy a `127.0.0.1:<puerto>` NO llega al host: Caddy corre en un contenedor, y lo
  ajeno se conecta como los tenants, por la red y por nombre. Lo mantiene otra sesión, con su
  propio repo.

## Directus — quirks descubiertos (verificados, no asumir lo contrario)
- Apply schema: `directus/apply-schema.sh --tenant TENANT [--apply]` (sin
  `--apply` hace dry-run). Vive en `directus/`, NO en
  `provisioning/tenant/directus/` como decía la doc vieja.
- Snapshot del esquema: **`directus/snapshot-schema.sh --tenant TENANT`**, nunca el CLI a
  mano. Hace las dos cosas que se olvidaban: escribe a fichero en vez de canalizar (una
  tubería **trunca en 64 KiB exactos** — Node no vacía stdout asíncrono antes de salir, y el
  YAML resultante parsea pero llega a la mitad: 54 campos de 160 y sin `relations`), y deja
  a `null` los displays que aportan nuestras extensiones, cuya lista deduce de
  `directus/extensions/`. Luego `scp` al repo local y **revisar el diff**: un snapshot
  arrastra todo lo que haya cambiado en el tenant, no solo lo que creías capturar.
- Tenant `demo`: usuarios reales en BD son `admin@aegora.es` y
  `n8n-service-demo@aegora.es`. El usuario técnico de provisioning
  (`directus-provisioning@aegora.es`) **ya existe en demo** (creado con
  `directus/provision-directus-access.sh --tenant demo --apply`; token en
  `/opt/aegora/tenants/demo/secrets/directus-provisioning.env`). También
  en `dev`. Para llamadas a la API de Directus, usar ese token
  ejecutando `node` dentro del contenedor contra `http://127.0.0.1:8055`
  (evita DNS/permisos del host).
- Directus fijado en 12.2.0 a propósito (no actualizar a 12.3.x todavía,
  hasta estabilizar provisioning).
- Health check: usar `/server/ping`, NO `/server/health` (devuelve 403 en 12.2.0).
- **Permisos por campo NO están disponibles** (verificado 16/sep/2026 en `demo`):
  crear un permiso con `fields` distinto de `['*']` devuelve
  `403 custom_permission_rules_enabled is a restricted resource`. Afecta también,
  previsiblemente, a filtros (`permissions`), validaciones y presets propios en un permiso:
  son todos "custom permission rules" y están capados en esta edición. Consecuencia
  práctica: un rol tiene sobre cada colección **todo o nada** por acción. Lo que se quería
  restringir a un campo (p.ej. que el gestor solo tocara `appointments.status`) hay que
  resolverlo en la interfaz (campos `readonly`) o con un Flow, sabiendo que eso es un
  guardarraíl y no una barrera: por API se puede cambiar igual.
- Permisos (12.2): modelo Role → Policies → Permissions. Un permiso `read` con
  `permissions: {}` (filtro vacío, lo que escribe la UI si no tocas el filtro)
  se evalúa como "no matchea nada" → 403 "no tienes permiso o no existe". Usar
  `permissions: null`. Editar `directus_permissions` por API puede dar 403
  incluso con token admin; se arregla por SQL (`UPDATE ... SET permissions =
  NULL`) + reiniciar el contenedor (caché de permisos). El rol n8n
  (`Aegora · n8n Service`, policy `c42ccf84-…` en demo) tiene `read` sobre
  `services/resources/service_resources/availability_rules/availability_exceptions/calendars/locations`
  + `knowledge` + `employees`, y CRUD sobre `conversation_sessions`.
  **`configure-n8n-service.sh` (`permissionModel`) es la fuente de verdad**: si falta un
  permiso se añade ahí y se re-ejecuta el script (`--apply`, idempotente, crea con
  `permissions: null`), nunca por SQL a mano. Cuidado al declarar una colección: el bloque
  de saneo borra las acciones NO listadas de las colecciones que sí están declaradas, así
  que hay que listar todas las que necesite. Tras aplicar, reiniciar el contenedor Directus
  (caché de permisos).

### Los scripts entran con el token de provisioning, NUNCA con el admin
`configure-n8n-service.sh` era el único que se autenticaba con
`ADMIN_EMAIL`/`ADMIN_PASSWORD` del contenedor, y falló en `demo` con un 401 justo al
repartir permisos. **Directus usa esas variables SOLO al arrancar por primera vez**: en
cuanto alguien cambia la contraseña del admin (o se vuelve a renderizar el `.env`), el
fichero y el usuario real divergen y **nadie se entera hasta que un script intenta
entrar**. Se realinean con `node /directus/cli.js users passwd --email X --password Y`.

Todos usan ya `secrets/directus-provisioning.env`, cuyo usuario tiene rol Administrator.
Y el script **comprueba que el token ABRE**, no que el fichero exista: uno revocado o de
otro tenant da un 401 al empezar y no a mitad de repartir permisos.

### El `display_template` de una colección NO basta para que se vea un nombre
Un `display_template` en `contacts` solo entra en juego si **el campo que la referencia
tiene un `display` configurado**. Sin él, Directus pinta el valor crudo: un UUID donde
debería ir el nombre de una persona. Hay que decirlo **campo a campo** -- están en
`displaysDeCampo` de `configure-directus-views.sh` (`related-values` con su plantilla),
y la plantilla se define una sola vez en ese fichero porque la usan dos sitios que tienen
que decir lo mismo.

Costó tres intentos creer que el problema era otro: primero pareció que faltaba la
plantilla de la colección, después que faltaban los presets. El síntoma es idéntico en
los tres casos, y lo que lo distingue es mirar la pestaña **Mostrar** del campo.

### Layout `Aegora Tasks` (extensión) — orden fijo, decidido
`directus/extensions/directus-extension-aegora-tasks-layout` no expone panel de opciones
(los tres slots devuelven `null`), así que **no hay selector de orden y es a propósito**:
el orden está fijo en `src/index.js` → `['priority_order', 'due_at', '-created_at']`.

**Por prioridad (urgente, alta, normal, baja) y, dentro de cada una, por fecha límite**
(21/dic/2026, pedido por el usuario; antes mandaba la fecha). Las que no tienen fecha van al
final de su prioridad. `tasks.priority_order` es un campo oculto que calcula la base de datos
desde `priority` (`directus/sql/tasks-prioridad-orden.sql`): `priority` es texto y
alfabéticamente saldría `high, low, normal, urgent`, y ordenar en el cliente solo ordenaría la
página cargada. Consecuencia aceptada: una `normal` vencida sale debajo de una `urgent` sin
plazo; la tarjeta la marca en rojo igual.

**La lista enseña solo las pendientes** (filtro en el preset global): completadas y canceladas
están en los marcadores «Completadas» y «Canceladas», bajo Tareas en el menú, con las mismas
tarjetas pero por último cambio: el layout usa el `sort` del `layout_query` del marcador si lo
trae.

Ojo también: el layout tiene que exponer `refresh` desde `setup()` o el auto-refresco de
Directus (`directus_presets.refresh_interval`) no hace nada — el temporizador corre sin
nadie a quien llamar. Y `dist/` es lo que carga Directus: tras tocar `src/` hay que
`npm run build` y copiar el `dist` al contenedor.

### Cuando el Booking API no devuelve huecos, mirar el dato antes que el código
`/api/availability` no dice POR QUÉ un día sale vacío, así que una regla mal configurada es
indistinguible de un día lleno. Comprobado en `aegora-booking/lib/booking/availability.ts`:
los slots avanzan **por duración desde el inicio de la ventana** (`cursor = slotEnd`), sin
rejilla de ningún tipo — una clase a las 09:15 es perfectamente expresable, basta con que la
regla empiece a las 09:15. Los buffers NO entran en la condición de que el slot quepa en la
ventana; solo se usan para detectar choques con citas existentes (y se aplican a los dos
lados, así que una cita de 09:00-09:50 con `buffer_after` 10 bloquea hasta las 10:00).

Orden de sospechas cuando no hay huecos y "debería haberlos" (16/sep/2026: fue la tercera):
1. **`valid_from` / `valid_until` de la regla.** Una validez caducada no da error: la regla
   simplemente deja de existir para esa fecha.
2. `active` en regla, recurso o servicio.
3. Falta la fila en `service_resources` que une servicio y recurso.
4. `day_of_week`: 1 = lunes … 7 = domingo.
5. Una cita existente que bloquea por buffers.
6. `minimum_notice_minutes` / `maximum_booking_days` del servicio.

## Modelo de booking en Directus — decisiones ya tomadas
- Semántica V1 simple: `service_resources` = pool OR de recursos alternativos
  por servicio. `appointment_resources` = recursos asociados a una cita
  (junction plana, sin interfaz M2M — Directus 12.2 tiene un bug conocido con
  M2M inverso sobre la misma junction: "Interfaz list-m2m no encontrada").
  Sin categorías/grupos de recursos en V1.
- Multi-recurso (decidido con el contrato Booking V1): una cita tiene 1..N
  recursos vía `appointment_resources.role` (`primary` | `participant`, default
  `primary`). Solo el `primary` valida disponibilidad; los `participant` no son
  condición AND. AND real (salas/participantes obligatorios) queda para el
  futuro — es evolución del motor, no del modelo.
- `availability_rules` funciona como allow-list: ausencia de regla para un
  día = no disponible ese día (no usar `availability_exceptions` para
  patrones recurrentes como fin de semana, solo para desviaciones puntuales).
- La junction pool-OR se llama `service_resources` (singular). El nombre
  `services_resources` fue un typo; corregido en Directus y en `base.yaml`.
- Estado: Prioridades 1 y 2 CERRADAS. Prioridad 3 EN CURSO.
  - P1 (modelo Directus): 18 relaciones M2O creadas y validadas.
  - P2 (índices/constraints SQL): `directus/sql/booking-indexes.sql` —
    capa idempotente (`CREATE [UNIQUE] INDEX IF NOT EXISTS`) con los índices
    de la sección 12.2 del handover + `uq_appointments_idempotency_key`
    (UNIQUE parcial `WHERE idempotency_key IS NOT NULL`). Integrada en
    `apply-schema.sh` respetando PLAN/APPLY: dry-run la valida en
    `BEGIN … ROLLBACK`, `--apply` la persiste en `BEGIN … COMMIT`
    (schema primero, luego SQL). Ejecuta vía `psql` en `aegora-postgres`
    leyendo credenciales del contenedor Directus.
  - `base.yaml` es un snapshot completo regenerado desde `demo` (incluye
    `relations:` — su ausencia hacía cascar `schema apply --dry-run` en
    `get-snapshot-diff.js`). Displays custom (`aegora-phone-display`,
    `field-actions`) se dejan a null en `base.yaml`: los gestiona
    `configure-directus-ui.sh`, por lo que el dry-run muestra ese diff
    de forma esperada. Flujo de cambio de esquema: crear/ajustar campos en
    `demo` vía API → `schema snapshot` → reemplazar `base.yaml` → re-quitar
    los 2 displays custom → commit → `apply-schema.sh` en los tenants.
  - P3 (Booking API): contrato V1 **congelado** en
    `aegora-booking/docs/api-contract.md` (repo separado; en `aegora-platform`
    solo va el pegamento de despliegue). 7 decisiones cerradas: políticas en
    `services` (`minimum_notice_minutes`, `maximum_booking_days`,
    `requires_confirmation`), `appointments.idempotency_key`, concurrencia por
    advisory lock + recheck en TX (sin cambios en `appointment_resources`),
    `book` siempre crea `scheduled` (bloquean `scheduled` y `confirmed`),
    `BOOKING_API_TOKEN` por tenant, BD única `directus_<tenant>`, y el modelo
    `primary`/`participant`. Delta de esquema ya aplicado en `demo` y en `base.yaml`.
  - `aegora-booking/lib/booking/` reescrito contra el modelo nuevo y validado
    en `demo` (availability, book, idempotencia, reschedule, cancel, auth).
    Buffers simétricos (slot y citas se amplían por `buffer_before/after`).
  - Despliegue por tenant (opción A, build local en el VPS):
    `provisioning/tenant/provision-booking-access.sh` (token en
    `secrets/booking.env`) + `provisioning/tenant/deploy-booking.sh` (checkout
    en `/opt/aegora/src/aegora-booking` vía deploy key SSH `github-aegora-booking`
    en `/root/.ssh/`, build `aegora-booking:<sha>`, render de
    `templates/tenant-stack/booking/`, deploy, espera `/api/health`).
    Integrado como etapas en `onboard-tenant.sh`; ruta Caddy `${BOOKING_HOST}`
    en `publish-tenant.sh` (condicional a que el contenedor exista).
    `demo-booking` desplegado y healthy.
  - `availability_exceptions.start_at/end_at` pasados a `timestamptz`
    (antes `timestamp` sin zona; ahora consistente con `appointments`).
    Cambio de tipo Directus no se puede por PATCH `/fields` en 12.2: se hizo
    con `ALTER … USING <col> AT TIME ZONE 'Europe/Madrid'` en `demo` + snapshot.
  - `create-tenant.sh` + manifests: sin `booking_<tenant>` (DB/rol/data dir).
    Booking V1 usa `directus_<tenant>`. Se conservan `BOOKING_CONTAINER` y
    `BOOKING_HOST` en `tenant.env` (los leen `deploy-booking.sh` /
    `publish-tenant.sh`). El tenant creado antes del cambio (`demo`)
    conserva su `booking_<tenant>` vacío + refs en `config/tenant.env` y
    `config/backup.manifest.json` hasta limpieza manual.
  - n8n: 26 workflows de dominio de `demo` versionados en `n8n/workflows/`
    (`NN-CATEGORIA-Nombre.json`, export normalizado). Credenciales por tenant
    (`Directus`, `Booking API`) NO en Git — con nombres SIN el tenant, porque
    cada tenant tiene su propia instancia de n8n y n8n re-mapea por nombre al
    importar. Lo que ata un workflow a un tenant va en **tokens** que se
    resuelven al desplegar (ver más abajo).
  - P4: `APPOINTMENT_Availability.json` — sub-workflow que llama
    `GET /api/availability` y devuelve slots compactos. Probado en `demo`.
  - P5: las 3 mutaciones pasan por el Booking API — `03 · Create` →
    `POST /api/book` (contrato nuevo: `service_id`+`start_at`+`contact_id`,
    sin `title`/`end_at`/`status`); `11 · Reschedule` → `POST /api/reschedule`;
    `05 · Update Status` rama `cancelled` → `POST /api/cancel` (resto de
    estados sigue en Directus). `22 · TOOL · Appointment Create` actualizado al
    nuevo contrato. **Probado end-to-end en `demo`**: create + idempotencia +
    slot_conflict, reschedule, cancel.
  - Cerebro de Lucía reconstruido (Dirección A: LLM interpreta → router
    determinista → `Execute Workflow` a los tools versionados):
    `n8n/workflows/AGENT-Lucia-Core.json` (33 nodos) + `n8n/prompts/lucia-core.md`
    + `26 · TOOL · Resolve Service` (`service_query` → `service_id` contra
    Directus, single/multiple/not_found). El LLM nunca inventa UUIDs.
    v1 cubre knowledge/list_availability/create_appointment/create_task;
    reschedule/cancel stub (falta resolver `appointment_id` vía `23`).
    **Probado en `demo`**: `null` (saludo), `list_availability` y
    `create_appointment` end-to-end (Core NLU → `26` → `Construir start_at` →
    `22` → `/api/book` → cita, contacto resuelto por WF17, recurso asignado).
    `reschedule`/`cancel` también validados end-to-end (Core → `23` →
    `Emparejar cita` por `appointment_date`/`appointment_time` → `24`/`25` →
    `/api/reschedule|cancel`), + caminos de ambigüedad y sin-contacto.
    `create_task` validado (Core → `19` → tarea en `tasks`, `priority` enum
    `low|normal|high|urgent`, prefijo de tipo en el título).
    **Contrato del Core congelado** (`n8n/CONTRACT-lucia-core.md`): entrada
    Entry→Core y salida Core→Entry. Todas las ramas terminan en
    `Salida · normalizar` (regla única de `flujo_activo`, `contact_id`
    best-effort, `result` opcional). Es la base sobre la que se construye
    `AGENT-Lucia-Entry` (capa omnicanal — webchat primero, ver "Omnicanal").
    `knowledge` (**KB V1, sin RAG**): fuera pgvector/embeddings. Colección
    Directus `knowledge` (`title`, `body` markdown, `active`, `sort`) — creada
    en `demo` y en `base.yaml` (commit 19af460). La rama la lee entera vía
    `HTTP · Directus knowledge` (filtro `active`, sort `sort`) → `Code · Preparar
    KB` (concat `## title\nbody`) → `AI Agent - Conocimiento` (KB en el system
    message, context-stuffing). Permiso `read` para la policy n8n `c42ccf84`
    añadido por SQL (`directus_permissions` id 20, `permissions` NULL). RAG solo
    si una KB crece de verdad (~>30k tokens). **Probado en `demo`** end-to-end
    (Core → `knowledge` → colección `knowledge` → respuesta del dato correcto).
### Omnicanal (capa de entrada del cerebro) — V1 funcionando en `demo`
- Cadena: `WEBCHAT · Adapter` / `WHATSAPP · Adapter` → `AGENT · Lucía · Entry`
  → `AGENT · Lucía · Core` → tools versionados → Booking API. Validada
  end-to-end por webchat y por WhatsApp real (número de prueba, WABA Cloud
  API — NO Evolution para tenants de pago: viola ToS y arriesga el número
  del cliente). Cada canal es un adapter fino; **Entry y Core no se tocan**
  por canal (`n8n/WHATSAPP.md` documenta el setup de Meta).
  Pendiente de decidir: multi-tenant vía Embedded Signup (cada negocio
  conecta su número bajo su Meta Business y su billing) vs. un WABA propio
  por ahora. Hoy cada tenant con WhatsApp tiene su WABA, dado de alta a mano en los paneles
  de Meta (`dev`, `demo`, `ops` y, desde el 30/nov/2026, `jca`).
- `conversation_sessions` (Directus) guarda SOLO estado operativo; la
  conversación vive en `Postgres Chat Memory` del Core (`n8n_<tenant>`).
  Entry es dueño de `canal` + `session_key`; `sessionID` del Core === `session_key`.
- Rate-limit por `session_key` en Entry (`state.rl`); allowlist de `Origin` en el adapter.
  **Desde el 26/oct/2026 el adapter de webchat limita además por IP** (30 mensajes cada 10 min,
  `429` con un `reply` amable) y sus orígenes son un ajuste de tenant, `WEBCHAT_ORIGENES` (por
  defecto `*`). Hacía falta para ponerlo en `aegora.es`: el límite por conversación no frena a
  quien abre conversaciones nuevas sin fin, y cada mensaje cuesta modelo.
- Widget en `n8n/webchat/` (`widget.js` sin dependencias + `demo.html`).
  `demo.html` está publicada en `https://chat.demo.aegora.es` (16/nov/2026) para mandarla a clientes:
  Caddy monta `n8n/webchat` del checkout del VPS y solo sirve la página, el widget y las maquetas.
  **Maqueta por cliente**: `n8n/webchat/maquetas/<nombre>.html` se sirve en `/<nombre>` sin tocar
  Caddy -- su web copiada en estático con el botón de contacto abriendo a Lucía (`/alcazar`). La
  franja "maqueta de Aegora, no es la web oficial" no se quita: la página es pública. Lo que
  escriban ahí entra en la bandeja de `demo` como cualquier conversación de webchat.

#### Lucía v2 — reescritura del Core en curso (decidida el 15/sep/2026)
El Core v1 (`AGENT-Lucia-Core.json`) llegó a **75 nodos: 4 LLMs, 21 puertas de
routing, 19 ramas de salida, 29 nodos de código** y lleva días con el mismo ciclo:
se arregla un camino y se rompe otro. El diagnóstico NO es "bugs sueltos", son tres
fallos estructurales:
1. El estado de la conversación vive en tres sitios que pueden contradecirse (memoria
   del LLM, `state`, JSON del turno). El prompt pinta `state` como hecho, así que
   cuando `state` no llega el prompt **contradice** a la memoria y el modelo se cree
   el prompt. Todos los bucles han sido esto.
2. El control de flujo depende de juicios del LLM (`ready_to_execute`, `intent` de
   etiqueta única). Cuando el juicio falla, el router hace lo incorrecto y se le
   añade un guard — parche sobre la misma causa.
3. "Qué falta y qué preguntar" está implementado en 4 sitios que derivan entre sí.

Y el coste de mantenimiento: añadir un campo de slot = **6 ediciones coordinadas en 4
ficheros**, con fallo silencioso si te dejas una (pasó: commit 3a525f2).

**v2 = un solo agente con tools.** El LLM entiende, decide qué preguntar y redacta;
las tools tienen todos los hechos y todas las escrituras. Una llamada a tool es la
única forma de que un dato entre en la conversación. Reglas que conservan lo aprendido:
ningún UUID en el contexto del agente, hechos solo de tools, identidad inyectada
server-side (nunca se pregunta el teléfono que da el canal), y las tools responden
qué falta de forma estructurada (`{ok:false, motivo:'varios_servicios', opciones:[…]}`).

**Markdown por canal — hecho.** El agente redacta con markdown y cada canal lo adapta,
en el adapter y nunca en el Core ni en el prompt (el Core produce UN texto):
- WhatsApp (`Code · Preparar envío`): a su dialecto — `**x**` → `*x*`, `__x__` → `_x_`,
  `## t` → `*t*`, `[t](url)` → `t: url`, backticks fuera, viñetas `*`/`+` → `-`.
- Webchat (`widget.js`): se renderiza de verdad (negrita, cursiva, listas, enlaces,
  `code`). Se escapa SIEMPRE antes de inyectar, y los `href` salen de un patrón que solo
  acepta http(s) — el texto del modelo no puede colar etiquetas.
- Voz (futuro): ahí no habrá markdown ni listas; tocará decir dos o tres huecos y ofrecer
  más, como haría una persona por teléfono.
La regla de redacción (huecos en lista, uno por línea) vive en `n8n/prompts/lucia-v2.md`.

Estado: **v2 es el Core por defecto** (`core_version: v2` en el `Config` de Entry) tras
validarlo por webchat en toda la superficie de v1: reservar, conflicto de hueco con
alternativas, listar citas, cancelar con confirmación (y un "no" que no toca nada),
reprogramar, horario y dirección desde la KB, e identidad por teléfono en un canal que no
lo trae. 7 tools (`n8n/workflows/LUCIA-TOOL-*.json`) + prompt (`n8n/prompts/lucia-v2.md`).
**El `.md` manda y el JSON es artefacto**: `python3 n8n/build-prompt.py --write` lo mete en
el `systemMessage` del nodo, y sin `--write` solo avisa si divergen. Antes eran dos copias
de 10.000 caracteres que coincidían por disciplina, y separarse no da ningún error --
simplemente el agente se comporta distinto y no hay nada que mirar.

**v1 sigue importable y sin tocar**: `core_version: v1` en el `Config` de Entry lo devuelve
al router determinista. No borrarlo todavía — es la red de seguridad hasta que v2 acumule
rodaje por WhatsApp, no solo por webchat.

**Un parámetro que el prompt nombra y el nodo tool no expone no da error: se pierde**
(2/oct/2026). `reservar_cita` del Core v2 no ofrecía `empresa` ni `profesional` al modelo
(solo existían en la tool y en el prompt), y `consultar_disponibilidad` tampoco
`profesional`. Efecto: por WhatsApp y webchat **la empresa no se guardaba nunca** -- la tool
la pedía, el cliente la daba, el modelo no tenía dónde ponerla y la tool, que no bloquea por
ella, reservaba sin -- y pedir un profesional concreto se ignoraba. La voz no lo sufría
porque el despachador pasa los argumentos tal cual. Al añadir un campo a una `LUCIA-TOOL-*`,
**se añade también su `$fromAI` en el nodo del Core**: son tres sitios (tool, nodo, prompt)
y el del medio es el que se olvida.

**"Confirma antes de cancelar" vive ahora en la tool, no solo en el prompt.** gpt-4o se la
saltó con la regla escrita. `cancelar_cita` lleva `confirmado`: con `false` localiza la cita
y devuelve `falta_confirmacion` con cuál es, sin tocar nada. Solo un `false` explícito
frena, porque el despachador de voz no manda el campo (allí confirma el prompt de voz).

**Y un `true` no basta: el sí tiene que estar en el mensaje del cliente** (15/oct/2026,
preventivo: no se ha visto pasar). Un agente puede llamar con `false`, recibir
`falta_confirmacion` y volver a llamar con `true` **en el mismo turno**, sin haber preguntado
nada, y la regla que lo impedía vivía solo en el prompt. Ahora `cancelar_cita` recibe el mensaje del turno (`texto_cliente`) y solo acepta
`true` si es un sí corto ("sí", "vale", "de acuerdo", "cancélala"...). Una petición de
cancelar ("cancela la del lunes") NO cuenta como sí: primero se pregunta.

**La memoria del agente también guarda sus errores, y se los cree** (2/oct/2026). En un hilo
de WhatsApp Lucía dijo tres veces "no ofrecemos demo" cuando el servicio aún no existía en
`demo`. Creado ya el servicio, en el mismo hilo contestó dos turnos SIN llamar a ninguna
tool -- "no ofrecemos demo" otra vez, y al "sí" de reservar, lo mismo --, aunque entre medias
`consultar_disponibilidad` le había enseñado la demo con sus plazas. Tres afirmaciones suyas
pesaron más que un resultado de tool. La regla 2 del prompt dice ahora explícitamente que lo
que ella dijo antes no es un dato. Al probar un cambio de catálogo con un número que ya habló
de él, **borrar la memoria de ese hilo** (`n8n_chat_histories`, por `session_id`) o el
resultado no dice nada del cambio.

#### Ajustes de comportamiento por tenant (`CONTACTO_PEDIR_EMPRESA`, 21/sep/2026)
Lo que una gestoría necesita y una peluquería no: **la empresa del cliente**. En una
gestoría a las personas se las conoce por su empresa y una ficha sin ella no sirve; en
otros negocios preguntarla es ruido. Así que es configuración del tenant, no del código:
`CONTACTO_PEDIR_EMPRESA` en `tenant.env`, que `create-tenant.sh` escribe siempre con su
valor por defecto -- **un ajuste que solo existe cuando alguien lo añade a mano no lo
descubre nadie**.

**No hizo falta tocar el router ni inventar una rama**: el prompt ya dice "pide solo lo
que venga en `falta`", así que basta con que `reservar_cita` meta `empresa` en esa lista.
Es el mecanismo de `falta_identidad` haciendo su trabajo, y es la prueba de que v2 se
extiende por las tools y no por el prompt.

Dos decisiones de trato: se pide **junto al nombre y en el mismo mensaje** (son el mismo
hueco, quién eres; partirlo en dos turnos cansa) y **no bloquea la reserva** -- un
particular que viene a la renta no tiene empresa y su cita vale igual.

**Lo de "no bloquea" no era verdad hasta el 14/oct/2026.** `22` no daba de alta sin empresa
si el tenant la pedía, y el cliente no tenía forma de decir que no: cada intento volvía a
pedirla. Ahora "no tengo" viaja como `empresa: "ninguna"` (lo pone el agente, lo entienden
`22` y `LUCIA-TOOL-Tarea`): cuenta como contestada y la ficha queda sin empresa. En
`anotar_tarea` la empresa no bloquea en ningún caso: perder un recado es peor.

**Un ajuste booleano NO puede ser un token normal.** `normalize` sustituye por valor, así
que un token que vale `true` convertiría en token todos los `true` del JSON al exportar.
Va en `AJUSTES_TENANT` de `workflow-tokens.py`, que se resuelve por **nombre de campo** de
un nodo Set -- el mismo mecanismo que los secretos de WhatsApp y por la misma razón. Y a
diferencia de un secreto, siempre se resuelve con un valor por defecto: dejar puesto el
literal `__CONTACTO_PEDIR_EMPRESA__` sería "verdadero" para cualquier comprobación laxa y
un tenant sin configurar acabaría pidiendo la empresa a todo el mundo.

#### Instrucciones por negocio y trato de usted (16/dic/2026, en prueba en `dev`)
El prompt de Lucía es el mismo para todos los tenants, y lo que un negocio quiere que haga en
SUS casos (una asesoría: qué preguntar ante una carta de Hacienda, qué es urgente, a qué área
va cada asunto) no cabe ahí. Tampoco basta la base de conocimiento: `consultar_info` solo se
llama cuando el agente decide preguntar, y una regla de actuación tiene que estar presente
SIEMPRE.
- **`knowledge.uso`**: `info` (por defecto, lo de siempre) o `instrucciones`. Las de
  instrucciones **no** las devuelve `consultar_info`; van al prompt en cada turno, bajo
  «CÓMO TRABAJA ESTE NEGOCIO», por escrito (`Core v2`: `HTTP/Code · Instrucciones del
  negocio`, una consulta más por turno, sin salto de sub-workflow) y por teléfono
  (`VOZ · Llamada entrante` las pasa a Retell en la variable `instrucciones_negocio`). Un
  solo texto para los dos canales, mantenido por Aegora en el panel.
- Las REGLAS del prompt mandan sobre las instrucciones, y "avisar/derivar/registrar" es
  `anotar_tarea`. La única excepción escrita: qué asuntos son `urgent` lo puede decir el
  negocio (si no, solo cuando el cliente dice que es urgente).
- **`TRATO_CLIENTE`** (`AJUSTES_TENANT`): `tu` (por defecto), `usted`, o **`contacto`**: de
  tú a quien ya está en la base de datos y de usted a quien no (decidido para `jca`). Con
  `contacto` el trato **se decide al empezar la conversación y se mantiene** (Entry lo guarda
  en `state.trato`): si Lucía da de alta al cliente a mitad, no cambia de usted a tú en el
  mensaje siguiente. Un hilo de WhatsApp no se cierra nunca, así que **tras 12 h sin mensajes
  cuenta como conversación nueva** y se vuelve a decidir. En voz se decide antes de
  descolgar (variables `trato` y `ayudar`, esta para el «¿En qué puedo {{ayudar}}?» del
  *Welcome Message*). Lo que **sigue
  tuteando**: el aviso de "solo leo texto" del adapter de WhatsApp y las plantillas de Meta.
- Si la consulta de instrucciones falla, el turno sigue sin ellas: falla hacia la Lucía de
  siempre.
- Primer uso: `jca` (`directus/seed/jca-kb.json`, a partir del documento de Arturo).

#### Citas provisionales y casilla «Cliente» (17/dic/2026, en prueba en `dev`)
Pedido por `jca`: hay estudios (auditoría, concursal) que hacen personas que **no están en el
panel** y que Arturo tiene que confirmar. Decidido: esas citas van al recurso de Arturo, el
servicio dice quién atiende, y la cita es **provisional** hasta que alguien la confirme.
- **Provisional = `scheduled` + servicio con `requires_confirmation`.** El Booking API no se
  toca (crea siempre `scheduled`). `reservar_cita` devuelve `solicitada` (no `reservada`) y
  `atiende: null`; `mis_citas` y `reprogramar_cita` marcan `pendiente_confirmar`. El
  despachador de voz NO manda `aegora_cita_confirmada` por una provisional.
- **Lo demás lo hace la base de datos** (`directus/sql/citas-por-confirmar.sql`): al crearla
  Lucía (`source = 'ai'`), una nota «Confirmar cita: …» con `tasks.cita_id`; al salir de
  `scheduled`, la nota se cierra (confirmada -> hecha, otra cosa -> cancelada); al moverla, la
  nota cambia de hora; al pasar a `confirmed`, `appointments.aviso_confirmacion = true`, y
  `AVISO · Cita confirmada` (cada minuto) manda la plantilla y quita la marca ANTES de
  enviar. Triggers y no workflow porque la confirmación es un clic en el panel.
- La nota vence **después del siguiente envío agrupado** (13:00/17:00): una nota creada por
  SQL no pasa por el aviso inmediato de `anotar_tarea`, y el agrupado deja fuera lo que vence
  antes de su hora. Si cambian esas horas, cambian también en el SQL.
- **`contacts.es_cliente`** lo marca el negocio, y es lo que significa YA ES CLIENTE en los
  dos prompts (antes era "está en contactos", y Lucía da de alta a cualquiera que deja una
  nota). Un servicio con **`services.solo_clientes`** solo se reserva a quien la tiene
  (`solo_clientes` si no); `26` devuelve las dos marcas del servicio. El **trato** (tú/usted)
  sigue yendo por estar en contactos.
- Marcador global «Por confirmar» en Citas (`configure-directus-presets.sh`), solo de ahora en
  adelante: una cita pasada ya no se puede confirmar.

#### Patrón clave: lo que el LLM no puede saber, va en `conversation_sessions.state`
Repetidamente ha aparecido el mismo fallo: un hecho que **solo conoce la capa
determinista** (resultado del Booking API, qué cita se localizó, qué servicio se
resolvió) nunca llega a la memoria del LLM, porque se genera *después* de que el
Core clasifique el turno. La solución, aplicada ya varias veces, es persistirlo en
`state` y reinyectarlo como input del Core:

| campo en `state` | para qué | vida |
|---|---|---|
| `contact_phone` | identidad del hilo entre intenciones | indefinida | **(ver aviso abajo: en v2 solo funciona en WhatsApp)** |
| `pending_service_id` | servicio ya resuelto de la reserva en curso | mientras `flujo_activo` |
| `slot_service_query` + `slot_date` + `slot_time` + `slot_daypart` | los datos que el usuario ya ha ido dando (servicio/día/hora/franja) | mientras `flujo_activo` |
| `pending_appointment_id` + `pending_appointment_service_id` | cita localizada en reschedule/cancel (evita re-listar cada turno) | mientras `flujo_activo` |
| `last_appointment_id` | última cita tocada; resuelve referencias implícitas ("mejor pásala al jueves") | indefinida |
| `awaiting_slots_offer` + `alt_slots_date`/`alt_slots_time` | guard: nunca reintentar el hueco que acaba de fallar | 1 turno |
| `awaiting_bulk_confirm` + `bulk_appointment_ids` | cancelación en bloque pendiente de confirmar | 1 turno |

Contrato completo en `n8n/CONTRACT-lucia-core.md`. **Los UUID nunca pasan por el
LLM**: el Core solo emite significado (`service_query`, `confirmation`, ordinales)
y el router resuelve identificadores.

#### Redactor (paso 7)
Todas las ramas producen un **borrador determinista**; `Código · outcome` →
`¿Necesita Redactor?` → `Redactor` (gpt-4o-mini, solo reescribe tono) →
`Salida · normalizar`. Se **salta** el Redactor cuando la operación ya se ejecutó
(`ok && !needs_user_reply`) o el texto ya viene redactado (`_already_styled`):
paraphrasear "cita confirmada" → "cita pendiente" es inaceptable. También se salta
cuando se cita el horario literal de la KB.

#### UX conversacional — validado en `demo` por webchat (14/sep/2026)
Todo lo de abajo está probado conversando, no solo cableado:
- Franjas con convención española (`tarde` desde las 14:00, no mediodía);
  el Core emite `daypart` y n8n filtra los slots.
- Un conflicto de hueco **lista los huecos libres de inmediato**, sin preguntar
  "¿quieres que te los diga?" (al reservar y al reprogramar). Si la hora pedida
  cae fuera de servicio, cita el horario **literal** de la colección `knowledge`
  (nunca interpretado: `availability_rules` es por recurso y no sirve para
  afirmar el horario del negocio; esos mensajes saltan el Redactor).
- Reprogramar lista disponibilidad del servicio de la cita, excluyéndose a sí
  misma (su hora actual aparece libre si se mueve dentro del mismo día).
- Elegir una hora de una lista reserva/reprograma; no vuelve a listar.
- Reserva sin declarar servicio: si el tenant tiene uno solo, se usa; si tiene
  varios, se listan por nombre ("¿Para cuál de estos servicios? …"). Nunca se
  pregunta por datos ya dados.
- Referencias implícitas: "mejor pásala al jueves" tras reservar se refiere a esa
  cita, sin listar nada (`last_appointment_id`).
- Desambiguación por día, hora, ordinal o número, contra **la lista que se
  mostró** (`shown_appointment_ids`), no contra todas las citas del contacto.
- Aviso de privacidad (Art. 13 RGPD) en el primer mensaje de cada sesión:
  intro + enlace a la política. En canales de solo texto (webchat) va
  concatenado al inicio de la respuesta; en WhatsApp va como mensaje
  **interactivo `cta_url`** aparte (texto de enlace personalizado no existe
  en un mensaje de texto normal de WhatsApp; botón limitado a 20 caracteres
  — `Ver política` por defecto, editable en `Config` de Entry). El aviso ya
  saluda, así que la respuesta que va detrás **no vuelve a decir "hola"**: en v1
  se suprime el saludo genérico entero y en v2 (que devuelve siempre `intent: 'v2'`
  y abre con "¡Hola!") `Code · Fusionar resultado` le quita el saludo de la primera
  frase (11/nov/2026). El texto del aviso tiene que decir la verdad: la conversación
  se guarda SIEMPRE (bandeja y memoria), los datos de contacto solo con cita o nota.
- Alta automática de contacto al reservar si no existe en Directus (Art.
  6.1.b RGPD: medida precontractual a petición del propio interesado, no
  hace falta opt-in para esto — un opt-in aparte haría falta solo para
  marketing, que no está construido). `22 · TOOL · Appointment Create`
  intenta `01 · CONTACT · Upsert` con el teléfono conocido del canal cuando
  `17 · CORE · Resolve + Context` no encuentra a nadie; si falta el
  teléfono, el nombre, o ambos, Lucía los pide explícitamente en vez de
  fallar en seco o de inventar el nombre. **El nombre nunca sale del
  nombre de perfil del canal** (el push name de WhatsApp no es una
  identidad fiable ni deseada por la persona para su ficha): solo cuenta
  el que el usuario ha dicho explícitamente en la conversación
  (`Construir start_at` en el Core ya no cae al nombre de canal).
- Cancelación en bloque: plural detectado ("cancela **las** del martes",
  "todas mis citas"), propuesta explícita del conjunto y confirmación;
  un "no" no toca nada. Reprogramar en bloque no se soporta a propósito
  (cada cita necesita su propio hueco).
- Nombrar un día sin citas es un error explícito ("No tienes ninguna cita el
  martes"), nunca un filtro que se ignora — eso llegó a cancelar otra cita.
- Intención `my_appointments` ("¿cuándo es mi próxima cita?").

**Dos bugs encontrados probando por WhatsApp (15/sep/2026), ya corregidos**:
- `Salida · huecos tras conflicto` decidía "no atiendo ese día" comparando la hora
  pedida contra el rango de **huecos libres que quedan** ese día (`primera`/`ultima`
  de los slots), no contra el horario real. Si el día ya estaba parcialmente
  ocupado, el primer hueco libre caía más tarde que la hora pedida aunque esa hora
  sí estuviera dentro de horario → decía "no atiendo a las 10:00" y en la misma
  frase citaba un horario que SÍ incluye las 10:00. Corregido: un único mensaje
  neutro ("no me queda hueco ese día"), verdadero se deba a cierre real o a que
  ya esté todo cogido — no se intenta distinguir ambos casos por huecos libres.
- "horario" es ambiguo en español (horario de atención del negocio vs. huecos
  para reservar) y el propio prompt lo usaba en el título de la regla de
  `list_availability` ("Listar horarios"), sesgando la clasificación: "¿cuál es
  vuestro horario?" se clasificó como `list_availability` en vez de `knowledge`.
  Añadida una regla explícita de desambiguación en ambos prompts
  (`n8n/prompts/lucia-core.md` y el `systemMessage` inline del nodo `AI Agent -
  Core`) — mantenerlos en paralelo si se vuelve a tocar.

Pendiente de confirmar: un aviso de privacidad (botón CTA-url) y la respuesta
real llegaron en orden invertido en WhatsApp en una prueba — probablemente
Meta no garantiza el orden de entrega entre dos envíos consecutivos de tipos
distintos aunque n8n los mande en orden. Mitigación aplicada (no confirmada
en real): `batching` (`batchSize: 1`, `batchInterval: 1200`ms) en
`HTTP · WhatsApp sendText` de `WHATSAPP-Adapter.json`, para dar margen al
primer mensaje antes de mandar el segundo.
**Y NO cuesta latencia** (medido 22/sep/2026, porque parecía que sí): el nodo lleva la
guarda `itemIndex > 0` antes del `sleep`, así que con un solo mensaje no espera. Los datos
lo confirman sin depender del código: adapter menos Entry da ~950 ms en los turnos de un
mensaje y ~1320 en los de dos, y una espera antes del primero pondría TODOS por encima de
1200. Ese ~1 s de base es firma + clasificación + el viaje a `graph.facebook.com`, y no
hay nada que recortar ahí.

**Desde el 1/oct/2026 Meta cobra los mensajes de servicio** (los de texto libre dentro de
la ventana de 24 h, gratis desde nov/2024) **y las plantillas de utilidad aunque la ventana
esté abierta**. Cada número de teléfono tiene **1.000 mensajes de servicio gratis al mes**,
que no se acumulan. Comprobado en la documentación de precios de Meta el 20/oct/2026; la
tarifa por país está en su tabla de precios, no en esa página. Consecuencias para nosotros:
- **Un turno de Lucía es UN mensaje**, y eso ya era así por diseño (el Core produce un único
  texto). Lo que añade mensajes: el aviso de privacidad (uno por sesión), las respuestas
  del gestor en un relevo y las plantillas (confirmación de voz, resumen diario de las 8:00).
- No partir una respuesta en varios envíos: ahora cada trozo se paga.
- Un negocio pequeño cabe probablemente en los 1.000 gratis; `demo` y `dev` comparten
  número de pruebas y suman entre los dos. Se mide contando los salientes de
  `conversation_messages` por mes.

**"Escribiendo…" en WhatsApp (25/sep/2026).** `WHATSAPP · Escribiendo` manda a Meta
`status: read` + `typing_indicator` con el `wamid` del mensaje entrante; Meta lo quita solo al
llegar la respuesta o a los 25 s. El adapter lo dispara **sin esperar** y colocado **por
encima de Entry en el lienzo** -- con `executionOrder: v1` las ramas de una misma salida
corren de arriba abajo --, así que sale antes de que Entry empiece y no le suma latencia.
**Solo con la sesión en `auto`**: en `humano` el indicador prometería una respuesta que puede
tardar una hora, y además marcaría como leído algo que ninguna persona ha leído.

**Audios de WhatsApp (7/oct/2026).** Un mensaje `audio` ya no recibe el "solo puedo leer
texto": el adapter contesta 200 a Meta al momento (transcribir tarda segundos y Meta reenvía
si no contestas), enseña "escribiendo…" y `WHATSAPP · Transcribir audio` lo descarga de Graph
(URL temporal + el mismo token de WhatsApp) y lo pasa por `gpt-4o-mini-transcribe` en
español, con la credencial `OpenAI account` que ya existía. El texto entra a Entry como un
mensaje normal **con 🎤 delante**: el gestor ve en la bandeja que es lo que entendimos y no
lo que dijo, y el prompt (sección AUDIOS) le dice a Lucía que confirme horas, números y
nombres dudosos. Si no se entiende, se pide por escrito -- nunca se le pasa a Lucía un texto
vacío. Trampa que ya está resuelta en `Code · Nombre del fichero`: OpenAI deduce el formato
por la EXTENSIÓN y la URL de Meta no la trae, así que sin renombrar a `audio.ogg` contesta
"Unrecognized file format" a una nota de voz válida.

**Documentos, fotos y vídeos de WhatsApp: se guardan y Lucía deja la nota (18/dic/2026, en
prueba en `dev`).** Decidido con `jca`: sus clientes ya mandan así la documentación y pedir
que la manden por correo era fricción. Descartado reenviarlos al WhatsApp del empleado (el
mismo motivo por el que no se le manda el teléfono del cliente).

    adapter (tipo `adjunto`) -> `WHATSAPP · Adjunto`
      -> fila en `documentos_recibidos` (`subiendo`) -> descarga de Meta -> /files del panel
      -> `guardado` (o `fallido` con el motivo: > 20 MB, Meta no lo da...)
      -> espera 8 s -> ¿soy el último de la tanda y no queda ninguno subiendo?
         sí -> `procesado` + `DOCUMENTOS · Copia por correo` (sin esperar)
               + UN mensaje a Lucía: «📎 [Ha enviado 3 archivos: ...] pie»
         no -> acaba sin contestar
      Lucía -> `anotar_tarea` (review_doc, sin plazo, `para_quien` si nombró a alguien)
            -> la tool engancha a la nota los documentos sin nota de esa conversación (24 h)

- **La tanda la resuelve la propia tabla, sin estado aparte**: cinco fotos son cinco
  ejecuciones; la fila se crea ANTES de descargar, así que mientras uno sube los demás lo
  ven y callan. Avisa la del archivo que terminó el último. `wamid` es único: un reintento
  de Meta choca al registrar y se para.
- **Un texto que llega mientras se guarda la tanda va con ella** (adaptador, `¿Tanda de
  archivos abierta?`): si hay archivos sin procesar de esa conversación de hace menos de
  2 min, el texto se añade al pie del último y no es un turno de Lucía. Si fuera un turno,
  contestaba dos veces y a veces cruzaba datos (el 📎 empezaba antes de que el texto llegara
  a su memoria). Un texto que llega ANTES que los archivos sí es un turno: el prompt le dice
  que no anote nada hasta el 📎.
- Acuse de Lucía: «se lo paso a Arturo» solo si la nota quedó asignada a él; si no, «se lo
  envío al equipo». Para saber que «pásaselo a Juan» habla de alguien de la casa, el prompt
  lleva cada turno **EQUIPO DEL NEGOCIO** (nombres de los empleados activos, `HTTP · Equipo`
  del Core v2). Sin eso, con un cliente que se llamaba como un empleado, Lucía entendía que
  había que mandarle el documento al propio cliente.
- Con el hilo en `humano` o en silencio, se guarda y se anota en la bandeja (Entry), pero
  Lucía no contesta ni deja nota; la copia por correo sale igual.
- **Copia por correo** a `DOCUMENTOS_EMAIL` (`AJUSTES_TENANT`, vacío = sin copia), con los
  archivos adjuntos hasta ~18 MB y el resto como enlace al panel. Sale por la API de subida
  de Gmail (`upload/.../messages/send`, `message/rfc822`): la de JSON no admite adjuntos
  grandes. Va con `saveDataSuccessExecution: none` (cada ejecución lleva los archivos en
  base64).
- **Se borran a los 60 días** (`DOCUMENTOS · Limpieza`, cada noche a las 4:30): filas y
  archivos. Siguen en los backups de restic lo que dure su retención.
- El gestor solo lee `documentos_recibidos` (menú «Documentos recibidos» y la lista
  «Documentos del cliente» dentro de cada nota). Cada fila lleva un botón **Descargar**
  (campo `descargar`, display `field-actions`): un enlace RELATIVO `/assets/<id>?download`
  que pone un trigger (`directus/sql/documentos-descargar.sql`), así que se abre con la
  sesión del panel y no necesita el dominio del tenant. Dentro de la nota, «Documentos del
  cliente» es una tabla (`list-o2m` con `layout: table`) con el mismo botón.
- **Rezagados**: una foto de un álbum que llega cuando la tanda ya se avisó (hace < 3 min)
  no despierta a Lucía otra vez (salía una segunda confirmación y una nota vacía): va a la
  nota de la tanda anterior. Solo si trae texto se le pasa. n8n tiene `delete` sobre ella y sobre
  `directus_files` solo para la limpieza.
- En webchat no se pueden adjuntar archivos: Lucía dice que lo manden por WhatsApp o por
  correo. Por teléfono, que lo manden por WhatsApp.

**Insertar un nodo en una cadena cambia `$json` para todo lo que va detrás**, y el fallo
sale lejos del cambio. Pasó **cuatro veces el 21/sep/2026**: el gestor de memoria delante
de `Salida relevo humano`, el guardado de mensajes delante de `Salida Entry`, la consulta
de quién atiende delante de `Code · Salida`, y el resolutor de profesional delante de
`Expandir días` -- este último con un comentario en el propio nodo que avisaba de que
`$json` era la salida del nodo anterior. **Un nodo que necesita la salida de OTRO nodo
concreto se la pide por nombre (`$('Nombre').first().json`), no por `$json`.** Es una línea
más y deja de importar quién vaya delante. Se audita rápido: buscar los nodos que usan
`$json` a pelo y mirar quién es su predecesor.

**Lección de la sesión de depuración** (vale para cualquier rama nueva): casi
todos los bugs fueron de estos tipos, y conviene revisarlos antes de dar algo por
bueno:
1. Un hecho que solo conoce la capa determinista no llega a la memoria del LLM
   → hay que persistirlo en `state` (tabla de arriba).
2. Un filtro "tolerante" (`if (hayResultados) aplica`) que ante 0 coincidencias
   se ignora en silencio y deja actuar sobre lo que no era.
3. **Un bloque de contexto que miente es peor que no tenerlo.** El prompt
   enseñaba `fecha: null · servicio: null` en cada turno porque Entry no enviaba
   esos campos; el LLM se creyó el contexto antes que su propia memoria y la
   conversación entró en bucle (servicio → día → servicio…). Si un campo aparece
   en el bloque CONTEXTO, Entry TIENE que enviarlo de verdad.
4. **El router no debe repetir al usuario una pregunta cuya respuesta ya tiene.**
   `Salida · respuesta directa` relevaba tal cual el `reply_to_user` del LLM,
   incluida una pregunta por el servicio que el router ya tenía resuelto, o por
   el teléfono que WhatsApp manda en cada mensaje. Ahora descarta esas preguntas
   y pide lo que falta de verdad.
5. **Una decisión que el router puede tomar con datos no se delega al LLM.**
   `ready_to_execute` (juicio del modelo) era la única puerta de entrada a
   reservar, y fallaba pidiendo datos ya conocidos. Ahora `¿Reserva lista?`
   entra también si hay día + hora + (teléfono o nombre), y `¿Lista lista?` con
   solo tener el día. Entrar "de más" es seguro: `Construir start_at` revalida y
   `Salida · pedir datos reserva` pide exactamente lo que falte.

- **PARA EL 8/OCT/2026 -- desplegar el `.ics` en `dev`** (construido el 7/oct, commit
  `ded99c9`; sin aplicar todavía). En orden:
  1. Despublicar `CALENDARIO · Outlook` en el n8n de `dev` (sigue activo de la prueba de
     Graph y reintenta el 401; está aparcado en `n8n/aparcados/`).
  2. `apply-schema.sh --tenant dev` (PLAN: dos campos nuevos en `employees`,
     `sincronizar_calendario` y `calendar_sync` ocultos, `sync-calendario-ics.sql`) ->
     `--apply` -> reinicio -> `configure-directus-views`, `-ui`, `spanish-ui`, `n8n-service`.
  3. `render-workflows.sh --tenant dev --only CALENDARIO-ICS` (PLAN: comprobar que
     `__WEBHOOK_PUBLIC_URL__` sale `https://lucia.<dominio de dev>`) -> `--apply`.
  4. Probar: a los ~5 min aparece "Enlace del calendario" en el empleado; `curl` del enlace
     empieza por `BEGIN:VCALENDAR`; suscribirse desde Outlook / Google / iPhone; reservar,
     mover y anular una cita y verla cambiar (iPhone en minutos; Outlook y Google, horas).
  Después, el mismo camino a `demo` (esquema completo + render completo) y avisar al cliente
  de `jcaaudiconsult.com` (correo IMAP propio) de que su opción es esta y del retraso.

- Pendiente omnicanal / cerebro:
  - **WhatsApp**: `WHATSAPP-Adapter.json` en producción en `demo` (verificación
    de webhook, firma `X-Hub-Signature-256`, dedup por `wamid`, aviso de
    privacidad como CTA-url, alta automática de contacto) — validado con
    conversación real de principio a fin, incluida una reserva desde un
    número que no existía todavía en Directus. El nodo `Config` del
    adapter ya **no** se reescribe a mano tras cada import: lo rellena
    `render-workflows.sh` desde `secrets/whatsapp.env`, y el plan avisa si no
    los encuentra en vez de importar un adapter roto en silencio. Sigue
    pendiente decidir Embedded Signup multi-tenant (ver arriba).
    **La firma del webhook se verifica de verdad desde el 18/sep/2026.**
    `X-Hub-Signature-256` se valida con el nodo `Crypto` de n8n y
    `require_signature` está en `true`, así que una petición sin firma válida se
    descarta. Antes no se comprobaba: el webhook es público y cualquiera podía
    falsificar un evento de Meta y hacer que Lucía actuara como cualquier número
    -- reservar o cancelar citas de terceros.
    Estaban apiladas **cuatro** causas independientes, y ninguna se veía porque
    el veredicto de la firma no salía ni en los logs ni en la ejecución: faltaba
    `WHATSAPP_APP_SECRET` (y el campo tenía un token `EAA…` en su lugar), el
    cuerpo crudo se perdía en el nodo Set intermedio, `require('crypto')` está
    prohibido en el sandbox, y tampoco hay Web Crypto. **Lección: una comprobación
    de seguridad que no se puede observar no está funcionando, se está
    acumulando.** Al hacerla visible, las cuatro cayeron en dos horas.
  - **Personalizar con el nombre del contacto** (no prioritario): "Paco, a las
    8:00 no atendemos ese día…". El nombre lo resuelven los tools pero no vuelve
    al texto de las `Salida ·` — mismo patrón: tendría que viajar en el outcome.
  - `SESSION · Cleanup`: el permiso `delete` ya lo declara
    `configure-n8n-service.sh`; queda probarlo y activarlo.
  - Probar el widget en navegador contra el host público del n8n de `demo`.
  - ~~Crear `ops`~~ — **hecho (22/oct/2026)**, con el orden de jca y siete credenciales (la
    séptima es `Google Calendar`, conectada con `equipo@aegora.es`).
  - Migrar build A → imagen en GHCR (CI en `aegora-booking`).
  - **Límites de recursos en las plantillas: puestos (13/oct/2026)**, fijos en los tres
    `compose.yml.tpl` y con el porqué de cada número al lado: n8n 1536m / 2 CPU, Directus
    768m / 1 CPU (no 512: apply-schema y snapshot-schema ejecutan el CLI dentro del mismo
    contenedor y cuentan en el mismo límite), booking 384m / 1 CPU. `memswap_limit` igual
    que `mem_limit` porque no hay swap. Son techos, no reservas: cuatro tenants llenos a la
    vez serían ~10,6 GiB de 15. Llegan a los tenants ya creados con
    `render-tenant-config.sh` + **recrear** (`up -d --force-recreate`, no `restart`); un
    tenant nuevo nace con ellos. Se comprueba con
    `docker inspect <contenedor> --format '{{.HostConfig.Memory}}'` (bytes; 0 = sin límite).
    Si un tenant concreto necesitara más, entonces se convierten en variables de
    `tenant.env`; hasta que pase, una sola cifra para todos.
  - **Medir la latencia del agente con `--concurrency 1`**
    (`scripts/loadtest/webchat-load.sh --tenant demo --concurrency 1 --rounds 5`).
    Con 5 conversaciones simultáneas el p50 ya es de 7 s, y hace falta saber
    cuánto de eso es la cadena LLM -> tool -> LLM y cuánto encolamiento. Si es
    lo primero, es un asunto de producto: son 7 segundos que el cliente espera.
  - ~~Ejecutar `render-tenant-config.sh --apply` en `demo` y `dev`~~ — **hecho (21/sep/2026)**.
    Los dos tienen ya el manifiesto con `secrets/restic.env` y la `WEBHOOK_URL` buena;
    verificado en el entorno del contenedor y con un WhatsApp real en `demo`.

## El snapshot va SIEMPRE al final de la cadena (21/sep/2026)
`base.yaml` lleva la forma **cruda** del esquema; la capa de interfaz la ponen
`configure-directus-views.sh` (visibilidad en el menú, orden y ancho de campos,
`display_template`) y `configure-directus-ui.sh` (displays propios). Las dos fuentes
discrepan por diseño, así que **el orden importa y no es opcional**:

    apply-schema --apply  ->  configure-directus-views  ->  configure-directus-ui
                          ->  configure-spanish-ui      ->  snapshot-schema

Capturar el snapshot ANTES de los `configure-*` mete el estado crudo en Git, y el
siguiente `apply-schema` de cualquiera vuelve a esconder del menú lo que el script de
vistas había puesto. Pasó dos veces el mismo día: con `service_resources` (venía de un
commit de septiembre) y con `conversation_sessions` (capturado a las 05:04, con las
vistas configuradas a las 07:2x). El síntoma es siempre el mismo: un dry-run que
propone `Set hidden to true` sobre algo que quieres ver.

**`apply-schema.sh` NO ejecuta los `configure-*`** aunque su ayuda lo afirmara hasta
hoy. Ahora los nombra al terminar, pero sigue sin ejecutarlos: aplicar el esquema y
parar ahí deja el tenant sin la capa de interfaz.

**Excepción, desde el 25/nov/2026: los displays de nuestras extensiones los guarda y
los devuelve el propio `apply-schema.sh`** (los lee de `directus_fields` antes de aplicar
y los repone por SQL donde el esquema los dejó a null). Se olvidó `configure-directus-ui`
en la cadena de `dev` y `ops` y la lista de contactos volvió a enseñar
`["835f1421-…"]` donde iba el teléfono -- por segunda vez. Un paso que hay que recordar
en cada despliegue acaba olvidándose; lo que solo deshace el propio script, lo arregla el
propio script. `configure-directus-ui.sh` sigue haciendo falta en un tenant que aún no
tenía esos displays.

**Y con una COLECCIÓN nueva, el reinicio va también EN MEDIO** (23/sep/2026, promocionando
`call_notes` a `demo`). Los `configure-*` hablan por la API, y la API valida contra el
esquema que Directus tiene **en memoria**: con un único reinicio al final, todo lo que
corre antes se encuentra un Directus que aún no conoce la colección. El síntoma llegó
tarde y disfrazado -- n8n devolviendo `403 "no tienes permiso o no existe"` sobre
`call_notes` en una llamada real, no un error durante el despliegue.

    apply-schema --apply  ->  reinicio  ->  configure-*  ->  reinicio

Son dos cachés distintas: la primera es el esquema, la segunda los permisos.

**Y esperar es esperar, no dormir.** Un `sleep 20` entre el reinicio y el script siguiente
falla con `ECONNREFUSED 127.0.0.1:8055` en cuanto Directus tarda 21. Los scripts ya traían
`esperar_api()` (sondea `/server/ping`, que en 12.2.0 es el bueno), pero **tres de ellos la
definían sin llamarla al empezar**: `configure-tenant-role.sh` solo la usaba al final, para
proteger al SIGUIENTE de la cadena, nunca a sí mismo. Dead code con aspecto de salvaguarda,
que es la peor clase: leer el fichero te convence de que está cubierto. Corregido en los
cuatro que faltaban; `configure-directus-ui.sh` además exigía `healthy` y abortaba, ahora
espera.

Y una trampa al corregirlo, que costó otra pasada: la función se insertó **dentro del
cuerpo de `fail()`**, porque el ancla era la línea `fail() {` y en esos ficheros abre un
bloque multilínea. Resultado: `esperar_api` solo existía si se llamaba a `fail`, y el
script murió con `command not found` **teniendo la definición a columna 0 y pasando
`bash -n`**. Dos lecciones: `bash -n` valida sintaxis, NO ámbito -- una función dentro de
otra es sintácticamente correcta --, y comprobar la definición con `grep '^nombre()'`
tampoco sirve, porque la indentación no dice nada del anidamiento. Lo que sí sirve es
contar llaves hasta ese punto, o mirar si cae dentro del cuerpo de otra función.

**Y desde el 25/sep/2026 la espera es UNA sola: `scripts/lib/esperar-contenedor.sh`**
(`esperar_healthy` / `reiniciar_y_esperar`). Cada script traía la suya y medían cosas
distintas: unos sondeaban `/server/ping`, otros exigían `healthy` de Docker sin esperar.
Son **dos relojes**: la API contesta a los ~24 s de un reinicio, pero el healthcheck de
Docker solo pasa a `healthy` en su siguiente sondeo (cada 15 s). `configure-tenant-role.sh`
esperó al ping, `configure-n8n-service.sh` exigió `healthy` y la cadena murió con
`Directus no está healthy: starting` con un Directus que ya respondía. Ahora todos esperan a
lo más estricto de los dos, en el mismo sitio; `starting`/`unhealthy` son de paso y solo
`exited`/`dead`/inexistente abortan. La usan todos los scripts de `directus/`, los de
`n8n/` que hablan con el contenedor, `publish-tenant.sh` y `restore-tenant.sh` (que tenía un
`sleep 20` y daba por bueno `starting`). `deploy-tenant.sh`, `deploy-booking.sh` y
`onboard-tenant.sh` ya esperaban `healthy` con su propia función y se dejaron.
**Un script nuevo que hable con un contenedor la usa al empezar; uno que reinicie usa
`reiniciar_y_esperar`.** Nada de `docker restart` suelto ni de `sleep`.

**Y "healthy" no quiere decir "aguanta la carga"** (27/nov/2026, `jca`). Recién reiniciado,
`configure-spanish-ui` (cientos de peticiones seguidas) recibió `503 Service "api" is
unavailable. Under pressure`: es el limitador de carga de Directus, que rechaza la petición
antes de procesarla. Los scripts de `directus/` reintentan ya cualquier 503 (hasta 6 veces,
de 2 a 12 s) con un envoltorio de `fetch` al principio de cada bloque `node`. Un bloque
`node` nuevo que hable con Directus lo copia.

Detalle menor que hace dudar de un apply correcto: **el resumen del dry-run no imprime
las altas dentro de un array**, solo las modificaciones. Al añadir un valor a un
`choices` se ven los índices que se desplazan pero no el nuevo, y parece que se pierde
el último. Se comprueba en la BD (`SELECT options FROM directus_fields WHERE ...`).

## Las conversaciones se leen y se contestan desde Directus (21/sep/2026)
La objeción que sale en cada venta: al pasar a WABA el negocio **pierde la app de
WhatsApp** y pregunta enseguida dónde va a ver y contestar sus conversaciones. Hasta
hoy la respuesta no existía -- la conversación vivía en el `Postgres Chat Memory` del
Core, dentro de `n8n_<tenant>`, en formato interno y en otra base de datos.

`conversation_messages` (una fila por mensaje, cualquier canal) + dos campos en
`conversation_sessions` (`modo`, `ventana_hasta`). Decisiones que importan:
- **`direccion` y `autor` son ejes distintos.** Un saliente puede ser de Lucía o de una
  persona, y eso es lo que hace legible un relevo.
- **Se guarda lo que el canal ENTREGA**, no el `reply_to_user` combinado de v1, que no
  lo recibe nadie tal cual: el aviso de privacidad va como mensaje propio (CTA-url en
  WhatsApp, pintado por el widget en webchat) y `core_reply` es la respuesta. Guardar
  el combinado le enseñaba al gestor un mensaje que el cliente nunca vio así.
- **El `contact_id` de la sesión se rellena solo**, y lo hace **Entry llamando a
  `17 · CORE · Resolve Context`** -- el mismo resolutor que usan las tools, así que no
  pueden discrepar sobre quién es el contacto.
  **Y aquí hay una lección que vale para todo el Core v2: dentro de un agente,
  `$(tool).first().json` NO devuelve el JSON del sub-workflow.** El primer intento fue
  hacer que las tools devolvieran `contact_id` y que `Code · Salida v2` lo recogiera como
  recoge `telefono_usado` -- y se comprobó en la ejecución que llegan **los dos a `null`**.
  Consecuencia que conviene saber: **`state.contact_phone` solo funciona en WhatsApp**,
  donde el teléfono lo da el canal (`_known_phone`). En webchat el número lo teclea el
  cliente, solo lo ve la tool, y por esa vía no vuelve: Lucía lo volverá a pedir en cada
  intención nueva. El arreglo, cuando toque, no es tocar `Code · Salida v2` sino que **la
  propia tool escriba en `conversation_sessions`** -- tiene el `session_key`, así que no
  necesita el canal de vuelta.
  El Core v2 devolvía además `contact_id: null` fijo, así que la sesión se quedaba sin
  contacto **siempre** -- no solo cuando se creaba
  durante la conversación, también con un cliente que ya existía. Tres consecuencias que
  parecían independientes y eran la misma: columna Contacto vacía en la bandeja,
  `conversation_messages.contact_id` siempre nulo, y **el panel de "citas de este contacto"
  de la interfaz sin activarse nunca** -- justo lo que existe para que el gestor no prometa
  una cita que no ha creado. Ahora `22` devuelve el contacto que resolvió o creó, la tool
  lo pasa y `Code · Salida v2` lo recoge igual que `telefono_usado`. No lo ve el modelo.
- **Entry solo LEE `modo`.** Si lo escribiera, cada turno devolvería la sesión a `auto`
  y un relevo duraría un mensaje.
- **El relevo es de WhatsApp.** En webchat no hay forma de empujarle nada a un
  navegador cerrado: callar a Lucía ahí deja al cliente en un chat muerto.
- **`ventana_hasta` se enseña porque la ventana de 24h aplica también al humano.** Un
  gestor que no la ve escribe, falla, y no vuelve.
- El gestor tiene `create` sobre los mensajes y **nunca `update` ni `delete`**: un
  historial que se puede editar deja de ser un registro de lo que pasó.
- **«Última modificación» de una conversación es su último mensaje** (22/dic/2026). Directus
  solo rellena `updated_at` al MODIFICAR por la API, nunca al crear, y las sesiones de voz se
  crean una vez y no se tocan: salían todas con «--». Lo pone la base de datos
  (`directus/sql/conversaciones-ultima-actividad.sql`): al crear, su `created_at`; con cada
  mensaje nuevo, la hora del mensaje.

`HUMANO · Enviar pendientes` recoge los `pendiente` cada 10 s. **Se reserva las filas
poniéndolas en `enviando` con un update-by-query antes de enviar**: sin esa reserva,
dos pasadas solapadas del temporizador mandan el mismo mensaje dos veces a una persona
real. Un envío fallido **no se reintenta solo** -- reintentar a ciegas contra WhatsApp
es como se manda cuatro veces lo mismo. Y va con `saveDataSuccessExecution: none`, que es
lo que permite sondear rápido: una pasada que no encuentra nada no deja rastro, así que el
límite de 10.000 del pruning deja de ser la restricción y el intervalo lo decide la
latencia que quieres, no la contabilidad. (A 30 s lo elegía la contabilidad: 2.880
ejecuciones diarias se habrían comido ese límite en tres días, desalojando las de
conversaciones, que son las que sirven para depurar.)

**Escribir a un contacto por WhatsApp aunque no nos haya escrito (12/nov/2026, en prueba
en `dev`).** Tras una llamada no hay hilo y la ventana de 24 h está cerrada. Dos piezas:
- **Botón "Escribir por WhatsApp" en la ficha del contacto** (campo de presentación
  `contacts.whatsapp`, extensión `directus-extension-aegora-whatsapp-start`): abre su hilo
  `whatsapp:<tel>` o lo crea **en `modo: auto`**. Se pensó en `humano` y se descartó: en
  `humano` nadie se entera de que el cliente ha contestado hasta abrir el panel (no hay
  aviso). En `auto` contesta Lucía al momento, con la plantilla en su memoria, y lo que no
  resuelva acaba en una tarea, que avisa al equipo por WhatsApp. El gestor tiene `create`
  sobre `conversation_sessions` para esto.
- **Modo "Plantilla" en la caja de respuesta de la bandeja**, por defecto con la ventana
  cerrada: el gestor elige una plantilla del catálogo (las que llevan `gestor` en
  `n8n/whatsapp-templates.json`, entre ellas `aegora_tras_llamada` con texto libre), la cita
  si hace falta, y ve la vista previa. La fila lleva `plantilla` y `plantilla_parametros`
  (columnas nuevas de `conversation_messages`) y `HUMANO · Enviar pendientes` la manda como
  plantilla sin mirar la ventana.
- **Al enviar (mensaje o plantilla), la bandeja guarda antes el «Modo» que se ve** en el
  formulario (16/nov/2026). Enviar es inmediato y el modo solo llegaba a la base al pulsar
  Guardar: con «Lo lleva una persona» elegido y sin guardar, el contestador automático del
  cliente respondió en el mismo segundo y le contestó Lucía, aviso de privacidad incluido.
- **El catálogo se compila dentro de la extensión de la bandeja**: tocar
  `whatsapp-templates.json` sin `npm run build` en esa extensión deja la lista vieja en el panel.

**Por eso el chat NO necesita Flows de Directus.** Se recurrió a ellos dos veces y las dos
hubo algo mejor: cancelar las citas al borrar un contacto es un trigger (cubre más, es
atómico y viaja en el dump), y el empujón para que el gestor no espere se resolvió bajando
el sondeo. Los flows no entran en `schema snapshot` y necesitarían provisioning propio; si
algún día hacen falta, que sea por un caso que de verdad no se pueda resolver de otra
forma.

**Los turnos del relevo entran en la memoria del Core** (`Chat Memory Manager`, misma
tabla y misma clave de sesión que el Core, o se escribiría en un historial que el agente
no lee). Entry anota el mensaje del cliente al entrar en la rama de relevo y el enviador
anota la respuesta del gestor cuando el envío sale de verdad: en tiempo real, así el
orden cronológico sale solo y no hay que detectar la transición ni ponerse al día.

La respuesta del gestor se guarda como mensaje `ai` **con el texto tal cual y sin marca
dentro**. La memoria tiene que contener lo que el cliente recibió; meter una anotación
nuestra ahí es el mismo error que guardar el texto combinado de v1, y el modelo se lo
repetiría al cliente.

**Para qué sirve esa memoria y para qué NO.** Sirve para la continuidad -- quién es, de
qué se está hablando, qué ya ha dicho. **No** para hechos: citas, huecos y precios salen
siempre de una herramienta (regla 2 de `lucia-v2.md`). Probado en `dev`: tras un relevo,
Lucía no vuelve a pedir el nombre ni el día y llama a `consultar_disponibilidad` para lo
demás. Si contestara una hora de memoria sería un FALLO, no un acierto: estaría
confirmando una cita que puede no existir.

**Agujero abierto que la memoria no tapa: el gestor puede decir "ya está apuntada" sin
apuntarla.** Es texto libre de una persona y el sistema no se entera. No es problema del
agente sino de la interfaz: **la bandeja tiene que enseñar las citas del contacto al lado
del hilo** (la sesión ya tiene `contact_id`), para que el gestor vea si existe o la cree
mientras contesta. Va con la extensión de Directus.

Queda avisar a Lucía de que ahí habló otra persona, y el aviso correcto **no** es "lo que
se dijera vale" sino *"no está necesariamente reflejado en el sistema: comprueba con tus
herramientas antes de confirmar nada"*.

**Dos trampas que costaron la tarde y volverán:**
- **Una lista explícita de `fields` convierte una columna nueva en un valor por defecto,
  sin error.** `HTTP · Cargar sesión` no pedía `modo`, así que llegaba `undefined`,
  caía a `auto` y el relevo no se activaba nunca sin nada anómalo que mirar.
- **La vista por defecto de una colección nueva no enseña lo importante.** Directus
  elige las primeras columnas y el texto del mensaje se quedaba fuera: una lista de
  mensajes sin mensajes. Las columnas se fijan en `configure-directus-presets.sh`.

## Coexistencia: la app de WhatsApp Business en el móvil Y la API, a la vez (24/nov/2026)
**Funciona, y sin ser Tech Provider ni pasar por un BSP ni por ningún tercero.** Probado en
`ops` con el número de Aegora: la app de WhatsApp Business sigue activa en el móvil y, a la
vez, los mensajes entran por la Cloud API a n8n y Lucía contesta. Lo montó el usuario en los
paneles de Meta, así:
1. Vincular el número de WhatsApp Business (el que usa la app del móvil) al **portfolio
   comercial** (Business Manager) de Aegora.
2. En developers.facebook.com, en la **app de Meta** del tenant -> WhatsApp, **añadir ese
   número**.
3. `secrets/whatsapp.env` con el `phone_number_id` nuevo y **render completo** del tenant.
   Sin el render el adapter descarta todo con `phone_number_id ajeno: <id>`, firma válida.

**Lo que NO hay que volver a creerse.** La documentación de Meta y las guías de terceros
presentan la coexistencia como cosa de Solution Partners / Tech Providers, vía Embedded
Signup (`featureType: whatsapp_business_app_onboarding`), y así se analizó aquí antes de
probarlo: que hacía falta ser Tech Provider, o entrar por un BSP como 360dialog, o que
GoHighLevel era la vía. **Para un número en nuestro propio portfolio y nuestra propia app no
hizo falta nada de eso.** Ese requisito es para dar de alta números de OTROS negocios desde
nuestra app. Cuando toque con un cliente, se prueba primero y no se da por bueno lo que
digan esas guías.

**Con un cliente, decidido con `jca` (30/nov/2026): todo va en SU casa.** Su número en **su
portfolio comercial**, con **su método de pago** (los mensajes a Meta los paga él) y **su
propia app de Meta** para el webhook. Aegora no pone nada suyo en medio: si el cliente se va,
se lleva el número sin migraciones, y el coste de Meta no pasa por nuestra factura. Lo que
queda en nuestro lado son los secretos en `secrets/whatsapp.env` del tenant.

### Lucía calla 10 minutos cuando alguien contesta desde el móvil (24/nov/2026, sin probar)
Lo que alguien del negocio escribe desde la app le llega a la API como **eco** (campo
`smb_message_echoes`, array `value.message_echoes`, `from` = nuestro número, `to` = el
cliente). Hay que **suscribir ese campo** en la app de Meta (WhatsApp -> Configuración ->
campos del webhook); sin él no llega nada y Lucía contesta encima de la persona.

    adapter (tipo `eco`) -> `WHATSAPP · Eco del móvil`
      -> conversation_sessions.silencio_hasta = ahora + 10 min (la crea si no existe)
      -> conversation_messages (saliente, autor `humano`)
      -> memoria del Core como `ai` (solo texto, tal cual lo recibió el cliente)

- **Entry trata `silencio_hasta` en el futuro igual que `modo: humano`**: registra el
  mensaje del cliente y no contesta. **No toca `modo`** (es del gestor), así que pasado el
  plazo Lucía vuelve sola y nadie tiene que acordarse de devolverle el hilo. Cada eco alarga
  el plazo. Si el gestor vacía el campo en el panel, Lucía vuelve en el acto.
- También callan "escribiendo…" y el aviso de "solo leo texto" ante una foto: con alguien en
  la app, un robot metiéndose sobra.
- Borrar o editar un mensaje en el móvil (`revoke`, `edit`) alarga el silencio pero no se
  anota. Un adjunto se anota en la bandeja como `[Enviado desde el móvil: una imagen]`, y en
  la memoria del Core no entra nada.
- **Un campo propio y no `state`, a propósito.** Entry reescribe `state` entero al acabar
  su turno, que dura unos 5 s. Un eco que llegara durante ese turno se perdería, y es el
  caso típico: el cliente escribe, y Lucía y la persona contestan a la vez.
- Los 10 minutos son `silencio_minutos` en el `Config` del workflow, igual para todos los
  tenants. Si uno necesita otro valor, se pasa a `AJUSTES_TENANT`.
- **Hueco conocido**: si la persona contesta el mismo mensaje que Lucía ya está
  contestando, salen las dos respuestas. El silencio solo cubre a partir del eco.
- **Por confirmar en la primera prueba**: según Meta, los envíos por la API no generan
  eco, solo la app y sus dispositivos vinculados. Si sí lo generaran, Lucía se callaría
  sola tras cada respuesta suya. Se ve enseguida: una ejecución de `Eco del móvil` justo
  después de cada respuesta de Lucía.
- Una sesión creada por un eco (el negocio escribe primero) sigue mandando el aviso de
  privacidad con la primera respuesta del cliente, aunque esté en silencio: la conversación
  se guarda igual.
- `dev` usa el número de pruebas de Meta, que no tiene app y nunca mandará un eco de
  verdad. Para probar ahí está `n8n/simular-eco-whatsapp.sh`, que firma uno con el App
  Secret del tenant.
- Cualquier otro campo que llegue (`smb_app_state_sync`, `history`…) se ignora, y la
  ejecución dice cuál era (`motivo: campo <nombre>`).
- **Probado en `ops` el 24/nov/2026**: los ecos llegan y se ven en la bandeja.

### Si Meta desconecta el número, avisa un correo (11/dic/2026, en prueba en `dev`)
Con coexistencia, Meta **saca el número de la API** si la app de WhatsApp Business del móvil
pasa ~14 días sin abrirse (`PRIMARY_INACTIVITY`), si se registra en otro móvil, si cambia de
número o si alguien lo desconecta desde la propia app. Desde ese momento Lucía no recibe
nada, sin un solo error: simplemente nadie contesta.

Meta lo avisa en el campo **`account_update`** del webhook (hay que suscribirlo en la app de
Meta, como `smb_message_echoes`): `ACCOUNT_OFFBOARDED` o `PARTNER_REMOVED` al desconectar,
`ACCOUNT_RECONNECTED` al volver (la reconexión tras un cambio de móvil suele ser sola y en
minutos). El adapter lo clasifica como `tipo: cuenta` y `AVISO · Cuenta de WhatsApp` manda
un **correo**, nunca un WhatsApp (es justo lo que no funciona), al `AVISO_RESERVAS_EMAIL`
del tenant y siempre a `equipo@aegora.es`. Un evento de cuenta que no conocemos va solo a
Aegora, para verlo sin alarmar al cliente.
- Necesita la credencial `Gmail` **conectada** en el tenant: sin ella el aviso falla (a la
  vista, en rojo), pero no llega a nadie. Se conecta con `equipo@aegora.es` (scope solo
  `gmail.send`), también en un tenant de cliente como `jca`: el correo sale de Aegora, y sin
  `AVISO_RESERVAS_EMAIL` solo le llega a Aegora.
- Para probarlo sin móvil: `n8n/simular-eco-whatsapp.sh --tenant dev --cuenta
  ACCOUNT_OFFBOARDED --motivo PRIMARY_INACTIVITY --apply` (el correo sale `[SIMULADO]`).
- **Por confirmar en real**: que Meta mande `account_update` a una app propia (sin ser
  Tech Provider) igual que a un partner. Se ve en la primera desconexión, o antes si
  aparece en el adapter cualquier otro evento de cuenta.
- Lo que esto NO hace todavía: avisar ANTES de que pase. No podemos saber cuándo se abrió
  la app, solo cuándo alguien escribió desde ella (el eco), así que el recordatorio
  preventivo sería "10 días sin ecos" y queda para otra tanda.

### Al acabar el silencio, Lucía retoma lo que quedó sin contestar (24/nov/2026, probado en `ops`)
El caso que lo pidió: desde el móvil se le ofreció a un cliente "el jueves a las 12", el
cliente dijo "sí" y nadie lo apuntó. Pasado el silencio Lucía no hacía nada, porque solo
habla cuando entra un mensaje.

    `WHATSAPP · Retomar tras silencio` (cada minuto)
      -> hilos con `silencio_hasta` vencido -> lo vacía (solo si SIGUE vencido: un eco gana)
      -> ¿el final del hilo son mensajes del cliente sin respuesta, llegados en el silencio?
      -> Entry con `retomar: true` y esos mensajes como texto del turno
      -> la respuesta queda en `conversation_messages` como `pendiente`
      -> `HUMANO · Enviar pendientes` la manda (<= 10 s)

- **No retoma** si el hilo está en `modo: humano`, si la ventana de 24 h está cerrada, si el
  silencio venció hace más de 30 min (`max_retraso_minutos`: n8n parado o el primer
  despliegue con silencios viejos de prueba) ni si el último mensaje del cliente llegó
  DESPUÉS del silencio (ese es de Entry y lo está contestando).
- **La memoria no se duplica.** Lo que escribió el cliente en el silencio ya está en la
  memoria del Core (lo anota la rama de relevo), y el Core lo va a guardar otra vez como
  mensaje del turno. Así que Entry, al retomar, borra antes **los mensajes del cliente
  posteriores a la última respuesta `ai`** (`Postgres · Quitar lo que se va a repetir`,
  único nodo Postgres del repo: la memoria no sabe borrar selectivamente). Los avisos
  `system` se quedan, y se añade otro: "vuelves a llevar tú la conversación".
- Por lo mismo, `HUMANO · Enviar pendientes` **no anota en la memoria lo que es de
  `autor: lucia`**: ya lo guardó su Core.
- Qué hace Lucía lo dice el prompt (`lucia-v2.md`, "CUANDO RETOMAS…"): si se propuso una cita
  y el cliente la aceptó, mira `mis_citas` (la persona pudo apuntarla) y si no está,
  `reservar_cita`. Si el hueco no existe, no deja en mal lugar a quien lo ofreció: da
  alternativas y anota una tarea.
- **Hueco conocido**: si la persona vuelve a escribir justo cuando Lucía retoma, hablan los
  dos. Y un cliente que escribe en los segundos en que vence el silencio puede llevarse dos
  respuestas (Entry y el retomar a la vez): Entry guarda los mensajes al final de su turno y
  el retomar no lo ve venir.
- El workflow va con `saveDataSuccessExecution: none`, como el enviador: lo que se ve es la
  ejecución de Entry que lanza, no las pasadas vacías.

## Latencia: cada salto de sub-workflow cuesta ~100 ms (medido 22/sep/2026)
Medido en `demo` con una reserva real, leyendo `execution_entity` (los tiempos **anidan**:
un sub-workflow cuenta dentro de su padre, así que se restan, no se suman):

| tramo | ms |
|---|---|
| Entry (turno entero) | 7573 |
| └ Core v2 | 6466 |
| &nbsp;&nbsp;└ **el LLM** (Core menos la tool) | **~4100** |
| &nbsp;&nbsp;└ `LUCÍA · TOOL · Reservar` | 2325 |
| &nbsp;&nbsp;&nbsp;&nbsp;└ `22` | 1521 |
| &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;└ `17` | 988 (de los cuales `16` son 623) |
| └ fontanería de Entry | ~1100 |

**El dato que lo explica todo: `06`, `08` y `09` tardan 108-132 ms cada uno y solo hacen
UNA consulta a Directus.** O sea que el peaje de un salto de sub-workflow es ~100 ms haga
lo que haga. Con `EXECUTIONS_MODE=regular` cada uno es una ejecución completa en el proceso
principal que además escribe en Postgres. **La palanca son los saltos, no las consultas**
-- todas las columnas calientes ya están indexadas (Directus las crea desde `is_indexed`
del esquema; `booking-indexes.sql` no las lista y eso engaña).

Lo quitado, todo trabajo **demostrado** muerto y nada de lógica compartida tocada:
- Entry resolvía el contacto con `17` en CADA turno: seis ejecuciones para saber algo que
  la fila de sesión ya tenía. Ahora solo si falta.
- Las dos tools llamaban a `27` aunque nadie nombrara un profesional, y el código de `27`
  devuelve pronto en ese caso -- una ejecución y dos consultas tiradas por reserva.
- **`17` tiene ahora `sin_contexto`**, que salta `16` (y con él `06`+`08`+`09`): ~600 ms de
  una tool de 2,3 s. `16` trae las tareas y las citas del contacto, y el camino de reserva
  **no las lee**. Es aditivo: quien no pase la bandera se comporta igual que siempre, y
  solo se apuntaron `22` y Entry tras comprobar que ninguno usa `context`. `18`, `19`,
  `20`, `23`, `24` y `25` siguen con contexto hasta que alguien los verifique uno a uno.

  **Y traía un fallo que tardó un día en verse** (23/sep/2026): en la rama en que hay que
  BUSCAR el contacto, `07 · CONTACT · Search` devuelve cada resultado envuelto --
  `{ contact: {...}, primary_phone, phones }` -- y `Code · Solo id` leía `results[0].id`
  en vez de `results[0].contact.id`. Devolvía `not_found` con el contacto delante:
  `status: 'single'`, `count: 1`, y a la basura. Afecta a TODO el que pida `sin_contexto`,
  Entry incluido, no solo a la voz.

  Lo que lo hizo invisible: **una optimización que devuelve una respuesta bien formada y
  equivocada pasa cualquier medición de latencia con nota.** Se comprobó que tardaba menos;
  no que siguiera acertando. Y el síntoma aguas abajo --"el contacto no se enlaza"-- se
  parece demasiado a un permiso, a un teléfono sin prefijo o a un tenant desactualizado:
  fueron los tres diagnósticos que gasté antes de mirar la ENTRADA REAL del nodo, que es
  donde estaba la respuesta desde el principio.

Resultado medido después de los tres cambios, misma reserva por WhatsApp:

| | antes | después |
|---|---|---|
| `LUCÍA · TOOL · Reservar` | 2325 | **1286** |
| `22` | 1521 | **762** |
| `17` | 988 | **270** |
| `16` + `06`+`08`+`09` | ~980 | **0 ejecuciones** |
| Entry (turno entero) | 7573 | **5554** |

**Solo ~1 s de ese −27% es atribuible.** El LLM pasó de ~4141 a ~3288 ms entre las dos
medidas y eso es varianza entre llamadas, no mérito del cambio. Lo ganado de verdad es
**un segundo de tool**. Al leer estas medidas conviene recordarlo: el tramo del LLM se
mueve solo, y comparar totales sin restarlo invita a atribuirse lo que no es tuyo.

**Y lo que esto significa para voz**: en una llamada, los ~3-4 s del LLM casi desaparecen
--la plataforma empieza a hablar en cuanto llegan los primeros tokens-- pero **los segundos
de la tool son silencio**. Así que optimizar tools no era preparar la voz: es lo ÚNICO de
la latencia que la voz no perdona.

**Dónde está el suelo ahora**: la reserva son ~5 saltos y ~1,3 s. Bajar más significa
aplanar workflows compartidos (`22 -> 03` son 93 ms, `26` son 91) -- no compensa el riesgo
por 90 ms. El siguiente tramo gordo es el LLM, y ahí n8n no pinta nada.

## Límite por minuto de OpenAI: modelo de respaldo, no reintentos (2/oct/2026)
La organización de OpenAI está en un nivel con **30.000 tokens/minuto para `gpt-4o`**, y un
turno de Lucía con una tool son dos llamadas de ~7.000: **dos o tres turnos en el mismo
minuto ya lo tocan.** El síntoma engaña por partida doble: el nodo del agente va con
"continuar si falla", así que la ejecución del Core sale **verde**, y el cliente lee
"se me ha cruzado un cable". Solo se ve abriendo el nodo `AI Agent · Lucía`.

**Subir `maxRetries` no sirve**: el manejador de errores del nodo OpenAI de n8n lanza el
`RateLimitError` en el acto, sin reintentar (comprobado en su código fuente). Lo que hay:
- **Modelo de respaldo** en el agente (`needsFallback`, `OpenAI Chat Model · Respaldo` =
  `gpt-4o-mini`). El límite es **por modelo**, así que el respaldo tiene su propio cupo.
- Si fallan los dos, `Code · Salida v2` distingue el 429 y contesta "voy con un poco de
  retraso", no "se me ha cruzado un cable".
- **No** se reintenta el agente entero: repetiría las tools del turno, y `anotar_tarea` no
  es idempotente.

Lo de fondo es el nivel de la cuenta (sube con el gasto acumulado y los días desde el primer
pago) o un modelo con más cupo como principal. Por la voz no pasa: usa el LLM de Retell.

## Migración de gpt-4o a gpt-6-luna (14/oct/2026, en prueba en `dev`)
OpenAI retira `gpt-4o`, `gpt-4o-mini`, `gpt-4.1` y `gpt-4.1-mini` el **14/ene/2027** y
propone `gpt-6-luna` para los cuatro; `gpt-4o-mini-transcribe` (audios) se retira el
**26/feb/2027** y su sustituto es `gpt-transcribe`. Core v2: principal `gpt-6-luna`, respaldo
`gpt-5-mini` con razonamiento `low` -- un modelo DISTINTO, porque el respaldo existe por el
límite por minuto, que es por modelo. Precio por millón (entrada/salida): `gpt-4o` $2,50/$10,
`gpt-6-luna` $0,10/$0,50, unas 25 veces menos por turno.

Primera batería en `dev` (15/oct/2026): reserva, reprogramación, recado, cancelación con su
"no" y su "sí", y empresa "ninguna" bien; lista quince huecos en vez de tres o cuatro; y pide los datos en turnos separados por la regla "una sola
pregunta por mensaje" del prompt, que ahora excluye lo que la herramienta pide junto.

Lo que hay que mirar al validarlo: que cumpla las reglas que `gpt-4o` ya se saltaba, y la
**latencia** -- el nodo de n8n solo ofrece `reasoningEffort` a o-series y `gpt-5*` (y sin
`none`), así que en Luna corre con el razonamiento por defecto. Pendientes de la misma tanda:
el Core v1 (red de seguridad), la transcripción y el modelo del agente de Retell.

## Los workflows de n8n no llevan el tenant dentro — resuelto (17/sep/2026)

`$env` **no sirve**: n8n 2.31 lo bloquea en nodos **por defecto** (`access to
env vars denied`). Ojo con cómo se comprueba: `N8N_BLOCK_ENV_ACCESS_IN_NODE`
sale vacía —lo que invita a concluir que no hay bloqueo— y en el editor un
`{{ $env.PATH }}` muestra `[not accessible via UI, please run node]`, que es el
mensaje genérico de "ejecuta el nodo", no un error de permisos. Solo ejecutando
se ve la verdad.

Lo que ataba los 41 workflows a `demo` eran **72 valores**, y la URL de Directus
era solo un tercio: 30 eran **nombres de credencial**, que ninguna expresión de
n8n puede tocar. Por eso se descartó el patrón "un nodo `Config` por workflow"
que proponía el README: un `Config` vive DENTRO de un workflow, así que para que
el valor llegue a una hoja como `06 · CONTACT · Get` hay que añadirle el nodo Y
que cada `Execute Workflow` que la invoca se lo pase Y que ese llamante lo tenga
a su vez — el cambio de contrato en cascada del que huimos al reescribir el Core
(commit 3a525f2) — y aun así deja fuera las credenciales.

**El JSON de un workflow es un artefacto de despliegue, no algo configurable en
caliente.** La URL base es tan constante durante la vida de un tenant como el
nombre de su contenedor, así que se renderiza al desplegar, igual que
`compose.yml.tpl` y `.env.tpl`:

- `n8n/workflow-tokens.py` — las reglas, **una sola vez**, en las dos
  direcciones (`render` / `normalize`). Cuatro tokens: `__TENANT_ID__`,
  `__DIRECTUS_BASE_URL__`, `__BOOKING_BASE_URL__`, `__PRIVACY_POLICY_URL__`.
  Sintaxis `__X__` a propósito: no choca con los ~65 `${...}` de los template
  literals de los Code nodes ni con las expresiones `{{ }}` de n8n.
- `n8n/render-workflows.sh --tenant X [--only TEXTO] [--apply]` — Git → tenant,
  importa por CLI y **publica** (sustituye a importar 41 JSON a mano por la UI).
  `--only` acota por subcadena del nombre de fichero (`--only Entry,WHATSAPP`),
  que es lo normal al iterar sobre un workflow: importar y republicar los 41 más
  el reinicio son minutos por un cambio de un fichero. Renderiza igualmente el
  conjunto entero —los controles de secretos y de residuo del tenant valen
  porque miran todos— y solo importa y publica lo elegido. Da por hecho que los
  sub-workflows de los que dependa ya están publicados en ese tenant, así que la
  primera pasada de un tenant nuevo va sin `--only`. El reinicio del contenedor
  sigue siendo obligatorio, también para uno solo.
- `n8n/export-workflows.sh --tenant X` — tenant → forma de Git. **No escribe en
  el checkout del VPS** (que se resetea duro): deja el resultado aparte para
  traérselo por `scp`, como `snapshot-schema.sh`.

Los `webhookId` no llevan token, simplemente dejan de nombrar al tenant. Los
**nombres** de credencial tampoco (`Directus`, `WhatsApp`), pero sus **`id`** sí:
n8n resuelve una credencial por `id` y **NO por nombre**, al contrario de lo que
afirmaba el README heredado — se vio con `Credential with ID
"REPLACE_WHATSAPP_CRED" does not exist` teniendo la credencial `WhatsApp`
delante. Los otros 29 nodos funcionaban solo porque llevaban dentro el id de
`demo`; en otro tenant habrían fallado igual. Así que el id va en
`__CRED_<NOMBRE>__` y `render-workflows.sh` lo resuelve leyendo
`n8n export:credentials` del tenant (de ahí solo salen id y nombre; el blob
cifrado no sale del contenedor).

**Publicar es un paso aparte, y obligatorio.** En n8n 2.x `import:workflow` no
publica, y un workflow sin publicar ni se ejecuta ni registra su webhook
(`Workflow is not active and cannot be executed`) — así que sin publicar, Lucía
se queda sin herramientas y WhatsApp deja de entrar. Tres cosas, y las tres
hacen falta (`render-workflows.sh --apply` las hace):
1. `publish:workflow --all` está deprecado ("no longer supported"): uno a uno
   por `--id`. `update:workflow --active=true` es ya solo un alias de publish.
2. **En orden de dependencias**: n8n no publica un workflow cuyos sub-workflows
   no lo estén. Alfabético sale mal (`AGENT-Lucia-Core-v2` antes que las siete
   `LUCIA-TOOL-*` de las que depende), así que lo calcula `workflow-order.py`
   del grafo de nodos `executeWorkflow`/`toolWorkflow`.
3. **Reiniciar el contenedor**: el CLI escribe en la BD y el proceso en marcha
   no se entera — lo avisa él mismo. Sin reinicio el import parece correcto y
   el webhook devuelve 404.
Excluye `SESSION · Cleanup`, cuyo schedule borra sesiones y nunca se ha probado.

Por eso **`active` no se versiona** (lo metí primero por no perder información;
fue un error): un `active: false` viajando en Git despublicaría herramientas que
funcionan. Quién está publicado es estado del instance, no de la definición.

**Un export trae los secretos del tenant en claro.** Los campos de un nodo
`Config` los guarda n8n tal cual (no son credenciales cifradas), así que
`WHATSAPP · Adapter` viene con el `phone_number_id`, el `verify_token` y el
token de Meta reales, donde el repo tiene `REPLACE_*` a propósito. Se detectó
mirando el primer export de verdad, a un `git commit` de publicarlos.
`normalize` los devuelve a su placeholder (`SECRET_FIELDS`) y, por debajo,
detiene el proceso sin escribir nada si ve algo con forma de secreto que no
conoce (`EAA…`, `sk-…`, `ghp_…`, JWT). Ese segundo control no tiene escape:
un secreto en Git no se arregla revirtiendo el commit.

**Lo que hace que esto no se pudra es la dirección de vuelta**, y en concreto
que `export-workflows.sh` FALLE si tras normalizar sigue apareciendo el id del
tenant. Sin esa comprobación, la próxima captura devuelve el hardcode a Git y no
se nota hasta que falla un tenant nuevo. Si se añade un valor propio del tenant,
su regla va en `workflow-tokens.py` — nunca se arregla a mano en el JSON.

Los flags del CLI de n8n se comprueban contra `--help` del binario antes de
usarlos, no contra la documentación.

## Voz: la plataforma trae su LLM, nosotros ponemos las tools (22/sep/2026)
**Un agente de voz NO puede llamar a Entry.** El turno del Core v2 son ~5,5 s medidos: en
un chat se tolera, por teléfono el que llama cuelga. Así que en voz **la plataforma
(Retell, ElevenLabs Agents…) trae su propio bucle LLM** con streaming y nuestras siete
tools son sus *custom functions*. No es un apaño: es la arquitectura de v2 servida por
HTTP en vez de por `Execute Workflow`.

`n8n/workflows/TOOLS-Dispatcher.json` -> `POST /webhook/tool`. Contrato completo en
`n8n/TOOLS-DISPATCHER.md`. Lo que importa recordar:

- **`identidad.telefono` lo rellena la PLATAFORMA desde los metadatos de la llamada, nunca
  el modelo.** Misma regla que WhatsApp. Si se cablea como un parámetro que el LLM pueda
  escribir, cualquiera que llame opera sobre las citas de otro -- el mismo agujero que se
  cerró validando la firma del webhook de WhatsApp.
- Una credencial **Header Auth `Tool Dispatcher`** por tenant, a mano en la UI (token
  `__CRED_TOOL_DISPATCHER__`). El webhook es público.
- La respuesta de la tool se devuelve **tal cual**: sus contratos ya están hechos para que
  un LLM decida qué decir.
- `session_key` es `voz:<telefono>`: una llamada y un WhatsApp del mismo cliente son hilos
  distintos pero **el mismo contacto**.

### El resumen de la llamada acaba en Directus (23/sep/2026)
**Retell no puede transcribir sin grabar.** Sus opciones de almacenamiento son `Everything`,
`Everything except PII` y solo metadatos: no hay "transcripción sin audio". Y venía en
`Everything` + `Keep forever`, o sea grabando y guardando indefinidamente sin que el saludo
lo dijera. De ahí el diseño: **retención corta donde está el dato crudo, retención larga
donde solo queda un resumen.**

    Retell (audio + transcripción, retención corta)
      -> webhook `call_analyzed`
      -> `VOZ · Nota de llamada`  -> Directus `call_notes` (solo el resumen, ~1 año)

Lo que hay que saber si se toca:
- **`call_notes.contact_id` es ON DELETE CASCADE**, la única relación hacia `contacts` que
  no es `SET NULL`. Un resumen sin dueño es un dato personal huérfano, no un registro de
  negocio. El precio, asumido: borrar el contacto borra también la prueba de que hubo
  llamada.
- **`call_id` es UNIQUE** porque el webhook se reintenta. El workflow además consulta antes,
  pero lo que de verdad impide el duplicado es la restricción, no la consulta: dos
  reintentos simultáneos pasan los dos por la comprobación.
- **La respuesta al webhook dice la verdad**, y eso no es cosmético: Retell reintenta ante un
  error, y con retención corta ese reintento es la única red si Directus estaba caído.
  Contestar 200 a un fallo convierte algo recuperable en un resumen perdido para siempre.
- El contacto lo resuelve **`17 · CORE · Resolve Context` con `sin_contexto`** -- el mismo
  resolutor que las tools, para que la nota y la conversación no discrepen sobre quién llamó.
- **Un teléfono español entra sin el 34 la mitad de las veces**, y eso rompe la identidad
  sin dar un solo error. En `demo` la variable de prueba traía `683187144`: la clave del
  hilo salió `voz:683187144` en vez de `voz:34683187144`, el contacto está guardado como
  `+34683187144`, y nadie quedó enlazado. Ni excepción ni log: una conversación correcta
  colgando de nadie. Ahora los dos sitios que resuelven identidad (`Code · Validar` del
  despachador y `Code · Normalizar` de la nota) normalizan a E.164 con una regla
  deliberadamente estrecha -- 9 dígitos que empiezan por 6/7/8/9 son españoles, el resto se
  deja como viene. En una llamada real `from_number` ya llega en E.164; el problema es todo
  lo demás: variables, formularios, webchat.
- **El contacto de la sesión se enlaza también cuando la sesión YA existía.** Ponerlo solo
  al crearla deja huérfano para siempre un hilo nacido en mal momento -- el contacto aún no
  existía, o el flujo se rompió a medias. Entry no lo sufre porque hace `PATCH` en cada
  turno; en voz solo hay una pasada por llamada, así que hay que decirlo explícitamente.
- **De dónde sale el teléfono hay que copiarlo del despachador, no reinventarlo.** La
  primera versión de la nota miraba solo `call.from_number` y en las pruebas por webcall
  salía siempre sin contacto, mientras la tarea creada en esa MISMA llamada sí lo
  encontraba: una webcall no tiene número y el teléfono llega en
  `retell_llm_dynamic_variables.telefono`. La regla ya estaba resuelta en
  `Code · Validar` del despachador y no se trasladó. Y de paso apareció un segundo
  fallo que en pruebas entrantes no se ve nunca: **en una llamada SALIENTE el cliente es
  `to_number`**, así que usar `from_number` habría guardado nuestro propio número en su
  ficha.

**Una llamada también se lee como conversación.** El payload de Retell trae SIEMPRE el
`transcript_object`, así que los turnos se escriben en `conversation_messages` con
`canal: voz`, bajo el mismo `session_key` (`voz:<telefono>`) que usan las tools. No es un
concepto nuevo: es la bandeja de siempre con un canal más, y evita la asimetría de guardar
cada palabra de un WhatsApp y solo un resumen de una llamada.

Dos detalles que parecen menores y no lo son:
- **Los turnos se insertan de uno en uno, no en un POST con el array.** `created_at` lo pone
  Directus (`date-created`, y sobrescribe lo que le mandes), así que un único POST deja todas
  las filas en el mismo instante y el hilo se lee desordenado. Una fila por item hace que el
  nodo HTTP las inserte en orden.
- **`canal_message_id` es `<call_id>#<índice>`**, y eso es lo que permite reconocer por
  prefijo que los turnos de esa llamada ya estaban escritos. Hace falta porque la nota se
  escribe DESPUÉS: si fallara justo ahí, el reintento de Retell volvería a pasar por aquí.

**La firma de Retell: `HMAC-SHA256(cuerpo + marca_de_tiempo, api_key)`, en ESE orden.** La
cabecera es `x-retell-signature: v=<ms>,d=<hex>`. Se tardó en dar con ello porque el `v=`
delante invita a suponer que la marca va primero -- se probaron tres variantes con la marca
delante y ninguna cuadraba. **Dos trampas más, que están en la documentación y no en el
payload**: solo vale **la API key que lleva el distintivo de webhook** en el panel (si hay
varias claves, las otras no verifican nada), y hay que **rechazar marcas de más de 5
minutos**, o una petición legítima capturada una vez se puede reenviar para siempre.

Lo que hizo que esto se resolviera en dos intentos y no en diez: el veredicto sale en cada
ejecución con `firma_detalle` -- qué forma tenía el cuerpo, cuánto medía, la cabecera cruda
y los primeros 12 caracteres de cada digest candidato. Con eso, "el cuerpo llega mal" y
"firmamos otra cosa" dejan de confundirse. **Y cuando fallaron las CUATRO candidatas a la
vez, eso dejó de ser una pista sobre la concatenación y pasó a serlo sobre el secreto**: es
la señal de que tocaba ir a la documentación en vez de seguir probando.

**La firma se exige** (`require_signature: true`, confirmado en `dev` el 23/sep/2026 con
`firma_variante: cuerpo+ts`). Consecuencia que hay que tener presente al montar un tenant:
**sin `RETELL_API_KEY` en `secrets/retell.env` las llamadas dejan de dejar nota**, porque la
firma no valida y el evento se descarta -- igual que el App Secret de WhatsApp, y por eso
`render-workflows.sh` lo avisa en el plan con esas palabras.

**La clave de webhook de Retell es UNA por cuenta, no por tenant** (26/nov/2026). Retell solo
deja marcar una API key como la de webhooks, y firma con ella los eventos de todos los
agentes de la cuenta. Así que `RETELL_API_KEY` es **la misma en todos los tenants** que
compartan cuenta de Retell. En `jca` se puso otra clave pensando que cada tenant tendría la
suya, y `VOZ · Llamada entrante` contestó `firma invalida / el HMAC no coincide` con todo lo
demás en orden. La llamada no se rompe porque falla hacia Lucía, pero se queda sin contexto.

**Orden de despliegue, y no es intercambiable**: montar el pipeline en `dev` -> ver la nota
escrita en Directus -> **entonces** bajar la retención de Retell. Al revés se tiran datos sin
red, y el propio panel avisa de que el borrado no es reversible.

**Tres capas, y solo una es cara de cambiar**: operador (bajo -- es un trunk SIP),
plataforma de agente (**alto** -- prompt, tools y comportamiento), lógica de negocio (cero,
ya está). De ahí el orden: **no empezar por el número**.

Y **`<Say>` de Twilio con voces de ElevenLabs NO es una alternativa** a una plataforma de
agente: `<Say>`+`<Gather>` es petición/respuesta, 1,5-3 s por turno y **sin barge-in**. Un
agente de verdad usa media streams bidireccionales. Esa integración sirve para locuciones
sueltas ("le paso con un compañero"), no para conversar.

**El prompt de voz es otro fichero**, `n8n/prompts/lucia-voz.md`, y **no lo carga n8n**: se
pega en la configuración del agente de la plataforma. No es `lucia-v2.md` reformateado --
el canal cambia cosas de fondo: una lista de quince huecos no se lee por teléfono (se dicen
dos o tres y se ofrece mirar más), no se puede releer nada (hay que **confirmar en voz alta
antes de actuar**), interrumpir a alguien cuesta (frases cortas), deletrear en español es
una tortura (**nada de correos por voz**: el resguardo va por WhatsApp al mismo número), y
**hay que decir que es una máquina** al empezar.

Lo que NO cambia: los contratos de las tools y los motivos de error son los mismos. Si se
añade un motivo en `lucia-v2.md`, va también en el de voz.

**El prompt y las funciones de la plataforma se despliegan JUNTOS.** Probado el
22/sep/2026 y es el peor fallo posible: en Retell estaban creadas solo las tres tools de
lectura, el prompt nombra las siete, y el modelo **anunció la reserva, dijo la frase de
espera y no llamó a nada**. No hay error, ni log, ni 4xx -- solo un cliente que cuelga
convencido de tener cita. Por WhatsApp esto no puede pasar (la tool está cableada en el
mismo sitio que el prompt); en voz el cableado vive en otra plataforma y puede discrepar.
Antes de dar por buena una configuración, **una llamada de prueba por cada tool que el
prompt nombre**. Detalle que volverá: cuando un turno no avanza el cliente repite, y en la
repetición el ASR se equivoca más -- aquí "sí, resérvala" se transcribió *"Cierreserva"* y
el modelo lo leyó como cancelar.

**Transferencia a una persona: resuelta (24/sep/2026).** `Transfer Call` de Retell no
funciona en llamadas web -- solo con un número de teléfono real detrás -- así que hasta
tener el número de Zadarma asociado no era probable ni siquiera testearlo. Con el número
asociado, el `Displayed Caller ID` en "Retell Agent's Number" seguía enseñando un `+44`:
no es un fallback de Retell, es el **CallerID por defecto de la cuenta de Zadarma**, que
Zadarma usa cada vez que la cabecera `From` no le llega en E.164 exacto o no coincide con
`P-Asserted-Identity`. Se arregla en el panel de Zadarma (ajustes de la SIP trunk ->
CallerID por defecto -> el número real), no en Retell. Si algún día vuelve a salir un
número que no es el nuestro, mirar ahí primero.

**Transferencia con aviso previo (17/dic/2026, `jca`)**: `transfer_call` pasa a ser
*Agentic Warm Transfer* de Retell. Un segundo agente (*transfer agent*, prompt en
`n8n/prompts/lucia-transferencia.md`) llama a la persona, le resume quién llama y para qué, y
ella decide; si no la coge, el cliente vuelve con Lucía, que deja la nota. Lo hablado en esa
segunda llamada NO vuelve a Lucía, así que ahí no se aceptan recados. Solo en llamadas de
teléfono, y la segunda llamada se cobra aparte.

**Confirmación por WhatsApp de lo hecho por teléfono (24/sep/2026).** Reservar, mover o
anular una cita por voz manda una plantilla al mismo número: `aegora_cita_confirmada`
(reserva y cambio) o `aegora_cita_anulada`. Tres decisiones:
- **Se dispara en el despachador DESPUÉS de `Responder`, y sin esperar**
  (`waitForSubWorkflow: false`). Retell ya tiene su respuesta: la voz no paga ni un
  milisegundo por el envío.
- **Solo con `canal: voz` y `ok: true`** en `reservada` / `reprogramada` / `cancelada`. Por
  WhatsApp Lucía acaba de confirmarlo en el mismo hilo, y un `ya_estaba_reservada` ya tuvo
  su confirmación la primera vez.
- **Las plantillas no llevan el nombre del cliente**: un parámetro de Meta no puede ir
  vacío y por voz el nombre no siempre se sabe. Si falta cualquier dato de la cita, no se
  manda nada (`faltan_datos_de_la_cita`, a la vista en la ejecución): mejor sin mensaje que
  con un hueco.

El envío lo hace **`WHATSAPP · Enviar plantilla`**, genérico a propósito: es el mismo
camino que necesitarán el recordatorio y el botón de "cambiar cita". Anota el mensaje en
`conversation_messages` bajo el hilo `whatsapp:<tel>` (creándolo si no existe) **y en la
memoria del Core** de ese hilo: si el cliente contesta "vale, gracias", el gestor y Lucía
ven a qué contesta. Un envío fallido queda `fallido` con el error de Meta y **no se
reintenta solo**, igual que en `HUMANO · Enviar pendientes`. Un tenant sin
`secrets/whatsapp.env` no intenta nada (`tenant_sin_whatsapp`).

**Mientras Meta no apruebe las dos plantillas, todos los envíos saldrán `fallido`.** No
rompe nada, pero el prompt de voz NO debe prometer la confirmación hasta que estén
aprobadas: es el mismo fallo que las tools que no existían.

**Las plantillas son del WABA del NÚMERO que envía** (12/nov/2026). El `WHATSAPP_WABA_ID` de
`ops` apuntaba al WABA de pruebas de Meta (el del `+1 555` que usa `dev`): las plantillas se
creaban ahí, salían `APPROVED` en el listado y cada envío desde el número real de Aegora fallaba
con `(#132001) Template name does not exist in the translation`. Cada tenant tiene su WABA:
`dev` el de pruebas, `ops` el de Aegora, `demo` el suyo y `jca` el suyo (30/nov/2026). Ahora
`whatsapp-templates.sh` comprueba que `WHATSAPP_PHONE_NUMBER_ID` sea de ese WABA y lo dice en
el PLAN (`OK` / `AJENO`). El WABA ID solo lo usa ese script: cambiarlo no pide render.

### VIP y números bloqueados: se decide ANTES de descolgar (25/sep/2026)
`VOZ · Llamada entrante` (`POST /webhook/retell-inbound`) es el *inbound webhook* de Retell.
Bloqueado (`numeros_bloqueados`) -> se rechaza. `contacts.trato = vip` con `gestor_id`
activo y con teléfono -> agente pasarela (`RETELL_AGENTE_PASARELA` en `secrets/retell.env`):
un Conversation Flow cuyo nodo inicial es un Transfer Call a `{{destino_transferencia}}`, que
**no habla** -- el VIP no oye a ninguna IA. Retell no puede transferir sin agente: el webhook
solo rechaza o elige agente, así que "transferir y ya está" es ESTE agente mudo. El resto -> Lucía con nombre, empresa y
servicios como variables dinámicas. Detalle y montaje en Retell: `n8n/prompts/lucia-voz.md`.

La regla que lo gobierna todo: **falla hacia Lucía**. Un error nuestro nunca rechaza ni
desvía una llamada; como mucho la deja sin contexto. Y por eso **el número conserva a Lucía
como agente inbound**: es lo que Retell conecta si el webhook no contesta. La pasarela no es
obligatoria -- sin ella los VIP los atiende Lucía sabiendo que lo son.

`numeros_bloqueados` es una colección aparte y no un campo de `contacts` a propósito: el
spam casi nunca es un contacto, y crear una ficha para bloquear un número es meter datos
personales de alguien a quien precisamente no se quiere tratar.

### Resumen diario al equipo por WhatsApp (24/sep/2026)
`RESUMEN · Diario al equipo` manda cada día a las 8:00 (hora de Madrid, `settings.timezone`
del workflow) la plantilla `aegora_resumen_diario` a cada empleado con
`whatsapp_notifications` activado y teléfono relleno. El campo ya existía en `employees` y
no lo usaba nada; ahora tiene una nota que explica qué hace.

Decisiones:
- **Un resumen por empleado**, con SUS citas (recurso `primary`; un `participant` acompaña,
  no atiende) y SUS tareas. Para ir de una cita a quien la atiende hace falta leer
  `appointment_resources`, así que n8n tiene ahora `read` sobre esa colección.
- **Solo los días con algo**: citas hoy, tareas que vencen hoy o tareas vencidas. Una tarea
  pendiente sin plazo no dispara el resumen por sí sola, porque estaría ahí todos los días.
- **Los datos van en líneas fijas del cuerpo de la plantilla, no en un parámetro.** Meta NO
  admite saltos de línea, tabuladores ni más de cuatro espacios seguidos dentro de una
  variable, así que "la lista de citas en `{{1}}`" no se puede hacer. Por eso es un
  recuento (citas, primera hora, pendientes, vencidas) y el detalle está en el panel.
- **Si una consulta a Directus falla, el workflow falla a la vista.** Un resumen montado
  sobre una lista vacía por un 403 le diría "no tienes nada hoy" a quien tiene seis citas.
- El `Execute Workflow` va con **`mode: each`**. Por defecto manda todos los items a UNA
  ejecución del sub-workflow, que lee uno solo: con tres empleados le llegaría al primero.

### Aviso al equipo cuando Lucía anota una tarea (11/nov/2026, en prueba en `dev`)
Hasta aquí, lo que Lucía no podía resolver acababa en una tarea que **nadie veía hasta abrir
el panel**: sin aviso, y fuera del resumen de las 8:00 si no estaba asignada (que es lo
normal: solo se asigna cuando el cliente nombra a alguien). Ahora `anotar_tarea`
(`LUCIA-TOOL-Tarea`) lanza `AVISO · Tarea al equipo` en cuanto 19 crea la tarea, **sin
esperar** (ni el turno del chat ni una llamada pagan el envío), y manda la plantilla
`aegora_aviso_tarea`: quién, por qué canal y el asunto.
- **A quién**: a la persona asignada si recibe avisos; si no hay nadie asignado o esa
  persona no los recibe, **a todos los que los reciben**. "Recibir avisos" es el mismo
  interruptor que el resumen (`employees.whatsapp_notifications` + activo + teléfono): no
  hay ajuste nuevo. Mejor uno de más que nadie.
- **Solo sale en el momento lo que no puede esperar; el resto se agrupa** (10/dic/2026, en
  prueba en `dev`). Al momento (`aegora_nota_panel`, con prioridad, plazo y enlace a la nota): lo `urgent` y
  lo que **vence antes del siguiente envío agrupado o a su misma hora**. El resto, en
  `AVISO · Notas agrupadas`, a las **13:00 y a las 17:00** (Madrid): `aegora_notas_nuevas`
  a cada empleado con cuántas le tocan, cuántas de prioridad alta y **la más urgente**
  (prioridad, luego plazo), con la misma regla de a quién. Diez notas en un día eran diez
  plantillas pagadas. `aegora_aviso_tarea` queda retirada.
  - "Siguiente envío" = el primer 13:00 o 17:00 posterior. Para una nota de la franja de
    un envío, su siguiente envío es ESE, así que el agrupado excluye por consulta
    (`due_at` nulo o posterior a `hasta`) justo lo que el inmediato ya mandó. Las dos
    reglas tienen que cambiar juntas.
- **El título de una nota es «Acción: detalle»** (11/dic/2026). La acción la pone
  `LUCIA-TOOL-Tarea` desde el `tipo` (`callback` -> Devolver llamada, `email` -> Enviar
  correo, `review_doc` -> Revisar documentación, `estado_tramite` -> Comprobar tramitación,
  `admin` -> Gestionar) y el detalle es el `asunto` del agente, de 3-6 palabras y sin verbo.
  `estado_tramite` es para cuando preguntan cómo va lo suyo y Lucía no lo sabe. Un tipo
  nuevo va en `ACCION`/`VERBO` de la tool, en el `$fromAI` del Core y en los dos prompts.
- **Lucía pide el plazo de cada nota** (`falta_plazo`, o `fecha_limite` dentro de
  `falta_identidad`), salvo si es urgente. "No corre prisa" viaja como
  `fecha_limite: "sin_plazo"`, como `empresa: "ninguna"`: obligar a dar una fecha haría
  que el agente se la inventara.
  - **Sin estado, a propósito**: cada envío cubre una franja fija -- el de las 13:00, de las
    17:00 de ayer a las 13:00; el de las 17:00, de 13:00 a 17:00 -- y no hay campo
    `avisada_at`. Un envío fallido se relanza a mano y coge la misma franja; relanzarlo
    ANTES de la hora y que luego corra el de verdad avisa dos veces.
  - Solo cuentan `source = ai`, `pending` y no `urgent`: las del panel no avisan (no se
    crean tareas ahí de momento) y las urgentes ya salieron.
  - La regla de "también si vence antes del siguiente envío" se descartó: una nota normal
    de las 10:00 con plazo a las 12:00 llega a las 13:00. Si molesta, Lucía tiene que
    marcarla `urgent`, no complicar el envío.
- **El resumen de las 8:00 cuenta ahora también las tareas sin asignar**, para todos.
- **Con UN solo empleado activo, toda tarea nueva es suya** (1/dic/2026): un trigger
  `BEFORE INSERT` (`directus/sql/tasks-asignar-unico-empleado.sql`) rellena `assignee_id`
  y `assigned_at` si llegan vacíos, venga la tarea de Lucía, de la voz o del panel. Con
  cero o con varios no hace nada: elegir entre varios es una decisión, no un valor por
  defecto. Solo en el alta (desasignarla después se respeta), aunque cada `apply-schema`
  asigna también las `pending` que sigan sin nadie. Al contratar a un segundo empleado,
  las tareas ya creadas se quedan con el primero.
- Vale para WhatsApp, webchat y voz (el despachador llama a la misma tool). El Core v1 no
  avisa: crea las tareas por 19 directamente.
- `Code · Salida` tiene que seguir siendo **el último nodo** de la tool: lo que devuelve es
  lo que recibe el agente. Por eso el aviso va DELANTE de él y no detrás.
- Si una consulta a Directus falla, el aviso falla a la vista, como el resumen.

**Modo empleado (11/dic/2026, en prueba en `dev`).** Lo que escribe un empleado activo ya
no le llega a Lucía como si fuera un cliente. El adapter compara el número con los de
`employees` (por dígitos, con el 34 delante si en la ficha falta) y lo manda a
`EMPLEADO · WhatsApp`. Las notas van sin modelo de IA; cualquier otra cosa va al agente de
citas (ver abajo, 21/dic/2026):
- **«notas»** (o tareas, pendientes, un saludo a secas, un archivo) -> la lista de sus notas pendientes (las suyas y las sin asignar),
  la más urgente primero, numeradas, con prioridad, plazo, un trozo de la descripción y el
  enlace a la nota en el panel. Diez como mucho, y "y N más en el panel".
- **«hecha 2»** (o hecho, cerrar, lista, ok...) -> marca como hecha la 2 **de la última lista
  que se le mandó**, guardada en `conversation_sessions.state.empleado.lista` de su hilo:
  si entra una nota nueva entre medias, el 2 sigue siendo el que vio. La respuesta dice
  cuál ha cerrado.
- **«deshacer»** -> la última que cerró vuelve a pendiente.
- Un audio también vale: se transcribe y se lee igual («🎤 hecha 2»).
- Su hilo es el mismo `whatsapp:<tel>` en el que caen sus avisos, y se ve en la bandeja.
  Cada mensaje suyo abre su ventana de 24 h (`ventana_hasta`), y con ella **sus avisos
  siguientes salen como mensaje normal y no como plantilla** (ver abajo).
- **Desde el número de un empleado no se puede hablar con Lucía como cliente.** Para
  probar como cliente hace falta un número que no esté en `employees`.
- Si la consulta de empleados falla, el mensaje sigue a Lucía: falla hacia lo de siempre.

**Un empleado gestiona las citas de los clientes desde su WhatsApp (21/dic/2026, en prueba en
`dev`).** Ver, crear, mover y cancelar, con sus palabras. `EMPLEADO · WhatsApp` manda al agente
lo que no es una orden de notas:

    EMPLEADO · WhatsApp -> AGENT · Empleado (prompt `n8n/prompts/empleado.md`)
      -> ver_citas / crear_cita / mover_cita / cancelar_cita = `EMPLEADO · TOOL · Citas`
      -> consultar_disponibilidad = `LUCÍA · TOOL · Disponibilidad`, la misma de los clientes

- **Solo paquete premium: `EMPLEADO_CITAS=true` en `tenant.env`** (ajuste de `AJUSTES_TENANT`,
  apagado por defecto). Sin él no se llama nunca al agente ni se ofrece: el empleado sigue con sus
  notas y, si pide otra cosa, se le dice que lo haga en el panel y se le manda la lista. Se
  enciende con `set-tenant-config.sh` y un render, **antes** del `--apply` del release.
  **Premium hoy (21/dic/2026): `dev`, `demo` y `ops`.** `jca` no.
- **Nada se escribe sin un sí en el mensaje de ESE turno**, y lo comprueba la herramienta con el
  texto del empleado, no el modelo. Un sí a secas (con o sin "sin avisar"); "vale, cancela la de
  Paco" es una petición y "sí, pero a las 11" cambia la propuesta: en los dos casos se vuelve a
  preguntar. El hueco se mira ANTES de preguntar.
- **Avisar al cliente es lo normal** y va en la misma pregunta ("...y le aviso por WhatsApp.
  ¿Vale?"). "Sí, sin avisar" lo hace sin aviso. Usa las plantillas de la voz
  (`aegora_cita_confirmada`, también para un cambio, y `aegora_cita_anulada`) y **se espera al
  envío**: si no sale, se le dice al empleado que avise él.
- Una cita provisional (`requires_confirmation`) no avisa al crearla ni al moverla: el aviso
  sale al confirmarla en el panel. Va con `source: manual`, así que no genera la nota
  «Confirmar cita».
- **Todos los empleados gestionan todas las citas.** Sin decir con quién, la cita nueva es con
  el que escribe si da ese servicio; si no, con quien esté libre.
- Un cliente nuevo se da de alta con nombre y teléfono (y empresa, si `CONTACTO_PEDIR_EMPRESA`)
  al confirmar la cita, solo teléfonos españoles. Si el teléfono ya es de otra ficha no se toca:
  `01 · CONTACT · Upsert` le cambiaría el nombre. «Cliente» se sigue marcando en el panel.
- **El teléfono del cliente no sale nunca** (decidido el 11/dic): dos fichas con el mismo
  nombre se distinguen por las tres últimas cifras.
- Se busca al cliente en código (palabras del nombre, apellidos o empresa, sin tildes), no con
  `07 · CONTACT · Search`: sus filtros distinguen tildes y "Paco García" no casa con ningún campo.
- Memoria propia (`empleado:<tel>`), no la del hilo `whatsapp:<tel>`, donde caen los avisos.
  «ok 2» tras un turno del agente es para el agente; «hecha 2» cierra la nota siempre.
- **Un cliente puede llamarse como un compañero** (probado en `dev`: el cliente Juan Roca acabó
  también en `profesional`, y la cita se rechazó porque el compañero Juan no da el servicio). El
  prompt dice que un solo nombre es siempre el cliente; y si aun así llega el del cliente en
  `profesional` y ese compañero no da el servicio, la herramienta lo ignora. Si lo da, la
  propuesta lleva su nombre con apellidos, para que se vea de quién se habla.
- Siguen mandando las reglas del Booking API: horario, antelación mínima y huecos ocupados.
- El número de prueba de Meta de `dev` caduca a los ~90 días (el actual, hacia el 21/mar/2027).
  Cuando caduque se sigue probando con `n8n/simular-eco-whatsapp.sh --tenant dev --entrante
  --telefono <el de un empleado> --texto "..." --apply`: la respuesta se lee en la bandeja, en
  `fallido` porque Meta no la entrega.

**Con la ventana abierta, el texto de la plantilla va como mensaje normal** (11/dic/2026, en
prueba en `dev`). Lo decide `WHATSAPP · Enviar plantilla`, por el que pasan todos los
envíos de plantilla, mirando `ventana_hasta` del hilo con 10 minutos de margen. Desde el
1/oct/2026 la plantilla de utilidad se paga aunque la ventana esté abierta, y un mensaje
normal entra en los 1.000 gratis del mes. Si el texto falla igual (la ventana es nuestra
copia: 131047), se reintenta UNA vez como plantilla. El ahorro real está en los empleados;
a un cliente casi siempre se le escribe precisamente porque no ha escrito él.
Los textos de las plantillas están **copiados** en `TEXTOS` de `Code · Preparar envío`: una
plantilla nueva en `whatsapp-templates.json` se añade también ahí, o la bandeja y este
envío como texto no tienen su texto (pasó con las de notas hasta el 11/dic/2026).
**Decidido (11/dic/2026): a los empleados NUNCA se les manda por WhatsApp el teléfono del
cliente**, solo el enlace a la nota en el panel. El móvil del empleado suele ser el personal:
al pulsar un número no se puede garantizar con qué SIM sale la llamada (depende de cómo
tenga configurado el móvil), y WhatsApp ofrece además "Chatear con…" y la llamada de
WhatsApp, que salen desde su cuenta personal. Un toque equivocado y el cliente tiene su
número, sin vuelta atrás. El botón **Llamar** del panel se queda (decisión del usuario), y
desde el 11/dic/2026 está también en la **tarjeta de la nota** (layout `Aegora Tasks`), al
lado del contacto: antes había que abrir la nota, ir al contacto y llamar desde ahí.
Lo que protege el número personal al llamar desde el panel es el móvil, no nosotros: **al
dar de alta a un empleado con dos SIM, que ponga la del negocio como predeterminada para
llamadas** (iPhone: Ajustes > Teléfono > Línea predeterminada; Android: Ajustes > SIM >
Llamadas).

### Aviso mensual de fechas clave a los clientes (27/dic/2026, en prueba en `dev`)
Pedido para `jca`: a principio de mes, las fechas fiscales del mes, iguales para todos, por WhatsApp.
- **Las fechas viven en el panel** (`avisos_mensuales`: día de envío, mes, 1-3 fechas, `revisado`).
  `AVISO · Fechas del mes` corre cada día a las 10:00 y manda la fila de HOY a los contactos con
  «Cliente» marcado. Sin `revisado` no sale y la ejecución falla a la vista: se marca y se ejecuta a
  mano el mismo día. Un tenant sin filas no manda nada, así que no hay ajuste de encendido.
- Plantillas MARKETING (un parámetro de Meta no puede ir vacío ni tener saltos de línea):
  `aegora_calendario_mes_1/2/3` según cuántas fechas lleve el mes;
  `aegora_calendario_trimestre_1/2/3` en enero, abril, julio y octubre (lo decide el workflow por el
  mes), que dicen además «para liquidación del trimestre»; y `aegora_calendario_recordatorio` para una
  frase suelta (`es_recordatorio`, la frase va en `hito_1`; mayo y junio, la Renta). Los textos son los
  que pidió `jca`.
- **Sin baja automática de momento** (decidido 27/dic/2026): si un cliente pide no recibirlo, el
  negocio marca «Sin avisos mensuales» en su ficha (`contacts.sin_avisos`).
- **Toda fecha fiscal se saca del Calendario del contribuyente de la AEAT**, nunca se deduce.
  Primera carga de 2027: `directus/seed/jca-avisos-2027.json`, sin revisar. Marzo, agosto, septiembre
  y noviembre no tienen fila, a propósito (`jca`).

### Recordatorio de la víspera (11/nov/2026, en prueba en `dev`)
`RECORDATORIO · Citas de mañana` manda cada día a las 10:00 (Madrid) la plantilla
`aegora_recordatorio_cita` a cada cliente con cita `scheduled`/`confirmed` al día siguiente.
Si contesta ("no puedo, cámbiamela"), la ventana de 24 h se abre y lo lleva Lucía: el
recordatorio queda en la memoria de ese hilo, así que sabe de qué cita le habla.
- **Apagado por defecto: `RECORDATORIO_CITAS=true` en `tenant.env` lo enciende** (ajuste de
  `AJUSTES_TENANT`). Son mensajes de pago a clientes reales, y un tenant con datos de
  demostración no debe escribir a nadie. Solo `true` literal cuenta.
- **A las 10:00 y no por la tarde**: si el cliente anula, el negocio tiene el día para dar
  ese hueco a otro.
- **Qué no se manda**, y queda en `omitidos` de la ejecución con su motivo: cita pedida HOY
  para mañana (`reservada_hoy`: acaba de hablar con nosotros), contacto sin nombre
  (`sin_nombre`: la plantilla abre con "Hola {{1}}" y Meta no admite un parámetro vacío),
  sin móvil (`sin_movil`: un fijo español solo se intenta si la ficha dice `can_whatsapp`),
  y lo que ya salió hoy (`ya_enviado_hoy`).
- **El "ya salió" no necesita un campo nuevo**: se mira en `conversation_messages` de hoy,
  por hilo y por "tu cita del <día> a las <hora>", que es el texto que guarda
  `WHATSAPP · Enviar plantilla`. Solo cuentan los `enviado`, así que tras un fallo (plantilla
  sin aprobar, token caducado) se puede **re-ejecutar a mano el mismo día** y solo salen los
  que faltan. Y si una cita se mueve a mañana después de recordarla para otro día, el texto
  es otro y vuelve a tocar.
- Una cita = un recordatorio: dos citas mañana del mismo cliente son dos mensajes.
- Si una consulta a Directus falla, el workflow falla a la vista, como el resumen.

Sigue pendiente **enviar la política de privacidad por WhatsApp** cuando preguntan por sus
datos: necesita su propia plantilla (con la URL) y una tool que la dispare, porque no nace
de ninguna acción sobre una cita.

Pendiente antes de elegir plataforma: **webcall primero, sin teléfono** (los dos tienen SDK
web y ya existe la web del webchat), que quita de en medio toda la capa regulatoria; y un
bake-off Retell vs ElevenLabs con el mismo prompt y las tres tools de solo lectura, juzgado
por calidad de voz en español y latencia desde España. Lo demás que hay que resolver sí o
sí: aviso de que es una máquina (obligación de transparencia del Reglamento de IA, en vigor
desde agosto -- verificar con fuente legal), transferencia a una persona desde el día uno,
no pedir correos por voz (**confirmar por WhatsApp al mismo número**, que ya está montado),
y el número: **una gestoría no cambia el teléfono impreso en su puerta**, así que desvío
desde el suyo, no portabilidad.

## Tres tenants con alcances separados — decidido 18/sep/2026
`demo` era a la vez escaparate y banco de pruebas, y eso significa que una demo a un
cliente se puede romper porque estábamos tocando. Se separan:

| tenant | para qué |
|---|---|
| `demo` | demos a clientes. **No se toca para desarrollar.** |
| `dev` | desarrollo. Todo se hace aquí primero. |
| `ops` | la operación del propio negocio Aegora (lo que iba a ser `aegora-internal`). |

Eliminados (20/sep/2026): `aegora-internal` con `delete-tenant.sh`, y el stack `aegora`,
que no era un tenant sino la instalación original anterior al incidente — definida en
`compose/directus` y `compose/n8n`, con bases sin sufijo y roles `directus_app`/`n8n_app`.
`delete-tenant.sh` **se niega** a borrar el id `aegora` (protegido), y hace bien:
`aegora-postgres` y `aegora-caddy` comparten ese prefijo y son plataforma viva. Su
desmontaje fue manual; de `compose/` solo quedan `caddy` y `postgres`, que sí están en uso.

Dos cosas del legacy que NO se tocan: la red `aegora_backend` (dentro está
`aegora-postgres`) y **`/opt/aegora/secrets/restic.env`**, que era su configuración restic y
es a la vez el fichero de credenciales S3 compartido (`GLOBAL_BOOTSTRAP_CONFIG`) del que
dependen `demo` y `dev`.

**El camino de promoción es `dev -> git -> demo/ops`**, y ya existe:
`export-workflows.sh` + `snapshot-schema.sh` para capturar, `render-workflows.sh` +
`apply-schema.sh` para aplicar. Nada se edita a mano en `demo` ni en `ops`.

### La regla, en concreto: qué puede tocar `demo` y qué no

La regla general se olvida en cuanto `demo` se vuelve el tenant interesante. Pasó el
22/sep/2026: con la gestoría cargada y WhatsApp real, el despachador HTTP -- **código
nuevo sin probar** -- se desplegó ahí primero, igual que las optimizaciones de latencia.
Nadie lo decidió; simplemente era donde estaba la atención.

Así que la distinción práctica no es "no toques demo", que es demasiado vago:

| en `demo` | |
|---|---|
| **Leer**: medir ejecuciones, consultar la BD, mirar el panel, `--help`, cualquier dry-run | **sí, siempre** |
| **Aplicar algo ya probado en `dev`** (esquema, workflows, permisos, seeds) | **sí, es el camino** |
| **Estrenar** un workflow, un script o un cambio de esquema | **NO. A `dev` primero, aunque parezca trivial** |
| Editar a mano cualquier cosa | **nunca** |

La prueba para saber en cuál estás: **¿esto ya ha corrido en `dev`?** Si la respuesta es
no, no va a `demo` todavía -- por pequeño que parezca y aunque `dev` esté sucio de
pruebas. Para eso existe `reset-tenant-data.sh`.

Y un aviso para quien escriba los comandos (yo incluido): **si en una sesión te descubres
escribiendo `--tenant demo` para algo que acabas de crear, párate.** Ese es el síntoma.

### `--only` es para iterar en `dev`; a `demo` y `ops` se promociona ENTERO
`render-workflows.sh --only` existe para no reimportar 45 workflows por cada cambio de un
fichero mientras se itera. Usarlo para **promocionar** convierte el tenant destino en una
mezcla de versiones de días distintos, y no hay nada que lo avise: cada workflow importado
funciona, lo que falla es la combinación con los que se quedaron atrás.

Pasó el 23/sep/2026: `17 · CORE · Resolve Context` cambió el 22/sep y a `demo` solo le
habían llegado tres workflows por `--only` desde entonces. El síntoma --"el contacto no se
enlaza en demo y en dev sí"-- se leyó sucesivamente como permiso, como teléfono sin prefijo
y como esquema, antes de ver que `demo` corría sub-workflows de otra semana.

La regla:

| destino | cómo |
|---|---|
| `dev` | `--only` libremente, es para eso |
| `demo` / `ops` | `render-workflows.sh --tenant X` **sin `--only`**: PLAN, revisar la línea de secretos de WhatsApp y Retell, y `--apply` |

**Desde el 1/dic/2026 el render completo es incremental**, así que ya no hay excusa de tiempo
para el `--only`. Antes publicaba los 45 uno a uno: cada `publish:workflow` arranca un CLI de
n8n (~6 s), en serie, y eran unos 5 minutos aunque el release tocara dos. Ahora
`workflow-diff.py` compara lo renderizado con el export del tenant (nombre, nodos, conexiones,
ajustes, y si está publicado en su última versión) y **solo importa y publica lo que difiere**.
El PLAN dice cuántos y, de cada uno, el primer punto en que difiere. Si no cambia nada, no
reinicia n8n. El tenant queda tan entero como reimportándolo todo, y `--todos` fuerza lo de
antes. Si el PLAN da por cambiados workflows que no se han tocado, es que n8n retoca algo al
importar: el detalle dice qué, y se ignora en `forma()` de `workflow-diff.py`.

Cuando sí hay cambios, el render reinicia n8n: se hace en un momento en que no haya una demo
en curso. Si algo en `demo` está despublicado a propósito, va a volver a activarse, y eso
tiene que estar escrito aquí para que no sorprenda.

**`onboard-tenant.sh` va por detrás de los scripts que existen.** Encadena create, deploy,
esquema, acceso técnico, UI, español, booking, publicación, backup y operaciones — pero NO
llama a `configure-n8n-service.sh` (sin él Lucía no puede leer nada), `configure-tenant-role.sh`,
`configure-directus-views.sh`, `configure-directus-presets.sh` ni `render-workflows.sh`. Un
tenant creado solo con él sale sin permisos para el agente y sin workflows. Levantar `dev` y
`ops` a mano es la oportunidad de fijar el orden real antes de encerrarlo en el orquestador.

**Crear un tenant limpio destapa lo que `demo` tapaba.** Cuatro en el primer intento con
`dev`, ninguno visible desde `demo`: el rol booking obligatorio en los backups, los scripts
de configuración encadenados sin esperar a que Directus vuelva de un reinicio, la receta de
snapshot con tubería en el mensaje final de `configure-directus-views.sh`, y la publicación
sin comprobar DNS. Conviene esperar más, y son justamente el motivo de hacerlo a mano.

**El DNS de un tenant son CUATRO subdominios, no el dominio a secas**: `panel.`, `n8n.`,
`lucia.` y `reservas.` bajo `${BASE_DOMAIN}`. Un comodín `*.<dominio>` los cubre. Si faltan,
todo se despliega y publica correctamente y el tenant es inalcanzable: Caddy no puede pedir
certificado porque nadie llega hasta él, así que su log ni siquiera tiene errores.
`publish-tenant.sh` ahora lo comprueba y lo dice al final.

Primer ejemplo, en el primer
intento: `backup-tenant.sh` exigía `POSTGRES_BOOKING_USER`, que `create-tenant.sh` dejó de
escribir cuando Booking V1 pasó a usar `directus_<tenant>`. `demo` y `aegora-internal` son
anteriores al cambio y lo tienen, así que sus backups funcionaban; el backup de cualquier
tenant creado después habría muerto en la primera ejecución. Corregido: el rol booking es
opcional. Conviene esperar más de estos, y son justamente el motivo de hacerlo a mano.

**Borrar un tenant deja residuos que hay que conocer**: `delete-tenant.sh` ya para sus
timers de systemd (antes no, y `aegora-internal` siguió fallando backups cada noche tras
borrarlo), pero NO borra su bucket remoto (a propósito) ni sus certificados de Caddy (que
caducan solos en 90 días).

**Ojo con `booking_<tenant>`**: los tenants creados antes del cambio a Booking V1 conservan
esa base Y las referencias en `tenant.env` y en su `backup.manifest.json` -- que incluye la
base **y un `persistent_path`**. Borrar la base sin quitar las dos referencias deja el
backup del tenant fallando. Pasó con `demo` el 18/sep, por recomendar el `dropdb` leyendo
solo media frase de este documento.

Backups por tenant: `demo` está en lista blanca para las credenciales S3 compartidas;
cualquier otro exige `--allow-shared-s3-credentials` o `--s3-credentials-file`. `dev` va con
compartidas (no tiene datos de valor por diseño); **`ops` debe llevar credencial dedicada**,
porque es el único tenant cuyos datos son de Aegora y valiosos. Crear esa llave en Hetzner
ANTES de lanzar el onboarding, o para en la etapa 7/8.

## Alta de un tenant de cliente: el orden real (jca, 13-14/oct/2026)
El primer cliente de pago (`jca`, `jca.aegora.es`, JCA Audiconsult) fijó el orden, porque
`onboard-tenant.sh` sigue sin hacerlo todo:

1. **Antes**: DNS `*.<tenant>.aegora.es A 185.200.244.81` y una clave S3 propia en
   `/root/<tenant>-s3.env` (600). Hetzner da acceso a TODOS los buckets del proyecto, así
   que aislar de verdad es un proyecto de Hetzner aparte.
2. `onboard-tenant.sh --stage prepare --s3-credentials-file ...` (PLAN -> `--apply`). El
   bucket y la contraseña de restic los crea él.
3. **Copiar fuera del VPS** `RESTIC_PASSWORD` (`secrets/restic.env`) y la contraseña de admin
   de Directus (`secrets/directus.env`). El backup va cifrado con la contraseña de restic:
   si el VPS se pierde, como en abril, sin esa copia los backups no se abren.
4. `set-tenant-config.sh` con los ajustes del negocio (`CONTACTO_PEDIR_EMPRESA=true` en
   una gestoría). Los `configure-*` que `onboard-tenant.sh` no lanza los pone
   `actualizar-tenant.sh` en el paso 6.
5. `--stage publish` cuando el DNS responda.
6. Cuenta de propietario de n8n, las seis credenciales a mano (`Directus`, `Booking API`,
   `OpenAI account`, `Postgres account`, `Tool Dispatcher`, `WhatsApp` -- esta con un valor
   provisional si aún no hay número: el render exige que existan todas) y
   **`actualizar-tenant.sh --tenant X --apply`**, que completa todo lo demás (configure-*,
   booking, workflows) y deja el tenant registrado en el release del checkout.
7. **WhatsApp, cuando el cliente tenga número** (`jca`: 30/nov/2026, a la primera, con este
   orden; detalle en `n8n/WHATSAPP.md`). Portfolio, método de pago y app de Meta son del
   cliente (ver "Coexistencia"). Token de usuario del sistema con la app Y el WABA
   asignados -> `secrets/whatsapp.env` (root, 600, los cinco `WHATSAPP_*`) -> credencial
   `WhatsApp` de n8n con el token de verdad -> `render-workflows.sh` **sobre el tag** (el PLAN
   tiene que decir `se rellenan desde`) -> **solo entonces** el webhook en Meta (`messages`, y
   `smb_message_echoes` + `account_update` si hay coexistencia): Meta verifica contra el adapter ya renderizado
   -> `subscribed_apps` -> `whatsapp-templates.sh` (`OK`, no `AJENO`) -> mensaje de prueba.
   Hasta el 30/nov el PLAN de `actualizar-tenant.sh` decía "secretos completos" en un tenant
   **sin** `whatsapp.env`: solo avisaba de los incompletos, no de los que no existen.
   **Y el mensaje de prueba tiene que ser una PLANTILLA, no solo una conversación**
   (10/dic/2026). En `jca` las conversaciones funcionaron desde el primer día y ninguna
   plantilla se entregó: el WABA no tenía **país y moneda de facturación** configurados.
   Meta acepta el envío (devuelve `wamid`, n8n lo da por `enviado`) y segundos después manda
   un estado `failed` con `131042 Business eligibility payment issue`. Los mensajes dentro de
   la ventana son `free_customer_service` y no pasan por facturación, así que no lo destapan.
   Lo que había en `jca`: **la tarjeta existía en el portfolio pero no estaba asignada a
   ninguna cuenta y seguía en dólares**. Primero el error decía "currency is not configured"
   y, puesta la moneda, "errors related to your payment method". Se arregló en el Business
   Manager del cliente: Facturación y pagos -> **asignar el método de pago a la cuenta de
   WhatsApp Business**, que es cuando pide región y moneda (España, EUR). Que la tarjeta
   aparezca en el portfolio no significa que pague los mensajes.
   **Desde el 10/dic/2026 el adapter recoge esos `failed`** (`tipo: estado_fallido`) y pasa a
   `fallido`, con el error de Meta, la fila de `conversation_messages` de ese `wamid`. Solo
   las que lo guardan: plantillas y mensajes del gestor. Las respuestas normales de Lucía no
   guardan `wamid`; van dentro de la ventana y no pasan por facturación.
   Y si Lucía no contesta, la salida de Entry dice por qué en `motivo_silencio`
   (`modo_humano`, `silencio_movil`, `duplicado`), a la vista en la ejecución del adapter.

Lo que salió por ser el primer tenant creado en semanas: `create-tenant.sh` no exportaba
`TENANT_SECRETS_DIR`, que usa la plantilla del manifiesto de backup desde el 20/sep, y
**ningún tenant nuevo se podía crear** -- fallaba con rollback. Al tocar una plantilla de
`templates/tenant-stack/`, cruzar sus `${...}` con la lista `export` de `create-tenant.sh`.

**OpenAI: una API key por tenant, todas dentro de la cuenta de OpenAI de Aegora** (decidido
14/oct/2026). Es la forma de ver el coste de cada cliente por separado. Mejor como un
**Project por tenant** dentro de la organización: el uso y el gasto se ven por proyecto y se
le puede poner presupuesto y alertas a cada uno. La credencial `OpenAI account` de cada n8n
lleva la key de su proyecto, nunca una compartida. Ojo con lo que esto NO cambia: **los
límites por minuto son de la organización**, no de la key, así que separar keys no da más
cupo -- los 30.000 TPM de `gpt-4o` siguen siendo de todos a la vez (ver "Límite por minuto
de OpenAI").

## Reservas de la demo desde aegora.es (21-22/oct/2026, probado en `dev`)
Tres workflows (`WEB · Disponibilidad`, `WEB · Reservar`, `WEB · Invitación con Meet`) que usa
la isla de reservas de `aegora-web`. Contrato y decisiones en `n8n/WEB-RESERVAS.md`. Lo que no
se puede olvidar:
- **Desactivado salvo `WEB_SERVICIO`** en `tenant.env`: vacío = `404` a todo. Solo `dev` y `ops`
  lo ponen. Es una herramienta de Aegora para captar clientes, no algo de los tenants (ellos
  reservan por Lucía).
- El token del Booking API nunca sale de n8n; la web solo ve fechas, horas y plazas.
- La invitación la manda **Google Calendar desde `equipo@aegora.es`** (credencial `Google
  Calendar`, que tiene que existir en TODOS los tenants aunque sea sin conectar, o el render
  falla). Si el servicio es en grupo, las reservas de un mismo hueco comparten sala de Meet;
  en `ops` la demo es individual (1 plaza, 30 min, de lunes a viernes de 09:30 a 15:30 desde el 27/nov/2026).
- **Tras la invitación, un WhatsApp** (`aegora_cita_web`, 12/nov/2026, en prueba en `dev`) con
  día, hora y enlace de Meet, pidiendo que confirme que le ha llegado. Es también el camino
  para las citas que el equipo reserva desde la web con los datos de una llamada: más rápido
  que el panel, y el cliente recibe correo y WhatsApp. Solo si Google creó la invitación.
- **Y un correo al equipo** (`AVISO · Reserva por correo`, 12/nov/2026, en prueba en `dev`) con
  los datos de la reserva y `Reply-To` a quien reservó. **También con las reservas de Lucía**
  (`LUCÍA · TOOL · Reservar`, todos los canales): esas no llevan Meet, y el aviso es la señal
  para mandarlo. Los datos se leen de la cita en Directus. Solo si `AVISO_RESERVAS_EMAIL` está en
  `tenant.env` (en `ops`, `equipo@aegora.es`). Sale por la API de Gmail con la credencial
  `Gmail` (Google OAuth2 genérica, scope solo `gmail.send`), que **tiene que existir en TODOS
  los tenants**, como la de Calendar, aunque sea sin conectar.
- **`ops` probado el 22/oct/2026** (reserva + invitación con Meet), y `aegora.es` ya sale de este
  VPS. La web se compila con `PUBLIC_RESERVAS_URL=https://lucia.ops.aegora.es/webhook`; como
  `web.dev.aegora.es` sirve la misma release, la previsualización también reserva en `ops`.

## Datos de demostración por vertical — pedido, sin construir (21/sep/2026)
Dos conjuntos para enseñar la plataforma a un cliente sin que parezca un tenant vacío:

- **Gestoría**: 3 empleados (Arturo, Juan, Carlos), servicios típicos del ramo,
  disponibilidad y una KB de gestoría.
- **Gimnasio**: **clases en bloque con N plazas** — varias personas se apuntan al mismo
  hueco.

**Motor de clases en grupo: hecho (2/oct/2026)** -- `resources.capacity` = plazas por hueco
(contrato §6.10 de `aegora-booking`). Cada asistente es una cita propia; una cita del mismo
servicio a la misma hora exacta ocupa plaza y cualquier otra solapada bloquea el hueco. La
disponibilidad devuelve `group`/`seats_left`, y `consultar_disponibilidad` pasa `plazas` al
agente solo en clases. Primer uso previsto: que los potenciales clientes de Aegora reserven
la demo. Lo de abajo es el razonamiento de antes de hacerlo.

**El de gimnasio NO se podía montar con datos: le faltaba motor.** El modelo V1 es
`service_resources` como pool OR y una cita ocupa un recurso; una clase de 19:00 con 12
plazas es otra cosa -- la capacidad vive en el hueco, no en el recurso. `availability` hoy
devuelve libre/ocupado, no plazas restantes, y `book` bloquea el hueco con la primera
reserva. `appointment_resources.role = participant` **no sirve** para esto: es un recurso
que acompaña a la cita, no una persona que ocupa una plaza. Es trabajo de
`aegora-booking`, y está en la lista de pendientes como "soporte de clases en grupo".
Conviene decidir dónde vive la capacidad (¿en `services`? ¿en `availability_rules`?) antes
de tocar nada.

**Un tenant solo puede enseñar una vertical a la vez**: servicios, empleados y KB son de
todo el tenant. Así que o son dos tenants de demo (~1 GiB cada uno según el modelo de
capacidad medido) o un script que carga y reinicia el conjunto. Se hizo lo segundo:

- `directus/seed/<conjunto>.json` — los datos. Las referencias entre colecciones van por
  `_ref`/`@ref` y **no por UUID**: los ids los genera Directus al insertar, así que un
  seed con UUIDs dentro solo se podría cargar una vez y en un tenant.
- `directus/seed/load-seed.sh --tenant X --set gestoria [--apply]` — idempotente por clave
  natural. Lo que ya existe se reutiliza y **no se modifica**: si alguien ajustó un horario
  durante una demo, recargar no se lo pisa. No borra nada.
- `directus/seed/reset-tenant-data.sh --tenant X [--apply --yes-destroy-data]` — vaciar.
  Es otra orden y no una bandera de la anterior, porque tiene otros riesgos. Exige la
  segunda bandera aparte **porque `--apply` se escribe cincuenta veces al día y esto no se
  deshace**, y **se niega en seco con `ops`**, el único tenant cuyos datos son de Aegora.
  Borra en una transacción y en orden de claves ajenas: a medias dejaría servicios sin
  recursos, que es peor que no empezar.

Del conjunto de gestoría, lo que lo hace útil: **los tres empleados tienen horarios
distintos a propósito**. Uno donde todos atienden a la vez no enseña nada -- la gracia es
que Lucía ofrezca huecos diferentes según el servicio, porque cada servicio lo dan
personas distintas.

## Sincronización con el calendario del cliente (Google / Outlook) — Outlook fase 1 construida (ver abajo)
El layout Calendario de Directus **no admite color por evento** (sus únicas opciones son
plantilla, campo inicio, campo fin y primer día) y además **renderiza la plantilla como
texto plano**: un `display` de etiquetas se ve con chips en Tarjetas, pero pelado en el
calendario. Conclusión tomada el 16/sep/2026: **no se construye un layout de calendario
propio**. Es de los componentes de UI más caros de mantener, cada versión de Directus lo
pone en riesgo, y compite con una superficie que el cliente ya prefiere: su móvil.

La inversión va a la sincronización, que además **ya está prevista en el modelo**:
`appointments.external_provider`, `appointments.external_event_id`, `appointments.calendar_id`
y la colección `calendars`. El handover dice que la plataforma ya hizo sync bidireccional
Directus↔Google y Directus↔Outlook antes del incidente, con una regla de diseño que sigue
vigente: *los IDs de proveedor no entran en el núcleo del dominio, Google/Outlook son
adaptadores*.

Decisiones cerradas:
- **Un calendario por empleado**, no uno del negocio (el modelo ya apunta ahí con
  `calendars.resources`).
- **Directus manda** cuando los dos lados cambian la misma cita.

Fases, por orden de valor:
1. **Salida** (Aegora → su calendario): las citas le llegan al móvil. `external_event_id`
   ya existe para no duplicar al reenviar.
2. **Entrada como bloqueos** (sus eventos → disponibilidad): si el dueño se pone el dentista
   el jueves a las 11, Lucía deja de ofrecer esa hora. **Es lo que de verdad diferencia el
   producto**, y toca el Booking API, no solo n8n (handover §505).
3. **Bidireccional real**: mover en Outlook actualiza Aegora. Conflictos, webhooks,
   renovación de tokens. No antes de que un cliente la pida.

**Forma del OAuth — decidido en dos tiempos.** El problema no es el protocolo (sería
OAuth 2.1, o sea 2.0 con PKCE obligatorio y sin flujo implícito ni password grant: eso es
*cómo* se implementa, no *quién registra la app*), sino **quién es dueño del registro**:

1. **Ahora — app en el directorio del propio cliente, registrada por Aegora** durante el
   onboarding (no la registra el cliente: se le ayuda). Al ser una app interna de su
   organización **no pasa por la verificación de Google**, que es lo que bloquearía el
   producto semanas. Además el radio de explosión es menor: unas credenciales filtradas
   afectan a un cliente, no a toda la cartera.
   Cuesta: tiempo de Aegora por cliente, y **los client secrets caducan** (Azure, máx. ~24
   meses) con **fallo silencioso** — si se va por aquí, la caducidad va en el modelo y avisa
   sola. Solo es limpio con Microsoft 365 / Google Workspace propios: con un Gmail suelto la
   app es "externa", vuelve la verificación, y en modo *testing* los refresh tokens caducan
   a los pocos días.
2. **Después — app propia de Aegora, multi-tenant** (el cliente solo pulsa "conectar"),
   cuando el montaje manual y la rotación de secretos sean el cuello de botella.

**Lo que hace que esto no sea arriesgado**: las dos se implementan igual si el almacén
guarda `client_id`/`client_secret` **por tenant** desde el día uno y refresh tokens por
empleado. La opción 2 es el caso en que ese `client_id` resulta ser el mismo para todos, y
cambiar de modelo es configuración, no reescritura.

Los tokens NO caben en `secrets/` del tenant (son por empleado, dinámicos y se renuevan):
van en una colección de Directus ligada a `calendars`, cifrados y **sin lectura para el rol
de gestor**.

**Qué pide la verificación de Google** (para cuando toque; estas políticas cambian a
menudo, verificar antes de planificar): depende de si el scope de calendario es *sensible*
(verificación) o *restringido* (verificación **+ auditoría de seguridad anual de un
tercero**, cara) — creo que es lo primero, y **ese dato es el que decide semanas vs. meses**.
Asumiendo sensible: dominio verificado, política de privacidad publicada con la cláusula de
*Limited Use*, términos, home que explique la app, **un vídeo enseñando el flujo de
consentimiento y el uso de cada permiso** (la que pilla por sorpresa), justificación permiso
a permiso y usar el scope más estrecho que sirva. Históricamente de 2 a 6 semanas.
En Microsoft no hay revisión equivalente: es *publisher verification* (alta en el programa de
partners + verificar dominio), que solo quita el aviso de "app no verificada".
Casi todo eso —dominio, home, términos, política de privacidad real— **hace falta igualmente**
como empresa. El aviso de privacidad de Lucía ya apunta a la política real
(`https://aegora.es/politica-privacidad`) por defecto; es el token `__PRIVACY_POLICY_URL__`
y un negocio con la suya pone `PRIVACY_POLICY_URL` en su `tenant.env` (con
`set-tenant-config.sh`) y renderiza los workflows. **`jca` tiene la suya desde el 10/dic/2026**
(`https://jcaaudiconsult.com/politica-de-privacidad/`). El render solo cambia el botón del
aviso en **WhatsApp** (`privacy_policy_url` del `Config` de Entry). En **webchat** el aviso
lo pinta el widget con su atributo `data-privacy-url`, que pone **la página que lo
incrusta** (la web del cliente, o su maqueta en `n8n/webchat/maquetas/`).
**La web de `aegora.es` sale de este VPS desde el 22/oct/2026** (repo `aegora-web`, Astro
estático; antes era GoHighLevel). La sirve `compose/caddy/sites/aegora-web.caddy`, la misma
release en `aegora.es` y en `web.dev.aegora.es` (esta con `noindex`); `www` y las URLs viejas de
GHL redirigen con 301. **Si el VPS cae, cae también la política de privacidad que enlazan
todos los tenants**: una réplica del mismo build en un CDN es el paso pendiente para eso. Esa ruta
`/politica-privacidad` tiene que sobrevivir a la migración tal cual: la enlazan todos los
tenants. Lo que la web necesita de aquí (volumen y bloque en Caddy, tenant `ops`, webhooks
públicos para reservar la demo) está escrito en el `CLAUDE.md` de ese repo.

## Calendario de cada empleado como enlace `.ics` — lo que se usa (7/oct/2026)
**La sincronización por defecto NO es Outlook: es un enlace de suscripción.** Muchos pequeños
negocios ven el correo en Outlook sin tener Microsoft 365: es un buzón IMAP de su hosting
(el primer cliente real, `jcaaudiconsult.com`, tiene `MX 10 mx.jcaaudiconsult.com`). Ahí no
hay calendario en la nube al que escribir. Un `.ics` lo añade cualquier calendario --
Outlook, Google, iPhone -- sin licencias, permisos ni secretos. Se acepta que sea solo de ida.

- `CALENDARIO · ICS` sirve `GET https://lucia.<dominio>/webhook/calendario?k=<clave>`, con las
  citas que el empleado ATIENDE (`primary`) desde 30 días atrás hasta 180 adelante. Se genera
  entero en cada petición: una cita anulada simplemente deja de estar. Una clase en grupo es
  un evento con los apuntados.
- **Quién atiende la cita se decide en código, no con un filtro de Directus.** El primero
  usaba `recursos._some -> resource_id.employee_id`, y Directus lo **ignoraba sin dar
  error**: los filtros de estado y fecha sí se aplicaban, así que la respuesta parecía buena,
  pero cada enlace llevaba las citas de todo el negocio. Se vio porque una demo cuyo recurso
  no tiene empleado salió en el calendario de Arturo (8/oct/2026). Un filtro relacional
  sobre una O2M no se da por bueno sin ver que de verdad excluye algo.
- `employees.calendario_token` lo pone **la base de datos** (`directus/sql/sync-calendario-ics.sql`,
  `gen_random_uuid()`): en los Code node no hay criptografía. **Vaciarlo invalida el enlace**
  y el trigger pone otra clave. Un empleado dado de baja deja de publicar.
- `employees.calendario_url` lo escribe el mismo workflow cada 5 min, porque depende de la
  dirección pública del tenant (token `__WEBHOOK_PUBLIC_URL__` = `https://${WEBHOOK_HOST}`), que
  la base de datos no conoce. Por eso n8n tiene `update` sobre `employees`.

**Lo que hay que decirle al cliente, porque no lo controlamos:** el retraso lo pone su
calendario, no Aegora. El `.ics` pide refrescar cada 15 min y el iPhone lo respeta, pero
**Outlook y Google van a su ritmo -- horas, y Google hasta un día --**. Sirve para planificar
la semana, no para enterarse de una cita reservada hace diez minutos; para eso están el
panel y el resumen diario de las 8:00.

**Y una cuestión de datos:** quien tenga el enlace ve nombre, empresa y teléfono de los
clientes del empleado. Al suscribirse desde Outlook.com o Google, son sus servidores los que
lo descargan. Va en el aviso del campo y es motivo para no reenviar el enlace.

## Google Calendar del empleado: lo ocupado bloquea huecos y las citas se escriben (15/dic/2026, en prueba en `dev`)
Para el empleado con una cuenta de Google personal (Gmail, sin Workspace; el primero, Arturo
de `jca`). OAuth con la app de Google Cloud de Aegora (la misma de las credenciales `Google
Calendar` y `Gmail` de `ops`), `secrets/google.env` en el VPS (`GOOGLE_CLIENT_ID`,
`GOOGLE_CLIENT_SECRET`), que `render-workflows.sh` mete en los `Config` como secretos.

**Dos calendarios a propósito, y es lo que evita que una cita se bloquee a sí misma**: lo
ocupado se lee SOLO del calendario principal (`freeBusy`: inicio y fin, sin títulos, con las
repeticiones ya resueltas), y nuestras citas se escriben en un calendario secundario
**«Citas Aegora»** que crea la propia app y que no se lee nunca. Por eso los permisos son
`calendar.freebusy` + `calendar.app.created` (+ `openid email` para saber qué cuenta
conectó), y **no** `calendar.events`: la app no puede leer ni tocar sus otros eventos.

    alta: fila en `conexiones_google` (panel, admin) -> `GOOGLE · Ocupado` escribe `enlace`
      -> se le manda al empleado -> `/webhook/google/conectar?k=` -> pantalla de Google
      -> `/webhook/google/vuelta`: token, comprueba los dos permisos, crea «Citas Aegora»,
         guarda `refresh_token` -> un trigger marca sus citas futuras como pendientes
    lectura (cada minuto): `GOOGLE · Ocupado` -> `GOOGLE · Ocupado de uno` por conexión
      -> `freeBusy` de 60 días -> `bloqueos_externos` (solo la diferencia: borrar todo y
         volver a crear dejaría un instante sin bloqueos)
      -> el Booking API los cuenta como una cita de otro servicio (contrato §6.8 y §6.11)
    escritura (cada 15 s): `GOOGLE · Citas`, el diseño de `CALENDARIO · Outlook` (marca
      `calendario_pendiente`, filas en `calendar_sync` con clave `google:<cita>`)

- **Por qué no es instantáneo** (decidido 15/dic/2026): escribir va cada 15 s (una pasada
  sin nada pendiente es una consulta y no guarda ejecución); leer lo ocupado, cada minuto.
  La lectura no puede ser por aviso: los avisos de Google (`events.watch`) piden un permiso
  que lee todos los eventos con su título, y se eligió `calendar.freebusy` a propósito.
- **Si la lectura falla, los bloqueos de la anterior se quedan**: mejor un hueco de menos
  que ofrecer una hora en la que no está. Un `invalid_grant` (quitó el permiso, cambió la
  contraseña) deja la conexión en `error` con el motivo: hay que volver a mandarle el enlace.
- El evento **no lleva el teléfono del cliente**, solo nombre, empresa, notas y el enlace a
  la cita en el panel: es el móvil personal del empleado (misma decisión que los avisos por
  WhatsApp). Y dice que cambiarlo ahí no avisa al cliente: es solo de ida.
- El id del evento lo ponemos nosotros (la clave en hex): una creación repetida da 409 en vez
  de un duplicado, y una cita anulada que vuelve se restaura con el PUT.
- **Una clase en grupo es UN evento cuya clave lleva la hora** (`google:grupo:<recurso>|<inicio>|<servicio>`),
  así que quien se cambia de hora pasa a OTRA clave. Hasta el 15/dic/2026 el evento de la
  clase de antes se quedaba en el calendario (probado en `dev`: mover una cita dejaba el
  evento viejo y creaba otro). Ahora `calendar_sync.citas` guarda qué citas lleva cada evento,
  y `Code · Eventos de antes` recalcula los que nombran una cita pendiente: se rehacen con
  quien quede o se borran. Las filas escritas antes de eso no tienen `citas`: su evento viejo
  se borra a mano en «Citas Aegora».
- El gestor no ve ninguna de las dos colecciones (sin permiso: `conexiones_google` guarda el
  permiso de Google). n8n tiene `delete` sobre `bloqueos_externos`, nada más.
- **Verificación de Google pendiente**: con estos permisos (sensibles) la app pide
  verificación; mientras no la tenga, quien conecta ve "Google no ha verificado esta app" y
  la app cuenta hasta 100 usuarios en total. Para `dev` y para Arturo basta.
- **Orden de despliegue**: el esquema (tabla `bloqueos_externos`) ANTES del Booking API que la
  lee, o la disponibilidad falla entera. Por eso en `demo`/`ops`/`jca` llega con el release
  que sube `BOOKING_REF`, cuyo `actualizar-tenant.sh` aplica el esquema antes del booking.
- Si algún día se saca `CALENDARIO · Outlook` de `n8n/aparcados/`, los dos comparten
  `calendario_pendiente` y el primero que desmarque deja al otro sin enterarse: habría que
  darle a cada uno su marca.

## Sincronización Aegora → Outlook: fase 1 construida y APARCADA (7/oct/2026)
**Aparcada hasta que haya un cliente con Microsoft 365** (`n8n/aparcados/`, fuera del render).
Probada hasta el token: sale bien, con `aud` Graph y `roles: Calendars.ReadWrite`, y Graph
contesta 401 porque el directorio de pruebas no tiene Exchange Online. El interruptor
`employees.sincronizar_calendario` y la colección `calendar_sync` están ocultos en
`base.yaml` mientras tanto, y el trigger que marca `calendario_pendiente` sigue activo sin que
nadie lo lea (es inofensivo). Para reactivarla: `n8n/aparcados/README.md`.

`CALENDARIO · Outlook` deja el calendario de Outlook de cada empleado como dice Aegora. Solo
en ese sentido: lo que se cambie en Outlook no vuelve (fase 3), y el pie de cada evento lo
dice para que nadie mueva una cita desde el móvil creyendo que avisa al cliente.

Piezas, y por qué cada una:
- **`appointments.calendario_pendiente`** lo pone un trigger (`directus/sql/sync-calendario.sql`)
  en `appointments` (alta o cambio de hora, estado, contacto, servicio, título o notas),
  `appointment_resources` (cambia quién atiende) y `employees` (activa o desactiva la
  sincronización, o cambia de email: se marcan sus citas futuras). La base de datos lo ve
  TODO -- Booking API, panel y el trigger de supresión --; un Flow o un webhook solo verían
  su parte. El trigger compara columnas, así que el desmarcado de n8n no re-marca: sin esa
  comparación sería un bucle.
- **El workflow sondea cada minuto** (`saveDataSuccessExecution: none`, como el enviador del
  relevo) y **recalcula desde cero** qué tiene que haber: crear, actualizar, mover de buzón,
  borrar o nada. Marcar de más no hace daño. Desmarca solo si la cita no cambió mientras
  tanto (`updated_at` igual) y si la fila se guardó; un fallo deja la cita pendiente y no
  insiste más de una vez cada 15 min (`esperar`).
- **`calendar_sync`**: qué evento de Outlook es cada cita (`clave`, `buzon`,
  `external_event_id`, `estado`, `error`). Los ids del proveedor no entran en `appointments`,
  como pide el handover. Sin `delete` para n8n: una cita anulada deja la fila en
  `sin_evento`. **Si una cita no llega al calendario, el motivo está en `error`.**
- **Una clase en grupo es UN evento** (`clave` = `grupo:<recurso>|<inicio>|<servicio>`) con la
  lista de apuntados. Limitación conocida: si una cita sale de una clase por cambio de hora,
  el evento de la clase de antes no se rehace hasta que esa clase vuelva a cambiar.
- **Buzón** = `employees.email` del recurso `primary`, solo con `sincronizar_calendario`
  activo y el empleado `active`. Tiene que ser el **UPN** del usuario en Microsoft 365.

**Autenticación: client credentials, sin inicio de sesión por empleado.** Credencial de n8n
`Microsoft Graph`, tipo **OAuth2 API** con grant **Client Credentials** (token URL
`https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/token`, scope
`https://graph.microsoft.com/.default`), creada a mano en cada tenant como la del despachador.
El secreto vive cifrado en n8n, no en Git ni en `secrets/`. Permiso en Entra:
`Calendars.ReadWrite` **de aplicación**, con consentimiento de administrador concedido.

**Un permiso de aplicación necesita buzones de Exchange Online, o sea licencias de Microsoft
365.** Un "Default Directory" de Azure sin licencias registra la app y concede el permiso sin
problema, y luego Graph contesta `MailboxNotEnabledForRESTAPI`. La sincronización de antes del
incidente no era prueba de lo contrario: aquellos workflows (los "DESEDE outlook" incluidos)
eran todos de **Google Calendar** contra un Gmail personal con OAuth delegado; de Microsoft solo
había un nodo HTTP vacío.

**Como `render-workflows.sh` exige todas las credenciales que usan los workflows, al sacarla
de `n8n/aparcados/` la credencial `Microsoft Graph` tiene que existir en TODOS los tenants**
antes del siguiente render. Por eso está aparcada fuera y no simplemente despublicada.

## En los Code node de n8n NO hay criptografía (n8n 2.31, task runner)
Dos puertas cerradas, comprobadas ejecutando (en el editor no se ve ninguna):
- `require('crypto')` -> **`Module 'crypto' is disallowed`**.
- **`globalThis.crypto` es `undefined`**, así que tampoco hay Web Crypto.

Lo que sí hay: `TextEncoder`, `Buffer`, `atob` (`typeof` = `function`).

**La salida es el nodo `Crypto` de n8n**, que corre en el proceso principal y no pasa por
el sandbox. `WHATSAPP · Adapter` valida `X-Hub-Signature-256` en tres pasos:
`Code · Clasificar y normalizar` (saca el cuerpo crudo y prepara `_raw`/`_sig`/
`_app_secret`) -> `Crypto · HMAC del cuerpo` (HMAC-SHA256, hex, en `_hmac`) ->
`Code · Verificar firma` (compara en tiempo constante, aplica `require_signature` y
**borra los campos temporales** para que el App Secret no siga viajando).

Detalles que importan si se toca:
- El **GET de verificación** de Meta no viene firmado: lleva `firma: 'no_aplica'` y la
  puerta de `require_signature` lo excluye explícitamente. Exigir firma ahí rompería el
  alta del webhook.
- El nodo Crypto va con `onError: continueRegularOutput`. Si falla, el item sigue sin
  `_hmac` y `Verificar firma` lo dice ("el nodo Crypto no devolvió _hmac") en vez de
  tumbar el webhook.

Hubo una versión con **HMAC-SHA256 en JS puro** incrustado en el Code node (commit
8808fff). Funciona y está verificada contra los vectores del RFC 4231, pero es la última
bala, no la primera: se llegó a ella por preferir la opción demostrable en local antes que
la ortodoxa. Si algún día el nodo Crypto no sirve, está en el historial.

Tercera opción, no usada: `NODE_FUNCTION_ALLOW_BUILTIN=crypto` en el `.env` del
contenedor. Es perfectamente viable en un tenant existente (editar el `.env` renderizado y
reiniciar); se descartó solo porque relaja el sandbox de todos los Code node para arreglar
uno. **No es cierto que no se pueda cambiar la configuración de un tenant ya creado** --
lo que falta es la automatización (`render-tenant-config.sh`), no la posibilidad.

**Antes de apoyarse en cualquier builtin o global dentro de un Code node, probarlo
ejecutando.** Han fallado, por este orden: `$env`, `require('crypto')`, `globalThis.crypto`.
Y muy probablemente `URLSearchParams` (15/dic/2026): `GOOGLE · Conectar` devolvía una página
en blanco con una clave válida, era el único builtin nuevo del camino, y al cambiarlo por
`encodeURIComponent` funcionó a la primera (la ejecución fallida no llegó a mirarse). Y la
página en blanco es lo que da un webhook `responseNode` cuyo flujo se cae antes de responder:
por eso sus Code node llevan ahora `continueErrorOutput` hacia una página de error.

## Cuántos tenants caben en la VPS — medido bajo carga (18/sep/2026)
VPS: **15 GiB, 8 núcleos, SIN swap**. Medido con `scripts/loadtest/webchat-load.sh` contra
`demo`, tres pasadas de 3 turnos por conversación:

| simultáneas | reposo antes | pico n8n | p50 | p95 | errores |
|---|---|---|---|---|---|
| 5  | 502 MiB | 598 MiB | 7,0 s | 12,0 s | 0 |
| 20 | 602 MiB | 786 MiB | 8,0 s | 14,3 s | 0 |
| 40 | 428 MiB | 942 MiB | 12,5 s | 19,0 s | 0 |

**La memoria se devuelve, pero tarda minutos, no segundos.** La tercera pasada arrancó en
428 MiB cuando la segunda "acabó" en 645: n8n soltó 217 MiB en el intervalo. La primera
versión del script miraba una sola vez a los 60 s y habría diagnosticado una fuga
inexistente; ahora muestrea a 30/60/120/180 s. **Al interpretarlo, mirar la curva, no un
punto.**

Modelo utilizable: **n8n ≈ 430 MiB en reposo + ~12 MiB por conversación simultánea**
(marginal decreciente: 12,5 MiB entre 5 y 20, 7,8 entre 20 y 40). Directus se mueve poco
(230->265) y booking nada.

Un tenant con varias conversaciones a la vez cabe en **~1 GiB**, de donde salen
**~11 tenants** ((11,7 GiB de techo al 78 % − 0,75 de SO/postgres/caddy) / 1 GiB). El 78 %
es por no haber swap: sin él no hay aviso previo, se pasa de ir bien a que el OOM killer
mate un contenedor que elige él.

Dos miedos míos que la medición descartó:
- **Las conexiones a Postgres no son el cuello.** 40 conversaciones simultáneas, 120 turnos,
  cero errores, y la memoria de `aegora-postgres` apenas se movió (231->248). La teoría de
  los pools elásticos reventando a los 4 tenants era infundada.
- **La CPU tampoco.** Ni se acercó.

Lo que sí sale mal parado es la **latencia**: 7 s de p50 con solo 5 conversaciones a la vez.
Eso no es carga, es lo que cuesta un turno del agente v2 (LLM + tools encadenados).

`EXECUTIONS_MODE=regular`: todo corre en el proceso principal de n8n, por eso la memoria
escala con la concurrencia dentro de un contenedor. El modo cola (workers + Redis) cambiaría
ese perfil, pero no hace falta a esta escala.

**Pruning de ejecuciones: comprobado y correcto.** `demo` tiene las tres variables
(`EXECUTIONS_DATA_PRUNE=true`, 336 h, 10.000) y la tabla está en 4.042 filas / 1,9 MB con la
más vieja a 10 días. No es un problema. Ojo al orden de magnitud: cada turno son ~10
ejecuciones (adapter + Entry + Core + tools), así que 10.000 son ~1.000 turnos y quien manda
de verdad es el límite de 14 días.

Los dos pendientes que salen de aquí están en la lista de pendientes de más arriba.

## Restaurar un tenant — `restore-tenant.sh` arreglado (20/sep/2026)
Estaba escrito **solo para el layout antiguo**: leía `customers/<tenant>/tenant.env` y
restauraba en `${PLATFORM_ROOT}/compose/<servicio>/`. No podía restaurar `demo` ni `dev`,
cuya configuración vive en `/opt/aegora/tenants/<tenant>/`. Con el tenant legacy eliminado
se quedó además sin ningún destino válido: código muerto con aspecto de vivo, y es el script
al que se recurre con el sistema caído.

Ahora resuelve el layout con `tenant-context.sh`, la misma librería que ya usaban
`backup-tenant.sh` y `restore-test-tenant.sh`. Cambios que importan:
- **`--tenant` es obligatorio.** Antes caía por defecto a `aegora`. Un script que para
  servicios y sobrescribe bases de producción no debe suponer sobre cuál trabaja.
- Llama a `validate_loaded_tenant_context` **antes de tocar nada**: comprueba que el
  `TENANT_ID` del fichero es el pedido y que el repositorio Restic apunta al bucket de ese
  tenant. Es lo que impide restaurar el backup de un cliente encima de otro.
- La base y el directorio de **booking son opcionales** (mismo arreglo que en
  `backup-tenant.sh`). Ojo al detalle: `"${RESTORE_DIR}${BOOKING_DATA_DIR}"` con la variable
  vacía se queda en `${RESTORE_DIR}`, que SÍ existe, y activaba booking en tenants que no
  lo tienen.
- En layout gestionado **no restaura la configuración de Postgres ni de Caddy**: son de
  plataforma y no están en el backup de ningún tenant. Restaurarlas desde aquí sería que un
  tenant pisara la configuración de todos.
- La rama legacy se conserva para poder recuperar un snapshot viejo, y **avisa** de que
  `/opt/aegora/secrets/restic.env` es el fichero de credenciales S3 compartido.

Lo que ya funcionaba y conviene no confundir: `restore-test-tenant.sh` sí era consciente del
layout, hace su propia restauración (hashes SHA-256, `pg_restore` a una base temporal,
recuento de esquemas y tablas) y corre cada semana. La restaurabilidad del dato estaba
probada; lo que faltaba era el procedimiento para devolverlo a su sitio.

**Ensayado de verdad el 20/sep/2026**, y encontró un fallo que ninguna verificación habría
visto. El método: backup fresco, marcador insertado DESPUÉS del backup, un workflow
renombrado, restauración completa, y comprobar las dos direcciones. Las dos salieron bien
(el marcador desapareció, el nombre volvió), pero **Directus y n8n se quedaron en `starting`
con `permission denied for schema public`**.

Causa: `createdb` crea la base a nombre del administrador y `pg_restore --no-owner
--no-privileges` quita propiedad y permisos de todo lo de dentro. La base queda
perfectamente restaurada y su propia aplicación no puede entrar. **Un `--verify-only` jamás
lo habría detectado**: valida hashes y dumps, no que el servicio arranque después.

Arreglado con `apply_database_owner`, que devuelve la propiedad de la base, del esquema
`public` y de cada tabla, secuencia y vista al rol de la aplicación. Los roles se leen de
`secrets/postgres.env` (vía `TENANT_POSTGRES_SECRETS`), que este script no miraba; si no
estuviera, cae a la convención de que el rol se llama como su base. Los flags `--no-owner
--no-privileges` se conservan a propósito: hacen que la restauración no dependa de que los
roles del dump existan, que es lo que uno quiere con el sistema caído.

**Segundo ensayo, con el arreglo: superado entero** (20/sep/2026). 41 workflows de vuelta,
marcador desaparecido, nombre restaurado, **cero objetos con dueño equivocado** en las dos
bases, los tres contenedores sanos solos y el panel respondiendo. Ya no es una suposición:
sabemos recuperar un tenant.

Dos reglas que salieron de ahí:
- **Un ensayo de recuperación no termina cuando el script dice que ha terminado, sino
  cuando el servicio atiende peticiones.** El primer intento devolvió el dato perfecto y
  dejó el tenant muerto; si se hubiera dado por bueno ahí, el fallo habría aparecido con un
  cliente caído.
- En la restauración de configuración, **un fichero que falte en el snapshot no aborta
  nada**: se avisa y se sigue. Quien restaura ya tiene la contraseña del repositorio.

**El manifiesto de backup se genera en `create-tenant.sh`, no se renderiza de ninguna
plantilla.** Había un `templates/tenant-stack/backup.manifest.json` que no usaba nadie y
declaraba ocho ficheros donde el generador declaraba cinco — faltaba `secrets/restic.env`,
así que un tenant restaurado se quedaba sin configuración de backup y dejaba de respaldarse
en silencio. La plantilla se borró. Si hay que añadir algo al backup, se añade en
`create-tenant.sh`.

**Los tenants creados antes de ese arreglo (`demo`, `dev`) tienen el manifiesto corto** y
necesitan la entrada añadida a mano — otra vez lo que resolvería `render-tenant-config.sh`.

## `render-tenant-config.sh` — los cambios de plantilla llegan a tenants existentes
`create-tenant.sh` renderiza la configuración **una sola vez**. Cuando una plantilla mejora,
los tenants ya creados se quedan atrás en silencio y la diferencia se descubre cuando algo
falla. Entre el 18 y el 20/sep/2026 eso fue la causa de seis incidencias distintas (el
pruning de n8n, el App Secret de WhatsApp, el manifiesto sin `secrets/restic.env`...), y
cada una acabó con una edición a mano de un fichero del tenant.

`provisioning/tenant/render-tenant-config.sh --tenant X [--only PIEZA] [--apply]` re-renderiza
`compose/{directus,n8n,booking}/{compose.yml,.env}` y `backup.manifest.json`.

Tres decisiones que lo hacen usable y seguro:
- **De dónde salen los valores, por orden**: `tenant.env` -> `secrets/*.env` -> **el `.env`
  ya renderizado** -> **el contenedor en marcha** (solo `BOOKING_IMAGE`). Los dos últimos
  son los que lo hacen viable: `deploy-booking.sh` calcula `BOOKING_DATABASE_URL` y
  `BOOKING_IMAGE`, que no viven en ningún fichero estático.
  Para heredar del `.env` **se invierte la plantilla** (`invert-template.py`): no se puede
  dar por hecho que la variable y la clave se llamen igual. En `booking/.env.tpl` la línea
  es `DATABASE_URL=${BOOKING_DATABASE_URL}`, así que ese valor vive bajo la clave
  `DATABASE_URL` y buscar `BOOKING_DATABASE_URL=` no encuentra nada, nunca. Las líneas
  compuestas (`URL=https://${HOST}/x`) no se intentan despejar.
  De un `compose.yml` no se hereda: el valor va dentro del YAML.
- **Salvaguarda**: si un valor que hoy NO está vacío quedaría vacío o desaparecería, aborta.
  Un `.env` que pierde `N8N_ENCRYPTION_KEY` deja las credenciales del tenant ilegibles.
  Para perder una clave **muerta** a propósito está `--allow-drop CLAVE[,CLAVE]`, que las
  nombra una a una en vez de desactivar el control: así la decisión queda en el comando y no
  en la memoria de quien lo ejecutó. El primer uso real en `demo` fue exactamente eso —
  `N8N_WEBHOOK_URL` (que n8n ignoraba: su variable es `WEBHOOK_URL`) y `BOOKING_API_BASE_URL`
  (que no aparece en el repo y que `$env` no podría leer de todos modos).
- **No toca contenedores**: dice cuáles hay que recrear y para ahí. Cortar el servicio del
  cliente es una decisión con horario.
  **Y es recrear, no reiniciar** (`docker compose up -d --force-recreate`, no `docker
  restart`). El script decía `restart` y eso lo convertía en un no-op silencioso: Compose
  lee `env_file` **al crear** el contenedor, así que un `restart` reutiliza el entorno
  viejo y el `.env` nuevo se queda en disco sin que nadie lo lea. Se vio en `demo` tras el
  primer `--apply` de verdad: `WEBHOOK_URL` seguía vacía y `N8N_WEBHOOK_URL` seguía puesta,
  exactamente como antes de aplicar. Se comprueba mirando el entorno del contenedor, no el
  fichero:
  `docker exec demo-n8n sh -c 'echo $WEBHOOK_URL'`.
  Los `docker restart` del resto de scripts (Directus tras permisos, n8n tras publicar) sí
  son correctos: ahí lo que se refresca es estado del proceso, no el entorno.

El **manifiesto de backup tiene su propio control**: si el nuevo respaldaría menos que el
actual —una base, una ruta o un fichero que desaparecen— aborta. Es la misma idea que la
salvaguarda de los `.env` y hace más falta todavía, porque perder cobertura de backup no
rompe nada: simplemente deja de copiarse algo y no se descubre hasta que hace falta.
Ahí NO hay `--allow-drop` a propósito: si una entrada sobra, se quita del manifiesto del
tenant a mano, para que sea una decisión y no un efecto colateral de la plantilla.

Los `.env` se muestran en el diff **por clave, nunca con sus valores**.

**El manifiesto de backup pasó a ser una plantilla** (`templates/tenant-stack/backup.manifest.json.tpl`)
que renderizan `create-tenant.sh` y este script. Antes era un heredoc dentro de
`create-tenant.sh` y convivía con una plantilla muerta que decía otra cosa — el origen de
que `secrets/restic.env` no se respaldara. Una sola fuente, y la usan los dos.

## Borrar un contacto cancela sus citas futuras (21/sep/2026)
El derecho de supresión del RGPD obliga al **negocio**, así que el gestor tiene que poder
borrar un contacto sin llamarnos. El primer intento de darle el permiso se revirtió el
mismo día: las claves ajenas ponen `appointments.contact_id` a NULL, y eso es correcto
para una cita pasada -- se va el dato personal, queda el registro -- pero en una cita
FUTURA deja **un hueco reservado para nadie**, en la agenda del gestor, sin saber de quién
era ni a quién avisar. Y en silencio: un borrado, tres citas huérfanas, y nada que lo diga.

Segundo efecto encadenado: la `idempotency_key` de una reserva es
`session_key + start_at`, **sin el contacto**, así que una cita huérfana seguía casando
con la siguiente petición del mismo teléfono y el Booking API la devolvía como idempotente
-- Lucía confirmaba *"tu cita ya está reservada"* de una cita que no era de nadie.
**Arreglado en el Booking API (2/oct/2026, contrato §7)**: la key solo vale si la cita que
la lleva es del mismo contacto y sigue activa; si no, se suelta y se reserva de nuevo. Cubre
también reservar, cancelar y volver a pedir la misma hora en la misma sesión.

El arreglo: **un trigger `BEFORE DELETE` sobre `contacts`**
(`directus/sql/contacts-erasure.sql`) que cancela sus citas futuras -- lo que dicen a la
vez la operativa y la ley: si dejas de tratar sus datos, dejas de guardarle una hora.

**Por qué un trigger y no un Flow de Directus**, que fue la primera idea: es un
**invariante del dato**, no un automatismo de la aplicación. Un Flow solo se dispara si el
borrado pasa por la API -- no desde `psql` ni desde un script de mantenimiento --, hay que
escribirle provisioning propio (los flows NO entran en `schema snapshot`) y es otra
superficie que mantener. El trigger es atómico con el borrado, viaja dentro del `pg_dump`
(un tenant restaurado lo conserva) y **ya había sitio para él**: `apply-schema.sh` aplica
`directus/sql/` de forma idempotente y lo valida en `BEGIN … ROLLBACK` en el dry-run.

De paso, `apply-schema.sh` aplica ahora **todos** los `.sql` del directorio en orden
alfabético, no un fichero nombrado a mano: el segundo habría obligado a tocar el script o,
peor, a meter un trigger dentro de `booking-indexes.sql`.

Lo otro que quedó del primer intento y es bueno: **`conversation_sessions.contact_id` es
ya una M2O de verdad** (antes un uuid suelto sin clave ajena, que además habría enseñado
el UUID en la columna Contacto de la bandeja en cuanto hubiera datos reales).

## Cómo mueve el gestor una cita — decidido, sin construir (16/sep/2026)
**No se le da un selector de huecos. Se le da un botón que arranca la conversación.**

El problema real del gestor no es "quiero elegir otra hora", es "no puedo atender esta cita
y hay que renegociarla con el cliente". Cualquier interfaz que le deje elegir el hueco nuevo
le está pidiendo que **adivine cuándo le viene bien a otra persona**, y sale una cita puesta
a ojo que probablemente haya que volver a mover. Así que el botón manda al cliente una
plantilla de WhatsApp ("necesitamos cambiar tu cita del {{fecha}} a las {{hora}}, ¿cuándo te
viene bien?") y **la conversación la lleva Lucía**, que ya sabe y está probada.

Encaja con la regla que ha ido saliendo toda la sesión: la acción del gestor es un botón
determinista, y el LLM se usa donde aporta — negociar con un humano — no como interfaz de
administración.

Descartado, y por qué:
- **UI de reservas para el gestor** (formulario en un Flow, extensión de Directus, o app
  aparte): resuelve el problema equivocado, y las dos últimas son superficie que mantener.
- **Hacerlo hablando con Lucía**: es no determinista y conversacional para una tarea que es
  un formulario. El coste en tokens es el menor de los dos argumentos.

**Restricción real de WhatsApp**: fuera de la ventana de 24h desde el último mensaje del
cliente solo se pueden enviar **plantillas aprobadas por Meta**, no texto libre. Hay que
registrar la plantilla (categoría "utilidad", que suele aprobarse rápido — confirmar). En
cuanto el cliente responde se abre la ventana y Lucía conversa con normalidad: la plantilla
es solo el pistoletazo de salida.

Preguntas abiertas para cuando se construya:
- En qué estado queda la cita mientras espera respuesta (si no se marca, el hueco sigue
  ocupado y en el calendario parece normal).
- Qué pasa si el cliente no contesta: alguien tiene que llamarle, y eso es una tarea — ya
  existe `anotar_tarea`.

**No hace falta equivalente en webchat**: el ~99% de la conversación por texto va a ser
WhatsApp. Webchat es secundario y esa proporción vale también para priorizar cualquier otra
cosa entre los dos canales.

Relacionado: `appointments.start_at/end_at/service_id/contact_id` se dejan **readonly para
todos, incluido el admin**, a propósito — la hora de una cita la decide el Booking API, y
editarla a mano en Directus siempre está mal. No es un apaño por no tener permisos por
campo (ver el quirk de Directus arriba), es dónde está la verdad.

## «Nueva cita» desde el panel (21/dic/2026, en prueba en `dev`)
Botón en la **ficha del contacto** y en la **nota** (la de su `contact_id`): servicio, con quién
(o «quien esté libre»), día, horas libres, notas y «Avisar al cliente por WhatsApp» (marcado por
defecto). Reserva por el **Booking API**, igual que Lucía: horario, antelación mínima, huecos
ocupados y bloqueos de Google mandan también aquí. La «cita libre» (sin servicio, a cualquier
hora) queda como opción futura, hasta confirmar que un gestor la necesita.
- Extensión `directus-extension-aegora-nueva-cita` (bundle): la interfaz `aegora-nueva-cita`
  (alias `contacts.nueva_cita` y `tasks.nueva_cita`) y el endpoint `/aegora-cita`
  (`opciones`, `huecos`, `reservar`). **El token del Booking API no sale al navegador**: lo
  usa el endpoint desde el entorno de Directus (`AEGORA_BOOKING_URL`/`AEGORA_BOOKING_TOKEN`
  en `templates/tenant-stack/directus/.env.tpl`, de `secrets/booking.env`). Por eso el primer
  `actualizar-tenant.sh` con este cambio pide **`--recrear`** en cada tenant. Sin el token, el
  botón dice "no tiene configurado el acceso a las reservas" en vez de fallar.
- El gestor **sigue sin `create` sobre `appointments`** y no le hace falta: crea la cita el
  Booking API. Puede usarlo quien tenga sesión y pueda leer al contacto (se lee con sus
  permisos). Servicios y quién los da se leen por la base de datos en el endpoint, porque el
  gestor no lee `service_resources`.
- Va con `source: manual` (no crea la nota «Confirmar cita») y una `idempotency_key`
  `panel:<contacto>:<servicio>:<hora>`: un doble clic no da dos citas.
- **El aviso** no lo manda el endpoint: marca `aviso_confirmacion` y lo envía `AVISO · Cita
  confirmada` (cada minuto, `aegora_cita_confirmada`), que ahora lee la marca en `scheduled` y
  en `confirmed`. Una provisional (`requires_confirmation`) no se marca: el aviso sale al
  confirmarla. Sin móvil en la ficha, la casilla se apaga y lo dice.
- Un servicio «Solo clientes» con un contacto sin «Cliente» avisa pero deja reservar: lo
  decide la persona del panel, no Lucía.

## Informe del gestor en Insights (26/oct/2026, sin probar todavía)
`directus/configure-directus-insights.sh --tenant X [--apply]` crea (o rehace) el dashboard
**"Resumen"**: lo que ha hecho Lucía en 30 días (mensajes respondidos, conversaciones, citas
reservadas, llamadas, minutos al teléfono), lo pendiente ahora (tareas, vencidas, llamadas por
devolver, hilos esperando a una persona, citas en 7 días), listas de próximas citas y tareas, y
cuatro gráficas. Decisiones:
- **Dashboards y paneles no son esquema**: van por API, por tenant, como los presets. El
  dashboard se encuentra por su nombre y **sus paneles se rehacen enteros** cada vez (no tienen
  clave natural); un cambio a mano en ese dashboard se pierde. Otro informe, otro dashboard.
- El gestor lo ve con **sus** permisos: `read` sobre `directus_dashboards` y `directus_panels`
  en `configure-tenant-role.sh`, y nada más (si pudiera editarlo, perdería sus cambios sin aviso).
- **Minutos al teléfono**: un panel suma un campo pero no divide, así que `call_notes` tiene
  `duracion_minutos`, que pone un trigger (`directus/sql/call-notes-minutos.sql`) desde
  `duracion_segundos`, en minutos enteros hacia arriba.
- **"Citas reservadas por Lucía" = `appointments.source = 'ai'`**: es lo que pone `22`. Las
  reservas de la web de Aegora entran como `manual` y no cuentan.
- Los filtros de Directus solo saben `$NOW` con desplazamiento, no "el principio de hoy": por
  eso es "próximas citas" y no "citas de hoy".

## Informe mensual en PDF para el cliente (28/dic/2026, en prueba en `dev`)
Una página con lo que ha hecho Lucía en el mes. `INFORME · Mensual` (uno por tenant, lee solo
lo suyo) corre el día 1 a las 8:00 (Madrid) con el mes anterior entero; ejecutado a mano desde
el editor, con el mes en curso. Lo convierte en PDF `aegora-gotenberg`, servicio de plataforma
(`compose/gotenberg/`, se levanta aparte), y lo manda la credencial `Gmail` del tenant.
- **`INFORME_EMAIL`** en `tenant.env`: vacío = no se genera. **Decidido: los primeros meses
  solo `equipo@aegora.es`**, que lo revisa y lo reenvía; al cliente directo, cuando las cifras
  se den por buenas. **`HORARIO_OFICINA`** (`09:00-18:00` por defecto, tramos de lunes a
  viernes): define «fuera de horario». Los festivos no se descuentan.
- **Solo cifras**, ningún dato de los clientes del negocio.
- Qué es cada cosa: una conversación escrita es un tramo de un hilo sin más de 12 h de hueco en
  el que el cliente escribe y Lucía contesta; cada llamada es otra. Los hilos de empleados no
  cuentan. Citas = `source = 'ai'`, como en Insights.
- **El tiempo ahorrado es una estimación** y el pie dice cómo sale: 4 min por conversación
  escrita sin intervención del equipo, 3 por cita reservada y los minutos de llamada.
- Solo compara con el mes anterior si estaba entero. Un mes sin actividad no manda nada.
- **El JSON es artefacto**: se edita `n8n/informe/*.js` (y `marca/`) y
  `python3 n8n/informe/build.py --write`. Fuentes y logo viajan en hexadecimal dentro de un
  Code node: en base64 un `/ops/` o un `EAA…` de azar harían fallar el export.

## Servicios, recursos, ubicaciones y calendarios los mantiene Aegora (25/nov/2026)
El gestor deja de configurarlos: **solo lectura** sobre `services`, `resources`,
`locations` y `calendars`, y **nada** sobre `service_resources`. No se le quita la
lectura porque la necesita, y quitarla rompe cosas lejos de esas colecciones: el
servicio de una cita sale en blanco, el panel de citas de la bandeja (pide
`service_id.name`) falla entero con 403, y no puede elegir a quién aplica un horario o
un cierre (`availability_rules`/`_exceptions`, que sí sigue editando).

Como el permiso de lectura no las saca del menú, las **oculta**
`configure-directus-views.sh`. **Directus no oculta por rol**: el admin tampoco las ve en
el menú y entra con clic derecho en el menú de Contenido -> "Mostrar colecciones
ocultas" (el gestor también puede, pero solo para mirar). `service_resources` sigue
visible: al gestor ya se la quita el permiso.

`calendars` no la usa hoy nada: el Booking API copia `resources.calendar_id` a la cita y
el `.ics` sale de `employees`. Se deja estar; borrarla es tocar el esquema y el Booking API
por una tabla que no molesta.

## Pendientes de la UI de Directus
- **Traducciones — completadas** en `configure-spanish-ui.sh` (16/sep/2026): las 16
  colecciones con nombre singular/plural y todos sus campos. Antes solo cubría cinco, y el
  menú mezclaba "Citas" con "Appointment Resources". **Si se añade una colección o un campo,
  su traducción va en ese script**, nunca clicada en la UI: lo que se clica se pierde en el
  próximo tenant.
- **La KB de cada tenant se mantiene en su panel, y solo ahí** (decidido 10/nov/2026), **y la
  mantiene Aegora**: desde el 1/dic/2026 el gestor solo la lee (`configure-tenant-role.sh`). Un seed
  (`directus/seed/*.json`, o `kb-desde-md.py` desde Markdown) sirve para la primera carga y nada
  más: no actualiza secciones existentes, así que un fichero que se siguiera editando acabaría
  contradiciendo al panel. Vale también para `ops` (la de Aegora), aunque la web diga cosas
  parecidas: la KB habla en primera persona del plural ("te devolvemos"), la web es otro texto.
- **KB en secciones — decidido (16/sep/2026), se mantienen.** Para el agente da igual:
  `LUCÍA · TOOL · Info` concatena las filas como `## título\nbody`, así que ya recibe un
  único documento. La diferencia es para quien la mantiene, y ahí ganan las secciones:
  editar un markdown gigante en un campo de Directus es incómodo, `active` por sección deja
  apagar un trozo (una promoción caducada) sin borrarlo, y los títulos concatenados le dan
  estructura al modelo para localizar el dato.

## Timestamps duplicados: se quedan los `date_*` (decidido 2/oct/2026)
`calendars`, `locations`, `resources` y `services` llevaban **dos pares**, y **los dos los
rellenaba Directus solo** (`special: date-created` / `date-updated` en ambos). No era "uno
automático y otro nuestro": era el mismo dato dos veces, y el par `created_at`/`updated_at`
era el peor -- `dateTime` (sin zona) frente a `timestamp` (con zona). Nada lo leía: ni
workflows, ni Booking API, ni SQL, ni seeds (comprobado con grep en los dos repos).

Se quitan `created_at`/`updated_at` de esas cuatro y se enseñan los `date_*` en su lugar
(mismo orden y traducción). Queda una regla que antes era casualidad:

| tipo de colección | timestamps |
|---|---|
| de negocio (`contacts`, `appointments`, `tasks`, conversaciones…) | `created_at` / `updated_at` |
| de configuración (`services`, `resources`, reglas, junctions…) | `date_created` / `date_updated` |

**Borrar columnas no se deshace con Git**: antes del `--apply` se comprueba que no hay filas
con `date_created` vacío y `created_at` relleno -- serían filas insertadas por SQL, cuya
fecha se perdería.

## Estilo de trabajo esperado
- **Los paneles de terceros (Retell, Meta, etc.) los edita el usuario, no Claude.**
  Automatizar un formulario web cuesta una barbaridad de tokens -- captura, localiza,
  escribe, vuelve a capturar para comprobar -- para algo que una persona hace en un
  minuto, y esos tokens hacen falta para el trabajo que de verdad es difícil. Claude da
  **el texto exacto y dónde va**, en un bloque copiable, y el usuario lo pega.
  Y hay una segunda razón, que apareció el 23/sep/2026: el usuario trabaja en ese panel a
  la vez, así que editarlo desde aquí provoca conflictos de versión ("This draft changed
  while you were editing") en los que alguien pierde trabajo. Si alguna vez hay que tocar
  uno, **el que tiene la versión en Git cede**: `Refresh` y reaplicar, nunca `Override`.
- PLAN antes de APPLY siempre. No inventar flags de script sin confirmar
  con `--help`.
- Comandos técnicos con etiqueta explícita de entorno (Local vs VPS).
- **En el VPS, los scripts que tocan `docker` o `secrets/` van con `sudo`.** Son todos los
  de `directus/` salvo los de lectura pura, y `n8n/render-workflows.sh` y
  `export-workflows.sh`: leen `/opt/aegora/tenants/<tenant>/secrets/*`, que es de root, y
  ejecutan `docker exec` contra los contenedores del tenant. `render-workflows.sh` ya lo
  dice él mismo cuando falla ("Prueba con sudo", "¿sudo?" al no poder leer los secretos de
  WhatsApp), pero **el aviso llega a mitad de ejecución**, así que el comando se escribe
  con `sudo` desde el principio.
  Ojo al escribirlo: `sudo` no hereda el `cd`, pero sí el directorio actual del shell, así
  que `cd /opt/aegora/platform && sudo ./n8n/render-workflows.sh ...` funciona.
- No asumir que la documentación heredada es correcta sin verificar.
