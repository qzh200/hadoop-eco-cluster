#!/usr/bin/env bash
# ============================================================
# 70_flume.sh - Flume 1.9.0（故障转移模式）
#   NODES[0]: agent1（exec 采集 weblog.log）
#   NODES[1]: collector1（Avro 52020 -> HDFS，主）
#   NODES[2]: collector2（Avro 52021 -> HDFS，备）
#   要求节点数 >= 3
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

FLUME_HOME="$INSTALL_DIR/flume"
FLUME_URL="https://repo.huaweicloud.com/apache/flume/1.9.0/${FLUME_TAR}"
WEBLOG="$FLUME_HOME/weblog.log"

# 修复 #39：动态计算 agent/collector 节点，不再硬编码下标
AGENT_NODE="${NODES[0]:-$MASTER_NODE}"
COLLECTOR1_NODE="${NODES[1]:-}"
COLLECTOR2_NODE="${NODES[2]:-}"

render_flume_conf() {
  if [ -z "$COLLECTOR1_NODE" ] || [ -z "$COLLECTOR2_NODE" ]; then
    log_err "Flume 故障转移模式要求集群节点数 >= 3，当前仅 ${#NODES[@]} 台"
    return 1
  fi
  log "渲染 Flume 故障转移配置..."
  mkdir -p "$FLUME_HOME/conf" "$TMP_DIR"
  # agent（主节点）
  render_file "$DEPLOY_ROOT/conf/agent-failover.conf.tpl" "$FLUME_HOME/conf/agent-failover.conf" \
    MASTER_NODE="$AGENT_NODE" WEBLOG="$WEBLOG" \
    NODE2="$COLLECTOR1_NODE" NODE3="$COLLECTOR2_NODE" \
    FLUME_COLLECTOR1_PORT="$FLUME_COLLECTOR1_PORT" FLUME_COLLECTOR2_PORT="$FLUME_COLLECTOR2_PORT"
  # collector1 / collector2 配置写到 /tmp，再分发
  render_file "$DEPLOY_ROOT/conf/collector-hdfs.conf.tpl" "$TMP_DIR/collector1.conf" \
    NODE="$COLLECTOR1_NODE" COLLECTOR="collector1" FLUME_PORT="$FLUME_COLLECTOR1_PORT" NAMESERVICE="$NAMESERVICE"
  render_file "$DEPLOY_ROOT/conf/collector-hdfs.conf.tpl" "$TMP_DIR/collector2.conf" \
    NODE="$COLLECTOR2_NODE" COLLECTOR="collector2" FLUME_PORT="$FLUME_COLLECTOR2_PORT" NAMESERVICE="$NAMESERVICE"
  # flume-env.sh
  if [ ! -f "$FLUME_HOME/conf/flume-env.sh" ]; then
    cp "$FLUME_HOME/conf/flume-env.sh.template" "$FLUME_HOME/conf/flume-env.sh"
  fi
  if ! grep -qFx "export JAVA_HOME=$INSTALL_DIR/jdk" "$FLUME_HOME/conf/flume-env.sh" 2>/dev/null; then
    printf '\nexport JAVA_HOME=%s\nexport JAVA_OPTS="-Xms512m -Xmx1024m -Duser.country=US -Duser.language=en"\n' "$INSTALL_DIR/jdk" >> "$FLUME_HOME/conf/flume-env.sh"
  fi
  log_ok "Flume 配置渲染完成"
}

install_flume() {
  init_log flume
  log "==== 安装 Flume（故障转移模式）===="
  ensure_package "$FLUME_TAR" "$FLUME_URL" || return 1
  if [ ! -d "$FLUME_HOME" ]; then
    run_step "解压 Flume" tar -zxvf "$SOFTWARE_DIR/$FLUME_TAR" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/apache-flume-1.9.0-bin" ]; then
      mv "$INSTALL_DIR/apache-flume-1.9.0-bin" "$FLUME_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/apache-flume-1.9.0-bin"
      return 1
    fi
  fi
  mkdir -p "$TMP_DIR"
  render_flume_conf || return 1
  chown -R "$RUN_USER":"$RUN_GROUP" "$FLUME_HOME"

  local block
  block="#Flume 环境变量
export FLUME_HOME=$FLUME_HOME
export PATH=\$PATH:\$FLUME_HOME/bin"
  append_profile "local" "export FLUME_HOME=$FLUME_HOME" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$FLUME_HOME" "$FLUME_HOME" || return 1
    append_profile "$node" "export FLUME_HOME=$FLUME_HOME" "$block"
  done

  # 下发各 collector 配置（动态节点，不再硬编码下标）
  scp $SSH_OPTS $SSH_ID -o BatchMode=yes "$TMP_DIR/collector1.conf" "${RUN_USER}@$(node_address "$COLLECTOR1_NODE"):/tmp/collector-hdfs.conf" 2>&1 | tee -a "$LOG_FILE"
  scp $SSH_OPTS $SSH_ID -o BatchMode=yes "$TMP_DIR/collector2.conf" "${RUN_USER}@$(node_address "$COLLECTOR2_NODE"):/tmp/collector-hdfs.conf" 2>&1 | tee -a "$LOG_FILE"
  remote "$COLLECTOR1_NODE" "mv /tmp/collector-hdfs.conf $FLUME_HOME/conf/collector-hdfs.conf && chown ${RUN_USER}:${RUN_GROUP} $FLUME_HOME/conf/collector-hdfs.conf" || return 1
  remote "$COLLECTOR2_NODE" "mv /tmp/collector-hdfs.conf $FLUME_HOME/conf/collector-hdfs.conf && chown ${RUN_USER}:${RUN_GROUP} $FLUME_HOME/conf/collector-hdfs.conf" || return 1
  log_ok "collector 配置已下发（$COLLECTOR1_NODE:$FLUME_COLLECTOR1_PORT / $COLLECTOR2_NODE:$FLUME_COLLECTOR2_PORT）"

  touch "$WEBLOG"
  chown "$RUN_USER":"$RUN_GROUP" "$WEBLOG"
  log_ok "Flume 安装完成（测试日志: $WEBLOG）"
}

