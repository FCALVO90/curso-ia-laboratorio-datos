#!/usr/bin/env python3
"""Visualizacion completa de predicciones Yahoo Finance H5/H60.
Ubicacion: ~/curso_ia/src/python/visualize_yfinance_predictions.py
Ejecucion Spyder: F5
Ejecucion terminal: python src/python/visualize_yfinance_predictions.py
Lee los CSV generados por R. No modifica PostgreSQL ni los scripts R.
"""
from pathlib import Path
import sys
import numpy as np
import pandas as pd
import matplotlib.pyplot as plt

# ============================================================
# CONFIGURACION
# ============================================================
# NO usamos Path.cwd(): Spyder puede cambiar el working directory.
# El script vive en curso_ia/src/python, por tanto dos parent desde
# SCRIPT_DIR nos llevan siempre a la raiz real de curso_ia.
SCRIPT_FILE=Path(__file__).resolve()
SCRIPT_DIR=SCRIPT_FILE.parent
ROOT=SCRIPT_DIR.parent.parent
IN_DIR=ROOT/"salidas"/"yfinance"/"r"/"top_picks"
OUT_DIR=ROOT/"salidas"/"yfinance"/"python"
FIG_DIR=OUT_DIR/"graficos"
CSV_DIR=OUT_DIR/"csv"
MODELS=["glm","ols","rf","xgb","nn","ensemble"]

# ============================================================
# UTILIDADES
# ============================================================
def log(tag,msg): print(f"[{tag}] {msg}")
def pct(x): return pd.to_numeric(x,errors="coerce")*100.0

def savefig(name):
    """Guarda el PNG Y envia la figura al panel Plots de Spyder."""
    path=FIG_DIR/name
    plt.tight_layout()
    plt.savefig(path,dpi=170,bbox_inches="tight")
    log("OK",f"Grafico guardado -> {path}")
    # show() permite que Spyder capture/renderice la figura en su panel Plots.
    plt.show()
    # Cerramos despues de show para no acumular figuras abiertas en memoria.
    plt.close()
    

def require(df,cols,name):
    """Detiene el proceso si el CSV ha cambiado y faltan columnas necesarias."""
    missing=[c for c in cols if c not in df.columns]
    if missing: raise ValueError(f"{name}: faltan columnas obligatorias: {missing}")

# ============================================================
# CARGA Y VALIDACION
# ============================================================
def load_h(h):
    """Carga el universo de un horizonte, convierte numericos y elimina duplicados."""
    path=IN_DIR/f"full_universe_h{h}.csv"
    log("INFO",f"Cargando H{h}...")
    log("INFO",f"Origen -> {path}")
    if not path.exists(): raise FileNotFoundError(f"No existe {path}")
    df=pd.read_csv(path,low_memory=False)
    log("INFO",f"H{h}: CSV leido -> {len(df)} filas x {len(df.columns)} columnas")
    require(df,["instrument_id","symbol","h","as_of_date","selected_return","probability_up"]+MODELS,path.name)
    numeric=["last_price","selected_return","forecast_median","forecast_mean","forecast_dispersion","probability_up","agreement_positive","base_models_available","model_quality","balanced_accuracy","mcc","roc_auc","brier_score","spearman_return","volatility_annual","max_drawdown_1y","return_20","return_60","return_120","average_daily_value","forecast_consistency","cross_horizon_agreement"]+MODELS
    for c in numeric:
        if c in df.columns: df[c]=pd.to_numeric(df[c],errors="coerce")
    df["as_of_date"]=pd.to_datetime(df["as_of_date"],errors="coerce")
    before=len(df); df=df.drop_duplicates(subset=["instrument_id"],keep="last").copy()
    if before!=len(df): log("WARN",f"H{h}: eliminados {before-len(df)} duplicados por instrument_id")
    fechas=", ".join(df["as_of_date"].dropna().dt.strftime("%Y-%m-%d").unique())
    log("OK",f"H{h}: {len(df)} instrumentos validos | snapshot: {fechas}")
    log("INFO",f"H{h}: prediccion media={pct(df['selected_return']).mean():.3f}% | prob. subida media={pct(df['probability_up']).mean():.2f}%")
    return df

