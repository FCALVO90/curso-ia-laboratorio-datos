# -*- coding: utf-8 -*-
"""
H4 WINE - PIPELINE MAESTRO (Spyder)
SOLO POSTGRESQL

Un único script:
- Lectura desde PostgreSQL.
- EDA y estadísticas descriptivas.
- Análisis de correlaciones.
- Detección de nulos y duplicados.
- Particiones deterministas train/validation/test.
- Exportación de CSV.
- Generación de gráficos.
- Persistencia de resultados derivados en PostgreSQL.
- Creación de vistas BI para Grafana, Superset y Metabase.

NO UTILIZA MONGODB.
NO CONECTA CON MONGODB.
NO ESCRIBE EN MONGODB.

Dependencias:
pip install pandas numpy matplotlib sqlalchemy psycopg2-binary

Configuración mediante variables de entorno:
PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD

Ejecutar desde Spyder.
No modifica los registros de la tabla fuente wine.mediciones.
"""

from pathlib import Path
import os
import json
import hashlib
import getpass
from datetime import datetime, timezone

import numpy as np
import pandas as pd
import matplotlib.pyplot as plt

from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL


# ================================================================
# 01. CONFIGURACIÓN
# ================================================================

def find_project_root():

    here = Path(__file__).resolve()

    for parent in [here.parent, *here.parents]:

        if (parent / "datos").exists() or (parent / "src").exists():
            return parent

    return Path.cwd().resolve()


ROOT = find_project_root()

OUT = ROOT / "salidas" / "h4_wine" / "python"

CSV_DIR = OUT / "csv"
FIG_DIR = OUT / "graficos"

for folder in (CSV_DIR, FIG_DIR):
    folder.mkdir(parents=True, exist_ok=True)


# PostgreSQL

PGHOST = os.getenv("PGHOST", "localhost")
PGPORT = int(os.getenv("PGPORT", "5432"))
PGDATABASE = os.getenv("PGDATABASE", "curso_ia")
PGUSER = os.getenv("PGUSER", "curso_ia")

PGSCHEMA = "wine"
PGTABLE = "mediciones"

EXPECTED_ROWS = 6497


# Variables numéricas

NUMERIC = [
    "fixed_acidity",
    "volatile_acidity",
    "citric_acid",
    "residual_sugar",
    "chlorides",
    "free_sulfur_dioxide",
    "total_sulfur_dioxide",
    "density",
    "ph",
    "sulphates",
    "alcohol",
    "quality"
]

PREDICTORS = [
    c for c in NUMERIC if c != "quality"
]


# ================================================================
# 02. CONEXIÓN POSTGRESQL
# ================================================================

def make_pg_engine():

    password = os.getenv("PGPASSWORD")

    if not password:

        password = getpass.getpass(
            "Contraseña PostgreSQL "
            "(deja vacío si utilizas ~/.pgpass): "
        ) or None

    url = URL.create(
        "postgresql+psycopg2",
        username=PGUSER,
        password=password,
        host=PGHOST,
        port=PGPORT,
        database=PGDATABASE
    )

    return create_engine(
        url,
        pool_pre_ping=True
    )


# ================================================================
# 03. LECTURA DE POSTGRESQL
# ================================================================

def load_data():

    engine = make_pg_engine()

    try:

        with engine.connect() as conn:

            df = pd.read_sql(
                text(
                    'SELECT * FROM "wine"."mediciones" '
                    'ORDER BY wine_id'
                ),
                conn
            )

    finally:

        engine.dispose()


    # Normalización de nombres

    df.columns = [
        str(c).strip().lower().replace(" ", "_")
        for c in df.columns
    ]


    # Validación de columnas

    required = ["tipo_vino"] + NUMERIC + ["wine_id"]

    missing = [
        c for c in required
        if c not in df.columns
    ]

    if missing:

        raise ValueError(
            f"Faltan columnas necesarias: {missing}"
        )


    # Conversión de tipos

    df["wine_id"] = pd.to_numeric(
        df["wine_id"],
        errors="raise"
    ).astype("int64")

    df["tipo_vino"] = (
        df["tipo_vino"]
        .astype("string")
        .str.strip()
        .str.lower()
    )

    for col in NUMERIC:

        df[col] = pd.to_numeric(
            df[col],
            errors="coerce"
        )


    df = (
        df.sort_values("wine_id")
        .reset_index(drop=True)
    )


    # Validaciones

    if df["wine_id"].isna().any():

        raise ValueError(
            "wine_id contiene valores nulos."
        )

    if df["wine_id"].duplicated().any():

        raise ValueError(
            "wine_id contiene identificadores duplicados."
        )

    return df


