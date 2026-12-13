#!/usr/bin/env python3
"""Fail if a String Catalog entry misses a translation.

Every `*.xcstrings` file in the repository must have a translated value for each
required language (Norwegian Bokmål `nb`, the source language, and English `en`) for
every key. Plural and device variations are checked leaf by leaf, and a plural must have
both the `one` and the `other` form in every required language. The format
specifiers (`%@`, `%lld`, `%1$lld`, ...) of a translation must match those of the
Norwegian text, so a translation cannot drop or add a value.

Usage:
    python3 scripts/check-localizations.py [directory ...]    (default: the repository)
    python3 scripts/check-localizations.py --self-test
"""

import json
import re
import sys
from collections import Counter
from pathlib import Path

REQUIRED = ("nb", "en")
SOURCE_LANGUAGE = "nb"
SKIPPED_DIRS = {".git", "build", "DerivedData", "Generated", ".build", "node_modules"}

# `%@`, `%lld`, `%1$lld`, `%.1f`, ...; `%%` is a literal percent sign and is not counted.
SPECIFIER = re.compile(r"%(?:(\d+)\$)?[-+0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfeEgGcCsSaAp])")


def specifiers(text):
    """The conversions in `text` as a sorted list of (position, type)."""
    found = []
    for index, match in enumerate(SPECIFIER.finditer(text.replace("%%", "")), start=1):
        position = int(match.group(1)) if match.group(1) else index
        found.append((position, match.group(2)))
    return sorted(found)


def leaves(localization, path=""):
    """Yield (path, value) for every string unit of one localization."""
    unit = localization.get("stringUnit")
    if unit is not None:
        yield path, unit
    for kind, variants in localization.get("variations", {}).items():
        for name, variant in variants.items():
            yield from leaves(variant, f"{path}/{kind}:{name}")
    substitutions = localization.get("substitutions", {})
    for name, substitution in substitutions.items():
        yield from leaves(substitution, f"{path}/substitution:{name}")


def _variation_names(localization):
    """The variation names present at the top level, by kind: {"plural": {"one", "other"}}."""
    return {kind: set(variants) for kind, variants in localization.get("variations", {}).items()}


def check_catalog(catalog, label):
    problems = []
    if catalog.get("sourceLanguage") != SOURCE_LANGUAGE:
        problems.append(f"{label}: sourceLanguage is {catalog.get('sourceLanguage')!r}, expected {SOURCE_LANGUAGE!r}")
    strings = catalog.get("strings", {})
    if not strings:
        problems.append(f"{label}: the catalog has no strings")
    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            continue
        localizations = entry.get("localizations", {})
        reference = None
        for language in REQUIRED:
            localization = localizations.get(language)
            if localization is None:
                problems.append(f"{label}: {key!r} has no {language} translation")
                continue
            found = dict(leaves(localization))
            if not found:
                problems.append(f"{label}: {key!r} has an empty {language} entry")
                continue
            for kind, names in _variation_names(localization).items():
                if kind == "plural" and not {"one", "other"} <= names:
                    problems.append(
                        f"{label}: {key!r} [{language}] plural must have 'one' and 'other', has {sorted(names)}")
            for path, unit in found.items():
                where = f"{label}: {key!r} [{language}{path}]"
                value = unit.get("value", "")
                if not value.strip():
                    problems.append(f"{where} is empty")
                if unit.get("state", "translated") != "translated":
                    problems.append(f"{where} has state {unit.get('state')!r}, expected 'translated'")
            # Compare against the Norwegian text; the plural "other" form is the full one.
            current = {p: specifiers(u.get("value", "")) for p, u in found.items()}
            if reference is None:
                reference = current
                continue
            for path, expected_path in _pair(current, reference):
                if current[path] != reference[expected_path]:
                    problems.append(
                        f"{label}: {key!r} [{language}{path}] has format specifiers "
                        f"{current[path]} but the {REQUIRED[0]} text has {reference[expected_path]}"
                    )
    return problems


