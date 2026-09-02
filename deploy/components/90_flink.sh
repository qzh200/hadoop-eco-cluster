#!/usr/bin/env bash
# ============================================================
# 90_flink.sh - Flink 1.18.0（YARN Session 模式）
#   高可用基于 ZooKeeper，元数据存 HDFS
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

FLINK_HOME="$INSTALL_DIR/flink"
FLINK_URL="https://mirrors.huaweicloud.com/apache/flink/flink-1.18.0/${FLINK_TGZ}"
SESSION_NAME="flink-on-yarn-session"
FLINK_RUN_DIR="$INSTALL_DIR/flink/run"   # 修复 #17：使用 install_dir 而非本地 $FLINK_HOME/run

gen_zk_quorum() {
  local i out=""
  for i in "${!NODES[@]}"; do
    [ -n "$out" ] && out+=","
    out+="${NODES[$i]}:$ZOOKEEPER_PORT"
  done
  echo "$out"
}

render_flink_conf() {
  log "渲染 Flink 配置..."
  mkdir -p "$FLINK_HOME/conf/hadoop"
  cp "$HADOOP_HOME/etc/hadoop/core-site.xml" "$FLINK_HOME/conf/hadoop/"
  cp "$HADOOP_HOME/etc/hadoop/hdfs-site.xml" "$FLINK_HOME/conf/hadoop/"
  render_file "$DEPLOY_ROOT/conf/flink-conf.yaml.tpl" "$FLINK_HOME/conf/flink-conf.yaml" \
    ZK_QUORUM="$(gen_zk_quorum)" NAMESERVICE="$NAMESERVICE" \
    FLINK_JM_MEMORY="$FLINK_JM_MEMORY" FLINK_TM_MEMORY="$FLINK_TM_MEMORY" \
    FLINK_TASK_SLOTS="$FLINK_TASK_SLOTS" RUN_USER="$RUN_USER"
  log_ok "Flink 配置渲染完成"
}

install_flink() {
  init_log flink
  log "==== 安装 Flink ===="
  ensure_package "$FLINK_TGZ" "$FLINK_URL" || return 1
  if [ ! -d "$FLINK_HOME" ]; then
    run_step "解压 Flink" tar -zxvf "$SOFTWARE_DIR/$FLINK_TGZ" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/flink-1.18.0" ]; then
      mv "$INSTALL_DIR/flink-1.18.0" "$FLINK_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/flink-1.18.0"
      return 1
    fi
  fi
  render_flink_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$FLINK_HOME"

  local block
  block="#Flink 环境变量
export FLINK_HOME=$FLINK_HOME
export PATH=\$PATH:\$FLINK_HOME/bin
export HADOOP_CONF_DIR=$HADOOP_HOME/etc/hadoop"
  append_profile "local" "export FLINK_HOME=$FLINK_HOME" "$block"

  # 修复 #45：HDFS /flink 目录权限给 hadooper
  remote_step "创建 HDFS /flink 目录" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs dfs -test -d /flink 2>/dev/null || hdfs dfs -mkdir -p /flink/ha; hdfs dfs -chown -R ${RUN_USER}:${RUN_GROUP} /flink'" || return 1
  log_ok "Flink 安装完成"
}

# 修复 #16：把 -d 模式日志重定向到文件而不是管道，避免阻塞后台启动
start_flink() {
  init_log flink
  log "启动 Flink YARN Session..."
  # 修复 #43：确保运行目录存在
  remote "$MASTER_NODE" "bash -lc 'mkdir -p $FLINK_RUN_DIR'" >/dev/null 2>&1 || return 1
  remote "$MASTER_NODE" "export HADOOP_HOME=$HADOOP_HOME; export HADOOP_CONF_DIR=$HADOOP_HOME/etc/hadoop; export HADOOP_CLASSPATH=\$($HADOOP_HOME/bin/hadoop classpath); cd $FLINK_HOME; nohup $FLINK_HOME/bin/yarn-session.sh -d -jm ${FLINK_JM_MEMORY}m -tm ${FLINK_TM_MEMORY}m -s $FLINK_TASK_SLOTS -nm $SESSION_NAME > $FLINK_RUN_DIR/session-start.log 2>&1 & sleep 1" 2>&1 | tee -a "$LOG_FILE" || return 1
  # 修复 #46：拉长到 90 秒，并轮询 YARN 状态
  local appid="" attempts=0
  while [ "$attempts" -lt 45 ]; do
    sleep 3
    attempts=$((attempts+1))
    if remote "$MASTER_NODE" "grep -qE 'NoClassDefFoundError|ClassNotFoundException|Could not find or load main class' $FLINK_RUN_DIR/session-start.log 2>/dev/null"; then
      log_err "Flink YARN Session 启动失败"
      remote "$MASTER_NODE" "tail -n 40 $FLINK_RUN_DIR/session-start.log" 2>&1 | tee -a "$LOG_FILE"
      return 1
    fi
    appid=$(remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yarn application -list 2>/dev/null | grep \"$SESSION_NAME\" | awk \"{print \\\$1}\" | head -1'" 2>/dev/null | tr -d '[:space:]')
    [ -n "$appid" ] && break
  done
  if [ -n "$appid" ]; then
    remote "$MASTER_NODE" "echo $appid > $FLINK_RUN_DIR/session-appid" >/dev/null
    log_ok "Flink Session 已启动: $appid"
  else
    log_warn "未获取到 Session Application ID，请检查 YARN 状态与 $FLINK_RUN_DIR/session-start.log"
    return 1
  fi
}

