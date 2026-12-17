#!/usr/bin/env python3
"""
H4 - Wine Quality
Ampliacion analitica del modelo MongoDB.

Colecciones creadas:
- h4_metricas_particiones
- h4_perfil_variables
- h4_parametros_pipeline
- h4_validaciones
- h4_dashboard_quality

No modifica las particiones.
"""

from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path

import pandas as pd
from pymongo import ASCENDING, MongoClient, UpdateOne


# ============================================================
# 1. CONFIGURACION
# ============================================================

ROOT = Path(__file__).resolve().parents[2]

SALIDAS_PYTHON = (
    ROOT / "salidas" / "wine" / "python"
)

SALIDAS_MONGO = (
    ROOT
    / "salidas"
    / "wine"
    / "queries"
    / "mongodb"
)

DIR_CSV = SALIDAS_MONGO / "csv"
DIR_JSON = SALIDAS_MONGO / "json"
DIR_TXT = SALIDAS_MONGO / "txt"

for directorio in [
    DIR_CSV,
    DIR_JSON,
    DIR_TXT,
]:
    directorio.mkdir(
        parents=True,
        exist_ok=True,
    )


def titulo(texto: str) -> None:
    print("\n" + "=" * 72)
    print(texto)
    print("=" * 72)


# ============================================================
# 2. CONEXION MONGODB
# ============================================================

titulo("H4 - AMPLIACION ANALITICA MONGODB")

cliente = MongoClient(
    "mongodb://localhost:27017/",
    serverSelectionTimeoutMS=5000,
)

cliente.admin.command("ping")

db = cliente["wine"]

particiones = db["h4_particiones"]

total = particiones.count_documents({})

print("MongoDB: OK")
print("Documentos h4_particiones:", total)

if total != 6497:
    raise RuntimeError(
        f"Se esperaban 6497 documentos y hay {total}."
    )


# ============================================================
# 3. METRICAS DE PARTICIONES
# ============================================================

titulo("1. METRICAS DE PARTICIONES")

pipeline_metricas = [
    {
        "$group": {
            "_id": "$particion",
            "filas": {
                "$sum": 1
            },
            "wine_ids": {
                "$addToSet": "$wine_id"
            },
            "grupos": {
                "$addToSet": "$grupo_duplicado"
            },
            "quality_media": {
                "$avg": "$quality"
            },
            "quality_min": {
                "$min": "$quality"
            },
            "quality_max": {
                "$max": "$quality"
            },
            "vino_red": {
                "$sum": {
                    "$cond": [
                        {
                            "$eq": [
                                "$tipo_vino",
                                "red"
                            ]
                        },
                        1,
                        0
                    ]
                }
            },
            "vino_white": {
                "$sum": {
                    "$cond": [
                        {
                            "$eq": [
                                "$tipo_vino",
                                "white"
                            ]
                        },
                        1,
                        0
                    ]
                }
            },
        }
    }
]

metricas = []

for resultado in particiones.aggregate(
    pipeline_metricas
):
    filas = int(resultado["filas"])

    metricas.append(
        {
            "particion":
                resultado["_id"],
            "filas":
                filas,
            "porcentaje":
                round(
                    filas / total * 100,
                    4,
                ),
            "wine_id_unicos":
                len(resultado["wine_ids"]),
            "grupos_unicos":
                len(resultado["grupos"]),
            "quality_media":
                round(
                    float(
                        resultado[
                            "quality_media"
                        ]
                    ),
                    6,
                ),
            "quality_min":
                int(
                    resultado[
                        "quality_min"
                    ]
                ),
            "quality_max":
                int(
                    resultado[
                        "quality_max"
                    ]
                ),
            "vino_red":
                int(
                    resultado[
                        "vino_red"
                    ]
                ),
            "vino_white":
                int(
                    resultado[
                        "vino_white"
                    ]
                ),
            "fecha_actualizacion":
                datetime.now(),
        }
    )


orden = {
    "train": 1,
    "validation": 2,
    "test": 3,
}

metricas.sort(
    key=lambda x: orden[x["particion"]]
)

for fila in metricas:
    print(
        fila["particion"],
        fila["filas"],
        fila["porcentaje"],
        fila["grupos_unicos"],
        fila["quality_media"],
    )


