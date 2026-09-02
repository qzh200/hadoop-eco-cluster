#!/usr/bin/env bash
# ============================================================
# main.sh - 主入口：分级菜单 / 一键部署
# 用法:
#   bash main.sh            # 进入交互式菜单
#   bash main.sh install    # 一键部署全部
#   bash main.sh start      # 一键启动全部
#   bash main.sh stop       # 一键停止全部
#   bash main.sh test       # 一键测试全部
#   bash main.sh status     # 集群状态总览
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config
init_log main

# 部署顺序：基础 -> ZooKeeper -> Hadoop -> Spark -> HBase -> Hive -> Kafka -> Flume -> Mahout -> Flink
COMPONENT_SCRIPTS=(
  "00_packages|安装包检查补全"
  "01_base|基础环境（用户/主机名/免密/防火墙）"
  "02_jdk|JDK 8"
  "03_mysql|MySQL 8（Hive 元数据库）"
  "10_zookeeper|ZooKeeper"
  "20_hadoop|Hadoop HA"
  "30_spark|Spark"
  "40_hbase|HBase"
  "50_hive|Hive"
  "60_kafka|Kafka"
  "70_flume|Flume（故障转移）"
  "80_mahout|Mahout"
  "90_flink|Flink"
)

run_all() {
  local action="$1"
  local rc=0
  for entry in "${COMPONENT_SCRIPTS[@]}"; do
    local script="${entry%%|*}" title="${entry#*|}"
    log "==== [$action] $title ===="
    if ! bash "$COMPONENTS_DIR/$script.sh" "$action"; then
      log_err "[$title] $action 失败，流程终止"
      rc=1
      break
    fi
  done
  if [ "$rc" -eq 0 ]; then
    log_ok "全部组件 $action 完成"
  else
    log_err "全部组件 $action 未完成，请查看日志"
  fi
  return "$rc"
}

onekey_deploy() {
  log "${CLR_BOLD}开始一键部署（顺序：安装包 -> 基础环境 -> JDK -> MySQL -> ZooKeeper -> Hadoop -> Spark -> HBase -> Hive -> Kafka -> Flume -> Mahout -> Flink）${CLR_OFF}"
  run_all install || return 1
  log "${CLR_BOLD}全部组件安装完成，按依赖顺序启动后台服务${CLR_OFF}"
  run_all start
}

component_submenu() {
  while :; do
    echo
    echo "${CLR_BOLD}==== 按组件操作 ====${CLR_OFF}"
    local i
    for i in "${!COMPONENT_SCRIPTS[@]}"; do
      printf "  %2d) %s\n" "$((i+1))" "${COMPONENT_SCRIPTS[$i]#*|}"
    done
    echo "   0) 返回主菜单"
    c=$(read_choice "请选择组件: ")
    [ "$c" -eq 0 ] 2>/dev/null && return 0
    if [ "$c" -ge 1 ] && [ "$c" -le "${#COMPONENT_SCRIPTS[@]}" ]; then
      local script="${COMPONENT_SCRIPTS[$((c-1))]%%|*}"
      bash "$COMPONENTS_DIR/$script.sh" menu
    else
      log_warn "无效选项"
    fi
  done
}

show_logs() {
  local logs=() i
  mapfile -t logs < <(ls -1 "$LOG_DIR"/*.log 2>/dev/null | sort)
  [ "${#logs[@]}" -eq 0 ] && { log_warn "暂无日志文件"; return 0; }
  while :; do
    echo
    echo "${CLR_BOLD}==== 查看日志 ====${CLR_OFF}"
    for i in "${!logs[@]}"; do
      printf "  %2d) %s\n" "$((i+1))" "$(basename "${logs[$i]}")"
    done
    echo "   0) 返回主菜单"
    c=$(read_choice "请选择日志: ")
    [ "$c" -eq 0 ] 2>/dev/null && return 0
    if [ "$c" -ge 1 ] && [ "$c" -le "${#logs[@]}" ]; then
      tail -n 120 "${logs[$((c-1))]}"
    else
      log_warn "无效选项"
    fi
  done
}

show_banner() {
  echo
  echo "${CLR_BOLD}========================================================${CLR_OFF}"
  echo "${CLR_BOLD}        Hadoop 生态集群一键部署工具${CLR_OFF}"
  echo "${CLR_BOLD}========================================================${CLR_OFF}"
  echo "  集群节点 : ${NODES[*]}"
  echo "  主节点   : $MASTER_NODE"
  echo "  安装目录 : $INSTALL_DIR"
  echo "  日志目录 : $LOG_DIR"
  echo
}

main_menu() {
  show_banner
  while :; do
    echo "${CLR_BOLD}==== 主菜单 ====${CLR_OFF}"
    echo "  1) 一键部署全部（install）"
    echo "  2) 一键启动全部（start）"
    echo "  3) 一键停止全部（stop）"
    echo "  4) 一键测试全部（test）"
    echo "  5) 集群状态总览（status）"
    echo "  6) 安装包检查/补全"
    echo "  7) 按组件操作（组件二级菜单）"
    echo "  8) 查看日志"
    echo "  0) 退出"
    c=$(read_choice)
    case "$c" in
      1) onekey_deploy;;
      2) run_all start;;
      3) run_all stop;;
      4) run_all test;;
      5) run_all status;;
      6) bash "$COMPONENTS_DIR/00_packages.sh" menu;;
      7) component_submenu;;
      8) show_logs;;
      0) log "再见"; exit 0;;
      *) log_warn "无效选项";;
    esac
  done
}

case "${1:-menu}" in
  install) onekey_deploy;;
  start|stop|test|status) run_all "$1";;
  menu) main_menu;;
  *)
    echo "用法: bash main.sh {install|start|stop|test|status|menu}"
    exit 2;;
esac
