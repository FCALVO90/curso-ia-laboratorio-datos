#!/usr/bin/env python3
"""
Auditoría Git de curso_ia.

Comprueba:
- Rama.
- Remotos.
- Estado.
- Configuración relevante.
- Cambios staged/no staged.
- Archivos nuevos.
- Git LFS.
- Tamaños.
- Posibles secretos en archivos de texto.

IMPORTANTE:
Este script NO ejecuta:
- git add
- git restore
- git commit
- git push
- git reset
- git clean

Es exclusivamente una herramienta de diagnóstico.
"""

from __future__ import annotations

import re
import subprocess
from datetime import datetime
from pathlib import Path


PROYECTO = Path(__file__).resolve().parents[2]

SALIDA_DIR = PROYECTO / "salidas" / "auditoria_entorno"
SALIDA = SALIDA_DIR / "auditoria_git_curso_ia.txt"


def ejecutar(comando: list[str]) -> str:

    try:
        resultado = subprocess.run(
            comando,
            cwd=PROYECTO,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=60,
            check=False,
        )

        texto = resultado.stdout.strip()

        if not texto:
            return f"[sin salida, código={resultado.returncode}]"

        return texto

    except FileNotFoundError:
        return "[COMANDO NO ENCONTRADO]"

    except subprocess.TimeoutExpired:
        return "[TIMEOUT]"

    except Exception as exc:
        return f"[ERROR: {exc}]"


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


def obtener_archivos_nuevos() -> list[str]:

    resultado = subprocess.run(
        [
            "git",
            "ls-files",
            "--others",
            "--exclude-standard",
        ],
        cwd=PROYECTO,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=False,
    )

    return [
        linea
        for linea in resultado.stdout.splitlines()
        if linea.strip()
    ]


def tamanos_archivos_nuevos() -> str:

    resultados = []

    for relativo in obtener_archivos_nuevos():

        ruta = PROYECTO / relativo

        if not ruta.is_file():
            continue

        try:
            tamano = ruta.stat().st_size
        except OSError:
            continue

        resultados.append((tamano, relativo))

    resultados.sort(reverse=True)

    if not resultados:
        return "[No hay archivos nuevos]"

    lineas = []

    for tamano, ruta in resultados[:100]:

        if tamano >= 1024 * 1024:
            texto = f"{tamano / 1024 / 1024:.2f} MB"

        elif tamano >= 1024:
            texto = f"{tamano / 1024:.2f} KB"

        else:
            texto = f"{tamano} bytes"

        lineas.append(
            f"{texto:>12}  {ruta}"
        )

    return "\n".join(lineas)


PATRONES_SECRETOS = [
    (
        "Password literal",
        re.compile(
            r"""(?:password|passwd)\s*[:=]\s*["'][^"']+["']""",
            re.IGNORECASE,
        ),
    ),
    (
        "PostgreSQL URI con credencial",
        re.compile(
            r"""postgres(?:ql)?://[^\s:]+:[^\s@]+@""",
            re.IGNORECASE,
        ),
    ),
    (
        "MongoDB URI con credencial",
        re.compile(
            r"""mongodb(?:\+srv)?://[^\s:]+:[^\s@]+@""",
            re.IGNORECASE,
        ),
    ),
]


EXTENSIONES_TEXTO = {
    ".py",
    ".r",
    ".sql",
    ".js",
    ".json",
    ".txt",
    ".md",
    ".yaml",
    ".yml",
    ".ini",
    ".cfg",
    ".conf",
    ".sh",
}


