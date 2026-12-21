<template>
  <div class="aegora-cita">
    <p v-if="!contactoId" class="nota">{{ sinContacto }}</p>

    <template v-else-if="!abierto">
      <button type="button" class="boton" @click="abrir">Nueva cita</button>
      <p v-if="hecha" class="ok">
        {{ hecha.texto }}
        <a href="#" @click.prevent="verCita(hecha.cita_id)">Abrir la cita</a>
      </p>
    </template>

    <div v-else class="panel">
      <p v-if="cargando" class="nota">Cargando…</p>
      <template v-else-if="opciones">
        <p v-if="!opciones.reservas" class="error">
          El panel no tiene configurado el acceso a las reservas. Avisa a Aegora.
        </p>
        <p v-else-if="!opciones.servicios.length" class="nota">No hay ningún servicio activo para reservar.</p>
        <template v-else>
          <div class="fila">
            <label>
              <span>Servicio</span>
              <select v-model="servicioId">
                <option value="" disabled>Elige un servicio</option>
                <option v-for="s in opciones.servicios" :key="s.id" :value="s.id">
                  {{ s.nombre }}{{ s.duracion ? ` · ${s.duracion} min` : '' }}
                </option>
              </select>
            </label>
            <label>
              <span>Con quién</span>
              <select v-model="recursoId" :disabled="!servicio">
                <option value="">Quien esté libre</option>
                <option v-for="r in (servicio ? servicio.recursos : [])" :key="r.id" :value="r.id">{{ r.nombre }}</option>
              </select>
            </label>
          </div>

          <p v-if="servicio && servicio.solo_clientes && !opciones.contacto.es_cliente" class="aviso">
            Este servicio es solo para clientes, y {{ opciones.contacto.nombre }} no está marcado como «Cliente».
          </p>
          <p v-if="servicio && servicio.provisional" class="aviso">
            Este servicio requiere confirmación: la cita queda provisional hasta que alguien la ponga en «Confirmada».
          </p>

          <div v-if="servicio" class="dia">
            <button type="button" class="mini" :disabled="fecha <= hoy" @click="moverDia(-1)">‹</button>
            <input v-model="fecha" type="date" :min="hoy" />
            <button type="button" class="mini" @click="moverDia(1)">›</button>
            <span class="nota">{{ diaLargo(fecha) }}</span>
          </div>

          <template v-if="servicio">
            <p v-if="buscando" class="nota">Buscando horas libres…</p>
            <p v-else-if="huecos && !huecos.length" class="nota">
              No hay horas libres ese día{{ recursoId ? ' con esa persona' : '' }}. Prueba otro día.
            </p>
            <div v-else-if="huecos" class="huecos">
              <button
                v-for="h in huecos"
                :key="h.start_at"
                type="button"
                class="hueco"
                :class="{ elegido: elegido && elegido.start_at === h.start_at }"
                :title="h.quienes.join(', ')"
                @click="elegido = h"
              >
                {{ h.hora }}<small v-if="h.plazas !== null"> · {{ h.plazas }} {{ h.plazas === 1 ? 'plaza' : 'plazas' }}</small>
              </button>
            </div>
          </template>

          <template v-if="elegido">
            <label class="bloque">
              <span>Notas (opcional)</span>
              <textarea v-model="notas" rows="2" />
            </label>
            <label class="check" :class="{ apagado: !puedeAvisar }">
              <input v-model="avisar" type="checkbox" :disabled="!puedeAvisar" />
              <span>Avisar al cliente por WhatsApp</span>
            </label>
            <p v-if="motivoNoAviso" class="nota">{{ motivoNoAviso }}</p>
          </template>

          <div class="acciones">
            <button type="button" class="boton" :disabled="!elegido || reservando" @click="reservar">
              {{ reservando ? 'Reservando…' : (elegido ? `Reservar ${diaCorto(fecha)} a las ${elegido.hora}` : 'Reservar') }}
            </button>
            <button type="button" class="secundario" :disabled="reservando" @click="cerrar">Cancelar</button>
          </div>
        </template>
      </template>
      <p v-if="error" class="error">{{ error }}</p>
    </div>
  </div>
</template>

