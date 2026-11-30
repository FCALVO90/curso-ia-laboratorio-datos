
    
  
          calidad_media=("quality", "mean")
      )
      .reindex(["train", "validation", "test"])
      .round(4)
)
log("\n05. RESUMEN DE PARTICIONES")
log(resumen_particiones.to_string())

detalle_particiones = (
    df.groupby(["particion", "tipo_vino", "quality"])
      .size().rename("registros").reset_index()
)
detalle_particiones.to_csv(
    DIR_CSV / "06_distribucion_particiones.csv", index=False
)

# Archivo puente para R: wine_id -> particion.
mapa = df[["wine_id", "particion", "grupo_hash"]].copy()
mapa.to_csv(DIR_CSV / "particiones_wine.csv", index=False)

# Exportaciones de cada subconjunto y del conjunto completo.
for particion in ("train", "validation", "test"):
    df.loc[df["particion"] == particion, COLUMNAS].to_csv(
        DIR_CSV / f"wine_{particion}.csv", index=False
    )

df[COLUMNAS + ["particion", "grupo_hash"]].to_csv(
    DIR_CSV / "wine_completo_particionado.csv", index=False
)

# ============================================================
# 06. GRAFICOS EDA
# ============================================================

def guardar_figura(nombre):
    plt.tight_layout()
    plt.savefig(DIR_GRAFICOS / nombre, bbox_inches="tight")
    plt.close()

plt.figure()
sns.countplot(data=df, x="tipo_vino")
plt.title("Registros por tipo de vino")
guardar_figura("01_registros_tipo_vino.png")

plt.figure()
sns.countplot(data=df, x="quality", hue="tipo_vino")
plt.title("Distribución de calidad por tipo")
guardar_figura("02_calidad_por_tipo.png")

plt.figure()
sns.boxplot(data=df, x="tipo_vino", y="alcohol")
plt.title("Alcohol por tipo de vino")
guardar_figura("03_alcohol_tipo.png")

plt.figure()
sns.boxplot(data=df, x="tipo_vino", y="volatile_acidity")
plt.title("Acidez volátil por tipo de vino")
guardar_figura("04_acidez_volatil_tipo.png")

plt.figure(figsize=(12, 9))
sns.heatmap(correlaciones, annot=True, fmt=".2f", cmap="coolwarm", center=0)
plt.title("Matriz de correlaciones")
guardar_figura("05_matriz_correlacion.png")

plt.figure()
sns.scatterplot(
    data=df, x="alcohol", y="quality",
    hue="tipo_vino", alpha=0.45
)
plt.title("Alcohol y calidad")
guardar_figura("06_alcohol_calidad.png")

plt.figure()
sns.histplot(
    data=df, x="alcohol", hue="tipo_vino",
    kde=True, element="step"
)
plt.title("Distribución del alcohol")
guardar_figura("07_distribucion_alcohol.png")

plt.figure()
sns.countplot(
    data=df, x="particion",
    order=["train", "validation", "test"]
)
plt.title("Tamaño de las particiones")
guardar_figura("08_tamano_particiones.png")

# ============================================================
# 07. INFORME JSON Y CIERRE
# ============================================================

informe = {
    "practica": "H4 Wine Quality",
    "fuente": FUENTE,
    "base_datos": PG_DATABASE if FUENTE == "postgresql" else MONGO_DATABASE,
    "tabla_o_coleccion": (
        "wine.mediciones" if FUENTE == "postgresql" else MONGO_COLLECTION
    ),
    "semilla": SEMILLA,
    "total_registros": int(len(df)),
    "total_grupos": n_grupos,
    "nulos_totales": int(df[COLUMNAS].isna().sum().sum()),
    "duplicados_exactos_sin_id": int(
        df.drop(columns=["wine_id", "grupo_hash", "estrato", "particion"])
          .duplicated().sum()
    ),
    "particiones": {
        nombre: {
            "registros": int(fila["registros"]),
            "grupos": int(fila["grupos"]),
            "calidad_media": float(fila["calidad_media"])
        }
        for nombre, fila in resumen_particiones.to_dict(orient="index").items()
    },
    "validacion_antifuga": "OK: sin IDs ni grupos compartidos"
}
with open(DIR_JSON / "informe_h4_wine.json", "w", encoding="utf-8") as f:
    json.dump(informe, f, ensure_ascii=False, indent=2)

log("\n07. VALIDACIONES FINALES")
log("OK: no hay IDs compartidos entre train/validation/test.")
log("OK: no hay grupos de predictores compartidos entre particiones.")
log(f"Mapa para RStudio: {DIR_CSV / 'particiones_wine.csv'}")
log(f"Resultados guardados en: {OUTPUT_DIR}")
print("\n" + "=" * 72)
print("H4 PYTHON FINALIZADA")
print("=" * 72)

