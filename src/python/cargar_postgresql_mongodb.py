# -*- coding: utf-8 -*-
"""
============================================================
CLONACION GENERAL POSTGRESQL -> MONGODB
============================================================

ORIGEN:
    PostgreSQL
    Base de datos: curso_ia

DESTINO:
    MongoDB
    Una base de datos por cada esquema PostgreSQL.

EQUIVALENCIAS:
    PostgreSQL schema       -> MongoDB database
    PostgreSQL table        -> MongoDB collection
    PostgreSQL view         -> MongoDB collection
    PostgreSQL materialized view -> MongoDB collection

FUNCIONALIDADES:
    - Descubrimiento automático de esquemas.
    - Descubrimiento automático de tablas y vistas.
    - Migración por lotes.
    - Conversión de tipos PostgreSQL a BSON.
    - Conservación de claves primarias.
    - Índices únicos para claves primarias.
    - Validación de registros.
    - Informe JSON.
    - Reejecución controlada.

No modifica PostgreSQL.
No elimina bases de datos MongoDB completas.
"""

from pathlib import Path
from datetime import datetime, timezone, date, time, timedelta
from decimal import Decimal
from uuid import UUID
from bson.decimal128 import Decimal128
from pymongo import MongoClient, ASCENDING
from pymongo.errors import CollectionInvalid
from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL
import pandas as pd
import numpy as np
import psycopg2
from psycopg2 import sql
from psycopg2.extras import RealDictCursor
from dotenv import load_dotenv
import os
import json
import getpass
import uuid


# ============================================================
# 01. CONFIGURACIÓN
# ============================================================

def find_project_root():

    here = Path(__file__).resolve()

    for parent in [here.parent, *here.parents]:

        if (parent / "datos").exists() or (parent / "src").exists():
            return parent

    return Path.cwd().resolve()


ROOT = find_project_root()

# Cargar credenciales del proyecto
load_dotenv(ROOT / ".env.credentials")


OUT = ROOT / "salidas" / "migracion_postgresql_mongodb"

OUT.mkdir(parents=True, exist_ok=True)


# PostgreSQL

PGHOST = os.getenv("PGHOST", "localhost")
PGPORT = int(os.getenv("PGPORT", "5432"))
PGDATABASE = os.getenv("PGDATABASE", "curso_ia")
PGUSER = os.getenv("PGUSER", "curso_ia")
PGPASSWORD = os.getenv("PGPASSWORD", "CursoIA_2026")


# MongoDB

MONGO_URI = os.getenv(
    "MONGO_URI",
    "mongodb://localhost:27017"
)


# Migración

BATCH_SIZE = int(os.getenv("MIGRATION_BATCH_SIZE", "2000"))

# 1: sustituir colecciones existentes.
# 0: detener la migración si una colección ya existe.
MONGO_REPLACE = os.getenv(
    "MONGO_REPLACE",
    "1"
).lower() in ("1", "true", "yes")


# Excluir esquemas internos PostgreSQL

EXCLUDED_SCHEMAS = {
    "information_schema",
    "pg_catalog"
}


# Tipos de objetos PostgreSQL:
#
# r = tabla
# p = tabla particionada
# v = vista
# m = vista materializada


# ============================================================
# 02. CONEXIÓN POSTGRESQL
# ============================================================

def pg_connect():

    password = PGPASSWORD or None

    if password is None:

        password = getpass.getpass(
            "Contraseña PostgreSQL "
            "(vacío para utilizar ~/.pgpass): "
        ) or None

    return psycopg2.connect(
        host=PGHOST,
        port=PGPORT,
        dbname=PGDATABASE,
        user=PGUSER,
        password=password
    )


# ============================================================
# 03. CONEXIÓN MONGODB
# ============================================================

def mongo_connect():

    client = MongoClient(
        MONGO_URI,
        serverSelectionTimeoutMS=7000
    )

    client.admin.command("ping")

    return client


# ============================================================
# 04. DESCUBRIMIENTO DE ESQUEMAS Y OBJETOS
# ============================================================

