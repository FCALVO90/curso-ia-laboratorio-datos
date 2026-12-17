# =============================================================================
# H5 - WINE: PCA Y CLASIFICACION BINARIA RED / WHITE
# =============================================================================
# Objetivo:
#   Predecir tipo_vino (red/white) usando 11 parámetros fisicoquímicos.
#
# Principios metodológicos:
#   1) wine_id y quality NO participan como predictores.
#   2) Los duplicados fisicoquímicos se mantienen en el mismo grupo para evitar
#      que una copia caiga en TRAIN y otra en TEST.
#   3) Escaladores, PCA y modelos se ajustan solo con TRAIN.
#   4) La selección se realiza mediante CV agrupada dentro de TRAIN.
#   5) TEST se abre una única vez, después de elegir el modelo ganador.
#
# Salidas:
#   salidas/wine/python/{tablas,figuras,modelos,logs}
# =============================================================================

import hashlib
import os
import sys
import time
import warnings
from pathlib import Path

import joblib
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import seaborn as sns
from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL
from sklearn.base import clone
from sklearn.decomposition import PCA
from sklearn.ensemble import ExtraTreesClassifier, RandomForestClassifier
from sklearn.inspection import permutation_importance
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (
    ConfusionMatrixDisplay, accuracy_score, balanced_accuracy_score,
    classification_report, confusion_matrix, f1_score, precision_score,
    recall_score, roc_auc_score, RocCurveDisplay,
)
from sklearn.model_selection import StratifiedGroupKFold, cross_validate
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler
from sklearn.svm import SVC

warnings.filterwarnings("ignore", category=FutureWarning)

# =============================================================================
# 0. CONFIGURACION GENERAL
# =============================================================================
RANDOM_STATE = 42
TARGET = "tipo_vino"
CLASES = ["red", "white"]
FEATURES = [
    "fixed_acidity", "volatile_acidity", "citric_acid", "residual_sugar",
    "chlorides", "free_sulfur_dioxide", "total_sulfur_dioxide", "density",
    "ph", "sulphates", "alcohol",
]
BASE_SALIDAS = Path("salidas/wine/python")
DIR_TABLAS = BASE_SALIDAS / "tablas"
DIR_FIGURAS = BASE_SALIDAS / "figuras"
DIR_MODELOS = BASE_SALIDAS / "modelos"
DIR_LOGS = BASE_SALIDAS / "logs"
for carpeta in (DIR_TABLAS, DIR_FIGURAS, DIR_MODELOS, DIR_LOGS):
    carpeta.mkdir(parents=True, exist_ok=True)

# =============================================================================
# 1. FUNCIONES AUXILIARES
# =============================================================================
def titulo(texto):
    """Imprime una cabecera legible para seguir el flujo del programa."""
    print("\n" + "=" * 78)
    print(texto)
    print("=" * 78)


def variable_entorno(nombre):
    """Lee una variable obligatoria sin mostrar secretos por pantalla."""
    valor = os.getenv(nombre)
    if valor is None or not valor.strip():
        raise RuntimeError(f"Falta la variable de entorno obligatoria: {nombre}")
    return valor


def distribucion_clases(serie, nombre):
    """Devuelve e imprime recuento y porcentaje de cada clase."""
    tabla = pd.DataFrame({
        "n": serie.value_counts(),
        "porcentaje": serie.value_counts(normalize=True).mul(100),
    })
    print(f"\nDistribución de clases - {nombre}:")
    print(tabla.round(2).to_string())
    return tabla


def crear_huella(fila):
    """Crea un identificador estable para cada vector fisicoquímico."""
    cadena = "|".join(format(float(valor), ".17g") for valor in fila)
    return hashlib.sha256(cadena.encode("utf-8")).hexdigest()


def guardar_csv(df, nombre, index=False):
    """Guarda una tabla y confirma la ruta generada."""
    ruta = DIR_TABLAS / nombre
    df.to_csv(ruta, index=index, encoding="utf-8")
    print(f"[GUARDADO] {ruta}")
    return ruta


def guardar_figura(nombre):
    """Aplica ajuste, guarda la figura actual y libera memoria."""
    ruta = DIR_FIGURAS / nombre
    plt.tight_layout()
    plt.savefig(ruta, dpi=160, bbox_inches="tight")
    plt.show()
    plt.close()
    print(f"[GUARDADO] {ruta}")
    return ruta


