#!/usr/bin/env bash
# ============================================================
# 60_kafka.sh - Kafka 3.4.0 集群
#   每个节点一个 broker；替换 Hive 中的 kafka-clients 版本
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

KAFKA_HOME="$INSTALL_DIR/kafka"
KAFKA_URL="https://repo.huaweicloud.com/apache/kafka/3.4.0/${KAFKA_TGZ}"

gen_zk_quorum() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="${NODES[$i]}:$ZOOKEEPER_PORT"
  done
  echo "$out"
}

# 修复 #3：渲染到 /tmp 的节点专属文件，再 scp 到对应节点，不再污染本地 master 配置
render_broker_conf_to() {
  local node="$1" broker_id="$2" dst="$3"
  render_file "$DEPLOY_ROOT/conf/server.properties.tpl" "$dst" \
    BROKER_ID="$broker_id" BROKER_HOST="$node" KAFKA_PORT="$KAFKA_PORT" \
    LOG_DIRS="$KAFKA_HOME/kafka-logs" ZK_QUORUM="$(gen_zk_quorum)" REPLICATION="${#NODES[@]}"
}

inject_java_home() {
  local f
  for f in kafka-server-start.sh kafka-server-stop.sh; do
    grep -qFx "export JAVA_HOME=$INSTALL_DIR/jdk" "$KAFKA_HOME/bin/$f" 2>/dev/null || \
      sed -i "1i export JAVA_HOME=$INSTALL_DIR/jdk" "$KAFKA_HOME/bin/$f"
  done
}

install_kafka() {
  init_log kafka
  log "==== 安装 Kafka ===="
  ensure_package "$KAFKA_TGZ" "$KAFKA_URL" || return 1
  if [ ! -d "$KAFKA_HOME" ]; then
    run_step "解压 Kafka" tar -zxvf "$SOFTWARE_DIR/$KAFKA_TGZ" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/kafka_2.12-3.4.0" ]; then
      mv "$INSTALL_DIR/kafka_2.12-3.4.0" "$KAFKA_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/kafka_2.12-3.4.0"
      return 1
    fi
  fi
  # master 配置直接渲染到 master 自己的 $KAFKA_HOME
  render_broker_conf_to "$MASTER_NODE" 1 "$KAFKA_HOME/config/server.properties"
  inject_java_home
  chown -R "$RUN_USER":"$RUN_GROUP" "$KAFKA_HOME"

  local block
  block="#Kafka 环境变量
export KAFKA_HOME=$KAFKA_HOME
export PATH=\$PATH:\$KAFKA_HOME/bin"
  append_profile "local" "export KAFKA_HOME=$KAFKA_HOME" "$block"

  local i node tmp_conf
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$KAFKA_HOME" "$KAFKA_HOME" || return 1
    # 修复 #3：渲染到 /tmp 节点专属文件，再分发到节点
    tmp_conf="$TMP_DIR/kafka_server_${node}.properties"
    render_broker_conf_to "$node" "$((i+1))" "$tmp_conf"
    scp $SSH_OPTS $SSH_ID -o BatchMode=yes "$tmp_conf" "${RUN_USER}@$(node_address "$node"):/tmp/kafka_server.properties" 2>&1 | tee -a "$LOG_FILE"
    remote "$node" "cp /tmp/kafka_server.properties $KAFKA_HOME/config/server.properties && rm -f /tmp/kafka_server.properties && chown -R ${RUN_USER}:${RUN_GROUP} $KAFKA_HOME" || return 1
    log_ok "[$node] broker.id=$((i+1)) 配置完成"
    append_profile "$node" "export KAFKA_HOME=$KAFKA_HOME" "$block"
  done

  # 替换 Hive 中的 kafka-clients（解决版本冲突）
  if [ -d "$INSTALL_DIR/hive-4.0.1/lib" ]; then
    remote "$MASTER_NODE" "rm -f $INSTALL_DIR/hive-4.0.1/lib/kafka-clients-*.jar && cp $KAFKA_HOME/libs/kafka-clients-3.4.0.jar $INSTALL_DIR/hive-4.0.1/lib/ && ls -l $INSTALL_DIR/hive-4.0.1/lib/kafka-clients-3.4.0.jar" 2>&1 | tee -a "$LOG_FILE"
    log_ok "Hive 的 kafka-clients 已替换为 3.4.0"
  fi
  log_ok "Kafka 安装完成"
}

