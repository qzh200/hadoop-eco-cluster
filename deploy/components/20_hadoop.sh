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
  local kind="$1" ns="$2" i out="" line port="$NN_RPC_PORT"
  [ "$kind" = "http-address" ] && port="$NN_HTTP_PORT"
  for i in "${!NODES[@]}"; do
    printf -v line "  <property>\n    <name>dfs.namenode.%s.%s.nn%d</name>\n    <value>%s:%d</value>\n  </property>\n" "$kind" "$ns" "$((i+1))" "${NODES[$i]}" "$port"; out+="$line"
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
  local i out="" line
  for i in "${!NODES[@]}"; do
    local rm="rm$((i+1))" host="${NODES[$i]}"
    printf -v line "  <property><name>yarn.resourcemanager.webapp.address.%s</name><value>%s:8088</value></property>\n" "$rm" "$host"; out+="$line"
    printf -v line "  <property><name>yarn.resourcemanager.address.%s</name><value>%s:8032</value></property>\n" "$rm" "$host"; out+="$line"
    printf -v line "  <property><name>yarn.resourcemanager.admin.address.%s</name><value>%s:8033</value></property>\n" "$rm" "$host"; out+="$line"
    printf -v line "  <property><name>yarn.resourcemanager.scheduler.address.%s</name><value>%s:8030</value></property>\n" "$rm" "$host"; out+="$line"
    printf -v line "  <property><name>yarn.resourcemanager.resource-tracker.address.%s</name><value>%s:8031</value></property>\n" "$rm" "$host"; out+="$line"
  done
  printf '%s' "$out"
}

gen_rm_host_blocks() {
  local i out="" line
  for i in "${!NODES[@]}"; do
    printf -v line "  <property><name>yarn.resourcemanager.hostname.rm%d</name><value>%s</value></property>\n" "$((i+1))" "${NODES[$i]}"; out+="$line"
  done
  printf '%s' "$out"
}

render_hadoop_conf() {
  log "渲染 Hadoop 配置文件..."
  local zk_quorum nn_ids jn_quorum rm_ids
  zk_quorum=$(gen_zk_quorum)
  nn_ids=$(gen_nn_ids)
  jn_quorum=$(gen_jn_quorum)
  rm_ids=$(gen_rm_ids)
  mkdir -p "$TMP_DIR"

  mkdir -p "$HADOOP_CONF"
  render_file "$DEPLOY_ROOT/conf/core-site.xml.tpl" "$HADOOP_CONF/core-site.xml" \
    NAMESERVICE="$NAMESERVICE" INSTALL_DIR="$INSTALL_DIR" ZK_QUORUM="$zk_quorum"
  render_file "$DEPLOY_ROOT/conf/hdfs-site.xml.tpl" "$HADOOP_CONF/hdfs-site.xml" \
    REPLICATION="${#NODES[@]}" DATA_DIR="$DATA_DIR" NAMESERVICE="$NAMESERVICE" \
    NN_IDS="$nn_ids" JN_QUORUM="$jn_quorum" INSTALL_DIR="$INSTALL_DIR" RUN_USER="$RUN_USER"
  gen_nn_blocks rpc-address "$NAMESERVICE" > "$TMP_DIR/nn_rpc.xml"
  gen_nn_blocks http-address "$NAMESERVICE" > "$TMP_DIR/nn_http.xml"
  insert_into_file "NN_RPC_BLOCKS" "$TMP_DIR/nn_rpc.xml" "$HADOOP_CONF/hdfs-site.xml"
  insert_into_file "NN_HTTP_BLOCKS" "$TMP_DIR/nn_http.xml" "$HADOOP_CONF/hdfs-site.xml"
  render_file "$DEPLOY_ROOT/conf/yarn-site.xml.tpl" "$HADOOP_CONF/yarn-site.xml" \
    ZK_QUORUM="$zk_quorum" RM_IDS="$rm_ids" YARN_NM_MEMORY_MB="$YARN_NM_MEMORY_MB" \
    YARN_NM_VCORES="$YARN_NM_VCORES"
  gen_rm_addr_blocks > "$TMP_DIR/rm_addr.xml"
  gen_rm_host_blocks > "$TMP_DIR/rm_host.xml"
  insert_into_file "RM_ADDR_BLOCKS" "$TMP_DIR/rm_addr.xml" "$HADOOP_CONF/yarn-site.xml"
  insert_into_file "RM_HOST_BLOCKS" "$TMP_DIR/rm_host.xml" "$HADOOP_CONF/yarn-site.xml"
  render_file "$DEPLOY_ROOT/conf/mapred-site.xml.tpl" "$HADOOP_CONF/mapred-site.xml"

  grep -qFx "export JAVA_HOME=$INSTALL_DIR/jdk" "$HADOOP_CONF/hadoop-env.sh" 2>/dev/null || \
    printf '\nexport JAVA_HOME=%s\nexport HADOOP_USER_NAME=%s\nexport HDFS_NAMENODE_USER=%s\nexport HDFS_DATANODE_USER=%s\nexport YARN_RESOURCEMANAGER_USER=%s\nexport YARN_NODEMANAGER_USER=%s\n' \
      "$INSTALL_DIR/jdk" "$RUN_USER" "$RUN_USER" "$RUN_USER" "$RUN_USER" "$RUN_USER" >> "$HADOOP_CONF/hadoop-env.sh"
  printf '%s\n' "${NODES[@]}" > "$HADOOP_CONF/workers"
  log_ok "Hadoop 配置渲染完成"
}

