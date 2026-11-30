#!/usr/bin/env python3
import os
import csv
from pathlib import Path
import psycopg2
from psycopg2.extras import execute_values

RAIZ = Path(__file__).resolve().parents[2]
WINE_CSV = RAIZ / "datos/processed/wine/winequality_procesado.csv"
PENGUINS_CSV = RAIZ / "datos/processed/penguins/penguins_procesado.csv"
MOVIE_DIR = RAIZ / "datos/raw/movielens/ml-latest-small"

PG_CONFIG = {
    "dbname": os.getenv("PGDATABASE", "curso_ia"),
    "host": os.getenv("PGHOST", "/var/run/postgresql"),
    "port": os.getenv("PGPORT", "5432"),
}
if os.getenv("PGUSER"):
    PG_CONFIG["user"] = os.getenv("PGUSER")
if os.getenv("PGPASSWORD"):
    PG_CONFIG["password"] = os.getenv("PGPASSWORD")

ESPERADOS = {
    "wine": 6497,
    "penguins": 344,
    "movies": 9742,
    "ratings": 100836,
    "tags": 3683,
    "links": 9742,
    "genres": 20,
    "movie_genres": 22084,
}

def leer_csv(ruta):
    with open(ruta, "r", encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))

def numero(valor, tipo=float):
    if valor is None or valor.strip() == "":
        return None
    return tipo(valor)

def booleano(valor):
    return valor.strip().lower() in ("true", "1", "yes", "t")

def insertar(cursor, sql, filas):
    if filas:
        execute_values(cursor, sql, filas, page_size=2000)
    return len(filas)

def contar(cursor, tabla):
    cursor.execute(f"SELECT COUNT(*) FROM {tabla}")
    return cursor.fetchone()[0]

def cargar_wine(cur):
    print("\n[1/3] CARGANDO WINE")
    datos = leer_csv(WINE_CSV)
    filas = []
    for r in datos:
        filas.append((
            r["tipo_vino"],
            numero(r["fixed acidity"]),
            numero(r["volatile acidity"]),
            numero(r["citric acid"]),
            numero(r["residual sugar"]),
            numero(r["chlorides"]),
            numero(r["free sulfur dioxide"]),
            numero(r["total sulfur dioxide"]),
            numero(r["density"]),
            numero(r["pH"]),
            numero(r["sulphates"]),
            numero(r["alcohol"]),
            numero(r["quality"], int),
        ))
    insertar(cur, """
        INSERT INTO wine.mediciones (
            tipo_vino, fixed_acidity, volatile_acidity, citric_acid,
            residual_sugar, chlorides, free_sulfur_dioxide,
            total_sulfur_dioxide, density, ph, sulphates,
            alcohol, quality
        ) VALUES %s
    """, filas)
    print(f"Wine insertado: {len(filas)}")

def cargar_penguins(cur):
    print("\n[2/3] CARGANDO PENGUINS")
    datos = leer_csv(PENGUINS_CSV)
    filas = []
    for r in datos:
        filas.append((
            r["species"],
            r["island"],
            numero(r["bill_length_mm"]),
            numero(r["bill_depth_mm"]),
            numero(r["flipper_length_mm"]),
            numero(r["body_mass_g"]),
            r["sex"] or None,
            numero(r["year"], int),
            numero(r["n_biometricas_disponibles"], int),
            booleano(r["biometria_completa"]),
            booleano(r["sex_informado"]),
            booleano(r["registro_completo"]),
        ))
    insertar(cur, """
        INSERT INTO penguins.observaciones (
            species, island, bill_length_mm, bill_depth_mm,
            flipper_length_mm, body_mass_g, sex, year,
            n_biometricas_disponibles, biometria_completa,
            sex_informado, registro_completo
        ) VALUES %s
    """, filas)
    print(f"Penguins insertado: {len(filas)}")

