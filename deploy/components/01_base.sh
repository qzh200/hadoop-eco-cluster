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

# 通过 IP 直连远端（创建用户、主机名前主机名可能无法解析）
# 优先使用已有的 root / hadooper 免密，其次用交互输入的远程 root/管理员密码 + sshpass 认证
base_ssh() {
  local ip="$1"
  shift
  local cmd="$1" ruser pw_b64
  # 每次尝试的远程输出/错误都追加到日志，便于定位失败原因
  # 1) 已有 root 免密
  if ssh $SSH_OPTS -o BatchMode=yes "root@$ip" "bash -lc \"$cmd\"" 2>>"${LOG_FILE:-/dev/null}"; then
    return 0
  fi
  # 2) 已有 hadooper 免密 + sudo（密码 base64 传输，避免特殊字符）
  if [ -n "${HADOOPER_PASSWORD:-}" ]; then
    pw_b64=$(printf '%s' "$HADOOPER_PASSWORD" | base64 -w0)
    if ssh $SSH_OPTS -o BatchMode=yes "${RUN_USER}@$ip" "printf '%s' '$pw_b64' | base64 -d | sudo -S bash -lc \"$cmd\"" 2>>"${LOG_FILE:-/dev/null}"; then
      return 0
    fi
  fi
  # 3) sshpass 密码认证兜底（终端交互输入的远程 root/管理员账号密码）
  if command -v sshpass >/dev/null 2>&1 && [ -n "${REMOTE_ROOT_PASSWORD:-}" ]; then
    ruser="${REMOTE_ROOT_USER:-root}"
    if [ "$ruser" = "root" ]; then
      sshpass -p "$REMOTE_ROOT_PASSWORD" ssh $SSH_OPTS "root@$ip" "bash -lc \"$cmd\"" 2>>"${LOG_FILE:-/dev/null}" && return 0
    else
      pw_b64=$(printf '%s' "$REMOTE_ROOT_PASSWORD" | base64 -w0)
      sshpass -p "$REMOTE_ROOT_PASSWORD" ssh $SSH_OPTS "${ruser}@$ip" "printf '%s' '$pw_b64' | base64 -d | sudo -S bash -lc \"$cmd\"" 2>>"${LOG_FILE:-/dev/null}" && return 0
    fi
  fi
  # 4) sshpass 兜底：hadooper + sudo（用户已存在、重跑场景）
  if command -v sshpass >/dev/null 2>&1 && [ -n "${HADOOPER_PASSWORD:-}" ]; then
    pw_b64=$(printf '%s' "$HADOOPER_PASSWORD" | base64 -w0)
    sshpass -p "$HADOOPER_PASSWORD" ssh $SSH_OPTS "${RUN_USER}@$ip" "printf '%s' '$pw_b64' | base64 -d | sudo -S bash -lc \"$cmd\"" 2>>"${LOG_FILE:-/dev/null}" && return 0
  fi
  return 1
}

ensure_remote_account() {
  if [ -z "${REMOTE_ROOT_USER:-}" ]; then
    read -rp "请输入远程节点具有 sudo 权限的账号（如 ubuntu，用于首次 SSH 引导）: " REMOTE_ROOT_USER
  fi
  [ -n "$REMOTE_ROOT_USER" ] || { log_err "远程账号不能为空"; return 1; }
  if [ -z "${REMOTE_ROOT_PASSWORD:-}" ]; then
    read -rsp "请输入远程节点 ${REMOTE_ROOT_USER} 账号的密码（三台保持一致）: " REMOTE_ROOT_PASSWORD
    echo
  fi
  [ -n "$REMOTE_ROOT_PASSWORD" ] || { log_err "远程 ${REMOTE_ROOT_USER} 账号密码不能为空"; return 1; }
}

ensure_password() {
  if [ -z "${HADOOPER_PASSWORD:-}" ]; then
    read -rsp "请输入 hadooper 用户密码（三台机器保持一致）: " HADOOPER_PASSWORD
    echo
  fi
  [ -n "$HADOOPER_PASSWORD" ] || { log_err "密码不能为空"; return 1; }
}

# 生成 host 映射（IP 优先；不依赖主机名）
gen_hosts_entries() {
  local i
  for i in "${!NODES[@]}"; do
    printf '%s\t%s\n' "${NODE_IPS[$i]}" "${NODES[$i]}"
  done
}

setup_hosts_local() {
  log "配置本机 /etc/hosts 与主机名..."
  cp -f /etc/hosts "/etc/hosts.bak.$(date +%s)"
  local i
  for i in "${!NODES[@]}"; do
    sed -i "/[[:space:]]${NODES[$i]}\$/d" /etc/hosts
  done
  gen_hosts_entries >> /etc/hosts
  hostnamectl set-hostname "$MASTER_NODE" 2>/dev/null || true
  log_ok "本机 hosts/hostname 配置完成（$(hostname)）"
}

