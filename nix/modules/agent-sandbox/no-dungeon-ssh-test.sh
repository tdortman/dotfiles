#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash openssh
# shellcheck shell=bash
# Integration tests for no-dungeon-ssh.sh: blocks direct connections to JGU
# hosts (*.uni-mainz.de, Dungeon, MOGON, ZDV) across ssh, scp, sftp, and rsync
# while allowing jump-host usage (such as elwetritsch via ProxyJump monster3),
# other hosts, and local paths.
# Run: nix/modules/agent-sandbox/no-dungeon-ssh-test.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="${NO_DUNGEON_SSH_UNDER_TEST:-$HERE/no-dungeon-ssh.sh}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
CALLS="$TMP/calls"
FAIL=0

REAL_OPENSSH=$(command -v ssh)

mkdir -p "$TMP/fake" "$TMP/wrap"

# Fake ssh delegates `-G` to real OpenSSH so config resolution is tested for real,
# and records any actual connection attempt instead of opening a socket.
cat >"$TMP/fake/ssh" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [[ "\$a" == "-G" ]]; then
    exec "$REAL_OPENSSH" "\$@"
  fi
done
echo "ssh \$*" >>"$CALLS"
EOF

for tool in scp sftp rsync; do
  cat >"$TMP/fake/$tool" <<EOF
#!/usr/bin/env bash
echo "$tool \$*" >>"$CALLS"
EOF
done
chmod +x "$TMP/fake/"*

for tool in ssh scp sftp rsync; do
  ln -s "$SCRIPT" "$TMP/wrap/$tool"
done
chmod +x "$SCRIPT"

cat >"$TMP/ssh_config" <<'EOF'
Host hpcgate mogon mogon-nhr monster? kraken? dungeonkeeper
    User tdortman
    IdentityFile ~/.ssh/mogon.pub
    IdentitiesOnly yes

Host mogon mogon-nhr monster? kraken? dungeonkeeper
    ProxyJump hpcgate

Host hpcgate
    HostName hpcgate.zdv.uni-mainz.de

Host sshgate
    HostName sshgate.zdv.uni-mainz.de

Host mogon
    HostName mogon

Host mogon-nhr
    HostName mogon-nhr-01

Host monster? kraken? dungeonkeeper
    HostName %h.informatik.uni-mainz.de

Host elwetritsch
    HostName elwe1.rarp-kl.de
    ProxyJump monster3

Host alias-to-kraken
    HostName kraken1.informatik.uni-mainz.de
EOF

run() {
  local tool="$1"
  shift
  : >"$CALLS"
  set +e
  OUT=$(
    NO_DUNGEON_REAL_SSH="$TMP/fake/ssh" \
      NO_DUNGEON_REAL_SCP="$TMP/fake/scp" \
      NO_DUNGEON_REAL_SFTP="$TMP/fake/sftp" \
      NO_DUNGEON_REAL_RSYNC="$TMP/fake/rsync" \
      "$TMP/wrap/$tool" "$@" 2>&1
  )
  RC=$?
  set -e
}

expect_blocked() {
  local name="$1"
  shift
  run "$@"
  if [[ "$RC" -ne 0 && ! -s "$CALLS" ]] && grep -Fq "ask Tim" <<<"$OUT"; then
    echo "ok: $name"
  else
    echo "FAIL: $name (rc=$RC calls='$(tr '\n' ';' <"$CALLS")' out='$OUT')"
    FAIL=1
  fi
}

