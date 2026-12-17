# -*- coding: utf-8 -*-
"""
H5 - PCA Y CLASIFICACION MULTICLASE DE GH ARCHIVE

Este script:
1. Reconstruye un dataset de eventos desde PostgreSQL.
2. Excluye payloads y commits por fuga de informacion demostrada.
3. Genera variables estructurales y temporales sin usar type.
4. Detecta y elimina variables constantes.
5. Suaviza variables numericas sesgadas mediante Yeo-Johnson.
6. Estandariza las variables a media 0 y desviacion tipica 1.
7. Ejecuta PCA exploratorio y exporta sus resultados.
8. Conserva PCA como analisis exploratorio, sin forzarlo al clasificador.
9. Compara clasificadores con variables categoricas y estructurales.
10. Aprende frecuencias exclusivamente dentro de TRAIN y de cada fold.
11. Selecciona el mejor modelo mediante validacion cruzada sobre TRAIN.
12. Evalua una unica vez el modelo seleccionado sobre TEST.

IMPORTANTE
----------
- PCA es no supervisado: type no entra en X.
- StandardScaler centra y escala, pero no normaliza distribuciones.
- PowerTransformer aproxima distribuciones sesgadas a formas mas simetricas.
- Para el PCA exploratorio, las frecuencias se calculan sobre toda la muestra.
- Para la clasificacion, los mapas de frecuencia se aprenden dentro del Pipeline
  exclusivamente con TRAIN y de nuevo dentro de cada fold de validacion.
- PCA no se impone al clasificador: su funcion es describir la estructura de X.
"""

# ======================================================================
# 1. IMPORTACIONES
# ======================================================================

import os
from pathlib import Path
from time import perf_counter

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import seaborn as sns
from dotenv import load_dotenv
from sqlalchemy import create_engine
from sqlalchemy.engine import URL

from sklearn.base import clone
from sklearn.compose import ColumnTransformer
from sklearn.decomposition import PCA
from sklearn.dummy import DummyClassifier
from sklearn.inspection import permutation_importance
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (
    ConfusionMatrixDisplay,
    accuracy_score,
    balanced_accuracy_score,
    classification_report,
    confusion_matrix,
    f1_score,
)
from sklearn.model_selection import (
    StratifiedKFold,
    cross_validate,
    train_test_split,
)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import PowerTransformer, StandardScaler


# ======================================================================
# 2. CONFIGURACION GENERAL
# ======================================================================

RUTA_PROYECTO = Path(__file__).resolve().parents[2]
ARCHIVO_CREDENCIALES = RUTA_PROYECTO / ".env.credentials"
load_dotenv(ARCHIVO_CREDENCIALES)

DIRECTORIO_SALIDA = (
    RUTA_PROYECTO
    / "salidas"
    / "github_archive"
    / "h5"
    / "pca_mejorado"
)
DIRECTORIO_GRAFICOS = DIRECTORIO_SALIDA / "graficos"

for directorio in [DIRECTORIO_SALIDA, DIRECTORIO_GRAFICOS]:
    directorio.mkdir(parents=True, exist_ok=True)

MOSTRAR_GRAFICOS = os.getenv("H5_MOSTRAR_GRAFICOS", "1") == "1"
UMBRAL_80 = 0.80
UMBRAL_90 = 0.90
TOP_VARIABLES_COMPONENTE = 5

SEED_MODELO = 42
TEST_SIZE = 0.20
N_SPLITS_CV = 5
N_JOBS = -1

pd.set_option("display.max_columns", 100)
pd.set_option("display.width", 180)
pd.set_option("display.max_rows", 200)


def mostrar_titulo(texto):
    print("\n" + "=" * 80)
    print(texto)
    print("=" * 80)


def finalizar_figura(figura, ruta):
    figura.tight_layout()
    figura.savefig(ruta, dpi=180, bbox_inches="tight")
    if MOSTRAR_GRAFICOS:
        plt.show()
    plt.close(figura)


mostrar_titulo("H5 - PCA Y CLASIFICACION MULTICLASE DE GH ARCHIVE")
print(f"\nProyecto: {RUTA_PROYECTO}")
print(f"Salida:   {DIRECTORIO_SALIDA}")


# ======================================================================
# 3. CONEXION A POSTGRESQL
# ======================================================================

usuario = os.getenv("PGUSER") or os.getenv("PG_USER")
contrasena = os.getenv("PGPASSWORD") or os.getenv("PG_PASSWORD")
host = os.getenv("PGHOST") or os.getenv("PG_HOST") or "localhost"
puerto = os.getenv("PGPORT") or os.getenv("PG_PORT") or "5432"
base_datos = os.getenv("PGDATABASE") or os.getenv("PG_DATABASE") or "curso_ia"

if not usuario:
    raise RuntimeError(
        "No se encontro PGUSER ni PG_USER en .env.credentials."
    )

url_postgresql = URL.create(
    drivername="postgresql+psycopg2",
    username=usuario,
    password=contrasena,
    host=host,
    port=int(puerto),
    database=base_datos,
)

engine = create_engine(url_postgresql, pool_pre_ping=True)


# ======================================================================
# 4. RECONSTRUCCION SIN PAYLOADS NI COMMITS
# ======================================================================

consulta = """
SELECT
    g.github_id,
    g.type,
    g.created_at,
    a.login AS actor_login,
    a.display_login AS actor_display_login,
    r.name AS repo_name,
    o.login AS org_login,
    CASE WHEN o.github_id IS NOT NULL THEN 1 ELSE 0 END AS tiene_organizacion
FROM github.github_ids AS g
LEFT JOIN github.actor AS a
    ON a.github_id = g.github_id
LEFT JOIN github.repo AS r
    ON r.github_id = g.github_id
LEFT JOIN github.organizations AS o
    ON o.github_id = g.github_id
ORDER BY g.github_id;
"""

try:
    df = pd.read_sql_query(consulta, engine)
finally:
    engine.dispose()

print("\nDataset reconstruido:")
print(f"  Filas:      {len(df):,}")
print(f"  Columnas:   {df.shape[1]}")
print(f"  IDs unicos: {df['github_id'].nunique():,}")
print(f"  Clases:     {df['type'].nunique():,}")

if df.empty:
    raise RuntimeError("La consulta no devolvio registros.")

if len(df) != df["github_id"].nunique():
    raise RuntimeError("La reconstruccion ha multiplicado eventos por los JOIN.")

if df["type"].isna().any():
    raise RuntimeError("El target contiene valores nulos.")


# ======================================================================
# 5. FEATURE ENGINEERING ESTRUCTURAL Y TEMPORAL
# ======================================================================

for columna in ["actor_login", "actor_display_login", "repo_name", "org_login"]:
    df[columna] = df[columna].fillna("").astype(str).str.strip()

# Frecuencias exploratorias calculadas sobre toda la muestra.
df["frecuencia_actor"] = (
    df.groupby("actor_login")["github_id"].transform("size")
)
df["frecuencia_repo"] = (
    df.groupby("repo_name")["github_id"].transform("size")
)

df["frecuencia_org"] = 0
mascara_org = df["org_login"].ne("")
df.loc[mascara_org, "frecuencia_org"] = (
    df.loc[mascara_org]
    .groupby("org_login")["github_id"]
    .transform("size")
)

# Longitudes.
df["longitud_actor_login"] = df["actor_login"].str.len()
df["longitud_repo_name"] = df["repo_name"].str.len()
df["longitud_org_login"] = df["org_login"].str.len()

# Propietario y nombre corto del repositorio.
repo_partes = df["repo_name"].str.split("/", n=1, expand=True)
df["repo_owner"] = repo_partes[0].fillna("")

if repo_partes.shape[1] > 1:
    df["repo_corto"] = repo_partes[1].fillna("")
else:
    df["repo_corto"] = ""

df["longitud_repo_owner"] = df["repo_owner"].str.len()
df["longitud_repo_corto"] = df["repo_corto"].str.len()

