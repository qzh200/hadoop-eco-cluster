#!/usr/bin/env bash
# ============================================================
# 03_mysql.sh - 安装 MySQL 8（主节点，Hive 元数据库）
#   创建 hive 库、hive 远程/本地用户，复制 JDBC 驱动
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

MYSQL_CONNECTOR_URL="https://repo1.maven.org/maven2/com/mysql/mysql-connector-j/8.0.33/${MYSQL_CONNECTOR}"
SQL_FILE="$DEPLOY_ROOT/tmp/mysql_init.sql"

install_mysql() {
  init_log mysql
  log "==== 安装 MySQL 8（$MASTER_NODE）===="
  ensure_package "$MYSQL_CONNECTOR" "$MYSQL_CONNECTOR_URL" || return 1

  if ! command -v mysql >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      run_step "apt update" apt-get update -y || true
      DEBIAN_FRONTEND=noninteractive apt-get install -y mysql-server 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
    elif command -v yum >/dev/null 2>&1; then
      yum install -y mysql-server 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
    else
      log_err "未识别包管理器，请手工安装 MySQL 8"
      return 1
    fi
  fi
  log_ok "MySQL 安装完成"

  systemctl enable mysql 2>/dev/null || service mysql enable 2>/dev/null || true
  systemctl restart mysql 2>/dev/null || service mysql restart 2>/dev/null || true

  # 等待 MySQL 就绪
  local i=0
  until mysqladmin ping >/dev/null 2>&1 || mysqladmin -uroot ping >/dev/null 2>&1; do
    sleep 2; i=$((i+2)); [ "$i" -ge 60 ] && { log_err "MySQL 启动超时"; return 1; }
  done
  log_ok "MySQL 服务已启动"

  mkdir -p "$DEPLOY_ROOT/tmp"
  cat > "$SQL_FILE" <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
FLUSH PRIVILEGES;
CREATE DATABASE IF NOT EXISTS ${HIVE_DB_NAME} CHARACTER SET latin1;
CREATE USER IF NOT EXISTS '${HIVE_DB_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${HIVE_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON ${HIVE_DB_NAME}.* TO '${HIVE_DB_USER}'@'%' WITH GRANT OPTION;
CREATE USER IF NOT EXISTS '${HIVE_DB_USER}'@'localhost' IDENTIFIED WITH mysql_native_password BY '${HIVE_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON ${HIVE_DB_NAME}.* TO '${HIVE_DB_USER}'@'localhost' WITH GRANT OPTION;
FLUSH PRIVILEGES;
SQL
  run_step "初始化 Hive 元数据库与用户（root 走 socket 认证）" sudo mysql < "$SQL_FILE" || return 1
  rm -f "$SQL_FILE"

  mkdir -p /opt
  run_step "复制 MySQL JDBC 驱动到 /opt" cp "$SOFTWARE_DIR/$MYSQL_CONNECTOR" /opt/ || return 1
  log_ok "MySQL 部署完成（root 密码: $MYSQL_ROOT_PASSWORD，hive 用户: $HIVE_DB_USER/$HIVE_DB_PASSWORD）"
}

test_mysql() {
  init_log mysql
  log "验证 MySQL 服务与账号："
  local rc=0
  mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT VERSION() AS mysql_version;" 2>&1 | sed 's/^/    /' || { log_err "root 登录失败"; rc=1; }
  mysql -u"$HIVE_DB_USER" -p"$HIVE_DB_PASSWORD" -h127.0.0.1 -e "SHOW DATABASES;" 2>&1 | sed 's/^/    /' || { log_err "hive 用户连接失败"; rc=1; }
  [ "$rc" -eq 0 ] && log_ok "MySQL 测试通过" || log_err "MySQL 测试失败"
  return 0
}

status_mysql() {
  init_log mysql
  systemctl status mysql --no-pager 2>&1 | head -8 | sed 's/^/    /'
  test_mysql
}

start_mysql() {
  init_log mysql
  systemctl start mysql 2>/dev/null || service mysql start 2>/dev/null
  log_ok "MySQL 已启动"
}

stop_mysql() {
  init_log mysql
  systemctl stop mysql 2>/dev/null || service mysql stop 2>/dev/null
  log_ok "MySQL 已停止"
}

menu_mysql() {
  init_log mysql
  while :; do
    echo
    echo "${CLR_BOLD}==== MySQL 8 ====${CLR_OFF}"
    echo "  1) 安装（install）"
    echo "  2) 启动服务（start）"
    echo "  3) 停止服务（stop）"
    echo "  4) 测试（test）"
    echo "  5) 状态（status）"
    echo "  6) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_mysql;;
      2) systemctl start mysql && log_ok "MySQL 已启动";;
      3) systemctl stop mysql && log_ok "MySQL 已停止";;
      4) test_mysql;;
      5) status_mysql;;
      6) tail -n 80 "$LOG_FILE";;
      0) return 0;;
    esac
  done
}

run_component "mysql" "MySQL 8" "${1:-menu}"
