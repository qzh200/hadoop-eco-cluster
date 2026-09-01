#!/usr/bin/env bash
# ============================================================
# 50_hive.sh - Hive 4.0.1（MySQL 元数据 + Spark 执行引擎）
#   依赖: MySQL(03) / Hadoop(20) / Spark(30)
#   注意: 元数据端口统一为 9083（与 Spark 集成配置保持一致）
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
    RUN_USER="$RUN_USER" SPARK_HOME="$INSTALL_DIR/spark"
  [ -f "$HIVE_HOME/conf/hive-env.sh" ] || cp "$HIVE_HOME/conf/hive-env.sh.template" "$HIVE_HOME/conf/hive-env.sh"
  grep -q "HADOOP_HOME=$INSTALL_DIR/hadoop" "$HIVE_HOME/conf/hive-env.sh" 2>/dev/null || \
    echo -e "\nHADOOP_HOME=$INSTALL_DIR/hadoop" >> "$HIVE_HOME/conf/hive-env.sh"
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
    mv "$INSTALL_DIR/apache-hive-4.0.1-bin" "$HIVE_HOME"
  fi
  render_hive_conf
  chown -R "$RUN_USER":"$RUN_GROUP" "$HIVE_HOME"

  # MySQL JDBC 驱动
  cp "$SOFTWARE_DIR/$MYSQL_CONNECTOR" "$HIVE_HOME/lib/"
  [ -e "$HIVE_HOME/lib/mysql-connector-java-8.0.33.jar" ] || ln -s "mysql-connector-j-8.0.33.jar" "$HIVE_HOME/lib/mysql-connector-java-8.0.33.jar"

  # 环境变量（主节点）
  local block
  block=$'#Hive环境变量\nexport HIVE_HOME='"$HIVE_HOME"$'\nexport HIVE_CONF_DIR=$HIVE_HOME/conf\nexport HCAT_HOME=$HIVE_HOME/hcatalog\nexport PATH=$HIVE_HOME/bin:$PATH'
  append_profile "local" "export HIVE_HOME=$HIVE_HOME" "$block"

  # HDFS 目录
  remote_step "创建 HDFS 目录 /user/hive" "$MASTER_NODE" "hdfs dfs -mkdir -p /user/hive/warehouse && hdfs dfs -chown -R ${RUN_USER}:${RUN_GROUP} /user/hive"

  # Spark 集成：双向拷贝 JAR + 上传到 HDFS
  integrate_spark

  if [ ! -f "$SCHEMA_MARKER" ] || [ "$FORCE" = "1" ]; then
    log "初始化 Hive 元数据库（schematool -dbType mysql -initSchema）..."
    remote "$MASTER_NODE" "bash $HIVE_HOME/bin/schematool -dbType mysql -initSchema" 2>&1 | tee -a "$LOG_FILE" || return 1
    touch "$SCHEMA_MARKER"
    log_ok "Hive 元数据库初始化完成"
  else
    log_ok "Hive 元数据库已初始化过，跳过"
  fi
  log_ok "Hive 安装完成"
}

integrate_spark() {
  local spark_home="$INSTALL_DIR/spark"
  [ -d "$spark_home" ] || { log_warn "Spark 未安装，跳过 Spark/Hive JAR 集成"; return 0; }
  log "Spark/Hive 双向拷贝 JAR 并上传 HDFS..."
  remote "$MASTER_NODE" "cp $spark_home/jars/spark-core_2.12-3.4.3.jar $spark_home/jars/spark-network-common_2.12-3.4.3.jar $spark_home/jars/spark-launcher_2.12-3.4.3.jar $spark_home/jars/spark-unsafe_2.12-3.4.3.jar $spark_home/jars/scala-library-2.12.17.jar $HIVE_HOME/lib/; cp $HIVE_HOME/lib/hive-exec-$HIVE_VERSION.jar $HIVE_HOME/lib/hive-metastore-$HIVE_VERSION.jar $HIVE_HOME/lib/hive-common-$HIVE_VERSION.jar $HIVE_HOME/lib/hive-serde-$HIVE_VERSION.jar $HIVE_HOME/lib/hive-cli-$HIVE_VERSION.jar $HIVE_HOME/lib/jline-2.14.6.jar $spark_home/jars/; rm -f $spark_home/jars/hive-*-2.3.9*.jar; hdfs dfs -mkdir -p /spark/jars && hdfs dfs -put -f $spark_home/jars/* /spark/jars/" 2>&1 | tee -a "$LOG_FILE"
  # Spark 配置关联 Hive
  render_file "$DEPLOY_ROOT/conf/spark-defaults.conf.tpl" "$spark_home/conf/spark-defaults.conf" \
    HIVE_VERSION="$HIVE_VERSION" HIVE_HOME="$HIVE_HOME" MASTER_NODE="$MASTER_NODE" \
    HIVE_METASTORE_PORT="$HIVE_METASTORE_PORT" NAMESERVICE="$NAMESERVICE"
  grep -q "export HIVE_HOME" "$spark_home/conf/spark-env.sh" 2>/dev/null || cat >> "$spark_home/conf/spark-env.sh" <<EOF

# Hive 集成（Hive 部署脚本追加）
export HIVE_HOME=$HIVE_HOME
export HIVE_CONF_DIR=\$HIVE_HOME/conf
export SPARK_DIST_CLASSPATH=\$(hadoop classpath)
EOF
  chown -R "$RUN_USER":"$RUN_GROUP" "$spark_home"
  log_ok "Spark/Hive 集成完成"
}

