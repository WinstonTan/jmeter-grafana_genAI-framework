#!/usr/bin/env python3
"""
analyze-results.py — JMeter Performance Test Expert Analyzer
=============================================================
Generates a comprehensive performance engineering and DevOps analysis report
from InfluxDB metrics CSV + JTL raw results.

Usage:
    python3 scripts/analyze-results.py <SCENARIO_ID> <METRICS_CSV> [JTL_FILE]

Outputs:
    results/<SCENARIO_ID>/analysis_<TIMESTAMP>.txt
"""

import sys
import csv
import os
import json
import math
import statistics
import subprocess
from datetime import datetime
from pathlib import Path
from collections import defaultdict

W = 80  # report column width

# ─────────────────────────────────────────────────────────────────────────────
# SLA DEFINITIONS
# Source: .github/instructions/jmeter-metrics-kpis-and-reporting.instructions.md
# ─────────────────────────────────────────────────────────────────────────────

FALLBACK_SLA = {
    "TC-PERF-01": {
        "type": "per_transaction",
        "global_error_pct": 1.0,
        "warn_error_pct": 0.5,
        "transactions": {
            "TX_POST_User_Login":                {"p90": 600,  "p99": 1200},
            "TX_GET_Store_Inventory":            {"p90": 450,  "p99": 900},
            "TX_GET_Pet_FindByStatus_Available": {"p90": 600,  "p99": 1200},
            "TX_GET_Pet_FindByStatus_Pending":   {"p90": 600,  "p99": 1200},
            "TX_GET_Pet_ById":                   {"p90": 400,  "p99": 900},
            "TX_POST_Pet_Create":                {"p90": 900,  "p99": 1800},
            "TX_PUT_Pet_Update":                 {"p90": 900,  "p99": 1800},
            "TX_POST_Store_PlaceOrder":          {"p90": 900,  "p99": 1800},
            "TX_GET_Store_OrderById":            {"p90": 400,  "p99": 900},
            "TX_DELETE_Pet_Remove":              {"p90": 600,  "p99": 1200},
        },
    },
    "TC-PERF-02": {
        "type": "aggregate",
        "avg_ms": 800,
        "p99_ms": 2500,
        "global_error_pct": 1.0,
        "warn_error_pct": 0.5,
        "min_tps": 18.0,
    },
    "TC-PERF-03": {
        "type": "spike",
        "global_error_pct": 5.0,   # spike apex allows up to 5% (429s acceptable)
        "warn_error_pct": 1.0,
        "p99_ms": 4500,            # spike-tolerant ceiling
    },
}

FALLBACK_SCENARIO_META = {
    "TC-PERF-01": {
        "name": "Baseline — 50 Concurrent Users",
        "users": 50, "ramp_up": 5, "hold": 180, "ramp_down": 5, "total_s": 190,
        "objective": (
            "Establish baseline performance under minimal load. "
            "All SLAs must pass cleanly — any breach here indicates a fundamental issue."
        ),
    },
    "TC-PERF-02": {
        "name": "Load — 100 Concurrent Users",
        "users": 100, "ramp_up": 10, "hold": 180, "ramp_down": 100, "total_s": 290,
        "objective": (
            "Validate API stability at 2× baseline concurrency. "
            "Measure degradation ratio vs TC-PERF-01 and confirm throughput ceiling."
        ),
    },
    "TC-PERF-03": {
        "name": "Spike — 100 Base + 80% Surge (180 peak users)",
        "users": 180, "ramp_up": 10, "hold": 180, "ramp_down": 100, "total_s": 330,
        "spike_users": 80, "spike_at_s": 90, "spike_hold_s": 30,
        "objective": (
            "Validate API resilience under abrupt +80% user surge injected at t=90s. "
            "Key measures: error rate at spike apex, P99 degradation, and post-spike recovery."
        ),
    },
}


def load_generated_config(path):
    """Load generated YAML through Ruby to avoid a Python YAML dependency."""
    if not path:
        return None
    try:
        completed = subprocess.run(
            [
                "ruby",
                "-ryaml",
                "-rjson",
                "-e",
                "data = YAML.safe_load(File.read(ARGV[0]), permitted_classes: [], aliases: false); puts JSON.generate(data)",
                path,
            ],
            check=True,
            capture_output=True,
            text=True,
        )
    except (subprocess.CalledProcessError, FileNotFoundError) as exc:
        print(f"WARN: Unable to load generated config {path}: {exc}", file=sys.stderr)
        return None

    try:
        return json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        print(f"WARN: Unable to parse generated config JSON for {path}: {exc}", file=sys.stderr)
        return None


