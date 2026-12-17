#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
h6_yfinance_history_incremental.py

Actualiza incrementalmente yahoo_finance.price_bar_daily.
Para cada instrumento comienza un día antes de su MAX(price_date), de modo que
corrige la última barra y descarga solamente fechas nuevas. No elimina datos.

Variables opcionales:
  YF_INCREMENTAL_SYMBOLS=... (por defecto: AMFN,GRML,ABVX,GPUS,ASST)
  YF_INCREMENTAL_LIMIT=0
  YF_INCREMENTAL_LOOKBACK_DAYS=7
  YF_INCREMENTAL_PAUSE=0.20
  YF_INCREMENTAL_RETRIES=3
  YF_INCREMENTAL_TIMEOUT=30
  YF_INCREMENTAL_REPAIR=0
  YF_INCREMENTAL_WORKERS=1
  YF_INCREMENTAL_BATCH_SIZE=20
  YF_INCREMENTAL_RATE_LIMIT_WAIT=300

Prueba:
  YF_INCREMENTAL_LIMIT=25 python src/python/h6_yfinance_history_incremental.py
Carga incremental solo de los cinco instrumentos:
  YF_INCREMENTAL_SYMBOLS=AMFN,GRML,ABVX,GPUS,ASST python src/python/IncrementalLOAD____HistorYfinanceMARKETS.py
