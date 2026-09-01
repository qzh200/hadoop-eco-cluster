#!/usr/bin/env bash
# ============================================================
# 00_packages.sh - 安装包检查与下载补全
# 用法: bash 00_packages.sh {install|test|status|menu}
#   安装包统一放在 installer/ 目录（仓库根目录），缺失时自动下载
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

PACKAGES=(
  "${JDK_TAR}|https://repo.huaweicloud.com/java/jdk/8u181-b13/${JDK_TAR}"
  "${ZOOKEEPER_TAR}|https://repo.huaweicloud.com/apache/zookeeper/zookeeper-3.8.5/${ZOOKEEPER_TAR}"
  "${HADOOP_TAR}|https://repo.huaweicloud.com/apache/hadoop/common/hadoop-3.4.0/${HADOOP_TAR}"
  "${SPARK_TGZ}|https://repo.huaweicloud.com/apache/spark/spark-3.4.3/${SPARK_TGZ}"
  "${HBASE_TAR}|https://repo.huaweicloud.com/apache/hbase/2.6.0/${HBASE_TAR}"
  "${HIVE_TAR}|https://repo.huaweicloud.com/apache/hive/hive-4.0.1/${HIVE_TAR}"
  "${KAFKA_TGZ}|https://repo.huaweicloud.com/apache/kafka/3.4.0/${KAFKA_TGZ}"
  "${FLUME_TAR}|https://repo.huaweicloud.com/apache/flume/1.9.0/${FLUME_TAR}"
  "${MAHOUT_TAR}|https://downloads.apache.org/mahout/14.1/${MAHOUT_TAR}"
  "${FLINK_TGZ}|https://mirrors.huaweicloud.com/apache/flink/flink-1.18.0/${FLINK_TGZ}"
  "${MYSQL_CONNECTOR}|https://repo1.maven.org/maven2/com/mysql/mysql-connector-j/8.0.33/${MYSQL_CONNECTOR}"
)

install_packages() {
  init_log packages
  log "开始检查安装包（缺失将自动下载到 $SOFTWARE_DIR）..."
  mkdir -p "$SOFTWARE_DIR"
  local file url rc=0
  for p in "${PACKAGES[@]}"; do
    file="${p%%|*}"
    url="${p#*|}"
    ensure_package "$file" "$url" || rc=1
  done
  if [ "$rc" -eq 0 ]; then
    log_ok "全部安装包就绪（共 ${#PACKAGES[@]} 个）"
  else
    log_err "部分安装包缺失或下载失败，请检查网络后重试"
  fi
  return "$rc"
}

test_packages() {
  init_log packages
  log "安装包清单："
  local file missing=0
  for p in "${PACKAGES[@]}"; do
    file="${p%%|*}"
    if [ -f "$SOFTWARE_DIR/$file" ]; then
      log_ok "  [已有] $file ($(du -h "$SOFTWARE_DIR/$file" | cut -f1))"
    elif [ -n "$INSTALLER_DIR" ] && [ -f "$INSTALLER_DIR/$file" ]; then
      log_ok "  [本地installer] $file ($(du -h "$INSTALLER_DIR/$file" | cut -f1))"
    else
      log_warn "  [缺失] $file"
      missing=1
    fi
  done
  if [ "$missing" -eq 0 ]; then log_ok "所有安装包齐全"; else log_warn "存在缺失安装包，请执行 install 补齐"; fi
  return 0
}

status_packages() { test_packages; }

start_packages() {
  init_log packages
  log "安装包无守护进程，无需启动"
}

stop_packages() {
  init_log packages
  log "安装包无守护进程，无需停止"
}

menu_packages() {
  init_log packages
  while :; do
    echo
    echo "${CLR_BOLD}==== 安装包检查补齐 ====${CLR_OFF}"
    echo "  1) 检查并补齐安装包（install）"
    echo "  2) 查看安装包清单（test）"
    echo "  3) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_packages;;
      2) test_packages;;
      3) tail -n 80 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "packages" "安装包检查补齐" "${1:-menu}"