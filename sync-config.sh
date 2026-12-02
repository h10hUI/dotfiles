#!/bin/bash
# Config file auto-sync with read-only protection

AI_SCRIPTS="/Applications/Adobe Illustrator 2026/Presets.localized/ja_JP/スクリプト"
AI_BACKUP="$HOME/Library/CloudStorage/GoogleDrive-admin@hi0711.xyz/マイドライブ/ai_jsx"

# fswatch の起動引数と既存ループの検出は同じ一覧を参照する（二重管理を防ぐ）
WATCH_PATHS=(
  "$HOME/.config/nvim/init.lua"
  "$HOME/dotfiles/lua"
  "$HOME/.config/wezterm"
  "$AI_SCRIPTS"
)

SCRIPT_NAME="${0##*/}"
# 監視対象が同じ起動だけが同じロックを共有するよう、監視対象から鍵を作る
STATE_KEY=$(printf '%s\n' "${WATCH_PATHS[@]}" | cksum | awk '{print $1}')
STATE_DIR="${TMPDIR:-/tmp}/sync-config.$(id -u).$STATE_KEY"
LOCK_DIR="$STATE_DIR/lock"
LOOP_PID_FILE="$STATE_DIR/loop.pid"
LOCK_HELD=0
SELF_PIDS=" $$ "

is_pid() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
  esac
  return 0
}

# PID 再利用で無関係なプロセスを同期ループと誤認しないよう、
# 生存だけでなくコマンドラインの一致も要求する
process_is_alive() {
  local pid="$1"
  local cmd=""
  is_pid "$pid" || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  cmd=$(ps -p "$pid" -ww -o command= 2>/dev/null)
  case "$cmd" in
    *"$SCRIPT_NAME"*) return 0 ;;
  esac
  return 1
}

watches_all_paths() {
  local cmd="$1"
  local path=""
  for path in "${WATCH_PATHS[@]}"; do
    case "$cmd" in
      *"$path"*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# 自分自身と祖先は、同じプロセスグループに属する起動元シェルでも
# 同期ループと誤認しないよう除外する
collect_self_pids() {
  local pid=$$
  local ppid=""
  local depth=0
  SELF_PIDS=" $$ "
  while [ "$depth" -lt 16 ]; do
    ppid=$(ps -p "$pid" -o ppid= 2>/dev/null | tr -d '[:space:]')
    is_pid "$ppid" || break
    [ "$ppid" -le 1 ] && break
    SELF_PIDS="$SELF_PIDS$ppid "
    pid="$ppid"
    depth=$((depth + 1))
  done
}

# 0: 動作中, 1: 動作していない, 2: 判定不能
sync_is_running() {
  local recorded=""
  if [ -f "$LOOP_PID_FILE" ]; then
    recorded=$(cat "$LOOP_PID_FILE" 2>/dev/null)
    if process_is_alive "$recorded"; then
      return 0
    fi
    rm -f "$LOOP_PID_FILE"
  fi

  # ps の出力はコマンド置換ではなくファイルへ出す。コマンド置換は
  # スクリプト名を引き継いだ子シェルを fork するため、ps の取得中に
  # その子シェルが写り込み、動作中のループと誤判定される。
  local ps_file="$STATE_DIR/ps.$$"
  if ! ps -axww -o pid=,pgid=,command= > "$ps_file" 2>/dev/null; then
    rm -f "$ps_file"
    return 2
  fi

  local pid=""
  local pgid=""
  local cmd=""
  local watch_pgids=" "
  # 監視対象をすべて含む fswatch のプロセスグループを集める。
  # 一部だけを監視する別用途の fswatch はここで除外される。
  while read -r pid pgid cmd; do
    case "$cmd" in
      *fswatch*) ;;
      *) continue ;;
    esac
    watches_all_paths "$cmd" || continue
    watch_pgids="$watch_pgids$pgid "
  done < "$ps_file"

  case "$watch_pgids" in
    " ")
      rm -f "$ps_file"
      return 1
      ;;
  esac

  collect_self_pids
  local found=1
  # fswatch と同じプロセスグループに属する起動スクリプトのループだけを
  # 動作中とみなす。読み手を失った fswatch 単体は同期を実行しない。
  while read -r pid pgid cmd; do
    case " $watch_pgids " in
      *" $pgid "*) ;;
      *) continue ;;
    esac
    case "$SELF_PIDS" in
      *" $pid "*) continue ;;
    esac
    case "$cmd" in
      *"$SCRIPT_NAME"*)
        found=0
        break
        ;;
    esac
  done < "$ps_file"
  rm -f "$ps_file"

  return "$found"
}