# ================================================================
# 04. PARTICIONES DETERMINISTAS
# ================================================================

def canonical_group(row):

    # Compatible con la implementación R.
    # tipo_vino + predictores formateados a 10 decimales.

    values = [row["tipo_vino"]]

    for col in PREDICTORS:

        value = row[col]

        values.append(
            "NA"
            if pd.isna(value)
            else format(float(value), ".10f")
        )

    return "|".join(values)


def make_partitions(df):

    hashes = df.apply(
        lambda row: hashlib.md5(
            canonical_group(row).encode("utf-8")
        ).hexdigest(),
        axis=1
    )


    # Primeros 8 dígitos hexadecimales.
    # Mismo cálculo que en R.

    bucket = hashes.map(
        lambda h: int(h[:8], 16) % 100
    )


    partition = np.where(
        bucket < 60,
        "train",
        np.where(
            bucket < 80,
            "validation",
            "test"
        )
    )


    result = pd.DataFrame({

        "wine_id": df["wine_id"].astype("int64"),

        "particion": partition,

        "grupo_hash": hashes

    })


    # Verificación de grupos

    if (
        result.groupby("grupo_hash")["particion"]
        .nunique()
        .max() != 1
    ):

        raise RuntimeError(
            "Un grupo aparece en más de una partición."
        )

    return result


# ================================================================
# 05. EDA Y ESTADÍSTICAS
# ================================================================

def build_eda(df):

    summary_rows = []

    for tipo, group in df.groupby("tipo_vino"):

        row = {
            "tipo_vino": tipo,
            "registros": int(len(group))
        }

        for col in NUMERIC:

            s = group[col]

            row[f"{col}_count"] = int(s.count())

            row[f"{col}_mean"] = (
                float(s.mean())
                if s.notna().any()
                else None
            )

            row[f"{col}_std"] = (
                float(s.std())
                if s.notna().any()
                else None
            )

            row[f"{col}_min"] = (
                float(s.min())
                if s.notna().any()
                else None
            )

            row[f"{col}_median"] = (
                float(s.median())
                if s.notna().any()
                else None
            )

            row[f"{col}_max"] = (
                float(s.max())
                if s.notna().any()
                else None
            )

        summary_rows.append(row)


    resumen = pd.DataFrame(summary_rows)


    # Distribución de calidad

    calidad = (
        df.groupby(
            ["tipo_vino", "quality"],
            dropna=False
        )
        .size()
        .rename("registros")
        .reset_index()
    )


    # Correlaciones

    corr_rows = []

    for tipo, group in df.groupby("tipo_vino"):

        corr = group[NUMERIC].corr(
            numeric_only=True
        )

        for var1 in corr.index:

            for var2 in corr.columns:

                corr_rows.append({

                    "tipo_vino": tipo,

                    "variable_1": var1,

                    "variable_2": var2,

                    "correlacion": (
                        None
                        if pd.isna(corr.loc[var1, var2])
                        else float(corr.loc[var1, var2])
                    )

                })


    correlaciones = pd.DataFrame(corr_rows)


    # Valores nulos

    nulos = pd.DataFrame({

        "variable": df.columns,

        "nulos": [
            int(df[c].isna().sum())
            for c in df.columns
        ]

    })


    # Duplicados

    duplicados = int(
        df.duplicated(
            subset=["tipo_vino"] + PREDICTORS
        ).sum()
    )


    # Exportación CSV

    resumen.to_csv(
        CSV_DIR / "eda_resumen_tipo.csv",
        index=False
    )

    calidad.to_csv(
        CSV_DIR / "eda_calidad.csv",
        index=False
    )

    correlaciones.to_csv(
        CSV_DIR / "eda_correlaciones.csv",
        index=False
    )

    nulos.to_csv(
        CSV_DIR / "eda_nulos.csv",
        index=False
    )


    # ============================================================
    # GRÁFICOS POR TIPO DE VINO
    # ============================================================

    for tipo, group in df.groupby("tipo_vino"):

        # Distribución de calidad

        fig, ax = plt.subplots(figsize=(8, 5))

        group["quality"].value_counts().sort_index().plot(
            kind="bar",
            ax=ax
        )

        ax.set(
            title=f"Distribución de calidad - {tipo}",
            xlabel="Calidad",
            ylabel="Registros"
        )

        fig.tight_layout()

        fig.savefig(
            FIG_DIR / f"calidad_{tipo}.png",
            dpi=140
        )

        plt.close(fig)


        # Correlación con quality

        corr_quality = (
            group[NUMERIC]
            .corr(numeric_only=True)["quality"]
            .drop("quality")
        )

        fig, ax = plt.subplots(figsize=(8, 5))

        corr_quality.sort_values().plot(
            kind="barh",
            ax=ax
        )

        ax.set(
            title=f"Correlación con quality - {tipo}",
            xlabel="Correlación"
        )

        fig.tight_layout()

        fig.savefig(
            FIG_DIR / f"correlacion_quality_{tipo}.png",
            dpi=140
        )

        plt.close(fig)


    # Alcohol por tipo de vino

    fig, ax = plt.subplots(figsize=(8, 5))

    df.boxplot(
        column="alcohol",
        by="tipo_vino",
        ax=ax
    )

    ax.set(
        title="Alcohol por tipo de vino",
        xlabel="Tipo de vino",
        ylabel="Alcohol"
    )

    fig.suptitle("")

    fig.tight_layout()

    fig.savefig(
        FIG_DIR / "alcohol_por_tipo.png",
        dpi=140
    )

    plt.close(fig)


    return (
        resumen,
        calidad,
        correlaciones,
        nulos,
        duplicados
    )


