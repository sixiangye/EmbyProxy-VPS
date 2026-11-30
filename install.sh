#!/bin/sh
# ============================================================
# Emby 反代管理面板（VPS 版）一键安装脚本
#
# 支持两种系统：
#   - Alpine Linux：apk 装依赖 + OpenRC 托管（/etc/init.d + /etc/conf.d）
#   - Debian / Ubuntu / CentOS 等：apt/dnf/yum 装依赖 + systemd 托管
#
# 用法：
#   本地：    sudo sh install.sh
#   Alpine：  wget -qO- <raw地址> | sh          （Alpine 自带 wget，无需 curl）
#   其它：    curl -sSL <raw地址> | bash
#   卸载：    sudo sh install.sh uninstall
#
# 说明：
#   - 本脚本为 POSIX sh 语法，Alpine 的 busybox ash 可直接运行，不依赖 bash。
#   - 端口/管理密钥支持交互输入，也可用环境变量覆盖（PORT=、ADMIN_TOKEN=）。
#   - 内存较小的机器（如 128MB）会自动给 Node 加上堆上限，避免 OOM。
# ============================================================
set -e

# ============ 可改配置（按需修改 / 环境变量覆盖） ============
PORT="${PORT:-3333}"                       # 面板端口（不占用 80/443）
INSTALL_DIR="${INSTALL_DIR:-/opt/emby-proxy}"
SERVICE_NAME="emby-proxy"
LOG_FILE="/var/log/${SERVICE_NAME}.log"
# GitHub 发布地址：把下面改成你自己的仓库
GITHUB_RAW="${GITHUB_RAW:-https://raw.githubusercontent.com/sixiangye/EmbyProxy-VPS/refs/heads/main}"
# 额外 Node 参数（默认按内存自动决定；想固定可 export EMBY_NODE_OPTIONS=...）
EMBY_NODE_OPTIONS="${EMBY_NODE_OPTIONS:-}"

# ============ 输出工具（无色终端自动降级） ============
if [ -t 1 ]; then
  ESC=$(printf '\0033')
  GREEN="${ESC}[0;32m"; YELLOW="${ESC}[1;33m"; RED="${ESC}[0;31m"; NC="${ESC}[0m"
else
  GREEN=''; YELLOW=''; RED=''; NC=''
fi
say()  { printf '%s[一键部署]%s %s\n' "$GREEN"  "$NC" "$1"; }
warn() { printf '%s[提示]%s %s\n'     "$YELLOW" "$NC" "$1"; }
die()  { printf '%s[错误]%s %s\n'     "$RED"    "$NC" "$1" >&2; exit 1; }

# ============ 系统识别 ============
DISTRO="other"
if command -v apk >/dev/null 2>&1; then
  DISTRO="alpine"
fi
INIT="unknown"
if [ "$DISTRO" = "alpine" ] && command -v rc-service >/dev/null 2>&1; then
  INIT="openrc"
elif command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  INIT="systemd"
elif command -v rc-service >/dev/null 2>&1; then
  INIT="openrc"
fi

