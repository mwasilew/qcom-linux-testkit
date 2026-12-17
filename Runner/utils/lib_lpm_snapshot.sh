#!/bin/sh
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# SPDX-License-Identifier: BSD-3-Clause
#
# Low-power-mode debug snapshot: captures the debug/sysfs nodes used to
# judge whether a suspend cycle reached deep idle/sleep, and diffs a
# before/after pair. Diagnostic only, never affects a caller's verdict.
# Users: Pre_Suspend_Check and Resume_Check. Requires functestlib.sh.

LPM_DIR="${LPM_DIR:-/tmp/pre-suspend-lpm}"
LPM_STATS="${LPM_STATS:-1}"

# suspend_capture_node NAME SRC DEST
# Copies readable file/dir SRC to DEST/NAME.log (a directory is flattened
# with grep -r). Returns 1 and leaves nothing in DEST when SRC is missing,
# unreadable or empty.
suspend_capture_node() {
    scn_name="$1"
    scn_src="$2"
    scn_dest="$3/$scn_name.log"

    if [ -d "$scn_src" ]; then
        grep -r . "$scn_src" >"$scn_dest" 2>/dev/null
    elif [ -r "$scn_src" ]; then
        cat "$scn_src" >"$scn_dest" 2>/dev/null
    else
        return 1
    fi
    if [ -s "$scn_dest" ]; then
        return 0
    fi
    rm -f "$scn_dest"
    return 1
}

# suspend_capture_lpm_snapshot DEST
# Best-effort snapshot of the low-power-mode debug/sysfs nodes into DEST.
# Each node is independent and optional (most need CONFIG_DEBUG_FS). Prints
# the names captured, one per line. Returns 1 when none could be captured.
suspend_capture_lpm_snapshot() {
    scls_dest="$1"
    mkdir -p "$scls_dest" 2>/dev/null || return 1

    mount -t debugfs none /sys/kernel/debug 2>/dev/null || true

    scls_found=0
    for scls_pair in \
        "suspend_stats /sys/kernel/debug/suspend_stats" \
        "qcom_stats /sys/kernel/debug/qcom_stats" \
        "qcom_stats /sys/kernel/debug/qcom_sleep_stats" \
        "clk_summary /sys/kernel/debug/clk/clk_summary" \
        "regulator_summary /sys/kernel/debug/regulator/regulator_summary" \
        "icc_summary /sys/kernel/debug/interconnect/interconnect_summary" \
        "pm_genpd_summary /sys/kernel/debug/pm_genpd/pm_genpd_summary" \
        "wakeup_sources /sys/kernel/debug/wakeup_sources" \
        "wake_lock /sys/power/wake_lock" \
        "rpmh_master_stats /sys/power/rpmh_stats/master_stats" \
        "interrupts /proc/interrupts"
    do
        scls_name="${scls_pair%% *}"
        scls_src="${scls_pair#* }"
        # qcom_stats has two possible paths; don't overwrite the other one.
        [ -s "$scls_dest/$scls_name.log" ] && continue
        suspend_capture_node "$scls_name" "$scls_src" "$scls_dest" || continue
        printf '%s\n' "$scls_name"
        scls_found=$((scls_found + 1))
    done

    [ "$scls_found" -gt 0 ]
}

