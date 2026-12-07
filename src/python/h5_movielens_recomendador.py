# =============================================================================
# H5 - MOVIELENS - SISTEMA DE RECOMENDACION
# =============================================================================
#
# OBJETIVO
# -------
# Construir un recomendador colaborativo utilizando las valoraciones
# almacenadas en PostgreSQL:
#
#       curso_ia.movielens.ratings
#
# Flujo:
#
#   PostgreSQL
#       -> auditoria
#       -> EDA
#       -> particion temporal
#       -> baseline
#       -> factorizacion matricial
#       -> RMSE / MAE
#       -> Precision@K / Recall@K / NDCG@K
#       -> recomendaciones TOP-N
#
# PRINCIPIO METODOLOGICO
# ----------------------
# No hacemos una division aleatoria.
#
# Para cada usuario reservamos sus 3 ULTIMOS LOTES TEMPORALES como TEST.
# Todas las valoraciones efectuadas en el mismo timestamp permanecen juntas.
#
# Esto aproxima un escenario real:
#
#       PASADO -> TRAIN
#       FUTURO -> TEST
#
# =============================================================================


# =============================================================================
# 0. IMPORTACIONES
# =============================================================================

import os
import sys
import math
import time
import warnings
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
import matplotlib.pyplot as plt
import seaborn as sns

from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL

from sklearn.metrics import mean_absolute_error, mean_squared_error

warnings.filterwarnings("ignore")


# =============================================================================
# 1. CONFIGURACION GENERAL
# =============================================================================

RANDOM_STATE = 42

# Ultimos lotes temporales reservados para TEST.
N_LOTES_TEST = 3

# Numero de factores latentes.
N_FACTORES = 40

# Hiperparametros del descenso por gradiente.
N_EPOCHS = 30
LEARNING_RATE = 0.01
REGULARIZACION = 0.05

# Recomendaciones TOP-K.
TOP_K = 10

# Consideramos una pelicula relevante a partir de esta nota.
UMBRAL_RELEVANTE = 4.0

# Limites reales de MovieLens.
RATING_MIN = 0.5
RATING_MAX = 5.0

# Directorios respetando la arquitectura del repositorio.
BASE_SALIDAS = Path("salidas/movielens/python")
DIR_FIGURAS = BASE_SALIDAS / "figuras"
DIR_TABLAS = BASE_SALIDAS / "tablas"
DIR_MODELOS = BASE_SALIDAS / "modelos"

for directorio in [DIR_FIGURAS, DIR_TABLAS, DIR_MODELOS]:
    directorio.mkdir(parents=True, exist_ok=True)


# =============================================================================
# 2. FUNCIONES AUXILIARES
# =============================================================================

def titulo(texto):
    """Imprime una cabecera legible para cada fase."""
    print("\n" + "=" * 80)
    print(texto)
    print("=" * 80)


def validar_variable(nombre):
    """Obtiene una variable de entorno obligatoria."""
    valor = os.getenv(nombre)

    if valor is None or not valor.strip():
        raise RuntimeError(
            f"Variable de entorno obligatoria no definida: {nombre}"
        )

    return valor


def guardar_mostrar(nombre):
    """
    Guarda la figura y la muestra.

    plt.show() permite visualizarla también en el panel Plots de Spyder.
    """
    ruta = DIR_FIGURAS / nombre
    plt.tight_layout()
    plt.savefig(ruta, dpi=160, bbox_inches="tight")
    plt.show()
    plt.close()

    print(f"[FIGURA] {ruta}")


def rmse(y_real, y_pred):
    """Calcula RMSE."""
    return float(
        np.sqrt(mean_squared_error(y_real, y_pred))
    )


def recortar_rating(valor):
    """Impide predicciones fuera de la escala válida."""
    return float(np.clip(valor, RATING_MIN, RATING_MAX))


# =============================================================================
# 3. INFORMACION DEL PROGRAMA
# =============================================================================

titulo("H5 MOVIELENS - SISTEMA DE RECOMENDACION")