def discover_objects(conn):

    query = """
        SELECT
            n.nspname AS esquema,
            c.relname AS objeto,
            c.relkind AS tipo,
            c.oid AS oid

        FROM pg_class c

        JOIN pg_namespace n
            ON n.oid = c.relnamespace

        WHERE
            c.relkind IN ('r', 'p', 'v', 'm')

            AND n.nspname NOT IN (
                'information_schema',
                'pg_catalog'
            )

            AND n.nspname NOT LIKE 'pg_toast%%'

            AND NOT EXISTS (
                SELECT 1
                FROM pg_inherits i
                WHERE i.inhrelid = c.oid
            )

        ORDER BY
            n.nspname,
            c.relkind,
            c.relname
    """

    with conn.cursor() as cur:

        cur.execute(query)

        rows = cur.fetchall()


    objects = []

    for schema, name, kind, oid in rows:

        objects.append({

            "schema": schema,

            "name": name,

            "kind": kind,

            "oid": oid

        })

    return objects


# ============================================================
# 05. IDENTIFICAR CLAVES PRIMARIAS
# ============================================================

def get_primary_keys(conn, oid):

    query = """
        SELECT a.attname

        FROM pg_constraint con

        JOIN unnest(con.conkey)
            WITH ORDINALITY AS cols(attnum, ord)
            ON TRUE

        JOIN pg_attribute a
            ON a.attrelid = con.conrelid
            AND a.attnum = cols.attnum

        WHERE
            con.conrelid = %s
            AND con.contype = 'p'

        ORDER BY cols.ord
    """

    with conn.cursor() as cur:

        cur.execute(query, (oid,))

        return [row[0] for row in cur.fetchall()]


# ============================================================
# 06. CONVERSIÓN DE TIPOS POSTGRESQL A BSON
# ============================================================

def convert_value(value):

    if value is None:
        return None

    if isinstance(value, Decimal):

        return Decimal128(value)

    if isinstance(value, memoryview):

        return bytes(value)

    if isinstance(value, UUID):

        return str(value)

    if isinstance(value, datetime):

        return value

    if isinstance(value, date):

        return datetime.combine(
            value,
            datetime.min.time()
        )

    if isinstance(value, time):

        return value.isoformat()

    if isinstance(value, timedelta):

        return value.total_seconds()

    if isinstance(value, dict):

        return {
            str(k): convert_value(v)
            for k, v in value.items()
        }

    if isinstance(value, (list, tuple)):

        return [
            convert_value(v)
            for v in value
        ]

    if isinstance(value, np.generic):

        return convert_value(value.item())

    if isinstance(value, float):

        if np.isnan(value):
            return None

        if np.isinf(value):
            return str(value)

    if isinstance(value, (str, int, float, bool, bytes)):

        return value

    return str(value)


# ============================================================
# 07. OBTENER INFORMACIÓN DEL OBJETO
# ============================================================

def get_object_type(kind):

    types = {

        "r": "tabla",

        "p": "tabla_particionada",

        "v": "vista",

        "m": "vista_materializada"

    }

    return types.get(kind, "desconocido")


# ============================================================
# 08. MIGRAR UN OBJETO
# ============================================================

