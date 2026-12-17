#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
UnifiedLOAD____HistorYfinanceMARKETS.py

CARGADOR ÚNICO, REANUDABLE E IDEMPOTENTE DEL HISTÓRICO DIARIO DE YAHOO FINANCE.

COMPORTAMIENTO POR DEFECTO
--------------------------
- Modo incremental.
- Sin parámetros procesa TODO el universo activo de yahoo_finance.instrument.
- Sincroniza yahoo_finance.instrument_master sin borrar datos.
- Si un instrumento ya tiene precios, vuelve LOOKBACK_DAYS hacia atrás desde
  MAX(price_date), corrige esas barras por UPSERT y añade las fechas nuevas.
- Si un instrumento todavía no tiene precios, descarga period="max" y deja
  completada su carga inicial. Por tanto, una sola ejecución puede terminar de
  cargar todo el universo seleccionado, aunque esté parcialmente cargado.
- Los errores quedan registrados y la siguiente ejecución vuelve a intentarlos.
- Usa un advisory lock de PostgreSQL para impedir dos cargas simultáneas.

MODOS
-----
1) incremental (predeterminado, recomendado):
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py

2) incremental de prueba, primeros 25 instrumentos pendientes/seleccionados:
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py --limit 25

3) incremental de símbolos concretos:
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py --symbols AMFN,GRML,ABVX

4) incremental de todo el universo EQUITY:
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py --symbols ALL --only-equity

5) reconstrucción completa DEL SUBSISTEMA HISTÓRICO y recarga del universo:
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py \
     --mode restore --confirm-restore RESTORE_HISTORY

   ATENCIÓN: restore vacía price_bar_daily, history_checkpoint, history_error y
   history_run, y después vuelve a descargar el histórico. No elimina
   yahoo_finance.instrument ni otras tablas de modelos, FX o informes.

6) reconstrucción completa solo de símbolos concretos:
   python src/python/UnifiedLOAD____HistorYfinanceMARKETS.py \
     --mode restore --confirm-restore RESTORE_HISTORY \
     --symbols AMFN,GRML,ABVX

PARÁMETROS CLI
--------------
--mode incremental|restore       Predeterminado: incremental.
--confirm-restore RESTORE_HISTORY Obligatorio para restore.
--symbols ALL|AAPL,MSFT,...       Predeterminado: ALL.
--limit N                         0=todos; predeterminado: 0.
--lookback-days N                 Solape incremental; predeterminado: 7.
--period max                      Periodo para instrumentos sin historia.
--workers N                       Descargas simultáneas; predeterminado: 1.
--batch-size N                    Tamaño de lote; predeterminado: 20.
--pause SEGUNDOS                  Pausa tras cada instrumento; predeterminado: 0.20.
--retries N                       Reintentos; predeterminado: 3.
--timeout SEGUNDOS                Timeout yfinance; predeterminado: 30.
--rate-limit-wait SEGUNDOS        Espera base ante rate limit; predeterminado: 300.
--repair                          Activa repair=True en yfinance.
--only-equity                     Limita a quote_type=EQUITY.

VARIABLES DE ENTORNO EQUIVALENTES
---------------------------------
YF_HISTORY_MODE, YF_HISTORY_SYMBOLS, YF_HISTORY_LIMIT,
YF_HISTORY_LOOKBACK_DAYS, YF_HISTORY_PERIOD, YF_HISTORY_WORKERS,
YF_HISTORY_BATCH_SIZE, YF_HISTORY_PAUSE, YF_HISTORY_RETRIES,
YF_HISTORY_TIMEOUT, YF_HISTORY_RATE_LIMIT_WAIT, YF_HISTORY_REPAIR,
YF_HISTORY_ONLY_EQUITY, YF_HISTORY_CONFIRM_RESTORE.