def cargar_movielens(cur):
    print("\n[3/3] CARGANDO MOVIELENS")

    movies = leer_csv(MOVIE_DIR / "movies.csv")
    ratings = leer_csv(MOVIE_DIR / "ratings.csv")
    tags = leer_csv(MOVIE_DIR / "tags.csv")
    links = leer_csv(MOVIE_DIR / "links.csv")

    filas_movies = [
        (
            int(r["movieId"]),
            r["title"],
            r["genres"]
        )
        for r in movies
    ]
    insertar(cur, """
        INSERT INTO movielens.movies
        (movie_id, title, genres_original)
        VALUES %s
    """, filas_movies)
    print(f"Películas insertadas: {len(filas_movies)}")

    filas_ratings = [
        (
            int(r["userId"]),
            int(r["movieId"]),
            numero(r["rating"]),
            int(r["timestamp"])
        )
        for r in ratings
    ]
    insertar(cur, """
        INSERT INTO movielens.ratings
        (user_id, movie_id, rating, rating_timestamp)
        VALUES %s
    """, filas_ratings)
    print(f"Valoraciones insertadas: {len(filas_ratings)}")

    filas_tags = [
        (
            int(r["userId"]),
            int(r["movieId"]),
            r["tag"],
            int(r["timestamp"])
        )
        for r in tags
    ]
    insertar(cur, """
        INSERT INTO movielens.tags
        (user_id, movie_id, tag, tag_timestamp)
        VALUES %s
    """, filas_tags)
    print(f"Etiquetas insertadas: {len(filas_tags)}")

    filas_links = [
        (
            int(r["movieId"]),
            int(r["imdbId"]),
            numero(r["tmdbId"], int)
        )
        for r in links
    ]
    insertar(cur, """
        INSERT INTO movielens.links
        (movie_id, imdb_id, tmdb_id)
        VALUES %s
    """, filas_links)
    print(f"Enlaces insertados: {len(filas_links)}")

    generos = sorted({
        genero
        for r in movies
        for genero in r["genres"].split("|")
    })

    insertar(cur, """
        INSERT INTO movielens.genres (genre)
        VALUES %s
    """, [(g,) for g in generos])

    cur.execute("SELECT genre, genre_id FROM movielens.genres")
    mapa_generos = dict(cur.fetchall())

    relaciones = set()
    for r in movies:
        movie_id = int(r["movieId"])
        for genero in r["genres"].split("|"):
            relaciones.add((movie_id, mapa_generos[genero]))

    insertar(cur, """
        INSERT INTO movielens.movie_genres
        (movie_id, genre_id)
        VALUES %s
    """, sorted(relaciones))

    print(f"Géneros insertados: {len(generos)}")
    print(f"Relaciones película-género: {len(relaciones)}")

def validar(cur):
    print("\n" + "=" * 65)
    print("VALIDACIÓN DE CARGA POSTGRESQL")
    print("=" * 65)

    tablas = {
        "wine": "wine.mediciones",
        "penguins": "penguins.observaciones",
        "movies": "movielens.movies",
        "ratings": "movielens.ratings",
        "tags": "movielens.tags",
        "links": "movielens.links",
        "genres": "movielens.genres",
        "movie_genres": "movielens.movie_genres",
    }

    errores = []
    for nombre, tabla in tablas.items():
        total = contar(cur, tabla)
        esperado = ESPERADOS[nombre]
        estado = "OK" if total == esperado else "ERROR"
        print(f"{nombre:15} {total:>8} / {esperado:<8} {estado}")
        if total != esperado:
            errores.append(nombre)

    if errores:
        raise RuntimeError(
            "Recuentos incorrectos: " + ", ".join(errores)
        )

    print("\nTODAS LAS TABLAS VALIDAS.")

def main():
    print("=" * 65)
    print("CARGA DE DATASETS EN POSTGRESQL")
    print("=" * 65)
    print("Base de datos:", PG_CONFIG["dbname"])

    for fichero in (WINE_CSV, PENGUINS_CSV):
        if not fichero.exists():
            raise FileNotFoundError(f"Falta el fichero: {fichero}")

    for nombre in ("movies.csv", "ratings.csv", "tags.csv", "links.csv"):
        if not (MOVIE_DIR / nombre).exists():
            raise FileNotFoundError(f"Falta el fichero: {MOVIE_DIR / nombre}")

    conexion = psycopg2.connect(**PG_CONFIG)

    try:
        with conexion:
            with conexion.cursor() as cur:
                print("\nVaciando tablas anteriores...")
                cur.execute("""
                    TRUNCATE TABLE
                        movielens.movie_genres,
                        movielens.genres,
                        movielens.tags,
                        movielens.ratings,
                        movielens.links,
                        movielens.movies,
                        wine.mediciones,
                        penguins.observaciones
                    RESTART IDENTITY CASCADE
                """)

                cargar_wine(cur)
                cargar_penguins(cur)
                cargar_movielens(cur)
                validar(cur)

        print("\nTRANSACCIÓN CONFIRMADA.")
    except Exception:
        conexion.rollback()
        print("\nERROR: se ha revertido la transacción.")
        raise
    finally:
        conexion.close()

if __name__ == "__main__":
    main()
