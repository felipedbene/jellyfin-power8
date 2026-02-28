#!/bin/bash
# =============================================================================
# POWER8 vs x86 Transcoding Benchmark Suite
# =============================================================================
# Runs standardized ffmpeg transcoding tests and exports metrics.
# Designed to compare IBM POWER8 (ppc64le) vs x86_64.
#
# Usage: ./transcode-bench.sh [--streams N] [--output DIR]
# =============================================================================

set -euo pipefail

# --- Configuration ---
SAMPLE_DIR="${SAMPLE_DIR:-/tmp/bench-samples}"
OUTPUT_DIR="${1:---output}"
MAX_STREAMS="${MAX_STREAMS:-16}"
RESULTS_FILE=""
HOSTNAME=$(hostname)
ARCH=$(uname -m)
CPUS=$(nproc)
FFMPEG="${FFMPEG:-ffmpeg}"

# Parse args
while [[ $# -gt 0 ]]; do
    case $1 in
        --streams) MAX_STREAMS="$2"; shift 2 ;;
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        --sample-dir) SAMPLE_DIR="$2"; shift 2 ;;
        *) shift ;;
    esac
done

OUTPUT_DIR="${OUTPUT_DIR:-./bench-results}"
mkdir -p "$OUTPUT_DIR" "$SAMPLE_DIR"
RESULTS_FILE="${OUTPUT_DIR}/results-${HOSTNAME}-$(date +%Y%m%d-%H%M%S).json"
PROM_FILE="${OUTPUT_DIR}/metrics-${HOSTNAME}.prom"

# --- Colors ---
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

log() { echo -e "${BLUE}[BENCH]${NC} $*"; }
ok()  { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }

# --- Sample Files ---
# Uses jellyfish test files (standard for Jellyfin benchmarks)
# 4K, 1080p, 720p, 480p H.264 clips
declare -A SAMPLES=(
    ["4k_h264"]="http://jell.yfish.us/media/jellyfish-120-mbps-4k-uhd-h264.mkv"
    ["1080p_h264"]="http://jell.yfish.us/media/jellyfish-40-mbps-hd-h264.mkv"
    ["1080p_hevc"]="http://jell.yfish.us/media/jellyfish-40-mbps-hd-hevc.mkv"
)

# Fallback: generate synthetic test clips if jellyfish unavailable
generate_sample() {
    local name=$1 res=$2 duration=$3
    local path="${SAMPLE_DIR}/${name}.mkv"
    [[ -f "$path" ]] && return
    log "Generating ${name} sample (${res}, ${duration}s)..."
    $FFMPEG -y -f lavfi -i "testsrc2=size=${res}:rate=24:duration=${duration}" \
        -f lavfi -i "sine=frequency=440:duration=${duration}" \
        -c:v libx264 -preset slow -crf 18 -c:a aac -b:a 128k \
        "$path" 2>/dev/null
    ok "Generated ${name}"
}

download_samples() {
    local downloaded=0
    for name in "${!SAMPLES[@]}"; do
        local url="${SAMPLES[$name]}"
        local path="${SAMPLE_DIR}/${name}.mkv"
        if [[ -f "$path" ]]; then
            ok "Sample ${name} exists"
            downloaded=$((downloaded+1))
            continue
        fi
        log "Downloading ${name}..."
        if curl -fsSL -o "$path" "$url" 2>/dev/null; then
            ok "Downloaded ${name}"
            downloaded=$((downloaded+1))
        else
            warn "Failed to download ${name}, will generate synthetic"
        fi
    done

    # Generate synthetic samples for any missing
    [[ ! -f "${SAMPLE_DIR}/4k_h264.mkv" ]] && generate_sample "4k_h264" "3840x2160" 30
    [[ ! -f "${SAMPLE_DIR}/1080p_h264.mkv" ]] && generate_sample "1080p_h264" "1920x1080" 60
    [[ ! -f "${SAMPLE_DIR}/1080p_hevc.mkv" ]] && generate_sample "1080p_hevc" "1920x1080" 60
}

# --- Single Transcode Test ---
# Returns: speed (e.g., "3.45"), fps, time_seconds
run_transcode() {
    local input=$1 preset=$2 target_res=$3 codec_out=$4 label=$5
    local tmpout=$(mktemp /tmp/bench-XXXXXX.log)

    log "Test: ${label} | ${preset} | ${target_res} | ${codec_out}"

    local start_time=$(date +%s%N)

    $FFMPEG -y -threads "$CPUS" \
        -i "$input" \
        -vf "scale=${target_res}" \
        -c:v "${codec_out}" -preset "${preset}" -crf 23 \
        -c:a aac -b:a 128k \
        -f mp4 /dev/null 2>"$tmpout"

    local end_time=$(date +%s%N)
    local elapsed_ms=$(( (end_time - start_time) / 1000000 ))

    # Parse speed from ffmpeg output
    local speed=$(grep -oP 'speed=\s*\K[\d.]+' "$tmpout" | tail -1)
    local fps=$(grep -oP 'fps=\s*\K[\d.]+' "$tmpout" | tail -1)

    [[ -z "$speed" ]] && speed="0"
    [[ -z "$fps" ]] && fps="0"

    ok "  speed=${speed}x  fps=${fps}  time=${elapsed_ms}ms"

    rm -f "$tmpout"
    echo "${speed}|${fps}|${elapsed_ms}"
}

