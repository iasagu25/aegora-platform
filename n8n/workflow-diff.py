#!/usr/bin/env python3

"""
Aegora · qué workflows renderizados difieren de lo que ya tiene el n8n del tenant.

Para que `render-workflows.sh` importe y publique SOLO lo que ha cambiado. Publicar
cuesta un arranque del CLI de n8n por workflow (~6 s cada uno, en serie): con los 45
eran 5 minutos para un release que tocaba dos. Comparando, el tenant queda igual de
entero que reimportándolo todo, que es lo que importa al promocionar.

Se compara lo que define el comportamiento: nombre, nodos, conexiones y ajustes (lo
mismo que conserva `workflow-tokens.py normalize`). Todo lo demás del export
(versionId, fechas, pinData, staticData, meta...) es estado del instance.

El error seguro es "distinto de más": cuesta tiempo y nada más. Por eso cualquier
duda cuenta como cambio, y de cada uno se dice el primer punto en que difiere, para
poder ver si es un cambio de verdad o algo que n8n retoca al importar.

Uso:
  workflow-diff.py DIR_RENDERIZADO EXPORT.json

Imprime una línea por fichero renderizado:
  <estado>\\t<id>\\t<fichero>\\t<detalle>
con <estado>:
  igual         idéntico y publicado en su última versión: no se toca
  cambia        el contenido difiere: se importa y se publica
  nuevo         el tenant no lo tiene: se importa y se publica
  sin_publicar  idéntico, pero no está publicado en su última versión: solo se publica
"""

import json
import sys
from pathlib import Path


def fail(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def normalizar(valor):
    """Iguala lo que JSON no distingue y n8n podría reescribir: 2.0 frente a 2."""
    if isinstance(valor, float) and valor.is_integer():
        return int(valor)
    if isinstance(valor, dict):
        return {k: normalizar(v) for k, v in valor.items()}
    if isinstance(valor, list):
        return [normalizar(v) for v in valor]
    return valor


def forma(wf: dict) -> dict:
    """Lo que se compara. Los nodos por nombre: el orden del array no es comportamiento."""
    nodos = {}
    for n in wf.get("nodes") or []:
        nodos[n.get("name", "")] = n
    return normalizar({
        "name": wf.get("name"),
        "nodes": nodos,
        "connections": wf.get("connections") or {},
        "settings": wf.get("settings") or {},
    })


def primera_diferencia(a, b, ruta="") -> str:
    """El primer punto en que difieren, para que el PLAN diga POR QUÉ algo cambia."""
    if type(a) is not type(b):
        return f"{ruta or '/'}: tipo distinto"
    if isinstance(a, dict):
        for k in sorted(set(a) | set(b)):
            if k not in b:
                return f"{ruta}/{k}: solo en Git"
            if k not in a:
                return f"{ruta}/{k}: solo en el tenant"
            if a[k] != b[k]:
                return primera_diferencia(a[k], b[k], f"{ruta}/{k}")
        return ""
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{ruta}: {len(a)} elementos en Git, {len(b)} en el tenant"
        for i, (x, y) in enumerate(zip(a, b)):
            if x != y:
                return primera_diferencia(x, y, f"{ruta}[{i}]")
        return ""
    return f"{ruta or '/'}: valor distinto"


def main() -> None:
    if len(sys.argv) != 3:
        fail("Uso: workflow-diff.py DIR_RENDERIZADO EXPORT.json")

    directorio, export = Path(sys.argv[1]), Path(sys.argv[2])
    if not directorio.is_dir():
        fail(f"No existe el directorio: {directorio}")

    try:
        actuales = json.loads(export.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        fail(f"No se pudo leer el export del tenant ({export}): {e}")
    if not isinstance(actuales, list):
        fail("El export del tenant no es una lista de workflows.")
    por_id = {w.get("id"): w for w in actuales if isinstance(w, dict)}

    for f in sorted(directorio.glob("*.json")):
        nuevo = json.loads(f.read_text(encoding="utf-8"))
        wid = nuevo["id"]
        actual = por_id.get(wid)

        if actual is None:
            estado, detalle = "nuevo", ""
        elif actual.get("isArchived"):
            # Archivado en el tenant: que lo resuelva la importación, no esta comparación.
            estado, detalle = "cambia", "archivado en el tenant"
        else:
            a, b = forma(nuevo), forma(actual)
            if a != b:
                estado, detalle = "cambia", primera_diferencia(a, b)
            elif not actual.get("active") or (
                actual.get("activeVersionId") != actual.get("versionId")
            ):
                # Sin `activeVersionId` en el export no se puede saber qué versión está
                # publicada, y entonces se publica: mejor un arranque de más que un
                # workflow corriendo una versión vieja.
                estado, detalle = "sin_publicar", (
                    "despublicado" if not actual.get("active")
                    else "publicada otra versión"
                )
            else:
                estado, detalle = "igual", ""

        print(f"{estado}\t{wid}\t{f.name}\t{detalle}")


if __name__ == "__main__":
    main()
