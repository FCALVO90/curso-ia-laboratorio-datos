#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
h6_yfinance_history_initial.py

Carga inicial y reanudable del histórico diario de todos los instrumentos
existentes en yahoo_finance.instrument.

NO elimina ni recrea el esquema existente.
Crea, si no existen:
  - instrument_master
  - history_run
  - price_bar_daily
  - history_checkpoint
  - history_error

Variables opcionales:
  YF_HISTORY_SYMBOLS=... (por defecto: AMFN,GRML,ABVX,GPUS,ASST)
  YF_HISTORY_LIMIT=0          0 = todos los instrumentos
  YF_HISTORY_PERIOD=max       Periodo admitido por yfinance
  YF_HISTORY_PAUSE=0.20       Pausa de cortesía tras procesar cada símbolo
  YF_HISTORY_RETRIES=3        Reintentos por símbolo
  YF_HISTORY_TIMEOUT=30       Timeout de yfinance
  YF_HISTORY_REPAIR=0         1 activa repair=True
  YF_HISTORY_RESUME=1         Omite símbolos ya completados
  YF_HISTORY_ONLY_EQUITY=0    1 limita a EQUITY
  YF_HISTORY_WORKERS=1        Descargas de Yahoo simultáneas
  YF_HISTORY_BATCH_SIZE=20    Instrumentos encolados por lote
  YF_HISTORY_RATE_LIMIT_WAIT=300 Espera inicial ante límites de Yahoo

Ejemplo de prueba:
  YF_HISTORY_LIMIT=25 python src/python/FullLOAD____HistorYfinanceMARKETS____VF.py

Carga completa:
  YF_HISTORY_SYMBOLS=AMFN,GRML,ABVX,GPUS,ASST YF_HISTORY_RESUME=0 python src/python/FullLOAD____HistorYfinanceMARKETS____VF.py