# --- Parallel Streams Test ---
# Launches N simultaneous transcodes and measures aggregate performance
run_parallel() {
    local input=$1 num_streams=$2 label=$3
    local pids=()
    local speeds=()
    local tmpdir=$(mktemp -d /tmp/bench-parallel-XXXXXX)

    log "Parallel test: ${num_streams} streams | ${label}"

    for i in $(seq 1 "$num_streams"); do
        (
            $FFMPEG -y -threads $(( CPUS / num_streams )) \
                -i "$input" \
                -vf "scale=1280:720" \
                -c:v libx264 -preset fast -crf 23 \
                -c:a aac -b:a 128k \
                -f mp4 /dev/null 2>"${tmpdir}/stream-${i}.log"
        ) &
        pids+=($!)
    done

    # Wait for all
    local all_ok=true
    for pid in "${pids[@]}"; do
        wait "$pid" || all_ok=false
    done

    # Collect results
    local total_speed=0 min_speed=999 count=0
    for i in $(seq 1 "$num_streams"); do
        local s=$(grep -oP 'speed=\s*\K[\d.]+' "${tmpdir}/stream-${i}.log" 2>/dev/null | tail -1)
        [[ -z "$s" ]] && s="0"
        total_speed=$(echo "$total_speed + $s" | bc)
        if (( $(echo "$s < $min_speed" | bc -l) )); then min_speed=$s; fi
        count=$((count+1))
    done

    local avg_speed=$(echo "scale=2; $total_speed / $count" | bc)
    ok "  ${num_streams} streams: avg=${avg_speed}x  min=${min_speed}x  total=${total_speed}x"

    rm -rf "$tmpdir"
    echo "${avg_speed}|${min_speed}|${total_speed}"
}

