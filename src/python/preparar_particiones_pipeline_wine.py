#!/usr/bin/env python3
"""
H4 - Particiones reproducibles y pipeline sin fuga
Dataset Wine Quality

Objetivos:
1. Cargar Wine desde PostgreSQL conservando wine_id.
2. Comprobar correspondencia con el CSV procesado.
3. Crear grupos para mantener juntos registros duplicados.
4. Crear train / validation / test reproducibles.
5. Validar ausencia de solapamientos.
6. Construir un preprocesador ajustado SOLO con train.
7. Generar evidencias reproducibles.

No modifica PostgreSQL ni MongoDB.
Esas fases se realizarán posteriormente en scripts específicos.
"""

from __future__ import annotations

import hashlib
import json
import logging
from datetime import datetime
from pathlib import Path

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from sqlalchemy import create_engine
from sklearn.compose import ColumnTransformer

from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder, StandardScaler


# ============================================================
# 1. CONFIGURACION
# ============================================================

SEMILLA = 42

PORC_TRAIN = 0.70
PORC_VALIDATION = 0.15
PORC_TEST = 0.15

ROOT = Path(__file__).resolve().parents[2]

CSV_ORIGINAL = (
    ROOT
    / "datos"
    / "processed"
    / "wine"
    / "winequality_procesado.csv"
)

DIR_PROCESSED = ROOT / "datos" / "processed" / "wine"

SALIDA_BASE = ROOT / "salidas" / "wine" / "python"

DIR_CSV = SALIDA_BASE / "csv"
DIR_GRAFICOS = SALIDA_BASE / "graficos"
DIR_JSON = SALIDA_BASE / "json"
DIR_LOGS = SALIDA_BASE / "logs"

for directorio in [
    DIR_PROCESSED,
    DIR_CSV,
    DIR_GRAFICOS,
    DIR_JSON,
    DIR_LOGS,
]:
    directorio.mkdir(parents=True, exist_ok=True)


# ============================================================
# 2. LOG
# ============================================================

LOG = DIR_LOGS / "04_preparar_particiones_pipeline_wine.log"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s",
    handlers=[
        logging.FileHandler(LOG, mode="w", encoding="utf-8"),
        logging.StreamHandler(),
    ],
)

logger = logging.getLogger(__name__)


# ============================================================
# 3. FUNCIONES
# ============================================================

def titulo(texto: str) -> None:
    linea = "=" * 72
    print(f"\n{linea}\n{texto}\n{linea}")
    logger.info(texto)


def conectar_postgresql():
    """
    Usa autenticacion local PostgreSQL.

    No contiene credenciales en codigo.
    """
    return create_engine(
        "postgresql+psycopg2:///curso_ia"
    )


def cargar_postgresql() -> pd.DataFrame:

    sql = """
    SELECT
        wine_id,
        tipo_vino,
        fixed_acidity,
        volatile_acidity,
        citric_acid,
        residual_sugar,
        chlorides,
        free_sulfur_dioxide,
        total_sulfur_dioxide,
        density,
        ph,
        sulphates,
        alcohol,
        quality
    FROM wine.mediciones
    ORDER BY wine_id;
    """

    engine = conectar_postgresql()

    try:
        df = pd.read_sql_query(sql, engine)
    finally:
        engine.dispose()

    df = df.rename(
        columns={
            "fixed_acidity": "fixed acidity",
            "volatile_acidity": "volatile acidity",
            "citric_acid": "citric acid",
            "residual_sugar": "residual sugar",
            "free_sulfur_dioxide": "free sulfur dioxide",
            "total_sulfur_dioxide": "total sulfur dioxide",
            "ph": "pH",
        }
    )

    return df


def crear_huella_fila(fila: pd.Series) -> str:
    """
    Crea SHA-256 sobre las variables originales.

    Dos observaciones idénticas tendrán la misma huella y por tanto
    pertenecerán al mismo grupo de partición.
    """

    valores = []

    for valor in fila:

        if pd.isna(valor):
            valores.append("<NA>")

        elif isinstance(valor, (float, np.floating)):
            valores.append(format(float(valor), ".15g"))

        else:
            valores.append(str(valor))

    texto = "|".join(valores)

    return hashlib.sha256(
        texto.encode("utf-8")
    ).hexdigest()


