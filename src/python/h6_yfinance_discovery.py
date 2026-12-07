# -*- coding: utf-8 -*-
"""
===============================================================================
H6.2 - DESCUBRIMIENTO DEL UNIVERSO DE ACCIONES DE ESPANA CON YFINANCE
===============================================================================

OBJETIVO
--------
Antes de descargar historicos, opciones y estados financieros de cientos de
activos, esta practica intenta construir una TABLA MAESTRA DE INSTRUMENTOS.

La estrategia es deliberadamente exploratoria:
  1. inspeccionar la version y capacidades de yfinance instaladas;
  2. inspeccionar los valores admitidos por EquityQuery para `region`;
  3. localizar candidatos relacionados con Espana sin inventar el codigo;
  4. ejecutar un screener de acciones para la region elegida;
  5. paginar mientras Yahoo/yfinance siga devolviendo resultados;
  6. conservar TODOS los atributos recibidos, no solo una lista prefijada;
  7. deduplicar por ticker/symbol;
  8. generar tabla maestra, catalogo de atributos, nulos y distribuciones;
  9. dejar evidencia de limites, errores y numero de filas de cada pagina.

IMPORTANTE
----------
- Este script NO afirma de antemano que Yahoo permita enumerar absolutamente
  todo el mercado espanol.
- `screen()` documenta un maximo de 250 resultados por llamada. Por ello se
  intenta paginar y se registra exactamente la respuesta obtenida.
- El codigo NO descarga todavia history(), options ni financial statements de
  cada empresa. Primero construimos el universo y estudiamos sus atributos.
- No se carga aun PostgreSQL ni MongoDB. Los CSV/JSON producidos serviran para
  decidir despues el modelo relacional y documental.
- Si el valor regional de Espana no aparece entre los valores validos de la
  version instalada, el programa se detiene en lugar de inventarlo.

SALIDAS
-------
datos/raw/yfinance/market_discovery/
    h6_spain_equities_raw_<timestamp>.json

salidas/yfinance/market_discovery/
    h6_spain_equities_master_<timestamp>.csv
    h6_spain_attribute_catalog_<timestamp>.csv
    h6_spain_nulls_<timestamp>.csv
    h6_spain_pages_<timestamp>.csv
    h6_spain_exchanges_<timestamp>.csv
    h6_spain_quote_types_<timestamp>.csv
    h6_spain_sectors_<timestamp>.csv
    h6_spain_industries_<timestamp>.csv
    h6_spain_summary_<timestamp>.txt
===============================================================================
"""

import json
import platform
import sys
import time
import traceback
from datetime import datetime, date
from pathlib import Path
from typing import Any

import numpy as np
import pandas as pd
import yfinance as yf

try:
    from yfinance import EquityQuery
except ImportError as exc:
    raise ImportError(
        "La version instalada de yfinance no expone EquityQuery. "
        "Actualiza yfinance antes de ejecutar H6.2."
    ) from exc

# =============================================================================
# 1. CONFIGURACION
# =============================================================================
PAIS_OBJETIVO = "Espana"
PAGE_SIZE = 250
MAX_PAGES = 100
PAUSA_ENTRE_PAGINAS = 0.50

REPO_ROOT = Path(__file__).resolve().parents[2]
RAW_DIR = REPO_ROOT / "datos" / "raw" / "yfinance" / "market_discovery"
OUT_DIR = REPO_ROOT / "salidas" / "yfinance" / "market_discovery"
TIMESTAMP = datetime.now().strftime("%Y%m%d_%H%M%S")

pd.set_option("display.max_columns", 200)
pd.set_option("display.width", 220)
pd.set_option("display.max_rows", 100)


def titulo(txt: str) -> None:
    print("\n" + "=" * 100)
    print(txt)
    print("=" * 100)


def subtitulo(txt: str) -> None:
    print("\n" + "-" * 100)
    print(txt)
    print("-" * 100)


def json_default(obj: Any) -> Any:
    if isinstance(obj, (datetime, date, pd.Timestamp)):
        return obj.isoformat()
    if isinstance(obj, np.generic):
        return obj.item()
    if isinstance(obj, np.ndarray):
        return obj.tolist()
    if pd.isna(obj):
        return None
    return str(obj)