# 修复 #2：用 here doc 传输 entries，避免单引号吞掉本地变量展开
setup_hosts_remote() {
  local i ip node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    local entries
    entries="$(gen_hosts_entries)"
    if base_ssh "$ip" "$(cat <<REMOTE
set -e
cp -f /etc/hosts /etc/hosts.bak.\$(date +%s)
$(for j in "${!NODES[@]}"; do printf 'sed -i "/[[:space:]]%s\$/d" /etc/hosts\n' "${NODES[$j]}"; done)
cat >> /etc/hosts <<'HOSTS_EOF'
${entries}
HOSTS_EOF
hostnamectl set-hostname ${node}
REMOTE
)"; then
      log_ok "[$node] hosts/主机名配置完成"
    else
      log_err "[$node] hosts/主机名配置失败（请手工配置：hostnamectl set-hostname $node）"
    fi
  done
}

# 为 hadooper 配置 NOPASSWD sudo，后续组件脚本里的 sudo（分发/写 profile/启停服务）无需再输密码
setup_nopasswd_sudo() {
  local host="$1"
  local rule="${RUN_USER} ALL=(ALL) NOPASSWD: ALL"
  local sudoers_file="/etc/sudoers.d/${RUN_USER}"
  log "[$host] 配置 ${RUN_USER} NOPASSWD sudo..."
  if [ -f "$sudoers_file" ] && grep -qF "$rule" "$sudoers_file" 2>/dev/null; then
    log_ok "[$host] NOPASSWD sudo 已存在，跳过"
    return 0
  fi
  printf '%s\n' "$rule" > "$sudoers_file"
  chmod 440 "$sudoers_file"
  if visudo -c >/dev/null 2>&1; then
    log_ok "[$host] NOPASSWD sudo 配置完成"
  else
    log_err "[$host] visudo 校验失败，请检查 /etc/sudoers.d/${RUN_USER}"
    return 1
  fi
}

create_user_remote() {
  local i ip node
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    if [ "$node" = "$MASTER_NODE" ]; then
      id "$RUN_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$RUN_USER"
      printf '%s:%s\n' "$RUN_USER" "$HADOOPER_PASSWORD" | chpasswd || { log_err "[$MASTER_NODE] 设置 ${RUN_USER} 密码失败"; return 1; }
      usermod -aG sudo "$RUN_USER"
      setup_nopasswd_sudo "$MASTER_NODE" || return 1
      mkdir -p "$DATA_DIR" "$INSTALL_DIR" "$SOFTWARE_DIR"
      chown -R "$RUN_USER":"$RUN_GROUP" "$DATA_DIR" "$INSTALL_DIR" "$SOFTWARE_DIR"
      log_ok "[$MASTER_NODE] 用户/目录创建完成"
    else
      local cmd line_b64
      line_b64=$(printf '%s:%s\n' "$RUN_USER" "$HADOOPER_PASSWORD" | base64 -w0)
      cmd=$(cat <<REMOTE
set -e
id ${RUN_USER} >/dev/null 2>&1 || useradd -m -s /bin/bash ${RUN_USER}
printf '%s' '${line_b64}' | base64 -d | chpasswd
usermod -aG sudo ${RUN_USER}
printf '%s\n' '${RUN_USER} ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/${RUN_USER}
chmod 440 /etc/sudoers.d/${RUN_USER}
visudo -c
mkdir -p ${DATA_DIR} ${INSTALL_DIR} ${SOFTWARE_DIR}
chown -R ${RUN_USER}:${RUN_GROUP} ${DATA_DIR} ${INSTALL_DIR} ${SOFTWARE_DIR}
REMOTE
)
      if base_ssh "$ip" "$cmd"; then
        log_ok "[$node] 用户/目录创建完成"
      else
        log_err "[$node] 用户创建失败，请手工执行: useradd -m -s /bin/bash ${RUN_USER}"
      fi
    fi
  done
}

