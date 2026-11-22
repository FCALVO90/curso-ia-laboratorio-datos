from pathlib import Path
from datetime import datetime
import json
import sys

import numpy as np
import pandas as pd
import matplotlib.pyplot as plt


# ============================================================
# CONFIGURACION
# ============================================================

RAIZ = Path(__file__).resolve().parents[2]

DATASET = (
    RAIZ / "datos" / "processed" / "wine" /
    "winequality_procesado.csv"
)

SALIDA = RAIZ / "salidas" / "wine" / "python"
CSV_DIR = SALIDA / "csv"
GRAFICOS_DIR = SALIDA / "graficos"
JSON_DIR = SALIDA / "json"
LOG_DIR = SALIDA / "logs"

for directorio in (
    CSV_DIR,
    GRAFICOS_DIR,
    JSON_DIR,
    LOG_DIR
):
    directorio.mkdir(parents=True, exist_ok=True)

LOG_FILE = LOG_DIR / "03_analizar_wine.log"


# ============================================================
# LOG
# ============================================================

def log(mensaje=""):
    texto = str(mensaje)
    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(texto + "\n")


# ============================================================
# EXPORTACION GRAFICOS
# ============================================================

def guardar_grafico(fig, nombre):
    png = GRAFICOS_DIR / f"{nombre}.png"
    pdf = GRAFICOS_DIR / f"{nombre}.pdf"

    fig.savefig(
        png,
        dpi=180,
        bbox_inches="tight"
    )

    fig.savefig(
        pdf,
        bbox_inches="tight"
    )

    plt.close(fig)

    log(f"Grafico: {png.relative_to(RAIZ)}")
    log(f"Grafico: {pdf.relative_to(RAIZ)}")


# ============================================================
# CARGA
# ============================================================

def cargar_datos():
    if not DATASET.exists():
        raise FileNotFoundError(
            f"No existe: {DATASET}"
        )

    df = pd.read_csv(DATASET)

    obligatorias = {
        "tipo_vino",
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
        "quality"
    }

    faltantes = obligatorias - set(df.columns)

    if faltantes:
        raise ValueError(
            f"Faltan columnas: {sorted(faltantes)}"
        )

    return df


# ============================================================
# TABLAS
# ============================================================

def crear_descriptivos(df):
    variables = df.select_dtypes(
        include="number"
    ).columns.tolist()

    salida = []

    for tipo, grupo in df.groupby("tipo_vino"):
        for variable in variables:
            s = grupo[variable]

            salida.append({
                "tipo_vino": tipo,
                "variable": variable,
                "n": int(s.count()),
                "media": s.mean(),
                "mediana": s.median(),
                "desv_std": s.std(),
                "minimo": s.min(),
                "q1": s.quantile(0.25),
                "q3": s.quantile(0.75),
                "maximo": s.max()
            })

    return pd.DataFrame(salida)


def crear_distribucion_quality(df):
    tabla = (
        df.groupby(["tipo_vino", "quality"])
        .size()
        .reset_index(name="registros")
    )

    tabla["porcentaje_tipo"] = (
        tabla["registros"]
        /
        tabla.groupby("tipo_vino")[
            "registros"
        ].transform("sum")
        * 100
    ).round(2)

    return tabla


def correlaciones_quality(df):
    numericas = df.select_dtypes(
        include="number"
    )

    salida = []

    for tipo, grupo in df.groupby("tipo_vino"):
        correlaciones = (
            grupo[numericas.columns]
            .corr(numeric_only=True)["quality"]
            .drop("quality")
            .sort_values(
                key=lambda s: s.abs(),
                ascending=False
            )
        )

        for variable, correlacion in correlaciones.items():
            salida.append({
                "tipo_vino": tipo,
                "variable": variable,
                "correlacion_quality": correlacion,
                "correlacion_absoluta": abs(correlacion)
            })

    return pd.DataFrame(salida)


def matriz_correlacion(df):
    numericas = df.select_dtypes(
        include="number"
    )

    return numericas.corr()


def medias_por_quality(df):
    numericas = [
        c for c in
        df.select_dtypes(include="number").columns
        if c != "quality"
    ]

    return (
        df.groupby(
            ["tipo_vino", "quality"]
        )[numericas]
        .mean()
        .reset_index()
    )


# ============================================================
# GRAFICO 1: QUALITY
# ============================================================