expect_allowed() {
  local name="$1"
  shift
  run "$@"
  if [[ "$RC" -eq 0 && -s "$CALLS" ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (rc=$RC calls='$(tr '\n' ';' <"$CALLS")' out='$OUT')"
    FAIL=1
  fi
}

# Blocked: all JGU Dungeon and MOGON cluster nodes (direct, FQDN, uppercase, URI, aliases, bypasses)
expect_blocked "ssh monster1" ssh -F "$TMP/ssh_config" monster1 hostname
expect_blocked "ssh MONSTER3 uppercase" ssh -F "$TMP/ssh_config" MONSTER3 hostname
expect_blocked "ssh kraken1" ssh -F "$TMP/ssh_config" kraken1 hostname
expect_blocked "ssh dungeonkeeper" ssh -F "$TMP/ssh_config" dungeonkeeper hostname
expect_blocked "ssh minion1" ssh minion1 hostname
expect_blocked "ssh mogon" ssh -F "$TMP/ssh_config" mogon squeue
expect_blocked "ssh mogon-nhr" ssh -F "$TMP/ssh_config" mogon-nhr squeue
expect_blocked "ssh mogon-nhr-01" ssh -F "$TMP/ssh_config" mogon-nhr-01 squeue
expect_blocked "ssh mogon-nhr-01.zdv.uni-mainz.de" ssh -F /dev/null -J hpcgate tdortman@mogon-nhr-01.zdv.uni-mainz.de true
expect_blocked "ssh gputest0901.zdv.uni-mainz.de" ssh gputest0901.zdv.uni-mainz.de nvidia-smi
expect_blocked "ssh arbitrary zdv.uni-mainz.de node" ssh login2.zdv.uni-mainz.de hostname
expect_blocked "ssh arbitrary uni-mainz.de host" ssh compute1.physik.uni-mainz.de hostname
expect_blocked "ssh hpcgate directly" ssh -F "$TMP/ssh_config" hpcgate
expect_blocked "ssh sshgate directly" ssh -F "$TMP/ssh_config" sshgate
expect_blocked "ssh arbitrary informatik.uni-mainz.de node" ssh hydra1.informatik.uni-mainz.de hostname
expect_blocked "ssh FQDN with -F /dev/null" ssh -F /dev/null -J hpcgate tdortman@monster1.informatik.uni-mainz.de true
expect_blocked "ssh URI form" ssh ssh://tdortman@kraken2:22 true
expect_blocked "ssh -J monster3 to monster1" ssh -J monster3 monster1 true
expect_blocked "ssh -J monster3 to mogon-nhr" ssh -J monster3 mogon-nhr squeue
expect_blocked "ssh -o HostName kraken1" ssh -o "HostName kraken1.informatik.uni-mainz.de" anything true
expect_blocked "ssh -o HostName mogon-nhr-01" ssh -o "HostName mogon-nhr-01" anything true
expect_blocked "ssh -o ProxyCommand targeting monster1" ssh -o "ProxyCommand=ssh -W monster1:22 hpcgate" foo true
expect_blocked "ssh -W monster1:22 hpcgate" ssh -W monster1.informatik.uni-mainz.de:22 hpcgate
expect_blocked "ssh -W mogon-nhr-01:22 hpcgate" ssh -W mogon-nhr-01:22 hpcgate
expect_blocked "ssh -W kraken1:22 monster3" ssh -W kraken1.informatik.uni-mainz.de:22 monster3
expect_blocked "ssh -W elwe + remote command on monster3" ssh -W elwe1.rarp-kl.de:22 monster3 hostname
expect_blocked "ssh hpcgate nested ssh monster1" ssh -F "$TMP/ssh_config" hpcgate "ssh monster1 nvidia-smi"
expect_blocked "ssh elwetritsch nested ssh kraken1" ssh -F "$TMP/ssh_config" elwetritsch "ssh kraken1 nvidia-smi"
expect_blocked "ssh elwetritsch nested ssh dungeonkeeper" ssh -F "$TMP/ssh_config" elwetritsch "ssh dungeonkeeper ls"
expect_blocked "ssh elwetritsch nested ssh mogon-nhr" ssh -F "$TMP/ssh_config" elwetritsch "ssh mogon-nhr-01 squeue"
expect_blocked "ssh elwetritsch nested ssh zdv fqdn" ssh -F "$TMP/ssh_config" elwetritsch "ssh gputest0901.zdv.uni-mainz.de nvidia-smi"
expect_blocked "ssh alias resolving to kraken1" ssh -F "$TMP/ssh_config" alias-to-kraken hostname

# Blocked: scp, sftp, rsync to Dungeon and MOGON nodes
expect_blocked "scp to monster2" scp -F "$TMP/ssh_config" ./file monster2:~/
expect_blocked "scp to kraken1" scp -F "$TMP/ssh_config" ./file kraken1:~/
expect_blocked "scp to dungeonkeeper" scp -F "$TMP/ssh_config" ./file dungeonkeeper:~/
expect_blocked "scp to mogon-nhr" scp -F "$TMP/ssh_config" ./file mogon-nhr:~/
expect_blocked "scp from alias-to-kraken" scp -F "$TMP/ssh_config" alias-to-kraken:~/out ./
expect_blocked "scp URI to monster1" scp scp://tdortman@monster1/tmp/a ./
expect_blocked "sftp monster4" sftp -F "$TMP/ssh_config" monster4
expect_blocked "sftp kraken1" sftp -F "$TMP/ssh_config" kraken1
expect_blocked "sftp mogon-nhr" sftp -F "$TMP/ssh_config" mogon-nhr
expect_blocked "rsync to monster1" rsync -av ./ monster1:~/work/
expect_blocked "rsync to kraken1" rsync -av ./ kraken1:~/work/
expect_blocked "rsync to mogon-nhr" rsync -av ./ mogon-nhr:~/work/
expect_blocked "rsync to alias-to-kraken" rsync -av -e "ssh -F $TMP/ssh_config" ./ alias-to-kraken:~/work/
expect_blocked "rsync with -e HostName=monster1" rsync -e "ssh -o HostName=monster1.informatik.uni-mainz.de" ./ elwetritsch:~/work/

# Allowed: Dungeon nodes used purely as SSH jump hosts (e.g. elwetritsch via monster3)
expect_allowed "ssh elwetritsch via ProxyJump monster3" ssh -F "$TMP/ssh_config" elwetritsch hostname
expect_allowed "ssh -J monster3 elwetritsch" ssh -F "$TMP/ssh_config" -J monster3 elwetritsch hostname
expect_allowed "ssh -J kraken1 elwetritsch" ssh -F "$TMP/ssh_config" -J kraken1 elwetritsch squeue
expect_allowed "ssh -W elwe1.rarp-kl.de:22 monster3 jump-only" ssh -F "$TMP/ssh_config" -W '[elwe1.rarp-kl.de]:22' monster3
expect_allowed "ssh -W elwe1.rarp-kl.de:22 hpcgate jump-only" ssh -F "$TMP/ssh_config" -W '[elwe1.rarp-kl.de]:22' hpcgate
expect_allowed "ssh -o ProxyCommand jump via monster3 to elwetritsch" ssh -o "ProxyCommand=ssh -W %h:%p monster3" elwetritsch hostname
expect_allowed "scp to elwetritsch via ProxyJump monster3" scp -F "$TMP/ssh_config" ./file elwetritsch:~/
expect_allowed "sftp elwetritsch via ProxyJump monster3" sftp -F "$TMP/ssh_config" elwetritsch
expect_allowed "rsync to elwetritsch via ProxyJump monster3" rsync -av -e "ssh -F $TMP/ssh_config" ./ elwetritsch:~/work/
expect_allowed "rsync with -e ssh -J monster3 to elwetritsch" rsync -av -e "ssh -J monster3" ./ elwetritsch:~/work/

# Allowed: non-JGU hosts, local files mentioning cluster names, non-SSH remote commands
expect_allowed "ssh elwetritsch grep for word monster" ssh -F "$TMP/ssh_config" elwetritsch "rg monster src/main.rs"
expect_allowed "ssh elwetritsch grep for word mogon" ssh -F "$TMP/ssh_config" elwetritsch "rg mogon src/main.rs"
expect_allowed "ssh elwetritsch scp local kraken_data.csv" ssh -F "$TMP/ssh_config" elwetritsch "scp ./kraken_data.csv other:~/"
expect_allowed "ssh elwetritsch scp local mogon_data.csv" ssh -F "$TMP/ssh_config" elwetritsch "scp ./mogon_data.csv other:~/"
expect_allowed "ssh github.com" ssh -T git@github.com
expect_allowed "scp local monster file to elwetritsch" scp -F "$TMP/ssh_config" ./monster1_results.csv elwetritsch:~/
expect_allowed "scp local mogon file to elwetritsch" scp -F "$TMP/ssh_config" ./mogon_results.csv elwetritsch:~/
expect_allowed "scp local path with colon" scp ./kraken1:notes.txt ./copy.txt
expect_allowed "rsync local monster dir to elwetritsch" rsync -av ./monster_data/ elwetritsch:~/data/
expect_allowed "rsync with --exclude monster1:foo" rsync -av --exclude monster1:foo ./ elwetritsch:~/data/

# `ssh -G` never connects and must pass through (used by chezmoi and diagnostics)
run ssh -G -F "$TMP/ssh_config" monster1
if [[ "$RC" -eq 0 && ! -s "$CALLS" ]] && grep -Fq "hostname monster1.informatik.uni-mainz.de" <<<"$OUT"; then
  echo "ok: ssh -G passes through without connecting"
else
  echo "FAIL: ssh -G (rc=$RC calls='$(tr '\n' ';' <"$CALLS")' out='$OUT')"
  FAIL=1
fi

exit "$FAIL"
