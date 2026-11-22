from pathlib import Path
from datetime import datetime, date
from decimal import Decimal
import csv
import json
import os
import sys

import psycopg2
from psycopg2.extras import RealDictCursor
from pymongo import MongoClient, ASCENDING


# ============================================================
# CONFIGURACION
# ============================================================

RAIZ = Path(__file__).resolve().parents[2]

SALIDA = RAIZ / "salidas" / "migracion_postgresql_mongodb"
CSV_DIR = SALIDA / "csv"
JSON_DIR = SALIDA / "json"
TXT_DIR = SALIDA / "txt"
LOG_DIR = SALIDA / "logs"

for directorio in (CSV_DIR, JSON_DIR, TXT_DIR, LOG_DIR):
    directorio.mkdir(parents=True, exist_ok=True)

LOG_FILE = LOG_DIR / "02_migracion_practica.log"

PG_CONFIG = {
    "dbname": os.getenv("PGDATABASE", "curso_ia"),
    "host": os.getenv("PGHOST", "/var/run/postgresql"),
    "port": os.getenv("PGPORT", "5432"),
}

if os.getenv("PGUSER"):
    PG_CONFIG["user"] = os.getenv("PGUSER")

MONGO_URI = os.getenv(
    "MONGO_URI",
    "mongodb://localhost:27017/"
)

MONGO_DB = os.getenv(
    "MONGO_DB",
    "curso_ia"
)

BATCH_SIZE = 5000


# ============================================================
# ORIGEN POSTGRESQL -> DESTINO MONGODB
# ============================================================

TABLAS = {
    "wine": """
        SELECT
            wine_id,
            tipo_vino,
            fixed_acidity,
            volatile_acidity,
            citric_acid,
            residual_sugar,
            chlorides,
            free_sulfur_dioxide,
            total_sulfur_dioxide,
            density,
            ph,
            sulphates,
            alcohol,
            quality
        FROM wine.mediciones
        ORDER BY wine_id
    """,

    "penguins": """
        SELECT
            penguin_id,
            species,
            island,
            bill_length_mm,
            bill_depth_mm,
            flipper_length_mm,
            body_mass_g,
            sex,
            year,
            n_biometricas_disponibles,
            biometria_completa,
            sex_informado,
            registro_completo
        FROM penguins.observaciones
        ORDER BY penguin_id
    """,

    "movielens_movies": """
        SELECT
            movie_id,
            title,
            genres_original
        FROM movielens.movies
        ORDER BY movie_id
    """,

    "movielens_ratings": """
        SELECT
            user_id,
            movie_id,
            rating,
            rating_timestamp
        FROM movielens.ratings
        ORDER BY user_id, movie_id
    """,

    "movielens_tags": """
        SELECT
            tag_id,
            user_id,
            movie_id,
            tag,
            tag_timestamp
        FROM movielens.tags
        ORDER BY tag_id
    """,

    "movielens_links": """
        SELECT
            movie_id,
            imdb_id,
            tmdb_id
        FROM movielens.links
        ORDER BY movie_id
    """,

    "movielens_genres": """
        SELECT
            genre_id,
            genre
        FROM movielens.genres
        ORDER BY genre_id
    """,

    "movielens_movie_genres": """
        SELECT
            movie_id,
            genre_id
        FROM movielens.movie_genres
        ORDER BY movie_id, genre_id
    """
}


ESPERADOS = {
    "wine": 6497,
    "penguins": 344,
    "movielens_movies": 9742,
    "movielens_ratings": 100836,
    "movielens_tags": 3683,
    "movielens_links": 9742,
    "movielens_genres": 20,
    "movielens_movie_genres": 22084,
}


# ============================================================
# LOG
# ============================================================

def log(*mensajes):
    texto = " ".join(str(x) for x in mensajes)

    print(texto)

    with LOG_FILE.open(
        "a",
        encoding="utf-8"
    ) as fichero:
        fichero.write(texto + "\n")


# ============================================================
# CONVERSION BSON
# ============================================================