def probabilidad_white(modelo, X_datos):
    """Obtiene P(white) respetando el orden real de classes_."""
    clases_modelo = list(modelo.classes_)
    return modelo.predict_proba(X_datos)[:, clases_modelo.index("white")]


def metricas_binarias(y_real, y_pred, proba_white):
    """Calcula métricas globales; white se usa solo como clase positiva del AUC."""
    y_binaria = (pd.Series(y_real).to_numpy() == "white").astype(int)
    return {
        "accuracy": accuracy_score(y_real, y_pred),
        "balanced_accuracy": balanced_accuracy_score(y_real, y_pred),
        "precision_macro": precision_score(y_real, y_pred, average="macro", zero_division=0),
        "recall_macro": recall_score(y_real, y_pred, average="macro", zero_division=0),
        "f1_macro": f1_score(y_real, y_pred, average="macro"),
        "roc_auc_white": roc_auc_score(y_binaria, proba_white),
    }


# =============================================================================
# 2. ARRANQUE, CREDENCIALES Y CONEXION
# =============================================================================
inicio_total = time.perf_counter()
titulo("H5 WINE - PCA + CLASIFICACION RED / WHITE")
print(f"Python             : {sys.version.split()[0]}")
print(f"pandas             : {pd.__version__}")
print(f"NumPy              : {np.__version__}")
print(f"Random state       : {RANDOM_STATE}")
print(f"Target             : {TARGET}")
print(f"N.º de predictores : {len(FEATURES)}")
print(f"Directorio salidas : {BASE_SALIDAS}")

titulo("1. COMPROBACION DE CREDENCIALES POSTGRESQL")
PGHOST, PGPORT = variable_entorno("PGHOST"), variable_entorno("PGPORT")
PGDATABASE, PGUSER = variable_entorno("PGDATABASE"), variable_entorno("PGUSER")
PGPASSWORD = variable_entorno("PGPASSWORD")
print(f"PGHOST={PGHOST} | PGPORT={PGPORT} | PGDATABASE={PGDATABASE} | PGUSER={PGUSER}")
print("PGPASSWORD=********")

url = URL.create("postgresql+psycopg2", username=PGUSER, password=PGPASSWORD,
                 host=PGHOST, port=int(PGPORT), database=PGDATABASE)
engine = create_engine(url, pool_pre_ping=True)

try:
    with engine.connect() as conexion:
        bd, usuario = conexion.execute(text("SELECT current_database(), current_user")).one()
    print(f"[OK] Conexión correcta: base={bd} | usuario={usuario}")
except Exception as error:
    engine.dispose()
    raise RuntimeError(f"No se pudo conectar con PostgreSQL: {error}") from error

# =============================================================================
# 3. EXTRACCION, AUDITORIA Y VALIDACIONES
# =============================================================================
titulo("2. EXTRACCION DE wine.mediciones")
consulta = f"""
SELECT wine_id, {TARGET}, {', '.join(FEATURES)}, quality
FROM wine.mediciones
ORDER BY wine_id;
"""
try:
    df = pd.read_sql_query(consulta, engine)
finally:
    engine.dispose()
print(f"Filas cargadas: {len(df):,} | Columnas: {df.shape[1]}")


titulo("3. AUDITORIA GENERAL")
print("\nColumnas y tipos:\n", df.dtypes.to_string(), sep="")
print("\nNulos por columna:\n", df.isna().sum().to_string(), sep="")
distribucion_clases(df[TARGET], "DATASET COMPLETO")

faltantes = set(FEATURES + [TARGET]) - set(df.columns)
if faltantes:
    raise RuntimeError(f"Faltan columnas obligatorias: {sorted(faltantes)}")
if df[FEATURES + [TARGET]].isna().any().any():
    raise RuntimeError("Hay valores NULL en predictores o target.")
if set(df[TARGET].unique()) != set(CLASES):
    raise RuntimeError(f"Clases inesperadas: {sorted(df[TARGET].unique())}")
print("[OK] Columnas, nulos y clases validados.")

# wine_id es un identificador y quality se reserva para un experimento posterior.
X, y = df[FEATURES].copy(), df[TARGET].copy()
print(f"X={X.shape} | y={y.shape}")
print("Predictores:", ", ".join(FEATURES))
print("Excluidas: wine_id (ID), quality (análisis posterior), tipo_vino (target).")

