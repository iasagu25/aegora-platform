# directus-extension-aegora-contact-call

Interfaz de presentación `aegora-contact-call`: en el detalle de una nota (`tasks.llamar`,
alias sin datos) enseña el teléfono del contacto de la nota con enlace para llamar y botón
de copiar, sin tener que abrir la ficha del contacto. Lee `contact_id` del propio formulario
y los teléfonos de `contact_phones`.

Tras tocar `src/`: `npm run build` y `configure-directus-extensions.sh --tenant X --apply`.
