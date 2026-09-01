#!/usr/bin/env bash
# ============================================================
# common.sh - 公共函数库
# 被所有组件脚本 source 使用，提供：
#   配置加载 / 日志 / 命令执行 / 远程执行 / 文件分发 /
#   安装包检查补全 / 模板渲染 / 菜单辅助
# ============================================================

# 部署根目录（lib 的上一级）
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CLUSTER_CONF="$DEPLOY_ROOT/config/cluster.conf"
LOG_DIR="$DEPLOY_ROOT/log"
# 本地安装包目录（与 deploy 平级，通常为仓库根目录下的 installer）
INSTALLER_DIR="$DEPLOY_ROOT/../installer"
COMPONENTS_DIR="$DEPLOY_ROOT/components"

COMPONENT="main"
LOG_FILE=""

SSH_OPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o LogLevel=ERROR"

# 颜色（菜单展示用）
CLR_RED=$'\033[31m'
CLR_GREEN=$'\033[32m'
CLR_YELLOW=$'\033[33m'
CLR_BLUE=$'\033[34m'
CLR_BOLD=$'\033[1m'
CLR_OFF=$'\033[0m'

# ------------------------------------------------------------
# 配置加载
# ------------------------------------------------------------
load_config() {
  if [ -f "$CLUSTER_CONF" ]; then
    # shellcheck disable=SC1090
    . "$CLUSTER_CONF"
  else
    echo "[WARN] 未找到配置文件 $CLUSTER_CONF，使用默认值"
  fi
  NODES=("${NODES[@]:-hadoop01 hadoop02 hadoop03}")
  NODE_IPS=("${NODE_IPS[@]:-10.1.100.20 10.1.100.21 10.1.100.22}")
  : "${MASTER_NODE:=${NODES[0]}}"
  : "${RUN_USER:=hadooper}"
  : "${RUN_GROUP:=hadooper}"
  : "${INSTALL_DIR:=/export/servers}"
  : "${SOFTWARE_DIR:=/export/software}"
  : "${DATA_DIR:=/export/data}"
  : "${NAMESERVICE:=mycluster}"
  : "${MYSQL_ROOT_PASSWORD:=root123456}"
  : "${HIVE_DB_NAME:=hive}"
  : "${HIVE_DB_USER:=hive}"
  : "${HIVE_DB_PASSWORD:=hive123456}"
  : "${HIVE_METASTORE_PORT:=9083}"
  : "${HIVE_SERVER2_PORT:=10000}"
}

# ------------------------------------------------------------
# 日志
# ------------------------------------------------------------
init_log() {
  COMPONENT="${1:-$COMPONENT}"
  LOG_FILE="$LOG_DIR/${COMPONENT}.log"
  mkdir -p "$LOG_DIR"
  touch "$LOG_FILE"
}

log()      { echo "$(date '+%F %T') [INFO ] [$COMPONENT] $*" | tee -a "${LOG_FILE:-/dev/null}"; }
log_ok()   { echo "${CLR_GREEN}$(date '+%F %T') [ OK  ] [$COMPONENT] $*${CLR_OFF}" | tee -a "${LOG_FILE:-/dev/null}"; }
log_warn() { echo "${CLR_YELLOW}$(date '+%F %T') [WARN ] [$COMPONENT] $*${CLR_OFF}" | tee -a "${LOG_FILE:-/dev/null}"; }
log_err()  { echo "${CLR_RED}$(date '+%F %T') [ERROR] [$COMPONENT] $*${CLR_OFF}" | tee -a "${LOG_FILE:-/dev/null}"; }

# 执行一个步骤：输出描述、执行命令、记录日志，失败返回非 0
run_step() {
  local desc="$1"
  shift
  log ">>> $desc"
  "$@" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  local ret=${PIPESTATUS[0]}
  if [ "$ret" -eq 0 ]; then
    log_ok "$desc：成功"
  else
    log_err "$desc：失败（退出码 $ret）"
  fi
  return "$ret"
}

