#!/bin/bash
# ==============================================================================
# Nexus-Flux · 节点被控端一键安装与管理脚本 (v1.2.0)
# 特性：预编译极速 Node 运行时安装 + 多源超时回退 + 零卡顿服务切换 + 实时进度显示
# ==============================================================================

set -e
export LANG=en_US.UTF-8
export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive

AGENT_DIR="/opt/nexus-agent"
SERVER_ADDR=""
SECRET=""
UPDATE_ONLY=0
NODE_VER="v20.18.3"
START_TS=$(date +%s)

while getopts "a:s:m:u" opt; do
  case $opt in
    a) SERVER_ADDR="$OPTARG" ;;
    s) SECRET="$OPTARG" ;;
    u) UPDATE_ONLY=1 ;;
    *) ;;
  esac
done

log_step() {
  local now
  now=$(date +%s)
  local elapsed=$((now - START_TS))
  echo -e "[+${elapsed}s] $1"
}

detect_arch() {
  local m
  m=$(uname -m)
  case "$m" in
    x86_64|amd64) echo "x64" ;;
    aarch64|arm64) echo "arm64" ;;
    armv7l|armv7) echo "armv7l" ;;
    *) echo "" ;;
  esac
}

# 极速安装 Node.js (>=18)：优先下载官方/国内镜像预编译二进制并仅解压 bin/node，5~15秒完成，彻底告别 apt/nodesource 卡死
ensure_latest_node_runtime() {
  export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
  local need_install=0
  if ! command -v node &>/dev/null; then
    need_install=1
  else
    local major_ver
    major_ver=$(node -v 2>/dev/null | sed 's/^v//' | cut -d'.' -f1)
    if [[ -z "$major_ver" || "$major_ver" -lt 18 ]]; then
      need_install=1
    fi
  fi

  if [[ "$need_install" -eq 0 ]]; then
    log_step "✅ 检测到已安装 Node.js $(node -v 2>/dev/null)，跳过运行时安装"
    return 0
  fi

  log_step "📦 [1/4] 正在极速部署 Node.js LTS 运行时 (自动优选最快下载源)..."

  # 1) 优先：直接下载预编译二进制压缩包并仅提取 bin/node 单文件（跳过数万个 npm 小文件，节省 90% 时间与磁盘）
  local arch
  arch=$(detect_arch)
  local is_musl=0
  if [ -f /etc/alpine-release ] || (command -v ldd &>/dev/null && ldd --version 2>&1 | grep -qi musl); then
    is_musl=1
  fi

  if [[ -n "$arch" && "$is_musl" -eq 0 ]] && command -v tar &>/dev/null; then
    local ext="tar.gz"
    local tar_flag="-xzf"
    if command -v xz &>/dev/null; then
      ext="tar.xz"
      tar_flag="-xJf"
    fi
    local pkg_name="node-${NODE_VER}-linux-${arch}.${ext}"
    local tmp_dir="/tmp/nexus_node_$$"
    mkdir -p "$tmp_dir"
    local urls=(
      "https://nodejs.org/dist/${NODE_VER}/${pkg_name}"
      "https://npmmirror.com/mirrors/node/${NODE_VER}/${pkg_name}"
      "https://mirrors.tuna.tsinghua.edu.cn/nodejs-release/${NODE_VER}/${pkg_name}"
    )

    local downloaded=0
    for u in "${urls[@]}"; do
      log_step "   ⬇️ 尝试下载预编译运行时: ${u}"
      if curl -fL --connect-timeout 6 --max-time 60 --retry 1 -o "${tmp_dir}/${pkg_name}" "$u" 2>/dev/null; then
        if [[ -s "${tmp_dir}/${pkg_name}" ]]; then
          downloaded=1
          break
        fi
      fi
      rm -f "${tmp_dir}/${pkg_name}"
    done

    if [[ "$downloaded" -eq 1 ]]; then
      log_step "   📂 正在提取精简 Node 核心二进制..."
      if tar "$tar_flag" "${tmp_dir}/${pkg_name}" -C "$tmp_dir" --wildcards --strip-components=2 '*/bin/node' 2>/dev/null || \
         tar "$tar_flag" "${tmp_dir}/${pkg_name}" -C "$tmp_dir" --strip-components=2 "node-${NODE_VER}-linux-${arch}/bin/node" 2>/dev/null; then
        if [[ -f "${tmp_dir}/node" ]]; then
          chmod +x "${tmp_dir}/node"
          if "${tmp_dir}/node" -v >/dev/null 2>&1; then
            mv -f "${tmp_dir}/node" /usr/local/bin/node
            ln -sf /usr/local/bin/node /usr/bin/node 2>/dev/null || true
            rm -rf "$tmp_dir"
            log_step "✅ Node.js $(/usr/local/bin/node -v) 极速部署完成！"
            return 0
          else
            log_step "   ⚠️ 预编译二进制与当前系统 glibc 不兼容，自动切换系统包管理器安装..."
          fi
        fi
      fi
    fi
    rm -rf "$tmp_dir"
  fi

  # 2) 回退：Alpine / 老旧 glibc 系统使用包管理器（带超时保护与明确进度输出）
  log_step "   📦 正在通过系统包管理器安装 Node.js..."
  if [ -f /etc/alpine-release ]; then
    apk add --no-cache nodejs curl ca-certificates || true
  elif [ -f /etc/debian_version ]; then
    apt-get update -y -o Acquire::http::Timeout=10 -o Acquire::https::Timeout=10 || true
    apt-get install -y --no-install-recommends curl ca-certificates gnupg || true
    if curl -fsSL --connect-timeout 8 --max-time 30 https://deb.nodesource.com/setup_20.x | bash -; then
      apt-get install -y --no-install-recommends nodejs || true
    else
      apt-get install -y --no-install-recommends nodejs || true
    fi
  elif [ -f /etc/redhat-release ]; then
    if curl -fsSL --connect-timeout 8 --max-time 30 https://rpm.nodesource.com/setup_20.x | bash -; then
      yum install -y nodejs curl ca-certificates || dnf install -y nodejs curl ca-certificates || true
    else
      yum install -y nodejs curl ca-certificates || dnf install -y nodejs curl ca-certificates || true
    fi
  fi

  if ! command -v node &>/dev/null; then
    echo "❌ Node.js 运行时安装失败，请检查服务器网络连通性后重试。"
    exit 1
  fi
  log_step "✅ Node.js $(node -v 2>/dev/null) 就绪"
}