print(f"Python                 : {sys.version.split()[0]}")
print(f"pandas                 : {pd.__version__}")
print(f"NumPy                  : {np.__version__}")
print(f"Random state           : {RANDOM_STATE}")
print(f"Lotes reservados TEST  : {N_LOTES_TEST}")
print(f"Factores latentes      : {N_FACTORES}")
print(f"Epochs                  : {N_EPOCHS}")
print(f"Top-K                   : {TOP_K}")


# =============================================================================
# 4. CONEXION POSTGRESQL
# =============================================================================

titulo("1. CONEXION CON POSTGRESQL")

PGHOST = validar_variable("PGHOST")
PGPORT = validar_variable("PGPORT")
PGDATABASE = validar_variable("PGDATABASE")
PGUSER = validar_variable("PGUSER")
PGPASSWORD = validar_variable("PGPASSWORD")

url = URL.create(
    "postgresql+psycopg2",
    username=PGUSER,
    password=PGPASSWORD,
    host=PGHOST,
    port=int(PGPORT),
    database=PGDATABASE,
)

engine = create_engine(url, pool_pre_ping=True)

with engine.connect() as conexion:
    db, usuario = conexion.execute(
        text("SELECT current_database(), current_user")
    ).one()

print("[OK] Conexion PostgreSQL correcta.")
print(f"Base de datos : {db}")
print(f"Usuario       : {usuario}")


# =============================================================================
# 5. EXTRACCION
# =============================================================================

titulo("2. EXTRACCION DE MOVIELENS")

sql_ratings = """
SELECT
    user_id,
    movie_id,
    rating::double precision AS rating,
    rating_timestamp
FROM movielens.ratings
ORDER BY user_id, rating_timestamp, movie_id;
"""

sql_movies = """
SELECT
    movie_id,
    title,
    genres_original
FROM movielens.movies
ORDER BY movie_id;
"""

ratings = pd.read_sql_query(sql_ratings, engine)
movies = pd.read_sql_query(sql_movies, engine)

print(f"Ratings cargados   : {len(ratings):,}")
print(f"Peliculas cargadas : {len(movies):,}")
print(f"Usuarios           : {ratings['user_id'].nunique():,}")
print(f"Peliculas valoradas: {ratings['movie_id'].nunique():,}")


# =============================================================================
# 6. AUDITORIA
# =============================================================================

titulo("3. AUDITORIA DE CALIDAD")

print("\nNulos en ratings:")
print(ratings.isna().sum().to_string())

duplicados = ratings.duplicated(
    subset=["user_id", "movie_id"]
).sum()

print(f"\nDuplicados usuario/pelicula : {duplicados}")
print(f"Rating minimo               : {ratings['rating'].min():.1f}")
print(f"Rating maximo               : {ratings['rating'].max():.1f}")
print(f"Rating medio                : {ratings['rating'].mean():.3f}")

if ratings.isna().any().any():
    raise RuntimeError("Hay NULL en ratings.")

if duplicados:
    raise RuntimeError("Existen ratings duplicados usuario/pelicula.")

print("\n[OK] Dataset consistente.")


# =============================================================================
# 7. EDA - DISTRIBUCION DE RATINGS
# =============================================================================

titulo("4. EDA - DISTRIBUCION DE RATINGS")

distribucion = (
    ratings["rating"]
    .value_counts()
    .sort_index()
)

print(distribucion.to_string())

plt.figure(figsize=(9, 5))
distribucion.plot(kind="bar")
plt.title("Distribucion de valoraciones MovieLens")
plt.xlabel("Rating")
plt.ylabel("Numero de valoraciones")
guardar_mostrar("01_distribucion_ratings.png")


# =============================================================================
# 8. EDA - ACTIVIDAD DE USUARIOS
# =============================================================================

titulo("5. EDA - ACTIVIDAD DE USUARIOS")

actividad = ratings.groupby("user_id").size()

print(actividad.describe().round(2).to_string())