def comprobar_interseccion(
    a: pd.DataFrame,
    b: pd.DataFrame,
    nombre_a: str,
    nombre_b: str,
) -> int:

    grupos_a = set(a["grupo_duplicado"])
    grupos_b = set(b["grupo_duplicado"])

    comunes = grupos_a.intersection(grupos_b)

    print(
        f"{nombre_a} <-> {nombre_b}: "
        f"{len(comunes)} grupos compartidos"
    )

    return len(comunes)


def resumen_particion(
    nombre: str,
    df: pd.DataFrame,
    total: int,
) -> dict:

    return {
        "particion": nombre,
        "filas": int(len(df)),
        "porcentaje": round(len(df) / total * 100, 4),
        "grupos_unicos": int(
            df["grupo_duplicado"].nunique()
        ),
        "quality_media": round(
            float(df["quality"].mean()), 4
        ),
        "quality_min": int(df["quality"].min()),
        "quality_max": int(df["quality"].max()),
        "red": int(
            (df["tipo_vino"] == "red").sum()
        ),
        "white": int(
            (df["tipo_vino"] == "white").sum()
        ),
    }


# ============================================================
# 4. CARGA
# ============================================================

titulo("H4 - PARTICIONES Y PIPELINE SIN FUGA - WINE")

logger.info("Proyecto: %s", ROOT)
logger.info("Semilla: %s", SEMILLA)

csv = pd.read_csv(CSV_ORIGINAL)

pg = cargar_postgresql()

print(f"CSV        : {csv.shape}")
print(f"PostgreSQL : {pg.shape}")


# ============================================================
# 5. COMPROBACION CSV VS POSTGRESQL
# ============================================================

titulo("1. VALIDACION CSV VS POSTGRESQL")

pg_sin_id = (
    pg.drop(columns=["wine_id"])
    .reset_index(drop=True)
)

csv_comparacion = csv.reset_index(drop=True)

if list(csv_comparacion.columns) != list(pg_sin_id.columns):
    raise RuntimeError(
        "Las columnas CSV y PostgreSQL no coinciden."
    )

for columna in csv_comparacion.columns:

    a = csv_comparacion[columna]
    b = pg_sin_id[columna]

    if pd.api.types.is_numeric_dtype(a):

        iguales = np.allclose(
            pd.to_numeric(a),
            pd.to_numeric(b),
            equal_nan=True,
        )

    else:

        iguales = (
            a.astype(str).to_numpy()
            == b.astype(str).to_numpy()
        ).all()

    print(
        f"{columna:<25} "
        f"{'OK' if iguales else 'ERROR'}"
    )

    if not iguales:
        raise RuntimeError(
            f"Diferencias detectadas en {columna}"
        )

print(
    "\nOK: PostgreSQL y CSV corresponden fila a fila."
)


# ============================================================
# 6. CREAR GRUPOS DE DUPLICADOS
# ============================================================

titulo("2. IDENTIFICACION DE GRUPOS DUPLICADOS")

columnas_originales = [
    c for c in pg.columns
    if c != "wine_id"
]

pg["grupo_duplicado"] = pg[
    columnas_originales
].apply(
    crear_huella_fila,
    axis=1,
)

numero_grupos = pg["grupo_duplicado"].nunique()

duplicados_adicionales = (
    len(pg) - numero_grupos
)

print("Filas:", len(pg))
print("Grupos únicos:", numero_grupos)
print(
    "Duplicados adicionales:",
    duplicados_adicionales,
)

logger.info(
    "Filas=%d grupos=%d duplicados_adicionales=%d",
    len(pg),
    numero_grupos,
    duplicados_adicionales,
)