# =============================================================================
# 4. DUPLICADOS Y PARTICION ANTI-FUGA
# =============================================================================
titulo("4. DUPLICADOS Y GRUPOS ANTI-FUGA")
groups = X.apply(crear_huella, axis=1)
print(f"Filas en grupos duplicados : {int(X.duplicated(keep=False).sum()):,}")
print(f"Combinaciones únicas       : {groups.nunique():,}")
print(f"Repeticiones adicionales   : {len(groups) - groups.nunique():,}")

control = pd.DataFrame({"group_id": groups, TARGET: y})
conflictivos = control.groupby("group_id")[TARGET].nunique()
conflictivos = conflictivos[conflictivos > 1]
print(f"Grupos con etiquetas contradictorias: {len(conflictivos)}")
if len(conflictivos):
    print("[AVISO] Esos casos se conservan, pero cada grupo permanecerá unido.")

# El primer fold actúa como TEST (~20 %); el resto se reserva para TRAIN.
sgkf_test = StratifiedGroupKFold(n_splits=5, shuffle=True, random_state=RANDOM_STATE)
train_idx, test_idx = next(sgkf_test.split(X, y, groups))
X_train, X_test = X.iloc[train_idx].copy(), X.iloc[test_idx].copy()
y_train, y_test = y.iloc[train_idx].copy(), y.iloc[test_idx].copy()
groups_train, groups_test = groups.iloc[train_idx].copy(), groups.iloc[test_idx].copy()

interseccion = set(groups_train).intersection(groups_test)
if interseccion:
    raise RuntimeError(f"Fuga detectada: {len(interseccion)} grupos compartidos.")
print(f"TRAIN={len(X_train):,} | TEST={len(X_test):,} ({100*len(X_test)/len(X):.2f} %)")
distribucion_clases(y_train, "TRAIN")
distribucion_clases(y_test, "TEST")
print("[OK] TRAIN y TEST no comparten vectores fisicoquímicos idénticos.")

# =============================================================================
# 5. EDA: DESCRIPTIVOS, ASIMETRIA, OUTLIERS Y MEDIAS POR CLASE
# =============================================================================
titulo("5. EDA SOBRE TRAIN")
descriptivos = X_train.describe().T
descriptivos["rango"] = descriptivos["max"] - descriptivos["min"]
descriptivos["iqr"] = descriptivos["75%"] - descriptivos["25%"]
print("\nEstadística descriptiva:\n", descriptivos.round(4).to_string(), sep="")

aisim = X_train.skew().sort_values(key=lambda s: s.abs(), ascending=False)
print("\nAsimetría:")
for variable, valor in aisim.items():
    nivel = "baja" if abs(valor) < .5 else "moderada" if abs(valor) < 1 else "alta"
    print(f"  {variable:<25} {valor:>9.4f}  ({nivel})")

filas_outliers = []
for variable in FEATURES:
    q1, q3 = X_train[variable].quantile([.25, .75])
    iqr = q3 - q1
    li, ls = q1 - 1.5 * iqr, q3 + 1.5 * iqr
    n = int(((X_train[variable] < li) | (X_train[variable] > ls)).sum())
    filas_outliers.append([variable, n, 100*n/len(X_train), li, ls])
outliers = pd.DataFrame(filas_outliers, columns=["variable", "n_outliers", "porcentaje", "limite_inferior", "limite_superior"])
outliers = outliers.sort_values("porcentaje", ascending=False)
print("\nOutliers exploratorios por IQR (no se eliminan):\n", outliers.round(4).to_string(index=False), sep="")

train_eda = X_train.copy()
train_eda[TARGET] = y_train.to_numpy()
medias_tipo = train_eda.groupby(TARGET)[FEATURES].mean().T
print("\nMedias RED vs WHITE:\n", medias_tipo.round(4).to_string(), sep="")

guardar_csv(descriptivos.reset_index(names="variable"), "h5_wine_descriptivos_train.csv")
guardar_csv(outliers, "h5_wine_outliers_iqr_train.csv")
guardar_csv(medias_tipo.reset_index(names="variable"), "h5_wine_medias_por_tipo_train.csv")

