#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V2 conservadora para curso_ia.

Se apoya en load_all_fundamentals_optimized.py sin modificarlo.
No ejecuta su migracion destructiva. Permite limitar endpoints y
marca como PARTIAL los instrumentos con errores de descarga.

Variables adicionales:
  YF_FUNDAMENTALS_ENDPOINTS=info,income_annual,...  (vacio = todos)
  YF_FUNDAMENTALS_STRICT=1                     (por defecto)
  YF_FUNDAMENTALS_DRY_RUN=1                    (solo seleccion, sin escritura)

Ejecutar desde la raiz del proyecto:
  YF_FUNDAMENTALS_LIMIT=5 python src/python/load_all_fundamentals_v2.py
"""
import importlib.util
import os
import sys
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).resolve().parent
ORIGINAL = HERE / 'load_all_fundamentals_optimized.py'
if not ORIGINAL.is_file():
    raise SystemExit(f'[ERROR] No se encuentra el script original: {ORIGINAL}')

spec = importlib.util.spec_from_file_location('fundamentals_original', ORIGINAL)
base = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = base
spec.loader.exec_module(base)

# La migracion del original contiene DROP TABLE ... CASCADE.
# La V2 no la ejecuta; conserva las tablas y columnas anteriores.
base.MIGRATION = ''

ALLOWED = {
    'info', 'income_annual', 'income_quarterly', 'balance_annual',
    'balance_quarterly', 'cashflow_annual', 'cashflow_quarterly',
    'analyst_price_targets', 'earnings_estimate', 'revenue_estimate',
    'earnings_history', 'earnings_dates', 'eps_trend', 'eps_revisions',
    'growth_estimates', 'recommendations', 'upgrades_downgrades',
    'major_holders', 'institutional_holders', 'mutualfund_holders',
    'insider_purchases', 'insider_transactions', 'insider_roster_holders',
    'calendar', 'sustainability', 'sec_filings', 'news', 'option_expirations'
}
raw = os.getenv('YF_FUNDAMENTALS_ENDPOINTS', '').strip()
SELECTED = {x.strip() for x in raw.split(',') if x.strip()} if raw else None
if SELECTED is not None:
    unknown = SELECTED - ALLOWED
    if unknown:
        raise SystemExit(f'[ERROR] Endpoints desconocidos: {sorted(unknown)}')
STRICT = os.getenv('YF_FUNDAMENTALS_STRICT', '1').lower() not in ('0', 'false', 'no')
DRY_RUN = os.getenv('YF_FUNDAMENTALS_DRY_RUN', '0').lower() in ('1', 'true', 'yes')

# Filtramos endpoints sin duplicar las funciones de Yahoo Finance.
# Se reemplaza temporalmente yf.Ticker por un proxy que solo expone
# llamadas seleccionadas? No: el original crea su diccionario local.
# Para evitar alteraciones fragiles, usamos una copia de download
# con el mismo catalogo de llamadas y el mismo motor de reintentos.
def download_v2(instrument, cfg):
    import random
    import time
    ticker = base.yf.Ticker(instrument['symbol'])
    catalog = {
        'info': ticker.get_info,
        'income_annual': lambda: ticker.get_income_stmt(freq='yearly'),
        'income_quarterly': lambda: ticker.get_income_stmt(freq='quarterly'),
        'balance_annual': lambda: ticker.get_balance_sheet(freq='yearly'),
        'balance_quarterly': lambda: ticker.get_balance_sheet(freq='quarterly'),
        'cashflow_annual': lambda: ticker.get_cash_flow(freq='yearly'),
        'cashflow_quarterly': lambda: ticker.get_cash_flow(freq='quarterly'),
        'analyst_price_targets': ticker.get_analyst_price_targets,
        'earnings_estimate': ticker.get_earnings_estimate,
        'revenue_estimate': ticker.get_revenue_estimate,
        'earnings_history': ticker.get_earnings_history,
        'earnings_dates': lambda: ticker.get_earnings_dates(limit=cfg['earnings_dates']),
        'eps_trend': ticker.get_eps_trend,
        'eps_revisions': ticker.get_eps_revisions,
        'growth_estimates': ticker.get_growth_estimates,
        'recommendations': ticker.get_recommendations,
        'upgrades_downgrades': ticker.get_upgrades_downgrades,
        'major_holders': ticker.get_major_holders,
        'institutional_holders': ticker.get_institutional_holders,
        'mutualfund_holders': ticker.get_mutualfund_holders,
        'insider_purchases': ticker.get_insider_purchases,
        'insider_transactions': ticker.get_insider_transactions,
        'insider_roster_holders': ticker.get_insider_roster_holders,
        'calendar': ticker.get_calendar,
        'sustainability': ticker.get_sustainability,
        'sec_filings': ticker.get_sec_filings,
    }
    if cfg['news']:
        catalog['news'] = lambda: ticker.get_news(count=20)
    if cfg['options']:
        catalog['option_expirations'] = lambda: ticker.options
    if SELECTED is not None:
        catalog = {k: v for k, v in catalog.items() if k in SELECTED}
    if not catalog:
        raise ValueError('No hay endpoints activos; revisa la configuracion')
    errors, output = [], {}
    started = time.perf_counter()
    base.log(f"[V2][DESCARGA] {instrument['symbol']} endpoints={len(catalog)}")
    for idx, (name, fn) in enumerate(catalog.items(), 1):
        if cfg['verbose_endpoints']:
            base.log(f"[V2][ENDPOINT] {instrument['symbol']} {idx}/{len(catalog)} {name}")
        before = len(errors)
        output[name] = base.call(instrument['symbol'], name, fn, cfg, errors)
        if len(errors) > before and output[name] is not None:
            # Los reintentos recuperados no deben contarse como fallo final.
            del errors[before:]
        if cfg['pause']:
            time.sleep(cfg['pause'] + random.random() * .15)
    return instrument, output, errors, time.perf_counter() - started

original_save = base.save

def save_v2(conn, result, run_id):
    instrument, data, errors, elapsed = result
    # El guardado original es transaccional por instrumento.
    status, written, datasets, seconds = original_save(conn, result, run_id)
    if STRICT and errors and status == 'OK':
        with conn.cursor() as cur:
            cur.execute(
                f"UPDATE {base.SCHEMA}.fundamental_checkpoint "
                "SET status='PARTIAL', last_error=%s WHERE instrument_id=%s",
                (f'{len(errors)} errores de endpoint; revisar fundamental_error', instrument['instrument_id'])
            )
        conn.commit()
        status = 'PARTIAL'
        base.log(f"[V2][PARTIAL] {instrument['symbol']}: {len(errors)} errores; reintentable")
    return status, written, datasets, seconds

base.download = download_v2
base.save = save_v2

if __name__ == '__main__':
    print('[V2] Inicio', datetime.now().isoformat(timespec='seconds'), flush=True)
    print('[V2] Original:', ORIGINAL, flush=True)
    print('[V2] Migracion destructiva desactivada', flush=True)
    print('[V2] Endpoints:', sorted(SELECTED) if SELECTED is not None else 'todos', flush=True)
    print('[V2] Checkpoint estricto:', STRICT, flush=True)
    base.load_dotenv(base.ENV if base.ENV.exists() else None)
    if DRY_RUN:
        cfg = base.config()
        with base.connect() as conn:
            # Solo SELECT; no DDL ni escritura.
            items = base.select_instruments(conn, cfg)
        print(f'[V2][DRY-RUN] Seleccionados: {len(items)}', flush=True)
        for item in items[:20]:
            print(f"  {item['instrument_id']} {item['symbol']}", flush=True)
    else:
        base.main()