# ============================================================
# P01 - EXTREMOS DE RENTABILIDAD
# ============================================================
def bar_extremes(df,h,n=20):
    log("INFO",f"P01 H{h}: extremos positivos/negativos...")
    d=df.dropna(subset=["selected_return"]).sort_values("selected_return")
    if d.empty: log("WARN",f"P01 H{h}: sin datos"); return
    x=pd.concat([d.head(n),d.tail(n)]).drop_duplicates("instrument_id").sort_values("selected_return")
    plt.figure(figsize=(12,max(8,len(x)*.25)))
    plt.barh(x["symbol"].astype(str),pct(x["selected_return"]),color=np.where(x["selected_return"]>=0,"tab:green","tab:red"))
    plt.axvline(0,color="black",lw=.8); plt.xlabel("Rentabilidad prevista (%)"); plt.ylabel("Activo"); plt.title(f"H{h}: extremos de rentabilidad prevista")
    savefig(f"P01_H{h}_extremos_rentabilidad.png")

# ============================================================
# P02 - DISTRIBUCION DEL UNIVERSO COMPLETO
# ============================================================
def distribution(df,h):
    log("INFO",f"P02 H{h}: distribucion de predicciones...")
    x=pct(df["selected_return"].dropna())
    if x.empty: log("WARN",f"P02 H{h}: sin datos"); return
    plt.figure(figsize=(10,6)); plt.hist(x,bins=35,edgecolor="black",alpha=.75); plt.axvline(0,color="black",lw=.8)
    plt.xlabel("Rentabilidad prevista (%)"); plt.ylabel("Numero de activos"); plt.title(f"H{h}: distribucion de predicciones")
    savefig(f"P02_H{h}_distribucion_predicciones.png")

# ============================================================
# P03 - DISTRIBUCION GLM/OLS/RF/XGB/NN/ENSEMBLE
# ============================================================
def model_boxplot(df,h):
    log("INFO",f"P03 H{h}: comparando los {len(MODELS)} modelos...")
    vals=[]; labels=[]
    for m in MODELS:
        x=pct(df[m].dropna())
        if len(x): vals.append(x); labels.append(m.upper())
    if not vals: log("WARN",f"P03 H{h}: sin predicciones de modelos"); return
    plt.figure(figsize=(11,6)); plt.boxplot(vals,tick_labels=labels,showfliers=False); plt.axhline(0,color="black",lw=.8)
    plt.ylabel("Rentabilidad prevista (%)"); plt.title(f"H{h}: distribucion por modelo")
    savefig(f"P03_H{h}_comparacion_modelos.png")

# ============================================================
# P04 - PROBABILIDAD DE SUBIDA VS RETORNO ESPERADO
# ============================================================
def probability_return(df,h):
    log("INFO",f"P04 H{h}: probabilidad de subida vs rentabilidad...")
    d=df.dropna(subset=["probability_up","selected_return"])
    if d.empty: log("WARN",f"P04 H{h}: sin datos"); return
    plt.figure(figsize=(10,7))
    sc=plt.scatter(pct(d["probability_up"]),pct(d["selected_return"]),c=pct(d["selected_return"]),cmap="RdYlGn",s=25,alpha=.7)
    plt.axhline(0,color="black",lw=.8); plt.axvline(50,color="black",lw=.8); plt.colorbar(sc,label="Rentabilidad prevista (%)")
    plt.xlabel("Probabilidad de subida (%)"); plt.ylabel("Rentabilidad prevista (%)"); plt.title(f"H{h}: probabilidad de subida vs rentabilidad")
    savefig(f"P04_H{h}_probabilidad_vs_rentabilidad.png")

