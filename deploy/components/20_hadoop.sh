#!/usr/bin/env bash
# ============================================================
# 20_hadoop.sh - Hadoop 3.4.0 HA 集群
#   3 NameNode + 3 ResourceManager + QJM + ZKFC 自动故障转移
#   首次安装会完成格式化并启动；重复安装不会重复格式化
#   强制重新初始化: FORCE=1 bash 20_hadoop.sh install
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

HADOOP_HOME="$INSTALL_DIR/hadoop"
HADOOP_CONF="$HADOOP_HOME/etc/hadoop"
HADOOP_URL="https://repo.huaweicloud.com/apache/hadoop/common/hadoop-3.4.0/${HADOOP_TAR}"
FORMAT_MARKER="$HADOOP_HOME/.cluster-formatted"
NN_RPC_PORT=8020
NN_HTTP_PORT=9870

gen_nn_ids() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="nn$((i+1))"
  done
  echo "$out"
}

gen_zk_quorum() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="${NODES[$i]}:$ZOOKEEPER_PORT"
  done
  echo "$out"
}

gen_jn_quorum() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=";"
    out+="${NODES[$i]}:8485"
  done
  echo "$out"
}

gen_nn_blocks() {
  local kind="$1" ns="$2" i out="" port="$NN_RPC_PORT"
  [ "$kind" = "http-address" ] && port="$NN_HTTP_PORT"
  for i in "${!NODES[@]}"; do
    out+=$'  <property>\n    <name>dfs.namenode.'"$kind"$'.'"$ns".nn$((i+1))$'</name>\n    <value>'${NODES[$i]}:${port}$'</value>\n  </property>\n'
  done
  printf '%s' "$out"
}

gen_rm_ids() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="rm$((i+1))"
  done
  echo "$out"
}

gen_rm_addr_blocks() {
  local i out=""
  for i in "${!NODES[@]}"; do
    local rm="rm$((i+1))" host="${NODES[$i]}"
    out+=$'  <property><name>yarn.resourcemanager.webapp.address.'"$rm"$'</name><value>'${host}:8088$'</value></property>\n'
    out+=$'  <property><name>yarn.resourcemanager.address.'"$rm"$'</name><value>'${host}:8032$'</value></property>\n'
    out+=$'  <property><name>yarn.resourcemanager.admin.address.'"$rm"$'</name><value>'${host}:8033$'</value></property>\n'
    out+=$'  <property><name>yarn.resourcemanager.scheduler.address.'"$rm"$'</name><value>'${host}:8030$'</value></property>\n'
    out+=$'  <property><name>yarn.resourcemanager.resource-tracker.address.'"$rm"$'</name><value>'${host}:8031$'</value></property>\n'
  done
  printf '%s' "$out"
}

gen_rm_host_blocks() {
  local i out=""
  for i in "${!NODES[@]}"; do
    out+=$'  <property><name>yarn.resourcemanager.hostname.rm'$((i+1))$'</name><value>'${NODES[$i]}$'</value></property>\n'
  done
  printf '%s' "$out"
}

render_hadoop_conf() {
  log "渲染 Hadoop 配置文件..."
  local zk_quorum nn_ids jn_quorum rm_ids tmpdir
  zk_quorum=$(gen_zk_quorum)
  nn_ids=$(gen_nn_ids)
  jn_quorum=$(gen_jn_quorum)
  rm_ids=$(gen_rm_ids)
  tmpdir="$DEPLOY_ROOT/tmp"
  mkdir -p "$tmpdir"

  mkdir -p "$HADOOP_CONF"
  render_file "$DEPLOY_ROOT/conf/core-site.xml.tpl" "$HADOOP_CONF/core-site.xml" \
    NAMESERVICE="$NAMESERVICE" INSTALL_DIR="$INSTALL_DIR" ZK_QUORUM="$zk_quorum"
  render_file "$DEPLOY_ROOT/conf/hdfs-site.xml.tpl" "$HADOOP_CONF/hdfs-site.xml" \
    REPLICATION="${#NODES[@]}" DATA_DIR="$DATA_DIR" NAMESERVICE="$NAMESERVICE" \
    NN_IDS="$nn_ids" JN_QUORUM="$jn_quorum" INSTALL_DIR="$INSTALL_DIR" RUN_USER="$RUN_USER"
  gen_nn_blocks rpc-address "$NAMESERVICE" > "$tmpdir/nn_rpc.xml"
  gen_nn_blocks http-address "$NAMESERVICE" > "$tmpdir/nn_http.xml"
  insert_into_file "NN_RPC_BLOCKS" "$tmpdir/nn_rpc.xml" "$HADOOP_CONF/hdfs-site.xml"
  insert_into_file "NN_HTTP_BLOCKS" "$tmpdir/nn_http.xml" "$HADOOP_CONF/hdfs-site.xml"
  render_file "$DEPLOY_ROOT/conf/yarn-site.xml.tpl" "$HADOOP_CONF/yarn-site.xml" \
    ZK_QUORUM="$zk_quorum" RM_IDS="$rm_ids" YARN_NM_MEMORY_MB="$YARN_NM_MEMORY_MB" \
    YARN_NM_VCORES="$YARN_NM_VCORES"
  gen_rm_addr_blocks > "$tmpdir/rm_addr.xml"
  gen_rm_host_blocks > "$tmpdir/rm_host.xml"
  insert_into_file "RM_ADDR_BLOCKS" "$tmpdir/rm_addr.xml" "$HADOOP_CONF/yarn-site.xml"
  insert_into_file "RM_HOST_BLOCKS" "$tmpdir/rm_host.xml" "$HADOOP_CONF/yarn-site.xml"
  render_file "$DEPLOY_ROOT/conf/mapred-site.xml.tpl" "$HADOOP_CONF/mapred-site.xml"

  grep -q "export JAVA_HOME=$INSTALL_DIR/jdk" "$HADOOP_CONF/hadoop-env.sh" 2>/dev/null || \
    echo -e "\nexport JAVA_HOME=$INSTALL_DIR/jdk" >> "$HADOOP_CONF/hadoop-env.sh"
  printf '%s\n' "${NODES[@]}" > "$HADOOP_CONF/workers"
  log_ok "Hadoop 配置渲染完成"
}

