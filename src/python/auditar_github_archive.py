# ============================================================
# H4 - AUDITORIA DEL DATASET GITHUB ARCHIVE
# FASE 1: INSPECCION DE DATOS JSONL
# ============================================================

import json
from pathlib import Path
from collections import Counter
import datetime
import gzip

# ------------------------------------------------------------
# 1. CONFIGURACION
# ------------------------------------------------------------

PROYECTO = Path(__file__).resolve().parents[2]

ARCHIVO_GZ = (
    PROYECTO
    / "datos/raw/github_archive/2024-01-01-15.json.gz"
)

ARCHIVO_JSON = (
    PROYECTO
    / "datos/raw/github_archive/2024-01-01-15.json"
)

SALIDA = (
    PROYECTO
    / "salidas/github_archive"
)

SALIDA.mkdir(parents=True, exist_ok=True)

# ------------------------------------------------------------
# 2. INFORMACION DE LOS ARCHIVOS
# ------------------------------------------------------------

print("=" * 70)
print("H4 - AUDITORIA GITHUB ARCHIVE")
print("=" * 70)

print(f"Proyecto: {PROYECTO}")
print(f"Archivo comprimido: {ARCHIVO_GZ}")
print(f"Archivo JSONL: {ARCHIVO_JSON}")

print(f"Tamaño GZIP: {ARCHIVO_GZ.stat().st_size / 1024**2:.2f} MB")
print(f"Tamaño JSONL: {ARCHIVO_JSON.stat().st_size / 1024**2:.2f} MB")

# ------------------------------------------------------------
# 3. ESTRUCTURAS DE CONTROL
# ------------------------------------------------------------

total_registros = 0
registros_validos = 0
registros_error = 0

tipos_evento = Counter()
campos_principales = Counter()
campos_ausentes = Counter()
tipos_payload = Counter()

fechas = []

# ------------------------------------------------------------
# 4. LECTURA SECUENCIAL JSONL
# ------------------------------------------------------------

print("\nINICIANDO LECTURA DEL DATASET...")
with ARCHIVO_JSON.open(
    "r",
    encoding="utf-8"
) as fichero:

    for numero_linea, linea in enumerate(fichero, start=1):

        total_registros += 1

        try:

            registro = json.loads(linea)

            registros_validos += 1

            # Campos principales
            for campo in registro.keys():
                campos_principales[campo] += 1

            # Tipos de evento
            tipo = registro.get("type")

            if tipo is not None:
                tipos_evento[tipo] += 1

            # Campos ausentes
            for campo in [
                "id",
                "type",
                "actor",
                "repo",
                "payload",
                "created_at"
            ]:
                if campo not in registro or registro[campo] is None:
                    campos_ausentes[campo] += 1

            # Estructura del payload
            payload = registro.get("payload")

            if isinstance(payload, dict):
                for campo in payload.keys():
                    tipos_payload[campo] += 1

            # Fechas
            fecha = registro.get("created_at")

            if fecha:
                fechas.append(fecha)

        except (json.JSONDecodeError, TypeError):

            registros_error += 1

        # Progreso cada 100.000 registros
        if total_registros % 100000 == 0:

            print(
                f"Registros procesados: "
                f"{total_registros:,}"
            )

# ------------------------------------------------------------
# 5. RESULTADOS GENERALES
# ------------------------------------------------------------

print("\n" + "=" * 70)
print("RESULTADOS DE LA AUDITORIA")
print("=" * 70)

print(f"Registros leídos: {total_registros:,}")
print(f"Registros válidos: {registros_validos:,}")
print(f"Registros erróneos: {registros_error:,}")

if total_registros:
    print(
        f"Porcentaje válido: "
        f"{registros_validos / total_registros * 100:.2f}%"
    )

# ------------------------------------------------------------
# 6. CAMPOS PRINCIPALES
# ------------------------------------------------------------

print("\nCAMPOS PRINCIPALES")

for campo, frecuencia in campos_principales.most_common():

    porcentaje = frecuencia / registros_validos * 100

    print(
        f"{campo:20} "
        f"{frecuencia:12,} "
        f"{porcentaje:8.2f}%"
    )

# ------------------------------------------------------------
# 7. TIPOS DE EVENTOS
# ------------------------------------------------------------

print("\nDISTRIBUCION DE TIPOS DE EVENTOS")

for tipo, frecuencia in tipos_evento.most_common():

    print(f"{tipo:30} {frecuencia:12,}")

# ------------------------------------------------------------
# 8. CAMPOS AUSENTES
# ------------------------------------------------------------

print("\nCAMPOS AUSENTES O NULOS")

for campo, frecuencia in campos_ausentes.items():

    porcentaje = frecuencia / registros_validos * 100

    print(
        f"{campo:20} "
        f"{frecuencia:12,} "
        f"{porcentaje:8.2f}%"
    )

# ------------------------------------------------------------
# 9. CAMPOS INTERNOS DEL PAYLOAD
# ------------------------------------------------------------

print("\nCAMPOS EN PAYLOAD")

for campo, frecuencia in tipos_payload.most_common(30):

    print(f"{campo:30} {frecuencia:12,}")

# ------------------------------------------------------------
# 10. INTERVALO TEMPORAL
# ------------------------------------------------------------

print("\nINTERVALO TEMPORAL")

if fechas:

    print(f"Primera fecha: {min(fechas)}")
    print(f"Última fecha:  {max(fechas)}")

# ------------------------------------------------------------
# 11. EXPORTAR INFORME
# ------------------------------------------------------------

informe = {
    "archivo": ARCHIVO_JSON.name,
    "total_registros": total_registros,
    "registros_validos": registros_validos,
    "registros_error": registros_error,
    "tipos_evento": dict(tipos_evento),
    "campos_principales": dict(campos_principales),
    "campos_ausentes": dict(campos_ausentes),
    "campos_payload": dict(tipos_payload),
    "fecha_minima": min(fechas) if fechas else None,
    "fecha_maxima": max(fechas) if fechas else None
}

archivo_informe = SALIDA / "auditoria_github_archive.json"

with archivo_informe.open("w", encoding="utf-8") as fichero:

    json.dump(
        informe,
        fichero,
        indent=4,
        ensure_ascii=False
    )

print("\nINFORME GUARDADO:")
print(archivo_informe)

print("\nAUDITORIA FINALIZADA.")
