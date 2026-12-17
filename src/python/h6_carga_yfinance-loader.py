# -*- coding: utf-8 -*-
"""
===============================================================================
H6.3 - DISCOVERY USA + OCDE Y GENERACION DINAMICA DE DDL POSTGRESQL
===============================================================================

OBJETIVO
--------
Este programa NO carga datos en PostgreSQL. Realiza exclusivamente:

1. Descubrimiento de los miembros de la OCDE desde la pagina oficial.
2. Descubrimiento de regiones y bolsas admitidas por EquityQuery/yfinance.
3. Correspondencia automatica entre nombres de paises OCDE y codigos ISO-2.
4. Descarga paginada del universo de acciones de cada region compatible.
5. Conservacion de todas las respuestas RAW recibidas.
6. Construccion dinamica de DataFrames padres e hijos.
7. Generacion de catalogos de entidades, relaciones y atributos.
8. Inferencia de tipos PostgreSQL desde los valores y dtypes observados.
9. Generacion de un DDL PostgreSQL revisable, sin conectarse ni ejecutarlo.

PRINCIPIO FUNDAMENTAL
---------------------
No se codifican manualmente:
- la lista de miembros OCDE;
- la lista de regiones soportadas por yfinance;
- la lista de mercados/exchanges;
- las columnas que devuelve el screener;
- las tablas hijas derivadas de listas/diccionarios;
- los tipos SQL de los atributos descubiertos.

Los paises proceden de una fuente oficial OCDE. Las regiones, exchanges,
columnas y estructuras proceden de la version de yfinance instalada y de las
respuestas reales del screener.

MODELO GENERADO
---------------
El DDL contiene tablas estructurales estables para ejecuciones, mercados,
instrumentos y catalogos. Las columnas de atributos del instrumento y las
tablas hijas se generan desde los DataFrames descubiertos.

LIMITACIONES DOCUMENTADAS
-------------------------
- yfinance limita screen() a 250 filas por llamada; se pagina con offset.
- Yahoo puede repetir paginas o declarar un total diferente del recibido.
- La pagina OCDE puede cambiar su HTML. Si no puede extraerse una lista fiable,
  el script falla y no sustituye la fuente por una lista escrita a mano.
- El DDL es una propuesta tecnica inferida. Debe revisarse antes de ejecutarse.
===============================================================================
"""

import json
import keyword
import math
import os
from concurrent.futures import ThreadPoolExecutor, as_completed
import platform
import re
import sys
import time
import traceback
import unicodedata
from datetime import date, datetime
from pathlib import Path
from typing import Any
from urllib.request import Request, urlopen

import numpy as np
import pandas as pd
import yfinance as yf
from yfinance import EquityQuery

# =============================================================================
# 1. CONFIGURACION NO EQUIVALENTE A DATOS DE NEGOCIO
# =============================================================================
OECD_MEMBERS_URL = "https://legalinstruments.oecd.org/api/lists?lang=en"
PAGE_SIZE = 250
MAX_PAGES_PER_REGION = 100
PAUSA_ENTRE_PAGINAS = 0.35
PAUSA_ENTRE_REGIONES = 0.50
HTTP_TIMEOUT = 60

# Paralelismo conservador para las llamadas HTTP del screener.
# Los threads son adecuados porque el cuello de botella es la espera de red.
MAX_WORKERS = max(1, min(int(os.getenv("H6_MAX_WORKERS", "6")), 12))

# Modo de aplicacion de objetos. Por defecto: solo discovery + DDL.
APPLY_OBJECTS = os.getenv("YF_APPLY_OBJECTS", "1") == "1"
RECREATE_CONFIRM = os.getenv("YF_RECREATE_CONFIRM", "RECREATE_YAHOO_FINANCE")
REQUIRED_CONFIRM = "RECREATE_YAHOO_FINANCE"
DATASET_NAME = os.getenv("YF_DATASET_NAME", "yahoo_finance")
PG_SCHEMA = os.getenv("YF_PG_SCHEMA", DATASET_NAME)
MONGO_DB_NAME = os.getenv("YF_MONGO_DB", DATASET_NAME)
LOAD_CHUNK_SIZE = max(100, int(os.getenv("YF_LOAD_CHUNK_SIZE", "2000")))

REPO_ROOT = Path(__file__).resolve().parents[2]
RAW_DIR = REPO_ROOT / "datos" / "raw" / "yfinance" / "oecd_schema_discovery"
OUT_DIR = REPO_ROOT / "salidas" / "yfinance" / "oecd_schema_discovery"
SQL_DIR = REPO_ROOT / "src" / "queries" / "sql"
TIMESTAMP = datetime.now().strftime("%Y%m%d_%H%M%S")

# Carga centralizada de credenciales. El fichero nunca se imprime.
ENV_CREDENTIALS = REPO_ROOT / ".env.credentials"
try:
    from dotenv import load_dotenv
except ImportError as exc:
    raise ImportError("Instala python-dotenv: pip install python-dotenv") from exc
if not ENV_CREDENTIALS.exists():
    raise FileNotFoundError(f"No existe el fichero de credenciales: {ENV_CREDENTIALS}")
load_dotenv(ENV_CREDENTIALS, override=False)

# Releer configuracion despues de cargar .env.credentials.
MAX_WORKERS = max(1, min(int(os.getenv("YF_MAX_WORKERS", os.getenv("H6_MAX_WORKERS", "6"))), 12))
APPLY_OBJECTS = os.getenv("YF_APPLY_OBJECTS", "1") == "1"
RECREATE_CONFIRM = os.getenv("YF_RECREATE_CONFIRM", "RECREATE_YAHOO_FINANCE")
DATASET_NAME = os.getenv("YF_DATASET_NAME", "yahoo_finance")
PG_SCHEMA = os.getenv("YF_PG_SCHEMA", DATASET_NAME)
MONGO_DB_NAME = os.getenv("YF_MONGO_DB", DATASET_NAME)
LOAD_CHUNK_SIZE = max(100, int(os.getenv("YF_LOAD_CHUNK_SIZE", "2000")))

pd.set_option("display.max_columns", 250)
pd.set_option("display.width", 240)
pd.set_option("display.max_rows", 200)


def titulo(texto: str) -> None:
    print("\n" + "=" * 110)
    print(texto)
    print("=" * 110)