install_hadoop() {
  init_log hadoop
  log "==== 安装 Hadoop ===="
  ensure_package "$HADOOP_TAR" "$HADOOP_URL" || return 1

  if [ ! -d "$HADOOP_HOME" ]; then
    run_step "解压 Hadoop" tar -zxvf "$SOFTWARE_DIR/$HADOOP_TAR" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/hadoop-3.4.0" ]; then
      mv "$INSTALL_DIR/hadoop-3.4.0" "$HADOOP_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/hadoop-3.4.0"
      return 1
    fi
  fi
  render_hadoop_conf

  local block
  block="#Hadoop 环境变量
export HADOOP_HOME=$HADOOP_HOME
export PATH=\$PATH:\$HADOOP_HOME/bin:\$HADOOP_HOME/sbin
export HADOOP_CLASSPATH=\$(\$HADOOP_HOME/bin/hadoop classpath)
export HADOOP_USER_NAME=$RUN_USER
export HDFS_NAMENODE_USER=$RUN_USER
export HDFS_DATANODE_USER=$RUN_USER
export HDFS_SECONDARYNAMENODE_USER=$RUN_USER
export YARN_RESOURCEMANAGER_USER=$RUN_USER
export YARN_NODEMANAGER_USER=$RUN_USER"
  append_profile "local" "export HADOOP_HOME=$HADOOP_HOME" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    if remote "$node" "test -x $HADOOP_HOME/bin/hdfs" >/dev/null 2>&1; then
      log_ok "[$node] Hadoop 目录已存在，跳过整目录分发"
    else
      distribute_dir "$node" "$HADOOP_HOME" "$HADOOP_HOME" || return 1
    fi
    append_profile "$node" "export HADOOP_HOME=$HADOOP_HOME" "$block"
  done

  # 目录与权限（修复 #30：NameNode 元数据多盘可扩展；这里默认单盘，多盘请在 hdfs-site.xml.tpl 中加入逗号分隔路径）
  for node in "${NODES[@]}"; do
    remote_step "初始化目录与权限" "$node" "mkdir -p $HADOOP_HOME/logs $DATA_DIR/hadoop $HADOOP_HOME/journalnode; sudo -n chown -R ${RUN_USER}:${RUN_GROUP} $HADOOP_HOME $DATA_DIR/hadoop; sudo -n chmod -R 755 $HADOOP_HOME"
  done

  if [ -f "$FORMAT_MARKER" ] && [ "${FORCE:-}" != "1" ]; then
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
  # 1. ZooKeeper（修复 #1：ZOOKEEPER_HOME 现已通过 load_config 导出）
  log "步骤1/8 启动 ZooKeeper"
  for node in "${NODES[@]}"; do
    remote_step "启动 zkServer" "$node" "source /etc/profile >/dev/null 2>&1; $ZOOKEEPER_HOME/bin/zkServer.sh start || $ZOOKEEPER_HOME/bin/zkServer.sh status" || rc=1
  done
  # 修复 #7：等待 ZK 选举完成
  sleep 8
  local zk_ready=0 i attempts=0
  while [ "$attempts" -lt 15 ]; do
    zk_ready=0
    for i in "${!NODES[@]}"; do
      local node="${NODES[$i]}"
      if remote "$node" "$ZOOKEEPER_HOME/bin/zkServer.sh status 2>/dev/null | grep -qE 'leader|follower'" 2>/dev/null; then
        zk_ready=$((zk_ready+1))
      fi
    done
    [ "$zk_ready" -eq "${#NODES[@]}" ] && break
    sleep 2
    attempts=$((attempts+1))
  done
  if [ "$zk_ready" -ne "${#NODES[@]}" ]; then
    log_err "ZooKeeper 选举未完成（$zk_ready/${#NODES[@]}），放弃后续步骤"
    return 1
  fi
  log_ok "ZooKeeper 集群就绪"

  # 2. JournalNode（修复 #5：以 hadooper 身份执行）
  log "步骤2/8 启动 JournalNode"
  for node in "${NODES[@]}"; do
    remote_step "启动 JN" "$node" "bash -lc 'source /etc/profile >/dev/null 2>&1; $HADOOP_HOME/bin/hdfs --daemon start journalnode || $HADOOP_HOME/bin/hdfs --daemon status journalnode'" || rc=1
  done
  sleep 5

  # 3. 格式化 NameNode
  log "步骤3/8 格式化 NameNode（hdfs namenode -format）"
  remote_step "格式化 NameNode" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs --daemon stop namenode >/dev/null 2>&1 || true; rm -f /tmp/hadoop-${RUN_USER}-namenode.pid; if find ${DATA_DIR}/hadoop/hdfs/name -name VERSION -type f -print -quit 2>/dev/null | grep -q .; then echo NameNode 已初始化，跳过格式化; else yes Y | hdfs namenode -format -force; fi'" || rc=1

  # 4. 初始化共享编辑日志
  log "步骤4/8 初始化共享编辑日志"
  remote_step "初始化共享 edits" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs namenode -initializeSharedEdits -force'" || rc=1

  # 5. 启动主 NameNode
  log "步骤5/8 启动主 NameNode"
  remote_step "启动主 NN" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs --daemon start namenode'" || rc=1

  # 6. 备用 NameNode bootstrapStandby
  log "步骤6/8 备用 NameNode bootstrapStandby"
  for i in "${!NODES[@]}"; do
    [ "${NODES[$i]}" = "$MASTER_NODE" ] && continue
    remote_step "bootstrapStandby" "${NODES[$i]}" "bash -lc 'source /etc/profile >/dev/null 2>&1; if jps -l | grep -q org.apache.hadoop.hdfs.server.namenode.NameNode; then exit 0; else hdfs namenode -bootstrapStandby; fi'" || rc=1
  done

  # 7. 启动 HDFS + YARN
  log "步骤7/8 启动 HDFS/YARN（start-all.sh）"
  remote_step "启动集群" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; bash $HADOOP_HOME/sbin/start-all.sh'" || rc=1
  sleep 10

  # 8. ZKFC + JobHistory
  log "步骤8/8 启动 ZKFC 与 JobHistory"
  remote_step "初始化 ZKFC" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; jps -l | grep -q DFSZKFailoverController || (echo Y | hdfs zkfc -formatZK)'" || rc=1
  for node in "${NODES[@]}"; do
    remote_step "启动 ZKFC+JobHistory" "$node" "bash -lc 'source /etc/profile >/dev/null 2>&1; jps -l | grep -q DFSZKFailoverController || hdfs --daemon start zkfc; jps -l | grep -q JobHistoryServer || mapred --daemon start historyserver'" || rc=1
  done
  sleep 5
  remote_step "设置 Active NameNode" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yes Y | hdfs haadmin -transitionToActive --forcemanual nn1 || hdfs haadmin -getServiceState nn1 | grep -q active'" || rc=1

  if [ "$rc" -eq 0 ]; then
    log_ok "Hadoop 集群初始化完成"
  else
    log_err "Hadoop 初始化过程有失败步骤，请检查日志"
  fi
  return "$rc"
}