# 修复 #17：从远端 master 上的 $FLINK_RUN_DIR 读取 appid
stop_flink() {
  init_log flink
  local appid
  appid=$(remote "$MASTER_NODE" "cat $FLINK_RUN_DIR/session-appid 2>/dev/null" 2>/dev/null | tr -d '[:space:]')
  [ -z "$appid" ] && appid=$(remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; yarn application -list 2>/dev/null | grep \"$SESSION_NAME\" | awk \"{print \\\$1}\" | head -1'" 2>/dev/null | tr -d '[:space:]')
  if [ -n "$appid" ]; then
    remote_step "终止 Flink Session ($appid)" "$MASTER_NODE" "yarn application -kill $appid"
    remote "$MASTER_NODE" "rm -f $FLINK_RUN_DIR/session-appid" >/dev/null 2>&1
  else
    log_warn "未找到 Flink Session，可能未启动"
  fi
}

test_flink() {
  init_log flink
  log "Flink 测试：提交 WordCount 示例..."
  local rc=0
  local appid ts
  appid=$(remote "$MASTER_NODE" "cat $FLINK_RUN_DIR/session-appid 2>/dev/null" 2>/dev/null | tr -d '[:space:]')
  if [ -z "$appid" ]; then
    log_warn "未找到 Session，先尝试启动..."
    start_flink
    sleep 15
    appid=$(remote "$MASTER_NODE" "cat $FLINK_RUN_DIR/session-appid 2>/dev/null" 2>/dev/null | tr -d '[:space:]')
  fi
  if [ -n "$appid" ]; then
    ts=$(date +%s)
    # 修复 #54：客户端提交依赖 HADOOP_CLASSPATH，缺失会报 "No Executor found"
    # 修复 #55：Flink 1.18 的 run 不识别 -yid（getClusterId 拿不到 yarn.application.id），改用 -Dyarn.application.id
    remote "$MASTER_NODE" "export HADOOP_CLASSPATH=\$($HADOOP_HOME/bin/hadoop classpath); bash -lc \"source /etc/profile >/dev/null 2>&1; $FLINK_HOME/bin/flink run -d -t yarn-session -Dyarn.application.id=$appid $FLINK_HOME/examples/batch/WordCount.jar --output hdfs://$NAMESERVICE/flink/wc-test-$ts 2>&1 | tee $FLINK_RUN_DIR/wc-$ts.log\"" 2>&1 | tee -a "$LOG_FILE" || rc=1
    sleep 30
    remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; hdfs dfs -ls hdfs://$NAMESERVICE/flink/wc-test-$ts/ 2>/dev/null && hdfs dfs -cat hdfs://$NAMESERVICE/flink/wc-test-$ts/part-* 2>/dev/null | head -5\"" 2>&1 | tee -a "$LOG_FILE" || rc=1
  else
    log_err "无法获取 Session appid，跳过 WordCount 测试"
    rc=1
  fi
  remote "$MASTER_NODE" "yarn application -list 2>/dev/null | grep -E 'flink|FLINK' | head -5" 2>&1 | tee -a "$LOG_FILE" || true
  if [ "$rc" -eq 0 ]; then log_ok "Flink 测试通过"; else log_err "Flink 测试失败"; fi
  return "$rc"
}

status_flink() {
  init_log flink
  remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; yarn application -list 2>/dev/null | grep $SESSION_NAME || echo '无 Flink Session'; echo '--- 进程 ---'; jps -l | grep -iE 'flink|yarn' | head -5\"" 2>&1 | sed 's/^/    /'
}

menu_flink() {
  init_log flink
  while :; do
    echo
    echo "${CLR_BOLD}==== Flink ====${CLR_OFF}"
    echo "  1) 安装（install）"
    echo "  2) 启动 YARN Session（start）"
    echo "  3) 停止 YARN Session（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_flink;;
      2) start_flink;;
      3) stop_flink;;
      4) test_flink;;
      5) status_flink;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "flink" "Flink" "${1:-menu}"
