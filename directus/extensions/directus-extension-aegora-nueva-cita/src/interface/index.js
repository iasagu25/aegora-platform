import InterfaceComponent from './interface.vue';

export default {
  id: 'aegora-nueva-cita',
  name: 'Nueva cita',
  icon: 'event',
  description: 'Reserva una cita para el contacto (el de la ficha o el de la nota) con las horas libres del Booking API.',
  component: InterfaceComponent,

  // Campo de presentación: no guarda nada. Vive en los alias `contacts.nueva_cita` y
  // `tasks.nueva_cita` (special alias + no-data).
  types: ['alias'],
  localTypes: ['presentation'],
  group: 'presentation',
  options: null,
};
