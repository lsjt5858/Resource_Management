#!/bin/bash
# F121 慢盘与网络探测超时调节：CLI 保留合同的隔离批次验收。
#
# 合同来源:
#   docs/功能对齐矩阵.md  F121 行（保留 CLI · M0 保留）
#   docs/Mole 功能全览.html dataset f[]:id=F121
#   docs/Mole 功能全览.html dataset r[]: R434–R441（八个预算环境变量与默认秒数）
#
# 验收边界:
#   - 仅本机只读/隔离探测；不提交、不挂钩子、不触远端、不前台、不安装、不提权、
#     不做真实清理、不写日用配置；HOME/TMPDIR 指向隔离 scratch。
#   - 慢任务反例用隔离的 /bin/sleep 占位，拒绝反例用 /usr/bin/false；
#     真实命令族（brew list、df、tmutil、网络探测、云盘与 Office 清理）不在本机
#     端到端实跑，入口映射以静态源码清点为准。
#   - 不把 tests/ 下既有 bats 单测结果当作本批次整验。
#
# 用法:
#   ./scripts/verify-batch-timeouts-f121.sh [输出目录]
#
# 退出码: 0 全部断言通过；1 有 FAIL；2 环境/前置缺失。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DEFAULT_OUT="/Users/bytedance/DoubaoWork/chats/2026-12-11/new-chat-1/十项正式功能验收/f121-timeouts"
OUT_DIR="${1:-$DEFAULT_OUT}"

SCRATCH="$OUT_DIR/scratch"
HOME_SCRATCH="$SCRATCH/home"
TMP_SCRATCH="$SCRATCH/tmp"
mkdir -p "$HOME_SCRATCH" "$TMP_SCRATCH"

RESULTS_LOG="$OUT_DIR/probe-results.log"
CONTRACT_TABLE="$OUT_DIR/contract-table.txt"
CALL_SITE_MAP="$OUT_DIR/call-site-map.txt"
SOURCE_DIFF="$OUT_DIR/source-diff.txt"
BACKEND_TXT="$OUT_DIR/backend.txt"

# 合同表: 参数索引 id | 环境变量 | 合同默认秒数 | 用途（r[].b 摘要）
BUDGET_ROWS=(
  "R434 MOLE_TIMEOUT_QUICK_DETECT_SEC 2 快速检测：command -v 与版本可用性探测"
  "R435 MOLE_TIMEOUT_SHORT_QUERY_SEC 3 轻量查询：df、tmutil status 等轻量子进程查询"
  "R436 MOLE_TIMEOUT_MEDIUM_PROBE_SEC 5 中等探测：遍历目录树或偶达网络的探针"
  "R437 MOLE_TIMEOUT_PKG_LIST_SEC 10 包清单：包管理器列表（brew list 等）"
  "R438 MOLE_TIMEOUT_PKG_CLEANUP_SEC 20 包清理：遍历磁盘的缓存清理命令"
  "R439 MOLE_TIMEOUT_DISK_VERIFY_SEC 30 磁盘校验：文件系统校验/修复预算"
  "R440 MOLE_TIMEOUT_HINT_SCAN_SEC 15 提示扫描：无界用户目录树扫描的累计墙钟上限"
  "R441 MOLE_CLOUD_OFFICE_SECTION_BUDGET_SEC 300 云盘/Office：清理分段整体墙钟预算"
)

PASS=0
FAIL=0

log() {
    printf '%s\n' "$*" | tee -a "$RESULTS_LOG"
}

note_fail() {
    FAIL=$((FAIL + 1))
    log "FAIL $*"
}

note_pass() {
    PASS=$((PASS + 1))
    log "OK   $*"
}

# 在擦除继承环境的隔离子 shell 中加载超时装载模块。
# $1 = 子 shell 额外环境赋值（可空）；其后为 -c 代码与位置参数。
run_isolated() {
    local extra_env="$1"; shift
    # shellcheck disable=SC2086
    env -i \
        PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        HOME="$HOME_SCRATCH" \
        TMPDIR="$TMP_SCRATCH" \
        TERM=dumb \
        LC_ALL=C \
        MOLE_TEST_NO_AUTH=1 \
        MO_NO_OPLOG=1 \
        ROOT="$ROOT" \
        $extra_env \
        /bin/bash "$@"
}

