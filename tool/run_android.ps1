param(
  [Parameter(Mandatory = $true)]
  [string]$DeviceId
)

$projectRoot = Split-Path -Parent $PSScriptRoot
$configPath = Join-Path $projectRoot 'supabase.env.json'
if (-not (Test-Path -LiteralPath $configPath)) {
  throw "Missing local config file: $configPath"
}

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$url = [string]$config.SUPABASE_URL
$publicKey = [string]$config.SUPABASE_PUBLISHABLE_KEY
if ([string]::IsNullOrWhiteSpace($publicKey)) {
  $publicKey = [string]$config.SUPABASE_ANON_KEY
}
if ([string]::IsNullOrWhiteSpace($url) -or
    [string]::IsNullOrWhiteSpace($publicKey)) {
  throw 'supabase.env.json must contain SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY (or SUPABASE_ANON_KEY).'
}

$flutterArgs = @(
  'run',
  '--no-pub',
  '-d',
  $DeviceId,
  "--dart-define=SUPABASE_URL=$url",
  "--dart-define=SUPABASE_ANON_KEY=$publicKey"
)

foreach ($optionalDefine in @(
  'GOOGLE_SERVER_CLIENT_ID',
  'CLOUDPOOL_ONEDRIVE_CLIENT_ID',
  'CLOUDPOOL_DROPBOX_CLIENT_ID'
)) {
  $value = [string]$config.$optionalDefine
  if (-not [string]::IsNullOrWhiteSpace($value)) {
    $flutterArgs += "--dart-define=${optionalDefine}=$value"
  }
}

Push-Location $projectRoot
try {
  & flutter @flutterArgs
  exit $LASTEXITCODE
} finally {
  Pop-Location
}
