from pathlib import Path
from datetime import datetime
import json
import sys

import pandas as pd
import matplotlib.pyplot as plt


RAIZ = Path(__file__).resolve().parents[2]

CSV_DIR = RAIZ / "salidas" / "movielens" / "python" / "csv"
GRAFICOS_DIR = RAIZ / "salidas" / "movielens" / "python" / "graficos"
JSON_DIR = RAIZ / "salidas" / "movielens" / "python" / "json"
LOG_DIR = RAIZ / "salidas" / "movielens" / "python" / "logs"

for directorio in (GRAFICOS_DIR, JSON_DIR, LOG_DIR):
    directorio.mkdir(parents=True, exist_ok=True)

LOG_FILE = LOG_DIR / "03_graficar_movielens.log"


def log(*mensajes):
    texto = " ".join(str(x) for x in mensajes)
    print(texto)

    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(texto + "\n")


def cargar(nombre):
    fichero = CSV_DIR / f"{nombre}.csv"

    if not fichero.exists():
        raise FileNotFoundError(f"No existe {fichero}")

    return pd.read_csv(fichero)


def guardar(figura, nombre):
    png = GRAFICOS_DIR / f"{nombre}.png"
    pdf = GRAFICOS_DIR / f"{nombre}.pdf"

    figura.savefig(
        png,
        dpi=180,
        bbox_inches="tight"
    )

    figura.savefig(
        pdf,
        bbox_inches="tight"
    )

    plt.close(figura)

    log("PNG:", png.relative_to(RAIZ))
    log("PDF:", pdf.relative_to(RAIZ))


def acortar(texto, longitud=45):
    texto = str(texto)

    if len(texto) <= longitud:
        return texto

    return texto[:longitud - 3] + "..."


def grafico_01(distribucion):
    fig, ax = plt.subplots(figsize=(9, 5))

    ax.bar(
        distribucion["rating"].astype(str),
        distribucion["registros"],
        color="tab:blue"
    )

    ax.set_title("Distribucion de ratings")
    ax.set_xlabel("Rating")
    ax.set_ylabel("Numero de valoraciones")

    for i, valor in enumerate(distribucion["registros"]):
        ax.text(
            i,
            valor,
            f"{int(valor):,}".replace(",", "."),
            ha="center",
            va="bottom",
            fontsize=8
        )

    fig.tight_layout()

    guardar(
        fig,
        "01_distribucion_ratings"
    )


def grafico_02(top):
    df = top.head(15).copy()

    df["titulo_corto"] = df["title"].map(acortar)

    df = df.sort_values("numero_ratings")

    fig, ax = plt.subplots(figsize=(12, 8))

    ax.barh(
        df["titulo_corto"],
        df["numero_ratings"],
        color="tab:orange"
    )

    ax.set_title(
        "Peliculas con mayor numero de valoraciones"
    )
    ax.set_xlabel("Numero de ratings")
    ax.set_ylabel("Pelicula")

    fig.tight_layout()

    guardar(
        fig,
        "02_top_peliculas_valoraciones"
    )


def grafico_03(mejores):
    df = mejores.head(15).copy()

    df["titulo_corto"] = df["title"].map(acortar)

    df = df.sort_values("rating_medio")

    fig, ax = plt.subplots(figsize=(12, 8))

    ax.barh(
        df["titulo_corto"],
        df["rating_medio"],
        color="tab:green"
    )

    ax.set_title(
        "Mejores peliculas con al menos 50 valoraciones"
    )
    ax.set_xlabel("Rating medio")
    ax.set_ylabel("Pelicula")
    ax.set_xlim(3.5, 5.0)

    fig.tight_layout()

    guardar(
        fig,
        "03_mejores_peliculas_50_votos"
    )


def grafico_04(usuarios):
    df = usuarios.head(15).copy()

    df["usuario"] = (
        "Usuario " +
        df["user_id"].astype(str)
    )

    df = df.sort_values("numero_ratings")

    fig, ax = plt.subplots(figsize=(10, 7))

    ax.barh(
        df["usuario"],
        df["numero_ratings"],
        color="tab:purple"
    )

    ax.set_title("Usuarios mas activos")
    ax.set_xlabel("Numero de ratings")
    ax.set_ylabel("Usuario")

    fig.tight_layout()

    guardar(
        fig,
        "04_usuarios_mas_activos"
    )