<script>
import { computed, inject, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { useApi } from '@directus/extensions-sdk';

// Día de hoy en Madrid, como "YYYY-MM-DD" (la zona de todos los tenants).
const hoyMadrid = () => new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Madrid' }).format(new Date());
const deFecha = (f) => new Date(`${f}T12:00:00Z`);
const sumarDias = (f, n) => { const d = deFecha(f); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const fmt = (f, opciones) => (f ? new Intl.DateTimeFormat('es-ES', { timeZone: 'UTC', ...opciones }).format(deFecha(f)) : '');

export default {
  // Se declara `input` aunque no se emita nunca: sin esto Directus engancha su escucha de
  // `input` al <div> raíz como evento NATIVO, y los <select>/<textarea> de dentro le mandan
  // el evento del navegador como valor del campo (ver aegora-whatsapp-start).
  emits: ['input'],
  inheritAttrs: false,
  props: {
    primaryKey: { type: [String, Number], default: null },
    collection: { type: String, default: null },
  },

  setup(props) {
    const api = useApi();
    const router = useRouter();
    const values = inject('values', ref({}));

    // En la ficha del contacto, el contacto es el propio registro; en una nota, su `contact_id`
    // (que en el formulario puede llegar como id o como objeto).
    const enContacto = computed(() => props.collection === 'contacts');
    const contactoId = computed(() => {
      if (enContacto.value) {
        const pk = props.primaryKey;
        if (pk && pk !== '+') return pk;
        return (values.value && values.value.id) || null;
      }
      const c = values.value && values.value.contact_id;
      if (!c) return null;
      return typeof c === 'object' ? c.id || null : c;
    });
    const sinContacto = computed(() => (enContacto.value
      ? 'Guarda el contacto para poder darle una cita.'
      : 'Esta nota no tiene contacto: elige uno y guarda para poder darle una cita.'));

    const abierto = ref(false);
    const cargando = ref(false);
    const opciones = ref(null);
    const servicioId = ref('');
    const recursoId = ref('');
    const hoy = ref(hoyMadrid());
    const fecha = ref(hoy.value);
    const huecos = ref(null);
    const buscando = ref(false);
    const elegido = ref(null);
    const notas = ref('');
    const avisar = ref(true);
    const reservando = ref(false);
    const error = ref('');
    const hecha = ref(null);
    let consulta = 0;

    const servicio = computed(() => (opciones.value && opciones.value.servicios.find((s) => s.id === servicioId.value)) || null);
    const puedeAvisar = computed(() => !!(opciones.value && opciones.value.contacto.movil && servicio.value && !servicio.value.provisional));
    const motivoNoAviso = computed(() => {
      if (!opciones.value || !servicio.value) return '';
      if (servicio.value.provisional) return 'El aviso le llegará cuando alguien confirme la cita.';
      if (!opciones.value.contacto.movil) return 'No tiene ningún móvil en su ficha: no se le puede avisar por WhatsApp.';
      return '';
    });

    function detalle(e) {
      const d = e && e.response && e.response.data;
      if (d && d.mensaje) return d.mensaje;
      if (d && Array.isArray(d.errors) && d.errors[0] && d.errors[0].message) return d.errors[0].message;
      return (e && e.message) || 'Algo ha fallado.';
    }

    async function abrir() {
      abierto.value = true;
      hecha.value = null;
      error.value = '';
      hoy.value = hoyMadrid();
      if (fecha.value < hoy.value) fecha.value = hoy.value;
      cargando.value = true;
      try {
        const { data } = await api.get('/aegora-cita/opciones', { params: { contacto: contactoId.value } });
        opciones.value = data;
        if (data.servicios.length === 1) servicioId.value = data.servicios[0].id;
      } catch (e) {
        error.value = detalle(e);
      } finally {
        cargando.value = false;
      }
      // Al volver a abrir con el mismo servicio no salta el `watch`: se buscan las horas aquí.
      if (servicio.value) buscar();
    }

    function cerrar() {
      abierto.value = false;
      elegido.value = null;
      huecos.value = null;
      notas.value = '';
      error.value = '';
    }

    async function buscar() {
      elegido.value = null;
      huecos.value = null;
      if (!abierto.value || !servicio.value || !fecha.value) return;
      const n = ++consulta;
      buscando.value = true;
      error.value = '';
      try {
        const { data } = await api.get('/aegora-cita/huecos', {
          params: { servicio: servicioId.value, fecha: fecha.value, ...(recursoId.value ? { recurso: recursoId.value } : {}) },
        });
        if (n === consulta) huecos.value = data.huecos;
      } catch (e) {
        if (n === consulta) { huecos.value = []; error.value = detalle(e); }
      } finally {
        if (n === consulta) buscando.value = false;
      }
    }

    async function reservar() {
      if (!elegido.value || reservando.value) return;
      reservando.value = true;
      error.value = '';
      try {
        const { data } = await api.post('/aegora-cita/reservar', {
          contacto: contactoId.value,
          servicio: servicioId.value,
          recurso: recursoId.value || null,
          start_at: elegido.value.start_at,
          notas: notas.value,
          avisar: puedeAvisar.value && avisar.value,
        });
        const partes = [`${data.ya_existia ? 'Esa cita ya estaba reservada' : 'Cita reservada'}: ${data.servicio}, ${diaLargo(data.fecha)} a las ${data.hora}${data.atiende ? ` con ${data.atiende}` : ''}.`];
        if (data.provisional) partes.push('Queda provisional hasta que alguien la confirme.');
        if (data.aviso === 'programado') partes.push('El cliente recibirá el aviso por WhatsApp en un minuto.');
        hecha.value = { cita_id: data.cita_id, texto: partes.join(' ') };
        cerrar();
      } catch (e) {
        error.value = detalle(e);
        // Si la hora ya no está, se vuelven a pedir las horas para no ofrecer la misma.
        const motivo = e && e.response && e.response.data && e.response.data.motivo;
        if (['slot_conflict', 'slot_taken', 'no_free_resource'].includes(motivo)) {
          const mensaje = error.value;
          await buscar();
          error.value = mensaje;
        }
      } finally {
        reservando.value = false;
      }
    }

    function moverDia(n) {
      const f = sumarDias(fecha.value || hoy.value, n);
      fecha.value = f < hoy.value ? hoy.value : f;
    }

    function verCita(id) {
      router.push(`/content/appointments/${id}`);
    }

    const diaLargo = (f) => fmt(f, { weekday: 'long', day: 'numeric', month: 'long' });
    const diaCorto = (f) => fmt(f, { weekday: 'short', day: 'numeric', month: 'short' });

    watch(servicioId, () => { recursoId.value = ''; buscar(); });
    watch([recursoId, fecha], buscar);
    watch(contactoId, () => { cerrar(); opciones.value = null; hecha.value = null; });

    return {
      contactoId, sinContacto, abierto, cargando, opciones, servicioId, recursoId, servicio,
      hoy, fecha, huecos, buscando, elegido, notas, avisar, puedeAvisar, motivoNoAviso,
      reservando, error, hecha, abrir, cerrar, reservar, moverDia, verCita, diaLargo, diaCorto,
    };
  },
};
</script>

<style scoped>
.aegora-cita { display: flex; flex-direction: column; gap: 8px; }
.panel {
  display: flex; flex-direction: column; gap: 12px;
  padding: 16px;
  border: var(--theme--border-width) solid var(--theme--form--field--input--border-color);
  border-radius: var(--theme--border-radius);
}
.fila { display: flex; flex-wrap: wrap; gap: 12px; }
.fila label { flex: 1 1 220px; display: flex; flex-direction: column; gap: 4px; }
.bloque { display: flex; flex-direction: column; gap: 4px; }
label > span { font-size: 12px; color: var(--theme--foreground-subdued); }
select, input[type='date'], textarea {
  font: inherit;
  color: var(--theme--foreground);
  background: var(--theme--form--field--input--background);
  border: var(--theme--border-width) solid var(--theme--form--field--input--border-color);
  border-radius: var(--theme--border-radius);
  padding: 8px;
}
.dia { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.huecos { display: flex; flex-wrap: wrap; gap: 6px; }
.hueco, .mini {
  font: inherit;
  background: var(--theme--background-subdued);
  color: var(--theme--foreground);
  border: var(--theme--border-width) solid var(--theme--form--field--input--border-color);
  border-radius: var(--theme--border-radius);
  padding: 6px 10px;
  cursor: pointer;
}
.hueco.elegido { background: var(--theme--primary); color: var(--theme--background); border-color: var(--theme--primary); }
.mini:disabled { opacity: 0.4; cursor: default; }
.check { display: flex; align-items: center; gap: 8px; cursor: pointer; }
.check.apagado { opacity: 0.5; cursor: default; }
.acciones { display: flex; gap: 8px; flex-wrap: wrap; }
.boton {
  align-self: flex-start;
  background: var(--theme--primary);
  color: var(--theme--background);
  border: none;
  border-radius: var(--theme--border-radius);
  padding: 8px 16px;
  cursor: pointer;
  font: inherit;
}
.boton:disabled { opacity: 0.5; cursor: default; }
.secundario {
  background: none; border: none; color: var(--theme--foreground-subdued);
  cursor: pointer; font: inherit; padding: 8px;
}
.nota { margin: 0; font-size: 12px; color: var(--theme--foreground-subdued); }
.aviso { margin: 0; font-size: 12px; color: var(--theme--warning); }
.ok { margin: 0; font-size: 13px; color: var(--theme--success); }
.ok a { color: inherit; text-decoration: underline; margin-left: 4px; }
.error { margin: 0; font-size: 12px; color: var(--theme--danger); }
</style>
