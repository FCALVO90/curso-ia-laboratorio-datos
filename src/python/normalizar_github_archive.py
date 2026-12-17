import json
import gzip
import pandas as pd
import numpy as np
import os
import logging
import re
import hashlib
from pathlib import Path
from datetime import datetime
from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL
from pymongo import MongoClient
from dotenv import load_dotenv
from collections import Counter
# ============================================================
# CONFIGURACIÓN DE LOGGING
# ============================================================
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s"
)
logger = logging.getLogger(__name__)
# ============================================================
# CARGAR VARIABLES DE ENTORNO
# ============================================================

if "__file__" in globals():
    # Ejecución completa del archivo con F5
    RUTA_PROYECTO = Path(__file__).resolve().parents[2]
else:
    # Ejecución interactiva desde Spyder/IPython
    RUTA_PROYECTO = Path("/home/fcqdevadmin/curso_ia")

ARCHIVO_CREDENCIALES = RUTA_PROYECTO / ".env.credentials"

if not ARCHIVO_CREDENCIALES.exists():
    raise FileNotFoundError(
        f"No existe el archivo de credenciales: {ARCHIVO_CREDENCIALES}"
    )

credenciales_cargadas = load_dotenv(
    dotenv_path=ARCHIVO_CREDENCIALES,
    override=True
)

print(f"[OK] Proyecto: {RUTA_PROYECTO}")
print(f"[OK] Credenciales: {ARCHIVO_CREDENCIALES}")
print(f"[OK] .env cargado: {credenciales_cargadas}")
# ============================================================
# CONFIGURACIÓN DE LOGGING
# ============================================================
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s"
)
logger = logging.getLogger(__name__)
# ============================================================
# CARGAR VARIABLES DE ENTORNO
# ============================================================

# --------------------------------------------------------
# CARGAR CREDENCIALES
# --------------------------------------------------------

# Leer el archivo de credenciales del proyecto.
RUTA_CREDENCIALES = Path.cwd() / ".env.credentials"
load_dotenv(RUTA_CREDENCIALES)

print("\n" + "=" * 70)
print("CONFIGURANDO CONEXIONES A LAS BASES DE DATOS")
print("=" * 70)

# --------------------------------------------------------
# CONEXIÓN POSTGRESQL
# --------------------------------------------------------

url_postgresql = URL.create(
    drivername="postgresql+psycopg2",
    username=os.getenv("PGUSER"),
    password=os.getenv("PGPASSWORD"),
    host=os.getenv("PGHOST", "localhost"),
    port=int(os.getenv("PGPORT", "5432")),
    database=os.getenv("PGDATABASE", "curso_ia")
)

engine = create_engine(url_postgresql)

# Comprobar conexión.
with engine.connect() as conexion:
    print("[OK] PostgreSQL conectado")
    print(f"     Base de datos: {os.getenv('PGDATABASE', 'curso_ia')}")

# --------------------------------------------------------
# CONEXIÓN MONGODB
# --------------------------------------------------------

mongo_uri = os.getenv("MONGO_URI")

if not mongo_uri:
    raise ValueError("No se encuentra MONGO_URI en .env.credentials")

mongo_client = MongoClient(mongo_uri)

# Seleccionar la base de datos.
mongo_db = mongo_client["GitHub_Cli"]

# Comprobar conexión.
mongo_client.admin.command("ping")

print("[OK] MongoDB conectado")
print(" Base de datos: GitHub_Cli")

print("\n[OK] Ambas conexiones están preparadas.")
# ============================================================
# 1. CONFIGURACIÓN GENERAL
# ============================================================
# Directorio que contiene los JSON originales descargados de GH Archive.
DIRECTORIO_JSON = Path.home() / "curso_ia/datos/raw/github_archive"
# Directorio donde se guardarán los DataFrames y los esquemas generados.
DIRECTORIO_SALIDA = Path.home() / "curso_ia/datos/processed/github_archive"
# None significa que se leerán todos los registros disponibles.
# Para realizar una primera prueba, limitamos la lectura a 10.000 registros.
MAX_REGISTROS = 10000
# Frecuencia con la que se mostrarán mensajes de progreso.
FRECUENCIA_PROGRESO = 100000
# Número máximo de filas que se mostrarán por pantalla en cada tabla.
MAX_FILAS_MUESTRA = 5

# ============================================================
# 2. FUNCIONES AUXILIARES PARA MOSTRAR INFORMACIÓN
# ============================================================
def mostrar_titulo(texto):
    """Muestra un título para separar las distintas fases del programa."""
    print("\n" + "=" * 75)
    print(texto)
    print("=" * 75)

def mostrar_mensaje(texto):
    """Muestra un mensaje informativo durante la ejecución."""
    print(f"[INFO] {texto}")

def mostrar_aviso(texto):
    """Muestra una advertencia que no implica necesariamente detener el programa."""
    print(f"[AVISO] {texto}")

def mostrar_error(texto):
    """Muestra un mensaje de error durante la lectura de los datos."""
    print(f"[ERROR] {texto}")

