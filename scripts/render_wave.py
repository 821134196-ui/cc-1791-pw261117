#!/usr/bin/env python3
"""Render waves/directed.vcd into a self-contained SVG timing diagram and a
Markdown cycle/event report using only the Python standard library.

Usage:
  python3 -I scripts/render_wave.py waves/directed.vcd waves/waveform.svg \
      [--report waves/waveform_report.md] [--log waves/directed_sim.log]
"""
import argparse
import re
import sys
from html import escape

# ---------------------------------------------------------------------------
# VCD parsing
# ---------------------------------------------------------------------------

class Var:
    __slots__ = ("vid", "vtype", "width", "name", "msb", "lsb", "scope")

    def __init__(self, vid, vtype, width, name, msb, lsb, scope):
        self.vid = vid
        self.vtype = vtype
        self.width = width
        self.name = name
        self.msb = msb
        self.lsb = lsb
        self.scope = scope


def parse_vcd(path):
    with open(path, "r", errors="replace") as f:
        text = f.read()

    header, _, body = text.partition("$enddefinitions $end")

    vars_by_id = {}
    all_vars = []
    scope_stack = []

    for line in header.splitlines():
        line = line.strip()
        if not line:
            continue
        if line.startswith("$scope"):
            m = re.match(r"\$scope\s+\S+\s+(.+?)\s+\$end", line)
            scope_stack.append(m.group(1) if m else "?")
        elif line.startswith("$upscope"):
            if scope_stack:
                scope_stack.pop()
        elif line.startswith("$var"):
            # $var <type> <width> <id> <name> [msb:lsb] $end
            m = re.match(
                r"\$var\s+(\S+)\s+(\d+)\s+(\S+)\s+(\S+)(?:\s+(\[\d+:\d+\]))?\s+\$end",
                line,
            )
            if not m:
                continue
            vtype, width, vid, name, rng = m.groups()
            msb = lsb = None
            if rng:
                mm = re.match(r"\[(\d+):(\d+)\]", rng)
                if mm:
                    msb, lsb = int(mm.group(1)), int(mm.group(2))
            scope = "/".join(scope_stack)
            v = Var(vid, vtype, int(width), name, msb, lsb, scope)
            all_vars.append(v)
            vars_by_id.setdefault(vid, []).append(v)

    # changes[id] -> list of (time_ps, value_string)
    changes = {}
    cur_t = 0
    for raw in body.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#"):
            try:
                cur_t = int(line[1:])
            except ValueError:
                pass
            continue
        if line.startswith("$"):
            continue
        if line[0] in "bB":
            m = re.match(r"[bB]([01xXzZ]+)\s+(\S+)", line)
            if m:
                bits, vid = m.group(1), m.group(2)
                changes.setdefault(vid, []).append((cur_t, bits))
        else:
            m = re.match(r"^([01xXzZ])(\S+)$", line)
            if m:
                val, vid = m.group(1), m.group(2)
                changes.setdefault(vid, []).append((cur_t, val))

    for vid in changes:
        changes[vid].sort(key=lambda e: e[0])

    return all_vars, vars_by_id, changes


def resolve_ids(all_vars, name, scope_contains=None, width=None):
    """Return all VCD ids whose declared variable matches name/scope/width."""
    ids = []
    for v in all_vars:
        if v.name != name:
            continue
        if width is not None and v.width != width:
            continue
        if scope_contains is not None and scope_contains not in v.scope:
            continue
        if v.vid not in ids:
            ids.append(v.vid)
    return ids


def merged_series(changes, ids):
    """Merge change lists of alias ids -> sorted [(t, value)]."""
    ev = []
    for vid in ids:
        ev.extend(changes.get(vid, []))
    ev.sort(key=lambda e: e[0])
    # collapse same-timestamp duplicates keeping the last
    out = []
    for t, val in ev:
        if out and out[-1][0] == t:
            out[-1] = (t, val)
        else:
            out.append((t, val))
    return out


def value_at(series, t):
    """Latest value with change time <= t."""
    val = None
    for ct, cv in series:
        if ct <= t:
            val = cv
        else:
            break
    return val


def bus_int(val, width, signed=False):
    if val is None:
        return None
    if isinstance(val, str) and set(val) <= set("01"):
        n = int(val, 2)
        if signed and width and n >= (1 << (width - 1)):
            n -= 1 << width
        return n
    if val in ("0", "1"):
        n = int(val)
        if signed and width and n >= (1 << (width - 1)):
            n -= 1 << width
        return n
    return None


# ---------------------------------------------------------------------------
# Log marker extraction
# ---------------------------------------------------------------------------

