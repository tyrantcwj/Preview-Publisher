# deploy.ps1 — Windows 一键部署到 VPS：上传项目 + 写配置 + 远端执行 setup-vps.sh
# 用法:
#   .\deploy.ps1 -Vps root@VPS_IP -VpsIp 1.2.3.4 -Domain imhub.link -CfToken 你的CloudflareToken
param(
    [string]$Vps      = "root@VPS_IP",
    [string]$VpsIp    = "",                 # 可留空：自动从 -Vps 解析不到就手动填
    [string]$Domain   = "imhub.link",
    [string]$CfToken  = "",
    [string]$PublishToken = "",
    [int]$ExpireDays  = 7,
    [string]$RemoteDir = "/opt/preview-publish-system"
)
$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

if (-not $CfToken) { throw "必须提供 -CfToken（Cloudflare API Token，Zone.DNS Edit 权限）" }
if (-not $PublishToken) {
    $PublishToken = -join ((48..57) + (97..122) | Get-Random -Count 32 | ForEach-Object { [char]$_ })
    Write-Host "生成发布令牌: $PublishToken"
}

Write-Host "==> [1/3] 上传项目到 ${Vps}:$RemoteDir"
ssh $Vps "mkdir -p $RemoteDir"
scp -r $root "${Vps}:/opt/"   # 整个目录复制为 /opt/preview-publish-system

Write-Host "==> [2/3] 写入 deploy/.env"
$envContent = @"
CF_API_TOKEN=$CfToken
PREVIEW_DOMAIN=$Domain
PUBLISH_TOKEN=$PublishToken
EXPIRE_DAYS=$ExpireDays
"@
$envContent | ssh $Vps "cat > $RemoteDir/deploy/.env"

Write-Host "==> [3/3] 远端执行部署脚本"
ssh $Vps "bash $RemoteDir/setup-vps.sh"

if ($VpsIp) {
    Write-Host ""
    Write-Host "==> 别忘了 DNS 两条 A 记录指向 ${VpsIp}:"
    Write-Host "    A   $Domain        -> $VpsIp"
    Write-Host "    A   *.$Domain -> $VpsIp"
    Write-Host "    或在本机跑: `$env:VPS_IP='$VpsIp'; `$env:ZONE_NAME='根域名'; bash dns/cloudflare-setup.sh"
}
Write-Host ""
Write-Host "发布测试: .\bin\preview.ps1 -Path 你的站点目录 -Vps $Vps -Domain $Domain"
