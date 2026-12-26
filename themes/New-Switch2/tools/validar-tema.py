#!/usr/bin/env python3
# ---------------------------------------------------------------------------
# @project New Switch 2 · Tema para Batocera-EmulationStation
# @module Validador: XML bem formado, caminhos, variáveis e opções (subsets)
# @author amaro-netto / Amaro Amarante da Silva Netto
# @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
# @contact contato@amaronetto.com.br
# @date 30/11/2026
# * Ficam resguardados os direitos morais do autor original, sendo vedada a
# remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).
# ---------------------------------------------------------------------------
"""Uso: python3 tools/validar-tema.py   (sai com código 1 se achar erro)"""
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILTIN_VARS = {
    "themePath", "lang", "screen.width", "screen.height", "screen.ratio", "screen.vertical",
    "global.cheevos", "global.cheevos.username", "global.netplay", "global.netplay.username",
    "global.help", "global.clock", "global.architecture", "global.language", "cheevos.username",
}
errors, warnings = [], []

xml_files = []
for dp, dn, fn in os.walk(ROOT):
    if "/.git" in dp:
        continue
    xml_files += [os.path.join(dp, f) for f in fn if f.endswith(".xml")]

trees = {}
for f in xml_files:
    try:
        trees[f] = ET.parse(f)
    except ET.ParseError as e:
        errors.append(f"XML inválido: {os.path.relpath(f, ROOT)}: {e}")

defined_vars, subsets = set(), {}
for f, t in trees.items():
    for v in t.iter("variables"):
        for c in v:
            defined_vars.add(c.tag)
    for s in t.iter("subset"):
        subsets.setdefault(s.get("name"), set()).update(i.get("name") for i in s.findall("include"))

var_re = re.compile(r"\$\{([^}]+)\}")
for f, t in trees.items():
    rel = os.path.relpath(f, ROOT)
    for el in t.iter():
        texts = [el.text or ""] + list(el.attrib.values())
        for txt in texts:
            for name in var_re.findall(txt):
                if name.startswith(("system.", "subset.")) or name in BUILTIN_VARS or name in defined_vars:
                    if name.startswith("subset.") and name[7:] not in subsets:
                        errors.append(f"{rel}: subset inexistente em ${{{name}}}")
                    continue
                errors.append(f"{rel}: variável não definida ${{{name}}}")
        cond = el.get("ifSubset")
        if cond:
            for part in cond.split(","):
                part = part.strip()
                if ":" not in part:
                    continue
                sname, vals = part.split(":", 1)
                if sname not in subsets:
                    errors.append(f"{rel}: ifSubset usa subset inexistente '{sname}'")
                    continue
                for v in vals.split("|"):
                    if v.strip() and v.strip() not in subsets[sname]:
                        errors.append(f"{rel}: ifSubset '{sname}:{v}' não é uma opção válida")
        # caminhos fixos (sem variáveis além de themePath)
        txt = (el.text or "").strip()
        cands = [txt] if el.tag in ("path", "include", "fontPath", "filledPath", "unfilledPath", "backgroundImage",
                                    "full", "at75", "at50", "at25", "empty", "incharge", "networkIcon",
                                    "planemodeIcon", "active", "inactive", "scrollSound") or el.tag.startswith("icon") else []
        cands += [el.get("path")] if el.tag == "sound" and el.get("path") else []
        for p in cands:
            if not p or "{game:" in p or "{system:" in p or "firstfile(" in p:
                continue
            p2 = p.replace("${themePath}", ROOT)
            if "${" in p2:
                continue
            if p2.startswith("./"):
                if el.tag == "include" or os.path.dirname(f) == ROOT:
                    p2 = os.path.join(os.path.dirname(f), p2[2:])
                else:
                    warnings.append(f"{rel}: caminho com './' em arquivo incluído: {p}")
                    continue
            if not os.path.exists(p2):
                errors.append(f"{rel}: arquivo não encontrado: {p}")

# caminhos com ${subset.x}: testa todas as opções
for f, t in trees.items():
    rel = os.path.relpath(f, ROOT)
    for el in t.iter():
        for p in [el.text or "", el.get("path") or ""]:
            m = re.search(r"\$\{subset\.([a-z-]+)\}", p)
            if not m or "${themePath}" not in p or "{game:" in p:
                continue
            for val in subsets.get(m.group(1), []):
                if val in ("off", "padrao", "custom"):
                    continue
                p2 = p.replace("${themePath}", ROOT).replace(m.group(0), val)
                if "${" not in p2 and not os.path.exists(p2):
                    errors.append(f"{rel}: arquivo não encontrado para '{m.group(1)}={val}': {p2[len(ROOT)+1:]}")

for w in warnings:
    print("AVISO:", w)
for e in sorted(set(errors)):
    print("ERRO:", e)
print(f"{len(trees)} arquivos XML, {len(subsets)} opções, {len(set(errors))} erro(s).")
sys.exit(1 if errors else 0)
