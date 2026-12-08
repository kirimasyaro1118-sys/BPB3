# BPB3 (ビルドまとめ) ローカル管理サーバー（ワンクリックで js/data.js と新規画像を直接保存）
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$rootDir = [System.IO.Path]::GetFullPath($PSScriptRoot)
$port = 8763
$baseUrl = "http://127.0.0.1:$port/"

# すでにこのBPB3ローカル管理サーバーが起動中ならそのままブラウザだけ開く
try {
    $ping = Invoke-RestMethod -Uri "${baseUrl}api/ping" -TimeoutSec 2 -ErrorAction Stop
    if ($ping -and $ping.app -eq "bpb3-admin") {
        Write-Host "BPB3 ローカル管理サーバーはすでに起動しています。ブラウザで管理画面を開きます..." -ForegroundColor Green
        Start-Process "${baseUrl}admin.html"
        exit 0
    }
} catch {
    # 未起動のためこのまま起動する
}

# 空きポートを確保（8763が使用中なら 8764〜8780 を探す ※8765はBPB5用のためスキップ優先）
$candidatePorts = @(8763, 8764, 8766, 8767, 8768, 8769, 8770, 8771, 8772, 8773)
$listener = $null
foreach ($p in $candidatePorts) {
    $tryUrl = "http://127.0.0.1:$p/"
    $tmp = New-Object System.Net.HttpListener
    $tmp.Prefixes.Add($tryUrl)
    try {
        $tmp.Start()
        $listener = $tmp
        $port = $p
        $baseUrl = $tryUrl
        break
    } catch {
        try { $tmp.Close() } catch {}
    }
}

if ($null -eq $listener) {
    Write-Host "ローカルサーバーの起動に失敗しました（空きポートが見つかりません）。" -ForegroundColor Red
    Read-Host "Enterキーで閉じます"
    exit 1
}

$mimeTypes = @{
    ".html" = "text/html; charset=utf-8"
    ".css"  = "text/css; charset=utf-8"
    ".js"   = "application/javascript; charset=utf-8"
    ".json" = "application/json; charset=utf-8"
    ".svg"  = "image/svg+xml"
    ".png"  = "image/png"
    ".jpg"  = "image/jpeg"
    ".jpeg" = "image/jpeg"
    ".webp" = "image/webp"
    ".ico"  = "image/x-icon"
}

function Send-Bytes($response, [int]$statusCode, [string]$contentType, [byte[]]$bytes) {
    $response.StatusCode = $statusCode
    $response.ContentType = $contentType
    $response.Headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    $response.ContentLength64 = $bytes.Length
    $response.OutputStream.Write($bytes, 0, $bytes.Length)
    $response.OutputStream.Close()
}