def normalize_sla(raw_sla):
    if not isinstance(raw_sla, dict):
        return {}

    normalized = {}
    for scenario_id, cfg in raw_sla.items():
        if not isinstance(cfg, dict):
            continue
        item = dict(cfg)
        transactions = item.get("transactions")
        if isinstance(transactions, dict):
            normalized_tx = {}
            for tx_name, tx_cfg in transactions.items():
                if isinstance(tx_cfg, dict):
                    normalized_tx[tx_name] = {
                        "p90": tx_cfg.get("p90", tx_cfg.get("p90_ms")),
                        "p99": tx_cfg.get("p99", tx_cfg.get("p99_ms")),
                    }
                else:
                    normalized_tx[tx_name] = tx_cfg
            item["transactions"] = normalized_tx
        normalized[scenario_id] = item
    return normalized


def normalize_scenario_meta(raw_meta):
    if not isinstance(raw_meta, dict):
        return {}

    normalized = {}
    for scenario_id, cfg in raw_meta.items():
        if not isinstance(cfg, dict):
            continue
        normalized[scenario_id] = {
            "name": cfg.get("name", scenario_id),
            "users": cfg.get("users"),
            "ramp_up": cfg.get("ramp_up", cfg.get("ramp_up_s")),
            "hold": cfg.get("hold", cfg.get("hold_s")),
            "ramp_down": cfg.get("ramp_down", cfg.get("ramp_down_s")),
            "total_s": cfg.get("total_s"),
            "objective": cfg.get("objective", "Run performance test and measure system behaviour."),
            "spike_users": cfg.get("spike_users"),
            "spike_at_s": cfg.get("spike_at_s"),
            "spike_hold_s": cfg.get("spike_hold_s"),
            "base_users": cfg.get("base_users"),
        }
    return normalized


def resolve_context(generated_config):
    if not generated_config:
        return FALLBACK_SLA, FALLBACK_SCENARIO_META, {
            "display_name": "Swagger Petstore REST API",
            "base_url": "https://petstore.swagger.io/v2",
            "id": "petstore",
        }

    sla = normalize_sla(generated_config.get("analysis", {}).get("sla"))
    scenario_meta = normalize_scenario_meta(generated_config.get("analysis", {}).get("scenario_meta"))
    sut_cfg = generated_config.get("sut", {})
    return (
        FALLBACK_SLA | sla,
        FALLBACK_SCENARIO_META | scenario_meta,
        {
            "display_name": sut_cfg.get("display_name", sut_cfg.get("id", "SUT")),
            "base_url": sut_cfg.get("base_url", "unknown"),
            "id": sut_cfg.get("id", "sut"),
        },
    )


def is_external_sut(base_url):
    return bool(base_url) and not any(host in base_url for host in ("localhost", "127.0.0.1"))


# ─────────────────────────────────────────────────────────────────────────────
# PARSERS
# ─────────────────────────────────────────────────────────────────────────────

def parse_metrics_csv(path):
    """Parse InfluxDB-exported metrics CSV (has repeated header rows per group)."""
    rows = []
    try:
        with open(path, newline="") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("name,tags"):
                    continue
                parts = line.split(",")
                if len(parts) < 7 or parts[0] == "name":
                    continue
                tx = parts[1].replace("transaction=", "")
                try:
                    rows.append({
                        "transaction": tx,
                        "avg_ms":  float(parts[3]) if parts[3] else 0,
                        "p90_ms":  float(parts[4]) if parts[4] else 0,
                        "p99_ms":  float(parts[5]) if parts[5] else 0,
                        "samples": int(float(parts[6])) if parts[6] else 0,
                        "errors":  int(float(parts[7])) if len(parts) > 7 and parts[7].strip() else 0,
                    })
                except (ValueError, IndexError):
                    continue
    except FileNotFoundError:
        return []
    return rows


