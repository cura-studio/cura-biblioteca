#!/bin/bash
# Ajudante do app do DMG (macos/executar.sh): download, queda pra copia
# embutida e texto do aviso final. Sem rede: curl falso no PATH.
# Compativel com bash 3.2 (o do macOS); roda tambem no Linux.
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cura-app-test.XXXXXX")"
trap 'rm -rf -- "$ROOT"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# a marca que o ajudante exige no download tem que existir no install.sh real;
# sem ela todo app cairia na copia embutida pra sempre, sem ninguem notar
grep -q '^# scripts/install.sh' "$REPO/scripts/install.sh" \
  || fail "scripts/install.sh perdeu a linha '# scripts/install.sh' que macos/executar.sh confere"

mkdir -p "$ROOT/bin" "$ROOT/home"
cat > "$ROOT/bin/curl" <<'C'
#!/bin/bash
out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && { out="$2"; shift; }; shift; done
[ -n "${FAKE_SRC:-}" ] || exit 22
cp "$FAKE_SRC" "$out"
C
chmod +x "$ROOT/bin/curl"
mk() { printf '#!/bin/bash\n# scripts/install.sh — falso\n%s\n' "$2" > "$ROOT/$1"; }
mk ok.sh 'printf "\n  { cura }  biblioteca\n  ----\n\n  tudo pronto! a biblioteca cura está instalada. veja:\n\n    - 17 fontes instaladas\n\n  log: /x/install.log\n"; exit 0'
mk emb.sh 'echo "SketchUp não encontrado — instalando só as fontes."; exit 1'
mk erro.sh 'echo "não deu pra baixar o manifest" >&2; exit 2'
printf '<html>404</html>' > "$ROOT/html.sh"
printf '#!/bin/bash\n# scripts/install.sh\nif then\n' > "$ROOT/cortado.sh"

# $1 = fonte do download ("" = sem internet)
run() {
  W="$(mktemp -d "$ROOT/w.XXXXXX")"
  FAKE_SRC="$1" HOME="$ROOT/home" PATH="$ROOT/bin:$PATH" bash "$REPO/macos/executar.sh" "$W" "$ROOT/emb.sh"
}
check() { [ "$(cat "$W/$1")" = "$2" ] || fail "$3: $1 = '$(cat "$W/$1")', esperado '$2'"; }

run "$ROOT/ok.sh"
check codigo 0 "sucesso"; check origem baixado "sucesso"; check titulo.txt "A Biblioteca CURA está instalada" "sucesso"
[ "$(head -1 "$W/mensagem.txt")" = "  - 17 fontes instaladas" ] || fail "sucesso: mensagem comeca com '$(head -1 "$W/mensagem.txt")'"
if grep -q -e 'log:' -e 'tudo pronto' "$W/mensagem.txt"; then fail "sucesso: mensagem com log/titulo repetido"; fi

for caso in "" "$ROOT/html.sh" "$ROOT/cortado.sh"; do
  run "$caso"
  check origem embutido "queda pra embutida (${caso:-sem internet})"; check codigo 1 "embutida"
  grep -q 'SketchUp não encontrado' "$W/mensagem.txt" || fail "embutida: mensagem sem o motivo"
done
grep -q 'app do DMG: install.sh embutido' "$ROOT/home/Library/Application Support/CURA-Biblioteca/install.log" \
  || fail "queda pra copia embutida nao ficou no install.log"

run "$ROOT/erro.sh"
check codigo 2 "falha"; check titulo.txt "A instalação não deu certo" "falha"
grep -q 'manifest' "$W/mensagem.txt" || fail "falha: mensagem sem o erro do install.sh"

echo "ok: test_app_mac"
