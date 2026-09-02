#!/usr/bin/env bash
# ============================================================
# 10_zookeeper.sh - ZooKeeper 集群
#   安装/分发/启动/停止/测试/状态
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

ZK_HOME="$INSTALL_DIR/zookeeper"
ZK_URL="https://repo.huaweicloud.com/apache/zookeeper/zookeeper-3.8.5/${ZOOKEEPER_TAR}"

render_zoo_cfg() {
  mkdir -p "$ZK_HOME/conf" "$ZK_HOME/data"
  local servers=""
  local i
  for i in "${!NODES[@]}"; do
    servers+="server.$((i+1))=${NODES[$i]}:2888:3888"$'\n'
  done
  render_file "$DEPLOY_ROOT/conf/zoo.cfg.tpl" "$ZK_HOME/conf/zoo.cfg" \
    INSTALL_DIR="$INSTALL_DIR" \
    ZOOKEEPER_PORT="$ZOOKEEPER_PORT" \
    ZK_SERVERS="$servers"
}

install_zookeeper() {
  init_log zookeeper
  log "==== 安装 ZooKeeper ===="
  ensure_package "$ZOOKEEPER_TAR" "$ZK_URL" || return 1
  if [ ! -d "$ZK_HOME" ]; then
    run_step "解压 ZooKeeper" tar -zxvf "$SOFTWARE_DIR/$ZOOKEEPER_TAR" -C "$INSTALL_DIR/" || return 1
    mv "$INSTALL_DIR/apache-zookeeper-3.8.5-bin" "$ZK_HOME"
  fi
  render_zoo_cfg
  echo 1 > "$ZK_HOME/data/myid"
  chown -R "$RUN_USER":"$RUN_GROUP" "$ZK_HOME"
  chmod -R 755 "$ZK_HOME"
  log_ok "[$MASTER_NODE] ZooKeeper 目录就绪（myid=1）"

  local block
  block="#ZooKeeper 环境变量
export ZOOKEEPER_HOME=$ZK_HOME
export PATH=\$PATH:\$ZOOKEEPER_HOME/bin"
  append_profile "local" "export ZOOKEEPER_HOME=$ZK_HOME" "$block"

  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$ZK_HOME" "$ZK_HOME" || return 1
    if remote "$node" "echo $((i+1)) > $ZK_HOME/data/myid && chown -R ${RUN_USER}:${RUN_GROUP} $ZK_HOME" >/dev/null; then
      log_ok "[$node] myid=$((i+1))"
    else
      log_err "[$node] myid 写入失败"
      return 1
    fi
    append_profile "$node" "export ZOOKEEPER_HOME=$ZK_HOME" "$block"
  done
  log_ok "ZooKeeper 安装完成"
}

start_zookeeper() {
  init_log zookeeper
  log "启动 ZooKeeper 集群..."
  local rc=0
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    if remote "$node" "source /etc/profile >/dev/null 2>&1; $ZOOKEEPER_HOME/bin/zkServer.sh status >/dev/null 2>&1 || $ZOOKEEPER_HOME/bin/zkServer.sh start" >/dev/null 2>&1; then
      log_ok "[$node] 启动指令已发送"
    else
      log_err "[$node] 启动失败"
      rc=1
    fi
  done
  sleep 5
  # 验证 leader/follower 选举结果
  for node in "${NODES[@]}"; do
    local mode
    mode=$(remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh status 2>/dev/null | grep -Eo 'leader|follower|standalone' | head -1")
    if [ -n "$mode" ]; then
      log_ok "[$node] 模式=$mode"
    else
      log_err "[$node] 模式获取失败"
      rc=1
    fi
  done
  if [ "$rc" -eq 0 ]; then log_ok "ZooKeeper 已启动"; else log_warn "ZooKeeper 部分节点异常"; fi
  return "$rc"
}

stop_zookeeper() {
  init_log zookeeper
  local rc=0
  for node in "${NODES[@]}"; do
    if remote "$node" "source /etc/profile >/dev/null 2>&1; $ZOOKEEPER_HOME/bin/zkServer.sh stop" >/dev/null 2>&1; then
      log_ok "[$node] 已停止"
    else
      log_warn "[$node] 停止失败（可能已停止）"
    fi
  done
  return 0
}

test_zookeeper() {
  init_log zookeeper
  log "ZooKeeper 集群测试..."
  local rc=0
  for node in "${NODES[@]}"; do
    local mode
    mode=$(remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh status 2>/dev/null | grep -Eo 'leader|follower|standalone' | head -1")
    if [ -n "$mode" ]; then
      log_ok "[$node] 模式=$mode"
    else
      log_err "[$node] 状态获取失败"
      rc=1
    fi
    check_jps "$node" "QuorumPeerMain" >/dev/null || { log_err "[$node] 缺少 QuorumPeerMain 进程"; rc=1; }
  done
  if [ "$rc" -eq 0 ]; then log_ok "ZooKeeper 测试通过"; else log_err "ZooKeeper 测试失败"; fi
  return "$rc"
}

status_zookeeper() {
  init_log zookeeper
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh status 2>/dev/null | tail -2" 2>/dev/null | sed 's/^/    /'
    check_jps "$node" "QuorumPeerMain" 2>/dev/null || echo "    无 QuorumPeerMain 进程"
  done
}

menu_zookeeper() {
  init_log zookeeper
  while :; do
    echo
    echo "${CLR_BOLD}==== ZooKeeper ====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_zookeeper;;
      2) start_zookeeper;;
      3) stop_zookeeper;;
      4) test_zookeeper;;
      5) status_zookeeper;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "zookeeper" "ZooKeeper" "${1:-menu}"