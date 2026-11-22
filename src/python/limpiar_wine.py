from pathlib import Path
from datetime import datetime
import json
import sys

import pandas as pd


# ============================================================
# CONFIGURACION
# ============================================================

RAIZ = Path(__file__).resolve().parents[2]

RAW_DIR = RAIZ / "datos" / "raw" / "wine"
PROCESSED_DIR = RAIZ / "datos" / "processed" / "wine"

SALIDA_DIR = RAIZ / "salidas" / "wine" / "python"
CSV_DIR = SALIDA_DIR / "csv"
JSON_DIR = SALIDA_DIR / "json"
LOG_DIR = SALIDA_DIR / "logs"

for directorio in (
    PROCESSED_DIR,
    CSV_DIR,
    JSON_DIR,
    LOG_DIR
):
    directorio.mkdir(parents=True, exist_ok=True)


FICHERO_RED = RAW_DIR / "winequality-red.csv"
FICHERO_WHITE = RAW_DIR / "winequality-white.csv"

FICHERO_PROCESADO = (
    PROCESSED_DIR / "winequality_procesado.csv"
)

LOG_FILE = LOG_DIR / "02_limpiar_wine.log"


# ============================================================
# LOG
# ============================================================

def log(mensaje=""):
    texto = str(mensaje)

    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(texto + "\n")


# ============================================================
# CARGA
# ============================================================

def cargar_wine():

    if not FICHERO_RED.exists():
        raise FileNotFoundError(FICHERO_RED)

    if not FICHERO_WHITE.exists():
        raise FileNotFoundError(FICHERO_WHITE)

    red = pd.read_csv(
        FICHERO_RED,
        sep=";"
    )

    white = pd.read_csv(
        FICHERO_WHITE,
        sep=";"
    )

    # Comprobamos que ambos datasets originales
    # tengan exactamente el mismo esquema.

    if list(red.columns) != list(white.columns):
        raise ValueError(
            "Los esquemas de wine red y wine white "
            "no coinciden."
        )

    red.insert(
        0,
        "tipo_vino",
        "red"
    )

    white.insert(
        0,
        "tipo_vino",
        "white"
    )

    combinado = pd.concat(
        [red, white],
        ignore_index=True
    )

    return red, white, combinado


# ============================================================
# VALIDACIONES
# ============================================================

def validar_rangos_fisicos(df):

    reglas = {
        "fixed acidity": (0, None),
        "volatile acidity": (0, None),
        "citric acid": (0, None),
        "residual sugar": (0, None),
        "chlorides": (0, None),
        "free sulfur dioxide": (0, None),
        "total sulfur dioxide": (0, None),
        "density": (0, None),
        "pH": (0, 14),
        "sulphates": (0, None),
        "alcohol": (0, 100),
        "quality": (0, 10)
    }

    incidencias = []

    for columna, (minimo, maximo) in reglas.items():

        serie = df[columna]

        mascara = pd.Series(
            False,
            index=df.index
        )

        if minimo is not None:
            mascara |= serie < minimo

        if maximo is not None:
            mascara |= serie > maximo

        registros = df.loc[
            mascara,
            [
                "tipo_vino",
                columna
            ]
        ].copy()

        for indice, fila in registros.iterrows():

            incidencias.append({
                "indice": int(indice),
                "tipo_vino": fila["tipo_vino"],
                "variable": columna,
                "valor": float(fila[columna]),
                "minimo_esperado": minimo,
                "maximo_esperado": maximo
            })

    return pd.DataFrame(incidencias)


def calcular_atipicos_iqr(df):

    variables = [
        c for c
        in df.select_dtypes(include="number").columns
        if c != "quality"
    ]

    resumen = []

    for tipo_vino, grupo in df.groupby("tipo_vino"):

        for variable in variables:

            serie = grupo[variable].dropna()

            q1 = serie.quantile(0.25)
            q3 = serie.quantile(0.75)

            iqr = q3 - q1

            limite_inferior = (
                q1 - 1.5 * iqr
            )

            limite_superior = (
                q3 + 1.5 * iqr
            )

            mascara = (
                (serie < limite_inferior)
                |
                (serie > limite_superior)
            )

            resumen.append({
                "tipo_vino": tipo_vino,
                "variable": variable,
                "q1": q1,
                "q3": q3,
                "iqr": iqr,
                "limite_inferior": limite_inferior,
                "limite_superior": limite_superior,
                "n_atipicos": int(
                    mascara.sum()
                ),
                "porcentaje": round(
                    mascara.mean() * 100,
                    4
                ),
                "accion": "conservar"
            })

    return pd.DataFrame(resumen)