La CLI tiene prioridad sobre las variables de entorno. Las credenciales se leen
primero desde .env.credentials en el directorio actual.
"""

import argparse
import math
import os
import re
import sys
import time
import traceback
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, timedelta
from pathlib import Path

import pandas as pd
import psycopg
import yfinance as yf
from dotenv import load_dotenv
from psycopg.rows import dict_row

SCHEMA = "yahoo_finance"
SOURCE = "yfinance"
SCRIPT_NAME = Path(__file__).name
LOCK_KEY = 86420371
RESTORE_TOKEN = "RESTORE_HISTORY"


def env_bool(name, default=False):
    return os.getenv(name, "1" if default else "0").strip().lower() in {
        "1", "true", "yes", "si", "sí"
    }


def env_int(name, default):
    try:
        return int(os.getenv(name, str(default)))
    except ValueError as exc:
        raise ValueError(f"{name} debe ser entero") from exc


def env_float(name, default):
    try:
        return float(os.getenv(name, str(default)))
    except ValueError as exc:
        raise ValueError(f"{name} debe ser numérico") from exc


def parse_symbols(value):
    text = (value or "ALL").strip()
    if not text or text.upper() in {"ALL", "TODOS", "*"}:
        return None
    result = list(dict.fromkeys(s.strip().upper() for s in text.split(",") if s.strip()))
    if not result:
        raise ValueError("--symbols debe ser ALL o una lista separada por comas")
    return result


def build_parser():
    parser = argparse.ArgumentParser(
        description="Carga única, incremental por defecto, del histórico de Yahoo Finance.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--mode", choices=("incremental", "restore"),
                        default=os.getenv("YF_HISTORY_MODE", "incremental"))
    parser.add_argument("--confirm-restore",
                        default=os.getenv("YF_HISTORY_CONFIRM_RESTORE", ""))
    parser.add_argument("--symbols", default=os.getenv("YF_HISTORY_SYMBOLS", "ALL"))
    parser.add_argument("--limit", type=int, default=env_int("YF_HISTORY_LIMIT", 0))
    parser.add_argument("--lookback-days", type=int,
                        default=env_int("YF_HISTORY_LOOKBACK_DAYS", 7))
    parser.add_argument("--period", default=os.getenv("YF_HISTORY_PERIOD", "max"))
    parser.add_argument("--workers", type=int, default=env_int("YF_HISTORY_WORKERS", 1))
    parser.add_argument("--batch-size", type=int,
                        default=env_int("YF_HISTORY_BATCH_SIZE", 20))
    parser.add_argument("--pause", type=float, default=env_float("YF_HISTORY_PAUSE", 0.20))
    parser.add_argument("--retries", type=int, default=env_int("YF_HISTORY_RETRIES", 3))
    parser.add_argument("--timeout", type=float, default=env_float("YF_HISTORY_TIMEOUT", 30))
    parser.add_argument("--rate-limit-wait", type=float,
                        default=env_float("YF_HISTORY_RATE_LIMIT_WAIT", 300))
    parser.add_argument("--repair", action="store_true",
                        default=env_bool("YF_HISTORY_REPAIR", False))
    parser.add_argument("--only-equity", action="store_true",
                        default=env_bool("YF_HISTORY_ONLY_EQUITY", False))
    return parser


def validate_args(args):
    if args.limit < 0:
        raise ValueError("--limit no puede ser negativo")
    if args.lookback_days < 1:
        raise ValueError("--lookback-days debe ser >= 1")
    if args.workers < 1 or args.batch_size < 1:
        raise ValueError("--workers y --batch-size deben ser >= 1")
    if args.retries < 1 or args.timeout <= 0 or args.rate_limit_wait <= 0:
        raise ValueError("retries debe ser >= 1 y los tiempos deben ser > 0")
    if args.pause < 0:
        raise ValueError("--pause no puede ser negativo")
    args.batch_size = max(args.batch_size, args.workers)
    args.symbol_list = parse_symbols(args.symbols)
    if args.mode == "restore" and args.confirm_restore != RESTORE_TOKEN:
        raise RuntimeError(
            "El modo restore es destructivo. Repita con "
            "--confirm-restore RESTORE_HISTORY"
        )


def load_environment():
    env_path = Path.cwd() / ".env.credentials"
    load_dotenv(env_path if env_path.exists() else None)
    required = ("PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD")
    missing = [name for name in required if not os.getenv(name)]
    if missing:
        raise RuntimeError("Faltan variables PostgreSQL: " + ", ".join(missing))
    print(f"[OK] Entorno: base={os.environ['PGDATABASE']} usuario={os.environ['PGUSER']}")


def connect():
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

UPSERT_BAR = f"""
INSERT INTO {SCHEMA}.price_bar_daily (
 instrument_id, price_date, open, high, low, close, adj_close, volume,
 dividends, stock_splits, capital_gains, currency_code, source,
 first_history_run_id, last_history_run_id
) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
ON CONFLICT (instrument_id, price_date) DO UPDATE SET
 open=EXCLUDED.open, high=EXCLUDED.high, low=EXCLUDED.low,
 close=EXCLUDED.close, adj_close=EXCLUDED.adj_close,
 volume=EXCLUDED.volume, dividends=EXCLUDED.dividends,
 stock_splits=EXCLUDED.stock_splits, capital_gains=EXCLUDED.capital_gains,
 currency_code=COALESCE(EXCLUDED.currency_code,{SCHEMA}.price_bar_daily.currency_code),
 last_history_run_id=EXCLUDED.last_history_run_id,
 updated_at=CURRENT_TIMESTAMP