"""

import os
import re
import sys
import time
import math
import traceback
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

import pandas as pd
import yfinance as yf
import psycopg
from psycopg.rows import dict_row
from dotenv import load_dotenv

SCHEMA = "yahoo_finance"
SOURCE = "yfinance"
SCRIPT_NAME = Path(__file__).name
TARGET_SYMBOLS = ("AMFN", "GRML", "ABVX", "GPUS", "ASST")


def env_int(name, default):
    try:
        return int(os.getenv(name, str(default)))
    except ValueError:
        raise ValueError(f"{name} debe ser entero")


def env_float(name, default):
    try:
        return float(os.getenv(name, str(default)))
    except ValueError:
        raise ValueError(f"{name} debe ser numérico")


def env_bool(name, default=False):
    return os.getenv(name, "1" if default else "0").strip().lower() in {"1", "true", "yes", "si", "sí"}


def leer_simbolos(name):
    valor_env = os.getenv(name)
    if valor_env is None:
        return list(TARGET_SYMBOLS)
    if valor_env.strip().upper() in {"ALL", "TODOS", "*"}:
        return None
    simbolos = sorted({s.strip().upper() for s in valor_env.split(",") if s.strip()})
    if not simbolos:
        raise ValueError(f"{name} debe contener al menos un símbolo separado por comas")
    return simbolos


# Orden aproximado de periodos de mayor a menor amplitud.
# Se utiliza para elegir el periodo más amplio que Yahoo permita.
ORDEN_PERIODOS = [
    "max",
    "10y",
    "5y",
    "2y",
    "1y",
    "ytd",
    "6mo",
    "3mo",
    "1mo",
    "5d",
    "1d",
]


def leer_limite_cli():
    """
    Permite indicar el límite mediante:

        python FullLOAD____HistorYfinanceMARKETS.py 1

    Si no se proporciona argumento, utiliza YF_HISTORY_LIMIT.
    El valor 0 significa procesar todos los instrumentos.
    """

    limite_entorno = env_int("YF_HISTORY_LIMIT", 0)

    if len(sys.argv) == 1:
        return limite_entorno

    if len(sys.argv) > 2:
        raise ValueError(
            "Uso: python FullLOAD____HistorYfinanceMARKETS.py [limite]\n"
            "Ejemplo: python FullLOAD____HistorYfinanceMARKETS.py 10"
        )

    try:
        limite_cli = int(sys.argv[1])
    except ValueError as exc:
        raise ValueError(
            f"El límite recibido por consola debe ser entero: {sys.argv[1]!r}"
        ) from exc

    if limite_cli < 0:
        raise ValueError("El límite no puede ser negativo")

    print(
        f"[CONFIG] Límite recibido por argumento CLI: "
        f"{limite_cli if limite_cli > 0 else 'TODOS'}"
    )

    return limite_cli


def extraer_periodos_validos(exc):
    """
    Obtiene los periodos admitidos por Yahoo desde YFInvalidPeriodError.

    En función de la versión de yfinance, valid_ranges puede ser:
      - una lista o tupla;
      - una cadena;
      - o no encontrarse disponible.

    No se inventan periodos: únicamente se devuelven los que Yahoo haya
    comunicado dentro de la excepción.
    """

    valid_ranges = getattr(exc, "valid_ranges", None)

    if isinstance(valid_ranges, (list, tuple, set)):
        candidatos = [str(p).strip().lower() for p in valid_ranges]
    elif valid_ranges:
        candidatos = re.findall(
            r"\b(?:max|ytd|\d+d|\d+mo|\d+y)\b",
            str(valid_ranges).lower(),
        )
    else:
        # Compatibilidad defensiva con versiones que solamente incluyan
        # los periodos dentro del mensaje de la excepción.
        candidatos = re.findall(
            r"\b(?:max|ytd|\d+d|\d+mo|\d+y)\b",
            str(exc).lower(),
        )

    # Eliminamos duplicados conservando el orden de aparición.
    resultado = []
    vistos = set()

    for periodo in candidatos:
        if periodo not in vistos:
            resultado.append(periodo)
            vistos.add(periodo)

    return resultado


def seleccionar_periodo_fallback(periodo_solicitado, periodos_validos):
    """
    Elige el periodo válido más amplio.

    Ejemplo:
        solicitado: max
        válidos:    ['1d', '5d']
        resultado:  5d
    """

    periodo_solicitado = str(periodo_solicitado).lower()
    validos = {str(p).lower() for p in periodos_validos}

    for candidato in ORDEN_PERIODOS:
        if candidato in validos and candidato != periodo_solicitado:
            return candidato

    # Si Yahoo devuelve un periodo no incluido en nuestro orden conocido,
    # utilizamos el primero que sea distinto del solicitado.
    for candidato in periodos_validos:
        candidato = str(candidato).lower()
        if candidato != periodo_solicitado:
            return candidato

    return None

def cargar_entorno():
    raiz = Path.cwd()
    env_path = raiz / ".env.credentials"
    if env_path.exists():
        load_dotenv(env_path)
        print(f"[OK] Credenciales cargadas desde {env_path}")
    else:
        load_dotenv()
        print("[AVISO] No existe .env.credentials; se usan variables de entorno")

    obligatorias = ["PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD"]
    faltan = [v for v in obligatorias if not os.getenv(v)]
    if faltan:
        raise RuntimeError("Faltan variables PostgreSQL: " + ", ".join(faltan))


def conectar():
    return psycopg.connect(
        host=os.environ["PGHOST"], port=os.environ["PGPORT"],
        dbname=os.environ["PGDATABASE"], user=os.environ["PGUSER"],
        password=os.environ["PGPASSWORD"], autocommit=False,
        row_factory=dict_row,
    )


DDL = f"""
CREATE TABLE IF NOT EXISTS {SCHEMA}.instrument_master (
    instrument_id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    symbol varchar(64) NOT NULL,
    exchange_code varchar(32) NOT NULL DEFAULT '',
    region_code varchar(16) NOT NULL DEFAULT '',
    quote_type varchar(32),
    currency_code varchar(16),
    financial_currency_code varchar(16),
    long_name text,
    first_trade_at timestamptz,
    source_row_id bigint,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_instrument_master_identity UNIQUE(symbol, exchange_code, region_code)
);

CREATE INDEX IF NOT EXISTS idx_instrument_master_symbol
ON {SCHEMA}.instrument_master(symbol);

