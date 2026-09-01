#!/usr/bin/env bash
# ============================================================
# 02_jdk.sh - 安装 JDK 8 并分发到所有节点
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

JDK_DIR="$INSTALL_DIR/jdk"
JDK_SRC_DIR="$INSTALL_DIR/jdk1.8.0_181"
JDK_URL="https://repo.huaweicloud.com/java/jdk/8u181-b13/${JDK_TAR}"

install_jdk() {
  init_log jdk
  log "==== 安装 JDK 8 ===="
  ensure_package "$JDK_TAR" "$JDK_URL" || return 1

  if [ ! -d "$JDK_DIR" ]; then
    run_step "解压 JDK" tar -zxvf "$SOFTWARE_DIR/$JDK_TAR" -C "$INSTALL_DIR/" || return 1
    if [ ! -d "$JDK_SRC_DIR" ]; then
      log_err "解压目录不存在: $JDK_SRC_DIR，请检查安装包"
      return 1
    fi
    mv "$JDK_SRC_DIR" "$JDK_DIR"
  fi
  chown -R "$RUN_USER":"$RUN_GROUP" "$JDK_DIR"
  chmod -R 755 "$JDK_DIR"
  log_ok "[$MASTER_NODE] JDK 目录就绪: $JDK_DIR"

  local block
  block=$'#JDK环境变量\nexport JAVA_HOME='"$JDK_DIR"$'\nexport PATH=$PATH:$JAVA_HOME/bin\nexport CLASSPATH=.:$JAVA_HOME/lib/dt.jar:$JAVA_HOME/lib/tools.jar'
  append_profile "local" "export JAVA_HOME=$JDK_DIR" "$block"

  local node
  for node in "${NODES[@]}"; do
    [ "$node" = "$MASTER_NODE" ] && continue
    distribute_dir "$node" "$JDK_DIR" "$JDK_DIR" || return 1
    append_profile "$node" "export JAVA_HOME=$JDK_DIR" "$block"
  done
  log_ok "JDK 安装完成"
}

test_jdk() {
  init_log jdk
  log "验证各节点 java -version："
  local rc=0
  for node in "${NODES[@]}"; do
    out=$(remote "$node" "source /etc/profile >/dev/null 2>&1; java -version 2>&1 | head -1") || rc=1
    log_ok "[$node] $out"
  done
  [ "$rc" -eq 0 ] && log_ok "JDK 测试通过" || log_err "JDK 测试失败"
  return "$rc"
}

status_jdk() { test_jdk; }

start_jdk() {
  init_log jdk
  log "JDK 无独立守护进程，环境变量已写入 /etc/profile"
}

stop_jdk() {
  init_log jdk
  log "JDK 无独立守护进程，无需停止"
}

menu_jdk() {
  init_log jdk
  while :; do
    echo
    echo "${CLR_BOLD}==== JDK 8 ====${CLR_OFF}"
    echo "  1) 安装并分发（install）"
    echo "  2) 启动（无守护进程，提示）"
    echo "  3) 测试（test）"
    echo "  4) 状态（status）"
    echo "  5) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_jdk;;
      2) log "JDK 无独立守护进程，环境变量已写入 /etc/profile";;
      3) test_jdk;;
      4) status_jdk;;
      5) tail -n 80 "$LOG_FILE";;
      0) return 0;;
    esac
  done
}

run_component "jdk" "JDK 8" "${1:-menu}"
