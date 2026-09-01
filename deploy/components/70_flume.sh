#!/usr/bin/env bash
# ============================================================
# 70_flume.sh - Flume 1.9.0（故障转移模式）
#   hadoop01: agent1（exec 采集 weblog.log）
#   hadoop02: collector1（Avro 52020 -> HDFS，主）
#   hadoop03: collector2（Avro 52021 -> HDFS，备）
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

FLUME_HOME="$INSTALL_DIR/flume"
FLUME_URL="https://repo.huaweicloud.com/apache/flume/1.9.0/${FLUME_TAR}"
WEBLOG="$FLUME_HOME/weblog.log"

render_flume_conf() {
  log "渲染 Flume 故障转移配置..."
  mkdir -p "$FLUME_HOME/conf"
  # agent（主节点）
  render_file "$DEPLOY_ROOT/conf/agent-failover.conf.tpl" "$FLUME_HOME/conf/agent-failover.conf" \
    MASTER_NODE="$MASTER_NODE" WEBLOG="$WEBLOG" \
    NODE2="${NODES[1]}" NODE3="${NODES[2]}" \
    FLUME_COLLECTOR1_PORT="$FLUME_COLLECTOR1_PORT" FLUME_COLLECTOR2_PORT="$FLUME_COLLECTOR2_PORT"
  # collector1（hadoop02）/ collector2（hadoop03）
  render_file "$DEPLOY_ROOT/conf/collector-hdfs.conf.tpl" "$DEPLOY_ROOT/tmp/collector1.conf" \
    NODE="${NODES[1]}" COLLECTOR="collector1" FLUME_PORT="$FLUME_COLLECTOR1_PORT" NAMESERVICE="$NAMESERVICE"
  render_file "$DEPLOY_ROOT/conf/collector-hdfs.conf.tpl" "$DEPLOY_ROOT/tmp/collector2.conf" \
    NODE="${NODES[2]}" COLLECTOR="collector2" FLUME_PORT="$FLUME_COLLECTOR2_PORT" NAMESERVICE="$NAMESERVICE"
  # flume-env.sh
  [ -f "$FLUME_HOME/conf/flume-env.sh" ] || cp "$FLUME_HOME/conf/flume-env.sh.template" "$FLUME_HOME/conf/flume-env.sh"
  grep -q "export JAVA_HOME=$INSTALL_DIR/jdk" "$FLUME_HOME/conf/flume-env.sh" 2>/dev/null || \
    echo -e "\nexport JAVA_HOME=$INSTALL_DIR/jdk" >> "$FLUME_HOME/conf/flume-env.sh"
  log_ok "Flume 配置渲染完成"
}

install_flume() {
  init_log flume
  log "==== 安装 Flume（故障转移模式）===="
  ensure_package "$FLUME_TAR" "$FLUME_URL" || return 1
  if [ ! -d "$FLUME_HOME" ]; then
    run_step "解压 Flume" tar -zxvf "$SOFTWARE_DIR/$FLUME_TAR" -C "$INSTALL_DIR/" || return 1
    mv "$INSTALL_DIR/apache-flume-1.9.0-bin" "$FLUME_HOME"
  fi
  mkdir -p "$DEPLOY_ROOT/tmp"
  render_flume_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$FLUME_HOME"

  local block
  block=$'#Flume环境变量\nexport FLUME_HOME='"$FLUME_HOME"$'\nexport PATH=$PATH:$FLUME_HOME/bin'
  append_profile "local" "export FLUME_HOME=$FLUME_HOME" "$block"

  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$FLUME_HOME" "$FLUME_HOME" || return 1
    append_profile "$node" "export FLUME_HOME=$FLUME_HOME" "$block"
  done
  # 下发各自的 collector 配置
  scp $SSH_OPTS "$DEPLOY_ROOT/tmp/collector1.conf" "${NODES[1]}:/tmp/collector-hdfs.conf" 2>&1 | tee -a "$LOG_FILE"
  scp $SSH_OPTS "$DEPLOY_ROOT/tmp/collector2.conf" "${NODES[2]}:/tmp/collector-hdfs.conf" 2>&1 | tee -a "$LOG_FILE"
  remote "${NODES[1]}" "mv /tmp/collector-hdfs.conf $FLUME_HOME/conf/collector-hdfs.conf && chown ${RUN_USER}:${RUN_GROUP} $FLUME_HOME/conf/collector-hdfs.conf" || return 1
  remote "${NODES[2]}" "mv /tmp/collector-hdfs.conf $FLUME_HOME/conf/collector-hdfs.conf && chown ${RUN_USER}:${RUN_GROUP} $FLUME_HOME/conf/collector-hdfs.conf" || return 1
  log_ok "collector 配置已下发（${NODES[1]}:$FLUME_COLLECTOR1_PORT / ${NODES[2]}:$FLUME_COLLECTOR2_PORT）"

  touch "$WEBLOG"
  chown "$RUN_USER":"$RUN_GROUP" "$WEBLOG"
  log_ok "Flume 安装完成（测试日志: $WEBLOG）"
}