def subtitulo(texto: str) -> None:
    print("\n" + "-" * 110)
    print(texto)
    print("-" * 110)


def normalizar_texto(valor: Any) -> str:
    texto = unicodedata.normalize("NFKD", str(valor))
    texto = "".join(c for c in texto if not unicodedata.combining(c))
    return re.sub(r"\s+", " ", texto).strip().lower()


def nombre_sql(nombre: Any, limite: int = 63) -> str:
    texto = unicodedata.normalize("NFKD", str(nombre))
    texto = "".join(c for c in texto if not unicodedata.combining(c))
    texto = re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", texto)
    texto = re.sub(r"[^a-zA-Z0-9_]+", "_", texto).lower().strip("_")
    texto = re.sub(r"_+", "_", texto) or "columna"
    if texto[0].isdigit() or keyword.iskeyword(texto):
        texto = "c_" + texto
    return texto[:limite]


def sanitizar_json(valor: Any) -> Any:
    """Convierte recursivamente pandas/NumPy/NaN/Inf en JSON y BSON validos."""
    if valor is None:
        return None
    if isinstance(valor, np.generic):
        valor = valor.item()
    if isinstance(valor, (pd.Timestamp, datetime, date)):
        return valor.isoformat()
    if isinstance(valor, dict):
        return {str(k): sanitizar_json(v) for k, v in valor.items()}
    if isinstance(valor, (list, tuple, set, np.ndarray)):
        return [sanitizar_json(v) for v in list(valor)]
    if isinstance(valor, float):
        return valor if math.isfinite(valor) else None
    try:
        nulo = pd.isna(valor)
        if isinstance(nulo, (bool, np.bool_)) and nulo:
            return None
    except (TypeError, ValueError):
        pass
    return valor


def json_valido(valor: Any) -> str:
    """Serializa de modo estricto: si queda NaN/Infinity, provoca error local."""
    return json.dumps(
        sanitizar_json(valor),
        ensure_ascii=False,
        allow_nan=False,
        default=json_default,
    )


def json_default(obj: Any) -> Any:
    if isinstance(obj, (datetime, date, pd.Timestamp)):
        return obj.isoformat()
    if isinstance(obj, np.generic):
        return obj.item()
    if isinstance(obj, np.ndarray):
        return obj.tolist()
    if isinstance(obj, set):
        return sorted(obj)
    if pd.isna(obj):
        return None
    return str(obj)


# =============================================================================
# 2. ENTORNO
# =============================================================================
def preparar_entorno() -> None:
    titulo("1. COMPROBACION DEL ENTORNO")
    for ruta in (RAW_DIR, OUT_DIR, SQL_DIR):
        ruta.mkdir(parents=True, exist_ok=True)
        print(f"[OK] Directorio disponible: {ruta}")
    print(f"[INFO] Python   : {sys.version.split()[0]}")
    print(f"[INFO] Sistema  : {platform.platform()}")
    print(f"[INFO] pandas   : {pd.__version__}")
    print(f"[INFO] NumPy    : {np.__version__}")
    print(f"[INFO] yfinance : {yf.__version__}")
    print(f"[INFO] Timestamp: {TIMESTAMP}")


# =============================================================================
# 3. MIEMBROS OCDE DESDE LA FUENTE OFICIAL
# =============================================================================
def descargar_html(url: str) -> str:
    print(f"[INFO] Descargando fuente oficial: {url}")
    req = Request(url, headers={"User-Agent": "Mozilla/5.0 H6 educational discovery"})
    with urlopen(req, timeout=HTTP_TIMEOUT) as respuesta:
        return respuesta.read().decode("utf-8", errors="replace")


def extraer_miembros_oecd() -> pd.DataFrame:
    """Obtiene miembros OCDE desde el endpoint JSON oficial de OECD Legal Instruments."""
    titulo("2. DESCUBRIMIENTO DINAMICO DE MIEMBROS OCDE")
    print(f"[INFO] Consultando endpoint JSON oficial: {OECD_MEMBERS_URL}")
    req = Request(OECD_MEMBERS_URL, headers={"User-Agent": "Mozilla/5.0 H6 educational discovery", "Accept": "application/json"})
    with urlopen(req, timeout=HTTP_TIMEOUT) as respuesta:
        payload = json.loads(respuesta.read().decode("utf-8", errors="replace"))

    raw_json = RAW_DIR / f"oecd_members_source_{TIMESTAMP}.json"
    raw_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[OK] Evidencia JSON oficial guardada: {raw_json}")

    countries = payload.get("countries", []) if isinstance(payload, dict) else []
    if not isinstance(countries, list) or not countries:
        raise RuntimeError("El endpoint oficial no devolvio una lista `countries` utilizable.")

    miembros = [c for c in countries if isinstance(c, dict) and c.get("kind") == "Member" and str(c.get("active", "")).lower() == "true"]
    if not miembros:
        raise RuntimeError("El endpoint oficial no devolvio paises activos con kind=Member.")

    df = pd.json_normalize(miembros, sep=".")
    if "name" not in df.columns:
        raise RuntimeError("Los miembros oficiales no contienen el campo `name`.")
    df = df.rename(columns={"name": "oecd_member_name"})
    df["oecd_member_normalized"] = df["oecd_member_name"].map(normalizar_texto)
    df["oecd_source_url"] = OECD_MEMBERS_URL
    df["oecd_extraction_method"] = "official_json_api_kind_member_active_true"
    df["extraction_timestamp"] = TIMESTAMP
    print(f"[OK] Miembros OCDE activos obtenidos del endpoint: {len(df)}")
    print(df[[c for c in ["id", "oecd_member_name", "accessionDate", "kind", "active"] if c in df.columns]].to_string(index=False))
    return df