CHILD_LOAD='
set -euo pipefail
source "$ROOT/lib/core/timeout.sh"
source "$ROOT/lib/core/timeouts.sh"
'

# 1) 默认值必须等于合同默认秒数（干净环境，不预置变量）。
check_default() {
    local id="$1" var="$2" want="$3"
    local out rc=0
    out=$(run_isolated "" -c "$CHILD_LOAD"'
        var="$1"; want="$2"
        eval "cur=\$$var"
        if [[ "$cur" == "$want" ]]; then
            echo "default=$cur"
        else
            echo "default=$cur want=$want"; exit 1
        fi
    ' _ "$var" "$want") || rc=$?
    if [[ $rc -eq 0 ]]; then
        note_pass "$id 默认值 $var $out"
    else
        note_fail "$id 默认值 $var $out"
    fi
}

# 2) 同名环境变量可覆盖默认值（合同：all overridable via the same-named env var）。
check_override() {
    local id="$1" var="$2"
    local out rc=0
    out=$(run_isolated "$var=0.3" -c "$CHILD_LOAD"'
        var="$1"
        eval "cur=\$$var"
        if [[ "$cur" == "0.3" ]]; then
            echo "override=$cur"
        else
            echo "override=$cur want=0.3"; exit 1
        fi
    ' _ "$var") || rc=$?
    if [[ $rc -eq 0 ]]; then
        note_pass "$id 环境覆盖 $var $out"
    else
        note_fail "$id 环境覆盖 $var $out"
    fi
}

# 3) 慢任务反例：预算内必须被截止，返回 124，墙钟受控（预算 0.3s + 2s 升级宽限 + 余量）。
check_slow_counterexample() {
    local id="$1" var="$2"
    local out rc=0
    out=$(run_isolated "$var=0.3" -c "$CHILD_LOAD"'
        var="$1"
        eval "cur=\$$var"
        start=$SECONDS
        probe_rc=0
        run_with_timeout "$cur" /bin/sleep 30 || probe_rc=$?
        elapsed=$((SECONDS - start))
        if [[ $probe_rc -eq 124 && $elapsed -le 4 ]]; then
            echo "slow rc=$probe_rc elapsed=${elapsed}s budget=$cur"
        else
            echo "slow rc=$probe_rc elapsed=${elapsed}s budget=$cur want=rc=124 elapsed<=4s"; exit 1
        fi
    ' _ "$var") || rc=$?
    if [[ $rc -eq 0 ]]; then
        note_pass "$id 慢任务反例 $var $out"
    else
        note_fail "$id 慢任务反例 $var $out"
    fi
}

# 4) 快速反例：真命令成功返回 0；失败命令保留自身退出码（1），不被超时包装改写。
# 预算取 2s：避开 perl 后端冷启动的瞬时噪声；本用例只验证成功/失败退出码不被改写，
# 截止能力由慢任务反例单独覆盖。
check_fast_counterexample() {
    local id="$1" var="$2"
    local out rc=0
    out=$(run_isolated "$var=2" -c "$CHILD_LOAD"'
        var="$1"
        eval "cur=\$$var"
        ok_rc=0
        run_with_timeout "$cur" /usr/bin/true || ok_rc=$?
        fail_rc=0
        run_with_timeout "$cur" /usr/bin/false || fail_rc=$?
        if [[ $ok_rc -eq 0 && $fail_rc -eq 1 ]]; then
            echo "fast true_rc=$ok_rc false_rc=$fail_rc budget=$cur"
        else
            echo "fast true_rc=$ok_rc false_rc=$fail_rc want=true=0 false=1"; exit 1
        fi
    ' _ "$var") || rc=$?
    if [[ $rc -eq 0 ]]; then
        note_pass "$id 快速反例 $var $out"
    else
        note_fail "$id 快速反例 $var $out"
    fi
}

# 5) 静态入口映射：该预算常量在生产调用点出现（排除定义文件与测试）。
check_call_site() {
    local id="$1" var="$2"
    local hits
    hits=$(grep -rn --include='*.sh' "$var" \
        "$ROOT/lib" "$ROOT/bin/clean.sh" "$ROOT/bin/optimize.sh" \
        "$ROOT/bin/uninstall.sh" "$ROOT/bin/slim.sh" 2>/dev/null \
        | grep -v 'lib/core/timeouts.sh' || true)
    local count
    count=$(printf '%s\n' "$hits" | grep -c . || true)
    {
        echo "== $id $var =="
        if [[ -z "$hits" ]]; then
            echo "(无生产调用点)"
        else
            printf '%s\n' "$hits"
        fi
        echo
    } >> "$CALL_SITE_MAP"
    if [[ "$count" -gt 0 ]]; then
        note_pass "$id 调用点映射 ${var}（${count} 处）"
    else
        note_fail "$id 调用点映射 ${var}（0 处）"
    fi
}

check_budget() {
    local id="$1" var="$2" want="$3" purpose="$4"
    log "---- ${id} ${var}（合同默认 ${want}s）${purpose}"
    check_default  "$id" "$var" "$want"
    check_override "$id" "$var"
    check_slow_counterexample "$id" "$var"
    check_fast_counterexample "$id" "$var"
    check_call_site "$id" "$var"
}

# 分段预算与截止截止辅助函数（R441 依赖的累计墙钟机制）。
check_section_budget() {
    local out rc=0
    out=$(run_isolated "" -c "$CHILD_LOAD"'
        # 无截止：原样返回请求预算
        v=$(_mole_timeout_with_deadline 5 "")
        [[ "$v" == "5" ]] || { echo "no-deadline=$v want=5"; exit 1; }
        # 未来截止且请求小于剩余：返回请求值
        v=$(_mole_timeout_with_deadline 3 $((SECONDS + 10)))
        [[ "$v" == "3" ]] || { echo "clamp-under=$v want=3"; exit 1; }
        # 请求大于剩余：收敛到剩余秒数
        v=$(_mole_timeout_with_deadline 30 $((SECONDS + 2)))
        [[ "$v" == "2" ]] || { echo "clamp-over=$v want=2"; exit 1; }
        # 已过期截止：124
        past_rc=0
        _mole_timeout_with_deadline 5 $((SECONDS - 1)) || past_rc=$?
        [[ $past_rc -eq 124 ]] || { echo "past-deadline rc=$past_rc want=124"; exit 1; }
        # 分段预算耗尽判定
        _MOLE_CLEAN_SECTION_DEADLINE=""
        _mole_clean_section_budget_spent && { echo "spent-unexpected-unset"; exit 1; }
        _MOLE_CLEAN_SECTION_DEADLINE=$((SECONDS + 10))
        _mole_clean_section_budget_spent && { echo "spent-unexpected-future"; exit 1; }
        sleep 1
        _MOLE_CLEAN_SECTION_DEADLINE=$((SECONDS - 1))
        _mole_clean_section_budget_spent || { echo "spent-missed-past"; exit 1; }
        echo "deadline-clamp ok; section-budget spent() ok"
    ') || rc=$?
    if [[ $rc -eq 0 ]]; then
        note_pass "分段预算辅助 _mole_timeout_with_deadline / _mole_clean_section_budget_spent: $out"
    else
        note_fail "分段预算辅助: $out"
    fi
}

# 后端记录：检测到的超时后端，以及一次 0.1s 慢探针必须返回 124。
check_backend() {
    local out rc=0
    out=$(run_isolated "" -c "$CHILD_LOAD"'
        echo "MO_TIMEOUT_BIN=${MO_TIMEOUT_BIN:-<none>}"
        echo "MO_TIMEOUT_PERL_BIN=${MO_TIMEOUT_PERL_BIN:-<none>}"
        probe_rc=0
        run_with_timeout 0.1 /bin/sleep 2 || probe_rc=$?
        echo "probe_rc=$probe_rc"
        [[ $probe_rc -eq 124 ]] || exit 1
    ') || rc=$?
    printf '%s\n' "$out" | tee -a "$BACKEND_TXT"
    if [[ $rc -eq 0 ]]; then
        note_pass "超时后端探测: $out"
    else
        note_fail "超时后端探测: $out"
    fi
}

# 静态合同表：从 timeouts.sh 解析默认值，与 r[] 合同默认逐项比对。
write_contract_table() {
    {
        echo "F121 合同表核对（r[] 参数索引 vs lib/core/timeouts.sh 定义）"
        echo "生成时间: $(/bin/date '+%Y-%m-%d %H:%M:%S %z')"
        echo
        for row in "${BUDGET_ROWS[@]}"; do
            # shellcheck disable=SC2086
            set -- $row
            local id="$1" var="$2" want="$3"
            local defined
            defined=$(grep -E "readonly ${var}=" "$ROOT/lib/core/timeouts.sh" || true)
            local actual="(未定义)"
            if [[ -n "$defined" ]]; then
                actual=$(printf '%s' "$defined" | sed -E "s/.*:-([^}]*).*/\1/")
            fi
            local status="MATCH"
            [[ "$actual" == "$want" ]] || status="MISMATCH"
            printf '%s | %s | 合同=%ss | 源码=%s | %s\n' "$id" "$var" "$want" "$actual" "$status"
        done
        echo
        echo "timeouts.sh 中其他非常量内部预算（不在 F121 r[] 索引内，仅记录）:"
        grep -E 'readonly MOLE_' "$ROOT/lib/core/timeouts.sh" \
            | grep -vE 'MOLE_TIMEOUTS_LOADED|MOLE_TIMEOUT_QUICK_DETECT_SEC|MOLE_TIMEOUT_SHORT_QUERY_SEC|MOLE_TIMEOUT_MEDIUM_PROBE_SEC|MOLE_TIMEOUT_PKG_LIST_SEC|MOLE_TIMEOUT_PKG_CLEANUP_SEC|MOLE_TIMEOUT_DISK_VERIFY_SEC|MOLE_TIMEOUT_HINT_SCAN_SEC|MOLE_CLOUD_OFFICE_SECTION_BUDGET_SEC' \
            || echo "(无)"
    } > "$CONTRACT_TABLE"
}

write_source_diff() {
    {
        echo "源 diff 快照（验收时刻，工作区相对 HEAD）"
        echo "HEAD: $(git -C "$ROOT" rev-parse HEAD)"
        echo
        echo "== 本批次触及的超时域文件状态 =="
        git -C "$ROOT" status --short -- lib/core/timeout.sh lib/core/timeouts.sh \
            scripts/verify-batch-timeouts-f121.sh
        echo
        echo "== lib/core 相对 HEAD 的 diff --stat =="
        git -C "$ROOT" diff --stat HEAD -- lib/core/
        echo
        echo "== 未提交改动全量清单（其他代理域只读记录，不在本批次写入） =="
        git -C "$ROOT" status --short
    } > "$SOURCE_DIFF"
}

main() {
    : > "$RESULTS_LOG"
    : > "$CALL_SITE_MAP"
    : > "$BACKEND_TXT"

    if [[ ! -f "$ROOT/lib/core/timeout.sh" || ! -f "$ROOT/lib/core/timeouts.sh" ]]; then
        log "FAIL 前置缺失: lib/core/timeout.sh 或 timeouts.sh 不在 $ROOT"
        exit 2
    fi

    log "F121 隔离批次验收开始"
    log "ROOT=$ROOT"
    log "OUT_DIR=$OUT_DIR"
    log
    log "合同: docs/功能对齐矩阵.md F121; docs/Mole 功能全览.html f[] F121 / r[] R434–R441"
    log

    for row in "${BUDGET_ROWS[@]}"; do
        read -r budget_id budget_var budget_want budget_purpose <<< "$row"
        check_budget "$budget_id" "$budget_var" "$budget_want" "$budget_purpose"
    done

    log
    check_section_budget
    check_backend

    write_contract_table
    write_source_diff

    log
    log "汇总: PASS=$PASS FAIL=$FAIL"
    if [[ "$FAIL" -gt 0 ]]; then
        log "结论: 存在未通过断言，见 $RESULTS_LOG"
        exit 1
    fi
    log "结论: 合同层断言全部通过（隔离探测 + 静态映射，未做真实清理/网络端到端）"
}

main "$@"