# 在本地以指定用户执行（root 场景可直接调用）
run_as_user() {
  local user="$1"
  shift
  su - "$user" -c "$*"
}

# ------------------------------------------------------------
# 远程执行（依赖已配置好的 SSH 免密，以 hadooper 身份执行）
# 用法: remote <node> <command-string>
# ------------------------------------------------------------
remote() {
  local node="$1"
  shift
  local cmd="$1"
  # 通过 stdin 交给远端 bash 执行，避免多层引号转义问题
  printf '%s' "$cmd" | ssh $SSH_OPTS "$node" "source /etc/profile >/dev/null 2>&1; bash -s"
}

# 远程执行并记录日志
remote_step() {
  local desc="$1" node="$2" cmd="$3"
  log ">>> [$node] $desc"
  remote "$node" "$cmd" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  local ret=${PIPESTATUS[0]}
  if [ "$ret" -eq 0 ]; then log_ok "[$node] $desc：成功"; else log_err "[$node] $desc：失败"; fi
  return "$ret"
}

# 在所有节点执行同一条命令
remote_all() {
  local desc="$1"
  shift
  local rc=0
  for node in "${NODES[@]}"; do
    remote_step "$desc" "$node" "$1" || rc=1
  done
  return "$rc"
}

# ------------------------------------------------------------
# 分发目录到节点（scp 到 /tmp 后移动到目标位置）
# 用法: distribute_dir <node> <src> <dst>
# ------------------------------------------------------------
distribute_dir() {
  local node="$1" src="$2" dst="$3"
  log ">>> 分发 $src 到 $node:$dst"
  scp $SSH_OPTS -r "$src" "$node:/tmp/_dist_dir_" 2>&1 | tee -a "${LOG_FILE:-/dev/null}" || return 1
  remote "$node" "sudo rm -rf '$dst' && sudo mv /tmp/_dist_dir_ '$dst' && sudo chown -R ${RUN_USER}:${RUN_GROUP} '$dst'" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  log_ok "分发完成: $node:$dst"
}

# 追加环境变量到 /etc/profile（本地或远程，幂等）
append_profile() {
  local node="$1" marker="$2"
  shift 2
  local block="$*"
  local tmpf="$DEPLOY_ROOT/tmp/profile_block_$$"
  mkdir -p "$DEPLOY_ROOT/tmp"
  printf '%s\n' "$block" > "$tmpf"
  if [ "$node" = "local" ]; then
    grep -qF "$marker" /etc/profile 2>/dev/null || {
      cat "$tmpf" | sudo tee -a /etc/profile >/dev/null
    }
  else
    scp $SSH_OPTS "$tmpf" "$node:/tmp/profile_block" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
    remote "$node" "sudo bash -c 'grep -qF \"$marker\" /etc/profile || cat /tmp/profile_block >> /etc/profile; rm -f /tmp/profile_block'" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  fi
  rm -f "$tmpf"
  log_ok "[$node] 环境变量已写入 /etc/profile"
}

# ------------------------------------------------------------
# 安装包检查 / 补全
#   1) 集群 SOFTWARE_DIR 已有 -> 直接使用
#   2) 本地 installer 目录已有 -> 复制过去
#   3) 都没有 -> wget 下载
# ------------------------------------------------------------
ensure_package() {
  local file="$1" url="$2"
  mkdir -p "$SOFTWARE_DIR"
  if [ -f "$SOFTWARE_DIR/$file" ]; then
    log "安装包已存在: $SOFTWARE_DIR/$file ($(du -h "$SOFTWARE_DIR/$file" 2>/dev/null | cut -f1))"
    return 0
  fi
  if [ -n "$INSTALLER_DIR" ] && [ -f "$INSTALLER_DIR/$file" ]; then
    log "从本地安装包目录复制: $INSTALLER_DIR/$file -> $SOFTWARE_DIR/"
    cp "$INSTALLER_DIR/$file" "$SOFTWARE_DIR/" || return 1
    log_ok "安装包就绪: $SOFTWARE_DIR/$file"
    return 0
  fi
  log_warn "安装包 $file 不存在，开始下载: $url"
  command -v wget >/dev/null 2>&1 || { log_err "缺少 wget，请先安装（apt install -y wget）"; return 1; }
  wget -c -P "$SOFTWARE_DIR" "$url" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  local ret=${PIPESTATUS[0]}
  if [ "$ret" -eq 0 ] && [ -f "$SOFTWARE_DIR/$file" ]; then
    log_ok "下载完成: $SOFTWARE_DIR/$file"
  else
    log_err "下载失败: $url"
  fi
  return "$ret"
}