df["actor_es_owner_repo"] = (
    df["actor_login"].ne("")
    & df["repo_owner"].ne("")
    & (
        df["actor_login"].str.casefold()
        == df["repo_owner"].str.casefold()
    )
).astype(int)

# Recurrencia.
df["actor_recurrente"] = (df["frecuencia_actor"] > 1).astype(int)
df["repo_recurrente"] = (df["frecuencia_repo"] > 1).astype(int)
df["org_recurrente"] = (df["frecuencia_org"] > 1).astype(int)

# Variables temporales ciclicas.
df["created_at"] = pd.to_datetime(
    df["created_at"],
    utc=True,
    errors="coerce",
)

df["segundo_del_dia"] = (
    df["created_at"].dt.hour * 3600
    + df["created_at"].dt.minute * 60
    + df["created_at"].dt.second
)

df["segundo_sin"] = np.sin(
    2 * np.pi * df["segundo_del_dia"] / 86400
)
df["segundo_cos"] = np.cos(
    2 * np.pi * df["segundo_del_dia"] / 86400
)

df["dia_semana"] = df["created_at"].dt.day_of_week
df["dia_semana_sin"] = np.sin(
    2 * np.pi * df["dia_semana"] / 7
)
df["dia_semana_cos"] = np.cos(
    2 * np.pi * df["dia_semana"] / 7
)


# ======================================================================
# 6. MATRIZ CANDIDATA Y CONTROL DE FILAS
# ======================================================================

variables_candidatas = [
    "tiene_organizacion",
    "frecuencia_actor",
    "frecuencia_repo",
    "frecuencia_org",
    "longitud_actor_login",
    "longitud_repo_name",
    "longitud_org_login",
    "longitud_repo_owner",
    "longitud_repo_corto",
    "actor_es_owner_repo",
    "actor_recurrente",
    "repo_recurrente",
    "org_recurrente",
    "segundo_sin",
    "segundo_cos",
    "dia_semana_sin",
    "dia_semana_cos",
]

X = df[variables_candidatas].copy()
X = X.replace([np.inf, -np.inf], np.nan)

filas_validas = X.notna().all(axis=1)

if not filas_validas.all():
    print(
        "\nFilas eliminadas por nulos/no finitos: "
        f"{int((~filas_validas).sum()):,}"
    )

X = X.loc[filas_validas].copy()
y = df.loc[filas_validas, "type"].copy()
ids = df.loc[filas_validas, "github_id"].copy()


# ======================================================================
# 7. ELIMINACION AUTOMATICA DE CONSTANTES
# ======================================================================

n_unicos = X.nunique(dropna=False)
variables_constantes = n_unicos[n_unicos <= 1].index.tolist()
variables_finales = n_unicos[n_unicos > 1].index.tolist()

mostrar_titulo("CONTROL DE VARIANZA")
print("\nValores unicos por variable:")
print(n_unicos.sort_values().to_string())
print("\nVariables constantes eliminadas:")
print(
    "  "
    + (
        ", ".join(variables_constantes)
        if variables_constantes
        else "Ninguna"
    )
)

X = X[variables_finales].copy()

if X.shape[1] < 2:
    raise RuntimeError(
        "PCA cancelado: quedan menos de dos variables con varianza."
    )


# ======================================================================
# 8. PCA EXPLORATORIO: TRANSFORMACION Y ESCALADO
# ======================================================================

variables_potencia = [
    columna
    for columna in [
        "frecuencia_actor",
        "frecuencia_repo",
        "frecuencia_org",
        "longitud_actor_login",
        "longitud_repo_name",
        "longitud_org_login",
        "longitud_repo_owner",
        "longitud_repo_corto",
    ]
    if columna in X.columns and X[columna].nunique() > 2
]

X_transformada = X.copy()

if variables_potencia:
    power_exploratorio = PowerTransformer(
        method="yeo-johnson",
        standardize=False,
    )
    X_transformada[variables_potencia] = (
        power_exploratorio.fit_transform(X[variables_potencia])
    )

scaler_exploratorio = StandardScaler()
X_escalado = pd.DataFrame(
    scaler_exploratorio.fit_transform(X_transformada),
    columns=variables_finales,
    index=X.index,
)

control_escalado = pd.DataFrame({
    "variable": X_escalado.columns,
    "media_escalada": X_escalado.mean().values,
    "std_escalada_ddof0": X_escalado.std(ddof=0).values,
    "asimetria_antes": X.skew().values,
    "asimetria_despues": X_escalado.skew().values,
})

control_escalado.to_csv(
    DIRECTORIO_SALIDA / "control_transformacion_escalado.csv",
    index=False,
)

mostrar_titulo("CONTROL DE TRANSFORMACION Y ESCALADO")
print(f"\nYeo-Johnson: {variables_potencia}")
print("\nMedia y desviacion tipica tras StandardScaler:")
print(
    control_escalado[
        ["variable", "media_escalada", "std_escalada_ddof0"]
    ]
    .round(6)
    .to_string(index=False)
)


# ======================================================================
# 9. PCA EXPLORATORIO COMPLETO
# ======================================================================

pca_exploratorio = PCA(n_components=None, svd_solver="full")
coordenadas_array = pca_exploratorio.fit_transform(X_escalado)

n_componentes_totales = pca_exploratorio.n_components_
nombres_componentes = [
    f"PC{i + 1}" for i in range(n_componentes_totales)
]

coordenadas_pca = pd.DataFrame(
    coordenadas_array,
    columns=nombres_componentes,
    index=X_escalado.index,
)

varianza = pca_exploratorio.explained_variance_ratio_
varianza_acumulada = np.cumsum(varianza)

tabla_varianza = pd.DataFrame({
    "componente": nombres_componentes,
    "autovalor": pca_exploratorio.explained_variance_,
    "varianza_explicada": varianza,
    "porcentaje": varianza * 100,
    "porcentaje_acumulado": varianza_acumulada * 100,
})

tabla_varianza.to_csv(
    DIRECTORIO_SALIDA / "pca_varianza_explicada.csv",
    index=False,
)

mostrar_titulo("VARIANZA EXPLICADA")
print(
    tabla_varianza[
        [
            "componente",
            "varianza_explicada",
            "porcentaje",
            "porcentaje_acumulado",
        ]
    ].to_string(
        index=False,
        float_format=lambda valor: f"{valor:.4f}",
    )
)


def numero_componentes(umbral):
    posiciones = np.where(varianza_acumulada >= umbral)[0]
    if len(posiciones) == 0:
        return len(varianza_acumulada)
    return int(posiciones[0] + 1)


n_componentes_80 = numero_componentes(UMBRAL_80)
n_componentes_90 = numero_componentes(UMBRAL_90)
n_componentes_retenidos = n_componentes_90
componentes_retenidos = nombres_componentes[:n_componentes_retenidos]

mostrar_titulo("SELECCION DE COMPONENTES")
print(f"Componentes para >=80 %: {n_componentes_80}")
print(f"Componentes para >=90 %: {n_componentes_90}")
print(f"Componentes retenidos:    {n_componentes_retenidos}")
print(
    "Varianza conservada:      "
    f"{varianza_acumulada[n_componentes_retenidos - 1] * 100:.4f} %"
)


# ======================================================================
# 10. CARGAS, CONTRIBUCIONES, COMUNALIDADES E IMPORTANCIA PCA
# ======================================================================

loadings = pd.DataFrame(
    pca_exploratorio.components_.T
    * np.sqrt(pca_exploratorio.explained_variance_),
    index=variables_finales,
    columns=nombres_componentes,
)
loadings.index.name = "variable"
loadings.to_csv(DIRECTORIO_SALIDA / "pca_cargas_componentes.csv")

loadings_retenidos = loadings[componentes_retenidos].copy()
loadings_retenidos.to_csv(
    DIRECTORIO_SALIDA / "pca_cargas_componentes_retenidos.csv"
)

cargas_cuadrado = loadings.pow(2)
contribuciones = (
    cargas_cuadrado.div(cargas_cuadrado.sum(axis=0), axis=1) * 100
)
contribuciones.index.name = "variable"
contribuciones.to_csv(
    DIRECTORIO_SALIDA / "pca_contribuciones_por_componente.csv"
)

