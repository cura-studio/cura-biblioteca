<#
.SYNOPSIS
    Instalador da Biblioteca CURA para SketchUp (Windows).
.DESCRIPTION
    Baixa manifest.json do GitHub Releases e instala os plugins (.rbz) e fontes
    em todas as versões do SketchUp encontradas no computador, sem precisar de
    privilégios de administrador (tudo per-user).
    Re-rodar o instalador conserta uma instalação (limpa e reinstala).
    Use -Uninstall para remover tudo que este instalador colocou no sistema.
.PARAMETER Uninstall
    Remove os itens registrados no snapshot desta instalação.
.PARAMETER Force
    Usado com -Uninstall para pular a confirmação (modo não-interativo,
    usado pelo desinstalador gerado pelo Inno Setup).
.PARAMETER BaseUrl
    Origem dos arquivos (manifest.json, .rbz, fonts.zip, photoshop.zip). Por padrão aponta
    para o release "latest" do GitHub. Aceita também um caminho local
    (pasta com os mesmos arquivos) para teste, ou a variável de ambiente
    CURA_BASE_URL (mesmo formato) quando -BaseUrl não for informado.
#>

#Requires -Version 5.0

[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Force,
    # -Quiet: modo não-interativo usado pelo auto-update agendado. Sem prompts,
    # sem esperar o SketchUp fechar (adia se estiver aberto), no-op quando já
    # está na versão do manifest.
    [switch]$Quiet,
    # -Limpar: "limpar SketchUp". Move todo plugin de terceiro pra uma pasta de
    # recuperação em Documentos, preservando só o cura. Não instala nada.
    [switch]$Limpar,
    [string]$BaseUrl = $(if ($env:CURA_BASE_URL) { $env:CURA_BASE_URL } else { "https://github.com/cura-studio/cura-biblioteca/releases/latest/download" })
)

# --- WOW64: o Setup.exe do Inno é 32-bit, então este script nasce em SysWOW64
# e enxerga o registro redirecionado (HKLM\SOFTWARE\WOW6432Node), onde o
# SketchUp não aparece. Re-executa em 64-bit REPASSANDO os parâmetros — sem
# repassar, a desinstalação do Inno viraria uma instalação completa. Se o
# sysnative não existir, segue em 32-bit mesmo. Tem que vir logo depois do
# param(), que é a primeira instrução executável obrigatória. ---
if ($env:PROCESSOR_ARCHITECTURE -eq 'x86' -and [Environment]::Is64BitOperatingSystem) {
    $sysnativePs = Join-Path $env:windir "sysnative\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path -LiteralPath $sysnativePs) {
        $fwd = @()
        foreach ($k in $PSBoundParameters.Keys) {
            $v = $PSBoundParameters[$k]
            if ($v -is [switch]) {
                if ($v.IsPresent) { $fwd += "-$k" }
            } else {
                $fwd += @("-$k", "$v")
            }
        }
        & $sysnativePs -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @fwd
        $rc = $LASTEXITCODE
        if ($null -eq $rc) { $rc = 2 }
        exit $rc
    }
}

# URL FIXA da release oficial — usada só pelo registro do auto-update. Nunca
# usa $BaseUrl aqui: o updater tem que puxar sempre da release de verdade,
# mesmo que esta execução esteja com CURA_BASE_URL apontando pasta de teste.
$script:OfficialBaseUrl = "https://github.com/cura-studio/cura-biblioteca/releases/latest/download"
$script:UpdaterTaskName = "CURA Biblioteca Updater"
# Marcado por Register-CuraUpdater quando o registro do auto-update falha
# (schtasks/Register-ScheduledTask negado por política corporativa etc). O
# resumo final do passo 11 lê esta flag pra avisar o aluno - sem isso a
# máquina fica muda pra sempre e nunca recebe release nova.
$script:UpdaterFailed = $false
$script:PluginTransactions = @()
# Chave de fontes per-user. Escopo de SCRIPT de propósito: o -Uninstall roda e
# sai muito antes do bloco de fontes, então uma variável criada lá embaixo
# chegaria $null na remoção.
$script:FontsRegKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts"
# Pasta compartilhada do Cura Upscaler (Photoshop). NÃO é per-user de propósito:
# o .atn que o aluno carrega no Photoshop tem este caminho CRAVADO dentro dele
# (tools/make_photoshop.py, WIN_DIR), então tem que ser o mesmo pra qualquer
# usuário da máquina. C:\Users\Public existe em todo Windows e é gravável sem
# admin. Literal em vez de $env:PUBLIC: o .atn é estático e não tem como
# acompanhar um perfil público movido de lugar. Se este caminho mudar, mudam
# junto o WIN_DIR do make_photoshop.py, o PASTAS[] do
# tools/instalar-cura-upscaler.jsx e o PHOTOSHOP_DIR do install.sh.
$script:PhotoshopBaseDir = "C:\Users\Public\CURA-Biblioteca"
$script:PhotoshopDir     = "C:\Users\Public\CURA-Biblioteca\photoshop"

# --- TLS 1.2 + encoding do console (tem que vir antes de qualquer output) ---
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
} catch {
    # console antigo pode recusar a troca de encoding; segue mesmo assim
}

$ErrorActionPreference = "Stop"

# --- Identidade visual CURA (paleta E1 fechada: verde cura = marca, terracota
# = erro terminal, mais nada). ANSI 256-color quando o host suporta VT; senão
# cai pro Write-Host -ForegroundColor clássico. Nunca depende de truecolor. ---
$script:AnsiOk = $false
try {
    if ($Host.UI.SupportsVirtualTerminal) { $script:AnsiOk = $true }
} catch {
    $script:AnsiOk = $false
}
$script:Esc = [char]27
$script:AnsiMarca = "$($script:Esc)[1m$($script:Esc)[38;5;151m"
$script:AnsiErro  = "$($script:Esc)[1m$($script:Esc)[38;5;131m"
$script:AnsiReset = "$($script:Esc)[0m"

# --- Paths fixos (cache/log/snapshot deste instalador) ---
$AppDataDir   = Join-Path $env:LOCALAPPDATA "CURA-Biblioteca"
$LogPath      = Join-Path $AppDataDir "install.log"
$SnapshotPath = Join-Path $AppDataDir "installed.json"

if (-not (Test-Path -LiteralPath $AppDataDir)) {
    New-Item -ItemType Directory -Path $AppDataDir -Force | Out-Null
}

# ============================================================================
# Funções auxiliares
# ============================================================================

function Write-CuraBanner {
    param([Parameter(Mandatory = $true)][string]$LogPath)
    # sem número de versão aqui (paridade com o banner() do install.sh): o
    # banner é impresso antes do download do manifest, que é a única fonte de
    # verdade da versão. A versão real sai no resumo final.
    $marca = "{ cura }  biblioteca"
    if ($script:AnsiOk) {
        Write-Host "  $($script:AnsiMarca)$marca$($script:AnsiReset)"
    } else {
        Write-Host "  $marca" -ForegroundColor DarkGreen
    }
    Write-Host "  instalador windows"
    try {
        Add-Content -LiteralPath $LogPath -Value "" -Encoding UTF8
        Add-Content -LiteralPath $LogPath -Value "===== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - $marca / instalador windows =====" -Encoding UTF8
    } catch {
        # log indisponível não trava o fluxo
    }
}

function Write-CuraLog {
    # Voz cura (E5): mensagem sempre em minúsculas, exceto números, siglas e
    # nomes de produto (SketchUp, Windows, GitHub). Sem emoji. Única cor fora
    # do default é o terracota de erro - aviso não ganha cor própria.
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true, Position = 1)][string]$Message,
        [switch]$IsError
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$timestamp] $Message"
    try {
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch {
        # se o log não puder ser escrito (disco cheio, permissão), não trava o fluxo
    }
    if ($IsError) {
        if ($script:AnsiOk) {
            Write-Host "$($script:AnsiErro)$Message$($script:AnsiReset)"
        } else {
            Write-Host $Message -ForegroundColor DarkRed
        }
    } else {
        Write-Host $Message
    }
}

function Resolve-CuraLocalPath {
    # Se $BaseUrl aponta pra pasta local (teste), devolve o path resolvido.
    # Devolve $null se for uma URL remota de verdade.
    param([Parameter(Mandatory = $true)][string]$BaseUrl)
    $path = $BaseUrl
    if ($path -like "file://*") {
        $path = $path -replace '^file://', ''
    }
    if ($path -match '^https?://') {
        return $null
    }
    if (Test-Path -LiteralPath $path) {
        return $path
    }
    return $null
}

function New-CuraHttpsRequest {
    param([uri]$Uri, [int]$TimeoutSec)
    $request = [Net.HttpWebRequest]::Create($Uri)
    $request.AllowAutoRedirect = $false
    $request.Timeout = $TimeoutSec * 1000
    $request.ReadWriteTimeout = $TimeoutSec * 1000
    return $request
}

function Receive-CuraHttpsFile {
    # TLS autentica o host; sha256 do mesmo manifest não é assinatura independente.
    param([string]$Url, [string]$OutFile, [int]$TimeoutSec = 30)
    $uri = [uri]$Url
    for ($redirect = 0; $redirect -le 10; $redirect++) {
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -ne 'https') { throw 'download exige HTTPS, inclusive redirecionamentos' }
        $request = New-CuraHttpsRequest -Uri $uri -TimeoutSec $TimeoutSec
        $response = $request.GetResponse()
        try {
            $status = [int]$response.StatusCode
            if ($status -in @(301, 302, 303, 307, 308)) {
                $location = $response.Headers['Location']
                if (-not $location) { throw 'redirecionamento sem Location' }
                $uri = [uri]::new($uri, [string]$location)
                continue
            }
            if ($status -lt 200 -or $status -ge 300) { throw "HTTP $status" }
            $inputStream = $response.GetResponseStream()
            try {
                $outputStream = [IO.File]::Open($OutFile, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try { $inputStream.CopyTo($outputStream) } finally { $outputStream.Dispose() }
            } finally { $inputStream.Dispose() }
            return
        } finally { $response.Dispose() }
    }
    throw 'limite de redirecionamentos HTTPS excedido'
}

function Get-CuraRemoteFile {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$OutFile,
        [Parameter(Mandatory = $true)][string]$LogPath,
        [int]$Retries = 3,
        [int]$TimeoutSec = 30,
        # chamado por um passo BÔNUS (cura upscaler): a falha é aviso, não erro.
        # sem isso o aluno vê "erro /" em terracota por algo que, de propósito,
        # nem derruba a instalação nem o exit code.
        [switch]$AsWarning
    )
    $attempt = 0
    $lastMessage = ""
    while ($attempt -lt $Retries) {
        $attempt++
        try {
            Receive-CuraHttpsFile -Url $Url -OutFile $OutFile -TimeoutSec $TimeoutSec
            return $true
        } catch {
            $lastMessage = $_.Exception.Message
            Write-CuraLog -LogPath $LogPath -Message "aviso: tentativa $attempt de $Retries falhou para $Url : $lastMessage"
            if ($attempt -lt $Retries) {
                Start-Sleep -Seconds 2
            }
        }
    }
    if ($AsWarning) {
        Write-CuraLog -LogPath $LogPath -Message "aviso: falha definitiva ao baixar $Url : $lastMessage"
    } else {
        Write-CuraLog -LogPath $LogPath -Message "erro / falha definitiva ao baixar $Url : $lastMessage" -IsError
    }
    return $false
}

function Get-CuraAsset {
    # Copia de pasta local (modo teste) ou baixa de $BaseUrl/$FileName (modo normal).
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)][string]$OutFile,
        [Parameter(Mandatory = $true)][string]$LogPath,
        # ver Get-CuraRemoteFile: só o passo bônus do cura upscaler passa isso.
        [switch]$AsWarning
    )
    $localBase = Resolve-CuraLocalPath -BaseUrl $BaseUrl
    if ($null -ne $localBase) {
        $sourcePath = Join-Path $localBase $FileName
        if (-not (Test-Path -LiteralPath $sourcePath)) {
            if ($AsWarning) {
                Write-CuraLog -LogPath $LogPath -Message "aviso: arquivo local não encontrado: $sourcePath"
            } else {
                Write-CuraLog -LogPath $LogPath -Message "erro / arquivo local não encontrado: $sourcePath" -IsError
            }
            return $false
        }
        Copy-Item -LiteralPath $sourcePath -Destination $OutFile -Force
        Write-CuraLog -LogPath $LogPath -Message "copiado localmente (modo teste): $sourcePath"
        return $true
    }
    $url = "$BaseUrl/$FileName"
    return Get-CuraRemoteFile -Url $url -OutFile $OutFile -LogPath $LogPath -AsWarning:$AsWarning
}

function Get-CuraPluginPayload {
    # Baixa o payload de um plugin. Contrato do manifest (SPEC.md): url null
    # -> BASE/<file> (via Get-CuraAsset); url absoluta -> usa ela direto
    # (aceita também path local/file://, modo teste, espelhando
    # Resolve-CuraLocalPath). O Mac já respeita isso; aqui equipara.
    param(
        [Parameter(Mandatory = $true)]$Plugin,
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$OutFile,
        [Parameter(Mandatory = $true)][string]$LogPath
    )
    if ($Plugin.url) {
        $localPath = Resolve-CuraLocalPath -BaseUrl $Plugin.url
        if ($null -ne $localPath) {
            if (-not (Test-Path -LiteralPath $localPath -PathType Leaf)) {
                Write-CuraLog -LogPath $LogPath -Message "erro / arquivo local não encontrado: $localPath" -IsError
                return $false
            }
            Copy-Item -LiteralPath $localPath -Destination $OutFile -Force
            Write-CuraLog -LogPath $LogPath -Message "copiado localmente (modo teste, url própria): $localPath"
            return $true
        }
        return Get-CuraRemoteFile -Url $Plugin.url -OutFile $OutFile -LogPath $LogPath
    }
    return Get-CuraAsset -BaseUrl $BaseUrl -FileName $Plugin.file -OutFile $OutFile -LogPath $LogPath
}

function Get-CuraSketchUpVersions {
    # Detecta instalações do SketchUp por DUAS vias e une os anos:
    #   1. a pasta de perfil %APPDATA%\SketchUp\SketchUp 20XX;
    #   2. as chaves que o instalador da Trimble cria no registro
    #      (HKLM/HKCU \Software\SketchUp\SketchUp 20XX).
    # Só a pasta não bastava: ela é do PERFIL e não existe num SketchUp
    # recém-instalado que nunca foi aberto - o instalador dizia "SketchUp não
    # encontrado" com o programa ali na frente do aluno. Ler HKLM exige view
    # 64-bit; a guarda de sysnative lá no topo garante isso.
    # Devolve só os anos que atendem $MinVersion. Nunca lança erro se nada
    # existir (SketchUp não instalado ainda).
    param([Parameter(Mandatory = $true)][int]$MinVersion)
    $anos = @{}
    $root = Join-Path $env:APPDATA "SketchUp"
    try {
        $dirs = @(Get-ChildItem -Path $root -Directory -Filter "SketchUp 20*" -ErrorAction Stop)
    } catch {
        $dirs = @()
    }
    foreach ($dir in $dirs) {
        if ($dir.Name -match '20\d\d') { $anos[[int]$Matches[0]] = $true }
    }
    foreach ($hive in @("HKLM:\SOFTWARE\SketchUp", "HKCU:\Software\SketchUp")) {
        try {
            $keys = @(Get-ChildItem -Path $hive -ErrorAction Stop)
        } catch {
            continue
        }
        foreach ($k in $keys) {
            if ($k.PSChildName -match '^SketchUp (20\d\d)$') { $anos[[int]$Matches[1]] = $true }
        }
    }
    $result = @()
    foreach ($year in ($anos.Keys | Sort-Object)) {
        if ($year -ge $MinVersion) {
            $versionDir = Join-Path $root "SketchUp $year"
            $result += [PSCustomObject]@{
                Year        = $year
                VersionDir  = $versionDir
                PluginsPath = (Join-Path $versionDir "SketchUp\Plugins")
            }
        }
    }
    return $result
}

