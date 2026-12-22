#!/usr/bin/env bash
# --signer is Stencil Labs' release key, KEYS in app/tern/src/signed.rs of
# stencil-hq/tern.
exec "$(dirname "$0")/../update-github-release.sh" \
  --signer 180505705a13dba0720635eca51042e9c266734d6a060a3b36732fb2d5e97ad2 \
  tern stencil-hq/tern 'hash=sums:Tern-{version}-linux-x86_64.tar.gz'
