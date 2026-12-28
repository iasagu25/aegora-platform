#!/usr/bin/env python3
"""Monta `n8n/workflows/INFORME-Mensual.json` desde los ficheros de esta carpeta.

Los `.js` y `marca/` mandan y el JSON es artefacto. Sin --write solo comprueba que no
divergen. Las fuentes y el logo van en hexadecimal dentro de un Code node: en base64, un
`/ops/` o un `EAA…` salidos del azar harían fallar los controles de `export-workflows.sh`.
"""
import json
import sys
from pathlib import Path

AQUI = Path(__file__).resolve().parent
DESTINO = AQUI.parent / "workflows" / "INFORME-Mensual.json"
CONFIG = "Config (editar por tenant)"
BASE = "={{ $('" + CONFIG + "').first().json.directus_base_url }}"


def js(nombre):
    return (AQUI / nombre).read_text(encoding="utf-8")


def marca():
    lineas = ["// Fuentes y logo de Aegora. Generado por n8n/informe/build.py: no editar a mano.",
              "const b = (h) => Buffer.from(h, 'hex').toString('base64');", "return [{ json: {"]
    for clave, fichero in (("comfortaa", "comfortaa-latin-wght-normal.woff2"),
                           ("raleway", "raleway-latin-wght-normal.woff2"),
                           ("logo", "logo.svg")):
        lineas.append(f"  {clave}: b('{(AQUI / 'marca' / fichero).read_bytes().hex()}'),")
    lineas.append("} }];")
    return "\n".join(lineas) + "\n"


nodos, conexiones = [], {}


def nodo(nombre, tipo, version, params, **extra):
    i = len(nodos) + 1
    nodos.append({"parameters": params, "type": f"n8n-nodes-base.{tipo}", "typeVersion": version,
                  "position": [220 * i, 0], "id": f"aegora-inf-{i:02d}", "name": nombre, **extra})
    return nombre


def unir(origen, destino, salida=0):
    ramas = conexiones.setdefault(origen, {"main": []})["main"]
    while len(ramas) <= salida:
        ramas.append([])
    ramas[salida].append({"node": destino, "type": "main", "index": 0})


def cadena(*nombres):
    for a, b in zip(nombres, nombres[1:]):
        unir(a, b)


def si(nombre, expresion):
    return nodo(nombre, "if", 2.2, {"conditions": {
        "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
        "combinator": "and", "conditions": [{"id": f"inf-{len(nodos)}", "leftValue": expresion, "rightValue": "",
                                            "operator": {"type": "boolean", "operation": "true", "singleValue": True}}]},
        "looseTypeValidation": True, "options": {}})


def consulta(nombre, coleccion, consulta_js):
    return nodo(nombre, "httpRequest", 4.4, {
        "url": f"{BASE}/items/{coleccion}", "authentication": "genericCredentialType",
        "genericAuthType": "httpHeaderAuth", "sendQuery": True, "specifyQuery": "json",
        "jsonQuery": "={{ JSON.stringify(" + consulta_js + ") }}",
        "options": {"response": {"response": {"neverError": True, "fullResponse": True}}},
    }, credentials={"httpHeaderAuth": {"id": "__CRED_DIRECTUS__", "name": "Directus"}}, executeOnce=True)


P = "$('Code · Periodo').first().json"
EN_RANGO = lambda campo, desde="desde_anterior": (
    "{ _and: [ { " + campo + ": { _gte: " + P + "." + desde + " } }, { " + campo + ": { _lt: " + P + ".hasta } } ] }")

programado = nodo("El día 1 a las 8:00", "scheduleTrigger", 1.2,
                  {"rule": {"interval": [{"field": "cronExpression", "expression": "0 8 1 * *"}]}})
a_mano = nodo("Probar ahora (mes en curso)", "manualTrigger", 1, {})
config = nodo(CONFIG, "set", 3.4, {"mode": "manual", "includeOtherFields": True, "options": {}, "assignments": {
    "assignments": [{"id": f"inf-c{i}", "name": n, "type": "string", "value": v} for i, (n, v) in enumerate((
        ("informe_email", "__INFORME_EMAIL__"), ("horario_oficina", "__HORARIO_OFICINA__"),
        ("tenant_nombre", "__TENANT_DISPLAY_NAME__"), ("directus_base_url", "__DIRECTUS_BASE_URL__")))]}})