function Test-CuraSafeLeafName {
    # Espelha is_safe_leaf_name do install.sh (SPEC.md linha ~133): rejeita
    # nome vazio e qualquer nome contendo separador de path ("\" ou "/") ou
    # "..". Guarda anti path-traversal aplicada a todo nome vindo do
    # manifest/snapshot antes de virar alvo de remoção.
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return $false }
    if ($Name -match '[\\/]' -or $Name -match '\.\.') { return $false }
    return $true
}

function Remove-CuraExact {
    # Remove SÓ por nome exato (arquivo ou pasta) dentro de $ParentDir.
    # Nunca usa wildcard/glob - literal match apenas. Nome que falhar a
    # guarda anti path-traversal é rejeitado (log de aviso + skip) antes de
    # qualquer Join-Path.
    param(
        [Parameter(Mandatory = $true)][string]$ParentDir,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$LogPath
    )
    if (-not (Test-CuraSafeLeafName -Name $Name)) {
        Write-CuraLog -LogPath $LogPath -Message "aviso: nome de remoção rejeitado (path-traversal?): '$Name' - ignorado."
        return
    }
    if ((Test-CuraFerramentasRoot $Name) -and (Get-CuraFerramentasChannel $ParentDir) -in @('warehouse','invalid')) {
        Write-CuraLog -LogPath $LogPath -Message "canal protegido; remoção ignorada: $Name em $ParentDir"
        return
    }
    $target = Join-Path $ParentDir $Name
    if (Test-Path -LiteralPath $target) {
        try {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
            Write-CuraLog -LogPath $LogPath -Message "removido: $target"
        } catch {
            Write-CuraLog -LogPath $LogPath -Message "aviso: falha ao remover $target : $($_.Exception.Message)"
        }
    }
}

function Get-CuraOldSnapshot {
    param(
        [Parameter(Mandatory = $true)][string]$SnapshotPath
    )
    if (Test-Path -LiteralPath $SnapshotPath) {
        try {
            $raw = Get-Content -LiteralPath $SnapshotPath -Raw -Encoding UTF8
            return ($raw | ConvertFrom-Json)
        } catch {
            return $null
        }
    }
    return $null
}

function Get-CuraFerramentasChannel {
    param([string]$PluginsPath)
    $module = Join-Path $PluginsPath 'cura_ferramentas'
    $marker = Join-Path $module 'distribution.json'
    try { $markerItem = Get-Item -LiteralPath $marker -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] { return 'absent' }
    catch { return 'invalid' }
    try {
        if ($markerItem.PSIsContainer -or $markerItem.Length -gt 4096) { return 'invalid' }
        foreach ($path in @($module, $marker)) {
            if (((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'invalid' }
        }
        $raw = [IO.File]::ReadAllText($marker)
        $compact = [regex]::Replace($raw, '("(?:\\.|[^"\\])*")|[ \t\r\n]+', [Text.RegularExpressions.MatchEvaluator]{ param($match) if ($match.Groups[1].Success) { $match.Groups[1].Value } else { '' } })
        if ($compact -cnotmatch '^\{.*\}$') { return 'invalid' }
        $fields = $compact.Substring(1, $compact.Length - 2).Split(',')
        if ($fields.Count -ne 3) { return 'invalid' }
        $seen = @{}; $channel = ''
        foreach ($field in $fields) {
            if ($field -ceq '"schema":1') { $key = 'schema' }
            elseif ($field -ceq '"product":"cura-ferramentas"') { $key = 'product' }
            elseif ($field -cmatch '^"channel":"(biblioteca|warehouse)"$') { $key = 'channel'; $channel = $Matches[1] }
            else { return 'invalid' }
            if ($seen.ContainsKey($key)) { return 'invalid' }
            $seen[$key] = $true
        }
        if ($seen.Count -ne 3 -or -not $channel) { return 'invalid' }
        return $channel
    } catch { return 'invalid' }
}

function Test-CuraFerramentasRoot {
    param([string]$Name)
    return ($Name -in @('cura_ferramentas', 'cura_ferramentas.rb'))
}

function Test-CuraLegacyFerramentasReceipt {
    param($OldSnapshot, [string]$PluginsPath)
    if ($null -eq $OldSnapshot) { return $false }
    foreach ($version in @($OldSnapshot.sketchup_versions)) {
        if ($version.plugins_path -ne $PluginsPath) { continue }
        foreach ($plugin in @($version.plugins)) {
            if ($plugin.id -ne 'cura-ferramentas') { continue }
            if (@($plugin.roots | Where-Object { Test-CuraFerramentasRoot $_ }).Count -gt 0) { return $true }
        }
    }
    return $false
}

function Test-CuraFerramentasInstallAuthorized {
    param([string]$PluginsPath, [bool]$LegacyRecognized = $false, [string]$LogPath)
    $channel = Get-CuraFerramentasChannel $PluginsPath
    if ($channel -eq 'biblioteca') { return $true }
    if ($channel -eq 'warehouse') { Write-CuraLog -LogPath $LogPath -Message "canal Warehouse preservado em $PluginsPath; a Biblioteca não assume essa instalação"; return $false }
    if ($channel -eq 'invalid') { Write-CuraLog -LogPath $LogPath -Message "distribution.json inválido, ilegível ou desconhecido em $PluginsPath; Ferramentas preservado"; return $false }
    $existing = (Test-Path -LiteralPath (Join-Path $PluginsPath 'cura_ferramentas')) -or (Test-Path -LiteralPath (Join-Path $PluginsPath 'cura_ferramentas.rb'))
    if (-not $existing -or $LegacyRecognized) { return $true }
    Write-CuraLog -LogPath $LogPath -Message "Ferramentas sem distribution.json e sem recibo legado reconhecido em $PluginsPath; instalação preservada"
    return $false
}

function Remove-CuraWarehouseReceipts {
    param($OldSnapshot, [string]$LogPath)
    $script:ChannelReceiptsRetired = $false
    if ($null -eq $OldSnapshot) { return }
    foreach ($version in @($OldSnapshot.sketchup_versions)) {
        if ((Get-CuraFerramentasChannel $version.plugins_path) -ne 'warehouse') { continue }
        $plugins = @()
        foreach ($plugin in @($version.plugins)) {
            $remaining = @($plugin.roots | Where-Object { -not (Test-CuraFerramentasRoot $_) })
            if ($remaining.Count -eq @($plugin.roots).Count) { $plugins += $plugin; continue }
            $script:ChannelReceiptsRetired = $true
            Write-CuraLog -LogPath $LogPath -Message "canal Warehouse preservado; recibo antigo da Biblioteca retirado: $($version.plugins_path)"
            if ($remaining.Count) { $plugin.roots = $remaining; $plugins += $plugin }
        }
        $version.plugins = $plugins
    }
}

function Update-CuraInstallerCache {
    param([string]$SourcePath, [string]$AppDataDir, [string]$LogPath)
    if (-not $SourcePath -or -not [IO.File]::Exists($SourcePath)) { return }
    $destination = Join-Path $AppDataDir 'install.ps1'
    if ([IO.Path]::GetFullPath($SourcePath) -eq [IO.Path]::GetFullPath($destination)) { return }
    try {
        $temporary = "$destination.channel-update.tmp"
        [IO.File]::Copy($SourcePath, $temporary, $true)
        if ([IO.File]::Exists($destination)) { [IO.File]::Replace($temporary, $destination, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $destination) }
        Write-CuraLog -LogPath $LogPath -Message 'cache de desinstalação atualizado com a proteção de canais'
    } catch { Write-CuraLog -LogPath $LogPath -Message 'aviso: não foi possível atualizar o cache de desinstalação; execute novamente o instalador mais recente antes de desinstalar' }
}

function Test-CuraPluginRoot {
    param([string]$Name)
    return (($Name -cmatch '^cura_[A-Za-z0-9_.-]+$') -and ($Name -notmatch '\.\.'))
}

function Get-CuraPluginTreeSignature {
    param([string]$Path)
    $root = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $items = @($root)
    if ($root.PSIsContainer) { $items += @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction Stop) }
    $lines = foreach ($item in $items) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "link recusado: $($item.FullName)" }
        $relative = $item.FullName.Substring($root.FullName.Length)
        if ($item.PSIsContainer) { "D $relative" } else { "F $relative $((Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash)" }
    }
    return (($lines | Sort-Object) -join "`n")
}

function Prepare-CuraPluginPayload {
    param($Plugin, [string]$Archive, [string]$Stage)
    $roots = @($Plugin.roots)
    if (-not $roots.Count) { throw 'plugin sem roots' }
    foreach ($root in $roots) { if (-not (Test-CuraPluginRoot $root)) { throw "root recusado: $root" } }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $seen = @{}
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            if ($name -match '[\\:*?"<>|\x00-\x1f]' -or $name.StartsWith('/') -or $name -match '(^|/)\.\.?(/|$)' -or $name -match '[. ](/|$)' -or $name -match '//') { throw "entrada ZIP recusada: $name" }
            $key = $name.TrimEnd('/').ToLowerInvariant()
            if (-not $key -or $seen.ContainsKey($key)) { throw "entrada ZIP duplicada/vazia: $name" }
            $seen[$key] = $true
            if ($roots -cnotcontains $name.Split('/')[0]) { throw "entrada fora dos roots: $name" }
            if ((($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000 -or ($entry.ExternalAttributes -band 0x400) -ne 0) { throw "link ZIP recusado: $name" }
        }
    } finally { $zip.Dispose() }
    New-Item -ItemType Directory -Path $Stage -Force | Out-Null
    Expand-Archive -LiteralPath $Archive -DestinationPath $Stage -Force -ErrorAction Stop
    foreach ($root in $roots) { $null = Get-CuraPluginTreeSignature (Join-Path $Stage $root) }
}

function Undo-CuraPluginTransaction {
    param($Transaction, [string]$LogPath)
    if (-not (Test-Path -LiteralPath $Transaction.Path)) { return }
    if (Get-Process -Name 'SketchUp*' -ErrorAction SilentlyContinue) {
        throw "SketchUp aberto durante rollback; backup preservado em $($Transaction.Path); recuperação adiada até fechar o programa"
    }
    foreach ($root in $Transaction.Roots) { if (-not (Test-CuraPluginRoot $root)) { throw 'journal de rollback com root inválido' } }
    if (@($Transaction.Roots | Where-Object { Test-CuraFerramentasRoot $_ }).Count -and (Get-CuraFerramentasChannel $Transaction.PluginsPath) -notin @('absent', 'biblioteca')) {
        throw "rollback de Ferramentas preservado: canal Warehouse ou metadata sem autorização em $($Transaction.PluginsPath)"
    }
    $check = Get-Item -LiteralPath $Transaction.PluginsPath -Force -ErrorAction Stop
    while ($null -ne $check) {
        if (($check.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'ancestral com link no rollback' }
        $check = $check.Parent
    }
    foreach ($part in @('reference', 'saved')) { $null = Get-CuraPluginTreeSignature (Join-Path $Transaction.Path $part) }
    try {
        foreach ($root in $Transaction.Roots) {
            $target = Join-Path $Transaction.PluginsPath $root
            $reference = Join-Path $Transaction.Path "reference/$root"
            $saved = Join-Path $Transaction.Path "saved/$root"
            if ((Test-Path -LiteralPath $reference) -and (-not (Test-Path -LiteralPath $saved)) -and (Test-Path -LiteralPath $target)) {
                if ((Get-CuraPluginTreeSignature $target) -eq (Get-CuraPluginTreeSignature $reference)) { continue }
            }
            if ((Test-CuraFerramentasRoot $root) -and (Get-CuraFerramentasChannel $Transaction.PluginsPath) -notin @('absent','biblioteca')) { throw 'canal alterado durante rollback; roots preservados' }
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop }
            if (Test-Path -LiteralPath $saved) {
                Move-Item -LiteralPath $saved -Destination $target -ErrorAction Stop
            } elseif (Test-Path -LiteralPath $reference) {
                Copy-Item -LiteralPath $reference -Destination $target -Recurse -Force -ErrorAction Stop
            }
            if (Test-Path -LiteralPath $reference) {
                if ((Get-CuraPluginTreeSignature $target) -ne (Get-CuraPluginTreeSignature $reference)) { throw "rollback divergiu: $root" }
            } elseif (Test-Path -LiteralPath $target) { throw "rollback deixou root novo: $root" }
        }
        [IO.Directory]::Delete($Transaction.Path, $true)
        $script:PluginTransactions = @($script:PluginTransactions | Where-Object { $_.Path -ne $Transaction.Path })
        Write-CuraLog -LogPath $LogPath -Message "rollback verificado dos plugins: $($Transaction.PluginsPath)"
    } catch {
        throw "rollback incompleto; backup preservado em $($Transaction.Path): $($_.Exception.Message)"
    }
}

function Undo-CuraPluginTransactions {
    param([string]$LogPath)
    $pending = @($script:PluginTransactions)
    for ($index = $pending.Count - 1; $index -ge 0; $index--) {
        Undo-CuraPluginTransaction -Transaction $pending[$index] -LogPath $LogPath
    }
}