def normalizar_columnas_postgresql(df, max_bytes=63):
    """
    Acorta nombres de columnas para cumplir el límite de PostgreSQL.
    Evita nombres duplicados después de la normalización.
    """
    nuevos_nombres = []
    usados = set()

    for columna in df.columns:
        nombre = str(columna).strip()
        nombre = re.sub(r"[^a-zA-Z0-9_]", "_", nombre)

        if not nombre:
            nombre = "columna"

        # PostgreSQL convierte los identificadores a minúsculas.
        nombre = nombre.lower()

        if len(nombre.encode("utf-8")) > max_bytes:
            sufijo = "_" + hashlib.md5(nombre.encode()).hexdigest()[:8]
            limite = max_bytes - len(sufijo)
            nombre = nombre.encode("utf-8")[:limite].decode("utf-8", errors="ignore") + sufijo

        original = nombre
        contador = 1

        while nombre in usados:
            sufijo = f"_{contador}"
            limite = max_bytes - len(sufijo)
            nombre = original.encode("utf-8")[:limite].decode("utf-8", errors="ignore") + sufijo
            contador += 1

        usados.add(nombre)
        nuevos_nombres.append(nombre)

    df.columns = nuevos_nombres

    return df

# ============================================================
# 3. LECTOR DE UN FICHERO JSONL
# ============================================================
def leer_jsonl(ruta):
    """
    Lee un fichero JSONL normal o comprimido con gzip.
    Devuelve el número de línea y el registro JSON de cada evento.
    """
    ruta = Path(ruta)
    mostrar_mensaje(f"Abriendo fichero: {ruta.name}")
    # Elegimos el mecanismo de apertura según la extensión.
    abrir = gzip.open if ruta.name.endswith(".gz") else open
    registros_correctos = 0
    errores_json = 0
    # El modo rt permite leer texto desde ficheros normales o comprimidos.
    with abrir(ruta, "rt", encoding="utf-8") as fichero:
        for numero_linea, linea in enumerate(fichero, start=1):
            # Ignoramos las líneas vacías.
            if not linea.strip():
                continue
            try:
                registro = json.loads(linea)
                # Cada evento de GH Archive debe ser un objeto JSON.
                if not isinstance(registro, dict):
                    mostrar_aviso(
                        f"{ruta.name}, línea {numero_linea}: "
                        "el registro no es un objeto JSON."
                    )
                    continue
                registros_correctos += 1
                yield numero_linea, registro
            except json.JSONDecodeError as error:
                # Informamos del problema y continuamos con la siguiente línea.
                errores_json += 1
                mostrar_error(
                    f"{ruta.name}, línea {numero_linea}: {error}"
                )
    mostrar_mensaje(
        f"Fichero terminado: {ruta.name} | "
        f"Registros válidos: {registros_correctos:,} | "
        f"Errores JSON: {errores_json:,}"
    )

# ============================================================
# 4. LECTOR DE TODOS LOS FICHEROS DEL DIRECTORIO
# ============================================================
def leer_directorio(directorio, max_registros=None):
    """
    Localiza y lee todos los JSON del directorio.
    Los registros se devuelven uno a uno para controlar el volumen leído.
    """
    directorio = Path(directorio)
    mostrar_titulo("FASE 1. LOCALIZACIÓN DE LOS FICHEROS")
    mostrar_mensaje(f"Directorio de entrada: {directorio}")
    # Buscamos tanto los ficheros comprimidos como los normales.
    archivos = sorted(
        list(directorio.glob("*.json.gz")) +
        list(directorio.glob("*.json"))
    )
    if not archivos:
        raise FileNotFoundError(
            f"No se encontraron ficheros JSON en {directorio}"
        )
    mostrar_mensaje(f"Ficheros encontrados: {len(archivos):,}")
    # Mostramos los ficheros que se van a procesar.
    print("\nListado de ficheros:")
    for numero, archivo in enumerate(archivos, start=1):
        print(f"  {numero:03d}. {archivo.name}")
    registros_leidos = 0
    mostrar_titulo("FASE 2. LECTURA DE LOS FICHEROS")
    for numero_archivo, archivo in enumerate(archivos, start=1):
        mostrar_mensaje(
            f"Procesando fichero {numero_archivo}/{len(archivos)}: "
            f"{archivo.name}"
        )
        for numero_linea, registro in leer_jsonl(archivo):
            yield registro
            registros_leidos += 1
            # Informamos periódicamente del progreso.
            if registros_leidos % FRECUENCIA_PROGRESO == 0:
                mostrar_mensaje(
                    f"Registros leídos hasta ahora: {registros_leidos:,}"
                )
            # Si existe un límite, detenemos la lectura al alcanzarlo.
            if (
                max_registros is not None
                and registros_leidos >= max_registros
            ):
                mostrar_aviso(
                    f"Se ha alcanzado el límite de "
                    f"{max_registros:,} registros."
                )
                mostrar_mensaje(
                    "La lectura se detendrá antes de terminar "
                    "todos los ficheros."
                )
                return
    mostrar_mensaje(
        f"Lectura finalizada. Total de registros: {registros_leidos:,}"
    )

