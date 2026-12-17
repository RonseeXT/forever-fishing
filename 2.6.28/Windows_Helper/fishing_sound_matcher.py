# -*- coding: utf-8 -*-
"""Lightweight envelope-template matching for sampled process-loopback audio levels.

ProcessAudioCapture exposes the current process-loopback RMS dB level rather than
PCM samples. The helper samples that meter at 50 Hz and compares the time-varying
RMS envelope, not frequency spectra. It uses only the Python standard library.
"""
from __future__ import annotations

import json
import math
from pathlib import Path
from typing import Iterable

FRAME_MS = 20
FRAME_SECONDS = FRAME_MS / 1000.0


def load_templates(path: Path) -> list[dict]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("frame_ms") != FRAME_MS:
        raise ValueError(f"声音模板帧率不匹配：需要 {FRAME_MS} ms")
    templates = []
    for item in data.get("templates", []):
        values = [float(v) for v in item.get("values", [])]
        if len(values) < 60:
            continue
        templates.append({"name": str(item.get("name", "声音样本")), "values": values})
    if not templates:
        raise ValueError("声音模板文件没有可用样本")
    return templates


def normalize_envelope(values: Iterable[float]) -> list[float]:
    values = [float(v) for v in values]
    if not values:
        return []
    peak = max(values)
    return [max(-36.0, min(0.0, value - peak)) for value in values]


def pearson_similarity(a: list[float], b: list[float]) -> float:
    if len(a) != len(b) or len(a) < 3:
        return -1.0
    mean_a = sum(a) / len(a)
    mean_b = sum(b) / len(b)
    da = [value - mean_a for value in a]
    db = [value - mean_b for value in b]
    variance_a = sum(value * value for value in da)
    variance_b = sum(value * value for value in db)
    if variance_a <= 1e-9 or variance_b <= 1e-9:
        return -1.0
    covariance = sum(x * y for x, y in zip(da, db))
    return max(-1.0, min(1.0, covariance / math.sqrt(variance_a * variance_b)))


def best_template_match(
    input_window_db: Iterable[float],
    templates: list[dict],
    max_offset_frames: int = 10,
) -> tuple[str | None, float, int | None]:
    """Return (template name, similarity, best offset) for a recent envelope.

    Input windows are expected to be about 2.0 seconds (100 x 20 ms). Each
    1.8-second template is searched across a small onset-offset range to tolerate
    differences in the callback packet boundary and threshold-crossing time.
    """
    input_values = [float(v) for v in input_window_db]
    if len(input_values) < 60:
        return None, -1.0, None

    best_name = None
    best_score = -1.0
    best_offset = None
    for template in templates:
        reference = template["values"]
        frame_count = len(reference)
        if len(input_values) < frame_count:
            continue
        last_offset = min(max_offset_frames, len(input_values) - frame_count)
        for offset in range(last_offset + 1):
            segment = normalize_envelope(input_values[offset:offset + frame_count])
            score = pearson_similarity(segment, reference)
            if score > best_score:
                best_name = template["name"]
                best_score = score
                best_offset = offset
    return best_name, best_score, best_offset


def sample_level_window(points: list[tuple[float, float]], start_time: float,
                         frame_count: int, frame_seconds: float = FRAME_SECONDS) -> list[float] | None:
    """Resample timestamped packet dB values to an evenly spaced 50 Hz envelope."""
    if len(points) < 2:
        return None
    result: list[float] = []
    cursor = 0
    for index in range(frame_count):
        target = start_time + (index + 0.5) * frame_seconds
        while cursor + 1 < len(points) and points[cursor + 1][0] < target:
            cursor += 1
        if cursor + 1 >= len(points):
            return None
        t0, v0 = points[cursor]
        t1, v1 = points[cursor + 1]
        if target < t0 or t1 <= t0:
            return None
        ratio = max(0.0, min(1.0, (target - t0) / (t1 - t0)))
        result.append(v0 + (v1 - v0) * ratio)
    return result