"""


def acquire_lock(conn):
    with conn.cursor() as cur:
        cur.execute("SELECT pg_try_advisory_lock(%s) AS locked", (LOCK_KEY,))
        locked = cur.fetchone()["locked"]
    if not locked:
        raise RuntimeError(
            "Ya hay otra carga histórica en ejecución. Espere a que termine antes de lanzar esta."
        )
    print(f"[OK] Advisory lock PostgreSQL adquirido: {LOCK_KEY}")


def prepare_model(conn, symbols):
    """
    Prepara las tablas auxiliares del cargador histórico.

    instrument_master YA es la tabla maestra del universo.
    Este cargador NO la reconstruye, NO la trunca y NO necesita
    ninguna tabla yahoo_finance.instrument.

    Si se indican --symbols, comprueba posteriormente que esos
    símbolos existan en instrument_master.
    """
    with conn.cursor() as cur:
        cur.execute(DDL)

    conn.commit()
    print("[OK] Modelo histórico preparado")
    print("[OK] instrument_master existente: se utiliza como universo maestro")


def restore_history(conn, symbols):
    with conn.cursor() as cur:
        if symbols:
            cur.execute(f"""
                SELECT instrument_id FROM {SCHEMA}.instrument_master
                WHERE UPPER(symbol)=ANY(%s)
            """, (symbols,))
            ids = [row["instrument_id"] for row in cur.fetchall()]
            if not ids:
                raise RuntimeError("Ningún símbolo seleccionado existe en instrument_master")
            cur.execute(f"DELETE FROM {SCHEMA}.history_error WHERE instrument_id=ANY(%s)", (ids,))
            cur.execute(f"DELETE FROM {SCHEMA}.history_checkpoint WHERE instrument_id=ANY(%s)", (ids,))
            cur.execute(f"DELETE FROM {SCHEMA}.price_bar_daily WHERE instrument_id=ANY(%s)", (ids,))
            print(f"[RESTORE] Histórico eliminado para {len(ids)} instrumentos seleccionados")
        else:
            cur.execute(f"TRUNCATE TABLE {SCHEMA}.history_error RESTART IDENTITY")
            cur.execute(f"TRUNCATE TABLE {SCHEMA}.history_checkpoint")
            cur.execute(f"TRUNCATE TABLE {SCHEMA}.price_bar_daily")
            cur.execute(f"TRUNCATE TABLE {SCHEMA}.history_run RESTART IDENTITY CASCADE")
            print("[RESTORE] Subsistema histórico completo vaciado")
    conn.commit()


def finite_value(value, integer=False):
    if value is None or pd.isna(value):
        return None
    try:
        if integer:
            return int(value)
        number = float(value)
        return number if math.isfinite(number) else None
    except (ValueError, TypeError, OverflowError):
        return None


def normalize(df):
    if df is None or df.empty:
        return []
    work = df.copy().reset_index()
    work.columns = [str(c).strip().lower().replace(" ", "_") for c in work.columns]
    date_col = "date" if "date" in work.columns else work.columns[0]
    positions = {column: index for index, column in enumerate(work.columns)}

    def field(row, name):
        pos = positions.get(name)
        return row[pos] if pos is not None else None

    bars = []
    dates = (pd.to_datetime(value, errors="coerce") for value in work[date_col])
    for row, parsed_date in zip(work.itertuples(index=False, name=None), dates):
        if pd.isna(parsed_date):
            continue
        bars.append((
            parsed_date.date(),
            finite_value(field(row, "open")),
            finite_value(field(row, "high")),
            finite_value(field(row, "low")),
            finite_value(field(row, "close")),
            finite_value(field(row, "adj_close")),
            finite_value(field(row, "volume"), integer=True),
            finite_value(field(row, "dividends")),
            finite_value(field(row, "stock_splits")),
            finite_value(field(row, "capital_gains")),
        ))
    return bars


def extract_valid_periods(exc):
    raw = getattr(exc, "valid_ranges", None)
    if isinstance(raw, (list, tuple, set)):
        values = [str(item).strip().lower() for item in raw]
    else:
        values = re.findall(r"\b(?:max|ytd|\d+d|\d+mo|\d+y)\b", str(raw or exc).lower())
    return list(dict.fromkeys(values))


def choose_fallback(requested, valid):
    order = ["max", "10y", "5y", "2y", "1y", "ytd", "6mo", "3mo", "1mo", "5d", "1d"]
    valid_set = set(valid)
    for candidate in order:
        if candidate in valid_set and candidate != requested:
            return candidate
    return next((candidate for candidate in valid if candidate != requested), None)


def download_period(symbol, period, args):
    current = period.strip().lower()
    tested = set()
    while current and current not in tested:
        tested.add(current)
        for attempt in range(1, args.retries + 1):
            try:
                print(f"    [DESCARGA INICIAL] {symbol}: period={current}, intento={attempt}/{args.retries}")
                df = yf.Ticker(symbol).history(
                    period=current, interval="1d", actions=True,
                    auto_adjust=False, back_adjust=False, repair=args.repair,
                    keepna=False, timeout=args.timeout, raise_errors=True,
                )
                return normalize(df), current
            except Exception as exc:
                if type(exc).__name__ == "YFInvalidPeriodError":
                    valid = extract_valid_periods(exc)
                    fallback = choose_fallback(current, valid)
                    if not fallback:
                        raise RuntimeError(
                            f"{symbol}: Yahoo rechazó period={current} sin alternativa utilizable"
                        ) from exc
                    print(f"    [FALLBACK] {symbol}: {current} -> {fallback}")
                    current = fallback
                    break
                retry_wait(exc, attempt, args)
        else:
            break
    raise RuntimeError(f"{symbol}: no se pudo descargar un periodo inicial")


def download_range(symbol, start, end, args):
    last_error = None
    for attempt in range(1, args.retries + 1):
        try:
            print(f"    [DESCARGA INCREMENTAL] {symbol}: {start} -> {end} (fin exclusivo)")
            df = yf.Ticker(symbol).history(
                start=start.isoformat(), end=end.isoformat(), interval="1d",
                actions=True, auto_adjust=False, back_adjust=False,
                repair=args.repair, keepna=False, timeout=args.timeout,
                raise_errors=True,
            )
            return normalize(df), "range"
        except Exception as exc:
            last_error = exc
            retry_wait(exc, attempt, args)
    raise last_error


def retry_wait(exc, attempt, args):
    name = type(exc).__name__
    limited = name == "YFRateLimitError" or "too many requests" in str(exc).lower()
    print(f"    [{'LÍMITE YAHOO' if limited else 'AVISO'}] {name}: {exc}")
    if attempt >= args.retries:
        raise exc
    wait = args.rate_limit_wait * (2 ** (attempt - 1)) if limited else max(1.0, args.pause) * attempt
    print(f"    [REINTENTO] Esperando {wait:.1f}s")
    time.sleep(wait)


def select_instruments(conn, args):
    where = ["m.is_active"]
    params = []
    if args.only_equity:
        where.append("m.quote_type='EQUITY'")
    if args.symbol_list:
        where.append("UPPER(m.symbol)=ANY(%s)")
        params.append(args.symbol_list)
    limit_sql = " LIMIT %s" if args.limit > 0 else ""
    if args.limit > 0:
        params.append(args.limit)
    sql = f"""
    SELECT m.instrument_id, m.symbol, m.currency_code,
           MIN(p.price_date) AS first_price_date,
           MAX(p.price_date) AS last_price_date,
           COUNT(p.price_date) AS stored_rows
    FROM {SCHEMA}.instrument_master m
    LEFT JOIN {SCHEMA}.price_bar_daily p USING(instrument_id)
    WHERE {' AND '.join(where)}
    GROUP BY m.instrument_id, m.symbol, m.currency_code
    ORDER BY m.instrument_id
    {limit_sql}
    """
    with conn.cursor() as cur:
        cur.execute(sql, tuple(params))
        instruments = cur.fetchall()
    if args.symbol_list:
        found = {row["symbol"].upper() for row in instruments}
        missing = sorted(set(args.symbol_list) - found)
        if missing:
            raise RuntimeError("Símbolos no encontrados o inactivos: " + ", ".join(missing))
    return instruments


def create_run(conn, args, count, end_date):
    load_type = "restore" if args.mode == "restore" else "incremental"
    with conn.cursor() as cur:
        cur.execute(f"""
        INSERT INTO {SCHEMA}.history_run
          (load_type, requested_period, requested_end, instruments_selected,
           script_name, yfinance_version, message)
        VALUES (%s,%s,%s,%s,%s,%s,%s)
        RETURNING history_run_id
        """, (
            load_type, args.period, end_date, count, SCRIPT_NAME, yf.__version__,
            f"symbols={','.join(args.symbol_list) if args.symbol_list else 'ALL'}; "
            f"lookback={args.lookback_days}",
        ))
        run_id = cur.fetchone()["history_run_id"]
    conn.commit()
    return run_id


def save_success(conn, run_id, instrument, bars):
    iid = instrument["instrument_id"]
    currency = instrument["currency_code"]
    params = [(iid, *bar, currency, SOURCE, run_id, run_id) for bar in bars]
    with conn.cursor() as cur:
        if params:
            cur.executemany(UPSERT_BAR, params)
        cur.execute(f"""
        SELECT MIN(price_date) AS first_date, MAX(price_date) AS last_date
        FROM {SCHEMA}.price_bar_daily WHERE instrument_id=%s
        """, (iid,))
        coverage = cur.fetchone()
        status = "completed" if coverage["last_date"] else "empty"
        cur.execute(f"""
        INSERT INTO {SCHEMA}.history_checkpoint
          (instrument_id,symbol,status,last_success_at,first_price_date,last_price_date,
           rows_received,attempts,last_history_run_id,last_error)
        VALUES (%s,%s,%s,CURRENT_TIMESTAMP,%s,%s,%s,1,%s,NULL)
        ON CONFLICT (instrument_id) DO UPDATE SET
          symbol=EXCLUDED.symbol, status=EXCLUDED.status,
          last_attempt_at=CURRENT_TIMESTAMP, last_success_at=CURRENT_TIMESTAMP,
          first_price_date=EXCLUDED.first_price_date,
          last_price_date=EXCLUDED.last_price_date,
          rows_received=EXCLUDED.rows_received,
          attempts={SCHEMA}.history_checkpoint.attempts+1,
          last_history_run_id=EXCLUDED.last_history_run_id, last_error=NULL
        """, (
            iid, instrument["symbol"], status, coverage["first_date"],
            coverage["last_date"], len(bars), run_id,
        ))
    conn.commit()


def save_error(conn, run_id, instrument, exc):
    conn.rollback()
    tb = traceback.format_exc()
    with conn.cursor() as cur:
        cur.execute(f"""
        INSERT INTO {SCHEMA}.history_error
          (history_run_id,instrument_id,symbol,error_type,error_message,traceback_text)
        VALUES (%s,%s,%s,%s,%s,%s)
        """, (
            run_id, instrument["instrument_id"], instrument["symbol"],
            type(exc).__name__, str(exc), tb,
        ))
        cur.execute(f"""
        INSERT INTO {SCHEMA}.history_checkpoint
          (instrument_id,symbol,status,attempts,last_history_run_id,last_error)
        VALUES (%s,%s,'error',1,%s,%s)
        ON CONFLICT (instrument_id) DO UPDATE SET
          status='error', last_attempt_at=CURRENT_TIMESTAMP,
          attempts={SCHEMA}.history_checkpoint.attempts+1,
          last_history_run_id=EXCLUDED.last_history_run_id,
          last_error=EXCLUDED.last_error
        """, (
            instrument["instrument_id"], instrument["symbol"], run_id, str(exc)[:4000]
        ))
    conn.commit()


def finish_run(conn, run_id, ok, empty, errors, rows):
    status = "completed" if errors == 0 else "completed_with_error"
    with conn.cursor() as cur:
        cur.execute(f"""
        UPDATE {SCHEMA}.history_run
        SET finished_at=CURRENT_TIMESTAMP, status=%s, instruments_ok=%s,
            instruments_empty=%s, instruments_error=%s, rows_upserted=%s
        WHERE history_run_id=%s
        """, (status, ok, empty, errors, rows, run_id))
    conn.commit()


def main():
    args = build_parser().parse_args()
    validate_args(args)
    load_environment()
    try:
        yf.config.debug.hide_exceptions = False
    except (AttributeError, TypeError):
        pass

    end_date = date.today() + timedelta(days=1)
    started = time.perf_counter()
    print("=" * 100)
    print("CARGADOR ÚNICO YAHOO FINANCE: INCREMENTAL POR DEFECTO")
    print("=" * 100)
    print(
        f"[CONFIG] mode={args.mode} symbols="
        f"{','.join(args.symbol_list) if args.symbol_list else 'ALL'} "
        f"limit={args.limit or 'ALL'} lookback={args.lookback_days} "
        f"workers={args.workers} batch={args.batch_size}"
    )

    with connect() as conn:
        acquire_lock(conn)
        prepare_model(conn, args.symbol_list)
        if args.mode == "restore":
            restore_history(conn, args.symbol_list)
        instruments = select_instruments(conn, args)
        run_id = create_run(conn, args, len(instruments), end_date)
        print(f"[RUN] history_run_id={run_id}; instrumentos={len(instruments)}")
        jobs = []
        for instrument in instruments:
            last_date = instrument["last_price_date"]
            if last_date is None:
                jobs.append((instrument, "initial", None))
            else:
                jobs.append((
                    instrument, "incremental",
                    last_date - timedelta(days=args.lookback_days)
                ))
        initial_count = sum(mode == "initial" for _, mode, _ in jobs)
        incremental_count = len(jobs) - initial_count
        print(f"[PLAN] iniciales={initial_count} incrementales={incremental_count}")

        ok = empty = errors = rows = processed = 0
        with ThreadPoolExecutor(max_workers=args.workers, thread_name_prefix="yf-unified") as pool:
            for offset in range(0, len(jobs), args.batch_size):
                batch = jobs[offset:offset + args.batch_size]
                print(f"\n[LOTE] {offset + 1}-{offset + len(batch)} de {len(jobs)}")
                futures = {}
                for instrument, mode, start in batch:
                    if mode == "initial":
                        future = pool.submit(download_period, instrument["symbol"], args.period, args)
                    else:
                        future = pool.submit(download_range, instrument["symbol"], start, end_date, args)
                    futures[future] = (instrument, mode, start, time.perf_counter())

                for future in as_completed(futures):
                    instrument, mode, start, submitted = futures[future]
                    processed += 1
                    symbol = instrument["symbol"]
                    print(
                        f"\n[{processed}/{len(jobs)}] {symbol} | mode={mode} "
                        f"| última={instrument['last_price_date']} | inicio={start or args.period}"
                    )
                    try:
                        bars, used = future.result()
                        save_success(conn, run_id, instrument, bars)
                        elapsed = time.perf_counter() - submitted
                        if bars:
                            ok += 1
                            rows += len(bars)
                            print(
                                f"    [OK] {len(bars):,} barras; "
                                f"{bars[0][0]} -> {bars[-1][0]}; método={used}; {elapsed:.2f}s"
                            )
                        else:
                            empty += 1
                            print(f"    [SIN NOVEDAD] 0 barras; {elapsed:.2f}s")
                    except Exception as exc:
                        errors += 1
                        print(f"    [ERROR] {type(exc).__name__}: {exc}")
                        save_error(conn, run_id, instrument, exc)
                    time.sleep(args.pause)

        finish_run(conn, run_id, ok, empty, errors, rows)
        print("\n" + "=" * 100)
        print(
            f"FIN run_id={run_id}: OK={ok} SIN_NOVEDAD={empty} ERRORES={errors} "
            f"BARRAS={rows:,} TIEMPO={time.perf_counter() - started:.1f}s"
        )
        print("=" * 100)
        if errors:
            sys.exit(2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n[INTERRUMPIDO] Puede relanzar el mismo comando; continuará incrementalmente.")
        sys.exit(130)
    except Exception as exc:
        print(f"\n[ERROR FATAL] {type(exc).__name__}: {exc}")
        traceback.print_exc()
        sys.exit(1)