# ============================================================
# 5. NORMALIZACIÓN JSON -> DATAFRAME PADRE
# ============================================================
def normalizar_df(datos):
    """
    Convierte una lista de objetos JSON en un DataFrame de pandas.
    Las columnas se detectan automáticamente a partir de las claves
    presentes en los registros.
    """
    mostrar_mensaje("Convirtiendo los registros JSON en un DataFrame.")
    if isinstance(datos, str):
        datos = json.loads(datos)
    if isinstance(datos, dict):
        datos = [datos]
    if not isinstance(datos, list):
        raise TypeError(
            "Los datos deben ser un diccionario o una lista de diccionarios."
        )
    df = pd.DataFrame(datos)
    mostrar_mensaje(
        f"DataFrame creado: {len(df):,} registros y "
        f"{len(df.columns):,} columnas."
    )
    return df

# ============================================================
# 6. DETECCIÓN DINÁMICA DE TIPOS DE DATOS
# ============================================================
def tipo_json(valor):
    """Identifica el tipo de un valor JSON."""
    if valor is None:
        return "null"
    if isinstance(valor, bool):
        return "boolean"
    if isinstance(valor, int):
        return "integer"
    if isinstance(valor, float):
        return "number"
    if isinstance(valor, str):
        return "string"
    if isinstance(valor, dict):
        return "object"
    if isinstance(valor, list):
        return "array"
    return type(valor).__name__

# ============================================================
# 7. DETECCIÓN DINÁMICA DEL ESQUEMA
# ============================================================
def detectar_schema(df):
    """
    Examina las columnas del DataFrame y detecta sus tipos y nulabilidad.
    Si una columna contiene varios tipos de datos, se clasifica como mixed.
    """
    schema = {}
    for columna in df.columns:
        tipos = set()
        for valor in df[columna]:
            # pandas puede representar los valores ausentes de distintas formas.
            if valor is None or valor is pd.NA:
                continue
            try:
                if pd.isna(valor):
                    continue
            except (TypeError, ValueError):
                # Las listas y los diccionarios no se evalúan directamente
                # mediante pd.isna(), por lo que se clasifican como JSON.
                pass
            tipos.add(tipo_json(valor))
        if len(tipos) == 1:
            tipo = next(iter(tipos))
        elif len(tipos) > 1:
            tipo = "mixed"
        else:
            tipo = "null"
        schema[columna] = {
            "tipo": tipo,
            "nullable": bool(df[columna].isna().any())
        }
    return schema

# ============================================================
# 8. NORMALIZACIÓN DE UN CAMPO JSON A TABLA HIJA
# ============================================================
def normalizar_campo_json(
    df_padre,
    campo_json,
    nombre_hijo=None,
    schema=None,
    id_padre="github_id"
):
    """
    Extrae un campo JSON del DataFrame padre y genera una tabla hija.
    Conserva el identificador del padre para relacionar ambas tablas.
    Admite objetos JSON, listas de objetos y listas de valores.
    """
    mostrar_titulo(f"EXTRACCIÓN DEL CAMPO JSON: {campo_json}")
    # Si no se indica un nombre para la tabla hija, usamos el del campo.
    if nombre_hijo is None:
        nombre_hijo = campo_json
    df_padre = df_padre.copy()
    # Comprobamos que el DataFrame padre dispone de un identificador.
    if id_padre not in df_padre.columns:
        raise KeyError(
            f"No existe el identificador '{id_padre}' en el DataFrame padre."
        )
    # Si el campo no existe, devolvemos una tabla hija vacía.
    if campo_json not in df_padre.columns:
        mostrar_aviso(
            f"El campo '{campo_json}' no existe en el DataFrame padre."
        )
        df_hijo = pd.DataFrame(
            columns=[f"{nombre_hijo}_id", id_padre]
        )
        schema_hijo = detectar_schema(df_hijo)
        return df_padre, df_hijo, schema_hijo
    mostrar_mensaje(
        f"Extrayendo el contenido del campo '{campo_json}'."
    )
    registros = []
    # Recorremos los registros del padre para extraer sus objetos anidados.
    for _, fila in df_padre.iterrows():
        valor = fila[campo_json]
        # Los valores ausentes no generan registros en la tabla hija.
        if valor is None or valor is pd.NA:
            continue
        try:
            if pd.isna(valor):
                continue
        except (TypeError, ValueError):
            pass
        # Un objeto JSON genera una fila; una lista puede generar varias.
        if isinstance(valor, dict):
            elementos = [valor]
        elif isinstance(valor, list):
            elementos = valor
        else:
            raise TypeError(
                f"El campo '{campo_json}' contiene un valor no JSON: "
                f"{type(valor).__name__}"
            )
        for elemento in elementos:
            if elemento is None:
                continue
            # Si el elemento es un objeto, conservamos sus claves.
            # Si es un valor simple, lo guardamos en una columna llamada valor.
            if isinstance(elemento, dict):
                registro = elemento.copy()
            else:
                registro = {"valor": elemento}
            # Guardamos la clave foránea que relaciona la fila con su padre.
            registro[id_padre] = fila[id_padre]
            registros.append(registro)
    # Convertimos todos los registros extraídos en un DataFrame.
    if registros:
        df_hijo = pd.json_normalize(registros, sep="_")
    else:
        df_hijo = pd.DataFrame(columns=[id_padre])
    # Generamos un identificador técnico único para cada fila hija.
    id_hijo = f"{nombre_hijo}_id"
    if id_hijo in df_hijo.columns:
        raise ValueError(
            f"El campo '{id_hijo}' ya existe en el JSON hijo."
        )
    df_hijo.insert(0, id_hijo, range(1, len(df_hijo) + 1))
    # Detectamos el esquema o aplicamos el que se haya proporcionado.
    if schema is None:
        schema_hijo = detectar_schema(df_hijo)
    else:
        schema_hijo = schema
        for columna in schema_hijo:
            if columna not in df_hijo.columns:
                df_hijo[columna] = pd.NA
        df_hijo = df_hijo[list(schema_hijo.keys())]
    # Eliminamos del padre el campo que acabamos de normalizar.
    # El contenido pasa a estar almacenado en la tabla hija.
    df_padre = df_padre.drop(columns=[campo_json])
    mostrar_mensaje(
        f"Tabla hija '{nombre_hijo}' generada: "
        f"{len(df_hijo):,} registros y {len(df_hijo.columns):,} columnas."
    )
    mostrar_mensaje(
        f"Relación conservada mediante la clave '{id_padre}'."
    )
    return df_padre, df_hijo, schema_hijo