# ================================================================
# 06. PERSISTENCIA POSTGRESQL
# ================================================================

def persist_postgres(
    parts,
    resumen,
    calidad,
    correlaciones,
    nulos
):

    engine = make_pg_engine()

    try:

        # --------------------------------------------------------
        # CREACIÓN DEL ESQUEMA Y ELIMINACIÓN DE VISTAS ANTERIORES
        # --------------------------------------------------------

        with engine.begin() as conn:

            conn.execute(
                text(
                    "CREATE SCHEMA IF NOT EXISTS wine"
                )
            )

            views_to_drop = [

                "vw_h4_kpis",

                "vw_h4_calidad_tipo",

                "vw_h4_particiones",

                "vw_h4_correlaciones",

                "vw_h4_eda_resumen",

                "vw_h4_nulos"

            ]

            for view in views_to_drop:

                conn.execute(
                    text(
                        f'DROP VIEW IF EXISTS wine."{view}" CASCADE'
                    )
                )


        # --------------------------------------------------------
        # TABLAS DERIVADAS
        # --------------------------------------------------------

        tables = {

            "particiones_h4": parts,

            "h4_eda_resumen_tipo": resumen,

            "h4_eda_calidad": calidad,

            "h4_eda_correlaciones": correlaciones,

            "h4_eda_nulos": nulos

        }


        for name, frame in tables.items():

            frame.to_sql(
                name,
                engine,
                schema="wine",
                if_exists="replace",
                index=False
            )

            print(
                f"[OK] Tabla creada: wine.{name}"
            )


        # --------------------------------------------------------
        # VISTAS BI
        # --------------------------------------------------------

        views = [

            """
            CREATE VIEW wine.vw_h4_kpis AS

            SELECT

                COUNT(*)::bigint AS registros,

                ROUND(AVG(quality)::numeric,4)
                    AS calidad_media,

                ROUND(AVG(alcohol)::numeric,4)
                    AS alcohol_medio,

                ROUND(AVG(density)::numeric,6)
                    AS densidad_media,

                COUNT(*) FILTER (
                    WHERE quality >= 7
                )::bigint AS vinos_calidad_alta,

                COUNT(*) FILTER (
                    WHERE tipo_vino='red'
                )::bigint AS tintos,

                COUNT(*) FILTER (
                    WHERE tipo_vino='white'
                )::bigint AS blancos

            FROM wine.mediciones
            """,


            """
            CREATE VIEW wine.vw_h4_calidad_tipo AS

            SELECT

                tipo_vino,

                quality AS calidad,

                COUNT(*)::bigint AS registros,

                ROUND(AVG(alcohol)::numeric,4)
                    AS alcohol_medio

            FROM wine.mediciones

            GROUP BY tipo_vino, quality
            """,


            """
            CREATE VIEW wine.vw_h4_particiones AS

            SELECT

                p.particion,

                m.tipo_vino,

                COUNT(*)::bigint AS registros,

                ROUND(AVG(m.quality)::numeric,4)
                    AS calidad_media,

                ROUND(AVG(m.alcohol)::numeric,4)
                    AS alcohol_medio

            FROM wine.mediciones m

            JOIN wine.particiones_h4 p
                USING (wine_id)

            GROUP BY
                p.particion,
                m.tipo_vino
            """,


            """
            CREATE VIEW wine.vw_h4_correlaciones AS

            SELECT *

            FROM wine.h4_eda_correlaciones
            """,


            """
            CREATE VIEW wine.vw_h4_eda_resumen AS

            SELECT *

            FROM wine.h4_eda_resumen_tipo
            """,


            """
            CREATE VIEW wine.vw_h4_nulos AS

            SELECT *

            FROM wine.h4_eda_nulos
            """

        ]


        with engine.begin() as conn:

            for statement in views:

                conn.execute(
                    text(statement)
                )


        print("\n[OK] Vistas BI creadas en PostgreSQL.")


    finally:

        engine.dispose()