def _pair(current, reference):
    """Match each leaf with the Norwegian leaf of the same variation, else its 'other' form."""
    for path in current:
        if path in reference:
            yield path, path
        else:
            fallback = next((p for p in reference if p.endswith(":other")), next(iter(reference)))
            yield path, fallback


def catalogs(roots):
    for root in roots:
        root = Path(root)
        if root.is_file():
            yield root
            continue
        for path in sorted(root.rglob("*.xcstrings")):
            # Only the parts below the given root count, so a checkout inside a directory
            # with a skipped name (for example "build") is still checked.
            if not SKIPPED_DIRS.intersection(path.relative_to(root).parts):
                yield path


def run(roots):
    files = list(catalogs(roots))
    if not files:
        print("No .xcstrings files found.")
        return 1
    problems = []
    for path in files:
        try:
            catalog = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            problems.append(f"{path}: cannot read the catalog: {error}")
            continue
        problems += check_catalog(catalog, str(path))
    for problem in problems:
        print(problem)
    keys = sum(1 for path in files for _ in json.loads(path.read_text(encoding="utf-8")).get("strings", {}))
    if problems:
        print(f"\n{len(problems)} problem(s) in {len(files)} catalog(s).")
        return 1
    print(f"OK: {keys} keys in {len(files)} catalogs have {' and '.join(REQUIRED)} translations.")
    return 0


def self_test():
    def unit(value, state="translated"):
        return {"stringUnit": {"state": state, "value": value}}

    def catalog(**entries):
        return {"sourceLanguage": "nb", "strings": {k: {"localizations": v} for k, v in entries.items()}}

    good = catalog(a={"nb": unit("Hei %@"), "en": unit("Hi %@")})
    assert check_catalog(good, "t") == []
    assert check_catalog(catalog(a={"nb": unit("Hei")}), "t"), "missing en must fail"
    assert check_catalog(catalog(a={"en": unit("Hi")}), "t"), "missing nb must fail"
    assert check_catalog(catalog(a={"nb": unit("Hei"), "en": unit("")}), "t"), "empty en must fail"
    assert check_catalog(catalog(a={"nb": unit("Hei"), "en": unit("Hi", "needs_review")}), "t"), "needs_review must fail"
    assert check_catalog(catalog(a={"nb": unit("Hei %@"), "en": unit("Hi")}), "t"), "dropped specifier must fail"
    assert check_catalog(catalog(a={"nb": unit("%1$lld av %2$lld"), "en": unit("%2$lld of %1$lld")}), "t") == []
    plural = {"variations": {"plural": {"one": unit("%lld grad"), "other": unit("%lld grader")}}}
    plural_en = {"variations": {"plural": {"one": unit("%lld degree"), "other": unit("%lld degrees")}}}
    assert check_catalog(catalog(a={"nb": plural, "en": plural_en}), "t") == []
    half = {"variations": {"plural": {"other": unit("%lld degrees")}}}
    assert check_catalog(catalog(a={"nb": plural, "en": half}), "t"), "plural without 'one' must fail"
    assert check_catalog(catalog(a={"nb": half, "en": plural_en}), "t"), "plural without 'one' must fail in nb too"
    broken = {"variations": {"plural": {"one": unit("one degree"), "other": unit("%lld degrees")}}}
    assert check_catalog(catalog(a={"nb": plural, "en": broken}), "t"), "plural leaf without number must fail"
    assert Counter(specifiers("100 %% sure %@ %lld")) == Counter([(1, "@"), (2, "d")])
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        build_dir = Path(tmp) / "build" / "checkout"
        (build_dir / "App").mkdir(parents=True)
        (build_dir / "App" / "A.xcstrings").write_text("{}", encoding="utf-8")
        (build_dir / "build").mkdir()
        (build_dir / "build" / "B.xcstrings").write_text("{}", encoding="utf-8")
        found = [p.name for p in catalogs([build_dir])]
        assert found == ["A.xcstrings"], found
    print("self-test passed")
    return 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    sys.exit(run(sys.argv[1:] or [Path(__file__).resolve().parent.parent]))