comunalidades = (
    loadings_retenidos.pow(2)
    .sum(axis=1)
    .sort_values(ascending=False)
    .rename("comunalidad")
    .rename_axis("variable")
    .reset_index()
)
comunalidades["porcentaje_varianza_representada"] = (
    comunalidades["comunalidad"] * 100
)
comunalidades.to_csv(
    DIRECTORIO_SALIDA / "pca_comunalidades_componentes_retenidos.csv",
    index=False,
)

mostrar_titulo("COMUNALIDADES EN COMPONENTES RETENIDOS")
print(
    comunalidades.to_string(
        index=False,
        float_format=lambda valor: f"{valor:.4f}",
    )
)

pesos_retenidos = pd.Series(
    pca_exploratorio.explained_variance_ratio_[
        :n_componentes_retenidos
    ],
    index=componentes_retenidos,
)

importancia_pca = (
    loadings_retenidos.pow(2)
    .mul(pesos_retenidos, axis=1)
    .sum(axis=1)
)
importancia_pca = importancia_pca / importancia_pca.sum() * 100
importancia_pca = (
    importancia_pca.sort_values(ascending=False)
    .rename("importancia_pca_porcentaje")
    .rename_axis("variable")
    .reset_index()
)

importancia_pca.to_csv(
    DIRECTORIO_SALIDA / "pca_importancia_componentes_retenidos.csv",
    index=False,
)

mostrar_titulo(
    "IMPORTANCIA ESTRUCTURAL EN LOS "
    f"{n_componentes_retenidos} COMPONENTES RETENIDOS"
)
print(
    importancia_pca.to_string(
        index=False,
        float_format=lambda valor: f"{valor:.4f}",
    )
)

filas_dominantes = []

for indice_componente, componente in enumerate(nombres_componentes):
    ranking = (
        loadings[componente]
        .abs()
        .sort_values(ascending=False)
        .head(TOP_VARIABLES_COMPONENTE)
    )

    for posicion, (variable, carga_absoluta) in enumerate(
        ranking.items(),
        start=1,
    ):
        filas_dominantes.append({
            "componente": componente,
            "posicion": posicion,
            "variable": variable,
            "carga": loadings.loc[variable, componente],
            "carga_absoluta": carga_absoluta,
            "contribucion_porcentaje": (
                contribuciones.loc[variable, componente]
            ),
            "varianza_explicada_componente_porcentaje": (
                varianza[indice_componente] * 100
            ),
            "componente_retenido": (
                indice_componente < n_componentes_retenidos
            ),
        })

variables_dominantes = pd.DataFrame(filas_dominantes)
variables_dominantes.to_csv(
    DIRECTORIO_SALIDA / "pca_variables_dominantes_por_componente.csv",
    index=False,
)

mostrar_titulo("VARIABLES DOMINANTES - COMPONENTES RETENIDOS")
print(
    variables_dominantes.loc[
        variables_dominantes["componente_retenido"],
        [
            "componente",
            "posicion",
            "variable",
            "carga",
            "contribucion_porcentaje",
        ],
    ].to_string(
        index=False,
        float_format=lambda valor: f"{valor:.4f}",
    )
)


# ======================================================================
# 11. DATASET PCA EXPLORATORIO Y GRAFICOS
# ======================================================================

dataset_pca = pd.concat(
    [
        ids.rename("github_id"),
        y.rename("type"),
        coordenadas_pca[componentes_retenidos],
    ],
    axis=1,
)
dataset_pca.to_csv(
    DIRECTORIO_SALIDA / "dataset_pca_modelado.csv",
    index=False,
)

fig, ax = plt.subplots(figsize=(10, 6))
ax.plot(
    range(1, n_componentes_totales + 1),
    varianza_acumulada * 100,
    marker="o",
)
ax.axhline(80, color="orange", linestyle="--", label="80 %")
ax.axhline(90, color="red", linestyle="--", label="90 %")
ax.set_xlabel("Numero de componentes")
ax.set_ylabel("Varianza explicada acumulada (%)")
ax.set_title("PCA - Varianza explicada acumulada")
ax.legend()
finalizar_figura(
    fig,
    DIRECTORIO_GRAFICOS / "01_varianza_acumulada.png",
)

fig, ax = plt.subplots(
    figsize=(10, max(6, len(importancia_pca) * 0.42))
)
sns.barplot(
    data=importancia_pca,
    y="variable",
    x="importancia_pca_porcentaje",
    color="steelblue",
    ax=ax,
)
ax.set_xlabel("Importancia estructural (%)")
ax.set_ylabel("Variable")
ax.set_title(
    "Importancia estructural - "
    f"{n_componentes_retenidos} componentes retenidos"
)
finalizar_figura(
    fig,
    DIRECTORIO_GRAFICOS / "02_importancia_estructural.png",
)

fig, ax = plt.subplots(
    figsize=(
        max(8, 1.25 * n_componentes_retenidos),
        max(7, 0.45 * len(variables_finales)),
    )
)
sns.heatmap(
    loadings_retenidos,
    cmap="coolwarm",
    center=0,
    annot=True,
    fmt=".2f",
    ax=ax,
)
ax.set_title("Cargas de las variables en los componentes retenidos")
ax.set_xlabel("Componente")
ax.set_ylabel("Variable")
finalizar_figura(
    fig,
    DIRECTORIO_GRAFICOS / "03_heatmap_cargas.png",
)

mostrar_titulo("PCA MEJORADO COMPLETADO")
print(f"Variables finales: {len(variables_finales)}")
print(f"Componentes para >=80 %: {n_componentes_80}")
print(f"Componentes para >=90 %: {n_componentes_90}")
print(f"Resultados: {DIRECTORIO_SALIDA}")
print("\nNOTA:")
print("PCA mide estructura y varianza de X, no importancia predictiva frente a type.")


# ======================================================================
# 12. CLASIFICACION MEJORADA SIN FORZAR PCA
# ======================================================================
#
# DECISION METODOLOGICA
# --------------------
# El PCA ya ha cumplido su objetivo exploratorio: resumir la estructura de X.
# No se obliga a que PCA participe en el modelo final porque:
#   1. PCA maximiza varianza de X, no separacion entre las clases de type.
#   2. Los arboles trabajan mejor con variables originales interpretables.
#   3. Las categorias actor/repositorio/organizacion contienen informacion que
#      se perdia al sustituirlas únicamente por longitudes y frecuencias.
#
# MEJORA PRINCIPAL
# ----------------
# La clasificacion trabaja ahora con los datos CRUDOS de actor, repositorio,
# organizacion y fecha. Un transformador propio aprende las frecuencias SOLO
# con el subconjunto de entrenamiento de cada fold. Asi se evita que TEST o la
# parte de validacion influyan en frecuencia_actor, frecuencia_repo y
# frecuencia_org.
#
# Se comparan mediante CV sobre TRAIN:
#   - Dummy de clase mayoritaria.
#   - Regresion logistica con categorias one-hot agrupando categorias raras.
#   - Extra Trees con las mismas categorias y variables estructurales.
#   - CatBoost multiclase, solamente si la libreria esta instalada.
#
# El ganador se selecciona exclusivamente mediante macro-F1 de CV. TEST se
# utiliza una sola vez al final para estimar la generalizacion del ganador.

from sklearn.base import BaseEstimator, TransformerMixin
from sklearn.ensemble import ExtraTreesClassifier
from sklearn.preprocessing import OneHotEncoder

DIRECTORIO_MODELOS = DIRECTORIO_SALIDA / "clasificacion_mejorada"
DIRECTORIO_METRICAS = DIRECTORIO_MODELOS / "metricas"
DIRECTORIO_GRAFICOS_MODELOS = DIRECTORIO_MODELOS / "graficos"
DIRECTORIO_MODELOS_GUARDADOS = DIRECTORIO_MODELOS / "modelos"