# ============================================================
# 7. SPLIT ESTRATIFICADO 70 / 15 / 15 POR GRUPOS
# ============================================================

titulo("3. CREACION DE PARTICIONES ESTRATIFICADAS")

"""
La unidad de reparto es grupo_duplicado, nunca una fila aislada.

Cada grupo pertenece a un único estrato porque su huella incluye
tipo_vino, quality y el resto de las variables originales.

Dentro de cada combinación tipo_vino + quality:

1. Se obtienen los grupos únicos.
2. Se barajan reproduciblemente.
3. Se calcula cuántos grupos corresponden a train, validation y test.
4. Se aplica el método de restos mayores.
5. Se asigna cada grupo completo a una sola partición.

Ejemplo para cinco grupos quality=9:

    train      = 3 grupos
    validation = 1 grupo
    test       = 1 grupo
"""

rng = np.random.default_rng(SEMILLA)

proporciones = np.array(
    [
        PORC_TRAIN,
        PORC_VALIDATION,
        PORC_TEST,
    ],
    dtype=float,
)

nombres_particiones = np.array(
    [
        "train",
        "validation",
        "test",
    ],
    dtype=object,
)

asignaciones_grupos = []

estratos = (
    pg[
        [
            "tipo_vino",
            "quality",
            "grupo_duplicado",
        ]
    ]
    .drop_duplicates()
    .groupby(
        [
            "tipo_vino",
            "quality",
        ],
        sort=True,
    )
)

for (
    tipo_vino,
    quality,
), estrato in estratos:

    grupos_estrato = (
        estrato["grupo_duplicado"]
        .drop_duplicates()
        .to_numpy(copy=True)
    )

    rng.shuffle(grupos_estrato)

    numero_grupos_estrato = len(
        grupos_estrato
    )

    cantidades_teoricas = (
        proporciones
        * numero_grupos_estrato
    )

    cantidades = np.floor(
        cantidades_teoricas
    ).astype(int)

    grupos_pendientes = (
        numero_grupos_estrato
        - cantidades.sum()
    )

    restos = (
        cantidades_teoricas
        - cantidades
    )

    # Desempate reproducible:
    # mayor resto y, en igualdad, train antes que
    # validation y test.
    orden_restos = np.argsort(
        -restos,
        kind="stable",
    )

    for posicion in orden_restos[
        :grupos_pendientes
    ]:
        cantidades[posicion] += 1

    inicio_grupo = 0

    for nombre, cantidad in zip(
        nombres_particiones,
        cantidades,
    ):

        fin_grupo = (
            inicio_grupo
            + cantidad
        )

        for grupo in grupos_estrato[
            inicio_grupo:fin_grupo
        ]:

            asignaciones_grupos.append(
                {
                    "grupo_duplicado":
                        grupo,
                    "particion":
                        nombre,
                    "estrato_tipo_vino":
                        tipo_vino,
                    "estrato_quality":
                        int(quality),
                }
            )

        inicio_grupo = fin_grupo


mapa_particiones = pd.DataFrame(
    asignaciones_grupos
)

if mapa_particiones[
    "grupo_duplicado"
].duplicated().any():

    raise RuntimeError(
        "Un grupo ha recibido más de una partición."
    )


pg_particionado = pg.merge(
    mapa_particiones[
        [
            "grupo_duplicado",
            "particion",
        ]
    ],
    on="grupo_duplicado",
    how="left",
    validate="many_to_one",
)

if pg_particionado[
    "particion"
].isna().any():

    raise RuntimeError(
        "Existen filas sin partición asignada."
    )


train = (
    pg_particionado.loc[
        pg_particionado["particion"]
        == "train"
    ]
    .drop(columns=["particion"])
    .copy()
)

validation = (
    pg_particionado.loc[
        pg_particionado["particion"]
        == "validation"
    ]
    .drop(columns=["particion"])
    .copy()
)

test = (
    pg_particionado.loc[
        pg_particionado["particion"]
        == "test"
    ]
    .drop(columns=["particion"])
    .copy()
)