def preparar_entorno() -> None:
    titulo("1. ENTORNO DE EJECUCION")
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    print(f"[INFO] Fecha/hora            : {datetime.now().isoformat()}")
    print(f"[INFO] Sistema               : {platform.platform()}")
    print(f"[INFO] Python                : {sys.version.split()[0]}")
    print(f"[INFO] pandas                : {pd.__version__}")
    print(f"[INFO] NumPy                 : {np.__version__}")
    print(f"[INFO] yfinance              : {yf.__version__}")
    print(f"[INFO] Pais objetivo         : {PAIS_OBJETIVO}")
    print(f"[INFO] Tamano pagina         : {PAGE_SIZE}")
    print(f"[INFO] Directorio RAW        : {RAW_DIR}")
    print(f"[INFO] Directorio resultados : {OUT_DIR}")


# =============================================================================
# 2. DESCUBRIR EL VALOR REAL DE `region`
# =============================================================================
def obtener_regiones_validas() -> list[str]:
    """Obtiene valid_values desde una INSTANCIA de EquityQuery."""
    titulo("2. DESCUBRIMIENTO DE REGIONES VALIDAS")
    print("[INFO] En yfinance 1.8.0 valid_values es una property de la instancia.")
    print("[INFO] Creamos primero una consulta valida para Espana: region == es.")

    q_prueba = EquityQuery("eq", ["region", "es"])
    valid_values = q_prueba.valid_values

    print(f"[INFO] Tipo de q.valid_values: {type(valid_values).__name__}")
    print(f"[INFO] Claves disponibles: {list(valid_values.keys())}")

    valor_region = valid_values.get("region", [])
    regiones = sorted({str(x) for x in list(valor_region)})

    print(f"[INFO] Numero de regiones validas: {len(regiones)}")
    print(f"[INFO] Espana ('es') presente: {'es' in regiones}")

    exchange_map = valid_values.get("exchange", {})
    exchanges_es = sorted(exchange_map.get("es", [])) if isinstance(exchange_map, dict) else []
    print(f"[INFO] Exchanges asociados a es: {exchanges_es}")

    return regiones


def elegir_region_espana(regiones: list[str]) -> str:
    """Selecciona 'es' solo despues de comprobar que la instancia lo declara valido."""
    subtitulo("BUSQUEDA DEL IDENTIFICADOR REGIONAL DE ESPANA")
    if "es" not in regiones:
        raise RuntimeError("La instancia EquityQuery no declara 'es' como region valida.")
    print("[OK] Identificador regional validado por yfinance: es")
    return "es"


# =============================================================================
# 3. NORMALIZACION DE LA RESPUESTA DEL SCREENER
# =============================================================================
def extraer_quotes(respuesta: Any) -> list[dict]:
    """Extrae la lista de instrumentos conservando todos los campos recibidos."""
    if not isinstance(respuesta, dict):
        raise TypeError(f"Respuesta inesperada de screen(): {type(respuesta).__name__}")

    print(f"[DEBUG] Claves superiores de la respuesta: {list(respuesta.keys())}")

    # En versiones actuales suele aparecer `quotes`, pero evitamos asumirlo
    # ciegamente y buscamos tambien un nivel anidado si fuese necesario.
    if isinstance(respuesta.get("quotes"), list):
        return respuesta["quotes"]

    for clave, valor in respuesta.items():
        if isinstance(valor, dict) and isinstance(valor.get("quotes"), list):
            print(f"[INFO] Lista quotes localizada dentro de la clave: {clave}")
            return valor["quotes"]

    print("[AVISO] No se encontro ninguna lista `quotes` en la respuesta.")
    return []


