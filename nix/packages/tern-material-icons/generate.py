"""Build Tern plugins that draw Material Icon Theme icons in the Files pane.

usage: generate.py THEME_DIR OUT_DIR

THEME_DIR is the VS Code extension (package.json, dist/material-icons.json,
icons/). Files and folders become separate plugins because each plugin's
styles are capped at 256 KiB and both rule sets together exceed that.

Rules of equal specificity resolve the way VS Code does: extensions by
segment count (`.d.ts` after `.ts`), then exact file names. Names holding a
`/` are skipped, since a row names only its last path segment.
"""

import json
import shutil
import sys
from pathlib import Path, PurePosixPath

STYLES_LIMIT = 256 * 1024


def css_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def by_icon(pairs):
    groups = {}
    for name, icon in pairs:
        if "/" not in name:
            groups.setdefault(icon, set()).add(name.lower())
    return groups


def nested(groups, selector, declarations):
    for icon, names in sorted(groups.items()):
        selectors = ",".join(selector(name) for name in sorted(names))
        yield f"{selectors}{{{declarations(icon)}}}"


def write_plugin(
    out, theme_dir, icon_files, version, plugin_id, name, icon, description, css
):
    size = len(css.encode())
    if size > STYLES_LIMIT:
        sys.exit(f"{plugin_id}: styles are {size} bytes, over Tern's {STYLES_LIMIT}")
    plugin = out / plugin_id
    (plugin / "icons").mkdir(parents=True)
    for file in sorted(icon_files):
        shutil.copyfile(theme_dir / "icons" / file, plugin / "icons" / file)
    (plugin / "styles.css").write_text(css)
    (plugin / "window.luau").write_text(
        "-- Everything this plugin does is in styles.css.\n"
    )
    (plugin / "plugin.toml").write_text(
        "schema = 1\n"
        f'id = "{plugin_id}"\n'
        f'name = "{name}"\n'
        f'version = "{version}"\n'
        f'description = "{description}"\n'
        f'icon = "{icon}"\n'
        'window = "window.luau"\n'
        'styles = ["styles.css"]\n'
    )


def main(theme_dir, out):
    theme = json.loads((theme_dir / "dist/material-icons.json").read_text())
    version = json.loads((theme_dir / "package.json").read_text())["version"]
    icon_file = {
        icon: PurePosixPath(definition["iconPath"]).name
        for icon, definition in theme["iconDefinitions"].items()
    }
    used = set()

    def url(icon):
        used.add(icon_file[icon])
        return f"url(icons/{icon_file[icon]})"

    def background(icon):
        return f"background-image:{url(icon)}"

    def folder(icon):
        return f"--mi-c:{url(icon)};--mi-o:{url(icon + '-open')}"

    header = f"/* Generated from Material Icon Theme {version} by generate.py. */\n"

    extensions = theme["fileExtensions"].items()
    rules = []
    for segments in sorted({ext.count(".") for ext, _ in extensions}):
        groups = by_icon(
            (ext, icon) for ext, icon in extensions if ext.count(".") == segments
        )
        rules += nested(
            groups, lambda ext: f"&[data-name$={css_string('.' + ext)}]", background
        )
    rules += nested(
        by_icon(theme["fileNames"].items()),
        lambda name: f"&[data-name={css_string(name)}]",
        background,
    )
    css = (
        header
        + f'.ft-ic[data-kind="file"]{{{background(theme["file"])};\n'
        + "\n".join(rules)
        + '\n}\n.ft-ic[data-kind="file"]>svg.ico{display:none}\n'
    )
    write_plugin(
        out,
        theme_dir,
        used,
        version,
        "material-file-icons",
        "Material file icons",
        "file",
        "Material Icon Theme's file icons in the Files pane.",
        css,
    )

    # Expanded folder icons are always the collapsed icon's `-open` variant.
    assert theme["folderExpanded"] == theme["folder"] + "-open"
    assert all(
        theme["folderNamesExpanded"].get(name) == icon + "-open"
        for name, icon in theme["folderNames"].items()
    )
    used.clear()
    rules = ['&[data-open="true"]{background-image:var(--mi-o)}']
    rules += nested(
        by_icon(theme["folderNames"].items()),
        lambda name: f"&[data-name={css_string(name)}]",
        folder,
    )
    css = (
        header
        + f'.ft-ic[data-kind="dir"]{{{folder(theme["folder"])};background-image:var(--mi-c);\n'
        + "\n".join(rules)
        + '\n}\n.ft-ic[data-kind="dir"]>svg.ico{display:none}\n'
    )
    write_plugin(
        out,
        theme_dir,
        used,
        version,
        "material-folder-icons",
        "Material folder icons",
        "folder-open",
        "Material Icon Theme's folder icons in the Files pane.",
        css,
    )


main(Path(sys.argv[1]), Path(sys.argv[2]))