print(
    "Grupos asignados:",
    len(mapa_particiones),
)

print(
    "\nGrupos por partición:"
)

print(
    mapa_particiones[
        "particion"
    ]
    .value_counts()
    .reindex(
        [
            "train",
            "validation",
            "test",
        ]
    )
    .to_string()
)

print(
    "\nDistribución de grupos "
    "por tipo_vino + quality:"
)

distribucion_grupos = (
    mapa_particiones
    .groupby(
        [
            "estrato_tipo_vino",
            "estrato_quality",
            "particion",
        ]
    )
    .size()
    .unstack(
        fill_value=0
    )
    .reindex(
        columns=[
            "train",
            "validation",
            "test",
        ],
        fill_value=0,
    )
)

print(
    distribucion_grupos.to_string()
)

# ============================================================
# 8. VALIDACIONES ANTI-FUGA
# ============================================================

titulo("4. VALIDACIONES ANTI-FUGA")

errores = 0

errores += comprobar_interseccion(
    train,
    validation,
    "TRAIN",
    "VALIDATION",
)

errores += comprobar_interseccion(
    train,
    test,
    "TRAIN",
    "TEST",
)

errores += comprobar_interseccion(
    validation,
    test,
    "VALIDATION",
    "TEST",
)

ids_train = set(train["wine_id"])
ids_validation = set(validation["wine_id"])
ids_test = set(test["wine_id"])

solapamiento_ids = (
    len(ids_train & ids_validation)
    + len(ids_train & ids_test)
    + len(ids_validation & ids_test)
)

print(
    "\nwine_id compartidos:",
    solapamiento_ids,
)

todos_ids = (
    ids_train
    | ids_validation
    | ids_test
)

print(
    "wine_id recuperados:",
    len(todos_ids),
    "/",
    len(pg),
)

if len(todos_ids) != len(pg):
    raise RuntimeError(
        "No se han repartido todas las filas."
    )

if errores != 0:
    raise RuntimeError(
        "FUGA DETECTADA: existen grupos duplicados "
        "en varias particiones."
    )

if solapamiento_ids != 0:
    raise RuntimeError(
        "FUGA DETECTADA: wine_id repetidos."
    )

print(
    "\nOK: no existen grupos duplicados "
    "compartidos entre particiones."
)


# ============================================================
# 9. RESUMEN DE PARTICIONES
# ============================================================

titulo("5. RESUMEN DE PARTICIONES")

resumenes = [
    resumen_particion(
        "train",
        train,
        len(pg),
    ),
    resumen_particion(
        "validation",
        validation,
        len(pg),
    ),
    resumen_particion(
        "test",
        test,
        len(pg),
    ),
]

resumen_df = pd.DataFrame(resumenes)

print(
    resumen_df.to_string(index=False)
)


# ============================================================
# 10. PIPELINE DE PREPROCESAMIENTO
# ============================================================

titulo("6. PIPELINE SIN FUGA")

TARGET = "quality"

COLUMNAS_NO_MODELO = [
    "wine_id",
    "grupo_duplicado",
    TARGET,
]

X_train = train.drop(
    columns=COLUMNAS_NO_MODELO
)

y_train = train[TARGET].copy()

X_validation = validation.drop(
    columns=COLUMNAS_NO_MODELO
)

X_test = test.drop(
    columns=COLUMNAS_NO_MODELO
)

columnas_categoricas = [
    "tipo_vino"
]

columnas_numericas = [
    c for c in X_train.columns
    if c not in columnas_categoricas
]

print(
    "Columnas numéricas:",
    len(columnas_numericas),
)

print(
    "Columnas categóricas:",
    columnas_categoricas,
)


preprocesador = ColumnTransformer(
    transformers=[
        (
            "numericas",
            StandardScaler(),
            columnas_numericas,
        ),
        (
            "categoricas",
            OneHotEncoder(
                handle_unknown="ignore",
                sparse_output=False,
            ),
            columnas_categoricas,
        ),
    ],
    remainder="drop",
)


