from pathlib import Path
from datetime import datetime
from decimal import Decimal
import json
import os
import sys

import pandas as pd
import psycopg2


# ============================================================
# CONFIGURACION
# ============================================================

RAIZ = Path(__file__).resolve().parents[2]

SALIDA = RAIZ / "salidas" / "movielens" / "python"
CSV_DIR = SALIDA / "csv"
JSON_DIR = SALIDA / "json"
LOG_DIR = SALIDA / "logs"

for directorio in (CSV_DIR, JSON_DIR, LOG_DIR):
    directorio.mkdir(parents=True, exist_ok=True)

LOG_FILE = LOG_DIR / "02_analisis_movielens_postgresql.log"

PG_CONFIG = {
    "dbname": os.getenv("PGDATABASE", "curso_ia"),
    "host": os.getenv("PGHOST", "/var/run/postgresql"),
    "port": os.getenv("PGPORT", "5432"),
}

if os.getenv("PGUSER"):
    PG_CONFIG["user"] = os.getenv("PGUSER")


# ============================================================
# LOG
# ============================================================

def log(*mensajes):
    texto = " ".join(str(x) for x in mensajes)
    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as fichero:
        fichero.write(texto + "\n")


# ============================================================
# POSTGRESQL
# ============================================================

def conectar():
    return psycopg2.connect(**PG_CONFIG)


def consultar(conexion, sql):
    with conexion.cursor() as cursor:
        cursor.execute(sql)

        columnas = [
            descripcion.name
            for descripcion in cursor.description
        ]

        filas = cursor.fetchall()

    return pd.DataFrame(
        filas,
        columns=columnas
    )


def convertir_json(valor):
    if isinstance(valor, Decimal):
        return float(valor)

    if isinstance(valor, pd.Timestamp):
        return valor.isoformat()

    return valor


# ============================================================
# CONSULTAS ANALITICAS
# ============================================================

