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
    RAIZ
    / "datos"
    / "processed"
    / "penguins"
    / "penguins_procesado.csv"
)

SALIDA = RAIZ / "salidas" / "penguins" / "python"

CSV_DIR = SALIDA / "csv"
GRAFICOS_DIR = SALIDA / "graficos"
JSON_DIR = SALIDA / "json"
LOG_DIR = SALIDA / "logs"

LOG_FILE = LOG_DIR / "03_analizar_penguins.log"

BIOMETRICAS = [
    "bill_length_mm",
    "bill_depth_mm",
    "flipper_length_mm",
    "body_mass_g"
]

for directorio in (
    CSV_DIR,
    GRAFICOS_DIR,
    JSON_DIR,
    LOG_DIR
):
    directorio.mkdir(
        parents=True,
        exist_ok=True
    )


# ============================================================
# LOG
# ============================================================

def log(*mensajes):
    texto = " ".join(
        str(mensaje)
        for mensaje in mensajes
    )

    print(texto)

    with LOG_FILE.open(
        "a",
        encoding="utf-8"
    ) as fichero:
        fichero.write(texto + "\n")


# ============================================================
# EXPORTACION DE GRAFICOS
# ============================================================

def guardar_grafico(figura, nombre):
    fichero_png = (
        GRAFICOS_DIR / f"{nombre}.png"
    )

    fichero_pdf = (
        GRAFICOS_DIR / f"{nombre}.pdf"
    )

    figura.savefig(
        fichero_png,
        dpi=180,
        bbox_inches="tight"
    )

    figura.savefig(
        fichero_pdf,
        bbox_inches="tight"
    )

    plt.close(figura)

    log(
        "Grafico:",
        fichero_png.relative_to(RAIZ)
    )

    log(
        "Grafico:",
        fichero_pdf.relative_to(RAIZ)
    )


# ============================================================
# CARGA
# ============================================================

def cargar_datos():
    if not DATASET.exists():
        raise FileNotFoundError(
            f"No existe: {DATASET}"
        )

    df = pd.read_csv(DATASET)

    columnas_requeridas = {
        "species",
        "island",
        "sex",
        "year",
        "registro_completo",
        "n_biometricas_disponibles",
        *BIOMETRICAS
    }

    faltantes = (
        columnas_requeridas
        -
        set(df.columns)
    )

    if faltantes:
        raise ValueError(
            "Faltan columnas: "
            f"{sorted(faltantes)}"
        )

    return df


# ============================================================
# TABLAS ANALITICAS
# ============================================================

def crear_descriptivos(df):
    filas = []

    for especie, grupo in df.groupby(
        "species"
    ):
        for variable in BIOMETRICAS:
            serie = grupo[variable].dropna()

            filas.append({
                "species": especie,
                "variable": variable,
                "n": int(len(serie)),
                "media": serie.mean(),
                "mediana": serie.median(),
                "desv_std": serie.std(),
                "minimo": serie.min(),
                "q1": serie.quantile(0.25),
                "q3": serie.quantile(0.75),
                "maximo": serie.max()
            })

    return pd.DataFrame(filas)


def crear_resumen_especies(df):
    return (
        df
        .groupby("species")
        .agg(
            registros=(
                "species",
                "size"
            ),
            sex_no_informado=(
                "sex",
                lambda x: x.isna().sum()
            ),
            masa_media_g=(
                "body_mass_g",
                "mean"
            ),
            aleta_media_mm=(
                "flipper_length_mm",
                "mean"
            ),
            pico_largo_medio_mm=(
                "bill_length_mm",
                "mean"
            ),
            pico_profundo_medio_mm=(
                "bill_depth_mm",
                "mean"
            )
        )
        .reset_index()
    )


def crear_calidad_especies(df):
    return (
        df
        .groupby("species")
        .agg(
            registros=(
                "species",
                "size"
            ),
            registros_completos=(
                "registro_completo",
                "sum"
            ),
            sin_biometria=(
                "n_biometricas_disponibles",
                lambda x: (
                    x == 0
                ).sum()
            ),
            sex_no_informado=(
                "sex",
                lambda x: x.isna().sum()
            )
        )
        .reset_index()
    )


