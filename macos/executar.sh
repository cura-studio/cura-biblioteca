#!/bin/bash
# macos/executar.sh — ajudante do app "Instalar Biblioteca CURA" (DMG).
#
# O app (macos/instalador.applescript) chama este script em segundo plano e
# acompanha os arquivos que ele escreve na pasta de trabalho:
#   saida.txt     stdout+stderr do install.sh (o app mostra a ultima linha
#                 como progresso)
#   origem        "baixado" (install.sh da release latest) ou "embutido"
#   titulo.txt    titulo do aviso final
#   mensagem.txt  texto do aviso final
#   codigo        exit code do install.sh (0/1/2). Escrito POR ULTIMO, com mv
#                 atomico: o app so le os outros arquivos depois que ele existe.
#
# Bootstrapper fino, como o Setup.exe do Windows: baixa sempre o install.sh
# mais recente, e so cai na copia embutida no app se o download falhar (a
# copia embutida tambem baixa manifest e payload da release latest).
#
# Uso: executar.sh <pasta-de-trabalho> <install.sh-embutido>
# Teste: CURA_INSTALL_URL sobrescreve a URL do install.sh.
# bash 3.2 (o do macOS).
set -u

dir="${1:?pasta de trabalho}"
embutido="${2:?install.sh embutido}"
url="${CURA_INSTALL_URL:-https://github.com/cura-studio/cura-biblioteca/releases/latest/download/install.sh}"

cd "$dir" || exit 2
printf '%s\n' "baixando o instalador mais recente" > saida.txt

# so aceita o download se for mesmo o install.sh da biblioteca e se o bash
# conseguir ler o arquivo inteiro (download cortado no meio reprova no -n).
if curl -fsSL --retry 3 --connect-timeout 30 -o install.sh.part "$url" 2>/dev/null \
  && grep -q '^# scripts/install.sh' install.sh.part \
  && /bin/bash -n install.sh.part 2>/dev/null; then
  mv install.sh.part install.sh
  printf '%s\n' baixado > origem
else
  rm -f install.sh.part
  cp "$embutido" install.sh
  printf '%s\n' embutido > origem
fi

# registra no log do aluno de onde veio o install.sh: queda silenciosa pra
# copia embutida (ex. alguem mudou a linha "# scripts/install.sh" do cabecalho,
# que e a marca conferida acima) fica visivel pro suporte.
estado="$HOME/Library/Application Support/CURA-Biblioteca"
mkdir -p "$estado" 2>/dev/null \
  && printf '[%s] app do DMG: install.sh %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(cat origem)" >> "$estado/install.log" 2>/dev/null

# sem terminal: stdin fechado e sem /dev/tty. o install.sh trata isso como
# execucao sem terminal (o mesmo caminho do auto-update diario). o app ja
# esperou o SketchUp fechar antes de chegar aqui.
/bin/bash install.sh < /dev/null >> saida.txt 2>&1
codigo=$?

# texto do aviso final: sem o banner e sem as linhas de separador; o caminho
# do log fica de fora porque o aviso tem o botao "Mostrar log".
limpo() {
  grep -v -e '^ *$' -e '^ *---' -e '{ cura }' -e '^ *instalador mac' -e '^ *log: ' \
    -e '^baixando o instalador mais recente$' saida.txt | sed 's/^ *//'
}
if [ "$codigo" = 0 ] && grep -q 'tudo pronto!' saida.txt; then
  printf '%s\n' "A Biblioteca CURA está instalada" > titulo.txt
  # do "tudo pronto!" em diante, sem a propria linha (ela vira o titulo)
  # sem linhas em branco no comeco e sem brancos repetidos
  sed -n '/tudo pronto!/,$p' saida.txt | sed 1d | grep -v -e '^ *log: ' | sed 's/^  //' \
    | sed '/./,$!d' | cat -s > mensagem.txt
elif [ "$codigo" = 0 ]; then
  printf '%s\n' "Biblioteca CURA" > titulo.txt
  limpo | tail -n 8 > mensagem.txt
elif [ "$codigo" = 1 ]; then
  printf '%s\n' "Instalação concluída com avisos" > titulo.txt
  limpo | tail -n 10 > mensagem.txt
else
  printf '%s\n' "A instalação não deu certo" > titulo.txt
  limpo | tail -n 10 > mensagem.txt
fi

printf '%s\n' "$codigo" > codigo.tmp && mv codigo.tmp codigo
exit 0
