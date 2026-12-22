#!/usr/bin/env python3
"""Restaurar backup de yahoo_finance en otro esquema SIN tocar el original.

Flujo: dump -> BD temporal -> renombrar esquema -> dump remapeado -> BD destino.
No borra ninguna base o esquema; conserva temporales para revisión.
Requiere rol PostgreSQL con CREATEDB y permisos para restaurar.
"""
import argparse
import datetime
import re
import shutil
import subprocess
import sys
from pathlib import Path

SOURCE = 'yahoo_finance'

def log(message):
    print(f"[RESTORE][{datetime.datetime.now().isoformat(timespec='seconds')}] {message}", flush=True)

def call(cmd, **kwargs):
    log('Comando: ' + cmd[0] + ' (parámetros omitidos)')
    subprocess.run(cmd, check=True, **kwargs)

def scalar(conn, query):
    cmd = ['psql', *conn, '-X', '-A', '-t', '-w', '-v', 'ON_ERROR_STOP=1', '-c', query]
    return subprocess.check_output(cmd, text=True).strip()

def main():
    p = argparse.ArgumentParser(description='Restaurar yahoo_finance en un esquema alternativo seguro')
    p.add_argument('schema_destino', nargs='?', default=SOURCE, help='Sin argumento: restaura yahoo_finance con doble confirmación')
    p.add_argument('--dump', default=None, help='Backup explícito; si se omite se busca el último yahoo_finance_full.dump')
    p.add_argument('--database', default='curso_ia')
    p.add_argument('--host', default='localhost')
    p.add_argument('--port', default='5432')
    p.add_argument('--user', default='curso_ia')
    p.add_argument('--jobs', type=int, default=2)
    p.add_argument('--execute', action='store_true', help='Ejecuta realmente; sin esto solo preflight')
    args = p.parse_args()
    dest = args.schema_destino
    if not re.fullmatch(r'[a-z][a-z0-9_]{0,62}', dest) or dest.startswith('pg_'):
        p.error('Nombre de esquema inválido o igual al original')
    if not 1 <= args.jobs <= 8:
        p.error('--jobs debe estar entre 1 y 8')
    if args.dump:
        dump = Path(args.dump).expanduser().resolve()
    else:
        candidates = list(Path('salidas/yfinance/ddl').glob('*/yahoo_finance_full.dump'))
        candidates = [x for x in candidates if x.is_file() and x.stat().st_size > 0]
        if not candidates:
            p.error('No se encontró ningún yahoo_finance_full.dump en salidas/yfinance/ddl')
        dump = max(candidates, key=lambda x: (x.stat().st_mtime, str(x))).resolve()
    if not dump.is_file():
        p.error(f'No existe el dump: {dump}')
    for exe in ('psql', 'pg_restore', 'pg_dump', 'createdb'):
        if not shutil.which(exe):
            p.error(f'Falta {exe}')
    conn = ['-h', args.host, '-p', args.port, '-U', args.user, '-d', args.database]
    common = ['-h', args.host, '-p', args.port, '-U', args.user]
    log(f'Destino={args.database}.{dest}; fuente={dump}; modo={"EJECUTAR" if args.execute else "PREFLIGHT"}')
    log('Comprobando acceso y existencia del esquema')
    found = scalar(conn, "SELECT count(*) FROM pg_namespace WHERE nspname='" + dest + "'")
    if found != '0' and dest != SOURCE:
        p.error(f'El esquema {dest} YA EXISTE. Se detiene para no sobrescribir datos.')
    if dest == SOURCE:
        log('ATENCION: RESTAURACION DEL ESQUEMA ORIGINAL. Reemplazará objetos/datos de yahoo_finance.')
        log('Se realizará primero una copia de seguridad del esquema actual.')
        if not sys.stdin.isatty():
            p.error('La restauración original requiere terminal interactiva')
        accepted = {'s', 'si', 'yes', 'y'}
        first = input('CONFIRMACION 1/2: ¿Restaurar yahoo_finance desde el dump seleccionado? [S/si/SI/yes/YES/Y]: ').strip().lower()
        if first not in accepted:
            log('CANCELADO en confirmación 1. Sin cambios.'); return
        second = input('CONFIRMACION 2/2: ¿CONFIRMAS reemplazar el esquema ORIGINAL yahoo_finance? [S/si/SI/yes/YES/Y]: ').strip().lower()
        if second not in accepted:
            log('CANCELADO en confirmación 2. Sin cambios.'); return
        log('Confirmaciones aceptadas. Iniciando backup preventivo y restauración.')
        stamp = datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
        preventive = dump.parent / f'yahoo_finance_antes_restore_{stamp}.dump'
        call(['pg_dump', *common, '-d', args.database, '--schema', SOURCE, '--format=custom', '--file', str(preventive)])
        call(['pg_restore', '--list', str(preventive)], stdout=subprocess.DEVNULL)
        log(f'BACKUP PREVENTIVO: {preventive}')
        log('Restaurando en una transacción; ante error PostgreSQL intentará revertir cambios.')
        call(['pg_restore', *common, '-d', args.database, '--clean', '--if-exists', '--no-owner', '--no-acl', '--single-transaction', '--exit-on-error', str(dump)])
        log('RESTAURACION ORIGINAL FINALIZADA. Validar recuentos y vistas.')
        return
    if scalar(conn, "SELECT rolcreatedb OR rolsuper FROM pg_roles WHERE rolname=current_user") != 't':
        p.error('El usuario necesita CREATEDB para la base temporal; no se ha modificado nada')
    call(['pg_restore', '--list', str(dump)], stdout=subprocess.DEVNULL)
    log('PREFLIGHT OK. La base y el esquema originales no se modificarán.')
    if not args.execute:
        log('Para restaurar añade --execute al mismo comando')
        return
    stamp = datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    tempdb = f'cursoia_stage_{stamp}'
    staged = dump.parent / f'{dest}_{stamp}.dump'
    try:
        log(f'Creando base temporal {tempdb}')
        call(['createdb', *common, tempdb])
        log('Restaurando backup original en la base temporal')
        call(['pg_restore', *common, '-d', tempdb, '--no-owner', '--no-acl', '--exit-on-error', '--jobs', str(args.jobs), str(dump)])
        log(f'Renombrando esquema dentro de la base temporal: {SOURCE} -> {dest}')
        call(['psql', *common, '-d', tempdb, '-X', '-w', '-v', 'ON_ERROR_STOP=1', '-c', f'ALTER SCHEMA "{SOURCE}" RENAME TO "{dest}"'])
        log('Generando nuevo dump con el esquema renombrado')
        call(['pg_dump', *common, '-d', tempdb, '--schema', dest, '--format=custom', '--no-owner', '--no-acl', '--file', str(staged)])
        if scalar(conn, "SELECT count(*) FROM pg_namespace WHERE nspname='" + dest + "'") != '0':
            raise RuntimeError('El esquema destino ha aparecido durante el proceso. Se cancela.')
        log(f'Restaurando {dest} en la base {args.database} (sin --clean ni DROP)')
        call(['pg_restore', *common, '-d', args.database, '--no-owner', '--no-acl', '--exit-on-error', '--jobs', str(args.jobs), str(staged)])
        log('VERIFICACION: esquema creado')
        print(scalar(conn, f"SELECT count(*) FROM pg_namespace WHERE nspname='{dest}'"))
        log('EXITO. No se ha tocado yahoo_finance.')
        log(f'Base temporal conservada: {tempdb}; dump remapeado: {staged}')
        log('NOTA: revisar cuerpos de funciones con referencias literales a yahoo_finance antes de usarlas.')
    except Exception as exc:
        log(f'ERROR: {exc}. NO se limpia ni elimina nada automáticamente.')
        log(f'Si existe, conserva la base temporal {tempdb} para diagnóstico.')
        sys.exit(1)

if __name__ == '__main__':
    main()