def convertir_valor(valor):
    if valor is None:
        return None

    if isinstance(valor, Decimal):
        return float(valor)

    if isinstance(valor, datetime):
        return valor

    if isinstance(valor, date):
        return datetime.combine(
            valor,
            datetime.min.time()
        )

    return valor


def convertir_documento(fila):
    return {
        clave: convertir_valor(valor)
        for clave, valor in dict(fila).items()
    }


# ============================================================
# CONEXIONES
# ============================================================

def conectar_postgresql():
    conexion = psycopg2.connect(**PG_CONFIG)

    # Los cursores con nombre de psycopg2 son cursores
    # de servidor y necesitan una transaccion activa.
    conexion.autocommit = False

    return conexion


def conectar_mongodb():
    cliente = MongoClient(
        MONGO_URI,
        serverSelectionTimeoutMS=5000
    )

    cliente.admin.command("ping")

    return cliente


# ============================================================
# CONTEO POSTGRESQL
# ============================================================

def contar_postgresql(conexion, consulta):
    with conexion.cursor() as cursor:
        cursor.execute(
            "SELECT COUNT(*) FROM (" +
            consulta +
            ") AS origen"
        )

        return int(cursor.fetchone()[0])


# ============================================================
# MIGRACION DE UNA COLECCION
# ============================================================

def migrar_coleccion(
    conexion_pg,
    db,
    nombre_coleccion,
    consulta
):
    total_postgresql = contar_postgresql(
        conexion_pg,
        consulta
    )

    esperado = ESPERADOS[nombre_coleccion]

    if total_postgresql != esperado:
        raise RuntimeError(
            f"{nombre_coleccion}: "
            f"PostgreSQL tiene {total_postgresql} filas "
            f"y se esperaban {esperado}."
        )

    coleccion = db[nombre_coleccion]

    # Solo eliminamos la colección que controlamos.
    coleccion.drop()

    log("")
    log("=" * 70)
    log(nombre_coleccion)
    log("=" * 70)
    log("Filas PostgreSQL:", total_postgresql)

    insertados = 0
    lote = []

    with conexion_pg.cursor(
        name=f"cur_{nombre_coleccion}",
        cursor_factory=RealDictCursor
    ) as cursor:

        cursor.itersize = BATCH_SIZE
        cursor.execute(consulta)

        for fila in cursor:
            lote.append(
                convertir_documento(fila)
            )

            if len(lote) >= BATCH_SIZE:
                resultado = coleccion.insert_many(
                    lote,
                    ordered=False
                )

                insertados += len(
                    resultado.inserted_ids
                )

                log(
                    "Insertados:",
                    f"{insertados}/{total_postgresql}"
                )

                lote = []

        if lote:
            resultado = coleccion.insert_many(
                lote,
                ordered=False
            )

            insertados += len(
                resultado.inserted_ids
            )

            log(
                "Insertados:",
                f"{insertados}/{total_postgresql}"
            )

    total_mongodb = (
        coleccion.count_documents({})
    )

    valido = (
        insertados
        ==
        total_postgresql
        ==
        total_mongodb
    )

    log("Documentos MongoDB:", total_mongodb)
    log("Validacion conteo:", valido)

    if not valido:
        raise RuntimeError(
            f"Error de conteo en {nombre_coleccion}: "
            f"PostgreSQL={total_postgresql}; "
            f"insertados={insertados}; "
            f"MongoDB={total_mongodb}"
        )

    return {
        "coleccion": nombre_coleccion,
        "postgresql": total_postgresql,
        "mongodb": total_mongodb,
        "insertados": insertados,
        "valido": valido
    }


# ============================================================
# INDICES
# ============================================================

