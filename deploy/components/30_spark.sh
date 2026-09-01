#!/usr/bin/env bash
# ============================================================
# 30_spark.sh - Spark 3.4.3（Standalone + YARN 适配）
#   Hive 集成配置由 50_hive.sh 在部署 Hive 后补齐
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

SPARK_HOME="$INSTALL_DIR/spark"
SPARK_URL="https://repo.huaweicloud.com/apache/spark/spark-3.4.3/${SPARK_TGZ}"

render_spark_conf() {
  mkdir -p "$SPARK_HOME/conf"
  render_file "$DEPLOY_ROOT/conf/spark-env.sh.tpl" "$SPARK_HOME/conf/spark-env.sh" \
    JAVA_HOME="$INSTALL_DIR/jdk" \
    MASTER_NODE="$MASTER_NODE" \
    SPARK_MASTER_PORT="$SPARK_MASTER_PORT" \
    SPARK_MASTER_WEBUI_PORT="$SPARK_MASTER_WEBUI_PORT" \
    HADOOP_CONF_DIR="$HADOOP_HOME/etc/hadoop"
  printf '%s\n' "${NODES[@]}" > "$SPARK_HOME/conf/workers"
  chmod +x "$SPARK_HOME/conf/spark-env.sh"
  log_ok "Spark 配置渲染完成"
}

install_spark() {
  init_log spark
  log "==== 安装 Spark ===="
  ensure_package "$SPARK_TGZ" "$SPARK_URL" || return 1
  if [ ! -d "$SPARK_HOME" ]; then
    run_step "解压 Spark" tar -zxvf "$SOFTWARE_DIR/$SPARK_TGZ" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/spark-3.4.3-bin-hadoop3" ]; then
      mv "$INSTALL_DIR/spark-3.4.3-bin-hadoop3" "$SPARK_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/spark-3.4.3-bin-hadoop3"
      return 1
    fi
  fi
  render_spark_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$SPARK_HOME"
  chmod -R 755 "$SPARK_HOME"

  local block
  block="#Spark 环境变量
export SPARK_HOME=$SPARK_HOME
export PATH=\$SPARK_HOME/bin:\$SPARK_HOME/sbin:\$PATH"
  append_profile "local" "export SPARK_HOME=$SPARK_HOME" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$SPARK_HOME" "$SPARK_HOME" || return 1
    append_profile "$node" "export SPARK_HOME=$SPARK_HOME" "$block"
  done
  log_ok "Spark 安装完成"
}

start_spark() {
  init_log spark
  log "启动 Spark Standalone 集群（start-all.sh）..."
  remote_step "启动 Spark" "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $SPARK_HOME/sbin/start-all.sh'" || return 1
  wait_port "$MASTER_NODE" "$SPARK_MASTER_WEBUI_PORT" 30 || log_warn "Spark WebUI 未就绪"
}

stop_spark() {
  init_log spark
  remote_step "停止 Spark" "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; bash $SPARK_HOME/sbin/stop-all.sh'" || true
}

test_spark() {
  init_log spark
  log "Spark 测试：运行 SparkPi 示例..."
  local rc=0
  local cmd
  cmd=$'JAR=$(ls '"$SPARK_HOME"'/examples/jars/spark-examples*.jar 2>/dev/null | head -1)\n[ -z "$JAR" ] && { echo "未找到 spark-examples jar"; exit 1; }\ntimeout 240 '"$SPARK_HOME"'/bin/spark-submit --master spark://'"$MASTER_NODE"':'"$SPARK_MASTER_PORT"' --class org.apache.spark.examples.SparkPi "$JAR" 2 2>&1 | grep -E "Pi is roughly|ERROR" | head -5'
  remote "$MASTER_NODE" "su - ${RUN_USER} -c 'source /etc/profile >/dev/null 2>&1; $cmd'" 2>&1 | tee -a "$LOG_FILE" || rc=1
  for node in "${NODES[@]}"; do
    echo "---- [$node] 进程 ----"
    check_jps "$node" "Master|Worker" 2>/dev/null || { log_err "[$node] Spark 进程异常"; rc=1; }
  done
  if remote "$MASTER_NODE" "curl -s -o /dev/null -w '%{http_code}' http://$MASTER_NODE:$SPARK_MASTER_WEBUI_PORT/" 2>/dev/null | grep -q 200; then
    log_ok "Spark WebUI ($SPARK_MASTER_WEBUI_PORT) 可访问"
  else
    log_warn "Spark WebUI 访问检查失败"
  fi
  if [ "$rc" -eq 0 ]; then log_ok "Spark 测试通过"; else log_err "Spark 测试失败"; fi
  return "$rc"
}

status_spark() {
  init_log spark
  for node in "${NODES[@]}"; do
    echo "---- [$node] ----"
    check_jps "$node" "Master|Worker" 2>/dev/null || echo "    无 Spark 进程"
  done
  remote "$MASTER_NODE" "curl -s http://$MASTER_NODE:$SPARK_MASTER_WEBUI_PORT/json/" 2>/dev/null | head -c 300
  echo
}

menu_spark() {
  init_log spark
  while :; do
    echo
    echo "${CLR_BOLD}==== Spark ====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动集群（start）"
    echo "  3) 停止集群（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_spark;;
      2) start_spark;;
      3) stop_spark;;
      4) test_spark;;
      5) status_spark;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "spark" "Spark" "${1:-menu}"