for directorio in [
    DIRECTORIO_MODELOS,
    DIRECTORIO_METRICAS,
    DIRECTORIO_GRAFICOS_MODELOS,
    DIRECTORIO_MODELOS_GUARDADOS,
]:
    directorio.mkdir(parents=True, exist_ok=True)

mostrar_titulo("H5 - CLASIFICACION MEJORADA Y SIN FUGA DE FRECUENCIAS")
print("[INFO] PCA se conserva como analisis exploratorio.")
print("[INFO] El clasificador final NO esta obligado a utilizar PCA.")
print("[INFO] Actor, repositorio y organizacion entran como categorias reales.")
print("[INFO] Las frecuencias se aprenderan dentro de cada fold de TRAIN.")


# ======================================================================
# 13. TRANSFORMADOR DE INGENIERIA DE VARIABLES APRENDIDO CON TRAIN
# ======================================================================

class ConstructorVariablesGithub(BaseEstimator, TransformerMixin):
    """Construye variables estructurales sin mirar la variable objetivo.

    fit(X, y)
        Aprende mapas de frecuencia empleando solamente X recibido. Cuando
        forma parte de un Pipeline evaluado con CV, X contiene exclusivamente
        el bloque de entrenamiento del fold.

    transform(X)
        Aplica esos mapas a registros conocidos o nuevos. Las categorias no
        observadas durante fit reciben frecuencia 0 y se marcan como nuevas.

    El transformador devuelve un DataFrame con:
        - categorias originales limpias;
        - frecuencias aprendidas con TRAIN;
        - longitudes y relaciones estructurales;
        - variables temporales ciclicas;
        - indicadores de categoria nueva.
    """

    def __init__(self, mostrar_detalle=False):
        self.mostrar_detalle = mostrar_detalle

    @staticmethod
    def _texto_seguro(serie):
        return serie.fillna("").astype(str).str.strip()

    def fit(self, X, y=None):
        X = X.copy()

        actor = self._texto_seguro(X["actor_login"])
        repo = self._texto_seguro(X["repo_name"])
        org = self._texto_seguro(X["org_login"])

        # Los valores vacios no deben ser considerados una entidad real.
        self.frecuencia_actor_ = actor[actor.ne("")].value_counts().to_dict()
        self.frecuencia_repo_ = repo[repo.ne("")].value_counts().to_dict()
        self.frecuencia_org_ = org[org.ne("")].value_counts().to_dict()

        self.n_filas_fit_ = len(X)
        self.n_actores_fit_ = len(self.frecuencia_actor_)
        self.n_repos_fit_ = len(self.frecuencia_repo_)
        self.n_orgs_fit_ = len(self.frecuencia_org_)

        if self.mostrar_detalle:
            print("[FIT ConstructorVariablesGithub]")
            print(f"  Filas recibidas:          {self.n_filas_fit_:,}")
            print(f"  Actores aprendidos:       {self.n_actores_fit_:,}")
            print(f"  Repositorios aprendidos:  {self.n_repos_fit_:,}")
            print(f"  Organizaciones aprendidas:{self.n_orgs_fit_:,}")

        return self

    def transform(self, X):
        X = X.copy()

        actor = self._texto_seguro(X["actor_login"])
        repo = self._texto_seguro(X["repo_name"])
        org = self._texto_seguro(X["org_login"])

        repo_partes = repo.str.split("/", n=1, expand=True)
        repo_owner = repo_partes[0].fillna("")
        if repo_partes.shape[1] > 1:
            repo_corto = repo_partes[1].fillna("")
        else:
            repo_corto = pd.Series("", index=X.index)

        fecha = pd.to_datetime(X["created_at"], utc=True, errors="coerce")
        segundo_dia = (
            fecha.dt.hour.fillna(0) * 3600
            + fecha.dt.minute.fillna(0) * 60
            + fecha.dt.second.fillna(0)
        )
        dia_semana = fecha.dt.day_of_week.fillna(0)
        hora = fecha.dt.hour.fillna(-1).astype(int)

        salida = pd.DataFrame(index=X.index)

        # Categorias reales. Los vacios reciben una etiqueta explicita.
        salida["actor_login_cat"] = actor.mask(actor.eq(""), "__SIN_ACTOR__")
        salida["repo_owner_cat"] = repo_owner.mask(
            repo_owner.eq(""), "__SIN_OWNER__"
        )
        salida["repo_corto_cat"] = repo_corto.mask(
            repo_corto.eq(""), "__SIN_REPO__"
        )
        salida["org_login_cat"] = org.mask(org.eq(""), "__SIN_ORG__")

        # Hora como categoria: puede capturar patrones no lineales sin imponer
        # que hora 23 y hora 0 sean lejanas en el espacio numerico.
        salida["hora_cat"] = hora.astype(str)

        # Frecuencias aprendidas exclusivamente durante fit.
        salida["frecuencia_actor"] = actor.map(self.frecuencia_actor_).fillna(0)
        salida["frecuencia_repo"] = repo.map(self.frecuencia_repo_).fillna(0)
        salida["frecuencia_org"] = org.map(self.frecuencia_org_).fillna(0)

        # Indica si la entidad no aparecio durante el entrenamiento.
        salida["actor_nuevo"] = (
            actor.ne("") & ~actor.isin(self.frecuencia_actor_)
        ).astype(int)
        salida["repo_nuevo"] = (
            repo.ne("") & ~repo.isin(self.frecuencia_repo_)
        ).astype(int)
        salida["org_nueva"] = (
            org.ne("") & ~org.isin(self.frecuencia_org_)
        ).astype(int)

        # Variables de presencia.
        salida["tiene_actor"] = actor.ne("").astype(int)
        salida["tiene_repo"] = repo.ne("").astype(int)
        salida["tiene_organizacion"] = org.ne("").astype(int)

        # Longitudes.
        salida["longitud_actor_login"] = actor.str.len()
        salida["longitud_repo_name"] = repo.str.len()
        salida["longitud_org_login"] = org.str.len()
        salida["longitud_repo_owner"] = repo_owner.str.len()
        salida["longitud_repo_corto"] = repo_corto.str.len()

        # Relaciones entre actor y repositorio.
        salida["actor_es_owner_repo"] = (
            actor.ne("")
            & repo_owner.ne("")
            & (actor.str.casefold() == repo_owner.str.casefold())
        ).astype(int)

        # Recurrencia calculada con mapas aprendidos en TRAIN.
        salida["actor_recurrente"] = (
            salida["frecuencia_actor"] > 1
        ).astype(int)
        salida["repo_recurrente"] = (
            salida["frecuencia_repo"] > 1
        ).astype(int)
        salida["org_recurrente"] = (
            salida["frecuencia_org"] > 1
        ).astype(int)

        # Tiempo ciclico.
        salida["segundo_sin"] = np.sin(2 * np.pi * segundo_dia / 86400)
        salida["segundo_cos"] = np.cos(2 * np.pi * segundo_dia / 86400)
        salida["dia_semana_sin"] = np.sin(2 * np.pi * dia_semana / 7)
        salida["dia_semana_cos"] = np.cos(2 * np.pi * dia_semana / 7)

        # Validacion: todo valor numerico debe ser finito.
        numericas = salida.select_dtypes(include=np.number).columns
        salida[numericas] = salida[numericas].replace(
            [np.inf, -np.inf], np.nan
        ).fillna(0)

        if self.mostrar_detalle:
            print("[TRANSFORM ConstructorVariablesGithub]")
            print(f"  Filas transformadas: {len(salida):,}")
            print(f"  Columnas generadas:  {salida.shape[1]:,}")
            print(f"  Actores nuevos:      {salida['actor_nuevo'].sum():,}")
            print(f"  Repos nuevos:        {salida['repo_nuevo'].sum():,}")
            print(f"  Organizaciones nuevas:{salida['org_nueva'].sum():,}")

        return salida

    def get_feature_names_out(self, input_features=None):
        # Se obtiene usando una transformacion pequena cuando sea necesario.
        return np.array([])


# ======================================================================
# 14. MATRIZ CRUDA PARA MODELADO Y PARTICION ESTRATIFICADA
# ======================================================================