function Send-Json($response, [int]$statusCode, $obj) {
    $json = $obj | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Send-Bytes $response $statusCode "application/json; charset=utf-8" $bytes
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  BPB3 (ビルドまとめ) ローカル管理サーバーを起動しました" -ForegroundColor Green
Write-Host "  管理画面URL : ${baseUrl}admin.html" -ForegroundColor Yellow
Write-Host "  閲覧画面URL : ${baseUrl}index.html" -ForegroundColor Yellow
Write-Host "  ※ このウィンドウを開いている間、ワンクリックで js/data.js と画像を直接保存できます。" -ForegroundColor Gray
Write-Host "  ※ 終了する場合はこのウィンドウを閉じるか Ctrl+C を押してください。" -ForegroundColor Gray
Write-Host "============================================================" -ForegroundColor Cyan

if ($env:BPB3_NO_BROWSER -ne "1") {
    Start-Process "${baseUrl}admin.html"
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $req = $context.Request
        $res = $context.Response

        try {
            $path = $req.Url.AbsolutePath

            # 1. 接続確認API
            if ($req.HttpMethod -eq "GET" -and $path -eq "/api/ping") {
                Send-Json $res 200 @{ ok = $true; app = "bpb3-admin"; root = $rootDir }
                continue
            }

            # 2. ワンクリック data.js + 画像一括保存API
            if ($req.HttpMethod -eq "POST" -and $path -eq "/api/save-bundle") {
                $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
                $bodyText = $reader.ReadToEnd()
                $reader.Close()

                $payload = $bodyText | ConvertFrom-Json
                if ($null -eq $payload -or [string]::IsNullOrWhiteSpace($payload.dataJs) -or (-not $payload.dataJs.Contains("BPB_DATA"))) {
                    Send-Json $res 400 @{ ok = $false; error = "Invalid data.js content" }
                    continue
                }

                # js/data.js の保存
                $jsDir = Join-Path $rootDir "js"
                if (-not (Test-Path $jsDir)) {
                    New-Item -ItemType Directory -Path $jsDir | Out-Null
                }
                $targetPath = Join-Path $jsDir "data.js"
                [System.IO.File]::WriteAllText($targetPath, $payload.dataJs, $utf8NoBom)

                # 新規画像があれば assets/images/ へ保存
                $savedImages = 0
                if ($payload.images -and $payload.images.Count -gt 0) {
                    $imagesDir = Join-Path $rootDir "assets\images"
                    if (-not (Test-Path $imagesDir)) {
                        New-Item -ItemType Directory -Path $imagesDir -Force | Out-Null
                    }
                    $imagesRootFull = [System.IO.Path]::GetFullPath($imagesDir)

                    foreach ($img in $payload.images) {
                        if ([string]::IsNullOrWhiteSpace($img.filename) -or [string]::IsNullOrWhiteSpace($img.base64)) {
                            continue
                        }
                        $safeName = [System.IO.Path]::GetFileName($img.filename)
                        $imgFullPath = [System.IO.Path]::GetFullPath((Join-Path $imagesDir $safeName))
                        if (-not $imgFullPath.StartsWith($imagesRootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                            continue
                        }
                        $b64 = $img.base64
                        $commaIdx = $b64.IndexOf(",")
                        if ($commaIdx -ge 0) {
                            $b64 = $b64.Substring($commaIdx + 1)
                        }
                        $imgBytes = [System.Convert]::FromBase64String($b64)
                        [System.IO.File]::WriteAllBytes($imgFullPath, $imgBytes)
                        $savedImages++
                    }
                }

                $timestamp = Get-Date -Format "HH:mm:ss"
                Write-Host "[$timestamp] js/data.js を保存しました！（新規画像: ${savedImages}件）" -ForegroundColor Green
                Send-Json $res 200 @{ ok = $true; savedAt = $timestamp; savedImages = $savedImages; path = "js/data.js" }
                continue
            }

            # 3. 静的ファイル配信
            if ($req.HttpMethod -eq "GET") {
                $relPath = $path.TrimStart("/")
                if ([string]::IsNullOrEmpty($relPath)) { $relPath = "index.html" }
                $relPath = $relPath -replace "/", "\"
                $fullPath = [System.IO.Path]::GetFullPath((Join-Path $rootDir $relPath))

                if (-not $fullPath.StartsWith($rootDir, [System.StringComparison]::OrdinalIgnoreCase)) {
                    Send-Json $res 403 @{ ok = $false; error = "Forbidden" }
                    continue
                }

                if (Test-Path $fullPath -PathType Leaf) {
                    $ext = [System.IO.Path]::GetExtension($fullPath).ToLowerInvariant()
                    $ctype = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { "application/octet-stream" }
                    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
                    Send-Bytes $res 200 $ctype $bytes
                } else {
                    $notFound = [System.Text.Encoding]::UTF8.GetBytes("404 Not Found")
                    Send-Bytes $res 404 "text/plain; charset=utf-8" $notFound
                }
                continue
            }

            Send-Json $res 405 @{ ok = $false; error = "Method Not Allowed" }
        } catch {
            Write-Host "エラー: $($_.Exception.Message)" -ForegroundColor Red
            try { Send-Json $res 500 @{ ok = $false; error = $_.Exception.Message } } catch {}
        }
    }
} finally {
    try { $listener.Stop(); $listener.Close() } catch {}
}