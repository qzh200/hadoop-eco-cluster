#!/usr/bin/env bash
# ============================================================
# 40_hbase.sh - HBase 2.6.0（分布式模式，多 HMaster）
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

HBASE_HOME="$INSTALL_DIR/hbase"
HBASE_URL="https://repo.huaweicloud.com/apache/hbase/2.6.0/${HBASE_TAR}"

gen_zk_nodes() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="${NODES[$i]}"
  done
  echo "$out"
}

# 修复 #14：regionservers 排除 master，避免与 HMaster 抢资源
gen_regionservers() {
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    printf '%s\n' "$node"
  done
}

# 备用 HMaster 候选列表（不含 master，因为 master 上 start-hbase.sh 会自动启动一个）
gen_backup_masters() {
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    printf '%s\n' "$node"
  done
}

render_hbase_conf() {
  log "渲染 HBase 配置..."
  mkdir -p "$HBASE_HOME/conf"
  render_file "$DEPLOY_ROOT/conf/hbase-site.xml.tpl" "$HBASE_HOME/conf/hbase-site.xml" \
    NAMESERVICE="$NAMESERVICE" ZK_QUORUM_NODES="$(gen_zk_nodes)" \
    ZOOKEEPER_PORT="$ZOOKEEPER_PORT" INSTALL_DIR="$INSTALL_DIR"
  gen_regionservers > "$HBASE_HOME/conf/regionservers"
  gen_backup_masters > "$HBASE_HOME/conf/backup-masters"
  # 关联 Hadoop 配置
  cp "$HADOOP_HOME/etc/hadoop/core-site.xml" "$HBASE_HOME/conf/"
  cp "$HADOOP_HOME/etc/hadoop/hdfs-site.xml" "$HBASE_HOME/conf/"
  # hbase-env.sh
  if ! grep -qFx "export JAVA_HOME=$INSTALL_DIR/jdk" "$HBASE_HOME/conf/hbase-env.sh" 2>/dev/null; then
    cat >> "$HBASE_HOME/conf/hbase-env.sh" <<EOF

# HBase 环境（自动追加）
export JAVA_HOME=$INSTALL_DIR/jdk
export HBASE_CLASSPATH=$HBASE_HOME/conf
export HBASE_MANAGES_ZK=false
export HBASE_USER_CLASSPATH_FIRST=true
export HBASE_DISABLE_HADOOP_CLASSPATH_LOOKUP=true
export HBASE_MASTER_OPTS="-XX:PermSize=128m -XX:MaxPermSize=128m"
EOF
  fi
  log_ok "HBase 配置渲染完成"
}

install_hbase() {
  init_log hbase
  log "==== 安装 HBase ===="
  ensure_package "$HBASE_TAR" "$HBASE_URL" || return 1
  if [ ! -d "$HBASE_HOME" ]; then
    run_step "解压 HBase" tar -zxvf "$SOFTWARE_DIR/$HBASE_TAR" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/hbase-2.6.0" ]; then
      mv "$INSTALL_DIR/hbase-2.6.0" "$HBASE_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/hbase-2.6.0"
      return 1
    fi
  fi
  render_hbase_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$HBASE_HOME"

  local block
  block="#HBase 环境变量
export HBASE_HOME=$HBASE_HOME
export PATH=\$PATH:\$HBASE_HOME/bin"
  append_profile "local" "export HBASE_HOME=$HBASE_HOME" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$HBASE_HOME" "$HBASE_HOME" || return 1
    append_profile "$node" "export HBASE_HOME=$HBASE_HOME" "$block"
  done
  log_ok "HBase 安装完成"
}

start_hbase() {
  init_log hbase
  log "启动 HBase 集群（主节点 start-hbase.sh + 备用 HMaster）..."
  remote_step "启动 HBase" "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $HBASE_HOME/bin/start-hbase.sh'" || return 1
  sleep 10
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    remote_step "启动 $node 备用 HMaster" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $HBASE_HOME/bin/hbase-daemon.sh start master'" || true
  done
  log_ok "HBase 启动完成"
}

stop_hbase() {
  init_log hbase
  local i node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    remote_step "停止 $node HMaster" "$node" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $HBASE_HOME/bin/hbase-daemon.sh stop master'" || true
  done
  remote_step "停止 HBase" "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $HBASE_HOME/bin/stop-hbase.sh'" || true
  log_ok "HBase 已停止"
}

test_hbase() {
  init_log hbase
  log "HBase 测试：建表/写入/扫描..."
  local rc=0
  remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $HBASE_HOME/bin/hbase version'" 2>&1 | head -3 | tee -a "$LOG_FILE" || rc=1
  local cmd
  cmd=$'printf \'create "hadoop_eco_test","cf"; put "hadoop_eco_test","row1","cf:name","hello-hbase"; get "hadoop_eco_test","row1"; scan "hadoop_eco_test"; disable "hadoop_eco_test"; drop "hadoop_eco_test";\n\' | '"$HBASE_HOME"'/bin/hbase shell 2>&1 | grep -E "0 row|1 row|ERROR|error" | head -10'
  remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; $cmd'" 2>&1 | tee -a "$LOG_FILE" || rc=1
  for node in "${NODES[@]}"; do
    echo "---- [$node] 进程 ----"
    check_jps "$node" "HMaster|HRegionServer" 2>/dev/null || { log_err "[$node] HBase 进程异常"; rc=1; }
  done
  if [ "$rc" -eq 0 ]; then log_ok "HBase 测试通过"; else log_err "HBase 测试失败"; fi
  return "$rc"
}

status_hbase() {
  init_log hbase
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    check_jps "$node" "HMaster|HRegionServer" 2>/dev/null || echo "    无 HBase 进程"
  done
}

menu_hbase() {
  init_log hbase
  while :; do
    echo
    echo "${CLR_BOLD}==== HBase ====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_hbase;;
      2) start_hbase;;
      3) stop_hbase;;
      4) test_hbase;;
      5) status_hbase;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "hbase" "HBase" "${1:-menu}"