#!/usr/bin/env python3
"""Checks a hosted catalog before you push it.

    python3 catalog/validate.py                          the one version 1.1 and later read (catalog/v2)
    python3 catalog/validate.py catalog/templates.json   the one version 1.0 reads

The app runs the same kind of checks and quietly ignores a bad file (it keeps showing the last good
catalog), so a typo here can't break anyone's app. But then your change doesn't show up either, which
is hard to notice. Run this first.
"""
import json, re, sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "catalog" / "v2" / "templates.json"
MODEL_CONFIG = ROOT / "TrendFrame" / "Shared" / "Models" / "ModelConfig.swift"
MAX_BYTES, MIN_TEMPLATES, SCHEMA = 512 * 1024, 6, 1
ARTWORK = {"landscape", "portrait", "night"}
# What the app's ISO8601DateFormatter reads: a full date and time with a time zone.
DATE = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)")


def is_text(v): return isinstance(v, str)
def is_flag(v): return isinstance(v, bool)
def is_number(v): return isinstance(v, (int, float)) and not isinstance(v, bool)
def is_whole(v): return is_number(v) and v == int(v)
def is_texts(v): return isinstance(v, list) and all(map(is_text, v))


# Optional keys: leaving one out (or null) is fine, but the app skips the row if the type is wrong.
ROW_TYPES = {
    "tagline": (is_text, "text"), "best_for": (is_text, "text"), "social_proof": (is_text, "text"),
    "artwork": (is_text, "text"), "is_trending": (is_flag, "true or false"), "is_new": (is_flag, "true or false"),
    "is_early_access": (is_flag, "true or false"), "is_free": (is_flag, "true or false"),
    "provider_hints": (is_texts, "a list of text"), "credit_cost": (is_whole, "a whole number"),
}
CONFIG_TYPES = {
    "camera": (lambda v: isinstance(v, dict), "an object"), "intensity": (is_text, "text"),
    "effects": (is_texts, "a list of text"), "beat_sync": (is_flag, "true or false"),
    "bpm": (is_number, "a number"), "priority": (is_flag, "true or false"),
}
CAMERA_TYPES = {k: (is_number, "a number") for k in (
    "zoom_start", "zoom_end", "pan_x", "pan_y", "rotation_start", "rotation_end", "orbit_degrees", "orbit_radius")}


def wrong_types(values, types):
    return [f"{key} must be {want}, not {values[key]!r}" for key, (ok, want) in types.items()
            if values.get(key) is not None and not ok(values[key])]

errors, warnings = [], []
raw = CATALOG.read_bytes()
if len(raw) > MAX_BYTES:
    errors.append(f"file is {len(raw)} bytes; the app ignores files over {MAX_BYTES}")
try:
    data = json.loads(raw)
except json.JSONDecodeError as e:
    print(f"ERROR: not valid JSON: {e}")
    sys.exit(1)

if isinstance(data, list):
    rows, extras = data, {}
else:
    rows, extras = data.get("templates"), data
    if not isinstance(rows, list):
        print("ERROR: expected a list of templates, or an object with a \"templates\" list")
        sys.exit(1)
    version = extras.get("schema_version")
    if version is not None and not is_whole(version):
        errors.append(f"schema_version must be a whole number, not {version!r} (the app ignores the whole file)")
    elif version is not None and version > SCHEMA:
        errors.append(f"schema_version {extras['schema_version']} is newer than the app understands ({SCHEMA})")
    for key in ("updated_at", "next_refresh"):
        if key in extras and extras[key] is not None:
            try:
                if not is_text(extras[key]) or not DATE.fullmatch(extras[key]):
                    raise ValueError
                # The fraction doesn't matter here, and older Pythons only read some lengths of it.
                when = datetime.fromisoformat(re.sub(r"\.\d+", "", extras[key]).replace("Z", "+00:00"))
            except ValueError:
                errors.append(f"{key} must be a full date and time like 2026-12-28T05:00:00Z, not {extras[key]!r}")
                continue
            if key == "next_refresh" and when < datetime.now(timezone.utc):
                warnings.append("next_refresh is in the past: the app ignores it and counts down to Monday")

known = set(re.findall(r'static let \w+: MotionType = "([a-z_]+)"', MODEL_CONFIG.read_text())) if MODEL_CONFIG.exists() else set()
scenes = set(re.findall(r'static let \w+: SceneType = "([a-z_]+)"', MODEL_CONFIG.read_text())) if MODEL_CONFIG.exists() else set()
seen, good, free = set(), 0, 0
for i, row in enumerate(rows):
    label = f"row {i} ({row.get('id', '?') if isinstance(row, dict) else '?'})"
    if not isinstance(row, dict):
        errors.append(f"{label}: not an object"); continue
    rid, mc = row.get("id"), row.get("model_config")
    if not (is_text(rid) and rid and is_text(row.get("name")) and isinstance(mc, dict) and is_text(mc.get("motion_type"))):
        errors.append(f"{label}: needs id, name and model_config with a motion_type (the app skips this row)"); continue
    if rid in seen:
        errors.append(f"{label}: duplicate id (the app keeps only the first)"); continue
    seen.add(rid)
    duration = mc.get("duration_seconds")
    if not is_number(duration) or not 1 <= duration <= 20:
        errors.append(f"{label}: duration_seconds must be 1 to 20 (the app skips this row)"); continue
    wrong = wrong_types(row, ROW_TYPES) + wrong_types(mc, CONFIG_TYPES)
    if isinstance(mc.get("camera"), dict):
        wrong += wrong_types(mc["camera"], CAMERA_TYPES)
    if wrong:
        errors.append(f"{label}: {'; '.join(wrong)} (the app skips this row)"); continue
    if known and mc.get("motion_type") not in known:
        warnings.append(f"{label}: motion_type {mc.get('motion_type')!r} is new: older apps play it as a plain eased move")
    if scenes and mc.get("scene") and mc["scene"] not in scenes:
        warnings.append(f"{label}: scene {mc['scene']!r} is new: older apps play the plain motion_type instead")
    if row.get("artwork") not in ARTWORK:
        warnings.append(f"{label}: artwork {row.get('artwork')!r} isn't one of {sorted(ARTWORK)}: apps draw a landscape")
    palette = row.get("palette") or []
    for color in palette if isinstance(palette, list) else [palette]:
        if not re.fullmatch(r"#[0-9A-Fa-f]{6}", str(color)):
            warnings.append(f"{label}: palette color {color!r} isn't #RRGGBB: the app uses its default palette"); break
    good += 1
    if row.get("is_free") and not row.get("is_early_access"):
        free += 1

if good < MIN_TEMPLATES:
    errors.append(f"only {good} usable templates; the app ignores a catalog with fewer than {MIN_TEMPLATES}")
if free < 1:
    errors.append("no free template; the app ignores a catalog where everything is locked")

trending = [r["id"] for r in rows if isinstance(r, dict) and r.get("is_trending")]
print(f"{good} usable templates, {free} free, trending: {', '.join(trending) or 'none'}")
for w in warnings: print("warning:", w)
for e in errors: print("ERROR:", e)
print("OK" if not errors else "FIX THE ERRORS ABOVE before pushing")
sys.exit(1 if errors else 0)