def grafico_05(generos):
    df = generos.copy()

    df = df[
        df["genre"] != "(no genres listed)"
    ]

    df = df.sort_values("numero_ratings")

    fig, ax = plt.subplots(figsize=(11, 8))

    ax.barh(
        df["genre"],
        df["numero_ratings"],
        color="tab:cyan"
    )

    ax.set_title(
        "Popularidad de los generos"
    )
    ax.set_xlabel("Numero de valoraciones")
    ax.set_ylabel("Genero")

    fig.tight_layout()

    guardar(
        fig,
        "05_generos_populares"
    )


def grafico_06(generos):
    df = generos.copy()

    df = df[
        df["genre"] != "(no genres listed)"
    ]

    df = df.sort_values("rating_medio")

    fig, ax = plt.subplots(figsize=(11, 8))

    ax.barh(
        df["genre"],
        df["rating_medio"],
        color="tab:red"
    )

    ax.set_title("Rating medio por genero")
    ax.set_xlabel("Rating medio")
    ax.set_ylabel("Genero")
    ax.set_xlim(0, 5)

    fig.tight_layout()

    guardar(
        fig,
        "06_rating_medio_por_genero"
    )


def grafico_07(actividad):
    df = actividad.copy()

    df["mes"] = pd.to_datetime(
        df["mes"],
        errors="coerce",
        utc=True
    ).dt.tz_localize(None)

    df = df.dropna(subset=["mes"])

    fig, ax = plt.subplots(figsize=(13, 6))

    ax.plot(
        df["mes"],
        df["numero_ratings"],
        linewidth=1.2,
        color="tab:blue"
    )

    ax.set_title(
        "Evolucion mensual de la actividad"
    )
    ax.set_xlabel("Mes")
    ax.set_ylabel("Numero de ratings")

    fig.autofmt_xdate()
    fig.tight_layout()

    guardar(
        fig,
        "07_actividad_temporal"
    )


def grafico_08(tags):
    df = tags.head(20).copy()

    df = df.sort_values("usos")

    fig, ax = plt.subplots(figsize=(11, 8))

    ax.barh(
        df["tag_normalizado"],
        df["usos"],
        color="tab:olive"
    )

    ax.set_title("Tags mas utilizados")
    ax.set_xlabel("Numero de usos")
    ax.set_ylabel("Tag")

    fig.tight_layout()

    guardar(
        fig,
        "08_top_tags"
    )


def grafico_09(ratings_pelicula):
    df = ratings_pelicula.copy()

    df = df[
        (df["numero_ratings"] > 0)
        &
        (df["rating_medio"].notna())
    ]

    fig, ax = plt.subplots(figsize=(10, 6))

    ax.scatter(
        df["numero_ratings"],
        df["rating_medio"],
        alpha=0.25,
        s=16,
        color="tab:blue"
    )

    ax.set_title(
        "Popularidad frente a rating medio"
    )
    ax.set_xlabel("Numero de valoraciones")
    ax.set_ylabel("Rating medio")
    ax.set_ylim(0, 5.2)

    fig.tight_layout()

    guardar(
        fig,
        "09_popularidad_vs_rating"
    )