# ============================================================
# 9. MOSTRAR UN RESUMEN DE UNA TABLA
# ============================================================
def mostrar_tabla(nombre, df, schema):
    """Muestra las dimensiones, columnas, muestra de datos y esquema."""
    mostrar_titulo(f"TABLA: {nombre}")
    print(f"Registros: {len(df):,}")
    print(f"Columnas: {len(df.columns):,}")
    print(f"Memoria aproximada: {df.memory_usage(deep=True).sum() / 1024**2:,.2f} MB")
    print("\nColumnas detectadas:")
    print(df.columns.tolist())
    print(f"\nPrimeros {MAX_FILAS_MUESTRA} registros:")
    if df.empty:
        print("[SIN REGISTROS]")
    else:
        print(df.head(MAX_FILAS_MUESTRA).to_string(index=False))
    print("\nEsquema:")
    for campo, propiedades in schema.items():
        print(
            f"{campo:<30} | tipo: {propiedades['tipo']:<10} "
            f"| nullable: {propiedades['nullable']}"
        )

# ============================================================
# 10. GUARDAR UNA TABLA Y SU ESQUEMA
# ============================================================
def guardar_tabla(nombre, df, schema):
    """Guarda un DataFrame en Parquet y su esquema en JSON."""
    # Creamos el directorio de salida si todavía no existe.
    DIRECTORIO_SALIDA.mkdir(parents=True, exist_ok=True)
    archivo_parquet = DIRECTORIO_SALIDA / f"{nombre}.parquet"
    archivo_schema = DIRECTORIO_SALIDA / f"{nombre}_schema.json"
    mostrar_mensaje(f"Guardando tabla '{nombre}' en formato Parquet.")
    df.to_parquet(archivo_parquet, index=False)
    # Guardamos el esquema para poder consultarlo sin volver a procesar.
    with archivo_schema.open("w", encoding="utf-8") as fichero:
        json.dump(
            schema,
            fichero,
            ensure_ascii=False,
            indent=4
        )
    mostrar_mensaje(f"Datos guardados: {archivo_parquet}")
    mostrar_mensaje(f"Esquema guardado: {archivo_schema}")