# ============================================================
# P05/P06 - RIESGO VS RENTABILIDAD
# ============================================================
def risk_scatter(df,h,col,label,fname):
    log("INFO",f"{fname.split('_')[0]} H{h}: {label} vs rentabilidad...")
    if col not in df.columns: log("WARN",f"H{h}: columna {col} no disponible"); return
    d=df.dropna(subset=[col,"selected_return"])
    if d.empty: log("WARN",f"H{h}: sin datos utilizables para {col}"); return
    plt.figure(figsize=(10,7)); plt.scatter(pct(d[col]),pct(d["selected_return"]),s=24,alpha=.65); plt.axhline(0,color="black",lw=.8)
    plt.xlabel(label); plt.ylabel("Rentabilidad prevista (%)"); plt.title(f"H{h}: {label} vs rentabilidad prevista")
    savefig(fname)

# ============================================================
# P07 - HEATMAP DE ACUERDO ENTRE MODELOS
# ============================================================
def model_agreement_heatmap(df,h,n=50):
    log("INFO",f"P07 H{h}: heatmap de modelos sobre Top {n}...")
    d=df.dropna(subset=["selected_return"]).nlargest(n,"selected_return").copy()
    if d.empty: log("WARN",f"P07 H{h}: sin datos"); return
    mat=d.set_index("symbol")[MODELS].apply(pd.to_numeric,errors="coerce")*100
    fig,ax=plt.subplots(figsize=(11,max(8,len(mat)*.22))); im=ax.imshow(mat.to_numpy(),aspect="auto",cmap="RdYlGn")
    ax.set_xticks(range(len(MODELS)),[m.upper() for m in MODELS]); ax.set_yticks(range(len(mat)),mat.index.astype(str))
    ax.set_title(f"H{h}: heatmap Top {len(mat)} por modelo (%)"); fig.colorbar(im,ax=ax,label="Rentabilidad prevista (%)")
    savefig(f"P07_H{h}_heatmap_modelos.png")

# ============================================================
# CONSTRUCCION DEL DATASET COMPARATIVO H5/H60
# ============================================================
def prepare_comparison(h5,h60):
    log("INFO","Construyendo universo comun H5/H60 mediante instrument_id...")
    cols=["instrument_id","symbol","long_name","selected_return","probability_up","agreement_positive","forecast_dispersion","model_quality","forecast_consistency","cross_horizon_agreement","volatility_annual","max_drawdown_1y","return_20","return_60","return_120"]+MODELS
    a=h5[[c for c in cols if c in h5.columns]].copy(); b=h60[[c for c in cols if c in h60.columns]].copy()
    m=a.merge(b,on="instrument_id",how="inner",suffixes=("_h5","_h60"))
    if "symbol_h5" in m.columns: m["symbol"]=m["symbol_h5"].fillna(m.get("symbol_h60"))
    m["h5_return_pct"]=pct(m["selected_return_h5"]); m["h60_return_pct"]=pct(m["selected_return_h60"])
    m["delta_h60_minus_h5_pct"]=m["h60_return_pct"]-m["h5_return_pct"]
    m["quadrant"]=np.select([(m["selected_return_h5"]>=0)&(m["selected_return_h60"]>=0),(m["selected_return_h5"]>=0)&(m["selected_return_h60"]<0),(m["selected_return_h5"]<0)&(m["selected_return_h60"]>=0)],["H5+ / H60+","H5+ / H60-","H5- / H60+"],default="H5- / H60-")
    # Guardamos el universo comun y dos subconjuntos muy utiles para analisis.
    m.to_csv(CSV_DIR/"comparativa_h5_h60.csv",index=False)
    positivos=m[m["quadrant"]=="H5+ / H60+"].sort_values("selected_return_h60",ascending=False)
    conflictos=m[m["quadrant"].isin(["H5+ / H60-","H5- / H60+"])]
    positivos.to_csv(CSV_DIR/"doble_senal_positiva_h5_h60.csv",index=False); conflictos.to_csv(CSV_DIR/"conflictos_h5_h60.csv",index=False)
    log("OK",f"Instrumentos comunes H5/H60 -> {len(m)}"); log("INFO",f"Doble señal positiva -> {len(positivos)}"); log("INFO",f"Conflictos entre horizontes -> {len(conflictos)}")
    return m