activado = si("¿Activado?", "={{ String($json.informe_email || '').includes('@') }}")
periodo = nodo("Code · Periodo", "code", 2, {"jsCode": js("periodo.js")})
q = [
    consulta("HTTP · Empleados", "employees", "{ fields: 'phone,phone_normalized', limit: -1 }"),
    consulta("HTTP · Mensajes", "conversation_messages",
             "{ filter: JSON.stringify(" + EN_RANGO("created_at") + "), fields: 'session_id.session_key,canal,direccion,autor,created_at', limit: -1 }"),
    consulta("HTTP · Llamadas", "call_notes",
             "{ filter: JSON.stringify(" + EN_RANGO("start_at") + "), fields: 'start_at,duracion_minutos', limit: -1 }"),
    consulta("HTTP · Citas", "appointments",
             "{ filter: JSON.stringify({ _and: [ { source: { _eq: 'ai' } }, " + EN_RANGO("created_at") + " ] }), fields: 'created_at', limit: -1 }"),
    consulta("HTTP · Notas", "tasks",
             "{ filter: JSON.stringify({ _and: [ { source: { _eq: 'ai' } }, " + EN_RANGO("created_at") + " ] }), fields: 'created_at,priority', limit: -1 }"),
    consulta("HTTP · Documentos", "documentos_recibidos",
             "{ filter: JSON.stringify(" + EN_RANGO("created_at", "desde") + "), fields: 'estado', limit: -1 }"),
    consulta("HTTP · Recordatorios", "conversation_messages",
             "{ filter: JSON.stringify({ _and: [ { texto: { _contains: 'te recordamos tu cita del' } }, { estado_envio: { _eq: 'enviado' } }, "
             + EN_RANGO("created_at", "desde") + " ] }), 'aggregate[count]': '*' }"),
    consulta("HTTP · Antes del mes anterior", "conversation_messages",
             "{ filter: JSON.stringify({ created_at: { _lt: " + P + ".desde_anterior } }), fields: 'id', limit: 1 }"),
]
marcas = nodo("Code · Marca", "code", 2, {"jsCode": marca()}, executeOnce=True)
informe = nodo("Code · Informe", "code", 2, {"jsCode": js("informe.js")})
hay = si("¿Hay actividad?", "={{ $json.omitido !== true }}")
fichero = nodo("HTML a fichero", "convertToFile", 1.1, {
    "operation": "toText", "sourceProperty": "html", "binaryPropertyName": "data",
    "options": {"fileName": "index.html"}})
pdf = nodo("HTTP · PDF", "httpRequest", 4.4, {
    "method": "POST", "url": "http://aegora-gotenberg:3000/forms/chromium/convert/html",
    "sendBody": True, "contentType": "multipart-form-data", "bodyParameters": {"parameters": [
        {"parameterType": "formBinaryData", "name": "files", "inputDataFieldName": "data"},
        {"name": "printBackground", "value": "true"}, {"name": "preferCssPageSize", "value": "true"}]},
    "options": {"timeout": 60000, "response": {"response": {"responseFormat": "file", "outputPropertyName": "pdf"}}}})
base64 = nodo("Base64 del PDF", "extractFromFile", 1, {
    "operation": "binaryToPropery", "binaryPropertyName": "pdf", "destinationKey": "pdf_b64", "options": {}})
correo = nodo("Code · Correo", "code", 2, {"jsCode": js("correo.js")})
gmail = nodo("HTTP · Gmail enviar", "httpRequest", 4.4, {
    "method": "POST", "url": "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=media",
    "authentication": "predefinedCredentialType", "nodeCredentialType": "googleOAuth2Api",
    "sendBody": True, "contentType": "raw", "rawContentType": "message/rfc822", "body": "={{ $json.mime }}",
    "options": {"response": {"response": {"neverError": True, "fullResponse": True}}},
}, credentials={"googleOAuth2Api": {"id": "__CRED_GMAIL__", "name": "Gmail"}})
resultado = nodo("Code · Resultado", "code", 2, {"jsCode": (
    "// Un informe que no sale tiene que verse: la ejecución acaba en error.\n"
    "const r = $json ?? {};\n"
    "const c = $('Code · Correo').first().json;\n"
    "if (r.statusCode >= 200 && r.statusCode < 300) return [{ json: { ok: true, para: c.para, asunto: c.asunto, resumen: c.resumen } }];\n"
    "const b = r.body || {};\n"
    "throw new Error(`Gmail rechazó el informe (${r.statusCode}): ${(b.error && b.error.message) || JSON.stringify(b).slice(0, 300)}`);\n")})

unir(programado, config)
unir(a_mano, config)
cadena(config, activado, periodo, *q, marcas, informe, hay, fichero, pdf, base64, correo, gmail, resultado)

texto = json.dumps({
    "id": "aegoraInformeMensual", "name": "INFORME · Mensual", "nodes": nodos, "connections": conexiones,
    "settings": {"executionOrder": "v1", "timezone": "Europe/Madrid",
                 "saveDataSuccessExecution": "none", "saveDataErrorExecution": "all"},
}, indent=2, ensure_ascii=False) + "\n"

if "--write" in sys.argv:
    DESTINO.write_text(texto, encoding="utf-8")
    print(f"Escrito {DESTINO}")
elif not DESTINO.exists() or DESTINO.read_text(encoding="utf-8") != texto:
    sys.exit(f"DIVERGE: {DESTINO.name} no coincide con n8n/informe/. Ejecuta: python3 n8n/informe/build.py --write")
else:
    print("Al día")