function Save-CuraSnapshot {
    param($Snapshot, [string]$SnapshotPath)
    $temporary = "$SnapshotPath.tmp"
    $Snapshot | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $temporary -Encoding UTF8 -ErrorAction Stop
    $receiptHash = (Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash
    foreach ($transaction in @($script:PluginTransactions)) {
        if (Test-Path -LiteralPath $transaction.Path) {
            [IO.File]::WriteAllText((Join-Path $transaction.Path 'receipt.sha256'), $receiptHash)
        }
    }
    if ([IO.File]::Exists($SnapshotPath)) {
        # Replace usa rename no mesmo filesystem, sem apagar primeiro o recibo.
        [IO.File]::Replace($temporary, $SnapshotPath, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $SnapshotPath)
    }
}

function Remove-CuraCommittedPluginTransaction {
    param($Transaction)
    $completed = Join-Path (Split-Path $Transaction.Path -Parent) ('.cura-plugin-committed-' + [guid]::NewGuid().ToString('N'))
    # Falha ao classificar impede novo update: o recibo já confirma sucesso,
    # portanto esse backup jamais deve ser confundido com rollback pendente.
    [IO.Directory]::Move($Transaction.Path, $completed)
    try { [IO.Directory]::Delete($completed, $true) }
    catch { Write-Warning "backup temporário confirmado mantido em $completed" }
}

function Complete-CuraPluginTransactions {
    # Só após a escrita efetiva de installed.json. Nunca apaga estado de identidade.
    $confirmed = @($script:PluginTransactions)
    $script:PluginTransactions = @()
    foreach ($transaction in $confirmed) {
        Remove-CuraCommittedPluginTransaction -Transaction $transaction
    }
}

function Restore-CuraPendingPluginTransactions {
    param([string]$PluginsPath, [string]$LogPath, [string]$SnapshotPath)
    $parent = Split-Path $PluginsPath -Parent
    if (-not (Test-Path -LiteralPath $parent)) { return }
    foreach ($directory in @(Get-ChildItem -LiteralPath $parent -Directory -Force | Where-Object Name -like '.cura-plugin-transaction-*')) {
        if (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'journal de rollback em link recusado' }
        $journal = Join-Path $directory.FullName 'transaction.json'
        if (-not (Test-Path -LiteralPath $journal)) { continue }
        $transaction = Get-Content -LiteralPath $journal -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($transaction.Path -ne $directory.FullName -or $transaction.PluginsPath -ne $PluginsPath) { throw 'journal de rollback fora do diretório esperado' }
        if (@($transaction.Roots | Where-Object { Test-CuraFerramentasRoot $_ }).Count -and (Get-CuraFerramentasChannel $PluginsPath) -notin @('absent', 'biblioteca')) {
            if (@($transaction.Roots | Where-Object { -not (Test-CuraFerramentasRoot $_) }).Count) {
                throw "journal legado mistura Ferramentas protegido com outro produto; recuperação pendente em $($transaction.Path), sem nova atualização"
            }
            Write-CuraLog -LogPath $LogPath -Message "journal antigo da Biblioteca mantido sem recuperar sobre outro canal em $PluginsPath"
            continue
        }
        $receiptHashPath = Join-Path $directory.FullName 'receipt.sha256'
        if ($SnapshotPath -and (Test-Path -LiteralPath $SnapshotPath) -and (Test-Path -LiteralPath $receiptHashPath)) {
            $expected = [IO.File]::ReadAllText($receiptHashPath)
            if ($expected -eq (Get-FileHash -LiteralPath $SnapshotPath -Algorithm SHA256).Hash) {
                Remove-CuraCommittedPluginTransaction -Transaction $transaction
                continue
            }
        }
        Undo-CuraPluginTransaction -Transaction $transaction -LogPath $LogPath
    }
}

function Get-CuraPresentPluginReceipts {
    param($Plugins, [string]$PluginsPath)
    foreach ($plugin in $Plugins) {
        foreach ($root in $plugin.roots) {
            if ((Test-CuraPluginRoot $root) -and (Test-Path -LiteralPath (Join-Path $PluginsPath $root))) {
                # Um root ausente não torna os arquivos restantes órfãos.
                $plugin
                break
            }
        }
    }
}

function Test-CuraPluginPlan {
    param($Plugins, $OldPlugins)
    $owners = @{}
    $spellings = @{}
    for ($index = 0; $index -lt @($Plugins).Count; $index++) {
        $plugin = $Plugins[$index]
        $oldRoots = @($OldPlugins | Where-Object { $_.id -eq $plugin.id } | ForEach-Object { $_.roots })
        foreach ($root in @(@($plugin.roots) + $oldRoots | Select-Object -Unique)) {
            if (-not (Test-CuraPluginRoot $root)) { return $false }
            if ($owners.ContainsKey($root)) {
                if ($owners[$root] -ne $index -or $spellings[$root] -cne $root) { return $false }
            }
            $owners[$root] = $index
            $spellings[$root] = $root
        }
    }
    return $true
}

function Install-CuraPluginTransaction {
    param([string]$Stage, [string]$PluginsPath, [string[]]$Roots, [string[]]$OldRoots, [string]$LogPath, [bool]$LegacyRecognized = $false)
    $allRoots = @(@($Roots) + @($OldRoots) | Select-Object -Unique)
    $spellings = @{}
    foreach ($root in @($Roots) + @($OldRoots)) {
        if (-not (Test-CuraPluginRoot $root)) { throw "root recusado: $root" }
        if ($spellings.ContainsKey($root) -and $spellings[$root] -cne $root) { throw 'roots com colisão de caixa recusados' }
        $spellings[$root] = $root
    }
    foreach ($pending in @($script:PluginTransactions)) {
        if ($pending.PluginsPath -ne $PluginsPath) { continue }
        foreach ($root in $allRoots) {
            if ($pending.Roots -contains $root) { throw "transação sobreposta recusada: $root" }
        }
    }
    if (@($allRoots | Where-Object { Test-CuraFerramentasRoot $_ }).Count) {
        if (-not (Test-CuraFerramentasInstallAuthorized -PluginsPath $PluginsPath -LegacyRecognized $LegacyRecognized -LogPath $LogPath)) { return $false }
        if ((Get-CuraFerramentasChannel $Stage) -notin @('absent', 'biblioteca')) { throw 'payload Ferramentas de canal incompatível; Biblioteca não instala Warehouse' }
    }
    $check = Get-Item -LiteralPath $PluginsPath -Force -ErrorAction Stop
    while ($null -ne $check) {
        if (($check.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "ancestral com link recusado: $($check.FullName)" }
        $check = $check.Parent
    }
    $txnPath = Join-Path (Split-Path $PluginsPath -Parent) ('.cura-plugin-transaction-' + [guid]::NewGuid().ToString('N'))
    $transaction = [PSCustomObject]@{ Path = $txnPath; PluginsPath = $PluginsPath; Roots = $allRoots }
    $mutating = $false
    try {
        foreach ($part in @('reference', 'incoming', 'saved')) { New-Item -ItemType Directory -Path (Join-Path $txnPath $part) -Force | Out-Null }
        foreach ($root in $allRoots) {
            $target = Join-Path $PluginsPath $root
            if (Test-Path -LiteralPath $target) {
                $before = Get-CuraPluginTreeSignature $target
                $reference = Join-Path $txnPath "reference/$root"
                Copy-Item -LiteralPath $target -Destination $reference -Recurse -Force -ErrorAction Stop
                if ((Get-CuraPluginTreeSignature $reference) -ne $before) { throw "backup divergiu: $root" }
            }
        }
        foreach ($root in $Roots) {
            $source = Join-Path $Stage $root
            $incoming = Join-Path $txnPath "incoming/$root"
            Copy-Item -LiteralPath $source -Destination $incoming -Recurse -Force -ErrorAction Stop
            if ((Get-CuraPluginTreeSignature $source) -ne (Get-CuraPluginTreeSignature $incoming)) { throw "staging divergiu: $root" }
        }
        if (@($allRoots | Where-Object { Test-CuraFerramentasRoot $_ }).Count -and -not (Test-CuraFerramentasInstallAuthorized -PluginsPath $PluginsPath -LegacyRecognized $LegacyRecognized -LogPath $LogPath)) { throw 'canal alterado durante staging; roots preservados' }
        if (Get-Process -Name 'SketchUp*' -ErrorAction SilentlyContinue) { throw 'SketchUp aberto antes da substituição; plugin adiado' }
        $transaction | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $txnPath 'transaction.json') -Encoding UTF8 -ErrorAction Stop
        $script:PluginTransactions += $transaction
        $mutating = $true
        foreach ($root in $allRoots) {
            $target = Join-Path $PluginsPath $root
            if ((Test-CuraFerramentasRoot $root) -and (Get-CuraFerramentasChannel $PluginsPath) -notin @('absent','biblioteca')) { throw 'canal alterado durante substituição; roots preservados' }
            if (Test-Path -LiteralPath $target) { Move-Item -LiteralPath $target -Destination (Join-Path $txnPath "saved/$root") -ErrorAction Stop }
            if ($Roots -contains $root) {
                Move-Item -LiteralPath (Join-Path $txnPath "incoming/$root") -Destination $target -ErrorAction Stop
                if ((Get-CuraPluginTreeSignature $target) -ne (Get-CuraPluginTreeSignature (Join-Path $Stage $root))) { throw "instalação divergiu: $root" }
            }
        }
        return $true
    } catch {
        Write-CuraLog -LogPath $LogPath -Message "erro / substituição não concluída: $($_.Exception.Message)" -IsError
        if ($mutating) { Undo-CuraPluginTransaction -Transaction $transaction -LogPath $LogPath }
        elseif (Test-Path -LiteralPath $txnPath) { [IO.Directory]::Delete($txnPath, $true) }
        return $false
    }
}

function Wait-CuraSketchUpClosed {
    # Verifica (e, se interativo, aguarda) que o SketchUp não está aberto.
    # -Quiet: adia (exit 0), sem alarde, igual ao check inicial. Interativo:
    # pede pra fechar e espera enter, com opção de cancelar. Chamada tanto no
    # início do fluxo quanto de novo logo antes da 1ª remoção/Expand-Archive
    # (o download dos payloads pode levar minutos e o SketchUp pode ter sido
    # aberto nesse meio tempo).
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [switch]$Quiet
    )
    if ($Quiet) {
        if (Get-Process -Name "SketchUp*" -ErrorAction SilentlyContinue) {
            Write-CuraLog -LogPath $LogPath -Message "quiet: SketchUp aberto, adiando update."
            exit 0
        }
    } else {
        while ($true) {
            $procs = Get-Process -Name "SketchUp*" -ErrorAction SilentlyContinue
            if (-not $procs) { break }
            Write-Host "o SketchUp está aberto. feche o programa e pressione enter para continuar (ou digite 'sair' para cancelar)."
            $resp = Read-Host
            if ($resp -match '^(sair|exit|q)$') {
                Write-CuraLog -LogPath $LogPath -Message "aviso: instalação cancelada pelo usuário (SketchUp aberto)."
                exit 2
            }
        }
    }
}