coleccion_metricas = db[
    "h4_metricas_particiones"
]

coleccion_metricas.drop()

coleccion_metricas.insert_many(
    metricas
)

coleccion_metricas.create_index(
    [("particion", ASCENDING)],
    unique=True,
)


# ============================================================
# 4. PERFIL ESTADISTICO DESDE PYTHON
# ============================================================

titulo("2. PERFIL DE VARIABLES")

ruta_perfil = (
    SALIDAS_PYTHON
    / "csv"
    / "26_estadisticos_particiones_h4.csv"
)

perfil_df = pd.read_csv(
    ruta_perfil
)

documentos_perfil = []

for fila in perfil_df.to_dict(
    orient="records"
):
    documentos_perfil.append(
        {
            "particion":
                str(fila["particion"]),
            "variable":
                str(fila["variable"]),
            "n":
                int(fila["n"]),
            "media":
                float(fila["media"]),
            "mediana":
                float(fila["mediana"]),
            "desviacion_estandar":
                float(fila["std"]),
            "minimo":
                float(fila["min"]),
            "q25":
                float(fila["q25"]),
            "q75":
                float(fila["q75"]),
            "maximo":
                float(fila["max"]),
            "iqr":
                float(fila["iqr"]),
            "origen":
                "Python",
        }
    )


coleccion_perfil = db[
    "h4_perfil_variables"
]

coleccion_perfil.drop()

coleccion_perfil.insert_many(
    documentos_perfil
)

coleccion_perfil.create_index(
    [
        ("particion", ASCENDING),
        ("variable", ASCENDING),
    ],
    unique=True,
)

print(
    "Documentos:",
    coleccion_perfil.count_documents({}),
)


# ============================================================
# 5. PARAMETROS DEL PIPELINE
# ============================================================

titulo("3. PARAMETROS DEL PIPELINE")

ruta_pipeline = (
    SALIDAS_PYTHON
    / "csv"
    / "21_parametros_scaler_train_h4.csv"
)

pipeline_df = pd.read_csv(
    ruta_pipeline
)

documentos_pipeline = []

for fila in pipeline_df.to_dict(
    orient="records"
):
    documentos_pipeline.append(
        {
            "variable":
                str(fila["variable"]),
            "tipo_variable":
                "numerica",
            "transformacion":
                "StandardScaler",
            "media_train":
                float(
                    fila[
                        "media_aprendida_train"
                    ]
                ),
            "escala_train":
                float(
                    fila[
                        "escala_aprendida_train"
                    ]
                ),
            "origen_ajuste":
                "train",
        }
    )


documentos_pipeline.append(
    {
        "variable":
            "tipo_vino",
        "tipo_variable":
            "categorica",
        "transformacion":
            "OneHotEncoder",
        "media_train":
            None,
        "escala_train":
            None,
        "origen_ajuste":
            "train",
    }
)


coleccion_pipeline = db[
    "h4_parametros_pipeline"
]

coleccion_pipeline.drop()

coleccion_pipeline.insert_many(
    documentos_pipeline
)

coleccion_pipeline.create_index(
    [("variable", ASCENDING)],
    unique=True,
)

print(
    "Documentos:",
    coleccion_pipeline.count_documents({}),
)


# ============================================================
# 6. VALIDACIONES
# ============================================================

titulo("4. VALIDACIONES")

pipeline_fuga = [
    {
        "$group": {
            "_id": "$grupo_duplicado",
            "particiones": {
                "$addToSet":
                    "$particion"
            },
        }
    },
    {
        "$project": {
            "numero": {
                "$size":
                    "$particiones"
            }
        }
    },
    {
        "$match": {
            "numero": {
                "$gt": 1
            }
        }
    },
]

grupos_fuga = len(
    list(
        particiones.aggregate(
            pipeline_fuga
        )
    )
)


grupos_unicos = len(
    particiones.distinct(
        "grupo_duplicado"
    )
)

wine_ids_unicos = len(
    particiones.distinct(
        "wine_id"
    )
)


