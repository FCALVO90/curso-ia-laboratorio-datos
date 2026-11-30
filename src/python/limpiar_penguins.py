from pathlib import Path
from datetime import datetime
import json
import sys

import numpy as np
import pandas as pd


# ============================================================
# CONFIGURACION
# ============================================================

RAIZ = Path(__file__).resolve().parents[2]

RAW_DIR = RAIZ / "datos" / "raw" / "penguins"
PROCESSED_DIR = RAIZ / "datos" / "processed" / "penguins"

FICHERO_RAW = RAW_DIR / "penguins.csv"

FICHERO_PROCESADO = (
    PROCESSED_DIR / "penguins_procesado.csv"
)

SALIDA = RAIZ / "salidas" / "penguins" / "python"
CSV_DIR = SALIDA / "csv"
JSON_DIR = SALIDA / "json"
LOG_DIR = SALIDA / "logs"

for directorio in (
    PROCESSED_DIR,
    CSV_DIR,
    JSON_DIR,
    LOG_DIR
):
    directorio.mkdir(
        parents=True,
        exist_ok=True
    )

LOG_FILE = LOG_DIR / "02_limpiar_penguins.log"

COLUMNAS_BIOMETRICAS = [
    "bill_length_mm",
    "bill_depth_mm",
    "flipper_length_mm",
    "body_mass_g"
]


# ============================================================
# LOG
# ============================================================

def log(*mensajes):
    texto = " ".join(str(mensaje) for mensaje in mensajes)
    print(texto)

    with LOG_FILE.open(
        "a",
        encoding="utf-8"
    ) as f:
        f.write(texto + "\n")


# ============================================================
# CARGA Y NORMALIZACION
# ============================================================

def cargar_datos():
    if not FICHERO_RAW.exists():
        raise FileNotFoundError(
            f"No existe {FICHERO_RAW}"
        )

    return pd.read_csv(FICHERO_RAW)


def normalizar_texto(serie):
    resultado = (
        serie
        .astype("string")
        .str.strip()
    )

    resultado = resultado.replace(
        {
            "": pd.NA,
            ".": pd.NA,
            "nan": pd.NA,
            "NaN": pd.NA
        }
    )

    return resultado


def normalizar_dataset(df):
    salida = df.copy()

    for columna in (
        "species",
        "island",
        "sex"
    ):
        salida[columna] = normalizar_texto(
            salida[columna]
        )

    salida["species"] = (
        salida["species"]
        .str.capitalize()
    )

    salida["island"] = (
        salida["island"]
        .str.capitalize()
    )

    salida["sex"] = (
        salida["sex"]
        .str.lower()
    )

    for columna in COLUMNAS_BIOMETRICAS:
        salida[columna] = pd.to_numeric(
            salida[columna],
            errors="coerce"
        )

    salida["year"] = pd.to_numeric(
        salida["year"],
        errors="coerce"
    ).astype("Int64")

    return salida


# ============================================================
# VALIDACIONES
# ============================================================

def validar_categorias(df):
    reglas = {
        "species": {
            "Adelie",
            "Chinstrap",
            "Gentoo"
        },
        "island": {
            "Biscoe",
            "Dream",
            "Torgersen"
        },
        "sex": {
            "male",
            "female"
        },
        "year": {
            2007,
            2008,
            2009
        }
    }

    incidencias = []

    for columna, permitidos in reglas.items():
        valores = df[columna].dropna()

        for indice, valor in valores.items():
            if valor not in permitidos:
                incidencias.append({
                    "indice": int(indice),
                    "columna": columna,
                    "valor": valor,
                    "motivo":
                        "categoria_no_reconocida"
                })

    return pd.DataFrame(incidencias)


def validar_rangos(df):
    reglas = {
        "bill_length_mm": (20, 80),
        "bill_depth_mm": (5, 40),
        "flipper_length_mm": (100, 300),
        "body_mass_g": (1000, 10000),
        "year": (2000, 2100)
    }

    incidencias = []

    for columna, limites in reglas.items():
        minimo, maximo = limites

        mascara = (
            df[columna].notna()
            &
            (
                (df[columna] < minimo)
                |
                (df[columna] > maximo)
            )
        )

        for indice in df.index[mascara]:
            incidencias.append({
                "indice": int(indice),
                "columna": columna,
                "valor": df.loc[indice, columna],
                "minimo_esperado": minimo,
                "maximo_esperado": maximo
            })

    return pd.DataFrame(incidencias)

