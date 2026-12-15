#!/usr/bin/env python3
# SPDX-License-Identifier: 0BSD
import json
import os
import sys

mode = os.environ.get("INPUT_MODE", "all") or "all"
custom_raw = os.environ.get("INPUT_PACKAGES", "").strip()
prior_run_id = os.environ.get("INPUT_PRIOR_RUN_ID", "").strip()

run_repoc_override = None
if not custom_raw and os.path.isfile("trigger.json"):
    with open("trigger.json", "r", encoding="utf-8") as tf:
        tr = json.load(tf)
    mode = tr.get("mode", mode)
    custom_raw = tr.get("packages", custom_raw)
    prior_run_id = tr.get("prior_run_id", prior_run_id)
    if "run_repoc" in tr:
        run_repoc_override = bool(tr["run_repoc"])

with open("waves.json", "r", encoding="utf-8") as f:
    waves = json.load(f)

def exists(pkg):
    return os.path.isfile(os.path.join("recipes", pkg, "PKGBUILD"))

out = {"prior_run_id": prior_run_id}
if mode == "custom":
    pkgs = [p.strip() for p in custom_raw.split(",") if p.strip() and exists(p.strip())]
    out["run_repoc"] = "true" if (run_repoc_override and exists("repoc")) else "false"
    out["custom"] = json.dumps(pkgs)
    out["has_custom"] = "true" if pkgs else "false"
    for w in ("wave1", "wave2", "wave3", "wave4", "wave5"):
        out[w] = "[]"
        out[f"has_{w}"] = "false"
else:
    out["run_repoc"] = "true" if (mode in ("all", "repoc") and exists("repoc")) else "false"
    out["custom"] = "[]"
    out["has_custom"] = "false"
    for w in ("wave1", "wave2", "wave3", "wave4", "wave5"):
        if mode in ("all", w):
            pkgs = [p for p in waves.get(w, []) if exists(p)]
        else:
            pkgs = []
        out[w] = json.dumps(pkgs)
        out[f"has_{w}"] = "true" if pkgs else "false"

gh_out = os.environ.get("GITHUB_OUTPUT")
if gh_out:
    with open(gh_out, "a", encoding="utf-8") as f:
        for k, v in out.items():
            f.write(f"{k}={v}\n")
else:
    print(json.dumps(out, indent=2))