def grafico_quality(df):
    tabla = (
        df.groupby(["quality", "tipo_vino"])
        .size()
        .unstack(fill_value=0)
    )

    fig, ax = plt.subplots(figsize=(10, 6))

    tabla.plot(
        kind="bar",
        ax=ax
    )

    ax.set_title(
        "Distribucion de calidad por tipo de vino"
    )
    ax.set_xlabel("Quality")
    ax.set_ylabel("Numero de registros")
    ax.legend(title="Tipo de vino")

    fig.tight_layout()

    guardar_grafico(
        fig,
        "01_distribucion_quality"
    )


# ============================================================
# GRAFICO 2: ALCOHOL VS QUALITY
# ============================================================

def grafico_alcohol_quality(df):
    fig, ax = plt.subplots(figsize=(10, 6))

    colores = {
        "red": "tab:red",
        "white": "tab:blue"
    }

    for tipo, grupo in df.groupby("tipo_vino"):
        ax.scatter(
            grupo["alcohol"],
            grupo["quality"],
            alpha=0.20,
            s=18,
            label=tipo,
            color=colores.get(tipo)
        )

    ax.set_title(
        "Relacion entre alcohol y calidad"
    )
    ax.set_xlabel("Alcohol")
    ax.set_ylabel("Quality")
    ax.legend(title="Tipo de vino")

    fig.tight_layout()

    guardar_grafico(
        fig,
        "02_alcohol_vs_quality"
    )


# ============================================================
# GRAFICO 3: BOXPLOT ALCOHOL
# ============================================================

def grafico_boxplot_alcohol(df):
    tipos = sorted(
        df["tipo_vino"].unique()
    )

    qualities = sorted(
        df["quality"].unique()
    )

    fig, axes = plt.subplots(
        1,
        len(tipos),
        figsize=(14, 6),
        sharey=True
    )

    if len(tipos) == 1:
        axes = [axes]

    for ax, tipo in zip(axes, tipos):
        grupo = df[
            df["tipo_vino"] == tipo
        ]

        datos = [
            grupo.loc[
                grupo["quality"] == q,
                "alcohol"
            ].values
            for q in qualities
        ]

        ax.boxplot(
            datos,
            tick_labels=qualities,
            showfliers=True
        )

        ax.set_title(
            f"Tipo: {tipo}"
        )

        ax.set_xlabel("Quality")
        ax.set_ylabel("Alcohol")

    fig.suptitle(
        "Distribucion de alcohol segun calidad"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "03_boxplot_alcohol_quality"
    )


# ============================================================
# GRAFICO 4: MATRIZ DE CORRELACION
# ============================================================

def grafico_correlacion(corr):
    fig, ax = plt.subplots(figsize=(11, 9))

    matriz = corr.values

    im = ax.imshow(
        matriz,
        aspect="auto",
        cmap="coolwarm",
        vmin=-1,
        vmax=1
    )

    columnas = corr.columns.tolist()

    ax.set_xticks(
        range(len(columnas))
    )
    ax.set_yticks(
        range(len(columnas))
    )

    ax.set_xticklabels(
        columnas,
        rotation=65,
        ha="right",
        fontsize=8
    )

    ax.set_yticklabels(
        columnas,
        fontsize=8
    )

    ax.set_title(
        "Matriz de correlacion de variables numericas"
    )

    fig.colorbar(
        im,
        ax=ax,
        label="Correlacion"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "04_matriz_correlacion"
    )


# ============================================================
# GRAFICO 5: CORRELACIONES CON QUALITY
# ============================================================

def grafico_correlaciones_quality(correlaciones):
    tipos = sorted(
        correlaciones["tipo_vino"].unique()
    )

    fig, axes = plt.subplots(
        1,
        len(tipos),
        figsize=(14, 7)
    )

    if len(tipos) == 1:
        axes = [axes]

    for ax, tipo in zip(axes, tipos):
        tmp = (
            correlaciones[
                correlaciones["tipo_vino"] == tipo
            ]
            .sort_values("correlacion_quality")
        )

        colores = [
            "tab:red" if x < 0 else "tab:blue"
            for x in tmp["correlacion_quality"]
        ]

        ax.barh(
            tmp["variable"],
            tmp["correlacion_quality"],
            color=colores
        )

        ax.axvline(
            0,
            color="black",
            linewidth=0.8
        )

        ax.set_title(
            f"Tipo: {tipo}"
        )

        ax.set_xlabel(
            "Correlacion con quality"
        )

    fig.suptitle(
        "Relacion lineal de las variables con quality"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "05_correlaciones_quality"
    )


