#!/usr/bin/env python3
"""Generate Dart matcher tables from official Unicode UCD 16.0.0 (no Rust toolchain).

Run: python3 tools/generate_opencode_search_regex_unicode.py /path/to/UCD.zip
Official input: https://www.unicode.org/Public/16.0.0/ucd/UCD.zip
"""
import base64
import hashlib
import pathlib
import sys
import textwrap
import zipfile
from collections import defaultdict

CHECKSUM = "c86dd81f2b14a43b0cc064aa5f89aa7241386801e35c59c7984e579832634eb2"
DEST = (
    pathlib.Path(__file__).resolve().parents[1]
    / "app/lib/ai/file_tools/opencode_search_regex_unicode.dart"
)
MAX = 0x110000
SCALAR = [(0, 0xD800), (0xE000, MAX)]
# regex 1.13.2 (regex-syntax 0.8.12) unicode_tables/property_bool.rs.
# The Dart table is generated from the UCD itself, not copied Rust constants.
BINARY = """
ASCII_Hex_Digit Alphabetic Bidi_Control Bidi_Mirrored Case_Ignorable Cased
Changes_When_Casefolded Changes_When_Casemapped Changes_When_Lowercased
Changes_When_Titlecased Changes_When_Uppercased Dash Default_Ignorable_Code_Point
Deprecated Diacritic Emoji Emoji_Component Emoji_Modifier Emoji_Modifier_Base
Emoji_Presentation Extended_Pictographic Extender Grapheme_Base Grapheme_Extend
Grapheme_Link Hex_Digit Hyphen IDS_Binary_Operator IDS_Trinary_Operator
IDS_Unary_Operator ID_Compat_Math_Continue ID_Compat_Math_Start ID_Continue
ID_Start Ideographic InCB Join_Control Logical_Order_Exception Lowercase Math
Modifier_Combining_Mark Noncharacter_Code_Point Other_Alphabetic
Other_Default_Ignorable_Code_Point Other_Grapheme_Extend Other_ID_Continue
Other_ID_Start Other_Lowercase Other_Math Other_Uppercase Pattern_Syntax
Pattern_White_Space Prepended_Concatenation_Mark Quotation_Mark Radical
Regional_Indicator Sentence_Terminal Soft_Dotted Terminal_Punctuation
Unified_Ideograph Uppercase Variation_Selector White_Space XID_Continue XID_Start
""".split()


def norm(value):
    return "".join(c.lower() for c in value if c.isascii() and c not in " _- \t\r\n")


def intervals(data):
    result = []
    for first, last in sorted(data):
        if result and result[-1][1] >= first:
            result[-1] = (result[-1][0], max(last, result[-1][1]))
        else:
            result.append((first, last))
    return result


def difference(left, right):
    result = []
    i = 0
    for start, end in left:
        while i < len(right) and right[i][1] <= start:
            i += 1
        j = i
        while j < len(right) and right[j][0] < end:
            low, high = right[j]
            if start < low:
                result.append((start, low))
            start = max(start, high)
            if start >= end:
                break
            j += 1
        if start < end:
            result.append((start, end))
    return result


def as_interval(code):
    endpoints = code.split("..")
    return int(endpoints[0], 16), int(endpoints[-1], 16) + 1


def rows(source, path):
    for line in source.read(path).decode("utf-8").splitlines():
        datum = line.split("#", 1)[0].strip()
        if datum:
            yield [field.strip() for field in datum.split(";")]


def read_sets(source, path):
    sets = defaultdict(list)
    for code, name, *_ in rows(source, path):
        sets[norm(name)].append(as_interval(code))
    return {name: intervals(ranges) for name, ranges in sets.items()}


def varints(values):
    result = bytearray()
    for integer in values:
        while integer >= 0x80:
            result.append((integer & 0x7F) | 0x80)
            integer >>= 7
        result.append(integer)
    return base64.b64encode(result).decode("ascii")


def delta(ranges):
    end = 0
    for first, last in ranges:
        yield first - end
        yield last - first
        end = last


def case_groups(source):
    pairs = {}

    def root(point):
        while point in pairs and pairs[point] != point:
            point = pairs[point]
        return point

    for code, status, to, *_ in rows(source, "CaseFolding.txt"):
        if status in {"C", "S"}:
            a, b = int(code, 16), int(to, 16)
            pairs.setdefault(a, a)
            pairs.setdefault(b, b)
            pairs[root(a)] = root(b)
    groups = defaultdict(list)
    for point in sorted(pairs):
        groups[root(point)].append(point)
    return sorted(groups.values())