columnas_crudas_modelo = [
    "actor_login",
    "repo_name",
    "org_login",
    "created_at",
]

X_crudo = df.loc[filas_validas, columnas_crudas_modelo].copy()
y_modelo = df.loc[filas_validas, "type"].copy()
ids_modelo = df.loc[filas_validas, "github_id"].copy()

print("\n[ENTRADA DEL MODELO]")
print(f"  Filas disponibles: {len(X_crudo):,}")
print(f"  Columnas crudas:   {X_crudo.shape[1]}")
print(f"  Clases objetivo:   {y_modelo.nunique()}")
print("  Variables crudas:")
for columna in columnas_crudas_modelo:
    print(f"    - {columna}")

conteo_clases = y_modelo.value_counts()
print("\n[DISTRIBUCION DE type]")
print(conteo_clases.to_string())

clases_insuficientes = conteo_clases[conteo_clases < 2]
if not clases_insuficientes.empty:
    raise RuntimeError(
        "No puede realizarse una particion estratificada. Clases con menos "
        "de dos observaciones:\n" + clases_insuficientes.to_string()
    )

indices = np.arange(len(X_crudo))
idx_train, idx_test = train_test_split(
    indices,
    test_size=TEST_SIZE,
    random_state=SEED_MODELO,
    stratify=y_modelo,
)

X_train = X_crudo.iloc[idx_train].copy()
X_test = X_crudo.iloc[idx_test].copy()
y_train = y_modelo.iloc[idx_train].copy()
y_test = y_modelo.iloc[idx_test].copy()
ids_test = ids_modelo.iloc[idx_test].copy()

print("\n[PARTICION HOLD-OUT]")
print(f"  TRAIN: {len(X_train):,} filas ({100*(1-TEST_SIZE):.0f} %)")
print(f"  TEST:  {len(X_test):,} filas ({100*TEST_SIZE:.0f} %)")
print("  Estratificacion: activada")
print(f"  Semilla: {SEED_MODELO}")

minimo_train_por_clase = int(y_train.value_counts().min())
n_splits_real = min(N_SPLITS_CV, minimo_train_por_clase)
if n_splits_real < 2:
    raise RuntimeError("No hay suficientes ejemplos por clase para CV.")

print("\n[VALIDACION CRUZADA]")
print(f"  Folds solicitados: {N_SPLITS_CV}")
print(f"  Folds utilizados:  {n_splits_real}")
print(f"  Menor clase en TRAIN: {minimo_train_por_clase}")

cv = StratifiedKFold(
    n_splits=n_splits_real,
    shuffle=True,
    random_state=SEED_MODELO,
)


# ======================================================================
# 15. PREPROCESADOR MIXTO: NUMERICAS + CATEGORICAS
# ======================================================================

# Para conocer el esquema de salida, ajustamos SOLO una copia de diagnostico
# sobre TRAIN. Los pipelines reales ajustaran su propia copia dentro de cada
# fold durante cross_validate.
constructor_diagnostico = ConstructorVariablesGithub(mostrar_detalle=True)
X_train_generado = constructor_diagnostico.fit_transform(X_train, y_train)

variables_categoricas_modelo = [
    "actor_login_cat",
    "repo_owner_cat",
    "repo_corto_cat",
    "org_login_cat",
    "hora_cat",
]
variables_numericas_modelo = [
    c for c in X_train_generado.columns
    if c not in variables_categoricas_modelo
]

# Yeo-Johnson solo se aplica a conteos y longitudes con recorrido suficiente.
# No se aplica a indicadores binarios, ya que podrian ser constantes dentro de
# algun fold y no necesitan una transformacion de potencia.
variables_potencia_modelo = [
    c for c in [
        "frecuencia_actor",
        "frecuencia_repo",
        "frecuencia_org",
        "longitud_actor_login",
        "longitud_repo_name",
        "longitud_org_login",
        "longitud_repo_owner",
        "longitud_repo_corto",
    ]
    if c in variables_numericas_modelo
]
variables_numericas_resto = [
    c for c in variables_numericas_modelo
    if c not in variables_potencia_modelo
]

print("\n[ESQUEMA GENERADO PARA EL MODELO]")
print(f"  Variables categoricas: {len(variables_categoricas_modelo)}")
for columna in variables_categoricas_modelo:
    print(
        f"    - {columna}: "
        f"{X_train_generado[columna].nunique():,} categorias en TRAIN"
    )
print(f"  Variables numericas: {len(variables_numericas_modelo)}")
for columna in variables_numericas_modelo:
    print(f"    - {columna}")

# OneHotEncoder agrupa categorias infrecuentes y tolera categorias nuevas.
# sparse_output=True evita fabricar una matriz densa potencialmente enorme.
preprocesador_mixto = ColumnTransformer(
    transformers=[
        (
            "categoricas",
            OneHotEncoder(
                handle_unknown="infrequent_if_exist",
                min_frequency=3,
                max_categories=500,
                sparse_output=True,
            ),
            variables_categoricas_modelo,
        ),
        (
            "numericas_potencia",
            Pipeline([
                (
                    "yeo_johnson",
                    PowerTransformer(
                        method="yeo-johnson",
                        standardize=False,
                    ),
                ),
                ("escalado", StandardScaler()),
            ]),
            variables_potencia_modelo,
        ),
        (
            "numericas_resto",
            StandardScaler(),
            variables_numericas_resto,
        ),
    ],
    remainder="drop",
)


# ======================================================================
# 16. MODELOS CANDIDATOS
# ======================================================================

modelos = {
    "dummy_mas_frecuente": Pipeline([
        ("variables", ConstructorVariablesGithub()),
        ("preprocesador", clone(preprocesador_mixto)),
        ("clasificador", DummyClassifier(strategy="most_frequent")),
    ]),

    "logistica_categorias": Pipeline([
        ("variables", ConstructorVariablesGithub()),
        ("preprocesador", clone(preprocesador_mixto)),
        (
            "clasificador",
            LogisticRegression(
                max_iter=10000,
                class_weight="balanced",
                solver="saga",
                tol=1e-3,
                C=1.0,
                random_state=SEED_MODELO,
            ),
        ),
    ]),

    "extra_trees_categorias": Pipeline([
        ("variables", ConstructorVariablesGithub()),
        ("preprocesador", clone(preprocesador_mixto)),
        (
            "clasificador",
            ExtraTreesClassifier(
                n_estimators=600,
                max_features="sqrt",
                min_samples_leaf=1,
                class_weight="balanced",
                random_state=SEED_MODELO,
                n_jobs=N_JOBS,
            ),
        ),
    ]),
}