validaciones = [
    {
        "validacion": "filas_totales",
        "resultado": total,
        "esperado": 6497,
    },
    {
        "validacion": "wine_id_unicos",
        "resultado": wine_ids_unicos,
        "esperado": 6497,
    },
    {
        "validacion": "grupos_unicos",
        "resultado": grupos_unicos,
        "esperado": 5320,
    },
    {
        "validacion": "grupos_con_fuga",
        "resultado": grupos_fuga,
        "esperado": 0,
    },
]


for nombre, esperado in {
    "train": 4543,
    "validation": 985,
    "test": 969,
}.items():
    validaciones.append(
        {
            "validacion":
                f"filas_{nombre}",
            "resultado":
                particiones.count_documents(
                    {
                        "particion":
                            nombre
                    }
                ),
            "esperado":
                esperado,
        }
    )


for nombre, esperado in {
    "train": 3,
    "validation": 1,
    "test": 1,
}.items():
    validaciones.append(
        {
            "validacion":
                f"quality9_{nombre}",
            "resultado":
                particiones.count_documents(
                    {
                        "particion":
                            nombre,
                        "quality": 9,
                    }
                ),
            "esperado":
                esperado,
        }
    )


for validacion in validaciones:
    validacion["ok"] = (
        validacion["resultado"]
        == validacion["esperado"]
    )

    validacion["origen"] = "MongoDB"


coleccion_validaciones = db[
    "h4_validaciones"
]

coleccion_validaciones.drop()

coleccion_validaciones.insert_many(
    validaciones
)

coleccion_validaciones.create_index(
    [("validacion", ASCENDING)],
    unique=True,
)


for fila in validaciones:
    print(
        f'{fila["validacion"]:<25} '
        f'{fila["resultado"]:>6} '
        f'{fila["esperado"]:>6} '
        f'{fila["ok"]}'
    )


if not all(
    fila["ok"]
    for fila in validaciones
):
    raise RuntimeError(
        "Alguna validacion MongoDB ha fallado."
    )


# ============================================================
# 7. ENRIQUECIMIENTO Y DASHBOARD QUALITY
# ============================================================

titulo("5. ENRIQUECIMIENTO DE H4_PARTICIONES")

"""
Las particiones ya están congeladas.

Este bloque NO recalcula el split. Únicamente incorpora a cada
documento las variables fisicoquímicas existentes en los CSV:

    wine_train.csv
    wine_validation.csv
    wine_test.csv

La correspondencia se realiza exclusivamente mediante wine_id.
"""

rutas_particiones = {
    "train":
        ROOT / "datos" / "processed" / "wine"
        / "wine_train.csv",
    "validation":
        ROOT / "datos" / "processed" / "wine"
        / "wine_validation.csv",
    "test":
        ROOT / "datos" / "processed" / "wine"
        / "wine_test.csv",
}

dataframes = []

for nombre_particion, ruta_csv in rutas_particiones.items():

    if not ruta_csv.exists():
        raise FileNotFoundError(
            f"No existe la partición congelada: {ruta_csv}"
        )

    df_particion = pd.read_csv(ruta_csv)

    if len(df_particion) == 0:
        raise RuntimeError(
            f"La partición {nombre_particion} está vacía."
        )

    if not (
        df_particion["particion"]
        .eq(nombre_particion)
        .all()
        if "particion" in df_particion.columns
        else True
    ):
        raise RuntimeError(
            f"Inconsistencia en la partición {nombre_particion}."
        )

    df_particion["particion_esperada"] = nombre_particion

    dataframes.append(df_particion)


datos_completos = pd.concat(
    dataframes,
    ignore_index=True,
)

if len(datos_completos) != 6497:
    raise RuntimeError(
        "Los CSV deben contener exactamente 6497 filas."
    )

if datos_completos["wine_id"].nunique() != 6497:
    raise RuntimeError(
        "Los wine_id de los CSV no son únicos."
    )


columnas_enriquecimiento = {
    "fixed acidity": "fixed_acidity",
    "volatile acidity": "volatile_acidity",
    "citric acid": "citric_acid",
    "residual sugar": "residual_sugar",
    "chlorides": "chlorides",
    "free sulfur dioxide": "free_sulfur_dioxide",
    "total sulfur dioxide": "total_sulfur_dioxide",
    "density": "density",
    "pH": "ph",
    "sulphates": "sulphates",
    "alcohol": "alcohol",
}