# =============================================================================
# 4. PAGINACION DEL UNIVERSO
# =============================================================================
def descargar_universo(region: str):
    titulo("3. DESCARGA PAGINADA DEL UNIVERSO DE ACCIONES")
    print(f"[INFO] Construyendo EquityQuery: region == {region}")

    consulta = EquityQuery("eq", ["region", region])

    todos = []
    respuestas_raw = []
    paginas = []
    offset = 0
    pagina_num = 1
    firmas_previas = set()

    while pagina_num <= MAX_PAGES:
        print("\n" + "." * 100)
        print(f"[PAGINA] numero={pagina_num} offset={offset} size={PAGE_SIZE}")

        respuesta = yf.screen(
            consulta,
            offset=offset,
            size=PAGE_SIZE,
            sortField="ticker",
            sortAsc=True,
        )

        respuestas_raw.append(respuesta)
        quotes = extraer_quotes(respuesta)
        cantidad = len(quotes)
        total_declarado = respuesta.get("total")
        print(f"[INFO] Total declarado por Yahoo/yfinance: {total_declarado}")
        print(f"[INFO] Registros recibidos acumulables en esta pagina: {cantidad}")

        simbolos = [str(q.get("symbol", "")) for q in quotes if isinstance(q, dict)]
        firma = tuple(simbolos)

        print(f"[INFO] Registros recibidos en la pagina: {cantidad}")
        if simbolos:
            print(f"[INFO] Primer symbol: {simbolos[0]}")
            print(f"[INFO] Ultimo symbol: {simbolos[-1]}")

        paginas.append({
            "pagina": pagina_num,
            "offset": offset,
            "size_solicitado": PAGE_SIZE,
            "registros_recibidos": cantidad,
            "total_declarado": total_declarado,
            "primer_symbol": simbolos[0] if simbolos else None,
            "ultimo_symbol": simbolos[-1] if simbolos else None,
        })

        if cantidad == 0:
            print("[FIN] Yahoo/yfinance ha devuelto una pagina vacia.")
            break

        if firma in firmas_previas:
            print("[AVISO] Se ha repetido exactamente una pagina anterior.")
            print("[AVISO] Se detiene para evitar un bucle y falsas duplicaciones.")
            break

        firmas_previas.add(firma)
        todos.extend(quotes)

        if isinstance(total_declarado, int) and len(todos) >= total_declarado:
            print(f"[OK] Recibidos {len(todos)} registros; coincide/alcanza el total declarado ({total_declarado}).")
            break

        if cantidad < PAGE_SIZE:
            print("[FIN] La pagina contiene menos registros que PAGE_SIZE.")
            print("[INFO] Esto indica el final de ESTA consulta paginada, no demuestra por si solo un censo bursatil oficial.")
            break

        offset += PAGE_SIZE
        pagina_num += 1
        time.sleep(PAUSA_ENTRE_PAGINAS)
    else:
        print(f"[AVISO] Alcanzado MAX_PAGES={MAX_PAGES}. La enumeracion se considera potencialmente incompleta.")

    return todos, respuestas_raw, pd.DataFrame(paginas)


# =============================================================================
# 5. CONSTRUIR TABLA MAESTRA Y CATALOGO DE ATRIBUTOS
# =============================================================================
def construir_tabla_maestra(registros: list[dict]) -> pd.DataFrame:
    titulo("4. CONSTRUCCION DE LA TABLA MAESTRA")

    if not registros:
        raise RuntimeError("El screener no ha proporcionado instrumentos.")

    df = pd.json_normalize(registros, sep=".")
    print(f"[INFO] Filas RAW     : {len(df)}")
    print(f"[INFO] Atributos RAW : {len(df.columns)}")

    print("\n[INFO] TODOS LOS ATRIBUTOS DESCUBIERTOS:")
    for numero, columna in enumerate(df.columns, start=1):
        print(f"       {numero:03d}. {columna}")

    clave = None
    for candidato in ["symbol", "ticker"]:
        if candidato in df.columns:
            clave = candidato
            break

    if clave:
        duplicados = int(df.duplicated(subset=[clave]).sum())
        print(f"\n[INFO] Clave candidata para deduplicar: {clave}")
        print(f"[INFO] Duplicados detectados          : {duplicados}")
        df = df.drop_duplicates(subset=[clave], keep="first").copy()
    else:
        print("[AVISO] No se encontro symbol/ticker. Se deduplican filas completas.")
        print(f"[INFO] Duplicados completos: {int(df.duplicated().sum())}")
        df = df.drop_duplicates().copy()

    df.insert(0, "h6_country_target", PAIS_OBJETIVO)
    df.insert(1, "h6_extraction_timestamp", TIMESTAMP)

    print(f"[OK] Filas unicas finales: {len(df)}")
    return df