function Copy-CuraFontFile {
    # Fonte já instalada fica carregada na sessão do Windows, e Copy-Item por
    # cima falha com "arquivo em uso" mesmo com bytes idênticos (reinstalação,
    # upgrade e auto-update batiam nisso toda rodada). Mesmo SHA-256 no destino
    # = nada a copiar. Hash diferente segue pro Copy-Item e, se travado, o erro
    # sobe pro catch do passo 8 como antes. Devolve $true se copiou.
    param([string]$Source, [string]$Destination)
    if ((Test-Path -LiteralPath $Destination -PathType Leaf) -and
        (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash) {
        return $false
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    return $true
}

function Get-CuraPhotoshopSpec {
    # Normaliza o bloco "photoshop" do manifest num unico lugar (o passo 8a e o
    # no-op precisam da MESMA leitura). Devolve $null quando o bloco esta
    # ausente OU vazio ("photoshop": {} , ou file/sha256 os dois vazios/null):
    # os dois casos sao "etapa pulada em silencio", igual ao install.sh, que ve
    # tudo isso como campo vazio. Bloco meio-preenchido volta com valid=$false
    # pra virar AVISO la embaixo (nunca erro: o upscaler e bonus).
    param($Manifest)
    if ($null -eq $Manifest.photoshop) { return $null }
    $f = "$($Manifest.photoshop.file)"
    $s = "$($Manifest.photoshop.sha256)"
    if ([string]::IsNullOrWhiteSpace($f) -and [string]::IsNullOrWhiteSpace($s)) { return $null }
    $valid = (Test-CuraSafeLeafName -Name $f) -and ($s -match '^[0-9a-fA-F]{64}$')
    return [PSCustomObject]@{ file = $f; sha256 = $s; valid = $valid }
}

function Get-CuraTemplateSpec {
    param($Manifest)
    if ($null -eq $Manifest.sketchup_template) { return $null }
    $spec = $Manifest.sketchup_template
    # Um nome fixo evita ADS, nomes reservados e caminhos vindos do manifest.
    $valid = ("$($spec.file)" -ceq 'CURA.skp') -and
        ("$($spec.sha256)" -match '^[0-9a-fA-F]{64}$') -and
        ("$($spec.min_sketchup)" -match '^20\d\d$')
    return [PSCustomObject]@{ file = "$($spec.file)"; sha256 = "$($spec.sha256)"; min_sketchup = $spec.min_sketchup; valid = $valid }
}

function Test-CuraTemplatePath {
    # Recusa junctions/symlinks em qualquer ancestral antes de ler ou escrever.
    param([string]$Path)
    try {
        $cursor = [IO.Path]::GetFullPath($Path)
        while ($cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
            if ($null -ne $item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
            $cursor = [IO.Path]::GetDirectoryName($cursor)
        }
        return $true
    } catch { return $false }
}

function Get-CuraTemplatePath {
    param($Version)
    return Join-Path (Join-Path $Version.VersionDir 'SketchUp\Templates') 'CURA.skp'
}

function Test-CuraTemplatesCurrent {
    param($Manifest, $OldSnapshot, $DetectedVersions)
    $spec = Get-CuraTemplateSpec -Manifest $Manifest
    if ($null -eq $spec) { return $true }
    if (-not $spec.valid) { return $false }
    foreach ($ver in @($DetectedVersions)) {
        if ($ver.Year -lt [int]$spec.min_sketchup) { continue }
        $path = Get-CuraTemplatePath -Version $ver
        $receipt = @($OldSnapshot.sketchup_templates | Where-Object { $_.file -eq $path -and $_.sha256 -eq $spec.sha256 })
        if ($receipt.Count -eq 0 -or -not (Test-CuraTemplatePath -Path $path)) { return $false }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
        # O recibo confirma a versão distribuída. Não desfaz edições pessoais
        # do template em toda execução diária do updater.
    }
    return $true
}

function Install-CuraTemplates {
    param($Manifest, $OldSnapshot, $DetectedVersions, [string]$BaseUrl, [string]$TempDir, [string]$LogPath, [switch]$Quiet)
    # Carrega recibos anteriores mesmo numa falha parcial; não perde o uninstall.
    $receipts = @(@($OldSnapshot.sketchup_templates) | Where-Object { $null -ne $_ })
    $result = [PSCustomObject]@{ receipts = $receipts; success = $true }
    $spec = Get-CuraTemplateSpec -Manifest $Manifest
    if ($null -eq $spec) { return $result }
    try {
        if (-not $spec.valid) { throw 'bloco sketchup_template inválido' }
        $targets = @($DetectedVersions | Where-Object { $_.Year -ge [int]$spec.min_sketchup })
        if ($targets.Count -eq 0) { return $result }
        $payload = Join-Path $TempDir 'template-payload.skp'
        if (-not (Get-CuraAsset -BaseUrl $BaseUrl -FileName $spec.file -OutFile $payload -LogPath $LogPath)) { throw 'download do template falhou' }
        if ((Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash -ne $spec.sha256) { throw 'sha256 do template não confere' }
        # Nesta etapa plugins/fontes já podem ter sido escritos: nunca exit
        # antes do snapshot. Adia só o template e permite gravar os recibos.
        if (Get-Process -Name 'SketchUp*' -ErrorAction SilentlyContinue) { throw 'SketchUp aberto; template adiado para a próxima atualização' }
        foreach ($ver in $targets) {
            try {
                $dest = Get-CuraTemplatePath -Version $ver
                if (-not (Test-CuraTemplatePath -Path $dest)) { throw 'caminho contém junction ou link simbólico' }
                $parent = Split-Path -Parent $dest
                New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
                $old = @($receipts | Where-Object { $_.file -eq $dest })
                # Reparar outra versão/arquivo não deve desfazer personalizações
                # de um template que já recebeu este mesmo payload.
                if (@($old | Where-Object { $_.sha256 -eq $spec.sha256 }).Count -gt 0 -and (Test-Path -LiteralPath $dest -PathType Leaf)) { continue }
                $same = (Test-Path -LiteralPath $dest -PathType Leaf) -and ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -eq $spec.sha256)
                $owned = ($old.Count -gt 0 -and $old[0].owned -eq $true)
                if (-not $same) {
                    if (Test-Path -LiteralPath $dest) {
                        if (-not (Test-Path -LiteralPath $dest -PathType Leaf)) { throw 'destino não é um arquivo' }
                        $backup = "$dest.cura-backup-$([guid]::NewGuid().ToString('N'))"
                        $originalHash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
                        Copy-Item -LiteralPath $dest -Destination $backup -ErrorAction Stop
                        if ((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -ne $originalHash) { throw 'backup do template não confere' }
                        Write-CuraLog -LogPath $LogPath -Message "template anterior preservado: $backup"
                    }
                    # Substitui só depois de preparar uma cópia completa no mesmo volume.
                    $staged = Join-Path $parent ('.cura-template-' + [guid]::NewGuid().ToString('N') + '.tmp')
                    try {
                        Copy-Item -LiteralPath $payload -Destination $staged -ErrorAction Stop
                        if ((Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash -ne $spec.sha256) { throw 'cópia do template não confere' }
                        Move-Item -LiteralPath $staged -Destination $dest -Force -ErrorAction Stop
                    } finally {
                        if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged -Force -ErrorAction SilentlyContinue }
                    }
                    $owned = $true
                }
                $receipts = @($receipts | Where-Object { $_.file -ne $dest })
                $receipts += [PSCustomObject]@{ year = $ver.Year; file = $dest; sha256 = $spec.sha256; owned = $owned }
                Write-CuraLog -LogPath $LogPath -Message "template CURA disponível no SketchUp $($ver.Year): $dest"
            } catch {
                $result.success = $false
                Write-CuraLog -LogPath $LogPath -Message "erro / template SketchUp $($ver.Year): $($_.Exception.Message)" -IsError
            }
        }
    } catch {
        $result.success = $false
        Write-CuraLog -LogPath $LogPath -Message "erro / template: $($_.Exception.Message)" -IsError
    }
    $result.receipts = $receipts
    return $result
}

function Remove-CuraTemplates {
    param($Receipts, [string]$SketchUpRoot, [string]$LogPath)
    $success = $true
    foreach ($receipt in @($Receipts)) {
        try {
            if ($null -eq $receipt -or $receipt.owned -ne $true -or "$($receipt.year)" -notmatch '^20\d\d$' -or "$($receipt.sha256)" -notmatch '^[0-9a-fA-F]{64}$') { continue }
            $expected = Get-CuraTemplatePath -Version ([PSCustomObject]@{ VersionDir = (Join-Path $SketchUpRoot "SketchUp $($receipt.year)") })
            if ($receipt.file -ne $expected -or -not (Test-CuraTemplatePath -Path $expected)) { continue }
            if (Test-Path -LiteralPath $expected -PathType Leaf) {
                if ((Get-FileHash -LiteralPath $expected -Algorithm SHA256).Hash -eq $receipt.sha256) {
                    Remove-Item -LiteralPath $expected -Force -ErrorAction Stop
                    Write-CuraLog -LogPath $LogPath -Message "template removido: $expected (backups preservados)"
                } else {
                    Write-CuraLog -LogPath $LogPath -Message "template editado pelo usuário, preservado: $expected"
                }
            }
        } catch {
            $success = $false
            Write-CuraLog -LogPath $LogPath -Message "aviso: falha ao remover template; recibo será mantido: $($_.Exception.Message)"
        }
    }
    return $success
}

# >>> organizacao
# Pasta de organização do cura: a mesma "00_ORGANIZAÇÃO PASTA" do pacote 8.0/9.0
# das aulas (01_Recebidos ... 05_Entrega), criada dentro da pasta Downloads do
# aluno. Regras que NÃO mudam sem pensar duas vezes:
#   - Quando roda: (a) rodada MANUAL do instalador, mesmo sem versão nova (ver o
#     ramo no-op no fluxo principal); (b) atualização de verdade, inclusive a do
#     auto-update quando sai versão nova. A rodada diária SEM versão nova sai antes,
#     no no-op, e não mexe em nada. Se a pasta não existe mais, cria de novo; se
#     existe, não toca em nada (nem completa subpasta que o aluno tenha apagado).
#     Decisão do João, 04/12/2026. Consequência assumida: quem apaga ou renomeia a
#     pasta de propósito a vê voltar na próxima rodada manual ou atualização.
#   - nunca cria a pasta Downloads; só entra numa que já existe.
#   - NÃO entra no snapshot: o -Uninstall remove tudo que está lá, e aqui moram
#     os projetos do aluno.
#   - CreateDirectory nunca sobrescreve nem apaga.
#   - falhar aqui nunca derruba a instalação (só loga e tenta de novo na próxima).
#   - o resumo final SEMPRE diz o que houve (criada agora ou já está no lugar).
# Separador "/" de propósito: o .NET normaliza no Windows e o teste roda em
# qualquer host.
function Get-CuraOrganizacaoTree {
    return @(
        '01_Recebidos',
        '02_Referências',
        '03_Desenvolvimento/01_2D_Desenhos 2D/01_Valorizadas',
        '03_Desenvolvimento/01_2D_Desenhos 2D/02_Apoio',
        '03_Desenvolvimento/01_2D_Desenhos 2D/03_Superados',
        '03_Desenvolvimento/02_3D_Desenhos 3D/01_Apoio',
        '03_Desenvolvimento/02_3D_Desenhos 3D/02_Superados',
        '03_Desenvolvimento/03_CR_Croquis',
        '03_Desenvolvimento/04_DG_Diagrama',
        '03_Desenvolvimento/05_TX_Texto e Tabelas',
        '03_Desenvolvimento/06_IM_Imagens',
        '04_Apresentação/01_Peças Graficas',
        '04_Apresentação/02_Pranchas e Cadernos',
        '05_Entrega'
    )
}

# Pasta Downloads do usuário. Pode estar redirecionada (OneDrive, outro disco),
# então pergunta ao Windows antes de cair no caminho padrão.
function Get-CuraDownloadsPath {
    $path = $null
    try {
        $shell = New-Object -ComObject Shell.Application
        $path = $shell.NameSpace('shell:Downloads').Self.Path
    } catch {
        $path = $null
    }
    if ([string]::IsNullOrWhiteSpace($path)) {
        try {
            $key = '{374DE290-123F-4565-9164-39C4925E467B}'
            $raw = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name $key -ErrorAction Stop).$key
            $path = [Environment]::ExpandEnvironmentVariables([string]$raw)
        } catch {
            $path = $null
        }
    }
    if ([string]::IsNullOrWhiteSpace($path)) {
        $path = Join-Path ([Environment]::GetFolderPath('UserProfile')) 'Downloads'
    }
    return $path
}

function Install-CuraOrganizacao {
    param(
        [string]$DownloadsPath,
        [Parameter(Mandatory = $true)][string]$LogPath
    )
    $result = [PSCustomObject]@{ created = $false; reason = ''; root = '' }
    if ([string]::IsNullOrWhiteSpace($DownloadsPath) -or -not (Test-Path -LiteralPath $DownloadsPath -PathType Container)) {
        $result.reason = 'sem-downloads'
        Write-CuraLog -LogPath $LogPath -Message "aviso: pasta Downloads não encontrada ($DownloadsPath); pasta de organização não criada."
        return $result
    }
    $root = Join-Path $DownloadsPath '00_ORGANIZAÇÃO PASTA'
    if (Test-Path -LiteralPath $root -PathType Container) {
        $result.reason = 'existe'
        $result.root = $root
        Add-CuraLogFileOnly -LogPath $LogPath -Message "organização: já está em $root"
        return $result
    }
    $falhou = $false
    foreach ($rel in (Get-CuraOrganizacaoTree)) {
        try {
            [void][System.IO.Directory]::CreateDirectory((Join-Path $root $rel))
        } catch {
            $falhou = $true
            Write-CuraLog -LogPath $LogPath -Message "aviso: não consegui criar $rel em $root ($($_.Exception.Message))"
        }
    }
    if ($falhou) {
        $result.reason = 'falha'
        Write-CuraLog -LogPath $LogPath -Message "pasta de organização incompleta em $root (sem permissão em Downloads?) - o resto da biblioteca seguiu normal. log: $LogPath."
        return $result
    }
    $result.created = $true
    $result.reason = 'criada'
    $result.root = $root
    # só no arquivo de log: o aviso ao aluno vem no resumo final (Write-CuraSuccessSummary)
    Add-CuraLogFileOnly -LogPath $LogPath -Message "organização: criada em $root"
    return $result
}

# Linha de log sem eco no console (o resumo final é quem fala com o aluno).
function Add-CuraLogFileOnly {
    param([string]$LogPath, [string]$Message)
    try {
        Add-Content -LiteralPath $LogPath -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
    } catch {
        # se o log não puder ser escrito, não trava o fluxo
    }
}
# <<< organizacao

# >>> resumo
# Resumo final amigável do console: lista do que foi feito, o aviso de
# atualização automática e os próximos passos. A tela final do Setup.exe é outro
# texto (installer.iss, FinishedLabel): o console fecha junto com o processo.
# Só imprime; quem decide o que entra na lista é o fluxo principal.
function Write-CuraSuccessSummary {
    param(
        [string]$PluginSummary,
        [string]$VersionsList,
        [int]$FontsCount,
        [int]$TemplateCount,
        [string]$OrganizacaoRoot,
        [string]$OrganizacaoStatus = 'criada',
        [int]$PhotoshopCount,
        [string]$PhotoshopDir,
        [switch]$UpdaterFailed,
        [string]$BelowMinNote,
        [string]$LogPath
    )
    Write-Host ""
    Write-Host "  tudo pronto! a biblioteca cura está instalada. veja o que foi feito:"
    Write-Host ""
    if (-not [string]::IsNullOrWhiteSpace($PluginSummary)) {
        Write-Host "    - plugin $PluginSummary instalado no SketchUp $VersionsList"
    } else {
        Write-Host "    - plugin cura | ferramentas: nenhum plugin da Biblioteca foi substituído; instalações de outros canais (como a Extension Warehouse) foram preservadas"
    }
    if ($TemplateCount -eq 1) {
        Write-Host "    - template CURA instalado (seu modelo padrão não foi alterado)"
    } elseif ($TemplateCount -gt 1) {
        Write-Host "    - template CURA instalado em $TemplateCount versões do SketchUp (seu modelo padrão não foi alterado)"
    }
    if (-not [string]::IsNullOrWhiteSpace($OrganizacaoRoot)) {
        if ($OrganizacaoStatus -eq 'existe') {
            Write-Host "    - pasta de organização já está em: $OrganizacaoRoot"
        } else {
            Write-Host "    - pasta de organização criada em: $OrganizacaoRoot"
        }
    }
    if ($FontsCount -eq 1) {
        Write-Host "    - 1 fonte instalada"
    } elseif ($FontsCount -gt 1) {
        Write-Host "    - $FontsCount fontes instaladas"
    }
    if ($PhotoshopCount -gt 0) {
        Write-Host "    - cura upscaler instalado para o Photoshop"
    }
    if (-not [string]::IsNullOrWhiteSpace($BelowMinNote)) {
        Write-Host ""
        Write-Host "  atenção: $BelowMinNote"
    }
    Write-Host ""
    Write-Host "  atualização automática"
    if ($UpdaterFailed) {
        Write-Host "    não foi possível ativar neste computador (política ou permissão do Windows)."
        Write-Host "    para receber versões novas, rode este instalador de novo quando o suporte avisar."
    } else {
        Write-Host "    a biblioteca se atualiza sozinha: quando você entra no Windows e uma"
        Write-Host "    vez por dia, com o SketchUp fechado. o que ela instalou fica sempre na"
        Write-Host "    versão mais recente, e você não precisa rodar este instalador de novo."
    }
    Write-Host ""
    Write-Host "  próximos passos"
    $n = 1
    if (-not [string]::IsNullOrWhiteSpace($PluginSummary)) {
        Write-Host "    $n. abra o SketchUp e confira o menu Extensões > cura | ferramentas"
        $n++
    }
    if ($FontsCount -gt 0) {
        Write-Host "    $n. se alguma fonte não aparecer no seu programa, feche e abra o programa"
        Write-Host "       (ou faça logoff e login)"
        $n++
    }
    if ($PhotoshopCount -gt 0) {
        Write-Host "    $n. pra ligar o atalho F2 do cura upscaler, abra o Photoshop em"
        Write-Host "       Arquivo > Scripts > Procurar e escolha"
        Write-Host "       $PhotoshopDir\instalar-cura-upscaler.jsx (uma vez só)"
        $n++
    }
    if ($n -eq 1) {
        Write-Host "    nenhum: está tudo certo."
    }
    Write-Host ""
    # aviso de beta - remover quando a biblioteca sair do beta (ver README).
    Write-Host "  esta é uma versão beta: seguimos testando e corrigindo. se algo falhar, mande o log pro suporte."
    Write-Host "  log: $LogPath"
    Write-Host ""
}
# <<< resumo

function Test-CuraUpToDate {
    # Decide se dá pra pular a instalação inteira (no-op). Só quando NADA mudou:
    # mesma biblioteca_version no snapshot, toda versão do SketchUp detectada já
    # está no snapshot com seus arquivos no lugar, e todas as fontes no lugar.
    # Se surgiu um SketchUp novo (não presente no snapshot), NÃO é no-op — tem
    # que instalar os plugins nele.
    param(
        [Parameter(Mandatory = $true)]$Manifest,
        $OldSnapshot,
        $DetectedVersions,
        $TemplateVersions = $DetectedVersions
    )
    if ($null -eq $OldSnapshot) { return $false }
    if ($OldSnapshot.biblioteca_version -ne $Manifest.biblioteca_version) { return $false }
    if ($script:ChannelReceiptsRetired) { return $false }

    foreach ($ver in $DetectedVersions) {
        $snapVer = $null
        foreach ($sv in $OldSnapshot.sketchup_versions) {
            if ($sv.year -eq $ver.Year) { $snapVer = $sv; break }
        }
        if ($null -eq $snapVer) {
            # Um perfil exclusivamente Warehouse não precisa de recibo Biblioteca.
            $needsManagedVersion = $false
            foreach ($plugin in $Manifest.plugins) {
                if ($plugin.id -ne 'cura-ferramentas' -or (Get-CuraFerramentasChannel $ver.PluginsPath) -ne 'warehouse') { $needsManagedVersion = $true; break }
            }
            if ($needsManagedVersion) { return $false }
            continue
        }

        # Autoritativo contra o MANIFEST atual, não contra o que o snapshot
        # registrou: todo root de todo plugin do manifest precisa existir de
        # verdade no Plugins/ desta versão. Corrige o caso de uma rodada
        # anterior ter falhado em instalar um plugin (sha256/download) - se o
        # snapshot só tivesse os plugins que ela registrou, o no-op passaria
        # mesmo faltando plugin em disco.
        foreach ($plugin in $Manifest.plugins) {
            if ($plugin.id -eq 'cura-ferramentas') {
                if ((Get-CuraFerramentasChannel $ver.PluginsPath) -eq 'warehouse') { continue }
                if (-not (Test-CuraFerramentasInstallAuthorized -PluginsPath $ver.PluginsPath -LegacyRecognized (Test-CuraLegacyFerramentasReceipt $OldSnapshot $ver.PluginsPath) -LogPath $LogPath)) { return $false }
            }
            foreach ($r in $plugin.roots) {
                if (-not (Test-Path -LiteralPath (Join-Path $ver.PluginsPath $r))) { return $false }
            }
        }
    }

    if (-not (Test-CuraTemplatesCurrent -Manifest $Manifest -OldSnapshot $OldSnapshot -DetectedVersions $TemplateVersions)) { return $false }

    foreach ($f in $OldSnapshot.fonts) {
        if (-not (Test-Path -LiteralPath $f.file)) { return $false }
    }
    # Cura upscaler: só entra na conta quando o manifest BAIXADO tem o bloco
    # photoshop e ele é válido. Manifest velho (sem bloco) ou quebrado não pode
    # furar o no-op por causa de arquivo que ele nem gerencia - senão toda
    # rodada do updater reinstalaria a biblioteca inteira à toa.
    $psSpecNoop = Get-CuraPhotoshopSpec -Manifest $Manifest
    if (($null -ne $psSpecNoop) -and $psSpecNoop.valid) {
        # o Where-Object não é decorativo: snapshot antigo SEM a propriedade
        # photoshop (ou com ela null) vira @($null) - Count 1 com um elemento
        # nulo, e o Test-Path abaixo receberia $null e cuspiria um erro vermelho
        # cru no console do aluno. O retorno já estava certo (fura o no-op);
        # o que sobrava era o barulho.
        $psSnap = @(@($OldSnapshot.photoshop) | Where-Object { $null -ne $_ })
        # Manifest COM bloco e snapshot SEM nenhum arquivo do upscaler: a etapa
        # bônus nunca completou (download/escrita falhou numa rodada anterior -
        # falha que, de propósito, não derruba a instalação nem segura a
        # biblioteca_version). Fura o no-op pra tentar de novo: é este teste que
        # transforma "bônus falhou hoje" em "bônus retentado amanhã".
        if ($psSnap.Count -eq 0) { return $false }
        foreach ($p in $psSnap) {
            if (-not (Test-Path -LiteralPath $p.file)) { return $false }
        }
    }
    return $true
}

# O console some quando o instalador termina e a tela final do Setup.exe é texto
# fixo: esta marca é como ela sabe se a frase "se atualiza sozinha" é verdade
# neste computador (installer.iss lê updater.falhou). Só informativa: nunca
# derruba a instalação.
function Set-CuraUpdaterMarker {
    param([string]$AppDataDir, [bool]$Failed)
    try {
        $marker = Join-Path $AppDataDir 'updater.falhou'
        if ($Failed) {
            [IO.File]::WriteAllText($marker, 'auto-update indisponivel')
        } elseif (Test-Path -LiteralPath $marker) {
            Remove-Item -LiteralPath $marker -Force
        }
    } catch {
        # ignora
    }
}

function Register-CuraUpdater {
    # Registra a tarefa agendada per-user (sem admin) que roda o auto-update:
    # no logon + diária de reserva. A ação baixa SEMPRE o install.ps1 mais
    # recente da release oficial e roda -Quiet. Falha aqui é aviso, nunca erro
    # fatal — a instalação principal já terminou com sucesso quando chegamos aqui.
    param(
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$OfficialBaseUrl,
        [Parameter(Mandatory = $true)][string]$LogPath
    )
    try {
        # comando interno: TLS 1.2, baixa o install.ps1 latest pro TEMP e roda
        # -Quiet. Empacotado com -EncodedCommand (base64 UTF-16LE) pra não
        # depender de escaping de aspas na linha de comando da tarefa agendada.
        # Roda o baixado como PROCESSO FILHO (não `&` direto): install.ps1
        # termina com `exit`, que mataria este wrapper inteiro antes de
        # conseguir copiar o script pro cache depois. Rodando como filho, o
        # exit code vem por $LASTEXITCODE sem derrubar o wrapper. Se rodou
        # até um dos exit codes esperados do próprio script (0/1/2/3 - ou seja,
        # não foi um crash/parse error), copia o baixado por cima do cache em
        # {localappdata}\CURA-Biblioteca\install.ps1 (se o dir existir), pra
        # que o uninstall do Inno (que roda essa cópia congelada) também
        # receba fixes futuros.
        $requestFunction = ${function:New-CuraHttpsRequest}.ToString()
        $receiveFunction = ${function:Receive-CuraHttpsFile}.ToString()
        $inner = @"
function New-CuraHttpsRequest {
$requestFunction
}
function Receive-CuraHttpsFile {
$receiveFunction
}
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
`$u='$OfficialBaseUrl/install.ps1'
`$o=Join-Path `$env:TEMP 'cura-updater.ps1'
try { Receive-CuraHttpsFile -Url `$u -OutFile `$o -TimeoutSec 60 } catch { exit 0 }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `$o -Quiet
`$code = `$LASTEXITCODE
if (`$code -eq 0 -or `$code -eq 1 -or `$code -eq 2 -or `$code -eq 3) {
    `$cache = Join-Path `$env:LOCALAPPDATA 'CURA-Biblioteca'
    if (Test-Path -LiteralPath `$cache) {
        Copy-Item -LiteralPath `$o -Destination (Join-Path `$cache 'install.ps1') -Force -ErrorAction SilentlyContinue
    }
}
exit `$code
"@
        $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
        $psArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $enc"

        if (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue) {
            $action    = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $psArgs
            $trigLogon = New-ScheduledTaskTrigger -AtLogOn
            $trigDaily = New-ScheduledTaskTrigger -Daily -At "12:00"
            # roda como o usuário atual, privilégio limitado (sem admin), só quando logado.
            $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
            $settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopOnIdleEnd -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
            Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($trigLogon, $trigDaily) `
                -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
            Write-CuraLog -LogPath $LogPath -Message "auto-update registrado (logon + diária)"
        } else {
            # fallback sem o módulo ScheduledTasks (Win7 + WMF 5.1): schtasks.exe
            # (só logon). O /TR aceita no máximo 262 caracteres e o
            # -EncodedCommand sozinho passa de 1800 - embutir o base64 aqui
            # nunca criava a tarefa. Grava o wrapper como arquivo e aponta a
            # tarefa pra ele (~135 caracteres).
            $updaterPath = Join-Path $AppDataDir "updater.ps1"
            Set-Content -LiteralPath $updaterPath -Value $inner -Encoding UTF8
            # as \" são pro schtasks, não pro PowerShell: ele repassa a string
            # inteira entre aspas e o schtasks precisa das aspas internas pra
            # aguentar um caminho de perfil com espaço.
            $tr = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \`"$updaterPath\`""
            & schtasks.exe /Create /TN $TaskName /TR $tr /SC ONLOGON /F 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-CuraLog -LogPath $LogPath -Message "auto-update registrado via schtasks (logon)"
            } else {
                Write-CuraLog -LogPath $LogPath -Message "aviso: não foi possível registrar o auto-update (schtasks retornou $LASTEXITCODE) - a biblioteca não vai se atualizar sozinha nesta máquina."
                $script:UpdaterFailed = $true
            }
        }
    } catch {
        Write-CuraLog -LogPath $LogPath -Message "aviso: não foi possível registrar o auto-update: $($_.Exception.Message)"
        $script:UpdaterFailed = $true
    }
    Set-CuraUpdaterMarker -AppDataDir $AppDataDir -Failed ([bool]$script:UpdaterFailed)
}

function Unregister-CuraUpdater {
    param(
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$LogPath
    )
    try {
        # log honesto: só diz que desregistrou se alguma das duas vias tirou a
        # tarefa de verdade. "não estava registrada" também é informação útil
        # numa triagem de "o aluno não recebe update".
        $removido = $false
        if (Get-Command Unregister-ScheduledTask -ErrorAction SilentlyContinue) {
            try {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
                $removido = $true
            } catch {
                $removido = $false
            }
        }
        if (-not $removido) {
            & schtasks.exe /Delete /TN $TaskName /F 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { $removido = $true }
        }
        if ($removido) {
            Write-CuraLog -LogPath $LogPath -Message "auto-update desregistrado"
        } else {
            Write-CuraLog -LogPath $LogPath -Message "auto-update não estava registrado (nada a remover)"
        }
    } catch {
        # tarefa pode nem existir — ignorar
    }
}

function Invoke-CuraUninstall {
    param(
        [Parameter(Mandatory = $true)][string]$SnapshotPath,
        [Parameter(Mandatory = $true)][string]$LogPath,
        [switch]$Force
    )
    if (-not (Test-Path -LiteralPath $SnapshotPath)) {
        Write-Host "nada instalado por este instalador (nenhum snapshot encontrado)."
        exit 0
    }

    # Reaproveita Get-CuraOldSnapshot (já protegido com try/catch) em vez de
    # ler/parsear cru aqui - snapshot corrompido não pode virar exceção não
    # tratada no meio do -Uninstall.
    $snap = Get-CuraOldSnapshot -SnapshotPath $SnapshotPath
    if ($null -eq $snap) {
        Write-CuraLog -LogPath $LogPath -Message "aviso: snapshot ilegível ou corrompido ($SnapshotPath) - nada a desinstalar."
        Write-Host "não foi possível ler o registro desta instalação (arquivo corrompido)."
        Write-Host "log: $LogPath"
        exit 0
    }

    Write-Host "itens que serão removidos:"
    Remove-CuraWarehouseReceipts -OldSnapshot $snap -LogPath $LogPath
    $channelBlocked = $false
    foreach ($ver in $snap.sketchup_versions) {
        foreach ($p in $ver.plugins) {
            Write-Host "  - plugin $($p.name) v$($p.version) (SketchUp $($ver.year))"
        }
    }
    foreach ($f in $snap.fonts) {
        Write-Host "  - fonte: $($f.file)"
    }
    foreach ($p in $snap.photoshop) {
        Write-Host "  - photoshop: $($p.file)"
    }
    foreach ($t in $snap.sketchup_templates) {
        if ($t.owned -eq $true) { Write-Host "  - template: $($t.file) (só se não foi editado; backups ficam)" }
    }
    # a lista acima não deixa claro que os 3 arquivos do upscaler moram numa
    # pasta da MÁQUINA (C:\Users\Public), não do perfil: quem confirma achando
    # que remove "a minha instalação" tira o atalho F2 de todo mundo que usa
    # este computador.
    if (@($snap.photoshop).Count -gt 0) {
        Write-Host "o cura upscaler é compartilhado - remover tira ele de todos os usuários deste computador."
    }

    if (-not $Force) {
        $resp = Read-Host "confirma a remoção? (s/n)"
        if ($resp -notmatch '^[sSyY]') {
            Write-Host "cancelado pelo usuário. nada foi removido."
            exit 0
        }
    }

    # Whitelist de prefixo no PARENTDIR: Remove-CuraExact já valida o Name
    # (path-traversal), mas o plugins_path em si vem cru do snapshot - se
    # estiver corrompido/adulterado apontando pra fora da árvore do
    # SketchUp, nada deveria ser removido lá. Mesma ideia da whitelist de
    # fontes logo abaixo.
    $sketchUpRootUninstall = [System.IO.Path]::GetFullPath((Join-Path $env:APPDATA "SketchUp"))
    foreach ($ver in $snap.sketchup_versions) {
        $pluginsPathSafe = $false
        try {
            $resolvedPluginsPath = [System.IO.Path]::GetFullPath($ver.plugins_path)
            $pluginsPathSafe = $resolvedPluginsPath.StartsWith($sketchUpRootUninstall, [StringComparison]::OrdinalIgnoreCase)
        } catch {
            $pluginsPathSafe = $false
        }
        if (-not $pluginsPathSafe) {
            Write-CuraLog -LogPath $LogPath -Message "aviso: plugins_path fora do diretório esperado, ignorado: $($ver.plugins_path)"
            continue
        }
        foreach ($p in $ver.plugins) {
            $ownsFerramentas = (Get-CuraFerramentasChannel $ver.plugins_path) -eq 'biblioteca' -or (Test-CuraLegacyFerramentasReceipt $snap $ver.plugins_path)
            if (@($p.roots | Where-Object { Test-CuraFerramentasRoot $_ }).Count -and -not (Test-CuraFerramentasInstallAuthorized -PluginsPath $ver.plugins_path -LegacyRecognized $ownsFerramentas -LogPath $LogPath)) {
                $channelBlocked = $true
                continue
            }
            foreach ($r in $p.roots) {
                if (Test-CuraFerramentasRoot $r) {
                    $now = Get-CuraFerramentasChannel $ver.plugins_path
                    if ($now -in @('warehouse','invalid')) { $channelBlocked = $true; Write-CuraLog -LogPath $LogPath -Message "canal alterado; uninstall preservou $r"; continue }
                }
                Remove-CuraExact -ParentDir $ver.plugins_path -Name $r -LogPath $LogPath
            }
        }
    }
    # Whitelist de prefixo (espelha is_allowed_removal_path do install.sh):
    # só remove o arquivo de fonte do snapshot se ele está DENTRO do dir de
    # fontes per-user esperado - nunca confia cegamente no path gravado.
    $winFontsDirUninstall = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
    foreach ($f in $snap.fonts) {
        $fontInsideExpectedDir = $false
        try {
            $resolvedFont     = [System.IO.Path]::GetFullPath($f.file)
            $resolvedFontsDir = [System.IO.Path]::GetFullPath($winFontsDirUninstall)
            $fontInsideExpectedDir = $resolvedFont.StartsWith($resolvedFontsDir, [StringComparison]::OrdinalIgnoreCase)
        } catch {
            $fontInsideExpectedDir = $false
        }
        if (-not $fontInsideExpectedDir) {
            Write-CuraLog -LogPath $LogPath -Message "aviso: caminho de fonte fora do diretório esperado, ignorado: $($f.file)"
            continue
        }
        if (Test-Path -LiteralPath $f.file) {
            Remove-Item -LiteralPath $f.file -Force -ErrorAction SilentlyContinue
            Write-CuraLog -LogPath $LogPath -Message "fonte removida: $($f.file)"
        }
        # -ErrorAction não suprime erro de BINDING: reg_name vazio no snapshot
        # estouraria aqui no meio da desinstalação.
        if (-not [string]::IsNullOrEmpty($f.reg_name)) {
            Remove-ItemProperty -Path $script:FontsRegKey -Name $f.reg_name -ErrorAction SilentlyContinue
        }
    }

    # Cura Upscaler: mesma whitelist de prefixo das fontes, agora contra a pasta
    # compartilhada. Ela é da BIBLIOTECA (só este instalador escreve lá), então
    # o -Uninstall pode tirar o que registrou. Como a pasta é da máquina e não
    # do perfil, isso remove o upscaler pra todos os usuários - decisão
    # consciente: um .atn com caminho fixo não tem versão per-user, e deixar
    # arquivo pra trás depois de "removida deste computador" seria pior.
    # com a barra no fim de propósito: sem ela, "...\CURA-Biblioteca-outracoisa"
    # passaria no StartsWith e viraria alvo de remoção.
    $psDirUninstall = [System.IO.Path]::GetFullPath($script:PhotoshopDir).TrimEnd('\') + '\'
    foreach ($p in $snap.photoshop) {
        $psInsideExpectedDir = $false
        try {
            # ".." em qualquer posição reprova ANTES de qualquer normalização
            # (paridade com is_allowed_removal_path do install.sh): o caminho vem
            # do installed.json, que é arquivo em disco e pode estar adulterado,
            # e não existe caso legítimo com ".." no snapshot.
            if ("$($p.file)" -notmatch '\.\.') {
                $resolvedPs = [System.IO.Path]::GetFullPath($p.file)
                $psInsideExpectedDir = $resolvedPs.StartsWith($psDirUninstall, [StringComparison]::OrdinalIgnoreCase)
            }
        } catch {
            $psInsideExpectedDir = $false
        }
        if (-not $psInsideExpectedDir) {
            Write-CuraLog -LogPath $LogPath -Message "aviso: caminho do photoshop fora do diretório esperado, ignorado: $($p.file)"
            continue
        }
        if (Test-Path -LiteralPath $p.file) {
            Remove-Item -LiteralPath $p.file -Force -ErrorAction SilentlyContinue
            Write-CuraLog -LogPath $LogPath -Message "cura upscaler removido: $($p.file)"
        }
    }
    # as pastas saem só se ficaram vazias (outro usuário pode ter instalado).
    foreach ($d in @($script:PhotoshopDir, $script:PhotoshopBaseDir)) {
        if ((Test-Path -LiteralPath $d) -and (@(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue).Count -eq 0)) {
            Remove-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not (Remove-CuraTemplates -Receipts $snap.sketchup_templates -SketchUpRoot $sketchUpRootUninstall -LogPath $LogPath)) {
        Write-CuraLog -LogPath $LogPath -Message 'erro / desinstalação incompleta. snapshot preservado; feche programas e tente novamente.' -IsError
        exit 2
    }
    if ($channelBlocked) {
        Write-CuraLog -LogPath $LogPath -Message 'desinstalação parcial: Ferramentas sem propriedade confirmada preservado; recibo mantido' -IsError
        exit 2
    }
    Unregister-CuraUpdater -TaskName $script:UpdaterTaskName -LogPath $LogPath

    Remove-Item -LiteralPath $SnapshotPath -Force -ErrorAction SilentlyContinue
    Write-CuraLog -LogPath $LogPath -Message "desinstalação concluída. snapshot removido."
    Write-Host ""
    Write-Host "biblioteca cura removida deste computador."
    Write-Host "log: $LogPath"
    exit 0
}

# ============================================================================
# Fluxo principal
# ============================================================================

Write-CuraBanner -LogPath $LogPath

# --- Lock de concorrência: mutex nomeado per-user. Evita dois processos
# mexendo ao mesmo tempo em Plugins/ e installed.json - ex.: a Tarefa
# Agendada dispara no logon/12h bem na hora em que o aluno roda o
# Setup.exe de novo. WaitOne(0) não espera: se já tem dono, desiste na hora
# em vez de travar (o próximo gatilho do updater tenta de novo sozinho).
# Vale pro fluxo de instalação E pro -Uninstall - por isso é adquirido antes
# do "if ($Uninstall)". Liberado no finally lá embaixo.
$script:CuraMutex = New-Object System.Threading.Mutex($false, 'Local\CuraBibliotecaInstaller')
$script:CuraMutexOwned = $false
try {
    $script:CuraMutexOwned = $script:CuraMutex.WaitOne(0)
} catch [System.Threading.AbandonedMutexException] {
    # dono anterior encerrou sem liberar (crash) - ainda assim conseguimos o lock
    $script:CuraMutexOwned = $true
}
if (-not $script:CuraMutexOwned) {
    Write-CuraLog -LogPath $LogPath -Message "aviso: outra operação da biblioteca cura já está em andamento - encerrando."
    if (-not $Quiet) {
        Write-Host "outra operação da biblioteca cura já está em andamento. tente novamente em alguns instantes."
    }
    $script:CuraMutex.Dispose()
    exit 0
}

function Invoke-CuraLimpar {
    # "limpar SketchUp": esvazia o Plugins/ de TODA versão encontrada,
    # preservando só o que começa com cura_. NUNCA apaga — MOVE pra uma pasta
    # de recuperação em Documentos, porque aqui a gente mexe em plugin pago de
    # terceiro (TT_Lib2 é dependência de Solid Inspector², Vertex Tools,
    # QuadFace Tools).
    # ponytail: sem seleção item-a-item, e o -MinVersion 0 é de propósito —
    # limpeza tem que pegar todas as versões, inclusive as que o instalador
    # pula. Se um dia precisar de escolha por plugin, vira UI no próprio plugin.
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [switch]$Force
    )

    $destinoBase = Join-Path ([Environment]::GetFolderPath('MyDocuments')) `
        ("cura-plugins-removidos\" + (Get-Date -Format "yyyy-MM-dd-HHmm"))

    $achados = @()
    foreach ($v in @(Get-CuraSketchUpVersions -MinVersion 0)) {
        if (-not (Test-Path -LiteralPath $v.PluginsPath)) { continue }
        foreach ($item in Get-ChildItem -LiteralPath $v.PluginsPath -Force -ErrorAction SilentlyContinue) {
            # su_* são os plugins que a própria Trimble instala aqui
            # (su_sandbox = Sandbox Tools, su_dynamiccomponents, su_solarnorth).
            # Mover isso tira ferramenta nativa do SketchUp do aluno.
            if ($item.Name -like 'cura_*' -or $item.Name -like 'su_*') { continue }
            # lixo do Explorer que o -Force traz junto: não é plugin, não
            # entra na contagem (o mac já ignora o equivalente, .DS_Store).
            if ($item.Name -in @('desktop.ini', 'Thumbs.db')) { continue }
            $achados += [PSCustomObject]@{ Year = $v.Year; Path = $item.FullName; Name = $item.Name }
        }
    }

    if ($achados.Count -eq 0) {
        Write-Host "nada pra limpar: só o cura está instalado."
        return
    }

    Write-Host ""
    Write-Host "vão sair do SketchUp $($achados.Count) itens:"
    foreach ($a in $achados) { Write-Host "  SketchUp $($a.Year)  ->  $($a.Name)" }
    Write-Host ""
    Write-Host "eles NÃO serão apagados. vão pra:"
    Write-Host "  $destinoBase"
    Write-Host "o cura | ferramentas fica onde está."

    if (-not $Force) {
        $resp = Read-Host "confirma? [s/N]"
        if ($resp -notmatch '^(s|sim)$') {
            Write-Host "cancelado, nada foi movido."
            return
        }
    }

    $movidos = 0
    $falhas  = 0
    foreach ($a in $achados) {
        $destino = Join-Path $destinoBase ("SketchUp " + $a.Year)
        New-Item -ItemType Directory -Path $destino -Force | Out-Null
        # nome já ocupado no destino (duas limpezas no mesmo minuto, ou o mesmo
        # plugin em duas versões do SketchUp) ganha sufixo em vez de estourar o
        # Move-Item.
        $alvo = Join-Path $destino $a.Name
        $n = 2
        while (Test-Path -LiteralPath $alvo) {
            $alvo = Join-Path $destino ($a.Name + "-" + $n)
            $n++
        }
        try {
            Move-Item -LiteralPath $a.Path -Destination $alvo -Force
            Write-CuraLog -LogPath $LogPath -Message "limpeza: movido $($a.Path)"
            $movidos++
        } catch {
            # Move-Item de PASTA não atravessa volume ("must have identical
            # roots") - acontece de verdade com Documentos redirecionado pro D:
            # ou pra um servidor. Copia e só então apaga a origem: se a cópia
            # falhar, a origem fica intacta.
            try {
                Copy-Item -LiteralPath $a.Path -Destination $alvo -Recurse -Force
                Remove-Item -LiteralPath $a.Path -Recurse -Force
                Write-CuraLog -LogPath $LogPath -Message "limpeza: movido (cópia + remoção, volumes diferentes) $($a.Path)"
                $movidos++
            } catch {
                Write-CuraLog -LogPath $LogPath -Message "limpeza: não consegui mover $($a.Name) - $($_.Exception.Message)" -IsError
                Write-Host "não consegui mover $($a.Name) — pulei."
                $falhas++
            }
        }
    }

    $itemWord = if ($movidos -eq 1) { "item movido" } else { "itens movidos" }
    Write-Host ""
    if ($falhas -gt 0) {
        Write-Host "$movidos $itemWord, $falhas não saíram (veja o log)."
    } else {
        Write-Host "pronto. $movidos $itemWord."
    }
    Write-Host "tudo que saiu está em:"
    Write-Host "  $destinoBase"
    Write-Host "arrependeu? é só arrastar de volta pra pasta Plugins."
    Write-Host "abra o SketchUp pra conferir."
}

try {
    if ($Limpar) {
        if ($Quiet) {
            Write-CuraLog -LogPath $LogPath -Message "-Limpar não roda em modo silencioso: exige confirmação." -IsError
            exit 2
        }
        # mexer em Plugins/ com o SketchUp aberto deixa a limpeza pela metade:
        # plugin com binário nativo carregado (.so/.dll) trava o Move-Item, e o
        # programa ainda reescreve arquivo lá ao fechar. A limpeza é sempre
        # interativa, então o modo interativo do Wait é o certo aqui.
        Wait-CuraSketchUpClosed -LogPath $LogPath
        # sem -Force: a confirmação da limpeza é sempre pedida (README e o
        # --limpar do mac não têm escape).
        Invoke-CuraLimpar -LogPath $LogPath
        exit 0
    }

    if ($Uninstall) {
        Invoke-CuraUninstall -SnapshotPath $SnapshotPath -LogPath $LogPath -Force:$Force
    }

    # --- 2. SketchUp aberto? ---
    # Quiet (auto-update): não trocar arquivo embaixo do programa rodando. Se
    # estiver aberto, adia pro próximo gatilho (exit 0, sem alarde).
    # Interativo: pede pra fechar (não mata o processo).
    Wait-CuraSketchUpClosed -LogPath $LogPath -Quiet:$Quiet

    $TempDir = Join-Path $env:TEMP ("cura-biblioteca-" + [System.IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Path $TempDir -Force | Out-Null

    try {
        Update-CuraInstallerCache -SourcePath $PSCommandPath -AppDataDir $AppDataDir -LogPath $LogPath
        # --- 3. Baixa manifest.json ---
        $manifestPath = Join-Path $TempDir "manifest.json"
        $ok = Get-CuraAsset -BaseUrl $BaseUrl -FileName "manifest.json" -OutFile $manifestPath -LogPath $LogPath
        if (-not $ok) {
            Write-CuraLog -LogPath $LogPath -Message "erro / não foi possível baixar manifest.json. sem internet ou GitHub inacessível." -IsError
            # registra o auto-update mesmo sem manifest: a máquina que pegou a
            # internet fora se conserta sozinha no próximo logon, sem depender
            # de o aluno rodar o Setup.exe de novo. A função é tolerante a
            # falha e idempotente.
            Register-CuraUpdater -TaskName $script:UpdaterTaskName -OfficialBaseUrl $script:OfficialBaseUrl -LogPath $LogPath
            Write-Host ""
            Write-Host "log completo em: $LogPath"
            exit 2
        }
        $manifestRaw = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8
        $manifest = $manifestRaw | ConvertFrom-Json

        $oldSnapshot = Get-CuraOldSnapshot -SnapshotPath $SnapshotPath
        Remove-CuraWarehouseReceipts -OldSnapshot $oldSnapshot -LogPath $LogPath
        $hadErrors = $false

        # --- 4/5. Detecta versões do SketchUp ---
        # @() força array mesmo quando exatamente 1 versão é detectada (o
        # PowerShell 5.1 "desembrulha" coleção de 1 elemento no retorno de
        # função, o que quebraria .Count mais abaixo).
        $allVersions = @(Get-CuraSketchUpVersions -MinVersion 0)
        foreach ($detectedVersion in $allVersions) {
            Restore-CuraPendingPluginTransactions -PluginsPath $detectedVersion.PluginsPath -LogPath $LogPath -SnapshotPath $SnapshotPath
        }
        $versions = @($allVersions | Where-Object { $_.Year -ge $manifest.min_sketchup })
        # versões antigas demais pro release atual: não recebem plugin, mas
        # precisam aparecer na mensagem final - senão o aluno cujo único
        # SketchUp é o 2017 lê "SketchUp não encontrado", que é falso.
        $belowMin = @($allVersions | Where-Object { $_.Year -lt $manifest.min_sketchup })
        $noSketchUpFound = ($versions.Count -eq 0)

        # --- No-op: nada mudou desde a última instalação? pula tudo. Mantém o
        # auto-update diário/logon barato e não fica re-extraindo plugin à toa
        # (re-churn de arquivo reindexaria o SketchUp sem motivo). ---
        if (Test-CuraUpToDate -Manifest $manifest -OldSnapshot $oldSnapshot -DetectedVersions $versions -TemplateVersions $allVersions) {
            Write-CuraLog -LogPath $LogPath -Message "no-op: biblioteca já na versão $($manifest.biblioteca_version)."
            # self-cura: garante que a tarefa agendada existe/está com a
            # definição mais recente mesmo quando não há nada pra
            # (re)instalar - interativo OU -Quiet (idempotente via
            # Register-ScheduledTask -Force). Sem isso, o wrapper do updater
            # nunca se atualiza sozinho: a tarefa roda sempre -Quiet, então
            # só o ramo -not $Quiet nunca bastava.
            Register-CuraUpdater -TaskName $script:UpdaterTaskName -OfficialBaseUrl $script:OfficialBaseUrl -LogPath $LogPath
            if (-not $Quiet) {
                Write-Host ""
                Write-Host "biblioteca já está atualizada (v$($manifest.biblioteca_version)). nada a fazer."
                # rodada manual: o aluno pediu, então a pasta de organização volta se não
                # existir mais, mesmo sem versão nova. -Quiet (diária) segue sem tocar em nada.
                try {
                    $orgNoop = Install-CuraOrganizacao -DownloadsPath (Get-CuraDownloadsPath) -LogPath $LogPath
                    if ($orgNoop.reason -eq 'criada') { Write-Host "pasta de organização criada em: $($orgNoop.root)" }
                    elseif ($orgNoop.reason -eq 'existe') { Write-Host "pasta de organização já está em: $($orgNoop.root)" }
                } catch {
                    Write-CuraLog -LogPath $LogPath -Message "aviso: pasta de organização não criada: $($_.Exception.Message)"
                }
                Write-Host "log: $LogPath"
            }
            exit 0
        }

        $snapshotVersions = @()
        $successfulPluginInstalls = @()

        if ($noSketchUpFound) {
            Write-CuraLog -LogPath $LogPath -Message "aviso: nenhuma instalação do SketchUp (>= $($manifest.min_sketchup)) foi encontrada. instalando somente as fontes; instale o SketchUp e rode este instalador de novo para os plugins."
        } else {
            # --- 7a. Baixa e verifica cada payload de plugin uma única vez ---
            $verifiedPlugins = @()
            foreach ($plugin in $manifest.plugins) {
                if ($plugin.id -eq 'cura-ferramentas' -and @($versions | Where-Object { (Get-CuraFerramentasChannel $_.PluginsPath) -ne 'warehouse' }).Count -eq 0) {
                    Write-CuraLog -LogPath $LogPath -Message 'Ferramentas está no canal Warehouse em todas as versões detectadas; payload da Biblioteca dispensado'
                    continue
                }
                if (-not (Test-CuraSafeLeafName $plugin.file)) { $hadErrors = $true; continue }
                $destFile = Join-Path $TempDir $plugin.file
                $ok = Get-CuraPluginPayload -Plugin $plugin -BaseUrl $BaseUrl -OutFile $destFile -LogPath $LogPath
                if (-not $ok) {
                    Write-CuraLog -LogPath $LogPath -Message "erro / falha ao baixar $($plugin.name) ($($plugin.file)). este item não será instalado." -IsError
                    $hadErrors = $true
                    continue
                }
                $hash = (Get-FileHash -LiteralPath $destFile -Algorithm SHA256).Hash
                if ($hash.ToLower() -ne $plugin.sha256.ToLower()) {
                    Write-CuraLog -LogPath $LogPath -Message "erro / sha256 não confere para $($plugin.file) (esperado $($plugin.sha256), obtido $hash). download corrompido, item não será instalado." -IsError
                    $hadErrors = $true
                    continue
                }
                try {
                    # Extração/validação completa antes de qualquer remoção.
                    $zipPath = Join-Path $TempDir ([guid]::NewGuid().ToString('N') + '.zip')
                    Copy-Item -LiteralPath $destFile -Destination $zipPath -Force
                    $stagePath = Join-Path $TempDir ([guid]::NewGuid().ToString('N') + '-stage')
                    Prepare-CuraPluginPayload -Plugin $plugin -Archive $zipPath -Stage $stagePath
                    $verifiedPlugins += [PSCustomObject]@{ Plugin = $plugin; StagePath = $stagePath }
                    Write-CuraLog -LogPath $LogPath -Message "payload validado e extraído: $($plugin.name) v$($plugin.version)"
                } catch {
                    Write-CuraLog -LogPath $LogPath -Message "erro / pacote inválido: $($_.Exception.Message); cópia anterior preservada." -IsError
                    $hadErrors = $true
                }
            }

            # --- 6. Re-checa SketchUp antes da 1ª remoção/Expand-Archive: o
            # download+verificação acima pode ter levado minutos, e o
            # processo pode ter sido aberto nesse meio tempo. ---
            Wait-CuraSketchUpClosed -LogPath $LogPath -Quiet:$Quiet

            # --- 6/7b. Por versão: limpeza (remove list + roots antigos/atuais) e instalação ---
            foreach ($ver in $versions) {
                if (-not (Test-Path -LiteralPath $ver.PluginsPath)) {
                    New-Item -ItemType Directory -Path $ver.PluginsPath -Force | Out-Null
                }

                # A lista histórica remove incluiu terceiros; a atualização só
                # substitui roots CURA validados. Limpeza permanece ação explícita.
                $installedPluginsForVersion = @()
                $oldPlugins = @()
                if ($null -ne $oldSnapshot) {
                    foreach ($oldVer in @($oldSnapshot.sketchup_versions)) {
                        if (($oldVer.year -eq $ver.Year) -and ($oldVer.plugins_path -eq $ver.PluginsPath)) {
                            $oldPlugins = @($oldVer.plugins)
                            $installedPluginsForVersion = @(Get-CuraPresentPluginReceipts -Plugins $oldPlugins -PluginsPath $ver.PluginsPath)
                        }
                    }
                }
                if (-not (Test-CuraPluginPlan -Plugins @($manifest.plugins) -OldPlugins $oldPlugins)) {
                    Write-CuraLog -LogPath $LogPath -Message "erro / plano de plugins inválido (roots sobrepostos); SketchUp $($ver.Year) preservado." -IsError
                    $hadErrors = $true
                    $snapshotVersions += [PSCustomObject]@{ year = $ver.Year; plugins_path = $ver.PluginsPath; plugins = $installedPluginsForVersion }
                    continue
                }
                foreach ($vp in $verifiedPlugins) {
                    if ($vp.Plugin.id -eq 'cura-ferramentas' -and (Get-CuraFerramentasChannel $ver.PluginsPath) -eq 'warehouse') {
                        Write-CuraLog -LogPath $LogPath -Message "canal Warehouse preservado em SketchUp $($ver.Year); atualização pela Biblioteca ignorada"
                        continue
                    }
                    $oldRoots = @($oldPlugins | Where-Object { $_.id -eq $vp.Plugin.id } | ForEach-Object { $_.roots })
                    if (Install-CuraPluginTransaction -Stage $vp.StagePath -PluginsPath $ver.PluginsPath -Roots @($vp.Plugin.roots) -OldRoots $oldRoots -LogPath $LogPath -LegacyRecognized (Test-CuraLegacyFerramentasReceipt $oldSnapshot $ver.PluginsPath)) {
                        $installedPluginsForVersion = @($installedPluginsForVersion | Where-Object { $_.id -ne $vp.Plugin.id })
                        $installedPluginsForVersion += [PSCustomObject]@{ id = $vp.Plugin.id; name = $vp.Plugin.name; version = $vp.Plugin.version; roots = $vp.Plugin.roots }
                        $successfulPluginInstalls += $vp
                        Write-CuraLog -LogPath $LogPath -Message "instalado e verificado $($vp.Plugin.name) v$($vp.Plugin.version) em SketchUp $($ver.Year)"
                    } else { $hadErrors = $true }
                }

                $snapshotVersions += [PSCustomObject]@{
                    year         = $ver.Year
                    plugins_path = $ver.PluginsPath
                    plugins      = $installedPluginsForVersion
                }
            }
        }

        # --- 8. Fontes (independe de ter SketchUp encontrado ou não) ---
        $installedFonts = @()
        if ($null -ne $manifest.fonts) {
            $fontsZipDest = Join-Path $TempDir $manifest.fonts.file
            $ok = Get-CuraAsset -BaseUrl $BaseUrl -FileName $manifest.fonts.file -OutFile $fontsZipDest -LogPath $LogPath
            if (-not $ok) {
                Write-CuraLog -LogPath $LogPath -Message "erro / falha ao baixar fontes ($($manifest.fonts.file)). fontes não serão instaladas." -IsError
                $hadErrors = $true
            } else {
                $fontsHash = (Get-FileHash -LiteralPath $fontsZipDest -Algorithm SHA256).Hash
                if ($fontsHash.ToLower() -ne $manifest.fonts.sha256.ToLower()) {
                    Write-CuraLog -LogPath $LogPath -Message "erro / sha256 não confere para $($manifest.fonts.file). fontes não serão instaladas." -IsError
                    $hadErrors = $true
                } else {
                    # Passo inteiro dentro de try/catch: descompactar, criar o
                    # dir de fontes do perfil e a chave do registro são passos
                    # arriscados (ACL, redirecionamento, disco cheio) e uma
                    # exceção aqui subiria pro catch global - que faz exit 2
                    # ANTES de gravar o snapshot e de registrar o auto-update,
                    # deixando plugin em disco sem installed.json. Mesma
                    # maquinaria de $hadErrors já usada nos plugins: falha de
                    # fonte vira "fica pra próxima rodada".
                    try {
                        $fontsZipRenamed = Join-Path $TempDir "fonts-payload.zip"
                        Copy-Item -LiteralPath $fontsZipDest -Destination $fontsZipRenamed -Force
                        $fontsExtractDir = Join-Path $TempDir "fonts-extract"
                        New-Item -ItemType Directory -Path $fontsExtractDir -Force | Out-Null
                        # ZipFile em vez de Expand-Archive: a maioria dos
                        # arquivos tem colchete no nome (Inter[opsz,wght].ttf,
                        # convenção das Google Fonts variáveis) e o
                        # Expand-Archive do PS 5.1 trata colchete como wildcard
                        # em alguns caminhos internos. A API .NET não tem
                        # semântica de glob nenhuma.
                        Add-Type -AssemblyName System.IO.Compression.FileSystem
                        [System.IO.Compression.ZipFile]::ExtractToDirectory($fontsZipRenamed, $fontsExtractDir)

                        $winFontsDir = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
                        New-Item -ItemType Directory -Path $winFontsDir -Force | Out-Null

                        # A chave de fontes per-user NÃO existe num perfil que
                        # nunca instalou fonte (PC recém-formatado): ela nasce
                        # junto com o diretório acima, no primeiro uso.
                        # New-ItemProperty cria VALOR, não cria a chave. Test-Path
                        # antes do New-Item pra nunca mexer numa chave que já
                        # tem as fontes do aluno dentro.
                        $fontsKeyOk = $true
                        if (-not (Test-Path -LiteralPath $script:FontsRegKey)) {
                            try {
                                New-Item -Path $script:FontsRegKey -Force | Out-Null
                            } catch {
                                Write-CuraLog -LogPath $LogPath -Message "erro / não consegui criar a chave de fontes do usuário: $($_.Exception.Message). fontes não serão registradas." -IsError
                                $hadErrors = $true
                                $fontsKeyOk = $false
                            }
                        }

                        # O nome do VALOR no registro é o que o Windows mostra na
                        # lista de fontes. Pra .ttc ele precisa listar TODAS as
                        # faces da coleção separadas por " & ", senão só a primeira
                        # aparece no Photoshop/InDesign/Illustrator. Esses nomes são
                        # gerados junto com o fonts.zip (tools/make_fonts.py) e vêm
                        # em names.json — aqui não dá pra ler a name table sem
                        # dependência externa.
                        $regNames = @{}
                        $namesJson = Join-Path $fontsExtractDir "names.json"
                        if (Test-Path -LiteralPath $namesJson) {
                            try {
                                $parsed = Get-Content -LiteralPath $namesJson -Raw -Encoding UTF8 | ConvertFrom-Json
                                foreach ($p in $parsed.PSObject.Properties) { $regNames[$p.Name] = $p.Value }
                            } catch {
                                Write-CuraLog -LogPath $LogPath -Message "names.json ilegível, caindo no nome do arquivo: $($_.Exception.Message)"
                            }
                        }

                        # Copiar o arquivo e gravar o registro PERSISTE a fonte,
                        # mas quem publica a lista na sessão em curso é o logon.
                        # AddFontResourceW + broadcast de WM_FONTCHANGE fazem as
                        # fontes aparecerem sem reiniciar o computador.
                        # Best-effort: se o Add-Type falhar, segue sem isso.
                        $script:FontApiOk = $false
                        try {
                            if (-not ('Cura.FontApi' -as [type])) {
                                Add-Type -Namespace Cura -Name FontApi -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern int AddFontResourceW(string path);
[DllImport("user32.dll", CharSet = CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
'@
                            }
                            $script:FontApiOk = $true
                        } catch {
                            Write-CuraLog -LogPath $LogPath -Message "aviso: não deu pra carregar a api de fontes do Windows ($($_.Exception.Message)) - as fontes só aparecem depois de logoff e login."
                        }

                        if ($fontsKeyOk) {
                            $fontFiles = Get-ChildItem -LiteralPath $fontsExtractDir -Recurse -File | Where-Object {
                                $_.Extension -match '^\.(ttf|otf|ttc)$'
                            }
                            foreach ($f in $fontFiles) {
                                # coleção sem nome pronto no names.json não pode
                                # ser instalada: o nome do registro teria que
                                # listar todas as faces separadas por " & " e
                                # aqui não dá pra ler a name table. Registrada
                                # pelo nome do arquivo, só a 1ª face apareceria
                                # nos programas e o aluno teria que desinstalar
                                # na mão - fonte que fica pra próxima rodada é
                                # o estrago menor.
                                if ((-not $regNames.ContainsKey($f.Name)) -and ($f.Extension -ieq '.ttc')) {
                                    Write-CuraLog -LogPath $LogPath -Message "erro / sem nome de registro para $($f.Name) - coleção não instalada (só a 1ª face apareceria nos programas)." -IsError
                                    $hadErrors = $true
                                    continue
                                }
                                try {
                                    if ($regNames.ContainsKey($f.Name)) {
                                        $regName = $regNames[$f.Name]
                                    } else {
                                        # (TrueType) vale pra .ttf e pra .ttc com
                                        # outlines glyf; (OpenType) é só pra CFF (.otf).
                                        $sufixo = if ($f.Extension -ieq '.otf') { '(OpenType)' } else { '(TrueType)' }
                                        $regName = "$([System.IO.Path]::GetFileNameWithoutExtension($f.Name)) $sufixo"
                                    }
                                    $destFontPath = Join-Path $winFontsDir $f.Name
                                    $fontCopied = Copy-CuraFontFile -Source $f.FullName -Destination $destFontPath
                                    # Registro e AddFontResourceW também no caso
                                    # idêntico: repõem valor de registro que tenha
                                    # sumido; repetir na sessão só soma referência.
                                    New-ItemProperty -Path $script:FontsRegKey -Name $regName -Value $destFontPath -PropertyType String -Force | Out-Null
                                    if ($script:FontApiOk) {
                                        [Cura.FontApi]::AddFontResourceW($destFontPath) | Out-Null
                                    }
                                    $fontMsg = if ($fontCopied) { "fonte instalada: $($f.Name)" } else { "fonte já instalada (idêntica, cópia pulada): $($f.Name)" }
                                    Write-CuraLog -LogPath $LogPath -Message $fontMsg
                                    $installedFonts += [PSCustomObject]@{ file = $destFontPath; reg_name = $regName }
                                } catch {
                                    # arquivo já instalado e travado por outro app
                                    # (Photoshop/InDesign aberto), antivírus, ACL.
                                    # Não apagar o destino no catch: pode ser fonte
                                    # do próprio aluno. Com $hadErrors a rodada
                                    # grava a version antiga e o updater retenta.
                                    Write-CuraLog -LogPath $LogPath -Message "erro / falha ao instalar a fonte $($f.Name) (arquivo em uso por outro app?): $($_.Exception.Message)" -IsError
                                    $hadErrors = $true
                                }
                            }

                            if ($script:FontApiOk -and $installedFonts.Count -gt 0) {
                                try {
                                    # HWND_BROADCAST (0xffff) / WM_FONTCHANGE (0x1d),
                                    # SMTO_ABORTIFHUNG + 1s pra não travar atrás de
                                    # programa pendurado.
                                    $fontMsgResult = [IntPtr]::Zero
                                    [Cura.FontApi]::SendMessageTimeout([IntPtr]0xffff, 0x1d, [IntPtr]::Zero, [IntPtr]::Zero, 2, 1000, [ref]$fontMsgResult) | Out-Null
                                } catch {
                                    Write-CuraLog -LogPath $LogPath -Message "aviso: não deu pra avisar os programas abertos sobre as fontes novas: $($_.Exception.Message)"
                                }
                            }
                        }
                    } catch {
                        Write-CuraLog -LogPath $LogPath -Message "erro / falha ao preparar/instalar as fontes: $($_.Exception.Message)" -IsError
                        $hadErrors = $true
                    }
                }
            }
        } else {
            Write-CuraLog -LogPath $LogPath -Message "manifest ainda sem fontes definidas - etapa pulada."
        }

        # --- 8a. Cura Upscaler (Photoshop) - BÔNUS. Três regras deste passo:
        #   1. independe de SketchUp (igual às fontes) e independe do Photoshop
        #      estar instalado: são 3 arquivos numa pasta compartilhada; quem
        #      liga o atalho F2 é o aluno rodando o instalar-cura-upscaler.jsx;
        #   2. NUNCA derruba a instalação NEM o exit code - download, sha256 ou
        #      escrita que falham viram AVISO e mais nada (sem $hadErrors): a
        #      biblioteca_version é gravada normalmente e o exit segue o que
        #      plugins/fontes deram (sucesso puro = 0), então uma falha só do
        #      bônus não abre mais o modal de erro do Inno (exit 2). O retry não
        #      vem do $hadErrors e sim do no-op (Test-CuraUpToDate), que exige os
        #      arquivos do upscaler no snapshot quando o manifest tem o bloco -
        #      falhou hoje, a rodada de amanhã fura o no-op e tenta de novo. Por
        #      isso o passo inteiro vive dentro de um try/catch, igual ao das
        #      fontes: exceção aqui não pode subir pro catch global e pular a
        #      gravação do snapshot;
        #   3. manifest sem o bloco, ou com o bloco vazio (cache antigo de uma
        #      release anterior) = etapa pulada em silêncio, sem apagar nada do
        #      que já está lá.
        $installedPhotoshop = @()
        $psSpec = Get-CuraPhotoshopSpec -Manifest $manifest
        if ($null -ne $psSpec) {
            try {
                $psFile = $psSpec.file
                $psSha  = $psSpec.sha256
                # validação pós-parse (espelha a do install.sh): bloco presente
                # mas quebrado não vira instalação sem conferência de integridade.
                if (-not $psSpec.valid) {
                    Write-CuraLog -LogPath $LogPath -Message "aviso: bloco 'photoshop' do manifest inválido (file='$psFile', sha256='$psSha') - cura upscaler não instalado. o resto da biblioteca seguiu normal."
                } else {
                    $psZipDest = Join-Path $TempDir $psFile
                    # -AsWarning: este passo é bônus e não derruba nada, então a
                    # falha de download não pode sair em terracota de "erro /".
                    $ok = Get-CuraAsset -BaseUrl $BaseUrl -FileName $psFile -OutFile $psZipDest -LogPath $LogPath -AsWarning
                    if (-not $ok) {
                        Write-CuraLog -LogPath $LogPath -Message "aviso: não deu pra baixar o cura upscaler ($psFile). o resto da biblioteca seguiu normal; o instalador tenta de novo sozinho mais tarde."
                    } else {
                        $psHash = (Get-FileHash -LiteralPath $psZipDest -Algorithm SHA256).Hash
                        if ($psHash.ToLower() -ne $psSha.ToLower()) {
                            Write-CuraLog -LogPath $LogPath -Message "aviso: sha256 não confere para $psFile. cura upscaler não instalado; o instalador tenta de novo sozinho mais tarde."
                        } else {
                            $psExtractDir = Join-Path $TempDir "photoshop-extract"
                            New-Item -ItemType Directory -Path $psExtractDir -Force | Out-Null
                            # ZipFile em vez de Expand-Archive pelo mesmo motivo
                            # das fontes: sem semântica de glob no nome do arquivo.
                            Add-Type -AssemblyName System.IO.Compression.FileSystem
                            [System.IO.Compression.ZipFile]::ExtractToDirectory($psZipDest, $psExtractDir)

                            New-Item -ItemType Directory -Path $script:PhotoshopDir -Force | Out-Null

                            $psFalhou = $false
                            foreach ($f in @(Get-ChildItem -LiteralPath $psExtractDir -Recurse -File)) {
                                if (-not (Test-CuraSafeLeafName -Name $f.Name)) { continue }
                                # try/catch por arquivo (padrão das fontes): um
                                # arquivo travado/sem permissão não pode abortar
                                # os outros dois.
                                try {
                                    $destPs = Join-Path $script:PhotoshopDir $f.Name
                                    # remove antes de copiar: arquivo gravado por
                                    # OUTRO usuário da máquina pode não ser
                                    # sobrescrivível, e é isso que faz a segunda
                                    # rodada ficar limpa em vez de meio-atualizada.
                                    Remove-Item -LiteralPath $destPs -Force -ErrorAction SilentlyContinue
                                    Copy-Item -LiteralPath $f.FullName -Destination $destPs -Force
                                    $installedPhotoshop += [PSCustomObject]@{ file = $destPs }
                                    Write-CuraLog -LogPath $LogPath -Message "cura upscaler: $destPs"
                                } catch {
                                    $psFalhou = $true
                                    Write-CuraLog -LogPath $LogPath -Message "aviso: não consegui gravar $($f.Name) em $($script:PhotoshopDir): $($_.Exception.Message)"
                                }
                            }

                            if ($psFalhou -or ($installedPhotoshop.Count -eq 0)) {
                                Write-CuraLog -LogPath $LogPath -Message "aviso: cura upscaler não instalado por completo (sem permissão na pasta compartilhada?) - o resto da biblioteca seguiu normal."
                            }
                        }
                    }
                }
            } catch {
                Write-CuraLog -LogPath $LogPath -Message "aviso: falha ao preparar/instalar o cura upscaler: $($_.Exception.Message). o resto da biblioteca seguiu normal."
            }
        } else {
            Write-CuraLog -LogPath $LogPath -Message "manifest sem o bloco photoshop (ou com o bloco vazio) - etapa pulada."
        }

        # --- 8a-bis. Cura upscaler que esta rodada NÃO gravou (etapa pulada, bloco
        # ausente/vazio, download falho, arquivo travado): carrega as entradas do
        # snapshot antigo pra frente, igual ao 8c das versões abaixo do mínimo.
        # Sem isso, o snapshot é reescrito sem elas e os arquivos que continuam
        # na pasta compartilhada viram órfãos eternos - invisíveis pro
        # -Uninstall, que passaria a "remover" uma instalação deixando arquivo
        # pra trás. É MERGE, não fallback: rodar só quando $installedPhotoshop
        # está vazio perde as entradas antigas exatamente na instalação PARCIAL
        # (1 dos 3 gravado, os outros 2 travados) - o caso em que mais tem
        # órfão pra registrar. Só carrega o que AINDA existe em disco (outro
        # usuário pode ter removido) e o que não foi gravado agora. ---
        if (($null -ne $oldSnapshot) -and ($null -ne $oldSnapshot.photoshop)) {
            $psPathsNovos = @($installedPhotoshop | ForEach-Object { $_.file })
            foreach ($oldPs in @($oldSnapshot.photoshop)) {
                if ($null -eq $oldPs) { continue }
                if ([string]::IsNullOrEmpty($oldPs.file)) { continue }
                if ($psPathsNovos -contains $oldPs.file) { continue }
                if (Test-Path -LiteralPath $oldPs.file) {
                    $installedPhotoshop += [PSCustomObject]@{ file = $oldPs.file }
                    Write-CuraLog -LogPath $LogPath -Message "mantido no snapshot sem update (cura upscaler não reinstalado nesta rodada): $($oldPs.file)"
                }
            }
        }

        # --- 8b. Fonte que saiu do payload: tira do disco e do registro. Sem
        # isso, fonte removida num release futuro ficaria pra sempre no
        # Photoshop do aluno E sumiria do snapshot (o -Uninstall nunca mais a
        # encontraria). Só roda em rodada limpa: com $hadErrors, o que está no
        # disco pode ser justamente o que não conseguiu ser reinstalado agora.
        # Mesma whitelist de prefixo do Invoke-CuraUninstall. ---
        if ((-not $hadErrors) -and ($null -ne $manifest.fonts) -and ($null -ne $oldSnapshot) -and ($null -ne $oldSnapshot.fonts)) {
            $arquivosNovos = @($installedFonts | ForEach-Object { $_.file })
            $fontsDirEsperado = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"))
            foreach ($old in $oldSnapshot.fonts) {
                if ($arquivosNovos -contains $old.file) { continue }
                $dentroDoEsperado = $false
                try {
                    $dentroDoEsperado = ([System.IO.Path]::GetFullPath($old.file)).StartsWith($fontsDirEsperado, [StringComparison]::OrdinalIgnoreCase)
                } catch {
                    $dentroDoEsperado = $false
                }
                if (-not $dentroDoEsperado) {
                    Write-CuraLog -LogPath $LogPath -Message "aviso: caminho de fonte fora do diretório esperado, ignorado: $($old.file)"
                    continue
                }
                if (Test-Path -LiteralPath $old.file) {
                    Remove-Item -LiteralPath $old.file -Force -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrEmpty($old.reg_name)) {
                    Remove-ItemProperty -Path $script:FontsRegKey -Name $old.reg_name -ErrorAction SilentlyContinue
                }
                Write-CuraLog -LogPath $LogPath -Message "fonte obsoleta removida: $($old.file)"
            }
        }

        # --- 8c. Versão do SketchUp antiga demais pro min_sketchup atual: o
        # plugin que um release anterior instalou nela continua lá e continua
        # funcionando. Carrega a entrada do snapshot antigo pra frente (só o
        # que ainda existe em disco) em vez de deixar sumir - senão o
        # -Uninstall nunca mais acharia essa cópia e a desinstalação viraria
        # incompleta e silenciosa. Nunca apagar por conta própria: quem
        # instalou não pediu pra perder a ferramenta, e o updater roda em
        # silêncio. ---
        $mantidosAbaixoDoMinimo = @()
        if (($null -ne $oldSnapshot) -and ($null -ne $oldSnapshot.sketchup_versions)) {
            foreach ($oldVer in $oldSnapshot.sketchup_versions) {
                if ($versions.Year -contains $oldVer.year) { continue }
                if ([string]::IsNullOrEmpty($oldVer.plugins_path)) { continue }
                $aindaEmDisco = @(Get-CuraPresentPluginReceipts -Plugins $oldVer.plugins -PluginsPath $oldVer.plugins_path)
                if ($aindaEmDisco.Count -gt 0) {
                    $snapshotVersions += [PSCustomObject]@{
                        year         = $oldVer.year
                        plugins_path = $oldVer.plugins_path
                        plugins      = $aindaEmDisco
                    }
                    $mantidosAbaixoDoMinimo += $oldVer.year
                    Write-CuraLog -LogPath $LogPath -Message "mantido no snapshot sem update (SketchUp $($oldVer.year) < min_sketchup $($manifest.min_sketchup)): $($oldVer.plugins_path)"
                }
            }
        }

        # Template nativo: todas as versões compatíveis, independente do mínimo dos plugins.
        $templateResult = Install-CuraTemplates -Manifest $manifest -OldSnapshot $oldSnapshot -DetectedVersions $allVersions -BaseUrl $BaseUrl -TempDir $TempDir -LogPath $LogPath -Quiet:$Quiet
        if (-not $templateResult.success) { $hadErrors = $true }

        # Pasta de organização nos Downloads (recriada em toda rodada se não existir;
        # fora do snapshot e nunca derruba a instalação - ver Install-CuraOrganizacao).
        $organizacaoRoot = ''
        $organizacaoStatus = 'criada'
        try {
            $orgResult = Install-CuraOrganizacao -DownloadsPath (Get-CuraDownloadsPath) -LogPath $LogPath
            if ($orgResult.reason -eq 'criada' -or $orgResult.reason -eq 'existe') {
                $organizacaoRoot = $orgResult.root
                $organizacaoStatus = $orgResult.reason
            }
        } catch {
            Write-CuraLog -LogPath $LogPath -Message "aviso: pasta de organização não criada: $($_.Exception.Message)"
        }

        # --- 9. Snapshot (para desinstalação futura) ---
        # Se algum item falhou (sha256/download/extração), grava a
        # biblioteca_version ANTIGA em vez da nova - senão a próxima rodada
        # do updater vê a version nova já batendo no snapshot e cai no no-op
        # (Test-CuraUpToDate), nunca mais retentando o item que faltou. Os
        # itens que instalaram com sucesso já ficam registrados normalmente
        # em $snapshotVersions/$installedFonts.
        $snapshotBibliotecaVersion = $manifest.biblioteca_version
        if ($hadErrors) {
            if ($null -ne $oldSnapshot) {
                $snapshotBibliotecaVersion = $oldSnapshot.biblioteca_version
            } else {
                $snapshotBibliotecaVersion = ""
            }
        }
        $snapshot = [PSCustomObject]@{
            biblioteca_version = $snapshotBibliotecaVersion
            installed_at       = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
            sketchup_versions  = $snapshotVersions
            fonts              = $installedFonts
            photoshop          = $installedPhotoshop
            sketchup_templates = @($templateResult.receipts)
        }
        # O backup dos plugins só é liberado depois da troca atômica do recibo.
        Save-CuraSnapshot -Snapshot $snapshot -SnapshotPath $SnapshotPath
        Complete-CuraPluginTransactions

        # --- 10. Auto-update: (re)registra a tarefa agendada sempre que uma
        # rodada chega até aqui - interativa OU -Quiet. Register-ScheduledTask
        # -Force é idempotente e atualiza a DEFINIÇÃO da tarefa (a instância
        # que está rodando agora, se for essa mesma tarefa, segue até o fim
        # normalmente); assim uma mudança futura no wrapper do updater
        # (Register-CuraUpdater) se propaga sozinha pro parque instalado, sem
        # depender de reinstalação manual.
        Register-CuraUpdater -TaskName $script:UpdaterTaskName -OfficialBaseUrl $script:OfficialBaseUrl -LogPath $LogPath

        # --- 11. Resumo final (voz cura: minúsculo, sem emoji, tag "ok /" só no
        # sucesso limpo - mesmo critério do install.sh: 1 = só "sem SketchUp",
        # 2 = qualquer falha de integridade/download, mesmo com SketchUp achado) ---
        Write-Host ""
        $fonteNoun  = if ($installedFonts.Count -eq 1) { "fonte" } else { "fontes" }
        $fonteVerbo = if ($installedFonts.Count -eq 1) { "instalada" } else { "instaladas" }
        # O upscaler chega instalado mas ainda desligado: quem carrega o atalho
        # F2 no Photoshop é o aluno, rodando o bootstrap uma vez. Sem esta
        # frase, os 3 arquivos ficam na pasta compartilhada sem ninguém saber.
        $psHint = ""
        if ($installedPhotoshop.Count -gt 0) {
            $psHint = "cura upscaler instalado: pra ligar o atalho F2, abra o Photoshop em Arquivo > Scripts > Procurar e escolha $($script:PhotoshopDir)\instalar-cura-upscaler.jsx (uma vez só)."
        }
        if ($noSketchUpFound) {
            # 1 = não tem SketchUp nenhum; 3 = tem, mas é anterior ao
            # min_sketchup. Códigos diferentes porque o installer.iss escreve a
            # tela final a partir daqui: com 1 ele manda "instale o SketchUp",
            # frase falsa (e ticket de suporte na certa) pra quem tem o 2017.
            $exitSemSketchUp = 1
            if ($belowMin.Count -gt 0) {
                # tem SketchUp sim, só é anterior ao min_sketchup deste release.
                # Dizer "não encontrado" aqui é falso e vira ticket de suporte.
                $exitSemSketchUp = 3
                $anosAntigos = (($belowMin | ForEach-Object { $_.Year } | Sort-Object) -join ", ")
                Write-Host "o cura | ferramentas pede SketchUp $($manifest.min_sketchup) ou mais novo. neste computador encontrei só o SketchUp $anosAntigos."
                if ($installedFonts.Count -gt 0) {
                    Write-Host "as fontes foram instaladas normalmente."
                }
            } else {
                if ($installedFonts.Count -gt 0) {
                    Write-Host "SketchUp não encontrado neste computador. $($installedFonts.Count) $fonteNoun $fonteVerbo."
                } else {
                    Write-Host "SketchUp não encontrado neste computador."
                }
                Write-Host "instale o SketchUp e rode este instalador novamente para concluir a instalação dos plugins."
            }
            if ($psHint) { Write-Host $psHint }
            Write-Host "log: $LogPath"
            exit $exitSemSketchUp
        }

        # Só o que passou na verificação de sha256 entra no resumo: montar a
        # lista a partir de $manifest.plugins faria o instalador afirmar que
        # instalou justamente o item que o download corrompeu.
        $pluginSummaryParts = @()
        foreach ($vp in @($successfulPluginInstalls | Sort-Object { $_.Plugin.id } -Unique)) {
            $pluginSummaryParts += "$($vp.Plugin.name) v$($vp.Plugin.version)"
        }
        $verWord = if ($versions.Count -eq 1) { "versão" } else { "versões" }
        $versionsList = ($versions | ForEach-Object { $_.Year }) -join ", "
        if ($pluginSummaryParts.Count -eq 0 -and -not $hadErrors) {
            $msg = "nenhum plugin da Biblioteca substituído; instalações de outros canais preservadas; $($installedFonts.Count) $fonteNoun."
        } elseif ($pluginSummaryParts.Count -eq 0) {
            $msg = "nenhum plugin instalado (falha de integridade) em $($versions.Count) $verWord do SketchUp ($versionsList); $($installedFonts.Count) $fonteNoun."
        } else {
            $pluginSummary = $pluginSummaryParts -join ", "
            $msg = "instalado e verificado: $pluginSummary. SketchUp detectado: $versionsList; $($installedFonts.Count) $fonteNoun."
        }

        if ($hadErrors) {
            Write-Host $msg
            Write-Host "algum item falhou (download, integridade ou fonte em uso) - veja o log para detalhes."
            if ($psHint) { Write-Host $psHint }
            if ($script:UpdaterFailed) { Write-Host "a atualização automática não pôde ser ativada neste computador (política ou permissão do windows). para receber versões novas, rode este instalador de novo quando o suporte avisar." }
            Write-Host "log: $LogPath"
            exit 2
        }

        # a linha "resumo: ok / ..." continua no log: é o que o suporte lê.
        try { Add-Content -LiteralPath $LogPath -Value ("[{0}] resumo: ok / {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8 } catch { }
        $belowNote = ''
        if ($mantidosAbaixoDoMinimo.Count -gt 0) {
            $belowNote = "o cura | ferramentas continua instalado no seu SketchUp $($mantidosAbaixoDoMinimo -join ', '), mas não recebe mais atualização - a partir desta versão pedimos o $($manifest.min_sketchup). pra tirar, use o desinstalador."
        }
        Write-CuraSuccessSummary -PluginSummary ($pluginSummaryParts -join ', ') -VersionsList $versionsList -FontsCount $installedFonts.Count -TemplateCount @($templateResult.receipts).Count -OrganizacaoRoot $organizacaoRoot -OrganizacaoStatus $organizacaoStatus -PhotoshopCount $installedPhotoshop.Count -PhotoshopDir $script:PhotoshopDir -UpdaterFailed:([bool]$script:UpdaterFailed) -BelowMinNote $belowNote -LogPath $LogPath
        exit 0
    } finally {
        # Directory.Delete (.NET) em vez de Remove-Item -Recurse: a pasta de
        # fontes extraídas (fonts-extract/) tem nomes como
        # Archivo[wdth,wght].ttf, e o PS 5.1 trata colchete como wildcard no
        # Remove-Item - uma instalação inteira, já com tudo gravado, morria
        # AQUI na limpeza e o Inno mostrava "a instalação encontrou um erro".
        # Lixo em temp é inofensivo; derrubar uma instalação completa não é -
        # por isso try/catch próprio, que nunca propaga.
        try {
            if (Test-Path -LiteralPath $TempDir) {
                [System.IO.Directory]::Delete($TempDir, $true)
            }
        } catch {
            Write-CuraLog -LogPath $LogPath -Message "aviso: não consegui limpar a pasta temporária ($TempDir): $($_.Exception.Message)"
        }
    }
} catch {
    Write-CuraLog -LogPath $LogPath -Message "erro / erro inesperado: $($_.Exception.Message)" -IsError
    Write-CuraLog -LogPath $LogPath -Message "linha $($_.InvocationInfo.ScriptLineNumber): $($_.ScriptStackTrace)"
    Write-Host ""
    Write-Host "log completo em: $LogPath"
    exit 2
} finally {
    try { Undo-CuraPluginTransactions -LogPath $LogPath } catch { Write-CuraLog -LogPath $LogPath -Message $_.Exception.Message -IsError }
    if ($script:CuraMutexOwned) {
        $script:CuraMutex.ReleaseMutex()
    }
    $script:CuraMutex.Dispose()
}
# cura-eof