# ============================================================
# GRAFICO 6: DISTRIBUCIONES
# ============================================================

def grafico_distribuciones(df):
    variables = [
        c for c in
        df.select_dtypes(include="number").columns
        if c != "quality"
    ]

    filas = 4
    columnas = 3

    fig, axes = plt.subplots(
        filas,
        columnas,
        figsize=(15, 15)
    )

    axes = axes.flatten()

    for ax, variable in zip(
        axes,
        variables
    ):
        for tipo, grupo in df.groupby(
            "tipo_vino"
        ):
            ax.hist(
                grupo[variable],
                bins=30,
                alpha=0.45,
                label=tipo
            )

        ax.set_title(variable)
        ax.set_ylabel("Frecuencia")

    for ax in axes[len(variables):]:
        ax.axis("off")

    axes[0].legend(
        title="Tipo vino"
    )

    fig.suptitle(
        "Distribucion de variables fisicoquimicas",
        fontsize=14
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "06_distribucion_variables"
    )


# ============================================================
# GRAFICO 7: PANEL EDA
# ============================================================

def grafico_panel(df, correlaciones):
    fig, axes = plt.subplots(
        2,
        2,
        figsize=(14, 11)
    )

    # Quality
    quality = (
        df.groupby(["quality", "tipo_vino"])
        .size()
        .unstack(fill_value=0)
    )

    quality.plot(
        kind="bar",
        ax=axes[0, 0]
    )

    axes[0, 0].set_title(
        "Distribucion de quality"
    )
    axes[0, 0].set_xlabel("Quality")
    axes[0, 0].set_ylabel("Registros")

    # Alcohol
    for tipo, grupo in df.groupby(
        "tipo_vino"
    ):
        axes[0, 1].hist(
            grupo["alcohol"],
            bins=30,
            alpha=0.5,
            label=tipo
        )

    axes[0, 1].set_title(
        "Distribucion de alcohol"
    )
    axes[0, 1].set_xlabel("Alcohol")
    axes[0, 1].legend()

    # Volatile acidity / quality
    for tipo, grupo in df.groupby(
        "tipo_vino"
    ):
        medias = (
            grupo.groupby("quality")[
                "volatile acidity"
            ]
            .mean()
        )

        axes[1, 0].plot(
            medias.index,
            medias.values,
            marker="o",
            label=tipo
        )

    axes[1, 0].set_title(
        "Acidez volatil media por quality"
    )
    axes[1, 0].set_xlabel("Quality")
    axes[1, 0].set_ylabel(
        "Volatile acidity"
    )
    axes[1, 0].legend()

    # Top correlaciones globales
    corr_global = (
        df.select_dtypes(include="number")
        .corr()["quality"]
        .drop("quality")
        .sort_values()
    )

    colores = [
        "tab:red" if x < 0 else "tab:blue"
        for x in corr_global.values
    ]

    axes[1, 1].barh(
        corr_global.index,
        corr_global.values,
        color=colores
    )

    axes[1, 1].axvline(
        0,
        color="black",
        linewidth=0.8
    )

    axes[1, 1].set_title(
        "Correlacion global con quality"
    )

    fig.suptitle(
        "Panel exploratorio Wine Quality",
        fontsize=15
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "07_panel_eda_wine"
    )


# ============================================================
# MAIN
# ============================================================

