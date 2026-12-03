#!/bin/bash
# Pasta de organizacao do cura nos Downloads (install.sh, bloco "organizacao").
# Roda a funcao real num perfil de teste proprio; nunca toca o HOME nem o
# Downloads de verdade. Compativel com bash 3.2 (o do macOS).
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(mktemp -d /private/tmp/cura-organizacao-test.XXXXXX)"
trap 'chmod -R u+rwX "$ROOT" 2>/dev/null || true; rm -rf -- "$ROOT"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# extrai so o bloco entre os marcadores; sem o bloco o teste nao tem o que provar
sed -n '/^# >>> organizacao/,/^# <<< organizacao/p' "$REPO/scripts/install.sh" > "$ROOT/organizacao.sh"
[ -s "$ROOT/organizacao.sh" ] || fail "bloco organizacao nao encontrado em install.sh"

NAME="00_ORGANIZAÇÃO PASTA"
EXPECTED=(
  "01_Recebidos"
  "02_Referências"
  "03_Desenvolvimento"
  "03_Desenvolvimento/01_2D_Desenhos 2D"
  "03_Desenvolvimento/01_2D_Desenhos 2D/01_Valorizadas"
  "03_Desenvolvimento/01_2D_Desenhos 2D/02_Apoio"
  "03_Desenvolvimento/01_2D_Desenhos 2D/03_Superados"
  "03_Desenvolvimento/02_3D_Desenhos 3D"
  "03_Desenvolvimento/02_3D_Desenhos 3D/01_Apoio"
  "03_Desenvolvimento/02_3D_Desenhos 3D/02_Superados"
  "03_Desenvolvimento/03_CR_Croquis"
  "03_Desenvolvimento/04_DG_Diagrama"
  "03_Desenvolvimento/05_TX_Texto e Tabelas"
  "03_Desenvolvimento/06_IM_Imagens"
  "04_Apresentação"
  "04_Apresentação/01_Peças Graficas"
  "04_Apresentação/02_Pranchas e Cadernos"
  "05_Entrega"
)

# roda install_organizacao com DOWNLOADS_DIR dado, num subshell isolado
run_org() { # $1=downloads $2=case_root ; devolve rc na saida e escreve $2/run.log
  local downloads="$1" case_root="$2"
  (
    set -Eeuo pipefail
    CURA_STATE_DIR="$case_root/state"; LOG_PATH="$case_root/run.log"; DOWNLOADS_DIR="$downloads"
    mkdir -p "$CURA_STATE_DIR"
    ITEM_LABELS=(); ITEM_PATHS=()
    log() { printf '%s\n' "$*" >> "$LOG_PATH"; }
    warn() { log "$*"; }
    say() { log "$*"; }
    SUMMARY_ITEMS=()
    summary_add() { SUMMARY_ITEMS+=("$1"); }
    source "$ROOT/organizacao.sh"
    install_organizacao_ran=1
    install_organizacao
    [ "${#ITEM_PATHS[@]}" -eq 0 ] || { echo "snapshot recebeu item" >&2; exit 9; }
    if [ "${#SUMMARY_ITEMS[@]}" -gt 0 ]; then printf '%s\n' "${SUMMARY_ITEMS[@]}" > "$case_root/summary.txt"; fi
  )
}

