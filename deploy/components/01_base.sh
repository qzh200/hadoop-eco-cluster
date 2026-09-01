#!/usr/bin/env bash
# ============================================================
# 01_base.sh - 集群基础环境
#   1. 配置 /etc/hosts 与主机名
#   2. 创建 hadooper 用户并授权
#   3. 创建 /export/{data,servers,software} 目录
#   4. 安装基础工具（ssh/wget/net-tools/sshpass）
#   5. 配置 SSH 免密登录
#   6. 关闭防火墙、调整资源限制
# 注意：修改主机名后建议重启一次再继续后续部署
# ============================================================
DEPLOY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$DEPLOY_ROOT/lib/common.sh"
load_config

PKG_TOOLS="wget curl tar vim net-tools openssh-server sshpass"

# 非 root 时自动提权重跑
if [ "$(id -u)" -ne 0 ]; then
  echo "基础环境配置需要 root 权限，自动使用 sudo 重跑..."
  exec sudo bash "$0" "$@"
fi

# 通过 IP 直连远端（创建用户/主机名前主机名可能无法解析）
base_ssh() {
  local ip="$1"
  shift
  local cmd="$1"
  if command -v sshpass >/dev/null 2>&1 && [ -n "$HADOOPER_PASSWORD" ]; then
    sshpass -p "$HADOOPER_PASSWORD" ssh $SSH_OPTS "root@$ip" "bash -lc \"$cmd\"" 2>/dev/null && return 0
    sshpass -p "$HADOOPER_PASSWORD" ssh $SSH_OPTS "${RUN_USER}@$ip" "echo '$HADOOPER_PASSWORD' | sudo -S bash -lc \"$cmd\"" 2>/dev/null && return 0
  fi
  return 1
}

ensure_password() {
  if [ -z "$HADOOPER_PASSWORD" ]; then
    read -rsp "请输入 hadooper 用户密码（三台机器保持一致）: " HADOOPER_PASSWORD
    echo
  fi
  [ -n "$HADOOPER_PASSWORD" ] || { log_err "密码不能为空"; return 1; }
}

gen_hosts_entries() {
  local i
  for i in "${!NODES[@]}"; do
    printf '%s %s\n' "${NODE_IPS[$i]}" "${NODES[$i]}"
  done
}

setup_hosts_local() {
  log "配置本机 /etc/hosts 与主机名..."
  cp -f /etc/hosts "/etc/hosts.bak.$(date +%s)"
  local i entry
  for i in "${!NODES[@]}"; do
    sed -i "/${NODES[$i]}[[:space:]]/d" /etc/hosts
  done
  gen_hosts_entries >> /etc/hosts
  hostnamectl set-hostname "$MASTER_NODE" 2>/dev/null || true
  log_ok "本机 hosts/hostname 配置完成（$(hostname)）"
}

setup_hosts_remote() {
  local i ip node cmd
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    cmd="cp -f /etc/hosts /etc/hosts.bak.$(date +%s)"
    for j in "${!NODES[@]}"; do
      cmd="$cmd; sed -i '/${NODES[$j]}[[:space:]]/d' /etc/hosts"
    done
    local entries
    entries=$(gen_hosts_entries)
    cmd="$cmd; printf '%b' '$entries' >> /etc/hosts; hostnamectl set-hostname $node"
    if base_ssh "$ip" "$cmd"; then
      log_ok "[$node] hosts/主机名配置完成"
    else
      log_err "[$node] hosts/主机名配置失败（请手工配置：hostnamectl set-hostname $node）"
    fi
  done
}

