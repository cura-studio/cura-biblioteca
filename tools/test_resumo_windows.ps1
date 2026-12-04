# Resumo final amigavel do console (install.ps1, bloco "resumo") e a marca de
# auto-update indisponivel que a tela final do Setup.exe le.
# Isolated function tests: never dot-source the installer (its main flow is live).
# Arquivo so ASCII de proposito: os trechos com acento sao montados por codigo
# de caractere, entao o teste tambem prova que o install.ps1 (UTF-8 com BOM)
# entrega o texto certo no Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '../scripts/install.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($fn in $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
# Coletor: o resumo so imprime. No PowerShell 5.1 o Write-Host vai para o fluxo de
# informacao (6), entao 6>&1 devolve cada linha como objeto, sem trocar o cmdlet.
function Invoke-Summary {
    param([hashtable]$Params)
    $records = & { Write-CuraSuccessSummary @Params } 6>&1
    $script:Out = @($records | ForEach-Object { [string]$_ })
}
function Assert($Condition, $Label) {
    if (-not $Condition) { throw "FAIL: $Label`n$($script:Out -join [Environment]::NewLine)" }
    $script:Assertions++
}
$script:Assertions = 0
$script:Out = @()

$a = [string][char]0x00E3   # a-til (nao, atualizacao)
$aa = [string][char]0x00E1  # a-agudo (esta, automatica)
$c = [string][char]0x00E7   # c-cedilha
$o = [string][char]0x00F5   # o-til (versoes, Extensoes)
$ce = [string][char]0x00EA  # e-circunflexo (voce)
$i = [string][char]0x00ED   # i-agudo (possivel)

function Has($text, $label) { Assert ((($script:Out -join "`n").Contains($text))) "faltou no resumo: $label" }
function Hasnt($text, $label) { Assert (-not (($script:Out -join "`n").Contains($text))) "nao devia estar no resumo: $label" }
function Reset-Out { $script:Out = @() }

