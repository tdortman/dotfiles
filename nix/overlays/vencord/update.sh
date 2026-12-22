#!/usr/bin/env bash
exec "$(dirname "$0")/../../packages/update-github-release.sh" --tag 'v([0-9]+(\.[0-9]+)*)' vencord Vendicated/Vencord hash=src outputHash=pnpmDeps
