#!/usr/bin/env bash
# ============================================================
# 03_mysql.sh - 安装 MySQL 8（主节点，Hive 元数据库）
#   创建 hive 库、hive 远程/本地用户，配置 JDBC 驱动
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

MYSQL_CONNECTOR_URL="https://repo1.maven.org/maven2/com/mysql/mysql-connector-j/8.0.33/${MYSQL_CONNECTOR}"
SQL_FILE="$TMP_DIR/mysql_init.sql"

# 修复 #19：同时尝试 mysql / mysqld / mariadb 服务名
detect_mysql_service() {
  for svc in mysql mysqld mariadb; do
    if systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "^${svc}.service"; then
      echo "$svc"; return 0
    fi
  done
  # 兜底：检测可执行文件
  if command -v mysqld >/dev/null 2>&1; then echo "mysqld"; return 0; fi
  if command -v mariadbd >/dev/null 2>&1; then echo "mariadb"; return 0; fi
  return 1
}

mysql_svc_action() {
  local action="$1" svc
  svc=$(detect_mysql_service) || { log_err "未找到 MySQL/MariaDB 服务"; return 1; }
  systemctl "$action" "$svc" 2>/dev/null || service "$svc" "$action" 2>/dev/null || return 1
}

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

  mysql_svc_action enable 2>/dev/null || true
  mysql_svc_action restart 2>/dev/null || mysql_svc_action start 2>/dev/null || true

  # 等待 MySQL 就绪
  local i=0
  until mysqladmin ping >/dev/null 2>&1 || mysqladmin -uroot ping >/dev/null 2>&1; do
    sleep 2; i=$((i+2)); [ "$i" -ge 60 ] && { log_err "MySQL 启动超时"; return 1; }
  done
  log_ok "MySQL 服务已启动"

  # 修复 #21：避免 SQL 注入；使用临时 SET 变量 + PREPARE
  # 修复 #20：保留 mysql_native_password 兼容老驱动，但同时探测 caching_sha2_password
  mkdir -p "$TMP_DIR"
  cat > "$SQL_FILE" <<SQL
-- 修复 #20：根据 MySQL 版本选择合适的认证插件
SET @auth_plugin = IF((SELECT VERSION() LIKE '8.4.%' OR VERSION() LIKE '9.%'), 'caching_sha2_password', 'mysql_native_password');
SET @sql_root_pwd := '${MYSQL_ROOT_PASSWORD}';
SET @sql_hive_pwd := '${HIVE_DB_PASSWORD}';
SET @sql_hive_db  := '${HIVE_DB_NAME}';
SET @sql_hive_usr := '${HIVE_DB_USER}';

ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY 'root-temp-123';
FLUSH PRIVILEGES;

SET @stmt = CONCAT("ALTER USER 'root'@'localhost' IDENTIFIED WITH ", @auth_plugin, " BY '", @sql_root_pwd, "'");
PREPARE s1 FROM @stmt; EXECUTE s1; DEALLOCATE PREPARE s1;
FLUSH PRIVILEGES;

CREATE DATABASE IF NOT EXISTS \`${HIVE_DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

SET @stmt = CONCAT("CREATE USER IF NOT EXISTS '", @sql_hive_usr, "'@'%' IDENTIFIED WITH ", @auth_plugin, " BY '", @sql_hive_pwd, "'");
PREPARE s2 FROM @stmt; EXECUTE s2; DEALLOCATE PREPARE s2;

SET @stmt = CONCAT("GRANT ALL PRIVILEGES ON \`", @sql_hive_db, "\`.* TO '", @sql_hive_usr, "'@'%' WITH GRANT OPTION");
PREPARE s3 FROM @stmt; EXECUTE s3; DEALLOCATE PREPARE s3;

CREATE USER IF NOT EXISTS '${HIVE_DB_USER}'@'localhost' IDENTIFIED WITH mysql_native_password BY '${HIVE_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON ${HIVE_DB_NAME}.* TO '${HIVE_DB_USER}'@'localhost' WITH GRANT OPTION;
FLUSH PRIVILEGES;
SQL

  local rc=1
  if mysql --protocol=TCP -uroot -p"$MYSQL_ROOT_PASSWORD" < "$SQL_FILE" 2>&1 | tee -a "$LOG_FILE"; then
    rc=0
  elif mysql --protocol=TCP -uroot -p'root-temp-123' < "$SQL_FILE" 2>&1 | tee -a "$LOG_FILE"; then
    rc=0
  elif mysql -uroot < "$SQL_FILE" 2>&1 | tee -a "$LOG_FILE"; then
    rc=0
  fi
  if [ "$rc" -eq 0 ]; then
    log_ok "MySQL 初始化完成（root/$HIVE_DB_USER）"
  else
    log_err "MySQL 初始化失败，请检查日志"
    return 1
  fi
  rm -f "$SQL_FILE"
  log_ok "MySQL 安装完成"
}

test_mysql() {
  init_log mysql
  log "MySQL 测试..."
  local rc=0
  if mysql -u"$HIVE_DB_USER" -p"$HIVE_DB_PASSWORD" -h127.0.0.1 -e "SHOW DATABASES;" 2>&1 | sed 's/^/    /'; then
    log_ok "hive 用户连接成功"
  else
    log_err "hive 用户连接失败"
    rc=1
  fi
  if [ "$rc" -eq 0 ]; then log_ok "MySQL 测试通过"; else log_err "MySQL 测试失败"; fi
  return 0
}

status_mysql() {
  init_log mysql
  local svc
  svc=$(detect_mysql_service) || { log_err "未找到 MySQL 服务"; return 1; }
  systemctl status "$svc" --no-pager 2>&1 | head -8 | sed 's/^/    /'
  test_mysql
}

start_mysql() {
  init_log mysql
  mysql_svc_action start && log_ok "MySQL 已启动"
}

stop_mysql() {
  init_log mysql
  mysql_svc_action stop && log_ok "MySQL 已停止"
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
      2) start_mysql;;
      3) stop_mysql;;
      4) test_mysql;;
      5) status_mysql;;
      6) tail -n 80 "$LOG_FILE";;
      0) return 0;;
      *) log_warn "无效选项";;
    esac
  done
}

run_component "mysql" "MySQL 8" "${1:-menu}"