plt.figure(figsize=(9, 5))
plt.hist(actividad, bins=40)
plt.title("Numero de valoraciones por usuario")
plt.xlabel("Valoraciones")
plt.ylabel("Usuarios")
guardar_mostrar("02_actividad_usuarios.png")


# =============================================================================
# 9. EDA - POPULARIDAD DE PELICULAS
# =============================================================================

titulo("6. EDA - POPULARIDAD DE PELICULAS")

popularidad = ratings.groupby("movie_id").size()

print(popularidad.describe().round(2).to_string())

plt.figure(figsize=(9, 5))
plt.hist(
    popularidad.clip(upper=100),
    bins=40
)
plt.title("Popularidad de peliculas")
plt.xlabel("Numero de ratings (recortado visualmente a 100)")
plt.ylabel("Peliculas")
guardar_mostrar("03_popularidad_peliculas.png")


# =============================================================================
# 10. PARTICION TEMPORAL
# =============================================================================

titulo("7. PARTICION TEMPORAL - 3 ULTIMOS LOTES")

# Cada timestamp distinto representa un lote temporal del usuario.
ratings["lote_desde_final"] = (
    ratings.groupby("user_id")["rating_timestamp"]
    .rank(method="dense", ascending=False)
    .astype(int)
)

test = ratings[
    ratings["lote_desde_final"] <= N_LOTES_TEST
].copy()

train = ratings[
    ratings["lote_desde_final"] > N_LOTES_TEST
].copy()

print(f"TRAIN : {len(train):,}")
print(f"TEST  : {len(test):,}")
print(f"TEST %: {100 * len(test) / len(ratings):.2f}%")

# Comprobacion temporal.
usuarios_train = set(train["user_id"])
usuarios_test = set(test["user_id"])

print(f"Usuarios TRAIN : {len(usuarios_train)}")
print(f"Usuarios TEST  : {len(usuarios_test)}")


# =============================================================================
# 11. COLD-START
# =============================================================================

titulo("8. IDENTIFICACION DEL COLD-START")

peliculas_train = set(train["movie_id"])

mascara_evaluable = test["movie_id"].isin(peliculas_train)

test_eval = test[mascara_evaluable].copy()
test_cold = test[~mascara_evaluable].copy()

print(f"TEST total       : {len(test):,}")
print(f"TEST evaluable   : {len(test_eval):,}")
print(f"TEST cold-start  : {len(test_cold):,}")

print(
    "\nLos casos cold-start se informan, pero no se mezclan con "
    "la evaluacion principal del filtrado colaborativo."
)


# =============================================================================
# 12. BASELINE 1 - MEDIA GLOBAL
# =============================================================================

titulo("9. BASELINE 1 - MEDIA GLOBAL")

media_global = train["rating"].mean()

pred_global = np.full(
    len(test_eval),
    media_global
)

rmse_global = rmse(
    test_eval["rating"],
    pred_global
)

mae_global = mean_absolute_error(
    test_eval["rating"],
    pred_global
)

print(f"Media global TRAIN : {media_global:.4f}")
print(f"RMSE                : {rmse_global:.4f}")
print(f"MAE                 : {mae_global:.4f}")


# =============================================================================
# 13. BASELINE 2 - SESGOS USUARIO / PELICULA
# =============================================================================

titulo("10. BASELINE 2 - SESGOS DE USUARIO Y PELICULA")

# Aproximacion didactica:
#
# rating ~= media_global + bias_usuario + bias_pelicula

bias_usuario = (
    train.groupby("user_id")["rating"].mean()
    - media_global
)

residuo_usuario = (
    train["rating"]
    - media_global
    - train["user_id"].map(bias_usuario)
)

bias_pelicula = (
    residuo_usuario
    .groupby(train["movie_id"])
    .mean()
)


def pred_baseline(usuario, pelicula):
    """Prediccion usando media global y sesgos."""
    valor = (
        media_global
        + bias_usuario.get(usuario, 0.0)
        + bias_pelicula.get(pelicula, 0.0)
    )

    return recortar_rating(valor)