# =============================================================================
# 6. ESCALADO Y PCA EXPLORATORIO
# =============================================================================
titulo("6. ESCALADO Y PCA EXPLORATORIO")
# Se ajustan solo con TRAIN. TEST se transforma sin aportar información al fit.
scaler_pca = StandardScaler()
X_train_scaled = scaler_pca.fit_transform(X_train)
X_test_scaled = scaler_pca.transform(X_test)
pca = PCA().fit(X_train_scaled)
X_train_pca = pca.transform(X_train_scaled)
X_test_pca = pca.transform(X_test_scaled)
print("[OK] StandardScaler y PCA ajustados exclusivamente con TRAIN.")
print(f"Media escalada máxima (abs): {np.abs(X_train_scaled.mean(axis=0)).max():.8f}")
print(f"STD escalada min/max       : {X_train_scaled.std(axis=0).min():.6f} / {X_train_scaled.std(axis=0).max():.6f}")

varianza = pca.explained_variance_ratio_
acumulada = np.cumsum(varianza)
tabla_varianza = pd.DataFrame({
    "componente": [f"PC{i}" for i in range(1, len(varianza)+1)],
    "varianza_explicada_pct": varianza*100,
    "varianza_acumulada_pct": acumulada*100,
})
print("\nVarianza explicada:\n", tabla_varianza.round(4).to_string(index=False), sep="")
for umbral in (.80, .90, .95, .99):
    print(f"{umbral:>5.0%} de varianza -> {np.argmax(acumulada >= umbral)+1} componentes")

columnas_pc = [f"PC{i}" for i in range(1, 6)]
loadings = pd.DataFrame(pca.components_[:5].T, index=FEATURES, columns=columnas_pc)
print("\nLoadings de las cinco primeras componentes:\n", loadings.round(4).to_string(), sep="")
for pc in columnas_pc:
    ranking = loadings[pc].abs().sort_values(ascending=False).head(5)
    print(f"\n{pc}, variables dominantes:")
    for variable in ranking.index:
        print(f"  {variable:<25} {loadings.loc[variable, pc]:>9.4f}")

pca_train_df = pd.DataFrame(X_train_pca, columns=[f"PC{i}" for i in range(1, 12)], index=X_train.index)
pca_train_df[TARGET] = y_train.to_numpy()
centroides = pca_train_df.groupby(TARGET).mean()
distancia = np.linalg.norm(centroides.loc["red", ["PC1", "PC2"]] - centroides.loc["white", ["PC1", "PC2"]])
print("\nCentroides PCA:\n", centroides[["PC1", "PC2", "PC3"]].round(4).to_string(), sep="")
print(f"Distancia RED/WHITE en PC1-PC2: {distancia:.4f}")
print(f"PC1={varianza[0]*100:.2f}% | PC1+PC2={acumulada[1]*100:.2f}% | 95% con {np.argmax(acumulada >= .95)+1} PCs")

guardar_csv(tabla_varianza, "h5_wine_pca_varianza.csv")
guardar_csv(loadings.reset_index(names="variable"), "h5_wine_pca_loadings.csv")

# Gráficos docentes del PCA.
plt.figure(figsize=(9, 5))
plt.plot(range(1, 12), acumulada*100, marker="o")
plt.axhline(90, color="tab:orange", linestyle="--", label="90 %")
plt.axhline(95, color="tab:red", linestyle="--", label="95 %")
plt.xlabel("Número de componentes")
plt.ylabel("Varianza acumulada (%)")
plt.title("Wine: varianza acumulada del PCA")
plt.xticks(range(1, 12)); plt.legend(); plt.grid(alpha=.25)
guardar_figura("h5_wine_pca_varianza_acumulada.png")

muestra_pca = pca_train_df.sample(min(3000, len(pca_train_df)), random_state=RANDOM_STATE)
plt.figure(figsize=(8, 6))
sns.scatterplot(data=muestra_pca, x="PC1", y="PC2", hue=TARGET, hue_order=CLASES, alpha=.55, s=28)
plt.title("Wine: TRAIN proyectado en PC1 y PC2")
guardar_figura("h5_wine_pca_pc1_pc2.png")

# =============================================================================
# 7. FASE 3: MODELOS CANDIDATOS Y VALIDACION CRUZADA AGRUPADA
# =============================================================================
titulo("7. FASE 3 - COMPARACION DE CLASIFICADORES EN TRAIN")
print("Criterio principal: F1 macro. También se revisan balanced accuracy y ROC-AUC.")
print("CV: 5 folds estratificados por clase y separados por huella fisicoquímica.")
print("El TEST sigue cerrado durante toda esta comparación.\n")