# ============================================================
# FUNCIÓN: VOLCAR DATAFRAME EN POSTGRESQL Y MONGODB
# ============================================================
def volcar_df_bbdd(df, nombre, engine, mongo_db, esquema="github"):
    """
    Carga un DataFrame simultáneamente en PostgreSQL y MongoDB.

    PostgreSQL:
        - Crea el esquema si no existe.
        - Sustituye la tabla si ya existe.
        - Crea la tabla si no existe.

    MongoDB:
        - Sustituye la colección si ya existe.
        - Crea la colección si no existe.

    Parámetros:
        df       : DataFrame que queremos cargar.
        nombre   : Nombre lógico de la tabla y colección.
        engine   : Conexión SQLAlchemy a PostgreSQL.
        mongo_db : Base de datos MongoDB.
        esquema  : Esquema PostgreSQL de destino.
    """
    print("\n" + "=" * 75)
    print(f"CARGA DE DATOS: {nombre.upper()}")
    print("=" * 75)
    # --------------------------------------------------------
    # 1. VALIDACIÓN DEL DATAFRAME
    # --------------------------------------------------------
    if df is None:
        print(f"[ERROR] El DataFrame '{nombre}' no existe.")
        return
    if not isinstance(df, pd.DataFrame):
        print(f"[ERROR] '{nombre}' no es un DataFrame de pandas.")
        return
    if df.empty:
        print(f"[AVISO] El DataFrame '{nombre}' está vacío. No se carga.")
        return
    print(f"Registros preparados: {len(df):,}")
    print(f"Columnas detectadas: {len(df.columns)}")
    # --------------------------------------------------------
    # 2. CARGA EN POSTGRESQL
    # --------------------------------------------------------
    print("\n[POSTGRESQL] Iniciando carga...")
    try:
        # Crear el esquema si todavía no existe.
        with engine.begin() as conexion:
            conexion.execute(
                text(f'CREATE SCHEMA IF NOT EXISTS "{esquema}"')
            )
        # Sustituir la tabla existente o crearla desde cero.
        df.to_sql(
            name=nombre,
            con=engine,
            schema=esquema,
            if_exists="replace",
            index=False,
            chunksize=1000,
            method= None       )
        print(f"[OK] Tabla PostgreSQL: {esquema}.{nombre}")
        print(f"[OK] Registros cargados: {len(df):,}")
    except Exception as e:
        print(f"[ERROR] PostgreSQL: {e}")
    # --------------------------------------------------------
    # 3. CARGA EN MONGODB
    # --------------------------------------------------------
    print("\n[MONGODB] Iniciando carga...")
    try:
        coleccion = mongo_db[nombre]
        # Sustituir el contenido anterior.
        coleccion.drop()
        # Convertir los registros a documentos BSON.
        documentos = df.to_dict(orient="records")
        # Insertar los documentos por lotes.
        lote = 1000
        for inicio in range(0, len(documentos), lote):
            bloque = documentos[inicio:inicio + lote]
            coleccion.insert_many(bloque)
        print(f"[OK] Colección MongoDB: {nombre}")
        print(f"[OK] Documentos cargados: {coleccion.count_documents({}):,}")
    except Exception as e:
        print(f"[ERROR] MongoDB: {e}")
    print("\n" + "-" * 75)
    print(f"PROCESO FINALIZADO: {nombre}")
    print("-" * 75)
    

# ============================================================
# FUNCIÓN AUXILIAR: NORMALIZAR VALORES COMPLEJOS
# ============================================================
def _normalizar_valor_analisis(valor):
    """
    Convierte diccionarios, listas y otros valores complejos
    en representaciones comparables para calcular duplicados
    y valores únicos.
    """
    # --------------------------------------------------------
    # VALORES NULOS
    # --------------------------------------------------------
    if valor is None or valor is pd.NA or valor is pd.NaT:
        return ("NULO",)
    # --------------------------------------------------------
    # DICCIONARIOS
    # --------------------------------------------------------
    if isinstance(valor, dict):
        elementos = sorted(
            (
                str(clave),
                _normalizar_valor_analisis(contenido)
            )
            for clave, contenido in valor.items()
        )
        return ("DICCIONARIO", tuple(elementos))
    # --------------------------------------------------------
    # LISTAS Y TUPLAS
    # --------------------------------------------------------
    if isinstance(valor, (list, tuple)):
        return (
            "LISTA",
            tuple(
                _normalizar_valor_analisis(elemento)
                for elemento in valor
            )
        )
    # --------------------------------------------------------
    # CONJUNTOS
    # --------------------------------------------------------
    if isinstance(valor, (set, frozenset)):
        elementos = [
            _normalizar_valor_analisis(elemento)
            for elemento in valor
        ]
        return ("CONJUNTO", tuple(sorted(elementos, key=repr)))
    # --------------------------------------------------------
    # ARRAYS DE NUMPY
    # --------------------------------------------------------
    if isinstance(valor, np.ndarray):
        return _normalizar_valor_analisis(valor.tolist())
    # --------------------------------------------------------
    # VALORES NULOS DE NUMPY
    # --------------------------------------------------------
    if isinstance(valor, (float, np.floating)) and np.isnan(valor):
        return ("NULO",)
    # --------------------------------------------------------
    # RESTO DE VALORES
    # --------------------------------------------------------
    try:
        hash(valor)
        return valor
    except TypeError:
        return repr(valor)
    
# ============================================================
# FUNCIÓN AUXILIAR: DETECTAR VALORES NULOS
# ============================================================
def _es_nulo_analisis(valor):
    """
    Detecta valores nulos de pandas y Python.

    Evita errores cuando una celda contiene diccionarios,
    listas u otras estructuras JSON.
    """
    # --------------------------------------------------------
    # VALORES NULOS DIRECTOS
    # --------------------------------------------------------
    if valor is None or valor is pd.NA or valor is pd.NaT:
        return True
    # --------------------------------------------------------
    # ESTRUCTURAS COMPLEJAS
    # --------------------------------------------------------
    # Un diccionario o una lista no se considera nulo
    # por el simple hecho de estar vacío.
    if isinstance(valor, (dict, list, tuple, set, np.ndarray)):
        return False
    # --------------------------------------------------------
    # RESTO DE VALORES
    # --------------------------------------------------------
    try:
        resultado = pd.isna(valor)
        if isinstance(resultado, (bool, np.bool_)):
            return bool(resultado)
        return False
    except (TypeError, ValueError):
        return False
    
