#!/usr/bin/env bash
# Blocks AI agents (sandboxed and unsandboxed) from connecting directly to JGU
# hosts (*.uni-mainz.de, Dungeon, MOGON, ZDV) via ssh, scp, sftp, or rsync,
# while allowing them to be used solely as SSH jump hosts (e.g. elwetritsch via
# ProxyJump monster3 -> hpcgate).
set -euo pipefail
shopt -s nocasematch

TOOL=$(basename -- "$0")
REAL_SSH="${NO_DUNGEON_REAL_SSH:-ssh}"
REAL_SCP="${NO_DUNGEON_REAL_SCP:-scp}"
REAL_SFTP="${NO_DUNGEON_REAL_SFTP:-sftp}"
REAL_RSYNC="${NO_DUNGEON_REAL_RSYNC:-rsync}"

SSH_CONFIG_ARGS=()

block() {
  printf 'Blocked: AI agents may not connect to JGU hosts (matched %s).\n' "$1" >&2
  printf 'Prepare files in the workspace (not /tmp) with exact copy/run commands for this JGU host and ask Tim to run them on your behalf.\n' >&2
  exit 1
}

extract_host() {
  local s="$1"
  if [[ "$s" =~ ^(ssh|scp|sftp|rsync)://(.+)$ ]]; then
    s="${BASH_REMATCH[2]}"
    s="${s%%/*}"
  fi
  s="${s##*@}"
  if [[ "$s" =~ ^\[([^]]+)\](:.*)?$ ]]; then
    s="${BASH_REMATCH[1]}"
  elif [[ "$s" == *:* && "$s" != *:*:* ]]; then
    s="${s%%:*}"
  fi
  printf '%s' "$s"
}

is_dungeon_host() {
  local host
  host=$(extract_host "$1")
  [[ -n "$host" ]] || return 1
  [[ "$host" =~ ^(monster|kraken|dungeonkeeper|minion|mogon|gputest|hpcgate|sshgate) || "$host" =~ (\.|^)uni-mainz\.de$ ]]
}

check_cmd_text() {
  local text="$1"
  if [[ "$text" =~ (^|[^[:alnum:]_.-])([[:alnum:].-]+\.uni-mainz\.de)([^[:alnum:]_.-]|$) ]]; then
    block "${BASH_REMATCH[2]}"
  fi
  if [[ "$text" =~ (^|[^[:alnum:]_.-])(ssh|scp|sftp|rsync|sshfs|nc|ncat|socat)([^[:alnum:]_.-]|$) ]] \
    && [[ "$text" =~ (^|[@[:space:]\'\"=,:])((monster|kraken|dungeonkeeper|minion|gputest)[0-9]*|mogon([0-9-][[:alnum:]-]*)?|hpcgate|sshgate)($|[:/[:space:]\'\",;]) ]]; then
    block "${BASH_REMATCH[2]}"
  fi
}

check_proxy_cmd() {
  local text="$1"
  # A ProxyCommand that runs `ssh ... -W <target> <jump>` is allowed when
  # <target> is not a Dungeon node (e.g. `ssh -W %h:%p monster3` for elwetritsch).
  if [[ "$text" =~ (^|[[:space:]])-W[[:space:]]*([^[:space:]\'\"]+) ]]; then
    local w_target="${BASH_REMATCH[2]}"
    if is_dungeon_host "$w_target"; then
      block "ProxyCommand -W $w_target"
    fi
    return 0
  fi
  check_cmd_text "$text"
}

check_ssh_config_host() {
  local dest="$1"
  local host
  host=$(extract_host "$dest")
  [[ -n "$host" ]] || return 0
  if is_dungeon_host "$host"; then
    block "$host"
  fi

  local cfg key val
  cfg=$("$REAL_SSH" -G "${SSH_CONFIG_ARGS[@]}" -- "$dest" 2>/dev/null) || return 0
  while read -r key val; do
    case "$key" in
      hostname)
        if is_dungeon_host "$val"; then
          block "$dest ($val)"
        fi
        ;;
      proxycommand)
        [[ "$val" == "none" ]] && continue
        check_proxy_cmd "$val"
        ;;
    esac
  done <<<"$cfg"
}

check_ssh_option() {
  local opt="$1"
  local allow_jump_dest="${2:-0}"
  local key="" val=""
  if [[ "$opt" =~ ^[[:space:]]*([^=[:space:]]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
  elif [[ "$opt" =~ ^[[:space:]]*([^=[:space:]]+)[[:space:]]+(.*)$ ]]; then
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
  else
    return 0
  fi

  case "$key" in
    hostname)
      if ((!allow_jump_dest)) && is_dungeon_host "$val"; then
        block "HostName=$val"
      fi
      ;;
    proxycommand)
      [[ "$val" == "none" ]] || check_proxy_cmd "$val"
      ;;
    localcommand | remotecommand)
      check_cmd_text "$val"
      ;;
  esac
}

check_remote_spec() {
  local spec="$1"
  if [[ "$spec" =~ ^(scp|sftp|rsync):// ]]; then
    check_ssh_config_host "$spec"
    return 0
  fi
  if [[ "$spec" =~ ^\[([^]]+)\]: ]]; then
    check_ssh_config_host "${BASH_REMATCH[1]}"
    return 0
  fi
  if [[ "$spec" == *:* ]]; then
    local prefix="${spec%%:*}"
    # A '/' before ':' means a local path, not a remote host.
    if [[ -n "$prefix" && "$prefix" != */* ]]; then
      check_ssh_config_host "$prefix"
    fi
  fi
}

check_ssh() {
  local args=("$@")
  local argc=${#args[@]}
  local i=0 arg rest ch optval
  local print_config_only=0
  local w_targets=() ssh_opts=()

  while ((i < argc)); do
    arg="${args[i]}"
    if [[ "$arg" == "--" ]]; then
      ((++i))
      break
    fi
    if [[ "$arg" != -* || "$arg" == "-" ]]; then
      break
    fi
    rest="${arg#-}"
    while [[ -n "$rest" ]]; do
      ch="${rest:0:1}"
      rest="${rest:1}"
      case "$ch" in
        G) print_config_only=1 ;;
        B | b | c | D | E | e | F | I | i | J | L | l | m | O | o | P | p | Q | R | S | W | w)
          if [[ -n "$rest" ]]; then
            optval="$rest"
            rest=""
          else
            ((++i))
            if ((i < argc)); then
              optval="${args[i]}"
            else
              optval=""
            fi
          fi
          case "$ch" in
            F) SSH_CONFIG_ARGS+=(-F "$optval") ;;
            W) w_targets+=("$optval") ;;
            o) ssh_opts+=("$optval") ;;
          esac
          ;;
      esac
    done
    ((++i))
  done

  # `ssh -G` only prints resolved configuration and never connects.
  if ((print_config_only)); then
    return 0
  fi

  local item
  for item in "${w_targets[@]}"; do
    if is_dungeon_host "$item"; then
      block "-W $item"
    fi
  done

  # Pure `-W <non-dungeon>:port <jump-host>` with no remote command only opens
  # a direct-tcpip forward (cannot execute a shell or command on the jump host).
  local jump_only=0
  if ((${#w_targets[@]} > 0 && i + 1 == argc)); then
    jump_only=1
  fi

  for item in "${ssh_opts[@]}"; do
    check_ssh_option "$item" "$jump_only"
  done

  if ((i < argc)); then
    if ((!jump_only)); then
      check_ssh_config_host "${args[i]}"
    fi
    ((++i))
    if ((i < argc)); then
      check_cmd_text "${args[*]:i}"
    fi
  fi
}

check_scp() {
  local args=("$@")
  local argc=${#args[@]}
  local i=0 arg rest ch optval
  local ssh_opts=()

  while ((i < argc)); do
    arg="${args[i]}"
    if [[ "$arg" == "--" ]]; then
      ((++i))
      break
    fi
    if [[ "$arg" != -* || "$arg" == "-" ]]; then
      break
    fi
    rest="${arg#-}"
    while [[ -n "$rest" ]]; do
      ch="${rest:0:1}"
      rest="${rest:1}"
      case "$ch" in
        c | D | F | i | J | l | o | P | S | X)
          if [[ -n "$rest" ]]; then
            optval="$rest"
            rest=""
          else
            ((++i))
            if ((i < argc)); then
              optval="${args[i]}"
            else
              optval=""
            fi
          fi
          case "$ch" in
            F) SSH_CONFIG_ARGS+=(-F "$optval") ;;
            o) ssh_opts+=("$optval") ;;
          esac
          ;;
      esac
    done
    ((++i))
  done

  local item
  for item in "${ssh_opts[@]}"; do
    check_ssh_option "$item"
  done

  while ((i < argc)); do
    check_remote_spec "${args[i]}"
    ((++i))
  done
}

check_sftp() {
  local args=("$@")
  local argc=${#args[@]}
  local i=0 arg rest ch optval
  local ssh_opts=()

  while ((i < argc)); do
    arg="${args[i]}"
    if [[ "$arg" == "--" ]]; then
      ((++i))
      break
    fi
    if [[ "$arg" != -* || "$arg" == "-" ]]; then
      break
    fi
    rest="${arg#-}"
    while [[ -n "$rest" ]]; do
      ch="${rest:0:1}"
      rest="${rest:1}"
      case "$ch" in
        B | b | c | D | F | i | J | l | o | P | R | S | s | X)
          if [[ -n "$rest" ]]; then
            optval="$rest"
            rest=""
          else
            ((++i))
            if ((i < argc)); then
              optval="${args[i]}"
            else
              optval=""
            fi
          fi
          case "$ch" in
            F) SSH_CONFIG_ARGS+=(-F "$optval") ;;
            o) ssh_opts+=("$optval") ;;
          esac
          ;;
      esac
    done
    ((++i))
  done

  local item
  for item in "${ssh_opts[@]}"; do
    check_ssh_option "$item"
  done

  if ((i < argc)); then
    local dest="${args[i]}"
    if [[ "$dest" =~ ^sftp:// ]]; then
      check_ssh_config_host "$dest"
    elif [[ "$dest" =~ ^\[([^]]+)\](:.*)?$ ]]; then
      check_ssh_config_host "${BASH_REMATCH[1]}"
    else
      check_ssh_config_host "${dest%%:*}"
    fi
  fi
}

check_rsh_arg() {
  local rsh="$1"
  # Pick up `-F <file>` from rsync `-e`/`--rsh` so config aliases resolve against it.
  if [[ "$rsh" =~ (^|[[:space:]])-F[[:space:]]*([^[:space:]\'\"]+) ]]; then
    SSH_CONFIG_ARGS+=(-F "${BASH_REMATCH[2]}")
  fi
  if [[ "$rsh" =~ (^|[[:space:]])-W[[:space:]]*([^[:space:]\'\"]+) ]] && is_dungeon_host "${BASH_REMATCH[2]}"; then
    block "rsync --rsh -W ${BASH_REMATCH[2]}"
  fi
  if [[ "$rsh" =~ HostName[[:space:]=]+([^[:space:]\'\"]+) ]] && is_dungeon_host "${BASH_REMATCH[1]}"; then
    block "rsync --rsh HostName=${BASH_REMATCH[1]}"
  fi
}

check_rsync() {
  local args=("$@")
  local argc=${#args[@]}
  local i=0 arg rest ch optval
  local after_dd=0
  local specs=()

  while ((i < argc)); do
    arg="${args[i]}"
    if ((after_dd)); then
      specs+=("$arg")
      ((++i))
      continue
    fi
    if [[ "$arg" == "--" ]]; then
      after_dd=1
      ((++i))
      continue
    fi
    case "$arg" in
      --rsh=*)
        check_rsh_arg "${arg#--rsh=}"
        ;;
      --rsh)
        ((++i))
        ((i < argc)) && check_rsh_arg "${args[i]}"
        ;;
      --exclude | --include | --filter | --exclude-from | --include-from | --files-from | \
        --log-file | --log-file-format | --temp-dir | --compare-dest | --copy-dest | --link-dest | \
        --backup-dir | --suffix | --chmod | --chown | --usermap | --groupmap | --bwlimit | \
        --max-size | --min-size | --out-format | --port | --address | --password-file | \
        --sockopts | --rsync-path | --remote-option | --iconv | --modify-window | --block-size | \
        --checksum-choice | --compress-choice | --compress-level | --skip-compress | --timeout | \
        --contimeout | --stop-after | --stop-at | --info | --debug | --outbuf)
        ((++i))
        ;;
      --*) ;;
      -*)
        rest="${arg#-}"
        while [[ -n "$rest" ]]; do
          ch="${rest:0:1}"
          rest="${rest:1}"
          case "$ch" in
            e)
              if [[ -n "$rest" ]]; then
                optval="$rest"
                rest=""
              else
                ((++i))
                if ((i < argc)); then
                  optval="${args[i]}"
                else
                  optval=""
                fi
              fi
              check_rsh_arg "$optval"
              ;;
            B | f | M | T)
              if [[ -n "$rest" ]]; then
                rest=""
              else
                ((++i))
              fi
              ;;
          esac
        done
        ;;
      *)
        specs+=("$arg")
        ;;
    esac
    ((++i))
  done

  local spec
  for spec in "${specs[@]}"; do
    check_remote_spec "$spec"
  done
}

case "$TOOL" in
  ssh)
    check_ssh "$@"
    exec "$REAL_SSH" "$@"
    ;;
  scp)
    check_scp "$@"
    exec "$REAL_SCP" "$@"
    ;;
  sftp)
    check_sftp "$@"
    exec "$REAL_SFTP" "$@"
    ;;
  rsync)
    check_rsync "$@"
    exec "$REAL_RSYNC" "$@"
    ;;
  *)
    printf 'no-dungeon-ssh: unexpected tool name %q\n' "$TOOL" >&2
    exit 127
    ;;
esac