# ============ 一键卸载 ============
do_uninstall() {
  echo "=============================================="
  echo "  Emby 反代管理面板（VPS 版）一键卸载"
  echo "=============================================="
  [ "$(id -u)" -eq 0 ] || die "请用 root 运行：sudo sh install.sh uninstall"

  found=0
  if [ -f "/etc/init.d/${SERVICE_NAME}" ] || [ -f "/etc/systemd/system/${SERVICE_NAME}.service" ] || [ -d "$INSTALL_DIR" ]; then
    found=1
  fi
  [ "$found" -eq 1 ] || die "未检测到已安装的面板（无服务文件 / 无 $INSTALL_DIR），无需卸载"

  CONFIRM=""
  if [ -r /dev/tty ]; then
    printf "  [卸载] 将停止面板并删除 %s 全部数据（节点/订阅者/配置）！输入 y 确认: " "$INSTALL_DIR" >/dev/tty
    IFS= read -r CONFIRM </dev/tty || true
  fi
  if [ "$CONFIRM" != "y" ] && [ "$CONFIRM" != "Y" ]; then
    die "已取消卸载（未输入 y）。面板未做任何改动"
  fi

  if command -v rc-service >/dev/null 2>&1; then
    echo "  - 停止并移除 OpenRC 服务..."
    rc-service "$SERVICE_NAME" stop >/dev/null 2>&1 || true
    rc-update del "$SERVICE_NAME" default >/dev/null 2>&1 || true
  fi
  if command -v systemctl >/dev/null 2>&1; then
    echo "  - 停止并禁用 systemd 服务..."
    systemctl stop "$SERVICE_NAME" >/dev/null 2>&1 || true
    systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || true
  fi

  echo "  - 删除服务文件..."
  rm -f "/etc/init.d/${SERVICE_NAME}" "/etc/conf.d/${SERVICE_NAME}" "/etc/systemd/system/${SERVICE_NAME}.service"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  echo "  - 删除安装目录 $INSTALL_DIR ..."
  rm -rf "$INSTALL_DIR"
  rm -f "${LOG_FILE}" "${LOG_FILE}.1"

  echo ""
  echo "=============================================="
  printf '%s  已卸载完成！%s\n' "$GREEN" "$NC"
  echo "=============================================="
  echo "  面板服务、配置、节点、订阅者数据均已删除。"
  echo "  如需重新安装，直接重跑 install.sh 即可。"
  echo "=============================================="
  exit 0
}

if [ "${1:-}" = "uninstall" ] || [ "${1:-}" = "--uninstall" ]; then
  do_uninstall
fi

echo "=============================================="
echo "  Emby 反代管理面板（VPS 版）一键安装"
case "$DISTRO:$INIT" in
  alpine:openrc)  echo "  系统：Alpine Linux（OpenRC）" ;;
  alpine:*)       echo "  系统：Alpine Linux（未检测到 OpenRC）" ;;
  *:systemd)      echo "  系统：systemd 发行版" ;;
  *:openrc)       echo "  系统：OpenRC 发行版" ;;
  *)              echo "  系统：未识别的 init（将按 systemd 处理）" ;;
esac
echo "=============================================="

# ============ 0. 交互式配置（回车用默认 / 自动随机，无人值守时跳过） ============
PORT_INPUT=""
if [ -r /dev/tty ]; then
  printf "  [配置] 请输入面板端口（直接回车默认 3333）: " >/dev/tty
  IFS= read -r PORT_INPUT </dev/tty || true
fi
PORT="${PORT_INPUT:-$PORT}"
PORT=$(printf '%s' "$PORT" | tr -d ' ')
case "$PORT" in
  ''|*[!0-9]*) die "端口无效：$PORT（应为 1-65535 的数字）" ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "端口无效：$PORT（应为 1-65535 的数字）"
fi
say "面板端口： $PORT"

ADMIN_TOKEN="${ADMIN_TOKEN:-}"
if [ -f "${INSTALL_DIR}/data/config.json" ]; then
  warn "检测到已有 config.json，保留现有管理密钥（不重新设置）"
else
  if [ -r /dev/tty ] && [ -z "$ADMIN_TOKEN" ]; then
    printf "  [配置] 请输入面板管理密码（直接回车自动生成随机密码）: " >/dev/tty
    IFS= read -r ADMIN_TOKEN </dev/tty || true
  fi
  if [ -z "$ADMIN_TOKEN" ]; then
    ADMIN_TOKEN=$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    say "已自动生成随机管理密码"
  fi
fi

# ============ 1. 检查 root ============
[ "$(id -u)" -eq 0 ] || die "请用 root 运行：sudo sh install.sh"

# ============ 2. 检查 Node.js（没有则尝试自动安装） ============
try_install_node() {
  warn "未检测到 Node.js，尝试自动安装（可能需要 1-2 分钟）..."
  if [ "$DISTRO" = "alpine" ]; then
    apk add --no-cache nodejs >/dev/null 2>&1 || true
  elif command -v apt-get >/dev/null 2>&1; then
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y nodejs >/dev/null 2>&1 || true
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y nodejs >/dev/null 2>&1 || true
  elif command -v yum >/dev/null 2>&1; then
    yum install -y nodejs >/dev/null 2>&1 || true
  fi
}
if ! command -v node >/dev/null 2>&1; then
  try_install_node
