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
    mv "$INSTALL_DIR/flink-1.18.0" "$FLINK_HOME"
  fi
  render_flink_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$FLINK_HOME"

  local block
  block=$'#Flink环境变量\nexport FLINK_HOME='"$FLINK_HOME"$'\nexport PATH=$PATH:$FLINK_HOME/bin'
  append_profile "local" "export FLINK_HOME=$FLINK_HOME" "$block"

  # HDFS 高可用目录
  remote "$MASTER_NODE" "hdfs dfs -test -d /flink/ha 2>/dev/null || (hdfs dfs -mkdir -p /flink/ha && hdfs dfs -chown -R ${RUN_USER}:${RUN_GROUP} /flink)" 2>&1 | tee -a "$LOG_FILE"
  log_ok "Flink 安装完成"
}

start_flink() {
  init_log flink
  log "启动 Flink YARN Session..."
  mkdir -p "$FLINK_HOME/run"
  remote "$MASTER_NODE" "mkdir -p $FLINK_HOME/run; $FLINK_HOME/bin/yarn-session.sh -d -jm $FLINK_JM_MEMORY -tm $FLINK_TM_MEMORY -s $FLINK_TASK_SLOTS -nm $SESSION_NAME 2>&1 | tee $FLINK_HOME/run/session-start.log" 2>&1 | tee -a "$LOG_FILE"
  sleep 20
  local appid
  appid=$(remote "$MASTER_NODE" "yarn application -list 2>/dev/null | grep $SESSION_NAME | awk '{print \$1}' | head -1" 2>/dev/null)
  if [ -n "$appid" ]; then
    echo "$appid" > "$FLINK_HOME/run/session-appid"
    log_ok "Flink Session 已启动: $appid"
  else
    log_warn "未获取到 Session Application ID，请检查 YARN 状态与 $FLINK_HOME/run/session-start.log"
  fi
}

stop_flink() {
  init_log flink
  local appid
  appid=$(cat "$FLINK_HOME/run/session-appid" 2>/dev/null)
  [ -z "$appid" ] && appid=$(remote "$MASTER_NODE" "yarn application -list 2>/dev/null | grep $SESSION_NAME | awk '{print \$1}' | head -1" 2>/dev/null)
  if [ -n "$appid" ]; then
    remote_step "终止 Flink Session ($appid)" "$MASTER_NODE" "yarn application -kill $appid"
    rm -f "$FLINK_HOME/run/session-appid"
  else
    log_warn "未找到 Flink Session，可能未启动"
  fi
}

test_flink() {
  init_log flink
  log "Flink 测试：提交 WordCount 示例..."
  local rc=0 appid ts
  appid=$(cat "$FLINK_HOME/run/session-appid" 2>/dev/null)
  if [ -z "$appid" ]; then
    log_warn "未找到 Session，先尝试启动..."
    start_flink
    appid=$(cat "$FLINK_HOME/run/session-appid" 2>/dev/null)
  fi
  if [ -n "$appid" ]; then
    ts=$(date +%s)
    remote "$MASTER_NODE" "$FLINK_HOME/bin/flink run -d -t yarn-session -yid $appid $FLINK_HOME/examples/batch/WordCount.jar --output hdfs://$NAMESERVICE/flink/wc-test-$ts" 2>&1 | tee -a "$LOG_FILE" || rc=1
    sleep 25
    remote "$MASTER_NODE" "hdfs dfs -ls hdfs://$NAMESERVICE/flink/wc-test-$ts/ 2>/dev/null && hdfs dfs -cat hdfs://$NAMESERVICE/flink/wc-test-$ts/part-* 2>/dev/null | head -5" 2>&1 | tee -a "$LOG_FILE" || rc=1
  fi
  remote "$MASTER_NODE" "yarn application -list 2>/dev/null | grep -E 'flink|FLINK' | head -5" 2>&1 | tee -a "$LOG_FILE" || rc=1
  [ "$rc" -eq 0 ] && log_ok "Flink 测试通过" || log_err "Flink 测试失败"
  return "$rc"
}

status_flink() {
  init_log flink
  remote "$MASTER_NODE" "yarn application -list 2>/dev/null | grep $SESSION_NAME || echo '无 Flink Session'; echo '--- 进程 ---'; jps -l | grep -iE 'flink|yarn' | head -5" 2>&1 | sed 's/^/    /'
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
    esac
  done
}

run_component "flink" "Flink" "${1:-menu}"