# CatBoost es opcional: si esta instalado, usa categorias de forma nativa.
CATBOOST_DISPONIBLE = False
try:
    from catboost import CatBoostClassifier

    CATBOOST_DISPONIBLE = True
    class CatBoostClassifierClonable(BaseEstimator):
        """Adaptador clone-safe para CatBoost + scikit-learn.

        CatBoost puede copiar internamente parametros mutables como
        cat_features. Algunas versiones de scikit-learn comprueban identidad
        de parametros durante clone(), lo que provoca RuntimeError si la lista
        se entrega directamente al constructor de CatBoostClassifier.

        Este adaptador conserva cat_features como TUPLA inmutable. El modelo
        CatBoost real se crea dentro de fit(), convirtiendo la tupla en lista.
        De esta forma cross_validate puede clonar el estimador sin problemas.
        """

        def __init__(
            self,
            cat_features=(),
            iterations=700,
            depth=8,
            learning_rate=0.07,
            l2_leaf_reg=5.0,
            random_seed=42,
            auto_class_weights="Balanced",
        ):
            # IMPORTANTE: los parametros se asignan exactamente, sin copiar ni
            # modificar, para respetar el contrato de sklearn.base.clone().
            self.cat_features = cat_features
            self.iterations = iterations
            self.depth = depth
            self.learning_rate = learning_rate
            self.l2_leaf_reg = l2_leaf_reg
            self.random_seed = random_seed
            self.auto_class_weights = auto_class_weights

        def fit(self, X, y):
            if not isinstance(X, pd.DataFrame):
                X = pd.DataFrame(X)

            self.modelo_ = CatBoostClassifier(
                loss_function="MultiClass",
                eval_metric="TotalF1:average=Macro",
                iterations=self.iterations,
                depth=self.depth,
                learning_rate=self.learning_rate,
                l2_leaf_reg=self.l2_leaf_reg,
                random_seed=self.random_seed,
                auto_class_weights=self.auto_class_weights,
                verbose=False,
                allow_writing_files=False,
                thread_count=-1,
            )

            # cat_features se pasa a fit, no al constructor. Asi evitamos el
            # problema de clonacion observado con parametros mutables.
            self.modelo_.fit(
                X,
                y,
                cat_features=list(self.cat_features),
                verbose=False,
            )
            self.classes_ = self.modelo_.classes_
            return self

        def predict(self, X):
            return np.asarray(self.modelo_.predict(X)).reshape(-1)

        def predict_proba(self, X):
            return self.modelo_.predict_proba(X)

        def get_feature_importance(self):
            return self.modelo_.get_feature_importance()

    modelos["catboost_categorias"] = Pipeline([
        ("variables", ConstructorVariablesGithub()),
        (
            "clasificador",
            CatBoostClassifierClonable(
                # Tupla inmutable para garantizar compatibilidad con clone().
                cat_features=tuple(variables_categoricas_modelo),
                iterations=700,
                depth=8,
                learning_rate=0.07,
                l2_leaf_reg=5.0,
                random_seed=SEED_MODELO,
                auto_class_weights="Balanced",
            ),
        ),
    ])

    # Prueba de humo inmediata: si esto falla, se detecta antes de iniciar CV.
    clone(modelos["catboost_categorias"])
    print("\n[OK] CatBoost encontrado y Pipeline clonable verificado.")
    print("[OK] cat_features se pasara a CatBoost durante fit().")
except ImportError:
    print("\n[AVISO] CatBoost no esta instalado.")
    print("[AVISO] El script continuara con LogisticRegression y ExtraTrees.")
    print("[SUGERENCIA] Instalacion en el entorno activo:")
    print("  python -m pip install catboost")

print("\n[MODELOS CANDIDATOS]")
for numero, nombre in enumerate(modelos, start=1):
    print(f"  {numero}. {nombre}")


# ======================================================================
# 17. VALIDACION CRUZADA: SELECCION SIN TOCAR TEST
# ======================================================================

metricas_cv = {
    "accuracy": "accuracy",
    "balanced_accuracy": "balanced_accuracy",
    "macro_f1": "f1_macro",
    "weighted_f1": "f1_weighted",
}

resultados_cv = []

for nombre_modelo, modelo in modelos.items():
    print("\n" + "-" * 80)
    print(f"VALIDANDO MODELO: {nombre_modelo}")
    print("-" * 80)
    print("[INFO] Cada fold aprende sus propios mapas de frecuencia.")
    print("[INFO] Cada fold aprende sus propias categorias y escalas.")
    print("[INFO] TEST permanece completamente aislado.")

    inicio = perf_counter()
    resultado = cross_validate(
        estimator=modelo,
        X=X_train,
        y=y_train,
        cv=cv,
        scoring=metricas_cv,
        n_jobs=1 if nombre_modelo == "catboost_categorias" else N_JOBS,
        return_train_score=False,
        error_score="raise",
    )
    duracion = perf_counter() - inicio

    fila = {
        "modelo": nombre_modelo,
        "folds": n_splits_real,
        "cv_accuracy_media": resultado["test_accuracy"].mean(),
        "cv_accuracy_std": resultado["test_accuracy"].std(ddof=1),
        "cv_balanced_accuracy_media": resultado[
            "test_balanced_accuracy"
        ].mean(),
        "cv_balanced_accuracy_std": resultado[
            "test_balanced_accuracy"
        ].std(ddof=1),
        "cv_macro_f1_media": resultado["test_macro_f1"].mean(),
        "cv_macro_f1_std": resultado["test_macro_f1"].std(ddof=1),
        "cv_weighted_f1_media": resultado["test_weighted_f1"].mean(),
        "cv_weighted_f1_std": resultado["test_weighted_f1"].std(ddof=1),
        "tiempo_cv_segundos": duracion,
    }
    resultados_cv.append(fila)

    print(f"  Accuracy:          {fila['cv_accuracy_media']:.4f} +/- {fila['cv_accuracy_std']:.4f}")
    print(f"  Balanced accuracy: {fila['cv_balanced_accuracy_media']:.4f} +/- {fila['cv_balanced_accuracy_std']:.4f}")
    print(f"  Macro-F1:          {fila['cv_macro_f1_media']:.4f} +/- {fila['cv_macro_f1_std']:.4f}")
    print(f"  Weighted-F1:       {fila['cv_weighted_f1_media']:.4f} +/- {fila['cv_weighted_f1_std']:.4f}")
    print(f"  Tiempo CV:         {duracion:.2f} segundos")

comparacion_cv = pd.DataFrame(resultados_cv).sort_values(
    ["cv_macro_f1_media", "cv_balanced_accuracy_media", "cv_accuracy_media"],
    ascending=False,
).reset_index(drop=True)
comparacion_cv.insert(0, "ranking_cv_macro_f1", np.arange(1, len(comparacion_cv) + 1))
comparacion_cv.to_csv(
    DIRECTORIO_METRICAS / "comparacion_modelos_cv.csv",
    index=False,
)

mostrar_titulo("RANKING DE MODELOS POR VALIDACION CRUZADA")
print(
    comparacion_cv.to_string(
        index=False,
        float_format=lambda valor: f"{valor:.4f}",
    )
)

nombre_mejor_modelo = comparacion_cv.iloc[0]["modelo"]
mejor_modelo = clone(modelos[nombre_mejor_modelo])

print("\n[SELECCION]")
print(f"  Mejor modelo por CV macro-F1: {nombre_mejor_modelo}")
print(f"  Macro-F1 CV: {comparacion_cv.iloc[0]['cv_macro_f1_media']:.4f}")
print("  TEST todavia no se ha utilizado para elegir el modelo.")


# ======================================================================
# 18. ENTRENAMIENTO FINAL Y UNICA EVALUACION SOBRE TEST
# ======================================================================

mostrar_titulo("ENTRENAMIENTO FINAL DEL MODELO SELECCIONADO")
print(f"Modelo: {nombre_mejor_modelo}")
print(f"Filas de entrenamiento: {len(X_train):,}")
print(f"Filas de evaluacion:    {len(X_test):,}")

inicio_fit = perf_counter()
mejor_modelo.fit(X_train, y_train)
tiempo_fit = perf_counter() - inicio_fit

inicio_pred = perf_counter()
y_pred = mejor_modelo.predict(X_test)
y_pred = np.asarray(y_pred).reshape(-1)
tiempo_pred = perf_counter() - inicio_pred

metricas_test = {
    "modelo": nombre_mejor_modelo,
    "test_accuracy": accuracy_score(y_test, y_pred),
    "test_balanced_accuracy": balanced_accuracy_score(y_test, y_pred),
    "test_macro_f1": f1_score(
        y_test,
        y_pred,
        labels=sorted(y_test.unique().tolist()),
        average="macro",
        zero_division=0,
    ),
    "test_weighted_f1": f1_score(
        y_test,
        y_pred,
        labels=sorted(y_test.unique().tolist()),
        average="weighted",
        zero_division=0,
    ),
    "tiempo_fit_segundos": tiempo_fit,
    "tiempo_prediccion_segundos": tiempo_pred,
}

mostrar_titulo("RESULTADO FINAL SOBRE TEST")
for clave, valor in metricas_test.items():
    if isinstance(valor, float):
        print(f"  {clave}: {valor:.5f}")
    else:
        print(f"  {clave}: {valor}")

pd.DataFrame([metricas_test]).to_csv(
    DIRECTORIO_METRICAS / "metricas_test_modelo_seleccionado.csv",
    index=False,
)