fi
if ! command -v node >/dev/null 2>&1; then
  if [ "$DISTRO" = "alpine" ]; then
    die "仍未检测到 Node.js，请先安装后重跑本脚本：
  apk add --no-cache nodejs            （Alpine 3.18+ 自带 Node 18/20/22）
  apk add --no-cache nodejs-current    （旧版本 Alpine 想装新版 Node）
  若 apk 不可用，请先修复源：cat /etc/apk/repositories 或 apk update"
  else
    die "仍未检测到 Node.js，请手动安装后重跑本脚本：
  Debian/Ubuntu:  apt install -y nodejs
  CentOS:         yum install -y nodejs
  或用 nvm 装新版: curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash && source ~/.bashrc && nvm install 20"
  fi
fi
NODE_MAJOR=$(node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1)
if [ "${NODE_MAJOR:-0}" -lt 18 ]; then
  warn "Node 版本过低（当前 v${NODE_MAJOR}），需要 ≥ 18，尝试升级..."
  if [ "$DISTRO" = "alpine" ]; then
    apk add --no-cache nodejs-current >/dev/null 2>&1 || true
    NODE_MAJOR=$(node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1)
  fi
  if [ "${NODE_MAJOR:-0}" -lt 18 ]; then
    if [ "$DISTRO" = "alpine" ]; then
      die "Node 版本过低（当前 v${NODE_MAJOR}），需要 ≥ 18。请升级 Alpine 或手动装新版 Node：
  apk add --no-cache nodejs-current
  或（需要 bash）：apk add bash curl && curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash && source ~/.bashrc && nvm install 20"
    else
      die "Node 版本过低（当前 v${NODE_MAJOR}），需要 ≥ 18。建议升级到 v20：
  Debian/Ubuntu:  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - && apt-get install -y nodejs
  或用 nvm:      curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash && source ~/.bashrc && nvm install 20"
    fi
  fi
fi
NODE_BIN=$(command -v node)
say "Node.js 正常：$NODE_BIN ($(node -v 2>/dev/null))"

# Alpine 运行时依赖：面板「一键更新」用 tar 解包，busybox tar 不认识 --no-same-owner
if [ "$DISTRO" = "alpine" ]; then
  if command -v tar >/dev/null 2>&1 && tar --version 2>/dev/null | head -1 | grep -qi 'busybox'; then
    if apk add --no-cache tar >/dev/null 2>&1; then
      say "已安装 GNU tar（面板一键更新需要，busybox tar 不支持 --no-same-owner）"
    else
      warn "GNU tar 安装失败：面板自动更新会在解压步骤失败，可稍后手动执行 apk add tar"
    fi
  fi
fi

# ============ 3. 内存检测（小内存机器自动限制 Node 堆） ============
MEM_MB=0
if [ -r /proc/meminfo ]; then
  MEM_MB=$(awk '/^MemTotal:/ {printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo 0)
fi
case "$MEM_MB" in ''|*[!0-9]*) MEM_MB=0 ;; esac
if [ -z "$EMBY_NODE_OPTIONS" ] && [ "$MEM_MB" -gt 0 ] && [ "$MEM_MB" -le 256 ]; then
  EMBY_NODE_OPTIONS="--max-old-space-size=48 --max-semi-space-size=2"
  warn "检测到物理内存 ${MEM_MB}MB，已为 Node 加上堆上限：$EMBY_NODE_OPTIONS"
fi
if [ -n "$EMBY_NODE_OPTIONS" ]; then
  say "Node 额外参数：$EMBY_NODE_OPTIONS"
fi

# ============ 4. 下载工具（Alpine 自带 wget，无需强制装 curl） ============
fetch_url() {
  # $1=url $2=输出文件
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 10 -O "$2" "$1"
  else
    return 1
  fi
}
fetch_text() {
  # $1=url，输出到 stdout
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 5 --noproxy '*' "$1" 2>/dev/null
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 5 -O - "$1" 2>/dev/null
  else
    return 1
  fi
}