# ================================================================
# 07. EJECUCIÓN PRINCIPAL
# ================================================================

def main():

    started = datetime.now(
        timezone.utc
    ).isoformat()


    print("\n" + "=" * 70)

    print("H4 WINE - PIPELINE COMPLETO PYTHON")

    print("SOLO POSTGRESQL")

    print("=" * 70)


    print(f"Proyecto: {ROOT}")

    print(f"Base de datos: {PGDATABASE}")

    print(f"Servidor: {PGHOST}")


    # ------------------------------------------------------------
    # 01. LECTURA
    # ------------------------------------------------------------

    print("\n01. LECTURA DE POSTGRESQL")

    df = load_data()

    print(f"Filas leídas: {len(df):,}")


    if len(df) != EXPECTED_ROWS:

        raise ValueError(
            f"Se esperaban {EXPECTED_ROWS} filas "
            f"y se han leído {len(df)}."
        )


    if df["tipo_vino"].isna().any():

        raise ValueError(
            "tipo_vino contiene valores nulos."
        )


    # ------------------------------------------------------------
    # 02. PARTICIONES
    # ------------------------------------------------------------

    print("\n02. GENERACIÓN DE PARTICIONES")

    parts = make_partitions(df)

    print(
        parts["particion"].value_counts()
    )


    # ------------------------------------------------------------
    # 03. EDA
    # ------------------------------------------------------------

    print("\n03. ANÁLISIS EXPLORATORIO DE DATOS")

    (
        resumen,
        calidad,
        correlaciones,
        nulos,
        duplicados
    ) = build_eda(df)


    print(
        f"Duplicados: {duplicados}"
    )


    # ------------------------------------------------------------
    # 04. EXPORTACIÓN CSV
    # ------------------------------------------------------------

    print("\n04. EXPORTACIÓN DE PARTICIONES CSV")

    parts.to_csv(
        CSV_DIR / "particiones_wine.csv",
        index=False
    )


    full = df.merge(
        parts,
        on="wine_id",
        validate="one_to_one"
    )


    for part in (
        "train",
        "validation",
        "test"
    ):

        full.loc[
            full["particion"] == part
        ].to_csv(
            CSV_DIR / f"wine_{part}.csv",
            index=False
        )

        print(
            f"[OK] Exportada partición: {part}"
        )


    # ------------------------------------------------------------
    # 05. PERSISTENCIA POSTGRESQL
    # ------------------------------------------------------------

    print("\n05. PERSISTENCIA POSTGRESQL")

    persist_postgres(
        parts,
        resumen,
        calidad,
        correlaciones,
        nulos
    )


    # ------------------------------------------------------------
    # 06. INFORME FINAL
    # ------------------------------------------------------------

    report = {

        "inicio_utc": started,

        "filas": int(len(df)),

        "duplicados_predictores": duplicados,

        "particiones": {
            k: int(v)
            for k, v in (
                parts["particion"]
                .value_counts()
                .items()
            )
        },

        "fuente_lectura": "PostgreSQL",

        "destino_persistencia": "PostgreSQL",

        "directorio_resultados": str(OUT)

    }


    (OUT / "informe_h4.json").write_text(

        json.dumps(
            report,
            indent=2,
            ensure_ascii=False
        ),

        encoding="utf-8"
    )


    # ------------------------------------------------------------
    # 07. RESUMEN FINAL
    # ------------------------------------------------------------

    print("\n" + "=" * 70)

    print("H4 WINE - PROCESO FINALIZADO")

    print("=" * 70)


    print(
        json.dumps(
            report,
            indent=2,
            ensure_ascii=False
        )
    )


    print("\nResultados CSV:", CSV_DIR)

    print("Gráficos:", FIG_DIR)


    print("\n[OK] EDA completado.")

    print("[OK] Particiones generadas.")

    print("[OK] CSV exportados.")

    print("[OK] Gráficos generados.")

    print("[OK] Tablas derivadas guardadas en PostgreSQL.")

    print("[OK] Vistas BI creadas en PostgreSQL.")

    print("\nPIPELINE FINALIZADO CORRECTAMENTE.")


# ================================================================
# 08. EJECUCIÓN
# ================================================================

if __name__ == "__main__":

    main()
