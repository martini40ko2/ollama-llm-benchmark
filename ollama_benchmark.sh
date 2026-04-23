#!/usr/bin/env bash
# =============================================================================
#  ollama_benchmark.sh — Benchmark wydajności modeli LLM w Ollama
#  Testy: pp1024, pp4096, pp32768, pp65536, tg512
#  Po teście: tabela wyników + wykresy słupkowe per test
# =============================================================================

set -euo pipefail

# ── Kolory ────────────────────────────────────────────────────────────────────
RED='\033[0;31m';    GREEN='\033[0;32m';  YELLOW='\033[1;33m'
CYAN='\033[0;36m';   BLUE='\033[0;34m';   MAGENTA='\033[0;35m'
BOLD='\033[1m';      DIM='\033[2m';        NC='\033[0m'

# Paleta kolorów dla modeli na wykresach (cyklicznie)
BAR_COLORS=(
    '\033[0;32m'
    '\033[0;36m'
    '\033[0;33m'
    '\033[0;35m'
    '\033[0;34m'
    '\033[0;31m'
    '\033[1;32m'
    '\033[1;36m'
)

# ── Konfiguracja ──────────────────────────────────────────────────────────────
OLLAMA_HOST="${OLLAMA_HOST:-http://localhost:11434}"
REPEAT="${REPEAT:-3}"
TIMEOUT="${TIMEOUT:-300}"
OUTFILE="${OUTFILE:-}"
BAR_WIDTH="${BAR_WIDTH:-50}"

# ── Testy ─────────────────────────────────────────────────────────────────────
TESTS=(
    "pp1024:pp:1024:1"
    "pp4096:pp:4096:1"
    "pp32768:pp:32768:1"
    "pp65536:pp:65536:1"
    "tg512:tg:1:512"
)

# ── Globalne magazyny wyników ─────────────────────────────────────────────────
declare -A RESULTS
declare -a ALL_MODELS_ORDERED=()

# ── Funkcje pomocnicze ────────────────────────────────────────────────────────
info() { echo -e "${CYAN}▶${NC} $*"; }
ok()   { echo -e "${GREEN}✔${NC} $*"; }
err()  { echo -e "${RED}✘${NC} $*" >&2; }

check_deps() {
    local missing=()
    for cmd in curl jq bc awk; do
        command -v "$cmd" &>/dev/null || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        err "Brakujące zależności: ${missing[*]}"
        err "Zainstaluj je: sudo apt install ${missing[*]}"
        exit 1
    fi
}

check_ollama() {
    if ! curl -sf "${OLLAMA_HOST}/api/tags" &>/dev/null; then
        err "Nie można połączyć się z Ollama pod adresem ${OLLAMA_HOST}"
        err "Uruchom Ollama: ollama serve"
        exit 1
    fi
    ok "Połączono z Ollama: ${OLLAMA_HOST}"
}