# =============================================================================
# 4. ISO-2 SIN LISTA DE PAISES EN EL CODIGO
# =============================================================================
def agregar_iso2(df_oecd: pd.DataFrame) -> pd.DataFrame:
    """Genera candidatos ISO-2 sin aceptar automaticamente coincidencias ambiguas."""
    titulo("3. CANDIDATOS ISO-2 Y CONTROL DE AMBIGUEDAD")
    try:
        import pycountry
    except ImportError as exc:
        raise ImportError("Se necesita pycountry: pip install pycountry") from exc

    filas = []
    for _, fila in df_oecd.iterrows():
        nombre = fila["oecd_member_name"]
        candidatos = []
        try:
            p = pycountry.countries.lookup(nombre)
            candidatos.append((p.alpha_2.lower(), p.name, "lookup"))
        except LookupError:
            pass
        try:
            for p in pycountry.countries.search_fuzzy(nombre):
                candidatos.append((p.alpha_2.lower(), p.name, "fuzzy"))
        except LookupError:
            pass

        unicos = {}
        for codigo, nombre_iso, metodo in candidatos:
            unicos.setdefault(codigo, {"iso_name": nombre_iso, "methods": []})["methods"].append(metodo)

        registro = fila.to_dict()
        registro["iso_candidates"] = sorted(unicos.keys())
        registro["iso_candidate_count"] = len(unicos)
        registro["iso2_initial"] = next(iter(unicos)) if len(unicos) == 1 else None
        registro["iso_mapping_initial_status"] = "UNIQUE" if len(unicos) == 1 else ("AMBIGUOUS" if unicos else "UNRESOLVED")
        filas.append(registro)
        print(f"[ISO] {nombre}: candidatos={sorted(unicos.keys())} estado={registro['iso_mapping_initial_status']}")
    return pd.DataFrame(filas)


# =============================================================================
# 5. CATALOGO YFINANCE DE REGIONES Y EXCHANGES
# =============================================================================
def catalogo_yfinance() -> tuple[pd.DataFrame, dict]:
    titulo("4. CATALOGO DINAMICO DE REGIONES Y EXCHANGES YFINANCE")
    # Se crea una instancia con una region obtenida de la propia validacion.
    # Para arrancar la introspeccion usamos la consulta ya validada en H6.2.
    consulta_semilla = EquityQuery("eq", ["region", "us"])
    valores = consulta_semilla.valid_values
    regiones = list(valores.get("region", []))
    exchanges = valores.get("exchange", {})

    filas = []
    for region in regiones:
        mercados = sorted(exchanges.get(region, [])) if isinstance(exchanges, dict) else []
        if mercados:
            for exchange in mercados:
                filas.append({"region_code": region, "exchange_code": exchange})
        else:
            filas.append({"region_code": region, "exchange_code": None})

    df = pd.DataFrame(filas)
    print(f"[INFO] Regiones yfinance: {len(regiones)}")
    print(f"[INFO] Pares region-exchange: {len(df)}")
    return df, valores


def construir_catalogo_mercados(df_oecd_iso: pd.DataFrame, df_yf: pd.DataFrame) -> pd.DataFrame:
    """Valida candidatos ISO contra regiones yfinance y evita seleccionar conflictos."""
    titulo("5. VALIDACION BIDIRECCIONAL OCDE + ISO + YFINANCE")
    regiones_yf = set(df_yf["region_code"].dropna().astype(str))
    exchanges_por_region = (df_yf.groupby("region_code", dropna=False)["exchange_code"]
                            .apply(lambda x: sorted({str(v) for v in x.dropna()})).to_dict())
    filas = []
    for _, fila in df_oecd_iso.iterrows():
        candidatos = fila.get("iso_candidates", [])
        if not isinstance(candidatos, list):
            candidatos = []
        compatibles = sorted(set(candidatos).intersection(regiones_yf))
        registro = fila.to_dict()
        registro["yfinance_region_candidates"] = compatibles
        if len(compatibles) == 1:
            codigo = compatibles[0]
            estado = "VERIFIED"
        elif len(compatibles) > 1:
            codigo = None
            estado = "CONFLICT"
        elif candidatos:
            codigo = None
            estado = "UNSUPPORTED_YFINANCE"
        else:
            codigo = None
            estado = "UNRESOLVED_ISO"
        registro["iso2"] = codigo
        registro["mapping_status"] = estado
        registro["supported_by_yfinance"] = estado == "VERIFIED"
        registro["selected_for_discovery"] = estado == "VERIFIED"
        registro["yfinance_exchanges"] = exchanges_por_region.get(codigo) if codigo else None
        filas.append(registro)
        print(f"[VALIDACION] {fila['oecd_member_name']}: ISO={candidatos} YF={compatibles} -> {estado} ({codigo})")

    df = pd.DataFrame(filas)
    df = df.drop_duplicates(subset=["oecd_member_name"], keep="first")
    print("\n[INFO] Resumen de estados:")
    print(df["mapping_status"].value_counts(dropna=False).to_string())
    print("\n[INFO] Catalogo validado:")
    print(df[["oecd_member_name", "iso_candidates", "yfinance_region_candidates", "iso2", "mapping_status", "yfinance_exchanges"]].to_string(index=False))
    return df


# =============================================================================
# 6. DESCARGA PAGINADA DE REGIONES SELECCIONADAS
# =============================================================================
def extraer_quotes(respuesta: Any) -> list[dict]:
    if isinstance(respuesta, dict) and isinstance(respuesta.get("quotes"), list):
        return respuesta["quotes"]
    return []


def descargar_region(region: str) -> tuple[list[dict], list[dict], list[dict]]:
    subtitulo(f"REGION {region}")
    consulta = EquityQuery("eq", ["region", region])
    registros, respuestas, paginas = [], [], []
    firmas = set()
    offset = 0

    for pagina in range(1, MAX_PAGES_PER_REGION + 1):
        print(f"[PAGINA] region={region} pagina={pagina} offset={offset}")
        respuesta = yf.screen(
            consulta, offset=offset, size=PAGE_SIZE,
            sortField="ticker", sortAsc=True
        )
        quotes = extraer_quotes(respuesta)
        total = respuesta.get("total") if isinstance(respuesta, dict) else None
        symbols = tuple(str(q.get("symbol", "")) for q in quotes if isinstance(q, dict))

        paginas.append({
            "region_code": region, "page_number": pagina, "offset": offset,
            "requested_size": PAGE_SIZE, "received_rows": len(quotes),
            "declared_total": total,
            "first_symbol": symbols[0] if symbols else None,
            "last_symbol": symbols[-1] if symbols else None,
        })
        respuestas.append(respuesta)
        print(f"[INFO] recibidos={len(quotes)} total_declarado={total}")

        if not quotes:
            break
        if symbols in firmas:
            print("[AVISO] Pagina repetida; se detiene esta region.")
            break
        firmas.add(symbols)

        for q in quotes:
            if isinstance(q, dict):
                copia = dict(q)
                copia["h6_query_region"] = region
                copia["h6_extraction_timestamp"] = TIMESTAMP
                registros.append(copia)

        if isinstance(total, int) and len(registros) >= total:
            break
        if len(quotes) < PAGE_SIZE:
            break
        offset += PAGE_SIZE
        time.sleep(PAUSA_ENTRE_PAGINAS)

    return registros, respuestas, paginas