# ============================================================
# GRAFICOS
# ============================================================

def crear_graficos(df, correlacion):
    colores = {
        "Adelie": "tab:blue",
        "Chinstrap": "tab:orange",
        "Gentoo": "tab:green"
    }

    conteos = (
        df["species"]
        .value_counts()
        .sort_index()
    )

    # --------------------------------------------------------
    # 01. Registros por especie
    # --------------------------------------------------------

    fig, ax = plt.subplots(
        figsize=(8, 5)
    )

    ax.bar(
        conteos.index,
        conteos.values,
        color=[
            colores.get(
                especie,
                "gray"
            )
            for especie in conteos.index
        ]
    )

    ax.set_title(
        "Registros por especie"
    )

    ax.set_xlabel("Especie")
    ax.set_ylabel("Registros")

    fig.tight_layout()

    guardar_grafico(
        fig,
        "01_registros_por_especie"
    )

    # --------------------------------------------------------
    # 02. Masa corporal por especie
    # --------------------------------------------------------

    especies = sorted(
        df["species"]
        .dropna()
        .unique()
    )

    datos_masa = [
        df.loc[
            df["species"] == especie,
            "body_mass_g"
        ].dropna()
        for especie in especies
    ]

    fig, ax = plt.subplots(
        figsize=(9, 6)
    )

    ax.boxplot(
        datos_masa,
        tick_labels=especies,
        showfliers=True
    )

    ax.set_title(
        "Masa corporal por especie"
    )

    ax.set_xlabel("Especie")
    ax.set_ylabel("Masa corporal (g)")

    fig.tight_layout()

    guardar_grafico(
        fig,
        "02_masa_corporal_por_especie"
    )

    # --------------------------------------------------------
    # 03. Longitud de aleta frente a masa
    # --------------------------------------------------------

    fig, ax = plt.subplots(
        figsize=(9, 6)
    )

    for especie, grupo in df.groupby(
        "species"
    ):
        ax.scatter(
            grupo["flipper_length_mm"],
            grupo["body_mass_g"],
            alpha=0.65,
            s=28,
            label=especie,
            color=colores.get(
                especie
            )
        )

    ax.set_title(
        "Longitud de aleta frente a masa corporal"
    )

    ax.set_xlabel(
        "Longitud de aleta (mm)"
    )

    ax.set_ylabel(
        "Masa corporal (g)"
    )

    ax.legend(
        title="Especie"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "03_aleta_vs_masa"
    )

    # --------------------------------------------------------
    # 04. Morfologia del pico
    # --------------------------------------------------------

    fig, ax = plt.subplots(
        figsize=(9, 6)
    )

    for especie, grupo in df.groupby(
        "species"
    ):
        ax.scatter(
            grupo["bill_length_mm"],
            grupo["bill_depth_mm"],
            alpha=0.65,
            s=28,
            label=especie,
            color=colores.get(
                especie
            )
        )

    ax.set_title(
        "Morfologia del pico por especie"
    )

    ax.set_xlabel(
        "Longitud del pico (mm)"
    )

    ax.set_ylabel(
        "Profundidad del pico (mm)"
    )

    ax.legend(
        title="Especie"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "04_morfologia_pico"
    )

    # --------------------------------------------------------
    # 05. Matriz de correlacion
    # --------------------------------------------------------

    fig, ax = plt.subplots(
        figsize=(8, 7)
    )

    imagen = ax.imshow(
        correlacion.values,
        cmap="coolwarm",
        vmin=-1,
        vmax=1
    )

    ax.set_xticks(
        range(
            len(
                correlacion.columns
            )
        ),
        labels=correlacion.columns,
        rotation=45,
        ha="right"
    )

    ax.set_yticks(
        range(
            len(
                correlacion.index
            )
        ),
        labels=correlacion.index
    )

    for fila in range(
        len(
            correlacion.index
        )
    ):
        for columna in range(
            len(
                correlacion.columns
            )
        ):
            ax.text(
                columna,
                fila,
                f"{correlacion.iloc[fila, columna]:.2f}",
                ha="center",
                va="center",
                fontsize=9
            )

    ax.set_title(
        "Correlacion entre variables biometricas"
    )

    fig.colorbar(
        imagen,
        ax=ax,
        label="Correlacion"
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "05_matriz_correlacion"
    )

    # --------------------------------------------------------
    # 06. Valores ausentes
    # --------------------------------------------------------

    columnas_calidad = [
        "species",
        "island",
        *BIOMETRICAS,
        "sex",
        "year"
    ]

    nulos = (
        df[columnas_calidad]
        .isna()
        .sum()
    )

    fig, ax = plt.subplots(
        figsize=(10, 5)
    )

    ax.bar(
        nulos.index,
        nulos.values,
        color="tab:red"
    )

    ax.set_title(
        "Valores ausentes por variable"
    )

    ax.set_xlabel("Variable")
    ax.set_ylabel("Nulos")

    ax.tick_params(
        axis="x",
        rotation=45
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "06_valores_ausentes"
    )

    # --------------------------------------------------------
    # 07. Panel EDA
    # --------------------------------------------------------

    fig, axes = plt.subplots(
        2,
        2,
        figsize=(14, 10)
    )

    axes[0, 0].bar(
        conteos.index,
        conteos.values,
        color=[
            colores.get(
                especie,
                "gray"
            )
            for especie in conteos.index
        ]
    )

    axes[0, 0].set_title(
        "Registros por especie"
    )

    for especie, grupo in df.groupby(
        "species"
    ):
        axes[0, 1].scatter(
            grupo["flipper_length_mm"],
            grupo["body_mass_g"],
            alpha=0.55,
            s=20,
            label=especie,
            color=colores.get(
                especie
            )
        )

    axes[0, 1].set_title(
        "Aleta frente a masa"
    )

    axes[0, 1].set_xlabel(
        "Aleta (mm)"
    )

    axes[0, 1].set_ylabel(
        "Masa (g)"
    )

    axes[0, 1].legend()

    for especie, grupo in df.groupby(
        "species"
    ):
        axes[1, 0].scatter(
            grupo["bill_length_mm"],
            grupo["bill_depth_mm"],
            alpha=0.55,
            s=20,
            label=especie,
            color=colores.get(
                especie
            )
        )

    axes[1, 0].set_title(
        "Morfologia del pico"
    )

    axes[1, 0].set_xlabel(
        "Longitud (mm)"
    )

    axes[1, 0].set_ylabel(
        "Profundidad (mm)"
    )

    axes[1, 1].bar(
        nulos.index,
        nulos.values,
        color="tab:red"
    )

    axes[1, 1].set_title(
        "Nulos por variable"
    )

    axes[1, 1].tick_params(
        axis="x",
        rotation=55
    )

    fig.suptitle(
        "Panel exploratorio Palmer Penguins",
        fontsize=15
    )

    fig.tight_layout()

    guardar_grafico(
        fig,
        "07_panel_eda_penguins"
    )


