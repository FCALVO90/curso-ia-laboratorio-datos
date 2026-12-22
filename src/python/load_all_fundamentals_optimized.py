#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Ingesta incremental de fundamentals de Yahoo Finance en PostgreSQL.

Modelo completamente relacional:
- No crea ni escribe columnas JSON/JSONB.
- Los estados financieros se almacenan como hechos métricos.
- Cada endpoint tabular se convierte en entidades relacionadas.
- Cada hoja escalar se guarda tipada en fundamental_value.
- Las listas y diccionarios anidados generan entidades hijas recursivas.
"""

import math
import os
import random
import time
import traceback
import uuid
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, datetime, timezone
from pathlib import Path

import pandas as pd
import numpy as np
import psycopg
import yfinance as yf
from dotenv import load_dotenv
from psycopg.rows import dict_row

SCHEMA = "yahoo_finance"
ROOT = Path(__file__).resolve().parents[2]
ENV = ROOT / ".env.credentials"
LOG = ROOT / "salidas" / "logs" / "fundamentals_load.log"
LOG.parent.mkdir(parents=True, exist_ok=True)


def log(message):
    line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {message}"
    print(line, flush=True)
    with LOG.open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")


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


def env_bool(name, default=False):
    value = os.getenv(name, "1" if default else "0")
    return value.strip().lower() in {"1", "true", "yes", "si", "sí"}


def first_env(*names, default=None):
    for name in names:
        value = os.getenv(name)
        if value not in (None, ""):
            return value
    return default


def connect():
    kwargs = {
        "host": first_env("PGHOST", "POSTGRES_HOST", "DB_HOST", default="localhost"),
        "port": int(first_env("PGPORT", "POSTGRES_PORT", "DB_PORT", default="5432")),
        "dbname": first_env("PGDATABASE", "POSTGRES_DB", "DB_NAME", default="curso_ia"),
        "user": first_env("PGUSER", "POSTGRES_USER", "DB_USER", default=os.getenv("USER")),
        "password": first_env("PGPASSWORD", "POSTGRES_PASSWORD", "DB_PASSWORD"),
        "connect_timeout": 15,
    }
    if not kwargs["password"]:
        kwargs.pop("password")
    return psycopg.connect(**kwargs, row_factory=dict_row)


def config():
    raw_symbols = os.getenv("YF_FUNDAMENTALS_SYMBOLS", "").strip()
    symbols = None if raw_symbols.upper() in {"", "ALL", "TODOS", "*"} else sorted(
        {item.strip().upper() for item in raw_symbols.split(",") if item.strip()}
    )
    return {
        "limit": env_int("YF_FUNDAMENTALS_LIMIT", 5),
        "workers": max(1, env_int("YF_FUNDAMENTALS_WORKERS", 4)),
        "batch": max(1, env_int("YF_FUNDAMENTALS_BATCH_SIZE", 24)),
        "resume": env_bool("YF_FUNDAMENTALS_RESUME", True),
        "equity": env_bool("YF_FUNDAMENTALS_ONLY_EQUITY", True),
        "currency": os.getenv("YF_FUNDAMENTALS_CURRENCY", "").strip().upper(),
        "fin_currency": os.getenv("YF_FUNDAMENTALS_FIN_CURRENCY", "").strip().upper(),
        "symbols": symbols,
        "retries": max(1, env_int("YF_FUNDAMENTALS_RETRIES", 3)),
        "pause": max(0.0, env_float("YF_FUNDAMENTALS_PAUSE", 0.10)),
        "rate_wait": max(1, env_int("YF_FUNDAMENTALS_RATE_WAIT", 60)),
        "earnings_dates": max(1, env_int("YF_FUNDAMENTALS_EARNINGS_DATES", 12)),
        "news": env_bool("YF_FUNDAMENTALS_INCLUDE_NEWS", False),
        "options": env_bool("YF_FUNDAMENTALS_INCLUDE_OPTIONS", False),
        "verbose_endpoints": env_bool("YF_FUNDAMENTALS_VERBOSE_ENDPOINTS", False),
        "adaptive": env_bool("YF_FUNDAMENTALS_ADAPTIVE", True),
        "adaptive_floor": max(1, env_int("YF_FUNDAMENTALS_ADAPTIVE_FLOOR", 2)),
    }


DDL = f"""
CREATE SCHEMA IF NOT EXISTS {SCHEMA};

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_run(
    run_id bigserial PRIMARY KEY,
    started_at timestamptz NOT NULL DEFAULT now(),
    finished_at timestamptz,
    status varchar(30) NOT NULL DEFAULT 'RUNNING',
    script_name text NOT NULL,
    limit_rows integer NOT NULL,
    workers integer NOT NULL,
    batch_size integer NOT NULL,
    resume boolean NOT NULL,
    only_equity boolean NOT NULL,
    currency_filter varchar(16),
    financial_currency_filter varchar(16),
    symbols_filter text,
    retries integer NOT NULL,
    pause_seconds double precision NOT NULL,
    rate_wait_seconds integer NOT NULL,
    earnings_dates_limit integer NOT NULL,
    include_news boolean NOT NULL,
    include_options boolean NOT NULL,
    selected bigint NOT NULL DEFAULT 0,
    ok bigint NOT NULL DEFAULT 0,
    empty bigint NOT NULL DEFAULT 0,
    errors bigint NOT NULL DEFAULT 0,
    rows_written bigint NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_checkpoint(
    instrument_id bigint PRIMARY KEY REFERENCES {SCHEMA}.instrument_master(instrument_id) ON DELETE CASCADE,
    symbol varchar(64) NOT NULL,
    status varchar(20) NOT NULL,
    attempts integer NOT NULL DEFAULT 0,
    last_run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    last_attempt_at timestamptz NOT NULL DEFAULT now(),
    last_success_at timestamptz,
    datasets_ok integer NOT NULL DEFAULT 0,
    rows_written bigint NOT NULL DEFAULT 0,
    last_error text
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_error(
    error_id bigserial PRIMARY KEY,
    run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    instrument_id bigint REFERENCES {SCHEMA}.instrument_master(instrument_id),
    symbol varchar(64),
    endpoint varchar(100),
    error_type text,
    error_message text,
    traceback_text text,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_snapshot(
    instrument_id bigint NOT NULL REFERENCES {SCHEMA}.instrument_master(instrument_id),
    snapshot_date date NOT NULL,
    symbol varchar(64) NOT NULL,
    currency_code varchar(16),
    financial_currency_code varchar(16),
    sector text,
    industry text,
    country text,
    full_time_employees bigint,
    market_cap numeric,
    enterprise_value numeric,
    trailing_pe double precision,
    forward_pe double precision,
    price_to_book double precision,
    beta double precision,
    dividend_yield double precision,
    total_cash numeric,
    total_debt numeric,
    total_revenue numeric,
    ebitda numeric,
    free_cashflow numeric,
    operating_cashflow numeric,
    target_low_price double precision,
    target_mean_price double precision,
    target_high_price double precision,
    recommendation_mean double precision,
    recommendation_key text,
    analyst_opinions integer,
    run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    extracted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY(instrument_id, snapshot_date)
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.financial_statement_fact(
    instrument_id bigint NOT NULL REFERENCES {SCHEMA}.instrument_master(instrument_id),
    statement_type varchar(30) NOT NULL,
    frequency varchar(20) NOT NULL,
    report_date date NOT NULL,
    metric_name text NOT NULL,
    metric_value numeric,
    currency_code varchar(16),
    run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    extracted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY(instrument_id, statement_type, frequency, report_date, metric_name)
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_entity(
    entity_id uuid PRIMARY KEY,
    instrument_id bigint NOT NULL REFERENCES {SCHEMA}.instrument_master(instrument_id) ON DELETE CASCADE,
    endpoint varchar(100) NOT NULL,
    parent_entity_id uuid REFERENCES {SCHEMA}.fundamental_entity(entity_id) ON DELETE CASCADE,
    entity_path text NOT NULL,
    entity_key text NOT NULL,
    ordinal integer,
    event_time timestamptz,
    run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    extracted_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(instrument_id, endpoint, entity_path)
);

CREATE TABLE IF NOT EXISTS {SCHEMA}.fundamental_value(
    entity_id uuid NOT NULL REFERENCES {SCHEMA}.fundamental_entity(entity_id) ON DELETE CASCADE,
    field_name text NOT NULL,
    value_type varchar(20) NOT NULL CHECK(value_type IN ('text','integer','numeric','boolean','date','timestamp','null')),
    value_text text,
    value_integer bigint,
    value_numeric numeric,
    value_boolean boolean,
    value_date date,
    value_timestamp timestamptz,
    run_id bigint REFERENCES {SCHEMA}.fundamental_run(run_id),
    extracted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY(entity_id, field_name),
    CHECK (num_nonnulls(value_text,value_integer,value_numeric,value_boolean,value_date,value_timestamp) <= 1)
);

CREATE INDEX IF NOT EXISTS idx_fsf_metric_date
ON {SCHEMA}.financial_statement_fact(metric_name, report_date);
CREATE INDEX IF NOT EXISTS idx_fe_endpoint_instrument
ON {SCHEMA}.fundamental_entity(endpoint, instrument_id);
CREATE INDEX IF NOT EXISTS idx_fe_parent
ON {SCHEMA}.fundamental_entity(parent_entity_id);
CREATE INDEX IF NOT EXISTS idx_fv_field
ON {SCHEMA}.fundamental_value(field_name, value_type);
"""

# Migración explícita: elimina los contenedores JSON del modelo anterior.
MIGRATION = f"""
ALTER TABLE IF EXISTS {SCHEMA}.fundamental_run DROP COLUMN IF EXISTS config;
ALTER TABLE IF EXISTS {SCHEMA}.fundamental_snapshot DROP COLUMN IF EXISTS raw_info;
DROP TABLE IF EXISTS {SCHEMA}.fundamental_dataset_row CASCADE;
"""


def scalar(value):
    if value is None:
        return None
    if isinstance(value, pd.Timestamp):
        return value.to_pydatetime()
    if isinstance(value, (datetime, date, str, bool, int, float)):
        if isinstance(value, float) and (math.isnan(value) or math.isinf(value)):
            return None
        return value
    if hasattr(value, "item"):
        try:
            return scalar(value.item())
        except Exception:
            pass
    try:
        if pd.isna(value):
            return None
    except Exception:
        pass
    return str(value)


def numeric(value, integer=False):
    try:
        if value is None or pd.isna(value):
            return None
        return int(value) if integer else float(value)
    except Exception:
        return None


def value_columns(value):
    value = scalar(value)
    result = {"type": "null", "text": None, "integer": None, "numeric": None,
              "boolean": None, "date": None, "timestamp": None}
    if value is None:
        return result
    if isinstance(value, bool):
        result.update(type="boolean", boolean=value)
    elif isinstance(value, int):
        result.update(type="integer", integer=value)
    elif isinstance(value, float):
        result.update(type="numeric", numeric=value)
    elif isinstance(value, datetime):
        if value.tzinfo is None:
            value = value.replace(tzinfo=timezone.utc)
        result.update(type="timestamp", timestamp=value)
    elif isinstance(value, date):
        result.update(type="date", date=value)
    else:
        result.update(type="text", text=str(value))
    return result


def normalise(value):
    if isinstance(value, pd.DataFrame):
        if value.empty:
            return []
        frame = value.copy()
        frame.index.name = frame.index.name or "index"
        return frame.reset_index().to_dict("records")
    if isinstance(value, pd.Series):
        return value.rename("value").reset_index().to_dict("records")
    if isinstance(value, pd.Index):
        return value.tolist()
    if isinstance(value, tuple):
        return list(value)
    if isinstance(value, set):
        return sorted(value, key=str)
    return value


def detect_event_time(mapping):
    if not isinstance(mapping, dict):
        return None
    for key in ("date", "Date", "Earnings Date", "startdatetime", "epochGradeDate", "filingDate", "reportDate"):
        value = mapping.get(key)
        if value in (None, ""):
            continue
        try:
            stamp = pd.Timestamp(value)
            if stamp.tzinfo is None:
                stamp = stamp.tz_localize("UTC")
            return stamp.to_pydatetime()
        except Exception:
            continue
    return None


def stable_entity_id(instrument_id, endpoint, path):
    return uuid.uuid5(uuid.NAMESPACE_URL, f"{instrument_id}|{endpoint}|{path}")


def flatten_tree(instrument_id, endpoint, value, run_id):
    """Devuelve entidades y valores escalares; nunca serializa objetos ni listas."""
    entities, values = [], []

    def visit(node, path, key, parent_id=None, ordinal=None):
        node = normalise(node)
        entity_id = stable_entity_id(instrument_id, endpoint, path)
        event_time = detect_event_time(node)
        entities.append((entity_id, instrument_id, endpoint, parent_id, path, str(key), ordinal, event_time, run_id))

        if isinstance(node, dict):
            for field, child in node.items():
                child = normalise(child)
                child_path = f"{path}.{field}"
                if isinstance(child, dict):
                    visit(child, child_path, field, entity_id)
                elif isinstance(child, list):
                    list_id = stable_entity_id(instrument_id, endpoint, child_path)
                    entities.append((list_id, instrument_id, endpoint, entity_id, child_path, str(field), None, None, run_id))
                    for index, item in enumerate(child):
                        item_path = f"{child_path}[{index}]"
                        if isinstance(normalise(item), (dict, list)):
                            visit(item, item_path, index, list_id, index)
                        else:
                            leaf_id = stable_entity_id(instrument_id, endpoint, item_path)
                            entities.append((leaf_id, instrument_id, endpoint, list_id, item_path, str(index), index, None, run_id))
                            add_value(leaf_id, "value", item)
                else:
                    add_value(entity_id, str(field), child)
        elif isinstance(node, list):
            for index, item in enumerate(node):
                item_path = f"{path}[{index}]"
                if isinstance(normalise(item), (dict, list)):
                    visit(item, item_path, index, entity_id, index)
                else:
                    leaf_id = stable_entity_id(instrument_id, endpoint, item_path)
                    entities.append((leaf_id, instrument_id, endpoint, entity_id, item_path, str(index), index, None, run_id))
                    add_value(leaf_id, "value", item)
        else:
            add_value(entity_id, "value", node)

    def add_value(entity_id, field_name, raw):
        typed = value_columns(raw)
        values.append((entity_id, field_name, typed["type"], typed["text"], typed["integer"],
                       typed["numeric"], typed["boolean"], typed["date"], typed["timestamp"], run_id))

    visit(value, endpoint, endpoint)
    return entities, values


class AdaptiveGate:
    """Coordinador global conservador para evitar que todos los workers reintenten a la vez."""
    def __init__(self, cfg):
        self.enabled = cfg["adaptive"]
        self.floor = min(cfg["adaptive_floor"], cfg["workers"])
        self.ceiling = cfg["workers"]
        self.limit = self.ceiling
        self.active = 0
        self.cooldown_until = 0.0
        self.successes = 0
        self.rate_limits = 0
        self.cv = threading.Condition()
    def enter(self):
        if not self.enabled:
            return
        with self.cv:
            while True:
                now = time.monotonic()
                wait = max(0.0, self.cooldown_until - now)
                if wait <= 0 and self.active < self.limit:
                    self.active += 1
                    return
                self.cv.wait(timeout=max(0.05, wait))
    def leave(self):
        if not self.enabled:
            return
        with self.cv:
            self.active = max(0, self.active - 1)
            self.cv.notify_all()
    def success(self):
        if not self.enabled:
            return
        with self.cv:
            self.successes += 1
            # Recuperación lenta: un worker cada 40 endpoints correctos.
            if self.limit < self.ceiling and self.successes % 40 == 0:
                self.limit += 1
                log(f"[ADAPTIVE] recuperación de concurrencia -> {self.limit}/{self.ceiling}")
                self.cv.notify_all()
    def rate_limited(self, wait):
        if not self.enabled:
            return
        with self.cv:
            self.rate_limits += 1
            old = self.limit
            self.limit = max(self.floor, self.limit - 1)
            self.cooldown_until = max(self.cooldown_until, time.monotonic() + wait)
            log(f"[RATE-LIMIT] pausa global={wait:.1f}s concurrencia={old}->{self.limit} eventos429={self.rate_limits}")
            self.cv.notify_all()
GATE = None

def call(symbol, name, function, cfg, errors):
    for attempt in range(1, cfg["retries"] + 1):
        entered = False
        try:
            if GATE is not None:
                GATE.enter(); entered = True
            result = function()
            if GATE is not None:
                GATE.success()
            return result
        except Exception as exc:
            errors.append((name, type(exc).__name__, str(exc), traceback.format_exc()))
            text = str(exc).lower()
            is_rate = any(mark in text for mark in ("429", "too many", "rate limit"))
            if entered and GATE is not None:
                GATE.leave(); entered = False
            if is_rate and GATE is not None:
                GATE.rate_limited(cfg["rate_wait"])
            if attempt < cfg["retries"]:
                wait = cfg["rate_wait"] if is_rate else min(2 ** attempt, 10)
                log(f"[RETRY] {symbol}/{name} espera={wait}s")
                time.sleep(wait + random.random())
            else:
                log(f"[WARN] {symbol}/{name}: {type(exc).__name__}: {str(exc)[:160]}")
        finally:
            if entered and GATE is not None:
                GATE.leave()
    return None


def download(instrument, cfg):
    symbol = instrument["symbol"]
    ticker = yf.Ticker(symbol)
    errors, output = [], {}
    started = time.perf_counter()
    endpoints = {
        "info": ticker.get_info,
        "income_annual": lambda: ticker.get_income_stmt(freq="yearly"),
        "income_quarterly": lambda: ticker.get_income_stmt(freq="quarterly"),
        "balance_annual": lambda: ticker.get_balance_sheet(freq="yearly"),
        "balance_quarterly": lambda: ticker.get_balance_sheet(freq="quarterly"),
        "cashflow_annual": lambda: ticker.get_cash_flow(freq="yearly"),
        "cashflow_quarterly": lambda: ticker.get_cash_flow(freq="quarterly"),
        "analyst_price_targets": ticker.get_analyst_price_targets,
        "earnings_estimate": ticker.get_earnings_estimate,
        "revenue_estimate": ticker.get_revenue_estimate,
        "earnings_history": ticker.get_earnings_history,
        "earnings_dates": lambda: ticker.get_earnings_dates(limit=cfg["earnings_dates"]),
        "eps_trend": ticker.get_eps_trend,
        "eps_revisions": ticker.get_eps_revisions,
        "growth_estimates": ticker.get_growth_estimates,
        "recommendations": ticker.get_recommendations,
        "upgrades_downgrades": ticker.get_upgrades_downgrades,
        "major_holders": ticker.get_major_holders,
        "institutional_holders": ticker.get_institutional_holders,
        "mutualfund_holders": ticker.get_mutualfund_holders,
        "insider_purchases": ticker.get_insider_purchases,
        "insider_transactions": ticker.get_insider_transactions,
        "insider_roster_holders": ticker.get_insider_roster_holders,
        "calendar": ticker.get_calendar,
        "sustainability": ticker.get_sustainability,
        "sec_filings": ticker.get_sec_filings,
    }
    if cfg["news"]:
        endpoints["news"] = lambda: ticker.get_news(count=20)
    if cfg["options"]:
        endpoints["option_expirations"] = lambda: ticker.options

    log(f"[DESCARGA] {symbol} instrument_id={instrument['instrument_id']} endpoints={len(endpoints)}")
    for index, (name, function) in enumerate(endpoints.items(), 1):
        if cfg["verbose_endpoints"]:
            log(f"  [{index:02d}/{len(endpoints):02d}] {symbol} -> {name}")
        output[name] = call(symbol, name, function, cfg, errors)
        if cfg["pause"]:
            time.sleep(cfg["pause"] + random.random() * 0.15)
    return instrument, output, errors, time.perf_counter() - started

def normalize_timestamp_for_postgresql(value):
    """
    Convierte fechas procedentes de pandas, NumPy y Yahoo Finance
    a datetime.datetime nativo, compatible con psycopg/PostgreSQL.

    Devuelve None para valores vacíos, inválidos o fuera de rango.
    """
    if value is None:
        return None

    try:
        # NaT, NaN y otros valores nulos de pandas/NumPy
        if pd.isna(value):
            return None
    except (TypeError, ValueError):
        pass

    try:
        # pandas.Timestamp
        if isinstance(value, pd.Timestamp):
            value = value.to_pydatetime(warn=False)

        # numpy.datetime64 y otros tipos reconocibles por pandas
        elif isinstance(value, np.datetime64):
            value = pd.Timestamp(value).to_pydatetime(warn=False)

        # Texto o cualquier otro valor temporal
        elif not isinstance(value, (datetime, date)):
            value = pd.to_datetime(value, errors="coerce")

            if pd.isna(value):
                return None

            if isinstance(value, pd.Timestamp):
                value = value.to_pydatetime(warn=False)

        # Una fecha sin hora se convierte en datetime a medianoche
        if isinstance(value, date) and not isinstance(value, datetime):
            value = datetime.combine(value, datetime.min.time())

        if not isinstance(value, datetime):
            return None

        # Fuerza microsegundos a int nativo de Python.
        # Evita numpy.int64 u otros escalares incompatibles.
        value = value.replace(microsecond=int(value.microsecond))

        return value

    except (
        TypeError,
        ValueError,
        OverflowError,
        OSError,
        pd.errors.OutOfBoundsDatetime,
    ):
        return None


def save(conn, result, run_id):
    instrument, data, errors, seconds = result
    iid, symbol = instrument["instrument_id"], instrument["symbol"]
    info = data.get("info") if isinstance(data.get("info"), dict) else {}
    written = datasets = 0
    statement_map = {
        "income_annual": ("income_statement", "annual"),
        "income_quarterly": ("income_statement", "quarterly"),
        "balance_annual": ("balance_sheet", "annual"),
        "balance_quarterly": ("balance_sheet", "quarterly"),
        "cashflow_annual": ("cash_flow", "annual"),
        "cashflow_quarterly": ("cash_flow", "quarterly"),
    }

    with conn.cursor() as cur:
        if info:
            columns = (
                "instrument_id,snapshot_date,symbol,currency_code,financial_currency_code,sector,industry,country,"
                "full_time_employees,market_cap,enterprise_value,trailing_pe,forward_pe,price_to_book,beta,"
                "dividend_yield,total_cash,total_debt,total_revenue,ebitda,free_cashflow,operating_cashflow,"
                "target_low_price,target_mean_price,target_high_price,recommendation_mean,recommendation_key,"
                "analyst_opinions,run_id"
            )
            vals = (
                iid, datetime.now(timezone.utc).date(), symbol,
                info.get("currency") or instrument.get("currency_code"),
                info.get("financialCurrency") or instrument.get("financial_currency_code"),
                info.get("sector"), info.get("industry"), info.get("country"),
                numeric(info.get("fullTimeEmployees"), True), numeric(info.get("marketCap")),
                numeric(info.get("enterpriseValue")), numeric(info.get("trailingPE")),
                numeric(info.get("forwardPE")), numeric(info.get("priceToBook")), numeric(info.get("beta")),
                numeric(info.get("dividendYield")), numeric(info.get("totalCash")), numeric(info.get("totalDebt")),
                numeric(info.get("totalRevenue")), numeric(info.get("ebitda")), numeric(info.get("freeCashflow")),
                numeric(info.get("operatingCashflow")), numeric(info.get("targetLowPrice")),
                numeric(info.get("targetMeanPrice")), numeric(info.get("targetHighPrice")),
                numeric(info.get("recommendationMean")), info.get("recommendationKey"),
                numeric(info.get("numberOfAnalystOpinions"), True), run_id,
            )
            placeholders = ",".join(["%s"] * len(vals))
            cur.execute(f"""INSERT INTO {SCHEMA}.fundamental_snapshot({columns}) VALUES ({placeholders})
                ON CONFLICT(instrument_id,snapshot_date) DO UPDATE SET
                currency_code=EXCLUDED.currency_code, financial_currency_code=EXCLUDED.financial_currency_code,
                sector=EXCLUDED.sector, industry=EXCLUDED.industry, country=EXCLUDED.country,
                market_cap=EXCLUDED.market_cap, trailing_pe=EXCLUDED.trailing_pe, forward_pe=EXCLUDED.forward_pe,
                run_id=EXCLUDED.run_id, extracted_at=now()""", vals)
            written += 1
            datasets += 1

        currency = info.get("financialCurrency") or instrument.get("financial_currency_code") or instrument.get("currency_code")
        for name, (statement_type, frequency) in statement_map.items():
            frame = data.get(name)
            batch = []
            if isinstance(frame, pd.DataFrame) and not frame.empty:
                for metric, series in frame.iterrows():
                    for report_date, value in series.items():
                        amount = numeric(value)
                        if amount is not None:
                            try:
                                batch.append((iid, statement_type, frequency, pd.Timestamp(report_date).date(), str(metric), amount, currency, run_id))
                            except Exception:
                                pass
            if batch:
                cur.executemany(f"""INSERT INTO {SCHEMA}.financial_statement_fact
                    (instrument_id,statement_type,frequency,report_date,metric_name,metric_value,currency_code,run_id)
                    VALUES (%s,%s,%s,%s,%s,%s,%s,%s)
                    ON CONFLICT(instrument_id,statement_type,frequency,report_date,metric_name) DO UPDATE SET
                    metric_value=EXCLUDED.metric_value,currency_code=EXCLUDED.currency_code,
                    run_id=EXCLUDED.run_id,extracted_at=now()""", batch)
                written += len(batch)
                datasets += 1

        for endpoint, value in data.items():
            if endpoint in statement_map or value is None:
                continue
            entities, values = flatten_tree(iid, endpoint, value, run_id)
            if not entities:
                continue
            normalized_values = []
            for row in values:
                row = list(row)
                # Posiciones de fundamental_value:
                # 0 entity_id
                # 1 field_name
                # 2 value_type
                # 3 value_text
                # 4 value_integer
                # 5 value_numeric
                # 6 value_boolean
                # 7 value_date
                # 8 value_timestamp
                # 9 run_id
                row[4] = int(row[4]) if row[4] is not None else None
                row[6] = bool(row[6]) if row[6] is not None else None
                row[8] = normalize_timestamp_for_postgresql(row[8])
                row[9] = int(row[9]) if row[9] is not None else None
                normalized_values.append(tuple(row))
            values = normalized_values
            cur.executemany(f"""INSERT INTO {SCHEMA}.fundamental_entity
                (entity_id,instrument_id,endpoint,parent_entity_id,entity_path,entity_key,ordinal,event_time,run_id)
                VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)
                ON CONFLICT(instrument_id,endpoint,entity_path) DO UPDATE SET
                parent_entity_id=EXCLUDED.parent_entity_id,entity_key=EXCLUDED.entity_key,ordinal=EXCLUDED.ordinal,
                event_time=EXCLUDED.event_time,run_id=EXCLUDED.run_id,extracted_at=now()""", entities)
            if values:
                cur.executemany(f"""INSERT INTO {SCHEMA}.fundamental_value
                    (entity_id,field_name,value_type,value_text,value_integer,value_numeric,value_boolean,value_date,value_timestamp,run_id)
                    VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
                    ON CONFLICT(entity_id,field_name) DO UPDATE SET
                    value_type=EXCLUDED.value_type,value_text=EXCLUDED.value_text,value_integer=EXCLUDED.value_integer,
                    value_numeric=EXCLUDED.value_numeric,value_boolean=EXCLUDED.value_boolean,value_date=EXCLUDED.value_date,
                    value_timestamp=EXCLUDED.value_timestamp,run_id=EXCLUDED.run_id,extracted_at=now()""", values)
            written += len(entities) + len(values)
            datasets += 1

        for endpoint, error_type, message, tb_text in errors:
            cur.execute(f"""INSERT INTO {SCHEMA}.fundamental_error
                (run_id,instrument_id,symbol,endpoint,error_type,error_message,traceback_text)
                VALUES (%s,%s,%s,%s,%s,%s,%s)""",
                (run_id, iid, symbol, endpoint, error_type, message[:4000], tb_text))

        status = "OK" if datasets else "EMPTY"
        last_error = errors[-1][2][:4000] if errors else None
        cur.execute(f"""INSERT INTO {SCHEMA}.fundamental_checkpoint
            (instrument_id,symbol,status,attempts,last_run_id,last_success_at,datasets_ok,rows_written,last_error)
            VALUES (%s,%s,%s,1,%s,CASE WHEN %s='OK' THEN now() END,%s,%s,%s)
            ON CONFLICT(instrument_id) DO UPDATE SET
            status=EXCLUDED.status,attempts={SCHEMA}.fundamental_checkpoint.attempts+1,
            last_run_id=EXCLUDED.last_run_id,last_attempt_at=now(),
            last_success_at=CASE WHEN EXCLUDED.status='OK' THEN now() ELSE {SCHEMA}.fundamental_checkpoint.last_success_at END,
            datasets_ok=EXCLUDED.datasets_ok,rows_written=EXCLUDED.rows_written,last_error=EXCLUDED.last_error""",
            (iid, symbol, status, run_id, status, datasets, written, last_error))
    conn.commit()
    return status, written, datasets, seconds


def select_instruments(conn, cfg):
    where = ["m.is_active", "m.symbol IS NOT NULL", "btrim(m.symbol)<>''"]
    params = []
    if cfg["equity"]:
        where.append("m.quote_type='EQUITY'")
    if cfg["currency"]:
        where.append("upper(coalesce(m.currency_code,''))=%s")
        params.append(cfg["currency"])
    if cfg["fin_currency"]:
        where.append("upper(coalesce(m.financial_currency_code,''))=%s")
        params.append(cfg["fin_currency"])
    if cfg["symbols"]:
        where.append("upper(m.symbol)=ANY(%s)")
        params.append(cfg["symbols"])
    if cfg["resume"]:
        where.append(f"NOT EXISTS(SELECT 1 FROM {SCHEMA}.fundamental_checkpoint x WHERE x.instrument_id=m.instrument_id AND x.status='OK')")
    limit_sql = "" if cfg["limit"] == 0 else " LIMIT %s"
    if cfg["limit"]:
        params.append(cfg["limit"])
    query = f"""SELECT instrument_id,symbol,exchange_code,region_code,quote_type,currency_code,
        financial_currency_code,long_name FROM {SCHEMA}.instrument_master m
        WHERE {' AND '.join(where)} ORDER BY instrument_id{limit_sql}"""
    with conn.cursor() as cur:
        cur.execute(query, params)
        return cur.fetchall()


def validate_no_json_columns(conn):
    with conn.cursor() as cur:
        cur.execute("""SELECT table_name,column_name,data_type FROM information_schema.columns
            WHERE table_schema=%s AND table_name LIKE 'fundamental%%' AND data_type IN ('json','jsonb')
            ORDER BY table_name,column_name""", (SCHEMA,))
        remaining = cur.fetchall()
    if remaining:
        details = ", ".join(f"{r['table_name']}.{r['column_name']}" for r in remaining)
        raise RuntimeError(f"Persisten columnas JSON en el modelo fundamental: {details}")
    log("[VALIDACION] Modelo fundamental sin columnas JSON/JSONB")


def create_run(cur, cfg, selected):
    symbols_text = None if cfg["symbols"] is None else ",".join(cfg["symbols"])
    cur.execute(f"""INSERT INTO {SCHEMA}.fundamental_run
        (script_name,limit_rows,workers,batch_size,resume,only_equity,currency_filter,
         financial_currency_filter,symbols_filter,retries,pause_seconds,rate_wait_seconds,
         earnings_dates_limit,include_news,include_options,selected)
        VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING run_id""",
        (Path(__file__).name, cfg["limit"], cfg["workers"], cfg["batch"], cfg["resume"],
         cfg["equity"], cfg["currency"] or None, cfg["fin_currency"] or None, symbols_text,
         cfg["retries"], cfg["pause"], cfg["rate_wait"], cfg["earnings_dates"],
         cfg["news"], cfg["options"], selected))
    return cur.fetchone()["run_id"]


def main():
    load_dotenv(ENV if ENV.exists() else None)
    cfg = config()
    global GATE
    GATE = AdaptiveGate(cfg)
    conn = connect()
    print("=" * 100)
    log("H6 - CARGA RELACIONAL DE FUNDAMENTALS")
    log(f"[CONFIG] limit={'TODOS' if cfg['limit']==0 else cfg['limit']} equity={cfg['equity']} "
        f"currency={cfg['currency'] or 'TODAS'} fin_currency={cfg['fin_currency'] or 'TODAS'} "
        f"resume={cfg['resume']} workers={cfg['workers']} adaptive={cfg['adaptive']} floor={cfg['adaptive_floor']}")

    with conn.cursor() as cur:
        cur.execute(DDL)
        cur.execute(MIGRATION)
    conn.commit()
    validate_no_json_columns(conn)

    instruments = select_instruments(conn, cfg)
    with conn.cursor() as cur:
        run_id = create_run(cur, cfg, len(instruments))
    conn.commit()

    log(f"[INFO] run_id={run_id}; seleccionados={len(instruments)}")
    ok = empty = errors = total = 0
    started = time.perf_counter()
    final_status = "RUNNING"
    try:
        # Un único pool para toda la ejecución evita recrear hilos y, sobre todo,
        # elimina las barreras entre lotes: cuando termina un instrumento entra el siguiente.
        # Se limita el número de trabajos en vuelo para no acumular respuestas grandes en RAM.
        pending = {}
        next_index = 0
        max_in_flight = max(cfg["workers"], cfg["batch"])
        with ThreadPoolExecutor(max_workers=cfg["workers"], thread_name_prefix="yf-fund") as executor:
            while next_index < len(instruments) and len(pending) < max_in_flight:
                item = instruments[next_index]
                pending[executor.submit(download, item, cfg)] = item
                next_index += 1
            while pending:
                future = next(as_completed(pending))
                item = pending.pop(future)
                try:
                    status, rows_written, datasets, seconds = save(conn, future.result(), run_id)
                    total += rows_written
                    ok += status == "OK"
                    empty += status == "EMPTY"
                    done = ok + empty + errors
                    wall = max(time.perf_counter() - started, 0.001)
                    rate = done / wall * 60.0
                    remain = len(instruments) - done
                    eta_min = remain / rate if rate > 0 else 0.0
                    log(f"[{done}/{len(instruments)}] {item['symbol']} {status} datasets={datasets} filas={rows_written} "
                        f"tiempo={seconds:.1f}s ritmo={rate:.2f} inst/min ETA={eta_min:.1f}min")
                except Exception as exc:
                    conn.rollback()
                    errors += 1
                    log(f"[ERROR] {item['symbol']}: {type(exc).__name__}: {exc}")
                    with conn.cursor() as cur:
                        cur.execute(f"""INSERT INTO {SCHEMA}.fundamental_error
                            (run_id,instrument_id,symbol,endpoint,error_type,error_message,traceback_text)
                            VALUES (%s,%s,%s,'pipeline',%s,%s,%s)""",
                            (run_id, item["instrument_id"], item["symbol"], type(exc).__name__,
                             str(exc)[:4000], traceback.format_exc()))
                    conn.commit()
                if next_index < len(instruments):
                    item = instruments[next_index]
                    pending[executor.submit(download, item, cfg)] = item
                    next_index += 1
        final_status = "OK" if errors == 0 else "COMPLETED_WITH_ERRORS"
    except KeyboardInterrupt:
        final_status = "INTERRUPTED"
        log("[WARN] Interrumpido; progreso guardado")
    except Exception:
        final_status = "FAILED"
        raise
    finally:
        elapsed = time.perf_counter() - started
        with conn.cursor() as cur:
            cur.execute(f"""UPDATE {SCHEMA}.fundamental_run SET finished_at=now(),status=%s,
                ok=%s,empty=%s,errors=%s,rows_written=%s WHERE run_id=%s""",
                (final_status, ok, empty, errors, total, run_id))
        conn.commit()
        conn.close()
        log(f"FIN run_id={run_id}: OK={ok} VACIOS={empty} ERRORES={errors} FILAS={total} TIEMPO={elapsed:.1f}s")
        print("=" * 100)


if __name__ == "__main__":
    main()
