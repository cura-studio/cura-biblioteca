#!/bin/bash
# Resumo final amigavel do instalador Mac (install.sh, bloco "resumo").
# Roda a funcao real num subshell isolado; sem rede, sem HOME, sem SketchUp.
# Compativel com bash 3.2 (o do macOS).
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(mktemp -d /private/tmp/cura-resumo-test.XXXXXX)"
trap 'rm -rf -- "$ROOT"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

sed -n '/^# >>> resumo/,/^# <<< resumo/p' "$REPO/scripts/install.sh" > "$ROOT/resumo.sh"
[ -s "$ROOT/resumo.sh" ] || fail "bloco resumo nao encontrado em install.sh"

# $1=plugin $2=anos $3=nota de versao antiga ; o resto vem por variaveis de ambiente do caso
render() {
  (
    set -Eeuo pipefail
    C_BOLD=''; C_VERDE=''; C_RESET=''
    LOG_PATH="/Users/aluno/Library/Application Support/CURA-Biblioteca/install.log"
    PHOTOSHOP_DIR="/Users/Shared/CURA-Biblioteca/photoshop"
    BETA_NOTE="esta é uma versão beta."
    SUMMARY_ITEMS=()
    FONTS_INSTALLED_COUNT="${FONTS:-0}"
    PHOTOSHOP_INSTALLED_COUNT="${PS:-0}"
    source "$ROOT/resumo.sh"
    [ -z "${ITEM1:-}" ] || summary_add "$ITEM1"
    [ -z "${ITEM2:-}" ] || summary_add "$ITEM2"
    print_success_summary "$1" "$2" "$3"
  )
}
has() { printf '%s\n' "$OUT" | grep -qF -- "$1" || fail "faltou no resumo: $1"; }
hasnt() { if printf '%s\n' "$OUT" | grep -qF -- "$1"; then fail "nao devia estar no resumo: $1"; fi; }

# 1) instalacao completa (o caso real do Gui: 1 SketchUp, fontes, template, upscaler, pasta)
OUT="$(FONTS=17 PS=3 ITEM1='template CURA instalado (seu modelo padrão não foi alterado)' ITEM2='pasta de organização criada em: /Users/aluno/Downloads/00_ORGANIZAÇÃO PASTA' render 'cura | ferramentas v1.3.0' '2027' '')"
# CONTRATO COM O APP DO DMG: macos/executar.sh decide o texto do aviso final procurando
# "tudo pronto!" na saida do install.sh. Mudar essa frase quebra o aviso do app.
has "tudo pronto! a biblioteca cura está instalada"
has "- plugin cura | ferramentas v1.3.0 instalado no SketchUp 2027"
has "- template CURA instalado (seu modelo padrão não foi alterado)"
has "- pasta de organização criada em: /Users/aluno/Downloads/00_ORGANIZAÇÃO PASTA"
has "- 17 fontes instaladas"
has "- cura upscaler instalado para o Photoshop"
has "atualização automática"
has "a biblioteca se atualiza sozinha"
has "com o SketchUp fechado"
has "você não precisa rodar este instalador de novo"
has "1. abra o SketchUp e confira o menu Extensões > cura | ferramentas"
has "2. pra ligar o atalho F2 do cura upscaler"
has "/Users/Shared/CURA-Biblioteca/photoshop/instalar-cura-upscaler.jsx"
has "log: /Users/aluno/Library/Application Support/CURA-Biblioteca/install.log"
has "esta é uma versão beta."
hasnt "atenção:"
hasnt "nenhum: está tudo certo"

# 2) atualizacao: varias versoes, sem fontes novas nem upscaler, com aviso de versao antiga
OUT="$(FONTS=0 PS=0 ITEM1='' render 'cura | ferramentas v1.3.0' '2025, 2026' ' SketchUp 2017 não recebe mais atualização da biblioteca (mínimo: SketchUp 2018).')"
has "- plugin cura | ferramentas v1.3.0 instalado no SketchUp 2025, 2026"
has "atenção: SketchUp 2017 não recebe mais atualização da biblioteca (mínimo: SketchUp 2018)."
hasnt "fontes instaladas"
hasnt "cura upscaler instalado"
hasnt "2. pra ligar o atalho F2"
has "1. abra o SketchUp e confira o menu Extensões"

# 3) plugin de outro canal (Extension Warehouse): nao afirma que instalou plugin nem manda abrir o menu
OUT="$(FONTS=0 PS=0 render '' '2026' '')"
has "nenhum plugin da Biblioteca foi substituído"
has "Extension Warehouse"
hasnt "instalado no SketchUp"
hasnt "abra o SketchUp e confira"
has "nenhum: está tudo certo"
has "a biblioteca se atualiza sozinha"

# 4) sem emoji nem colorido forcado: so ASCII de controle fora do texto em portugues
OUT="$(FONTS=17 PS=3 render 'cura | ferramentas v1.3.0' '2027' '')"
if printf '%s' "$OUT" | LC_ALL=C grep -qP '[\x{1F300}-\x{1FAFF}]' 2>/dev/null; then fail "emoji no resumo"; fi
if printf '%s' "$OUT" | grep -q $'\033'; then fail "escape ANSI com cores desligadas"; fi

# 5) fiacao em do_install: auto-update registrado ANTES do resumo, resumo so no modo interativo,
#    e o log de suporte "resumo: ok / ..." continua existindo
SH="$REPO/scripts/install.sh"
awk '/^  register_updater$/ {r=NR} /print_success_summary "\$ok_plugins_desc"/ {p=NR} END {exit !(r && p && r < p)}' "$SH" \
  || fail "register_updater precisa vir antes de print_success_summary no caminho de sucesso"
grep -B3 'print_success_summary "\$ok_plugins_desc"' "$SH" | grep -q 'QUIET" != "1"' || fail "resumo precisa ficar atras do guard de modo interativo"
grep -q 'log "resumo: ok / \$msg"' "$SH" || fail "linha de resumo do log sumiu"
# os itens do resumo nascem vazios a cada rodada
grep -A2 '^do_install() {' "$SH" | grep -q 'SUMMARY_ITEMS=()' || fail "do_install precisa zerar SUMMARY_ITEMS"

echo "ok: resumo (Mac) — 5 grupos de checagem"