stop_existing_services() {
  mkdir -p "$AGENT_DIR"
  # 无损继承旧版 /etc/gost/gost.json 转发规则，确保切换期间及切换后规则不丢失
  if [[ -f "/etc/gost/gost.json" && ! -s "$AGENT_DIR/gost.json" ]]; then
    cp -f "/etc/gost/gost.json" "$AGENT_DIR/gost.json" 2>/dev/null || true
  fi

  # 带 6 秒超时快速停止旧服务，杜绝 systemd 默认 90 秒卡死等待
  if command -v systemctl &>/dev/null && [[ -d /run/systemd/system ]]; then
    if systemctl is-active --quiet nexus-agent 2>/dev/null; then
      timeout 6 systemctl stop nexus-agent 2>/dev/null || true
    fi
    if systemctl list-unit-files 2>/dev/null | grep -Fq "gost.service"; then
      timeout 6 systemctl stop gost 2>/dev/null || true
      systemctl disable gost 2>/dev/null || true
      rm -f /etc/systemd/system/gost.service 2>/dev/null || true
    fi
  fi
  pkill -TERM -f "$AGENT_DIR/nexus-agent.js" 2>/dev/null || true
  pkill -9 -x gost 2>/dev/null || true
}

download_agent_script() {
  local clean_addr="$1"
  local out_file="$2"
  local tmp_file="${out_file}.dl"
  rm -f "$tmp_file"

  local sources=(
    "http://${clean_addr}/agent/nexus-flux-agent.js"
    "https://${clean_addr}/agent/nexus-flux-agent.js"
    "https://raw.githubusercontent.com/mor2026-28/Nexus-flux/main/agent/nexus-flux-agent.js"
  )

  for src in "${sources[@]}"; do
    if curl -fsSL --connect-timeout 6 --max-time 20 --retry 1 "$src" -o "$tmp_file" 2>/dev/null; then
      if [[ -s "$tmp_file" ]] && grep -q "AGENT_VERSION" "$tmp_file" 2>/dev/null; then
        mv -f "$tmp_file" "$out_file"
        chmod +x "$out_file"
        return 0
      fi
    fi
    rm -f "$tmp_file"
  done

  echo "❌ 下载节点服务程序失败，请检查主控地址 (${clean_addr}) 是否可达。"
  exit 1
}

