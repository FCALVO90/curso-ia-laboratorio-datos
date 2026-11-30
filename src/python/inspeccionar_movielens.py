from pathlib import Path
from datetime import datetime
import json
import sys

import pandas as pd


RAIZ = Path(__file__).resolve().parents[2]

RAW_DIR = (
    RAIZ / "datos" / "raw" /
    "movielens" / "ml-latest-small"
)

SALIDA = RAIZ / "salidas" / "movielens" / "python"
CSV_DIR = SALIDA / "csv"
JSON_DIR = SALIDA / "json"
LOG_DIR = SALIDA / "logs"

for directorio in (CSV_DIR, JSON_DIR, LOG_DIR):
    directorio.mkdir(parents=True, exist_ok=True)

LOG_FILE = LOG_DIR / "01_inspeccionar_movielens.log"

ARCHIVOS = {
    "movies": RAW_DIR / "movies.csv",
    "ratings": RAW_DIR / "ratings.csv",
    "tags": RAW_DIR / "tags.csv",
    "links": RAW_DIR / "links.csv",
}


def log(*mensajes):
    texto = " ".join(str(x) for x in mensajes)
    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(texto + "\n")


def perfil(nombre, df):
    filas = []

    for columna in df.columns:
        s = df[columna]

        filas.append({
            "dataset": nombre,
            "columna": columna,
            "tipo": str(s.dtype),
            "registros": len(s),
            "nulos": int(s.isna().sum()),
            "porcentaje_nulos": round(
                s.isna().mean() * 100,
                4
            ),
            "valores_unicos": int(
                s.nunique(dropna=True)
            )
        })

    return pd.DataFrame(filas)