def catalogo_atributos(df: pd.DataFrame) -> pd.DataFrame:
    titulo("5. CATALOGO DE ATRIBUTOS")
    filas = []

    for columna in df.columns:
        serie = df[columna]
        no_nulos = int(serie.notna().sum())
        nulos = int(serie.isna().sum())
        # Algunas columnas del screener contienen listas/dicts (por ejemplo,
        # corporateActions). Esos objetos no son hashables y pandas.nunique()
        # no puede procesarlos directamente. Para el catalogo convertimos SOLO
        # la representacion usada para contar cardinalidad; el dato maestro RAW
        # permanece intacto.
        def valor_hashable(x):
            if isinstance(x, (list, dict, tuple, set)):
                try:
                    return json.dumps(x, ensure_ascii=False, sort_keys=True, default=json_default)
                except Exception:
                    return repr(x)
            return x

        serie_no_nula = serie.dropna()
        serie_catalogo = serie_no_nula.map(valor_hashable)
        try:
            unicos = int(serie_catalogo.nunique(dropna=True))
        except TypeError:
            unicos = int(serie_catalogo.astype(str).nunique(dropna=True))
        ejemplos = [str(x) for x in serie_no_nula.head(3).tolist()]

        filas.append({
            "atributo": columna,
            "dtype_pandas": str(serie.dtype),
            "filas": len(df),
            "no_nulos": no_nulos,
            "nulos": nulos,
            "porcentaje_nulos": round((nulos / len(df) * 100), 4) if len(df) else 0,
            "valores_unicos": unicos,
            "ejemplos": " | ".join(ejemplos),
        })

    catalogo = pd.DataFrame(filas).sort_values(
        ["porcentaje_nulos", "atributo"], ascending=[True, True]
    )

    print(catalogo.to_string(index=False))
    return catalogo


# =============================================================================
# 6. AUDITORIA Y DISTRIBUCIONES
# =============================================================================
def guardar_distribucion(df: pd.DataFrame, candidatos: list[str], nombre: str) -> None:
    columna = next((c for c in candidatos if c in df.columns), None)
    if columna is None:
        print(f"[AVISO] No se encontro columna para distribucion {nombre}: {candidatos}")
        return

    dist = (
        df[columna]
        .fillna("<NULL>")
        .astype(str)
        .value_counts(dropna=False)
        .rename_axis(columna)
        .reset_index(name="numero_instrumentos")
    )
    ruta = OUT_DIR / f"h6_spain_{nombre}_{TIMESTAMP}.csv"
    dist.to_csv(ruta, index=False, encoding="utf-8")
    print(f"\n[INFO] Distribucion {nombre} usando `{columna}`:")
    print(dist.head(50).to_string(index=False))
    print(f"[OK] Guardada: {ruta}")


def auditar_tabla(df: pd.DataFrame) -> pd.DataFrame:
    titulo("6. AUDITORIA DEL UNIVERSO")

    nulos = pd.DataFrame({
        "atributo": df.columns,
        "nulos": df.isna().sum().values,
        "porcentaje_nulos": (df.isna().mean().values * 100).round(4),
    }).sort_values(["nulos", "atributo"], ascending=[False, True])

    print("[INFO] Atributos con mayor numero de nulos:")
    print(nulos.head(30).to_string(index=False))

    guardar_distribucion(df, ["exchange", "fullExchangeName"], "exchanges")
    guardar_distribucion(df, ["quoteType", "quote_type", "typeDisp"], "quote_types")
    guardar_distribucion(df, ["sector", "sectorDisp"], "sectors")
    guardar_distribucion(df, ["industry", "industryDisp"], "industries")

    return nulos


