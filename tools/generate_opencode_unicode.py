#!/usr/bin/env python3
"""Generate only canonical filename normalization properties from UnicodeData."""
import pathlib
import sys

source = pathlib.Path(sys.argv[1])
version = sys.argv[2]
destination = pathlib.Path(__file__).resolve().parents[1] / (
    "app/lib/ai/file_tools/opencode_unicode_data.dart"
)
blocks = {}
classes = {}
for row in source.read_text(encoding="utf-8").splitlines():
    parts = row.split(";")
    point = int(parts[0], 16)
    if int(parts[3]):
        classes[point] = int(parts[3])
    if parts[5] and not parts[5].startswith("<"):
        blocks[point] = [int(value, 16) for value in parts[5].split()]

data = [
    "// Generated canonical decomposition and combining-class subset from UnicodeData.txt.",
    f"// Unicode Character Database {version}. See app/assets/opencode_session/LICENSE.unicode.",
    "// Regenerate: python3 tools/generate_opencode_unicode.py <UnicodeData.txt> " + version,
    "",
    "const unicodeCanonicalDecomposition = <int, List<int>>{",
    *(f"  0x{k:X}: [{', '.join(f'0x{v:X}' for v in vs)}]," for k, vs in blocks.items()),
    "};",
    "",
    "const unicodeCanonicalClasses = <int, int>{",
    *(f"  0x{k:X}: {v}," for k, v in classes.items()),
    "};",
    "",
]
destination.write_text("\n".join(data), encoding="utf-8")