start_flume() {
  init_log flume
  log "启动 Flume 故障转移集群（先 Collector 后 Agent）..."
  local i node
  for i in 1 2; do
    node="${NODES[$i]}"
    local collector="collector$i"
    remote_step "启动 $node 的 $collector" "$node" "mkdir -p $FLUME_HOME/logs $FLUME_HOME/run; nohup $FLUME_HOME/bin/flume-ng agent -n $collector -c conf -f $FLUME_HOME/conf/collector-hdfs.conf -Dflume.root.logger=INFO,console > $FLUME_HOME/logs/$collector.log 2>&1 & echo \$! > $FLUME_HOME/run/$collector.pid"
  done
  sleep 8
  remote_step "启动 $MASTER_NODE 的 agent1" "$MASTER_NODE" "mkdir -p $FLUME_HOME/logs $FLUME_HOME/run; nohup $FLUME_HOME/bin/flume-ng agent -n agent1 -c conf -f $FLUME_HOME/conf/agent-failover.conf -Dflume.root.logger=INFO,console > $FLUME_HOME/logs/agent1.log 2>&1 & echo \$! > $FLUME_HOME/run/agent1.pid"
  sleep 8
  log_ok "Flume 集群已启动"
}

stop_flume() {
  init_log flume
  for node in "${NODES[@]}"; do
    remote_step "停止 $node 的 Flume" "$node" "pkill -f flume-ng 2>/dev/null; rm -f $FLUME_HOME/run/*.pid; echo stopped"
  done
  log_ok "Flume 集群已停止"
}

test_flume() {
  init_log flume
  log "Flume 故障转移测试："
  local rc=0
  remote "$MASTER_NODE" "echo \"Test message 1 - \$(date '+%F %T')\" >> $WEBLOG; echo \"Test message 2 - \$(date '+%F %T')\" >> $WEBLOG; echo \"Test message 3 - \$(date '+%F %T')\" >> $WEBLOG" 2>&1 | tee -a "$LOG_FILE"
  log "等待 20 秒让数据写入 HDFS..."
  sleep 20
  remote "$MASTER_NODE" "hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/ 2>/dev/null && echo '--- 最新数据 ---' && hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/*/ 2>/dev/null | tail -5" 2>&1 | tee -a "$LOG_FILE" || rc=1

  log "故障转移验证：停止主 Collector（${NODES[1]}），继续写入数据..."
  remote "${NODES[1]}" "pkill -f flume-ng 2>/dev/null; echo collector1 stopped" 2>&1 | tee -a "$LOG_FILE"
  remote "$MASTER_NODE" "echo \"Failover message - \$(date '+%F %T')\" >> $WEBLOG" 2>&1 | tee -a "$LOG_FILE"
  sleep 20
  remote "$MASTER_NODE" "echo '--- 故障转移后 HDFS 数据 ---'; hdfs dfs -ls hdfs://$NAMESERVICE/flume/events/*/ 2>/dev/null | tail -5" 2>&1 | tee -a "$LOG_FILE"
  remote "${NODES[2]}" "grep -c 'Writing file\|Renaming\|Event' $FLUME_HOME/logs/collector2.log 2>/dev/null | head -1; echo 'collector2 日志存在: '; ls -l $FLUME_HOME/logs/collector2.log 2>/dev/null" 2>&1 | tee -a "$LOG_FILE" || rc=1
  log_ok "测试结束。请查看上方输出确认：主 Collector 故障后数据自动切换至 ${NODES[2]} 并写入 HDFS"
  return "$rc"
}

status_flume() {
  init_log flume
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    remote "$node" "ps aux | grep -v grep | grep -oE 'flume-ng agent -n [a-z0-9]+' | head -1 || echo '   无 Flume 进程'" 2>/dev/null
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
    esac
  done
}

run_component "flume" "Flume 故障转移" "${1:-menu}"