assert_tree() { # $1=raiz
  local rel
  [ -d "$1" ] || fail "raiz ausente: $1"
  for rel in "${EXPECTED[@]}"; do [ -d "$1/$rel" ] || fail "faltou: $rel"; done
  local n; n="$(find "$1" -type d | wc -l | tr -d ' ')"
  [ "$n" -eq $(( ${#EXPECTED[@]} + 1 )) ] || fail "pastas a mais ou a menos: $n (esperado $(( ${#EXPECTED[@]} + 1 )))"
}

# 1) instalacao nova: arvore completa, marcador, nada no snapshot, nome exato
C="$ROOT/c1"; mkdir -p "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"
[ -f "$C/state/organizacao.criada" ] || fail "marcador nao gravado"
grep -q "^pasta de organização criada em: $C/Downloads/$NAME\$" "$C/summary.txt" || fail "o resumo nao recebeu o item da pasta criada"
# o nome em disco bate byte a byte com o do pacote 8.0/9.0 (normalizacao incluida)
ls "$C/Downloads" | grep -qx "$NAME" || fail "nome da raiz diferente do esperado"

# 2) segunda rodada: nao recria o que o aluno apagou
rm -rf "$C/Downloads/$NAME/02_Referências"
run_org "$C/Downloads" "$C"
[ ! -e "$C/Downloads/$NAME/02_Referências" ] || fail "recriou pasta que o aluno apagou"
grep -q "já criada em rodada anterior" "$C/run.log" || fail "nao registrou o pulo"

# 3) conteudo do aluno nunca e tocado (mesmo sem marcador, com a raiz ja existente)
C="$ROOT/c3"; mkdir -p "$C/Downloads/$NAME/01_Recebidos"
printf 'projeto do aluno' > "$C/Downloads/$NAME/01_Recebidos/trabalho.txt"
run_org "$C/Downloads" "$C"
[ "$(cat "$C/Downloads/$NAME/01_Recebidos/trabalho.txt")" = "projeto do aluno" ] || fail "arquivo do aluno alterado"
assert_tree_count="$(find "$C/Downloads/$NAME" -type d | wc -l | tr -d ' ')"
[ "$assert_tree_count" -eq $(( ${#EXPECTED[@]} + 1 )) ] || fail "completar pasta existente falhou"

# 4) sem Downloads: nao cria Downloads, nao grava marcador, nao falha
C="$ROOT/c4"; mkdir -p "$C"
run_org "$C/Downloads-que-nao-existe" "$C"
[ ! -e "$C/Downloads-que-nao-existe" ] || fail "criou a pasta Downloads"
[ ! -e "$C/state/organizacao.criada" ] || fail "gravou marcador sem criar nada"
grep -q "Downloads não encontrada" "$C/run.log" || fail "nao avisou no log"

# 5) DOWNLOADS_DIR vazio (harness sem a variavel): pula em silencio
C="$ROOT/c5"; mkdir -p "$C"
run_org "" "$C"
[ ! -e "$C/state/organizacao.criada" ] || fail "criou com DOWNLOADS_DIR vazio"

# 6) usuario com acento e espaco no caminho (o caso do aluno com "Rogério" no perfil)
C="$ROOT/c6/Rogério Filho"; mkdir -p "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"

# 7) sem permissao: nao quebra a instalacao, nao grava marcador, tenta de novo depois
C="$ROOT/c7"; mkdir -p "$C/Downloads"; chmod 555 "$C/Downloads"
run_org "$C/Downloads" "$C" || fail "falha de permissao derrubou a funcao"
[ ! -e "$C/state/organizacao.criada" ] || fail "gravou marcador apesar da falha"
grep -q "incompleta\|não consegui criar" "$C/run.log" || fail "falha nao foi registrada"
chmod 755 "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"

# 8) a chamada em do_install existe, depois dos templates, e nao derruba a instalacao
awk '/^install_templates$/ {t=NR} /^  install_templates$/ {t=NR} /install_organizacao \|\| true/ {o=NR} END {exit !(t && o && o > t)}' "$REPO/scripts/install.sh" \
  || fail "install_organizacao || true ausente ou antes de install_templates"
# e o bloco nunca registra no snapshot nem remove nada
if sed -n '/^# >>> organizacao/,/^# <<< organizacao/p' "$REPO/scripts/install.sh" | grep -nE 'ITEM_(PATHS|LABELS)\+=|rm -|rmdir'; then
  fail "o bloco organizacao nao pode registrar item nem remover nada"
fi

echo "ok: organizacao (Mac) — 8 grupos de checagem"