install_agent() {
  if [[ -z "$SERVER_ADDR" ]]; then
    read -p "请输入服务器通信地址 (如 example.com:6366): " SERVER_ADDR
  fi
  if [[ -z "$SECRET" ]]; then
    read -p "请输入节点通信密钥: " SECRET
  fi
  if [[ -z "$SERVER_ADDR" || -z "$SECRET" ]]; then
    echo "❌ 参数不完整，操作已取消。"
    exit 1
  fi

  ensure_latest_node_runtime
  log_step "🛑 [2/4] 正在清理旧版进程并准备配置目录..."
  stop_existing_services
  mkdir -p "$AGENT_DIR"

  cat > "$AGENT_DIR/config.json" <<JSON_EOF
{
  "addr": "$SERVER_ADDR",
  "secret": "$SECRET",
  "http": 0,
  "tls": 0,
  "socks": 0
}
JSON_EOF
  [[ ! -f "$AGENT_DIR/gost.json" ]] && echo "{}" > "$AGENT_DIR/gost.json"
  chmod 600 "$AGENT_DIR"/*.json

  CLEAN_ADDR=$(echo "$SERVER_ADDR" | sed -E 's#^https?://##; s#/$##')
  log_step "⬇️ [3/4] 正在拉取节点服务程序 (v1.2.0)..."
  download_agent_script "$CLEAN_ADDR" "$AGENT_DIR/nexus-agent.js"

  NODE_BIN=$(command -v node || echo "/usr/local/bin/node")
  if ! "$NODE_BIN" --check "$AGENT_DIR/nexus-agent.js" >/dev/null 2>&1; then
    echo "❌ 下载的节点程序校验失败，请重试。"
    exit 1
  fi

  log_step "🚀 [4/4] 正在注册并启动系统守护服务..."
  cat > /etc/systemd/system/nexus-agent.service <<SVC_EOF
[Unit]
Description=Nexus-Flux Node Agent Service (v1.2.0)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$AGENT_DIR
ExecStart=$NODE_BIN --max-semi-space-size=2 --max-old-space-size=48 $AGENT_DIR/nexus-agent.js
Restart=always
RestartSec=2
TimeoutStopSec=5
KillMode=process
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SVC_EOF

  systemctl daemon-reload
  systemctl enable nexus-agent >/dev/null 2>&1 || true
  systemctl restart nexus-agent

  local end_ts
  end_ts=$(date +%s)
  local total_sec=$((end_ts - START_TS))

  echo "======================================================="
  echo " ✅ 节点安装完成 (v1.2.0)，总耗时 ${total_sec} 秒"
  echo " 📁 配置目录: $AGENT_DIR"
  echo " 🟢 运行时:   $($NODE_BIN -v 2>/dev/null)"
  echo " 🔧 服务状态: $(systemctl is-active nexus-agent 2>/dev/null || echo 'running')"
  echo "======================================================="
}

update_agent() {
  if [[ ! -d "$AGENT_DIR" || ! -f "$AGENT_DIR/config.json" ]]; then
    echo "❌ 节点尚未安装，请先执行安装。"
    return 1
  fi
  ensure_latest_node_runtime
  pkill -9 -x gost 2>/dev/null || true
  SERVER_ADDR=$(node -e "try{console.log(JSON.parse(require('fs').readFileSync('$AGENT_DIR/config.json','utf8')).addr||'')}catch(e){}" 2>/dev/null || echo "")
  CLEAN_ADDR=$(echo "$SERVER_ADDR" | sed -E 's#^https?://##; s#/$##')
  log_step "🔄 正在更新节点程序至 v1.2.0..."
  download_agent_script "$CLEAN_ADDR" "$AGENT_DIR/nexus-agent.js"
  # 顺带补齐 TimeoutStopSec=5，防止后续重启卡顿
  if [[ -f /etc/systemd/system/nexus-agent.service ]] && ! grep -q "TimeoutStopSec=" /etc/systemd/system/nexus-agent.service; then
    sed -i '/RestartSec=2/a TimeoutStopSec=5\nKillMode=process' /etc/systemd/system/nexus-agent.service 2>/dev/null || true
    systemctl daemon-reload 2>/dev/null || true
  fi
  timeout 8 systemctl restart nexus-agent || systemctl restart nexus-agent
  log_step "✅ 节点已更新至 v1.2.0 并重启生效"
}

uninstall_agent() {
  stop_existing_services
  systemctl disable nexus-agent 2>/dev/null || true
  rm -f /etc/systemd/system/nexus-agent.service /etc/systemd/system/gost.service
  rm -rf "$AGENT_DIR" /etc/gost
  systemctl daemon-reload 2>/dev/null || true
  echo "✅ 节点服务已彻底卸载"
}

if [[ "$UPDATE_ONLY" -eq 1 ]]; then
  update_agent
  exit 0
fi

if [[ -n "$SERVER_ADDR" && -n "$SECRET" ]]; then
  install_agent
  exit 0
fi

echo "==============================================="
echo "       Nexus-Flux 节点管理脚本 (v1.2.0)"
echo "==============================================="
echo " 1. 安装节点"
echo " 2. 更新节点 (热升级至最新 v1.2.0 内核)"
echo " 3. 重启节点"
echo " 4. 卸载节点"
echo " 0. 退出"
echo "==============================================="
read -p "请选择操作 [0-4]: " choice
case "$choice" in
  1) install_agent ;;
  2) update_agent ;;
  3) timeout 8 systemctl restart nexus-agent && echo "✅ 已重启节点服务" ;;
  4) uninstall_agent ;;
  *) exit 0 ;;
esac