def crear_indices(db):
    log("")
    log("=" * 70)
    log("CREACION DE INDICES")
    log("=" * 70)

    db.wine.create_index(
        [("wine_id", ASCENDING)],
        unique=True
    )

    db.wine.create_index([
        ("tipo_vino", ASCENDING),
        ("quality", ASCENDING)
    ])

    db.penguins.create_index(
        [("penguin_id", ASCENDING)],
        unique=True
    )

    db.penguins.create_index([
        ("species", ASCENDING)
    ])

    db.penguins.create_index([
        ("flipper_length_mm", ASCENDING),
        ("body_mass_g", ASCENDING)
    ])

    db.movielens_movies.create_index(
        [("movie_id", ASCENDING)],
        unique=True
    )

    db.movielens_ratings.create_index(
        [
            ("user_id", ASCENDING),
            ("movie_id", ASCENDING)
        ],
        unique=True
    )

    db.movielens_ratings.create_index([
        ("movie_id", ASCENDING)
    ])

    db.movielens_ratings.create_index([
        ("rating_timestamp", ASCENDING)
    ])

    db.movielens_tags.create_index(
        [("tag_id", ASCENDING)],
        unique=True
    )

    db.movielens_tags.create_index([
        ("movie_id", ASCENDING)
    ])

    db.movielens_tags.create_index([
        ("user_id", ASCENDING)
    ])

    db.movielens_links.create_index(
        [("movie_id", ASCENDING)],
        unique=True
    )

    db.movielens_links.create_index(
        [("imdb_id", ASCENDING)],
        unique=True
    )

    # Deliberadamente NO UNIQUE:
    # PostgreSQL detectó un tmdb_id repetido.
    db.movielens_links.create_index([
        ("tmdb_id", ASCENDING)
    ])

    db.movielens_genres.create_index(
        [("genre_id", ASCENDING)],
        unique=True
    )

    db.movielens_genres.create_index(
        [("genre", ASCENDING)],
        unique=True
    )

    db.movielens_movie_genres.create_index(
        [
            ("movie_id", ASCENDING),
            ("genre_id", ASCENDING)
        ],
        unique=True
    )

    db.movielens_movie_genres.create_index([
        ("genre_id", ASCENDING)
    ])

    log("Indices MongoDB creados.")


# ============================================================
# VALIDACION FUNCIONAL
# ============================================================

def validar_mongodb(db):
    controles = {
        "wine_total":
            db.wine.count_documents({}),

        "wine_red":
            db.wine.count_documents({
                "tipo_vino": "red"
            }),

        "wine_white":
            db.wine.count_documents({
                "tipo_vino": "white"
            }),

        "penguins_total":
            db.penguins.count_documents({}),

        "penguins_sex_null":
            db.penguins.count_documents({
                "sex": None
            }),

        "penguins_sin_biometria":
            db.penguins.count_documents({
                "n_biometricas_disponibles": 0
            }),

        "penguins_incompletos":
            db.penguins.count_documents({
                "registro_completo": False
            }),

        "penguins_bill_length_null":
            db.penguins.count_documents({
                "bill_length_mm": None
            }),

        "movielens_movies":
            db.movielens_movies.count_documents({}),

        "movielens_ratings":
            db.movielens_ratings.count_documents({}),

        "movielens_tags":
            db.movielens_tags.count_documents({}),

        "movielens_links":
            db.movielens_links.count_documents({}),

        "movielens_genres":
            db.movielens_genres.count_documents({}),

        "movielens_movie_genres":
            db.movielens_movie_genres.count_documents({}),

        "movielens_tmdb_null":
            db.movielens_links.count_documents({
                "tmdb_id": None
            }),
    }

    esperados = {
        "wine_total": 6497,
        "wine_red": 1599,
        "wine_white": 4898,

        "penguins_total": 344,
        "penguins_sex_null": 11,
        "penguins_sin_biometria": 2,
        "penguins_incompletos": 11,
        "penguins_bill_length_null": 2,

        "movielens_movies": 9742,
        "movielens_ratings": 100836,
        "movielens_tags": 3683,
        "movielens_links": 9742,
        "movielens_genres": 20,
        "movielens_movie_genres": 22084,
        "movielens_tmdb_null": 8,
    }

    validaciones = {}

    for nombre, esperado in esperados.items():
        obtenido = controles[nombre]

        validaciones[nombre] = {
            "esperado": esperado,
            "obtenido": obtenido,
            "valido": obtenido == esperado
        }

    return validaciones