pred_bias = np.array([
    pred_baseline(u, m)
    for u, m in zip(
        test_eval["user_id"],
        test_eval["movie_id"]
    )
])

rmse_bias = rmse(
    test_eval["rating"],
    pred_bias
)

mae_bias = mean_absolute_error(
    test_eval["rating"],
    pred_bias
)

print(f"RMSE : {rmse_bias:.4f}")
print(f"MAE  : {mae_bias:.4f}")


# =============================================================================
# 14. INDICES INTERNOS
# =============================================================================

titulo("11. PREPARACION DE FACTORIZACION MATRICIAL")

user_ids = np.sort(train["user_id"].unique())
movie_ids = np.sort(train["movie_id"].unique())

user_to_idx = {
    uid: i
    for i, uid in enumerate(user_ids)
}

movie_to_idx = {
    mid: i
    for i, mid in enumerate(movie_ids)
}

n_users = len(user_ids)
n_movies = len(movie_ids)

print(f"Usuarios internos  : {n_users:,}")
print(f"Peliculas internas : {n_movies:,}")
print(f"Factores latentes  : {N_FACTORES}")


# =============================================================================
# 15. MODELO DE FACTORIZACION MATRICIAL
# =============================================================================

titulo("12. ENTRENAMIENTO - FACTORIZACION MATRICIAL")

rng = np.random.default_rng(RANDOM_STATE)

# Factores latentes pequeños al inicio.
P = rng.normal(
    0,
    0.1,
    size=(n_users, N_FACTORES)
)

Q = rng.normal(
    0,
    0.1,
    size=(n_movies, N_FACTORES)
)

bu = np.zeros(n_users)
bi = np.zeros(n_movies)

train_u = train["user_id"].map(user_to_idx).to_numpy()
train_m = train["movie_id"].map(movie_to_idx).to_numpy()
train_r = train["rating"].to_numpy(dtype=float)

historial_rmse = []

inicio = time.time()

for epoch in range(1, N_EPOCHS + 1):

    indices = rng.permutation(len(train_r))
    errores_cuadrados = 0.0

    for pos in indices:

        u = train_u[pos]
        m = train_m[pos]
        real = train_r[pos]

        pred = (
            media_global
            + bu[u]
            + bi[m]
            + np.dot(P[u], Q[m])
        )

        error = real - pred
        errores_cuadrados += error ** 2

        # Copia necesaria porque actualizamos P antes de Q.
        p_old = P[u].copy()

        bu[u] += LEARNING_RATE * (
            error - REGULARIZACION * bu[u]
        )

        bi[m] += LEARNING_RATE * (
            error - REGULARIZACION * bi[m]
        )

        P[u] += LEARNING_RATE * (
            error * Q[m]
            - REGULARIZACION * P[u]
        )

        Q[m] += LEARNING_RATE * (
            error * p_old
            - REGULARIZACION * Q[m]
        )

    rmse_epoch = math.sqrt(
        errores_cuadrados / len(train_r)
    )

    historial_rmse.append(rmse_epoch)

    print(
        f"Epoch {epoch:02d}/{N_EPOCHS} "
        f"| RMSE TRAIN = {rmse_epoch:.4f}"
    )

print(
    f"\nEntrenamiento completado en "
    f"{time.time() - inicio:.2f} segundos."
)


# =============================================================================
# 16. CURVA DE APRENDIZAJE
# =============================================================================

titulo("13. CURVA DE APRENDIZAJE")

plt.figure(figsize=(9, 5))
plt.plot(
    range(1, N_EPOCHS + 1),
    historial_rmse,
    marker="o"
)
plt.title("Factorizacion matricial - RMSE de entrenamiento")
plt.xlabel("Epoch")
plt.ylabel("RMSE")
plt.grid(alpha=0.25)
guardar_mostrar("04_curva_aprendizaje.png")


# =============================================================================
# 17. FUNCION DE PREDICCION MF
# =============================================================================

