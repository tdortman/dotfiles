---
name: python-scripts-require-typer
description: "Prefer Typer over ArgumentParser in standalone Python scripts unless the repo already has its own conventions"
condition: "\\b(?:argparse\\.)?ArgumentParser\\s*\\("
scope: ["tool:write(*.py)", "tool:edit(*.py)"]
---

Use `typer` with `Annotated` parameter types instead of `ArgumentParser` for standalone Python scripts, unless the repository already has Python scripts with their own conventions.

When the repository already has Python scripts using another CLI convention (such as `argparse` or `click`), follow the repository's existing conventions instead of introducing `typer` or rewriting existing scripts. Otherwise, use `typer` and follow any existing Typer script conventions in the repository.