faltantes_csv = [
    columna
    for columna in columnas_enriquecimiento
    if columna not in datos_completos.columns
]

if faltantes_csv:
    raise RuntimeError(
        "Faltan variables en los CSV: "
        + ", ".join(faltantes_csv)
    )


operaciones = []

for fila in datos_completos.to_dict(
    orient="records"
):

    wine_id = int(fila["wine_id"])

    actualizacion = {
        destino: float(fila[origen])
        for origen, destino
        in columnas_enriquecimiento.items()
    }

    actualizacion["tipo_vino"] = str(
        fila["tipo_vino"]
    )

    actualizacion["quality"] = int(
        fila["quality"]
    )

    actualizacion["origen_variables"] = (
        "CSV_particiones_congeladas"
    )

    operaciones.append(
        UpdateOne(
            {
                "wine_id": wine_id,
                "particion":
                    str(
                        fila[
                            "particion_esperada"
                        ]
                    ),
            },
            {
                "$set": actualizacion
            },
            upsert=False,
        )
    )


resultado_actualizacion = particiones.bulk_write(
    operaciones,
    ordered=False,
)

print(
    "Operaciones solicitadas:",
    len(operaciones),
)

print(
    "Documentos encontrados:",
    resultado_actualizacion.matched_count,
)

print(
    "Documentos modificados:",
    resultado_actualizacion.modified_count,
)

if resultado_actualizacion.matched_count != 6497:
    raise RuntimeError(
        "No se encontraron los 6497 documentos "
        "de h4_particiones."
    )


# Comprobación posterior al enriquecimiento.

campos_requeridos = list(
    columnas_enriquecimiento.values()
)

consulta_incompletos = {
    "$or": [
        {
            campo: {
                "$exists": False
            }
        }
        for campo in campos_requeridos
    ]
}

documentos_incompletos = (
    particiones.count_documents(
        consulta_incompletos
    )
)

print(
    "Documentos incompletos:",
    documentos_incompletos,
)

if documentos_incompletos != 0:
    raise RuntimeError(
        "Existen documentos sin variables fisicoquímicas."
    )


# ============================================================
# 7.1. COLECCION ANALITICA PARA DASHBOARDS
# ============================================================

titulo("5.1. COLECCION PARA DASHBOARDS")

pipeline_dashboard = [
    {
        "$group": {
            "_id": {
                "particion":
                    "$particion",
                "tipo_vino":
                    "$tipo_vino",
                "quality":
                    "$quality",
            },
            "filas": {
                "$sum": 1
            },
            "grupos": {
                "$addToSet":
                    "$grupo_duplicado"
            },
            "alcohol_medio": {
                "$avg":
                    "$alcohol"
            },
            "density_media": {
                "$avg":
                    "$density"
            },
            "volatile_acidity_media": {
                "$avg":
                    "$volatile_acidity"
            },
            "chlorides_media": {
                "$avg":
                    "$chlorides"
            },
            "residual_sugar_media": {
                "$avg":
                    "$residual_sugar"
            },
            "sulphates_media": {
                "$avg":
                    "$sulphates"
            },
        }
    },
    {
        "$project": {
            "_id": 0,
            "particion":
                "$_id.particion",
            "tipo_vino":
                "$_id.tipo_vino",
            "quality":
                "$_id.quality",
            "filas": 1,
            "grupos_unicos": {
                "$size":
                    "$grupos"
            },
            "alcohol_medio": 1,
            "density_media": 1,
            "volatile_acidity_media": 1,
            "chlorides_media": 1,
            "residual_sugar_media": 1,
            "sulphates_media": 1,
        }
    },
]

dashboard = list(
    particiones.aggregate(
        pipeline_dashboard,
        allowDiskUse=True,
    )
)

dashboard.sort(
    key=lambda x: (
        orden[x["particion"]],
        x["tipo_vino"],
        x["quality"],
    )
)


coleccion_dashboard = db[
    "h4_dashboard_quality"
]

coleccion_dashboard.drop()

if dashboard:
    coleccion_dashboard.insert_many(
        dashboard
    )