def grafico_10(
    distribucion,
    top,
    generos,
    actividad,
    ratings_pelicula
):
    fig, axes = plt.subplots(
        2,
        2,
        figsize=(15, 11)
    )

    # Distribución ratings
    axes[0, 0].bar(
        distribucion["rating"].astype(str),
        distribucion["registros"],
        color="tab:blue"
    )

    axes[0, 0].set_title(
        "Distribucion de ratings"
    )

    axes[0, 0].set_xlabel("Rating")
    axes[0, 0].set_ylabel("Registros")

    # Top películas
    top10 = top.head(10).copy()
    top10["titulo_corto"] = (
        top10["title"].map(
            lambda x: acortar(x, 30)
        )
    )

    top10 = top10.sort_values(
        "numero_ratings"
    )

    axes[0, 1].barh(
        top10["titulo_corto"],
        top10["numero_ratings"],
        color="tab:orange"
    )

    axes[0, 1].set_title(
        "Peliculas mas valoradas"
    )

    # Actividad temporal
    temporal = actividad.copy()

    temporal["mes"] = pd.to_datetime(
        temporal["mes"],
        errors="coerce",
        utc=True
    ).dt.tz_localize(None)

    temporal = temporal.dropna(
        subset=["mes"]
    )

    axes[1, 0].plot(
        temporal["mes"],
        temporal["numero_ratings"],
        color="tab:green",
        linewidth=1
    )

    axes[1, 0].set_title(
        "Actividad mensual"
    )

    axes[1, 0].set_xlabel("Mes")
    axes[1, 0].set_ylabel("Ratings")

    axes[1, 0].tick_params(
        axis="x",
        rotation=45
    )

    # Popularidad/rating
    dispersion = ratings_pelicula[
        (ratings_pelicula["numero_ratings"] > 0)
        &
        (ratings_pelicula["rating_medio"].notna())
    ]

    axes[1, 1].scatter(
        dispersion["numero_ratings"],
        dispersion["rating_medio"],
        alpha=0.20,
        s=12,
        color="tab:red"
    )

    axes[1, 1].set_title(
        "Popularidad vs rating"
    )

    axes[1, 1].set_xlabel(
        "Numero de ratings"
    )

    axes[1, 1].set_ylabel(
        "Rating medio"
    )

    fig.suptitle(
        "Panel exploratorio MovieLens",
        fontsize=16
    )

    fig.tight_layout()

    guardar(
        fig,
        "10_panel_eda_movielens"
    )


def main():
    LOG_FILE.write_text(
        "",
        encoding="utf-8"
    )

    log("=" * 72)
    log("GENERACION DE GRAFICOS MOVIELENS")
    log("=" * 72)

    log(
        "Inicio:",
        datetime.now().isoformat(
            timespec="seconds"
        )
    )

    try:
        distribucion = cargar(
            "02_distribucion_ratings"
        )

        top = cargar(
            "03_top_peliculas_valoraciones"
        )

        mejores = cargar(
            "04_mejores_peliculas_50_votos"
        )

        usuarios = cargar(
            "05_usuarios_mas_activos"
        )

        generos = cargar(
            "06_generos"
        )

        actividad = cargar(
            "07_actividad_mensual"
        )

        tags = cargar(
            "08_top_tags"
        )

        ratings_pelicula = cargar(
            "12_ratings_por_pelicula"
        )

        grafico_01(distribucion)
        grafico_02(top)
        grafico_03(mejores)
        grafico_04(usuarios)
        grafico_05(generos)
        grafico_06(generos)
        grafico_07(actividad)
        grafico_08(tags)
        grafico_09(ratings_pelicula)

        grafico_10(
            distribucion,
            top,
            generos,
            actividad,
            ratings_pelicula
        )

        pngs = sorted(
            GRAFICOS_DIR.glob("*.png")
        )

        pdfs = sorted(
            GRAFICOS_DIR.glob("*.pdf")
        )

        resumen = {
            "fecha_ejecucion":
                datetime.now().isoformat(
                    timespec="seconds"
                ),

            "png":
                len(pngs),

            "pdf":
                len(pdfs),

            "total":
                len(pngs) + len(pdfs),

            "archivos_png": [
                x.name for x in pngs
            ],

            "archivos_pdf": [
                x.name for x in pdfs
            ]
        }

        with (
            JSON_DIR /
            "02_resumen_graficos_movielens.json"
        ).open(
            "w",
            encoding="utf-8"
        ) as fichero:
            json.dump(
                resumen,
                fichero,
                indent=2,
                ensure_ascii=False
            )

        log("")
        log("RESULTADO")
        log("PNG:", len(pngs))
        log("PDF:", len(pdfs))
        log(
            "TOTAL:",
            len(pngs) + len(pdfs)
        )

        if len(pngs) != 10:
            raise RuntimeError(
                f"Se esperaban 10 PNG y hay {len(pngs)}"
            )

        if len(pdfs) != 10:
            raise RuntimeError(
                f"Se esperaban 10 PDF y hay {len(pdfs)}"
            )

        log("")
        log("VALIDACION GRAFICOS: True")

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


if __name__ == "__main__":
    main()