if __name__ == "__main__":

    LOG_FILE.write_text("", encoding="utf-8")

    log("=" * 72)
    log("INSPECCION MOVIELENS")
    log("=" * 72)
    log(
        "Inicio:",
        datetime.now().isoformat(timespec="seconds")
    )
    log("")

    faltantes = [
        str(ruta)
        for ruta in ARCHIVOS.values()
        if not ruta.exists()
    ]

    if faltantes:
        log("ERROR. Ficheros ausentes:")

        for fichero in faltantes:
            log(fichero)

        sys.exit(1)

    datos = {
        nombre: pd.read_csv(ruta)
        for nombre, ruta in ARCHIVOS.items()
    }

    movies = datos["movies"]
    ratings = datos["ratings"]
    tags = datos["tags"]
    links = datos["links"]

    # ========================================================
    # INVENTARIO
    # ========================================================

    inventario = []

    perfiles = []

    for nombre, df in datos.items():

        duplicados = int(
            df.duplicated().sum()
        )

        inventario.append({
            "dataset": nombre,
            "filas": len(df),
            "columnas": df.shape[1],
            "nulos": int(
                df.isna().sum().sum()
            ),
            "duplicados": duplicados
        })

        perfiles.append(
            perfil(nombre, df)
        )

        log(
            f"{nombre}:",
            f"{len(df)} filas,",
            f"{df.shape[1]} columnas,",
            f"{df.isna().sum().sum()} nulos,",
            f"{duplicados} duplicados"
        )

    inventario_df = pd.DataFrame(inventario)

    inventario_df.to_csv(
        CSV_DIR / "01_inventario_movielens.csv",
        index=False
    )

    pd.concat(
        perfiles,
        ignore_index=True
    ).to_csv(
        CSV_DIR / "02_perfil_columnas_movielens.csv",
        index=False
    )

    # ========================================================
    # CLAVES E INTEGRIDAD
    # ========================================================

    movie_ids = set(movies["movieId"])

    integridad = pd.DataFrame([
        {
            "control": "movies_movieId_unico",
            "valor": movies["movieId"].nunique(),
            "esperado": len(movies),
            "valido":
                movies["movieId"].nunique() == len(movies)
        },
        {
            "control": "links_movieId_unico",
            "valor": links["movieId"].nunique(),
            "esperado": len(links),
            "valido":
                links["movieId"].nunique() == len(links)
        },
        {
            "control": "ratings_movieId_huerfanos",
            "valor": int(
                (~ratings["movieId"].isin(movie_ids)).sum()
            ),
            "esperado": 0,
            "valido": bool(
                (~ratings["movieId"].isin(movie_ids)).sum()
                == 0
            )
        },
        {
            "control": "tags_movieId_huerfanos",
            "valor": int(
                (~tags["movieId"].isin(movie_ids)).sum()
            ),
            "esperado": 0,
            "valido": bool(
                (~tags["movieId"].isin(movie_ids)).sum()
                == 0
            )
        },
        {
            "control": "links_movieId_huerfanos",
            "valor": int(
                (~links["movieId"].isin(movie_ids)).sum()
            ),
            "esperado": 0,
            "valido": bool(
                (~links["movieId"].isin(movie_ids)).sum()
                == 0
            )
        },
        {
            "control": "ratings_user_movie_duplicados",
            "valor": int(
                ratings.duplicated(
                    ["userId", "movieId"]
                ).sum()
            ),
            "esperado": 0,
            "valido": bool(
                ratings.duplicated(
                    ["userId", "movieId"]
                ).sum() == 0
            )
        }
    ])

    integridad.to_csv(
        CSV_DIR / "03_integridad_referencial.csv",
        index=False
    )

    # ========================================================
    # RATINGS
    # ========================================================

    distribucion_ratings = (
        ratings["rating"]
        .value_counts()
        .sort_index()
        .rename_axis("rating")
        .reset_index(name="registros")
    )

    distribucion_ratings[
        "porcentaje"
    ] = (
        distribucion_ratings["registros"]
        / len(ratings)
        * 100
    ).round(4)

    distribucion_ratings.to_csv(
        CSV_DIR / "04_distribucion_ratings.csv",
        index=False
    )

    # ========================================================
    # GENEROS
    # ========================================================

    generos = (
        movies[["movieId", "genres"]]
        .assign(
            genre=lambda x:
                x["genres"].str.split("|")
        )
        .explode("genre")
        [["movieId", "genre"]]
    )

    generos.to_csv(
        CSV_DIR / "05_movie_genres_normalizado.csv",
        index=False
    )

    resumen_generos = (
        generos["genre"]
        .value_counts()
        .rename_axis("genre")
        .reset_index(name="peliculas")
    )

    resumen_generos.to_csv(
        CSV_DIR / "06_resumen_generos.csv",
        index=False
    )

    # ========================================================
    # TAGS
    # ========================================================

    top_tags = (
        tags["tag"]
        .value_counts()
        .rename_axis("tag")
        .reset_index(name="registros")
        .head(50)
    )

    top_tags.to_csv(
        CSV_DIR / "07_top_tags.csv",
        index=False
    )

    # ========================================================
    # TIMESTAMPS
    # ========================================================

    fechas_ratings = pd.to_datetime(
        ratings["timestamp"],
        unit="s",
        errors="coerce"
    )

    fechas_tags = pd.to_datetime(
        tags["timestamp"],
        unit="s",
        errors="coerce"
    )

    temporal = pd.DataFrame([
        {
            "dataset": "ratings",
            "fecha_min": fechas_ratings.min(),
            "fecha_max": fechas_ratings.max(),
            "fechas_invalidas":
                int(fechas_ratings.isna().sum())
        },
        {
            "dataset": "tags",
            "fecha_min": fechas_tags.min(),
            "fecha_max": fechas_tags.max(),
            "fechas_invalidas":
                int(fechas_tags.isna().sum())
        }
    ])

    temporal.to_csv(
        CSV_DIR / "08_control_temporal.csv",
        index=False
    )

    # ========================================================
    # LINKS
    # ========================================================

    control_links = pd.DataFrame([
        {
            "control": "imdbId_nulos",
            "valor":
                int(links["imdbId"].isna().sum())
        },
        {
            "control": "tmdbId_nulos",
            "valor":
                int(links["tmdbId"].isna().sum())
        },
        {
            "control": "imdbId_duplicados_no_nulos",
            "valor": int(
                links["imdbId"]
                .dropna()
                .duplicated()
                .sum()
            )
        },
        {
            "control": "tmdbId_duplicados_no_nulos",
            "valor": int(
                links["tmdbId"]
                .dropna()
                .duplicated()
                .sum()
            )
        }
    ])

    control_links.to_csv(
        CSV_DIR / "09_control_links.csv",
        index=False
    )

    # ========================================================
    # CARDINALIDADES
    # ========================================================

    cardinalidades = pd.DataFrame([
        {
            "metrica": "peliculas",
            "valor": len(movies)
        },
        {
            "metrica": "ratings",
            "valor": len(ratings)
        },
        {
            "metrica": "usuarios_ratings",
            "valor": ratings["userId"].nunique()
        },
        {
            "metrica": "peliculas_con_rating",
            "valor": ratings["movieId"].nunique()
        },
        {
            "metrica": "tags",
            "valor": len(tags)
        },
        {
            "metrica": "usuarios_tags",
            "valor": tags["userId"].nunique()
        },
        {
            "metrica": "peliculas_con_tags",
            "valor": tags["movieId"].nunique()
        },
        {
            "metrica": "tags_distintos",
            "valor": tags["tag"].nunique()
        },
        {
            "metrica": "generos_distintos",
            "valor": generos["genre"].nunique()
        }
    ])

    cardinalidades.to_csv(
        CSV_DIR / "10_cardinalidades.csv",
        index=False
    )

    # ========================================================
    # JSON
    # ========================================================

    resumen = {
        "dataset": "MovieLens ml-latest-small",

        "fecha_ejecucion":
            datetime.now().isoformat(
                timespec="seconds"
            ),

        "movies": {
            "filas": int(len(movies)),
            "movieId_unicos":
                int(movies["movieId"].nunique())
        },

        "ratings": {
            "filas": int(len(ratings)),
            "usuarios":
                int(ratings["userId"].nunique()),
            "peliculas":
                int(ratings["movieId"].nunique()),
            "rating_min":
                float(ratings["rating"].min()),
            "rating_max":
                float(ratings["rating"].max()),
            "duplicados_user_movie":
                int(
                    ratings.duplicated(
                        ["userId", "movieId"]
                    ).sum()
                )
        },

        "tags": {
            "filas": int(len(tags)),
            "usuarios":
                int(tags["userId"].nunique()),
            "peliculas":
                int(tags["movieId"].nunique()),
            "tags_distintos":
                int(tags["tag"].nunique())
        },

        "links": {
            "filas": int(len(links)),
            "tmdbId_nulos":
                int(links["tmdbId"].isna().sum()),
            "tmdbId_duplicados":
                int(
                    links["tmdbId"]
                    .dropna()
                    .duplicated()
                    .sum()
                )
        },

        "integridad": {
            "ratings_huerfanos":
                int(
                    (~ratings["movieId"]
                     .isin(movie_ids)).sum()
                ),
            "tags_huerfanos":
                int(
                    (~tags["movieId"]
                     .isin(movie_ids)).sum()
                ),
            "links_huerfanos":
                int(
                    (~links["movieId"]
                     .isin(movie_ids)).sum()
                )
        }
    }

    with (
        JSON_DIR /
        "01_resumen_inspeccion_movielens.json"
    ).open(
        "w",
        encoding="utf-8"
    ) as f:
        json.dump(
            resumen,
            f,
            indent=2,
            ensure_ascii=False
        )

    log("")
    log("CONTROL DE INTEGRIDAD")
    log(integridad.to_string(index=False))

    log("")
    log("CARDINALIDADES")
    log(cardinalidades.to_string(index=False))

    log("")
    log("LINKS")
    log(control_links.to_string(index=False))

    log("")
    log("INSPECCION COMPLETADA.")
    log("Ningun fichero RAW ha sido modificado.")

    log(
        "Fin:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    log("=" * 72)