# ============================================================
# EVIDENCIAS
# ============================================================

def guardar_evidencias(
    resumen_migracion,
    validaciones
):
    csv_file = (
        CSV_DIR /
        "02_resumen_migracion_practica.csv"
    )

    with csv_file.open(
        "w",
        newline="",
        encoding="utf-8"
    ) as fichero:
        writer = csv.DictWriter(
            fichero,
            fieldnames=[
                "coleccion",
                "postgresql",
                "mongodb",
                "insertados",
                "valido"
            ]
        )

        writer.writeheader()

        for fila in resumen_migracion:
            writer.writerow(fila)

    json_file = (
        JSON_DIR /
        "03_validacion_practica_mongodb.json"
    )

    contenido_json = {
        "fecha":
            datetime.now().isoformat(
                timespec="seconds"
            ),

        "base_mongodb":
            MONGO_DB,

        "migracion":
            resumen_migracion,

        "validaciones":
            validaciones
    }

    with json_file.open(
        "w",
        encoding="utf-8"
    ) as fichero:
        json.dump(
            contenido_json,
            fichero,
            indent=2,
            ensure_ascii=False
        )

    txt_file = (
        TXT_DIR /
        "02_verificacion_practica_mongodb.txt"
    )

    with txt_file.open(
        "w",
        encoding="utf-8"
    ) as fichero:

        fichero.write(
            "VERIFICACION POSTGRESQL -> MONGODB\n"
        )

        fichero.write(
            "=" * 60 + "\n\n"
        )

        for nombre, control in validaciones.items():
            fichero.write(
                f"{nombre}: "
                f"esperado={control['esperado']} "
                f"obtenido={control['obtenido']} "
                f"valido={control['valido']}\n"
            )


# ============================================================
# MAIN
# ============================================================

def main():
    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log("MIGRACION COMPLETA POSTGRESQL -> MONGODB")
    log("=" * 72)

    log(
        "Inicio:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log(
        "PostgreSQL:",
        PG_CONFIG["dbname"]
    )

    log(
        "MongoDB:",
        MONGO_DB
    )

    conexion_pg = None
    cliente_mongo = None

    try:
        conexion_pg = conectar_postgresql()

        log(
            "Conexion PostgreSQL: OK"
        )

        cliente_mongo = conectar_mongodb()

        log(
            "Conexion MongoDB: OK"
        )

        db = cliente_mongo[MONGO_DB]

        resumen_migracion = []

        for nombre, consulta in TABLAS.items():
            resultado = migrar_coleccion(
                conexion_pg,
                db,
                nombre,
                consulta
            )

            resumen_migracion.append(
                resultado
            )

        crear_indices(db)

        validaciones = validar_mongodb(db)

        log("")
        log("=" * 72)
        log("VALIDACION FUNCIONAL")
        log("=" * 72)

        todo_valido = True

        for nombre, control in validaciones.items():
            log(
                nombre,
                "| esperado:",
                control["esperado"],
                "| obtenido:",
                control["obtenido"],
                "| valido:",
                control["valido"]
            )

            if not control["valido"]:
                todo_valido = False

        guardar_evidencias(
            resumen_migracion,
            validaciones
        )

        log("")
        log(
            "RESULTADO FINAL:",
            todo_valido
        )

        if not todo_valido:
            raise RuntimeError(
                "Alguna validacion funcional ha fallado."
            )

        log("")
        log(
            "Migracion completa y validada."
        )

        log(
            "Fin:",
            datetime.now().isoformat(
                timespec="seconds"
            )
        )

    except Exception as error:
        log("")
        log(
            "ERROR:",
            repr(error)
        )

        sys.exit(1)

    finally:
        if conexion_pg is not None:
            conexion_pg.close()

        if cliente_mongo is not None:
            cliente_mongo.close()


if __name__ == "__main__":
    main()