$tempBase = [IO.Path]::GetTempPath()
if (Test-Path '/private/tmp' -PathType Container) { $tempBase = '/private/tmp' }
$fixture = Join-Path $tempBase ('cura-resumo-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $log = 'C:\Users\aluno\AppData\Local\CURA-Biblioteca\install.log'
    $root = 'C:\Users\aluno\Downloads\00_ORGANIZA' + $c + $a + 'O PASTA'
    $ps = 'C:\Users\Public\CURA-Biblioteca\photoshop'

    # 1) instalacao completa
    Reset-Out
    Invoke-Summary @{ PluginSummary = 'cura | ferramentas v1.3.0'; VersionsList = '2025, 2026'; FontsCount = 17; TemplateCount = 2; OrganizacaoRoot = $root; PhotoshopCount = 3; PhotoshopDir = $ps; BelowMinNote = ''; LogPath = $log }
    Has ('tudo pronto! a biblioteca cura est' + $aa + ' instalada') 'titulo'
    Has '- plugin cura | ferramentas v1.3.0 instalado no SketchUp 2025, 2026' 'plugin e versoes'
    Has ('- template CURA instalado em 2 vers' + $o + 'es do SketchUp') 'template em varias versoes'
    Has ('- pasta de organiza' + $c + $a + 'o criada em: ' + $root) 'pasta de organizacao'
    Has '- 17 fontes instaladas' 'fontes'
    Has '- cura upscaler instalado para o Photoshop' 'upscaler'
    Has ('atualiza' + $c + $a + 'o autom' + $aa + 'tica') 'secao de atualizacao automatica'
    Has 'a biblioteca se atualiza sozinha' 'promessa de atualizacao'
    Has ('voc' + $ce + ' n' + $a + 'o precisa rodar este instalador de novo') 'nao precisa reinstalar'
    Has ('1. abra o SketchUp e confira o menu Extens' + $o + 'es') 'passo 1'
    Has '2. se alguma fonte' 'passo 2 (fontes)'
    Has '3. pra ligar o atalho F2 do cura upscaler' 'passo 3 (upscaler)'
    Has ($ps + '\instalar-cura-upscaler.jsx') 'caminho do bootstrap do upscaler'
    Has ('log: ' + $log) 'caminho do log'
    Hasnt ('aten' + $c + $a + 'o:') 'sem aviso de versao antiga'
    Hasnt 'nao foi possivel ativar' 'nao diz que o auto-update falhou'

    # 2) pouco para dizer: uma fonte, um template, sem pasta nova, sem upscaler
    Reset-Out
    Invoke-Summary @{ PluginSummary = 'cura | ferramentas v1.3.0'; VersionsList = '2026'; FontsCount = 1; TemplateCount = 1; OrganizacaoRoot = ''; PhotoshopCount = 0; PhotoshopDir = $ps; BelowMinNote = ''; LogPath = $log }
    Has '- 1 fonte instalada' 'singular de fonte'
    Has '- template CURA instalado (seu modelo' 'template em uma versao'
    Hasnt 'pasta de organiza' 'sem pasta quando nao foi criada agora'
    Hasnt 'cura upscaler instalado' 'sem upscaler'
    Hasnt '3. ' 'so dois passos'

    # 3) auto-update indisponivel: nao promete
    Reset-Out
    Invoke-Summary @{ PluginSummary = 'cura | ferramentas v1.3.0'; VersionsList = '2026'; FontsCount = 0; TemplateCount = 0; OrganizacaoRoot = ''; PhotoshopCount = 0; PhotoshopDir = $ps; UpdaterFailed = $true; BelowMinNote = ''; LogPath = $log }
    Hasnt 'a biblioteca se atualiza sozinha' 'nao promete atualizacao sozinha quando falhou'
    Has ('n' + $a + 'o foi poss' + $i + 'vel ativar neste computador') 'diz que nao foi possivel ativar'
    Has 'rode este instalador de novo quando o suporte avisar' 'orienta reinstalar'

    # 4) SketchUp antigo mantido sem atualizacao
    Reset-Out
    Invoke-Summary @{ PluginSummary = 'cura | ferramentas v1.3.0'; VersionsList = '2026'; FontsCount = 0; TemplateCount = 0; OrganizacaoRoot = ''; PhotoshopCount = 0; PhotoshopDir = $ps; BelowMinNote = 'o cura | ferramentas continua no SketchUp 2017.'; LogPath = $log }
    Has ('aten' + $c + $a + 'o: o cura | ferramentas continua no SketchUp 2017.') 'aviso de versao antiga'

    # 5) plugin de outro canal (Extension Warehouse): nao afirma que instalou plugin
    Reset-Out
    Invoke-Summary @{ PluginSummary = ''; VersionsList = '2026'; FontsCount = 0; TemplateCount = 0; OrganizacaoRoot = ''; PhotoshopCount = 0; PhotoshopDir = $ps; BelowMinNote = ''; LogPath = $log }
    Has 'Extension Warehouse' 'cita a Warehouse'
    Hasnt 'instalado no SketchUp' 'nao afirma que instalou o plugin'
    Hasnt 'abra o SketchUp e confira' 'nao manda abrir o menu'
    Has ('nenhum: est' + $aa + ' tudo certo') 'sem proximos passos'

    # 5b) pasta de organizacao que ja estava no lugar (reinstalacao): diz "ja esta em", nao "criada"
    Invoke-Summary @{ PluginSummary = 'cura | ferramentas v1.3.0'; VersionsList = '2026'; FontsCount = 0; TemplateCount = 0; OrganizacaoRoot = $root; OrganizacaoStatus = 'existe'; PhotoshopCount = 0; PhotoshopDir = $ps; BelowMinNote = ''; LogPath = $log }
    Has ('- pasta de organiza' + $c + $a + 'o j' + $aa + ' est' + $aa + ' em: ' + $root) 'pasta que ja existia'
    Hasnt 'criada em:' 'nao diz que criou'

    # 6) sem emoji
    $text = $script:Out -join "`n"
    Assert (-not ($text -match '[\uD83C-\uD83E][\uDC00-\uDFFF]')) 'sem emoji no resumo'

    # 7) marca de auto-update indisponivel (a tela final do Setup.exe le este arquivo)
    $state = Join-Path $fixture 'state'
    New-Item -ItemType Directory -Path $state | Out-Null
    $marker = Join-Path $state 'updater.falhou'
    Set-CuraUpdaterMarker -AppDataDir $state -Failed $true
    Assert (Test-Path -LiteralPath $marker) 'marca criada quando o auto-update falhou'
    Set-CuraUpdaterMarker -AppDataDir $state -Failed $true
    Assert (Test-Path -LiteralPath $marker) 'criar de novo nao falha'
    Set-CuraUpdaterMarker -AppDataDir $state -Failed $false
    Assert (-not (Test-Path -LiteralPath $marker)) 'marca some quando o auto-update voltou a funcionar'
    Set-CuraUpdaterMarker -AppDataDir $state -Failed $false
    Assert (-not (Test-Path -LiteralPath $marker)) 'remover sem marca nao falha'
    Set-CuraUpdaterMarker -AppDataDir (Join-Path $fixture 'pasta-que-nao-existe') -Failed $true
    Assert $true 'pasta de estado inexistente nunca derruba a instalacao'

    # 8) fiacao: o fluxo principal usa o resumo novo, Register-CuraUpdater atualiza a marca
    #    e a linha "resumo: ok / ..." continua no log de suporte
    $textSrc = Get-Content -LiteralPath $source -Raw -Encoding UTF8
    $iReg = $textSrc.IndexOf('Set-CuraUpdaterMarker -AppDataDir $AppDataDir -Failed ([bool]$script:UpdaterFailed)')
    Assert ($iReg -gt 0) 'Register-CuraUpdater atualiza a marca'
    $iSum = $textSrc.IndexOf('Write-CuraSuccessSummary -PluginSummary')
    $iLog = $textSrc.IndexOf('resumo: ok / {1}')
    Assert ($iSum -gt 0 -and $iLog -gt 0 -and $iLog -lt $iSum) 'a linha de log de suporte vem antes do resumo'
    Assert (-not $textSrc.Contains('Write-Host "ok / $msg"')) 'a linha unica antiga saiu do caminho de sucesso'
}
finally {
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output "ok: resumo (Windows) - $($script:Assertions) assercoes"
