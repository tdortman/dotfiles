#!/usr/bin/env bash
exec "$(dirname "$0")/../update-github-release.sh" --tag 'v([0-9]+(\.[0-9]+)*(-beta)?)' lathe paterschris/lathe hash=src
