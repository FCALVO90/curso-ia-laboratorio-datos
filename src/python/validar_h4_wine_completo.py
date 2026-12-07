#!/usr/bin/env python3
"""
H4 - Validación integral Wine

Contrasta las particiones congeladas entre:
- CSV / Python
- evidencias R
- PostgreSQL
- MongoDB

No modifica datos.
"""

from __future__ import annotations

import json
from pathlib import Path

import pandas as pd
from pymongo import MongoClient
from sqlalchemy import create_engine


# ============================================================
# CONFIGURACION
# ============================================================

ROOT = Path(__file__).resolve().parents[2]

DATOS = ROOT / "datos" / "processed" / "wine"

SALIDAS_PY = ROOT / "salidas" / "wine" / "python"
SALIDAS_R = ROOT / "salidas" / "wine" / "r"

CSV_OUT = SALIDAS_PY / "csv"
JSON_OUT = SALIDAS_PY / "json"
LOG_OUT = SALIDAS_PY / "logs"

for d in [CSV_OUT, JSON_OUT, LOG_OUT]:
    d.mkdir(parents=True, exist_ok=True)

ESPERADO = {
    "train": 4543,
    "validation": 985,
    "test": 969,
}

ESPERADO_Q9 = {
    "train": 3,
    "validation": 1,
    "test": 1,
}


def titulo(texto: str) -> None:
    print("\n" + "=" * 72)
    print(texto)
    print("=" * 72)


def resultado(nombre, valor, esperado):
    ok = valor == esperado
    return {
        "validacion": nombre,
        "resultado": valor,
        "esperado": esperado,
        "ok": ok,
    }


# ============================================================
# 1. CSV CONGELADOS
# ============================================================

titulo("H4 - AUDITORIA CRUZADA FINAL")

particiones = {
    "train": pd.read_csv(DATOS / "wine_train.csv"),
    "validation": pd.read_csv(DATOS / "wine_validation.csv"),
    "test": pd.read_csv(DATOS / "wine_test.csv"),
}

validaciones = []

for nombre, df in particiones.items():
    validaciones.append(
        resultado(
            f"csv_{nombre}_filas",
            len(df),
            ESPERADO[nombre],
        )
    )

    validaciones.append(
        resultado(
            f"csv_{nombre}_quality9",
            int((df["quality"] == 9).sum()),
            ESPERADO_Q9[nombre],
        )
    )

todos_csv = pd.concat(
    [
        df.assign(particion=nombre)
        for nombre, df in particiones.items()
    ],
    ignore_index=True,
)

validaciones.append(
    resultado(
        "csv_filas_totales",
        len(todos_csv),
        6497,
    )
)

validaciones.append(
    resultado(
        "csv_wine_id_unicos",
        todos_csv["wine_id"].nunique(),
        6497,
    )
)

validaciones.append(
    resultado(
        "csv_grupos_unicos",
        todos_csv["grupo_duplicado"].nunique(),
        5320,
    )
)

fuga_csv = (
    todos_csv.groupby("grupo_duplicado")["particion"]
    .nunique()
    .gt(1)
    .sum()
)

validaciones.append(
    resultado(
        "csv_grupos_con_fuga",
        int(fuga_csv),
        0,
    )
)


# ============================================================
# 2. R
# ============================================================

titulo("1. CONTRASTE R")

ruta_r = (
    SALIDAS_R
    / "csv"
    / "08_resumen_particiones_h4_r.csv"
)

r = pd.read_csv(ruta_r)

for nombre in ESPERADO:
    fila = r.loc[
        r["particion"] == nombre
    ]

    if len(fila) != 1:
        raise RuntimeError(
            f"No encuentro partición R: {nombre}"
        )

    filas_r = int(fila.iloc[0]["filas"])

    validaciones.append(
        resultado(
            f"r_{nombre}_filas",
            filas_r,
            ESPERADO[nombre],
        )
    )

    print(
        f"{nombre:<12}: {filas_r}"
    )


# ============================================================
# 3. POSTGRESQL
# ============================================================

titulo("2. CONTRASTE POSTGRESQL")

engine = create_engine(
    "postgresql+psycopg2:///curso_ia"
)

sql_resumen = """
SELECT
    particion,
    COUNT(*) AS filas
FROM wine.particiones_h4
GROUP BY particion;
"""

sql_fuga = """
SELECT COUNT(*) AS grupos_con_fuga
FROM (
    SELECT grupo_duplicado
    FROM wine.particiones_h4
    GROUP BY grupo_duplicado
    HAVING COUNT(DISTINCT particion) > 1
) x;
"""

sql_quality9 = """
SELECT
    p.particion,
    COUNT(*) AS filas
FROM wine.particiones_h4 p
JOIN wine.mediciones m
    ON m.wine_id = p.wine_id
WHERE m.quality = 9
GROUP BY p.particion;
"""

