<#
.SYNOPSIS
    Windows 版を書き出し、eos_credentials.cfg に不備があれば成果物を消して失敗させる。

.DESCRIPTION
    素の `godot --headless --export-release "Windows Desktop" ...` は、eos_credentials.cfg が
    無くても空欄でも黙って完走し、「EOS に一切つながらない exe」を作る（Phase 3 L-08）。

    addons/tag_game_export_guard/ のエクスポートプラグインが不備を検出すると
    "[TagGameExportGuard] BLOCKED" を出力するが、Godot 4.7.2 ではプラグインから
    書き出しそのものを中断する手段が無い（option warning も add_message(ERROR) も
    実測で書き出しを止めず、終了コードも 0 のまま。詳細は export_guard.gd の冒頭）。
    そこでこのラッパーが出力を走査し、目印があれば出来上がった exe を削除して exit 1 を返す。
    「壊れた exe が手元に残っていて、うっかり butler push する」事故を防ぐため、
    警告ではなく削除にしている。

    意図的に EOS なしの版を作るときは、書き出しプリセットの
    tag_game/require_eos_credentials を false にする（このラッパーの引数では切らない。
    判断を export_presets.cfg の差分に残すため）。

    ジェムパック（実際のお金）を売らない版を作るときも、同じ理由でプリセットに書く（KAN-115）。
    "Windows Desktop" の custom_features に no_gem_purchase を入れると、ショップの購入ボタンが
    無効になる（scenes/shop_screen.gd の NO_GEM_PURCHASE_FEATURE）。itch.io が外部の Stripe 決済での
    ゲーム内通貨の販売を認めなかった場合（KAN-23）の保険。CI のリリース（タグの push）も同じ
    プリセットを読むので、手元と CI で結果が変わらない。どちらの版になるかは、書き出しのたびに
    このラッパーが表示する（売らない版を気付かずに配る、またはその逆を防ぐため）。

    もう1つ、配布物に開発用のファイルが入っていないかも検査する（KAN-30）。
    プリセットの exclude_filter が空だった頃の exe には、tests/shots の確認用 PNG
    （開発機の実プロフィールが写り込んだ前例がある）や service/*/node_modules まで
    500件以上入っていた。exclude_filter は誰かが消しても書き出しは黙って通るので、
    出力の savepack 行（pck に入れたファイルを1件ずつ出す。2026-10-16 に pck の
    ディレクトリを直接読んで全件一致することを確認済み）を走査し、禁止パスがあれば
    exe を消して失敗させる。禁止パスは $ForbiddenPackPaths（exclude_filter と揃えること）。

    書き出しに成功したら、exe と同じフォルダへ配布に必要な同梱物をコピーする（同梱段）:
      - cloudflared.exe: 配布先には winget で入れた cloudflared が無く、PATH 任せだと
        ホストしてもトンネルが張れない（host_addr が LAN 内 IP のままになり外から参加できない）。
        ゲームは exe の隣のこのファイルを serve.ps1 へ渡す
      - msvcp140.dll / vcruntime140.dll / vcruntime140_1.dll: EOSSDK-Win64-Shipping.dll の依存。
        VC++ 再頒布パッケージが入っていない PC では GDExtension が読めず、
        黙って EOS オフラインモードになる。exe の隣へ置いて app-local で解決させる
      - .itch.toml: フォルダに exe が2つ（ReverseTag.exe と cloudflared.exe）並ぶので、
        itch アプリが cloudflared.exe を起動対象に選ばないよう起動対象を明示する
      - THIRD_PARTY_LICENSES.txt: 第三者ソフトウェアを同梱して一般公開するのに必要なライセンス表記
        （元は licenses/。ゲーム内のクレジット画面も同じファイルを pck から読む）
      - GODOT_LICENSES.txt: Godot 本体と同梱ライブラリの全件とライセンス本文
        （Engine.get_copyright_info() の出力。tests/test_licenses.tscn がずれを検出する）
    どれか1つでも元ファイルが無ければ、上と同じ理由で exe を削除して exit 1 を返す
    （同梱物の欠けた配布物が手元に残って butler push されるのを防ぐ）。

    出力先フォルダは書き出しの前に空にし、書き出しの後に中身が $ExpectedFiles と**ちょうど**
    一致することを検査する（KAN-97）。フォルダごと butler push するので、前回の残り物も配布される。
    2026-11-18 に、正式タイトルへの差し替え（KAN-51）前の旧名ビルド TagGame.exe が
    export/windows/ に残っていたのを見つけた。空にするのは配布物らしいファイル（$ClearablePatterns）だけで、
    それ以外のファイルやサブフォルダがあれば何も消さずに失敗する（-OutputPath にうっかり
    別のフォルダを渡したときに、関係ないファイルを消さないため）。

    終了コード: 0 = 成功 / 1 = ガードが不備を検出、exe が出力されなかった、
    書き出し中に SCRIPT ERROR が出た、配布物に禁止パスが入っていた、
    または同梱物が見つからない / 124 = タイムアウト。
    Godot の終了コードそのものは判定に使わない（run_headless_test.ps1 と同じ方針）。

.PARAMETER OutputPath
    書き出し先（既定: export/windows/ReverseTag.exe。README の手順と同じ）。

.PARAMETER GodotExe
    Godotエディタ実行ファイルのフルパス。既定値は $DefaultGodotExe。

.PARAMETER TimeoutSec
    このタイムアウト（壁時計秒）を過ぎたら強制終了する（既定 600 秒。書き出しは数分かかる）。

.PARAMETER CloudflaredExe
    同梱する cloudflared.exe のフルパス。未指定なら PATH 上の cloudflared を使う
    （winget install --id Cloudflare.cloudflared）。

.EXAMPLE
    pwsh tools/export_windows.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath = 'export/windows/ReverseTag.exe',
    [string]$GodotExe,
    [int]$TimeoutSec = 600,
    [string]$CloudflaredExe
)

# この開発機でのデフォルトパス（run_headless_test.ps1 と同じ）
$DefaultGodotExe = 'C:\dev\godot47\Godot_v4.7.2-stable_win64.exe'
# addons/tag_game_export_guard/export_guard.gd の BLOCK_MARKER と一致させること
$BlockMarker = '[TagGameExportGuard] BLOCKED'
# 配布物に入っていてはいけないパス（正規表現。export_presets.cfg の exclude_filter と揃えること）。
# tools/ は serve.ps1 だけを include_filter で同梱するので、それ以外を禁止にする
# （exclude_filter は include_filter の後に効くため、tools/* を丸ごと除外すると serve.ps1 まで消える）
$ForbiddenPackPaths = @(
    '^res://(tests|export|service|server|docs)/',
    'node_modules',
    '^res://tools/(?!serve\.ps1$)',
    '^res://skills-lock\.json$'
)

# 書き出し後の出力先フォルダにあるべきファイル（exe の名前は -OutputPath から足す）。
# Godot が書き出す DLL と、下の同梱段でコピーするもの。
# .github/workflows/windows-release.yml の「Verify distribution contents」の一覧と揃えること。
# GDExtension を足して DLL が増えたら、ここで失敗するので両方に書き足す
$ExpectedFiles = @(
    'EOSSDK-Win64-Shipping.dll',
    'libeosg.windows.template_release.x86_64.dll',
    'xaudio2_9redist.dll',
    'cloudflared.exe',
    'msvcp140.dll',
    'vcruntime140.dll',
    'vcruntime140_1.dll',
    '.itch.toml',
    'THIRD_PARTY_LICENSES.txt',
    'GODOT_LICENSES.txt'
)
# 書き出し前に出力先から消してよいファイル（配布物らしいものだけ。.DESCRIPTION 参照）
$ClearablePatterns = @('*.exe', '*.dll', '*.pck', '*.txt', '.itch.toml')

$ErrorActionPreference = 'Stop'

if (-not $GodotExe) { $GodotExe = $DefaultGodotExe }
if (-not (Test-Path $GodotExe)) {
    Write-Error "Godot実行ファイルが見つからない: $GodotExe (-GodotExe で指定するか `$DefaultGodotExe を書き換えること)"
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$outFull = if ([System.IO.Path]::IsPathRooted($OutputPath)) { $OutputPath } else { Join-Path $repoRoot $OutputPath }
$outDir = Split-Path -Parent $outFull
New-Item -ItemType Directory -Force $outDir | Out-Null

# 前回の残り物を消す（KAN-97）。前回の exe が残っていると「今回出力されたか」も判定できない。
# 配布物らしくないものが1つでもあれば、何も消さずに止める（.DESCRIPTION 参照）
$existing = @(Get-ChildItem -LiteralPath $outDir -Force)
$unexpected = @($existing | Where-Object {
    $item = $_
    $item.PSIsContainer -or -not ($ClearablePatterns | Where-Object { $item.Name -like $_ })
})
if ($unexpected.Count -gt 0) {
    $unexpected | Select-Object -First 10 | ForEach-Object { Write-Host "  配布物ではないもの: $($_.Name)" -ForegroundColor DarkYellow }
    Write-Host "=> 出力先 $outDir に配布物ではないファイルかフォルダがあるため、何も消さずに exit 1 を返す（空のフォルダを指定するか、中身を確かめて手で片づける）" -ForegroundColor Red
    exit 1
}
if ($existing.Count -gt 0) {
    Write-Host "前回の出力を消す: $(($existing | ForEach-Object Name) -join ', ')" -ForegroundColor DarkGray
    $existing | Remove-Item -Force
}

# KAN-115: どちらの版を書き出すかを見せる（.DESCRIPTION 参照）。"Windows Desktop" のプリセットの
# custom_features を読む。読めなければ「売る版」と決めつけずに失敗させる（表示が嘘になるため）
$presetText = Get-Content (Join-Path $repoRoot 'export_presets.cfg') -Raw
$presetMatch = [regex]::Match($presetText, '(?ms)^name="Windows Desktop"\s*$.*?^custom_features="([^"]*)"')
if (-not $presetMatch.Success) {
    Write-Host "=> export_presets.cfg の Windows Desktop プリセットの custom_features が読めなかったため exit 1 を返す" -ForegroundColor Red
    exit 1
}
$customFeatures = @($presetMatch.Groups[1].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($customFeatures -contains 'no_gem_purchase') {
    Write-Host "*** ジェムを売らない版を書き出す（custom_features に no_gem_purchase。KAN-115）***" -ForegroundColor Yellow
} else {
    Write-Host "ジェムを売る版を書き出す（custom_features に no_gem_purchase なし）" -ForegroundColor Cyan
}

$allArgs = @('--headless', '--path', "`"$repoRoot`"", '--export-release', '"Windows Desktop"', "`"$outFull`"")
Write-Host "実行: $GodotExe $($allArgs -join ' ')" -ForegroundColor Cyan

$outFile = New-TemporaryFile
$errFile = New-TemporaryFile
try {
    $proc = Start-Process -FilePath $GodotExe -ArgumentList $allArgs `
        -NoNewWindow -PassThru `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile

    if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
        Write-Warning "タイムアウト(${TimeoutSec}秒)。プロセス(PID $($proc.Id))を強制終了する。"
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        Remove-Item $outFull -ErrorAction SilentlyContinue
        exit 124
    }

    $outText = Get-Content $outFile -Raw
    $errText = Get-Content $errFile -Raw
    $allText = "$outText`n$errText"

    # 進捗行（savepack のファイル一覧）は数百行あるので出さず、エラー系だけ見せる。
    # add_message() の複数行メッセージは1行目にしか ERROR が付かないので、
    # 問題点を1行にまとめてある目印の行も併せて出す
    ($allText -split "`r?`n") | Where-Object { $_ -cmatch 'ERROR|WARNING' -or $_.Contains($BlockMarker) } | ForEach-Object { Write-Host $_ -ForegroundColor DarkYellow }

    if ($allText.Contains($BlockMarker)) {
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> eos_credentials.cfg に不備があるため、書き出した exe を削除して exit 1 を返す" -ForegroundColor Red
        exit 1
    }
    if (-not (Test-Path $outFull)) {
        Write-Host "=> exe が出力されなかったため exit 1 を返す（上のエラーを確認）" -ForegroundColor Red
        exit 1
    }
    # GDScript にパースエラーがあっても Godot は書き出しを完走し、exe ができてしまう
    # （2026-10-04 実測: 編集途中のスクリプトが混ざった作業ツリーで書き出したところ、
    # Autoload の ranking_manager.gd を読めない exe が「成功」として出力された）。
    # run_headless_test.ps1 と同じく SCRIPT ERROR を失敗扱いにする
    if ($allText -cmatch 'SCRIPT ERROR') {
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> 書き出し中に SCRIPT ERROR が出たため、書き出した exe を削除して exit 1 を返す（上のエラーを確認）" -ForegroundColor Red
        exit 1
    }

    # savepack 行の文言はエディタの表示言語で変わる（日本語なら「ファイルの保存中: res://…」）ので、
    # 行頭の段階名 savepack と res:// 以降のパスだけを拾う。
    # パスの直後には ANSI の色コード（ESC[39m）が付いているので、ESC の手前で切る
    # （\S+ だと色コードまで取り込み、serve.ps1 が「serve.ps1 以外の tools/」と誤判定される）
    $packedFiles = @(($allText -split "`r?`n") | Where-Object { $_ -match 'savepack' } |
        ForEach-Object { if ($_ -match '(res://[^\s\x1b]+)') { $Matches[1] } })
    if ($packedFiles.Count -eq 0) {
        # 一覧が取れないまま「禁止パスなし」と判定すると検査が素通りになるので、失敗扱いにする
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> 出力から pck の中身一覧（savepack 行）が読めなかったため、exe を削除して exit 1 を返す" -ForegroundColor Red
        exit 1
    }
    $forbidden = @($packedFiles | Where-Object { $f = $_; $ForbiddenPackPaths | Where-Object { $f -match $_ } })
    if ($forbidden.Count -gt 0) {
        $forbidden | Select-Object -First 20 | ForEach-Object { Write-Host "  禁止パス: $_" -ForegroundColor DarkYellow }
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> 配布物に開発用ファイルが $($forbidden.Count) 件入っていたため、exe を削除して exit 1 を返す（export_presets.cfg の exclude_filter を確認）" -ForegroundColor Red
        exit 1
    }
    Write-Host "=> pck の中身 $($packedFiles.Count) 件に禁止パスなし" -ForegroundColor Green

    # ---- 同梱段（.DESCRIPTION 参照）。コピー元は「コピー先の名前 -> 元ファイル」で並べる ----
    if (-not $CloudflaredExe) { $CloudflaredExe = (Get-Command cloudflared -ErrorAction SilentlyContinue).Source }
    $sys32 = Join-Path $env:SystemRoot 'System32'
    $bundle = [ordered]@{
        'cloudflared.exe'         = $CloudflaredExe
        'msvcp140.dll'            = Join-Path $sys32 'msvcp140.dll'
        'vcruntime140.dll'        = Join-Path $sys32 'vcruntime140.dll'
        'vcruntime140_1.dll'      = Join-Path $sys32 'vcruntime140_1.dll'
        '.itch.toml'              = Join-Path $repoRoot 'tools/dist/.itch.toml'
        'THIRD_PARTY_LICENSES.txt' = Join-Path $repoRoot 'licenses/THIRD_PARTY_LICENSES.txt'
        'GODOT_LICENSES.txt'       = Join-Path $repoRoot 'licenses/GODOT_LICENSES.txt'
    }
    $missing = @()
    foreach ($name in $bundle.Keys) {
        $src = $bundle[$name]
        if ($src -and (Test-Path -LiteralPath $src)) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $outDir $name) -Force
        } else {
            $missing += $name
        }
    }
    if ($missing.Count -gt 0) {
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> 同梱物が見つからないため、書き出した exe を削除して exit 1 を返す: $($missing -join ', ')" -ForegroundColor Red
        if ($missing -contains 'cloudflared.exe') {
            Write-Host "   cloudflared は 'winget install --id Cloudflare.cloudflared' で入れるか、-CloudflaredExe でパスを指定すること" -ForegroundColor Red
        }
        exit 1
    }

    # 配布するフォルダの中身が一覧とちょうど一致するか（KAN-97。.DESCRIPTION 参照）
    $want = @($ExpectedFiles) + @(Split-Path -Leaf $outFull)
    $have = @(Get-ChildItem -LiteralPath $outDir -Force | ForEach-Object Name)
    $lack = @($want | Where-Object { $have -notcontains $_ })
    $extra = @($have | Where-Object { $want -notcontains $_ })
    if ($lack.Count -gt 0 -or $extra.Count -gt 0) {
        if ($lack.Count -gt 0) { Write-Host "  足りない: $($lack -join ', ')" -ForegroundColor DarkYellow }
        if ($extra.Count -gt 0) { Write-Host "  余計: $($extra -join ', ')" -ForegroundColor DarkYellow }
        Remove-Item $outFull -ErrorAction SilentlyContinue
        Write-Host "=> 出力先の中身が配布物の一覧（`$ExpectedFiles）と一致しないため、exe を削除して exit 1 を返す（DLL が増えたなら `$ExpectedFiles と windows-release.yml の Verify に書き足す）" -ForegroundColor Red
        exit 1
    }

    Write-Host "=> 書き出し成功: $outFull" -ForegroundColor Green
    # -Force が無いとドット始まりの .itch.toml が一覧に出ない
    Get-ChildItem -LiteralPath $outDir -File -Force | ForEach-Object {
        Write-Host ('   {0,-45} {1,12:N0} bytes' -f $_.Name, $_.Length)
    }
    exit 0
}
finally {
    Remove-Item $outFile, $errFile -ErrorAction SilentlyContinue
}