def migrate_object(pg_conn, mongo_client, obj):

    schema = obj["schema"]

    table = obj["name"]

    kind = obj["kind"]

    oid = obj["oid"]


    print("\n" + "=" * 70)

    print(f"ESQUEMA: {schema}")

    print(f"OBJETO: {table}")

    print(f"TIPO: {get_object_type(kind)}")

    print("=" * 70)


    # Base de datos MongoDB = esquema PostgreSQL

    mongo_db = mongo_client[schema]


    # Colección MongoDB = tabla/vista PostgreSQL

    if not schema or any(
        c in schema for c in '/\\ ." $'
    ):
        raise ValueError(
            f"Nombre de esquema no válido para MongoDB: {schema}"
        )

    if not table or any(
        c in table for c in '/\\$'
    ):
        raise ValueError(
            f"Nombre de colección no válido para MongoDB: {table}"
        )


    if table.startswith("system."):

        raise ValueError(
            f"Nombre de colección reservado: {table}"
        )


    existing = table in mongo_db.list_collection_names()

    if existing:

        if not MONGO_REPLACE:

            raise RuntimeError(
                f"La colección {schema}.{table} ya existe. "
                "Activa MONGO_REPLACE=1 para sustituirla."
            )

        mongo_db.drop_collection(table)


    # Crear colección vacía

    try:

        mongo_db.create_collection(table)

    except CollectionInvalid:

        raise RuntimeError(
            f"No se pudo crear la colección {schema}.{table}"
        )


    collection = mongo_db[table]


    # Obtener claves primarias

    primary_keys = get_primary_keys(
        pg_conn,
        oid
    )

    print("Claves primarias:", primary_keys or "Sin clave primaria")


    # Consulta PostgreSQL

    query = sql.SQL(
        "SELECT * FROM {}.{}"
    ).format(
        sql.Identifier(schema),
        sql.Identifier(table)
    )


    total = 0

    batch_number = 0


    # Cursor de servidor: evita cargar la tabla completa en RAM.

    cursor_name = "migration_" + uuid.uuid4().hex

    with pg_conn.cursor(
        name=cursor_name,
        cursor_factory=RealDictCursor
    ) as cur:

        cur.itersize = BATCH_SIZE

        cur.execute(query)


        while True:

            rows = cur.fetchmany(BATCH_SIZE)

            if not rows:
                break


            documents = []

            for row in rows:

                document = {}

                for key, value in row.items():

                    # MongoDB utiliza _id como identificador.
                    # Si PostgreSQL tiene una columna _id,
                    # la conservamos con otro nombre.

                    target_key = (
                        "pg__id"
                        if key == "_id"
                        else key
                    )

                    document[target_key] = convert_value(value)


                documents.append(document)


            # Inserción masiva

            if documents:

                collection.insert_many(
                    documents,
                    ordered=False
                )


            batch_number += 1

            total += len(documents)


            print(
                f" Lote {batch_number:>5} | "
                f"Registros acumulados: {total:>12,}"
            )


    # Crear índice único para la clave primaria.

    if primary_keys:

        index_keys = [
            (key, ASCENDING)
            for key in primary_keys
            if key != "_id"
        ]

        if len(index_keys) == len(primary_keys):

            collection.create_index(
                index_keys,
                unique=True,
                name="pk_postgresql"
            )


    # Validación

    mongo_count = collection.count_documents({})

    if total != mongo_count:

        raise RuntimeError(
            f"Error de validación en {schema}.{table}: "
            f"PostgreSQL={total}, MongoDB={mongo_count}"
        )


    print("\n[OK] OBJETO MIGRADO")

    print("PostgreSQL:", total)

    print("MongoDB:", mongo_count)


    return {

        "esquema": schema,

        "objeto": table,

        "tipo": get_object_type(kind),

        "clave_primaria": primary_keys,

        "registros_postgresql": total,

        "registros_mongodb": mongo_count,

        "estado": "OK"

    }


# ============================================================
# 09. PROCESO GENERAL DE MIGRACIÓN
# ============================================================