# Los modelos lineales/SVM escalan dentro del Pipeline de cada fold, evitando fuga.
# Los árboles trabajan con variables originales. El modelo PCA permite comprobar,
# empíricamente, si reducir al 95 % de varianza mejora o empeora la clasificación.
modelos = {
    "logistic_scaled": Pipeline([
        ("scaler", StandardScaler()),
        ("model", LogisticRegression(max_iter=4000, class_weight="balanced", random_state=RANDOM_STATE)),
    ]),
    "logistic_pca95": Pipeline([
        ("scaler", StandardScaler()),
        ("pca", PCA(n_components=.95)),
        ("model", LogisticRegression(max_iter=4000, class_weight="balanced", random_state=RANDOM_STATE)),
    ]),
    "svm_rbf_scaled": Pipeline([
        ("scaler", StandardScaler()),
        ("model", SVC(C=3.0, kernel="rbf", gamma="scale", probability=True,
                      class_weight="balanced", random_state=RANDOM_STATE)),
    ]),
    "random_forest": RandomForestClassifier(
        n_estimators=500, min_samples_leaf=1, class_weight="balanced_subsample",
        random_state=RANDOM_STATE, n_jobs=-1,
    ),
    "extra_trees": ExtraTreesClassifier(
        n_estimators=500, min_samples_leaf=1, class_weight="balanced",
        random_state=RANDOM_STATE, n_jobs=-1,
    ),
}

cv = StratifiedGroupKFold(n_splits=5, shuffle=True, random_state=RANDOM_STATE)
scoring = {
    "f1_macro": "f1_macro",
    "balanced_accuracy": "balanced_accuracy",
    "roc_auc": "roc_auc",
    "accuracy": "accuracy",
}
resultados_cv = []

for nombre, modelo in modelos.items():
    print(f"[CV] Entrenando y validando: {nombre}")
    t0 = time.perf_counter()
    resultado = cross_validate(
        modelo, X_train, y_train, groups=groups_train, cv=cv, scoring=scoring,
        n_jobs=-1, return_train_score=False, error_score="raise",
    )
    fila = {"modelo": nombre, "tiempo_s": time.perf_counter()-t0}
    for metrica in scoring:
        valores = resultado[f"test_{metrica}"]
        fila[f"{metrica}_media"] = valores.mean()
        fila[f"{metrica}_std"] = valores.std()
    resultados_cv.append(fila)
    print(f"     F1 macro={fila['f1_macro_media']:.4f} ± {fila['f1_macro_std']:.4f} | "
          f"BalAcc={fila['balanced_accuracy_media']:.4f} | AUC={fila['roc_auc_media']:.4f} | "
          f"tiempo={fila['tiempo_s']:.1f}s")

ranking_cv = pd.DataFrame(resultados_cv).sort_values(
    ["f1_macro_media", "balanced_accuracy_media", "roc_auc_media"], ascending=False
).reset_index(drop=True)
ranking_cv.insert(0, "ranking", np.arange(1, len(ranking_cv)+1))
print("\nRANKING CV SOBRE TRAIN:\n", ranking_cv.round(5).to_string(index=False), sep="")
guardar_csv(ranking_cv, "h5_wine_ranking_modelos_cv.csv")

nombre_ganador = ranking_cv.loc[0, "modelo"]
modelo_ganador = clone(modelos[nombre_ganador])
print(f"\n[GANADOR CV] {nombre_ganador}")
print("Motivo: mayor F1 macro medio; desempate por balanced accuracy y ROC-AUC.")

# =============================================================================
# 8. ENTRENAMIENTO FINAL Y APERTURA UNICA DE TEST
# =============================================================================
titulo("8. ENTRENAMIENTO FINAL Y EVALUACION EN TEST")
print(f"Ajustando {nombre_ganador} con TODO TRAIN...")
modelo_ganador.fit(X_train, y_train)
print("[OK] Modelo ajustado. Se abre TEST una única vez para evaluación final.")

y_pred = modelo_ganador.predict(X_test)
proba_white = probabilidad_white(modelo_ganador, X_test)
metricas_test = metricas_binarias(y_test, y_pred, proba_white)
for nombre, valor in metricas_test.items():
    print(f"{nombre:<22}: {valor:.5f}")

