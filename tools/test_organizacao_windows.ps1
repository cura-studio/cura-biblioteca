# Pasta de organizacao do cura nos Downloads (install.ps1, bloco "organizacao").
# Regra (Joao, 04/12/2026): toda rodada do instalador cria a pasta de novo se ela nao existir mais.
# Isolated function tests: never dot-source the installer (its main flow is live).
# Arquivo so ASCII de proposito: os nomes com acento sao montados por codigo de
# caractere, entao o teste tambem prova que o install.ps1 (UTF-8 com BOM) grava
# o nome certo no Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '../scripts/install.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($fn in $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Write-CuraLog { param($LogPath, $Message, [switch]$IsError) $script:Messages += $Message }
function Assert($Condition, $Label) {
    if (-not $Condition) { throw "FAIL: $Label`n$($script:Messages -join [Environment]::NewLine)" }
    $script:Assertions++
}
$script:Assertions = 0
$script:Messages = @()

# 00_ORGANIZA + C-cedilha + A-til + O PASTA
$rootName = '00_ORGANIZA' + [string][char]0x00C7 + [string][char]0x00C3 + 'O PASTA'
$referencias = '02_Refer' + [string][char]0x00EA + 'ncias'
$apresentacao = '04_Apresenta' + [string][char]0x00E7 + [string][char]0x00E3 + 'o'
$expectedDirs = 18   # sem a raiz: 5 de primeiro nivel + 6 em Desenvolvimento + 5 de subpastas + 2 em Apresentacao

function New-Case($name) {
    $dir = Join-Path $script:fixture $name
    New-Item -ItemType Directory -Path (Join-Path $dir 'Downloads') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $dir 'state') -Force | Out-Null
    return [PSCustomObject]@{
        Root      = $dir
        Downloads = (Join-Path $dir 'Downloads')
        Log       = (Join-Path $dir 'state/install.log')
    }
}
function Count-Dirs($path) { return @(Get-ChildItem -LiteralPath $path -Recurse -Directory -Force).Count }