def predecir_mf(usuario, pelicula):
    """Predice rating mediante factores latentes."""

    # Usuario desconocido.
    if usuario not in user_to_idx:
        return recortar_rating(
            media_global
            + bias_pelicula.get(pelicula, 0.0)
        )

    # Pelicula desconocida.
    if pelicula not in movie_to_idx:
        return recortar_rating(
            media_global
            + bias_usuario.get(usuario, 0.0)
        )

    u = user_to_idx[usuario]
    m = movie_to_idx[pelicula]

    pred = (
        media_global
        + bu[u]
        + bi[m]
        + np.dot(P[u], Q[m])
    )

    return recortar_rating(pred)


# =============================================================================
# 18. EVALUACION SOBRE TEST EVALUABLE
# =============================================================================

titulo("14. TEST FINAL - FACTORIZACION MATRICIAL")

pred_mf = np.array([
    predecir_mf(u, m)
    for u, m in zip(
        test_eval["user_id"],
        test_eval["movie_id"]
    )
])

rmse_mf = rmse(
    test_eval["rating"],
    pred_mf
)

mae_mf = mean_absolute_error(
    test_eval["rating"],
    pred_mf
)

print(f"Observaciones evaluadas : {len(test_eval):,}")
print(f"RMSE                    : {rmse_mf:.4f}")
print(f"MAE                     : {mae_mf:.4f}")


# =============================================================================
# 19. COMPARACION DE MODELOS
# =============================================================================

titulo("15. COMPARACION DE MODELOS")

metricas = pd.DataFrame([
    {
        "modelo": "Media global",
        "RMSE": rmse_global,
        "MAE": mae_global,
    },
    {
        "modelo": "Sesgos usuario/pelicula",
        "RMSE": rmse_bias,
        "MAE": mae_bias,
    },
    {
        "modelo": "Factorizacion matricial",
        "RMSE": rmse_mf,
        "MAE": mae_mf,
    },
]).sort_values("RMSE")

print(metricas.round(4).to_string(index=False))

ruta_metricas = (
    DIR_TABLAS
    / "h5_movielens_metricas_modelos.csv"
)

metricas.to_csv(
    ruta_metricas,
    index=False
)

print(f"\n[TABLA] {ruta_metricas}")


# =============================================================================
# 20. GRAFICO COMPARATIVO
# =============================================================================

plt.figure(figsize=(9, 5))

sns.barplot(
    data=metricas,
    x="modelo",
    y="RMSE"
)

plt.title("Comparacion de modelos - RMSE")
plt.xlabel("")
plt.ylabel("RMSE")
plt.xticks(rotation=15)

guardar_mostrar("05_comparacion_modelos_rmse.png")


# =============================================================================
# 21. REAL VS PREDICHO
# =============================================================================

plt.figure(figsize=(7, 7))

plt.scatter(
    test_eval["rating"],
    pred_mf,
    alpha=0.25
)

plt.plot(
    [RATING_MIN, RATING_MAX],
    [RATING_MIN, RATING_MAX],
    linestyle="--"
)

plt.title("Rating real vs predicho")
plt.xlabel("Rating real")
plt.ylabel("Rating predicho")

guardar_mostrar("06_real_vs_predicho.png")


# =============================================================================
# 22. PREDICCIONES DETALLADAS
# =============================================================================

predicciones_test = test_eval[
    ["user_id", "movie_id", "rating"]
].copy()

predicciones_test["pred_global"] = pred_global
predicciones_test["pred_bias"] = pred_bias
predicciones_test["pred_mf"] = pred_mf

predicciones_test["error_mf"] = (
    predicciones_test["rating"]
    - predicciones_test["pred_mf"]
)

ruta_pred = (
    DIR_TABLAS
    / "h5_movielens_predicciones_test.csv"
)

predicciones_test.to_csv(
    ruta_pred,
    index=False
)

print(f"[TABLA] {ruta_pred}")