CONSULTAS = {

    # --------------------------------------------------------
    # 01
    # --------------------------------------------------------

    "01_resumen_general": """
        SELECT
            (SELECT COUNT(*) FROM movielens.movies)
                AS peliculas,

            (SELECT COUNT(*) FROM movielens.ratings)
                AS ratings,

            (SELECT COUNT(*) FROM movielens.tags)
                AS tags,

            (SELECT COUNT(*) FROM movielens.links)
                AS links,

            (SELECT COUNT(*) FROM movielens.genres)
                AS generos,

            (SELECT COUNT(*) FROM movielens.movie_genres)
                AS relaciones_genero,

            COUNT(DISTINCT user_id)
                AS usuarios,

            COUNT(DISTINCT movie_id)
                AS peliculas_valoradas,

            MIN(rating)
                AS rating_min,

            MAX(rating)
                AS rating_max,

            AVG(rating)
                AS rating_medio

        FROM movielens.ratings
    """,

    # --------------------------------------------------------
    # 02
    # --------------------------------------------------------

    "02_distribucion_ratings": """
        SELECT
            rating,
            COUNT(*) AS registros,

            ROUND(
                100.0 * COUNT(*) /
                SUM(COUNT(*)) OVER (),
                4
            ) AS porcentaje

        FROM movielens.ratings

        GROUP BY rating
        ORDER BY rating
    """,

    # --------------------------------------------------------
    # 03
    # --------------------------------------------------------

    "03_top_peliculas_valoraciones": """
        SELECT
            m.movie_id,
            m.title,
            COUNT(*) AS numero_ratings,
            ROUND(
                AVG(r.rating),
                4
            ) AS rating_medio

        FROM movielens.movies AS m

        JOIN movielens.ratings AS r
            ON r.movie_id = m.movie_id

        GROUP BY
            m.movie_id,
            m.title

        ORDER BY
            numero_ratings DESC,
            rating_medio DESC,
            m.movie_id

        LIMIT 30
    """,

    # --------------------------------------------------------
    # 04
    # --------------------------------------------------------

    "04_mejores_peliculas_50_votos": """
        SELECT
            m.movie_id,
            m.title,
            COUNT(*) AS numero_ratings,

            ROUND(
                AVG(r.rating),
                4
            ) AS rating_medio

        FROM movielens.movies AS m

        JOIN movielens.ratings AS r
            ON r.movie_id = m.movie_id

        GROUP BY
            m.movie_id,
            m.title

        HAVING COUNT(*) >= 50

        ORDER BY
            rating_medio DESC,
            numero_ratings DESC,
            m.movie_id

        LIMIT 30
    """,

    # --------------------------------------------------------
    # 05
    # --------------------------------------------------------

    "05_usuarios_mas_activos": """
        SELECT
            user_id,
            COUNT(*) AS numero_ratings,

            ROUND(
                AVG(rating),
                4
            ) AS rating_medio,

            MIN(
                to_timestamp(
                    rating_timestamp
                )
            ) AS primera_actividad,

            MAX(
                to_timestamp(
                    rating_timestamp
                )
            ) AS ultima_actividad

        FROM movielens.ratings

        GROUP BY user_id

        ORDER BY
            numero_ratings DESC,
            user_id

        LIMIT 30
    """,

    # --------------------------------------------------------
    # 06
    # --------------------------------------------------------

    "06_generos": """
        SELECT
            g.genre,

            COUNT(
                DISTINCT mg.movie_id
            ) AS peliculas,

            COUNT(
                r.user_id
            ) AS numero_ratings,

            ROUND(
                AVG(r.rating),
                4
            ) AS rating_medio

        FROM movielens.genres AS g

        JOIN movielens.movie_genres AS mg
            ON mg.genre_id = g.genre_id

        LEFT JOIN movielens.ratings AS r
            ON r.movie_id = mg.movie_id

        GROUP BY g.genre

        ORDER BY
            numero_ratings DESC,
            g.genre
    """,

    # --------------------------------------------------------
    # 07
    # --------------------------------------------------------

    "07_actividad_mensual": """
        SELECT
            date_trunc(
                'month',
                to_timestamp(
                    rating_timestamp
                )
            ) AS mes,

            COUNT(*) AS numero_ratings,

            COUNT(
                DISTINCT user_id
            ) AS usuarios_activos,

            ROUND(
                AVG(rating),
                4
            ) AS rating_medio

        FROM movielens.ratings

        GROUP BY 1
        ORDER BY 1
    """,

    # --------------------------------------------------------
    # 08
    # --------------------------------------------------------

    "08_top_tags": """
        SELECT
            lower(
                btrim(tag)
            ) AS tag_normalizado,

            COUNT(*) AS usos

        FROM movielens.tags

        GROUP BY
            lower(
                btrim(tag)
            )

        ORDER BY
            usos DESC,
            tag_normalizado

        LIMIT 50
    """,

    # --------------------------------------------------------
    # 09
    # --------------------------------------------------------

    "09_peliculas_mas_etiquetadas": """
        SELECT
            m.movie_id,
            m.title,

            COUNT(
                t.tag_id
            ) AS numero_tags,

            COUNT(
                DISTINCT lower(
                    btrim(t.tag)
                )
            ) AS tags_distintos

        FROM movielens.movies AS m

        JOIN movielens.tags AS t
            ON t.movie_id = m.movie_id

        GROUP BY
            m.movie_id,
            m.title

        ORDER BY
            numero_tags DESC,
            tags_distintos DESC,
            m.movie_id

        LIMIT 30
    """,

    # --------------------------------------------------------
    # 10
    # --------------------------------------------------------

    "10_peliculas_sin_ratings": """
        SELECT
            m.movie_id,
            m.title

        FROM movielens.movies AS m

        LEFT JOIN movielens.ratings AS r
            ON r.movie_id = m.movie_id

        WHERE r.movie_id IS NULL

        ORDER BY m.movie_id
    """,

    # --------------------------------------------------------
    # 11
    # --------------------------------------------------------

    "11_ranking_ponderado": """
        WITH global AS (

            SELECT
                AVG(rating) AS media_global

            FROM movielens.ratings
        ),

        peliculas AS (

            SELECT
                m.movie_id,
                m.title,

                COUNT(*) AS votos,

                AVG(
                    r.rating
                ) AS rating_medio

            FROM movielens.movies AS m

            JOIN movielens.ratings AS r
                ON r.movie_id = m.movie_id

            GROUP BY
                m.movie_id,
                m.title
        )

        SELECT
            p.movie_id,
            p.title,
            p.votos,

            ROUND(
                p.rating_medio,
                4
            ) AS rating_medio,

            ROUND(
                (
                    p.votos::numeric /
                    (p.votos + 20)
                ) * p.rating_medio
                +
                (
                    20::numeric /
                    (p.votos + 20)
                ) * g.media_global,
                4
            ) AS rating_ponderado

        FROM peliculas AS p

        CROSS JOIN global AS g

        WHERE p.votos >= 20

        ORDER BY
            rating_ponderado DESC,
            p.votos DESC,
            p.movie_id

        LIMIT 50
    """,

    # --------------------------------------------------------
    # 12
    # --------------------------------------------------------

    "12_ratings_por_pelicula": """
        SELECT
            m.movie_id,
            m.title,

            COUNT(
                r.user_id
            ) AS numero_ratings,

            AVG(
                r.rating
            ) AS rating_medio

        FROM movielens.movies AS m

        LEFT JOIN movielens.ratings AS r
            ON r.movie_id = m.movie_id

        GROUP BY
            m.movie_id,
            m.title

        ORDER BY
            numero_ratings DESC,
            m.movie_id
    """
}


