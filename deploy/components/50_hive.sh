#!/usr/bin/env bash
# ============================================================
# 50_hive.sh - Hive 4.0.1（MySQL 元数据 + Spark 执行引擎）
#   依赖: MySQL(03) / Hadoop(20) / Spark(30)
#   注意：元数据端口统一为 9083（与 Spark 集成配置保持一致）
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

HIVE_HOME="$INSTALL_DIR/hive-4.0.1"
HIVE_VERSION=4.0.1
HIVE_URL="https://repo.huaweicloud.com/apache/hive/hive-4.0.1/${HIVE_TAR}"
MYSQL_CONNECTOR_URL="https://repo1.maven.org/maven2/com/mysql/mysql-connector-j/8.0.33/${MYSQL_CONNECTOR}"
SCHEMA_MARKER="$HIVE_HOME/.schema-initialized"

render_hive_conf() {
  log "渲染 Hive 配置..."
  mkdir -p "$HIVE_HOME/conf"
  render_file "$DEPLOY_ROOT/conf/hive-site.xml.tpl" "$HIVE_HOME/conf/hive-site.xml" \
    MYSQL_HOST="localhost" HIVE_DB_NAME="$HIVE_DB_NAME" \
    HIVE_DB_USER="$HIVE_DB_USER" HIVE_DB_PASSWORD="$HIVE_DB_PASSWORD" \
    NAMESERVICE="$NAMESERVICE" MASTER_NODE="$MASTER_NODE" \
    HIVE_METASTORE_PORT="$HIVE_METASTORE_PORT" HIVE_SERVER2_PORT="$HIVE_SERVER2_PORT" \
    RUN_USER="$RUN_USER" SPARK_HOME="$SPARK_HOME"
  if [ ! -f "$HIVE_HOME/conf/hive-env.sh" ]; then
    cp "$HIVE_HOME/conf/hive-env.sh.template" "$HIVE_HOME/conf/hive-env.sh"
  fi
  if ! grep -qFx "export HADOOP_HOME=$HADOOP_HOME" "$HIVE_HOME/conf/hive-env.sh" 2>/dev/null; then
    printf '\nexport HADOOP_HOME=%s\nexport HIVE_CONF_DIR=%s/conf\n' "$HADOOP_HOME" "$HIVE_HOME" >> "$HIVE_HOME/conf/hive-env.sh"
  fi
  [ -f "$HIVE_HOME/conf/hive-log4j2.properties" ] || cp "$HIVE_HOME/conf/hive-log4j2.properties.template" "$HIVE_HOME/conf/hive-log4j2.properties"
  [ -f "$HIVE_HOME/conf/hive-exec-log4j2.properties" ] || cp "$HIVE_HOME/conf/hive-exec-log4j2.properties.template" "$HIVE_HOME/conf/hive-exec-log4j2.properties"
  cp "$HADOOP_HOME/etc/hadoop/core-site.xml" "$HIVE_HOME/conf/"
  cp "$HADOOP_HOME/etc/hadoop/hdfs-site.xml" "$HIVE_HOME/conf/"
  log_ok "Hive 配置渲染完成"
}

install_hive() {
  init_log hive
  log "==== 安装 Hive ===="
  ensure_package "$HIVE_TAR" "$HIVE_URL" || return 1
  ensure_package "$MYSQL_CONNECTOR" "$MYSQL_CONNECTOR_URL" || return 1

  if [ ! -d "$HIVE_HOME" ]; then
    run_step "解压 Hive" tar -zxvf "$SOFTWARE_DIR/$HIVE_TAR" -C "$INSTALL_DIR/" || return 1
    if [ -d "$INSTALL_DIR/apache-hive-4.0.1-bin" ]; then
      mv "$INSTALL_DIR/apache-hive-4.0.1-bin" "$HIVE_HOME"
    else
      log_err "未找到解压目录 $INSTALL_DIR/apache-hive-4.0.1-bin"
      return 1
    fi
  fi
  render_hive_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$HIVE_HOME"

  # MySQL JDBC 驱动
  cp "$SOFTWARE_DIR/$MYSQL_CONNECTOR" "$HIVE_HOME/lib/"
  [ -e "$HIVE_HOME/lib/mysql-connector-java-8.0.33.jar" ] || ln -s "mysql-connector-j-8.0.33.jar" "$HIVE_HOME/lib/mysql-connector-java-8.0.33.jar"

  local block
  block="#Hive 环境变量
export HIVE_HOME=$HIVE_HOME
export HIVE_CONF_DIR=\$HIVE_HOME/conf
export HCAT_HOME=\$HIVE_HOME/hcatalog
export PATH=\$HIVE_HOME/bin:\$PATH"
  append_profile "local" "export HIVE_HOME=$HIVE_HOME" "$block"

  # 修复 #12：确保 HDFS 目录存在并权限正确
  remote_step "创建 HDFS 目录 /user/hive" "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs dfs -mkdir -p /user/hive/warehouse && hdfs dfs -chown -R ${RUN_USER}:${RUN_GROUP} /user/hive'"

  integrate_spark

  if [ ! -f "$SCHEMA_MARKER" ] || [ "${FORCE:-}" = "1" ]; then
    log "初始化 Hive 元数据库（schematool -dbType mysql -initSchema）..."
    # 修复 #10：先确认 MySQL 可达
    local i=0
    until mysql -u"$HIVE_DB_USER" -p"$HIVE_DB_PASSWORD" -h127.0.0.1 -e "USE $HIVE_DB_NAME;" >/dev/null 2>&1; do
      sleep 2; i=$((i+2)); [ "$i" -ge 30 ] && { log_err "MySQL 未就绪，跳过 schematool"; return 1; }
    done
    if remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; bash $HIVE_HOME/bin/schematool -dbType mysql -initSchema'" 2>&1 | tee -a "$LOG_FILE"; then
      touch "$SCHEMA_MARKER"
      log_ok "Hive 元数据库初始化完成"
    else
      log_err "Hive 元数据库初始化失败"
      return 1
    fi
  else
    log_ok "Hive 元数据库已初始化过，跳过"
  fi
  log_ok "Hive 安装完成"
}

