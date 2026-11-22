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

FICHERO_SIMPLIFICADO = RAW_DIR / "penguins.csv"
FICHERO_RAW = RAW_DIR / "penguins_raw.csv"

SALIDA_DIR = RAIZ / "salidas" / "penguins" / "python"
CSV_DIR = SALIDA_DIR / "csv"
JSON_DIR = SALIDA_DIR / "json"
LOG_DIR = SALIDA_DIR / "logs"

for directorio in (
    CSV_DIR,
    JSON_DIR,
    LOG_DIR
):
    directorio.mkdir(
        parents=True,
        exist_ok=True
    )

LOG_FILE = LOG_DIR / "01_inspeccionar_penguins.log"


# ============================================================
# LOG
# ============================================================

def log(mensaje=""):
    texto = str(mensaje)
    print(texto)

    with LOG_FILE.open(
        "a",
        encoding="utf-8"
    ) as f:
        f.write(texto + "\n")


# ============================================================
# FUNCIONES AUXILIARES
# ============================================================

def validar_archivos():
    faltantes = [
        ruta
        for ruta in (
            FICHERO_SIMPLIFICADO,
            FICHERO_RAW
        )
        if not ruta.exists()
    ]

    if faltantes:
        log("ERROR: faltan ficheros:")

        for ruta in faltantes:
            log(f"  {ruta}")

        sys.exit(1)


def perfil_columnas(df, dataset):
    filas = []

    for columna in df.columns:
        serie = df[columna]

        filas.append({
            "dataset": dataset,
            "columna": columna,
            "tipo": str(serie.dtype),
            "registros": int(len(serie)),
            "no_nulos": int(
                serie.notna().sum()
            ),
            "nulos": int(
                serie.isna().sum()
            ),
            "porcentaje_nulos": round(
                serie.isna().mean() * 100,
                4
            ),
            "valores_unicos": int(
                serie.nunique(
                    dropna=True
                )
            )
        })

    return pd.DataFrame(filas)


def normalizar_sexo(valor):
    if pd.isna(valor):
        return pd.NA

    texto = str(valor).strip().lower()

    equivalencias = {
        "male": "male",
        "female": "female",
        ".": pd.NA,
        "": pd.NA,
        "nan": pd.NA
    }

    return equivalencias.get(
        texto,
        texto
    )


def normalizar_especie_raw(valor):
    if pd.isna(valor):
        return pd.NA

    texto = str(valor).strip().lower()

    if texto.startswith("adelie"):
        return "Adelie"

    if texto.startswith("chinstrap"):
        return "Chinstrap"

    if texto.startswith("gentoo"):
        return "Gentoo"

    return str(valor).strip()


def comparar_series(
    simplificada,
    raw,
    tolerancia=1e-10
):
    ambos_nulos = (
        simplificada.isna()
        &
        raw.isna()
    )

    uno_nulo = (
        simplificada.isna()
        ^
        raw.isna()
    )

    if (
        pd.api.types.is_numeric_dtype(
            simplificada
        )
        and
        pd.api.types.is_numeric_dtype(
            raw
        )
    ):
        iguales = np.isclose(
            simplificada,
            raw,
            rtol=tolerancia,
            atol=tolerancia,
            equal_nan=True
        )

        iguales = pd.Series(
            iguales,
            index=simplificada.index
        )
    else:
        iguales = (
            simplificada.astype("string")
            ==
            raw.astype("string")
        ).fillna(False)

        iguales = iguales | ambos_nulos

    diferencias = (
        ~iguales
        |
        uno_nulo
    )

    return iguales, diferencias


# ============================================================
# EJECUCION
# ============================================================