# --- System Info ---
collect_sysinfo() {
    cat <<EOF
{
  "hostname": "${HOSTNAME}",
  "arch": "${ARCH}",
  "cpus": ${CPUS},
  "cpu_model": "$(lscpu 2>/dev/null | grep 'Model name' | sed 's/.*:\s*//' || echo 'unknown')",
  "memory_gb": $(free -g | awk '/Mem:/{print $2}'),
  "kernel": "$(uname -r)",
  "os": "$(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || echo 'unknown')",
  "ffmpeg_version": "$($FFMPEG -version 2>/dev/null | head -1 | awk '{print $3}' || echo 'unknown')",
  "date": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
}

# --- Main Benchmark Suite ---
main() {
    echo "============================================="
    echo "  Transcoding Benchmark Suite"
    echo "  Host: ${HOSTNAME} (${ARCH})"
    echo "  CPUs: ${CPUS}"
    echo "============================================="
    echo

    # Download/generate samples
    download_samples

    # Collect system info
    local sysinfo=$(collect_sysinfo)
    log "System info collected"

    # Start JSON output
    echo "{" > "$RESULTS_FILE"
    echo "  \"system\": ${sysinfo}," >> "$RESULTS_FILE"
    echo "  \"tests\": [" >> "$RESULTS_FILE"

    local first=true

    # === TEST 1: Single stream, various resolutions ===
    log "=== Test 1: Single Stream Transcoding ==="

    for sample in 1080p_h264 1080p_hevc 4k_h264; do
        local input="${SAMPLE_DIR}/${sample}.mkv"
        [[ ! -f "$input" ]] && continue

        for target in "1920:1080" "1280:720" "854:480"; do
            for preset in ultrafast fast medium; do
                local result=$(run_transcode "$input" "$preset" "$target" "libx264" "${sample}→${target}@${preset}")
                IFS='|' read -r speed fps elapsed <<< "$result"

                [[ "$first" != "true" ]] && echo "," >> "$RESULTS_FILE"
                first=false

                cat >> "$RESULTS_FILE" <<EOF
    {
      "test": "single_stream",
      "input": "${sample}",
      "target_res": "${target}",
      "preset": "${preset}",
      "codec_out": "libx264",
      "speed": ${speed},
      "fps": ${fps},
      "elapsed_ms": ${elapsed}
    }
EOF
            done
        done
    done

    # === TEST 2: Parallel streams scaling ===
    log "=== Test 2: Parallel Stream Scaling ==="

    local input_1080="${SAMPLE_DIR}/1080p_h264.mkv"
    if [[ -f "$input_1080" ]]; then
        for n in 1 2 4 8; do
            [[ $n -gt $MAX_STREAMS ]] && break
            local result=$(run_parallel "$input_1080" "$n" "1080p→720p x${n}")
            IFS='|' read -r avg min total <<< "$result"

            echo "," >> "$RESULTS_FILE"
            cat >> "$RESULTS_FILE" <<EOF
    {
      "test": "parallel_streams",
      "input": "1080p_h264",
      "target_res": "1280:720",
      "num_streams": ${n},
      "avg_speed": ${avg},
      "min_speed": ${min},
      "total_speed": ${total}
    }
EOF
        done
    fi

    # === TEST 3: Codec comparison (if HEVC sample available) ===
    log "=== Test 3: Codec Output Comparison ==="

    if [[ -f "$input_1080" ]]; then
        for codec in libx264 libx265; do
            local result=$(run_transcode "$input_1080" "medium" "1920:1080" "$codec" "1080p→1080p@${codec}")
            IFS='|' read -r speed fps elapsed <<< "$result"

            echo "," >> "$RESULTS_FILE"
            cat >> "$RESULTS_FILE" <<EOF
    {
      "test": "codec_comparison",
      "input": "1080p_h264",
      "target_res": "1920:1080",
      "preset": "medium",
      "codec_out": "${codec}",
      "speed": ${speed},
      "fps": ${fps},
      "elapsed_ms": ${elapsed}
    }
EOF
        done
    fi

    # Close JSON
    echo "" >> "$RESULTS_FILE"
    echo "  ]" >> "$RESULTS_FILE"
    echo "}" >> "$RESULTS_FILE"

    # === Generate Prometheus metrics ===
    generate_prom_metrics

    echo
    echo "============================================="
    ok "Results: ${RESULTS_FILE}"
    ok "Prometheus metrics: ${PROM_FILE}"
    echo "============================================="
}

# --- Prometheus Metrics Export ---
generate_prom_metrics() {
    log "Generating Prometheus metrics..."

    cat > "$PROM_FILE" <<EOF
# HELP transcode_bench_speed Transcoding speed multiplier (Xx realtime)
# TYPE transcode_bench_speed gauge
# HELP transcode_bench_fps Transcoding frames per second
# TYPE transcode_bench_fps gauge
# HELP transcode_bench_elapsed_ms Transcoding elapsed time in milliseconds
# TYPE transcode_bench_elapsed_ms gauge
# HELP transcode_bench_parallel_avg_speed Average speed across parallel streams
# TYPE transcode_bench_parallel_avg_speed gauge
# HELP transcode_bench_parallel_min_speed Minimum speed across parallel streams
# TYPE transcode_bench_parallel_min_speed gauge
# HELP transcode_bench_info System information
# TYPE transcode_bench_info gauge
transcode_bench_info{hostname="${HOSTNAME}",arch="${ARCH}",cpus="${CPUS}"} 1
EOF

    # Parse results JSON and generate metrics
    python3 -c "
import json, sys
with open('${RESULTS_FILE}') as f:
    data = json.load(f)
host = data['system']['hostname']
arch = data['system']['arch']
for t in data['tests']:
    if t['test'] == 'single_stream':
        print(f'transcode_bench_speed{{hostname=\"{host}\",arch=\"{arch}\",input=\"{t[\"input\"]}\",target=\"{t[\"target_res\"]}\",preset=\"{t[\"preset\"]}\",codec=\"{t[\"codec_out\"]}\"}} {t[\"speed\"]}')
        print(f'transcode_bench_fps{{hostname=\"{host}\",arch=\"{arch}\",input=\"{t[\"input\"]}\",target=\"{t[\"target_res\"]}\",preset=\"{t[\"preset\"]}\",codec=\"{t[\"codec_out\"]}\"}} {t[\"fps\"]}')
        print(f'transcode_bench_elapsed_ms{{hostname=\"{host}\",arch=\"{arch}\",input=\"{t[\"input\"]}\",target=\"{t[\"target_res\"]}\",preset=\"{t[\"preset\"]}\",codec=\"{t[\"codec_out\"]}\"}} {t[\"elapsed_ms\"]}')
    elif t['test'] == 'parallel_streams':
        print(f'transcode_bench_parallel_avg_speed{{hostname=\"{host}\",arch=\"{arch}\",streams=\"{t[\"num_streams\"]}\"}} {t[\"avg_speed\"]}')
        print(f'transcode_bench_parallel_min_speed{{hostname=\"{host}\",arch=\"{arch}\",streams=\"{t[\"num_streams\"]}\"}} {t[\"min_speed\"]}')
    elif t['test'] == 'codec_comparison':
        print(f'transcode_bench_speed{{hostname=\"{host}\",arch=\"{arch}\",input=\"{t[\"input\"]}\",target=\"{t[\"target_res\"]}\",preset=\"{t[\"preset\"]}\",codec=\"{t[\"codec_out\"]}\"}} {t[\"speed\"]}')
" >> "$PROM_FILE" 2>/dev/null || warn "Prometheus metric generation failed (python3 needed)"

    ok "Prometheus metrics written to ${PROM_FILE}"
}

main "$@"