$tempBase = [IO.Path]::GetTempPath()
if (Test-Path '/private/tmp' -PathType Container) { $tempBase = '/private/tmp' }
$script:fixture = Join-Path $tempBase ('cura-organizacao-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:fixture | Out-Null
try {
    # Regra (Joao, 04/12/2026): toda rodada do instalador, manual ou auto-update, cria
    # a pasta de novo se ela nao existir mais; se existe, nao toca em nada.

    # 1) a arvore tem 14 folhas e nenhum separador "\" (portavel)
    $tree = @(Get-CuraOrganizacaoTree)
    Assert ($tree.Count -eq 14) 'arvore tem 14 caminhos'
    Assert (@($tree | Where-Object { $_ -like '*\*' }).Count -eq 0) 'sem barra invertida na arvore'
    Assert ($tree -ccontains $referencias) 'Referencias com acento'
    Assert ($tree -ccontains ($apresentacao + '/01_Pe' + [string][char]0x00E7 + 'as Graficas')) 'Pecas Graficas como no pacote 8.0/9.0'

    # 2) instalacao nova: arvore completa, nome exato, avisa que CRIOU, sem marcador, sem eco no console
    $c = New-Case 'novo'
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert $r.created 'criou na instalacao nova'
    Assert ($r.reason -eq 'criada') 'motivo: criada'
    $names = @(Get-ChildItem -LiteralPath $c.Downloads -Directory | ForEach-Object { $_.Name })
    Assert ($names -ccontains $rootName) 'nome exato da raiz (00_ORGANIZACAO PASTA com acentos)'
    $root = Join-Path $c.Downloads $rootName
    Assert ($r.root -eq $root) 'devolve o caminho criado para o resumo final'
    Assert ((Count-Dirs $root) -eq $expectedDirs) "18 pastas dentro da raiz (achou $(Count-Dirs $root))"
    Assert (Test-Path -LiteralPath (Join-Path $root '03_Desenvolvimento/02_3D_Desenhos 3D/02_Superados') -PathType Container) 'subpasta profunda'
    Assert (Test-Path -LiteralPath (Join-Path $root $apresentacao) -PathType Container) 'Apresentacao com acentos'
    Assert (-not (Test-Path -LiteralPath (Join-Path $c.Root 'state/organizacao.criada'))) 'nao existe mais marcador de uma vez so'
    Assert ((Get-Content -LiteralPath $c.Log -Raw -Encoding UTF8) -like '*criada em*') 'log em arquivo registra a criacao'
    Assert (-not (($script:Messages -join "`n") -like '*criada em*')) 'nao ecoa no console: o aviso vem no resumo final'

    # 3) segunda rodada com a pasta no lugar: nao toca em nada (nem completa subpasta apagada), mas diz que ja esta la
    Remove-Item -LiteralPath (Join-Path $root $referencias) -Recurse -Force
    [IO.File]::WriteAllText((Join-Path $root '01_Recebidos/trabalho.txt'), 'projeto do aluno')
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert (-not $r.created) 'nao recriou com a raiz no lugar'
    Assert ($r.reason -eq 'existe') 'motivo: existe'
    Assert ($r.root -eq $root) 'devolve onde a pasta esta'
    Assert (-not (Test-Path -LiteralPath (Join-Path $root $referencias))) 'subpasta apagada pelo aluno continua apagada'
    Assert ([IO.File]::ReadAllText((Join-Path $root '01_Recebidos/trabalho.txt')) -eq 'projeto do aluno') 'arquivo do aluno intacto'

    # 4) o caso do Gui: apagou a pasta inteira e rodou de novo -> a pasta VOLTA, completa
    Remove-Item -LiteralPath $root -Recurse -Force
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert $r.created 'recriou depois que o aluno apagou a pasta inteira'
    Assert ((Count-Dirs $root) -eq $expectedDirs) 'arvore completa de volta'

    # 5) raiz ja existia (ex.: o aluno criou a mao): nao mexe, descreve como "existe"
    $c = New-Case 'existente'
    $recebidos = Join-Path (Join-Path $c.Downloads $rootName) '01_Recebidos'
    New-Item -ItemType Directory -Path $recebidos -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $recebidos 'trabalho.txt'), 'projeto do aluno')
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert (-not $r.created) 'nao diz que criou uma pasta que ja existia'
    Assert ($r.reason -eq 'existe') 'motivo: existe'
    Assert ([IO.File]::ReadAllText((Join-Path $recebidos 'trabalho.txt')) -eq 'projeto do aluno') 'arquivo do aluno intacto'
    Assert ((Count-Dirs (Join-Path $c.Downloads $rootName)) -eq 1) 'nao completou a arvore em volta da pasta existente'

    # 6) sem Downloads: nao cria Downloads, nao falha
    $c = New-Case 'sem-downloads'
    $ghost = Join-Path $c.Root 'Downloads-que-nao-existe'
    $r = Install-CuraOrganizacao -DownloadsPath $ghost -LogPath $c.Log
    Assert (-not $r.created) 'nao criou sem Downloads'
    Assert ($r.reason -eq 'sem-downloads') 'motivo: sem-downloads'
    Assert (-not (Test-Path -LiteralPath $ghost)) 'nao criou a pasta Downloads'
    $r = Install-CuraOrganizacao -DownloadsPath '' -LogPath $c.Log
    Assert ($r.reason -eq 'sem-downloads') 'caminho vazio tambem pula'

    # 7) usuario com acento e espaco no caminho (o aluno com "Rogerio" no perfil)
    $user = 'Rog' + [string][char]0x00E9 + 'rio Filho'
    $c = New-Case ('perfil-' + $user)
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert $r.created 'perfil com acento e espaco'
    Assert ((Count-Dirs (Join-Path $c.Downloads $rootName)) -eq $expectedDirs) 'arvore completa no perfil com acento'

    # 8) falha de escrita nao quebra e tenta de novo na proxima rodada.
    #    Simulada com um ARQUIVO no lugar da raiz: a raiz "nao e pasta", entao tenta criar e falha.
    $c = New-Case 'bloqueado'
    [IO.File]::WriteAllText((Join-Path $c.Downloads $rootName), 'arquivo no lugar da pasta')
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert (-not $r.created) 'falha nao conta como criada'
    Assert ($r.reason -eq 'falha') 'motivo: falha'
    Remove-Item -LiteralPath (Join-Path $c.Downloads $rootName) -Force
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -LogPath $c.Log
    Assert $r.created 'tenta de novo e completa depois que o bloqueio some'

    # 9) o caminho do Downloads sempre resolve para alguma coisa nao vazia
    Assert (-not [string]::IsNullOrWhiteSpace((Get-CuraDownloadsPath))) 'Get-CuraDownloadsPath devolve um caminho'

    # 10) o fluxo principal chama depois dos templates e o bloco nunca registra, remove nem usa marcador
    $text = Get-Content -LiteralPath $source -Raw -Encoding UTF8
    $iT = $text.IndexOf('$templateResult = Install-CuraTemplates')
    # ha DUAS chamadas: no ramo no-op (rodada manual, antes dos templates no arquivo) e no fluxo de
    # instalacao completa. A do fluxo completo e a que vem DEPOIS de Install-CuraTemplates.
    $iO = $text.IndexOf('Install-CuraOrganizacao -DownloadsPath (Get-CuraDownloadsPath)', $iT)
    Assert ($iT -gt 0 -and $iO -gt $iT) 'Install-CuraOrganizacao e chamada depois de Install-CuraTemplates'
    $first = $text.IndexOf('Install-CuraOrganizacao -DownloadsPath (Get-CuraDownloadsPath)')
    Assert ($first -ge 0 -and $first -lt $iT) 'tambem existe a chamada do ramo no-op, antes dos templates'
    $block = $text.Substring($text.IndexOf('# >>> organizacao'), $text.IndexOf('# <<< organizacao') - $text.IndexOf('# >>> organizacao'))
    Assert ($block -notmatch 'Remove-Item|Remove-CuraExact|\$snapshot|Save-CuraSnapshot|MarkerPath|organizacao\.criada') 'bloco nao remove, nao registra no snapshot e nao usa marcador'

    # 11) ramo "nada a fazer" (no-op): a rodada MANUAL sem versao nova tambem recria a pasta; a diaria
    #     (-Quiet) nao mexe em nada. A pasta so pode aparecer dentro de "if (-not $Quiet)".
    $iNoop = $text.IndexOf('Test-CuraUpToDate -Manifest $manifest -OldSnapshot')
    Assert ($iNoop -gt 0) 'achou o ramo no-op do fluxo principal'
    $iExit = $text.IndexOf('exit 0', $iNoop)
    $noopBlock = $text.Substring($iNoop, $iExit - $iNoop)
    $iQuiet = $noopBlock.IndexOf('if (-not $Quiet)')
    $iOrg = $noopBlock.IndexOf('Install-CuraOrganizacao')
    Assert ($iQuiet -ge 0) 'no-op tem o guard de rodada manual'
    Assert ($iOrg -gt $iQuiet) 'no-op: a pasta so e criada dentro do guard de rodada manual (nunca na diaria)'
}
finally {
    Remove-Item -LiteralPath $script:fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output "ok: organizacao (Windows) - $($script:Assertions) assercoes"