create_user_remote() {
  local i ip node cmd
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    cmd="id ${RUN_USER} >/dev/null 2>&1 || useradd -m -s /bin/bash ${RUN_USER}; echo '${HADOOPER_PASSWORD}' | chpasswd; usermod -aG sudo ${RUN_USER}; mkdir -p ${DATA_DIR} ${INSTALL_DIR} ${SOFTWARE_DIR}; chown -R ${RUN_USER}:${RUN_GROUP} ${DATA_DIR} ${INSTALL_DIR} ${SOFTWARE_DIR}"
    if [ "$node" = "$MASTER_NODE" ]; then
      id "$RUN_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$RUN_USER"
      echo "$HADOOPER_PASSWORD" | chpasswd
      usermod -aG sudo "$RUN_USER"
      mkdir -p "$DATA_DIR" "$INSTALL_DIR" "$SOFTWARE_DIR"
      chown -R "$RUN_USER":"$RUN_GROUP" "$DATA_DIR" "$INSTALL_DIR" "$SOFTWARE_DIR"
      log_ok "[$MASTER_NODE] 用户/目录创建完成"
    elif base_ssh "$ip" "$cmd"; then
      log_ok "[$node] 用户/目录创建完成"
    else
      log_err "[$node] 用户创建失败，请手工执行: useradd -m -s /bin/bash ${RUN_USER} && echo '密码' | chpasswd && usermod -aG sudo ${RUN_USER}"
    fi
  done
}

setup_ssh_keys() {
  log "配置 SSH 免密登录..."
  mkdir -p "/home/${RUN_USER}/.ssh"
  chown "${RUN_USER}:${RUN_GROUP}" "/home/${RUN_USER}/.ssh"
  chmod 700 "/home/${RUN_USER}/.ssh"
  [ -f "/home/${RUN_USER}/.ssh/id_rsa" ] || su - "$RUN_USER" -c "ssh-keygen -t rsa -N '' -f /home/${RUN_USER}/.ssh/id_rsa -q" >/dev/null 2>&1 || true

  local all_keys master_pub
  master_pub=$(cat "/home/${RUN_USER}/.ssh/id_rsa.pub")
  all_keys="$master_pub"

  # 收集各节点公钥
  local i ip node pub
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    pub=$(base_ssh "$ip" "su - ${RUN_USER} -c 'mkdir -p /home/${RUN_USER}/.ssh; chmod 700 /home/${RUN_USER}/.ssh; [ -f /home/${RUN_USER}/.ssh/id_rsa ] || ssh-keygen -t rsa -N \"\" -f /home/${RUN_USER}/.ssh/id_rsa -q; cat /home/${RUN_USER}/.ssh/id_rsa.pub'" 2>/dev/null)
    [ -n "$pub" ] && all_keys="$all_keys
$pub" || log_warn "[$node] 公钥获取失败"
  done

  # 写入各节点 authorized_keys
  printf '%s\n' "$all_keys" > "/home/${RUN_USER}/.ssh/authorized_keys"
  chown "${RUN_USER}:${RUN_GROUP}" "/home/${RUN_USER}/.ssh/authorized_keys"
  chmod 600 "/home/${RUN_USER}/.ssh/authorized_keys"
  log_ok "[$MASTER_NODE] authorized_keys 已生成"

  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    local ak_tmp="$DEPLOY_ROOT/tmp/authorized_keys_$$"
    printf '%s\n' "$all_keys" > "$ak_tmp"
    if command -v sshpass >/dev/null 2>&1 && [ -n "$HADOOPER_PASSWORD" ] && sshpass -p "$HADOOPER_PASSWORD" scp $SSH_OPTS "$ak_tmp" "root@$ip:/tmp/authorized_keys_all" 2>/dev/null; then
      base_ssh "$ip" "mkdir -p /home/${RUN_USER}/.ssh; install -o ${RUN_USER} -g ${RUN_GROUP} -m 600 /tmp/authorized_keys_all /home/${RUN_USER}/.ssh/authorized_keys; chmod 700 /home/${RUN_USER}/.ssh" >/dev/null 2>&1
      log_ok "[$node] authorized_keys 下发完成"
    else
      log_err "[$node] 免密配置失败，请手工执行: ssh-copy-id $node"
    fi
    rm -f "$ak_tmp"
  done
}

setup_firewall() {
  log "关闭防火墙..."
  systemctl stop ufw 2>/dev/null; systemctl disable ufw 2>/dev/null
  log_ok "[$MASTER_NODE] ufw 已关闭"
  local i ip
  for i in "${!NODES[@]}"; do
    [ "${NODES[$i]}" = "$MASTER_NODE" ] && continue
    base_ssh "${NODE_IPS[$i]}" "systemctl stop ufw 2>/dev/null; systemctl disable ufw 2>/dev/null; echo ok" >/dev/null 2>&1 \
      && log_ok "[${NODES[$i]}] ufw 已关闭" || log_warn "[${NODES[$i]}] 防火墙关闭失败（可忽略，或手工 systemctl disable ufw）"
  done
}