# ============================================================
# FUNCIÓN: ANALIZAR DATAFRAME
# ============================================================
def analizar_df(df, nombre="DataFrame"):
    """
    Realiza un análisis descriptivo y de calidad de un DataFrame.

    Admite DataFrames con JSON anidados, diccionarios y listas.

    Analiza:
        - Dimensiones.
        - Tipos de datos.
        - Valores nulos.
        - Porcentaje de nulos.
        - Valores únicos.
        - Registros duplicados.
        - Estadísticas descriptivas numéricas.
        - Valores más frecuentes.
        - Memoria utilizada.

    Devuelve un diccionario con los resultados.
    """
    # --------------------------------------------------------
    # VALIDACIONES
    # --------------------------------------------------------
    if not isinstance(df, pd.DataFrame):
        raise TypeError("El objeto recibido no es un DataFrame.")
    if not df.columns.is_unique:
        raise ValueError("El DataFrame contiene columnas duplicadas.")
    # --------------------------------------------------------
    # INFORMACIÓN GENERAL
    # --------------------------------------------------------
    filas, columnas = df.shape
    memoria_mb = df.memory_usage(deep=True).sum() / 1024**2
    print("\n" + "=" * 90)
    print(f"ANÁLISIS DESCRIPTIVO: {nombre}")
    print("=" * 90)
    print(f"Filas:                  {filas:,}")
    print(f"Columnas:               {columnas:,}")
    print(f"Memoria utilizada:      {memoria_mb:.2f} MB")
    print(f"Valores totales:        {df.size:,}")
    # --------------------------------------------------------
    # CALCULAR NULOS
    # --------------------------------------------------------
    nulos_por_columna = df.apply(
        lambda columna: columna.map(_es_nulo_analisis).sum()
    )
    nulos_totales = int(nulos_por_columna.sum())
    print(f"Valores nulos:          {nulos_totales:,}")
    # --------------------------------------------------------
    # CALCULAR DUPLICADOS
    # --------------------------------------------------------
    # Cada fila se transforma temporalmente en una tupla
    # comparable. Los diccionarios y las listas se convierten
    # en representaciones hashables.
    # No se modifica el DataFrame original.
    filas_normalizadas = (
        tuple(
            _normalizar_valor_analisis(valor)
            for valor in fila
        )
        for fila in df.itertuples(index=False, name=None)
    )
    contador_filas = Counter(filas_normalizadas)
    duplicados = sum(
        cantidad - 1
        for cantidad in contador_filas.values()
        if cantidad > 1
    )
    print(f"Registros duplicados:   {duplicados:,}")
    # --------------------------------------------------------
    # ESTRUCTURA Y CALIDAD DE LAS COLUMNAS
    # --------------------------------------------------------
    print("\n" + "-" * 90)
    print("1. ESTRUCTURA Y CALIDAD DE LAS COLUMNAS")
    print("-" * 90)
    resumen = pd.DataFrame(index=df.columns)
    resumen["tipo_dato"] = df.dtypes.astype(str)
    resumen["no_nulos"] = filas - nulos_por_columna
    resumen["nulos"] = nulos_por_columna
    resumen["porcentaje_nulos"] = (
        nulos_por_columna / filas * 100
        if filas > 0
        else 0
    )
    # --------------------------------------------------------
    # VALORES ÚNICOS
    # --------------------------------------------------------
    # Se utiliza la representación normalizada para que
    # los diccionarios y las listas sean comparables.
    resumen["valores_unicos"] = df.apply(
        lambda columna: columna.map(
            _normalizar_valor_analisis
        ).nunique()
    )
    # --------------------------------------------------------
    # MOSTRAR RESUMEN
    # --------------------------------------------------------
    print(resumen.round(2).to_string())
    # --------------------------------------------------------
    # COLUMNAS CON NULOS
    # --------------------------------------------------------
    print("\n" + "-" * 90)
    print("2. COLUMNAS CON VALORES NULOS")
    print("-" * 90)
    columnas_nulas = resumen[resumen["nulos"] > 0]
    if columnas_nulas.empty:
        print("No existen valores nulos.")
    else:
        print(
            columnas_nulas[
                ["nulos", "porcentaje_nulos"]
            ].sort_values(
                "porcentaje_nulos",
                ascending=False
            ).round(2).to_string()
        )
    # --------------------------------------------------------
    # ESTADÍSTICAS DESCRIPTIVAS NUMÉRICAS
    # --------------------------------------------------------
    print("\n" + "-" * 90)
    print("3. ESTADÍSTICAS DESCRIPTIVAS NUMÉRICAS")
    print("-" * 90)
    # Se analizan únicamente columnas numéricas.
    # Así evitamos errores con diccionarios y listas.
    numericas = df.select_dtypes(include="number")
    if numericas.empty:
        print("No existen columnas numéricas.")
        estadisticas = pd.DataFrame()
    else:
        estadisticas = numericas.describe().transpose()
        print(estadisticas.round(3).to_string())
    # --------------------------------------------------------
    # VALORES MÁS FRECUENTES
    # --------------------------------------------------------
    print("\n" + "-" * 90)
    print("4. VALORES MÁS FRECUENTES POR COLUMNA")
    print("-" * 90)
    frecuencias = {}
    for columna in df.columns:
        print(f"\nColumna: {columna}")
        valores = df[columna].map(
            _normalizar_valor_analisis
        )
        conteo = valores.value_counts(dropna=False).head(5)
        frecuencias[columna] = conteo
        if conteo.empty:
            print("Sin valores.")
        else:
            for valor, cantidad in conteo.items():
                print(f"  {repr(valor)[:200]}: {cantidad}")
    # --------------------------------------------------------
    # RESULTADO
    # --------------------------------------------------------
    resultado = {
        "nombre": nombre,
        "filas": filas,
        "columnas": columnas,
        "memoria_mb": round(memoria_mb, 2),
        "nulos_totales": nulos_totales,
        "duplicados": duplicados,
        "resumen_columnas": resumen,
        "estadisticas": estadisticas,
        "frecuencias": frecuencias
    }
    print("\n" + "=" * 90)
    print("FIN DEL ANÁLISIS DESCRIPTIVO")
    print("=" * 90)
    return resultado