install_hadoop() {
  init_log hadoop
  log "==== 安装 Hadoop ===="
  ensure_package "$HADOOP_TAR" "$HADOOP_URL" || return 1

  if [ ! -d "$HADOOP_HOME" ]; then
    run_step "解压 Hadoop" tar -zxvf "$SOFTWARE_DIR/$HADOOP_TAR" -C "$INSTALL_DIR/" || return 1
    mv "$INSTALL_DIR/hadoop-3.4.0" "$HADOOP_HOME"
  fi
  render_hadoop_conf

  local block
  block=$'#Hadoop环境变量\nexport HADOOP_HOME='"$HADOOP_HOME"$'\nexport PATH=$PATH:$HADOOP_HOME/bin:$HADOOP_HOME/sbin\nexport HDFS_NAMENODE_USER='"$RUN_USER"$'\nexport HDFS_DATANODE_USER='"$RUN_USER"$'\nexport HDFS_SECONDARYNAMENODE_USER='"$RUN_USER"$'\nexport YARN_RESOURCEMANAGER_USER='"$RUN_USER"$'\nexport YARN_NODEMANAGER_USER='"$RUN_USER"
  append_profile "local" "export HADOOP_HOME=$HADOOP_HOME" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$HADOOP_HOME" "$HADOOP_HOME" || return 1
    append_profile "$node" "export HADOOP_HOME=$HADOOP_HOME" "$block"
  done

  # 目录与权限
  for node in "${NODES[@]}"; do
    remote_step "初始化目录与权限" "$node" "mkdir -p $HADOOP_HOME/logs $DATA_DIR/hadoop $HADOOP_HOME/journalnode; chown -R ${RUN_USER}:${RUN_GROUP} $HADOOP_HOME $DATA_DIR/hadoop; chmod -R 755 $HADOOP_HOME"
  done

  if [ -f "$FORMAT_MARKER" ] && [ "$FORCE" != "1" ]; then
    log_ok "Hadoop 已初始化过（标记 $FORMAT_MARKER），跳过格式化"
    return 0
  fi
  log_warn "首次部署：开始初始化 HDFS（格式化 NameNode、启动 QJM/ZKFC）..."
  init_hadoop_cluster || return 1
  touch "$FORMAT_MARKER"
  log_ok "Hadoop 安装完成"
}

init_hadoop_cluster() {
  local rc=0
  # 1. ZooKeeper
  log "步骤1/8 启动 ZooKeeper"
  for node in "${NODES[@]}"; do
    remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh start" 2>&1 | tee -a "$LOG_FILE" || rc=1
  done
  sleep 5
  # 2. JournalNode
  log "步骤2/8 启动 JournalNode"
  for node in "${NODES[@]}"; do
    remote "$node" "hdfs --daemon start journalnode" 2>&1 | tee -a "$LOG_FILE" || rc=1
  done
  sleep 5
  # 3. 格式化 NameNode
  log "步骤3/8 格式化 NameNode（hdfs namenode -format）"
  remote "$MASTER_NODE" "hdfs namenode -format -force" 2>&1 | tee -a "$LOG_FILE" || rc=1
  # 4. 初始化共享编辑日志
  log "步骤4/8 初始化共享编辑日志"
  remote "$MASTER_NODE" "hdfs namenode -initializeSharedEdits" 2>&1 | tee -a "$LOG_FILE" || rc=1
  # 5. 启动主 NameNode
  log "步骤5/8 启动主 NameNode"
  remote "$MASTER_NODE" "hdfs --daemon start namenode" 2>&1 | tee -a "$LOG_FILE" || rc=1
  # 6. 备用 NameNode bootstrapStandby
  log "步骤6/8 备用 NameNode bootstrapStandby"
  local i
  for i in "${!NODES[@]}"; do
    [ "${NODES[$i]}" = "$MASTER_NODE" ] && continue
    remote "${NODES[$i]}" "hdfs namenode -bootstrapStandby" 2>&1 | tee -a "$LOG_FILE" || rc=1
  done
  # 7. 启动 HDFS + YARN
  log "步骤7/8 启动 HDFS/YARN（start-all.sh）"
  remote "$MASTER_NODE" "bash $HADOOP_HOME/sbin/start-all.sh" 2>&1 | tee -a "$LOG_FILE" || rc=1
  sleep 10
  # 8. ZKFC + JobHistory
  log "步骤8/8 启动 ZKFC 与 JobHistory"
  remote "$MASTER_NODE" "echo Y | hdfs zkfc -formatZK" 2>&1 | tee -a "$LOG_FILE" || rc=1
  for node in "${NODES[@]}"; do
    remote "$node" "hdfs --daemon start zkfc; mapred --daemon start historyserver" 2>&1 | tee -a "$LOG_FILE" || rc=1
  done
  sleep 5
  [ "$rc" -eq 0 ] && log_ok "Hadoop 集群初始化完成" || log_err "Hadoop 初始化过程有失败步骤，请检查日志"
  return "$rc"
}