start_flume() {
  init_log flume
  log "启动 Flume 故障转移集群（先 Collector 后 Agent）..."
  # collector 1 / 2
  local node collector
  for collector_idx in 1 2; do
    if [ "$collector_idx" = "1" ]; then
      node="$COLLECTOR1_NODE"; collector="collector1"
    else
      node="$COLLECTOR2_NODE"; collector="collector2"
    fi
    remote_step "启动 $node 的 $collector" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; mkdir -p $FLUME_HOME/logs $FLUME_HOME/run; cd $FLUME_HOME; nohup ./bin/flume-ng agent -n $collector -c conf -f conf/collector-hdfs.conf -Dflume.root.logger=INFO,console > logs/$collector.log 2>&1 & echo \$! > run/$collector.pid; sleep 1; cat run/$collector.pid'" || return 1
  done
  # 修复 #40：等待 collector 端口就绪后再启 agent
  wait_port "$COLLECTOR1_NODE" "$FLUME_COLLECTOR1_PORT" 30 || log_warn "collector1 端口未就绪"
  wait_port "$COLLECTOR2_NODE" "$FLUME_COLLECTOR2_PORT" 30 || log_warn "collector2 端口未就绪"
  sleep 2

  remote_step "启动 $AGENT_NODE 的 agent1" "$AGENT_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; mkdir -p $FLUME_HOME/logs $FLUME_HOME/run; cd $FLUME_HOME; nohup ./bin/flume-ng agent -n agent1 -c conf -f conf/agent-failover.conf -Dflume.root.logger=INFO,console > logs/agent1.log 2>&1 & echo \$! > run/agent1.pid; sleep 1; cat run/agent1.pid'" || return 1
  sleep 5
  log_ok "Flume 集群已启动"
}

stop_flume() {
  init_log flume
  local node
  for node in "${NODES[@]}"; do
    remote_step "停止 $node 的 Flume" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; pkill -f flume-ng 2>/dev/null; rm -f $FLUME_HOME/run/*.pid; echo stopped'" || true
  done
  log_ok "Flume 集群已停止"
}

# 修复 #41：用 HDFS 文件计数断言验证故障转移
test_flume() {
  init_log flume
  log "Flume 故障转移测试..."
  local rc=0
  local before
  before=$(remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/ 2>/dev/null | wc -l'" 2>/dev/null | tr -d '[:space:]')
  before=${before:-0}

  remote "$MASTER_NODE" "for i in 1 2 3 4 5; do echo \"Test message \$i - \$(date '+%F %T')\" >> $WEBLOG; done" 2>&1 | tee -a "$LOG_FILE"
  log "等待 20 秒让数据写入 HDFS..."
  sleep 20

  remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/*/ 2>/dev/null | tail -5'" 2>&1 | tee -a "$LOG_FILE" || rc=1

  log "故障转移验证：停止主 Collector（$COLLECTOR1_NODE），继续写入数据..."
  remote "$COLLECTOR1_NODE" "pkill -f flume-ng 2>/dev/null; echo collector1 stopped" 2>&1 | tee -a "$LOG_FILE"
  wait_port "$COLLECTOR1_NODE" "$FLUME_COLLECTOR1_PORT" 5 2>/dev/null
  # agent failover 自身有 maxpenalty=10000ms（10 秒），给 20 秒窗口
  sleep 20
  remote "$MASTER_NODE" "for i in 6 7 8 9 10; do echo \"Failover message \$i - \$(date '+%F %T')\" >> $WEBLOG; done" 2>&1 | tee -a "$LOG_FILE"
  sleep 15

  local after
  after=$(remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/*/ 2>/dev/null | wc -l'" 2>/dev/null | tr -d '[:space:]')
  after=${after:-0}
  log "HDFS 文件数: 故障前=$before, 故障后=$after"
  if [ "$after" -gt "$before" ]; then
    log_ok "故障转移有效：collector1 挂掉后数据由 collector2 接管（HDFS 持续增长）"
  else
    log_warn "故障转移未验证：HDFS 文件数未增长，可能 agent 没切到 collector2"
    rc=1
  fi

  # 恢复主 collector
  remote "$COLLECTOR1_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; cd $FLUME_HOME; nohup ./bin/flume-ng agent -n collector1 -c conf -f conf/collector-hdfs.conf -Dflume.root.logger=INFO,console > logs/collector1.log 2>&1 & echo \$! > run/collector1.pid; sleep 1'" 2>&1 | tee -a "$LOG_FILE"
  return "$rc"
}

status_flume() {
  init_log flume
  local node
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    remote "$node" "ps aux | grep -v grep | grep -oE 'flume-ng agent -n [a-z0-9]+' | head -1 || echo '   缺 Flume 进程'" 2>/dev/null
  done
}

menu_flume() {
  init_log flume
  while :; do
    echo
    echo "${CLR_BOLD}==== Flume（故障转移模式）====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test，含故障转移验证）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_flume;;
      2) start_flume;;
      3) stop_flume;;
      4) test_flume;;
      5) status_flume;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "flume" "Flume 故障转移" "${1:-menu}"