owns_lock() {
  [ "$(cat "$LOCK_DIR/pid" 2>/dev/null)" = "$$" ]
}

acquire_lock() {
  local tries=0
  local owner=""
  local stale=""
  local waited=0
  while [ "$tries" -lt 50 ]; do
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      if ! printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null; then
        rm -rf "$LOCK_DIR"
        return 2
      fi
      LOCK_HELD=1
      return 0
    fi

    # 取得直後は pid がまだ書かれていないことがある。少し待って
    # 起動中の相手からロックを奪わないようにする
    owner=""
    waited=0
    while [ "$waited" -lt 10 ]; do
      if [ -s "$LOCK_DIR/pid" ]; then
        owner=$(cat "$LOCK_DIR/pid" 2>/dev/null)
        break
      fi
      sleep 0.1
      waited=$((waited + 1))
    done

    if process_is_alive "$owner"; then
      return 1
    fi

    # 所有者が消えた残存ロックは原子的に退避し、1プロセスだけが引き継ぐ
    stale="$LOCK_DIR.stale.$$"
    if mv "$LOCK_DIR" "$stale" 2>/dev/null; then
      owner=$(cat "$stale/pid" 2>/dev/null)
      if process_is_alive "$owner"; then
        # 起動中のロックを誤って退避した場合は戻し、起動は行わない
        if ! mv "$stale" "$LOCK_DIR" 2>/dev/null; then
          rm -rf "$stale"
        fi
        return 1
      fi
      rm -rf "$stale"
    fi
    tries=$((tries + 1))
  done
  return 2
}

release_lock() {
  [ "$LOCK_HELD" -eq 1 ] || return 0
  if owns_lock; then
    rm -rf "$LOCK_DIR"
  fi
  LOCK_HELD=0
}

mkdir -p "$STATE_DIR" || {
  echo "Failed to prepare sync state directory: $STATE_DIR" >&2
  exit 1
}

acquire_lock
lock_status=$?
case "$lock_status" in
  0) ;;
  1)
    echo "Config sync is already running"
    exit 0
    ;;
  *)
    echo "Failed to prepare sync lock: $LOCK_DIR" >&2
    exit 1
    ;;
esac
trap 'release_lock' EXIT

sync_is_running
running_status=$?
case "$running_status" in
  0)
    echo "Config sync is already running"
    exit 0
    ;;
  1) ;;
  *)
    echo "Failed to inspect the running sync loop" >&2
    exit 1
    ;;
esac

# ロックを失っていた場合は起動しない（二重起動防止）
if ! owns_lock; then
  echo "Config sync is already running"
  exit 0
fi

# Make ~/.config/nvim/lua read-only initially
chmod -R a-w ~/.config/nvim/lua

nohup fswatch -o \
  "${WATCH_PATHS[@]}" \
| \
while read; do
  rsync -r ~/.config/nvim/init.lua ~/dotfiles/init.lua
  chmod -R u+w ~/.config/nvim/lua
  rsync -r ~/dotfiles/lua ~/.config/nvim
  chmod -R a-w ~/.config/nvim/lua
  rsync -r ~/.config/wezterm ~/dotfiles
  rsync -r "$AI_SCRIPTS/" "$AI_BACKUP/"
done &
LOOP_PID=$!
printf '%s\n' "$LOOP_PID" > "$LOOP_PID_FILE"

echo "Config sync started (PID: $LOOP_PID)"
echo "~/.config/nvim/lua is read-only (syncs from ~/dotfiles/lua only)"