start_hadoop() {
  init_log hadoop
  log "启动 Hadoop 集群..."
  for node in "${NODES[@]}"; do
    remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh status >/dev/null 2>&1 || $ZOOKEEPER_HOME/bin/zkServer.sh start" 2>&1 | tee -a "$LOG_FILE"
  done
  remote "$MASTER_NODE" "bash $HADOOP_HOME/sbin/start-all.sh" 2>&1 | tee -a "$LOG_FILE"
  for node in "${NODES[@]}"; do
    remote "$node" "source /etc/profile; jps -l | grep -q DFSZKFailoverController || hdfs --daemon start zkfc; jps -l | grep -q JobHistoryServer || mapred --daemon start historyserver" 2>&1 | tee -a "$LOG_FILE"
  done
  log_ok "Hadoop 集群启动完成"
}

stop_hadoop() {
  init_log hadoop
  log "停止 Hadoop 集群..."
  for node in "${NODES[@]}"; do
    remote "$node" "jps -l | grep -q JobHistoryServer && mapred --daemon stop historyserver; jps -l | grep -q DFSZKFailoverController && hdfs --daemon stop zkfc" 2>&1 | tee -a "$LOG_FILE"
  done
  remote "$MASTER_NODE" "bash $HADOOP_HOME/sbin/stop-all.sh" 2>&1 | tee -a "$LOG_FILE"
  log_ok "Hadoop 集群已停止（ZooKeeper 未停止，如需停止请用 zookeeper 组件）"
}

test_hadoop() {
  init_log hadoop
  log "Hadoop 集群测试："
  local rc=0
  remote "$MASTER_NODE" "hdfs dfs -mkdir -p /test-hadoop && hdfs dfs -put -f /etc/hostname /test-hadoop/hostname.txt && hdfs dfs -ls /test-hadoop && hdfs dfs -cat /test-hadoop/hostname.txt" 2>&1 | tee -a "$LOG_FILE" || rc=1
  remote "$MASTER_NODE" "yarn node -list" 2>&1 | tail -8 | tee -a "$LOG_FILE" || rc=1
  for node in "${NODES[@]}"; do
    echo "---- [$node] 进程 ----"
    check_jps "$node" "NameNode|DataNode|ResourceManager|NodeManager|JournalNode|DFSZKFailoverController|JobHistoryServer" 2>/dev/null || { log_err "[$node] 缺少核心进程"; rc=1; }
  done
  remote "$MASTER_NODE" "hdfs haadmin -getAllServiceState" 2>&1 | sed 's/^/    /' | tee -a "$LOG_FILE" || rc=1
  remote "$MASTER_NODE" "yarn rmadmin -getAllServiceState" 2>&1 | sed 's/^/    /' | tee -a "$LOG_FILE" || rc=1
  [ "$rc" -eq 0 ] && log_ok "Hadoop 测试通过" || log_err "Hadoop 测试存在异常"
  return "$rc"
}

status_hadoop() {
  init_log hadoop
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    check_jps "$node" "NameNode|DataNode|ResourceManager|NodeManager|JournalNode|DFSZKFailoverController|JobHistoryServer" 2>/dev/null || echo "    无 Hadoop 进程"
  done
  echo "---- HDFS HA 状态 ----"
  remote "$MASTER_NODE" "hdfs haadmin -getAllServiceState 2>/dev/null" | sed 's/^/    /'
  echo "---- YARN HA 状态 ----"
  remote "$MASTER_NODE" "yarn rmadmin -getAllServiceState 2>/dev/null" | sed 's/^/    /'
}

menu_hadoop() {
  init_log hadoop
  while :; do
    echo
    echo "${CLR_BOLD}==== Hadoop HA ====${CLR_OFF}"
    echo "  1) 安装/初始化（install，首次自动格式化并启动）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_hadoop;;
      2) start_hadoop;;
      3) stop_hadoop;;
      4) test_hadoop;;
      5) status_hadoop;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
    esac
  done
}

run_component "hadoop" "Hadoop HA" "${1:-menu}"
