import InterfaceComponent from './interface.vue';

export default {
  id: 'aegora-contact-call',
  name: 'Llamar al contacto',
  icon: 'call',
  description: 'Teléfono del contacto del registro, con enlace para llamar. Lee `contact_id` del formulario.',
  component: InterfaceComponent,

  // Campo de presentación: no guarda nada. Vive en el alias `tasks.llamar`
  // (special alias + no-data).
  types: ['alias'],
  localTypes: ['presentation'],
  group: 'presentation',
  options: null,
};