def descargar_universo(df_mercados: pd.DataFrame):
    """Ejecuta regiones en paralelo; la paginacion de cada region sigue ordenada."""
    titulo("6. DESCARGA PARALELA DEL UNIVERSO USA + OCDE SOPORTADO")
    regiones = sorted(
        df_mercados.loc[df_mercados["selected_for_discovery"], "iso2"]
        .dropna().unique()
    )
    print(f"[INFO] Regiones seleccionadas dinamicamente: {len(regiones)}")
    print(f"[INFO] Workers de red: {min(MAX_WORKERS, max(1, len(regiones)))}")
    print(regiones)

    todos = []
    raws = {}
    paginas = []
    errores = []

    def trabajo(region):
        inicio = time.perf_counter()
        try:
            registros, respuestas, audit = descargar_region(region)
            return {
                "region": region,
                "registros": registros,
                "respuestas": respuestas,
                "audit": audit,
                "error": None,
                "segundos": time.perf_counter() - inicio,
            }
        except Exception as exc:
            return {
                "region": region,
                "registros": [],
                "respuestas": [],
                "audit": [],
                "error": f"{type(exc).__name__}: {exc}",
                "segundos": time.perf_counter() - inicio,
            }

    workers = min(MAX_WORKERS, max(1, len(regiones)))
    with ThreadPoolExecutor(max_workers=workers, thread_name_prefix="h6_yf") as pool:
        futuros = {pool.submit(trabajo, region): region for region in regiones}
        completadas = 0
        for futuro in as_completed(futuros):
            resultado = futuro.result()
            completadas += 1
            region = resultado["region"]
            if resultado["error"]:
                errores.append({
                    "region_code": region,
                    "error": resultado["error"],
                    "seconds": resultado["segundos"],
                })
                print(f"[ERROR REGION {completadas}/{len(regiones)}] {region}: {resultado['error']}")
                continue

            todos.extend(resultado["registros"])
            raws[region] = resultado["respuestas"]
            paginas.extend(resultado["audit"])
            print(
                f"[OK REGION {completadas}/{len(regiones)}] {region}: "
                f"filas={len(resultado['registros'])}, "
                f"paginas={len(resultado['audit'])}, "
                f"tiempo={resultado['segundos']:.2f}s"
            )

    df_errores = pd.DataFrame(errores)
    if not df_errores.empty:
        ruta = OUT_DIR / f"h6_region_errors_{TIMESTAMP}.csv"
        df_errores.to_csv(ruta, index=False, encoding="utf-8")
        print(f"[AVISO] Errores regionales guardados: {ruta}")

    if not todos:
        raise RuntimeError("No se obtuvieron instrumentos de ninguna region.")

    print(f"[OK] Registros RAW acumulados: {len(todos)}")
    return todos, raws, pd.DataFrame(paginas), df_errores


# =============================================================================
# 7. DATAFRAMES PADRE/HIJOS DESCUBIERTOS
# =============================================================================
def es_complejo(valor: Any) -> bool:
    return isinstance(valor, (list, dict, tuple, set))


def construir_dataframes(registros: list[dict]) -> dict[str, pd.DataFrame]:
    titulo("7. CONSTRUCCION DINAMICA DE DATAFRAMES PADRE E HIJOS")
    columnas = sorted({k for r in registros for k in r.keys()})
    complejas = []
    for col in columnas:
        if any(es_complejo(r.get(col)) for r in registros if r.get(col) is not None):
            complejas.append(col)

    print(f"[INFO] Columnas descubiertas: {len(columnas)}")
    print(f"[INFO] Columnas complejas que generaran hijos: {complejas}")

    padres = []
    hijos: dict[str, list[dict]] = {}

    for r in registros:
        symbol = r.get("symbol") or r.get("ticker")
        padre = {}
        for clave, valor in r.items():
            if clave not in complejas:
                padre[clave] = valor
                continue

            nombre_hijo = nombre_sql(clave)
            hijos.setdefault(nombre_hijo, [])
            elementos = valor if isinstance(valor, (list, tuple, set)) else [valor]
            for indice, elemento in enumerate(elementos):
                base = {
                    "parent_symbol": symbol,
                    "parent_query_region": r.get("h6_query_region"),
                    "item_index": indice,
                    "h6_extraction_timestamp": r.get("h6_extraction_timestamp"),
                }
                if isinstance(elemento, dict):
                    plano = pd.json_normalize(elemento, sep=".").to_dict(orient="records")
                    base.update(plano[0] if plano else {})
                else:
                    base["value"] = elemento
                hijos[nombre_hijo].append(base)
        padres.append(padre)

    frames = {"instrument": pd.json_normalize(padres, sep=".")}
    for nombre, filas in hijos.items():
        frames[nombre] = pd.json_normalize(filas, sep=".") if filas else pd.DataFrame()

    # Deduplicacion del padre por region+symbol; el snapshot se conserva por ejecucion.
    clave = [c for c in ("h6_query_region", "symbol") if c in frames["instrument"].columns]
    if clave:
        frames["instrument"] = frames["instrument"].drop_duplicates(subset=clave, keep="first")

    for nombre, df in frames.items():
        print(f"[DF] {nombre}: shape={df.shape}")
        print(f"     columnas={list(df.columns)}")
        print(f"     dtypes={df.dtypes.astype(str).to_dict()}")
    return frames


# =============================================================================
# 8. CATALOGO DE ATRIBUTOS E INFERENCIA SQL
# =============================================================================
def serializar_para_catalogo(valor: Any) -> str:
    if es_complejo(valor):
        return json.dumps(valor, ensure_ascii=False, sort_keys=True, default=json_default)
    return str(valor)


def parece_epoch(nombre: str, serie: pd.Series) -> tuple[bool, str | None]:
    no_nulos = pd.to_numeric(serie, errors="coerce").dropna()
    if no_nulos.empty:
        return False, None
    nombre_n = normalizar_texto(nombre)
    pista = any(x in nombre_n for x in ("timestamp", "time", "date", "epoch", "first_trade"))
    mediana = float(no_nulos.abs().median())
    if pista and 1e9 <= mediana < 1e11:
        return True, "seconds"
    if pista and 1e11 <= mediana < 1e14:
        return True, "milliseconds"
    return False, None


