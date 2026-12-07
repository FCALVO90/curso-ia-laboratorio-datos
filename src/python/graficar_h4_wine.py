#!/usr/bin/env python3
"""
H4 - Visualización exhaustiva de Wine
Python / Spyder

Genera:
- Distribución de quality.
- Histogramas de todas las variables.
- Densidades aproximadas por partición.
- Boxplots por partición.
- Boxplots por quality.
- Comparación red/white.
- Relaciones de predictores con quality.
- Matrices de correlación.
- Ranking de correlaciones.
- Control visual de deriva.
- Resumen de valores extremos.
- Panel ejecutivo final.

No recalcula particiones ni modifica bases de datos.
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

DIR_DATOS = ROOT / "datos" / "processed" / "wine"
DIR_SALIDA = ROOT / "salidas" / "wine" / "python"

DIR_CSV = DIR_SALIDA / "csv"
DIR_GRAFICOS = DIR_SALIDA / "graficos"
DIR_JSON = DIR_SALIDA / "json"
DIR_LOGS = DIR_SALIDA / "logs"

for directorio in [
    DIR_CSV,
    DIR_GRAFICOS,
    DIR_JSON,
    DIR_LOGS,
]:
    directorio.mkdir(parents=True, exist_ok=True)


RUTAS = {
    "train": DIR_DATOS / "wine_train.csv",
    "validation": DIR_DATOS / "wine_validation.csv",
    "test": DIR_DATOS / "wine_test.csv",
}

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

COLORES = {
    "train": "#1565C0",
    "validation": "#F9A825",
    "test": "#2E7D32",
}

COLORES_VINO = {
    "red": "#B71C1C",
    "white": "#D4AF37",
}

ORDEN_PARTICIONES = [
    "train",
    "validation",
    "test",
]

RUTA_LOG = DIR_LOGS / "06_graficar_h4_wine.log"


# ============================================================
# 2. LOG Y FUNCIONES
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


def guardar_figura(
    figura: plt.Figure,
    nombre: str,
) -> None:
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

    logger.info(
        "Figura guardada: %s",
        nombre,
    )


def densidad_histograma(
    ax: plt.Axes,
    serie: pd.Series,
    etiqueta: str,
    color: str,
    bins: int = 30,
) -> None:
    valores = pd.to_numeric(
        serie,
        errors="coerce",
    ).dropna()

    if valores.empty:
        return

    ax.hist(
        valores,
        bins=bins,
        density=True,
        histtype="step",
        linewidth=1.8,
        label=etiqueta,
        color=color,
    )


def correlacion_segura(
    x: pd.Series,
    y: pd.Series,
) -> float:
    datos = pd.concat(
        [
            pd.to_numeric(x, errors="coerce"),
            pd.to_numeric(y, errors="coerce"),
        ],
        axis=1,
    ).dropna()

    if len(datos) < 2:
        return np.nan

    return float(
        datos.iloc[:, 0].corr(
            datos.iloc[:, 1]
        )
    )


# ============================================================
# 3. CARGA
# ============================================================

titulo("H4 - VISUALIZACION EXHAUSTIVA WINE - PYTHON")

particiones: dict[str, pd.DataFrame] = {}

for nombre, ruta in RUTAS.items():
    if not ruta.exists():
        raise FileNotFoundError(
            f"No existe {ruta}"
        )

    df = pd.read_csv(ruta)
    df["particion"] = nombre
    particiones[nombre] = df

    print(
        f"{nombre:<12}: "
        f"{len(df):5d} filas"
    )


completo = pd.concat(
    particiones.values(),
    ignore_index=True,
)

if len(completo) != 6497:
    raise RuntimeError(
        f"Se esperaban 6497 filas y hay {len(completo)}."
    )

if completo["wine_id"].nunique() != 6497:
    raise RuntimeError(
        "Los wine_id no son únicos."
    )

grupos_con_fuga = int(
    completo.groupby(
        "grupo_duplicado"
    )["particion"]
    .nunique()
    .gt(1)
    .sum()
)

if grupos_con_fuga != 0:
    raise RuntimeError(
        f"Existen {grupos_con_fuga} grupos con fuga."
    )

print("\nCarga validada.")
print("Filas:", len(completo))
print(
    "Grupos:",
    completo["grupo_duplicado"].nunique(),
)
print("Fugas:", grupos_con_fuga)


# ============================================================
# 4. DISTRIBUCION DE QUALITY
# ============================================================

titulo("1. DISTRIBUCION DE QUALITY")

fig, ax = plt.subplots(
    figsize=(10, 6)
)

quality_counts = (
    completo.groupby(
        [
            "particion",
            "quality",
        ],
        observed=True,
    )
    .size()
    .unstack(
        fill_value=0
    )
    .reindex(
        ORDEN_PARTICIONES
    )
)

quality_pct = quality_counts.div(
    quality_counts.sum(axis=1),
    axis=0,
) * 100

x = np.arange(
    len(quality_pct.columns)
)

ancho = 0.25

for indice, nombre in enumerate(
    ORDEN_PARTICIONES
):
    ax.bar(
        x + (indice - 1) * ancho,
        quality_pct.loc[nombre].values,
        width=ancho,
        label=nombre,
        color=COLORES[nombre],
    )

ax.set_xticks(x)
ax.set_xticklabels(
    quality_pct.columns
)
ax.set_xlabel("Quality")
ax.set_ylabel("Porcentaje dentro de la partición")
ax.set_title(
    "H4 - Distribución relativa de quality por partición"
)
ax.legend()

guardar_figura(
    fig,
    "09_distribucion_quality_particiones_h4",
)


# ============================================================
# 5. QUALITY POR TIPO DE VINO
# ============================================================

titulo("2. QUALITY POR TIPO DE VINO")

fig, axes = plt.subplots(
    1,
    2,
    figsize=(14, 5),
    sharey=True,
)

for ax, tipo_vino in zip(
    axes,
    ["red", "white"],
):
    subconjunto = completo.loc[
        completo["tipo_vino"] == tipo_vino
    ]

    tabla = (
        subconjunto.groupby(
            [
                "particion",
                "quality",
            ],
            observed=True,
        )
        .size()
        .unstack(
            fill_value=0
        )
        .reindex(
            ORDEN_PARTICIONES
        )
    )

    tabla_pct = tabla.div(
        tabla.sum(axis=1),
        axis=0,
    ) * 100

    x = np.arange(
        len(tabla_pct.columns)
    )

    for indice, nombre in enumerate(
        ORDEN_PARTICIONES
    ):
        ax.plot(
            x,
            tabla_pct.loc[nombre].values,
            marker="o",
            linewidth=2,
            label=nombre,
            color=COLORES[nombre],
        )

    ax.set_xticks(x)
    ax.set_xticklabels(
        tabla_pct.columns
    )
    ax.set_title(
        f"Tipo de vino: {tipo_vino}"
    )
    ax.set_xlabel("Quality")
    ax.set_ylabel("Porcentaje")
    ax.grid(
        alpha=0.25
    )

axes[0].legend()

fig.suptitle(
    "H4 - Distribución de quality por tipo de vino"
)

guardar_figura(
    fig,
    "10_quality_tipo_vino_particiones_h4",
)


# ============================================================
# 6. HISTOGRAMAS DE TODAS LAS VARIABLES
# ============================================================

titulo("3. HISTOGRAMAS DE VARIABLES NUMERICAS")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    for nombre in ORDEN_PARTICIONES:
        ax.hist(
            particiones[nombre][variable],
            bins=30,
            alpha=0.40,
            density=True,
            label=nombre,
            color=COLORES[nombre],
        )

    ax.set_title(variable)
    ax.set_xlabel(variable)
    ax.set_ylabel("Densidad")
    ax.grid(
        alpha=0.20
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

axes[0].legend()

fig.suptitle(
    "H4 - Distribuciones de variables por partición",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "11_histogramas_variables_particiones_h4",
)


# ============================================================
# 7. DENSIDADES COMPARADAS
# ============================================================

titulo("4. DENSIDADES COMPARADAS")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    for nombre in ORDEN_PARTICIONES:
        densidad_histograma(
            ax=ax,
            serie=particiones[nombre][variable],
            etiqueta=nombre,
            color=COLORES[nombre],
            bins=35,
        )

    ax.set_title(variable)
    ax.set_xlabel(variable)
    ax.set_ylabel("Densidad")
    ax.grid(
        alpha=0.20
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

axes[0].legend()

fig.suptitle(
    "H4 - Perfiles de densidad por partición",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "12_densidades_variables_particiones_h4",
)


# ============================================================
# 8. BOXPLOTS POR PARTICION
# ============================================================

titulo("5. BOXPLOTS POR PARTICION")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    datos = [
        particiones[nombre][variable]
        for nombre in ORDEN_PARTICIONES
    ]

    box = ax.boxplot(
        datos,
        tick_labels=ORDEN_PARTICIONES,
        patch_artist=True,
        showfliers=False,
    )

    for parche, nombre in zip(
        box["boxes"],
        ORDEN_PARTICIONES,
    ):
        parche.set_facecolor(
            COLORES[nombre]
        )
        parche.set_alpha(0.70)

    ax.set_title(variable)
    ax.tick_params(
        axis="x",
        rotation=20,
    )
    ax.grid(
        axis="y",
        alpha=0.20,
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

fig.suptitle(
    "H4 - Boxplots por partición, sin mostrar outliers",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "13_boxplots_variables_particiones_h4",
)


# ============================================================
# 9. VARIABLES POR QUALITY
# ============================================================

titulo("6. BOXPLOTS DE VARIABLES POR QUALITY")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(18, 19),
)

axes = axes.flatten()

quality_values = sorted(
    completo["quality"].unique()
)

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    muestras = [
        completo.loc[
            completo["quality"] == quality,
            variable,
        ]
        for quality in quality_values
    ]

    ax.boxplot(
        muestras,
        tick_labels=quality_values,
        showfliers=False,
    )

    ax.set_title(variable)
    ax.set_xlabel("Quality")
    ax.set_ylabel(variable)
    ax.grid(
        axis="y",
        alpha=0.20,
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

fig.suptitle(
    "H4 - Distribución de variables por quality",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "14_boxplots_variables_quality_h4",
)


# ============================================================
# 10. COMPARACION RED / WHITE
# ============================================================

titulo("7. COMPARACION RED Y WHITE")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    datos = [
        completo.loc[
            completo["tipo_vino"] == tipo,
            variable,
        ]
        for tipo in ["red", "white"]
    ]

    box = ax.boxplot(
        datos,
        tick_labels=["red", "white"],
        patch_artist=True,
        showfliers=False,
    )

    for parche, tipo in zip(
        box["boxes"],
        ["red", "white"],
    ):
        parche.set_facecolor(
            COLORES_VINO[tipo]
        )
        parche.set_alpha(0.75)

    ax.set_title(variable)
    ax.grid(
        axis="y",
        alpha=0.20,
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

fig.suptitle(
    "H4 - Comparación de variables entre vino red y white",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "15_boxplots_variables_tipo_vino_h4",
)


# ============================================================
# 11. MEDIAS POR QUALITY
# ============================================================

titulo("8. EVOLUCION DE MEDIAS POR QUALITY")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    medias = (
        completo.groupby(
            [
                "particion",
                "quality",
            ],
            observed=True,
        )[variable]
        .mean()
        .reset_index()
    )

    for nombre in ORDEN_PARTICIONES:
        datos = medias.loc[
            medias["particion"] == nombre
        ]

        ax.plot(
            datos["quality"],
            datos[variable],
            marker="o",
            linewidth=1.8,
            label=nombre,
            color=COLORES[nombre],
        )

    ax.set_title(variable)
    ax.set_xlabel("Quality")
    ax.set_ylabel("Media")
    ax.grid(
        alpha=0.20
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

axes[0].legend()

fig.suptitle(
    "H4 - Medias de los predictores por quality y partición",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "16_medias_variables_quality_particiones_h4",
)


# ============================================================
# 12. DISPERSION FRENTE A QUALITY
# ============================================================

titulo("9. RELACIONES CON QUALITY")

fig, axes = plt.subplots(
    4,
    3,
    figsize=(17, 18),
)

axes = axes.flatten()

rng = np.random.default_rng(42)

for indice, variable in enumerate(
    COLUMNAS_NUMERICAS
):
    ax = axes[indice]

    for nombre in ORDEN_PARTICIONES:
        df = particiones[nombre]

        jitter = rng.normal(
            0,
            0.045,
            size=len(df),
        )

        ax.scatter(
            df[variable],
            df["quality"] + jitter,
            alpha=0.12,
            s=10,
            label=nombre,
            color=COLORES[nombre],
        )

    correlacion = correlacion_segura(
        particiones["train"][variable],
        particiones["train"]["quality"],
    )

    ax.set_title(
        f"{variable}\nr train={correlacion:.3f}"
    )
    ax.set_xlabel(variable)
    ax.set_ylabel("Quality")
    ax.grid(
        alpha=0.15
    )

for indice in range(
    len(COLUMNAS_NUMERICAS),
    len(axes),
):
    axes[indice].axis("off")

axes[0].legend()

fig.suptitle(
    "H4 - Predictores frente a quality",
    fontsize=16,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.98]
)

guardar_figura(
    fig,
    "17_scatter_variables_quality_h4",
)


# ============================================================
# 13. MATRICES DE CORRELACION
# ============================================================

titulo("10. MATRICES DE CORRELACION")

variables_correlacion = (
    COLUMNAS_NUMERICAS
    + [TARGET]
)

fig, axes = plt.subplots(
    1,
    3,
    figsize=(23, 7),
)

for ax, nombre in zip(
    axes,
    ORDEN_PARTICIONES,
):
    matriz = particiones[nombre][
        variables_correlacion
    ].corr()

    imagen = ax.imshow(
        matriz,
        cmap="coolwarm",
        vmin=-1,
        vmax=1,
        aspect="auto",
    )

    ax.set_title(
        nombre.upper()
    )

    ax.set_xticks(
        range(
            len(variables_correlacion)
        )
    )

    ax.set_yticks(
        range(
            len(variables_correlacion)
        )
    )

    ax.set_xticklabels(
        variables_correlacion,
        rotation=90,
        fontsize=8,
    )

    ax.set_yticklabels(
        variables_correlacion,
        fontsize=8,
    )

fig.colorbar(
    imagen,
    ax=axes.ravel().tolist(),
    shrink=0.85,
    label="Correlación",
)

fig.suptitle(
    "H4 - Matrices de correlación por partición",
    fontsize=16,
)

fig.subplots_adjust(
    left=0.08,
    right=0.94,
    bottom=0.28,
    top=0.87,
    wspace=0.28,
)

fig.savefig(
    DIR_GRAFICOS
    / "18_matrices_correlacion_particiones_h4.png",
    dpi=160,
    bbox_inches="tight",
)

fig.savefig(
    DIR_GRAFICOS
    / "18_matrices_correlacion_particiones_h4.pdf",
    bbox_inches="tight",
)

plt.close(fig)


# ============================================================
# 14. RANKING DE CORRELACIONES
# ============================================================

titulo("11. RANKING DE CORRELACIONES")

filas_correlacion = []

for nombre in ORDEN_PARTICIONES:
    matriz = particiones[nombre][
        variables_correlacion
    ].corr()

    for variable in COLUMNAS_NUMERICAS:
        valor = float(
            matriz.loc[
                variable,
                TARGET,
            ]
        )

        filas_correlacion.append(
            {
                "particion": nombre,
                "variable": variable,
                "correlacion_quality": valor,
                "abs_correlacion": abs(valor),
            }
        )

correlaciones_df = pd.DataFrame(
    filas_correlacion
)

correlaciones_df.to_csv(
    DIR_CSV
    / "34_ranking_correlaciones_h4.csv",
    index=False,
)

ranking_train = (
    correlaciones_df.loc[
        correlaciones_df["particion"]
        == "train"
    ]
    .sort_values(
        "correlacion_quality"
    )
)

fig, ax = plt.subplots(
    figsize=(10, 7)
)

colores_ranking = [
    "#C62828" if valor < 0
    else "#2E7D32"
    for valor in ranking_train[
        "correlacion_quality"
    ]
]

ax.barh(
    ranking_train["variable"],
    ranking_train["correlacion_quality"],
    color=colores_ranking,
)

ax.axvline(
    0,
    color="black",
    linewidth=0.8,
)

ax.set_title(
    "H4 - Correlación de predictores con quality en train"
)

ax.set_xlabel(
    "Coeficiente de correlación"
)

ax.grid(
    axis="x",
    alpha=0.20,
)

guardar_figura(
    fig,
    "19_ranking_correlaciones_quality_train_h4",
)


# ============================================================
# 15. CONTROL VISUAL DE DERIVA
# ============================================================

titulo("12. CONTROL VISUAL DE DERIVA")

filas_deriva = []

for variable in (
    COLUMNAS_NUMERICAS
    + [TARGET]
):
    media_train = float(
        particiones["train"][variable]
        .mean()
    )

    std_train = float(
        particiones["train"][variable]
        .std()
    )

    for nombre in [
        "validation",
        "test",
    ]:
        media_otro = float(
            particiones[nombre][variable]
            .mean()
        )

        diferencia_std = (
            (media_otro - media_train)
            / std_train
            if std_train != 0
            else np.nan
        )

        filas_deriva.append(
            {
                "variable": variable,
                "comparacion":
                    f"{nombre}_vs_train",
                "diferencia_std_train":
                    diferencia_std,
                "abs_diferencia_std_train":
                    abs(diferencia_std),
            }
        )

deriva_df = pd.DataFrame(
    filas_deriva
)

deriva_df.to_csv(
    DIR_CSV
    / "35_deriva_visual_h4.csv",
    index=False,
)

fig, ax = plt.subplots(
    figsize=(12, 8)
)

posiciones = np.arange(
    len(
        COLUMNAS_NUMERICAS
        + [TARGET]
    )
)

ancho = 0.35

for indice, nombre in enumerate(
    [
        "validation_vs_train",
        "test_vs_train",
    ]
):
    datos = (
        deriva_df.loc[
            deriva_df["comparacion"]
            == nombre
        ]
        .set_index("variable")
        .reindex(
            COLUMNAS_NUMERICAS
            + [TARGET]
        )
    )

    ax.barh(
        posiciones
        + (indice - 0.5) * ancho,
        datos[
            "diferencia_std_train"
        ],
        height=ancho,
        label=nombre,
        color=(
            COLORES["validation"]
            if indice == 0
            else COLORES["test"]
        ),
    )

ax.axvline(
    0,
    color="black",
    linewidth=0.8,
)

ax.axvline(
    0.10,
    color="grey",
    linestyle="--",
    linewidth=0.8,
)

ax.axvline(
    -0.10,
    color="grey",
    linestyle="--",
    linewidth=0.8,
)

ax.set_yticks(posiciones)
ax.set_yticklabels(
    COLUMNAS_NUMERICAS
    + [TARGET]
)

ax.set_xlabel(
    "Diferencia de medias en desviaciones estándar de train"
)

ax.set_title(
    "H4 - Control de deriva entre particiones"
)

ax.legend()
ax.grid(
    axis="x",
    alpha=0.20,
)

guardar_figura(
    fig,
    "20_control_deriva_particiones_h4",
)


# ============================================================
# 16. OUTLIERS IQR
# ============================================================

titulo("13. RESUMEN VISUAL DE OUTLIERS")

filas_outliers = []

for nombre in ORDEN_PARTICIONES:
    df = particiones[nombre]

    for variable in COLUMNAS_NUMERICAS:
        q1 = float(
            df[variable].quantile(0.25)
        )

        q3 = float(
            df[variable].quantile(0.75)
        )

        iqr = q3 - q1

        inferior = q1 - 1.5 * iqr
        superior = q3 + 1.5 * iqr

        mascara = (
            (df[variable] < inferior)
            |
            (df[variable] > superior)
        )

        filas_outliers.append(
            {
                "particion": nombre,
                "variable": variable,
                "outliers": int(
                    mascara.sum()
                ),
                "porcentaje": float(
                    mascara.mean() * 100
                ),
            }
        )

outliers_df = pd.DataFrame(
    filas_outliers
)

outliers_df.to_csv(
    DIR_CSV
    / "36_resumen_visual_outliers_h4.csv",
    index=False,
)

fig, ax = plt.subplots(
    figsize=(12, 8)
)

posiciones = np.arange(
    len(COLUMNAS_NUMERICAS)
)

ancho = 0.24

for indice, nombre in enumerate(
    ORDEN_PARTICIONES
):
    datos = (
        outliers_df.loc[
            outliers_df["particion"]
            == nombre
        ]
        .set_index("variable")
        .reindex(
            COLUMNAS_NUMERICAS
        )
    )

    ax.barh(
        posiciones
        + (indice - 1) * ancho,
        datos["porcentaje"],
        height=ancho,
        label=nombre,
        color=COLORES[nombre],
    )

ax.set_yticks(posiciones)
ax.set_yticklabels(
    COLUMNAS_NUMERICAS
)

ax.set_xlabel(
    "Porcentaje de valores fuera de 1,5 IQR"
)

ax.set_title(
    "H4 - Valores extremos por variable y partición"
)

ax.legend()
ax.grid(
    axis="x",
    alpha=0.20,
)

guardar_figura(
    fig,
    "21_outliers_iqr_particiones_h4",
)


# ============================================================
# 17. PANEL EJECUTIVO
# ============================================================

titulo("14. PANEL EJECUTIVO H4")

fig, axes = plt.subplots(
    2,
    3,
    figsize=(18, 11),
)

# Panel 1: tamaños
ax = axes[0, 0]

conteos = [
    len(particiones[nombre])
    for nombre in ORDEN_PARTICIONES
]

ax.bar(
    ORDEN_PARTICIONES,
    conteos,
    color=[
        COLORES[nombre]
        for nombre in ORDEN_PARTICIONES
    ],
)

for indice, valor in enumerate(
    conteos
):
    ax.text(
        indice,
        valor,
        str(valor),
        ha="center",
        va="bottom",
    )

ax.set_title("Filas por partición")
ax.set_ylabel("Filas")


# Panel 2: quality
ax = axes[0, 1]

for nombre in ORDEN_PARTICIONES:
    porcentajes = (
        particiones[nombre]["quality"]
        .value_counts(
            normalize=True
        )
        .sort_index()
        * 100
    )

    ax.plot(
        porcentajes.index,
        porcentajes.values,
        marker="o",
        label=nombre,
        color=COLORES[nombre],
    )

ax.set_title("Distribución de quality")
ax.set_xlabel("Quality")
ax.set_ylabel("%")
ax.legend()
ax.grid(
    alpha=0.20
)


# Panel 3: tipos
ax = axes[0, 2]

tipos = (
    completo.groupby(
        [
            "particion",
            "tipo_vino",
        ],
        observed=True,
    )
    .size()
    .unstack(
        fill_value=0
    )
    .reindex(
        ORDEN_PARTICIONES
    )
)

tipos.plot(
    kind="bar",
    stacked=True,
    ax=ax,
    color=[
        COLORES_VINO["red"],
        COLORES_VINO["white"],
    ],
)

ax.set_title("Tipo de vino por partición")
ax.set_xlabel("Partición")
ax.set_ylabel("Filas")
ax.tick_params(
    axis="x",
    rotation=0,
)


# Panel 4: correlaciones
ax = axes[1, 0]

top_correlaciones = (
    ranking_train
    .sort_values(
        "abs_correlacion",
        ascending=False,
    )
    .head(6)
    .sort_values(
        "correlacion_quality"
    )
)

ax.barh(
    top_correlaciones["variable"],
    top_correlaciones[
        "correlacion_quality"
    ],
    color=[
        "#C62828" if valor < 0
        else "#2E7D32"
        for valor in top_correlaciones[
            "correlacion_quality"
        ]
    ],
)

ax.axvline(
    0,
    color="black",
    linewidth=0.7,
)

ax.set_title(
    "Principales correlaciones con quality"
)


# Panel 5: deriva
ax = axes[1, 1]

deriva_ordenada = (
    deriva_df.sort_values(
        "abs_diferencia_std_train",
        ascending=False,
    )
    .head(8)
    .sort_values(
        "abs_diferencia_std_train"
    )
)

etiquetas_deriva = (
    deriva_ordenada["variable"]
    + " | "
    + deriva_ordenada["comparacion"]
)

ax.barh(
    etiquetas_deriva,
    deriva_ordenada[
        "abs_diferencia_std_train"
    ],
    color="#6A1B9A",
)

ax.axvline(
    0.10,
    color="red",
    linestyle="--",
    linewidth=0.8,
)

ax.set_title(
    "Mayores diferencias normalizadas"
)

ax.set_xlabel(
    "Desviaciones estándar de train"
)


# Panel 6: outliers
ax = axes[1, 2]

outliers_train = (
    outliers_df.loc[
        outliers_df["particion"]
        == "train"
    ]
    .sort_values(
        "porcentaje",
        ascending=False,
    )
    .head(8)
    .sort_values(
        "porcentaje"
    )
)

ax.barh(
    outliers_train["variable"],
    outliers_train["porcentaje"],
    color="#EF6C00",
)

ax.set_title(
    "Variables con más outliers en train"
)

ax.set_xlabel(
    "% fuera de 1,5 IQR"
)

fig.suptitle(
    "H4 - Panel ejecutivo de particiones y exploración Wine",
    fontsize=18,
)

fig.tight_layout(
    rect=[0, 0, 1, 0.96]
)

guardar_figura(
    fig,
    "22_panel_ejecutivo_h4_wine",
)


# ============================================================
# 18. MANIFIESTO
# ============================================================

titulo("15. MANIFIESTO DE VISUALIZACION")

graficos_generados = [
    "09_distribucion_quality_particiones_h4",
    "10_quality_tipo_vino_particiones_h4",
    "11_histogramas_variables_particiones_h4",
    "12_densidades_variables_particiones_h4",
    "13_boxplots_variables_particiones_h4",
    "14_boxplots_variables_quality_h4",
    "15_boxplots_variables_tipo_vino_h4",
    "16_medias_variables_quality_particiones_h4",
    "17_scatter_variables_quality_h4",
    "18_matrices_correlacion_particiones_h4",
    "19_ranking_correlaciones_quality_train_h4",
    "20_control_deriva_particiones_h4",
    "21_outliers_iqr_particiones_h4",
    "22_panel_ejecutivo_h4_wine",
]

manifiesto = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "lenguaje": "Python",
    "fecha_ejecucion":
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
        grupos_con_fuga,
    "variables_numericas":
        COLUMNAS_NUMERICAS,
    "graficos_generados":
        graficos_generados,
    "formatos": [
        "PNG",
        "PDF",
    ],
    "estado": "OK",
}

with open(
    DIR_JSON
    / "07_manifiesto_graficos_h4_python.json",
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
# 19. FINAL
# ============================================================

titulo("H4 GRAFICOS PYTHON COMPLETADOS")

print(
    "Gráficos principales:",
    len(graficos_generados),
)

print(
    "Archivos generados:",
    len(graficos_generados) * 2,
    "(PNG + PDF)",
)

print(
    "Tablas adicionales:",
    3,
)

print(
    "Fugas detectadas:",
    grupos_con_fuga,
)

print(
    "\nPanel principal:"
)

print(
    DIR_GRAFICOS
    / "22_panel_ejecutivo_h4_wine.png"
)

logger.info(
    "Visualización H4 Python completada."
)
