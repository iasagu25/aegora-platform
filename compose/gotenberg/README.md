# Gotenberg (plataforma)

Convierte HTML en PDF para el informe mensual (`n8n/workflows/INFORME-Mensual.json`). El HTML
llega entero, con las fuentes y el logo dentro. Se levanta una vez en el VPS y después solo si
cambia esta carpeta:

```bash
cd /opt/aegora/platform && sudo docker compose -f compose/gotenberg/compose.yml up -d
```

Prueba (tiene que responder `200 %PDF`):

```bash
sudo docker exec aegora-gotenberg sh -c 'echo "<p>hola</p>" > /tmp/index.html && curl -s -o /tmp/o.pdf -w "%{http_code} " -F files=@/tmp/index.html http://localhost:3000/forms/chromium/convert/html && head -c 4 /tmp/o.pdf; echo'
```

No publica puertos. Está en la red `aegora_proxy` porque es la que ya comparten los n8n de los
tenants.