# ============================================================
# VALIDACIONES
# ============================================================

def validar_resultados(resultados):
    controles = []

    resumen = resultados[
        "01_resumen_general"
    ].iloc[0]

    esperados = {
        "peliculas": 9742,
        "ratings": 100836,
        "tags": 3683,
        "links": 9742,
        "generos": 20,
        "relaciones_genero": 22084,
        "usuarios": 610,
        "peliculas_valoradas": 9724
    }

    for columna, esperado in esperados.items():
        obtenido = int(
            resumen[columna]
        )

        controles.append({
            "comprobacion": columna,
            "esperado": esperado,
            "obtenido": obtenido,
            "valido": obtenido == esperado
        })

    peliculas_sin_rating = len(
        resultados[
            "10_peliculas_sin_ratings"
        ]
    )

    controles.append({
        "comprobacion":
            "peliculas_sin_ratings",
        "esperado": 18,
        "obtenido":
            peliculas_sin_rating,
        "valido":
            peliculas_sin_rating == 18
    })

    distribucion_total = int(
        resultados[
            "02_distribucion_ratings"
        ]["registros"].sum()
    )

    controles.append({
        "comprobacion":
            "suma_distribucion_ratings",
        "esperado": 100836,
        "obtenido":
            distribucion_total,
        "valido":
            distribucion_total == 100836
    })

    return pd.DataFrame(controles)


# ============================================================
# MAIN
# ============================================================