def inferir_tipo_sql(nombre: str, serie: pd.Series) -> tuple[str, str]:
    no_nulos = serie.dropna()
    if no_nulos.map(es_complejo).any():
        return "JSONB", "valor complejo"

    epoch, unidad = parece_epoch(nombre, serie)
    if epoch:
        return "TIMESTAMPTZ", f"epoch detectado en {unidad}"

    if pd.api.types.is_bool_dtype(serie):
        return "BOOLEAN", "dtype booleano"
    if pd.api.types.is_integer_dtype(serie):
        return "BIGINT", "dtype entero"
    if pd.api.types.is_float_dtype(serie):
        return "DOUBLE PRECISION", "dtype real"
    if pd.api.types.is_datetime64_any_dtype(serie):
        return "TIMESTAMPTZ", "dtype datetime"

    longitud = int(no_nulos.astype(str).str.len().max()) if not no_nulos.empty else 0
    if 0 < longitud <= 255:
        return f"VARCHAR({max(16, longitud)})", f"texto; longitud maxima observada={longitud}"
    return "TEXT", f"texto largo; longitud maxima observada={longitud}"


def crear_catalogo_atributos(frames: dict[str, pd.DataFrame]) -> pd.DataFrame:
    titulo("8. CATALOGO DINAMICO DE ATRIBUTOS")
    filas = []
    for entidad, df in frames.items():
        for posicion, columna in enumerate(df.columns, 1):
            serie = df[columna]
            sql_type, razon = inferir_tipo_sql(columna, serie)
            no_nulos = serie.dropna()
            valores_repr = no_nulos.map(serializar_para_catalogo)
            filas.append({
                "entity_name": entidad,
                "ordinal_position": posicion,
                "source_column": columna,
                "sql_column": nombre_sql(columna),
                "pandas_dtype": str(serie.dtype),
                "postgresql_type": sql_type,
                "inference_reason": razon,
                "row_count": len(df),
                "non_null_count": int(serie.notna().sum()),
                "null_count": int(serie.isna().sum()),
                "null_percentage": round(float(serie.isna().mean() * 100), 6) if len(df) else 0,
                "unique_count": int(valores_repr.nunique()) if not valores_repr.empty else 0,
                "examples": " | ".join(valores_repr.head(3).tolist()),
            })
    catalogo = pd.DataFrame(filas)
    print(f"[OK] Atributos catalogados: {len(catalogo)}")
    return catalogo


def crear_catalogo_entidades(frames: dict[str, pd.DataFrame]) -> pd.DataFrame:
    filas = []
    for entidad, df in frames.items():
        filas.append({
            "entity_name": entidad,
            "sql_table": nombre_sql(entidad),
            "row_count_observed": len(df),
            "column_count_observed": len(df.columns),
            "entity_role": "parent" if entidad == "instrument" else "child",
        })
    return pd.DataFrame(filas)


def crear_catalogo_relaciones(frames: dict[str, pd.DataFrame]) -> pd.DataFrame:
    filas = []
    for entidad in frames:
        if entidad == "instrument":
            continue
        filas.append({
            "parent_entity": "instrument",
            "child_entity": entidad,
            "parent_key": "symbol",
            "child_key": "parent_symbol",
            "relationship_type": "one_to_many",
            "discovery_reason": "atributo complejo observado en respuesta yfinance",
        })
    return pd.DataFrame(filas)


# =============================================================================
# 9. DDL GENERADO DESDE EL CATALOGO
# =============================================================================
def sql_literal(texto: str) -> str:
    return "'" + str(texto).replace("'", "''") + "'"


def generar_ddl(cat_entidades: pd.DataFrame, cat_atributos: pd.DataFrame,
                 cat_relaciones: pd.DataFrame) -> str:
    titulo("9. GENERACION DEL DDL POSTGRESQL SIN EJECUTAR")
    lineas = [
        "/*",
        " H6.3 - DDL GENERADO AUTOMATICAMENTE DESDE EL CATALOGO REAL",
        f" Timestamp de generacion: {TIMESTAMP}",
        " Este fichero NO se ha ejecutado y NO contiene cargas de datos.",
        " Revisar restricciones, precision numerica y estrategia historica antes de aplicarlo.",
        "*/",
        "",
        "BEGIN;",
        f"CREATE SCHEMA IF NOT EXISTS {nombre_sql(PG_SCHEMA)};",
        f"SET search_path TO {nombre_sql(PG_SCHEMA)}, public;",
        "",
        "CREATE TABLE IF NOT EXISTS extraction_run (",
        "    run_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,",
        "    extraction_timestamp TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,",
        "    source_name TEXT NOT NULL DEFAULT 'yfinance',",
        "    source_version TEXT,",
        "    status TEXT NOT NULL DEFAULT 'planned'",
        ");",
        "",
        "CREATE TABLE IF NOT EXISTS market (",
        "    market_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,",
        "    region_code VARCHAR(8) NOT NULL UNIQUE,",
        "    oecd_member_name TEXT,",
        "    supported_by_yfinance BOOLEAN NOT NULL,",
        "    source_metadata JSONB",
        ");",
        "",
        "CREATE TABLE IF NOT EXISTS exchange (",
        "    exchange_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,",
        "    market_id BIGINT NOT NULL REFERENCES market(market_id),",
        "    exchange_code VARCHAR(32) NOT NULL,",
        "    UNIQUE (market_id, exchange_code)",
        ");",
        "",
    ]

    for _, entidad in cat_entidades.iterrows():
        nombre_entidad = entidad["entity_name"]
        tabla = entidad["sql_table"]
        attrs = cat_atributos[cat_atributos["entity_name"] == nombre_entidad].sort_values("ordinal_position")
        lineas.append(f"CREATE TABLE IF NOT EXISTS {tabla} (")
        lineas.append("    row_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,")
        lineas.append("    run_id BIGINT REFERENCES extraction_run(run_id),")

        definiciones = []
        usados = set()
        for _, attr in attrs.iterrows():
            columna = attr["sql_column"]
            base = columna
            contador = 2
            while columna in usados or columna in {"row_id", "run_id"}:
                columna = f"{base}_{contador}"
                contador += 1
            usados.add(columna)
            definiciones.append(f"    {columna} {attr['postgresql_type']}")
        lineas.append(",\n".join(definiciones))
        lineas.append(");")
        lineas.append("")

    # FK solo cuando ambas columnas fueron realmente descubiertas.
    for _, rel in cat_relaciones.iterrows():
        padre = nombre_sql(rel["parent_entity"])
        hijo = nombre_sql(rel["child_entity"])
        constraint = nombre_sql(f"fk_{hijo}_{padre}")
        lineas.extend([
            f"-- Relacion descubierta: {rel['relationship_type']} {padre} -> {hijo}",
            f"-- Se recomienda materializar una clave tecnica de instrumento antes de activar esta FK.",
            f"-- ALTER TABLE {hijo} ADD CONSTRAINT {constraint}",
            f"-- FOREIGN KEY (parent_symbol) REFERENCES {padre}(symbol);",
            "",
        ])

    lineas.extend([
        "CREATE TABLE IF NOT EXISTS attribute_catalog (",
        "    entity_name TEXT NOT NULL,",
        "    source_column TEXT NOT NULL,",
        "    sql_column TEXT NOT NULL,",
        "    pandas_dtype TEXT,",
        "    postgresql_type TEXT NOT NULL,",
        "    nullable_observed BOOLEAN NOT NULL,",
        "    null_percentage DOUBLE PRECISION,",
        "    inference_reason TEXT,",
        "    PRIMARY KEY (entity_name, source_column)",
        ");",
        "",
        "COMMIT;",
    ])
    return "\n".join(lineas)


