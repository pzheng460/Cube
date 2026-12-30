"""Integrate proc.c and IOReport CSV intervals in the same CLOCK_UPTIME_RAW window."""
from math import isclose, isfinite


def _rows(lines, header):
    for line in lines:
        line = line.strip()
        if not line or line == header:
            continue
        row = line.split(",")
        if len(row) != 8:
            raise ValueError("Unexpected power or usage CSV layout")
        yield row


def stats(usage_lines, power_lines, lo_ns, hi_ns):
    """Time-weighted rates over [lo_ns, hi_ns). Missing domains return None.

    Samples count contributing intervals, including partially overlapping ones.
    Usage is process-only. IOReport CPU/GPU/ANE domains include all processes.
    """
    if hi_ns <= lo_ns:
        raise ValueError("Empty measurement window")
    duration = hi_ns - lo_ns
    result = {}
    usage_ns = usage_count = 0
    cpu = energy = footprint = 0.0
    prev = None
    for fields in _rows(usage_lines, "ns,phys,rss,lifetime_max,cpu_ns,energy_nj,instructions,cycles"):
        row = tuple(map(int, fields))
        if prev is not None:
            t0, t1 = prev[0], row[0]
            span = t1 - t0
            if span <= 0 or row[4] < prev[4] or row[5] < prev[5]:
                raise ValueError("Non-monotonic process counter")
            a, b = max(t0, lo_ns), min(t1, hi_ns)
            if b > a:
                ns = b - a
                usage_ns += ns
                usage_count += 1
                cpu += (row[4] - prev[4]) * ns / span
                energy += (row[5] - prev[5]) * ns / span
                # Average of the linearly interpolated footprint at both edges.
                fraction = ((a - t0) + (b - t0)) / (2 * span)
                footprint += ns * (prev[1] + (row[1] - prev[1]) * fraction)
        prev = row
    # CPU time and timestamps are ns. nJ / ns is exactly W.
    result.update(cpu_pct=100 * cpu / usage_ns if usage_ns else None,
                  phys_mib=footprint / usage_ns / (1 << 20) if usage_ns else None,
                  process_w=energy / usage_ns if usage_ns else None,
                  usage_samples=usage_count, process_samples=usage_count,
                  usage_coverage=usage_ns / duration)

    system_ns = system_count = 0
    prev_end = None
    totals = {name: [0.0, 0, 0] for name in ("cpu", "gpu", "ane")}
    for row in _rows(power_lines, "start_ns,end_ns,cpu_j,gpu_j,ane_j,cpu_w,gpu_w,ane_w"):
        t0, t1 = map(int, row[:2])
        if t1 <= t0 or (prev_end is not None and t0 < prev_end):
            raise ValueError("Overlapping or backwards IOReport samples")
        prev_end = t1
        ns = min(t1, hi_ns) - max(t0, lo_ns)
        if ns <= 0:
            continue
        system_count += 1
        system_ns += ns
        for i, name in enumerate(totals):
            if not row[2 + i] and not row[5 + i]:
                continue
            joules, watts = float(row[2 + i]), float(row[5 + i])
            if not (isfinite(joules) and joules >= 0 and isfinite(watts) and watts >= 0 and
                    isclose(joules * 1e9 / (t1 - t0), watts, abs_tol=1e-7)):
                raise ValueError(f"Inconsistent {name} energy and power units")
            total = totals[name]
            total[0] += joules * ns / (t1 - t0)
            total[1] += ns
            total[2] += 1
    result.update(power_samples=system_count, power_coverage=system_ns / duration)
    for name, (joules, ns, samples) in totals.items():
        result[name + "_w"] = joules * 1e9 / ns if ns else None
        result[name + "_samples"] = samples
        result[name + "_coverage"] = ns / duration
    return result