print("\nInforme por clase:\n")
print(classification_report(y_test, y_pred, labels=CLASES, digits=4, zero_division=0))
matriz = confusion_matrix(y_test, y_pred, labels=CLASES)
print("Matriz de confusión [filas=real, columnas=predicción]:")
print(pd.DataFrame(matriz, index=[f"real_{c}" for c in CLASES], columns=[f"pred_{c}" for c in CLASES]))

resumen_test = pd.DataFrame([{"modelo_ganador": nombre_ganador, **metricas_test}])
predicciones = pd.DataFrame({
    "indice_original": X_test.index,
    "tipo_real": y_test.to_numpy(),
    "tipo_predicho": y_pred,
    "probabilidad_white": proba_white,
    "probabilidad_red": 1-proba_white,
})
predicciones["acierto"] = predicciones["tipo_real"] == predicciones["tipo_predicho"]
guardar_csv(resumen_test, "h5_wine_metricas_test.csv")
guardar_csv(predicciones, "h5_wine_predicciones_test.csv")

plt.figure(figsize=(6, 5))
ConfusionMatrixDisplay(matriz, display_labels=CLASES).plot(cmap="Blues", values_format="d", ax=plt.gca(), colorbar=False)
plt.title(f"Wine: matriz de confusión TEST\n{nombre_ganador}")
guardar_figura("h5_wine_matriz_confusion_test.png")

plt.figure(figsize=(7, 6))
RocCurveDisplay.from_predictions((y_test == "white").astype(int), proba_white, ax=plt.gca(), name=nombre_ganador)
plt.plot([0, 1], [0, 1], "--", color="grey")
plt.title("Wine: curva ROC en TEST (positiva=white)")
guardar_figura("h5_wine_curva_roc_test.png")

# =============================================================================
# 9. INTERPRETABILIDAD: IMPORTANCIA POR PERMUTACION
# =============================================================================
titulo("9. IMPORTANCIA DE VARIABLES DEL MODELO GANADOR")
print("La importancia por permutación mide cuánto cae F1 macro al desordenar cada X.")
print("Se usa TEST solo para interpretar el modelo final, nunca para seleccionarlo.")
perm = permutation_importance(
    modelo_ganador, X_test, y_test, scoring="f1_macro", n_repeats=20,
    random_state=RANDOM_STATE, n_jobs=-1,
)
importancias = pd.DataFrame({
    "variable": FEATURES,
    "importancia_media": perm.importances_mean,
    "importancia_std": perm.importances_std,
}).sort_values("importancia_media", ascending=False)
print(importancias.round(6).to_string(index=False))
guardar_csv(importancias, "h5_wine_importancia_permutacion.csv")

plt.figure(figsize=(9, 6))
sns.barplot(data=importancias, x="importancia_media", y="variable", color="steelblue")
plt.xlabel("Descenso medio de F1 macro")
plt.ylabel("Variable")
plt.title(f"Wine: importancia por permutación\n{nombre_ganador}")
guardar_figura("h5_wine_importancia_permutacion.png")

# =============================================================================
# 10. PREDICCION INDIVIDUAL Y PERSISTENCIA DEL MODELO
# =============================================================================
titulo("10. PREDICCION DE UNA MUESTRA INDIVIDUAL")
# Ejemplo didáctico: primera observación de TEST. Puede sustituirse por valores
# introducidos por el usuario, siempre respetando nombres y unidades originales.
muestra = X_test.iloc[[0]].copy()
real = y_test.iloc[0]
pred = modelo_ganador.predict(muestra)[0]
p_white = probabilidad_white(modelo_ganador, muestra)[0]
print("Parámetros de la muestra:\n", muestra.T.to_string(header=False), sep="")
print(f"\nClase real         : {real}")
print(f"Clase predicha     : {pred}")
print(f"Probabilidad WHITE : {100*p_white:.2f} %")
print(f"Probabilidad RED   : {100*(1-p_white):.2f} %")

# =============================================================================
# 10B. TEST PRACTICO REPETIDO: ¿ACIERTA EN MUESTRAS REALES?
# =============================================================================
titulo("10B. TEST PRACTICO DE PREDICCIONES INDIVIDUALES")
# Se toman muestras aleatorias exclusivamente de TEST. No se reentrena el modelo.
N_MUESTRAS_TEST = min(25, len(X_test))
rng_test = np.random.default_rng(RANDOM_STATE)
posiciones = rng_test.choice(len(X_test), size=N_MUESTRAS_TEST, replace=False)
X_prueba = X_test.iloc[posiciones].copy()
y_prueba = y_test.iloc[posiciones].copy()
pred_prueba = modelo_ganador.predict(X_prueba)
proba_white_prueba = probabilidad_white(modelo_ganador, X_prueba)

