#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V3 de fundamentals: wrapper conservador sobre V2 y cargador original.

NOVEDAD: pausa global compartida entre workers cuando se detecta un error
YFRateLimitError; reintentos con backoff exponencial y jitter.
No modifica ni sustituye el motor SQL original. No implementa aun checkpoints
por endpoint ni UPSERT condicional: requieren auditar el original y su esquema.

Ejemplo:
  YF_FUNDAMENTALS_LIMIT=5 YF_FUNDAMENTALS_WORKERS=2 \
    python src/python/load_all_fundamentals_v3.py

Opciones:
  YF_V3_RATE_RETRIES=2      Reintentos adicionales por endpoint (0..5)
  YF_V3_BACKOFF_BASE=30     Espera inicial ante 429, segundos (5..300)
  YF_V3_BACKOFF_MAX=300     Espera maxima, segundos (30..1800)
"""
import os
import sys
import time
import random
import threading
import importlib.util
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).resolve().parent
V2 = HERE / 'load_all_fundamentals_v2.py'
if not V2.is_file():
    raise SystemExit(f'[V3][ERROR] Falta {V2}. Instala V2 y V3 en el mismo directorio.')

spec = importlib.util.spec_from_file_location('fundamentals_v2', V2)
v2 = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = v2
spec.loader.exec_module(v2)
base = v2.base


def bounded_env(name, default, minimum, maximum, cast):
    try:
        value = cast(os.getenv(name, str(default)))
        if not minimum <= value <= maximum:
            raise ValueError('fuera de rango')
        return value
    except (ValueError, TypeError):
        raise SystemExit(f'[V3][ERROR] {name} debe estar entre {minimum} y {maximum}')

RETRIES = bounded_env('YF_V3_RATE_RETRIES', 2, 0, 5, int)
BACKOFF = bounded_env('YF_V3_BACKOFF_BASE', 30, 5, 300, float)
MAX_BACKOFF = bounded_env('YF_V3_BACKOFF_MAX', 300, 30, 1800, float)
if MAX_BACKOFF < BACKOFF:
    raise SystemExit('[V3][ERROR] BACKOFF_MAX no puede ser menor que BACKOFF_BASE')

lock = threading.Lock()
cooldown_until = 0.0
metrics = {'429': 0, 'retries': 0, 'recovered': 0}
original_call = base.call


def is_rate_limit(errors):
    return any('YFRateLimitError' in str(e) or 'Too Many Requests' in str(e)
               or 'Rate limited' in str(e) for e in errors)


def wait_for_cooldown():
    while True:
        with lock:
            remaining = cooldown_until - time.monotonic()
        if remaining <= 0:
            return
        time.sleep(min(remaining, 2.0))


def call_v3(symbol, endpoint, function, cfg, errors):
    global cooldown_until
    for attempt in range(RETRIES + 1):
        wait_for_cooldown()
        local_errors = []
        result = original_call(symbol, endpoint, function, cfg, local_errors)
        if not is_rate_limit(local_errors):
            errors.extend(local_errors)
            if attempt:
                with lock:
                    metrics['recovered'] += 1
                base.log(f'[V3][RECUPERADO] {symbol} endpoint={endpoint} intento={attempt + 1}')
            return result
        with lock:
            metrics['429'] += 1
        if attempt >= RETRIES:
            errors.extend(local_errors)
            base.log(f'[V3][AGOTADO] {symbol} endpoint={endpoint} 429 intentos={attempt + 1}')
            return result
        delay = min(MAX_BACKOFF, BACKOFF * (2 ** attempt)) + random.uniform(0, 2)
        with lock:
            cooldown_until = max(cooldown_until, time.monotonic() + delay)
            metrics['retries'] += 1
        base.log(f'[V3][429][BACKOFF] {symbol} endpoint={endpoint} '
                 f'intento={attempt + 1}/{RETRIES + 1} espera_global={delay:.1f}s')
    return None

# La funcion download_v2 invoca base.call en cada endpoint; al sustituirla
# se incorpora la pausa compartida sin tocar el guardado transaccional.
base.call = call_v3

if __name__ == '__main__':
    print(f'[V3][START] {datetime.now().isoformat(timespec="seconds")}', flush=True)
    print(f'[V3][CONFIG] retries={RETRIES} base={BACKOFF}s max={MAX_BACKOFF}s', flush=True)
    print('[V3][SAFE] Migracion original desactivada por V2', flush=True)
    print('[V3][AVISO] Persistencia, UPSERT y checkpoints por instrumento heredados del original', flush=True)
    base.load_dotenv(base.ENV if base.ENV.exists() else None)
    try:
        if v2.DRY_RUN:
            cfg = base.config()
            with base.connect() as conn:
                items = base.select_instruments(conn, cfg)
            print(f'[V3][DRY-RUN] seleccionados={len(items)}', flush=True)
            for item in items[:20]:
                print(f"[V3][DRY-RUN] {item['instrument_id']} {item['symbol']}", flush=True)
        else:
            base.main()
    finally:
        print(f'[V3][METRICAS] {metrics}', flush=True)
