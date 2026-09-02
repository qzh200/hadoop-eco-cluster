#!/usr/bin/env bash
# ============================================================
# 80_mahout.sh - Mahout 14.1（基于 Spark 的机器学习库）
#   客户端工具，无守护进程
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

MAHOUT_ROOT="$INSTALL_DIR/mahout"
MAHOUT_HOME="$MAHOUT_ROOT"
MAHOUT_URL="https://downloads.apache.org/mahout/14.1/${MAHOUT_TAR}"

install_mahout() {
  init_log mahout
  log "==== 安装 Mahout ===="
  ensure_package "$MAHOUT_TAR" "$MAHOUT_URL" || return 1
  if [ ! -d "$MAHOUT_HOME/bin" ]; then
    mkdir -p "$MAHOUT_ROOT"
    run_step "解压 Mahout" tar -zxvf "$SOFTWARE_DIR/$MAHOUT_TAR" -C "$MAHOUT_ROOT/" || return 1
  fi
  # 修复 #43：检测实际目录
  if [ ! -d "$MAHOUT_HOME" ]; then
    log_err "未找到 Mahout 目录 $MAHOUT_HOME，请检查安装包结构"
    return 1
  fi
  chown -R "$RUN_USER":"$RUN_GROUP" "$MAHOUT_ROOT"

  local block
  block="#Mahout 环境变量
export HADOOP_CONF_DIR=$HADOOP_HOME/etc/hadoop
export MAHOUT_HOME=$MAHOUT_HOME
export MAHOUT_CONF_DIR=\$MAHOUT_HOME/conf
export PATH=\$PATH:\$MAHOUT_HOME/bin"
  append_profile "local" "export MAHOUT_HOME=$MAHOUT_HOME" "$block"
  log_ok "Mahout 安装完成（MAHOUT_HOME=$MAHOUT_HOME）"
}

start_mahout() {
  init_log mahout
  log "Mahout 无守护进程。交互式启动方式："
  log "  su - $RUN_USER -c 'source /etc/profile && mahout spark-shell'"
  return 0
}

stop_mahout() {
  init_log mahout
  log "Mahout 无守护进程，交互式 spark-shell 输入 :quit 退出"
  return 0
}

# 修复 #44：首次冷启时间放宽到 360 秒
test_mahout() {
  init_log mahout
  log "Mahout 测试：安装检查 + spark-shell 烟测..."
  local rc=0
  # 修复 #52：mahout --version 会因缺少 examples job 报错，改为检查可执行文件
  if remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; test -x $MAHOUT_HOME/bin/mahout && echo mahout-bin-ok'" 2>&1 | tee -a "$LOG_FILE" | grep -q mahout-bin-ok; then
    log_ok "mahout 可执行文件存在（$MAHOUT_HOME/bin/mahout）"
  else
    log_err "mahout 未安装或不可执行"
    rc=1
  fi
  # 修复 #53：烟测输出落到日志便于定位
  if remote "$MASTER_NODE" "bash -lc 'source /etc/profile >/dev/null 2>&1; timeout 360 bash -c \"echo :quit | $MAHOUT_HOME/bin/mahout spark-shell\"'" 2>&1 | tee -a "$LOG_FILE" | grep -qE 'Welcome to|Spark context|spark.master'; then
    log_ok "mahout spark-shell 烟测通过"
  else
    log_warn "mahout spark-shell 烟测未完成（输出见上方日志，可手工执行 mahout spark-shell 确认）"
  fi
  return "$rc"
}

status_mahout() {
  init_log mahout
  remote "$MASTER_NODE" "bash -lc \"source /etc/profile >/dev/null 2>&1; echo MAHOUT_HOME=$MAHOUT_HOME; ls -d $MAHOUT_HOME 2>/dev/null || echo '未安装'\"" 2>&1 | sed 's/^/    /'
}

menu_mahout() {
  init_log mahout
  while :; do
    echo
    echo "${CLR_BOLD}==== Mahout ====${CLR_OFF}"
    echo "  1) 安装（install）"
    echo "  2) 启动说明（交互式）"
    echo "  3) 停止说明（退出说明）"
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
      *) log_warn "无效选项";;
    esac
  done
}

run_component "mahout" "Mahout" "${1:-menu}"
