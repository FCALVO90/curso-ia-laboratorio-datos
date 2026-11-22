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
SALIDA_DIR = RAIZ / "salidas" / "wine" / "python"

CSV_DIR = SALIDA_DIR / "csv"
JSON_DIR = SALIDA_DIR / "json"
LOG_DIR = SALIDA_DIR / "logs"

for directorio in (CSV_DIR, JSON_DIR, LOG_DIR):
    directorio.mkdir(parents=True, exist_ok=True)

FICHERO_RED = RAW_DIR / "winequality-red.csv"
FICHERO_WHITE = RAW_DIR / "winequality-white.csv"

LOG_FILE = LOG_DIR / "01_inspeccionar_wine.log"


# ============================================================
# LOG
# ============================================================

def log(mensaje=""):
    texto = str(mensaje)
    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(texto + "\n")


# ============================================================
# FUNCIONES
# ============================================================

def validar_archivos():
    archivos = [FICHERO_RED, FICHERO_WHITE]

    inexistentes = [str(x) for x in archivos if not x.exists()]

    if inexistentes:
        log("ERROR: faltan ficheros RAW:")
        for fichero in inexistentes:
            log(f"  {fichero}")
        sys.exit(1)


def cargar_dataset(ruta, tipo_vino):
    df = pd.read_csv(ruta, sep=";")

    df.insert(0, "tipo_vino", tipo_vino)

    return df


def perfil_columnas(df):
    filas = []

    for columna in df.columns:
        serie = df[columna]

        filas.append({
            "columna": columna,
            "tipo": str(serie.dtype),
            "registros": len(serie),
            "no_nulos": int(serie.notna().sum()),
            "nulos": int(serie.isna().sum()),
            "porcentaje_nulos": round(
                serie.isna().mean() * 100, 4
            ),
            "valores_unicos": int(serie.nunique(dropna=True))
        })

    return pd.DataFrame(filas)


def resumen_numerico(df):
    numericas = df.select_dtypes(include="number")

    resultado = numericas.describe().T.reset_index()
    resultado = resultado.rename(columns={"index": "variable"})

    resultado["mediana"] = numericas.median().values
    resultado["nulos"] = numericas.isna().sum().values

    columnas = [
        "variable",
        "count",
        "nulos",
        "mean",
        "mediana",
        "std",
        "min",
        "25%",
        "50%",
        "75%",
        "max"
    ]

    return resultado[columnas]


def detectar_atipicos_iqr(df):
    numericas = [
        c for c in df.select_dtypes(include="number").columns
        if c != "quality"
    ]

    filas = []

    for tipo_vino, grupo in df.groupby("tipo_vino"):

        for columna in numericas:
            serie = grupo[columna].dropna()

            q1 = serie.quantile(0.25)
            q3 = serie.quantile(0.75)
            iqr = q3 - q1

            limite_inferior = q1 - 1.5 * iqr
            limite_superior = q3 + 1.5 * iqr

            mascara = (
                (serie < limite_inferior) |
                (serie > limite_superior)
            )

            filas.append({
                "tipo_vino": tipo_vino,
                "variable": columna,
                "q1": q1,
                "q3": q3,
                "iqr": iqr,
                "limite_inferior": limite_inferior,
                "limite_superior": limite_superior,
                "n_atipicos_iqr": int(mascara.sum()),
                "porcentaje_atipicos": round(
                    mascara.mean() * 100, 4
                )
            })

    return pd.DataFrame(filas)


# ============================================================
# EJECUCION
# ============================================================