# ============================================================
# 11. EJECUCIÓN PRINCIPAL DEL PROGRAMA
# ============================================================
if __name__ == "__main__":
    inicio = datetime.now()
    mostrar_titulo("PROCESAMIENTO DE GH ARCHIVE")
    print(f"Fecha de inicio: {inicio:%Y-%m-%d %H:%M:%S}")
    print(f"Directorio de entrada: {DIRECTORIO_JSON}")
    print(f"Directorio de salida: {DIRECTORIO_SALIDA}")
    if MAX_REGISTROS is None:
        print("Modo de lectura: todos los registros disponibles.")
    else:
        print(f"Modo de lectura: máximo {MAX_REGISTROS:,} registros.")
    # Comprobamos que el directorio de entrada existe.
    if not DIRECTORIO_JSON.exists():
        raise FileNotFoundError(
            f"No existe el directorio de entrada: {DIRECTORIO_JSON}"
        )
    # --------------------------------------------------------
    # PASO A. LEER TODOS LOS REGISTROS
    # --------------------------------------------------------
    mostrar_titulo("PASO A. LECTURA Y UNIFICACIÓN DE LOS REGISTROS")
    # Se reúnen los registros de todos los ficheros en una lista.
    # Para conjuntos muy grandes, más adelante podremos sustituirlo
    # por un procesamiento por bloques que reduzca el uso de memoria.
    registros = list(
        leer_directorio(
            DIRECTORIO_JSON,
            max_registros=MAX_REGISTROS
        )
    )
    if not registros:
        raise RuntimeError("No se han leído registros JSON válidos.")
    mostrar_mensaje(f"Registros reunidos: {len(registros):,}")
    # --------------------------------------------------------
    # PASO B. CREAR EL DATAFRAME PADRE UNIFICADO
    # --------------------------------------------------------
    mostrar_titulo("PASO B. CREACIÓN DEL DATAFRAME PADRE")
    df = normalizar_df(registros)
    # Liberamos la referencia a la lista para reducir memoria.
    del registros
    # --------------------------------------------------------
    # PASO C. GENERAR EL IDENTIFICADOR DE CADA EVENTO
    # --------------------------------------------------------
    mostrar_titulo("PASO C. GENERACIÓN DEL IDENTIFICADOR")
    # Este identificador técnico permite relacionar las tablas.
    # No sustituye al identificador original del evento de GitHub.
    if "github_id" in df.columns:
        raise ValueError(
            "El JSON original ya contiene una columna 'github_id'. "
            "Cambia el nombre del identificador técnico."
        )
    df.insert(0, "github_id", range(1, len(df) + 1))
    mostrar_mensaje("Identificador github_id generado correctamente.")
    # --------------------------------------------------------
    # PASO D. MOSTRAR EL DATAFRAME PADRE ORIGINAL
    # --------------------------------------------------------
    mostrar_titulo("PASO D. DATAFRAME PADRE ORIGINAL")
    print(f"Registros: {len(df):,}")
    print(f"Columnas: {len(df.columns):,}")
    print("Columnas detectadas:")
    print(df.columns.tolist())
    print("\nPrimeros registros:")
    print(df.head(MAX_FILAS_MUESTRA).to_string(index=False))
    # --------------------------------------------------------
    # PASO E. EXTRAER LAS TABLAS HIJAS
    # --------------------------------------------------------
    mostrar_titulo("PASO E. NORMALIZACIÓN DE LOS CAMPOS JSON")
    # Conservamos el DataFrame padre y extraemos actor, repo y payload.
    # Cada tabla hija conserva github_id para relacionarse con el evento.
    df, df_actor, schema_actor = normalizar_campo_json(
        df,
        campo_json="actor",
        nombre_hijo="actor",
        id_padre="github_id"
    )
    df, df_repo, schema_repo = normalizar_campo_json(
        df,
        campo_json="repo",
        nombre_hijo="repo",
        id_padre="github_id"
    )
    df, df_payload, schema_payload = normalizar_campo_json(
        df,
        campo_json="payload",
        nombre_hijo="payload",
        id_padre="github_id"
    )
    # El payload puede contener una lista de commits.
    # La tabla de commits conservará payload_id como clave foránea.
    df_payload, df_commits, schema_commits = normalizar_campo_json(
        df_payload,
        campo_json="commits",
        nombre_hijo="commits",
        id_padre="payload_id"
    )
    ##################### tratamos org
    df_copy_orgs = df[df["org"].notna()].copy()
    df_copy_orgs, df_orgs, schema_orgs = normalizar_campo_json(
        df_copy_orgs,
        campo_json="org",
        nombre_hijo="organizations",
        id_padre="github_id"
    )
    # --------------------------------------------------------
    # PASO F. DETECTAR EL ESQUEMA FINAL DE CADA TABLA
    # --------------------------------------------------------
    mostrar_titulo("PASO F. DETECCIÓN DE LOS ESQUEMAS")
    schema_github = detectar_schema(df)
    schema_actor = detectar_schema(df_actor)
    schema_repo = detectar_schema(df_repo)
    schema_payload = detectar_schema(df_payload)
    schema_commits = detectar_schema(df_commits)
    schema_orgs = detectar_schema(df_orgs)
    # --------------------------------------------------------
    # PASO G. MOSTRAR LAS TABLAS GENERADAS
    # --------------------------------------------------------
    mostrar_titulo("PASO G. RESUMEN DE LAS TABLAS GENERADAS")
    tablas = {
        "github": (df, schema_github),
        "github_actor": (df_actor, schema_actor),
        "github_repo": (df_repo, schema_repo),
        "github_payload": (df_payload, schema_payload),
        "github_payload_commits": (df_commits, schema_commits),
        "github organizations": (df_orgs, schema_orgs)
    }
    for nombre, (tabla, esquema) in tablas.items():
        mostrar_tabla(nombre, tabla, esquema)
    # --------------------------------------------------------
    # PASO H. GUARDAR LAS TABLAS Y SUS ESQUEMAS
    # --------------------------------------------------------
    mostrar_titulo("PASO H. GUARDADO DE LOS RESULTADOS")
    for nombre, (tabla, esquema) in tablas.items():
        guardar_tabla(nombre, tabla, esquema)
        
    ###################### Analizas dfs
    analizar_df(df, "github_ids")
    analizar_df(df_actor, "actor")
    analizar_df(df_repo, "repo")
    analizar_df(df_payload, "payloads")
    analizar_df(df_commits, "commits")
    analizar_df(df_orgs, "organizations")
    ###################### CARGA DE DATAFRAMES EN BBDD
    df = (df.drop(columns=["org"]).drop_duplicates().reset_index(drop=True))
    print(f"Registros únicos en df: {len(df):,}")
    volcar_df_bbdd(df, "github_ids", engine, mongo_db)
    volcar_df_bbdd(df_actor, "actor", engine, mongo_db)
    volcar_df_bbdd(df_repo, "repo", engine, mongo_db)
    ############### filtyramos payloads nulos
    df_payload = df_payload[df_payload["size"].notna()].copy()
    df_payload = normalizar_columnas_postgresql(df_payload)
    volcar_df_bbdd(df_payload, "payloads", engine, mongo_db)
    volcar_df_bbdd(df_commits, "commits", engine, mongo_db) 
    volcar_df_bbdd(df_orgs, "organizations", engine, mongo_db)
    # --------------------------------------------------------
    # PASO I. RESUMEN FINAL DE LA EJECUCIÓN
    # --------------------------------------------------------
    fin = datetime.now()
    duracion = fin - inicio
    mostrar_titulo("PROCESAMIENTO FINALIZADO")
    print(f"Fecha de inicio: {inicio:%Y-%m-%d %H:%M:%S}")
    print(f"Fecha de finalización: {fin:%Y-%m-%d %H:%M:%S}")
    print(f"Duración total: {duracion}")
    print(f"Registros procesados: {len(df) + len(df_actor) * 0:,}")
    print(f"Tablas generadas: {len(tablas)}")
    for nombre, (tabla, _) in tablas.items():
        print(
            f"  {nombre:<30} "
            f"Registros: {len(tabla):>10,} | "
            f"Columnas: {len(tabla.columns):>3}"
        )
    print(f"Directorio de salida: {DIRECTORIO_SALIDA}")
    print("\n[OK] Las tablas se han generado y guardado correctamente.")