# ============================================================
# EJECUCION
# ============================================================

if __name__ == "__main__":
    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log(
        "ANALISIS EXPLORATORIO PALMER PENGUINS"
    )
    log("=" * 72)

    log(
        "Inicio:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    try:
        df = cargar_datos()

    except Exception as error:
        log("ERROR:", error)
        sys.exit(1)

    log(
        "Dataset:",
        DATASET.relative_to(RAIZ)
    )

    log(
        "Dimensiones:",
        df.shape[0],
        "x",
        df.shape[1]
    )

    log(
        "Nulos:",
        int(
            df.isna()
            .sum()
            .sum()
        )
    )

    # --------------------------------------------------------
    # CSV 23: descriptivos
    # --------------------------------------------------------

    descriptivos = crear_descriptivos(
        df
    )

    descriptivos.to_csv(
        CSV_DIR
        / "23_descriptivos_por_especie.csv",
        index=False
    )

    # --------------------------------------------------------
    # CSV 24: especie y sexo
    # --------------------------------------------------------

    distribucion_sex = (
        df
        .groupby(
            [
                "species",
                "sex"
            ],
            dropna=False
        )
        .size()
        .reset_index(
            name="registros"
        )
    )

    distribucion_sex["sex"] = (
        distribucion_sex["sex"]
        .fillna("no_informado")
    )

    distribucion_sex.to_csv(
        CSV_DIR
        / "24_distribucion_especie_sex.csv",
        index=False
    )

    # --------------------------------------------------------
    # CSV 25: resumen por especie
    # --------------------------------------------------------

    resumen = crear_resumen_especies(
        df
    )

    resumen.to_csv(
        CSV_DIR
        / "25_resumen_por_especie.csv",
        index=False
    )

    # --------------------------------------------------------
    # CSV 26: matriz correlacion
    # --------------------------------------------------------

    correlacion = (
        df[BIOMETRICAS]
        .corr()
    )

    correlacion.to_csv(
        CSV_DIR
        / "26_correlacion_biometricas.csv"
    )

    # --------------------------------------------------------
    # CSV 27: registros por año
    # --------------------------------------------------------

    registros_anio = (
        df
        .groupby(
            [
                "year",
                "species"
            ]
        )
        .size()
        .reset_index(
            name="registros"
        )
    )

    registros_anio.to_csv(
        CSV_DIR
        / "27_registros_por_anio_especie.csv",
        index=False
    )

    # --------------------------------------------------------
    # CSV 28: calidad por especie
    # --------------------------------------------------------

    calidad_especies = (
        crear_calidad_especies(
            df
        )
    )

    calidad_especies.to_csv(
        CSV_DIR
        / "28_calidad_por_especie.csv",
        index=False
    )

    # --------------------------------------------------------
    # Graficos
    # --------------------------------------------------------

    crear_graficos(
        df,
        correlacion
    )

    # --------------------------------------------------------
    # Mayor correlacion sin diagonal
    # --------------------------------------------------------

    mascara_diagonal = ~np.eye(
        correlacion.shape[0],
        dtype=bool
    )

    correlaciones_sin_diagonal = (
        correlacion
        .where(
            mascara_diagonal
        )
        .abs()
        .stack()
    )

    mayor_correlacion = (
        correlaciones_sin_diagonal
        .idxmax()
    )

    valor_correlacion = float(
        correlacion.loc[
            mayor_correlacion[0],
            mayor_correlacion[1]
        ]
    )

    # --------------------------------------------------------
    # JSON
    # --------------------------------------------------------

    resumen_json = {
        "dataset":
            "Palmer Penguins",

        "fecha_ejecucion":
            datetime.now().isoformat(
                timespec="seconds"
            ),

        "filas":
            int(len(df)),

        "columnas":
            int(df.shape[1]),

        "nulos":
            int(
                df.isna()
                .sum()
                .sum()
            ),

        "especies": {
            str(especie):
                int(cantidad)
            for especie, cantidad
            in df[
                "species"
            ]
            .value_counts()
            .items()
        },

        "registros_completos":
            int(
                df[
                    "registro_completo"
                ].sum()
            ),

        "registros_sin_biometria":
            int(
                (
                    df[
                        "n_biometricas_disponibles"
                    ]
                    == 0
                ).sum()
            ),

        "mayor_correlacion_biometrica": {
            "variable_1":
                mayor_correlacion[0],

            "variable_2":
                mayor_correlacion[1],

            "correlacion":
                valor_correlacion
        }
    }

    with (
        JSON_DIR
        / "03_resumen_eda_penguins.json"
    ).open(
        "w",
        encoding="utf-8"
    ) as fichero:
        json.dump(
            resumen_json,
            fichero,
            indent=2,
            ensure_ascii=False
        )

    # --------------------------------------------------------
    # Log final
    # --------------------------------------------------------

    log("")
    log("RESUMEN POR ESPECIE")

    log(
        resumen.to_string(
            index=False
        )
    )

    log("")

    log(
        "Mayor correlacion biometrica:",
        mayor_correlacion[0],
        "<->",
        mayor_correlacion[1],
        f"{valor_correlacion:.6f}"
    )

    log("")
    log("ANALISIS COMPLETADO")

    log(
        "CSV:",
        CSV_DIR.relative_to(RAIZ)
    )

    log(
        "Graficos:",
        GRAFICOS_DIR.relative_to(RAIZ)
    )

    log(
        "JSON:",
        JSON_DIR.relative_to(RAIZ)
    )

    log(
        "Fin:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log("=" * 72)