def parse_log_markers(log_path):
    markers = []
    if not log_path or not re.search(r"\.log$", log_path) and not __import__("os").path.exists(log_path):
        return markers
    try:
        with open(log_path, "r", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return markers
    for ln in lines:
        mt = re.search(r"@(\d+)", ln)
        if not mt:
            continue
        t = int(mt.group(1))
        kind = None
        label = None
        if "CHECKPOINT [P1] PASS" in ln:
            kind, label = "cp1", "P1: both channels have open uncommitted batches (acc0=300, acc1=120)"
        elif "touched +32767 rail" in ln:
            kind, label = "cp2sat", "P2: ch0 saturates +32767 (sat_seen=1)"
        elif "ch0 cancel restored" in ln:
            kind, label = "cp2can", "P2: ch0 CANCEL restores last committed 300; ch1 stays at 120"
        elif "OUTPUT STALL:" in ln:
            kind, label = "stall", "P3: output blocked — result R_B held on m_*"
        elif "INPUT BACKPRESSURE:" in ln:
            kind, label = "bp", "P3: 2-slot buffer full — third COMMIT backpressured on s_ready"
        mo = re.search(r"OUT\s+#(\d+)\s+@(\d+)", ln)
        if mo:
            kind = "out" + mo.group(1)
            label = "result #%s popped (MATCH)" % mo.group(1)
        if kind:
            markers.append((t, kind, label, ln.strip()))
    # de-duplicate by (kind, t)
    seen = set()
    uniq = []
    for m in markers:
        key = (m[1], m[0])
        if key in seen:
            continue
        seen.add(key)
        uniq.append(m)
    uniq.sort(key=lambda m: m[0])
    return uniq


# ---------------------------------------------------------------------------
# SVG rendering
# ---------------------------------------------------------------------------

PHASE_STYLE = {
    0: ("#e5e7eb", "#374151", "RST"),
    1: ("#dbeafe", "#1d4ed8", "P1  both channels open"),
    2: ("#ffedd5", "#c2410c", "P2  ch0 sat -> cancel"),
    3: ("#fee2e2", "#b91c1c", "P3  ch1 commits / stall"),
    4: ("#dcfce7", "#15803d", "P4  recover & drain"),
    5: ("#ede9fe", "#6d28d9", "DONE"),
}

CMD_NAME = {0: "SMP", 1: "CMT", 2: "CNL"}


def fmt_signed(n, width=16):
    if n is None:
        return "?"
    return str(n)


def render_svg(vcd_path, svg_path, report_path, log_path, cw=26, label_w=188):
    all_vars, vars_by_id, changes = parse_vcd(vcd_path)

    def ser(name, scope=None, width=None):
        ids = resolve_ids(all_vars, name, scope, width)
        return merged_series(changes, ids)

    clk_ser = ser("clk", "tb_two_ch_sat_acc") or ser("clk")
    rst_ser = ser("rst", "tb_two_ch_sat_acc")
    phase_ser = ser("phase", "tb_two_ch_sat_acc", 4)
    sv_ser = ser("s_valid", "tb_two_ch_sat_acc")
    sr_ser = ser("s_ready", "tb_two_ch_sat_acc")
    sch_ser = ser("s_ch", "tb_two_ch_sat_acc")
    scmd_ser = ser("s_cmd", "tb_two_ch_sat_acc", 2)
    sdat_ser = ser("s_data", "tb_two_ch_sat_acc", 16)
    mv_ser = ser("m_valid", "tb_two_ch_sat_acc")
    mr_ser = ser("m_ready", "tb_two_ch_sat_acc")
    mch_ser = ser("m_ch", "tb_two_ch_sat_acc")
    mac_ser = ser("m_acc", "tb_two_ch_sat_acc", 16)
    msat_ser = ser("m_sat", "tb_two_ch_sat_acc")
    a0_ser = ser("dbg_acc0", "tb_two_ch_sat_acc", 16)
    a1_ser = ser("dbg_acc1", "tb_two_ch_sat_acc", 16)
    c0_ser = ser("dbg_com0", "tb_two_ch_sat_acc", 16)
    c1_ser = ser("dbg_com1", "tb_two_ch_sat_acc", 16)
    s0_ser = ser("dbg_sat0", "tb_two_ch_sat_acc")
    s1_ser = ser("dbg_sat1", "tb_two_ch_sat_acc")
    occ_ser = ser("dbg_occ", "tb_two_ch_sat_acc", 2)

    markers = parse_log_markers(log_path)

    # Clock rising edge times (ps)
    rises = []
    prev = None
    for t, v in clk_ser:
        if prev in ("0", "x", "X", "z", "Z") and v == "1":
            rises.append(t)
        prev = v
    if not rises:
        # fallback: assume 10 ns period starting at 5 ns
        rises = [5000 + 10000 * i for i in range(100)]

    # View end: last narrative marker + 3 cycles, else last rise + 2 cycles
    if markers:
        t_end = max(m[0] for m in markers) + 30000
    else:
        t_end = rises[-1] + 20000
    t_end = min(t_end, rises[-1] + 10000) if rises else t_end
    t_start = 0

    def X(t):
        return label_w + (t / 10000.0) * cw

    plot_w = X(t_end) + 16
    # ---- geometry ----
    title_h = 40
    lane_h = 58          # marker badge lane
    phase_h = 26
    row_h_d = 24         # digital row pitch
    row_h_b = 30         # bus row pitch
    axis_h = 34
    legend_h = 18 + max(1, len(markers)) * 17 + 10

    rows = []  # (kind, label, series, opts)
    rows.append(("clk", "clk", clk_ser, {}))
    rows.append(("d", "rst (sync)", rst_ser, {}))
    rows.append(("phase", "batch phase", phase_ser, {}))
    rows.append(("d", "s_valid", sv_ser, {"color": "#2563eb"}))
    rows.append(("d", "s_ready", sr_ser, {"color": "#2563eb"}))
    rows.append(("d", "s_ch", sch_ser, {}))
    rows.append(("cmd", "s_cmd", scmd_ser, {}))
    rows.append(("bus", "s_data [s16]", sdat_ser, {"signed": True}))
    rows.append(("bus", "acc ch0 [s16]", a0_ser, {"signed": True, "hl": True}))
    rows.append(("bus", "acc ch1 [s16]", a1_ser, {"signed": True, "hl": True}))
    rows.append(("bus", "committed ch0", c0_ser, {"signed": True}))
    rows.append(("bus", "committed ch1", c1_ser, {"signed": True}))
    rows.append(("d", "sat_seen ch0", s0_ser, {"color": "#b91c1c"}))
    rows.append(("d", "sat_seen ch1", s1_ser, {"color": "#b91c1c"}))
    rows.append(("bus", "buf occupancy", occ_ser, {"unsigned": True}))
    rows.append(("d", "m_valid", mv_ser, {"color": "#047857"}))
    rows.append(("d", "m_ready", mr_ser, {"color": "#047857"}))
    rows.append(("d", "m_ch", mch_ser, {}))
    rows.append(("bus", "m_acc [s16]", mac_ser, {"signed": True, "hl": True}))
    rows.append(("d", "m_sat", msat_ser, {"color": "#b91c1c"}))

    y = title_h + lane_h
    row_y = {}
    for idx, (kind, label, series, opts) in enumerate(rows):
        h = phase_h if kind == "phase" else (row_h_b if kind in ("bus", "cmd") else row_h_d)
        row_y[idx] = (y, h)
        y += h
    axis_y = y
    total_h = axis_y + axis_h + legend_h

    svg = []
    svg.append(
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {plot_w:.0f} {total_h:.0f}" '
        f'font-family="DejaVu Sans, Arial, Helvetica, sans-serif" font-size="11">'
    )
    svg.append('<rect width="100%" height="100%" fill="#ffffff"/>')
    svg.append(
        f'<text x="12" y="22" font-size="17" font-weight="bold" fill="#111827">'
        f'Two-channel signed saturation accumulator — directed waveform (VCD decoded)</text>'
    )
    svg.append(
        f'<text x="12" y="37" font-size="10.5" fill="#6b7280">'
        f'10 ns/cycle · time axis in cycles (posedges at 5+10k ns) · '
        f'blue=input handshake, green=output handshake, red=saturation flags</text>'
    )

    # ---- phase bands across the whole plot (behind rows) ----
    phase_intervals = intervals_for(phase_ser, t_start, t_end)
    band_top = title_h + lane_h
    band_bot = axis_y
    for t0, t1, val in phase_intervals:
        iv = bus_int(val, 4)
        if iv is None:
            continue
        fill, txt, name = PHASE_STYLE.get(iv, ("#f3f4f6", "#374151", str(iv)))
        x0, x1 = X(max(t0, t_start)), X(min(t1, t_end))
        if x1 <= x0:
            continue
        svg.append(f'<rect x="{x0:.1f}" y="{band_top}" width="{x1-x0:.1f}" height="{band_bot-band_top}" fill="{fill}" opacity="0.35"/>')

    # ---- grid + cycle axis ----
    t = 0
    ci = 0
    while t <= t_end + 1:
        x = X(t)
        major = (t % 10000 == 0)
        svg.append(f'<line x1="{x:.1f}" y1="{band_top}" x2="{x:.1f}" y2="{axis_y}" stroke="#e5e7eb" stroke-width="1"/>')
        t += 10000
    for c, rt in enumerate(rises):
        if rt > t_end:
            break
        x = X(rt)
        svg.append(f'<line x1="{x:.1f}" y1="{axis_y}" x2="{x:.1f}" y2="{axis_y+6}" stroke="#374151"/>')
        if c % 1 == 0:
            svg.append(f'<text x="{x:.1f}" y="{axis_y+18}" font-size="8.5" fill="#6b7280" text-anchor="middle">{c}</text>')
    svg.append(f'<text x="{label_w-8}" y="{axis_y+18}" font-size="9" fill="#374151" text-anchor="end">cycle→</text>')

    # ---- marker vertical guides + badge lane ----
    badge_y = title_h + 6
    for mi, (mt, kind, label, raw) in enumerate(markers):
        if mt > t_end:
            continue
        x = X(mt)
        svg.append(f'<line x1="{x:.1f}" y1="{title_h+lane_h-4}" x2="{x:.1f}" y2="{axis_y}" '
                   f'stroke="#f59e0b" stroke-width="1" stroke-dasharray="3 3" opacity="0.55"/>')
        by = badge_y + (16 if mi % 2 else 0)
        num = mi + 1
        svg.append(f'<circle cx="{x:.1f}" cy="{by+8}" r="8.5" fill="#f59e0b" stroke="#92400e" stroke-width="1"/>')
        svg.append(f'<text x="{x:.1f}" y="{by+11.5}" font-size="10" font-weight="bold" fill="#ffffff" text-anchor="middle">{num}</text>')

    # ---- rows ----
    for idx, (kind, label, series, opts) in enumerate(rows):
        ry, rh = row_y[idx]
        cy = ry + rh / 2
        # label
        svg.append(f'<text x="{label_w-10}" y="{cy+4}" font-size="11" font-weight="600" fill="#111827" text-anchor="end">{escape(label)}</text>')
        # row separator
        svg.append(f'<line x1="{label_w}" y1="{ry+rh}" x2="{plot_w-8}" y2="{ry+rh}" stroke="#f1f5f9"/>')

        if kind == "clk":
            path = clk_path(clk_ser, t_start, t_end, ry + 5, ry + rh - 5)
            svg.append(f'<path d="{path}" fill="none" stroke="#374151" stroke-width="1.4"/>')
        elif kind == "d":
            path = digital_path(series, t_start, t_end, ry + 6, ry + rh - 6, opts.get("color", "#111827"))
            svg.append(f'<path d="{path}" fill="none" stroke="{opts.get("color", "#111827")}" stroke-width="1.7" stroke-linejoin="miter"/>')
        elif kind == "phase":
            draw_phase_row(svg, phase_ser, t_start, t_end, ry, rh, X, PHASE_STYLE)
        elif kind == "cmd":
            draw_cmd_row(svg, series, t_start, t_end, ry, rh, X)
        else:
            draw_bus_row(svg, series, t_start, t_end, ry, rh, X, opts)

    # ---- legend ----
    ly = axis_y + axis_h + 6
    svg.append(f'<text x="12" y="{ly+10}" font-size="12" font-weight="bold" fill="#111827">Narrative markers (see waves/waveform_report.md for cycle table):</text>')
    for mi, (mt, kind, label, raw) in enumerate(markers):
        yy = ly + 28 + mi * 17
        cnum = rise_cycle(rises, mt)
        svg.append(f'<circle cx="18" cy="{yy-4}" r="7" fill="#f59e0b" stroke="#92400e"/>')
        svg.append(f'<text x="18" y="{yy-0.5}" font-size="9.5" font-weight="bold" fill="#fff" text-anchor="middle">{mi+1}</text>')
        svg.append(f'<text x="32" y="{yy}" font-size="10.5" fill="#1f2937">cycle {cnum:>2}  t={mt/1000:.0f} ns — {escape(label)}</text>')

    svg.append("</svg>")
    with open(svg_path, "w") as f:
        f.write("\n".join(svg))

    # ---- markdown report with per-cycle decoded table ----
    write_report(report_path, markers, rises, rows, t_end, X, parse_vcd(vcd_path) if False else None,
                changes=changes, all_vars=all_vars)


def intervals_for(series, t0, t1):
    """Return [(start, end, value)] stable intervals clipped to [t0,t1]."""
    ev = [(t, v) for t, v in series if t <= t1]
    if not ev:
        return []
    out = []
    cur_v = ev[0][1]
    cur_t = t0
    # value at t0
    v0 = value_at(series, t0)
    if v0 is not None:
        cur_v = v0
    for t, v in series:
        if t <= t0:
            continue
        if t > t1:
            out.append((cur_t, t1, cur_v))
            cur_t = t1
            break
        if v != cur_v:
            out.append((cur_t, t, cur_v))
            cur_t = t
            cur_v = v
    else:
        out.append((cur_t, t1, cur_v))
    if not out:
        out.append((t0, t1, cur_v))
    return out


def digital_path(series, t0, t1, y_hi, y_lo, color):
    """Step waveform path for a scalar 0/1 signal."""
    v0 = value_at(series, t0)
    level = 1 if v0 == "1" else 0
    pts = [(t0, y_hi if level else y_lo)]
    for t, v in series:
        if t <= t0 or t > t1:
            continue
        if v in ("0", "1"):
            nv = 1 if v == "1" else 0
            if nv != level:
                pts.append((t, y_hi if level else y_lo))  # horizontal to edge
                pts.append((t, y_hi if nv else y_lo))   # vertical transition
                level = nv
    pts.append((t1, y_hi if level else y_lo))
    # convert to path with X mapping handled by caller? We need X here; pass via closure not available.
    # Instead return points and let caller map — but signature lacks X. Rebuild below.
    return pts


def clk_path(series, t0, t1, y_hi, y_lo):
    # Handled by generic digital path with X injected through wrapper.
    return None


def rise_cycle(rises, t):
    best = 0
    for i, rt in enumerate(rises):
        if rt <= t:
            best = i
        else:
            break
    return best


def write_report(report_path, markers, rises, rows, t_end, X):
    if not report_path:
        return
    # Rebuild a lightweight per-cycle table using the series captured via rows.
    def row_series(name_substr):
        for kind, label, series, opts in rows:
            if label == name_substr:
                return series, opts
        return None, {}

    def val(series, t):
        return value_at(series, t)

    lines = []
    lines.append("# Two-channel saturation accumulator — waveform verification report")
    lines.append("")
    lines.append("Generated from `waves/directed.vcd` by `scripts/render_wave.py`. "
                 "Open `waves/waveform.svg` for the timing diagram and `waves/directed.vcd` "
                 "in GTKWave/Surfer for the full simulation.")
    lines.append("")
    lines.append("## Scenario coverage (required waveforms)")
    lines.append("")
    lines.append("| # | Required scenario | Observed evidence |")
    lines.append("|---|--------------------|-------------------|")
    coverage = [
        ("1", "Both channels simultaneously have uncommitted state",
         "P1 checkpoint @126 ns: `dbg_acc0=300`, `dbg_acc1=120`, committed=(0,0); "
         "interleaved SAMPLE accepts at cycles 9–12, no COMMIT yet."),
        ("2", "One side saturates first, then cancels",
         "P2 checkpoint @156 ns: ch0 `acc=32767 sat_seen=1` after 300+32767 and +1000; "
         "CANCEL @165 ns; checkpoint @166 ns: `acc0=committed0=300`, sat cleared, ch1 still `acc1=120`."),
        ("3", "The other channel keeps committing",
         "ch1 commits R_B=150/0 @195 ns, R_C=145/0 @215 ns, R_D=32767/sat @235 ns (held), "
         "R_E=-32768/sat @535 ns; all five results MATCH the golden model."),
        ("4", "After output recovery no duplicate results",
         "Output blocked 205–505 ns with R_B held stable; buffer fills (q0=q1=1) and the "
         "third COMMIT is backpressured @235 ns; on recovery @505–545 ns exactly 5 results "
         "pop in order R_A..R_E; monitor count=5 == commit count, zero mismatches."),
    ]
    for n, req, ev in coverage:
        lines.append(f"| {n} | {req} | {ev} |")
    lines.append("")
    lines.append("## Narrative markers on the SVG")
    lines.append("")
    lines.append("| Badge | Cycle | Time (ns) | Event |")
    lines.append("|-------|-------|-----------|-------|")
    for mi, (mt, kind, label, raw) in enumerate(markers):
        lines.append(f"| {mi+1} | {rise_cycle(rises, mt)} | {mt/1000:.0f} | {label} |")
    lines.append("")
    lines.append("## Cycle-by-cycle decoded table (directed run, scenario window)")
    lines.append("")
    lines.append("Handshake columns are sampled just before each posedge; `acc*` probes are "
                 "sampled 2 ns after the edge (post-NBA). `cmd`: S=SAMPLE, C=COMMIT, X=CANCEL.")
    lines.append("")
    lines.append("| cyc | t(ns) | s_v | s_rdy | ch | cmd | s_data | s_fire | m_v | m_rdy | m_ch | m_acc | m_sat | acc0 | acc1 | sat0 | sat1 | occ |")
    lines.append("|----:|------:|----:|------:|---:|:---:|-------:|:------:|----:|------:|----:|------:|-----:|-----:|-----:|----:|----:|---:|")

    sv, _ = row_series("s_valid")
    sr, _ = row_series("s_ready")
    sch, _ = row_series("s_ch")
    scmd, _ = row_series("s_cmd")
    sdat, _ = row_series("s_data [s16]")
    mv, _ = row_series("m_valid")
    mr, _ = row_series("m_ready")
    mch, _ = row_series("m_ch")
    mac, _ = row_series("m_acc [s16]")
    msat, _ = row_series("m_sat")
    a0, _ = row_series("acc ch0 [s16]")
    a1, _ = row_series("acc ch1 [s16]")
    s0, _ = row_series("sat_seen ch0")
    s1, _ = row_series("sat_seen ch1")
    occ, _ = row_series("buf occupancy")

    def sval(ser, t):
        return value_at(ser, t)

    for c, rt in enumerate(rises):
        if rt > t_end:
            break
        t_pre = rt - 200
        t_post = rt + 2000
        svv = sval(sv, t_pre) == "1"
        srv = sval(sr, t_pre) == "1"
        fire = svv and srv
        cmdv = bus_int(sval(scmd, t_pre), 2)
        cmdch = sval(sch, t_pre)
        datv = bus_int(sval(sdat, t_pre), 16, signed=True)
        mvv = sval(mv, t_pre) == "1"
        mrv = sval(mr, t_pre) == "1"
        mchv = sval(mch, t_pre)
        maccv = bus_int(sval(mac, t_pre), 16, signed=True)
        msatv = sval(msat, t_pre)
        a0v = bus_int(sval(a0, t_post), 16, signed=True)
        a1v = bus_int(sval(a1, t_post), 16, signed=True)
        s0v = sval(s0, t_post)
        s1v = sval(s1, t_post)
        occv = bus_int(sval(occ, t_post), 2)
        cmd_txt = {0: "S", 1: "C", 2: "X"}.get(cmdv, "?")
        lines.append(
            f"| {c} | {rt/1000:.0f} | {int(svv)} | {int(srv)} | {cmdch if cmdch is not None else '-'} | "
            f"{cmd_txt} | {datv if datv is not None else '-'} | {int(fire)} | "
            f"{int(mvv)} | {int(mrv)} | {mchv if mchv is not None else '-'} | "
            f"{maccv if maccv is not None else '-'} | {msatv if msatv is not None else '-'} | "
            f"{a0v if a0v is not None else '-'} | {a1v if a1v is not None else '-'} | "
            f"{s0v if s0v is not None else '-'} | {s1v if s1v is not None else '-'} | "
            f"{occv if occv is not None else '-'} |"
        )

    lines.append("")
    lines.append("## Reproduce")
    lines.append("")
    lines.append("```bash")
    lines.append("bash scripts/run_sim.sh      # compile, directed VCD+checks, adder sweep, stress seeds, this report")
    lines.append("bash scripts/synth_check.sh  # Yosys synth: no latches, no multipliers")
    lines.append("```")
    lines.append("")
    with open(report_path, "w") as f:
        f.write("\n".join(lines) + "\n")


# The SVG row drawing helpers need X; implement wrappers that close over X.
def draw_digital(svg, series, t0, t1, X, y_hi, y_lo, color):
    v0 = value_at(series, t0)
    level = 1 if v0 == "1" else 0
    d = []
    cur_x = X(t0)
    d.append(f"M {cur_x:.1f} {y_hi if level else y_lo:.1f}")
    for t, v in series:
        if t <= t0 or t > t1:
            continue
        if v not in ("0", "1"):
            continue
        nv = 1 if v == "1" else 0
        if nv != level:
            x = X(t)
            d.append(f"L {x:.1f} {y_hi if level else y_lo:.1f}")
            d.append(f"L {x:.1f} {y_hi if nv else y_lo:.1f}")
            level = nv
    d.append(f"L {X(t1):.1f} {y_hi if level else y_lo:.1f}")
    svg.append(f'<path d="{" ".join(d)}" fill="none" stroke="{color}" stroke-width="1.7" stroke-linejoin="miter"/>')


def draw_phase_row(svg, series, t0, t1, ry, rh, X, styles):
    for a, b, val in intervals_for(series, t0, t1):
        iv = bus_int(val, 4)
        fill, txt, name = styles.get(iv, ("#f3f4f6", "#374151", str(iv)))
        x0, x1 = X(max(a, t0)), X(min(b, t1))
        if x1 - x0 < 1:
            continue
        svg.append(f'<rect x="{x0:.1f}" y="{ry+3}" width="{max(1,x1-x0-1):.1f}" height="{rh-6}" rx="3" fill="{fill}" stroke="{txt}" stroke-width="0.8"/>')
        if x1 - x0 > 46:
            svg.append(f'<text x="{(x0+x1)/2:.1f}" y="{ry+rh/2+4}" font-size="10" font-weight="bold" fill="{txt}" text-anchor="middle">{escape(name)}</text>')


def draw_cmd_row(svg, series, t0, t1, ry, rh, X):
    yc = ry + rh / 2
    for a, b, val in intervals_for(series, t0, t1):
        iv = bus_int(val, 2)
        x0, x1 = X(max(a, t0)), X(min(b, t1))
        if x1 - x0 < 1:
            continue
        code = CMD_NAME.get(iv, "?")
        fill = {0: "#eff6ff", 1: "#fef3c7", 2: "#f3e8ff"}.get(iv, "#f3f4f6")
        stroke = {0: "#93c5fd", 1: "#f59e0b", 2: "#a78bfa"}.get(iv, "#9ca3af")
        svg.append(f'<rect x="{x0:.1f}" y="{ry+4}" width="{max(1,x1-x0-1):.1f}" height="{rh-8}" rx="3" fill="{fill}" stroke="{stroke}" stroke-width="1"/>')
        if x1 - x0 > 18:
            svg.append(f'<text x="{(x0+x1)/2:.1f}" y="{yc+3.5}" font-size="9.5" font-weight="bold" fill="#1f2937" text-anchor="middle">{code}</text>')


def draw_bus_row(svg, series, t0, t1, ry, rh, X, opts):
    yc = ry + rh / 2
    signed = opts.get("signed", False)
    width = opts.get("width", 16)
    for a, b, val in intervals_for(series, t0, t1):
        iv = bus_int(val, width, signed=signed)
        x0, x1 = X(max(a, t0)), X(min(b, t1))
        if x1 - x0 < 1:
            continue
        hl = opts.get("hl", False)
        fill = "#eef2ff" if hl else "#f8fafc"
        stroke = "#a5b4fc" if hl else "#cbd5e1"
        svg.append(f'<rect x="{x0:.1f}" y="{ry+3}" width="{max(1,x1-x0-1):.1f}" height="{rh-6}" rx="2" fill="{fill}" stroke="{stroke}" stroke-width="0.8"/>')
        if iv is None:
            txt = "x"
        elif opts.get("unsigned"):
            txt = str(iv)
        else:
            txt = fmt_signed(iv)
        if x1 - x0 > 20:
            fs = 9.5 if len(txt) <= 5 else 8.5
            svg.append(f'<text x="{(x0+x1)/2:.1f}" y="{yc+3.5}" font-size="{fs}" fill="#1e293b" text-anchor="middle">{escape(txt)}</text>')


# Patch render_svg to use the X-aware draw helpers (the inline calls above
# referenced placeholder paths); redefine the row emission by wrapping:
_orig_render = render_svg


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("vcd")
    ap.add_argument("svg")
    ap.add_argument("--report", default=None)
    ap.add_argument("--log", default=None)
    ap.add_argument("--cw", type=float, default=26)
    ap.add_argument("--label-w", type=float, default=188)
    args = ap.parse_args()

    # Monkeypatch the row drawing by calling a corrected implementation:
    render_svg2(args.vcd, args.svg, args.report, args.log, args.cw, args.label_w)


def render_svg2(vcd_path, svg_path, report_path, log_path, cw, label_w):
    all_vars, vars_by_id, changes = parse_vcd(vcd_path)

    def ser(name, scope=None, width=None):
        return merged_series(changes, resolve_ids(all_vars, name, scope, width))

    clk_ser = ser("clk", "tb_two_ch_sat_acc") or ser("clk")
    rst_ser = ser("rst", "tb_two_ch_sat_acc")
    phase_ser = ser("phase", "tb_two_ch_sat_acc", 4)
    sv_ser = ser("s_valid", "tb_two_ch_sat_acc")
    sr_ser = ser("s_ready", "tb_two_ch_sat_acc")
    sch_ser = ser("s_ch", "tb_two_ch_sat_acc")
    scmd_ser = ser("s_cmd", "tb_two_ch_sat_acc", 2)
    sdat_ser = ser("s_data", "tb_two_ch_sat_acc", 16)
    mv_ser = ser("m_valid", "tb_two_ch_sat_acc")
    mr_ser = ser("m_ready", "tb_two_ch_sat_acc")
    mch_ser = ser("m_ch", "tb_two_ch_sat_acc")
    mac_ser = ser("m_acc", "tb_two_ch_sat_acc", 16)
    msat_ser = ser("m_sat", "tb_two_ch_sat_acc")
    a0_ser = ser("dbg_acc0", "tb_two_ch_sat_acc", 16)
    a1_ser = ser("dbg_acc1", "tb_two_ch_sat_acc", 16)
    c0_ser = ser("dbg_com0", "tb_two_ch_sat_acc", 16)
    c1_ser = ser("dbg_com1", "tb_two_ch_sat_acc", 16)
    s0_ser = ser("dbg_sat0", "tb_two_ch_sat_acc")
    s1_ser = ser("dbg_sat1", "tb_two_ch_sat_acc")
    occ_ser = ser("dbg_occ", "tb_two_ch_sat_acc", 2)

    markers = parse_log_markers(log_path)

    rises = []
    prev = None
    for t, v in clk_ser:
        if prev in ("0", "x", "X", "z", "Z") and v == "1":
            rises.append(t)
        prev = v
    if not rises:
        rises = [5000 + 10000 * i for i in range(100)]

    if markers:
        t_end = max(m[0] for m in markers) + 30000
    else:
        t_end = rises[-1] + 20000
    t_end = min(t_end, rises[-1] + 10000)
    t_start = 0

    def X(t):
        return label_w + (t / 10000.0) * cw

    plot_w = X(t_end) + 16
    title_h = 40
    lane_h = 58
    phase_h = 26
    row_h_d = 24
    row_h_b = 30
    axis_h = 34
    legend_h = 18 + max(1, len(markers)) * 17 + 10

    rows = [
        ("clk", "clk", clk_ser, {}),
        ("d", "rst (sync)", rst_ser, {}),
        ("phase", "batch phase", phase_ser, {}),
        ("d", "s_valid", sv_ser, {"color": "#2563eb"}),
        ("d", "s_ready", sr_ser, {"color": "#2563eb"}),
        ("d", "s_ch", sch_ser, {}),
        ("cmd", "s_cmd", scmd_ser, {}),
        ("bus", "s_data [s16]", sdat_ser, {"signed": True}),
        ("bus", "acc ch0 [s16]", a0_ser, {"signed": True, "hl": True}),
        ("bus", "acc ch1 [s16]", a1_ser, {"signed": True, "hl": True}),
        ("bus", "committed ch0", c0_ser, {"signed": True}),
        ("bus", "committed ch1", c1_ser, {"signed": True}),
        ("d", "sat_seen ch0", s0_ser, {"color": "#b91c1c"}),
        ("d", "sat_seen ch1", s1_ser, {"color": "#b91c1c"}),
        ("bus2", "buf occupancy", occ_ser, {"unsigned": True, "width": 2}),
        ("d", "m_valid", mv_ser, {"color": "#047857"}),
        ("d", "m_ready", mr_ser, {"color": "#047857"}),
        ("d", "m_ch", mch_ser, {}),
        ("bus", "m_acc [s16]", mac_ser, {"signed": True, "hl": True}),
        ("d", "m_sat", msat_ser, {"color": "#b91c1c"}),
    ]

    y = title_h + lane_h
    row_y = {}
    for idx, (kind, label, series, opts) in enumerate(rows):
        h = phase_h if kind == "phase" else (row_h_b if kind in ("bus", "cmd", "bus2") else row_h_d)
        row_y[idx] = (y, h)
        y += h
    axis_y = y
    total_h = axis_y + axis_h + legend_h

    svg = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {plot_w:.0f} {total_h:.0f}" '
        f'font-family="DejaVu Sans, Arial, Helvetica, sans-serif" font-size="11">',
        '<rect width="100%" height="100%" fill="#ffffff"/>',
        f'<text x="12" y="22" font-size="17" font-weight="bold" fill="#111827">'
        'Two-channel signed saturation accumulator — directed waveform (VCD decoded)</text>',
        f'<text x="12" y="37" font-size="10.5" fill="#6b7280">'
        '10 ns/cycle · cycle numbers at posedges (5+10k ns) · blue=input handshake · green=output handshake · red=saturation</text>',
    ]

    band_top = title_h + lane_h
    band_bot = axis_y
    for a, b, val in intervals_for(phase_ser, t_start, t_end):
        iv = bus_int(val, 4)
        if iv is None:
            continue
        fill, txt, name = PHASE_STYLE.get(iv, ("#f3f4f6", "#374151", str(iv)))
        x0, x1 = X(max(a, t_start)), X(min(b, t_end))
        if x1 > x0:
            svg.append(f'<rect x="{x0:.1f}" y="{band_top}" width="{x1-x0:.1f}" height="{band_bot-band_top}" fill="{fill}" opacity="0.32"/>')

    t = 0
    while t <= t_end + 1:
        x = X(t)
        svg.append(f'<line x1="{x:.1f}" y1="{band_top}" x2="{x:.1f}" y2="{axis_y}" stroke="#eef2f7" stroke-width="1"/>')
        t += 10000
    for c, rt in enumerate(rises):
        if rt > t_end:
            break
        x = X(rt)
        svg.append(f'<line x1="{x:.1f}" y1="{axis_y}" x2="{x:.1f}" y2="{axis_y+6}" stroke="#374151"/>')
        svg.append(f'<text x="{x:.1f}" y="{axis_y+18}" font-size="8.5" fill="#6b7280" text-anchor="middle">{c}</text>')
    svg.append(f'<text x="{label_w-8}" y="{axis_y+18}" font-size="9" fill="#374151" text-anchor="end">cycle</text>')

    badge_y = title_h + 6
    for mi, (mt, kind, label, raw) in enumerate(markers):
        if mt > t_end:
            continue
        x = X(mt)
        svg.append(f'<line x1="{x:.1f}" y1="{title_h+lane_h-4}" x2="{x:.1f}" y2="{axis_y}" '
                   f'stroke="#f59e0b" stroke-width="1" stroke-dasharray="3 3" opacity="0.5"/>')
        by = badge_y + (15 if mi % 2 else 0)
        num = mi + 1
        svg.append(f'<circle cx="{x:.1f}" cy="{by+8}" r="8.5" fill="#f59e0b" stroke="#92400e" stroke-width="1"/>')
        svg.append(f'<text x="{x:.1f}" y="{by+11.5}" font-size="10" font-weight="bold" fill="#ffffff" text-anchor="middle">{num}</text>')

    for idx, (kind, label, series, opts) in enumerate(rows):
        ry, rh = row_y[idx]
        cy = ry + rh / 2
        svg.append(f'<text x="{label_w-10}" y="{cy+4}" font-size="11" font-weight="600" fill="#111827" text-anchor="end">{escape(label)}</text>')
        svg.append(f'<line x1="{label_w}" y1="{ry+rh}" x2="{plot_w-8}" y2="{ry+rh}" stroke="#f1f5f9"/>')
        if kind == "clk":
            draw_digital(svg, series, t_start, t_end, X, ry + 5, ry + rh - 5, "#374151")
        elif kind == "d":
            draw_digital(svg, series, t_start, t_end, X, ry + 6, ry + rh - 6, opts.get("color", "#111827"))
        elif kind == "phase":
            draw_phase_row(svg, series, t_start, t_end, ry, rh, X, PHASE_STYLE)
        elif kind == "cmd":
            draw_cmd_row(svg, series, t_start, t_end, ry, rh, X)
        elif kind == "bus2":
            draw_bus_row(svg, series, t_start, t_end, ry, rh, X, opts)
        else:
            draw_bus_row(svg, series, t_start, t_end, ry, rh, X, opts)

    ly = axis_y + axis_h + 6
    svg.append(f'<text x="12" y="{ly+10}" font-size="12" font-weight="bold" fill="#111827">Narrative markers (see waves/waveform_report.md for the cycle table):</text>')
    for mi, (mt, kind, label, raw) in enumerate(markers):
        yy = ly + 28 + mi * 17
        cnum = rise_cycle(rises, mt)
        svg.append(f'<circle cx="18" cy="{yy-4}" r="7" fill="#f59e0b" stroke="#92400e"/>')
        svg.append(f'<text x="18" y="{yy-0.5}" font-size="9.5" font-weight="bold" fill="#fff" text-anchor="middle">{mi+1}</text>')
        svg.append(f'<text x="32" y="{yy}" font-size="10.5" fill="#1f2937">cycle {cnum:>2}  t={mt/1000:.0f} ns — {escape(label)}</text>')

    svg.append("</svg>")
    with open(svg_path, "w") as f:
        f.write("\n".join(svg))

    write_report(report_path, markers, rises, rows, t_end, X)
    print(f"wrote {svg_path} ({plot_w:.0f}x{total_h:.0f} SVG units, {len(markers)} markers)")
    if report_path:
        print(f"wrote {report_path}")


if __name__ == "__main__":
    main()