setup_ssh_keys() {
  log "配置 SSH 免密登录..."
  mkdir -p "/home/${RUN_USER}/.ssh"
  chown "${RUN_USER}:${RUN_GROUP}" "/home/${RUN_USER}/.ssh"
  chmod 700 "/home/${RUN_USER}/.ssh"
  [ -f "/home/${RUN_USER}/.ssh/id_rsa" ] || su - "$RUN_USER" -c "ssh-keygen -t rsa -N '' -f /home/${RUN_USER}/.ssh/id_rsa -q" >/dev/null 2>&1 || true

  local master_pub all_keys=""
  master_pub=$(cat "/home/${RUN_USER}/.ssh/id_rsa.pub")
  all_keys="$master_pub"

  # 收集各节点公钥
  local i ip node pub
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    keygen_cmd="mkdir -p /home/${RUN_USER}/.ssh; chmod 700 /home/${RUN_USER}/.ssh; [ -f /home/${RUN_USER}/.ssh/id_rsa ] || ssh-keygen -t rsa -N '' -f /home/${RUN_USER}/.ssh/id_rsa -q; cat /home/${RUN_USER}/.ssh/id_rsa.pub"
    keygen_b64=$(printf '%s' "$keygen_cmd" | base64 -w0)
    pub=$(base_ssh "$ip" "printf '%s' '$keygen_b64' | base64 -d | su - ${RUN_USER} -c 'bash -s'")
    if [ -n "$pub" ]; then
      all_keys="$all_keys
$pub"
    else
      log_warn "[$node] 公钥获取失败"
    fi
  done

  printf '%s\n' "$all_keys" > "/home/${RUN_USER}/.ssh/authorized_keys"
  chown "${RUN_USER}:${RUN_GROUP}" "/home/${RUN_USER}/.ssh/authorized_keys"
  chmod 600 "/home/${RUN_USER}/.ssh/authorized_keys"
  log_ok "[$MASTER_NODE] authorized_keys 已生成"

  local ak_b64
  ak_b64=$(printf '%s\n' "$all_keys" | base64 -w0)
  for i in "${!NODES[@]}"; do
    node="${NODES[$i]}"
    ip="${NODE_IPS[$i]}"
    [ "$node" = "$MASTER_NODE" ] && continue
    if base_ssh "$ip" "mkdir -p /home/${RUN_USER}/.ssh && echo '$ak_b64' | base64 -d > /tmp/authorized_keys_all && install -o ${RUN_USER} -g ${RUN_GROUP} -m 600 /tmp/authorized_keys_all /home/${RUN_USER}/.ssh/authorized_keys && chmod 700 /home/${RUN_USER}/.ssh && rm -f /tmp/authorized_keys_all"; then
      log_ok "[$node] authorized_keys 下发完成"
    else
      log_err "[$node] 免密配置失败，请手工执行: ssh-copy-id $node"
    fi
  done
}

# 修复 #18：同时尝试关闭 ufw 和 firewalld
setup_firewall() {
  log "关闭防火墙..."
  systemctl stop ufw 2>/dev/null; systemctl disable ufw 2>/dev/null
  systemctl stop firewalld 2>/dev/null; systemctl disable firewalld 2>/dev/null
  log_ok "[$MASTER_NODE] 防火墙已关闭"
  local i ip
  for i in "${!NODES[@]}"; do
    [ "${NODES[$i]}" = "$MASTER_NODE" ] && continue
    base_ssh "${NODE_IPS[$i]}" "systemctl stop ufw 2>/dev/null; systemctl disable ufw 2>/dev/null; systemctl stop firewalld 2>/dev/null; systemctl disable firewalld 2>/dev/null; echo ok" >/dev/null 2>&1 \
      && log_ok "[${NODES[$i]}] 防火墙已关闭" || log_warn "[${NODES[$i]}] 防火墙关闭失败（可忽略，或手工 systemctl disable ufw）"
  done
}

setup_limits() {
  log "调整资源限制（limits.conf）..."
  local block
  block="# Hadoop 集群资源限制
* soft nofile 65536
* hard nofile 65536
* soft nproc 65536
* hard nproc 65536"
  grep -qF "Hadoop 集群资源限制" /etc/security/limits.conf 2>/dev/null || printf '%s\n' "$block" >> /etc/security/limits.conf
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
  ensure_remote_account || return 1
  ensure_password || return 1
  install_tools
  setup_hosts_local
  setup_hosts_remote
  create_user_remote
  setup_ssh_keys
  setup_firewall
  setup_limits
  log_ok "基础环境配置完成。若主机名有变化，请重启三台服务器后继续部署"
  log_warn "提示：后续脚本均以 ${RUN_USER} 用户通过 SSH 免密执行"
}

# 修复 #25：不再依赖 ping（内网常禁 ICMP），仅以 SSH + 用户/目录验证
test_base() {
  init_log base
  log "基础环境测试..."
  local rc=0
  for node in "${NODES[@]}"; do
    if test_ssh "$node"; then
      log_ok "[$node] SSH 免密连通"
    else
      log_err "[$node] SSH 免密不通"
      rc=1
    fi
    if remote "$node" "id ${RUN_USER} >/dev/null 2>&1 && ls -d ${INSTALL_DIR} ${SOFTWARE_DIR} ${DATA_DIR}" 2>/dev/null | sed 's/^/    /'; then
      :
    else
      log_err "[$node] 用户/目录检查失败"
      rc=1
    fi
  done
  if [ "$rc" -eq 0 ]; then
    log_ok "基础环境测试通过"
  else
    log_warn "基础环境存在异常，请检查上方输出"
  fi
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
      *) log_warn "无效选项";;
    esac
  done
}

run_component "base" "基础环境" "${1:-menu}"
