#!/usr/bin/env python3
"""
Auditoría general del entorno de curso_ia.

Comprueba:
- Ubicación y sistema.
- Git y rama actual.
- Python y pip.
- R y Rscript.
- PostgreSQL.
- MongoDB.
- Grafana.
- Git LFS.
- Espacio disponible.
- Directorios principales del proyecto.

IMPORTANTE:
Este script es únicamente de diagnóstico.
No modifica el repositorio, bases de datos ni servicios.
"""

from __future__ import annotations

import platform
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path


PROYECTO = Path(__file__).resolve().parents[2]
SALIDA_DIR = PROYECTO / "salidas" / "auditoria_entorno"
SALIDA = SALIDA_DIR / "auditoria_entorno_curso_ia.txt"


def ejecutar(comando: list[str]) -> str:
    """Ejecuta un comando y devuelve stdout/stderr."""
    try:
        resultado = subprocess.run(
            comando,
            cwd=PROYECTO,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=30,
            check=False,
        )

        texto = resultado.stdout.strip()

        if not texto:
            texto = f"[sin salida, código={resultado.returncode}]"

        return texto

    except FileNotFoundError:
        return "[NO INSTALADO / NO EN PATH]"

    except subprocess.TimeoutExpired:
        return "[TIMEOUT]"

    except Exception as exc:
        return f"[ERROR: {exc}]"


def comando_existe(nombre: str) -> str:
    ruta = shutil.which(nombre)
    return ruta if ruta else "[NO ENCONTRADO]"


def seccion(titulo: str, contenido: str) -> str:
    return (
        "\n"
        + "=" * 72
        + f"\n{titulo}\n"
        + "=" * 72
        + "\n"
        + contenido.strip()
        + "\n"
    )


def main() -> None:

    SALIDA_DIR.mkdir(parents=True, exist_ok=True)

    informe = []

    informe.append(
        seccion(
            "AUDITORIA ENTORNO CURSO_IA",
            f"Fecha: {datetime.now().isoformat(timespec='seconds')}\n"
            f"Proyecto: {PROYECTO}",
        )
    )

    informe.append(
        seccion(
            "1. SISTEMA",
            "\n".join(
                [
                    f"Sistema: {platform.system()}",
                    f"Release: {platform.release()}",
                    f"Máquina: {platform.machine()}",
                    f"Python runtime: {sys.version}",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "2. GIT",
            "\n".join(
                [
                    f"git: {comando_existe('git')}",
                    "",
                    "--- versión ---",
                    ejecutar(["git", "--version"]),
                    "",
                    "--- rama ---",
                    ejecutar(["git", "branch", "--show-current"]),
                    "",
                    "--- remotos ---",
                    ejecutar(["git", "remote", "-v"]),
                    "",
                    "--- estado ---",
                    ejecutar(["git", "status", "--short"]),
                    "",
                    "--- últimos commits ---",
                    ejecutar(
                        [
                            "git",
                            "log",
                            "--oneline",
                            "--decorate",
                            "-n",
                            "8",
                        ]
                    ),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "3. PYTHON",
            "\n".join(
                [
                    f"python: {comando_existe('python')}",
                    ejecutar(["python", "--version"]),
                    "",
                    f"pip: {comando_existe('pip')}",
                    ejecutar(["python", "-m", "pip", "--version"]),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "4. R",
            "\n".join(
                [
                    f"R: {comando_existe('R')}",
                    ejecutar(["R", "--version"]).splitlines()[0]
                    if comando_existe("R") != "[NO ENCONTRADO]"
                    else "[NO INSTALADO]",
                    "",
                    f"Rscript: {comando_existe('Rscript')}",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "5. POSTGRESQL",
            "\n".join(
                [
                    f"psql: {comando_existe('psql')}",
                    ejecutar(["psql", "--version"]),
                    "",
                    "--- disponibilidad ---",
                    ejecutar(["pg_isready"]),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "6. MONGODB",
            "\n".join(
                [
                    f"mongosh: {comando_existe('mongosh')}",
                    ejecutar(["mongosh", "--version"]),
                    "",
                    "--- servicio ---",
                    ejecutar(["systemctl", "is-active", "mongod"]),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "7. GRAFANA",
            "\n".join(
                [
                    f"grafana-server: {comando_existe('grafana-server')}",
                    "",
                    "--- versión ---",
                    ejecutar(["grafana-server", "-v"]),
                    "",
                    "--- servicio ---",
                    ejecutar(
                        [
                            "systemctl",
                            "is-active",
                            "grafana-server",
                        ]
                    ),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "8. GIT LFS",
            "\n".join(
                [
                    f"git-lfs: {comando_existe('git-lfs')}",
                    executar_lfs(),
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "9. ESPACIO EN DISCO",
            ejecutar(["df", "-h", str(PROYECTO)]),
        )
    )

    directorios = [
        "datos",
        "datos/raw",
        "datos/processed",
        "src",
        "src/python",
        "src/r",
        "src/queries",
        "src/queries/sql",
        "src/queries/javascript",
        "src/shell",
        "salidas",
    ]

    estado_directorios = []

    for directorio in directorios:
        ruta = PROYECTO / directorio
        estado = "OK" if ruta.exists() else "NO EXISTE"
        estado_directorios.append(
            f"{directorio:<35} {estado}"
        )

    informe.append(
        seccion(
            "10. ESTRUCTURA PRINCIPAL",
            "\n".join(estado_directorios),
        )
    )

    informe.append(
        seccion(
            "11. RESUMEN",
            "Auditoría finalizada.\n"
            "Este informe es exclusivamente informativo.\n"
            "No se ha modificado ningún recurso.",
        )
    )

    texto_final = "".join(informe)

    SALIDA.write_text(texto_final, encoding="utf-8")

    print(texto_final)
    print(f"\nInforme guardado en:\n{SALIDA}")


def executar_lfs() -> str:
    """Obtiene versión/estado básico de Git LFS."""
    return "\n".join(
        [
            ejecutar(["git", "lfs", "version"]),
            "",
            "--- estado ---",
            ejecutar(["git", "lfs", "status"]),
        ]
    )


if __name__ == "__main__":
    main()
