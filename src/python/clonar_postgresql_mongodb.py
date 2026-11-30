#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
====================================================================
CLONACION COMPLETA POSTGRESQL -> MONGODB
====================================================================

ORIGEN:
    PostgreSQL
    Base de datos: curso_ia

DESTINO:
    MongoDB
    Una base de datos por esquema PostgreSQL.
    Una colección por tabla o vista.

COMPORTAMIENTO:
    1. Comprueba las conexiones.
    2. Descubre los esquemas y objetos de PostgreSQL.
    3. Valida los nombres antes de borrar nada.
    4. Elimina todas las bases de datos de usuario de MongoDB.
    5. Conserva admin, local y config.
    6. Copia tablas, vistas y vistas materializadas.
    7. Crea índices únicos para las claves primarias.
    8. Comprueba los registros copiados.
    9. Genera un informe JSON.

ATENCION:
    La eliminación de las bases de datos de usuario de MongoDB
    es irreversible.
====================================================================
"""

import os
import sys
import json
import math
import uuid
import getpass
import logging

from pathlib import Path
from datetime import datetime, date, time, timedelta
from decimal import Decimal

import psycopg2
from psycopg2 import sql
from psycopg2.extras import RealDictCursor

from pymongo import MongoClient, ASCENDING
from bson.decimal128 import Decimal128

from dotenv import load_dotenv


# ================================================================
# 01. CONFIGURACION
# ================================================================

def find_project_root():
    """Localiza la raíz del proyecto buscando .env.credentials."""

    current = Path(__file__).resolve()

    for folder in [current.parent, *current.parents]:
        if (folder / ".env.credentials").exists():
            return folder

    return current.parents[2]


ROOT = find_project_root()

load_dotenv(ROOT / ".env.credentials")

OUTPUT_DIR = ROOT / "salidas" / "migracion_postgresql_mongodb"

OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

BATCH_SIZE = int(os.getenv("MONGO_BATCH_SIZE", "2000"))

PG_CONFIG = {
    "host": os.getenv("PGHOST", "localhost"),
    "port": int(os.getenv("PGPORT", "5432")),
    "dbname": os.getenv("PGDATABASE", "curso_ia"),
    "user": os.getenv("PGUSER", "curso_ia"),
    "password": os.getenv("PGPASSWORD", "CursoIA_2026") or None,
}

if os.getenv("PGSSLMODE"):
    PG_CONFIG["sslmode"] = os.getenv("PGSSLMODE")

MONGO_URI = os.getenv("MONGO_URI")

SYSTEM_DATABASES = {"admin", "local", "config"}

# Tipos PostgreSQL que se migrarán.
SUPPORTED_RELKINDS = {
    "r": "tabla",
    "p": "tabla_particionada",
    "v": "vista",
    "m": "vista_materializada",
}


# ================================================================
# 02. LOGGING
# ================================================================

LOG_FILE = OUTPUT_DIR / "clonacion_postgresql_mongodb.log"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s",
    handlers=[
        logging.FileHandler(LOG_FILE, encoding="utf-8"),
        logging.StreamHandler(sys.stdout),
    ],
)

logger = logging.getLogger("clonacion_pg_mongo")


# ================================================================
# 03. UTILIDADES
# ================================================================

def ahora():
    return datetime.now().astimezone().isoformat()


def convertir_valor(valor):
    """
    Convierte tipos Python/PostgreSQL a tipos BSON compatibles.
    """

    if valor is None:
        return None

    if isinstance(valor, Decimal):
        return Decimal128(valor)

    if isinstance(valor, memoryview):
        return bytes(valor)

    if isinstance(valor, uuid.UUID):
        return str(valor)

    if isinstance(valor, datetime):
        return valor

    if isinstance(valor, date):
        return datetime.combine(valor, time.min)

    if isinstance(valor, time):
        return valor.isoformat()

    if isinstance(valor, timedelta):
        return valor.total_seconds()

    if isinstance(valor, float):
        if math.isnan(valor):
            return None

        if math.isinf(valor):
            return str(valor)

        return valor

    if isinstance(valor, dict):
        return {
            str(k): convertir_valor(v)
            for k, v in valor.items()
        }

    if isinstance(valor, (list, tuple)):
        return [
            convertir_valor(v)
            for v in valor
        ]

    # Tipos numéricos de bibliotecas externas, si aparecen.
    if hasattr(valor, "item") and callable(valor.item):
        try:
            return convertir_valor(valor.item())
        except Exception:
            pass

    return valor


def nombre_database_valido(nombre):
    """
    Comprueba que un esquema pueda utilizarse como nombre
    de base de datos MongoDB.
    """

    caracteres_prohibidos = set('/\\." $*<>:|?\x00')

    if not nombre:
        return False

    if any(c in caracteres_prohibidos for c in nombre):
        return False

    return True


def nombre_coleccion_valido(nombre):

    if not nombre:
        return False

    if "\x00" in nombre:
        return False

    if nombre.startswith("system."):
        return False

    return True


# ================================================================
# 04. CONEXION POSTGRESQL
# ================================================================

def conectar_postgresql():

    logger.info("Conectando a PostgreSQL...")

    if not PG_CONFIG["password"]:
        logger.info(
            "PGPASSWORD no está definida. "
            "Se utilizará .pgpass si está configurado."
        )

    conexion = psycopg2.connect(**PG_CONFIG)

    with conexion.cursor() as cursor:

        cursor.execute("""
            SELECT
                current_database(),
                current_user,
                version();
        """)

        database, usuario, version = cursor.fetchone()

    logger.info("PostgreSQL conectado correctamente.")
    logger.info("Base de datos: %s", database)
    logger.info("Usuario: %s", usuario)
    logger.info("Versión: %s", version.split(",")[0])

    if database != "curso_ia":
        raise RuntimeError(
            f"La base de datos conectada es {database}, "
            "pero se esperaba curso_ia."
        )

    return conexion


# ================================================================
# 05. CONEXION MONGODB
# ================================================================

def conectar_mongodb():

    if not MONGO_URI:
        raise RuntimeError(
            "No se encuentra MONGO_URI en .env.credentials"
        )

    logger.info("Conectando a MongoDB...")

    cliente = MongoClient(
        MONGO_URI,
        serverSelectionTimeoutMS=10000,
    )

    cliente.admin.command("ping")

    logger.info("MongoDB conectado correctamente.")

    return cliente


# ================================================================
# 06. DESCUBRIR OBJETOS POSTGRESQL
# ================================================================

def descubrir_objetos(conexion):

    logger.info("Descubriendo esquemas y objetos PostgreSQL...")

    consulta = """
        SELECT
            n.nspname AS esquema,
            c.relname AS objeto,
            c.relkind AS tipo_codigo
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE
            c.relkind IN ('r', 'p', 'v', 'm')
            AND n.nspname NOT IN (
                'pg_catalog',
                'information_schema'
            )
            AND n.nspname NOT LIKE 'pg_toast%'
            AND n.nspname NOT LIKE 'pg_temp_%'
            AND n.nspname NOT LIKE 'pg_toast_temp_%'
            AND NOT EXISTS (
                SELECT 1
                FROM pg_inherits i
                WHERE i.inhrelid = c.oid
            )
        ORDER BY
            n.nspname,
            c.relname;
    """

    with conexion.cursor(cursor_factory=RealDictCursor) as cursor:

        cursor.execute(consulta)

        objetos = cursor.fetchall()

    resultado = []

    for fila in objetos:

        resultado.append({
            "esquema": fila["esquema"],
            "objeto": fila["objeto"],
            "tipo_codigo": fila["tipo_codigo"],
            "tipo": SUPPORTED_RELKINDS[fila["tipo_codigo"]],
        })

    return resultado


# ================================================================
# 07. VALIDAR OBJETOS ANTES DE DESTRUIR MONGODB
# ================================================================

def validar_objetos(objetos):

    if not objetos:
        raise RuntimeError(
            "PostgreSQL no contiene objetos migrables. "
            "Se cancela para evitar borrar MongoDB sin datos de origen."
        )

    errores = []

    for objeto in objetos:

        esquema = objeto["esquema"]
        nombre = objeto["objeto"]

        if not nombre_database_valido(esquema):
            errores.append(
                f"Nombre de esquema no válido en MongoDB: {esquema}"
            )

        if not nombre_coleccion_valido(nombre):
            errores.append(
                f"Nombre de colección no válido: {esquema}.{nombre}"
            )

    if errores:
        raise RuntimeError(
            "Se han encontrado nombres incompatibles:\n"
            + "\n".join(errores)
        )

    logger.info(
        "Objetos PostgreSQL detectados: %s",
        len(objetos),
    )

    esquemas = sorted({
        objeto["esquema"]
        for objeto in objetos
    })

    logger.info(
        "Esquemas PostgreSQL detectados: %s",
        len(esquemas),
    )

    for esquema in esquemas:

        cantidad = sum(
            1 for objeto in objetos
            if objeto["esquema"] == esquema
        )

        logger.info(
            "  Esquema %-25s %s objetos",
            esquema,
            cantidad,
        )


# ================================================================
# 08. CLAVES PRIMARIAS POSTGRESQL
# ================================================================

def obtener_claves_primarias(
    conexion,
    esquema,
    tabla
):

    consulta = """
        SELECT
            a.attname AS columna
        FROM pg_index i
        JOIN pg_class t
            ON t.oid = i.indrelid
        JOIN pg_namespace n
            ON n.oid = t.relnamespace
        JOIN LATERAL
            unnest(i.indkey) WITH ORDINALITY
            AS k(attnum, posicion)
            ON TRUE
        JOIN pg_attribute a
            ON a.attrelid = t.oid
            AND a.attnum = k.attnum
        WHERE
            i.indisprimary
            AND n.nspname = %s
            AND t.relname = %s
        ORDER BY k.posicion;
    """

    with conexion.cursor() as cursor:

        cursor.execute(
            consulta,
            (esquema, tabla),
        )

        return [
            fila[0]
            for fila in cursor.fetchall()
        ]


# ================================================================
# 09. ELIMINAR TODAS LAS BASES DE DATOS DE USUARIO DE MONGODB
# ================================================================

def destruir_mongodb(cliente):

    bases_existentes = cliente.list_database_names()

    bases_eliminar = [
        nombre
        for nombre in bases_existentes
        if nombre not in SYSTEM_DATABASES
    ]

    print()
    print("=" * 75)
    print("RECONSTRUCCION COMPLETA DE MONGODB")
    print("=" * 75)

    print("\nBases de datos que se eliminarán:")

    if bases_eliminar:

        for nombre in bases_eliminar:
            print(f"  [ELIMINAR] {nombre}")

    else:
        print("  No hay bases de datos de usuario.")

    print("\nBases de datos que se conservarán:")

    for nombre in sorted(SYSTEM_DATABASES):
        print(f"  [CONSERVAR] {nombre}")

    print()
    print("ATENCION:")
    print("Se eliminarán TODAS las bases de datos de usuario.")
    print("No solamente las relacionadas con curso_ia.")
    print("Esta operación no tiene recuperación automática.")
    print()

    confirmacion = input(
        "Escribe exactamente BORRAR TODO MONGO para continuar: "
    )

    if confirmacion != "BORRAR TODO MONGO":

        raise RuntimeError(
            "Operación cancelada. MongoDB no se ha modificado."
        )

    for nombre in bases_eliminar:

        logger.warning(
            "Eliminando base de datos MongoDB: %s",
            nombre,
        )

        cliente.drop_database(nombre)

        logger.info(
            "[ELIMINADA] %s",
            nombre,
        )

    logger.info(
        "Limpieza completa de MongoDB finalizada."
    )


# ================================================================
# 10. MIGRAR UN OBJETO POSTGRESQL
# ================================================================

def migrar_objeto(
    conexion_pg,
    cliente_mongo,
    objeto,
):

    esquema = objeto["esquema"]
    nombre = objeto["objeto"]
    tipo = objeto["tipo"]

    logger.info("")
    logger.info("=" * 70)
    logger.info("MIGRANDO %s.%s", esquema, nombre)
    logger.info("=" * 70)

    database_mongo = cliente_mongo[esquema]
    coleccion = database_mongo[nombre]

    if nombre in database_mongo.list_collection_names():
        database_mongo.drop_collection(nombre)

    database_mongo.create_collection(nombre)

    total = 0

    # Obtener claves primarias de las tablas.
    if objeto["tipo_codigo"] in ("r", "p"):
        claves_primarias = obtener_claves_primarias(
            conexion_pg,
            esquema,
            nombre,
        )
    else:
        claves_primarias = []

    consulta = sql.SQL("SELECT * FROM {}.{}").format(
        sql.Identifier(esquema),
        sql.Identifier(nombre),
    )

    # IMPORTANTE:
    # Un cursor con nombre de psycopg2 utiliza DECLARE CURSOR.
    # Por ello, su description puede ser None.
    # Obtenemos las columnas mediante un cursor normal y LIMIT 0.
    consulta_columnas = sql.SQL(
        "SELECT * FROM {}.{} LIMIT 0"
    ).format(
        sql.Identifier(esquema),
        sql.Identifier(nombre),
    )

    try:

        with conexion_pg.cursor() as cursor_columnas:

            cursor_columnas.execute(consulta_columnas)

            if cursor_columnas.description is None:
                raise RuntimeError(
                    f"No se pudieron obtener las columnas de "
                    f"{esquema}.{nombre}"
                )

            columnas = [
                descripcion.name
                for descripcion in cursor_columnas.description
            ]

        logger.info("Tipo: %s", tipo)
        logger.info("Columnas: %s", len(columnas))
        logger.info(
            "Clave primaria: %s",
            claves_primarias if claves_primarias else "No definida",
        )

        if "_id" in columnas and "pg__id" in columnas:
            raise RuntimeError(
                "La tabla contiene las columnas _id y pg__id. "
                "No se puede renombrar _id sin provocar una colisión."
            )

        if "_id" in columnas:
            logger.info(
                "La columna PostgreSQL _id se almacenará como pg__id."
            )

        nombre_cursor = (
            "cursor_migracion_"
            + uuid.uuid4().hex[:12]
        )

        # Cursor con nombre para leer los registros por lotes.
        with conexion_pg.cursor(
            name=nombre_cursor,
            cursor_factory=RealDictCursor,
        ) as cursor:

            cursor.itersize = BATCH_SIZE
            cursor.execute(consulta)

            while True:

                filas = cursor.fetchmany(BATCH_SIZE)

                if not filas:
                    break

                documentos = []

                for fila in filas:

                    documento = {}

                    for columna, valor in fila.items():

                        nombre_columna = (
                            "pg__id"
                            if columna == "_id"
                            else columna
                        )

                        documento[nombre_columna] = convertir_valor(
                            valor
                        )

                    documentos.append(documento)

                coleccion.insert_many(
                    documentos,
                    ordered=False,
                )

                total += len(documentos)

                logger.info(
                    "Registros copiados: %s",
                    total,
                )

        # Índice único de clave primaria.
        if claves_primarias:

            claves_mongo = [
                (
                    "pg__id" if columna == "_id" else columna,
                    ASCENDING,
                )
                for columna in claves_primarias
            ]

            coleccion.create_index(
                claves_mongo,
                unique=True,
                name="idx_pk_postgresql",
            )

        # Comprobar recuento final.
        total_mongo = coleccion.count_documents({})

        if total != total_mongo:
            raise RuntimeError(
                f"Discrepancia: PostgreSQL={total}, "
                f"MongoDB={total_mongo}"
            )

        logger.info(
            "[OK] %s.%s: %s documentos",
            esquema,
            nombre,
            total_mongo,
        )

        return {
            "esquema": esquema,
            "objeto": nombre,
            "tipo": tipo,
            "columnas": len(columnas),
            "clave_primaria": claves_primarias,
            "registros_postgresql": total,
            "registros_mongodb": total_mongo,
            "estado": "OK",
        }

    except Exception:

        # Si falla, eliminar la colección incompleta.
        try:
            database_mongo.drop_collection(nombre)
        except Exception:
            pass

        raise


# 11. GENERAR INFORME
# ================================================================

def generar_informe(
    inicio,
    resultados,
    errores,
    esquemas,
):

    total_objetos = len(resultados) + len(errores)

    total_registros = sum(
        r["registros_mongodb"]
        for r in resultados
    )

    informe = {
        "proyecto": "curso_ia",
        "origen": {
            "motor": "PostgreSQL",
            "database": "curso_ia",
        },
        "destino": {
            "motor": "MongoDB",
            "organizacion": "una_database_por_esquema",
        },
        "inicio": inicio,
        "fin": ahora(),
        "esquemas": esquemas,
        "objetos_procesados": total_objetos,
        "objetos_correctos": len(resultados),
        "objetos_fallidos": len(errores),
        "registros_copiados": total_registros,
        "resultados": resultados,
        "errores": errores,
    }

    ruta = OUTPUT_DIR / "informe_migracion.json"

    with open(
        ruta,
        "w",
        encoding="utf-8",
    ) as archivo:

        json.dump(
            informe,
            archivo,
            ensure_ascii=False,
            indent=4,
            default=str,
        )

    logger.info(
        "Informe generado: %s",
        ruta,
    )

    return informe


# ================================================================
# 12. RESUMEN FINAL
# ================================================================

def mostrar_resumen(informe):

    print()
    print("=" * 75)
    print("RESUMEN DE LA CLONACION POSTGRESQL -> MONGODB")
    print("=" * 75)

    print(
        f"Esquemas:              {len(informe['esquemas'])}"
    )

    print(
        f"Objetos procesados:    {informe['objetos_procesados']}"
    )

    print(
        f"Objetos correctos:     {informe['objetos_correctos']}"
    )

    print(
        f"Objetos fallidos:      {informe['objetos_fallidos']}"
    )

    print(
        f"Registros copiados:    {informe['registros_copiados']:,}"
    )

    print()
    print("BASES DE DATOS MONGODB CREADAS:")

    for esquema in informe["esquemas"]:
        print(f"  - {esquema}")

    print()
    print("RESULTADOS:")

    for resultado in informe["resultados"]:

        print(
            f"  [OK] {resultado['esquema']}."
            f"{resultado['objeto']}: "
            f"{resultado['registros_mongodb']:,} registros"
        )

    for error in informe["errores"]:

        print(
            f"  [ERROR] {error['esquema']}."
            f"{error['objeto']}: {error['error']}"
        )

    print()
    print(
        "Informe: "
        f"{OUTPUT_DIR / 'informe_migracion.json'}"
    )

    print(
        "Log: "
        f"{LOG_FILE}"
    )

    print("=" * 75)


# ================================================================
# 13. PROCESO PRINCIPAL
# ================================================================

def main():

    inicio = ahora()

    conexion_pg = None
    cliente_mongo = None

    resultados = []
    errores = []

    try:

        print("=" * 75)
        print("CLONACION COMPLETA POSTGRESQL -> MONGODB")
        print("=" * 75)

        print(f"Proyecto: {ROOT}")
        print(f"PostgreSQL: {PG_CONFIG['dbname']}")
        print("MongoDB: todas las bases de datos de usuario")
        print(f"Lote: {BATCH_SIZE:,} registros")

        # 1. Conectar PostgreSQL.
        conexion_pg = conectar_postgresql()

        # 2. Descubrir objetos.
        objetos = descubrir_objetos(conexion_pg)

        # 3. Validar antes de borrar MongoDB.
        validar_objetos(objetos)

        esquemas = sorted({
            objeto["esquema"]
            for objeto in objetos
        })

        # 4. Conectar MongoDB.
        cliente_mongo = conectar_mongodb()

        # 5. Borrar todas las bases de datos de usuario.
        destruir_mongodb(cliente_mongo)

        # 6. Migrar objetos.
        logger.info("")
        logger.info("INICIANDO MIGRACION DE DATOS")

        for numero, objeto in enumerate(objetos, start=1):

            logger.info(
                "Objeto %s/%s",
                numero,
                len(objetos),
            )

            try:

                resultado = migrar_objeto(
                    conexion_pg,
                    cliente_mongo,
                    objeto,
                )

                resultados.append(resultado)

            except Exception as error:

                logger.exception(
                    "Error migrando %s.%s",
                    objeto["esquema"],
                    objeto["objeto"],
                )

                errores.append({
                    "esquema": objeto["esquema"],
                    "objeto": objeto["objeto"],
                    "tipo": objeto["tipo"],
                    "error": str(error),
                })

        # 7. Informe.
        informe = generar_informe(
            inicio,
            resultados,
            errores,
            esquemas,
        )

        # 8. Resumen.
        mostrar_resumen(informe)

        if errores:

            logger.error(
                "La clonación ha terminado con errores."
            )

            return 1

        logger.info(
            "CLONACION COMPLETADA CORRECTAMENTE."
        )

        return 0

    except Exception as error:

        logger.exception(
            "ERROR GENERAL: %s",
            error,
        )

        return 1

    finally:

        if conexion_pg is not None:
            conexion_pg.close()

        if cliente_mongo is not None:
            cliente_mongo.close()

        logger.info(
            "Conexiones cerradas."
        )


# ================================================================
# 14. EJECUCION
# ================================================================

if __name__ == "__main__":

    sys.exit(main())