start_hadoop() {
  init_log hadoop
  log "启动 Hadoop 集群..."
  # 确保 ZK 在前
  for node in "${NODES[@]}"; do
    remote "$node" "source /etc/profile >/dev/null 2>&1; $ZOOKEEPER_HOME/bin/zkServer.sh status >/dev/null 2>&1 || $ZOOKEEPER_HOME/bin/zkServer.sh start" >/dev/null 2>&1
  done
  sleep 6
  remote_step "启动 HDFS/YARN" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; bash $HADOOP_HOME/sbin/start-all.sh'" || return 1
  for node in "${NODES[@]}"; do
    remote_step "启动 ZKFC+JobHistory" "$node" "bash -lc 'source /etc/profile >/dev/null 2>&1; jps -l | grep -q DFSZKFailoverController || hdfs --daemon start zkfc; jps -l | grep -q JobHistoryServer || mapred --daemon start historyserver'" || return 1
  done
  remote_step "设置 Active NameNode" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yes Y | hdfs haadmin -transitionToActive --forcemanual nn1 || hdfs haadmin -getServiceState nn1 | grep -q active'" || return 1
  log_ok "Hadoop 集群启动完成"
}

stop_hadoop() {
  init_log hadoop
  log "停止 Hadoop 集群..."
  # 修复 #8：先停 Hadoop 服务，再停 ZK
  for node in "${NODES[@]}"; do
    remote "$node" "bash -lc 'source /etc/profile >/dev/null 2>&1; jps -l | grep -q JobHistoryServer && mapred --daemon stop historyserver; jps -l | grep -q DFSZKFailoverController && hdfs --daemon stop zkfc'" >/dev/null 2>&1
  done
  remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; bash $HADOOP_HOME/sbin/stop-all.sh'" >/dev/null 2>&1
  sleep 3
  # 同步停掉 ZK（避免半启动状态）
  for node in "${NODES[@]}"; do
    remote "$node" "source /etc/profile >/dev/null 2>&1; $ZOOKEEPER_HOME/bin/zkServer.sh stop" >/dev/null 2>&1
  done
  log_ok "Hadoop 集群已停止（含 ZooKeeper）"
}