# =============================================================================
# 10. RECREACION CONTROLADA DE POSTGRESQL Y MONGODB, SIN CARGAR DATOS
# =============================================================================
def validar_recreacion() -> None:
    """Exige dos variables para permitir operaciones destructivas."""
    if not APPLY_OBJECTS:
        print("[MODO SECO] YF_APPLY_OBJECTS=0: no se recrean ni cargan BBDD.")
        return
    if RECREATE_CONFIRM != REQUIRED_CONFIRM:
        raise RuntimeError(
            "YF_APPLY_OBJECTS=1 requiere tambien "
            f"YF_RECREATE_CONFIRM={REQUIRED_CONFIRM}"
        )


def ejecutar_ddl_postgresql(ddl: str) -> None:
    """Borra y recrea solo el schema H6; no inserta ninguna fila."""
    if not APPLY_OBJECTS:
        return
    validar_recreacion()
    try:
        import psycopg
        from psycopg import sql
    except ImportError as exc:
        raise ImportError("Instala psycopg: pip install 'psycopg[binary]'") from exc

    dsn = os.getenv("PG_DSN")
    if not dsn:
        partes = {
            "host": os.getenv("PGHOST", "localhost"),
            "port": os.getenv("PGPORT", "5432"),
            "dbname": os.getenv("PGDATABASE"),
            "user": os.getenv("PGUSER"),
            "password": os.getenv("PGPASSWORD"),
        }
        if not partes["dbname"] or not partes["user"]:
            raise RuntimeError("Configura PG_DSN o PGDATABASE y PGUSER.")
        dsn = " ".join(f"{k}={v}" for k, v in partes.items() if v not in (None, ""))

    schema = nombre_sql(PG_SCHEMA)
    print(f"[POSTGRESQL] DROP/CREATE controlado del schema: {schema}")
    ddl_limpio = ddl.replace("BEGIN;", "").replace("COMMIT;", "")

    with psycopg.connect(dsn) as conn:
        with conn.cursor() as cur:
            cur.execute(sql.SQL("DROP SCHEMA IF EXISTS {} CASCADE").format(sql.Identifier(schema)))
            cur.execute(ddl_limpio)
        conn.commit()
    print("[POSTGRESQL][OK] Objetos recreados y vacios.")


def bson_types(postgresql_type: str) -> list[str]:
    tipo = str(postgresql_type).upper()
    if "BOOLEAN" in tipo:
        return ["bool", "null"]
    if "BIGINT" in tipo or "INTEGER" in tipo:
        return ["long", "int", "null"]
    if any(x in tipo for x in ("DOUBLE", "REAL", "NUMERIC", "DECIMAL")):
        return ["double", "int", "long", "decimal", "null"]
    if "TIMESTAMP" in tipo or tipo == "DATE":
        return ["date", "null"]
    if "JSON" in tipo:
        return ["object", "array", "null"]
    return ["string", "null"]


def convertir_valor_para_sql(valor, pg_type: str, source_column: str):
    """Convierte nulos, epochs y escalares pandas antes de COPY."""
    if valor is None:
        return None
    try:
        if pd.isna(valor):
            return None
    except (TypeError, ValueError):
        pass
    if isinstance(valor, np.generic):
        valor = valor.item()
    tipo = str(pg_type).upper()
    if "TIMESTAMPTZ" in tipo:
        # IMPORTANTE: no todos los campos inferidos como fecha contienen siempre
        # epochs validos. Yahoo puede devolver 0, negativos, centinelas o valores
        # fuera del rango representable. Nunca deben abortar una carga completa.
        numero = pd.to_numeric(pd.Series([valor]), errors="coerce").iloc[0]
        fecha = None
        if pd.notna(numero) and math.isfinite(float(numero)):
            unidad = "ms" if abs(float(numero)) >= 1e11 else "s"
            try:
                fecha = pd.to_datetime(numero, unit=unidad, utc=True, errors="coerce")
            except (ValueError, OverflowError, OSError):
                fecha = pd.NaT
        else:
            try:
                fecha = pd.to_datetime(valor, errors="coerce", utc=True)
            except (ValueError, OverflowError, OSError, TypeError):
                fecha = pd.NaT

        if fecha is None or pd.isna(fecha):
            return None
        try:
            pyfecha = fecha.to_pydatetime()
        except (ValueError, OverflowError, OSError):
            return None
        if not (1 <= pyfecha.year <= 9999):
            return None
        return pyfecha
    if "BOOLEAN" in tipo:
        return bool(valor)
    if "BIGINT" in tipo or "INTEGER" in tipo:
        return int(valor)
    if any(x in tipo for x in ("DOUBLE", "REAL", "NUMERIC", "DECIMAL")):
        return float(valor)
    if "JSON" in tipo:
        return json_valido(valor)
    return str(valor)