start_hive() {
  init_log hive
  log "启动 Hive Metastore 与 HiveServer2..."
  mkdir -p "$HIVE_HOME/run" "$HIVE_HOME/logs"
  remote "$MASTER_NODE" "source /etc/profile >/dev/null 2>&1; mkdir -p $HIVE_HOME/run $HIVE_HOME/logs; [ -f $HIVE_HOME/run/metastore.pid ] && kill -0 \$(cat $HIVE_HOME/run/metastore.pid) 2>/dev/null || (nohup $HIVE_HOME/bin/hive --service metastore -p $HIVE_METASTORE_PORT > $HIVE_HOME/logs/metastore.log 2>&1 & echo \$! > $HIVE_HOME/run/metastore.pid); [ -f $HIVE_HOME/run/hiveserver2.pid ] && kill -0 \$(cat $HIVE_HOME/run/hiveserver2.pid) 2>/dev/null || (nohup $HIVE_HOME/bin/hive --service hiveserver2 > $HIVE_HOME/logs/hiveserver2.log 2>&1 & echo \$! > $HIVE_HOME/run/hiveserver2.pid)" 2>&1 | tee -a "$LOG_FILE"
  sleep 15
  wait_port "$MASTER_NODE" "$HIVE_METASTORE_PORT" 60 || return 1
  wait_port "$MASTER_NODE" "$HIVE_SERVER2_PORT" 60 || return 1
  log_ok "Hive 服务已启动"
}

stop_hive() {
  init_log hive
  remote "$MASTER_NODE" "for f in hiveserver2 metastore; do [ -f $HIVE_HOME/run/\$f.pid ] && kill \$(cat $HIVE_HOME/run/\$f.pid) 2>/dev/null && rm -f $HIVE_HOME/run/\$f.pid; done; pkill -f 'hive.*hiveserver2' 2>/dev/null; pkill -f 'hive.*metastore' 2>/dev/null; echo done" 2>&1 | tee -a "$LOG_FILE"
  log_ok "Hive 服务已停止"
}

test_hive() {
  init_log hive
  log "Hive 测试：beeline 连接并执行 show databases..."
  local rc=0
  remote "$MASTER_NODE" "bash $HIVE_HOME/bin/beeline -u 'jdbc:hive2://localhost:$HIVE_SERVER2_PORT/default;auth=noSASL' -e 'show databases;' 2>&1 | grep -E 'default|ERROR|error' | head -10" 2>&1 | tee -a "$LOG_FILE" || rc=1
  [ "$rc" -eq 0 ] && log_ok "Hive 测试通过" || log_err "Hive 测试失败"
  return "$rc"
}

status_hive() {
  init_log hive
  remote "$MASTER_NODE" "ss -tlnp 2>/dev/null | grep -E ':$HIVE_METASTORE_PORT |:$HIVE_SERVER2_PORT '; echo '--- 进程 ---'; jps -l | grep -E 'RunJar|Hive'" 2>&1 | sed 's/^/    /'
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
    esac
  done
}

run_component "hive" "Hive" "${1:-menu}"