def parse_jtl(path):
    """Parse JTL CSV and return aggregate + per-label stats."""
    if not path or not os.path.exists(path):
        return None
    per_label = defaultdict(lambda: {
        "elapsed": [], "errors": 0, "total": 0, "codes": defaultdict(int)
    })
    timestamps = []
    try:
        with open(path, newline="") as f:
            reader = csv.DictReader(f)
            for row in reader:
                try:
                    ts      = int(row.get("timeStamp", 0))
                    elapsed = int(row.get("elapsed", 0))
                    label   = row.get("label", "unknown")
                    success = row.get("success", "true").lower() == "true"
                    code    = row.get("responseCode", "")
                    timestamps.append(ts)
                    per_label[label]["elapsed"].append(elapsed)
                    per_label[label]["total"] += 1
                    if not success:
                        per_label[label]["errors"] += 1
                    per_label[label]["codes"][code] += 1
                except (ValueError, KeyError):
                    continue
    except Exception:
        return None
    if not timestamps:
        return None

    duration_s     = (max(timestamps) - min(timestamps)) / 1000.0
    total_samples  = sum(v["total"] for v in per_label.values())
    total_errors   = sum(v["errors"] for v in per_label.values())

    label_stats = {}
    for label, data in per_label.items():
        el = sorted(data["elapsed"])
        n = len(el)
        if n == 0:
            continue
        def pct(p, _el=el, _n=n):
            k = (p / 100) * (_n - 1)
            lo, hi = int(k), min(int(k) + 1, _n - 1)
            return _el[lo] + (k - lo) * (_el[hi] - _el[lo])
        label_stats[label] = {
            "avg_ms":   statistics.mean(el),
            "p90_ms":   pct(90),
            "p95_ms":   pct(95),
            "p99_ms":   pct(99),
            "min_ms":   el[0],
            "max_ms":   el[-1],
            "samples":  n,
            "errors":   data["errors"],
            "error_pct": (data["errors"] / n * 100) if n else 0,
            "codes":    dict(data["codes"]),
        }
    return {
        "duration_s":    duration_s,
        "total_samples": total_samples,
        "total_errors":  total_errors,
        "error_pct":     (total_errors / total_samples * 100) if total_samples else 0,
        "tps":           total_samples / duration_s if duration_s > 0 else 0,
        "per_label":     label_stats,
    }


# ─────────────────────────────────────────────────────────────────────────────
# HELPERS
# ─────────────────────────────────────────────────────────────────────────────

def interp_p95(p90, p99):
    """Linear interpolation of P95 between P90 and P99."""
    return p90 + 0.5 * (p99 - p90)


def spread_risk(p90, p99):
    ratio = (p99 / p90) if p90 > 0 else 1.0
    if ratio < 1.5:   return ratio, "LOW"
    if ratio < 2.0:   return ratio, "LOW-MED"
    if ratio < 3.0:   return ratio, "MODERATE"
    if ratio < 5.0:   return ratio, "HIGH"
    return ratio, "CRITICAL"


def verdict_icon(v):
    return {"PASS": "✓ PASS", "WARN": "⚠ WARN", "FAIL": "✗ FAIL"}.get(v, "  N/A")


def assess_transaction(tx, avg, p90, p99, samples, errors, scenario_id, sla_map):
    """Return verdict dict for a single transaction.

    SLA Breach Rule (from instructions):
      FAIL  = latency breach AND error_rate > global_error_pct simultaneously
      WARN  = latency breach OR error_rate in warn..global range (but not both)
      PASS  = all clear
    """
    sla_cfg    = sla_map.get(scenario_id, {})
    sla_type   = sla_cfg.get("type", "aggregate")
    error_pct  = (errors / samples * 100) if samples > 0 else 0
    est_p95    = interp_p95(p90, p99)
    notes      = []
    global_thr = sla_cfg.get("global_error_pct", 1.0)
    warn_thr   = sla_cfg.get("warn_error_pct", global_thr / 2)

    latency_breach = False   # True if any latency threshold exceeded
    latency_level  = "PASS"  # worst latency verdict ignoring errors
    error_level    = "PASS"

    # ── Latency gates ──
    if sla_type == "per_transaction":
        tx_sla = sla_cfg.get("transactions", {}).get(tx)
        if tx_sla:
            p90_sla = tx_sla.get("p90")
            p99_sla = tx_sla.get("p99")
            if p90_sla is None or p99_sla is None:
                tx_sla = None
        if tx_sla:
            if p90 > p90_sla:
                latency_breach = True
                latency_level  = "FAIL" if p90 > p90_sla * 1.5 else "WARN"
                notes.append(f"P90 {p90:.0f}ms exceeds SLA {p90_sla}ms ({p90/p90_sla:.1f}×)")
            if p99 > p99_sla:
                latency_breach = True
                latency_level  = "FAIL"  # P99 breach is always at least FAIL-eligible
                notes.append(f"P99 {p99:.0f}ms exceeds SLA {p99_sla}ms ({p99/p99_sla:.1f}×)")
    elif sla_type in ("aggregate", "spike") and tx != "all":
        p99_sla = sla_cfg.get("p99_ms", 99999)
        if p99 > p99_sla:
            latency_breach = True
            latency_level  = "WARN"
            notes.append(f"P99 {p99:.0f}ms exceeds {p99_sla}ms target")

    # ── Error rate gate ──
    if error_pct > global_thr:
        error_level = "FAIL"
        notes.append(f"Error rate {error_pct:.1f}% exceeds {global_thr}% limit")
    elif error_pct > warn_thr:
        error_level = "WARN"
        notes.append(f"Error rate {error_pct:.1f}% exceeds warning threshold {warn_thr}%")

    # ── Apply SLA Breach Rule ──
    # FAIL requires latency breach AND error breach simultaneously.
    # Latency-only breach (no elevated errors) → WARN regardless of magnitude.
    if latency_breach and error_level == "FAIL":
        overall = "FAIL"
    elif latency_breach or error_level in ("WARN", "FAIL"):
        overall = "WARN"
        # Downgrade latency FAIL note to WARN context
        if latency_breach and error_level == "PASS":
            notes.append("Latency SLA breach without elevated errors → WARN (not FAIL per SLA Breach Rule)")
    else:
        overall = "PASS"

    return {
        "overall":   overall,
        "error_pct": error_pct,
        "est_p95":   est_p95,
        "notes":     notes,
    }


