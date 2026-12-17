#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
h5_penguins_pca_clasificacion.py
=================================
Análisis Palmer Penguins desde PostgreSQL, preparado para Spyder.
Incluye auditoría, limpieza, EDA, PCA, comparación de modelos,
evaluación TEST, validación visual, predicción y exportación.

Ejecución desde la raíz del repositorio:
    python src/python/h5_penguins_pca_clasificacion.py
"""

from __future__ import annotations

import json
import logging
import os
import sys
import time
import warnings
from datetime import datetime
from pathlib import Path
from typing import Any

import joblib
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import seaborn as sns
from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL

from sklearn.base import clone
from sklearn.compose import ColumnTransformer
from sklearn.decomposition import PCA
from sklearn.ensemble import ExtraTreesClassifier, RandomForestClassifier
from sklearn.impute import SimpleImputer
from sklearn.inspection import permutation_importance
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (
    ConfusionMatrixDisplay,
    accuracy_score,
    balanced_accuracy_score,
    classification_report,
    f1_score,
)
from sklearn.model_selection import (
    StratifiedKFold,
    cross_validate,
    learning_curve,
    train_test_split,
)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder, PowerTransformer, StandardScaler
from sklearn.svm import SVC

warnings.filterwarnings("ignore", category=FutureWarning)
# ============================================================================
# 1. CONFIGURACIÓN GENERAL
# ============================================================================

RANDOM_STATE = 42
TEST_SIZE = 0.25
CV_FOLDS = 5
TARGET = "species"

# True: guarda los PNG y los muestra en el panel Plots de Spyder.
# False: solo guarda los PNG, útil para ejecutar desde terminal.
SHOW_PLOTS = True

NUMERIC_FEATURES = [
    "bill_length_mm",
    "bill_depth_mm",
    "flipper_length_mm",
    "body_mass_g",
]
CATEGORICAL_FEATURES = ["island", "sex"]
MODEL_FEATURES = NUMERIC_FEATURES + CATEGORICAL_FEATURES

SCRIPT_PATH = Path(__file__).resolve()
try:
    PROJECT_ROOT = SCRIPT_PATH.parents[2]
except IndexError:
    PROJECT_ROOT = Path.cwd()

OUTPUT_DIR = PROJECT_ROOT / "salidas" / "penguins" / "python"
FIGURES_DIR = OUTPUT_DIR / "figuras"
TABLES_DIR = OUTPUT_DIR / "tablas"
MODELS_DIR = OUTPUT_DIR / "modelos"
LOGS_DIR = OUTPUT_DIR / "logs"

for directory in [OUTPUT_DIR, FIGURES_DIR, TABLES_DIR, MODELS_DIR, LOGS_DIR]:
    directory.mkdir(parents=True, exist_ok=True)

RUN_ID = datetime.now().strftime("%Y%m%d_%H%M%S")
LOG_FILE = LOGS_DIR / f"h5_penguins_{RUN_ID}.log"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)-8s | %(message)s",
    handlers=[
        logging.FileHandler(LOG_FILE, encoding="utf-8"),
        logging.StreamHandler(sys.stdout),
    ],
)
logger = logging.getLogger("h5_penguins")

# Fuerza la visualización dentro de Spyder.
try:
    get_ipython().run_line_magic("matplotlib", "inline")
    print("[OK] Backend gráfico INLINE activado en Spyder.")
except NameError:
    print("[INFO] Ejecución fuera de Spyder/IPython.")

plt.ion()

def load_env_credentials() -> None:
    """Carga .env.credentials sin sobrescribir variables ya exportadas."""
    credentials_path = PROJECT_ROOT / ".env.credentials"
    if not credentials_path.exists():
        logger.warning("No existe %s; se usarán variables de entorno.", credentials_path)
        return

    logger.info("Cargando credenciales desde: %s", credentials_path)
    for raw_line in credentials_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].strip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key, value = key.strip(), value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in {"'", '"'}:
            value = value[1:-1]
        os.environ.setdefault(key, value)


load_env_credentials()
DB_CONFIG: dict[str, Any] = {
    "host": os.getenv("PGHOST", "localhost"),
    "port": int(os.getenv("PGPORT", "5432")),
    "user": os.getenv("PGUSER", "curso_ia"),
    "password": os.getenv("PGPASSWORD"),
    "database": os.getenv("PGDATABASE", "curso_ia"),
}

sns.set_theme(style="whitegrid", context="notebook")
plt.rcParams.update({
    "figure.figsize": (10, 6),
    "axes.titlesize": 14,
    "axes.labelsize": 11,
    "figure.dpi": 120,
})

# ============================================================================
# 2. FUNCIONES AUXILIARES
# ============================================================================


def section(title: str) -> None:
    line = "=" * 78
    logger.info("\n%s\n%s\n%s", line, title, line)


def save_figure(filename: str) -> None:
    """
    Guarda la figura actual y la muestra en el panel Plots de Spyder.

    IMPORTANTE:
    No se utiliza plt.close(), porque podría cerrar la figura
    antes de que Spyder la capture.
    """
    path = FIGURES_DIR / filename
    plt.tight_layout()
    plt.savefig(path, dpi=180, bbox_inches="tight")
    print(f"[PLOT] Mostrando en Spyder: {filename}")
    logger.info("Figura guardada: %s", path)
    if SHOW_PLOTS:
        plt.show()
        plt.draw()


def to_builtin(value: Any) -> Any:
    if isinstance(value, dict):
        return {str(k): to_builtin(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [to_builtin(v) for v in value]
    if isinstance(value, np.ndarray):
        return value.tolist()
    if isinstance(value, np.integer):
        return int(value)
    if isinstance(value, np.floating):
        return None if np.isnan(value) else float(value)
    if isinstance(value, pd.Timestamp):
        return value.isoformat()
    return value


def validate_columns(df: pd.DataFrame) -> None:
    required = {TARGET, *MODEL_FEATURES}
    missing = sorted(required.difference(df.columns))
    if missing:
        raise ValueError("Faltan columnas obligatorias: " + ", ".join(missing))


def database_engine():
    if not DB_CONFIG["password"]:
        raise RuntimeError(
            f"PGPASSWORD no está definida ni se encontró en "
            f"{PROJECT_ROOT / '.env.credentials'}"
        )
    url = URL.create(
        drivername="postgresql+psycopg2",
        username=DB_CONFIG["user"],
        password=DB_CONFIG["password"],
        host=DB_CONFIG["host"],
        port=DB_CONFIG["port"],
        database=DB_CONFIG["database"],
    )
    return create_engine(url, pool_pre_ping=True)

# ============================================================================
# 3. CARGA DESDE POSTGRESQL
# ============================================================================


def load_penguins() -> pd.DataFrame:
    section("1. CONEXIÓN Y CARGA DESDE POSTGRESQL")
    logger.info(
        "Conectando a host=%s puerto=%s base=%s usuario=%s",
        DB_CONFIG["host"], DB_CONFIG["port"], DB_CONFIG["database"], DB_CONFIG["user"]
    )
    query = text("""
        SELECT penguin_id, species, island, bill_length_mm, bill_depth_mm,
               flipper_length_mm, body_mass_g, sex, year
        FROM penguins.observaciones
        ORDER BY penguin_id
    """)
    engine = database_engine()
    try:
        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))
            df = pd.read_sql_query(query, connection)
    finally:
        engine.dispose()
    validate_columns(df)
    logger.info("Carga completada: %d filas x %d columnas", *df.shape)
    return df

# ============================================================================
# 4. AUDITORÍA Y LIMPIEZA
# ============================================================================


def audit_dataframe(df: pd.DataFrame) -> dict[str, Any]:
    section("2. AUDITORÍA INICIAL")
    logger.info("Dimensiones: %s", df.shape)
    logger.info("Columnas: %s", list(df.columns))
    logger.info("\nTipos de datos:\n%s", df.dtypes.to_string())
    logger.info("\nPrimeras filas:\n%s", df.head().to_string(index=False))

    nulls = pd.DataFrame({
        "nulos": df.isna().sum(),
        "porcentaje": (df.isna().mean() * 100).round(2),
        "unicos": df.nunique(dropna=True),
        "tipo": df.dtypes.astype(str),
    }).sort_values(["nulos", "unicos"], ascending=[False, False])
    nulls.to_csv(TABLES_DIR / "01_auditoria_columnas.csv", encoding="utf-8", index_label="columna")

    duplicates_full = int(df.duplicated().sum())
    duplicate_ids = int(df["penguin_id"].duplicated().sum())

    target_distribution = df[TARGET].value_counts(dropna=False).rename_axis(TARGET).reset_index(name="n")
    target_distribution["porcentaje"] = (100 * target_distribution["n"] / len(df)).round(2)
    target_distribution.to_csv(TABLES_DIR / "02_distribucion_species.csv", index=False)

    numeric_summary = df[NUMERIC_FEATURES].describe().T
    numeric_summary["asimetria"] = df[NUMERIC_FEATURES].skew()
    numeric_summary.to_csv(TABLES_DIR / "03_resumen_biometrico.csv", encoding="utf-8")

    return {
        "filas_iniciales": len(df),
        "columnas_iniciales": df.shape[1],
        "duplicados_completos": duplicates_full,
        "ids_duplicados": duplicate_ids,
        "nulos": df.isna().sum().to_dict(),
    }


def clean_dataframe(df: pd.DataFrame) -> pd.DataFrame:
    """Limpia el dataset y normaliza pd.NA a np.nan para scikit-learn."""
    section("3. LIMPIEZA CONTROLADA")
    clean = df.copy()

    for column in [TARGET, "island", "sex"]:
        clean[column] = clean[column].astype("string").str.strip()
        clean[column] = clean[column].replace({
            "": np.nan, "NA": np.nan, "nan": np.nan, "None": np.nan
        })

    clean["sex"] = clean["sex"].str.lower()
    clean[TARGET] = clean[TARGET].str.title()
    clean["island"] = clean["island"].str.title()

    # Corrección clave: SimpleImputer recibe object + np.nan, nunca pd.NA.
    for column in [TARGET, "island", "sex"]:
        clean[column] = clean[column].astype(object)
        clean.loc[clean[column].isna(), column] = np.nan

    for column in NUMERIC_FEATURES:
        clean[column] = pd.to_numeric(clean[column], errors="coerce")
        clean[column] = clean[column].replace([np.inf, -np.inf], np.nan)

    before = len(clean)
    clean = clean.drop_duplicates().copy()
    logger.info("Duplicados completos eliminados: %d", before - len(clean))

    missing_target = int(clean[TARGET].isna().sum())
    clean = clean.dropna(subset=[TARGET]).copy()
    logger.info("Filas eliminadas por target nulo: %d", missing_target)

    if clean.empty or clean[TARGET].nunique() < 2:
        raise ValueError("El dataset limpio necesita observaciones y al menos dos especies.")

    logger.info("\nNulos tras limpieza:\n%s", clean[MODEL_FEATURES + [TARGET]].isna().sum().to_string())
    clean.to_csv(TABLES_DIR / "04_penguins_limpio_sin_imputar.csv", index=False, encoding="utf-8")
    logger.info("Dataset limpio: %d filas x %d columnas", *clean.shape)
    return clean

# ============================================================================
# 5. ANÁLISIS EXPLORATORIO
# ============================================================================


def exploratory_visualizations(df: pd.DataFrame) -> None:
    section("4. ANÁLISIS EXPLORATORIO Y VISUALIZACIONES")

    plt.figure(figsize=(8, 5))
    order = df[TARGET].value_counts().index
    ax = sns.countplot(data=df, x=TARGET, order=order, hue=TARGET, legend=False, palette="Set2")
    ax.set(title="Distribución de especies", xlabel="Especie", ylabel="Número de pingüinos")
    for container in ax.containers:
        ax.bar_label(container)
    save_figure("01_distribucion_especies.png")

    null_pct = (df.isna().mean() * 100).sort_values(ascending=False)
    null_pct = null_pct[null_pct > 0]
    plt.figure(figsize=(9, 5))
    if null_pct.empty:
        plt.text(0.5, 0.5, "No hay valores nulos", ha="center", va="center", fontsize=14)
        plt.axis("off")
    else:
        ax = sns.barplot(x=null_pct.values, y=null_pct.index, color="#4C72B0")
        ax.set(title="Porcentaje de valores nulos", xlabel="Porcentaje (%)", ylabel="Variable")
    save_figure("02_valores_nulos.png")

    long_numeric = df.melt(id_vars=[TARGET], value_vars=NUMERIC_FEATURES,
                           var_name="variable", value_name="valor")
    g = sns.displot(
        data=long_numeric, x="valor", hue=TARGET, col="variable", col_wrap=2,
        kind="hist", kde=True, element="step", common_norm=False,
        facet_kws={"sharex": False, "sharey": False}, height=4, aspect=1.25,
        palette="Set1"
    )
    g.set_titles("{col_name}")
    g.set_axis_labels("Valor", "Frecuencia")
    g.figure.suptitle("Distribuciones biométricas por especie", y=1.02)
    path = FIGURES_DIR / "03_histogramas_biometricos.png"
    g.figure.savefig(path, dpi=180, bbox_inches="tight")
    logger.info("Figura guardada: %s", path)
    if SHOW_PLOTS:
        plt.show()
        plt.draw()
    plt.close(g.figure)

    fig, axes = plt.subplots(2, 2, figsize=(14, 10))
    for ax, feature in zip(axes.ravel(), NUMERIC_FEATURES):
        sns.boxplot(data=df, x=TARGET, y=feature, hue=TARGET, legend=False, ax=ax, palette="Set2")
        ax.set_title(feature)
    fig.suptitle("Biometría por especie", fontsize=16)
    save_figure("04_boxplots_por_especie.png")

    corr = df[NUMERIC_FEATURES].corr()
    corr.to_csv(TABLES_DIR / "05_correlaciones_biometricas.csv", encoding="utf-8")
    plt.figure(figsize=(8, 6))
    sns.heatmap(corr, annot=True, fmt=".2f", cmap="coolwarm", vmin=-1, vmax=1, square=True)
    plt.title("Correlación entre variables biométricas")
    save_figure("05_matriz_correlacion.png")

    fig, axes = plt.subplots(1, 2, figsize=(14, 6))
    sns.scatterplot(data=df, x="bill_length_mm", y="bill_depth_mm", hue=TARGET,
                    style="sex", s=70, ax=axes[0], palette="Set1")
    axes[0].set_title("Longitud y profundidad del pico")
    sns.scatterplot(data=df, x="flipper_length_mm", y="body_mass_g", hue=TARGET,
                    style="sex", s=70, ax=axes[1], palette="Set1")
    axes[1].set_title("Longitud de aleta y masa corporal")
    save_figure("06_dispersion_biometrica.png")

    contingency = pd.crosstab(df["island"], df[TARGET])
    contingency.to_csv(TABLES_DIR / "06_species_por_island.csv", encoding="utf-8")
    contingency.plot(kind="bar", stacked=True, figsize=(10, 6), colormap="Set2")
    plt.title("Distribución de especies por isla")
    plt.xlabel("Isla")
    plt.ylabel("Número de pingüinos")
    plt.xticks(rotation=0)
    save_figure("07_especies_por_isla.png")

# ============================================================================
# 6. PCA EXPLORATORIO
# ============================================================================


def pca_analysis(df: pd.DataFrame) -> dict[str, Any]:
    section("5. PCA EXPLORATORIO SOBRE VARIABLES BIOMÉTRICAS")
    pipeline = Pipeline([
        ("imputer", SimpleImputer(strategy="median")),
        ("power", PowerTransformer(method="yeo-johnson", standardize=False)),
        ("scaler", StandardScaler()),
        ("pca", PCA()),
    ])
    scores = pipeline.fit_transform(df[NUMERIC_FEATURES])
    pca = pipeline.named_steps["pca"]
    explained = pca.explained_variance_ratio_
    cumulative = np.cumsum(explained)

    variance_df = pd.DataFrame({
        "componente": [f"PC{i+1}" for i in range(len(explained))],
        "varianza_explicada": explained,
        "varianza_acumulada": cumulative,
    })
    variance_df.to_csv(TABLES_DIR / "07_pca_varianza_explicada.csv", index=False)

    n80 = int(np.argmax(cumulative >= 0.80) + 1)
    n90 = int(np.argmax(cumulative >= 0.90) + 1)

    loadings = pd.DataFrame(
        pca.components_.T, index=NUMERIC_FEATURES,
        columns=[f"PC{i+1}" for i in range(len(NUMERIC_FEATURES))]
    )
    loadings.to_csv(TABLES_DIR / "08_pca_loadings.csv", encoding="utf-8")
    ((loadings[["PC1", "PC2"]] ** 2).sum(axis=1)).rename(
        "comunalidad_PC1_PC2"
    ).to_csv(TABLES_DIR / "09_pca_comunalidades_2pc.csv", encoding="utf-8")

    fig, ax1 = plt.subplots(figsize=(10, 6))
    x = np.arange(1, len(explained) + 1)
    ax1.bar(x, explained * 100, color="#4C72B0", alpha=0.8)
    ax1.set_xlabel("Componente principal")
    ax1.set_ylabel("Varianza explicada (%)", color="#4C72B0")
    ax1.set_xticks(x)
    ax2 = ax1.twinx()
    ax2.plot(x, cumulative * 100, marker="o", color="#C44E52")
    ax2.axhline(80, color="gray", linestyle="--")
    ax2.axhline(90, color="black", linestyle=":")
    ax2.set_ylabel("Varianza acumulada (%)", color="#C44E52")
    plt.title("PCA: varianza explicada y acumulada")
    save_figure("08_pca_scree_varianza.png")

    scores_df = pd.DataFrame(scores[:, :2], columns=["PC1", "PC2"], index=df.index)
    scores_df[TARGET] = df[TARGET].values
    scores_df["island"] = df["island"].values
    scores_df.to_csv(TABLES_DIR / "10_pca_scores_PC1_PC2.csv", index=False)
    plt.figure(figsize=(10, 7))
    sns.scatterplot(data=scores_df, x="PC1", y="PC2", hue=TARGET,
                    style="island", s=75, alpha=0.85, palette="Set1")
    plt.title("Plano PCA: PC1 frente a PC2")
    save_figure("09_pca_plano_PC1_PC2.png")

    plt.figure(figsize=(9, 5))
    sns.heatmap(loadings, annot=True, cmap="coolwarm", center=0, fmt=".2f")
    plt.title("Cargas de las variables en los componentes principales")
    save_figure("10_pca_loadings.png")

    return {
        "varianza_explicada": explained,
        "varianza_acumulada": cumulative,
        "componentes_80": n80,
        "componentes_90": n90,
        "loadings": loadings.to_dict(),
    }

# ============================================================================
# 7. PREPROCESAMIENTO Y MODELOS
# ============================================================================


def build_preprocessor() -> ColumnTransformer:
    numeric_pipeline = Pipeline([
        ("imputer", SimpleImputer(missing_values=np.nan, strategy="median")),
        ("power", PowerTransformer(method="yeo-johnson", standardize=False)),
        ("scaler", StandardScaler()),
    ])
    categorical_pipeline = Pipeline([
        ("imputer", SimpleImputer(missing_values=np.nan, strategy="most_frequent")),
        ("onehot", OneHotEncoder(handle_unknown="ignore", sparse_output=False)),
    ])
    return ColumnTransformer([
        ("num", numeric_pipeline, NUMERIC_FEATURES),
        ("cat", categorical_pipeline, CATEGORICAL_FEATURES),
    ], remainder="drop", verbose_feature_names_out=False)


def candidate_models() -> dict[str, Any]:
    return {
        "Regresion_logistica": LogisticRegression(
            max_iter=5000, class_weight="balanced", random_state=RANDOM_STATE
        ),
        "SVM_RBF": SVC(
            kernel="rbf", C=2.0, gamma="scale", class_weight="balanced",
            probability=True, random_state=RANDOM_STATE
        ),
        "Random_forest": RandomForestClassifier(
            n_estimators=500, min_samples_leaf=2, class_weight="balanced",
            random_state=RANDOM_STATE, n_jobs=-1
        ),
        "Extra_trees": ExtraTreesClassifier(
            n_estimators=500, min_samples_leaf=2, class_weight="balanced",
            random_state=RANDOM_STATE, n_jobs=-1
        ),
    }


def compare_models(X_train: pd.DataFrame, y_train: pd.Series) -> tuple[pd.DataFrame, str]:
    section("6. COMPARACIÓN DE MODELOS MEDIANTE VALIDACIÓN CRUZADA")
    cv = StratifiedKFold(n_splits=CV_FOLDS, shuffle=True, random_state=RANDOM_STATE)
    scoring = {"accuracy": "accuracy", "balanced_accuracy": "balanced_accuracy", "f1_macro": "f1_macro"}
    rows = []

    for name, estimator in candidate_models().items():
        logger.info("Evaluando modelo: %s", name)
        pipeline = Pipeline([
            ("preprocessor", build_preprocessor()),
            ("classifier", estimator),
        ])
        scores = cross_validate(
            pipeline, X_train, y_train, cv=cv, scoring=scoring,
            n_jobs=-1, return_train_score=False, error_score="raise"
        )
        row = {"modelo": name, "tiempo_ajuste_medio": scores["fit_time"].mean()}
        for metric in scoring:
            values = scores[f"test_{metric}"]
            row[f"{metric}_media"] = values.mean()
            row[f"{metric}_std"] = values.std(ddof=1)
        rows.append(row)
        logger.info("%s | F1 macro=%.4f +/- %.4f", name, row["f1_macro_media"], row["f1_macro_std"])

    results = pd.DataFrame(rows).sort_values(
        ["f1_macro_media", "balanced_accuracy_media"], ascending=False
    ).reset_index(drop=True)
    results.to_csv(TABLES_DIR / "11_comparacion_modelos_cv.csv", index=False)
    winner = str(results.loc[0, "modelo"])
    logger.info("Modelo ganador: %s", winner)

    plot_df = results.sort_values("f1_macro_media")
    plt.figure(figsize=(10, 6))
    plt.barh(plot_df["modelo"], plot_df["f1_macro_media"],
             xerr=plot_df["f1_macro_std"], color="#55A868", alpha=0.85, capsize=4)
    plt.xlim(0, 1.05)
    plt.xlabel("F1 macro medio")
    plt.ylabel("Modelo")
    plt.title("Comparación de modelos mediante validación cruzada")
    save_figure("11_comparacion_modelos_cv.png")
    return results, winner

# ============================================================================
# 8. ENTRENAMIENTO Y EVALUACIÓN FINAL
# ============================================================================


def train_and_evaluate(X_train, X_test, y_train, y_test, winner_name):
    section("7. ENTRENAMIENTO FINAL Y EVALUACIÓN SOBRE TEST")
    final_pipeline = Pipeline([
        ("preprocessor", build_preprocessor()),
        ("classifier", clone(candidate_models()[winner_name])),
    ])
    start = time.perf_counter()
    final_pipeline.fit(X_train, y_train)
    elapsed = time.perf_counter() - start
    predictions = final_pipeline.predict(X_test)

    metrics = {
        "modelo_ganador": winner_name,
        "accuracy_test": accuracy_score(y_test, predictions),
        "balanced_accuracy_test": balanced_accuracy_score(y_test, predictions),
        "f1_macro_test": f1_score(y_test, predictions, average="macro"),
        "f1_weighted_test": f1_score(y_test, predictions, average="weighted"),
        "tiempo_entrenamiento_segundos": elapsed,
    }
    logger.info("Métricas TEST: %s", {k: round(v, 4) if isinstance(v, float) else v for k, v in metrics.items()})

    pd.DataFrame(classification_report(
        y_test, predictions, output_dict=True, zero_division=0
    )).T.to_csv(TABLES_DIR / "12_informe_clasificacion_test.csv", encoding="utf-8")

    test_predictions = X_test.copy()
    test_predictions["species_real"] = y_test.to_numpy()
    test_predictions["species_predicha"] = predictions
    test_predictions["acierto"] = test_predictions["species_real"] == test_predictions["species_predicha"]
    if hasattr(final_pipeline, "predict_proba"):
        probabilities = final_pipeline.predict_proba(X_test)
        classes = final_pipeline.named_steps["classifier"].classes_
        for idx, class_name in enumerate(classes):
            test_predictions[f"prob_{class_name}"] = probabilities[:, idx]
        test_predictions["confianza_maxima"] = probabilities.max(axis=1)
    test_predictions.to_csv(TABLES_DIR / "13_predicciones_test.csv", index=False, encoding="utf-8")

    fig, ax = plt.subplots(figsize=(8, 7))
    ConfusionMatrixDisplay.from_predictions(y_test, predictions, cmap="Blues", values_format="d", ax=ax)
    ax.set_title(f"Matriz de confusión: {winner_name}")
    save_figure("12_matriz_confusion_test.png")

    fig, ax = plt.subplots(figsize=(8, 7))
    ConfusionMatrixDisplay.from_predictions(
        y_test, predictions, normalize="true", cmap="Greens", values_format=".2f", ax=ax
    )
    ax.set_title(f"Matriz de confusión normalizada: {winner_name}")
    save_figure("13_matriz_confusion_normalizada.png")

    model_path = MODELS_DIR / "h5_penguins_modelo_ganador.joblib"
    joblib.dump(final_pipeline, model_path)
    logger.info("Pipeline guardado: %s", model_path)
    return final_pipeline, metrics


def explain_model(model: Pipeline, X_test: pd.DataFrame, y_test: pd.Series) -> pd.DataFrame:
    section("8. IMPORTANCIA DE VARIABLES")
    result = permutation_importance(
        model, X_test, y_test, scoring="f1_macro", n_repeats=30,
        random_state=RANDOM_STATE, n_jobs=-1
    )
    importance = pd.DataFrame({
        "variable": X_test.columns,
        "importancia_media": result.importances_mean,
        "importancia_std": result.importances_std,
    }).sort_values("importancia_media", ascending=False)
    importance.to_csv(TABLES_DIR / "14_importancia_permutacion.csv", index=False)

    plot_df = importance.sort_values("importancia_media")
    plt.figure(figsize=(10, 6))
    plt.barh(plot_df["variable"], plot_df["importancia_media"],
             xerr=plot_df["importancia_std"], color="#C44E52", alpha=0.85, capsize=4)
    plt.xlabel("Descenso medio de F1 macro al permutar")
    plt.title("Importancia de variables por permutación")
    save_figure("14_importancia_variables.png")
    return importance


def plot_learning_curve(model: Pipeline, X: pd.DataFrame, y: pd.Series) -> None:
    section("9. CURVA DE APRENDIZAJE")
    cv = StratifiedKFold(n_splits=CV_FOLDS, shuffle=True, random_state=RANDOM_STATE)
    sizes, train_scores, validation_scores = learning_curve(
        model, X, y, train_sizes=np.linspace(0.25, 1.0, 6), cv=cv,
        scoring="f1_macro", n_jobs=-1, shuffle=True, random_state=RANDOM_STATE
    )
    curve_df = pd.DataFrame({
        "n_entrenamiento": sizes,
        "f1_train_media": train_scores.mean(axis=1),
        "f1_train_std": train_scores.std(axis=1),
        "f1_validacion_media": validation_scores.mean(axis=1),
        "f1_validacion_std": validation_scores.std(axis=1),
    })
    curve_df.to_csv(TABLES_DIR / "15_curva_aprendizaje.csv", index=False)

    plt.figure(figsize=(10, 6))
    plt.plot(sizes, curve_df["f1_train_media"], marker="o", label="Entrenamiento")
    plt.fill_between(sizes, curve_df["f1_train_media"] - curve_df["f1_train_std"],
                     curve_df["f1_train_media"] + curve_df["f1_train_std"], alpha=0.15)
    plt.plot(sizes, curve_df["f1_validacion_media"], marker="o", label="Validación")
    plt.fill_between(sizes, curve_df["f1_validacion_media"] - curve_df["f1_validacion_std"],
                     curve_df["f1_validacion_media"] + curve_df["f1_validacion_std"], alpha=0.15)
    plt.ylim(0, 1.05)
    plt.xlabel("Número de observaciones de entrenamiento")
    plt.ylabel("F1 macro")
    plt.title("Curva de aprendizaje del modelo ganador")
    plt.legend()
    save_figure("15_curva_aprendizaje.png")

# ============================================================================
# 9.2 VALIDACIÓN VISUAL DETALLADA
# ============================================================================


def validate_model_visually(final_model, X_test, y_test, winner) -> dict[str, Any]:
    section("9.2 VALIDACIÓN VISUAL DETALLADA DEL MODELO FINAL")
    y_pred = final_model.predict(X_test)
    classes = final_model.named_steps["classifier"].classes_

    validacion = X_test.copy()
    validacion["species_real"] = y_test.to_numpy()
    validacion["species_predicha"] = y_pred
    validacion["acierto"] = validacion["species_real"] == validacion["species_predicha"]

    aciertos = int(validacion["acierto"].sum())
    errores = int((~validacion["acierto"]).sum())
    logger.info("Aciertos: %d/%d | Errores: %d/%d", aciertos, len(validacion), errores, len(validacion))

    if not hasattr(final_model, "predict_proba"):
        validacion.to_csv(TABLES_DIR / "17_validacion_visual_predicciones_test.csv", index=False)
        return {"modelo": winner, "aciertos": aciertos, "errores": errores, "probabilidades": False}

    probabilities = final_model.predict_proba(X_test)
    for idx, class_name in enumerate(classes):
        validacion[f"prob_{class_name}"] = probabilities[:, idx]

    ordered = np.sort(probabilities, axis=1)
    validacion["confianza"] = probabilities.max(axis=1)
    validacion["segunda_probabilidad"] = ordered[:, -2]
    validacion["margen_decision"] = validacion["confianza"] - validacion["segunda_probabilidad"]
    validacion["nivel_confianza"] = pd.cut(
        validacion["confianza"], bins=[0, 0.50, 0.80, 1.0],
        labels=["BAJA", "MEDIA", "ALTA"], include_lowest=True
    )
    validacion.to_csv(TABLES_DIR / "17_validacion_visual_predicciones_test.csv", index=False, encoding="utf-8")

    plt.figure(figsize=(10, 6))
    sns.histplot(data=validacion, x="confianza", hue="acierto", bins=15, multiple="layer", alpha=0.55)
    plt.axvline(0.50, color="orange", linestyle="--", label="50 %")
    plt.axvline(0.80, color="green", linestyle="--", label="80 %")
    plt.xlim(0, 1)
    plt.title("Confianza: predicciones correctas e incorrectas")
    plt.legend()
    save_figure("16_confianza_predicciones_test.png")

    plt.figure(figsize=(10, 6))
    sns.boxplot(data=validacion, x="species_real", y="confianza",
                hue="species_real", legend=False, palette="Set2")
    plt.axhline(0.80, color="green", linestyle="--")
    plt.ylim(0, 1.05)
    plt.title("Distribución de confianza por especie real")
    save_figure("17_confianza_por_especie.png")

    plt.figure(figsize=(10, 6))
    sns.histplot(data=validacion, x="margen_decision", hue="acierto",
                 bins=15, multiple="layer", alpha=0.55)
    plt.axvline(0.10, color="orange", linestyle="--", label="Margen 0,10")
    plt.axvline(0.30, color="green", linestyle="--", label="Margen 0,30")
    plt.xlim(0, 1)
    plt.title("Margen de decisión del clasificador")
    plt.legend()
    save_figure("18_margen_decision.png")

    prob_columns = [f"prob_{class_name}" for class_name in classes]
    mean_probabilities = validacion.groupby("species_real", observed=True)[prob_columns].mean()
    mean_probabilities.columns = [column.removeprefix("prob_") for column in mean_probabilities.columns]
    mean_probabilities.to_csv(TABLES_DIR / "18_probabilidades_medias_por_especie.csv")
    plt.figure(figsize=(9, 7))
    sns.heatmap(mean_probabilities, annot=True, fmt=".3f", cmap="Blues", vmin=0, vmax=1)
    plt.xlabel("Probabilidad asignada a")
    plt.ylabel("Especie real")
    plt.title("Probabilidad media asignada según especie real")
    save_figure("19_probabilidades_por_especie.png")

    errors_df = validacion.loc[~validacion["acierto"]].copy().sort_values("confianza", ascending=False)
    errors_df.to_csv(TABLES_DIR / "19_errores_clasificacion.csv", index=False, encoding="utf-8")
    if not errors_df.empty:
        crossed = pd.crosstab(errors_df["species_real"], errors_df["species_predicha"])
        plt.figure(figsize=(8, 6))
        sns.heatmap(crossed, annot=True, fmt="d", cmap="Reds", cbar=False)
        plt.xlabel("Especie predicha")
        plt.ylabel("Especie real")
        plt.title("Errores del clasificador")
        save_figure("20_errores_clasificacion.png")
    else:
        logger.info("No se genera el gráfico 20 porque no existen errores en TEST.")

    confidence_errors = None if errors_df.empty else float(errors_df["confianza"].mean())
    return {
        "modelo": winner,
        "observaciones_test": len(validacion),
        "aciertos": aciertos,
        "errores": errores,
        "accuracy": aciertos / len(validacion),
        "probabilidades": True,
        "confianza_media_global": float(validacion["confianza"].mean()),
        "confianza_media_aciertos": float(validacion.loc[validacion["acierto"], "confianza"].mean()),
        "confianza_media_errores": confidence_errors,
        "margen_decision_medio": float(validacion["margen_decision"].mean()),
    }

# ============================================================================
# 10. PREDICCIÓN DE NUEVOS DATOS
# ============================================================================


def predict_new_penguin(model: Pipeline, *, bill_length_mm: float,
                        bill_depth_mm: float, flipper_length_mm: float,
                        body_mass_g: float, island: str, sex: str) -> dict[str, Any]:
    new_data = pd.DataFrame([{
        "bill_length_mm": bill_length_mm,
        "bill_depth_mm": bill_depth_mm,
        "flipper_length_mm": flipper_length_mm,
        "body_mass_g": body_mass_g,
        "island": island,
        "sex": sex.lower() if isinstance(sex, str) else sex,
    }])
    prediction = str(model.predict(new_data)[0])
    result = {"entrada": new_data.iloc[0].to_dict(), "species_predicha": prediction}
    if hasattr(model, "predict_proba"):
        probabilities = model.predict_proba(new_data)[0]
        classes = model.named_steps["classifier"].classes_
        result["probabilidades"] = {str(c): float(p) for c, p in zip(classes, probabilities)}
        result["confianza_maxima"] = float(probabilities.max())
    return result

# ============================================================================
# 11. PROGRAMA PRINCIPAL
# ============================================================================


def main() -> None:
    start_total = time.perf_counter()
    section("H5 - PALMER PENGUINS: PCA, CLASIFICACIÓN Y VISUALIZACIÓN")
    logger.info("Raíz del proyecto: %s", PROJECT_ROOT)
    logger.info("Directorio de salida: %s", OUTPUT_DIR)
    logger.info("Mostrar gráficos en Spyder: %s", SHOW_PLOTS)

    summary: dict[str, Any] = {
        "run_id": RUN_ID,
        "inicio": datetime.now().isoformat(timespec="seconds"),
        "configuracion": {
            "random_state": RANDOM_STATE,
            "test_size": TEST_SIZE,
            "cv_folds": CV_FOLDS,
            "target": TARGET,
            "show_plots": SHOW_PLOTS,
        },
    }

    try:
        df_raw = load_penguins()
        summary["auditoria"] = audit_dataframe(df_raw)
        df = clean_dataframe(df_raw)
        summary["filas_limpias"] = len(df)

        exploratory_visualizations(df)
        summary["pca"] = pca_analysis(df)

        X = df[MODEL_FEATURES].copy()
        y = df[TARGET].copy()

        # Segunda barrera defensiva: no dejamos pd.NA entrar en scikit-learn.
        for column in CATEGORICAL_FEATURES:
            X[column] = X[column].astype(object)
            X.loc[X[column].isna(), column] = np.nan

        section("PREPARACIÓN DE TRAIN Y TEST")
        X_train, X_test, y_train, y_test = train_test_split(
            X, y, test_size=TEST_SIZE, stratify=y, random_state=RANDOM_STATE
        )
        logger.info("TRAIN: %d | TEST: %d", len(X_train), len(X_test))

        pd.DataFrame({
            "train": y_train.value_counts(),
            "test": y_test.value_counts(),
        }).fillna(0).astype(int).to_csv(
            TABLES_DIR / "16_distribucion_train_test.csv", encoding="utf-8"
        )

        cv_results, winner = compare_models(X_train, y_train)
        summary["comparacion_modelos"] = cv_results.to_dict(orient="records")

        final_model, metrics = train_and_evaluate(
            X_train, X_test, y_train, y_test, winner
        )
        summary["metricas_test"] = metrics

        importance = explain_model(final_model, X_test, y_test)
        summary["importancia_variables"] = importance.to_dict(orient="records")

        plot_learning_curve(final_model, X, y)

        summary["validacion_visual"] = validate_model_visually(
            final_model, X_test, y_test, winner
        )

        example_prediction = predict_new_penguin(
            final_model,
            bill_length_mm=46.5,
            bill_depth_mm=14.5,
            flipper_length_mm=215,
            body_mass_g=5000,
            island="Biscoe",
            sex="male",
        )
        summary["prediccion_ejemplo"] = example_prediction
        with open(OUTPUT_DIR / "prediccion_ejemplo.json", "w", encoding="utf-8") as file:
            json.dump(to_builtin(example_prediction), file, ensure_ascii=False, indent=2)

        elapsed_total = time.perf_counter() - start_total
        summary.update({
            "duracion_total_segundos": elapsed_total,
            "fin": datetime.now().isoformat(timespec="seconds"),
            "estado": "OK",
        })
        with open(OUTPUT_DIR / "resumen_ejecucion.json", "w", encoding="utf-8") as file:
            json.dump(to_builtin(summary), file, ensure_ascii=False, indent=2)

        conclusions = [
            "H5 PALMER PENGUINS - CONCLUSIONES AUTOMÁTICAS",
            "=" * 52,
            f"Observaciones analizadas: {len(df)}",
            f"Modelo seleccionado por CV: {winner}",
            f"F1 macro en TEST: {metrics['f1_macro_test']:.4f}",
            f"Exactitud balanceada en TEST: {metrics['balanced_accuracy_test']:.4f}",
            f"Componentes PCA para >=80%: {summary['pca']['componentes_80']}",
            f"Componentes PCA para >=90%: {summary['pca']['componentes_90']}",
            "",
            "- PCA describe la estructura de X.",
            "- El modelo se selecciona mediante CV exclusivamente sobre TRAIN.",
            "- TEST permanece reservado para la evaluación final.",
            "- Imputación, transformación y codificación viven dentro del pipeline.",
        ]
        (OUTPUT_DIR / "conclusiones.txt").write_text("\n".join(conclusions), encoding="utf-8")

        section("RESULTADO FINAL")
        logger.info("Ejecución completada en %.2f segundos", elapsed_total)
        logger.info("Modelo ganador: %s", winner)
        logger.info("F1 macro TEST: %.4f", metrics["f1_macro_test"])
        logger.info("Salidas: %s", OUTPUT_DIR)

    except Exception as exc:
        logger.exception("La ejecución ha fallado: %s", exc)
        summary.update({
            "estado": "ERROR",
            "error": str(exc),
            "fin": datetime.now().isoformat(timespec="seconds"),
        })
        with open(OUTPUT_DIR / f"resumen_error_{RUN_ID}.json", "w", encoding="utf-8") as file:
            json.dump(to_builtin(summary), file, ensure_ascii=False, indent=2)
        raise


if __name__ == "__main__":
    main()