# ============================================================
# C01 - H5 VS H60: CUATRO CUADRANTES
# ============================================================
def compare_selected(m):
    log("INFO","C01: scatter rentabilidad H5 vs H60...")
    d=m.dropna(subset=["h5_return_pct","h60_return_pct"])
    if d.empty: log("WARN","C01: sin datos"); return
    colors=d["quadrant"].map({"H5+ / H60+":"tab:green","H5+ / H60-":"tab:orange","H5- / H60+":"tab:blue","H5- / H60-":"tab:red"})
    plt.figure(figsize=(10,8)); plt.scatter(d["h5_return_pct"],d["h60_return_pct"],c=colors,s=28,alpha=.7)
    plt.axhline(0,color="black",lw=.8); plt.axvline(0,color="black",lw=.8)
    plt.xlabel("Prediccion H5 (%)"); plt.ylabel("Prediccion H60 (%)"); plt.title("H5 vs H60: rentabilidad prevista por activo")
    savefig("C01_H5_vs_H60_selected_return.png")

# ============================================================
# C02 - PROBABILIDAD DE SUBIDA H5 VS H60
# ============================================================
def compare_probability(m):
    log("INFO","C02: probabilidad de subida H5 vs H60...")
    d=m.dropna(subset=["probability_up_h5","probability_up_h60"])
    if d.empty: log("WARN","C02: sin datos"); return
    plt.figure(figsize=(9,8)); plt.scatter(pct(d["probability_up_h5"]),pct(d["probability_up_h60"]),s=28,alpha=.7)
    plt.axhline(50,color="black",lw=.8); plt.axvline(50,color="black",lw=.8)
    plt.xlabel("Probabilidad subida H5 (%)"); plt.ylabel("Probabilidad subida H60 (%)"); plt.title("H5 vs H60: probabilidad de subida")
    savefig("C02_H5_vs_H60_probability_up.png")

# ============================================================
# C03 - H5 VS H60 PARA CADA MODELO
# ============================================================
def compare_models(m):
    log("INFO","C03: comparativa H5/H60 para GLM, OLS, RF, XGB, NN y ENSEMBLE...")
    fig,axs=plt.subplots(2,3,figsize=(16,10)); axs=axs.ravel()
    for ax,model in zip(axs,MODELS):
        ch5=f"{model}_h5"; ch60=f"{model}_h60"
        if ch5 not in m.columns or ch60 not in m.columns: log("WARN",f"C03: faltan datos de {model}"); continue
        x=pd.to_numeric(m[ch5],errors="coerce")*100; y=pd.to_numeric(m[ch60],errors="coerce")*100; ok=x.notna()&y.notna()
        ax.scatter(x[ok],y[ok],s=14,alpha=.6); ax.axhline(0,color="black",lw=.6); ax.axvline(0,color="black",lw=.6)
        ax.set_title(model.upper()); ax.set_xlabel("H5 (%)"); ax.set_ylabel("H60 (%)")
    fig.suptitle("H5 vs H60 por modelo",fontsize=15); savefig("C03_H5_vs_H60_por_modelo.png")

# ============================================================
# C04 - RANKING COMBINADO
# ============================================================
def rank_comparison(m,n=30):
    log("INFO",f"C04: construyendo ranking combinado Top {n}...")
    d=m.dropna(subset=["h5_return_pct","h60_return_pct"]).copy()
    d["score"]=d[["h5_return_pct","h60_return_pct"]].mean(axis=1); d=d.nlargest(n,"score").sort_values("score")
    if d.empty: log("WARN","C04: sin datos"); return
    y=np.arange(len(d)); plt.figure(figsize=(12,max(8,len(d)*.3)))
    plt.barh(y-.2,d["h5_return_pct"],.4,label="H5"); plt.barh(y+.2,d["h60_return_pct"],.4,label="H60")
    plt.yticks(y,d["symbol"].astype(str)); plt.axvline(0,color="black",lw=.8); plt.xlabel("Rentabilidad prevista (%)")
    plt.title(f"Top {len(d)}: comparativa H5 vs H60"); plt.legend(); savefig("C04_ranking_comparativo_H5_H60.png")