def buscar_posibles_secretos() -> str:

    hallazgos = []

    resultado = subprocess.run(
        ["git", "ls-files"],
        cwd=PROYECTO,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=False,
    )

    archivos = set(resultado.stdout.splitlines())
    archivos.update(obtener_archivos_nuevos())

    for relativo in sorted(archivos):

        ruta = PROYECTO / relativo

        if not ruta.is_file():
            continue

        if ruta.suffix.lower() not in EXTENSIONES_TEXTO:
            continue

        try:
            lineas = ruta.read_text(
                encoding="utf-8",
                errors="ignore",
            ).splitlines()
        except OSError:
            continue

        for numero, linea in enumerate(lineas, start=1):

            for nombre, patron in PATRONES_SECRETOS:

                if patron.search(linea):

                    hallazgos.append(
                        f"{relativo}:{numero}: "
                        f"[{nombre}] {linea.strip()}"
                    )

    if not hallazgos:
        return "OK: no se han detectado patrones evidentes."

    return "\n".join(hallazgos[:200])


def main() -> None:

    SALIDA_DIR.mkdir(parents=True, exist_ok=True)

    informe = []

    informe.append(
        seccion(
            "AUDITORIA GIT CURSO_IA",
            f"Fecha: {datetime.now().isoformat(timespec='seconds')}\n"
            f"Repositorio: {PROYECTO}",
        )
    )

    informe.append(
        seccion(
            "1. RAMA ACTUAL",
            ejecutar(
                [
                    "git",
                    "branch",
                    "--show-current",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "2. REMOTOS",
            ejecutar(
                [
                    "git",
                    "remote",
                    "-v",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "3. ULTIMOS COMMITS",
            ejecutar(
                [
                    "git",
                    "log",
                    "--oneline",
                    "--decorate",
                    "-n",
                    "10",
                ]
            ),
        )
    )

    configuracion = "\n".join(
        [
            "core.fileMode:",
            ejecutar(
                [
                    "git",
                    "config",
                    "--get",
                    "core.fileMode",
                ]
            ),
            "",
            "core.autocrlf:",
            ejecutar(
                [
                    "git",
                    "config",
                    "--get",
                    "core.autocrlf",
                ]
            ),
            "",
            "core.eol:",
            ejecutar(
                [
                    "git",
                    "config",
                    "--get",
                    "core.eol",
                ]
            ),
        ]
    )

    informe.append(
        seccion(
            "4. CONFIGURACION GIT",
            configuracion,
        )
    )

    informe.append(
        seccion(
            "5. ESTADO",
            ejecutar(
                [
                    "git",
                    "status",
                    "--short",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "6. CAMBIOS NO STAGED",
            ejecutar(
                [
                    "git",
                    "diff",
                    "--stat",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "7. CAMBIOS EN STAGING",
            ejecutar(
                [
                    "git",
                    "diff",
                    "--cached",
                    "--stat",
                ]
            ),
        )
    )

    nuevos = obtener_archivos_nuevos()

    informe.append(
        seccion(
            "8. ARCHIVOS NUEVOS",
            "\n".join(nuevos)
            if nuevos
            else "[No hay archivos nuevos]",
        )
    )

    informe.append(
        seccion(
            "9. TAMANO ARCHIVOS NUEVOS",
            tamanos_archivos_nuevos(),
        )
    )

    informe.append(
        seccion(
            "10. GIT LFS",
            ejecutar(
                [
                    "git",
                    "lfs",
                    "status",
                ]
            ),
        )
    )

    informe.append(
        seccion(
            "11. GIT ATTRIBUTES",
            (
                (PROYECTO / ".gitattributes").read_text(
                    encoding="utf-8"
                )
                if (PROYECTO / ".gitattributes").exists()
                else "[No existe .gitattributes]"
            ),
        )
    )

    informe.append(
        seccion(
            "12. POSIBLES SECRETOS",
            buscar_posibles_secretos(),
        )
    )

    informe.append(
        seccion(
            "13. RESUMEN",
            "Auditoría Git finalizada.\n"
            "No se ha modificado el repositorio.",
        )
    )

    texto_final = "".join(informe)

    SALIDA.write_text(
        texto_final,
        encoding="utf-8",
    )

    print(texto_final)

    print(
        f"\nInforme guardado en:\n{SALIDA}"
    )


if __name__ == "__main__":
    main()
