#!/usr/bin/env bash
# promedio.sh - promedio y p99 de load_*.jsonl. Uso: ./promedio.sh results/load_X.jsonl [...]
for f in "$@"; do
  python3 - "$f" <<'PY'
import sys, json, statistics as st
f = sys.argv[1]; rows = [json.loads(l) for l in open(f) if l.strip().startswith('{')]
rps = [r['rps'] for r in rows]; p99 = [r['p99_s']*1000 for r in rows]; err = sum(r['errors'] for r in rows)
print(f"{f}: n={len(rows)} rps_prom={st.mean(rps):.1f} (min {min(rps):.1f} max {max(rps):.1f}) p99_prom={st.mean(p99):.1f} ms p99_peor={max(p99):.1f} ms errores={err}")
PY
done