get_models() {
    curl -sf "${OLLAMA_HOST}/api/tags" | jq -r '
        .models[] |
        [.name, (.size // 0 | tostring), (.details.parameter_size // "?")]
        | @tsv
    '
}

gen_prompt() {
    local tokens=$1
    local chars=$(( tokens * 4 ))
    < /dev/urandom tr -dc 'a-z ' | fold -w 6 | head -c "$chars" | tr '\n' ' '
}

fmt_size() {
    local bytes=$1
    if   (( bytes >= 1073741824 )); then printf "%.1f GB" "$(echo "scale=1; $bytes/1073741824" | bc)"
    elif (( bytes >= 1048576    )); then printf "%.1f MB" "$(echo "scale=1; $bytes/1048576"    | bc)"
    else printf "%d B" "$bytes"
    fi
}

run_test() {
    local model=$1 test_type=$2 prompt_tokens=$3 gen_tokens=$4

    local prompt
    prompt=$(gen_prompt "$prompt_tokens")

    local tmp_payload tmp_response
    tmp_payload=$(mktemp /tmp/ollama_bench_payload.XXXXXX)
    tmp_response=$(mktemp /tmp/ollama_bench_response.XXXXXX)

    printf '%s' "$prompt" \
        | jq -Rsc \
            --arg model "$model" \
            --argjson num_predict "$gen_tokens" \
            '{model: $model, prompt: ., stream: false,
              options: {num_predict: $num_predict, temperature: 0, seed: 42}}' \
        > "$tmp_payload"

    curl -sf \
        --max-time "$TIMEOUT" \
        -X POST "${OLLAMA_HOST}/api/generate" \
        -H "Content-Type: application/json" \
        --data-binary "@${tmp_payload}" \
        -o "$tmp_response" 2>/dev/null \
        || { rm -f "$tmp_payload" "$tmp_response"; echo "ERROR"; return; }

    local response
    response=$(cat "$tmp_response")
    rm -f "$tmp_payload" "$tmp_response"

    if [[ "$test_type" == "pp" ]]; then
        local count dur
        count=$(echo "$response" | jq -r '.prompt_eval_count // 0')
        dur=$(echo "$response"   | jq -r '.prompt_eval_duration // 0')
        if (( count > 0 && dur > 0 )); then
            echo "scale=2; ($count / ($dur / 1000000000))" | bc
        else
            echo "N/A"
        fi
    else
        local count dur
        count=$(echo "$response" | jq -r '.eval_count // 0')
        dur=$(echo "$response"   | jq -r '.eval_duration // 0')
        if (( count > 0 && dur > 0 )); then
            echo "scale=2; ($count / ($dur / 1000000000))" | bc
        else
            echo "N/A"
        fi
    fi
}

average_results() {
    local sum=0 n=0
    for v in "$@"; do
        [[ "$v" == "N/A" || "$v" == "ERROR" ]] && continue
        sum=$(echo "scale=4; $sum + $v" | bc)
        (( n++ ))
    done
    if (( n == 0 )); then echo "N/A"; return; fi
    echo "scale=2; $sum / $n" | bc
}

# ── Tabela wyników ────────────────────────────────────────────────────────────
print_header() {
    echo
    printf "${BOLD}"
    printf "%-35s %-10s %-12s %-12s %12s\n" \
        "Model" "Rozmiar" "Parametry" "Test" "t/s"
    printf '%0.s─' {1..85}; echo
    printf "${NC}"
}

print_row() {
    local model=$1 size=$2 params=$3 test=$4 tps=$5
    local color="$NC"
    if [[ "$tps" != "N/A" && "$tps" != "ERROR" ]]; then
        local tps_int; tps_int=$(echo "$tps" | cut -d. -f1)
        (( tps_int >= 50 )) && color="$GREEN"
        (( tps_int >= 20 && tps_int < 50 )) && color="$YELLOW"
        (( tps_int < 20  )) && color="$RED"
    fi
    printf "%-35s %-10s %-12s %-12s ${color}%12s${NC}\n" \
        "$model" "$size" "$params" "$test" "${tps} t/s"
}

print_separator() {
    printf "${DIM}%0.s─${NC}" {1..85}; echo
}

# ── CSV ───────────────────────────────────────────────────────────────────────
init_csv() {
    [[ -z "$OUTFILE" ]] && return
    echo "model,rozmiar,parametry,test,tps" > "$OUTFILE"
    info "Wyniki zapisywane do: $OUTFILE"
}

append_csv() {
    [[ -z "$OUTFILE" ]] && return
    echo "$1,$2,$3,$4,$5" >> "$OUTFILE"
}

# ── Wykresy słupkowe ──────────────────────────────────────────────────────────
draw_chart() {
    local test_name=$1
    shift
    local models=("$@")

    local values=()
    local max_tps=0

    for model in "${models[@]}"; do
        local key="${model}:${test_name}"
        local val="${RESULTS[$key]:-N/A}"
        values+=("$val")
        if [[ "$val" != "N/A" && "$val" != "ERROR" ]]; then
            local vi; vi=$(echo "$val" | cut -d. -f1)
            (( vi > max_tps )) && max_tps=$vi
        fi
    done

    local label_w=28
    local total_w=$(( label_w + BAR_WIDTH + 18 ))

    echo
    printf "  ${BOLD}${CYAN}%-*s${NC}\n" "$total_w" " $test_name"
    printf "  ${DIM}%0.s─${NC}" $(seq 1 "$total_w"); echo

    if (( max_tps == 0 )); then
        echo "  Brak danych"
        return
    fi

    for idx in "${!models[@]}"; do
        local model="${models[$idx]}"
        local val="${values[$idx]}"
        local color_idx=$(( idx % ${#BAR_COLORS[@]} ))
        local bar_color="${BAR_COLORS[$color_idx]}"

        # Skróć etykietę
        local label="${model}"
        if (( ${#label} > label_w )); then
            label="${label:0:$(( label_w - 1 ))}…"
        fi

        if [[ "$val" == "N/A" || "$val" == "ERROR" ]]; then
            printf "  ${DIM}%-*s${NC} │ %s\n" "$label_w" "$label" "N/A"
            continue
        fi

        local tps_int; tps_int=$(echo "$val" | cut -d. -f1)
        local bar_len
        bar_len=$(echo "scale=0; $tps_int * $BAR_WIDTH / $max_tps" | bc)
        (( bar_len < 1 )) && bar_len=1

        local bar; bar=$(printf '%0.s█' $(seq 1 "$bar_len"))

        printf "  ${BOLD}%-*s${NC} │ ${bar_color}%-*s${NC} %8.2f t/s\n" \
            "$label_w" "$label" \
            "$BAR_WIDTH" "$bar" \
            "$val"
    done

    # Oś X
    printf "  %*s   ${DIM}" "$label_w" ""
    printf '%0.s─' $(seq 1 "$BAR_WIDTH")
    printf "  0 ··· %d t/s${NC}\n" "$max_tps"
}

draw_all_charts() {
    local models=("$@")

    echo
    printf "${BOLD}${CYAN}"
    printf '%0.s═' {1..85}; echo
    printf "  PORÓWNANIE MODELI — WYKRESY\n"
    printf '%0.s═' {1..85}
    printf "${NC}\n"

    for test_def in "${TESTS[@]}"; do
        local test_name; test_name=$(echo "$test_def" | cut -d: -f1)
        draw_chart "$test_name" "${models[@]}"
    done

    # Legenda
    echo
    printf "  ${BOLD}Legenda:${NC}\n"
    for idx in "${!models[@]}"; do
        local model="${models[$idx]}"
        local color_idx=$(( idx % ${#BAR_COLORS[@]} ))
        local bar_color="${BAR_COLORS[$color_idx]}"
        printf "  ${bar_color}██${NC}  %s\n" "$model"
    done
    echo
}

# ── MAIN ──────────────────────────────────────────────────────────────────────
main() {
    clear
    echo -e "${BOLD}${CYAN}"
    cat <<'EOF'
  ╔═══════════════════════════════════════════════╗
  ║        OLLAMA LLM  BENCHMARK  SUITE           ║
  ║   pp1024 · pp4096 · pp32768 · pp65536 · tg512 ║
  ╚═══════════════════════════════════════════════╝
EOF
    echo -e "${NC}"

    check_deps
    check_ollama

    local selected_models=("$@")

    local model_lines
    mapfile -t model_lines < <(get_models)

    if [[ ${#model_lines[@]} -eq 0 ]]; then
        err "Brak modeli w Ollama. Pobierz model: ollama pull <model>"
        exit 1
    fi

    local models_to_test=()
    declare -A model_size model_params
    for line in "${model_lines[@]}"; do
        local name size params
        name=$(echo "$line"   | awk -F'\t' '{print $1}')
        size=$(echo "$line"   | awk -F'\t' '{print $2}')
        params=$(echo "$line" | awk -F'\t' '{print $3}')
        model_size["$name"]=$(fmt_size "$size")
        model_params["$name"]="$params"

        if [[ ${#selected_models[@]} -eq 0 ]]; then
            models_to_test+=("$name")
        else
            for sel in "${selected_models[@]}"; do
                [[ "$name" == *"$sel"* ]] && models_to_test+=("$name") && break
            done
        fi
    done

    if [[ ${#models_to_test[@]} -eq 0 ]]; then
        err "Nie znaleziono pasujących modeli: ${selected_models[*]}"
        exit 1
    fi

    info "Modele do przetestowania: ${#models_to_test[@]}"
    info "Powtórzenia każdego testu: ${REPEAT}"
    echo

    init_csv
    print_header

    local last_model=""

    for model in "${models_to_test[@]}"; do
        [[ "$last_model" != "" && "$last_model" != "$model" ]] && print_separator
        last_model="$model"
        ALL_MODELS_ORDERED+=("$model")

        local size="${model_size[$model]:-?}"
        local params="${model_params[$model]:-?}"

        for test_def in "${TESTS[@]}"; do
            local test_name test_type prompt_tok gen_tok
            test_name=$(echo "$test_def"  | cut -d: -f1)
            test_type=$(echo "$test_def"  | cut -d: -f2)
            prompt_tok=$(echo "$test_def" | cut -d: -f3)
            gen_tok=$(echo "$test_def"    | cut -d: -f4)

            local results=()
            for (( i=1; i<=REPEAT; i++ )); do
                printf "\033[2K\r${DIM}  Testuję %s → %s — próba %d/%d...${NC}" \
                    "$model" "$test_name" "$i" "$REPEAT"
                local r; r=$(run_test "$model" "$test_type" "$prompt_tok" "$gen_tok")
                results+=("$r")
            done
            printf "\033[2K\r"

            local avg; avg=$(average_results "${results[@]}")
            RESULTS["${model}:${test_name}"]="$avg"
            print_row "$model" "$size" "$params" "$test_name" "$avg"
            append_csv "$model" "$size" "$params" "$test_name" "$avg"
        done
    done

    print_separator
    echo
    ok "Benchmark zakończony!"
    [[ -n "$OUTFILE" ]] && ok "Wyniki CSV: $OUTFILE"

    draw_all_charts "${ALL_MODELS_ORDERED[@]}"
}

# ── Pomoc ─────────────────────────────────────────────────────────────────────
usage() {
    cat <<EOF
Użycie: $0 [OPCJE] [model1] [model2] ...

Jeśli nie podasz modeli, testowane są WSZYSTKIE modele z Ollama.

Zmienne środowiskowe:
  OLLAMA_HOST   Adres Ollama        (domyślnie: http://localhost:11434)
  REPEAT        Liczba powtórzeń    (domyślnie: 3)
  TIMEOUT       Timeout testu [s]   (domyślnie: 300)
  OUTFILE       Plik CSV z wynikami (domyślnie: brak)
  BAR_WIDTH     Szerokość słupka    (domyślnie: 50)

Przykłady:
  $0                                      # wszystkie modele
  $0 llama3 mistral gemma4               # wybrane modele
  REPEAT=5 OUTFILE=wyniki.csv $0          # 5 powtórzeń + CSV
  BAR_WIDTH=40 $0 llama3 mistral          # węższe słupki
  OLLAMA_HOST=http://192.168.1.10:11434 $0

Testy:
  pp1024   — Prompt Processing  1 024 tokenów
  pp4096   — Prompt Processing  4 096 tokenów
  pp32768  — Prompt Processing 32 768 tokenów
  pp65536  — Prompt Processing 65 536 tokenów
  tg512    — Token Generation     512 tokenów
EOF
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && { usage; exit 0; }

main "$@"