# ============================================================
# C05 - ACTIVOS CON MAYOR DIFERENCIA ENTRE HORIZONTES
# ============================================================
def delta_chart(m,n=30):
    log("INFO",f"C05: buscando las {n} mayores diferencias H60-H5...")
    d=m.dropna(subset=["delta_h60_minus_h5_pct"]).copy()
    d=d.reindex(d["delta_h60_minus_h5_pct"].abs().sort_values(ascending=False).index).head(n).sort_values("delta_h60_minus_h5_pct")
    if d.empty: log("WARN","C05: sin datos"); return
    plt.figure(figsize=(11,max(8,len(d)*.3)))
    plt.barh(d["symbol"].astype(str),d["delta_h60_minus_h5_pct"],color=np.where(d["delta_h60_minus_h5_pct"]>=0,"tab:green","tab:red"))
    plt.axvline(0,color="black",lw=.8); plt.xlabel("H60 - H5 (puntos porcentuales)"); plt.title("Mayor cambio de prediccion entre H5 y H60")
    savefig("C05_cambio_H5_a_H60.png")

# ============================================================
# C06 - HEATMAP CONJUNTO: 6 MODELOS X 2 HORIZONTES
# ============================================================
def combined_heatmap(m,n=40):
    log("INFO",f"C06: heatmap conjunto H5/H60 para Top {n}...")
    d=m.dropna(subset=["selected_return_h60"]).nlargest(n,"selected_return_h60").copy()
    cols=[]; labels=[]
    for horizon in ["h5","h60"]:
        for model in MODELS:
            c=f"{model}_{horizon}"
            if c in d.columns: cols.append(c); labels.append(f"{model.upper()} {horizon.upper()}")
    if not cols or d.empty: log("WARN","C06: sin datos"); return
    mat=d.set_index("symbol")[cols].apply(pd.to_numeric,errors="coerce")*100
    fig,ax=plt.subplots(figsize=(16,max(9,len(mat)*.24))); im=ax.imshow(mat.to_numpy(),aspect="auto",cmap="RdYlGn")
    ax.set_xticks(range(len(labels)),labels,rotation=45,ha="right"); ax.set_yticks(range(len(mat)),mat.index.astype(str))
    ax.set_title("Heatmap conjunto H5/H60 por activo y modelo"); fig.colorbar(im,ax=ax,label="Rentabilidad prevista (%)")
    savefig("C06_heatmap_conjunto_H5_H60.png")

# ============================================================
# CSV RESUMEN
# ============================================================
def summary_csv(h5,h60,m):
    log("INFO","Calculando resumen estadistico final...")
    rows=[]
    for h,df in [(5,h5),(60,h60)]:
        x=df["selected_return"].dropna(); p=df["probability_up"].dropna()
        rows.append({"horizonte":h,"activos":len(df),"prediccion_media_pct":pct(x).mean(),"prediccion_mediana_pct":pct(x).median(),"positivos":int((x>0).sum()),"negativos":int((x<0).sum()),"probabilidad_subida_media_pct":pct(p).mean()})
    resumen=pd.DataFrame(rows); cuadrantes=m["quadrant"].value_counts().rename_axis("cuadrante").reset_index(name="activos")
    resumen.to_csv(CSV_DIR/"resumen_predicciones_h5_h60.csv",index=False); cuadrantes.to_csv(CSV_DIR/"resumen_cuadrantes_h5_h60.csv",index=False)
    log("OK",f"Resumen -> {CSV_DIR/'resumen_predicciones_h5_h60.csv'}"); log("OK",f"Cuadrantes -> {CSV_DIR/'resumen_cuadrantes_h5_h60.csv'}")