CREATE TABLE IF NOT EXISTS {SCHEMA}.history_run (
    history_run_id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    load_type varchar(16) NOT NULL,
    started_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    finished_at timestamptz,
    status varchar(20) NOT NULL DEFAULT 'running',
    requested_period varchar(16),
    requested_start date,
    requested_end date,
    instruments_selected integer NOT NULL DEFAULT 0,
    instruments_ok integer NOT NULL DEFAULT 0,
    instruments_empty integer NOT NULL DEFAULT 0,
    instruments_error integer NOT NULL DEFAULT 0,
    rows_upserted bigint NOT NULL DEFAULT 0,
    script_name text,
    yfinance_version text,
    message text
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.price_bar_daily (
    instrument_id bigint NOT NULL REFERENCES {SCHEMA}.instrument_master(instrument_id),
    price_date date NOT NULL,
    open double precision,
    high double precision,
    low double precision,
    close double precision,
    adj_close double precision,
    volume bigint,
    dividends double precision,
    stock_splits double precision,
    capital_gains double precision,
    currency_code varchar(16),
    source varchar(32) NOT NULL DEFAULT 'yfinance',
    first_history_run_id bigint REFERENCES {SCHEMA}.history_run(history_run_id),
    last_history_run_id bigint REFERENCES {SCHEMA}.history_run(history_run_id),
    loaded_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY(instrument_id, price_date)
);

CREATE INDEX IF NOT EXISTS idx_price_bar_daily_date
ON {SCHEMA}.price_bar_daily(price_date);

CREATE TABLE IF NOT EXISTS {SCHEMA}.history_checkpoint (
    instrument_id bigint PRIMARY KEY REFERENCES {SCHEMA}.instrument_master(instrument_id),
    symbol varchar(64) NOT NULL,
    status varchar(20) NOT NULL,
    last_attempt_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_success_at timestamptz,
    first_price_date date,
    last_price_date date,
    rows_received integer NOT NULL DEFAULT 0,
    attempts integer NOT NULL DEFAULT 0,
    last_history_run_id bigint REFERENCES {SCHEMA}.history_run(history_run_id),
    last_error text
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.history_error (
    error_id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    history_run_id bigint REFERENCES {SCHEMA}.history_run(history_run_id),
    instrument_id bigint REFERENCES {SCHEMA}.instrument_master(instrument_id),
    symbol varchar(64),
    occurred_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    error_type text,
    error_message text,
    traceback_text text
);
"""

# ============================================================================
# INSERT HISTORICAL BARS - NON DESTRUCTIVE
# ============================================================================
# Inserta nuevas cotizaciones.
# Si instrument_id + price_date ya existen, conserva los datos originales.
# No ejecuta UPDATE ni DELETE.
# Compatible con cargas FULL e INCREMENTAL.
# ============================================================================

UPSERT_BAR = f"""
INSERT INTO {SCHEMA}.price_bar_daily (
 instrument_id, price_date, open, high, low, close, adj_close, volume,
 dividends, stock_splits, capital_gains, currency_code, source,
 first_history_run_id, last_history_run_id
) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
ON CONFLICT (instrument_id, price_date) DO NOTHING
"""


def preparar_modelo(conn, symbols=None):
    print("[INFO] Creando únicamente objetos históricos que no existan...")
    filtro_simbolos = ""
    if symbols:
        filtro_simbolos = " AND UPPER(btrim(symbol)) = ANY(%s)"
    with conn.cursor() as cur:
        cur.execute(DDL)
        cur.execute(f"""
        INSERT INTO {SCHEMA}.instrument_master
          (symbol, exchange_code, region_code, quote_type, currency_code,
           financial_currency_code, long_name, first_trade_at, source_row_id)
        SELECT DISTINCT ON (btrim(symbol), COALESCE(exchange,''), COALESCE(h6_query_region, region, ''))
          btrim(symbol), COALESCE(exchange,''), COALESCE(h6_query_region, region, ''),
          quote_type, currency, financial_currency, long_name,
          first_trade_date_milliseconds, row_id
        FROM {SCHEMA}.instrument
        WHERE symbol IS NOT NULL AND btrim(symbol) <> ''
          {filtro_simbolos}
        ORDER BY btrim(symbol), COALESCE(exchange,''), COALESCE(h6_query_region, region, ''), row_id
        ON CONFLICT (symbol, exchange_code, region_code) DO UPDATE SET
          quote_type=EXCLUDED.quote_type,
          currency_code=COALESCE(EXCLUDED.currency_code, {SCHEMA}.instrument_master.currency_code),
          financial_currency_code=COALESCE(EXCLUDED.financial_currency_code, {SCHEMA}.instrument_master.financial_currency_code),
          long_name=COALESCE(EXCLUDED.long_name, {SCHEMA}.instrument_master.long_name),
          first_trade_at=COALESCE(EXCLUDED.first_trade_at, {SCHEMA}.instrument_master.first_trade_at),
          source_row_id=EXCLUDED.source_row_id,
          updated_at=CURRENT_TIMESTAMP
        """, (symbols,) if symbols else ())
    conn.commit()
    print("[OK] Modelo histórico preparado y maestro sincronizado")


def valor(v, entero=False):
    if v is None or pd.isna(v):
        return None
    if entero:
        try:
            return int(v)
        except (ValueError, TypeError, OverflowError):
            return None
    try:
        x = float(v)
        return x if math.isfinite(x) else None
    except (ValueError, TypeError):
        return None


def normalizar(df):
    if df is None or df.empty:
        return []
    df = df.copy().reset_index()
    df.columns = [str(c).strip().lower().replace(" ", "_") for c in df.columns]
    fecha_col = "date" if "date" in df.columns else df.columns[0]
    posiciones = {columna: indice for indice, columna in enumerate(df.columns)}
    fechas = (pd.to_datetime(fecha, errors="coerce") for fecha in df[fecha_col])

    def campo(fila, nombre):
        posicion = posiciones.get(nombre)
        return fila[posicion] if posicion is not None else None

    filas = []
    # itertuples evita construir una Series de pandas para cada barra.
    for r, fecha in zip(df.itertuples(index=False, name=None), fechas):
        if pd.isna(fecha):
            continue
        filas.append({
            "price_date": fecha.date(), "open": valor(campo(r, "open")),
            "high": valor(campo(r, "high")), "low": valor(campo(r, "low")),
            "close": valor(campo(r, "close")), "adj_close": valor(campo(r, "adj_close")),
            "volume": valor(campo(r, "volume"), entero=True),
            "dividends": valor(campo(r, "dividends")),
            "stock_splits": valor(campo(r, "stock_splits")),
            "capital_gains": valor(campo(r, "capital_gains")),
        })
    return filas


def descargar(symbol, period, retries, pause, timeout, repair, rate_limit_wait):
    """
    Descarga el histórico diario de un instrumento.

    Estrategia:
      1. Intenta el periodo solicitado, normalmente 'max'.
      2. Si Yahoo indica que el periodo no es válido, no repite la misma
         petición inútilmente.
      3. Selecciona automáticamente el periodo válido más amplio.
      4. Los errores transitorios sí se reintentan.
      5. Devuelve las barras normalizadas y el periodo realmente utilizado.
    """

    ultimo_error = None
    periodo_actual = str(period).strip().lower()

    # Conservamos los periodos ya probados para evitar bucles.
    periodos_probados = set()

    while periodo_actual and periodo_actual not in periodos_probados:
        periodos_probados.add(periodo_actual)

        for intento in range(1, retries + 1):
            try:
                print(
                    f"    [DESCARGA] {symbol}: "
                    f"intento {intento}/{retries}, period={periodo_actual}"
                )

                ticker = yf.Ticker(symbol)

                df = ticker.history(
                    period=periodo_actual,
                    interval="1d",
                    actions=True,
                    auto_adjust=False,
                    back_adjust=False,
                    repair=repair,
                    keepna=False,
                    timeout=timeout,
                )

                filas = normalizar(df)

                if periodo_actual != str(period).strip().lower():
                    print(
                        f"    [FALLBACK OK] {symbol}: "
                        f"periodo utilizado={periodo_actual}"
                    )

                return filas, periodo_actual

            except Exception as exc:
                ultimo_error = exc
                nombre_error = type(exc).__name__
                es_limite = (
                    nombre_error == "YFRateLimitError"
                    or "too many requests" in str(exc).lower()
                )

                etiqueta = "LÍMITE YAHOO" if es_limite else "AVISO"
                print(f"    [{etiqueta}] {symbol}: {nombre_error}: {exc}")

                # Si Yahoo dice expresamente que el periodo es inválido,
                # repetir exactamente la misma petición no solucionará nada.
                if nombre_error == "YFInvalidPeriodError":
                    periodos_validos = extraer_periodos_validos(exc)

                    print(
                        f"    [PERIODO INVÁLIDO] solicitado={periodo_actual} "
                        f"válidos={periodos_validos or 'NO INFORMADOS'}"
                    )

                    periodo_fallback = seleccionar_periodo_fallback(
                        periodo_actual,
                        periodos_validos,
                    )

                    if periodo_fallback is None:
                        raise RuntimeError(
                            f"{symbol}: Yahoo rechazó period={periodo_actual} "
                            "y no comunicó otro periodo utilizable"
                        ) from exc

                    print(
                        f"    [FALLBACK] {symbol}: "
                        f"{periodo_actual} -> {periodo_fallback}"
                    )

                    # Salimos del bucle de reintentos y volvemos al while
                    # para probar el nuevo periodo.
                    periodo_actual = periodo_fallback
                    break

                # Para errores que puedan ser transitorios sí mantenemos
                # los reintentos y la espera progresiva.
                if intento < retries:
                    if es_limite:
                        espera = rate_limit_wait * (2 ** (intento - 1))
                        print(
                            f"    [LÍMITE YAHOO] Esperando {espera:.0f}s "
                            "antes de reintentar"
                        )
                    else:
                        espera = max(pause, 1.0) * intento
                        print(
                            f"    [REINTENTO] Esperando {espera:.2f} segundos..."
                        )

                    time.sleep(espera)
                    continue
                if es_limite:
                    print(
                        f"    [LÍMITE YAHOO] Reintentos agotados "
                        f"({retries}); se registrará el error de {symbol}"
                    )

                # Se agotaron los reintentos para un error no relacionado
                # con un periodo inválido.
                raise

        else:
            # Final natural del for, situación defensiva.
            break

        # Llegamos aquí mediante el break provocado por YFInvalidPeriodError.
        # El while probará el nuevo periodo seleccionado.
        continue

    if ultimo_error is not None:
        raise ultimo_error

    raise RuntimeError(f"{symbol}: no se pudo determinar un periodo descargable")


def main():
    cargar_entorno()
    # yfinance reciente controla globalmente si determinadas excepciones
    # deben ocultarse. Queremos recibirlas para registrarlas correctamente
    # en history_error y aplicar el fallback de periodos.
    try:
        yf.config.debug.hide_exceptions = False
        print("[OK] Excepciones de yfinance visibles para control y registro")
    except (AttributeError, TypeError):
        print(
            "[AVISO] Esta versión de yfinance no permite configurar "
            "yf.config.debug.hide_exceptions"
        )
    limit = leer_limite_cli()
    period = os.getenv("YF_HISTORY_PERIOD", "max")
    pause = env_float("YF_HISTORY_PAUSE", 0.20)
    retries = env_int("YF_HISTORY_RETRIES", 3)
    timeout = env_float("YF_HISTORY_TIMEOUT", 30)
    repair = env_bool("YF_HISTORY_REPAIR", False)
    resume = env_bool("YF_HISTORY_RESUME", True)
    only_equity = env_bool("YF_HISTORY_ONLY_EQUITY", False)
    symbols = leer_simbolos("YF_HISTORY_SYMBOLS")
    rate_limit_wait = max(1.0, env_float("YF_HISTORY_RATE_LIMIT_WAIT", 300))
    # Yahoo puede limitar las peticiones simultáneas; se puede aumentar
    # explícitamente tras confirmar que la cuenta/IP tolera más concurrencia.
    workers = max(1, env_int("YF_HISTORY_WORKERS", 1))
    batch_size = max(workers, env_int("YF_HISTORY_BATCH_SIZE", 20))

    inicio_total = time.perf_counter()
    print("=" * 100)
    print("H6 - CARGA INICIAL DEL HISTÓRICO DIARIO")
    print("=" * 100)
    print(
        f"[CONFIG] límite={limit or 'TODOS'} period={period} resume={resume} "
        f"symbols={','.join(symbols) if symbols else 'TODOS'} repair={repair}"
    )
    print(
        f"[CONFIG] workers={workers} batch_size={batch_size} "
        f"pausa_por_instrumento={pause}s espera_limite={rate_limit_wait:.0f}s"
    )
    print("[INFO] Descargas Yahoo con concurrencia controlada; PostgreSQL se escribe solo desde el hilo principal")

    with conectar() as conn:
        preparar_modelo(conn, symbols)
        where = ["m.is_active"]
        if only_equity:
            where.append("m.quote_type = 'EQUITY'")
        if symbols:
            where.append("UPPER(m.symbol) = ANY(%s)")
            disponibilidad = ["m.is_active", "UPPER(m.symbol) = ANY(%s)"]
            if only_equity:
                disponibilidad.append("m.quote_type = 'EQUITY'")
            with conn.cursor() as cur:
                cur.execute(
                    f"SELECT DISTINCT UPPER(m.symbol) AS symbol "
                    f"FROM {SCHEMA}.instrument_master m "
                    f"WHERE {' AND '.join(disponibilidad)}",
                    (symbols,),
                )
                encontrados = {i["symbol"] for i in cur.fetchall()}
            faltantes = sorted(set(symbols) - encontrados)
            if faltantes:
                raise RuntimeError(
                    "Símbolos no encontrados, inactivos o fuera del filtro de tipo: "
                    + ", ".join(faltantes)
                )
        if resume:
            where.append("COALESCE(c.status, '') <> 'completed'")
        sql = f"""
        SELECT m.instrument_id, m.symbol, m.currency_code
        FROM {SCHEMA}.instrument_master m
        LEFT JOIN {SCHEMA}.history_checkpoint c USING (instrument_id)
        WHERE {' AND '.join(where)}
        ORDER BY m.instrument_id
        """ + (" LIMIT %s" if limit > 0 else "")
        params = []
        if symbols:
            params.append(symbols)
        if limit > 0:
            params.append(limit)
        with conn.cursor() as cur:
            cur.execute(sql, tuple(params))
            instrumentos = cur.fetchall()
            cur.execute(f"""
              INSERT INTO {SCHEMA}.history_run
                (load_type, requested_period, instruments_selected, script_name, yfinance_version)
              VALUES ('initial', %s, %s, %s, %s) RETURNING history_run_id
            """, (period, len(instrumentos), SCRIPT_NAME, yf.__version__))
            run_id = cur.fetchone()["history_run_id"]
        conn.commit()

        ok = vacios = errores = total_filas = 0
        procesados = 0
        # Limitar cada lote evita encolar miles de futuros y mantiene acotada
        # la presión concurrente sobre Yahoo Finance.
        with ThreadPoolExecutor(max_workers=workers, thread_name_prefix="yf-history") as pool:
            for inicio in range(0, len(instrumentos), batch_size):
                lote = instrumentos[inicio:inicio + batch_size]
                print(
                    f"\n[LOTE] instrumentos {inicio + 1}-"
                    f"{inicio + len(lote)} de {len(instrumentos)}; "
                    f"descargas simultáneas máximas={workers}"
                )
                futuros = {
                    pool.submit(
                        descargar, inst["symbol"], period, retries, pause, timeout,
                        repair, rate_limit_wait
                    ): (inst, time.perf_counter())
                    for inst in lote
                }

                for futuro in as_completed(futuros):
                    inst, enviado_en = futuros[futuro]
                    iid, symbol, currency = (
                        inst["instrument_id"], inst["symbol"], inst["currency_code"]
                    )
                    procesados += 1
                    print(f"\n[{procesados}/{len(instrumentos)}] {symbol} | instrument_id={iid}")
                    try:
                        filas, periodo_utilizado = futuro.result()
                        duracion = time.perf_counter() - enviado_en
                        with conn.cursor() as cur:
                            if filas:
                                params = [(iid, f["price_date"], f["open"], f["high"], f["low"],
                                           f["close"], f["adj_close"], f["volume"], f["dividends"],
                                           f["stock_splits"], f["capital_gains"], currency, SOURCE,
                                           run_id, run_id) for f in filas]
                                cur.executemany(UPSERT_BAR, params)
                                estado = "completed"
                                ok += 1
                                total_filas += len(filas)
                                print(
                                    f"    [OK] {len(filas):,} barras: "
                                    f"{filas[0]['price_date']} -> {filas[-1]['price_date']} "
                                    f"| periodo={periodo_utilizado} | tiempo={duracion:.2f}s"
                                )
                            else:
                                estado = "empty"
                                vacios += 1
                                print(
                                    f"    [VACÍO] Yahoo no devolvió barras "
                                    f"| periodo={periodo_utilizado} | tiempo={duracion:.2f}s"
                                )
                            cur.execute(f"""SELECT MIN(price_date) AS first_price_date,
                              MAX(price_date) AS last_price_date
                              FROM {SCHEMA}.price_bar_daily WHERE instrument_id=%s""", (iid,))
                            cobertura = cur.fetchone()
                            cur.execute(f"""
                            INSERT INTO {SCHEMA}.history_checkpoint
                              (instrument_id,symbol,status,last_success_at,first_price_date,last_price_date,
                               rows_received,attempts,last_history_run_id,last_error)
                            VALUES (%s,%s,%s,CURRENT_TIMESTAMP,%s,%s,%s,1,%s,NULL)
                            ON CONFLICT (instrument_id) DO UPDATE SET
                              symbol=EXCLUDED.symbol,status=EXCLUDED.status,last_attempt_at=CURRENT_TIMESTAMP,
                              last_success_at=CURRENT_TIMESTAMP,first_price_date=EXCLUDED.first_price_date,
                              last_price_date=EXCLUDED.last_price_date,rows_received=EXCLUDED.rows_received,
                              attempts={SCHEMA}.history_checkpoint.attempts+1,
                              last_history_run_id=EXCLUDED.last_history_run_id,last_error=NULL
                            """, (iid, symbol, estado, cobertura["first_price_date"],
                                   cobertura["last_price_date"], len(filas), run_id))
                        conn.commit()
                    except Exception as exc:
                        conn.rollback(); errores += 1
                        tb = traceback.format_exc()
                        print(
                            f"    [ERROR] {type(exc).__name__}: {exc} "
                            f"| tiempo={time.perf_counter() - enviado_en:.2f}s"
                        )
                        with conn.cursor() as cur:
                            cur.execute(f"""INSERT INTO {SCHEMA}.history_error
                              (history_run_id,instrument_id,symbol,error_type,error_message,traceback_text)
                              VALUES (%s,%s,%s,%s,%s,%s)""",
                              (run_id, iid, symbol, type(exc).__name__, str(exc), tb))
                            cur.execute(f"""INSERT INTO {SCHEMA}.history_checkpoint
                              (instrument_id,symbol,status,attempts,last_history_run_id,last_error)
                              VALUES (%s,%s,'error',1,%s,%s)
                              ON CONFLICT (instrument_id) DO UPDATE SET status='error',
                              last_attempt_at=CURRENT_TIMESTAMP,attempts={SCHEMA}.history_checkpoint.attempts+1,
                              last_history_run_id=EXCLUDED.last_history_run_id,last_error=EXCLUDED.last_error""",
                              (iid, symbol, run_id, str(exc)[:4000]))
                        conn.commit()
                    time.sleep(pause)

        estado_final = "completed" if errores == 0 else "completed_with_error"
        with conn.cursor() as cur:
            cur.execute(f"""UPDATE {SCHEMA}.history_run SET finished_at=CURRENT_TIMESTAMP,
              status=%s,instruments_ok=%s,instruments_empty=%s,instruments_error=%s,
              rows_upserted=%s,message=%s WHERE history_run_id=%s""",
              (estado_final, ok, vacios, errores, total_filas,
               f"Procesados {len(instrumentos)} instrumentos; "
               f"símbolos={','.join(symbols) if symbols else 'TODOS'}", run_id))
        conn.commit()
        print("\n" + "=" * 100)
        print(
            f"FIN run_id={run_id}: OK={ok} VACÍOS={vacios} ERRORES={errores} "
            f"BARRAS={total_filas:,} TIEMPO={time.perf_counter() - inicio_total:.1f}s"
        )
        print("=" * 100)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n[INTERRUMPIDO] Puede reanudar con YF_HISTORY_RESUME=1")
        sys.exit(130)
    except Exception as exc:
        print(f"\n[ERROR FATAL] {type(exc).__name__}: {exc}")
        traceback.print_exc()
        sys.exit(1)