if __name__ == "__main__":

    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log("INSPECCION DATASET PENGUINS")
    log("=" * 72)

    log(
        f"Inicio: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    log(f"Repositorio: {RAIZ}")
    log("")

    validar_archivos()

    penguins = pd.read_csv(
        FICHERO_SIMPLIFICADO
    )

    penguins_raw = pd.read_csv(
        FICHERO_RAW
    )

    log("DIMENSIONES")
    log(
        f"penguins.csv:     "
        f"{penguins.shape[0]} x "
        f"{penguins.shape[1]}"
    )

    log(
        f"penguins_raw.csv: "
        f"{penguins_raw.shape[0]} x "
        f"{penguins_raw.shape[1]}"
    )

    log("")

    # ========================================================
    # MUESTRAS
    # ========================================================

    penguins.head(20).to_csv(
        CSV_DIR /
        "01_muestra_penguins_raw.csv",
        index=False
    )

    penguins_raw.head(20).to_csv(
        CSV_DIR /
        "02_muestra_penguins_raw_ampliado.csv",
        index=False
    )

    # ========================================================
    # PERFILES
    # ========================================================

    perfil_simple = perfil_columnas(
        penguins,
        "penguins"
    )

    perfil_raw = perfil_columnas(
        penguins_raw,
        "penguins_raw"
    )

    perfil = pd.concat(
        [
            perfil_simple,
            perfil_raw
        ],
        ignore_index=True
    )

    perfil.to_csv(
        CSV_DIR /
        "03_perfil_columnas_penguins.csv",
        index=False
    )

    # ========================================================
    # NULOS
    # ========================================================

    nulos_simple = pd.DataFrame({
        "dataset": "penguins",
        "columna": penguins.columns,
        "nulos": [
            int(penguins[c].isna().sum())
            for c in penguins.columns
        ],
        "porcentaje_nulos": [
            round(
                penguins[c].isna().mean()
                * 100,
                4
            )
            for c in penguins.columns
        ]
    })

    nulos_raw = pd.DataFrame({
        "dataset": "penguins_raw",
        "columna": penguins_raw.columns,
        "nulos": [
            int(
                penguins_raw[c]
                .isna()
                .sum()
            )
            for c in penguins_raw.columns
        ],
        "porcentaje_nulos": [
            round(
                penguins_raw[c]
                .isna()
                .mean()
                * 100,
                4
            )
            for c in penguins_raw.columns
        ]
    })

    nulos = pd.concat(
        [
            nulos_simple,
            nulos_raw
        ],
        ignore_index=True
    )

    nulos.to_csv(
        CSV_DIR /
        "04_resumen_nulos_penguins.csv",
        index=False
    )

    # ========================================================
    # DUPLICADOS
    # ========================================================

    duplicados_simple = int(
        penguins.duplicated().sum()
    )

    duplicados_raw = int(
        penguins_raw.duplicated().sum()
    )

    resumen_dimensiones = pd.DataFrame([
        {
            "dataset": "penguins",
            "filas": int(
                penguins.shape[0]
            ),
            "columnas": int(
                penguins.shape[1]
            ),
            "nulos_totales": int(
                penguins
                .isna()
                .sum()
                .sum()
            ),
            "duplicados_completos":
                duplicados_simple
        },
        {
            "dataset": "penguins_raw",
            "filas": int(
                penguins_raw.shape[0]
            ),
            "columnas": int(
                penguins_raw.shape[1]
            ),
            "nulos_totales": int(
                penguins_raw
                .isna()
                .sum()
                .sum()
            ),
            "duplicados_completos":
                duplicados_raw
        }
    ])

    resumen_dimensiones.to_csv(
        CSV_DIR /
        "05_resumen_dimensiones_penguins.csv",
        index=False
    )

    # ========================================================
    # NORMALIZACION TEMPORAL PARA COMPARAR
    # No modifica los ficheros originales.
    # ========================================================

    raw_normalizado = pd.DataFrame({
        "species":
            penguins_raw["Species"]
            .map(normalizar_especie_raw),

        "island":
            penguins_raw["Island"]
            .astype("string")
            .str.strip(),

        "bill_length_mm":
            penguins_raw[
                "Culmen Length (mm)"
            ],

        "bill_depth_mm":
            penguins_raw[
                "Culmen Depth (mm)"
            ],

        "flipper_length_mm":
            penguins_raw[
                "Flipper Length (mm)"
            ],

        "body_mass_g":
            penguins_raw[
                "Body Mass (g)"
            ],

        "sex":
            penguins_raw["Sex"]
            .map(normalizar_sexo),

        "year":
            pd.to_datetime(
                penguins_raw["Date Egg"],
                errors="coerce"
            ).dt.year
    })

    simple_normalizado = (
        penguins.copy()
    )

    simple_normalizado["species"] = (
        simple_normalizado["species"]
        .astype("string")
        .str.strip()
    )

    simple_normalizado["island"] = (
        simple_normalizado["island"]
        .astype("string")
        .str.strip()
    )

    simple_normalizado["sex"] = (
        simple_normalizado["sex"]
        .map(normalizar_sexo)
    )

    # ========================================================
    # COMPARACION FILA A FILA
    # ========================================================

    mismas_filas = (
        len(simple_normalizado)
        ==
        len(raw_normalizado)
    )

    comparaciones = []
    detalles_diferencias = []

    if mismas_filas:

        for columna in (
            "species",
            "island",
            "bill_length_mm",
            "bill_depth_mm",
            "flipper_length_mm",
            "body_mass_g",
            "sex",
            "year"
        ):
            iguales, diferencias = (
                comparar_series(
                    simple_normalizado[
                        columna
                    ],
                    raw_normalizado[
                        columna
                    ]
                )
            )

            comparaciones.append({
                "columna": columna,
                "filas_comparadas":
                    int(len(iguales)),
                "coincidencias":
                    int(iguales.sum()),
                "diferencias":
                    int(diferencias.sum()),
                "porcentaje_coincidencia":
                    round(
                        iguales.mean()
                        * 100,
                        4
                    )
            })

            indices = diferencias[
                diferencias
            ].index

            for indice in indices:
                detalles_diferencias.append({
                    "indice": int(indice),
                    "columna": columna,
                    "valor_penguins":
                        simple_normalizado
                        .loc[
                            indice,
                            columna
                        ],
                    "valor_penguins_raw":
                        raw_normalizado
                        .loc[
                            indice,
                            columna
                        ]
                })

    comparacion_df = pd.DataFrame(
        comparaciones
    )

    comparacion_df.to_csv(
        CSV_DIR /
        "06_comparacion_penguins_vs_raw.csv",
        index=False
    )

    detalles_df = pd.DataFrame(
        detalles_diferencias
    )

    if detalles_df.empty:
        detalles_df = pd.DataFrame(
            columns=[
                "indice",
                "columna",
                "valor_penguins",
                "valor_penguins_raw"
            ]
        )

    detalles_df.to_csv(
        CSV_DIR /
        "07_diferencias_penguins_vs_raw.csv",
        index=False
    )

    # ========================================================
    # FILAS CON NULOS EN DATASET SIMPLIFICADO
    # ========================================================

    columnas_con_nulos = [
        columna
        for columna in penguins.columns
        if penguins[columna]
        .isna()
        .any()
    ]

    filas_nulas = penguins[
        penguins[
            columnas_con_nulos
        ]
        .isna()
        .any(axis=1)
    ].copy()

    filas_nulas.insert(
        0,
        "indice_original",
        filas_nulas.index
    )

    filas_nulas.to_csv(
        CSV_DIR /
        "08_filas_con_nulos_penguins.csv",
        index=False
    )

    # ========================================================
    # POSIBLE RECUPERACION DESDE RAW
    # ========================================================

    recuperacion = []

    for indice in penguins.index:

        for columna in columnas_con_nulos:

            if pd.isna(
                simple_normalizado
                .loc[indice, columna]
            ):
                valor_raw = (
                    raw_normalizado
                    .loc[indice, columna]
                )

                recuperacion.append({
                    "indice": int(indice),
                    "columna": columna,
                    "valor_penguins":
                        None,
                    "valor_penguins_raw":
                        (
                            None
                            if pd.isna(
                                valor_raw
                            )
                            else valor_raw
                        ),
                    "recuperable_desde_raw":
                        bool(
                            not pd.isna(
                                valor_raw
                            )
                        )
                })

    recuperacion_df = pd.DataFrame(
        recuperacion
    )

    if recuperacion_df.empty:
        recuperacion_df = pd.DataFrame(
            columns=[
                "indice",
                "columna",
                "valor_penguins",
                "valor_penguins_raw",
                "recuperable_desde_raw"
            ]
        )

    recuperacion_df.to_csv(
        CSV_DIR /
        "09_analisis_recuperacion_nulos.csv",
        index=False
    )

    # ========================================================
    # CATEGORIAS
    # ========================================================

    categorias = []

    for columna in (
        "species",
        "island",
        "sex",
        "year"
    ):
        conteos = (
            penguins[columna]
            .value_counts(
                dropna=False
            )
        )

        for valor, cantidad in (
            conteos.items()
        ):
            categorias.append({
                "dataset": "penguins",
                "columna": columna,
                "valor": (
                    "<NA>"
                    if pd.isna(valor)
                    else str(valor)
                ),
                "registros": int(
                    cantidad
                )
            })

    for columna in (
        "Species",
        "Region",
        "Island",
        "Stage",
        "Clutch Completion",
        "Sex"
    ):
        conteos = (
            penguins_raw[columna]
            .value_counts(
                dropna=False
            )
        )

        for valor, cantidad in (
            conteos.items()
        ):
            categorias.append({
                "dataset":
                    "penguins_raw",
                "columna": columna,
                "valor": (
                    "<NA>"
                    if pd.isna(valor)
                    else str(valor)
                ),
                "registros": int(
                    cantidad
                )
            })

    categorias_df = pd.DataFrame(
        categorias
    )

    categorias_df.to_csv(
        CSV_DIR /
        "10_categorias_penguins.csv",
        index=False
    )

    # ========================================================
    # CALIDAD DE FECHAS E IDENTIFICADORES
    # ========================================================

    fechas = pd.to_datetime(
        penguins_raw["Date Egg"],
        errors="coerce"
    )

    ids_duplicados = int(
        penguins_raw[
            "Individual ID"
        ].duplicated().sum()
    )

    muestra_control = pd.DataFrame({
        "indice": penguins.index,
        "species_simple":
            simple_normalizado[
                "species"
            ],
        "species_raw_normalizada":
            raw_normalizado[
                "species"
            ],
        "island_simple":
            simple_normalizado[
                "island"
            ],
        "island_raw":
            raw_normalizado[
                "island"
            ],
        "sex_simple":
            simple_normalizado[
                "sex"
            ],
        "sex_raw_normalizado":
            raw_normalizado[
                "sex"
            ],
        "year_simple":
            simple_normalizado[
                "year"
            ],
        "year_raw":
            raw_normalizado[
                "year"
            ],
        "individual_id":
            penguins_raw[
                "Individual ID"
            ],
        "date_egg":
            penguins_raw[
                "Date Egg"
            ]
    })

    muestra_control.to_csv(
        CSV_DIR /
        "11_control_correspondencia_filas.csv",
        index=False
    )

    # ========================================================
    # RESUMEN DE RECUPERACION
    # ========================================================

    if recuperacion_df.empty:
        nulos_analizados = 0
        recuperables = 0
        no_recuperables = 0
    else:
        nulos_analizados = int(
            len(recuperacion_df)
        )

        recuperables = int(
            recuperacion_df[
                "recuperable_desde_raw"
            ].sum()
        )

        no_recuperables = int(
            nulos_analizados
            -
            recuperables
        )

    resumen_recuperacion = pd.DataFrame([
        {
            "nulos_analizados":
                nulos_analizados,
            "recuperables_desde_raw":
                recuperables,
            "no_recuperables_desde_raw":
                no_recuperables,
            "decision":
                (
                    "No imputar ni eliminar "
                    "hasta revisar resultados"
                )
        }
    ])

    resumen_recuperacion.to_csv(
        CSV_DIR /
        "12_resumen_recuperacion_nulos.csv",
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

        "archivos": {
            "simplificado":
                str(
                    FICHERO_SIMPLIFICADO
                    .relative_to(RAIZ)
                ),

            "raw":
                str(
                    FICHERO_RAW
                    .relative_to(RAIZ)
                )
        },

        "dimensiones": {
            "penguins": {
                "filas":
                    int(
                        penguins.shape[0]
                    ),
                "columnas":
                    int(
                        penguins.shape[1]
                    )
            },

            "penguins_raw": {
                "filas":
                    int(
                        penguins_raw.shape[0]
                    ),
                "columnas":
                    int(
                        penguins_raw.shape[1]
                    )
            }
        },

        "calidad": {
            "nulos_penguins":
                int(
                    penguins
                    .isna()
                    .sum()
                    .sum()
                ),

            "nulos_penguins_raw":
                int(
                    penguins_raw
                    .isna()
                    .sum()
                    .sum()
                ),

            "duplicados_penguins":
                duplicados_simple,

            "duplicados_penguins_raw":
                duplicados_raw,

            "individual_id_duplicados":
                ids_duplicados,

            "fechas_no_validas":
                int(
                    fechas.isna().sum()
                )
        },

        "comparacion": {
            "mismo_numero_filas":
                mismas_filas,

            "diferencias_totales":
                int(
                    len(detalles_df)
                ),

            "nulos_analizados":
                nulos_analizados,

            "nulos_recuperables_desde_raw":
                recuperables,

            "nulos_no_recuperables_desde_raw":
                no_recuperables
        },

        "decision_actual": (
            "Inspeccion completada. "
            "Todavia no se ha imputado, "
            "eliminado ni modificado ningun dato."
        )
    }

    with (
        JSON_DIR /
        "01_resumen_inspeccion_penguins.json"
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
    # LOG
    # ========================================================

    log("NULOS EN PENGUINS")
    log(
        nulos_simple[
            nulos_simple[
                "nulos"
            ] > 0
        ].to_string(
            index=False
        )
    )

    log("")
    log("COMPARACION CON PENGUINS_RAW")

    if comparacion_df.empty:
        log(
            "No se pudo realizar la "
            "comparacion fila a fila."
        )
    else:
        log(
            comparacion_df.to_string(
                index=False
            )
        )

    log("")
    log("RECUPERACION DE NULOS")
    log(
        resumen_recuperacion.to_string(
            index=False
        )
    )

    log("")
    log("CONTROLES RAW")
    log(
        f"Individual ID duplicados: "
        f"{ids_duplicados}"
    )

    log(
        f"Fechas no validas: "
        f"{int(fechas.isna().sum())}"
    )

    log("")
    log("ARCHIVOS GENERADOS")
    log(
        f"CSV:  "
        f"{CSV_DIR.relative_to(RAIZ)}"
    )

    log(
        f"JSON: "
        f"{JSON_DIR.relative_to(RAIZ)}"
    )

    log(
        f"LOG:  "
        f"{LOG_FILE.relative_to(RAIZ)}"
    )

    log("")
    log(
        "No se ha modificado ningun "
        "fichero RAW."
    )

    log(
        "Todavia no se ha imputado ni "
        "eliminado ninguna observacion."
    )

    log("")
    log(
        f"Fin: "
        f"{datetime.now().isoformat(timespec='seconds')}"
    )

    log("=" * 72)