if __name__ == "__main__":

    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log("ANALISIS EXPLORATORIO WINE QUALITY")
    log("=" * 72)

    log(
        f"Inicio: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    try:
        df = cargar_datos()

    except Exception as e:
        log(f"ERROR: {e}")
        sys.exit(1)

    log(
        f"Dataset: {DATASET.relative_to(RAIZ)}"
    )

    log(
        f"Dimensiones: "
        f"{df.shape[0]} x {df.shape[1]}"
    )

    log("")

    # ========================================================
    # TABLAS
    # ========================================================

    descriptivos = crear_descriptivos(df)

    descriptivos.to_csv(
        CSV_DIR /
        "14_descriptivos_por_tipo_vino.csv",
        index=False
    )

    distribucion = crear_distribucion_quality(
        df
    )

    distribucion.to_csv(
        CSV_DIR /
        "15_distribucion_quality.csv",
        index=False
    )

    correlaciones = correlaciones_quality(
        df
    )

    correlaciones.to_csv(
        CSV_DIR /
        "16_correlaciones_quality.csv",
        index=False
    )

    corr = matriz_correlacion(df)

    corr.to_csv(
        CSV_DIR /
        "17_correlacion_variables.csv"
    )

    medias = medias_por_quality(df)

    medias.to_csv(
        CSV_DIR /
        "18_medias_por_quality.csv",
        index=False
    )

    # ========================================================
    # RESUMEN
    # ========================================================

    resumen_eda = []

    for tipo, grupo in df.groupby(
        "tipo_vino"
    ):

        corr_tipo = (
            correlaciones[
                correlaciones["tipo_vino"] == tipo
            ]
            .sort_values(
                "correlacion_absoluta",
                ascending=False
            )
        )

        mejor = corr_tipo.iloc[0]

        resumen_eda.append({
            "tipo_vino": tipo,
            "registros": len(grupo),
            "quality_media":
                grupo["quality"].mean(),
            "quality_mediana":
                grupo["quality"].median(),
            "alcohol_medio":
                grupo["alcohol"].mean(),
            "variable_mayor_relacion_quality":
                mejor["variable"],
            "correlacion":
                mejor["correlacion_quality"]
        })

    resumen_df = pd.DataFrame(
        resumen_eda
    )

    resumen_df.to_csv(
        CSV_DIR /
        "19_resumen_eda.csv",
        index=False
    )

    # ========================================================
    # LOG DE HALLAZGOS
    # ========================================================

    log("RESUMEN POR TIPO")
    log(
        resumen_df.to_string(
            index=False
        )
    )
    log("")

    log(
        "TOP CORRELACIONES CON QUALITY"
    )

    for tipo in sorted(
        df["tipo_vino"].unique()
    ):
        log("")
        log(tipo.upper())

        tmp = (
            correlaciones[
                correlaciones[
                    "tipo_vino"
                ] == tipo
            ]
            .sort_values(
                "correlacion_absoluta",
                ascending=False
            )
            .head(5)
        )

        log(
            tmp[
                [
                    "variable",
                    "correlacion_quality"
                ]
            ].to_string(
                index=False
            )
        )

    log("")

    # ========================================================
    # GRAFICOS
    # ========================================================

    grafico_quality(df)
    grafico_alcohol_quality(df)
    grafico_boxplot_alcohol(df)
    grafico_correlacion(corr)

    grafico_correlaciones_quality(
        correlaciones
    )

    grafico_distribuciones(df)

    grafico_panel(
        df,
        correlaciones
    )

    # ========================================================
    # JSON
    # ========================================================

    correlacion_global = (
        df.select_dtypes(include="number")
        .corr()["quality"]
        .drop("quality")
        .sort_values(
            key=lambda x: x.abs(),
            ascending=False
        )
    )

    json_data = {
        "dataset": "Wine Quality",
        "fecha_ejecucion":
            datetime.now().isoformat(
                timespec="seconds"
            ),
        "filas": int(len(df)),
        "columnas": int(df.shape[1]),
        "tipos_vino":
            sorted(
                df["tipo_vino"]
                .unique()
                .tolist()
            ),
        "quality": {
            "minimo":
                int(df["quality"].min()),
            "maximo":
                int(df["quality"].max()),
            "media":
                float(df["quality"].mean()),
            "mediana":
                float(df["quality"].median())
        },
        "correlaciones_quality_globales": {
            variable: float(valor)
            for variable, valor
            in correlacion_global.items()
        }
    }

    with (
        JSON_DIR /
        "03_resumen_eda_python.json"
    ).open(
        "w",
        encoding="utf-8"
    ) as f:
        json.dump(
            json_data,
            f,
            indent=2,
            ensure_ascii=False
        )

    log("")
    log("ANALISIS COMPLETADO")
    log(
        f"CSV:      {CSV_DIR.relative_to(RAIZ)}"
    )
    log(
        f"Graficos: {GRAFICOS_DIR.relative_to(RAIZ)}"
    )
    log(
        f"JSON:     {JSON_DIR.relative_to(RAIZ)}"
    )

    log(
        f"Fin: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    log("=" * 72)
