# preview.ps1 — Windows PowerShell 一键发布随机预览站
# 用法: .\preview.ps1 -Path .\dist [-Name myapp-v2] [-Vps root@VPS_IP] [-Domain imhub.link]
param(
    [string]$Path = ".",
    [string]$Name = "",
    [string]$Vps = "root@VPS_IP",
    [string]$Domain = "imhub.link",
    [string]$SitesDir = "/var/www/sites",
    [int]$ExpireDays = 7
)
$ErrorActionPreference = "Stop"

if (-not $Name) {
    $Adj  = "swift","calm","bold","keen","lucid","vivid","lucky","prime","rapid","silent","amber","coral","azure","noble","brisk"
    $Noun = "otter","fox","panda","lark","wolf","ibis","lynx","owl","fern","maple","ember","delta","orbit","quartz","peak"
    $Name = "{0}-{1}-{2:x4}" -f (Get-Random $Adj), (Get-Random $Noun), (Get-Random -Maximum 65536)
}
if ($Name -notmatch '^[a-z0-9-]{1,63}$') { throw "非法名称: $Name" }

$src = (Resolve-Path $Path).Path
if (-not (Test-Path $src -PathType Container)) { throw "目录不存在: $Path" }

$created = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
$expires = (Get-Date).ToUniversalTime().AddDays($ExpireDays).ToString("yyyy-MM-ddTHH:mm:ssZ")

# 打包 -> 上传 -> 远端解包（避免 scp 通配符/编码差异）
$zip = Join-Path $env:TEMP "$Name.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $src "*") -DestinationPath $zip

Write-Host "==> 发布 $src -> $Name.$Domain"
scp $zip "${Vps}:/tmp/$Name.zip"
ssh $Vps "set -e; mkdir -p '$SitesDir/$Name'; unzip -oq '/tmp/$Name.zip' -d '$SitesDir/$Name'; rm -f '/tmp/$Name.zip'; printf '{\"name\":\"$Name\",\"created\":\"$created\",\"expires\":\"$expires\"}' > '$SitesDir/$Name/.meta.json'"
Remove-Item $zip -Force

Write-Host "https://$Name.$Domain/"