start_kafka() {
  init_log kafka
  log "启动 Kafka 集群..."
  local rc=0
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    if remote_step "启动 Kafka broker" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; mkdir -p $KAFKA_HOME/logs $KAFKA_HOME/kafka-logs; nohup $KAFKA_HOME/bin/kafka-server-start.sh -daemon $KAFKA_HOME/config/server.properties > $KAFKA_HOME/logs/kafka.log 2>&1 & echo \$!'" 2>&1 | tee -a "$LOG_FILE" | tail -1; then
      :
    else
      rc=1
    fi
  done
  sleep 10
  # 修复 #13：等待每个 broker 端口就绪（不只 master）
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    wait_port "$node" "$KAFKA_PORT" 60 || rc=1
  done
  if [ "$rc" -eq 0 ]; then log_ok "Kafka 集群已启动"; else log_warn "Kafka 部分节点启动异常"; fi
  return "$rc"   # 修复 #4：返回实际状态而不是固定 0
}

stop_kafka() {
  init_log kafka
  local rc=0
  local node
  for node in "${NODES[@]}"; do
    remote_step "停止 Kafka broker" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; $KAFKA_HOME/bin/kafka-server-stop.sh; sleep 3; pkill -f kafka.Kafka 2>/dev/null; echo stopped'" || rc=1
  done
  if [ "$rc" -eq 0 ]; then log_ok "Kafka 集群已停止"; else log_warn "部分节点停止异常"; fi
  return "$rc"
}

test_kafka() {
  init_log kafka
  log "Kafka 测试：创建 topic / 生产消费..."
  local rc=0
  local topic="my-test-topic"
  remote "$MASTER_NODE" "su - ${RUN_USER} -c \"source /etc/profile >/dev/null 2>&1; \
    $KAFKA_HOME/bin/kafka-topics.sh --bootstrap-server $MASTER_NODE:$KAFKA_PORT --delete --topic $topic >/dev/null 2>&1; \
    $KAFKA_HOME/bin/kafka-topics.sh --bootstrap-server $MASTER_NODE:$KAFKA_PORT --create --replication-factor ${#NODES[@]} --partitions 3 --topic $topic && \
    $KAFKA_HOME/bin/kafka-topics.sh --describe --bootstrap-server $MASTER_NODE:$KAFKA_PORT --topic $topic\"" 2>&1 | tee -a "$LOG_FILE" || rc=1
  remote "$MASTER_NODE" "echo \"kafka test message \$(date '+%F %T')\" | $KAFKA_HOME/bin/kafka-console-producer.sh --bootstrap-server $MASTER_NODE:$KAFKA_PORT --topic $topic" 2>&1 | tee -a "$LOG_FILE" || rc=1
  remote "$MASTER_NODE" "$KAFKA_HOME/bin/kafka-console-consumer.sh --bootstrap-server $MASTER_NODE:$KAFKA_PORT --topic $topic --from-beginning --timeout-ms 15000 2>/dev/null | head -3" 2>&1 | tee -a "$LOG_FILE" || rc=1
  local node
  for node in "${NODES[@]}"; do
    check_jps "$node" "Kafka" 2>/dev/null || { log_err "[$node] 缺 Kafka 进程"; rc=1; }
  done
  # 测试后清理
  remote "$MASTER_NODE" "$KAFKA_HOME/bin/kafka-topics.sh --bootstrap-server $MASTER_NODE:$KAFKA_PORT --delete --topic $topic >/dev/null 2>&1; true"
  if [ "$rc" -eq 0 ]; then log_ok "Kafka 测试通过"; else log_err "Kafka 测试失败"; fi
  return "$rc"
}

status_kafka() {
  init_log kafka
  local node
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    check_jps "$node" "Kafka" 2>/dev/null || echo "    缺 Kafka 进程"
  done
  remote "$MASTER_NODE" "$KAFKA_HOME/bin/kafka-topics.sh --list --bootstrap-server $MASTER_NODE:$KAFKA_PORT" 2>/dev/null | sed 's/^/    topic: /'
}

menu_kafka() {
  init_log kafka
  while :; do
    echo
    echo "${CLR_BOLD}==== Kafka ====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_kafka;;
      2) start_kafka;;
      3) stop_kafka;;
      4) test_kafka;;
      5) status_kafka;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "kafka" "Kafka" "${1:-menu}"