predicciones = pd.DataFrame({
    "github_id": ids_test.to_numpy(),
    "type_real": y_test.to_numpy(),
    "type_predicho": y_pred,
    "acierto": y_test.to_numpy() == y_pred,
})
predicciones.to_csv(
    DIRECTORIO_METRICAS / "predicciones_test.csv",
    index=False,
)

# Para que macro-F1, classification_report y matriz de confusion sean
# comparables, se evaluan las clases que realmente tienen soporte en TEST.
# Las clases ausentes se conservan en un inventario separado y no se usan para
# rebajar artificialmente la media macro con un soporte igual a cero.
clases_test = sorted(y_test.unique().tolist())
clases_sin_soporte_test = sorted(
    set(y_modelo.unique().tolist()) - set(clases_test)
)

print("\n[COBERTURA DE CLASES EN TEST]")
print(f"  Clases totales del dataset: {y_modelo.nunique()}")
print(f"  Clases evaluables en TEST:  {len(clases_test)}")
if clases_sin_soporte_test:
    print("  Clases sin soporte en TEST:")
    for clase in clases_sin_soporte_test:
        print(f"    - {clase}")
else:
    print("  Todas las clases tienen soporte en TEST.")

informe = classification_report(
    y_test,
    y_pred,
    labels=clases_test,
    output_dict=True,
    zero_division=0,
)
informe_df = pd.DataFrame(informe).T.rename_axis("clase").reset_index()
informe_df.to_csv(
    DIRECTORIO_METRICAS / "informe_clasificacion_test.csv",
    index=False,
)


cobertura_clases_test = pd.DataFrame({
    "clase": sorted(y_modelo.unique().tolist()),
})
cobertura_clases_test["soporte_test"] = cobertura_clases_test["clase"].map(
    y_test.value_counts()
).fillna(0).astype(int)
cobertura_clases_test["evaluable_en_test"] = (
    cobertura_clases_test["soporte_test"] > 0
)
cobertura_clases_test.to_csv(
    DIRECTORIO_METRICAS / "cobertura_clases_test.csv",
    index=False,
)

print("\n[INFORME POR CLASE]")
print(informe_df.to_string(index=False, float_format=lambda v: f"{v:.4f}"))


macro_f1_informe = float(informe["macro avg"]["f1-score"])
diferencia_macro = abs(macro_f1_informe - metricas_test["test_macro_f1"])
print("\n[CONTROL DE CONSISTENCIA DE METRICAS]")
print(f"  Macro-F1 calculado directamente: {metricas_test['test_macro_f1']:.6f}")
print(f"  Macro-F1 del informe:            {macro_f1_informe:.6f}")
print(f"  Diferencia absoluta:             {diferencia_macro:.12f}")
if diferencia_macro > 1e-10:
    raise RuntimeError(
        "Inconsistencia entre test_macro_f1 y el macro-F1 del informe."
    )
print("  [OK] Ambas metricas coinciden.")

matriz = confusion_matrix(y_test, y_pred, labels=clases_test)
matriz_df = pd.DataFrame(
    matriz,
    index=clases_test,
    columns=clases_test,
)
matriz_df.index.name = "real"
matriz_df.columns.name = "predicha"
matriz_df.to_csv(DIRECTORIO_METRICAS / "matriz_confusion_test.csv")

fig, ax = plt.subplots(figsize=(16, 14))
ConfusionMatrixDisplay.from_predictions(
    y_test,
    y_pred,
    labels=clases_test,
    normalize="true",
    values_format=".2f",
    xticks_rotation=90,
    cmap="Blues",
    colorbar=False,
    ax=ax,
)
ax.set_title(f"Matriz de confusion normalizada - {nombre_mejor_modelo}")
finalizar_figura(
    fig,
    DIRECTORIO_GRAFICOS_MODELOS / "matriz_confusion_modelo_final.png",
)


# ======================================================================
# 19. IMPORTANCIA PREDICTIVA POR PERMUTACION
# ======================================================================

mostrar_titulo("IMPORTANCIA PREDICTIVA POR PERMUTACION")
print("[INFO] Se permuta cada columna CRUDA de entrada.")
print("[INFO] La caida de macro-F1 mide cuanto dependia el modelo de ella.")

resultado_perm = permutation_importance(
    mejor_modelo,
    X_test,
    y_test,
    scoring="f1_macro",
    n_repeats=10,
    random_state=SEED_MODELO,
    n_jobs=1,
)

importancia_perm = pd.DataFrame({
    "variable_cruda": X_test.columns,
    "descenso_macro_f1_medio": resultado_perm.importances_mean,
    "desviacion": resultado_perm.importances_std,
}).sort_values("descenso_macro_f1_medio", ascending=False)

importancia_perm.to_csv(
    DIRECTORIO_METRICAS / "importancia_permutacion_variables_crudas.csv",
    index=False,
)
print(importancia_perm.to_string(index=False, float_format=lambda v: f"{v:.5f}"))

fig, ax = plt.subplots(figsize=(10, 6))
sns.barplot(
    data=importancia_perm,
    y="variable_cruda",
    x="descenso_macro_f1_medio",
    color="darkorange",
    ax=ax,
)
ax.axvline(0, color="black", linewidth=1)
ax.set_title(f"Importancia por permutacion - {nombre_mejor_modelo}")
ax.set_xlabel("Descenso medio de macro-F1")
ax.set_ylabel("Variable cruda")
finalizar_figura(
    fig,
    DIRECTORIO_GRAFICOS_MODELOS / "importancia_permutacion.png",
)


# ======================================================================
# 20. IMPORTANCIA NATIVA SI EL MODELO LA OFRECE
# ======================================================================

# Extra Trees expone feature_importances_ despues del one-hot. CatBoost ofrece
# get_feature_importance. Se intenta exportar sin interrumpir el programa si
# el estimador ganador no proporciona dicha medida.
try:
    constructor_final = mejor_modelo.named_steps["variables"]
    X_train_final = constructor_final.transform(X_train)
    clasificador_final = mejor_modelo.named_steps["clasificador"]

    if nombre_mejor_modelo == "extra_trees_categorias":
        preprocesador_final = mejor_modelo.named_steps["preprocesador"]
        nombres_features = preprocesador_final.get_feature_names_out()
        importancia_nativa = pd.DataFrame({
            "feature_modelo": nombres_features,
            "importancia": clasificador_final.feature_importances_,
        }).sort_values("importancia", ascending=False)

    elif nombre_mejor_modelo == "catboost_categorias":
        importancia_nativa = pd.DataFrame({
            "feature_modelo": X_train_final.columns,
            "importancia": clasificador_final.get_feature_importance(),
        }).sort_values("importancia", ascending=False)

    else:
        importancia_nativa = None

    if importancia_nativa is not None:
        importancia_nativa.to_csv(
            DIRECTORIO_METRICAS / "importancia_nativa_modelo.csv",
            index=False,
        )
        print("\n[TOP 25 IMPORTANCIAS NATIVAS]")
        print(
            importancia_nativa.head(25).to_string(
                index=False,
                float_format=lambda v: f"{v:.6f}",
            )
        )
except Exception as error_importancia:
    print("\n[AVISO] No se pudo exportar la importancia nativa.")
    print(f"[AVISO] Motivo: {error_importancia}")


# ======================================================================
# 21. RESUMEN FINAL DIDACTICO
# ======================================================================

mostrar_titulo("H5 COMPLETADO: PCA EXPLORATORIO + CLASIFICACION MEJORADA")
print("[PCA]")
print(f"  Variables numericas finales: {len(variables_finales)}")
print(f"  Componentes para >=80 %:     {n_componentes_80}")
print(f"  Componentes para >=90 %:     {n_componentes_90}")
print("  Uso: comprension estructural, no imposicion al clasificador.")

