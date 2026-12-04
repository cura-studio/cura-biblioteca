-- macos/instalador.applescript — app "Instalar Biblioteca CURA" do DMG.
--
-- Compilado no Mac por macos/build-dmg.sh (osacompile). O app so faz a
-- instalacao/atualizacao; desinstalar e limpar continuam pelo Terminal (README).
-- O trabalho de verdade e do install.sh, rodado pelo macos/executar.sh em
-- segundo plano; aqui ficam so as janelas.
--
-- Regra: so "display alert", "display dialog" e "do shell script". Nada de
-- "tell application ...": isso traria o pedido de Automacao do macOS e exigiria
-- entitlement extra no hardened runtime da notarizacao.

property kLog : "Library/Application Support/CURA-Biblioteca/install.log"

on run
	display alert "Instalar a Biblioteca CURA" message "Instala os plugins, as fontes e o template do método cura em todas as versões do SketchUp deste Mac." & return & return & "Precisa de internet. Depois de instalada, a biblioteca se atualiza sozinha." buttons {"Cancelar", "Instalar"} default button "Instalar" cancel button "Cancelar"

	esperarSketchUpFechado()

	set pasta to do shell script "/usr/bin/mktemp -d -t cura-instalador"
	set ajudante to POSIX path of (path to resource "executar.sh")
	set embutido to POSIX path of (path to resource "install.sh")
	set pid to do shell script "/bin/bash " & quoted form of ajudante & " " & quoted form of pasta & " " & quoted form of embutido & " > /dev/null 2>&1 & echo $!"

	acompanhar(pasta, pid)
	mostrarResultado(pasta)
end run

-- trocar arquivo de plugin com o SketchUp aberto corrompe a sessao: o
-- install.sh so pergunta isso pelo Terminal, entao a pergunta e feita aqui.
on sketchUpAberto()
	try
		do shell script "/usr/bin/pgrep -x SketchUp > /dev/null"
		return true
	on error
		return false
	end try
end sketchUpAberto

on esperarSketchUpFechado()
	repeat while sketchUpAberto()
		display alert "Feche o SketchUp" message "O SketchUp está aberto. Feche-o completamente (⌘Q) e clique em Continuar." buttons {"Cancelar", "Continuar"} default button "Continuar" cancel button "Cancelar" as warning
	end repeat
end esperarSketchUpFechado

on acompanhar(pasta, pid)
	set arqCodigo to quoted form of (pasta & "/codigo")
	set arqSaida to quoted form of (pasta & "/saida.txt")
	set progress total steps to -1
	set progress description to "Instalando a Biblioteca CURA…"
	set progress additional description to "baixando o instalador mais recente"
	repeat
		try
			if (do shell script "[ -f " & arqCodigo & " ] && echo sim || echo nao") is "sim" then exit repeat
			set linha to do shell script "/usr/bin/grep -v -e '^ *$' -e '^ *---' -e '{ cura }' -e '^ *instalador mac' " & arqSaida & " 2>/dev/null | /usr/bin/tail -n 1 | /usr/bin/sed 's/^ *//'; true"
			if linha is not "" then set progress additional description to linha
			delay 0.5
		on error number -128
			-- o aluno clicou em Parar na janela de progresso
			display alert "Interromper a instalação?" message "Se interromper agora, a biblioteca pode ficar pela metade até você abrir este instalador de novo (ele conserta a instalação existente)." buttons {"Interromper", "Continuar instalando"} default button "Continuar instalando" as warning
			if button returned of result is "Interromper" then
				do shell script "filhos=$(/usr/bin/pgrep -P " & pid & "); [ -n \"$filhos\" ] && /bin/kill -TERM $filhos; /bin/kill -TERM " & pid & "; true"
				do shell script "/bin/rm -rf " & quoted form of pasta
				error number -128
			end if
		end try
	end repeat
end acompanhar

on mostrarResultado(pasta)
	set codigo to (do shell script "/bin/cat " & quoted form of (pasta & "/codigo")) as integer
	set titulo to do shell script "/bin/cat " & quoted form of (pasta & "/titulo.txt")
	set mensagem to do shell script "/bin/cat " & quoted form of (pasta & "/mensagem.txt")
	do shell script "/bin/rm -rf " & quoted form of pasta

	if codigo is 0 then
		display alert titulo message mensagem buttons {"Mostrar log", "OK"} default button "OK"
	else if codigo is 1 then
		display alert titulo message mensagem buttons {"Mostrar log", "OK"} default button "OK" as warning
	else
		display alert titulo message mensagem & return & return & "Mande o arquivo de log para o suporte do cura (o botão abaixo mostra onde ele está)." buttons {"Mostrar log", "OK"} default button "Mostrar log" as critical
	end if
	if button returned of result is "Mostrar log" then
		do shell script "/usr/bin/open -R \"$HOME/" & kLog & "\""
	end if
end mostrarResultado
