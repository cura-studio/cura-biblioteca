# Pasta de organizacao do cura nos Downloads (install.ps1, bloco "organizacao").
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
        Marker    = (Join-Path $dir 'state/organizacao.criada')
        Log       = (Join-Path $dir 'state/install.log')
    }
}
function Count-Dirs($path) { return @(Get-ChildItem -LiteralPath $path -Recurse -Directory -Force).Count }

$tempBase = [IO.Path]::GetTempPath()
if (Test-Path '/private/tmp' -PathType Container) { $tempBase = '/private/tmp' }
$script:fixture = Join-Path $tempBase ('cura-organizacao-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:fixture | Out-Null
try {
    # 1) a arvore tem 14 folhas e nenhum separador "\" (portavel)
    $tree = @(Get-CuraOrganizacaoTree)
    Assert ($tree.Count -eq 14) 'arvore tem 14 caminhos'
    Assert (@($tree | Where-Object { $_ -like '*\*' }).Count -eq 0) 'sem barra invertida na arvore'
    Assert ($tree -ccontains $referencias) 'Referencias com acento'
    Assert ($tree -ccontains ($apresentacao + '/01_Pe' + [string][char]0x00E7 + 'as Graficas')) 'Pecas Graficas como no pacote 8.0/9.0'

    # 2) instalacao nova: arvore completa, nome exato, marcador, aviso
    $c = New-Case 'novo'
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert $r.created 'criou na instalacao nova'
    $names = @(Get-ChildItem -LiteralPath $c.Downloads -Directory | ForEach-Object { $_.Name })
    Assert ($names -ccontains $rootName) 'nome exato da raiz (00_ORGANIZACAO PASTA com acentos)'
    $root = Join-Path $c.Downloads $rootName
    Assert ((Count-Dirs $root) -eq $expectedDirs) "18 pastas dentro da raiz (achou $(Count-Dirs $root))"
    Assert (Test-Path -LiteralPath (Join-Path $root '03_Desenvolvimento/02_3D_Desenhos 3D/02_Superados') -PathType Container) 'subpasta profunda'
    Assert (Test-Path -LiteralPath (Join-Path $root $apresentacao) -PathType Container) 'Apresentacao com acentos'
    Assert (Test-Path -LiteralPath $c.Marker) 'marcador gravado'
    Assert ($r.root -eq (Join-Path $c.Downloads $rootName)) 'devolve o caminho criado para o resumo final'
    Assert ((Get-Content -LiteralPath $c.Log -Raw -Encoding UTF8) -like '*criada em*') 'log em arquivo registra a criacao'
    Assert (-not (($script:Messages -join "`n") -like '*criada em*')) 'nao ecoa no console: o aviso vem no resumo final'

    # 3) segunda rodada: nao recria o que o aluno apagou
    Remove-Item -LiteralPath (Join-Path $root $referencias) -Recurse -Force
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert (-not $r.created) 'nao recriou na segunda rodada'
    Assert ($r.reason -eq 'marcador') 'motivo: marcador'
    Assert (-not (Test-Path -LiteralPath (Join-Path $root $referencias))) 'pasta apagada pelo aluno continua apagada'

    # 4) conteudo do aluno nunca e tocado, mesmo sem marcador e com a raiz ja existente
    $c = New-Case 'existente'
    $recebidos = Join-Path (Join-Path $c.Downloads $rootName) '01_Recebidos'
    New-Item -ItemType Directory -Path $recebidos -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $recebidos 'trabalho.txt'), 'projeto do aluno')
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert ([IO.File]::ReadAllText((Join-Path $recebidos 'trabalho.txt')) -eq 'projeto do aluno') 'arquivo do aluno intacto'
    Assert ((Count-Dirs (Join-Path $c.Downloads $rootName)) -eq $expectedDirs) 'completou a arvore em volta do que existia'

    # 5) sem Downloads: nao cria Downloads, nao grava marcador, nao falha
    $c = New-Case 'sem-downloads'
    $ghost = Join-Path $c.Root 'Downloads-que-nao-existe'
    $r = Install-CuraOrganizacao -DownloadsPath $ghost -MarkerPath $c.Marker -LogPath $c.Log
    Assert (-not $r.created) 'nao criou sem Downloads'
    Assert ($r.reason -eq 'sem-downloads') 'motivo: sem-downloads'
    Assert (-not (Test-Path -LiteralPath $ghost)) 'nao criou a pasta Downloads'
    Assert (-not (Test-Path -LiteralPath $c.Marker)) 'sem marcador quando nada foi criado'
    $r = Install-CuraOrganizacao -DownloadsPath '' -MarkerPath $c.Marker -LogPath $c.Log
    Assert ($r.reason -eq 'sem-downloads') 'caminho vazio tambem pula'

    # 6) usuario com acento e espaco no caminho (o aluno com "Rogerio" no perfil)
    $user = 'Rog' + [string][char]0x00E9 + 'rio Filho'
    $c = New-Case ('perfil-' + $user)
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert $r.created 'perfil com acento e espaco'
    Assert ((Count-Dirs (Join-Path $c.Downloads $rootName)) -eq $expectedDirs) 'arvore completa no perfil com acento'

    # 7) falha de escrita nao quebra: sem marcador, tenta de novo depois.
    #    Simulada com um ARQUIVO no lugar da raiz (CreateDirectory falha no Windows e no Unix).
    $c = New-Case 'bloqueado'
    [IO.File]::WriteAllText((Join-Path $c.Downloads $rootName), 'arquivo no lugar da pasta')
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert (-not $r.created) 'falha nao conta como criada'
    Assert ($r.reason -eq 'falha') 'motivo: falha'
    Assert (-not (Test-Path -LiteralPath $c.Marker)) 'sem marcador apos falha'
    Remove-Item -LiteralPath (Join-Path $c.Downloads $rootName) -Force
    $r = Install-CuraOrganizacao -DownloadsPath $c.Downloads -MarkerPath $c.Marker -LogPath $c.Log
    Assert $r.created 'tenta de novo e completa depois que o bloqueio some'

    # 8) o caminho do Downloads sempre resolve para alguma coisa nao vazia
    Assert (-not [string]::IsNullOrWhiteSpace((Get-CuraDownloadsPath))) 'Get-CuraDownloadsPath devolve um caminho'

    # 9) o fluxo principal chama depois dos templates e o bloco nunca registra nem remove nada
    $text = Get-Content -LiteralPath $source -Raw -Encoding UTF8
    $iT = $text.IndexOf('$templateResult = Install-CuraTemplates')
    $iO = $text.IndexOf('Install-CuraOrganizacao -DownloadsPath (Get-CuraDownloadsPath)')
    Assert ($iT -gt 0 -and $iO -gt $iT) 'Install-CuraOrganizacao e chamada depois de Install-CuraTemplates'
    $block = $text.Substring($text.IndexOf('# >>> organizacao'), $text.IndexOf('# <<< organizacao') - $text.IndexOf('# >>> organizacao'))
    Assert ($block -notmatch 'Remove-Item|Remove-CuraExact|\$snapshot|Save-CuraSnapshot') 'bloco nao remove nem registra no snapshot'
}
finally {
    Remove-Item -LiteralPath $script:fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output "ok: organizacao (Windows) - $($script:Assertions) assercoes"