# =============================================================================
# 23. EVALUACION TOP-K
# =============================================================================
#
# Para cada usuario:
#
#   1. tomamos sus ratings positivos del TEST;
#   2. construimos recomendaciones entre peliculas vistas por el modelo;
#   3. excluimos peliculas ya consumidas en TRAIN;
#   4. seleccionamos TOP-K;
#   5. calculamos precision, recall y NDCG.
#
# =============================================================================

titulo(f"16. EVALUACION TOP-{TOP_K}")

ratings_train_por_usuario = (
    train.groupby("user_id")["movie_id"]
    .apply(set)
    .to_dict()
)

positivos_test = test_eval[
    test_eval["rating"] >= UMBRAL_RELEVANTE
]

relevantes_por_usuario = (
    positivos_test.groupby("user_id")["movie_id"]
    .apply(set)
    .to_dict()
)

metricas_topn = []

for contador, (usuario, relevantes) in enumerate(
    relevantes_por_usuario.items(),
    start=1
):

    vistos = ratings_train_por_usuario.get(
        usuario,
        set()
    )

    candidatos = [
        pelicula
        for pelicula in movie_ids
        if pelicula not in vistos
    ]

    scores = np.array([
        predecir_mf(usuario, pelicula)
        for pelicula in candidatos
    ])

    orden = np.argsort(scores)[::-1][:TOP_K]

    recomendados = [
        candidatos[i]
        for i in orden
    ]

    hits = [
        1 if pelicula in relevantes else 0
        for pelicula in recomendados
    ]

    precision = sum(hits) / TOP_K
    recall = sum(hits) / len(relevantes)

    dcg = sum(
        hit / math.log2(pos + 2)
        for pos, hit in enumerate(hits)
    )

    ideal_hits = min(
        len(relevantes),
        TOP_K
    )

    idcg = sum(
        1 / math.log2(pos + 2)
        for pos in range(ideal_hits)
    )

    ndcg = dcg / idcg if idcg else 0.0

    metricas_topn.append({
        "user_id": usuario,
        "precision_at_k": precision,
        "recall_at_k": recall,
        "ndcg_at_k": ndcg,
        "n_relevantes": len(relevantes),
    })

    if contador % 100 == 0:
        print(
            f"Usuarios evaluados: "
            f"{contador}/{len(relevantes_por_usuario)}"
        )


df_topn = pd.DataFrame(metricas_topn)

print()
print(f"Usuarios TOP-N evaluables : {len(df_topn)}")
print(
    f"Precision@{TOP_K} : "
    f"{df_topn['precision_at_k'].mean():.4f}"
)
print(
    f"Recall@{TOP_K}    : "
    f"{df_topn['recall_at_k'].mean():.4f}"
)
print(
    f"NDCG@{TOP_K}      : "
    f"{df_topn['ndcg_at_k'].mean():.4f}"
)

ruta_topn = (
    DIR_TABLAS
    / "h5_movielens_metricas_topn.csv"
)

df_topn.to_csv(
    ruta_topn,
    index=False
)

print(f"[TABLA] {ruta_topn}")


# =============================================================================
# 24. FUNCION DE RECOMENDACION
# =============================================================================

def recomendar(usuario, n=10):
    """
    Devuelve las N peliculas no vistas con mayor rating estimado.
    """

    if usuario not in user_to_idx:
        raise ValueError(
            f"Usuario {usuario} no conocido por el modelo."
        )

    vistos = ratings_train_por_usuario.get(
        usuario,
        set()
    )

    candidatos = [
        pelicula
        for pelicula in movie_ids
        if pelicula not in vistos
    ]

    pred = np.array([
        predecir_mf(usuario, pelicula)
        for pelicula in candidatos
    ])

    orden = np.argsort(pred)[::-1][:n]

    resultado = pd.DataFrame({
        "movie_id": [
            candidatos[i]
            for i in orden
        ],
        "rating_estimado": [
            pred[i]
            for i in orden
        ],
    })

    resultado = resultado.merge(
        movies,
        on="movie_id",
        how="left"
    )

    return resultado[
        [
            "movie_id",
            "title",
            "genres_original",
            "rating_estimado",
        ]
    ]