# ============================================================
# EJECUCION
# ============================================================

if __name__ == "__main__":

    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log("LIMPIEZA Y PREPARACION DATASET WINE QUALITY")
    log("=" * 72)

    log(
        f"Inicio: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    log(f"Repositorio: {RAIZ}")
    log("")

    try:

        red, white, df = cargar_wine()

    except Exception as e:

        log(f"ERROR DURANTE LA CARGA: {e}")
        sys.exit(1)

    filas_originales = len(df)

    columnas_originales = [
        c for c in df.columns
        if c != "tipo_vino"
    ]

    # ========================================================
    # CONTROL DE NULOS
    # ========================================================

    total_nulos = int(
        df.isna().sum().sum()
    )

    log("CONTROL DE NULOS")
    log(f"Nulos encontrados: {total_nulos}")

    if total_nulos == 0:
        log(
            "Accion: no es necesaria imputacion."
        )

    log("")

    # ========================================================
    # CONTROL DUPLICADOS
    # ========================================================

    duplicados = int(
        df.duplicated(
            subset=[
                "tipo_vino"
            ] + columnas_originales
        ).sum()
    )

    porcentaje_duplicados = (
        duplicados
        / len(df)
        * 100
    )

    log("CONTROL DE DUPLICADOS")

    log(
        f"Duplicados encontrados: "
        f"{duplicados}"
    )

    log(
        f"Porcentaje: "
        f"{porcentaje_duplicados:.2f}%"
    )

    log(
        "Accion: conservar."
    )

    log(
        "Motivo: una coincidencia completa de "
        "variables fisicoquimicas no identifica "
        "inequivocamente el mismo vino y su "
        "eliminacion afectaria de forma relevante "
        "a la distribucion de quality."
    )

    log("")

    # ========================================================
    # VALIDACION DE RANGOS
    # ========================================================

    incidencias = validar_rangos_fisicos(df)

    if incidencias.empty:

        incidencias = pd.DataFrame(
            columns=[
                "indice",
                "tipo_vino",
                "variable",
                "valor",
                "minimo_esperado",
                "maximo_esperado"
            ]
        )

    incidencias.to_csv(
        CSV_DIR /
        "09_incidencias_rangos_fisicos.csv",
        index=False
    )

    log("VALIDACION DE RANGOS")

    log(
        f"Incidencias detectadas: "
        f"{len(incidencias)}"
    )

    log("")

    # ========================================================
    # OUTLIERS
    # ========================================================

    atipicos = calcular_atipicos_iqr(df)

    atipicos.to_csv(
        CSV_DIR /
        "10_atipicos_iqr_decision_limpieza.csv",
        index=False
    )

    log("CONTROL DE VALORES ATIPICOS")

    log(
        f"Variables/tipos evaluados: "
        f"{len(atipicos)}"
    )

    log(
        f"Observaciones IQR contabilizadas: "
        f"{atipicos['n_atipicos'].sum()}"
    )

    log(
        "Accion: conservar."
    )

    log(
        "IQR se utiliza como indicador exploratorio, "
        "no como prueba automatica de error."
    )

    log("")

    # ========================================================
    # NORMALIZACION ESTRUCTURAL
    # ========================================================

    # Orden estable de registros.
    # No altera valores ni elimina observaciones.

    df_procesado = (
        df
        .reset_index(drop=True)
        .copy()
    )

    # Normalizamos explicitamente el tipo de quality.

    df_procesado["quality"] = (
        df_procesado["quality"]
        .astype("int64")
    )

    # ========================================================
    # EXPORTACION
    # ========================================================

    df_procesado.to_csv(
        FICHERO_PROCESADO,
        index=False
    )

    # Muestra procesada

    df_procesado.head(20).to_csv(
        CSV_DIR /
        "11_muestra_dataset_procesado.csv",
        index=False
    )

    # ========================================================
    # VALIDACION FINAL
    # ========================================================

    comprobaciones = {
        "filas_originales":
            int(filas_originales),

        "filas_procesadas":
            int(len(df_procesado)),

        "filas_conservadas":
            bool(
                len(df_procesado)
                ==
                filas_originales
            ),

        "nulos_procesado":
            int(
                df_procesado
                .isna()
                .sum()
                .sum()
            ),

        "duplicados_conservados":
            int(
                df_procesado
                .duplicated()
                .sum()
            ),

        "tipos_vino":
            sorted(
                df_procesado[
                    "tipo_vino"
                ]
                .unique()
                .tolist()
            ),

        "quality_min":
            int(
                df_procesado[
                    "quality"
                ].min()
            ),

        "quality_max":
            int(
                df_procesado[
                    "quality"
                ].max()
            )
    }

    pd.DataFrame(
        [
            {
                "comprobacion":
                    "filas_conservadas",
                "resultado":
                    comprobaciones[
                        "filas_conservadas"
                    ]
            },
            {
                "comprobacion":
                    "nulos_dataset",
                "resultado":
                    comprobaciones[
                        "nulos_procesado"
                    ]
            },
            {
                "comprobacion":
                    "duplicados_conservados",
                "resultado":
                    comprobaciones[
                        "duplicados_conservados"
                    ]
            },
            {
                "comprobacion":
                    "quality_min",
                "resultado":
                    comprobaciones[
                        "quality_min"
                    ]
            },
            {
                "comprobacion":
                    "quality_max",
                "resultado":
                    comprobaciones[
                        "quality_max"
                    ]
            }
        ]
    ).to_csv(
        CSV_DIR /
        "12_validaciones_dataset_procesado.csv",
        index=False
    )

    # ========================================================
    # TRAZABILIDAD
    # ========================================================

    trazabilidad = pd.DataFrame([
        {
            "control": "nulos",
            "detectados": total_nulos,
            "accion": "ninguna",
            "justificacion":
                "El dataset no contiene valores nulos."
        },
        {
            "control": "duplicados",
            "detectados": duplicados,
            "accion": "conservar",
            "justificacion":
                "No existe identificador que demuestre que "
                "filas fisicoquimicamente iguales sean el "
                "mismo ejemplar. Eliminarlas afectaria "
                "al 18.12% del dataset."
        },
        {
            "control": "atipicos_iqr",
            "detectados":
                int(
                    atipicos[
                        "n_atipicos"
                    ].sum()
                ),
            "accion": "conservar",
            "justificacion":
                "Los atipicos estadisticos pueden representar "
                "vinos validos y no implican error de captura."
        },
        {
            "control": "tipo_vino",
            "detectados": 2,
            "accion": "conservar",
            "justificacion":
                "Variable de procedencia necesaria para "
                "distinguir vino tinto y blanco."
        }
    ])

    trazabilidad.to_csv(
        CSV_DIR /
        "13_trazabilidad_limpieza.csv",
        index=False
    )

    # ========================================================
    # JSON
    # ========================================================

    resumen_json = {
        "dataset":
            "Wine Quality",

        "fecha_ejecucion":
            datetime.now().isoformat(
                timespec="seconds"
            ),

        "entrada": {
            "red":
                str(
                    FICHERO_RED.relative_to(
                        RAIZ
                    )
                ),
            "white":
                str(
                    FICHERO_WHITE.relative_to(
                        RAIZ
                    )
                )
        },

        "salida":
            str(
                FICHERO_PROCESADO
                .relative_to(RAIZ)
            ),

        "filas": {
            "entrada":
                int(filas_originales),
            "salida":
                int(len(df_procesado))
        },

        "decisiones": {
            "nulos":
                "No se requiere imputacion.",

            "duplicados":
                "Conservados y documentados.",

            "atipicos":
                "Conservados y documentados mediante IQR.",

            "raw":
                "Los datasets originales permanecen intactos."
        },

        "validaciones":
            comprobaciones
    }

    with (
        JSON_DIR /
        "02_resumen_limpieza.json"
    ).open(
        "w",
        encoding="utf-8"
    ) as f:

        json.dump(
            resumen_json,
            f,
            indent=2,
            ensure_ascii=False
        )

    # ========================================================
    # FINAL
    # ========================================================

    log("DATASET PROCESADO GENERADO")

    log(
        str(
            FICHERO_PROCESADO
            .relative_to(RAIZ)
        )
    )

    log("")

    log(
        f"Filas entrada: "
        f"{filas_originales}"
    )

    log(
        f"Filas salida:  "
        f"{len(df_procesado)}"
    )

    log(
        f"Nulos salida:  "
        f"{df_procesado.isna().sum().sum()}"
    )

    log(
        f"Duplicados conservados: "
        f"{df_procesado.duplicated().sum()}"
    )

    log("")

    log(
        "RAW NO MODIFICADO."
    )

    log(
        f"Fin: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    log("=" * 72)