# ------------------------------------------------------------
# 模板渲染：把 @KEY@ 替换为值
# 用法: render_file <模板> <目标> KEY1=VAL1 KEY2=VAL2 ...
# ------------------------------------------------------------
render_file() {
  local src="$1" dst="$2"
  shift 2
  local tmp="${dst}.tmp"
  cp "$src" "$tmp"
  local key val
  while [ $# -gt 0 ]; do
    key="${1%%=*}"
    val="${1#*=}"
    # 将多行内容里的换行转义为 sed 替换可识别的形式
    val=$(printf '%s' "$val" | sed ':a;N;$!ba;s/\n/\\n/g')
    # 转义 sed 替换中的 & 字符（如 JDBC URL 中的 &amp;）
    val="${val//&/\\&}"
    sed -i "s|@${key}@|${val}|g" "$tmp"
    shift
  done
  mv "$tmp" "$dst"
}

# 用文件内容替换占位行（适合插入多行 XML 片段）
insert_into_file() {
  local placeholder="$1" content_file="$2" dst="$3"
  sed -i "/${placeholder}/r ${content_file}" "$dst"
  sed -i "/${placeholder}/d" "$dst"
}

# ------------------------------------------------------------
# 菜单辅助
# ------------------------------------------------------------
read_choice() {
  local prompt="${1:-请选择: }" choice
  while :; do
    if ! read -rp "$prompt" choice; then
      # 输入结束（EOF/非交互）时默认退出菜单，避免死循环
      echo "0"
      return 0
    fi
    case "$choice" in
      ''|*[!0-9]*) echo "${CLR_RED}请输入数字选项${CLR_OFF}";;
      *) echo "$choice"; return 0;;
    esac
  done
}

wait_port() {
  local node="$1" port="$2" timeout="${3:-30}"
  local i=0
  while [ "$i" -lt "$timeout" ]; do
    if remote "$node" "ss -tlnp 2>/dev/null | grep -q ':$port ' || netstat -tlnp 2>/dev/null | grep -q ':$port '" 2>/dev/null; then
      log_ok "[$node] 端口 $port 已监听"
      return 0
    fi
    sleep 2
    i=$((i+2))
  done
  log_warn "[$node] 等待端口 $port 超时"
  return 1
}

# 检查节点上的 Java 进程（jps 过滤）
check_jps() {
  local node="$1" pattern="$2"
  remote "$node" "source /etc/profile >/dev/null 2>&1; jps -l 2>/dev/null | grep -E '$pattern' | sed 's/^/    /'"
}

# ------------------------------------------------------------
# 组件脚本统一入口
# 每个组件脚本实现 install_<name>/start_<name>/... 并调用 run_component
# ------------------------------------------------------------
run_component() {
  local name="$1" title="$2" action="$3"
  COMPONENT_NAME="$name"
  init_log "$name"
  case "$action" in
    install) "install_${name}";;
    start)   "start_${name}";;
    stop)    "stop_${name}";;
    test)    "test_${name}";;
    status)  "status_${name}";;
    log)     tail -n 100 "$LOG_FILE";;
    menu)    "menu_${name}";;
    *)
      echo "用法: $0 {install|start|stop|test|status|log|menu}"
      return 2;;
  esac
}