pipeline_preprocesamiento = Pipeline(
    steps=[
        (
            "preprocesamiento",
            preprocesador,
        )
    ]
)


# MUY IMPORTANTE:
# fit SOLO sobre entrenamiento.

pipeline_preprocesamiento.fit(
    X_train,
    y_train,
)

print(
    "\nPipeline ajustado "
    "EXCLUSIVAMENTE con TRAIN."
)


# Validation y test únicamente se transforman.

X_train_transformado = (
    pipeline_preprocesamiento.transform(
        X_train
    )
)

X_validation_transformado = (
    pipeline_preprocesamiento.transform(
        X_validation
    )
)

X_test_transformado = (
    pipeline_preprocesamiento.transform(
        X_test
    )
)

print(
    "Train transformado     :",
    X_train_transformado.shape,
)

print(
    "Validation transformado:",
    X_validation_transformado.shape,
)

print(
    "Test transformado      :",
    X_test_transformado.shape,
)


# ============================================================
# 11. COMPROBACION DEL ESCALADO
# ============================================================

titulo("7. CONTROL DEL PREPROCESAMIENTO")

scaler = (
    pipeline_preprocesamiento
    .named_steps["preprocesamiento"]
    .named_transformers_["numericas"]
)

control_scaler = pd.DataFrame(
    {
        "variable": columnas_numericas,
        "media_aprendida_train": scaler.mean_,
        "escala_aprendida_train": scaler.scale_,
    }
)

print(
    control_scaler.to_string(index=False)
)


# ============================================================
# 12. GUARDAR PARTICIONES CONGELADAS
# ============================================================

titulo("8. GUARDANDO PARTICIONES")

columnas_salida = [
    "wine_id",
    "grupo_duplicado",
] + columnas_originales

train[columnas_salida].to_csv(
    DIR_PROCESSED / "wine_train.csv",
    index=False,
)

validation[columnas_salida].to_csv(
    DIR_PROCESSED / "wine_validation.csv",
    index=False,
)

test[columnas_salida].to_csv(
    DIR_PROCESSED / "wine_test.csv",
    index=False,
)

print(
    DIR_PROCESSED / "wine_train.csv"
)
print(
    DIR_PROCESSED / "wine_validation.csv"
)
print(
    DIR_PROCESSED / "wine_test.csv"
)


# ============================================================
# 13. EVIDENCIAS CSV
# ============================================================

resumen_df.to_csv(
    DIR_CSV
    / "20_resumen_particiones_h4.csv",
    index=False,
)

control_scaler.to_csv(
    DIR_CSV
    / "21_parametros_scaler_train_h4.csv",
    index=False,
)

manifiesto_filas = pd.concat(
    [
        train[
            [
                "wine_id",
                "grupo_duplicado",
                "tipo_vino",
                "quality",
            ]
        ].assign(particion="train"),

        validation[
            [
                "wine_id",
                "grupo_duplicado",
                "tipo_vino",
                "quality",
            ]
        ].assign(particion="validation"),

        test[
            [
                "wine_id",
                "grupo_duplicado",
                "tipo_vino",
                "quality",
            ]
        ].assign(particion="test"),
    ],
    ignore_index=True,
)

manifiesto_filas = manifiesto_filas.sort_values(
    "wine_id"
)

manifiesto_filas.to_csv(
    DIR_CSV
    / "22_manifiesto_particiones_h4.csv",
    index=False,
)


# ============================================================
# 14. VALIDACIONES CSV
# ============================================================

validaciones = pd.DataFrame(
    [
        {
            "validacion":
                "grupos_train_validation",
            "resultado": len(
                set(train["grupo_duplicado"])
                & set(validation["grupo_duplicado"])
            ),
            "esperado": 0,
        },
        {
            "validacion":
                "grupos_train_test",
            "resultado": len(
                set(train["grupo_duplicado"])
                & set(test["grupo_duplicado"])
            ),
            "esperado": 0,
        },
        {
            "validacion":
                "grupos_validation_test",
            "resultado": len(
                set(validation["grupo_duplicado"])
                & set(test["grupo_duplicado"])
            ),
            "esperado": 0,
        },
        {
            "validacion":
                "wine_id_solapados",
            "resultado": solapamiento_ids,
            "esperado": 0,
        },
        {
            "validacion":
                "filas_totales_recuperadas",
            "resultado": len(todos_ids),
            "esperado": len(pg),
        },
    ]
)

