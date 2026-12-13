#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Carga histórica de tipos de cambio BCE -> PostgreSQL mediante ECB Data API.

DESTINO
-------
Base de datos : definida en .env.credentials
Schema        : yahoo_finance
Tabla         : fx_rates

FUENTE
------
ECB Data Portal API
Dataflow : EXR
Serie    : D..EUR.SP00.A

La serie solicita:
    D     = frecuencia diaria
    vacío = todas las monedas disponibles
    EUR   = moneda de referencia
    SP00  = tipo de cambio de referencia
    A     = media del periodo

INTERPRETACIÓN
--------------
El BCE publica:

    1 EUR = X unidades de otra moneda

También calculamos la inversa:

    1 unidad de otra moneda = 1 / X EUR

CARACTERÍSTICAS
---------------
- Lee las credenciales desde .env.credentials.
- Descarga el histórico desde 1999 hasta el último dato oficial disponible.
- Crea el schema y la tabla si no existen.
- Hace UPSERT sobre (fecha, moneda).
- Puede relanzarse sin duplicar registros.
- Valida el rango temporal después de cargar.
- No inventa cotizaciones para fines de semana o días sin publicación.
"""

import io
import os
import sys
from datetime import date, datetime
from pathlib import Path

import pandas as pd
import psycopg2
import requests
from dotenv import load_dotenv
from psycopg2.extras import execute_values


# =============================================================================
# CONFIGURACIÓN GENERAL
# =============================================================================

BASE_DIR = Path(__file__).resolve().parents[2]
ENV_FILE = BASE_DIR / ".env.credentials"

SCHEMA = "yahoo_finance"
TABLE = "fx_rates"

# Endpoint actual del ECB Data Portal.
# La posición vacía entre los dos puntos solicita todas las monedas:
#     D..EUR.SP00.A
ECB_API_URL = (
    "https://data-api.ecb.europa.eu/service/data/"
    "EXR/D..EUR.SP00.A"
)

START_PERIOD = "1999-01-01"
BATCH_SIZE = 5000
REQUEST_TIMEOUT = 300

# Admitimos un pequeño desfase porque el BCE no publica cotizaciones
# durante fines de semana y determinados festivos.
MAX_ALLOWED_LAG_DAYS = 7


def log(message=""):
    """Imprime mensajes con fecha y hora y fuerza su salida inmediata."""
    timestamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    print(f"[{timestamp}] {message}", flush=True)


# =============================================================================
# 1. CONFIGURACIÓN Y CREDENCIALES
# =============================================================================

def cargar_entorno():
    """Carga y valida la configuración PostgreSQL."""

    log("=" * 78)
    log("[FX] CARGA HISTÓRICA BCE MEDIANTE ECB DATA API")
    log("=" * 78)
    log(f"[CONFIG] Proyecto       : {BASE_DIR}")
    log(f"[CONFIG] Credenciales   : {ENV_FILE}")
    log(f"[CONFIG] Destino        : {SCHEMA}.{TABLE}")
    log(f"[CONFIG] Inicio         : {START_PERIOD}")
    log(f"[CONFIG] Batch          : {BATCH_SIZE:,}")
    log()

    log("[1/7] Comprobando configuración...")

    if not ENV_FILE.exists():
        raise FileNotFoundError(
            f"No se encuentra el archivo de credenciales: {ENV_FILE}"
        )

    log("[OK] Archivo .env.credentials localizado.")

    # override=False conserva cualquier variable que ya estuviera definida
    # en el entorno desde el que se ejecuta el script.
    load_dotenv(ENV_FILE, override=False)

    required = ["PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD"]
    missing = [variable for variable in required if not os.getenv(variable)]

    if missing:
        raise RuntimeError(
            "Faltan variables PostgreSQL en .env.credentials: "
            + ", ".join(missing)
        )

    log("[OK] Variables PostgreSQL disponibles.")
    log(f"[INFO] Host             : {os.getenv('PGHOST')}")
    log(f"[INFO] Puerto           : {os.getenv('PGPORT')}")
    log(f"[INFO] Base de datos    : {os.getenv('PGDATABASE')}")
    log(f"[INFO] Usuario          : {os.getenv('PGUSER')}")
    log("[INFO] Contraseña       : ********")


# =============================================================================
# 2. CONEXIÓN POSTGRESQL
# =============================================================================

def conectar_postgres():
    """Abre la conexión y comprueba el destino real."""

    log()
    log("[2/7] Conectando a PostgreSQL...")

    conn = psycopg2.connect(
        host=os.getenv("PGHOST"),
        port=int(os.getenv("PGPORT", "5432")),
        dbname=os.getenv("PGDATABASE"),
        user=os.getenv("PGUSER"),
        password=os.getenv("PGPASSWORD"),
        connect_timeout=15
    )
    conn.autocommit = False

    with conn.cursor() as cur:
        cur.execute("""
            SELECT current_database(), current_user,
                   inet_server_addr(), inet_server_port(), version();
        """)
        database, user, host, port, version = cur.fetchone()

    log("[OK] Conexión PostgreSQL establecida.")
    log(f"[INFO] Database real    : {database}")
    log(f"[INFO] Usuario real     : {user}")
    log(f"[INFO] Servidor         : {host}:{port}")
    log(f"[INFO] PostgreSQL       : {version.split(',')[0]}")

    return conn


# =============================================================================
# 3. ESTRUCTURA SQL
# =============================================================================

def crear_estructura(conn):
    """
    Crea la tabla si no existe.

    La clave primaria (fecha, moneda) permite hacer UPSERT:
    - inserta los días nuevos;
    - actualiza una cotización si el BCE la revisa;
    - evita registros duplicados.
    """

    log()
    log("[3/7] Comprobando estructura PostgreSQL...")
    log(f"[INFO] Tabla destino    : {SCHEMA}.{TABLE}")

    sql = f"""
        CREATE SCHEMA IF NOT EXISTS {SCHEMA};

        CREATE TABLE IF NOT EXISTS {SCHEMA}.{TABLE} (
            fecha DATE NOT NULL,
            moneda VARCHAR(10) NOT NULL,
            eur_to_currency NUMERIC(24,10) NOT NULL,
            currency_to_eur NUMERIC(24,10) NOT NULL,
            fuente VARCHAR(30) NOT NULL DEFAULT 'ECB_DATA_API',
            loaded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
            PRIMARY KEY (fecha, moneda)
        );

        CREATE INDEX IF NOT EXISTS idx_fx_rates_moneda_fecha
            ON {SCHEMA}.{TABLE} (moneda, fecha);
    """

    with conn.cursor() as cur:
        cur.execute(sql)

    conn.commit()

    with conn.cursor() as cur:
        cur.execute(f"SELECT COUNT(*), MIN(fecha), MAX(fecha) FROM {SCHEMA}.{TABLE};")
        count_before, min_before, max_before = cur.fetchone()

    log("[OK] Schema, tabla e índice preparados.")
    log(f"[INFO] Registros previos: {count_before:,}")
    log(f"[INFO] Periodo previo    : {min_before} -> {max_before}")


# =============================================================================
# 4. DESCARGA DESDE ECB DATA API
# =============================================================================

def descargar_bce():
    """
    Descarga todas las series diarias frente al EUR.

    La API devuelve un CSV SDMX con, entre otras, estas columnas:
        CURRENCY   = código ISO de la moneda
        TIME_PERIOD = fecha de observación
        OBS_VALUE   = unidades de moneda por cada EUR
    """

    log()
    log("[4/7] Descargando histórico desde ECB Data API...")
    log(f"[INFO] Endpoint         : {ECB_API_URL}")
    log(f"[INFO] Desde            : {START_PERIOD}")
    log("[INFO] Hasta            : último dato oficial disponible")

    params = {
        "startPeriod": START_PERIOD,
        "format": "csvdata",
        "detail": "dataonly"
    }

    headers = {
        "Accept": "text/csv",
        "User-Agent": "curso_ia-fx-loader/2.0"
    }

    response = requests.get(
        ECB_API_URL,
        params=params,
        headers=headers,
        timeout=REQUEST_TIMEOUT
    )

    log(f"[INFO] HTTP status      : {response.status_code}")
    response.raise_for_status()

    if not response.content:
        raise RuntimeError("La API del BCE ha devuelto una respuesta vacía.")

    log(f"[OK] Descarga completada: {len(response.content):,} bytes")
    log("[INFO] Interpretando respuesta CSV...")

    df = pd.read_csv(
        io.BytesIO(response.content),
        low_memory=False
    )

    # Eliminamos espacios accidentales en los nombres de columnas.
    df.columns = [str(column).strip() for column in df.columns]

    log(f"[INFO] Filas recibidas  : {len(df):,}")
    log(f"[INFO] Columnas         : {len(df.columns):,}")
    log(f"[INFO] Nombres columnas : {', '.join(df.columns)}")

    required_columns = {"CURRENCY", "TIME_PERIOD", "OBS_VALUE"}
    missing_columns = required_columns.difference(df.columns)

    if missing_columns:
        preview = response.text[:500].replace("\n", " ")
        raise RuntimeError(
            "La respuesta del BCE no contiene las columnas esperadas. "
            f"Faltan: {', '.join(sorted(missing_columns))}. "
            f"Inicio de la respuesta: {preview}"
        )

    if df.empty:
        raise RuntimeError("El CSV de la API del BCE no contiene observaciones.")

    log("[OK] Estructura de respuesta ECB validada.")
    return df


# =============================================================================
# 5. TRANSFORMACIÓN Y CONTROL DE CALIDAD
# =============================================================================

def transformar_fx(df):
    """
    Normaliza la respuesta ECB al formato de yahoo_finance.fx_rates.

    ECB:
        OBS_VALUE = unidades de moneda correspondientes a 1 EUR

    Ejemplo:
        Si OBS_VALUE = 1.10 para USD:
            1 EUR = 1.10 USD
            1 USD = 1 / 1.10 EUR
    """

    log()
    log("[5/7] Transformando y validando datos FX...")

    rows_received = len(df)

    fx = df[["TIME_PERIOD", "CURRENCY", "OBS_VALUE"]].copy()
    fx.rename(
        columns={
            "TIME_PERIOD": "fecha",
            "CURRENCY": "moneda",
            "OBS_VALUE": "eur_to_currency"
        },
        inplace=True
    )

    log("[INFO] Normalizando fechas, monedas y cotizaciones...")

    fx["fecha"] = pd.to_datetime(
        fx["fecha"],
        errors="coerce"
    ).dt.date

    fx["moneda"] = (
        fx["moneda"]
        .astype(str)
        .str.strip()
        .str.upper()
    )

    fx["eur_to_currency"] = pd.to_numeric(
        fx["eur_to_currency"],
        errors="coerce"
    )

    # Registramos por separado los distintos motivos de descarte.
    invalid_date = fx["fecha"].isna().sum()
    invalid_currency = (
        fx["moneda"].isna()
        | fx["moneda"].eq("")
        | fx["moneda"].eq("NAN")
    ).sum()
    invalid_value = fx["eur_to_currency"].isna().sum()
    non_positive = (fx["eur_to_currency"].fillna(0) <= 0).sum()

    log(f"[INFO] Fechas inválidas  : {invalid_date:,}")
    log(f"[INFO] Monedas inválidas : {invalid_currency:,}")
    log(f"[INFO] Valores no numér. : {invalid_value:,}")
    log(f"[INFO] Valores <= 0      : {non_positive:,}")

    # Conservamos exclusivamente observaciones válidas.
    fx = fx[
        fx["fecha"].notna()
        & fx["moneda"].notna()
        & fx["moneda"].ne("")
        & fx["moneda"].ne("NAN")
        & fx["eur_to_currency"].notna()
        & fx["eur_to_currency"].gt(0)
    ].copy()

    if fx.empty:
        raise RuntimeError(
            "No queda ninguna observación válida después de la limpieza."
        )

    # Guardamos la dirección inversa para convertir directamente a EUR.
    fx["currency_to_eur"] = 1.0 / fx["eur_to_currency"]
    fx["fuente"] = "ECB_DATA_API"

    # Si la API proporcionara accidentalmente varias filas para la misma
    # fecha y moneda, conservamos la última y evitamos romper el UPSERT.
    duplicates = fx.duplicated(
        subset=["fecha", "moneda"],
        keep="last"
    ).sum()

    if duplicates:
        log(f"[AVISO] Duplicados fecha/moneda eliminados: {duplicates:,}")
        fx.drop_duplicates(
            subset=["fecha", "moneda"],
            keep="last",
            inplace=True
        )

    fx.sort_values(["fecha", "moneda"], inplace=True)
    fx.reset_index(drop=True, inplace=True)

    min_date = fx["fecha"].min()
    max_date = fx["fecha"].max()
    currencies = sorted(fx["moneda"].unique())
    discarded = rows_received - len(fx)
    lag_days = (date.today() - max_date).days

    log(f"[INFO] Registros recibidos : {rows_received:,}")
    log(f"[INFO] Registros descart.  : {discarded:,}")
    log(f"[INFO] Registros válidos   : {len(fx):,}")
    log(f"[INFO] Monedas             : {len(currencies):,}")
    log(f"[INFO] Primera fecha       : {min_date}")
    log(f"[INFO] Última fecha BCE    : {max_date}")
    log(f"[INFO] Desfase respecto hoy: {lag_days} día(s)")
    log(f"[INFO] Lista de monedas    : {', '.join(currencies)}")

    # Esta validación evita volver a aceptar silenciosamente una descarga
    # truncada durante años, como ocurrió con el antiguo CSV.
    if max_date.year < date.today().year:
        raise RuntimeError(
            f"Histórico truncado: la última observación es {max_date}, "
            f"pero el año actual es {date.today().year}."
        )

    if lag_days > MAX_ALLOWED_LAG_DAYS:
        raise RuntimeError(
            f"Datos demasiado antiguos: la última observación es {max_date}, "
            f"con un desfase de {lag_days} días."
        )

    log()
    log("[MUESTRA] Primeras cinco observaciones:")
    print(
        fx[
            ["fecha", "moneda", "eur_to_currency", "currency_to_eur"]
        ].head(5).to_string(index=False),
        flush=True
    )

    log()
    log("[MUESTRA] Últimas diez observaciones:")
    print(
        fx[
            ["fecha", "moneda", "eur_to_currency", "currency_to_eur"]
        ].tail(10).to_string(index=False),
        flush=True
    )

    log("[OK] Transformación y controles de calidad superados.")
    return fx


# =============================================================================
# 6. UPSERT EN POSTGRESQL
# =============================================================================

def cargar_postgres(conn, fx):
    """
    Inserta o actualiza cada pareja (fecha, moneda).

    No eliminamos previamente la tabla:
    - preservamos los datos existentes;
    - añadimos el tramo 2010 -> actualidad;
    - actualizamos cualquier observación revisada por el BCE.
    """

    log()
    log("[6/7] Ejecutando UPSERT en PostgreSQL...")
    log(f"[INFO] Tabla destino    : {SCHEMA}.{TABLE}")
    log(f"[INFO] Registros origen : {len(fx):,}")
    log(f"[INFO] Tamaño batch     : {BATCH_SIZE:,}")

    records = [
        (
            row.fecha,
            row.moneda,
            float(row.eur_to_currency),
            float(row.currency_to_eur),
            row.fuente
        )
        for row in fx.itertuples(index=False)
    ]

    sql = f"""
        INSERT INTO {SCHEMA}.{TABLE}
            (fecha, moneda, eur_to_currency, currency_to_eur, fuente)
        VALUES %s
        ON CONFLICT (fecha, moneda) DO UPDATE SET
            eur_to_currency = EXCLUDED.eur_to_currency,
            currency_to_eur = EXCLUDED.currency_to_eur,
            fuente = EXCLUDED.fuente,
            loaded_at = NOW();
    """

    total = len(records)

    try:
        with conn.cursor() as cur:
            for start in range(0, total, BATCH_SIZE):
                batch = records[start:start + BATCH_SIZE]

                execute_values(
                    cur,
                    sql,
                    batch,
                    page_size=BATCH_SIZE
                )

                processed = min(start + BATCH_SIZE, total)
                percentage = processed / total * 100

                log(
                    f"[LOAD] {processed:,}/{total:,} "
                    f"registros ({percentage:5.1f} %)"
                )

        log("[INFO] Batches procesados. Ejecutando COMMIT...")
        conn.commit()

    except Exception:
        log("[ERROR] Fallo durante el UPSERT. Ejecutando ROLLBACK...")
        conn.rollback()
        raise

    log("[OK] UPSERT y COMMIT completados.")


# =============================================================================
# 7. VALIDACIÓN FINAL EN POSTGRESQL
# =============================================================================

def validar_postgres(conn):
    """Comprueba el resultado real almacenado en PostgreSQL."""

    log()
    log("[7/7] Validando carga final en PostgreSQL...")

    summary_sql = f"""
        SELECT
            COUNT(*) AS registros,
            COUNT(DISTINCT moneda) AS monedas,
            MIN(fecha) AS fecha_min,
            MAX(fecha) AS fecha_max,
            MAX(loaded_at) AS ultima_carga
        FROM {SCHEMA}.{TABLE};
    """

    coverage_sql = f"""
        SELECT
            moneda,
            COUNT(*) AS registros,
            MIN(fecha) AS fecha_min,
            MAX(fecha) AS fecha_max
        FROM {SCHEMA}.{TABLE}
        GROUP BY moneda
        ORDER BY moneda;
    """

    latest_sql = f"""
        SELECT fecha, moneda, eur_to_currency, currency_to_eur, fuente
        FROM {SCHEMA}.{TABLE}
        WHERE fecha = (SELECT MAX(fecha) FROM {SCHEMA}.{TABLE})
        ORDER BY moneda;
    """

    with conn.cursor() as cur:
        cur.execute(summary_sql)
        count_rows, count_currencies, min_date, max_date, loaded_at = cur.fetchone()

        cur.execute(coverage_sql)
        coverage = cur.fetchall()

        cur.execute(latest_sql)
        latest = cur.fetchall()

    lag_days = (date.today() - max_date).days

    log("-" * 78)
    log("[VALIDACIÓN GENERAL]")
    log(f"[INFO] Tabla            : {SCHEMA}.{TABLE}")
    log(f"[INFO] Registros        : {count_rows:,}")
    log(f"[INFO] Monedas          : {count_currencies}")
    log(f"[INFO] Periodo          : {min_date} -> {max_date}")
    log(f"[INFO] Desfase          : {lag_days} día(s)")
    log(f"[INFO] Última ejecución : {loaded_at}")
    log("-" * 78)

    log("[COBERTURA POR MONEDA]")
    for currency, count, first_date, last_date in coverage:
        log(
            f"[FX] {currency:>4} | {count:>6,} registros | "
            f"{first_date} -> {last_date}"
        )

    log("-" * 78)
    log(f"[ÚLTIMO DÍA DISPONIBLE: {max_date}]")

    for observation_date, currency, direct, inverse, source in latest:
        log(
            f"[FX] {currency:>4} | "
            f"1 EUR = {float(direct):.8f} {currency} | "
            f"1 {currency} = {float(inverse):.8f} EUR | "
            f"{source}"
        )

    log("-" * 78)

    if max_date.year < date.today().year:
        raise RuntimeError(
            f"Validación fallida: PostgreSQL termina en {max_date}."
        )

    if lag_days > MAX_ALLOWED_LAG_DAYS:
        raise RuntimeError(
            f"Validación fallida: PostgreSQL presenta "
            f"{lag_days} días de desfase."
        )

    log("[OK] PostgreSQL contiene datos recientes del BCE.")


# =============================================================================
# MAIN
# =============================================================================

def main():
    """Orquesta el proceso completo y garantiza rollback y cierre."""

    conn = None
    started_at = datetime.now()

    try:
        cargar_entorno()
        conn = conectar_postgres()
        crear_estructura(conn)

        raw_df = descargar_bce()
        fx_df = transformar_fx(raw_df)

        cargar_postgres(conn, fx_df)
        validar_postgres(conn)

        elapsed = datetime.now() - started_at

        log()
        log("=" * 78)
        log("[OK] PROCESO FX FINALIZADO CORRECTAMENTE")
        log(f"[INFO] Duración total   : {elapsed}")
        log("=" * 78)

    except KeyboardInterrupt:
        if conn:
            conn.rollback()

        log()
        log("[CANCELADO] Proceso interrumpido por el usuario.")
        sys.exit(130)

    except Exception as exc:
        if conn:
            conn.rollback()

        log()
        log("=" * 78)
        log(f"[ERROR] {type(exc).__name__}: {exc}")
        log("=" * 78)
        raise

    finally:
        if conn:
            conn.close()
            log("[INFO] Conexión PostgreSQL cerrada.")


if __name__ == "__main__":
    main()