# suspend_diff_lpm_snapshots BEFORE AFTER DEST
# Unified-diffs every file BEFORE and AFTER have in common into DEST/NAME.diff,
# skipping files present on only one side. Prints the names diffed, one per
# line, "(unchanged)" appended and the empty diff removed when they matched.
suspend_diff_lpm_snapshots() {
    sdls_before="$1"
    sdls_after="$2"
    sdls_dest="$3"
    mkdir -p "$sdls_dest" 2>/dev/null || return 1

    for sdls_file in "$sdls_before"/*.log; do
        [ -e "$sdls_file" ] || continue
        sdls_name="$(basename "$sdls_file" .log)"
        [ -s "$sdls_after/$sdls_name.log" ] || continue
        diff -u "$sdls_file" "$sdls_after/$sdls_name.log" >"$sdls_dest/$sdls_name.diff" 2>/dev/null
        if [ -s "$sdls_dest/$sdls_name.diff" ]; then
            printf '%s\n' "$sdls_name"
        else
            rm -f "$sdls_dest/$sdls_name.diff"
            printf '%s (unchanged)\n' "$sdls_name"
        fi
    done
}

# lpm_snapshot_usage
# Prints the --lpm-dir/--no-lpm-stats help lines, for a caller's usage().
lpm_snapshot_usage() {
    printf '%s\n' \
        "  --lpm-dir PATH        where to save the low-power-mode debug snapshot (default: /tmp/pre-suspend-lpm)" \
        "  --no-lpm-stats        skip the low-power-mode debug snapshot (diagnostic only)"
}

# lpm_snapshot_parse_opt NAME VALUE NARGS
# Handles --lpm-dir/--no-lpm-stats from a caller's argument-parsing loop.
# Sets LPM_DIR/LPM_STATS and the global LPM_OPT_SHIFT (how many args to
# shift). Returns 1 and sets LPM_OPT_ERROR when NAME needed a value it
# wasn't given.
lpm_snapshot_parse_opt() {
    case "$1" in
    --lpm-dir)
        if [ "$3" -lt 2 ]; then
            LPM_OPT_ERROR="option $1 requires a value"
            return 1
        fi
        [ -n "$2" ] && LPM_DIR="$2"
        LPM_OPT_SHIFT=2
        ;;
    --no-lpm-stats)
        LPM_STATS=0
        LPM_OPT_SHIFT=1
        ;;
    esac
}

# lpm_snapshot_validate
# Prints an error and returns 1 when the snapshot is enabled but LPM_DIR is
# empty.
lpm_snapshot_validate() {
    [ "$LPM_STATS" -eq 0 ] || [ -n "$LPM_DIR" ] || {
        printf '%s\n' "the lpm-dir path is empty"
        return 1
    }
}

# lpm_snapshot_capture_before
# Diagnostic only, never affects the caller's result. When LPM_STATS is
# enabled, captures the low-power-mode debug snapshot into $LPM_DIR and
# copies it into ./lpm-stats-before in the caller's result directory.
lpm_snapshot_capture_before() {
    [ "$LPM_STATS" -eq 1 ] || return 0
    rm -rf "$LPM_DIR" ./lpm-stats-before
    if lsc_captured="$(suspend_capture_lpm_snapshot "$LPM_DIR")"; then
        log_info "lpm-stats-captured: $(printf '%s' "$lsc_captured" | tr '\n' ' ')"
        cp -r "$LPM_DIR" ./lpm-stats-before 2>/dev/null || true
    else
        log_warn "lpm-stats-captured: no low-power-mode debug nodes were available (e.g. debugfs disabled)"
    fi
}

# lpm_snapshot_capture_and_diff_after
# Diagnostic only, never affects the caller's result. When LPM_STATS is
# enabled, captures the snapshot into ./lpm-stats-after and, when a baseline
# exists at $LPM_DIR, diffs the two into ./lpm-stats-diff and replays every
# changed file into the test log.
lpm_snapshot_capture_and_diff_after() {
    [ "$LPM_STATS" -eq 1 ] || return 0
    rm -rf ./lpm-stats-after ./lpm-stats-diff
    if lsc_captured="$(suspend_capture_lpm_snapshot ./lpm-stats-after)"; then
        log_info "lpm-stats-captured: $(printf '%s' "$lsc_captured" | tr '\n' ' ')"
        if [ -d "$LPM_DIR" ]; then
            lsc_diffed="$(suspend_diff_lpm_snapshots "$LPM_DIR" ./lpm-stats-after ./lpm-stats-diff)"
            log_info "lpm-stats-diff: $(printf '%s' "$lsc_diffed" | tr '\n' ' ')"
            for lsc_diff_file in ./lpm-stats-diff/*.diff; do
                [ -e "$lsc_diff_file" ] || continue
                log_file_with_label "LPM-DIFF-$(basename "$lsc_diff_file" .diff)" "$lsc_diff_file"
            done
        else
            log_warn "lpm-stats-diff: no pre-suspend snapshot at $LPM_DIR to compare against"
        fi
    else
        log_warn "lpm-stats-captured: no low-power-mode debug nodes were available (e.g. debugfs disabled)"
    fi
}