validaciones["ok"] = (
    validaciones["resultado"]
    == validaciones["esperado"]
)

validaciones.to_csv(
    DIR_CSV
    / "23_validaciones_anti_fuga_h4.csv",
    index=False,
)


# ============================================================
# 15. GRAFICO
# ============================================================

titulo("9. GRAFICO DE PARTICIONES")

fig, ax = plt.subplots(
    figsize=(8, 5)
)

ax.bar(
    resumen_df["particion"],
    resumen_df["filas"],
)

ax.set_title(
    "H4 - Distribución de las particiones Wine"
)

ax.set_xlabel(
    "Partición"
)

ax.set_ylabel(
    "Número de registros"
)

for i, fila in resumen_df.iterrows():

    ax.text(
        i,
        fila["filas"],
        f'{fila["filas"]}\n'
        f'{fila["porcentaje"]:.2f}%',
        ha="center",
        va="bottom",
    )

fig.tight_layout()

fig.savefig(
    DIR_GRAFICOS
    / "08_particiones_h4.png",
    dpi=150,
)

fig.savefig(
    DIR_GRAFICOS
    / "08_particiones_h4.pdf",
)

plt.close(fig)


# ============================================================
# 16. MANIFIESTO JSON
# ============================================================

titulo("10. MANIFIESTO DEL EXPERIMENTO")

manifiesto = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "fecha_ejecucion":
        datetime.now().isoformat(
            timespec="seconds"
        ),
    "semilla": SEMILLA,
    "objetivo": TARGET,
    "estrategia": "regresion",
    "particion_objetivo": {
        "train": PORC_TRAIN,
        "validation": PORC_VALIDATION,
        "test": PORC_TEST,
    },
    "filas_totales": int(len(pg)),
    "grupos_unicos": int(numero_grupos),
    "duplicados_adicionales":
        int(duplicados_adicionales),
    "particiones": resumenes,
    "anti_fuga": {
        "grupos_train_validation": 0,
        "grupos_train_test": 0,
        "grupos_validation_test": 0,
        "wine_id_solapados":
            int(solapamiento_ids),
    },
    "pipeline": {
        "fit": "solo_train",
        "numericas":
            columnas_numericas,
        "categoricas":
            columnas_categoricas,
        "transformacion_numerica":
            "StandardScaler",
        "transformacion_categorica":
            "OneHotEncoder",
    },
}

with open(
    DIR_JSON
    / "04_manifiesto_h4_pipeline.json",
    "w",
    encoding="utf-8",
) as f:

    json.dump(
        manifiesto,
        f,
        ensure_ascii=False,
        indent=2,
    )


# ============================================================
# 17. RESULTADO FINAL
# ============================================================

titulo("H4 PYTHON COMPLETADO")

print(
    "Particiones congeladas:"
)

print(
    f"  TRAIN      {len(train):5d} "
    f"({len(train) / len(pg) * 100:.2f} %)"
)

print(
    f"  VALIDATION {len(validation):5d} "
    f"({len(validation) / len(pg) * 100:.2f} %)"
)

print(
    f"  TEST       {len(test):5d} "
    f"({len(test) / len(pg) * 100:.2f} %)"
)

print()
print(
    "Grupos duplicados compartidos: 0"
)

print(
    "wine_id solapados: 0"
)

print(
    "Pipeline: FIT SOLO SOBRE TRAIN"
)

print()
print(
    "Siguiente fase:"
)

print(
    "Validar estas mismas particiones "
    "desde R/RStudio."
)

logger.info(
    "H4 Python completado correctamente."
)
