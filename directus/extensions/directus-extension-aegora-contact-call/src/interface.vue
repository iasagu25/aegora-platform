<template>
  <div class="aegora-call">
    <span v-if="!contactoId" class="nota">Sin contacto.</span>
    <span v-else-if="telefonos === null" class="nota">Cargando…</span>
    <span v-else-if="telefonos.length === 0" class="nota">El contacto no tiene teléfono.</span>
    <template v-else>
      <span v-for="t in telefonos" :key="t.llamar" class="telefono">
        <a class="llamar" :href="`tel:${t.llamar}`" :title="`Llamar al ${t.mostrar}`">
          <v-icon name="call" small />
          {{ t.mostrar }}
        </a>
        <button type="button" class="copiar" title="Copiar teléfono" @click="copiar(t)">
          <v-icon :name="copiado === t.llamar ? 'check' : 'content_copy'" x-small />
        </button>
      </span>
    </template>
  </div>
</template>

<script>
import { computed, inject, ref, watch } from 'vue';
import { useApi } from '@directus/extensions-sdk';

// Se declara `input` aunque no se emita nunca: sin esto Directus engancha su escucha de
// `input` al <div> raíz como evento NATIVO (ver aegora-whatsapp-start).
export default {
  emits: ['input'],
  inheritAttrs: false,

  setup() {
    const api = useApi();
    const values = inject('values', ref({}));
    const telefonos = ref(null);
    const copiado = ref('');

    // En el formulario, una M2O vale el id, o un objeto si se acaba de elegir otro.
    const contactoId = computed(() => {
      const c = values.value && values.value.contact_id;
      if (!c) return null;
      return typeof c === 'object' ? c.id || null : c;
    });

    async function cargar() {
      if (!contactoId.value) { telefonos.value = null; return; }
      telefonos.value = null;
      try {
        const { data } = await api.get('/items/contact_phones', {
          params: {
            filter: { contact_id: { _eq: contactoId.value } },
            fields: ['phone_number', 'phone_normalized', 'is_primary'],
            limit: 10,
          },
        });
        const filas = (data && data.data) || [];
        filas.sort((a, b) => (b.is_primary === true) - (a.is_primary === true));
        telefonos.value = filas
          .map((p) => ({
            mostrar: p.phone_number || p.phone_normalized || '',
            llamar: String(p.phone_normalized || p.phone_number || '').replace(/[^\d+]/g, ''),
          }))
          .filter((t) => t.llamar);
      } catch (e) {
        telefonos.value = [];
      }
    }

    async function copiar(t) {
      try {
        await navigator.clipboard.writeText(t.llamar);
        copiado.value = t.llamar;
        setTimeout(() => { copiado.value = ''; }, 1500);
      } catch (e) { /* sin portapapeles: no pasa nada */ }
    }

    watch(contactoId, cargar, { immediate: true });
    return { contactoId, telefonos, copiado, copiar };
  },
};
</script>

<style scoped>
.aegora-call {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 16px;
  min-height: var(--theme--form--field--input--height, 52px);
}

.telefono {
  display: inline-flex;
  align-items: center;
  gap: 4px;
}

.llamar {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  color: var(--theme--primary);
  font-weight: 600;
  text-decoration: none;
}

.llamar:hover {
  text-decoration: underline;
}

.copiar {
  display: inline-flex;
  padding: 2px;
  color: var(--theme--foreground-subdued);
  cursor: pointer;
}

.nota {
  color: var(--theme--foreground-subdued);
}
</style>