def detectar_atipicos_iqr(df):
    resumen = []
    detalles = []

    # Se calcula por especie porque las especies
    # presentan distribuciones biométricas diferentes.

    for especie, grupo in df.groupby(
        "species",
        dropna=False
    ):
        for variable in COLUMNAS_BIOMETRICAS:
            serie = grupo[variable].dropna()

            if serie.empty:
                continue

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
                grupo[variable].notna()
                &
                (
                    (
                        grupo[variable]
                        < limite_inferior
                    )
                    |
                    (
                        grupo[variable]
                        > limite_superior
                    )
                )
            )

            indices = grupo.index[mascara]

            resumen.append({
                "species": especie,
                "variable": variable,
                "q1": q1,
                "q3": q3,
                "iqr": iqr,
                "limite_inferior":
                    limite_inferior,
                "limite_superior":
                    limite_superior,
                "n_atipicos":
                    int(len(indices)),
                "porcentaje_atipicos":
                    round(
                        len(indices)
                        / len(grupo)
                        * 100,
                        4
                    ),
                "accion": "conservar"
            })

            for indice in indices:
                detalles.append({
                    "indice": int(indice),
                    "species":
                        df.loc[
                            indice,
                            "species"
                        ],
                    "island":
                        df.loc[
                            indice,
                            "island"
                        ],
                    "sex":
                        df.loc[
                            indice,
                            "sex"
                        ],
                    "variable": variable,
                    "valor":
                        df.loc[
                            indice,
                            variable
                        ],
                    "limite_inferior":
                        limite_inferior,
                    "limite_superior":
                        limite_superior,
                    "accion": "conservar"
                })

    return (
        pd.DataFrame(resumen),
        pd.DataFrame(detalles)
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
    log("LIMPIEZA Y PREPARACION DATASET PENGUINS")
    log("=" * 72)

    log(
        "Inicio:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log(f"Repositorio: {RAIZ}")
    log("")

    try:
        df_original = cargar_datos()
        df = normalizar_dataset(
            df_original
        )
    except Exception as exc:
        log(f"ERROR: {exc}")
        sys.exit(1)

    filas_originales = len(df_original)

    # ========================================================
    # SITUACION INICIAL
    # ========================================================

    nulos_iniciales = int(
        df_original.isna().sum().sum()
    )

    duplicados_iniciales = int(
        df_original.duplicated().sum()
    )

    log("SITUACION INICIAL")
    log(f"Filas: {filas_originales}")
    log(f"Columnas: {df_original.shape[1]}")
    log(f"Nulos: {nulos_iniciales}")
    log(
        f"Duplicados completos: "
        f"{duplicados_iniciales}"
    )
    log("")

    # ========================================================
    # INDICADORES DE COMPLETITUD
    # ========================================================

    df["n_biometricas_disponibles"] = (
        df[COLUMNAS_BIOMETRICAS]
        .notna()
        .sum(axis=1)
        .astype("int64")
    )

    df["biometria_completa"] = (
        df["n_biometricas_disponibles"]
        ==
        len(COLUMNAS_BIOMETRICAS)
    )

    df["sex_informado"] = (
        df["sex"].notna()
    )

    df["registro_completo"] = (
        df[
            [
                "species",
                "island",
                *COLUMNAS_BIOMETRICAS,
                "sex",
                "year"
            ]
        ]
        .notna()
        .all(axis=1)
    )

    # ========================================================
    # NULOS
    # ========================================================

    resumen_nulos = pd.DataFrame({
        "columna": df.columns,
        "nulos": [
            int(df[c].isna().sum())
            for c in df.columns
        ],
        "porcentaje_nulos": [
            round(
                df[c].isna().mean()
                * 100,
                4
            )
            for c in df.columns
        ],
        "accion": [
            (
                "conservar"
                if df[c].isna().any()
                else "ninguna"
            )
            for c in df.columns
        ]
    })

    resumen_nulos.to_csv(
        CSV_DIR /
        "13_resumen_nulos_limpieza.csv",
        index=False
    )

    filas_incompletas = df[
        ~df["registro_completo"]
    ].copy()

    filas_incompletas.insert(
        0,
        "indice_original",
        filas_incompletas.index
    )

    filas_incompletas.to_csv(
        CSV_DIR /
        "14_registros_incompletos.csv",
        index=False
    )

    sin_biometria = df[
        df["n_biometricas_disponibles"]
        == 0
    ].copy()

    sin_biometria.insert(
        0,
        "indice_original",
        sin_biometria.index
    )

    sin_biometria.to_csv(
        CSV_DIR /
        "15_registros_sin_biometria.csv",
        index=False
    )

    # ========================================================
    # CATEGORIAS Y RANGOS
    # ========================================================

    incidencias_categorias = (
        validar_categorias(df)
    )

    if incidencias_categorias.empty:
        incidencias_categorias = (
            pd.DataFrame(
                columns=[
                    "indice",
                    "columna",
                    "valor",
                    "motivo"
                ]
            )
        )

    incidencias_categorias.to_csv(
        CSV_DIR /
        "16_incidencias_categorias.csv",
        index=False
    )

    incidencias_rangos = validar_rangos(
        df
    )

    if incidencias_rangos.empty:
        incidencias_rangos = (
            pd.DataFrame(
                columns=[
                    "indice",
                    "columna",
                    "valor",
                    "minimo_esperado",
                    "maximo_esperado"
                ]
            )
        )

    incidencias_rangos.to_csv(
        CSV_DIR /
        "17_incidencias_rangos.csv",
        index=False
    )

    # ========================================================
    # OUTLIERS
    # ========================================================

    resumen_atipicos, detalles_atipicos = (
        detectar_atipicos_iqr(df)
    )

    if resumen_atipicos.empty:
        resumen_atipicos = pd.DataFrame(
            columns=[
                "species",
                "variable",
                "q1",
                "q3",
                "iqr",
                "limite_inferior",
                "limite_superior",
                "n_atipicos",
                "porcentaje_atipicos",
                "accion"
            ]
        )

    if detalles_atipicos.empty:
        detalles_atipicos = pd.DataFrame(
            columns=[
                "indice",
                "species",
                "island",
                "sex",
                "variable",
                "valor",
                "limite_inferior",
                "limite_superior",
                "accion"
            ]
        )

    resumen_atipicos.to_csv(
        CSV_DIR /
        "18_resumen_atipicos_iqr.csv",
        index=False
    )

    detalles_atipicos.to_csv(
        CSV_DIR /
        "19_atipicos_iqr_detectados.csv",
        index=False
    )

    # ========================================================
    # EXPORTACION PROCESADO
    # ========================================================

    df = df.reset_index(drop=True)

    df.to_csv(
        FICHERO_PROCESADO,
        index=False
    )

    df.head(20).to_csv(
        CSV_DIR /
        "20_muestra_dataset_procesado.csv",
        index=False
    )

    # ========================================================
    # VALIDACION FINAL
    # ========================================================

    validaciones = pd.DataFrame([
        {
            "comprobacion":
                "filas_originales",
            "resultado":
                filas_originales
        },
        {
            "comprobacion":
                "filas_procesadas",
            "resultado":
                len(df)
        },
        {
            "comprobacion":
                "filas_conservadas",
            "resultado":
                len(df)
                ==
                filas_originales
        },
        {
            "comprobacion":
                "nulos_dataset",
            "resultado":
                int(
                    df.isna()
                    .sum()
                    .sum()
                )
        },
        {
            "comprobacion":
                "duplicados_completos",
            "resultado":
                int(
                    df.duplicated()
                    .sum()
                )
        },
        {
            "comprobacion":
                "registros_completos",
            "resultado":
                int(
                    df[
                        "registro_completo"
                    ].sum()
                )
        },
        {
            "comprobacion":
                "registros_incompletos",
            "resultado":
                int(
                    (
                        ~df[
                            "registro_completo"
                        ]
                    ).sum()
                )
        },
        {
            "comprobacion":
                "registros_sin_biometria",
            "resultado":
                int(
                    (
                        df[
                            "n_biometricas_disponibles"
                        ]
                        == 0
                    ).sum()
                )
        },
        {
            "comprobacion":
                "sex_no_informado",
            "resultado":
                int(
                    df["sex"].isna().sum()
                )
        },
        {
            "comprobacion":
                "incidencias_categorias",
            "resultado":
                len(
                    incidencias_categorias
                )
        },
        {
            "comprobacion":
                "incidencias_rangos",
            "resultado":
                len(
                    incidencias_rangos
                )
        }
    ])

    validaciones.to_csv(
        CSV_DIR /
        "21_validaciones_dataset_procesado.csv",
        index=False
    )

    # ========================================================
    # TRAZABILIDAD
    # ========================================================

    trazabilidad = pd.DataFrame([
        {
            "control": "filas",
            "detectados":
                filas_originales,
            "accion": "conservar",
            "justificacion":
                "Se conservan las 344 observaciones."
        },
        {
            "control": "nulos",
            "detectados":
                nulos_iniciales,
            "accion": "conservar",
            "justificacion":
                "Los valores no pueden recuperarse "
                "desde penguins_raw.csv. Una imputacion "
                "se realizara, si procede, dentro del "
                "pipeline de modelado."
        },
        {
            "control":
                "filas_sin_biometria",
            "detectados":
                len(sin_biometria),
            "accion": "conservar",
            "justificacion":
                "Se documentan y conservan para mantener "
                "la fidelidad del dataset original."
        },
        {
            "control": "duplicados",
            "detectados":
                duplicados_iniciales,
            "accion": "ninguna",
            "justificacion":
                "No existen duplicados completos."
        },
        {
            "control": "atipicos_iqr",
            "detectados":
                int(
                    len(
                        detalles_atipicos
                    )
                ),
            "accion": "conservar",
            "justificacion":
                "Los atipicos se calculan por especie. "
                "Una observacion extrema no implica un "
                "error de medida."
        },
        {
            "control":
                "normalizacion_texto",
            "detectados": 3,
            "accion": "normalizar",
            "justificacion":
                "Species e island se normalizan con "
                "capitalizacion estable; sex se "
                "normaliza a minusculas."
        },
        {
            "control":
                "indicadores_completitud",
            "detectados": 4,
            "accion": "crear",
            "justificacion":
                "Se crean indicadores sin modificar "
                "los valores originales."
        }
    ])

    trazabilidad.to_csv(
        CSV_DIR /
        "22_trazabilidad_limpieza.csv",
        index=False
    )

    # ========================================================
    # JSON
    # ========================================================

    resumen_json = {
        "dataset": "Palmer Penguins",

        "fecha_ejecucion":
            datetime.now().isoformat(
                timespec="seconds"
            ),

        "entrada":
            str(
                FICHERO_RAW.relative_to(
                    RAIZ
                )
            ),

        "salida":
            str(
                FICHERO_PROCESADO
                .relative_to(RAIZ)
            ),

        "filas": {
            "entrada":
                int(filas_originales),
            "salida":
                int(len(df))
        },

        "calidad": {
            "nulos_originales":
                nulos_iniciales,

            "nulos_procesado":
                int(
                    df.isna()
                    .sum()
                    .sum()
                ),

            "duplicados_originales":
                duplicados_iniciales,

            "duplicados_procesado":
                int(
                    df.duplicated()
                    .sum()
                ),

            "registros_completos":
                int(
                    df[
                        "registro_completo"
                    ].sum()
                ),

            "registros_incompletos":
                int(
                    (
                        ~df[
                            "registro_completo"
                        ]
                    ).sum()
                ),

            "registros_sin_biometria":
                int(
                    len(
                        sin_biometria
                    )
                ),

            "sex_no_informado":
                int(
                    df[
                        "sex"
                    ].isna().sum()
                )
        },

        "incidencias": {
            "categorias":
                int(
                    len(
                        incidencias_categorias
                    )
                ),

            "rangos":
                int(
                    len(
                        incidencias_rangos
                    )
                ),

            "atipicos_iqr":
                int(
                    len(
                        detalles_atipicos
                    )
                )
        },

        "decisiones": {
            "nulos":
                "Conservados sin imputar.",

            "filas_incompletas":
                "Conservadas y documentadas.",

            "atipicos":
                "Conservados y documentados.",

            "raw":
                "El fichero original permanece intacto.",

            "modelado":
                "La imputacion se realizará dentro del "
                "pipeline y despues de dividir train/test."
        }
    }

    with (
        JSON_DIR /
        "02_resumen_limpieza_penguins.json"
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
    # LOG FINAL
    # ========================================================

    log("RESULTADO")
    log(
        f"Dataset procesado: "
        f"{FICHERO_PROCESADO.relative_to(RAIZ)}"
    )
    log(f"Filas entrada: {filas_originales}")
    log(f"Filas salida:  {len(df)}")

    log(
        f"Nulos conservados: "
        f"{int(df.isna().sum().sum())}"
    )

    log(
        f"Registros completos: "
        f"{int(df['registro_completo'].sum())}"
    )

    log(
        f"Registros incompletos: "
        f"{int((~df['registro_completo']).sum())}"
    )

    log(
        f"Registros sin biometria: "
        f"{len(sin_biometria)}"
    )

    log(
        f"Sex no informado: "
        f"{int(df['sex'].isna().sum())}"
    )

    log(
        f"Atipicos IQR documentados: "
        f"{len(detalles_atipicos)}"
    )

    log(
        f"Incidencias de categorias: "
        f"{len(incidencias_categorias)}"
    )

    log(
        f"Incidencias de rangos: "
        f"{len(incidencias_rangos)}"
    )

    log("")
    log("RAW NO MODIFICADO.")
    log("No se ha realizado ninguna imputacion.")

    log(
        "Fin:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log("=" * 72)
