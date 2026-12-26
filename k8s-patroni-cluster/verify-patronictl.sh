#!/usr/bin/env bash
#===============================================================================
# verify-patronictl.sh — 校验独立部署的 Patroni 集群里 patronictl 完整可用
#===============================================================================
# 背景：本项目需要独立部署 Patroni 的 PostgreSQL。运维/修复（fix pgsql）依赖
# Patroni 自带的 patronictl CLI（list / switchover / failover / reinit / restart
# / reload / pause / resume / query / show-config / edit-config / history /
# topology / flush / version ...）。本脚本在集群里真实执行 patronictl，
# 确认：
#   1) Patroni Pod 内 `patronictl` 可执行（镜像里 CLI 完整）；
#   2) patronictl 能读到配置（PATRONICTL_CONFIG_FILE 指向 /etc/patroni/patroni.yml）；
#   3) 上游 ctl.py 注册的子命令全部存在（对比 `patronictl --help` 输出）；
#   4) `patronictl list` 能列出集群成员且有一位 Leader。
#
# 用法:
#   ./verify-patronictl.sh [-n NAMESPACE] [-c CLUSTER] [--quiet]
# 退出码: 0 通过；1 失败
#===============================================================================
set -euo pipefail

NAMESPACE="${NAMESPACE:-patroni-cluster}"
CLUSTER="${CLUSTER:-}"
QUIET=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    -c|--cluster)   CLUSTER="$2"; shift 2 ;;
    --quiet|-q)     QUIET=1; shift ;;
    -h|--help)      sed -n '2,20p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

log() { [[ "$QUIET" == "1" ]] || echo "$@"; }
fail() { echo "❌ $*" >&2; exit 1; }

# 期望的 patronictl 子命令（与上游 patroni/ctl.py 注册保持一致）
EXPECTED_SUBCOMMANDS=(
  dsn
  query
  remove
  reload
  restart
  reinit
  failover
  switchover
  list
  topology
  flush
  pause
  resume
  edit-config
  show-config
  version
  history
  demote-cluster
  promote-cluster
)

POD="$(kubectl -n "$NAMESPACE" get pods \
  -l "app.kubernetes.io/component=postgresql" \
  --field-selector=status.phase=Running \
  -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
[[ -n "$POD" ]] || fail "在 namespace=$NAMESPACE 未找到 Running 的 Patroni Pod"

log ">> 目标 Pod: $POD"
log ">> [1/4] 检查 patronictl 可执行"
kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- patronictl --version \
  >/dev/null 2>&1 || kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- patronictl --help >/dev/null \
  || fail "Pod 内 patronictl 不可执行（镜像缺少 patroni/patronictl，或 shebang 不是 python3）"

log ">> [2/4] 检查配置可读（PATRONICTL_CONFIG_FILE）"
kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- sh -c \
  'test -f "${PATRONICTL_CONFIG_FILE:-/etc/patroni/patroni.yml}"' \
  || fail "Patroni Pod 内找不到 patronictl 配置（PATRONICTL_CONFIG_FILE）"

log ">> [3/4] 检查子命令完整"
HELP="$(kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- patronictl --help 2>&1 || true)"
for cmd in "${EXPECTED_SUBCOMMANDS[@]}"; do
  if ! grep -qE "(^|[[:space:]])${cmd}([[:space:]]|$)" <<<"$HELP"; then
    fail "patronictl 缺少子命令: $cmd"
  fi
done
log "   ✓ ${#EXPECTED_SUBCOMMANDS[@]} 个期望子命令全部存在"

log ">> [4/4] 真实执行 patronictl list"
if [[ -n "$CLUSTER" ]]; then
  LIST="$(kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- patronictl list "$CLUSTER" 2>&1 || true)"
else
  LIST="$(kubectl -n "$NAMESPACE" exec "$POD" -c postgresql -- patronictl list 2>&1 || true)"
fi
[[ -n "$LIST" ]] || fail "patronictl list 输出为空"
if ! grep -qE 'Leader|promoted' <<<"$LIST"; then
  echo "$LIST" >&2
  fail "patronictl list 未见 Leader（集群未就绪或配置/DCS 不可达）"
fi
log "✅ patronictl 完整可用："
[[ "$QUIET" == "1" ]] || echo "$LIST"