# 修复 #9：动态获取 Spark JAR 版本，避免硬编码
integrate_spark() {
  local spark_home="$SPARK_HOME"
  [ -d "$spark_home" ] || { log_warn "Spark 未安装，跳过 Spark/Hive JAR 集成"; return 0; }
  log "Spark/Hive 双向拷贝 JAR 并上传 HDFS..."
  local jars_dir="$spark_home/jars"
  local scala_ver
  scala_ver=$(ls "$jars_dir"/scala-library-*.jar 2>/dev/null | head -1 | sed -E 's/.*scala-library-(.+)\.jar/\1/')
  if [ -z "$scala_ver" ]; then
    log_warn "未识别 Scala 版本，跳过集成"
    return 0
  fi
  local spark_ver
  spark_ver=$(basename "$jars_dir"/spark-core_*-*.jar 2>/dev/null | sed -E 's/spark-core_(.+)-(.+)\.jar/\2/' | head -1)
  if [ -z "$spark_ver" ]; then
    log_warn "未识别 Spark 版本，跳过集成"
    return 0
  fi
  log "检测到 spark=$spark_ver scala=$scala_ver"

  # Hive 需要 Spark 的运行时 jar
  local spark_jars=(
    "$jars_dir/spark-core_${scala_ver}-${spark_ver}.jar"
    "$jars_dir/spark-network-common_${scala_ver}-${spark_ver}.jar"
    "$jars_dir/spark-launcher_${scala_ver}-${spark_ver}.jar"
    "$jars_dir/spark-unsafe_${scala_ver}-${spark_ver}.jar"
    "$jars_dir/scala-library-${scala_ver}.jar"
  )
  local hive_jars=(
    "$HIVE_HOME/lib/hive-exec-$HIVE_VERSION.jar"
    "$HIVE_HOME/lib/hive-metastore-$HIVE_VERSION.jar"
    "$HIVE_HOME/lib/hive-common-$HIVE_VERSION.jar"
    "$HIVE_HOME/lib/hive-serde-$HIVE_VERSION.jar"
    "$HIVE_HOME/lib/hive-cli-$HIVE_VERSION.jar"
  )
  # jline jar 兼容：从 Hive lib 找 jline
  local jline_jar
  jline_jar=$(ls "$HIVE_HOME"/lib/jline-*.jar 2>/dev/null | head -1)
  [ -n "$jline_jar" ] && hive_jars+=("$jline_jar")

  local cp_args=""
  local f
  for f in "${spark_jars[@]}"; do
    [ -f "$f" ] && cp_args="$cp_args $f"
  done
  local hp_args=""
  for f in "${hive_jars[@]}"; do
    [ -f "$f" ] && hp_args="$hp_args $f"
  done

  remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; cp $cp_args $HIVE_HOME/lib/ && cp $hp_args $spark_home/jars/ && hdfs dfs -mkdir -p /spark/jars && hdfs dfs -put -f $spark_home/jars/*.jar /spark/jars/ 2>&1 | tail -3\"" 2>&1 | tee -a "$LOG_FILE"

  render_file "$DEPLOY_ROOT/conf/spark-defaults.conf.tpl" "$spark_home/conf/spark-defaults.conf" \
    HIVE_VERSION="$HIVE_VERSION" HIVE_HOME="$HIVE_HOME" MASTER_NODE="$MASTER_NODE" \
    HIVE_METASTORE_PORT="$HIVE_METASTORE_PORT" NAMESERVICE="$NAMESERVICE"
  if ! grep -qFx "export HIVE_HOME=$HIVE_HOME" "$spark_home/conf/spark-env.sh" 2>/dev/null; then
    cat >> "$spark_home/conf/spark-env.sh" <<EOF

# Hive 集成（由 Hive 部署脚本追加）
export HIVE_HOME=$HIVE_HOME
export HIVE_CONF_DIR=\$HIVE_HOME/conf
export SPARK_DIST_CLASSPATH=$($HADOOP_HOME/bin/hadoop classpath)
EOF
  fi
  chown -R "$RUN_USER":"$RUN_GROUP" "$spark_home"
  log_ok "Spark/Hive 集成完成"
}

start_hive() {
  init_log hive
  log "启动 Hive Metastore 与 HiveServer2..."
  # 修复 #12：先确保 HDFS 目录
  remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; hdfs dfs -test -d /user/hive/warehouse || hdfs dfs -mkdir -p /user/hive/warehouse && hdfs dfs -chown -R ${RUN_USER}:${RUN_GROUP} /user/hive'" >/dev/null 2>&1 || true

  # 修复 #50：pid 存活校验需同时确认是 Hive 进程，避免系统重启后 pid 复用导致误判 "already running"
  local is_hive_alive='is_hive_alive() { local f=$1 pat=$2; [ -f "$f" ] || return 1; local pid; pid=$(cat "$f" 2>/dev/null); [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && grep -aq "$pat" /proc/$pid/cmdline 2>/dev/null; }'

  remote "$MASTER_NODE" "mkdir -p $HIVE_HOME/run $HIVE_HOME/logs; $is_hive_alive; pidfile=$HIVE_HOME/run/metastore.pid; if is_hive_alive \$pidfile HiveMetaStore; then echo metastore already running; else nohup $HIVE_HOME/bin/hive --service metastore -p $HIVE_METASTORE_PORT > $HIVE_HOME/logs/metastore.log 2>&1 & echo \$! > \$pidfile; fi" 2>&1 | tee -a "$LOG_FILE" || return 1

  # 修复 #51：bin/hive 内部还会检查 $HIVE_HOME/conf/hiveserver2.pid，重启后残留 pid 被复用会拒绝启动，需一并清理
  remote "$MASTER_NODE" "mkdir -p $HIVE_HOME/run $HIVE_HOME/logs; $is_hive_alive; pidfile=$HIVE_HOME/run/hiveserver2.pid; hive_pid=$HIVE_HOME/conf/hiveserver2.pid; [ -f \$hive_pid ] && ! is_hive_alive \$hive_pid HiveServer2 && rm -f \$hive_pid; if is_hive_alive \$pidfile HiveServer2; then echo hiveserver2 already running; else nohup $HIVE_HOME/bin/hive --service hiveserver2 > $HIVE_HOME/logs/hiveserver2.log 2>&1 & echo \$! > \$pidfile; fi" 2>&1 | tee -a "$LOG_FILE" || return 1

  # 修复 #49：给 metastore 充分初始化时间
  sleep 25
  wait_port "$MASTER_NODE" "$HIVE_METASTORE_PORT" 60 || { log_err "Metastore 端口未就绪"; return 1; }
  sleep 5
  wait_port "$MASTER_NODE" "$HIVE_SERVER2_PORT" 60 || { log_err "HiveServer2 端口未就绪"; return 1; }
  log_ok "Hive 服务已启动"
}

stop_hive() {
  init_log hive
  remote "$MASTER_NODE" "for f in hiveserver2 metastore; do [ -f $HIVE_HOME/run/\$f.pid ] && kill \$(cat $HIVE_HOME/run/\$f.pid) 2>/dev/null && rm -f $HIVE_HOME/run/\$f.pid; done; pkill -f 'org.apache.hive.service.server.HiveServer2' 2>/dev/null; pkill -f 'org.apache.hadoop.hive.metastore.HiveMetaStore' 2>/dev/null; echo done" 2>&1 | tee -a "$LOG_FILE"
  log_ok "Hive 服务已停止"
}

# 修复 #11：去掉 auth=noSASL，配合 hive.server2.authentication=NONE
test_hive() {
  init_log hive
  log "Hive 测试：beeline 连接并执行 show databases..."
  local rc=0
  remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; bash $HIVE_HOME/bin/beeline -u 'jdbc:hive2://localhost:$HIVE_SERVER2_PORT/default' -e 'show databases;' 2>&1 | grep -E 'default|ERROR|error' | head -10\"" 2>&1 | tee -a "$LOG_FILE" || rc=1
  if [ "$rc" -eq 0 ]; then log_ok "Hive 测试通过"; else log_err "Hive 测试失败"; fi
  return "$rc"
}

status_hive() {
  init_log hive
  remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; ss -tlnp 2>/dev/null | grep -E ':$HIVE_METASTORE_PORT |:$HIVE_SERVER2_PORT '; echo '--- 进程 ---'; jps -l | grep -E 'RunJar|Hive|HiveServer2|HiveMetaStore'\"" 2>&1 | sed 's/^/    /'
}

menu_hive() {
  init_log hive
  while :; do
    echo
    echo "${CLR_BOLD}==== Hive ====${CLR_OFF}"
    echo "  1) 安装（install，含元数据库初始化）"
    echo "  2) 启动服务（start）"
    echo "  3) 停止服务（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_hive;;
      2) start_hive;;
      3) stop_hive;;
      4) test_hive;;
      5) status_hive;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "hive" "Hive" "${1:-menu}"