if __name__ == "__main__":

    LOG_FILE.write_text("", encoding="utf-8")

    log("=" * 70)
    log("INSPECCION DATASET WINE QUALITY")
    log("=" * 70)
    log(f"Inicio: {datetime.now().isoformat(timespec='seconds')}")
    log(f"Repositorio: {RAIZ}")
    log("")

    validar_archivos()

    red = cargar_dataset(FICHERO_RED, "red")
    white = cargar_dataset(FICHERO_WHITE, "white")

    wine = pd.concat(
        [red, white],
        ignore_index=True
    )

    # --------------------------------------------------------
    # Comprobacion estructural
    # --------------------------------------------------------

    columnas_red = list(red.columns)
    columnas_white = list(white.columns)

    mismo_esquema = columnas_red == columnas_white

    log(f"Wine red:   {red.shape[0]} filas x {red.shape[1]} columnas")
    log(f"Wine white: {white.shape[0]} filas x {white.shape[1]} columnas")
    log(f"Combinado:  {wine.shape[0]} filas x {wine.shape[1]} columnas")
    log(f"Mismo esquema red/white: {mismo_esquema}")
    log("")

    # --------------------------------------------------------
    # Nulos
    # --------------------------------------------------------

    nulos_red = int(red.isna().sum().sum())
    nulos_white = int(white.isna().sum().sum())
    nulos_total = int(wine.isna().sum().sum())

    log("NULOS")
    log(f"Red:       {nulos_red}")
    log(f"White:     {nulos_white}")
    log(f"Combinado: {nulos_total}")
    log("")

    # --------------------------------------------------------
    # Duplicados
    # --------------------------------------------------------

    columnas_originales = [
        c for c in wine.columns
        if c != "tipo_vino"
    ]

    duplicados_red = int(
        red.duplicated(subset=columnas_originales).sum()
    )

    duplicados_white = int(
        white.duplicated(subset=columnas_originales).sum()
    )

    duplicados_combinado_con_tipo = int(
        wine.duplicated().sum()
    )

    duplicados_combinado_sin_tipo = int(
        wine.duplicated(
            subset=columnas_originales
        ).sum()
    )

    log("DUPLICADOS")
    log(f"Red: {duplicados_red}")
    log(f"White: {duplicados_white}")
    log(
        "Combinado considerando tipo_vino: "
        f"{duplicados_combinado_con_tipo}"
    )
    log(
        "Combinado ignorando tipo_vino: "
        f"{duplicados_combinado_sin_tipo}"
    )
    log("")

    # --------------------------------------------------------
    # Calidad
    # --------------------------------------------------------

    log("DISTRIBUCION DE QUALITY")
    tabla_quality = (
        wine.groupby(["tipo_vino", "quality"])
        .size()
        .reset_index(name="registros")
    )

    log(tabla_quality.to_string(index=False))
    log("")

    # --------------------------------------------------------
    # Generacion CSV
    # --------------------------------------------------------

    wine.head(20).to_csv(
        CSV_DIR / "01_muestra_raw.csv",
        index=False
    )

    perfil = perfil_columnas(wine)
    perfil.to_csv(
        CSV_DIR / "02_perfil_columnas_raw.csv",
        index=False
    )

    duplicados = wine[
        wine.duplicated(
            subset=["tipo_vino"] + columnas_originales,
            keep=False
        )
    ].sort_values(
        ["tipo_vino"] + columnas_originales
    )

    duplicados.to_csv(
        CSV_DIR / "03_duplicados_completos_raw.csv",
        index=False
    )

    resumen_dimensiones = pd.DataFrame([
        {
            "dataset": "wine_red",
            "filas": red.shape[0],
            "columnas_originales": red.shape[1] - 1,
            "nulos": nulos_red,
            "duplicados": duplicados_red
        },
        {
            "dataset": "wine_white",
            "filas": white.shape[0],
            "columnas_originales": white.shape[1] - 1,
            "nulos": nulos_white,
            "duplicados": duplicados_white
        },
        {
            "dataset": "wine_combinado",
            "filas": wine.shape[0],
            "columnas_originales": len(columnas_originales),
            "nulos": nulos_total,
            "duplicados": duplicados_combinado_con_tipo
        }
    ])

    resumen_dimensiones.to_csv(
        CSV_DIR / "04_resumen_dimensiones_raw.csv",
        index=False
    )

    tabla_quality.to_csv(
        CSV_DIR / "05_distribucion_quality_raw.csv",
        index=False
    )

    resumen = resumen_numerico(wine)

    resumen.to_csv(
        CSV_DIR / "06_estadisticos_descriptivos_raw.csv",
        index=False
    )

    resumen_por_tipo = (
        wine
        .groupby("tipo_vino")
        [columnas_originales]
        .agg(["count", "mean", "median", "std", "min", "max"])
    )

    resumen_por_tipo.to_csv(
        CSV_DIR / "07_estadisticos_por_tipo_vino_raw.csv"
    )

    atipicos = detectar_atipicos_iqr(wine)

    atipicos.to_csv(
        CSV_DIR / "08_resumen_atipicos_iqr_raw.csv",
        index=False
    )

    # --------------------------------------------------------
    # JSON resumen
    # --------------------------------------------------------

    resumen_json = {
        "dataset": "Wine Quality",
        "fecha_ejecucion": datetime.now().isoformat(
            timespec="seconds"
        ),
        "archivos": {
            "red": str(FICHERO_RED.relative_to(RAIZ)),
            "white": str(FICHERO_WHITE.relative_to(RAIZ))
        },
        "dimensiones": {
            "red": {
                "filas": int(red.shape[0]),
                "columnas_originales": int(red.shape[1] - 1)
            },
            "white": {
                "filas": int(white.shape[0]),
                "columnas_originales": int(white.shape[1] - 1)
            },
            "combinado": {
                "filas": int(wine.shape[0]),
                "columnas_originales": len(columnas_originales),
                "columnas_con_tipo_vino": int(wine.shape[1])
            }
        },
        "calidad": {
            "nulos_red": nulos_red,
            "nulos_white": nulos_white,
            "nulos_total": nulos_total,
            "duplicados_red": duplicados_red,
            "duplicados_white": duplicados_white,
            "duplicados_combinado_con_tipo": (
                duplicados_combinado_con_tipo
            ),
            "duplicados_combinado_sin_tipo": (
                duplicados_combinado_sin_tipo
            )
        },
        "mismo_esquema_red_white": mismo_esquema,
        "decision_duplicados": (
            "Detectados y documentados. "
            "No eliminados durante la inspeccion."
        )
    }

    with (
        JSON_DIR / "01_resumen_inspeccion_raw.json"
    ).open("w", encoding="utf-8") as f:
        json.dump(
            resumen_json,
            f,
            indent=2,
            ensure_ascii=False
        )

    log("ARCHIVOS GENERADOS")
    log(f"CSV:  {CSV_DIR}")
    log(f"JSON: {JSON_DIR}")
    log(f"LOG:  {LOG_FILE}")
    log("")
    log("IMPORTANTE:")
    log(
        "Los ficheros originales no han sido modificados."
    )
    log(
        "Los duplicados solo han sido identificados y documentados."
    )

    log("")
    log(f"Fin: {datetime.now().isoformat(timespec='seconds')}")
    log("=" * 70)