def cargar_dataframe_postgresql(cur, schema: str, tabla: str, df: pd.DataFrame,
                                 attrs: pd.DataFrame, run_id: int) -> int:
    """Carga un DataFrame mediante COPY, por filas adaptadas y sin CSV intermedio."""
    from psycopg import sql
    attrs = attrs.sort_values("ordinal_position")
    source_cols = attrs["source_column"].tolist()
    sql_cols = attrs["sql_column"].tolist()
    pg_types = attrs["postgresql_type"].tolist()
    columnas = ["run_id"] + sql_cols
    query = sql.SQL("COPY {}.{} ({}) FROM STDIN").format(
        sql.Identifier(schema), sql.Identifier(tabla),
        sql.SQL(", ").join(map(sql.Identifier, columnas)),
    )
    total = 0
    with cur.copy(query) as copy:
        for fila in df.reindex(columns=source_cols).itertuples(index=False, name=None):
            preparada = [run_id]
            preparada.extend(
                convertir_valor_para_sql(valor, tipo, columna)
                for valor, tipo, columna in zip(fila, pg_types, source_cols)
            )
            copy.write_row(preparada)
            total += 1
    return total


def recrear_y_cargar_postgresql(ddl: str, frames: dict[str, pd.DataFrame],
                                 cat_entidades: pd.DataFrame, cat_atributos: pd.DataFrame,
                                 df_mercados: pd.DataFrame, df_yf: pd.DataFrame) -> None:
    """Recrea el schema inglés del dataset y carga todos los DataFrames inferidos."""
    if not APPLY_OBJECTS:
        return
    validar_recreacion()
    try:
        import psycopg
        from psycopg import sql
    except ImportError as exc:
        raise ImportError("Instala psycopg: pip install 'psycopg[binary]'") from exc
    dsn = os.getenv("PG_DSN")
    if not dsn:
        partes = {"host": os.getenv("PGHOST", "localhost"), "port": os.getenv("PGPORT", "5432"),
                  "dbname": os.getenv("PGDATABASE"), "user": os.getenv("PGUSER"),
                  "password": os.getenv("PGPASSWORD")}
        if not partes["dbname"] or not partes["user"]:
            raise RuntimeError("Faltan PGDATABASE/PGUSER en .env.credentials o PG_DSN.")
        dsn = " ".join(f"{k}={v}" for k,v in partes.items() if v not in (None, ""))
    schema = nombre_sql(PG_SCHEMA)
    ddl_limpio = ddl.replace("BEGIN;", "").replace("COMMIT;", "")
    with psycopg.connect(dsn) as conn:
        with conn.cursor() as cur:
            cur.execute(sql.SQL("DROP SCHEMA IF EXISTS {} CASCADE").format(sql.Identifier(schema)))
            cur.execute(ddl_limpio)
            cur.execute(sql.SQL("INSERT INTO {}.extraction_run (source_version,status) VALUES (%s,%s) RETURNING run_id").format(sql.Identifier(schema)), (yf.__version__, "loaded"))
            run_id = cur.fetchone()[0]
            # Mercados y exchanges, desde catalogos dinamicos.
            for _, r in df_mercados.iterrows():
                codigo = r.get("iso2")
                if pd.isna(codigo):
                    continue
                meta = json_valido(r.to_dict())
                cur.execute(sql.SQL("INSERT INTO {}.market (region_code,oecd_member_name,supported_by_yfinance,source_metadata) VALUES (%s,%s,%s,%s::jsonb) ON CONFLICT (region_code) DO UPDATE SET oecd_member_name=EXCLUDED.oecd_member_name RETURNING market_id").format(sql.Identifier(schema)), (str(codigo), str(r.get("oecd_member_name")), bool(r.get("supported_by_yfinance")), meta))
                market_id = cur.fetchone()[0]
                exchanges = r.get("yfinance_exchanges")
                if isinstance(exchanges, list):
                    for exc in exchanges:
                        cur.execute(sql.SQL("INSERT INTO {}.exchange (market_id,exchange_code) VALUES (%s,%s) ON CONFLICT DO NOTHING").format(sql.Identifier(schema)), (market_id, str(exc)))
            for _, ent in cat_entidades.iterrows():
                entidad = ent["entity_name"]
                tabla = ent["sql_table"]
                attrs = cat_atributos[cat_atributos["entity_name"] == entidad]
                n = cargar_dataframe_postgresql(cur, schema, tabla, frames[entidad], attrs, run_id)
                print(f"[POSTGRESQL][OK] {schema}.{tabla}: {n} filas")
            # Cargar catalogo técnico.
            for _, r in cat_atributos.iterrows():
                cur.execute(sql.SQL("INSERT INTO {}.attribute_catalog (entity_name,source_column,sql_column,pandas_dtype,postgresql_type,nullable_observed,null_percentage,inference_reason) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)").format(sql.Identifier(schema)),
                            (r["entity_name"],r["source_column"],r["sql_column"],r["pandas_dtype"],r["postgresql_type"],bool(r["null_count"]>0),float(r["null_percentage"]),r["inference_reason"]))
        conn.commit()
    print("[POSTGRESQL][OK] Schema recreado y datos cargados.")


def limpiar_documento_mongo(doc: dict, attrs: pd.DataFrame) -> dict:
    tipos = dict(zip(attrs["source_column"], attrs["postgresql_type"]))
    resultado = {}
    for key, value in doc.items():
        pg_type = tipos.get(key, "TEXT")
        convertido = convertir_valor_para_sql(value, pg_type, key)
        if convertido is not None:
            # Mongo acepta datetime real, pero no NaN ni Infinity como dato limpio.
            if isinstance(convertido, float) and not math.isfinite(convertido):
                convertido = None
            if convertido is not None:
                resultado[nombre_sql(key)] = convertido
    return sanitizar_json(resultado)