pruebas = pd.DataFrame({
    "indice_original": X_prueba.index,
    "real": y_prueba.to_numpy(),
    "predicho": pred_prueba,
    "probabilidad_white": proba_white_prueba,
    "probabilidad_red": 1 - proba_white_prueba,
})
pruebas["confianza"] = pruebas[["probabilidad_white", "probabilidad_red"]].max(axis=1)
pruebas["acierto"] = pruebas["real"] == pruebas["predicho"]
pruebas["resultado"] = np.where(pruebas["acierto"], "ACIERTO", "FALLO")

print(pruebas.round(4).to_string(index=False))
print(f"\nAciertos: {pruebas['acierto'].sum()}/{len(pruebas)} "
      f"({100*pruebas['acierto'].mean():.2f} %)")
print(f"Confianza media: {100*pruebas['confianza'].mean():.2f} %")
print(f"Fallos: {(~pruebas['acierto']).sum()}")

# Analizamos específicamente los errores del TEST completo.
errores_test = predicciones.loc[~predicciones["acierto"]].copy()
errores_test = errores_test.sort_values("probabilidad_white")
print(f"\nErrores totales del TEST: {len(errores_test)} de {len(predicciones)}")
if len(errores_test):
    print("Primeros errores detectados:")
    print(errores_test.head(15).round(4).to_string(index=False))

guardar_csv(pruebas, "h5_wine_test_practico_25_muestras.csv")
guardar_csv(errores_test, "h5_wine_errores_test.csv")

# Curva de acierto según confianza. Sirve para decidir cuándo confiar o revisar.
umbrales = np.arange(.50, 1.00, .05)
filas_confianza = []
for umbral in umbrales:
    mascara = predicciones[["probabilidad_white", "probabilidad_red"]].max(axis=1) >= umbral
    cobertura = mascara.mean()
    acierto = predicciones.loc[mascara, "acierto"].mean() if mascara.any() else np.nan
    filas_confianza.append({"umbral_confianza": umbral, "cobertura": cobertura, "accuracy": acierto})
tabla_confianza = pd.DataFrame(filas_confianza)
print("\nAccuracy y cobertura según confianza mínima:")
print(tabla_confianza.round(4).to_string(index=False))
guardar_csv(tabla_confianza, "h5_wine_accuracy_por_confianza.csv")

paquete_modelo = {
    "modelo": modelo_ganador,
    "nombre_modelo": nombre_ganador,
    "features": FEATURES,
    "target": TARGET,
    "clases": CLASES,
    "random_state": RANDOM_STATE,
    "metricas_test": metricas_test,
}
ruta_modelo = DIR_MODELOS / "h5_wine_clasificador_red_white.joblib"
joblib.dump(paquete_modelo, ruta_modelo)
print(f"\n[GUARDADO] {ruta_modelo}")

# =============================================================================
# 11. CONCLUSIONES AUTOMATICAS Y FIN
# =============================================================================
titulo("11. CONCLUSIONES FINALES")
print(f"1. Modelo seleccionado por CV agrupada : {nombre_ganador}")
print(f"2. F1 macro CV medio                   : {ranking_cv.loc[0, 'f1_macro_media']:.4f}")
print(f"3. F1 macro final en TEST              : {metricas_test['f1_macro']:.4f}")
print(f"4. Balanced accuracy en TEST           : {metricas_test['balanced_accuracy']:.4f}")
print(f"5. ROC-AUC en TEST                     : {metricas_test['roc_auc_white']:.4f}")
print(f"6. Variable más influyente             : {importancias.iloc[0]['variable']}")
print("7. PCA se conserva como análisis estructural; no se impone al ganador.")
print("8. La separación por grupos evitó compartir duplicados entre TRAIN y TEST.")
print(f"9. Test práctico individual              : {int(pruebas['acierto'].sum())}/{len(pruebas)} aciertos")
print(f"10. Errores totales en TEST               : {len(errores_test)}")
print(f"11. Tiempo total                        : {time.perf_counter()-inicio_total:.1f} s")
print(f"12. Resultados disponibles en          : {BASE_SALIDAS}")

titulo("FIN CORRECTO - H5 WINE COMPLETO")