# Alpine 极简镜像若缺 CA 证书，所有 https 下载（含面板在线更新）都会失败
if [ "$DISTRO" = "alpine" ] && [ ! -f /etc/ssl/certs/ca-certificates.crt ]; then
  apk add --no-cache ca-certificates >/dev/null 2>&1 \
    || warn "ca-certificates 安装失败：https 下载与面板在线更新可能失败（可手动 apk add ca-certificates）"
fi

# ============ 5. 准备目录与程序文件 ============
mkdir -p "${INSTALL_DIR}/data"
cd "$INSTALL_DIR"

say "正在从 GitHub 拉取最新版 server.js / panel.html / tg-persona.js / updater.js / VERSION ..."
DL_OK=1
for f in server.js panel.html updater.js VERSION; do
  rm -f "${f}.tmp"
  if ! fetch_url "${GITHUB_RAW}/${f}" "${f}.tmp" || [ ! -s "${f}.tmp" ]; then
    DL_OK=0
    rm -f "${f}.tmp"
  fi
done
TG_OK=0
rm -f tg-persona.js.tmp
if fetch_url "${GITHUB_RAW}/tg-persona.js" tg-persona.js.tmp && [ -s tg-persona.js.tmp ]; then
  TG_OK=1
else
  rm -f tg-persona.js.tmp
fi

if [ "$DL_OK" -eq 1 ]; then
  for f in server.js panel.html updater.js VERSION; do
    mv -f "${f}.tmp" "$f"
  done
  if [ "$TG_OK" -eq 1 ]; then
    mv -f tg-persona.js.tmp tg-persona.js
    say "已更新到最新版（含 TG Persona 自动化与面板一键更新）"
  else
    warn "tg-persona.js 拉取失败：已安装则保留旧版；否则 TG Persona 功能不可用（不影响面板其余功能）"
  fi
else
  rm -f server.js.tmp panel.html.tmp updater.js.tmp VERSION.tmp tg-persona.js.tmp
  if [ -s server.js ] && [ -s panel.html ] && [ -s updater.js ] && [ -s VERSION ]; then
    warn "GitHub 拉取失败，改用本目录已有程序文件（版本可能偏旧）"
  else
    die "GitHub 下载失败。请把 server.js、panel.html、updater.js、VERSION 与 install.sh 放在同一目录再运行，
  或修改脚本顶部的 GITHUB_RAW 为你的仓库地址
  离线安装：先下载好 4 个文件放到 $INSTALL_DIR，再重跑本脚本（会自动改用本地文件）
  Alpine 常见原因：没有 wget/curl 或缺少 CA 证书 → apk add wget ca-certificates"
  fi
fi
chmod 644 server.js panel.html updater.js VERSION 2>/dev/null || true
[ -f tg-persona.js ] && chmod 644 tg-persona.js 2>/dev/null || true
say "程序文件就绪：$INSTALL_DIR"

# ============ 6. 初始化配置（已存在则保留，可用于升级） ============
if [ -f data/config.json ]; then
  warn "已有 config.json，保留现有配置（密钥/订阅者/域名不变）"
else
  cat > data/config.json <<EOF
{
  "adminToken": "$ADMIN_TOKEN",
  "adminPass": null,
  "subscribers": [],
  "frontendDomain": "",
  "backendDomain": ""
}
EOF
  echo '[]' > data/routes.json
  say "已写入管理密码并生成 config.json"
fi
chmod 700 data 2>/dev/null || true
chmod 600 data/config.json 2>/dev/null || true

# ============ 7. 注册服务（OpenRC / systemd 两条路） ============
if [ "$INIT" = "openrc" ]; then
  # ---- Alpine / OpenRC ----
  LOG_PARENT=$(dirname "$LOG_FILE")
  mkdir -p "$LOG_PARENT" 2>/dev/null || true
  touch "$LOG_FILE" 2>/dev/null || true
  chmod 644 "$LOG_FILE" 2>/dev/null || true

  cat > "/etc/init.d/${SERVICE_NAME}" <<EOF
#!/sbin/openrc-run
# ${SERVICE_NAME} - Emby 反代管理面板（VPS 版）
# 由 install.sh 生成；改端口 / Node 参数请编辑 /etc/conf.d/${SERVICE_NAME}