def main():

    started = datetime.now(timezone.utc).isoformat()

    print("\n")

    print("#" * 70)

    print("MIGRACIÓN GENERAL POSTGRESQL -> MONGODB")

    print("#" * 70)

    print("Proyecto:", ROOT)

    print("PostgreSQL:", PGDATABASE)

    print("MongoDB:", MONGO_URI)

    print("Tamaño de lote:", BATCH_SIZE)

    print("Sustituir colecciones:", MONGO_REPLACE)


    pg_conn = None

    mongo_client = None

    results = []

    errors = []


    try:

        # ----------------------------------------------------
        # CONEXIONES
        # ----------------------------------------------------

        print("\n01. CONEXIONES")

        pg_conn = pg_connect()

        print("[OK] PostgreSQL conectado")


        mongo_client = mongo_connect()

        print("[OK] MongoDB conectado")


        # ----------------------------------------------------
        # DESCUBRIMIENTO
        # ----------------------------------------------------

        print("\n02. DESCUBRIMIENTO DE ESQUEMAS Y OBJETOS")

        objects = discover_objects(pg_conn)


        if not objects:

            raise RuntimeError(
                "No se han encontrado objetos para migrar."
            )


        schemas = sorted(
            set(obj["schema"] for obj in objects)
        )


        print("\nEsquemas encontrados:")

        for schema in schemas:

            schema_objects = [
                obj for obj in objects
                if obj["schema"] == schema
            ]

            print(
                f"\n{schema}: {len(schema_objects)} objetos"
            )

            for obj in schema_objects:

                print(
                    f"   {get_object_type(obj['kind']):25} "
                    f"{obj['name']}"
                )


        # ----------------------------------------------------
        # MIGRACIÓN
        # ----------------------------------------------------

        print("\n03. MIGRACIÓN DE DATOS")

        for obj in objects:

            try:

                result = migrate_object(
                    pg_conn,
                    mongo_client,
                    obj
                )

                results.append(result)

            except Exception as exc:

                error = {

                    "esquema": obj["schema"],

                    "objeto": obj["name"],

                    "error": str(exc)

                }

                errors.append(error)

                print("\n[ERROR]", error)

                # Continuamos con el siguiente objeto.


        # ----------------------------------------------------
        # RESUMEN
        # ----------------------------------------------------

        total_pg = sum(
            x["registros_postgresql"]
            for x in results
        )

        total_mongo = sum(
            x["registros_mongodb"]
            for x in results
        )


        successful = len(results)

        failed = len(errors)


        # ----------------------------------------------------
        # INFORME FINAL
        # ----------------------------------------------------

        report = {

            "inicio_utc": started,

            "fin_utc": datetime.now(
                timezone.utc
            ).isoformat(),

            "origen": {

                "motor": "PostgreSQL",

                "database": PGDATABASE,

                "schemas": schemas

            },

            "destino": {

                "motor": "MongoDB",

                "estrategia": "Una database por esquema PostgreSQL",

                "bases_datos": schemas

            },

            "objetos_detectados": len(objects),

            "objetos_migrados": successful,

            "objetos_fallidos": failed,

            "registros_postgresql": total_pg,

            "registros_mongodb": total_mongo,

            "resultados": results,

            "errores": errors,

            "estado_general": (
                "COMPLETADO"
                if failed == 0
                else "COMPLETADO_CON_ERRORES"
            )

        }


        report_path = OUT / "informe_migracion.json"

        report_path.write_text(

            json.dumps(
                report,
                indent=2,
                ensure_ascii=False,
                default=str
            ),

            encoding="utf-8"
        )


        # ----------------------------------------------------
        # RESULTADO
        # ----------------------------------------------------

        print("\n")

        print("#" * 70)

        print("RESUMEN DE MIGRACIÓN")

        print("#" * 70)

        print("Esquemas:", len(schemas))

        print("Objetos detectados:", len(objects))

        print("Objetos migrados:", successful)

        print("Objetos fallidos:", failed)

        print(f"Registros PostgreSQL: {total_pg:,}")

        print(f"Registros MongoDB: {total_mongo:,}")

        print("Informe:", report_path)


        print("\nBases de datos MongoDB:")

        for schema in schemas:

            print("  -", schema)


        print("\n" + "#" * 70)

        if failed == 0:

            print("[OK] MIGRACIÓN COMPLETADA CORRECTAMENTE")

        else:

            print("[AVISO] MIGRACIÓN COMPLETADA CON ERRORES")

        print("#" * 70)


    finally:

        if pg_conn is not None:

            pg_conn.close()

        if mongo_client is not None:

            mongo_client.close()


# ============================================================
# 10. EJECUCIÓN
# ============================================================

if __name__ == "__main__":

    main()