def build(source):
    prop_alias = {}
    for short, long, *aliases in rows(source, "PropertyAliases.txt"):
        canonical = norm(short)
        for alias in [short, long, *aliases]:
            prop_alias[norm(alias)] = canonical

    value_alias = defaultdict(dict)
    for prop, value, *names in rows(source, "PropertyValueAliases.txt"):
        for name in [value, *names]:
            value_alias[norm(prop)][norm(name)] = norm(value)
    value_alias["gc"].update({"any": "any", "ascii": "ascii", "assigned": "assigned"})

    tables = {}
    category = defaultdict(list)
    for name, ranges in read_sets(source, "extracted/DerivedGeneralCategory.txt").items():
        short = value_alias["gc"][name]
        if short == "cs":  # Surrogates are not a supported Rust scalar class.
            continue
        category[short].extend(ranges)
        category[short[0]].extend(ranges)
        if short in {"lu", "ll", "lt"}:
            category["lc"].extend(ranges)
    category["any"] = SCALAR
    category["ascii"] = [(0, 128)]
    category["assigned"] = difference(SCALAR, intervals(category["cn"]))
    tables["gc"] = category

    scripts = {
        value_alias["sc"][name]: ranges
        for name, ranges in read_sets(source, "Scripts.txt").items()
    }
    tables["sc"] = scripts
    overrides = defaultdict(list)
    changed = []
    for code, names in rows(source, "ScriptExtensions.txt"):
        span = as_interval(code)
        changed.append(span)
        for name in names.split():
            overrides[norm(name)].append(span)
    overridden = intervals(changed)
    tables["scx"] = {
        name: difference(ranges, overridden) + overrides[name]
        for name, ranges in scripts.items()
    }
    value_alias["scx"] = value_alias["sc"]

    for name, path in [
        ("gcb", "auxiliary/GraphemeBreakProperty.txt"),
        ("wb", "auxiliary/WordBreakProperty.txt"),
        ("sb", "auxiliary/SentenceBreakProperty.txt"),
    ]:
        values = {
            value_alias[name][long]: ranges for long, ranges in read_sets(source, path).items()
        }
        tables[name] = values

    ages = read_sets(source, "DerivedAge.txt")
    by_version = []
    tables["age"] = cumulative = {}
    for version in sorted(ages, key=lambda v: tuple(map(int, v.split(".")))):
        by_version.extend(ages[version])
        cumulative[value_alias["age"][version]] = intervals(by_version)

    boolean = {}
    for path in ["PropList.txt", "DerivedCoreProperties.txt", "emoji/emoji-data.txt"]:
        boolean.update(read_sets(source, path))
    boolean["bidimirrored"] = [
        as_interval(row[0]) for row in rows(source, "UnicodeData.txt") if row[9] == "Y"
    ]
    tables["bool"] = {
        prop_alias[norm(name)]: boolean[norm(name)] for name in BINARY
    }

    sets = {
        f"{prop}:{sort}": intervals(ranges)
        for prop, classes in tables.items()
        for sort, ranges in classes.items()
    }
    aliases = {}
    for prop, names in value_alias.items():
        if prop in tables:
            for alias, canonical in names.items():
                if f"{prop}:{canonical}" in sets:
                    aliases[f"{prop}:{alias}"] = f"{prop}:{canonical}"
    pairs = {}
    for alias, prop in prop_alias.items():
        if prop in tables or f"bool:{prop}" in sets:
            pairs[alias] = prop
    return sets, pairs, aliases, case_groups(source)


def string_lines(data, indent, continued=None):
    return "\n".join(
        (continued if i and continued is not None else indent) + f"'{part}'"
        for i, part in enumerate(textwrap.wrap(data, 68))
    )


def write(sets, properties, aliases, folding):
    groups = sorted({tuple(ranges) for ranges in sets.values()})
    indices = {ranges: i for i, ranges in enumerate(groups)}
    entries = {name: indices[tuple(ranges)] for name, ranges in sets.items()}
    entries.update({alias: entries[key] for alias, key in aliases.items()})
    group_data = [
        element for group in folding for element in [len(group), *group]
    ]
    out = [
        "// Generated from Unicode Character Database 16.0.0, Unicode Inc.",
        "// See app/assets/opencode_session/LICENSE.unicode16 for terms and attribution.",
        "// UCD version matches regex 1.13.2's published regex-syntax tables.",
        f"// UCD.zip SHA-256: {CHECKSUM}.",
        "// Generate with tools/generate_opencode_search_regex_unicode.py.",
        "part of 'opencode_file_search.dart';",
        "",
        "// Each range is a delta from the previous end and a half-open length;",
        "// both are LEB128 values, then base64. Aliases share the same set.",
        "const _unicodeSearchRanges = <String>[",
    ]
    out.extend((string_lines(d, "  ", "      ") or "  ''") + "," for d in (varints(delta(g)) for g in groups))
    out.extend(["];", "", "const _unicodeSearchNames = <String, int>{"])
    out.extend(f"  '{key}': {index}," for key, index in sorted(entries.items()))
    out.extend(["};", "", "const _unicodeSearchProperties = <String, String>{"])
    out.extend(f"  '{key}': '{value}'," for key, value in sorted(properties.items()))
    out.extend(["};", "", "const _unicodeSearchSimpleFold ="])
    out.extend([string_lines(varints(group_data), "    ") + ";", ""])
    DEST.write_text("\n".join(out), encoding="utf-8")


if __name__ == "__main__":
    data = pathlib.Path(sys.argv[1])
    if hashlib.sha256(data.read_bytes()).hexdigest() != CHECKSUM:
        raise SystemExit("Expected official Unicode 16.0.0 UCD.zip (SHA-256 mismatch)")
    with zipfile.ZipFile(data) as source:
        write(*build(source))