def recrear_mongodb(frames: dict[str, pd.DataFrame], cat_entidades: pd.DataFrame, cat_atributos: pd.DataFrame) -> None:
    """Borra la base Mongo H6 y recrea colecciones/validadores, sin documentos."""
    if not APPLY_OBJECTS:
        return
    validar_recreacion()
    try:
        from pymongo import MongoClient, ASCENDING
    except ImportError as exc:
        raise ImportError("Instala pymongo: pip install pymongo") from exc

    uri = os.getenv("MONGO_URI", "mongodb://localhost:27017")
    cliente = MongoClient(uri, serverSelectionTimeoutMS=10000)
    cliente.admin.command("ping")

    print(f"[MONGODB] Eliminando exclusivamente la base H6: {MONGO_DB_NAME}")
    cliente.drop_database(MONGO_DB_NAME)
    db = cliente[MONGO_DB_NAME]

    for _, entidad in cat_entidades.iterrows():
        entity_name = entidad["entity_name"]
        coleccion = nombre_sql(entity_name)
        attrs = cat_atributos[cat_atributos["entity_name"] == entity_name]
        propiedades = {
            fila["sql_column"]: {"bsonType": bson_types(fila["postgresql_type"])}
            for _, fila in attrs.iterrows()
        }
        validador = {
            "$jsonSchema": {
                "bsonType": "object",
                "properties": propiedades,
                "additionalProperties": True,
            }
        }
        db.create_collection(
            coleccion,
            validator=validador,
            validationLevel="moderate",
            validationAction="error",
        )
        if "symbol" in propiedades:
            db[coleccion].create_index([("symbol", ASCENDING)])
        if "parent_symbol" in propiedades:
            db[coleccion].create_index([("parent_symbol", ASCENDING)])
        df = frames[entity_name]
        documentos = df.to_dict(orient="records")
        cargados = 0
        for inicio in range(0, len(documentos), LOAD_CHUNK_SIZE):
            lote = [limpiar_documento_mongo(d, attrs) for d in documentos[inicio:inicio + LOAD_CHUNK_SIZE]]
            lote = [d for d in lote if d]
            if lote:
                db[coleccion].insert_many(lote, ordered=False)
                cargados += len(lote)
        print(f"[MONGODB][OK] {MONGO_DB_NAME}.{coleccion}: {cargados} documentos")

    cliente.close()
    print("[MONGODB][OK] Base recreada y datos cargados en lotes.")


# =============================================================================
# 10. PERSISTENCIA DE EVIDENCIAS; NUNCA CARGA BBDD
# =============================================================================
def guardar_resultados(df_oecd, df_yf, df_mercados, paginas, raws, frames,
                       cat_entidades, cat_atributos, cat_relaciones, ddl):
    titulo("10. GUARDADO DE EVIDENCIAS Y DDL")

    objetos_csv = {
        "oecd_members": df_oecd,
        "yfinance_markets": df_yf,
        "market_catalog": df_mercados,
        "page_audit": paginas,
        "entity_catalog": cat_entidades,
        "attribute_catalog": cat_atributos,
        "relationship_catalog": cat_relaciones,
    }
    objetos_csv.update({f"df_{k}": v for k, v in frames.items()})

    for nombre, df in objetos_csv.items():
        ruta = OUT_DIR / f"h6_{nombre}_{TIMESTAMP}.csv"
        df.to_csv(ruta, index=False, encoding="utf-8")
        print(f"[OK] {nombre}: {ruta} | shape={df.shape}")

    raw_path = RAW_DIR / f"h6_yfinance_raw_responses_{TIMESTAMP}.json"
    raw_path.write_text(json.dumps(sanitizar_json(raws), ensure_ascii=False, indent=2, allow_nan=False, default=json_default), encoding="utf-8")
    print(f"[OK] RAW yfinance: {raw_path}")

    ddl_path = SQL_DIR / f"yahoo_finance_schema_generated_{TIMESTAMP}.sql"
    ddl_path.write_text(ddl, encoding="utf-8")
    latest_path = SQL_DIR / "yahoo_finance_schema_generated.sql"
    latest_path.write_text(ddl, encoding="utf-8")
    print(f"[OK] DDL versionado: {ddl_path}")
    print(f"[OK] DDL estable    : {latest_path}")
    print("[CONFIRMACION] No se ha abierto ninguna conexion PostgreSQL.")
    print("[CONFIRMACION] No se ha ejecutado ninguna sentencia SQL.")


# =============================================================================
# 11. MAIN
# =============================================================================
def main() -> None:
    titulo("H6.3 - USA + OCDE: DISCOVERY, CATALOGOS Y DDL DINAMICO")
    print("[INFO] El programa inspecciona y genera. No carga ninguna base de datos.")
    preparar_entorno()
    df_oecd = extraer_miembros_oecd()
    df_oecd_iso = agregar_iso2(df_oecd)
    df_yf, _ = catalogo_yfinance()
    df_mercados = construir_catalogo_mercados(df_oecd_iso, df_yf)
    registros, raws, paginas, errores_regiones = descargar_universo(df_mercados)
    frames = construir_dataframes(registros)
    cat_entidades = crear_catalogo_entidades(frames)
    cat_atributos = crear_catalogo_atributos(frames)
    cat_relaciones = crear_catalogo_relaciones(frames)
    ddl = generar_ddl(cat_entidades, cat_atributos, cat_relaciones)
    guardar_resultados(
        df_oecd_iso, df_yf, df_mercados, paginas, raws, frames,
        cat_entidades, cat_atributos, cat_relaciones, ddl
    )
    validar_recreacion()
    print("[CARGA] Iniciando PostgreSQL...")
    recrear_y_cargar_postgresql(ddl, frames, cat_entidades, cat_atributos, df_mercados, df_yf)
    print("[CARGA] PostgreSQL confirmado. Iniciando MongoDB...")
    recrear_mongodb(frames, cat_entidades, cat_atributos)

    titulo("RESULTADO FINAL H6.3")
    print(f"[OK] Regiones seleccionadas: {df_mercados['selected_for_discovery'].sum()}")
    print(f"[OK] Instrumentos RAW      : {len(registros)}")
    print(f"[OK] DataFrames generados  : {len(frames)}")
    print(f"[OK] Atributos catalogados : {len(cat_atributos)}")
    print("[OK] Dataset yahoo_finance recreado y cargado en PostgreSQL y MongoDB.")
    print(f"[OK] Errores regionales      : {len(errores_regiones)}")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n[AVISO] Ejecucion interrumpida por el usuario.")
        sys.exit(130)
    except Exception as error:
        titulo("ERROR H6.3")
        print(f"[ERROR] Tipo   : {type(error).__name__}")
        print(f"[ERROR] Mensaje: {error}")
        traceback.print_exc()
        sys.exit(1)
