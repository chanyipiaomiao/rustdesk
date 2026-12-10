$ErrorActionPreference = 'Stop'

try {
    $packages = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter 'rustdesk-*-x86_64.exe')
    if ($packages.Count -ne 1) {
        throw '请在打包目录中只放一个原版 rustdesk-*-x86_64.exe。'
    }
    $package = $packages[0]
    if ($package.Name -notmatch '^rustdesk-[A-Za-z0-9._-]+-x86_64\.exe$') {
        throw '原版 RustDesk EXE 文件名仅支持英文字母、数字、点、连字符和下划线。'
    }
    $versionInfo = $package.VersionInfo
    if ($versionInfo.ProductName.Trim() -ne 'RustDesk') {
        throw '所选 EXE 的产品名称不是 RustDesk，请检查原版安装文件。'
    }
    $version = $env:RUSTDESK_VERSION
    if ([string]::IsNullOrWhiteSpace($version)) {
        $version = ([string]$versionInfo.ProductVersion).Trim()
        if (!$version) { $version = ([string]$versionInfo.FileVersion).Trim() }
    }
    $version = ([string]$version).Trim()
    if ($version -notmatch '^[0-9]+(?:\.[0-9]+){2,3}$') {
        throw '无法从原版 RustDesk EXE 的版本资源读取三段或四段版本号。'
    }

    $configPath = Join-Path $PSScriptRoot 'server-config.txt'
    if (!(Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw '请在打包目录创建 server-config.txt，填写 host 和 key。'
    }
    $config = [IO.File]::ReadAllText($configPath).Trim()
    if ($config -notmatch '\Ahost[ \t]*=[ \t]*(?<host>[^\s,]+)[ \t]*(?:,|\r?\n)[ \t]*key[ \t]*=[ \t]*(?<key>[^\s,]+)\z') {
        throw '请在 server-config.txt 的 host= 后填写域名，在 key= 后填写服务器公钥。'
    }
    $serverHost = $Matches['host']
    $serverKey = $Matches['key']
    $serverAddress = $null
    if ($serverHost -notmatch '\A(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?\z' -or
        ![Uri]::TryCreate("tcp://$serverHost", [UriKind]::Absolute, [ref]$serverAddress) -or $serverAddress.Port -eq 0) {
        throw 'host 应填写 RustDesk ID 服务器域名或 IP，可附端口。'
    }
    if ($serverKey -cnotmatch '\A[A-Za-z0-9+/]{43}=\z' -or [Convert]::FromBase64String($serverKey).Length -ne 32) {
        throw 'key 应填写 RustDesk 服务端 id_ed25519.pub 中的 Base64 公钥。'
    }

    $env:RUSTDESK_SETUP_HOST = $serverHost
    $env:RUSTDESK_SETUP_KEY = $serverKey

    $iscc = $env:INNO_SETUP_ISCC
    if (!$iscc) {
        $command = Get-Command ISCC.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { $iscc = $command.Source }
        else {
            $roots = @($env:ProgramW6432, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA 'Programs')) |
                Where-Object { $_ } | Select-Object -Unique
            $iscc = foreach ($root in $roots) {
                foreach ($edition in @('Inno Setup 7', 'Inno Setup 6')) {
                    $candidate = Join-Path $root "$edition\ISCC.exe"
                    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $candidate }
                }
            }
            $iscc = $iscc | Select-Object -First 1
        }
    }
    if (!$iscc -or !(Test-Path -LiteralPath $iscc -PathType Leaf)) {
        throw '找不到 Inno Setup 的 ISCC.exe。请安装 Inno Setup 或配置 INNO_SETUP_ISCC。'
    }

    Write-Host "RustDesk 版本 $version（已读取 EXE 版本资源）"
    & $iscc "/DRustDeskVersion=$version" "/DRustDeskExe=$($package.Name)" (Join-Path $PSScriptRoot 'RustDesk.iss')
    exit $LASTEXITCODE
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
