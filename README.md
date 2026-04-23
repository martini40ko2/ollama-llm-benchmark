# ollama_benchmark.sh

Skrypt Bash do benchmarkowania modeli LLM uruchomionych lokalnie w [Ollama](https://ollama.com). Mierzy wydajność przetwarzania promptów (prompt processing) oraz generowania tokenów (token generation), a wyniki prezentuje w tabeli i kolorowych wykresach słupkowych w terminalu.

---

## Wymagania

- Linux (Ubuntu / Debian lub kompatybilny)
- [Ollama](https://ollama.com) uruchomione lokalnie (`ollama serve`)
- Co najmniej jeden pobrany model (`ollama pull <model>`)
- Narzędzia systemowe: `curl`, `jq`, `bc`, `awk`

Instalacja zależności:

```bash
sudo apt install curl jq bc awk
```

---

## Instalacja

```bash
# Pobierz skrypt
curl -O https://github.com/martini40ko2/ollama-llm-benchmark/blob/main/ollama_benchmark.sh # lub skopiuj ręcznie

# Nadaj uprawnienia do wykonania
chmod +x ollama_benchmark.sh
```

---

## Użycie

```bash
./ollama_benchmark.sh [model1] [model2] ...
```

Jeśli nie podasz nazw modeli, skrypt automatycznie wykryje i przetestuje **wszystkie modele** dostępne w Ollama.

### Przykłady

```bash
# Testuj wszystkie dostępne modele
./ollama_benchmark.sh

# Testuj wybrane modele
./ollama_benchmark.sh llama3 mistral gemma4

# 5 powtórzeń każdego testu + zapis wyników do CSV
REPEAT=5 OUTFILE=wyniki.csv ./ollama_benchmark.sh

# Węższa szerokość słupków na wykresie
BAR_WIDTH=40 ./ollama_benchmark.sh llama3 mistral

# Zdalna instancja Ollama
OLLAMA_HOST=http://192.168.1.10:11434 ./ollama_benchmark.sh

# Pomoc
./ollama_benchmark.sh --help
```

---

## Zmienne środowiskowe

| Zmienna | Domyślna wartość | Opis |
|---|---|---|
| `OLLAMA_HOST` | `http://localhost:11434` | Adres instancji Ollama |
| `REPEAT` | `3` | Liczba powtórzeń każdego testu (wyniki są uśredniane) |
| `TIMEOUT` | `300` | Maksymalny czas oczekiwania na odpowiedź [sekundy] |
| `OUTFILE` | *(brak)* | Ścieżka do pliku CSV z wynikami |
| `BAR_WIDTH` | `50` | Szerokość słupka na wykresie [znaki] |

---

## Testy

Skrypt wykonuje pięć standardowych testów wydajności:

| Test | Typ | Opis |
|---|---|---|
| `pp1024` | Prompt Processing | Przetwarzanie promptu o długości 1 024 tokenów |
| `pp4096` | Prompt Processing | Przetwarzanie promptu o długości 4 096 tokenów |
| `pp32768` | Prompt Processing | Przetwarzanie promptu o długości 32 768 tokenów |
| `pp65536` | Prompt Processing | Przetwarzanie promptu o długości 65 536 tokenów |
| `tg512` | Token Generation | Generowanie 512 tokenów odpowiedzi |

**Prompt Processing (pp)** — mierzy szybkość przetwarzania (prefill) kontekstu wejściowego. Wynik pochodzi z pól `prompt_eval_count` i `prompt_eval_duration` zwracanych przez API Ollama.

**Token Generation (tg)** — mierzy szybkość generowania tokenów wyjściowych. Wynik pochodzi z pól `eval_count` i `eval_duration`.

Jednostką wyników jest **t/s** (tokenów na sekundę).

---

## Wyniki

### Tabela

Po zakończeniu testów wyświetlana jest tabela z kolumnami:

```
Model                               Rozmiar    Parametry    Test              t/s
─────────────────────────────────────────────────────────────────────────────────
gemma4:latest                       8.9 GB     8.0B         pp1024    6591.97 t/s
gemma4:latest                       8.9 GB     8.0B         pp4096    6467.72 t/s
gemma4:latest                       8.9 GB     8.0B         pp32768   6433.86 t/s
gemma4:latest                       8.9 GB     8.0B         pp65536   6206.06 t/s
gemma4:latest                       8.9 GB     8.0B         tg512      109.03 t/s
```

Kolumna `t/s` jest kolorowana progowo:

| Kolor | Próg |
|---|---|
| 🟢 Zielony | ≥ 50 t/s |
| 🟡 Żółty | 20 – 49 t/s |
| 🔴 Czerwony | < 20 t/s |

### Wykresy słupkowe

Po tabeli skrypt rysuje poziome wykresy słupkowe — osobny wykres dla każdego testu, z wszystkimi modelami na jednym wykresie. Słupki są skalowane proporcjonalnie do najlepszego wyniku w danym teście.

```
═══════════════════════════════════════════════════════════════════════
  PORÓWNANIE MODELI — WYKRESY
═══════════════════════════════════════════════════════════════════════

  pp1024
  ──────────────────────────────────────────────────────────────────
  gemma4:latest                │ ████████████████████████  6591.97 t/s
  llama3:latest                │ ██████████████            4230.10 t/s
  mistral:latest               │ █████████                 2845.60 t/s
                                 ──────────────────  0 ··· 6591 t/s

  tg512
  ──────────────────────────────────────────────────────────────────
  gemma4:latest                │ ████████████████████████   109.03 t/s
  llama3:latest                │ █████████████               62.40 t/s
  mistral:latest               │ ████████                    35.90 t/s
                                 ──────────────────  0 ··· 109 t/s

  Legenda:
  ██  gemma4:latest
  ██  llama3:latest
  ██  mistral:latest
```

Każdy model otrzymuje osobny kolor (do 8 modeli jednocześnie, potem cyklicznie).

### Eksport CSV

Gdy ustawiona jest zmienna `OUTFILE`, wyniki są na bieżąco zapisywane do pliku CSV:

```
model,rozmiar,parametry,test,tps
gemma4:latest,8.9 GB,8.0B,pp1024,6591.97
gemma4:latest,8.9 GB,8.0B,pp4096,6467.72
...
```

---

## Jak działa pomiar

1. Dla testów **pp\*** skrypt generuje losowy tekst o zadanej długości (1 token ≈ 4 znaki), wysyła go jako prompt z `num_predict: 1` i odczytuje `prompt_eval_duration` z odpowiedzi API.
2. Dla testu **tg512** skrypt wysyła minimalny prompt i zleca wygenerowanie 512 tokenów, a następnie odczytuje `eval_duration`.
3. Każdy test jest powtarzany `REPEAT` razy, a wynik końcowy to **średnia arytmetyczna** z wszystkich pomyślnych prób.
4. Payload JSON dla dużych promptów jest zapisywany do pliku tymczasowego (`/tmp/ollama_bench_*.tmp`) i przekazywany do `curl` przez `--data-binary @plik`, co omija limit rozmiaru listy argumentów systemu operacyjnego.

---

## Licencja

MIT — używaj swobodnie.