# ─────────────────────────────────────────────────────────────────────────────
# REPORT GENERATOR
# ─────────────────────────────────────────────────────────────────────────────

def generate_report(scenario_id, metrics_rows, jtl_data, output_path, sla_map, scenario_meta, sut_context):
    meta     = scenario_meta.get(scenario_id, {
        "name": scenario_id, "users": "?", "total_s": "?",
        "objective": "Run performance test and measure system behaviour.",
    })
    sla_cfg  = sla_map.get(scenario_id, {"type": "aggregate"})
    now      = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    lines    = []

    def h1(title):
        lines.append("═" * W)
        lines.append(f"  {title}")
        lines.append("═" * W)

    def h2(title):
        lines.append("")
        pad = W - len(title) - 4
        lines.append(f"── {title} {'─' * max(pad, 0)}")

    def ln(text=""):
        lines.append(text)

    # ── Header ────────────────────────────────────────────────────────────────
    h1("PERFORMANCE TEST ANALYSIS REPORT")
    ln(f"  Scenario  : {scenario_id} — {meta['name']}")
    ln(f"  Generated : {now}")
    ln(f"  SUT       : {sut_context['display_name']} ({sut_context['base_url']})")
    ln(f"  Engine    : Apache JMeter 5.6.3 + jpgc plugins (Docker / eclipse-temurin:21-jre)")
    ln()

    # ── Scenario Context ──────────────────────────────────────────────────────
    h2("SCENARIO CONTEXT")
    ln(f"  Objective   : {meta['objective']}")
    ln(f"  Concurrency : {meta.get('users','?')} virtual users")
    ln(f"  Ramp-Up     : {meta.get('ramp_up','?')}s  |  Hold: {meta.get('hold','?')}s  |  Ramp-Down: {meta.get('ramp_down','?')}s")
    ln(f"  Total Wall-Clock : ~{meta.get('total_s','?')}s")
    if scenario_id == "TC-PERF-03":
        ln(f"  Spike Design : +{meta.get('spike_users',80)} users injected at t={meta.get('spike_at_s',90)}s, "
           f"held for {meta.get('spike_hold_s',30)}s, then ramped down in 5s")
        ln(f"  Spike Rationale : Simulates flash-sale / viral-event burst — 80% of base traffic")
        ln(f"                    added instantly to expose auto-scaling lag and circuit breaker thresholds.")
    ln()

    # ── Test Execution Summary ─────────────────────────────────────────────────
    h2("TEST EXECUTION SUMMARY")
    users = meta.get("users", 50)
    if jtl_data:
        tps      = jtl_data["tps"]
        total    = jtl_data["total_samples"]
        errors   = jtl_data["total_errors"]
        err_pct  = jtl_data["error_pct"]
        dur      = jtl_data["duration_s"]
        tps_vu   = tps / users if users else 0
        ln(f"  Total Samples   : {total:,}")
        ln(f"  Active Duration : {dur:.1f}s")
        ln(f"  Achieved TPS    : {tps:.2f} req/s")
        ln(f"  TPS per VU      : {tps_vu:.4f}  ({'efficient' if tps_vu >= 0.1 else 'low — check think time or latency'})")
        ln(f"  Note: JTL includes sub-sampler responses inside TransactionControllers.")
        ln(f"        Transaction-level error rates (from InfluxDB) are shown in the SLA table below.")
    else:
        # Derive totals from per-transaction InfluxDB rows (excludes sub-samplers)
        tx_only   = [r for r in metrics_rows if r["transaction"] != "all"]
        total_s   = sum(r["samples"] for r in tx_only)
        total_e   = sum(r["errors"]  for r in tx_only)
        ep        = (total_e / total_s * 100) if total_s else 0
        ln(f"  Total Tx Samples : {total_s:,}  (transaction-level, from InfluxDB)")
        ln(f"  Errors           : {total_e}  ({ep:.2f}%)")
        ln(f"  Note: JTL file unavailable — TPS and duration from InfluxDB aggregate only.")

    # ── SLA Assessment Table ───────────────────────────────────────────────────
    h2("SLA ASSESSMENT — PER TRANSACTION")
    col = "  {:<42} {:>8} {:>8} {:>8} {:>7} {:>6}  {}"
    ln(col.format("Transaction", "Avg(ms)", "P90(ms)", "P99(ms)", "Samples", "Err%", "Verdict"))
    ln("  " + "─" * (W - 2))

    tx_rows      = [r for r in metrics_rows if r["transaction"] != "all"]
    verdicts     = []
    assessments  = []

    for row in sorted(tx_rows, key=lambda x: x["transaction"]):
        tx      = row["transaction"]
        avg     = row["avg_ms"]
        p90     = row["p90_ms"]
        p99     = row["p99_ms"]
        samples = row["samples"]
        errors  = row["errors"]
        a       = assess_transaction(tx, avg, p90, p99, samples, errors, scenario_id, sla_map)
        verdicts.append(a["overall"])
        assessments.append((tx, row, a))
        ln(col.format(
            tx[:42], f"{avg:.0f}", f"{p90:.0f}", f"{p99:.0f}",
            samples, f"{a['error_pct']:.1f}%", verdict_icon(a["overall"])
        ))
        for note in a["notes"]:
            ln(f"    ↳ {note}")

    # ── TC-PERF-02 aggregate gate ──────────────────────────────────────────────
    if sla_cfg.get("type") == "aggregate" and jtl_data:
        ln("")
        ln("  Aggregate SLA Gates (TC-PERF-02):")
        avg_all   = statistics.mean(r["avg_ms"] for r in tx_rows) if tx_rows else 0
        p99_all   = max(r["p99_ms"] for r in tx_rows) if tx_rows else 0
        avg_gate  = sla_cfg.get("avg_ms", 800)
        p99_gate  = sla_cfg.get("p99_ms", 2500)
        tps_gate  = sla_cfg.get("min_tps", 18.0)
        tps_act   = jtl_data["tps"]
        ln(f"    Avg latency : {avg_all:.0f}ms  (SLA < {avg_gate}ms)  → {'✓ PASS' if avg_all < avg_gate else '✗ FAIL'}")
        ln(f"    Max P99     : {p99_all:.0f}ms  (SLA < {p99_gate}ms)  → {'✓ PASS' if p99_all < p99_gate else '✗ FAIL'}")
        ln(f"    Throughput  : {tps_act:.2f} TPS  (SLA ≥ {tps_gate} TPS)  → {'✓ PASS' if tps_act >= tps_gate else '✗ FAIL'}")

    # ── Overall Verdict ────────────────────────────────────────────────────────
    h2("OVERALL VERDICT")
    if "FAIL" in verdicts:
        ov = "FAIL"
        ov_msg = "One or more transactions had simultaneous latency breach AND elevated error rate."
    elif "WARN" in verdicts:
        ov = "WARN"
        ov_msg = "Latency thresholds breached but error rates were within acceptable limits — review before scaling further."
    else:
        ov = "PASS"
        ov_msg = "All transactions met their SLA targets."

    fail_txns = [tx for tx, _, a in assessments if a["overall"] == "FAIL"]
    warn_txns = [tx for tx, _, a in assessments if a["overall"] == "WARN"]
    display   = {"PASS": "✓  PASS", "WARN": "⚠  WARN — ATTENTION REQUIRED", "FAIL": "✗  FAIL — SLA BREACH DETECTED"}

    ln()
    ln(f"  ┌─────────────────────────────────────────────────────┐")
    ln(f"  │  RESULT: {display[ov]:<44}│")
    ln(f"  └─────────────────────────────────────────────────────┘")
    ln()
    ln(f"  Justification : {ov_msg}")
    if fail_txns:
        ln(f"  FAIL on : {', '.join(fail_txns)}")
    if warn_txns:
        ln(f"  WARN on : {', '.join(warn_txns)}")

    # ── Performance Observations ───────────────────────────────────────────────
    h2("PERFORMANCE OBSERVATIONS")

    if tx_rows:
        # Slowest by P99
        slowest = sorted(tx_rows, key=lambda x: x["p99_ms"], reverse=True)[:3]
        ln("  Slowest Transactions (P99 ranking):")
        for r in slowest:
            kind = "READ" if r["transaction"].startswith("TX_GET") else "WRITE"
            ln(f"    [{kind}] {r['transaction']:<46}  P99={r['p99_ms']:.0f}ms  P90={r['p90_ms']:.0f}ms  avg={r['avg_ms']:.0f}ms")
        ln("  ↳ Write operations (POST/PUT/DELETE) are expected to be slower than reads due to")
        ln("    server-side mutation, locking, and potential index updates.")

        # P99/P90 spread (long-tail indicator)
        ln("")
        ln("  Long-Tail Risk Analysis  (P99/P90 ratio — high ratio signals GC or pool pressure):")
        for r in sorted(tx_rows, key=lambda x: (x["p99_ms"]/x["p90_ms"]) if x["p90_ms"] > 0 else 0, reverse=True)[:5]:
            if r["p90_ms"] > 0:
                ratio, risk = spread_risk(r["p90_ms"], r["p99_ms"])
                ln(f"    {r['transaction']:<48}  {ratio:.1f}×  [{risk}]")
        ln("  ↳ Ratios > 3× indicate that a minority of requests hit a slow path — common causes:")
        ln("    JVM GC pauses, connection pool exhaustion at burst onset, or upstream rate limiting.")

        # Read vs Write comparison
        reads  = [r for r in tx_rows if r["transaction"].startswith("TX_GET")]
        writes = [r for r in tx_rows if not r["transaction"].startswith("TX_GET")]
        if reads and writes:
            avg_r_p90 = statistics.mean(r["p90_ms"] for r in reads)
            avg_w_p90 = statistics.mean(r["p90_ms"] for r in writes)
            ratio     = avg_w_p90 / avg_r_p90 if avg_r_p90 > 0 else 1.0
            ln("")
            ln("  Read vs Write Latency Comparison (average P90):")
            ln(f"    GET  endpoints : {avg_r_p90:.0f}ms")
            ln(f"    POST/PUT/DELETE : {avg_w_p90:.0f}ms  ({ratio:.1f}× reads)")
            if ratio < 3.0:
                ln(f"  ↳ Write/read ratio {ratio:.1f}× is within expected range — no anomaly detected.")
            else:
                ln(f"  ↳ Write overhead {ratio:.1f}× reads — investigate server-side mutation latency.")

        # Error analysis
        error_txns = [r for r in tx_rows if r["errors"] > 0]
        if error_txns:
            ln("")
            ln("  Error Analysis:")
            for r in sorted(error_txns, key=lambda x: x["errors"], reverse=True):
                ep = (r["errors"] / r["samples"] * 100) if r["samples"] else 0
                ln(f"    {r['transaction']:<48}  {r['errors']} errors  ({ep:.1f}%)")
            if scenario_id == "TC-PERF-03":
                ln("  ↳ For spike tests, HTTP 429 (Too Many Requests) during the surge phase is expected")
                ln("    and within the 5% SLA envelope. 5xx errors in the same window indicate server")
                ln("    resource exhaustion rather than intentional rate limiting — treat as FAIL.")
            else:
                ln("  ↳ Investigate error response codes in the JTL or Grafana 'Codes per Second' panel.")
                ln("    4xx errors suggest client-side data issues; 5xx indicate server-side instability.")
        else:
            ln("")
            ln("  Error Analysis: No errors recorded — clean run.")

        # Throughput
        if jtl_data:
            tps = jtl_data["tps"]
            ln("")
            ln("  Throughput Analysis:")
            ln(f"    Achieved TPS  : {tps:.2f} req/s")
            if scenario_id == "TC-PERF-02":
                min_tps = sla_cfg.get("min_tps", 18)
                status  = "✓ PASS" if tps >= min_tps else "✗ FAIL"
                ln(f"    Required TPS  : {min_tps}  → {status}")
            tps_vu  = tps / users if users else 0
            ln(f"    TPS / VU      : {tps_vu:.4f}")
            ln(f"  ↳ Think time of 300–1000ms (uniform random) artificially reduces TPS by ~3–5× vs")
            ln(f"    a flood test. This models realistic user pacing; raw server capacity is higher.")

    # ── DevOps & Capacity Insights ─────────────────────────────────────────────
    h2("DEVOPS & CAPACITY INSIGHTS")

    if jtl_data and tx_rows:
        tps    = jtl_data["tps"]
        tps_vu = tps / users if users else 0.01

        ln("  Scalability Projection (assumes linear scaling below saturation point):")
        for target in [20, 50, 100, 200]:
            est_vu = target / tps_vu if tps_vu > 0 else 0
            ln(f"    {target:>3} TPS target  →  ~{est_vu:.0f} concurrent VUs required")
        ln("  ↳ Linear scaling is valid while server CPU < 70% and connection pool is not exhausted.")
        ln("    Expect super-linear growth (worse scaling) once threads begin queuing.")
        ln()

        max_p99 = max(r["p99_ms"] for r in tx_rows)
        ln("  Kubernetes / Container Recommendations:")
        ln(f"    • Replica count     : 2 minimum (N+1 redundancy); scale at 70% CPU via HPA")
        ln(f"    • Liveness timeout  : > {max_p99:.0f}ms (current P99 max) + 2s buffer → set to {int(max_p99/1000)+3}s")
        ln(f"    • Readiness probe   : GET /v2/store/inventory — healthy if response < 500ms")
        ln(f"    • Resource requests : size for {users} VU load; limits at {int(users*1.5)} VU equivalent")
        ln()

        ln("  Connection Pool Sizing:")
        ln(f"    • Min pool size     : {users}  (match current peak VU count)")
        ln(f"    • Max pool size     : {int(users * 1.5)}  (50% headroom above peak)")
        ln(f"    • Keep-alive timeout: > {max_p99:.0f}ms (max P99) to prevent ECONNRESET under sustained load")
        ln(f"    • Idle timeout      : 30s — reclaim idle connections after low-traffic periods")
        ln()

        get_txns = sorted(
            [r for r in tx_rows if r["transaction"].startswith("TX_GET") and r["samples"] > 1],
            key=lambda x: x["samples"], reverse=True
        )
        if get_txns:
            ln("  Caching / CDN Opportunities:")
            for r in get_txns[:4]:
                ep = r["errors"] / r["samples"] * 100 if r["samples"] else 0
                ln(f"    {r['transaction']:<48}  {r['samples']} req, avg {r['avg_ms']:.0f}ms")
            ln("  ↳ High-frequency GET endpoints with consistent latency are prime CDN cache candidates.")
            ln("    Even a 60s TTL cache would absorb repeated read traffic and reduce origin load.")
            ln()

        if scenario_id == "TC-PERF-03":
            spike_users = meta.get("spike_users", 80)
            base_users  = meta.get("users", 100) - spike_users
            ln("  Spike Resilience Recommendations:")
            ln(f"    • Circuit breaker   : Open at >5% error rate over a 10s rolling window")
            ln(f"    • Auto-scale trigger: CPU > 60% OR active threads > {int(base_users*0.8)} → scale-out")
            ln(f"      (must react within 30s spike window; Kubernetes HPA default is 15s poll interval)")
            ln(f"    • Rate limiter      : Allow {base_users + spike_users} RPS burst; return 429 before 503")
            ln(f"    • Queue depth       : Pre-warm worker queue to absorb {spike_users}-user burst without timeout")
            ln(f"    • Pre-scaling       : If traffic patterns are predictable (e.g., scheduled sales),")
            ln(f"      pre-scale to {int((base_users + spike_users)*1.2)} VU capacity 5 min before spike onset.")
            ln()

    ln("  CI/CD Pipeline Gate Recommendations:")
    if sla_cfg.get("type") == "per_transaction":
        ln(f"    • FAIL gate  : Any transaction P99 breach OR error rate > {sla_cfg.get('global_error_pct',1)}%")
        ln(f"    • WARN gate  : Any transaction P90 > 80% of SLA OR error rate > {sla_cfg.get('warn_error_pct',0.5)}%")
    elif sla_cfg.get("type") == "aggregate":
        ln(f"    • FAIL gate  : Overall error rate > {sla_cfg.get('global_error_pct',1)}% OR throughput < {sla_cfg.get('min_tps',18)} TPS")
        ln(f"    • WARN gate  : Avg latency > 80% of {sla_cfg.get('avg_ms',800)}ms OR throughput < {sla_cfg.get('min_tps',18)*1.1:.0f} TPS")
    else:
        ln(f"    • FAIL gate  : Overall error rate > {sla_cfg.get('global_error_pct',5)}% OR P99 > {sla_cfg.get('p99_ms',4500)}ms")
        ln(f"    • WARN gate  : Pre/post-spike error rate > {sla_cfg.get('warn_error_pct',1)}%")
    ln(f"    • Trend gate : Block deploy if P99 degrades > 20% vs last {scenario_id} baseline run")

    # ── Assumptions & Limitations ──────────────────────────────────────────────
    h2("ASSUMPTIONS & LIMITATIONS")

    p95_source = "computed directly from JTL sample distribution" if jtl_data else \
                 "linearly interpolated between P90 and P99 (±10–15% estimate)"

    ln("  1. EXTERNAL API DEPENDENCY")
    if "petstore.swagger.io" in sut_context["base_url"]:
        ln("     petstore.swagger.io is a public demonstration API with no uptime or latency SLA.")
        ln("     Network round-trip from the test runner introduces 20–100ms baseline latency")
        ln("     depending on geographic location, DNS resolution, and time of day. Results")
        ln("     reflect end-to-end user experience latency, not isolated server processing time.")
    elif is_external_sut(sut_context["base_url"]):
        ln(f"     {sut_context['base_url']} appears to be an external or remote dependency.")
        ln("     Results include end-to-end network latency, DNS resolution, and any upstream")
        ln("     Internet or VPN variability between the runner and the target environment.")
        ln("     Validate whether provider-side SLAs and rate limits apply before comparing runs.")
    else:
        ln(f"     {sut_context['base_url']} appears to be locally hosted or internally routed.")
        ln("     Network variance should be lower than a public API test, so large latency swings")
        ln("     are more likely to indicate application, infrastructure, or host contention issues.")
    ln()
    ln("  2. TEST ENVIRONMENT")
    ln("     JMeter runs inside Docker on the local host machine. Docker bridge networking")
    ln("     adds <1ms overhead. However, macOS virtualization (Apple Silicon) may introduce")
    ln("     CPU scheduling jitter at >100 VUs. A dedicated Linux CI/CD runner would yield")
    ln("     more stable P99 values (estimated 5–15% improvement in consistency).")
    ln()
    ln(f"  3. PERCENTILE ACCURACY")
    ln(f"     P95 values are {p95_source}.")
    ln(f"     P90 and P99 are sourced from InfluxDB aggregate data flushed every 5 seconds.")
    ln()
    ln("  4. THINK TIME MODELING")
    ln("     A uniform random think time of 300–1000ms is applied after each sampler.")
    ln("     This models realistic user pacing and reduces raw throughput ~3–5× vs a")
    ln("     continuous flood test. The think time also partially masks connection pool")
    ln("     exhaustion that would appear in a true flood scenario.")
    ln()
    ln("  5. SAMPLE SIZE")
    # Use sum of per-transaction InfluxDB rows (reliable) rather than the 'all' aggregate row
    tx_only   = [r for r in metrics_rows if r["transaction"] != "all"]
    total_s   = sum(r["samples"] for r in tx_only) if tx_only else "unknown"
    ln(f"     Total transaction samples: {total_s} (transaction-level, from InfluxDB).")
    ln(f"     For statistically robust P99 estimates,")
    ln(f"     a minimum of 1,000 samples per transaction is recommended. Low sample counts")
    ln(f"     (< 30 per label) should be treated as directional indicators only.")
    if scenario_id == "TC-PERF-03":
        ln()
        ln("  6. SPIKE PHASE ANALYSIS LIMITATION")
        ln("     Aggregate metrics blend pre-spike, spike-apex, and post-spike phases.")
        ln("     Phase-level SLA compliance (e.g., error rate < 1% outside spike window)")
        ln("     requires time-windowed InfluxDB queries. Open the Grafana dashboard URL")
        ln("     to inspect per-phase behaviour using the 'Errors Over Time' and 'Response")
        ln("     Times Over Time' panels.")

    # ── Footer ─────────────────────────────────────────────────────────────────
    ln()
    ln("═" * W)
    ln(f"  End of Report  |  {scenario_id}  |  Generated {now}")
    ln("═" * W)

    report_text = "\n".join(lines)
    with open(output_path, "w") as f:
        f.write(report_text)

    return report_text, ov