setup_limits() {
  log "调整资源限制（limits.conf）..."
  local block="# Hadoop 集群资源限制
* soft nofile 65536
* hard nofile 65536
* soft nproc 65536
* hard nproc 65536"
  grep -q "Hadoop 集群资源限制" /etc/security/limits.conf 2>/dev/null || printf '%s\n' "$block" >> /etc/security/limits.conf
  log_ok "[$MASTER_NODE] limits.conf 已更新"
  local i ip
  for i in "${!NODES[@]}"; do
    [ "${NODES[$i]}" = "$MASTER_NODE" ] && continue
    base_ssh "${NODE_IPS[$i]}" "grep -q 'Hadoop 集群资源限制' /etc/security/limits.conf 2>/dev/null || printf '%s\n' '$block' >> /etc/security/limits.conf" >/dev/null 2>&1 \
      && log_ok "[${NODES[$i]}] limits.conf 已更新" || log_warn "[${NODES[$i]}] limits.conf 更新失败"
  done
}

install_tools() {
  log "安装基础工具..."
  if command -v apt-get >/dev/null 2>&1; then
    run_step "apt update" apt-get update -y
    DEBIAN_FRONTEND=noninteractive apt-get install -y $PKG_TOOLS 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  elif command -v yum >/dev/null 2>&1; then
    yum install -y wget curl tar vim net-tools openssh-server sshpass 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  fi
  log_ok "基础工具安装完成"
}

install_base() {
  init_log base
  log "==== 开始配置集群基础环境 ===="
  ensure_password || return 1
  install_tools
  setup_hosts_local
  setup_hosts_remote
  create_user_remote
  setup_ssh_keys
  setup_firewall
  setup_limits
  log_ok "基础环境配置完成。若主机名有变化，请重启三台服务器后再继续部署"
  log_warn "提示：后续脚本均以 ${RUN_USER} 用户通过 SSH 免密执行"
}

test_base() {
  init_log base
  log "基础环境测试："
  local rc=0
  for node in "${NODES[@]}"; do
    if ssh $SSH_OPTS -o BatchMode=yes "$node" "echo ok" >/dev/null 2>&1; then
      log_ok "[$node] SSH 免密连通"
    else
      log_err "[$node] SSH 免密不通"
      rc=1
    fi
    remote "$node" "id ${RUN_USER} >/dev/null 2>&1 && echo '用户 $RUN_USER 存在' && ls -d ${INSTALL_DIR} ${SOFTWARE_DIR} ${DATA_DIR}" 2>/dev/null | sed 's/^/    /' \
      || { log_err "[$node] 用户/目录检查失败"; rc=1; }
  done
  for node in "${NODES[@]}"; do
    ping -c 1 -W 2 "$node" >/dev/null 2>&1 && log_ok "[$node] ping 通" || { log_warn "[$node] ping 不通"; rc=1; }
  done
  [ "$rc" -eq 0 ] && log_ok "基础环境测试通过" || log_warn "基础环境存在异常，请检查上述输出"
  return 0
}

status_base() { test_base; }

start_base() {
  init_log base
  log "基础环境无守护进程，无需启动"
}

stop_base() {
  init_log base
  log "基础环境无守护进程，无需停止"
}

menu_base() {
  init_log base
  while :; do
    echo
    echo "${CLR_BOLD}==== 基础环境（用户/主机名/目录/免密/防火墙）====${CLR_OFF}"
    echo "  1) 配置基础环境（install）"
    echo "  2) 测试基础环境（test）"
    echo "  3) 查看日志（log）"
    echo "  0) 返回上级菜单"
    c=$(read_choice)
    case "$c" in
      1) install_base;;
      2) test_base;;
      3) tail -n 80 "$LOG_FILE";;
      0) return 0;;
    esac
  done
}

run_component "base" "基础环境" "${1:-menu}"