def main():
    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log(
        "ANALISIS MOVIELENS DESDE POSTGRESQL"
    )
    log("=" * 72)

    log(
        "Inicio:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log(
        "Base:",
        PG_CONFIG["dbname"]
    )

    conexion = None

    try:
        conexion = conectar()

        log(
            "Conexion PostgreSQL: OK"
        )

        resultados = {}

        for nombre, sql in CONSULTAS.items():
            log("")
            log("Ejecutando:", nombre)

            df = consultar(
                conexion,
                sql
            )

            resultados[nombre] = df

            fichero = (
                CSV_DIR /
                f"{nombre}.csv"
            )

            df.to_csv(
                fichero,
                index=False
            )

            log(
                "Filas:",
                len(df),
                "|",
                fichero.relative_to(
                    RAIZ
                )
            )

        # ----------------------------------------------------
        # VALIDACIONES
        # ----------------------------------------------------

        validaciones = validar_resultados(
            resultados
        )

        fichero_validaciones = (
            CSV_DIR /
            "13_validaciones_movielens.csv"
        )

        validaciones.to_csv(
            fichero_validaciones,
            index=False
        )

        todo_valido = bool(
            validaciones[
                "valido"
            ].all()
        )

        # ----------------------------------------------------
        # JSON
        # ----------------------------------------------------

        resumen = resultados[
            "01_resumen_general"
        ].iloc[0]

        ranking = resultados[
            "11_ranking_ponderado"
        ]

        top = (
            ranking.iloc[0]
            if not ranking.empty
            else None
        )

        resumen_json = {
            "dataset":
                "MovieLens ml-latest-small",

            "fuente":
                "PostgreSQL curso_ia",

            "fecha_ejecucion":
                datetime.now().isoformat(
                    timespec="seconds"
                ),

            "peliculas":
                int(
                    resumen["peliculas"]
                ),

            "ratings":
                int(
                    resumen["ratings"]
                ),

            "tags":
                int(
                    resumen["tags"]
                ),

            "links":
                int(
                    resumen["links"]
                ),

            "generos":
                int(
                    resumen["generos"]
                ),

            "relaciones_genero":
                int(
                    resumen[
                        "relaciones_genero"
                    ]
                ),

            "usuarios":
                int(
                    resumen["usuarios"]
                ),

            "peliculas_valoradas":
                int(
                    resumen[
                        "peliculas_valoradas"
                    ]
                ),

            "rating_min":
                float(
                    resumen["rating_min"]
                ),

            "rating_max":
                float(
                    resumen["rating_max"]
                ),

            "rating_medio":
                float(
                    resumen["rating_medio"]
                ),

            "peliculas_sin_ratings":
                int(
                    len(
                        resultados[
                            "10_peliculas_sin_ratings"
                        ]
                    )
                ),

            "validacion_completa":
                todo_valido,

            "mejor_ranking_ponderado":
                (
                    None
                    if top is None
                    else {
                        "movie_id":
                            int(
                                top[
                                    "movie_id"
                                ]
                            ),

                        "title":
                            str(
                                top[
                                    "title"
                                ]
                            ),

                        "votos":
                            int(
                                top[
                                    "votos"
                                ]
                            ),

                        "rating_medio":
                            float(
                                top[
                                    "rating_medio"
                                ]
                            ),

                        "rating_ponderado":
                            float(
                                top[
                                    "rating_ponderado"
                                ]
                            )
                    }
                )
        }

        fichero_json = (
            JSON_DIR /
            "01_resumen_analisis_movielens.json"
        )

        with fichero_json.open(
            "w",
            encoding="utf-8"
        ) as fichero:
            json.dump(
                resumen_json,
                fichero,
                indent=2,
                ensure_ascii=False,
                default=convertir_json
            )

        # ----------------------------------------------------
        # LOG RESULTADOS
        # ----------------------------------------------------

        log("")
        log("=" * 72)
        log("RESUMEN GENERAL")
        log("=" * 72)

        log(
            resultados[
                "01_resumen_general"
            ].to_string(
                index=False
            )
        )

        log("")
        log("=" * 72)
        log("TOP 10 PELICULAS POR NUMERO DE RATINGS")
        log("=" * 72)

        log(
            resultados[
                "03_top_peliculas_valoraciones"
            ]
            .head(10)
            .to_string(
                index=False
            )
        )

        log("")
        log("=" * 72)
        log("TOP 10 RANKING PONDERADO")
        log("=" * 72)

        log(
            ranking
            .head(10)
            .to_string(
                index=False
            )
        )

        log("")
        log("=" * 72)
        log("VALIDACIONES")
        log("=" * 72)

        log(
            validaciones.to_string(
                index=False
            )
        )

        log("")
        log(
            "VALIDACION COMPLETA:",
            todo_valido
        )

        if not todo_valido:
            raise RuntimeError(
                "Alguna validacion de MovieLens ha fallado."
            )

        log("")
        log("ANALISIS COMPLETADO")

        log(
            "CSV:",
            CSV_DIR.relative_to(
                RAIZ
            )
        )

        log(
            "JSON:",
            JSON_DIR.relative_to(
                RAIZ
            )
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
        if conexion is not None:
            conexion.close()


if __name__ == "__main__":
    main()