"""

import os
import sys
import time
import math
import traceback
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, datetime, timedelta, timezone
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
    try: return int(os.getenv(name, str(default)))
    except ValueError: raise ValueError(f"{name} debe ser entero")

def env_float(name, default):
    try: return float(os.getenv(name, str(default)))
    except ValueError: raise ValueError(f"{name} debe ser numérico")

def env_bool(name, default=False):
    return os.getenv(name, "1" if default else "0").strip().lower() in {"1","true","yes","si","sí"}

def leer_simbolos(name):
    """Lee un filtro opcional de símbolos desde una variable de entorno.

    Comportamiento:
      - Variable no definida: utiliza TARGET_SYMBOLS por compatibilidad.
      - ALL, TODOS, * o cadena vacía: no filtra; procesa todos.
      - Lista separada por comas: procesa únicamente esos símbolos.
    """
    valor_env = os.getenv(name)

    if valor_env is None:
        return list(TARGET_SYMBOLS)

    valor_env = valor_env.strip()

    if not valor_env or valor_env.upper() in {"ALL", "TODOS", "*"}:
        return []

    symbols = [
        symbol.strip().upper()
        for symbol in valor_env.split(",")
        if symbol.strip()
    ]

    if not symbols:
        return []

    return list(dict.fromkeys(symbols))

def cargar_entorno():
    p = Path.cwd() / ".env.credentials"
    load_dotenv(p if p.exists() else None)
    faltan = [x for x in ("PGHOST","PGPORT","PGDATABASE","PGUSER","PGPASSWORD") if not os.getenv(x)]
    if faltan: raise RuntimeError("Faltan variables PostgreSQL: " + ", ".join(faltan))
    print(f"[OK] Entorno cargado; base={os.environ['PGDATABASE']} usuario={os.environ['PGUSER']}")

def conectar():
    return psycopg.connect(host=os.environ["PGHOST"], port=os.environ["PGPORT"],
        dbname=os.environ["PGDATABASE"], user=os.environ["PGUSER"],
        password=os.environ["PGPASSWORD"], autocommit=False, row_factory=dict_row)

def valor(v, entero=False):
    if v is None or pd.isna(v): return None
    try:
        if entero: return int(v)
        x = float(v); return x if math.isfinite(x) else None
    except (ValueError, TypeError, OverflowError): return None

def normalizar(df):
    if df is None or df.empty: return []
    df = df.copy().reset_index()
    df.columns = [str(c).strip().lower().replace(" ", "_") for c in df.columns]
    fecha_col = "date" if "date" in df.columns else df.columns[0]
    posiciones = {columna: indice for indice, columna in enumerate(df.columns)}
    fechas = (pd.to_datetime(fecha, errors="coerce") for fecha in df[fecha_col])

    def campo(fila, nombre):
        posicion = posiciones.get(nombre)
        return fila[posicion] if posicion is not None else None

    salida = []
    # itertuples evita crear una Series por cada barra del DataFrame.
    for r, d in zip(df.itertuples(index=False, name=None), fechas):
        if pd.isna(d): continue
        salida.append((d.date(), valor(campo(r, "open")), valor(campo(r, "high")),
            valor(campo(r, "low")), valor(campo(r, "close")), valor(campo(r, "adj_close")),
            valor(campo(r, "volume"), True), valor(campo(r, "dividends")),
            valor(campo(r, "stock_splits")), valor(campo(r, "capital_gains"))))
    return salida

def verificar_modelo(conn):
    necesarias = ["instrument_master","history_run","price_bar_daily","history_checkpoint","history_error"]
    with conn.cursor() as cur:
        cur.execute("""SELECT table_name FROM information_schema.tables
          WHERE table_schema=%s AND table_name=ANY(%s)""", (SCHEMA, necesarias))
        existentes = {r["table_name"] for r in cur.fetchall()}
    faltan = set(necesarias) - existentes
    if faltan:
        raise RuntimeError("Faltan tablas de la carga inicial: " + ", ".join(sorted(faltan)))

# ============================================================================
# INSERT HISTORICAL BARS - NON DESTRUCTIVE
# ============================================================================
# Inserta nuevas cotizaciones.
# Si instrument_id + price_date ya existen, conserva los datos originales.
# No ejecuta UPDATE ni DELETE.
# Compatible con cargas FULL e INCREMENTAL.
# ============================================================================

UPSERT = f"""
INSERT INTO {SCHEMA}.price_bar_daily (
 instrument_id, price_date, open, high, low, close, adj_close, volume,
 dividends, stock_splits, capital_gains, currency_code, source,
 first_history_run_id, last_history_run_id
) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
ON CONFLICT (instrument_id, price_date) DO NOTHING
"""

def descargar(symbol, start, end, retries, pause, timeout, repair, rate_limit_wait):
    ultimo = None
    for intento in range(1, retries + 1):
        try:
            print(f"    [DESCARGA] {symbol}: {start} -> {end} (fin exclusivo)")
            df = yf.Ticker(symbol).history(start=start.isoformat(), end=end.isoformat(),
                interval="1d", actions=True, auto_adjust=False, back_adjust=False,
                repair=repair, keepna=False, timeout=timeout, raise_errors=True)
            return normalizar(df)
        except Exception as exc:
            ultimo = exc
            es_limite = (
                type(exc).__name__ == "YFRateLimitError"
                or "too many requests" in str(exc).lower()
            )
            etiqueta = "LÍMITE YAHOO" if es_limite else "AVISO"
            print(
                f"    [{etiqueta}] intento {intento}/{retries}: "
                f"{type(exc).__name__}: {exc}"
            )
            if intento < retries:
                if es_limite:
                    espera = rate_limit_wait * (2 ** (intento - 1))
                    print(
                        f"    [LÍMITE YAHOO] Esperando {espera:.0f}s "
                        "antes de reintentar"
                    )
                else:
                    espera = max(1.0, pause) * intento
                    print(f"    [REINTENTO] Esperando {espera:.1f}s antes de reintentar")
                time.sleep(espera)
            elif es_limite:
                print(
                    f"    [LÍMITE YAHOO] Reintentos agotados "
                    f"({retries}); se registrará el error de {symbol}"
                )
    raise ultimo

def main():
    cargar_entorno()
    limit = env_int("YF_INCREMENTAL_LIMIT", 0)
    lookback = max(1, env_int("YF_INCREMENTAL_LOOKBACK_DAYS", 7))
    pause = env_float("YF_INCREMENTAL_PAUSE", 0.20)
    retries = env_int("YF_INCREMENTAL_RETRIES", 3)
    timeout = env_float("YF_INCREMENTAL_TIMEOUT", 30)
    repair = env_bool("YF_INCREMENTAL_REPAIR", False)
    rate_limit_wait = max(1.0, env_float("YF_INCREMENTAL_RATE_LIMIT_WAIT", 300))
    # Yahoo puede limitar las peticiones simultáneas; se puede aumentar
    # explícitamente tras confirmar que la cuenta/IP tolera más concurrencia.
    workers = max(1, env_int("YF_INCREMENTAL_WORKERS", 1))
    batch_size = max(workers, env_int("YF_INCREMENTAL_BATCH_SIZE", 20))
    symbols = leer_simbolos("YF_INCREMENTAL_SYMBOLS")
    end = date.today() + timedelta(days=1)  # yfinance trata end como exclusivo

    inicio_total = time.perf_counter()
    print("="*100); print("H6 - CARGA INCREMENTAL DEL HISTÓRICO DIARIO"); print("="*100)
    print(
        f"[CONFIG] limit={limit or 'TODOS'} lookback={lookback} "
        f"symbols={','.join(symbols) if symbols else 'TODOS'} "
        f"end_exclusivo={end} workers={workers} batch_size={batch_size} "
        f"espera_limite={rate_limit_wait:.0f}s"
    )
    print("[INFO] Descargas Yahoo con concurrencia controlada; escrituras PostgreSQL secuenciales")

    with conectar() as conn:
        verificar_modelo(conn)
        sql = f"""SELECT m.instrument_id,m.symbol,m.currency_code,
          MAX(p.price_date) AS last_price_date
          FROM {SCHEMA}.instrument_master m
          LEFT JOIN {SCHEMA}.price_bar_daily p USING(instrument_id)
          WHERE m.is_active""" + (" AND UPPER(m.symbol) = ANY(%s)" if symbols else "") + """
          GROUP BY m.instrument_id,m.symbol,m.currency_code
          ORDER BY m.instrument_id""" + (" LIMIT %s" if limit > 0 else "")
        params = []
        if symbols:
            params.append(symbols)
        if limit > 0:
            params.append(limit)
        with conn.cursor() as cur:
            cur.execute(sql, tuple(params))
            instrumentos = cur.fetchall()
            if symbols:
                encontrados = {i["symbol"].upper() for i in instrumentos}
                faltantes = sorted(set(symbols) - encontrados)
                if faltantes:
                    raise RuntimeError(
                        "Símbolos no encontrados o inactivos en instrument_master: "
                        + ", ".join(faltantes)
                    )
            cur.execute(f"""INSERT INTO {SCHEMA}.history_run
              (load_type,requested_end,instruments_selected,script_name,yfinance_version)
              VALUES ('incremental',%s,%s,%s,%s) RETURNING history_run_id""",
              (end, len(instrumentos), SCRIPT_NAME, yf.__version__))
            run_id = cur.fetchone()["history_run_id"]
        conn.commit()

        ok = vacios = errores = total = 0
        pendientes = []
        for n, inst in enumerate(instrumentos, 1):
            last = inst["last_price_date"]
            if last is None:
                print(
                    f"\n[{n}/{len(instrumentos)}] {inst['symbol']}: SIN HISTÓRICO, "
                    "se omite; ejecutar carga inicial"
                )
                vacios += 1; continue
            start = last - timedelta(days=lookback)
            pendientes.append((n, inst, start))

        procesados = vacios
        with ThreadPoolExecutor(max_workers=workers, thread_name_prefix="yf-incremental") as pool:
            for inicio in range(0, len(pendientes), batch_size):
                lote = pendientes[inicio:inicio + batch_size]
                print(
                    f"\n[LOTE] {len(lote)} instrumentos con histórico; "
                    f"descargas simultáneas máximas={workers}"
                )
                futuros = {}
                for n, inst, start in lote:
                    futuro = pool.submit(
                        descargar, inst["symbol"], start, end,
                        retries, pause, timeout, repair, rate_limit_wait
                    )
                    futuros[futuro] = (n, inst, start, time.perf_counter())

                for futuro in as_completed(futuros):
                    n, inst, start, enviado_en = futuros[futuro]
                    iid, symbol, currency = (
                        inst["instrument_id"], inst["symbol"], inst["currency_code"]
                    )
                    last = inst["last_price_date"]
                    procesados += 1
                    print(
                        f"\n[{procesados}/{len(instrumentos)}] {symbol} | "
                        f"última={last} | inicio={start}"
                    )
                    try:
                        barras = futuro.result()
                        duracion = time.perf_counter() - enviado_en
                        params = [(iid,*b,currency,SOURCE,run_id,run_id) for b in barras]
                        with conn.cursor() as cur:
                            if params: cur.executemany(UPSERT, params)
                            cur.execute(f"""UPDATE {SCHEMA}.history_checkpoint SET
                              status=%s,last_attempt_at=CURRENT_TIMESTAMP,last_success_at=CURRENT_TIMESTAMP,
                              last_price_date=GREATEST(COALESCE(last_price_date,%s),%s),
                              rows_received=%s,attempts=attempts+1,last_history_run_id=%s,last_error=NULL
                              WHERE instrument_id=%s""",
                              ("completed" if barras else "empty", last,
                               barras[-1][0] if barras else last, len(barras), run_id, iid))
                        conn.commit()
                        if barras:
                            ok += 1; total += len(barras)
                            print(
                                f"    [OK] {len(barras)} barras recibidas/actualizadas "
                                f"| tiempo={duracion:.2f}s"
                            )
                        else:
                            vacios += 1
                            print(f"    [SIN NOVEDAD] No se recibieron barras | tiempo={duracion:.2f}s")
                    except Exception as exc:
                        conn.rollback(); errores += 1; tb = traceback.format_exc()
                        print(
                            f"    [ERROR] {type(exc).__name__}: {exc} "
                            f"| tiempo={time.perf_counter() - enviado_en:.2f}s"
                        )
                        with conn.cursor() as cur:
                            cur.execute(f"""INSERT INTO {SCHEMA}.history_error
                              (history_run_id,instrument_id,symbol,error_type,error_message,traceback_text)
                              VALUES(%s,%s,%s,%s,%s,%s)""",
                              (run_id,iid,symbol,type(exc).__name__,str(exc),tb))
                            cur.execute(f"""UPDATE {SCHEMA}.history_checkpoint SET status='error',
                              last_attempt_at=CURRENT_TIMESTAMP,attempts=attempts+1,
                              last_history_run_id=%s,last_error=%s WHERE instrument_id=%s""",
                              (run_id,str(exc)[:4000],iid))
                        conn.commit()
                    time.sleep(pause)

        status = "completed" if errores == 0 else "completed_with_error"
        with conn.cursor() as cur:
            cur.execute(f"""UPDATE {SCHEMA}.history_run SET finished_at=CURRENT_TIMESTAMP,
              status=%s,instruments_ok=%s,instruments_empty=%s,instruments_error=%s,
              rows_upserted=%s,message=%s WHERE history_run_id=%s""",
              (status,ok,vacios,errores,total,
               f"Procesados {len(instrumentos)} instrumentos; "
               f"símbolos={','.join(symbols) if symbols else 'TODOS'}",run_id))
        conn.commit()
        print("\n"+"="*100)
        print(
            f"FIN run_id={run_id}: OK={ok} SIN_NOVEDAD/OMITIDOS={vacios} "
            f"ERRORES={errores} BARRAS={total:,} TIEMPO={time.perf_counter() - inicio_total:.1f}s"
        )
        print("="*100)

if __name__ == "__main__":
    try: main()
    except KeyboardInterrupt:
        print("\n[INTERRUMPIDO] La siguiente ejecución continuará sin borrar datos"); sys.exit(130)
    except Exception as exc:
        print(f"\n[ERROR FATAL] {type(exc).__name__}: {exc}"); traceback.print_exc(); sys.exit(1)