name="${SERVICE_NAME}"
description="Emby Proxy Manager (VPS)"

directory="${INSTALL_DIR}"
command="${NODE_BIN}"
command_args="server.js"
command_user="root:root"
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="${LOG_FILE}"
error_log="${LOG_FILE}"
EOF

  if [ -x /sbin/supervise-daemon ]; then
    cat >> "/etc/init.d/${SERVICE_NAME}" <<'EOF'
supervisor="supervise-daemon"
respawn_delay=3
respawn_max=0
EOF
  else
    cat >> "/etc/init.d/${SERVICE_NAME}" <<'EOF'
command_background=true
EOF
    warn "未检测到 supervise-daemon：服务可正常启动，但不具备崩溃自动重启"
  fi

  cat >> "/etc/init.d/${SERVICE_NAME}" <<'EOF'

# 载入 /etc/conf.d/<服务名>（PORT、NODE_OPTIONS 等）
_conf="/etc/conf.d/${RC_SVCNAME}"
if [ -r "$_conf" ]; then . "$_conf"; fi
export PORT="${PORT:-3333}"
# 告诉 server.js 当前由 OpenRC 托管，一键更新后会自动执行 rc-service restart
export EMBY_PROXY_INIT=openrc
if [ -n "${NODE_OPTIONS:-}" ]; then export NODE_OPTIONS; fi

depend() {
  need net
  after firewall
}
EOF
  chmod 755 "/etc/init.d/${SERVICE_NAME}"

  {
    echo "# 由 install.sh 生成；修改后执行 rc-service ${SERVICE_NAME} restart 生效"
    echo "export PORT=\"${PORT}\""
    if [ -n "$EMBY_NODE_OPTIONS" ]; then
      echo "export NODE_OPTIONS=\"${EMBY_NODE_OPTIONS}\""
    fi
  } > "/etc/conf.d/${SERVICE_NAME}"
  chmod 644 "/etc/conf.d/${SERVICE_NAME}"

  rc-update add "$SERVICE_NAME" default >/dev/null 2>&1 || warn "rc-update 添加开机自启失败（可手动执行：rc-update add ${SERVICE_NAME} default）"
  rc-service "$SERVICE_NAME" start >/dev/null 2>&1 || true
  say "OpenRC 服务已注册并启动（开机自启；崩溃自动重启取决于 supervise-daemon）"
else
  # ---- systemd ----
  {
    echo '[Unit]'
    echo 'Description=Emby Proxy Manager (VPS)'
    echo 'After=network.target'
    echo ''
    echo '[Service]'
    echo "WorkingDirectory=${INSTALL_DIR}"
    echo "Environment=PORT=${PORT}"
    echo "Environment=EMBY_PROXY_INIT=systemd"
    if [ -n "$EMBY_NODE_OPTIONS" ]; then
      echo "Environment=NODE_OPTIONS=${EMBY_NODE_OPTIONS}"
    fi
    echo "ExecStart=${NODE_BIN} server.js"
    echo 'Restart=always'
    echo 'RestartSec=3'
    echo ''
    echo '[Install]'
    echo 'WantedBy=multi-user.target'
  } > "/etc/systemd/system/${SERVICE_NAME}.service"

  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now "$SERVICE_NAME" >/dev/null 2>&1 || true
    say "systemd 服务已注册并启动（开机自启 + 崩溃自动重启）"
  else
    warn "未检测到 systemctl：服务文件已写入 /etc/systemd/system/${SERVICE_NAME}.service，请自行启用"
  fi
fi
sleep 1

# ============ 8. 验证（用 node 探测，不依赖 curl/wget） ============
probe_panel() {
  PROBE_HOST="$1" PROBE_PORT="$PORT" node -e '
    var req = require("http").get({
      host: process.env.PROBE_HOST,
      port: Number(process.env.PROBE_PORT),
      path: "/",
      timeout: 3000
    }, function (r) { process.exit(r.statusCode === 200 ? 0 : 1); });
    req.on("error", function () { process.exit(1); });
    req.on("timeout", function () { req.destroy(); process.exit(1); });
  ' >/dev/null 2>&1
}

