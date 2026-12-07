#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
INSPECCION Y ANALISIS DEL SCHEMA yahoo_finance
Tablas principales:
  - model_evaluation_metrics
  - portfolio_simulations
  - predicted_models

Inspecciona estructura, índices, tamaños, calidad, métricas, portfolios y
predicciones. Genera CSV y gráficos sin cargar completamente tablas grandes.
"""

import numpy as np
import pandas as pd
import matplotlib.pyplot as plt
from sqlalchemy import create_engine, text, inspect
from sqlalchemy.engine import URL
from dotenv import load_dotenv

# =============================================================================
# CARGA DE CREDENCIALES
# =============================================================================
ENV_FILE = Path(__file__).resolve().parents[2] / ".env.credentials"
load_dotenv(ENV_FILE)
print(f"[INFO] Credenciales cargadas desde: {ENV_FILE}")


# =============================================================================
# CONFIGURACION
# =============================================================================
SCHEMA = "yahoo_finance"
TABLES = ["model_evaluation_metrics", "portfolio_simulations", "predicted_models"]
SAMPLE_ROWS = int(os.getenv("YF_SAMPLE_ROWS", "50000"))
TOP_N = int(os.getenv("YF_TOP_N", "30"))
OUTPUT_DIR = Path("salidas/yahoo_finance_inspection")
OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

# =============================================================================
# TRAZAS
# =============================================================================
def titulo(txt):
    print("\n" + "=" * 79)
    print(txt)
    print("=" * 79)

def info(txt):
    print(f"[{datetime.now():%H:%M:%S}] [INFO]  {txt}")

def ok(txt):
    print(f"[{datetime.now():%H:%M:%S}] [OK]    {txt}")

def aviso(txt):
    print(f"[{datetime.now():%H:%M:%S}] [AVISO] {txt}")

def error(txt):
    print(f"[{datetime.now():%H:%M:%S}] [ERROR] {txt}")

def guardar_csv(df, nombre):
    if df is None or df.empty:
        aviso(f"{nombre}: sin datos.")
        return
    fichero = OUTPUT_DIR / nombre
    df.to_csv(fichero, index=False, encoding="utf-8-sig")
    ok(f"CSV -> {fichero}")

# =============================================================================
# CONEXION POSTGRESQL
# =============================================================================
def crear_engine():
    titulo("CONEXION POSTGRESQL")
    host = os.getenv("PGHOST", "localhost")
    port = int(os.getenv("PGPORT", "5432"))
    database = os.getenv("PGDATABASE", "postgres")
    user = os.getenv("PGUSER", "postgres")
    password = os.getenv("PGPASSWORD")

    info(f"Host={host} | Puerto={port} | DB={database} | Usuario={user}")
    info(f"Schema={SCHEMA} | Muestra maxima={SAMPLE_ROWS:,} registros")

    url = URL.create("postgresql+psycopg2", username=user, password=password,
                     host=host, port=port, database=database)
    engine = create_engine(url, pool_pre_ping=True)

    with engine.connect() as conn:
        version = conn.execute(text("SELECT version()")).scalar()
    ok("Conexion correcta.")
    info(version)
    return engine

# =============================================================================
# INSPECCION ESTRUCTURAL
# =============================================================================
def inspeccionar_estructura(engine):
    titulo("INSPECCION DEL SCHEMA yahoo_finance")
    inspector = inspect(engine)
    tablas = inspector.get_table_names(schema=SCHEMA)
    info(f"Tablas encontradas en el schema: {len(tablas)}")

    registros_columnas, registros_indices = [], []
    for tabla in TABLES:
        if tabla not in tablas:
            error(f"No existe {SCHEMA}.{tabla}")
            continue

        print(f"\n--- {SCHEMA}.{tabla} ---")
        columnas = inspector.get_columns(tabla, schema=SCHEMA)
        for c in columnas:
            print(f"{c['name']:<35} {str(c['type']):<25} NULL={c.get('nullable')}")
            registros_columnas.append({
                "table": tabla, "column": c["name"], "type": str(c["type"]),
                "nullable": c.get("nullable"), "default": str(c.get("default"))
            })

        pk = inspector.get_pk_constraint(tabla, schema=SCHEMA)
        info(f"PK: {pk.get('constrained_columns')}")

        indices = inspector.get_indexes(tabla, schema=SCHEMA)
        info(f"Indices encontrados: {len(indices)}")
        for idx in indices:
            print(f"  {idx.get('name')} -> {idx.get('column_names')}")
            registros_indices.append({
                "table": tabla, "index": idx.get("name"),
                "columns": ",".join(idx.get("column_names") or []),
                "unique": idx.get("unique")
            })

    guardar_csv(pd.DataFrame(registros_columnas), "00_columnas.csv")
    guardar_csv(pd.DataFrame(registros_indices), "00_indices.csv")

# =============================================================================
# TAMAÑO Y ESTADISTICAS POSTGRESQL
# =============================================================================
def analizar_postgresql(engine):
    titulo("TAMAÑOS Y ESTADISTICAS POSTGRESQL")
    sql = """
    SELECT c.relname AS table_name,
           pg_total_relation_size(c.oid) AS total_bytes,
           pg_relation_size(c.oid) AS table_bytes,
           pg_indexes_size(c.oid) AS index_bytes,
           pg_size_pretty(pg_total_relation_size(c.oid)) AS total_size,
           pg_size_pretty(pg_relation_size(c.oid)) AS table_size,
           pg_size_pretty(pg_indexes_size(c.oid)) AS index_size,
           c.reltuples::bigint AS estimated_rows
    FROM pg_class c
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname=:schema AND c.relkind IN ('r','p')
    ORDER BY pg_total_relation_size(c.oid) DESC;
    """
    df = pd.read_sql(text(sql), engine, params={"schema": SCHEMA})
    df = df[df["table_name"].isin(TABLES)]
    print(df[["table_name", "total_size", "table_size", "index_size",
              "estimated_rows"]].to_string(index=False))
    guardar_csv(df, "00_resumen_tablas.csv")

    if not df.empty:
        plot = df.copy().sort_values("total_bytes")
        plot["GB"] = plot["total_bytes"] / 1024**3
        plt.figure(figsize=(10, 5))
        plt.barh(plot["table_name"], plot["GB"])
        plt.xlabel("Tamaño total (GB)")
        plt.title("Tamaño tablas yahoo_finance")
        plt.tight_layout()
        fichero = OUTPUT_DIR / "01_tamanos_tablas.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

    sql_stats = """
    SELECT relname AS table_name, seq_scan, seq_tup_read, idx_scan, idx_tup_fetch,
           n_live_tup, n_dead_tup, last_vacuum, last_autovacuum,
           last_analyze, last_autoanalyze
    FROM pg_stat_user_tables
    WHERE schemaname=:schema;
    """
    stats = pd.read_sql(text(sql_stats), engine, params={"schema": SCHEMA})
    stats = stats[stats["table_name"].isin(TABLES)]
    print("\n" + stats.to_string(index=False))
    guardar_csv(stats, "00_estadisticas_postgresql.csv")

# =============================================================================
# MUESTREO SEGURO
# =============================================================================
def cargar_muestra(engine, tabla):
    info(f"Leyendo muestra de {SCHEMA}.{tabla}...")
    inicio = perf_counter()

    # Las tablas pequeñas se leen completas; predicted_models se muestrea.
    if tabla in ["model_evaluation_metrics", "portfolio_simulations"]:
        sql = f"SELECT * FROM {SCHEMA}.{tabla} ORDER BY 1 LIMIT {SAMPLE_ROWS}"
    else:
        sql = f"""
        SELECT *
        FROM {SCHEMA}.{tabla} TABLESAMPLE SYSTEM (1)
        LIMIT {SAMPLE_ROWS}
        """

    try:
        df = pd.read_sql(text(sql), engine)
        # TABLESAMPLE puede devolver cero filas según las páginas seleccionadas.
        if df.empty and tabla == "predicted_models":
            aviso("TABLESAMPLE devolvio 0 filas; utilizando LIMIT.")
            df = pd.read_sql(text(
                f"SELECT * FROM {SCHEMA}.{tabla} LIMIT {SAMPLE_ROWS}"
            ), engine)
    except Exception as exc:
        aviso(f"Fallo el muestreo ({exc}); utilizando LIMIT.")
        df = pd.read_sql(text(
            f"SELECT * FROM {SCHEMA}.{tabla} LIMIT {SAMPLE_ROWS}"
        ), engine)

    ok(f"{tabla}: {len(df):,} filas x {len(df.columns)} columnas | "
       f"{perf_counter()-inicio:.2f}s")
    return df

# =============================================================================
# CALIDAD DE DATOS
# =============================================================================
def analizar_calidad(tabla, df):
    titulo(f"CALIDAD: {tabla}")
    if df.empty:
        aviso("Tabla/muestra vacia.")
        return

    calidad = []
    for col in df.columns:
        calidad.append({
            "table": tabla,
            "column": col,
            "dtype": str(df[col].dtype),
            "nulls": int(df[col].isna().sum()),
            "null_pct": round(df[col].isna().mean() * 100, 3),
            "unique_values": int(df[col].nunique(dropna=True))
        })

    calidad = pd.DataFrame(calidad)
    print(calidad.sort_values("null_pct", ascending=False).to_string(index=False))
    guardar_csv(calidad, f"calidad_{tabla}.csv")

    numericas = df.select_dtypes(include=np.number)
    if not numericas.empty:
        print("\nESTADISTICAS NUMERICAS:")
        print(numericas.describe().T.to_string())
        guardar_csv(numericas.describe().T.reset_index(), f"describe_{tabla}.csv")

    nulos = calidad[calidad["null_pct"] > 0].sort_values("null_pct")
    if not nulos.empty:
        plt.figure(figsize=(10, max(4, len(nulos) * .3)))
        plt.barh(nulos["column"], nulos["null_pct"])
        plt.xlabel("% NULL")
        plt.title(f"Valores NULL - {tabla}")
        plt.tight_layout()
        fichero = OUTPUT_DIR / f"nulos_{tabla}.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

# =============================================================================
# LOCALIZACION FLEXIBLE DE COLUMNAS
# =============================================================================
def buscar_columna(df, candidatos):
    mapa = {str(c).lower(): c for c in df.columns}
    for candidato in candidatos:
        if candidato.lower() in mapa:
            return mapa[candidato.lower()]
    for col in df.columns:
        for candidato in candidatos:
            if candidato.lower() in str(col).lower():
                return col
    return None

# =============================================================================
# METRICAS DE LOS MODELOS
# =============================================================================
def analizar_metricas(df):
    titulo("MODEL_EVALUATION_METRICS")
    candidatos = ["mae", "rmse", "mse", "r2", "accuracy",
                  "directional_accuracy", "precision", "recall", "f1", "mape"]
    columnas = []
    for c in candidatos:
        encontrada = buscar_columna(df, [c])
        if encontrada is not None and encontrada not in columnas:
            columnas.append(encontrada)

    info(f"Metricas detectadas: {columnas}")
    if not columnas:
        aviso("No se reconocieron automaticamente metricas.")
        return

    datos = df[columnas].apply(pd.to_numeric, errors="coerce")
    medias = datos.mean().dropna()
    print("\nMEDIAS:\n" + medias.to_string())

    if not medias.empty:
        plt.figure(figsize=(10, 5))
        medias.plot(kind="bar")
        plt.title("Metricas medias de los modelos")
        plt.xticks(rotation=45, ha="right")
        plt.tight_layout()
        fichero = OUTPUT_DIR / "metricas_modelos.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

# =============================================================================
# PORTFOLIOS
# =============================================================================
def analizar_portfolios(df):
    titulo("PORTFOLIO_SIMULATIONS")
    if df.empty:
        aviso("No hay simulaciones para analizar.")
        return

    numericas = ["gross_return", "net_return", "cumulative_return", "drawdown",
                 "turnover", "invested_weight", "cash_weight", "positions_count"]
    for col in numericas:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors="coerce")

    info(f"Simulaciones analizadas: {len(df):,}")
    info(f"Portfolios: {df['portfolio_name'].nunique()}")
    info(f"Estrategias: {df['strategy_name'].nunique()}")
    info(f"Perfiles de riesgo: {df['risk_profile'].nunique()}")

    # Resumen por portfolio, estrategia, riesgo y horizonte.
    grupos = ["portfolio_name", "strategy_name", "risk_profile", "horizon_sessions"]
    resumen = df.groupby(grupos, dropna=False).agg(
        simulations=("simulation_id", "count"),
        net_return_mean=("net_return", "mean"),
        net_return_median=("net_return", "median"),
        net_return_std=("net_return", "std"),
        cumulative_return_mean=("cumulative_return", "mean"),
        drawdown_mean=("drawdown", "mean"),
        drawdown_worst=("drawdown", "min"),
        turnover_mean=("turnover", "mean"),
        positions_mean=("positions_count", "mean")
    ).reset_index()

    # Score exploratorio: rentabilidad neta frente a magnitud del drawdown.
    resumen["return_drawdown_score"] = (
        resumen["net_return_mean"] /
        resumen["drawdown_mean"].abs().replace(0, np.nan)
    )
    resumen = resumen.sort_values("return_drawdown_score", ascending=False)

    print(f"\nTOP {TOP_N} COMBINACIONES RENTABILIDAD/DRAWDOWN:")
    print(resumen.head(TOP_N).to_string(index=False))
    guardar_csv(resumen, "portfolio_resumen_riesgo_rentabilidad.csv")

    # Gráfico correcto: drawdown numérico frente a rentabilidad neta.
    datos = df.dropna(subset=["drawdown", "net_return"]).copy()
    if not datos.empty:
        plt.figure(figsize=(10, 7))
        perfiles = datos["risk_profile"].astype(str).unique()
        for perfil in perfiles:
            bloque = datos[datos["risk_profile"].astype(str) == perfil]
            plt.scatter(bloque["drawdown"].abs(), bloque["net_return"],
                        alpha=.65, s=35, label=perfil)
        plt.axhline(0, color="black", linewidth=.8)
        plt.xlabel("Magnitud del drawdown")
        plt.ylabel("Rentabilidad neta")
        plt.title("Portfolio: rentabilidad neta frente a drawdown")
        plt.legend(title="Perfil de riesgo")
        plt.grid(alpha=.2)
        plt.tight_layout()
        fichero = OUTPUT_DIR / "portfolio_net_return_vs_drawdown.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

    # Evolución acumulada por portfolio.
    evolucion = df.dropna(subset=["rebalance_date", "cumulative_return"]).copy()
    evolucion["rebalance_date"] = pd.to_datetime(evolucion["rebalance_date"])
    if not evolucion.empty:
        plt.figure(figsize=(12, 7))
        for nombre, bloque in evolucion.groupby("portfolio_name"):
            bloque = bloque.sort_values("rebalance_date")
            plt.plot(bloque["rebalance_date"], bloque["cumulative_return"],
                     label=str(nombre), linewidth=1.5)
        plt.xlabel("Fecha de rebalanceo")
        plt.ylabel("Rentabilidad acumulada")
        plt.title("Evolución de portfolios")
        plt.legend(fontsize=8)
        plt.grid(alpha=.2)
        plt.tight_layout()
        fichero = OUTPUT_DIR / "portfolio_evolucion_acumulada.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

# =============================================================================
# PREDICCIONES
# =============================================================================
def analizar_predicciones(df):
    titulo("PREDICTED_MODELS")
    symbol = buscar_columna(df, ["symbol", "ticker", "instrument", "asset"])
    pred = buscar_columna(df, ["predicted_return", "prediction", "forecast",
                               "expected_return", "predicted_value"])
    actual = buscar_columna(df, ["actual_return", "real_return",
                                 "actual_value", "real_value"])
    model = buscar_columna(df, ["model_name", "model", "algorithm"])
    horizon = buscar_columna(df, ["horizon", "forecast_horizon", "days"])
    fecha = buscar_columna(df, ["prediction_date", "date", "created_at", "timestamp"])

    info(f"Activo={symbol} | Pred={pred} | Real={actual}")
    info(f"Modelo={model} | Horizonte={horizon} | Fecha={fecha}")

    if pred is None:
        aviso("No encuentro columna de prediccion.")
        return

    datos = df.copy()
    datos[pred] = pd.to_numeric(datos[pred], errors="coerce")
    datos = datos.dropna(subset=[pred])
    ranking = datos.sort_values(pred, ascending=False)

    print(f"\nTOP {TOP_N} PREDICCIONES EXPLORATORIAS:")
    print(ranking.head(TOP_N).to_string(index=False))
    guardar_csv(ranking.head(TOP_N), "predicciones_top_exploratorias.csv")

    if symbol:
        resumen = datos.groupby(symbol)[pred].agg(
            ["count", "mean", "median", "std", "min", "max"]
        ).reset_index()
        resumen["signal_dispersion"] = resumen["mean"] / resumen["std"].replace(0, np.nan)
        resumen = resumen.sort_values("signal_dispersion", ascending=False)

        print(f"\nTOP {TOP_N} SEÑAL/DISPERSION:")
        print(resumen.head(TOP_N).to_string(index=False))
        guardar_csv(resumen, "ranking_senal_dispersion.csv")

        top = resumen.sort_values("mean", ascending=False).head(20).sort_values("mean")
        plt.figure(figsize=(10, 7))
        plt.barh(top[symbol].astype(str), top["mean"])
        plt.xlabel("Prediccion media")
        plt.title("Top señales previstas")
        plt.tight_layout()
        fichero = OUTPUT_DIR / "top_senales_previstas.png"
        plt.savefig(fichero, dpi=150)
        plt.close()
        ok(f"Grafico -> {fichero}")

    if actual:
        comp = datos[[pred, actual]].copy()
        comp[actual] = pd.to_numeric(comp[actual], errors="coerce")
        comp = comp.dropna()
        if not comp.empty:
            plt.figure(figsize=(7, 7))
            plt.scatter(comp[actual], comp[pred], alpha=.4, s=15)
            minimo = min(comp[actual].min(), comp[pred].min())
            maximo = max(comp[actual].max(), comp[pred].max())
            plt.plot([minimo, maximo], [minimo, maximo], "--")
            plt.xlabel("Real")
            plt.ylabel("Predicho")
            plt.title("Predicho vs realizado")
            plt.grid(alpha=.2)
            plt.tight_layout()
            fichero = OUTPUT_DIR / "predicho_vs_real.png"
            plt.savefig(fichero, dpi=150)
            plt.close()
            ok(f"Grafico -> {fichero}")

# =============================================================================
# MAIN
# =============================================================================
def main():
    inicio = perf_counter()
    titulo("YAHOO FINANCE - INSPECCION POSTGRESQL")
    try:
        engine = crear_engine()
        inspeccionar_estructura(engine)
        analizar_postgresql(engine)

        muestras = {}
        for tabla in TABLES:
            titulo(f"PROCESANDO {tabla}")
            muestras[tabla] = cargar_muestra(engine, tabla)
            analizar_calidad(tabla, muestras[tabla])

        analizar_metricas(muestras["model_evaluation_metrics"])
        analizar_portfolios(muestras["portfolio_simulations"])
        analizar_predicciones(muestras["predicted_models"])

        titulo("FINALIZADO")
        ok(f"Tiempo total: {perf_counter()-inicio:.2f} segundos")
        ok(f"Resultados -> {OUTPUT_DIR.resolve()}")
        print("[NOTA] Los rankings son señales exploratorias, NO recomendaciones de inversión.")
        engine.dispose()
        return 0

    except KeyboardInterrupt:
        aviso("Ejecucion cancelada por el usuario.")
        return 130
    except Exception as exc:
        error(f"ERROR FATAL: {exc}")
        traceback.print_exc()
        return 1

if __name__ == "__main__":
    sys.exit(main())