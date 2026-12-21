import { computed, ref, toRefs, watch } from 'vue';
import { useItems } from '@directus/extensions-sdk';
import LayoutComponent from './layout.vue';

export default {
  id: 'aegora-tasks-layout',
  name: 'Aegora Tasks',
  icon: 'task_alt',
  component: LayoutComponent,

  slots: {
    options: () => null,
    sidebar: () => null,
    actions: () => null,
  },

  setup(props) {
    const {
      collection,
      filter,
      filterSystem,
      layoutQuery,
      search,
    } = toRefs(props);

    const page = ref(1);
    const limit = ref(50);

    const fields = ref([
      'id',
      'title',
      'description',
      'status',
      'priority',
      'due_at',
      'completed_at',
      'created_at',
      'contact_id.id',
      'contact_id.first_name',
      'contact_id.last_name',
      'contact_id.company',
      'contact_id.phones.phone_number',
      'contact_id.phones.phone_normalized',
      'contact_id.phones.is_primary',
      'assignee_id.id',
      'assignee_id.first_name',
      'assignee_id.last_name',
    ]);

    // Por prioridad (1 urgente ... 4 baja; el número lo pone la base de datos, ver
    // directus/sql/tasks-prioridad-orden.sql) y, dentro de cada una, lo que antes vence.
    // Sin fecha, al final de su prioridad. Un marcador puede traer otro orden en su
    // `layout_query`: «Completadas» y «Canceladas» van por último cambio.
    const ORDEN = ['priority_order', 'due_at', '-created_at'];
    const sort = computed(() => {
      const propio = layoutQuery?.value?.sort;
      return Array.isArray(propio) && propio.length > 0 ? propio : ORDEN;
    });

    const combinedFilter = computed(() => {
      const parts = [
        filterSystem?.value ?? null,
        filter?.value ?? null,
      ].filter(Boolean);

      if (parts.length === 0) {
        return null;
      }

      if (parts.length === 1) {
        return parts[0];
      }

      return {
        _and: parts,
      };
    });

    const {
      items,
      loading,
      error,
      itemCount,
      totalPages,
      getItemCount,
      getItems,
    } = useItems(collection, {
      fields,
      sort,
      limit,
      page,
      filter: combinedFilter,
      search,
    });

    const refreshCount = async () => {
      try {
        await getItemCount();
      } catch {
        // useItems expone el error de la petición por separado.
      }
    };

    // Directus llama a `refresh` del layout en cada tick del intervalo de auto-refresco
    // (`directus_presets.refresh_interval`) y también tras crear o borrar un item. Sin
    // exponerlo, el temporizador corre y no tiene a quién llamar: la vista por defecto se
    // refrescaba y esta no. Es lo que hacen los layouts del core.
    const refresh = async () => {
      await Promise.all([
        getItems(),
        refreshCount(),
      ]);
    };

    watch(
      [filter, filterSystem, search],
      () => {
        page.value = 1;
        refreshCount();
      },
      {
        deep: true,
      }
    );

    refreshCount();

    return {
      items,
      loading,
      error,
      page,
      limit,
      itemCount,
      totalPages,
      getItems,
      refresh,
    };
  },
};
