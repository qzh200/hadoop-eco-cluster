#!/usr/bin/env bash
# ============================================================
# common.sh - 公共函数库
# 被所有组件脚本 source 使用，提供：
#   配置加载 / 日志 / 命令执行 / 远程执行 / 文件分发 /
#   安装包检查补全 / 模板渲染 / 菜单辅助
# ============================================================
set -u
set -o pipefail

# 部署根目录（lib 的上一级）
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CLUSTER_CONF="$DEPLOY_ROOT/config/cluster.conf"
LOG_DIR="$DEPLOY_ROOT/log"
# 本地安装包目录（与 deploy 同级，通常为仓库根目录下的 installer）
INSTALLER_DIR="$DEPLOY_ROOT/../installer"
COMPONENTS_DIR="$DEPLOY_ROOT/components"
TMP_DIR="$DEPLOY_ROOT/tmp"

# 统一的退出 trap：清理本次进程产生的临时文件
trap 'rm -f "$TMP_DIR"/profile_block_$$.* "$TMP_DIR"/authorized_keys_$$.* 2>/dev/null || true' EXIT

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

  # 修复 #6：使用 if 判断设置默认值，避免 ${arr[@]:-default} 被合并为单元素
  if [ -z "${NODES+x}" ] || [ "${#NODES[@]}" = "0" ]; then NODES=(hadoop01 hadoop02 hadoop03); fi
  if [ -z "${NODE_IPS+x}" ] || [ "${#NODE_IPS[@]}" = "0" ]; then NODE_IPS=(10.1.100.20 10.1.100.21 10.1.100.22); fi

  : "${MASTER_NODE:=${NODES[0]:-hadoop01}}"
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

  # 各组件 HOME 派生（修复 #1：脚本不再依赖写进 /etc/profile 后的环境变量）
  : "${ZOOKEEPER_HOME:=$INSTALL_DIR/zookeeper}"
  : "${HADOOP_HOME:=$INSTALL_DIR/hadoop}"
  : "${SPARK_HOME:=$INSTALL_DIR/spark}"
  : "${HBASE_HOME:=$INSTALL_DIR/hbase}"
  : "${HIVE_HOME:=$INSTALL_DIR/hive-4.0.1}"
  : "${KAFKA_HOME:=$INSTALL_DIR/kafka}"
  : "${FLUME_HOME:=$INSTALL_DIR/flume}"
  : "${FLINK_HOME:=$INSTALL_DIR/flink}"
  : "${MAHOUT_HOME:=$INSTALL_DIR/mahout/apache-mahout-distribution-14.1}"

  export ZOOKEEPER_HOME HADOOP_HOME SPARK_HOME HBASE_HOME HIVE_HOME \
         KAFKA_HOME FLUME_HOME FLINK_HOME MAHOUT_HOME \
         RUN_USER RUN_GROUP INSTALL_DIR SOFTWARE_DIR DATA_DIR NODES NODE_IPS \
         MASTER_NODE NAMESERVICE HIVE_DB_NAME HIVE_DB_USER HIVE_DB_PASSWORD \
         MYSQL_ROOT_PASSWORD HIVE_METASTORE_PORT HIVE_SERVER2_PORT

  # 远程 ssh/scp 统一使用 hadooper 的私钥（部署进程可能是 root/qzh，默认会用错 key）
  SSH_ID="-i /home/${RUN_USER}/.ssh/id_rsa"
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

# 在本地以指定用户执行
run_as_user() {
  local user="$1"
  shift
  su - "$user" -c "$*"
}

# ------------------------------------------------------------
# 远程执行（依赖已配置好的 SSH 免密，以 hadooper 身份执行）
# 用法: remote <node> <command-string>
# ------------------------------------------------------------
# 节点名 -> IP 映射：部署阶段 SSH/scp 统一走 IP；
# 未知节点（自定义主机名/IP）原样返回，便于兼容。
node_address() {
  local node="$1" i
  for i in "${!NODES[@]}"; do
    if [ "$node" = "${NODES[$i]}" ]; then
      printf '%s' "${NODE_IPS[$i]}"
      return 0
    fi
  done
  printf '%s' "$node"
}

remote() {
  local node="$1"
  shift
  local cmd="$1" addr
  addr=$(node_address "$node")
  # 通过 stdin 交给远端 bash 执行，避免多层引号转义问题
  printf '%s' "$cmd" | ssh $SSH_OPTS $SSH_ID -o BatchMode=yes "${RUN_USER}@$addr" "source /etc/profile >/dev/null 2>&1; bash -s"
}