test_hadoop() {
  init_log hadoop
  log "Hadoop 集群测试..."
  local rc=0
  remote_step "HDFS 写入测试" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs dfs -mkdir -p /test-hadoop && hdfs dfs -put -f /etc/hostname /test-hadoop/hostname.txt && hdfs dfs -ls /test-hadoop && hdfs dfs -cat /test-hadoop/hostname.txt'" || rc=1
  remote_step "YARN 节点列表" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yarn node -list'" | tail -8 || rc=1
  for node in "${NODES[@]}"; do
    echo "---- [$node] 进程 ----"
    check_jps "$node" "NameNode|DataNode|ResourceManager|NodeManager|JournalNode|DFSZKFailoverController|JobHistoryServer" 2>/dev/null || { log_err "[$node] 缺少核心进程"; rc=1; }
  done
  remote_step "HDFS HA 状态" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs haadmin -getAllServiceState'" || rc=1
  remote_step "YARN HA 状态" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yarn rmadmin -getAllServiceState'" || rc=1
  if [ "$rc" -eq 0 ]; then log_ok "Hadoop 测试通过"; else log_err "Hadoop 测试存在异常"; fi
  return "$rc"
}

status_hadoop() {
  init_log hadoop
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    check_jps "$node" "NameNode|DataNode|ResourceManager|NodeManager|JournalNode|DFSZKFailoverController|JobHistoryServer" 2>/dev/null || echo "    无 Hadoop 进程"
  done
  echo "---- HDFS HA 状态 ----"
  remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs haadmin -getAllServiceState 2>/dev/null'" | sed 's/^/    /'
  echo "---- YARN HA 状态 ----"
  remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yarn rmadmin -getAllServiceState 2>/dev/null'" | sed 's/^/    /'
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
      *) log_warn "无效选项";;
    esac
  done
}

run_component "hadoop" "Hadoop HA" "${1:-menu}"
