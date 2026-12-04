#!/bin/bash
# Pasta de organizacao do cura nos Downloads (install.sh, bloco "organizacao").
# Regra (Joao, 04/12/2026): TODA rodada do instalador, manual ou auto-update, cria a
# pasta de novo se ela nao existir mais; se existe, nao toca em nada.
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
run_org() { # $1=downloads $2=case_root [$3=1 para rodada do auto-update (--quiet)]
  local downloads="$1" case_root="$2" quiet="${3:-0}"
  rm -f "$case_root/summary.txt"
  (
    set -Eeuo pipefail
    CURA_STATE_DIR="$case_root/state"; LOG_PATH="$case_root/run.log"; DOWNLOADS_DIR="$downloads"; QUIET="$quiet"
    mkdir -p "$CURA_STATE_DIR"
    ITEM_LABELS=(); ITEM_PATHS=()
    log() { printf '%s\n' "$*" >> "$LOG_PATH"; }
    warn() { log "$*"; }
    say() { log "$*"; }
    SUMMARY_ITEMS=()
    summary_add() { SUMMARY_ITEMS+=("$1"); }
    source "$ROOT/organizacao.sh"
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
says() { grep -qxF -- "$1" "$2/summary.txt" || fail "resumo sem a linha: $1"; }

# 1) instalacao nova: arvore completa, nome exato, nada no snapshot, aluno avisado
C="$ROOT/c1"; mkdir -p "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"
says "pasta de organização criada em: $C/Downloads/$NAME" "$C"
ls "$C/Downloads" | grep -qx "$NAME" || fail "nome da raiz diferente do esperado"
[ ! -e "$C/state/organizacao.criada" ] || fail "nao deve mais existir marcador de 'uma vez so'"

# 2) rodada com a pasta no lugar: nao toca em nada (nem completa subpasta apagada), mas diz onde esta
rm -rf "$C/Downloads/$NAME/02_Referências"
printf 'projeto' > "$C/Downloads/$NAME/01_Recebidos/trabalho.txt"
run_org "$C/Downloads" "$C"
[ ! -e "$C/Downloads/$NAME/02_Referências" ] || fail "recriou subpasta apagada (a raiz estava no lugar)"
[ "$(cat "$C/Downloads/$NAME/01_Recebidos/trabalho.txt")" = "projeto" ] || fail "arquivo do aluno alterado"
says "pasta de organização já está em: $C/Downloads/$NAME" "$C"
if grep -q "criada em" "$C/summary.txt"; then fail "disse que criou uma pasta que ja existia"; fi

# 3) o caso do Gui: apagou a pasta inteira e reinstalou -> a pasta VOLTA, completa
rm -rf "$C/Downloads/$NAME"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"
says "pasta de organização criada em: $C/Downloads/$NAME" "$C"

# 4) o auto-update (--quiet) tambem recria: "toda vez que rodar"
rm -rf "$C/Downloads/$NAME"
run_org "$C/Downloads" "$C" 1
assert_tree "$C/Downloads/$NAME"
rm -rf "$C/Downloads/$NAME/05_Entrega"
run_org "$C/Downloads" "$C" 1
[ ! -e "$C/Downloads/$NAME/05_Entrega" ] || fail "o auto-update nao pode completar subpasta de uma raiz que existe"

# 5) sem Downloads: nao cria Downloads, nao falha
C="$ROOT/c5"; mkdir -p "$C"
run_org "$C/Downloads-que-nao-existe" "$C"
[ ! -e "$C/Downloads-que-nao-existe" ] || fail "criou a pasta Downloads"
[ ! -e "$C/summary.txt" ] || fail "resumo falou de uma pasta que nao foi criada"
grep -q "Downloads não encontrada" "$C/run.log" || fail "nao avisou no log"
run_org "" "$C"   # DOWNLOADS_DIR vazio (harness sem a variavel): pula em silencio
[ ! -e "$C/summary.txt" ] || fail "criou com DOWNLOADS_DIR vazio"

# 6) usuario com acento e espaco no caminho (o aluno com "Rogério" no perfil)
C="$ROOT/c6/Rogério Filho"; mkdir -p "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"

# 7) sem permissao: nao quebra a instalacao e tenta de novo na proxima rodada
C="$ROOT/c7"; mkdir -p "$C/Downloads"; chmod 555 "$C/Downloads"
run_org "$C/Downloads" "$C" || fail "falha de permissao derrubou a funcao"
[ ! -e "$C/summary.txt" ] || fail "avisou sucesso apesar da falha"
grep -q "incompleta\|não consegui criar" "$C/run.log" || fail "falha nao foi registrada"
chmod 755 "$C/Downloads"
run_org "$C/Downloads" "$C"
assert_tree "$C/Downloads/$NAME"

# 8) fiacao e seguranca estatica
awk '/^  install_templates$/ {t=NR} /install_organizacao \|\| true/ {o=NR} END {exit !(t && o && o > t)}' "$REPO/scripts/install.sh" \
  || fail "install_organizacao || true ausente ou antes de install_templates"
if sed -n '/^# >>> organizacao/,/^# <<< organizacao/p' "$REPO/scripts/install.sh" | grep -nE 'ITEM_(PATHS|LABELS)\+=|rm -|rmdir|organizacao\.criada'; then
  fail "o bloco organizacao nao pode registrar item, remover nada nem usar marcador"
fi

# 9) ramo "nada a fazer" (no-op) do do_install: a rodada MANUAL sem versao nova tambem recria a pasta,
#    e a rodada diaria (--quiet) NAO mexe em nada. A pasta so pode aparecer dentro do guard de modo interativo.
SH="$REPO/scripts/install.sh"
python3 - "$SH" <<'PY' || fail "no-op: a pasta precisa ficar dentro do guard de rodada manual (QUIET != 1)"
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
i = src.index('log "no-op: biblioteca ja na versao')
j = src.index("exit 0", i)
block = src[i:j]
guard = block.index('if [ "$QUIET" != "1" ]; then')
assert "install_organizacao" in block, "no-op nao chama install_organizacao"
assert block.index("install_organizacao") > guard, "install_organizacao fora do guard de modo interativo"
assert "install_organizacao" not in block[:guard], "install_organizacao antes do guard"
# o resumo do no-op imprime o item (criada ou ja esta em)
assert "SUMMARY_ITEMS" in block[guard:], "no-op nao mostra o resultado da pasta"
PY

echo "ok: organizacao (Mac) — 9 grupos de checagem; recria quando nao existe, na rodada manual e na atualizacao; nunca na diaria sem versao nova"