try:
    pg = pd.read_sql_query(
        sql_resumen,
        engine,
    )

    fuga_pg = int(
        pd.read_sql_query(
            sql_fuga,
            engine,
        ).iloc[0, 0]
    )

    pg_q9 = pd.read_sql_query(
        sql_quality9,
        engine,
    )

finally:
    engine.dispose()


for nombre in ESPERADO:

    filas = int(
        pg.loc[
            pg["particion"] == nombre,
            "filas",
        ].iloc[0]
    )

    validaciones.append(
        resultado(
            f"postgresql_{nombre}_filas",
            filas,
            ESPERADO[nombre],
        )
    )

    q9 = int(
        pg_q9.loc[
            pg_q9["particion"] == nombre,
            "filas",
        ].iloc[0]
    )

    validaciones.append(
        resultado(
            f"postgresql_{nombre}_quality9",
            q9,
            ESPERADO_Q9[nombre],
        )
    )

    print(
        f"{nombre:<12}: "
        f"{filas} | quality=9: {q9}"
    )


validaciones.append(
    resultado(
        "postgresql_grupos_con_fuga",
        fuga_pg,
        0,
    )
)


# ============================================================
# 4. MONGODB
# ============================================================

titulo("3. CONTRASTE MONGODB")

cliente = MongoClient(
    "mongodb://localhost:27017/",
    serverSelectionTimeoutMS=5000,
)

cliente.admin.command("ping")

coleccion = cliente["wine"]["h4_particiones"]

total_mongo = coleccion.count_documents({})

validaciones.append(
    resultado(
        "mongodb_total",
        total_mongo,
        6497,
    )
)


for nombre in ESPERADO:

    filas = coleccion.count_documents(
        {"particion": nombre}
    )

    q9 = coleccion.count_documents(
        {
            "particion": nombre,
            "quality": 9,
        }
    )

    validaciones.append(
        resultado(
            f"mongodb_{nombre}_filas",
            filas,
            ESPERADO[nombre],
        )
    )

    validaciones.append(
        resultado(
            f"mongodb_{nombre}_quality9",
            q9,
            ESPERADO_Q9[nombre],
        )
    )

    print(
        f"{nombre:<12}: "
        f"{filas} | quality=9: {q9}"
    )


pipeline_fuga = [
    {
        "$group": {
            "_id": "$grupo_duplicado",
            "particiones": {
                "$addToSet": "$particion"
            },
        }
    },
    {
        "$project": {
            "n": {
                "$size": "$particiones"
            }
        }
    },
    {
        "$match": {
            "n": {"$gt": 1}
        }
    },
    {
        "$count": "total"
    },
]

res_fuga = list(
    coleccion.aggregate(
        pipeline_fuga
    )
)

fuga_mongo = (
    int(res_fuga[0]["total"])
    if res_fuga
    else 0
)

validaciones.append(
    resultado(
        "mongodb_grupos_con_fuga",
        fuga_mongo,
        0,
    )
)

cliente.close()


# ============================================================
# 5. CONTRASTE GLOBAL
# ============================================================

titulo("4. RESULTADO GLOBAL")

df_validaciones = pd.DataFrame(
    validaciones
)

print(
    df_validaciones.to_string(
        index=False
    )
)

errores = df_validaciones.loc[
    ~df_validaciones["ok"]
]

df_validaciones.to_csv(
    CSV_OUT
    / "24_validacion_cruzada_h4.csv",
    index=False,
)

manifiesto = {
    "hito": "H4",
    "dataset": "Wine Quality",
    "filas_totales": 6497,
    "grupos_unicos": 5320,
    "particiones": ESPERADO,
    "quality_9": ESPERADO_Q9,
    "fuentes_validadas": [
        "CSV_Python",
        "R",
        "PostgreSQL",
        "MongoDB",
    ],
    "validaciones": validaciones,
    "estado":
        "OK"
        if errores.empty
        else "ERROR",
}

with open(
    JSON_OUT
    / "05_validacion_cruzada_h4.json",
    "w",
    encoding="utf-8",
) as f:

    json.dump(
        manifiesto,
        f,
        ensure_ascii=False,
        indent=2,
    )


if not errores.empty:

    print(
        "\nERROR: existen validaciones "
        "inconsistentes."
    )

    print(
        errores.to_string(
            index=False
        )
    )

    raise SystemExit(1)


print()
print("H4 VALIDADO COMPLETAMENTE")
print()
print("CSV/Python      OK")
print("R/RStudio       OK")
print("PostgreSQL      OK")
print("MongoDB         OK")
print()
print("Filas:          6497")
print("Grupos:         5320")
print("Fugas:          0")
print(
    "Split:          "
    "4543 / 985 / 969"
)
print(
    "Quality 9:      "
    "3 / 1 / 1"
)