# =============================================================================
# 7. PERSISTENCIA Y RESUMEN
# =============================================================================
def guardar_resultados(df, catalogo, nulos, paginas, raw_responses, region):
    titulo("7. PERSISTENCIA DE RESULTADOS")

    raw_path = RAW_DIR / f"h6_spain_equities_raw_{TIMESTAMP}.json"
    with raw_path.open("w", encoding="utf-8") as fh:
        json.dump(raw_responses, fh, ensure_ascii=False, indent=2, default=json_default)

    master_path = OUT_DIR / f"h6_spain_equities_master_{TIMESTAMP}.csv"
    attr_path = OUT_DIR / f"h6_spain_attribute_catalog_{TIMESTAMP}.csv"
    null_path = OUT_DIR / f"h6_spain_nulls_{TIMESTAMP}.csv"
    pages_path = OUT_DIR / f"h6_spain_pages_{TIMESTAMP}.csv"
    summary_path = OUT_DIR / f"h6_spain_summary_{TIMESTAMP}.txt"

    df.to_csv(master_path, index=False, encoding="utf-8")
    catalogo.to_csv(attr_path, index=False, encoding="utf-8")
    nulos.to_csv(null_path, index=False, encoding="utf-8")
    paginas.to_csv(pages_path, index=False, encoding="utf-8")

    # Si la ultima pagina queda llena, no podemos afirmar que el universo se
    # haya agotado. Es una senal conservadora que dejamos documentada.
    ultima_llena = bool(len(paginas) and paginas.iloc[-1]["registros_recibidos"] >= PAGE_SIZE)

    with summary_path.open("w", encoding="utf-8") as fh:
        fh.write("H6.2 - RESUMEN DISCOVERY MERCADO ESPANOL\n")
        fh.write("=" * 70 + "\n")
        fh.write(f"Timestamp: {TIMESTAMP}\n")
        fh.write(f"Pais objetivo: {PAIS_OBJETIVO}\n")
        fh.write(f"Valor region utilizado: {region}\n")
        fh.write(f"Instrumentos unicos obtenidos: {len(df)}\n")
        fh.write(f"Atributos descubiertos: {len(df.columns)}\n")
        fh.write(f"Paginas consultadas: {len(paginas)}\n")
        fh.write(f"Ultima pagina llena: {ultima_llena}\n")
        fh.write("\nADVERTENCIA:\n")
        fh.write("El resultado representa lo devuelto por el screener de Yahoo/yfinance.\n")
        fh.write("No se etiqueta como censo bursatil oficial de Espana sin validacion externa.\n")

    print(f"[OK] RAW JSON             : {raw_path}")
    print(f"[OK] Tabla maestra        : {master_path}")
    print(f"[OK] Catalogo atributos   : {attr_path}")
    print(f"[OK] Auditoria de nulos   : {null_path}")
    print(f"[OK] Auditoria paginas    : {pages_path}")
    print(f"[OK] Resumen              : {summary_path}")


# =============================================================================
# 8. MAIN
# =============================================================================
def main() -> None:
    titulo("H6.2 - DISCOVERY DEL UNIVERSO Y TABLA DE ATRIBUTOS")
    print("[INFO] Primero descubrimos los instrumentos y sus atributos.")
    print("[INFO] NO descargaremos aun todo el historico de cada empresa.")
    print("[INFO] NO crearemos aun tablas PostgreSQL ni colecciones MongoDB.")

    preparar_entorno()
    regiones = obtener_regiones_validas()
    region = elegir_region_espana(regiones)
    registros, respuestas_raw, paginas = descargar_universo(region)
    master = construir_tabla_maestra(registros)
    catalogo = catalogo_atributos(master)
    nulos = auditar_tabla(master)
    guardar_resultados(master, catalogo, nulos, paginas, respuestas_raw, region)

    titulo("RESULTADO FINAL H6.2")
    print(f"[OK] Region utilizada             : {region}")
    print(f"[OK] Instrumentos unicos obtenidos: {len(master)}")
    print(f"[OK] Atributos descubiertos       : {len(master.columns)}")
    print(f"[OK] Paginas consultadas          : {len(paginas)}")
    print("[SIGUIENTE] Revisar tabla maestra + catalogo antes de disenar PostgreSQL/MongoDB.")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n[AVISO] Ejecucion interrumpida manualmente.")
        sys.exit(130)
    except Exception as error:
        titulo("ERROR H6.2")
        print(f"[ERROR] Tipo   : {type(error).__name__}")
        print(f"[ERROR] Mensaje: {error}")
        print("\n[TRAZA]")
        traceback.print_exc()
        sys.exit(1)