# =============================================================================
# 25. EJEMPLO REAL
# =============================================================================

titulo("17. EJEMPLO DE RECOMENDACION")

# Elegimos el usuario mas activo del TRAIN para tener un ejemplo robusto.
usuario_ejemplo = int(
    train["user_id"]
    .value_counts()
    .idxmax()
)

print(
    f"Usuario seleccionado automáticamente: "
    f"{usuario_ejemplo}"
)

top_recomendaciones = recomendar(
    usuario_ejemplo,
    TOP_K
)

print()
print(
    top_recomendaciones
    .round({"rating_estimado": 3})
    .to_string(index=False)
)

ruta_recomendaciones = (
    DIR_TABLAS
    / f"h5_movielens_top{TOP_K}_usuario_{usuario_ejemplo}.csv"
)

top_recomendaciones.to_csv(
    ruta_recomendaciones,
    index=False
)

print(f"\n[TABLA] {ruta_recomendaciones}")


# =============================================================================
# 26. GRAFICO TOP-N
# =============================================================================

grafico_top = (
    top_recomendaciones
    .sort_values("rating_estimado")
)

plt.figure(figsize=(10, 7))

plt.barh(
    grafico_top["title"],
    grafico_top["rating_estimado"]
)

plt.title(
    f"Top-{TOP_K} recomendaciones "
    f"para usuario {usuario_ejemplo}"
)

plt.xlabel("Rating estimado")
plt.ylabel("Pelicula")

guardar_mostrar("07_top10_recomendaciones.png")


# =============================================================================
# 27. GUARDADO DEL MODELO
# =============================================================================

titulo("18. GUARDADO DEL MODELO")

modelo = {
    "media_global": media_global,
    "user_ids": user_ids,
    "movie_ids": movie_ids,
    "user_to_idx": user_to_idx,
    "movie_to_idx": movie_to_idx,
    "P": P,
    "Q": Q,
    "bu": bu,
    "bi": bi,
    "n_factores": N_FACTORES,
    "rating_min": RATING_MIN,
    "rating_max": RATING_MAX,
}

ruta_modelo = (
    DIR_MODELOS
    / "h5_movielens_factorizacion_matricial.joblib"
)

joblib.dump(
    modelo,
    ruta_modelo
)

print(f"[MODELO] {ruta_modelo}")


# =============================================================================
# 28. RESUMEN FINAL
# =============================================================================

titulo("19. CONCLUSIONES")

mejor = metricas.iloc[0]

print(f"""
Dataset:
    Ratings totales       : {len(ratings):,}
    Usuarios              : {ratings['user_id'].nunique():,}
    Peliculas             : {movies['movie_id'].nunique():,}

Particion temporal:
    TRAIN                 : {len(train):,}
    TEST                  : {len(test):,}
    TEST evaluable        : {len(test_eval):,}
    TEST cold-start       : {len(test_cold):,}

Mejor modelo por RMSE:
    {mejor['modelo']}

Metricas factorizacion matricial:
    RMSE                  : {rmse_mf:.4f}
    MAE                   : {mae_mf:.4f}

Metricas recomendacion:
    Precision@{TOP_K:<2}          : {df_topn['precision_at_k'].mean():.4f}
    Recall@{TOP_K:<2}             : {df_topn['recall_at_k'].mean():.4f}
    NDCG@{TOP_K:<2}               : {df_topn['ndcg_at_k'].mean():.4f}

Metodologia:
    - particion temporal;
    - mismos timestamps mantenidos juntos;
    - cold-start analizado por separado;
    - entrenamiento exclusivamente sobre TRAIN;
    - TEST reservado para evaluacion.
""")


# =============================================================================
# 29. CIERRE
# =============================================================================

engine.dispose()

titulo("FIN CORRECTO - H5 MOVIELENS")
