#!/usr/bin/env python3
"""Exportación de yahoo_finance: DDL, CSV por tabla y backup opcional restaurable.
Solo lectura en origen. Requiere psql, pg_dump y (para verificar) pg_restore.
Autenticación mediante .pgpass o variables PG*; nunca guarda contraseñas.
"""
import argparse
import csv
import datetime as dt
import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

SCHEMA = "yahoo_finance"

def trace(text):
    print(f"[EXPORT][{dt.datetime.now().isoformat(timespec='seconds')}] {text}", flush=True)

def run(args, **kwargs):
    trace("EJECUTANDO: " + " ".join(args[:2]) + " [argumentos omitidos]")
    subprocess.run(args, check=True, **kwargs)

def query_rows(conn, sql):
    result = subprocess.run(["psql", *conn, "-X", "-A", "-t", "-F", "\t", "-v", "ON_ERROR_STOP=1", "-c", sql], capture_output=True, text=True, check=True)
    return [line.split("\t") for line in result.stdout.splitlines() if line.strip()]

def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()

def main():
    ap = argparse.ArgumentParser(description="Exportar schema yahoo_finance a DDL y CSV; backup .dump opcional")
    ap.add_argument("--host", default=os.getenv("PGHOST", "localhost"))
    ap.add_argument("--port", default=os.getenv("PGPORT", "5432"))
    ap.add_argument("--user", default=os.getenv("PGUSER", "curso_ia"))
    ap.add_argument("--database", default=os.getenv("PGDATABASE", "curso_ia"))
    ap.add_argument("--base", default="salidas/yfinance")
    ap.add_argument("--mode", choices=["ddl", "csv", "all"], default="all")
    ap.add_argument("--backup", action="store_true", help="Añade backup completo restaurable .dump (recomendado)")
    ap.add_argument("--gzip", action="store_true", help="Comprime cada CSV con gzip")
    args = ap.parse_args()
    for binary in ("psql", "pg_dump"):
        if not shutil.which(binary):
            ap.error(f"Falta {binary} en PATH")
    tag = dt.datetime.now().strftime("%Y%m%d_%H%M%S")
    root = Path(args.base).expanduser().resolve()
    ddl_dir, csv_dir, txt_dir = root / "ddl" / tag, root / "csvs" / tag, root / "txts" / tag
    for folder in (ddl_dir, csv_dir, txt_dir):
        folder.mkdir(parents=True, exist_ok=True)
    conn = ["-h", args.host, "-p", str(args.port), "-U", args.user, "-d", args.database, "-w"]
    dumpconn = ["-h", args.host, "-p", str(args.port), "-U", args.user, "-d", args.database]
    trace(f"INICIO | host={args.host} db={args.database} schema={SCHEMA} mode={args.mode} tag={tag}")
    trace("Autenticación no interactiva: configura ~/.pgpass o PGPASSWORD antes de ejecutar")
    manifest = {"fecha": tag, "schema": SCHEMA, "host": args.host, "database": args.database, "tables": [], "files": [], "errors": []}
    def register(path):
        manifest["files"].append({"path": str(path.relative_to(root)), "bytes": path.stat().st_size, "sha256": sha256(path)})
    try:
        if args.mode in ("ddl", "all"):
            ddl = ddl_dir / "yahoo_finance_schema.sql"
            trace("DDL: tablas, vistas, secuencias, índices, funciones, constraints y triggers")
            run(["pg_dump", *dumpconn, "--schema=yahoo_finance", "--schema-only", "--no-owner", "--no-privileges", "--file", str(ddl)])
            register(ddl)
        if args.backup:
            backup = ddl_dir / "yahoo_finance_full.dump"
            trace("BACKUP COMPLETO .dump: datos + DDL, apto para pg_restore")
            run(["pg_dump", *dumpconn, "--schema=yahoo_finance", "--format=custom", "--file", str(backup)])
            register(backup)
            if shutil.which("pg_restore"):
                run(["pg_restore", "--list", str(backup)], stdout=(ddl_dir / "backup_contents.txt").open("w", encoding="utf-8"))
                register(ddl_dir / "backup_contents.txt")
        if args.mode in ("csv", "all"):
            # Solo tablas físicas y particionadas de nivel superior. Las particiones hijas
            # se omiten: SELECT sobre la tabla padre ya incorpora sus filas.
            sql = """SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                     WHERE n.nspname='yahoo_finance' AND c.relkind IN ('r','p')
                       AND NOT c.relispartition ORDER BY c.relname"""
            tables = [row[0] for row in query_rows(conn, sql)]
            trace(f"Tablas para exportar: {len(tables)}")
            for index, table in enumerate(tables, 1):
                safe = table.replace('"', '""')
                target = csv_dir / (table + (".csv.gz" if args.gzip else ".csv"))
                tmp = target.with_name(target.name + ".partial")
                trace(f"[{index}/{len(tables)}] INICIO {table}")
                started = time.monotonic()
                try:
                    copy_sql = f"COPY (SELECT * FROM \"{SCHEMA}\".\"{safe}\") TO STDOUT WITH (FORMAT CSV, HEADER TRUE)"
                    cmd = ["psql", *conn, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c", copy_sql]
                    with tmp.open("wb") as raw:
                        if args.gzip:
                            with gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=5) as out:
                                run(cmd, stdout=out)
                        else:
                            run(cmd, stdout=raw)
                    tmp.replace(target)
                    register(target)
                    manifest["tables"].append({"table": table, "file": str(target.relative_to(root)), "bytes": target.stat().st_size})
                    trace(f"[{index}/{len(tables)}] OK {table} | {target.stat().st_size:,} bytes | {time.monotonic()-started:.1f}s")
                except Exception as exc:
                    tmp.unlink(missing_ok=True)
                    manifest["errors"].append({"table": table, "error": str(exc)})
                    trace(f"ERROR {table}: {exc}")
        manifest_file = txt_dir / "manifest.json"
        manifest_file.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
        trace(f"FIN | archivos={len(manifest['files'])} tablas={len(manifest['tables'])} errores={len(manifest['errors'])}")
        trace(f"MANIFIESTO: {manifest_file}")
        if manifest["errors"]:
            sys.exit(2)
    except Exception as exc:
        manifest["errors"].append({"stage": "global", "error": str(exc)})
        (txt_dir / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
        trace(f"FALLO: {exc}")
        sys.exit(1)

if __name__ == "__main__":
    main()