# ─────────────────────────────────────────────────────────────────────────────
# MAIN
# ─────────────────────────────────────────────────────────────────────────────

def main():
    if len(sys.argv) < 3:
        print(f"Usage: {sys.argv[0]} <SCENARIO_ID> <METRICS_CSV> [JTL_FILE] [GENERATED_YML]")
        sys.exit(1)

    scenario_id = sys.argv[1]
    metrics_csv = sys.argv[2]
    jtl_file    = sys.argv[3] if len(sys.argv) > 3 else None
    generated_yml = sys.argv[4] if len(sys.argv) > 4 else None

    sla_map, scenario_meta, sut_context = resolve_context(load_generated_config(generated_yml))

    metrics_rows = parse_metrics_csv(metrics_csv)
    jtl_data     = parse_jtl(jtl_file)

    if not metrics_rows:
        print(f"ERROR: No metrics data found in {metrics_csv}", file=sys.stderr)
        sys.exit(1)

    out_dir     = Path(metrics_csv).parent
    ts          = datetime.now().strftime("%Y%m%d_%H%M%S")
    output_path = out_dir / f"analysis_{ts}.txt"

    report, verdict = generate_report(
        scenario_id,
        metrics_rows,
        jtl_data,
        str(output_path),
        sla_map,
        scenario_meta,
        sut_context,
    )

    print(report)
    print(f"\n  Analysis saved → {output_path}")

    sys.exit(0 if verdict in ("PASS", "WARN") else 2)


if __name__ == "__main__":
    main()