coleccion_dashboard.create_index(
    [
        ("particion", ASCENDING),
        ("tipo_vino", ASCENDING),
        ("quality", ASCENDING),
    ],
    unique=True,
)

documentos_dashboard = (
    coleccion_dashboard.count_documents({})
)

print(
    "Documentos dashboard:",
    documentos_dashboard,
)

if documentos_dashboard != 39:
    raise RuntimeError(
        "Se esperaban 39 documentos de dashboard "
        f"y se han generado {documentos_dashboard}."
    )


campos_dashboard = [
    "particion",
    "tipo_vino",
    "quality",
    "filas",
    "grupos_unicos",
    "alcohol_medio",
    "density_media",
    "volatile_acidity_media",
    "chlorides_media",
    "residual_sugar_media",
    "sulphates_media",
]

for documento in dashboard:

    faltantes = [
        campo
        for campo in campos_dashboard
        if campo not in documento
    ]

    if faltantes:
        raise RuntimeError(
            "Documento dashboard incompleto: "
            + ", ".join(faltantes)
        )


print("\nMuestra dashboard:")

print(
    pd.DataFrame(
        dashboard
    )[
        campos_dashboard
    ]
    .head(8)
    .to_string(
        index=False
    )
)

# ============================================================
# 8. EVIDENCIAS CSV
# ============================================================

titulo("6. EXPORTACION DE EVIDENCIAS")

pd.DataFrame(
    metricas
).drop(
    columns=[
        "fecha_actualizacion"
    ]
).to_csv(
    DIR_CSV
    / "03_metricas_particiones_h4_mongodb.csv",
    index=False,
)


perfil_df.to_csv(
    DIR_CSV
    / "04_perfil_variables_h4_mongodb.csv",
    index=False,
)


pd.DataFrame(
    documentos_pipeline
).to_csv(
    DIR_CSV
    / "05_parametros_pipeline_h4_mongodb.csv",
    index=False,
)


pd.DataFrame(
    validaciones
).to_csv(
    DIR_CSV
    / "06_validaciones_h4_mongodb.csv",
    index=False,
)


pd.DataFrame(
    dashboard
).to_csv(
    DIR_CSV
    / "07_dashboard_quality_h4_mongodb.csv",
    index=False,
)


# ============================================================
# 9. MANIFIESTO
# ============================================================

manifiesto = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "motor": "MongoDB",
    "database": "wine",
    "fecha":
        datetime.now().isoformat(
            timespec="seconds"
        ),
    "colecciones": {
        "h4_particiones":
            total,
        "h4_metricas_particiones":
            coleccion_metricas.count_documents({}),
        "h4_perfil_variables":
            coleccion_perfil.count_documents({}),
        "h4_parametros_pipeline":
            coleccion_pipeline.count_documents({}),
        "h4_validaciones":
            coleccion_validaciones.count_documents({}),
        "h4_dashboard_quality":
            coleccion_dashboard.count_documents({}),
    },
    "validaciones_ok":
        sum(
            fila["ok"]
            for fila in validaciones
        ),
    "validaciones_error":
        sum(
            not fila["ok"]
            for fila in validaciones
        ),
    "estado": "OK",
}


with open(
    DIR_JSON
    / "02_modelo_analitico_h4_mongodb.json",
    "w",
    encoding="utf-8",
) as archivo:
    json.dump(
        manifiesto,
        archivo,
        ensure_ascii=False,
        indent=2,
    )


# ============================================================
# 10. FINAL
# ============================================================

titulo("H4 MODELO ANALITICO MONGODB COMPLETADO")

for coleccion in [
    "h4_particiones",
    "h4_metricas_particiones",
    "h4_perfil_variables",
    "h4_parametros_pipeline",
    "h4_validaciones",
    "h4_dashboard_quality",
]:
    print(
        f"{coleccion:<28} "
        f"{db[coleccion].count_documents({})}"
    )

print()
print(
    "Validaciones OK:",
    sum(
        fila["ok"]
        for fila in validaciones
    ),
)

print(
    "Validaciones ERROR:",
    sum(
        not fila["ok"]
        for fila in validaciones
    ),
)

cliente.close()
