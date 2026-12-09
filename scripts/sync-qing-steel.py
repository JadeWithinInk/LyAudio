"""Regenerate Flutter theme constants from Qing Steel's pinned design tokens."""
import argparse
import csv
import json
import re
from pathlib import Path
from urllib.request import urlopen

REVISION = "5287bd998022483ba87e2002df9126efea0baecb"
URL = f"https://raw.githubusercontent.com/JadeWithinInk/qing-steel/{REVISION}/tokens.json"
OUTPUT = Path(__file__).resolve().parents[1] / "desktop/lib/qing_steel_tokens.dart"

COLOR_ROLES = """
primary on-primary primary-container on-primary-container secondary on-secondary
secondary-container on-secondary-container tertiary on-tertiary tertiary-container
on-tertiary-container surface surface-dim surface-bright surface-lowest surface-low
surface-mid surface-high surface-highest on-surface on-surface-variant outline
outline-variant inverse-surface inverse-on-surface ok ng on-ng ng-container
on-ng-container warn fault
""".split()


def camel(name):
    first, *rest = name.split("-")
    return first + "".join(word.capitalize() for word in rest)


def color(token):
    value = token["$value"]
    if not re.fullmatch(r"#[0-9A-Fa-f]{6}", value):
        raise ValueError(f"Expected RGB color, got {value}")
    return f"Color(0xff{value[1:].lower()})"


def generate(tokens):
    lines = [
        f"// Generated from JadeWithinInk/qing-steel@{REVISION} by scripts/sync-qing-steel.py.",
        "import 'dart:ui';",
        "",
        "typedef QingSteelPalette = ({",
        *(f"  Color {camel(role)}," for role in COLOR_ROLES),
        "});",
        "",
        "abstract final class QingSteel {",
        f"  static const seed = {color(tokens['seed'])};",
    ]
    for mode in ("light", "dark"):
        lines.append(f"  static const QingSteelPalette {mode} = (")
        for role in COLOR_ROLES:
            lines.append(f"    {camel(role)}: {color(tokens['color'][mode][role])},")
        lines.append("  );")
    for group, names in {
        "radius": ("sm", "md", "lg", "xl", "full"),
        "size": ("ctl-h", "sidebar-w", "sidebar-w-rail", "page-pad", "panel-gap", "row-h"),
    }.items():
        for name in names:
            value = tokens[group][name]["$value"]
            if not re.fullmatch(r"\d+px", value):
                raise ValueError(f"Expected px length, got {value}")
            lines.append(f"  static const {camel(group + '-' + name)} = {value[:-2]}.0;")
    for kind in ("sans", "mono"):
        families = next(csv.reader([tokens["font"][kind]["$value"]], skipinitialspace=True))
        lines.append(f"  static const {kind} = <String>[")
        for family in families:
            lines.append(f"    '{family}',")
        lines.append("  ];")
    return "\n".join(lines + ["}", ""])


def launch_colors(tokens):
    roles = ("surface", "primary-container", "on-primary-container")
    lines = ['<?xml version="1.0" encoding="utf-8"?>', "<resources>"]
    for role in roles:
        name = role.replace("-", "_")
        value = tokens["color"]["dark"][role]["$value"]
        lines.append(f'    <color name="qs_{name}">{value}</color>')
    return "\n".join(lines + ["</resources>", ""])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Use a local upstream tokens.json")
    parser.add_argument("--check", action="store_true", help="Check the committed output")
    args = parser.parse_args()
    if args.source:
        tokens = json.loads(args.source.read_bytes())
    else:
        with urlopen(URL, timeout=30) as response:
            tokens = json.load(response)
    resource = OUTPUT.parents[1] / "android/app/src/main/res/values/qing_steel_colors.xml"
    for path, generated in [(OUTPUT, generate(tokens)), (resource, launch_colors(tokens))]:
        if args.check:
            if path.read_text(encoding="utf-8") != generated:
                raise SystemExit(f"{path.name} differs. Run scripts/sync-qing-steel.py.")
        else:
            path.write_text(generated, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
