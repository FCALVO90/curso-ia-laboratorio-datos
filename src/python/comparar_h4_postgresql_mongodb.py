#!/usr/bin/env python3
"""
H4 - Comparacion PostgreSQL vs MongoDB
Wine Quality

Compara los CSV generados por:
- taller_h4_wine_postgresql.sql
- taller_h4_wine_mongodb.js

Objetivos:
- Validar equivalencia consulta por consulta.
- Comparar enteros exactamente.
- Comparar flotantes con tolerancia.
- Gestionar diferencias intencionadas en Q13 y Q15.
- Generar CSV, JSON y log de contraste.

No modifica PostgreSQL ni MongoDB.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime
from pathlib import Path

import numpy as np
import pandas as pd


# ============================================================
# 1. CONFIGURACION
# ============================================================

ROOT = Path(__file__).resolve().parents[2]

DIR_PG = (
    ROOT
    / "salidas"
    / "wine"
    / "queries"
    / "postgresql"
    / "csv"
)

DIR_MONGO = (
    ROOT
    / "salidas"
    / "wine"
    / "queries"
    / "mongodb"
    / "csv"
)

DIR_COMPARACION = (
    ROOT
    / "salidas"
    / "wine"
    / "queries"
    / "comparacion"
)

DIR_CSV = DIR_COMPARACION / "csv"
DIR_JSON = DIR_COMPARACION / "json"
DIR_LOGS = DIR_COMPARACION / "logs"

for directorio in [
    DIR_CSV,
    DIR_JSON,
    DIR_LOGS,
]:
    directorio.mkdir(
        parents=True,
        exist_ok=True,
    )


TOLERANCIA_ABSOLUTA = 1e-6
TOLERANCIA_RELATIVA = 1e-6


# ============================================================
# 2. CONSULTAS Q01-Q15
# ============================================================

CONSULTAS = {
    "Q01": "01_inventario_h4.csv",
    "Q02": "02_resumen_particiones_h4.csv",
    "Q03": "03_distribucion_quality_h4.csv",
    "Q04": "04_tipo_vino_quality_h4.csv",
    "Q05": "05_perfil_variables_h4.csv",
    "Q06": "06_resumen_tipo_vino_h4.csv",
    "Q07": "07_correlaciones_quality_h4.csv",
    "Q08": "08_medias_por_quality_h4.csv",
    "Q09": "09_calidad_extrema_h4.csv",
    "Q10": "10_duplicados_particion_h4.csv",
    "Q11": "11_control_fuga_h4.csv",
    "Q12": "12_parametros_pipeline_h4.csv",
    "Q13": "13_validaciones_h4.csv",
    "Q14": "14_dashboard_quality_h4.csv",
    "Q15": "15_resumen_final_h4.csv",
}


# Columnas que identifican inequívocamente cada fila.
CLAVES = {
    "Q01": [],
    "Q02": ["particion"],
    "Q03": ["particion", "quality"],
    "Q04": [
        "particion",
        "tipo_vino",
        "quality",
    ],
    "Q05": [
        "particion",
        "variable",
    ],
    "Q06": [
        "particion",
        "tipo_vino",
    ],
    "Q07": [
        "particion",
        "variable",
    ],
    "Q08": [
        "particion",
        "tipo_vino",
        "quality",
    ],
    "Q09": [
        "particion",
        "quality",
    ],
    "Q10": ["particion"],
    "Q11": [],
    "Q12": ["variable"],
    "Q13": ["validacion"],
    "Q14": [
        "particion",
        "tipo_vino",
        "quality",
    ],
    "Q15": [],
}


# ============================================================
# 3. LOG
# ============================================================

RUTA_LOG = (
    DIR_LOGS
    / "01_comparacion_postgresql_mongodb_h4.log"
)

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
    """Imprime y registra un encabezado."""

    linea = "=" * 72

    print(
        f"\n{linea}\n"
        f"{texto}\n"
        f"{linea}"
    )

    logger.info(texto)


# ============================================================
# 4. NORMALIZACION
# ============================================================

def normalizar_booleano(valor):
    """Normaliza booleanos PostgreSQL/MongoDB."""

    if pd.isna(valor):
        return valor

    texto = str(valor).strip().lower()

    if texto in {
        "t",
        "true",
        "1",
        "yes",
    }:
        return True

    if texto in {
        "f",
        "false",
        "0",
        "no",
    }:
        return False

    return valor


def preparar_dataframe(
    df: pd.DataFrame,
) -> pd.DataFrame:
    """Normaliza un dataframe antes de compararlo."""

    copia = df.copy()

    if "ok" in copia.columns:
        copia["ok"] = (
            copia["ok"]
            .map(normalizar_booleano)
        )

    return copia


def es_numerica_compatible(
    serie_a: pd.Series,
    serie_b: pd.Series,
) -> bool:
    """Comprueba si dos series pueden interpretarse como números."""

    a = pd.to_numeric(
        serie_a,
        errors="coerce",
    )

    b = pd.to_numeric(
        serie_b,
        errors="coerce",
    )

    validos_a = (
        serie_a.isna()
        | a.notna()
    )

    validos_b = (
        serie_b.isna()
        | b.notna()
    )

    return bool(
        validos_a.all()
        and validos_b.all()
    )


# ============================================================
# 5. COMPARACION GENERICA
# ============================================================

def comparar_dataframes(
    codigo: str,
    pg: pd.DataFrame,
    mongo: pd.DataFrame,
) -> tuple[list[dict], bool]:

    detalles = []

    pg = preparar_dataframe(pg)
    mongo = preparar_dataframe(mongo)

    columnas_pg = list(pg.columns)
    columnas_mongo = list(mongo.columns)

    comunes = [
        columna
        for columna in columnas_pg
        if columna in columnas_mongo
    ]

    solo_pg = sorted(
        set(columnas_pg)
        - set(columnas_mongo)
    )

    solo_mongo = sorted(
        set(columnas_mongo)
        - set(columnas_pg)
    )

    if solo_pg or solo_mongo:

        detalles.append(
            {
                "consulta": codigo,
                "tipo": "columnas",
                "clave": "",
                "columna": "",
                "postgresql":
                    ",".join(solo_pg),
                "mongodb":
                    ",".join(solo_mongo),
                "diferencia": "",
                "ok": False,
                "observacion":
                    "Columnas distintas",
            }
        )

    claves = CLAVES[codigo]

    if claves:

        for clave in claves:

            if (
                clave not in pg.columns
                or clave not in mongo.columns
            ):

                detalles.append(
                    {
                        "consulta": codigo,
                        "tipo": "clave",
                        "clave": clave,
                        "columna": "",
                        "postgresql": "",
                        "mongodb": "",
                        "diferencia": "",
                        "ok": False,
                        "observacion":
                            "Clave ausente",
                    }
                )

                return detalles, False

        pg = pg.sort_values(
            claves
        ).reset_index(drop=True)

        mongo = mongo.sort_values(
            claves
        ).reset_index(drop=True)

    else:

        pg = pg.reset_index(
            drop=True
        )

        mongo = mongo.reset_index(
            drop=True
        )

    todo_ok = True

    if len(pg) != len(mongo):

        detalles.append(
            {
                "consulta": codigo,
                "tipo": "filas",
                "clave": "",
                "columna": "",
                "postgresql": len(pg),
                "mongodb": len(mongo),
                "diferencia":
                    len(pg) - len(mongo),
                "ok": False,
                "observacion":
                    "Numero de filas distinto",
            }
        )

        todo_ok = False

    if solo_pg or solo_mongo:
        todo_ok = False

    numero_filas = min(
        len(pg),
        len(mongo),
    )

    columnas_comparables = [
        columna
        for columna in comunes
        if columna not in claves
    ]

    for indice in range(
        numero_filas
    ):

        if claves:

            clave_pg = " | ".join(
                str(
                    pg.iloc[indice][clave]
                )
                for clave in claves
            )

            clave_mongo = " | ".join(
                str(
                    mongo.iloc[indice][clave]
                )
                for clave in claves
            )

            if clave_pg != clave_mongo:

                detalles.append(
                    {
                        "consulta": codigo,
                        "tipo": "clave",
                        "clave": clave_pg,
                        "columna":
                            ",".join(claves),
                        "postgresql":
                            clave_pg,
                        "mongodb":
                            clave_mongo,
                        "diferencia": "",
                        "ok": False,
                        "observacion":
                            "Claves no coinciden",
                    }
                )

                todo_ok = False

                continue

            clave_texto = clave_pg

        else:

            clave_texto = str(
                indice
            )

        for columna in columnas_comparables:

            valor_pg = (
                pg.iloc[indice][
                    columna
                ]
            )

            valor_mongo = (
                mongo.iloc[indice][
                    columna
                ]
            )

            if (
                pd.isna(valor_pg)
                and pd.isna(valor_mongo)
            ):

                ok = True
                diferencia = 0.0

            elif es_numerica_compatible(
                pd.Series(
                    [valor_pg]
                ),
                pd.Series(
                    [valor_mongo]
                ),
            ):

                numero_pg = float(
                    valor_pg
                )

                numero_mongo = float(
                    valor_mongo
                )

                ok = bool(
                    np.isclose(
                        numero_pg,
                        numero_mongo,
                        rtol=
                            TOLERANCIA_RELATIVA,
                        atol=
                            TOLERANCIA_ABSOLUTA,
                        equal_nan=True,
                    )
                )

                diferencia = (
                    numero_pg
                    - numero_mongo
                )

            else:

                ok = (
                    str(valor_pg)
                    ==
                    str(valor_mongo)
                )

                diferencia = ""

            if not ok:

                todo_ok = False

                detalles.append(
                    {
                        "consulta": codigo,
                        "tipo": "valor",
                        "clave":
                            clave_texto,
                        "columna":
                            columna,
                        "postgresql":
                            valor_pg,
                        "mongodb":
                            valor_mongo,
                        "diferencia":
                            diferencia,
                        "ok": False,
                        "observacion":
                            "Valores diferentes",
                    }
                )

    return detalles, todo_ok


# ============================================================
# 6. Q13 - VALIDACIONES
# ============================================================

def comparar_q13(
    pg: pd.DataFrame,
    mongo: pd.DataFrame,
) -> tuple[list[dict], bool]:

    """
    PostgreSQL tiene siete validaciones H4.

    MongoDB tiene las mismas siete y además:
    - filas_train
    - filas_validation
    - filas_test

    Solo las validaciones comunes deben ser idénticas.
    """

    detalles = []

    pg = preparar_dataframe(pg)
    mongo = preparar_dataframe(mongo)

    comunes = sorted(
        set(
            pg["validacion"]
        )
        &
        set(
            mongo["validacion"]
        )
    )

    esperadas_comunes = {
        "filas_totales",
        "wine_id_unicos",
        "grupos_unicos",
        "grupos_con_fuga",
        "quality9_train",
        "quality9_validation",
        "quality9_test",
    }

    todo_ok = True

    if set(comunes) != esperadas_comunes:

        todo_ok = False

        detalles.append(
            {
                "consulta": "Q13",
                "tipo": "validaciones",
                "clave": "",
                "columna": "",
                "postgresql":
                    len(pg),
                "mongodb":
                    len(mongo),
                "diferencia": "",
                "ok": False,
                "observacion":
                    "El conjunto de validaciones comunes "
                    "no coincide con el esperado",
            }
        )

    pg_comun = (
        pg.loc[
            pg[
                "validacion"
            ].isin(comunes)
        ]
        .sort_values(
            "validacion"
        )
        .reset_index(
            drop=True
        )
    )

    mongo_comun = (
        mongo.loc[
            mongo[
                "validacion"
            ].isin(comunes)
        ]
        .sort_values(
            "validacion"
        )
        .reset_index(
            drop=True
        )
    )

    for indice in range(
        len(pg_comun)
    ):

        validacion = str(
            pg_comun.iloc[
                indice
            ]["validacion"]
        )

        for columna in [
            "resultado",
            "esperado",
            "ok",
        ]:

            a = pg_comun.iloc[
                indice
            ][columna]

            b = mongo_comun.iloc[
                indice
            ][columna]

            if columna == "ok":

                ok = (
                    bool(a)
                    ==
                    bool(b)
                )

                diferencia = ""

            else:

                ok = bool(
                    np.isclose(
                        float(a),
                        float(b),
                        rtol=
                            TOLERANCIA_RELATIVA,
                        atol=
                            TOLERANCIA_ABSOLUTA,
                    )
                )

                diferencia = (
                    float(a)
                    - float(b)
                )

            if not ok:

                todo_ok = False

                detalles.append(
                    {
                        "consulta":
                            "Q13",
                        "tipo":
                            "valor",
                        "clave":
                            validacion,
                        "columna":
                            columna,
                        "postgresql":
                            a,
                        "mongodb":
                            b,
                        "diferencia":
                            diferencia,
                        "ok":
                            False,
                        "observacion":
                            "Validacion comun diferente",
                    }
                )

    adicionales_mongo = sorted(
        set(
            mongo["validacion"]
        )
        -
        set(
            pg["validacion"]
        )
    )

    detalles.append(
        {
            "consulta":
                "Q13",
            "tipo":
                "informativo",
            "clave":
                "",
            "columna":
                "",
            "postgresql":
                len(pg),
            "mongodb":
                len(mongo),
            "diferencia":
                len(mongo)
                - len(pg),
            "ok":
                True,
            "observacion":
                "MongoDB añade: "
                + ", ".join(
                    adicionales_mongo
                ),
        }
    )

    return detalles, todo_ok


# ============================================================
# 7. Q15 - RESUMEN FINAL
# ============================================================

def comparar_q15(
    pg: pd.DataFrame,
    mongo: pd.DataFrame,
) -> tuple[list[dict], bool]:

    """
    validaciones_ok difiere intencionadamente:

    PostgreSQL = 7
    MongoDB    = 10

    El resto del resumen debe ser equivalente.
    """

    columnas_comunes = [
        "filas_totales",
        "wine_id_unicos",
        "grupos_unicos",
        "validaciones_error",
        "perfiles_variables",
        "parametros_pipeline",
        "filas_dashboard",
    ]

    detalles = []

    todo_ok = True

    if len(pg) != 1 or len(mongo) != 1:

        return (
            [
                {
                    "consulta":
                        "Q15",
                    "tipo":
                        "filas",
                    "clave":
                        "resumen",
                    "columna":
                        "",
                    "postgresql":
                        len(pg),
                    "mongodb":
                        len(mongo),
                    "diferencia":
                        len(pg)
                        - len(mongo),
                    "ok":
                        False,
                    "observacion":
                        "Q15 debe contener una fila",
                }
            ],
            False,
        )

    for columna in columnas_comunes:

        a = float(
            pg.iloc[0][
                columna
            ]
        )

        b = float(
            mongo.iloc[0][
                columna
            ]
        )

        ok = bool(
            np.isclose(
                a,
                b,
                rtol=
                    TOLERANCIA_RELATIVA,
                atol=
                    TOLERANCIA_ABSOLUTA,
            )
        )

        if not ok:

            todo_ok = False

            detalles.append(
                {
                    "consulta":
                        "Q15",
                    "tipo":
                        "valor",
                    "clave":
                        "resumen",
                    "columna":
                        columna,
                    "postgresql":
                        a,
                    "mongodb":
                        b,
                    "diferencia":
                        a - b,
                    "ok":
                        False,
                    "observacion":
                        "Resumen final diferente",
                }
            )

    pg_ok = int(
        pg.iloc[0][
            "validaciones_ok"
        ]
    )

    mongo_ok = int(
        mongo.iloc[0][
            "validaciones_ok"
        ]
    )

    diferencia_validaciones = (
        mongo_ok
        - pg_ok
    )

    validaciones_ok_correctas = (
        pg_ok == 7
        and mongo_ok == 10
        and diferencia_validaciones == 3
    )

    if not validaciones_ok_correctas:
        todo_ok = False

    detalles.append(
        {
            "consulta":
                "Q15",
            "tipo":
                "informativo",
            "clave":
                "resumen",
            "columna":
                "validaciones_ok",
            "postgresql":
                pg_ok,
            "mongodb":
                mongo_ok,
            "diferencia":
                diferencia_validaciones,
            "ok":
                validaciones_ok_correctas,
            "observacion":
                (
                    "MongoDB incorpora tres "
                    "validaciones adicionales "
                    "de tamaño de particion"
                ),
        }
    )

    return detalles, todo_ok


# ============================================================
# 8. EJECUCION
# ============================================================

titulo(
    "H4 - COMPARACION POSTGRESQL VS MONGODB"
)

resumen = []
diferencias = []


for codigo, archivo in CONSULTAS.items():

    ruta_pg = (
        DIR_PG
        / archivo
    )

    ruta_mongo = (
        DIR_MONGO
        / archivo
    )

    print()
    print(
        f"{codigo}  {archivo}"
    )

    if not ruta_pg.exists():

        print(
            "  ERROR: falta CSV PostgreSQL"
        )

        resumen.append(
            {
                "consulta":
                    codigo,
                "archivo":
                    archivo,
                "filas_postgresql":
                    None,
                "filas_mongodb":
                    None,
                "estado":
                    "ERROR",
                "observacion":
                    "Falta CSV PostgreSQL",
            }
        )

        continue

    if not ruta_mongo.exists():

        print(
            "  ERROR: falta CSV MongoDB"
        )

        resumen.append(
            {
                "consulta":
                    codigo,
                "archivo":
                    archivo,
                "filas_postgresql":
                    None,
                "filas_mongodb":
                    None,
                "estado":
                    "ERROR",
                "observacion":
                    "Falta CSV MongoDB",
            }
        )

        continue

    pg = pd.read_csv(
        ruta_pg
    )

    mongo = pd.read_csv(
        ruta_mongo
    )

    if codigo == "Q13":

        detalles, ok = (
            comparar_q13(
                pg,
                mongo,
            )
        )

    elif codigo == "Q15":

        detalles, ok = (
            comparar_q15(
                pg,
                mongo,
            )
        )

    else:

        detalles, ok = (
            comparar_dataframes(
                codigo,
                pg,
                mongo,
            )
        )

    diferencias.extend(
        detalles
    )

    estado = (
        "OK"
        if ok
        else "ERROR"
    )

    print(
        f"  PostgreSQL: "
        f"{len(pg):3d} filas"
    )

    print(
        f"  MongoDB   : "
        f"{len(mongo):3d} filas"
    )

    print(
        f"  Resultado : "
        f"{estado}"
    )

    resumen.append(
        {
            "consulta":
                codigo,
            "archivo":
                archivo,
            "filas_postgresql":
                len(pg),
            "filas_mongodb":
                len(mongo),
            "estado":
                estado,
            "observacion":
                (
                    "Comparacion normalizada "
                    "por diferencias de diseño"
                    if codigo
                    in {
                        "Q13",
                        "Q15",
                    }
                    else ""
                ),
        }
    )


# ============================================================
# 9. RESULTADOS
# ============================================================

titulo(
    "RESULTADO GLOBAL"
)

resumen_df = pd.DataFrame(
    resumen
)

print(
    resumen_df.to_string(
        index=False
    )
)


resumen_df.to_csv(
    DIR_CSV
    / "01_resumen_comparacion_h4.csv",
    index=False,
)


if diferencias:

    diferencias_df = pd.DataFrame(
        diferencias
    )

else:

    diferencias_df = pd.DataFrame(
        columns=[
            "consulta",
            "tipo",
            "clave",
            "columna",
            "postgresql",
            "mongodb",
            "diferencia",
            "ok",
            "observacion",
        ]
    )


diferencias_df.to_csv(
    DIR_CSV
    / "02_detalle_diferencias_h4.csv",
    index=False,
)


errores = resumen_df.loc[
    resumen_df["estado"]
    != "OK"
]


manifiesto = {
    "hito":
        "H4",
    "dataset":
        "Wine Quality",
    "fecha":
        datetime.now().isoformat(
            timespec="seconds"
        ),
    "motores": [
        "PostgreSQL",
        "MongoDB",
    ],
    "consultas":
        len(CONSULTAS),
    "consultas_ok":
        int(
            (
                resumen_df[
                    "estado"
                ]
                == "OK"
            ).sum()
        ),
    "consultas_error":
        int(
            len(
                errores
            )
        ),
    "tolerancia_absoluta":
        TOLERANCIA_ABSOLUTA,
    "tolerancia_relativa":
        TOLERANCIA_RELATIVA,
    "nota_q13":
        (
            "MongoDB incluye tres "
            "validaciones adicionales "
            "de tamaño de particion."
        ),
    "estado":
        (
            "OK"
            if errores.empty
            else "ERROR"
        ),
}


with open(
    DIR_JSON
    / "01_comparacion_postgresql_mongodb_h4.json",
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

titulo(
    "RESULTADO FINAL H4 BBDD"
)

if errores.empty:

    print(
        "H4 POSTGRESQL <-> MONGODB VALIDADO"
    )

    print()

    print(
        "Consultas comparadas: 15"
    )

    print(
        "Consultas OK:        15"
    )

    print(
        "Consultas ERROR:      0"
    )

    print()

    print(
        "Conteos exactos: OK"
    )

    print(
        "Agregaciones:     OK"
    )

    print(
        "Estadisticos:     OK"
    )

    print(
        "Correlaciones:    OK"
    )

    print(
        "Pipeline:         OK"
    )

    print(
        "Dashboard:        OK"
    )

    logger.info(
        "H4 PostgreSQL vs MongoDB validado: "
        "15/15 consultas OK"
    )

else:

    print(
        "ERROR: existen diferencias "
        "entre PostgreSQL y MongoDB."
    )

    print()

    print(
        errores.to_string(
            index=False
        )
    )

    logger.error(
        "H4 PostgreSQL vs MongoDB: "
        "%d consultas con diferencias",
        len(errores),
    )

    raise SystemExit(1)
