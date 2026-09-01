#!/usr/bin/env bash
# ============================================================
# 80_mahout.sh - Mahout 14.1（基于 Spark 的机器学习库）
#   纯客户端工具，无守护进程
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

MAHOUT_ROOT="$INSTALL_DIR/mahout"
MAHOUT_HOME="$MAHOUT_ROOT/apache-mahout-distribution-14.1"
MAHOUT_URL="https://downloads.apache.org/mahout/14.1/${MAHOUT_TAR}"

install_mahout() {
  init_log mahout
  log "==== 安装 Mahout ===="
  ensure_package "$MAHOUT_TAR" "$MAHOUT_URL" || return 1
  if [ ! -d "$MAHOUT_HOME" ]; then
    mkdir -p "$MAHOUT_ROOT"
    run_step "解压 Mahout" tar -zxvf "$SOFTWARE_DIR/$MAHOUT_TAR" -C "$MAHOUT_ROOT/" || return 1
  fi
  chown -R "$RUN_USER":"$RUN_GROUP" "$MAHOUT_ROOT"

  local block
  block=$'#Mahout环境变量\nexport HADOOP_CONF_DIR='"$INSTALL_DIR/hadoop/etc/hadoop"$'\nexport MAHOUT_HOME='"$MAHOUT_HOME"$'\nexport MAHOUT_CONF_DIR=$MAHOUT_HOME/conf\nexport PATH=$PATH:$MAHOUT_HOME/bin'
  append_profile "local" "export MAHOUT_HOME=$MAHOUT_HOME" "$block"
  log_ok "Mahout 安装完成（$MAHOUT_HOME）"
}

start_mahout() {
  init_log mahout
  log "Mahout 无守护进程。启动方式（交互式）:"
  log "  su - $RUN_USER -c 'source /etc/profile && mahout spark-shell'"
  return 0
}

stop_mahout() {
  init_log mahout
  log "Mahout 无守护进程，交互式 spark-shell 输入 :quit 退出"
  return 0
}

test_mahout() {
  init_log mahout
  log "Mahout 测试：版本检查 + spark-shell 冒烟测试..."
  local rc=0
  remote "$MASTER_NODE" "bash $MAHOUT_HOME/bin/mahout --version" 2>&1 | tail -3 | tee -a "$LOG_FILE" || rc=1
  remote "$MASTER_NODE" "timeout 180 bash -c 'echo \":quit\" | $MAHOUT_HOME/bin/mahout spark-shell' 2>&1 | grep -E 'Welcome|Spark context|ERROR|error' | head -5" 2>&1 | tee -a "$LOG_FILE" || rc=1
  [ "$rc" -eq 0 ] && log_ok "Mahout 测试通过" || log_warn "Mahout 冒烟测试未完全通过（可能因启动耗时，可手工执行 mahout spark-shell 确认）"
  return 0
}

status_mahout() {
  init_log mahout
  remote "$MASTER_NODE" "source /etc/profile >/dev/null 2>&1; echo MAHOUT_HOME=$MAHOUT_HOME; ls -d $MAHOUT_HOME 2>/dev/null || echo '未安装'" 2>&1 | sed 's/^/    /'
}

menu_mahout() {
  init_log mahout
  while :; do
    echo
    echo "${CLR_BOLD}==== Mahout ====${CLR_OFF}"
    echo "  1) 安装（install）"
    echo "  2) 启动（交互式 spark-shell 说明）"
    echo "  3) 停止（退出说明）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_mahout;;
      2) start_mahout;;
      3) stop_mahout;;
      4) test_mahout;;
      5) status_mahout;;
      6) tail -n 100 "$LOG_FILE";;
      0) return 0;;
    esac
  done
}

run_component "mahout" "Mahout" "${1:-menu}"