# ============================================================
# MAIN
# ============================================================
# ============================================================
# MAIN
# ============================================================
def main():
    print("="*78); print(" VISUALIZACION COMPLETA YFINANCE | PREDICCIONES H5 + H60"); print("="*78)
    # Diagnostico inicial. IMPORTANTE: permite comprobar inmediatamente que Spyder esta trabajando contra ~/curso_ia.
    log("INFO",f"Python -> {sys.version.split()[0]}")
    log("INFO",f"Script -> {SCRIPT_FILE}")
    log("INFO",f"Directorio script -> {SCRIPT_DIR}")
    log("INFO",f"ROOT proyecto -> {ROOT}")
    log("INFO",f"INPUT -> {IN_DIR}")
    log("INFO",f"OUTPUT graficos -> {FIG_DIR}")
    log("INFO",f"OUTPUT CSV -> {CSV_DIR}")
    # Validamos rutas antes de hacer calculos para fallar pronto y con un mensaje comprensible.
    if not ROOT.exists(): raise FileNotFoundError(f"No existe ROOT: {ROOT}")
    if not IN_DIR.exists(): raise FileNotFoundError(f"No existe el directorio de entrada: {IN_DIR}")
    FIG_DIR.mkdir(parents=True,exist_ok=True); CSV_DIR.mkdir(parents=True,exist_ok=True)
    log("OK","Rutas verificadas y directorios de salida preparados")

    # --------------------------------------------------------
    # 1. CARGA DE LOS DOS HORIZONTES
    # --------------------------------------------------------
    print("\n"+"-"*78); print(" [1] CARGA Y VALIDACION"); print("-"*78)
    h5=load_h(5); h60=load_h(60)
    log("OK",f"Universos cargados -> H5={len(h5)} | H60={len(h60)}")

    # --------------------------------------------------------
    # 2. GRAFICOS INDEPENDIENTES H5 Y H60
    # --------------------------------------------------------
    print("\n"+"-"*78); print(" [2] GRAFICOS INDIVIDUALES H5 / H60"); print("-"*78)
    for h,df in [(5,h5),(60,h60)]:
        log("INFO",f"===== INICIO ANALISIS H{h} =====")
        bar_extremes(df,h)
        distribution(df,h)
        model_boxplot(df,h)
        probability_return(df,h)
        risk_scatter(df,h,"volatility_annual","Volatilidad anual (%)",f"P05_H{h}_volatilidad_vs_rentabilidad.png")
        risk_scatter(df,h,"max_drawdown_1y","Max drawdown 1Y (%)",f"P06_H{h}_drawdown_vs_rentabilidad.png")
        model_agreement_heatmap(df,h)
        log("OK",f"===== ANALISIS H{h} COMPLETADO =====")

    # --------------------------------------------------------
    # 3. CONSTRUCCION DEL UNIVERSO COMUN H5/H60
    # --------------------------------------------------------
    print("\n"+"-"*78); print(" [3] COMPARATIVA H5 FRENTE A H60"); print("-"*78)
    m=prepare_comparison(h5,h60)
    log("INFO",f"Universo comparativo -> {len(m)} instrumentos comunes")

    # --------------------------------------------------------
    # 4. GRAFICOS COMPARATIVOS
    # --------------------------------------------------------
    print("\n"+"-"*78); print(" [4] GRAFICOS COMPARATIVOS H5 / H60"); print("-"*78)
    compare_selected(m)
    compare_probability(m)
    compare_models(m)
    rank_comparison(m)
    delta_chart(m)
    combined_heatmap(m)
    log("OK","Graficos comparativos H5/H60 completados")

    # --------------------------------------------------------
    # 5. CSV RESUMEN
    # --------------------------------------------------------
    print("\n"+"-"*78); print(" [5] CSV Y ESTADISTICAS RESUMEN"); print("-"*78)
    summary_csv(h5,h60,m)

    # Calculamos estadisticas sencillas para tener diagnostico directamente en consola.
    h5_mean=pct(h5["selected_return"]).mean()
    h60_mean=pct(h60["selected_return"]).mean()
    h5_median=pct(h5["selected_return"]).median()
    h60_median=pct(h60["selected_return"]).median()
    h5_prob=pct(h5["probability_up"]).mean()
    h60_prob=pct(h60["probability_up"]).mean()
    h5_pos=int((h5["selected_return"]>0).sum())
    h60_pos=int((h60["selected_return"]>0).sum())
    h5_neg=int((h5["selected_return"]<0).sum())
    h60_neg=int((h60["selected_return"]<0).sum())

    # --------------------------------------------------------
    # 6. RESUMEN FINAL EN CONSOLA
    # --------------------------------------------------------
    print("\n"+"="*78); print(" RESUMEN FINAL"); print("="*78)
    print(f"[INFO] Activos H5                 -> {len(h5)}")
    print(f"[INFO] Activos H60                -> {len(h60)}")
    print(f"[INFO] Activos comunes H5/H60     -> {len(m)}")
    print(f"[INFO] H5 prediccion media        -> {h5_mean:.3f}%")
    print(f"[INFO] H5 prediccion mediana      -> {h5_median:.3f}%")
    print(f"[INFO] H5 probabilidad subida     -> {h5_prob:.2f}%")
    print(f"[INFO] H5 positivos / negativos   -> {h5_pos} / {h5_neg}")
    print(f"[INFO] H60 prediccion media       -> {h60_mean:.3f}%")
    print(f"[INFO] H60 prediccion mediana     -> {h60_median:.3f}%")
    print(f"[INFO] H60 probabilidad subida    -> {h60_prob:.2f}%")
    print(f"[INFO] H60 positivos / negativos  -> {h60_pos} / {h60_neg}")
    print("\n[INFO] Distribucion por cuadrantes:")
    print(m["quadrant"].value_counts().to_string())

    # Mostramos tambien porcentajes de los cuatro cuadrantes para interpretar rapidamente
    # si existe continuidad o conflicto entre corto y medio plazo.
    print("\n[INFO] Distribucion porcentual por cuadrantes:")
    quadrant_pct=m["quadrant"].value_counts(normalize=True).mul(100)
    for quadrant,value in quadrant_pct.items(): print(f"[INFO] {quadrant:<14} -> {value:6.2f}%")

    # Top de doble señal positiva: NO supone recomendacion de inversion.
    positives=m[m["quadrant"]=="H5+ / H60+"].copy()
    if not positives.empty:
        positives=positives.sort_values(["h60_return_pct","h5_return_pct"],ascending=False)
        print("\n[INFO] TOP 10 ACTIVOS CON H5+ Y H60+:")
        for _,r in positives.head(10).iterrows():
            print(f"[INFO] {str(r['symbol']):<15} H5={r['h5_return_pct']:7.3f}% | H60={r['h60_return_pct']:7.3f}% | Delta={r['delta_h60_minus_h5_pct']:7.3f} pp")
    else:
        log("WARN","No existen activos con señal positiva simultanea H5/H60")

    # Top de conflictos: util para detectar activos en los que los horizontes discrepan.
    conflicts=m[m["quadrant"].isin(["H5+ / H60-","H5- / H60+"])].copy()
    if not conflicts.empty:
        conflicts["abs_delta"]=conflicts["delta_h60_minus_h5_pct"].abs()
        conflicts=conflicts.sort_values("abs_delta",ascending=False)
        print("\n[INFO] TOP 10 CONFLICTOS H5/H60:")
        for _,r in conflicts.head(10).iterrows():
            print(f"[INFO] {str(r['symbol']):<15} {r['quadrant']:<12} | H5={r['h5_return_pct']:7.3f}% | H60={r['h60_return_pct']:7.3f}%")
    else:
        log("INFO","No se detectaron conflictos de signo H5/H60")

    print("\n"+"-"*78)
    log("OK",f"Graficos guardados -> {FIG_DIR}")
    log("OK",f"CSV guardados      -> {CSV_DIR}")
    print("-"*78)
    print("[OK] PROCESO COMPLETADO CORRECTAMENTE")
    print("="*78)

# ============================================================
# EJECUCION
# ============================================================
if __name__=="__main__":
    try:
        main()
    except Exception as e:
        print("\n"+"="*78,file=sys.stderr)
        print(f"[ERROR FATAL] {type(e).__name__}: {e}",file=sys.stderr)
        print("="*78,file=sys.stderr)
        raise