TRIES=0
OK=0
while [ "$TRIES" -lt 15 ]; do
  if probe_panel 127.0.0.1 || probe_panel ::1; then
    OK=1
    break
  fi
  TRIES=$((TRIES + 1))
  sleep 1
done

if [ "$OK" -ne 1 ]; then
  if [ "$INIT" = "openrc" ]; then
    die "面板启动异常，请执行 rc-service ${SERVICE_NAME} status 并查看日志：tail -n 50 ${LOG_FILE}"
  else
    die "面板启动异常，请执行 systemctl status ${SERVICE_NAME} 或 journalctl -u ${SERVICE_NAME} -n 30 查看日志"
  fi
fi

# ---------- 探测公网地址（失败则给本机网卡地址） ----------
PUBLIC_IP=""
for u in https://api.ipify.org https://ifconfig.me https://ipv4.icanhazip.com; do
  IP=$(fetch_text "$u" | tr -d ' \r\n' | head -c 64 || true)
  case "$IP" in
    ''|*[!0-9a-fA-F:.]*) continue ;;
  esac
  PUBLIC_IP="$IP"
  case "$PUBLIC_IP" in *:*) PUBLIC_IP="[$PUBLIC_IP]" ;; esac
  break
done
if [ -z "$PUBLIC_IP" ]; then
  LOCAL_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
  if [ -z "$LOCAL_IP" ] && command -v ip >/dev/null 2>&1; then
    LOCAL_IP=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
  fi
  if [ -n "$LOCAL_IP" ]; then
    case "$LOCAL_IP" in *:*) PUBLIC_IP="[$LOCAL_IP]";; *) PUBLIC_IP="$LOCAL_IP";; esac
  fi
fi
[ -n "$PUBLIC_IP" ] || PUBLIC_IP="你的服务器IP"

# ---------- 小内存机器给 swap 建议 ----------
SWAP_KB=0
if [ -r /proc/swaps ]; then
  SWAP_KB=$(awk 'NR>1 {s+=$3} END {printf "%d", s+0}' /proc/swaps 2>/dev/null || echo 0)
fi
case "$SWAP_KB" in ''|*[!0-9]*) SWAP_KB=0 ;; esac

echo ""
echo "=============================================="
printf '%s  部署成功！%s\n' "$GREEN" "$NC"
echo "=============================================="
echo ""
echo "  面板地址： http://$PUBLIC_IP:$PORT/"
if [ -n "$ADMIN_TOKEN" ]; then
  echo "  管理密码： $ADMIN_TOKEN   （请立即记下，登录面板用）"
else
  echo "  管理密码： 在 ${INSTALL_DIR}/data/config.json 的 adminToken 字段"
fi
echo ""
echo "  常用命令："
if [ "$INIT" = "openrc" ]; then
  echo "    重启面板   rc-service ${SERVICE_NAME} restart"
  echo "    查看日志   tail -f ${LOG_FILE}"
  echo "    开机自启   rc-update add ${SERVICE_NAME} default   （已自动加入）"
  echo "    修改参数   vi /etc/conf.d/${SERVICE_NAME}   （PORT / NODE_OPTIONS）"
else
  echo "    重启面板   systemctl restart ${SERVICE_NAME}"
  echo "    查看日志   journalctl -u ${SERVICE_NAME} -f"
fi
echo "    卸载面板   sh install.sh uninstall"
echo ""
if [ "$MEM_MB" -gt 0 ] && [ "$MEM_MB" -le 256 ] && [ "$SWAP_KB" -eq 0 ]; then
  warn "物理内存仅 ${MEM_MB}MB 且没有 swap：Emby 大库浏览/多人同时播放时可能 OOM，建议先加 swap："
  echo "    dd if=/dev/zero of=/swapfile bs=1M count=512 && chmod 600 /swapfile"
  echo "    mkswap /swapfile && swapon /swapfile"
  echo "    echo '/swapfile none swap sw 0 0' >> /etc/fstab"
  echo ""
fi
echo "  使用建议：登录面板后先到「账户」里设置网页密码，"
echo "  并在「反代节点」中添加你的 Emby 节点。"
echo "=============================================="