# 远端以 hadooper 身份执行（修复 #5：hadoop 命令需要切到业务用户）
remote_as_user() {
  local node="$1"
  shift
  local cmd="$1" addr
  addr=$(node_address "$node")
  printf '%s' "$cmd" | ssh $SSH_OPTS $SSH_ID -o BatchMode=yes "${RUN_USER}@$addr" "source /etc/profile >/dev/null 2>&1; su - ${RUN_USER} -c 'bash -s' <<'__EOF__
$cmd
__EOF__"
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

# 在所有节点执行同一命令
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
# 分发目录到节点（SSH 流式传输，避免远端临时目录占用双份空间）
distribute_dir() {
  local node="$1" src="$2" dst="$3" addr
  addr=$(node_address "$node")
  log ">>> 分发 $src 到 $node($addr):$dst"
  if ! tar -C "$src" -cf - . | ssh $SSH_OPTS $SSH_ID -o BatchMode=yes "${RUN_USER}@$addr" "sudo -n rm -rf '$dst' && sudo -n mkdir -p '$dst' && sudo -n tar -C '$dst' -xf - && sudo -n chown -R ${RUN_USER}:${RUN_GROUP} '$dst'" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"; then
    log_err "[$node] $dst 分发失败"
    return 1
  fi
  log_ok "[$node] $dst 分发完成"
}
# 环境变量写入 /etc/profile（去重基于 marker 完整行匹配）
# ------------------------------------------------------------
append_profile() {
  local node="$1" marker="$2"
  shift 2
  local block="$*"
  local tmpf="$TMP_DIR/profile_block_$$.$RANDOM"
  mkdir -p "$TMP_DIR"
  printf '%s\n' "$block" > "$tmpf"
  if [ "$node" = "local" ]; then
    grep -qFx "$marker" /etc/profile 2>/dev/null || {
      cat "$tmpf" | sudo tee -a /etc/profile >/dev/null
    }
  else
    scp $SSH_OPTS $SSH_ID -o BatchMode=yes "$tmpf" "${RUN_USER}@$(node_address "$node"):/tmp/profile_block" 2>&1 | tee -a "${LOG_FILE:-/dev/null}" || { rm -f "$tmpf"; return 1; }
    remote "$node" "sudo bash -c 'grep -qFx \"$marker\" /etc/profile || cat /tmp/profile_block >> /etc/profile; rm -f /tmp/profile_block'" 2>&1 | tee -a "${LOG_FILE:-/dev/null}" || { rm -f "$tmpf"; return 1; }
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
package_valid() {
  local path="$1" name="${1##*/}"
  case "$name" in
    *.tar.gz|*.tgz) tar -tzf "$path" >/dev/null 2>&1 ;;
    *.tar.bz2) tar -tjf "$path" >/dev/null 2>&1 ;;
    *.tar.xz) tar -tJf "$path" >/dev/null 2>&1 ;;
    *.jar) if command -v jar >/dev/null 2>&1; then jar tf "$path" >/dev/null 2>&1; elif command -v unzip >/dev/null 2>&1; then unzip -tq "$path" >/dev/null 2>&1; else test -s "$path"; fi ;;
    *) test -s "$path" ;;
  esac
}
ensure_package() {
  local file="$1" url="$2"
  local path="$SOFTWARE_DIR/$file"
  mkdir -p "$SOFTWARE_DIR"
  if [ -f "$path" ] && package_valid "$path"; then
    log "安装包已存在: $path ($(du -h "$path" 2>/dev/null | cut -f1))"
    return 0
  fi
  [ -f "$path" ] && { log_warn "安装包校验失败，删除并重新获取: $path"; rm -f "$path"; }
  if [ -n "$INSTALLER_DIR" ] && [ -f "$INSTALLER_DIR/$file" ]; then
    cp "$INSTALLER_DIR/$file" "$path" || return 1
    package_valid "$path" && { log_ok "安装包就绪: $path"; return 0; }
    log_warn "本地安装包校验失败，删除: $path"
    rm -f "$path"
  fi
  log_warn "安装包 $file 不存在或无效，开始下载: $url"
  command -v wget >/dev/null 2>&1 || { log_err "缺少 wget"; return 1; }
  wget -c -P "$SOFTWARE_DIR" "$url" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  local ret=${PIPESTATUS[0]}
  if [ "$ret" -eq 0 ] && package_valid "$path"; then
    log_ok "下载完成: $path"
    return 0
  fi
  log_err "下载失败或安装包校验失败: $url"
  rm -f "$path"
  return 1
}

# ------------------------------------------------------------
# 模板渲染：把 @KEY@ 替换为 value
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
    # 将多行内容里的换行转为 sed 可识别的形式
    val=$(printf '%s' "$val" | sed ':a;N;$!ba;s/\n/\\n/g')
    # 转义 sed 替换中的 & 字符（如 JDBC URL 中的 &）
    val="${val//&/\\&}"
    # 转义分隔符 |
    val="${val//|/\\|}"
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

# 等待远端端口就绪（timeout 单位：轮询次数，每次 2 秒；timeout=30 ≈ 60 秒）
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

# 修复 #25：测试 SSH 连通但不依赖 ping（很多内网禁 ICMP）
test_ssh() {
  local node="$1" addr
  addr=$(node_address "$node")
  ssh $SSH_OPTS $SSH_ID -o BatchMode=yes "${RUN_USER}@$addr" "echo ok" >/dev/null 2>&1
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
