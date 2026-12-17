#!/usr/bin/env python3
"""
H4 - Exploración exhaustiva de las particiones Wine
Python / Spyder

Analiza las particiones congeladas:
- train
- validation
- test

Genera evidencias para:
- análisis estadístico;
- comparación de particiones;
- PostgreSQL;
- MongoDB;
- Grafana;
- Apache Superset.

No recalcula el split y no modifica las bases de datos.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime
from pathlib import Path

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd


# ============================================================
# 1. CONFIGURACION
# ============================================================

ROOT = Path(__file__).resolve().parents[2]

DATOS_WINE = (
    ROOT
    / "datos"
    / "processed"
    / "wine"
)

SALIDA_BASE = (
    ROOT
    / "salidas"
    / "wine"
    / "python"
)

DIR_CSV = SALIDA_BASE / "csv"
DIR_GRAFICOS = SALIDA_BASE / "graficos"
DIR_JSON = SALIDA_BASE / "json"
DIR_LOGS = SALIDA_BASE / "logs"

for directorio in [
    DIR_CSV,
    DIR_GRAFICOS,
    DIR_JSON,
    DIR_LOGS,
]:
    directorio.mkdir(
        parents=True,
        exist_ok=True,
    )


RUTAS_PARTICIONES = {
    "train":
        DATOS_WINE / "wine_train.csv",
    "validation":
        DATOS_WINE / "wine_validation.csv",
    "test":
        DATOS_WINE / "wine_test.csv",
}


COLUMNAS_CONTROL = [
    "wine_id",
    "grupo_duplicado",
]

COLUMNAS_CATEGORICAS = [
    "tipo_vino",
    "quality",
]

COLUMNAS_NUMERICAS = [
    "fixed acidity",
    "volatile acidity",
    "citric acid",
    "residual sugar",
    "chlorides",
    "free sulfur dioxide",
    "total sulfur dioxide",
    "density",
    "pH",
    "sulphates",
    "alcohol",
]

TARGET = "quality"

COLORES_PARTICIONES = {
    "train": "#1565C0",
    "validation": "#F9A825",
    "test": "#2E7D32",
}


# ============================================================
# 2. LOG
# ============================================================

RUTA_LOG = (
    DIR_LOGS
    / "05_explorar_h4_wine.log"
)

logging.basicConfig(
    level=logging.INFO,
    format=(
        "%(asctime)s | "
        "%(levelname)s | "
        "%(message)s"
    ),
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
    """Muestra y registra un encabezado."""

    linea = "=" * 72

    print(
        f"\n{linea}\n"
        f"{texto}\n"
        f"{linea}"
    )

    logger.info(texto)


def guardar_figura(
    figura: plt.Figure,
    nombre: str,
) -> None:
    """Guarda una figura en PNG y PDF."""

    figura.tight_layout()

    figura.savefig(
        DIR_GRAFICOS / f"{nombre}.png",
        dpi=160,
        bbox_inches="tight",
    )

    figura.savefig(
        DIR_GRAFICOS / f"{nombre}.pdf",
        bbox_inches="tight",
    )

    plt.close(figura)


def validar_particion(
    nombre: str,
    df: pd.DataFrame,
) -> None:
    """Valida la estructura básica de una partición."""

    columnas_necesarias = (
        COLUMNAS_CONTROL
        + ["tipo_vino"]
        + COLUMNAS_NUMERICAS
        + [TARGET]
    )

    faltantes = [
        columna
        for columna in columnas_necesarias
        if columna not in df.columns
    ]

    if faltantes:
        raise RuntimeError(
            f"{nombre}: faltan columnas "
            f"{faltantes}"
        )

    if df["wine_id"].duplicated().any():
        raise RuntimeError(
            f"{nombre}: existen wine_id duplicados"
        )

    if df.isna().any().any():
        logger.warning(
            "%s contiene valores nulos",
            nombre,
        )


# ============================================================
# 3. CARGA Y VALIDACION
# ============================================================

titulo(
    "H4 - EXPLORACION EXHAUSTIVA WINE - PYTHON"
)

particiones: dict[str, pd.DataFrame] = {}

for nombre, ruta in RUTAS_PARTICIONES.items():

    if not ruta.exists():
        raise FileNotFoundError(
            f"No existe: {ruta}"
        )

    df = pd.read_csv(ruta)

    validar_particion(
        nombre,
        df,
    )

    df["particion"] = nombre

    particiones[nombre] = df

    print(
        f"{nombre:<12} "
        f"{len(df):5d} filas "
        f"{len(df.columns):2d} columnas"
    )


completo = pd.concat(
    particiones.values(),
    ignore_index=True,
)

print(
    f"\nTotal: {len(completo)} filas"
)

if len(completo) != 6497:
    raise RuntimeError(
        "El total debe ser 6497."
    )

if completo["wine_id"].nunique() != 6497:
    raise RuntimeError(
        "Los wine_id no son únicos globalmente."
    )

fuga_grupos = (
    completo.groupby(
        "grupo_duplicado"
    )["particion"]
    .nunique()
    .gt(1)
    .sum()
)

if fuga_grupos != 0:
    raise RuntimeError(
        f"Existen {fuga_grupos} grupos con fuga."
    )

print(
    "Grupos únicos:",
    completo["grupo_duplicado"].nunique(),
)

print(
    "Grupos con fuga:",
    fuga_grupos,
)

logger.info(
    "Carga validada: filas=%d grupos=%d fuga=%d",
    len(completo),
    completo["grupo_duplicado"].nunique(),
    fuga_grupos,
)

# ============================================================
# 4. PERFIL GENERAL DE LAS PARTICIONES
# ============================================================

titulo("1. PERFIL GENERAL DE LAS PARTICIONES")

resumen_general = []

for nombre, df in particiones.items():

    resumen_general.append(
        {
            "particion": nombre,
            "filas": len(df),
            "porcentaje": round(
                len(df) / len(completo) * 100,
                4,
            ),
            "wine_id_unicos":
                df["wine_id"].nunique(),
            "grupos_unicos":
                df["grupo_duplicado"].nunique(),
            "quality_media": round(
                df["quality"].mean(),
                4,
            ),
            "quality_mediana": round(
                df["quality"].median(),
                4,
            ),
            "quality_std": round(
                df["quality"].std(),
                4,
            ),
            "quality_min":
                int(df["quality"].min()),
            "quality_max":
                int(df["quality"].max()),
            "vino_red":
                int((df["tipo_vino"] == "red").sum()),
            "vino_white":
                int((df["tipo_vino"] == "white").sum()),
        }
    )

resumen_general_df = pd.DataFrame(
    resumen_general
)

print(
    resumen_general_df.to_string(
        index=False
    )
)

resumen_general_df.to_csv(
    DIR_CSV
    / "25_resumen_general_particiones_h4.csv",
    index=False,
)


# ============================================================
# 5. ESTADISTICOS DESCRIPTIVOS POR PARTICION
# ============================================================

titulo("2. ESTADISTICOS DESCRIPTIVOS")

estadisticos = []

for nombre, df in particiones.items():

    for variable in COLUMNAS_NUMERICAS + [TARGET]:

        serie = df[variable]

        estadisticos.append(
            {
                "particion": nombre,
                "variable": variable,
                "n": int(serie.count()),
                "media": float(serie.mean()),
                "mediana": float(serie.median()),
                "std": float(serie.std()),
                "min": float(serie.min()),
                "q25": float(
                    serie.quantile(0.25)
                ),
                "q75": float(
                    serie.quantile(0.75)
                ),
                "max": float(serie.max()),
                "iqr": float(
                    serie.quantile(0.75)
                    - serie.quantile(0.25)
                ),
            }
        )

estadisticos_df = pd.DataFrame(
    estadisticos
)

estadisticos_df.to_csv(
    DIR_CSV
    / "26_estadisticos_particiones_h4.csv",
    index=False,
)

print(
    estadisticos_df.head(15).to_string(
        index=False
    )
)

print(
    "\nRegistros estadísticos generados:",
    len(estadisticos_df),
)


# ============================================================
# 6. ESTADISTICOS POR TIPO DE VINO
# ============================================================

titulo("3. ESTADISTICOS POR TIPO DE VINO")

estadisticos_tipo = []

for nombre, df in particiones.items():

    for tipo_vino, grupo in df.groupby(
        "tipo_vino"
    ):

        for variable in COLUMNAS_NUMERICAS + [TARGET]:

            serie = grupo[variable]

            estadisticos_tipo.append(
                {
                    "particion": nombre,
                    "tipo_vino": tipo_vino,
                    "variable": variable,
                    "n": int(serie.count()),
                    "media": float(
                        serie.mean()
                    ),
                    "mediana": float(
                        serie.median()
                    ),
                    "std": float(
                        serie.std()
                    ),
                    "min": float(
                        serie.min()
                    ),
                    "max": float(
                        serie.max()
                    ),
                }
            )

estadisticos_tipo_df = pd.DataFrame(
    estadisticos_tipo
)

estadisticos_tipo_df.to_csv(
    DIR_CSV
    / "27_estadisticos_tipo_vino_h4.csv",
    index=False,
)

print(
    estadisticos_tipo_df.head(15).to_string(
        index=False
    )
)


# ============================================================
# 7. ESTADISTICOS POR QUALITY
# ============================================================

titulo("4. ESTADISTICOS POR QUALITY")

estadisticos_quality = []

for nombre, df in particiones.items():

    for quality, grupo in df.groupby(
        "quality"
    ):

        registro = {
            "particion": nombre,
            "quality": int(quality),
            "filas": int(len(grupo)),
        }

        for variable in COLUMNAS_NUMERICAS:

            registro[
                f"{variable}_media"
            ] = float(
                grupo[variable].mean()
            )

        estadisticos_quality.append(
            registro
        )

estadisticos_quality_df = pd.DataFrame(
    estadisticos_quality
)

estadisticos_quality_df.to_csv(
    DIR_CSV
    / "28_estadisticos_quality_h4.csv",
    index=False,
)

print(
    estadisticos_quality_df.to_string(
        index=False
    )
)


# ============================================================
# 8. DISTRIBUCION QUALITY
# ============================================================

titulo("5. DISTRIBUCION DE QUALITY")

distribucion_quality = (
    completo.groupby(
        [
            "particion",
            "tipo_vino",
            "quality",
        ],
        observed=True,
    )
    .size()
    .reset_index(
        name="filas"
    )
)

totales_particion_tipo = (
    distribucion_quality.groupby(
        [
            "particion",
            "tipo_vino",
        ]
    )["filas"]
    .transform("sum")
)

distribucion_quality[
    "porcentaje"
] = (
    distribucion_quality["filas"]
    / totales_particion_tipo
    * 100
)

distribucion_quality.to_csv(
    DIR_CSV
    / "29_distribucion_quality_particiones_h4.csv",
    index=False,
)

print(
    distribucion_quality.to_string(
        index=False
    )
)


# ============================================================
# 9. COMPARACION DE MEDIAS ENTRE PARTICIONES
# ============================================================

titulo("6. COMPARACION ENTRE PARTICIONES")

comparacion_medias = (
    completo.groupby(
        "particion",
        observed=True,
    )[COLUMNAS_NUMERICAS + [TARGET]]
    .mean()
    .transpose()
    .reset_index()
    .rename(
        columns={
            "index": "variable"
        }
    )
)

for nombre in [
    "train",
    "validation",
    "test",
]:
    if nombre not in comparacion_medias.columns:
        raise RuntimeError(
            f"Falta partición {nombre}"
        )

comparacion_medias[
    "dif_validation_vs_train_pct"
] = np.where(
    comparacion_medias["train"] != 0,
    (
        (
            comparacion_medias["validation"]
            - comparacion_medias["train"]
        )
        / comparacion_medias["train"]
        * 100
    ),
    np.nan,
)

comparacion_medias[
    "dif_test_vs_train_pct"
] = np.where(
    comparacion_medias["train"] != 0,
    (
        (
            comparacion_medias["test"]
            - comparacion_medias["train"]
        )
        / comparacion_medias["train"]
        * 100
    ),
    np.nan,
)

comparacion_medias.to_csv(
    DIR_CSV
    / "30_comparacion_medias_particiones_h4.csv",
    index=False,
)

print(
    comparacion_medias.to_string(
        index=False
    )
)


# ============================================================
# 10. CONTROL DE DERIVA NORMALIZADA
# ============================================================

titulo("7. CONTROL DE DERIVA ENTRE PARTICIONES")

filas_deriva = []

for variable in COLUMNAS_NUMERICAS + [TARGET]:

    media_train = (
        particiones["train"][variable]
        .mean()
    )

    std_train = (
        particiones["train"][variable]
        .std()
    )

    for nombre in [
        "validation",
        "test",
    ]:

        media_otro = (
            particiones[nombre][variable]
            .mean()
        )

        diferencia = (
            media_otro
            - media_train
        )

        if std_train == 0:
            diferencia_std = np.nan
        else:
            diferencia_std = (
                diferencia
                / std_train
            )

        filas_deriva.append(
            {
                "variable": variable,
                "comparacion":
                    f"{nombre}_vs_train",
                "media_train":
                    float(media_train),
                "media_comparacion":
                    float(media_otro),
                "diferencia":
                    float(diferencia),
                "diferencia_std_train":
                    float(diferencia_std)
                    if not pd.isna(
                        diferencia_std
                    )
                    else np.nan,
                "abs_diferencia_std_train":
                    float(
                        abs(diferencia_std)
                    )
                    if not pd.isna(
                        diferencia_std
                    )
                    else np.nan,
            }
        )

deriva_df = pd.DataFrame(
    filas_deriva
)

deriva_df = deriva_df.sort_values(
    "abs_diferencia_std_train",
    ascending=False,
)

deriva_df.to_csv(
    DIR_CSV
    / "31_control_deriva_particiones_h4.csv",
    index=False,
)

print(
    deriva_df.to_string(
        index=False
    )
)


# ============================================================
# 11. CORRELACIONES POR PARTICION
# ============================================================

titulo("8. CORRELACIONES CON QUALITY")

correlaciones = []

for nombre, df in particiones.items():

    matriz = df[
        COLUMNAS_NUMERICAS + [TARGET]
    ].corr()

    for variable in COLUMNAS_NUMERICAS:

        correlaciones.append(
            {
                "particion": nombre,
                "variable": variable,
                "correlacion_quality":
                    float(
                        matriz.loc[
                            variable,
                            TARGET,
                        ]
                    ),
            }
        )

correlaciones_df = pd.DataFrame(
    correlaciones
)

correlaciones_df[
    "abs_correlacion_quality"
] = correlaciones_df[
    "correlacion_quality"
].abs()

correlaciones_df = (
    correlaciones_df.sort_values(
        [
            "particion",
            "abs_correlacion_quality",
        ],
        ascending=[
            True,
            False,
        ],
    )
)

correlaciones_df.to_csv(
    DIR_CSV
    / "32_correlaciones_quality_particiones_h4.csv",
    index=False,
)

print(
    correlaciones_df.to_string(
        index=False
    )
)


# ============================================================
# 12. OUTLIERS IQR
# ============================================================

titulo("9. VALORES EXTREMOS POR IQR")

resumen_outliers = []

for nombre, df in particiones.items():

    for variable in COLUMNAS_NUMERICAS:

        q1 = df[variable].quantile(
            0.25
        )

        q3 = df[variable].quantile(
            0.75
        )

        iqr = q3 - q1

        limite_inferior = (
            q1 - 1.5 * iqr
        )

        limite_superior = (
            q3 + 1.5 * iqr
        )

        mascara = (
            (df[variable] < limite_inferior)
            |
            (df[variable] > limite_superior)
        )

        numero = int(
            mascara.sum()
        )

        resumen_outliers.append(
            {
                "particion": nombre,
                "variable": variable,
                "q1": float(q1),
                "q3": float(q3),
                "iqr": float(iqr),
                "limite_inferior":
                    float(limite_inferior),
                "limite_superior":
                    float(limite_superior),
                "outliers": numero,
                "porcentaje_outliers":
                    round(
                        numero
                        / len(df)
                        * 100,
                        4,
                    ),
            }
        )

outliers_df = pd.DataFrame(
    resumen_outliers
)

outliers_df.to_csv(
    DIR_CSV
    / "33_outliers_iqr_particiones_h4.csv",
    index=False,
)

print(
    outliers_df.to_string(
        index=False
    )
)


# ============================================================
# 13. MANIFIESTO PARCIAL EDA
# ============================================================

titulo("10. RESUMEN DEL ANALISIS")

max_deriva = (
    deriva_df.iloc[0]
)

correlacion_train = (
    correlaciones_df.loc[
        correlaciones_df["particion"]
        == "train"
    ]
    .sort_values(
        "abs_correlacion_quality",
        ascending=False,
    )
)

top_correlacion = (
    correlacion_train.iloc[0]
)

resumen_eda = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "fecha":
        datetime.now().isoformat(
            timespec="seconds"
        ),
    "filas": int(
        len(completo)
    ),
    "grupos_unicos": int(
        completo[
            "grupo_duplicado"
        ].nunique()
    ),
    "grupos_con_fuga":
        int(fuga_grupos),
    "particiones": {
        nombre: int(len(df))
        for nombre, df
        in particiones.items()
    },
    "mayor_deriva": {
        "variable":
            str(
                max_deriva[
                    "variable"
                ]
            ),
        "comparacion":
            str(
                max_deriva[
                    "comparacion"
                ]
            ),
        "desviaciones_train":
            float(
                max_deriva[
                    "abs_diferencia_std_train"
                ]
            ),
    },
    "mayor_correlacion_train_quality": {
        "variable":
            str(
                top_correlacion[
                    "variable"
                ]
            ),
        "correlacion":
            float(
                top_correlacion[
                    "correlacion_quality"
                ]
            ),
    },
}

with open(
    DIR_JSON
    / "06_resumen_eda_h4_python.json",
    "w",
    encoding="utf-8",
) as f:

    json.dump(
        resumen_eda,
        f,
        ensure_ascii=False,
        indent=2,
    )


print(
    "\nMayor deriva observada:"
)

print(
    max_deriva[
        [
            "variable",
            "comparacion",
            "abs_diferencia_std_train",
        ]
    ].to_string()
)

print(
    "\nMayor correlación absoluta "
    "con quality en TRAIN:"
)

print(
    top_correlacion[
        [
            "variable",
            "correlacion_quality",
        ]
    ].to_string()
)


titulo(
    "BLOQUE ESTADISTICO H4 PYTHON COMPLETADO"
)
