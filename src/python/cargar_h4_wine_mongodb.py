#!/usr/bin/env python3
"""
H4 - Wine Quality
Carga y validación de las particiones congeladas en MongoDB.

Origen:
    datos/processed/wine/wine_train.csv
    datos/processed/wine/wine_validation.csv
    datos/processed/wine/wine_test.csv

Destino:
    Base MongoDB: wine
    Colección: h4_particiones

El script NO recalcula las particiones.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime
from pathlib import Path

import pandas as pd
from pymongo import ASCENDING, MongoClient


# ============================================================
# CONFIGURACION
# ============================================================

SEMILLA = 42
EXPERIMENTO = "H4_WINE_SPLIT"

ROOT = Path(__file__).resolve().parents[2]

DIR_DATOS = ROOT / "datos" / "processed" / "wine"
DIR_SALIDA = ROOT / "salidas" / "wine" / "queries" / "mongodb"

DIR_CSV = DIR_SALIDA / "csv"
DIR_JSON = DIR_SALIDA / "json"
DIR_LOGS = DIR_SALIDA / "logs"
DIR_TXT = DIR_SALIDA / "txt"

for directorio in [
    DIR_CSV,
    DIR_JSON,
    DIR_LOGS,
    DIR_TXT,
]:
    directorio.mkdir(parents=True, exist_ok=True)


RUTA_TRAIN = DIR_DATOS / "wine_train.csv"
RUTA_VALIDATION = DIR_DATOS / "wine_validation.csv"
RUTA_TEST = DIR_DATOS / "wine_test.csv"

RUTA_LOG = DIR_LOGS / "02_h4_particiones_mongodb.log"


# ============================================================
# LOG
# ============================================================

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s",
    handlers=[
        logging.FileHandler(
            RUTA_LOG,
            mode="w",
            encoding="utf-8",
        ),
        logging.StreamHandler(),
    ],
)

logger = logging.getLogger(__name__)


def titulo(texto: str) -> None:
    linea = "=" * 72
    print(f"\n{linea}\n{texto}\n{linea}")
    logger.info(texto)


# ============================================================
# CARGA DE CSV
# ============================================================

titulo("H4 - CARGA DE PARTICIONES WINE EN MONGODB")

particiones = {
    "train": pd.read_csv(RUTA_TRAIN),
    "validation": pd.read_csv(RUTA_VALIDATION),
    "test": pd.read_csv(RUTA_TEST),
}

for nombre, df in particiones.items():
    print(f"{nombre:<12}: {len(df):5d} filas")

total = sum(
    len(df)
    for df in particiones.values()
)

if total != 6497:
    raise RuntimeError(
        f"Se esperaban 6497 filas y existen {total}."
    )

print(f"\nTotal: {total}")


# ============================================================
# VALIDACION ANTES DE MONGODB
# ============================================================

titulo("1. VALIDACION DEL SPLIT CONGELADO")

ids = {}

grupos = {}

for nombre, df in particiones.items():

    ids[nombre] = set(
        df["wine_id"].astype(int)
    )

    grupos[nombre] = set(
        df["grupo_duplicado"]
    )


pares = [
    ("train", "validation"),
    ("train", "test"),
    ("validation", "test"),
]

for a, b in pares:

    inter_ids = ids[a] & ids[b]
    inter_grupos = grupos[a] & grupos[b]

    print(
        f"{a:<12} vs {b:<12} | "
        f"wine_id={len(inter_ids)} | "
        f"grupos={len(inter_grupos)}"
    )

    if inter_ids or inter_grupos:
        raise RuntimeError(
            f"FUGA detectada entre {a} y {b}."
        )


todos_ids = set().union(*ids.values())

if len(todos_ids) != 6497:
    raise RuntimeError(
        "No están presentes los 6497 wine_id."
    )

print("\nOK: split congelado sin fuga.")


# ============================================================
# PREPARACION DOCUMENTOS
# ============================================================

titulo("2. PREPARACION DE DOCUMENTOS")

documentos = []

for nombre, df in particiones.items():

    for fila in df.itertuples(index=False):

        documento = {
            "wine_id": int(fila.wine_id),
            "grupo_duplicado":
                str(fila.grupo_duplicado),
            "particion": nombre,
            "tipo_vino":
                str(fila.tipo_vino),
            "quality":
                int(fila.quality),
            "semilla": SEMILLA,
            "experimento": EXPERIMENTO,
        }

        documentos.append(documento)


print(
    "Documentos preparados:",
    len(documentos),
)


# ============================================================
# CONEXION MONGODB
# ============================================================

titulo("3. CONEXION CON MONGODB")

cliente = MongoClient(
    "mongodb://localhost:27017/",
    serverSelectionTimeoutMS=5000,
)

cliente.admin.command("ping")

print("MongoDB: OK")

db = cliente["wine"]

coleccion = db["h4_particiones"]


# ============================================================
# CARGA REPRODUCIBLE
# ============================================================

titulo("4. CARGA")

# La colección pertenece exclusivamente a este experimento H4.
# La recreamos para que ejecutar el script varias veces produzca
# exactamente el mismo estado.

coleccion.drop()

resultado = coleccion.insert_many(
    documentos,
    ordered=True,
)

print(
    "Documentos insertados:",
    len(resultado.inserted_ids),
)


# ============================================================
# INDICES
# ============================================================

titulo("5. INDICES")

coleccion.create_index(
    [("wine_id", ASCENDING)],
    unique=True,
    name="uq_h4_wine_id",
)

coleccion.create_index(
    [("particion", ASCENDING)],
    name="idx_h4_particion",
)

coleccion.create_index(
    [("grupo_duplicado", ASCENDING)],
    name="idx_h4_grupo",
)

coleccion.create_index(
    [
        ("tipo_vino", ASCENDING),
        ("quality", ASCENDING),
    ],
    name="idx_h4_tipo_quality",
)

for indice in coleccion.list_indexes():
    print(indice["name"])


# ============================================================
# VALIDACIONES MONGODB
# ============================================================

titulo("6. VALIDACIONES MONGODB")

total_mongo = coleccion.count_documents({})

if total_mongo != 6497:
    raise RuntimeError(
        f"MongoDB contiene {total_mongo} documentos."
    )


conteos = {}

for nombre in [
    "train",
    "validation",
    "test",
]:

    conteos[nombre] = (
        coleccion.count_documents(
            {"particion": nombre}
        )
    )

    print(
        f"{nombre:<12}: "
        f"{conteos[nombre]}"
    )


esperados = {
    "train": 4543,
    "validation": 985,
    "test": 969,
}

if conteos != esperados:
    raise RuntimeError(
        f"Particiones inesperadas: {conteos}"
    )


# ============================================================
# DUPLICADOS wine_id
# ============================================================

pipeline_ids = [
    {
        "$group": {
            "_id": "$wine_id",
            "n": {"$sum": 1},
        }
    },
    {
        "$match": {
            "n": {"$gt": 1}
        }
    },
]

wine_id_duplicados = list(
    coleccion.aggregate(
        pipeline_ids
    )
)

print(
    "wine_id duplicados:",
    len(wine_id_duplicados),
)

if wine_id_duplicados:
    raise RuntimeError(
        "Existen wine_id duplicados en MongoDB."
    )


# ============================================================
# FUGA POR GRUPO
# ============================================================

pipeline_fuga = [
    {
        "$group": {
            "_id": "$grupo_duplicado",
            "particiones": {
                "$addToSet": "$particion"
            },
        }
    },
    {
        "$project": {
            "numero_particiones": {
                "$size": "$particiones"
            }
        }
    },
    {
        "$match": {
            "numero_particiones": {
                "$gt": 1
            }
        }
    },
]

grupos_con_fuga = list(
    coleccion.aggregate(
        pipeline_fuga
    )
)

print(
    "grupos con fuga:",
    len(grupos_con_fuga),
)

if grupos_con_fuga:
    raise RuntimeError(
        "Existen grupos presentes en varias particiones."
    )


# ============================================================
# DISTRIBUCION QUALITY
# ============================================================

titulo("7. DISTRIBUCION QUALITY")

pipeline_quality = [
    {
        "$group": {
            "_id": {
                "particion": "$particion",
                "quality": "$quality",
            },
            "filas": {
                "$sum": 1
            },
        }
    },
    {
        "$sort": {
            "_id.particion": 1,
            "_id.quality": 1,
        }
    },
]

distribucion = []

for resultado in coleccion.aggregate(
    pipeline_quality
):

    fila = {
        "particion":
            resultado["_id"]["particion"],
        "quality":
            int(resultado["_id"]["quality"]),
        "filas":
            int(resultado["filas"]),
    }

    distribucion.append(fila)


distribucion_df = pd.DataFrame(
    distribucion
)

orden = pd.CategoricalDtype(
    [
        "train",
        "validation",
        "test",
    ],
    ordered=True,
)

distribucion_df["particion"] = (
    distribucion_df["particion"]
    .astype(orden)
)

distribucion_df = (
    distribucion_df
    .sort_values(
        [
            "particion",
            "quality",
        ]
    )
)

print(
    distribucion_df.to_string(
        index=False
    )
)


# ============================================================
# QUALITY 9
# ============================================================

titulo("8. QUALITY 9")

quality_9 = {}

for nombre in [
    "train",
    "validation",
    "test",
]:

    quality_9[nombre] = (
        coleccion.count_documents(
            {
                "particion": nombre,
                "quality": 9,
            }
        )
    )

    print(
        f"{nombre:<12}: "
        f"{quality_9[nombre]}"
    )


esperado_quality_9 = {
    "train": 3,
    "validation": 1,
    "test": 1,
}

if quality_9 != esperado_quality_9:
    raise RuntimeError(
        f"Distribución quality=9 incorrecta: "
        f"{quality_9}"
    )


# ============================================================
# EVIDENCIAS
# ============================================================

titulo("9. GUARDANDO EVIDENCIAS")

resumen_df = pd.DataFrame(
    [
        {
            "particion": nombre,
            "filas": conteos[nombre],
            "porcentaje":
                round(
                    conteos[nombre]
                    / total_mongo
                    * 100,
                    4,
                ),
            "quality_9":
                quality_9[nombre],
        }
        for nombre in [
            "train",
            "validation",
            "test",
        ]
    ]
)


resumen_df.to_csv(
    DIR_CSV
    / "01_resumen_particiones_h4_mongodb.csv",
    index=False,
)

distribucion_df.to_csv(
    DIR_CSV
    / "02_distribucion_quality_h4_mongodb.csv",
    index=False,
)


validaciones = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "motor": "MongoDB",
    "base_datos": "wine",
    "coleccion": "h4_particiones",
    "experimento": EXPERIMENTO,
    "semilla": SEMILLA,
    "fecha_ejecucion":
        datetime.now().isoformat(
            timespec="seconds"
        ),
    "documentos": total_mongo,
    "wine_id_unicos": len(todos_ids),
    "grupos_unicos": len(
        set().union(*grupos.values())
    ),
    "grupos_con_fuga":
        len(grupos_con_fuga),
    "wine_id_duplicados":
        len(wine_id_duplicados),
    "particiones": conteos,
    "quality_9": quality_9,
}


with open(
    DIR_JSON
    / "01_validacion_h4_mongodb.json",
    "w",
    encoding="utf-8",
) as f:

    json.dump(
        validaciones,
        f,
        ensure_ascii=False,
        indent=2,
    )


with open(
    DIR_TXT
    / "01_validacion_h4_mongodb.txt",
    "w",
    encoding="utf-8",
) as f:

    f.write(
        "H4 - Wine - Validacion MongoDB\n"
    )

    f.write(
        "=" * 50
        + "\n"
    )

    f.write(
        f"Documentos: {total_mongo}\n"
    )

    f.write(
        f"Grupos con fuga: "
        f"{len(grupos_con_fuga)}\n"
    )

    f.write(
        f"wine_id duplicados: "
        f"{len(wine_id_duplicados)}\n"
    )

    for nombre in [
        "train",
        "validation",
        "test",
    ]:

        f.write(
            f"{nombre}: "
            f"{conteos[nombre]} "
            f"(quality=9: "
            f"{quality_9[nombre]})\n"
        )


# ============================================================
# FINAL
# ============================================================

titulo("H4 MONGODB COMPLETADO")

print(
    "Documentos:",
    total_mongo,
)

print(
    "Grupos únicos:",
    len(
        set().union(*grupos.values())
    ),
)

print(
    "Grupos con fuga:",
    len(grupos_con_fuga),
)

print(
    "wine_id duplicados:",
    len(wine_id_duplicados),
)

print()

for nombre in [
    "train",
    "validation",
    "test",
]:

    print(
        f"{nombre:<12} "
        f"{conteos[nombre]:5d} "
        f"| quality=9: "
        f"{quality_9[nombre]}"
    )


cliente.close()

logger.info(
    "H4 MongoDB completado correctamente."
)