print("\n[CLASIFICACION]")
print(f"  Modelo seleccionado por CV: {nombre_mejor_modelo}")
print(f"  CV macro-F1:   {comparacion_cv.iloc[0]['cv_macro_f1_media']:.4f}")
print(f"  TEST accuracy: {metricas_test['test_accuracy']:.4f}")
print(f"  TEST balanced accuracy: {metricas_test['test_balanced_accuracy']:.4f}")
print(f"  TEST macro-F1: {metricas_test['test_macro_f1']:.4f}")
print(f"  TEST weighted-F1: {metricas_test['test_weighted_f1']:.4f}")

print("\n[CORRECCIONES METODOLOGICAS APLICADAS]")
print("  1. Frecuencias aprendidas solo con TRAIN dentro de cada fold.")
print("  2. Categorias reales incorporadas al modelo.")
print("  3. Categorias desconocidas controladas.")
print("  4. Seleccion del modelo usando CV, no TEST.")
print("  5. TEST utilizado una unica vez para el ganador.")
print("  6. PCA conservado como analisis, no forzado sobre los arboles.")
print("  7. Las metricas macro usan solo clases con soporte real en TEST.")
print("  8. Se exporta el inventario de clases sin soporte en TEST.")

print("\n[CONCLUSIONES AUTOMATICAS]")
print(
    "  - Conservar varianza mediante PCA no garantiza mejorar la "
    "clasificacion de type."
)
print(
    "  - El modelo gana senal al incorporar actor, repositorio y "
    "organizacion como categorias."
)
print(
    "  - Las clases con muy pocos ejemplos limitan la validacion cruzada "
    "y la estabilidad de macro-F1."
)
print(
    "  - La mejora siguiente requiere mas eventos de las clases "
    "minoritarias y una validacion temporal adicional."
)

print("\n[SALIDAS]")
print(f"  PCA:       {DIRECTORIO_SALIDA}")
print(f"  Modelos:   {DIRECTORIO_MODELOS}")
print(f"  Metricas:  {DIRECTORIO_METRICAS}")
print(f"  Graficos:  {DIRECTORIO_GRAFICOS_MODELOS}")

if not CATBOOST_DISPONIBLE:
    print("\n[SIGUIENTE MEJORA OPCIONAL]")
    print("  Instalar CatBoost y volver a ejecutar:")
    print("  python -m pip install catboost")
    

# ======================================================================
# 22. TEST MANUAL E INTERACTIVO DEL MODELO ENTRENADO
# ======================================================================

def predecir_evento_github(
    modelo,
    actor_login,
    repo_name,
    org_login,
    created_at,
    top_n=5,
):
    """Clasifica un evento nuevo de GitHub usando el Pipeline entrenado."""

    print("\n" + "=" * 80)
    print("H5 - PREDICCION DE UN NUEVO EVENTO")
    print("=" * 80)

    actor_login = str(actor_login).strip()
    repo_name = str(repo_name).strip()
    org_login = str(org_login).strip()
    created_at = str(created_at).strip()

    if not repo_name:
        print("\n[AVISO] El nombre del repositorio esta vacio.")
    elif "/" not in repo_name:
        print("\n[AVISO] repo_name normalmente deberia tener formato owner/repositorio.")

    try:
        fecha_validada = pd.to_datetime(created_at, utc=True, errors="raise")
    except Exception as error_fecha:
        print("\n[ERROR] Fecha no valida.")
        print(f"[ERROR] Valor recibido: {created_at}")
        print(f"[ERROR] Detalle: {error_fecha}")
        return None

    evento_nuevo = pd.DataFrame({
        "actor_login": [actor_login],
        "repo_name": [repo_name],
        "org_login": [org_login],
        "created_at": [fecha_validada],
    })

    print("\n[DATOS CRUDOS DEL EVENTO]")
    print(evento_nuevo.to_string(index=False))

    try:
        constructor_variables = modelo.named_steps["variables"]
        variables_generadas = constructor_variables.transform(evento_nuevo)
        print("\n[VARIABLES GENERADAS AUTOMATICAMENTE]")
        print(variables_generadas.to_string(index=False))
    except Exception as error_variables:
        print("\n[AVISO] No se pudieron mostrar las variables internas.")
        print(f"[AVISO] Motivo: {error_variables}")

    prediccion = np.asarray(modelo.predict(evento_nuevo)).reshape(-1)
    clase_predicha = prediccion[0]

    print("\n" + "-" * 80)
    print("[PREDICCION PRINCIPAL]")
    print(f"  Evento predicho: {clase_predicha}")
    print("-" * 80)

    if not hasattr(modelo, "predict_proba"):
        print("\n[INFO] El modelo ganador no dispone de predict_proba().")
        return pd.DataFrame({"clase_predicha": [clase_predicha]})

    probabilidades = np.asarray(modelo.predict_proba(evento_nuevo))
    clasificador_final = modelo.named_steps["clasificador"]
    clases = np.asarray(clasificador_final.classes_)

    tabla_probabilidades = pd.DataFrame({
        "clase": clases,
        "probabilidad": probabilidades[0],
    }).sort_values("probabilidad", ascending=False).reset_index(drop=True)

    tabla_probabilidades["porcentaje"] = tabla_probabilidades["probabilidad"] * 100

    try:
        top_n = int(top_n)
    except (TypeError, ValueError):
        top_n = 5

    top_n = max(1, min(top_n, len(tabla_probabilidades)))
    tabla_top = tabla_probabilidades.head(top_n).copy()
    confianza = float(tabla_top.iloc[0]["probabilidad"])

    if confianza >= 0.80:
        nivel_confianza = "ALTA"
    elif confianza >= 0.50:
        nivel_confianza = "MEDIA"
    else:
        nivel_confianza = "BAJA"

    print("\n[CONFIANZA DEL MODELO]")
    print(f"  Probabilidad estimada: {confianza * 100:.2f} %")
    print(f"  Nivel orientativo: {nivel_confianza}")

    print(f"\n[TOP {top_n} CLASES CANDIDATAS]")
    print(
        tabla_top[["clase", "porcentaje"]].to_string(
            index=False,
            float_format=lambda valor: f"{valor:.2f} %",
        )
    )

    if len(tabla_top) >= 2:
        probabilidad_primera = float(tabla_top.iloc[0]["probabilidad"])
        probabilidad_segunda = float(tabla_top.iloc[1]["probabilidad"])
        margen = probabilidad_primera - probabilidad_segunda

        print("\n[MARGEN DE DECISION]")
        print(f"  Diferencia entre primera y segunda clase: {margen * 100:.2f} puntos")

        if margen >= 0.30:
            print("  Interpretacion: decision relativamente clara.")
        elif margen >= 0.10:
            print("  Interpretacion: existe cierta competencia entre clases.")
        else:
            print("  Interpretacion: prediccion muy disputada.")

    print("\n" + "=" * 80)
    print("FIN DE LA PREDICCION")
    print("=" * 80)

    return tabla_probabilidades


# ======================================================================
# 22.2. PRUEBA AUTOMATICA
# ======================================================================

resultado_prueba = predecir_evento_github(
    modelo=mejor_modelo,
    actor_login="vercel[bot]",
    repo_name="vercel/next.js",
    org_login="vercel",
    created_at="2024-01-01T01:03:00Z",
    top_n=5,
)


# ======================================================================
# 22.3. MODO INTERACTIVO OPCIONAL
# ======================================================================

ACTIVAR_TEST_INTERACTIVO = False

if ACTIVAR_TEST_INTERACTIVO:
    print("\n" + "=" * 80)
    print("MODO INTERACTIVO DEL CLASIFICADOR")
    print("=" * 80)

    actor_usuario = input("\nActor GitHub: ").strip()
    repo_usuario = input("Repositorio (owner/repo): ").strip()
    org_usuario = input("Organizacion (ENTER si no existe): ").strip()
    fecha_usuario = input("Fecha UTC (ej. 2024-01-01T01:03:00Z): ").strip()

    resultado_interactivo = predecir_evento_github(
        modelo=mejor_modelo,
        actor_login=actor_usuario,
        repo_name=repo_usuario,
        org_login=org_usuario,
        created_at=fecha_usuario,
        top_n=5,
    )