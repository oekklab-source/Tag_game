extends Node

## WebSocket 接続の確立と切断処理を担当する Autoload。
## クライアントは world シーンを読み込んでから接続する
## （MultiplayerSpawner のスポーン通知を取りこぼさないため）。

enum Mode { NONE, HOST, CLIENT }
## ①VS CPU戦にレートを適用しないための区別。ラウンド開始時の判定自体は
## GameManager.round_is_ranked が humans>=2 で行うので、これは主に UI 表示
## （「ソロ練習」ボタンの文言等）や将来の用途のためのラベル
enum SessionKind { SOLO, ONLINE }

const PORT := 9999
const WORLD_SCENE := "res://scenes/world.tscn"
const TITLE_SCENE := "res://scenes/title.tscn"
const MIGRATION_OVERLAY_SCENE := "res://scenes/migration_overlay.tscn"
## ⑨EOSがオーナー消失を検知して新オーナーを確定させるまでの待ち時間。この間に
## host_migratedが来なければ諦める(EOSのハートビート検知は疎通確認ベースで
## Godot高レベルAPIのTCP切断即時検知より遅れうるため、余裕を持たせる)。
## ホストがアプリを強制終了・クラッシュした場合は leave_lobby() が走らず、EOSの切断検知待ちに
## なる。15秒では足りずタイムアウトしていた。値は _on_host_migrated() が出す「切断検知からの
## 経過秒」ログで実測して詰める暫定値
const MIGRATION_OWNER_WAIT_SEC := 45.0
## ⑨新ホストがCloudflare Tunnelを再確立するまでの待ち時間。既存のTUNNEL_POLL_TIMEOUTと揃える
const MIGRATION_RECONNECT_WAIT_SEC := 30.0
## ⑨参加者側が新ホストのhost_addrを待つ時間。新ホストのトンネル確立(最大TUNNEL_POLL_TIMEOUT=30秒)に
## ロビー属性の更新が届くまでの余裕を足す。以前は30秒のタイマー1本で「アドレス待ち(最大30秒)」と
## 「実際の接続」の両方をまかなっていたため、トンネルが遅いと接続中に、トンネル無し(LANのみ)だと
## アドレス待ちを使い切って必ずタイムアウトしていた
const MIGRATION_ADDR_WAIT_SEC := 40.0
## ⑨参加者側のアドレス待ちの見張りタイマー。await_host_addr()が MIGRATION_ADDR_WAIT_SEC を使い切って
## LAN IPで妥協して返る時間を必ず残すため、待ち時間そのものより長くする。同じ値だと
## トンネル名が来ない構成(LANのみ等)では、返る前にタイマーが先に切れて確定でタイムアウトしていた
const MIGRATION_ADDR_TIMEOUT_SEC := MIGRATION_ADDR_WAIT_SEC + 5.0
## ⑨再接続後、他の生存者を待って試合を再開する間の暗転を、再開通知が来なくても外す保険の時間。
## HostMigration.RESUME_WAIT_SEC(新ホストが待つ上限)より長くする
const RESUME_OVERLAY_FAILSAFE_SEC := 75.0
## quit_app()がEOSロビー離脱の完了を待つ上限。leave_async()のコールバックが無応答でも終了は止めない
const QUIT_LOBBY_LEAVE_WAIT_SEC := 2.0
## ⑨アドレスが確定してから新ホストへの接続が確立するまでの待ち時間(段階ごとに張り直す)
const MIGRATION_CONNECT_WAIT_SEC := 15.0
## tools/serve.ps1 がトンネルのホスト名を書き出す先。ホストのゲームプロセスは
## create_process で撃ちっぱなしにした別プロセスの標準出力を直接は読めないため、
## ファイル経由でホスト名を受け渡す
const TUNNEL_HOST_FILE := "user://tunnel_host.txt"
## tools/serve.ps1 が cloudflared の PID を書き出す先。_stop_tunnel() が直接止めるのに使う
const TUNNEL_PID_FILE := "user://tunnel_cloudflared.pid"
## tools/serve.ps1 がトンネルを張れなかった理由を書き出す先（窓を出さないので、失敗はここでしか分からない）
const TUNNEL_ERROR_FILE := "user://tunnel_error.txt"
const TUNNEL_POLL_INTERVAL := 1.0
const TUNNEL_POLL_TIMEOUT := 30.0
## KAN-105: Cloudflare が quick tunnel の発行を 429 で断ったときに、部屋を開いたまま張り直すまでの待ち（秒）。
## 断りは一時的なことが多い（2026-11-29 は 21:09〜21:26 が 429、21:57 は成功）。以前はホストが部屋を
## 作り直すしかなかった。間を倍々に空けるのは、断られている最中に発行を叩き続けて長引かせないため。
## 使い切ったら従来どおり tunnel_failed("rate_limited") で「時間を空けて作り直して」と案内する
const TUNNEL_RETRY_DELAYS: Array[float] = [30.0, 60.0, 120.0, 240.0]
## 招待リンク配布用のページ(tools/serve.ps1が案内するURLと同じ)
const PAGES_URL := "https://oekklab-source.github.io/Tag_game"

## C-03 R-5: rating_report.gd/host_migration.gdと同じ理由(headless単体実行で
## class_nameのグローバル登録が更新されていないケースへの対処)でpreloadを使う
const _RatingBackendClientScript := preload("res://autoload/rating_backend_client.gd")

var mode := Mode.NONE
var session_kind := SessionKind.SOLO
var join_address := "127.0.0.1"

## M-07: last_errorのsetterで自動的に追記される直近のエラー履歴(最大ERROR_LOG_MAX件、
## 超えたら古い方からpop_front)。last_error自体の「読んだら空文字を代入してクリアする」
## 既存パターン(title.gd)はそのまま動作する(空文字への代入はここに追記されない)
const ERROR_LOG_MAX := 10
var error_log: Array[String] = []

var last_error: String = "":
	set(v):
		last_error = v
		if not v.is_empty():
			error_log.append(v)
			if error_log.size() > ERROR_LOG_MAX:
				error_log.pop_front()
## ②EOSロビー参加者が実際に接続すべきアドレス（LAN IP、後にトンネルのホスト名で
## 上書きされることがある）。host_addr としてロビーデータに載せる
var public_address := ""
signal public_address_ready(addr: String)
## Cloudflare Tunnel を張れなかった（インターネット越しの参加者はつながれない。LAN内なら可）。
## reason は "not_found"（cloudflared未インストール）/ "exited"（途中で終了）/ "timeout"
## / "launch_failed"（serve.ps1 自体が走らなかった。実行ポリシーで拒否された等）
## / "rate_limited"（Cloudflare が quick tunnel の発行を 429 で断った）
signal tunnel_failed(reason: String)
## KAN-105: rate_limited を受けて、delay_sec 秒後にトンネルを張り直す予定を立てた。
## attempt は何回目の張り直しか（1 始まり）、max_attempts は張り直しの上限回数。
## 張り直しが成功すれば public_address_ready がホスト名で来る。使い切れば tunnel_failed("rate_limited") が来る
signal tunnel_retry_scheduled(delay_sec: float, attempt: int, max_attempts: int)
## URL の ?s= による自動参加は1回だけ。接続失敗時は leave() が title.tscn へ戻すので、
## ガードが無いと同じアドレスへ無限に再接続しに行く
var auto_join_done := false
## ③このセッションがEOSロビー(ルームマッチ/クイックマッチ、見知らぬ相手との
## レーティング戦)経由か、DirectConnect(招待リンク/IP直結、フレンドのみの
## プライベート対戦)経由かを表す。room_match_dialog.gd が接続開始前に設定する。
## ホスト側のこの値がGameManager._start_round()のRPC引数として全ピアへ配られ、
## 鬼のランダム化・レーティング適用可否を決める(接続方法はピアごとに違いうるため、
## 各ピアが自分のこの値だけを見て判断すると食い違いうる。PROTOCOL_VERSION 4の説明参照)
var matched_via_eos_lobby := false
## EOSロビー経由の部屋が Reverse Tag（レート対象外）か。部屋のモードはロビー属性 "mode" で
## 部屋ごとに固定する（一覧に出たモードと遊ぶモードを食い違わせないため、ロビー内では切り替えない）。
## room_match_dialog.gd が接続開始前に設定し、ホストは world.gd の起動時にこれを見てモードを入れる。
## Autoloadに置くのは、ホスト引き継ぎで GameManager.reset() がモードを消した後も、新ホストが
## 入れ直せるようにするため
var eos_lobby_reverse_tag := false
## tools/serve.ps1（トンネル）の PID。同一セッションで再ホストしても二重起動しないための記録
var _tunnel_pid := -1
var _tunnel_poll_timer: Timer = null
var _tunnel_poll_elapsed := 0.0
## KAN-105: rate_limited での張り直しを何回したか（TUNNEL_RETRY_DELAYS の添字）と、その待ちのタイマー。
## 部屋を抜けたら _stop_tunnel() が両方を片付ける（抜けた後に張り直して公開トンネルを残さないため）
var _tunnel_retry_count := 0
var _tunnel_retry_timer: Timer = null

## ⑨EOSロビー経由の対戦中、ホストが落ちた際に生存者だけでゲームを続けるための状態機械。
## 対象はEOSロビー経由のみ(DirectConnectはロビーを持たないため対象外、matched_via_eos_lobby参照)
signal migration_status_changed(text: String)
var is_migrating := false
## GameManager.snapshot_for_host_disconnect_penalty()の戻り値を、新ホストが
## 確定するまで一時保持しておく置き場(空辞書なら報告対象なし)
var _pending_host_penalty := {}
## SceneTreeTimerのtimeoutを後から無効化する手段がないため、世代カウンタで
## 「もう次の段階に進んでいる/マイグレーションが終わっている」場合の遅延タイムアウトを無視する
var _migration_token := 0
var _migration_overlay: CanvasLayer = null
## 切断した旧ホストに繋いでいたアドレス。新ホストのhost_addrを待つ際、ロビー属性に
## 残っているこの値を「新しいアドレス」と取り違えないために使う
var _pre_migration_host_addr := ""
## _reconnect_as_client()の呼び出し世代。Web版メンバー経由の委譲ではhost_migratedが2回来て
## 再接続待ちが2本並ぶため、古い方が後から start_client() しないよう捨てるのに使う
## (_migration_tokenはタイムアウトの張り直しで進むため、こちらとは別に持つ)
var _reconnect_gen := 0
## server_disconnected を検知した時刻(Time.get_ticks_msec())。昇格通知までの経過秒のログ用
var _disconnect_msec := 0
## 切断検知時点の GameManager.snapshot_for_resume()。Autoloadなので reset() とシーン再読み込みを
## 越えて残る。空なら進行中のラウンドは無く、従来どおり準備中から始める
var _resume_snapshot := {}
## 再開待ちの暗転を外す保険タイマーの世代(_migration_tokenとは別に持つ)
var _resume_token := 0
var _quitting := false


func _ready() -> void:
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	EosManager.host_migrated.connect(_on_host_migrated)
	# 窓の×でも quit_app() を通し、ホストがEOSロビーから抜けてから終了するようにする
	get_tree().auto_accept_quit = false
	_apply_cmdline()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_app()


## アプリ終了。EOSロビーに居る場合は先に抜ける。抜けないまま落ちると、残った参加者は
## EOSの切断検知(数十秒かかりうる)まで新ホストへの昇格通知が来ず、引き継ぎがタイムアウトする。
## leave_lobby() は await しない: leave_async() のコールバックが返らなくても終了を止めないため、
## current_lobby_id が空になるのを上限付きでポーリングする(request_lobby_list() と同じ流儀)
func quit_app() -> void:
	if _quitting:
		return
	_quitting = true
	if EosManager.is_eos_available and not EosManager.current_lobby_id.is_empty():
		EosManager.leave_lobby()
		var waited := 0.0
		while not EosManager.current_lobby_id.is_empty() and waited < QUIT_LOBBY_LEAVE_WAIT_SEC:
			await get_tree().create_timer(0.1).timeout
			waited += 0.1
	get_tree().quit()


## アプリの正常終了（終了メニュー・窓の×・quit()）はすべてここを通る。
## 強制終了・クラッシュではここに来ないが、その場合は tools/serve.ps1 側がゲームの消滅を
## 見張っていて自分で cloudflared を止める
func _exit_tree() -> void:
	_stop_tunnel()


## ロビー画面に表示する招待リンク。public_addressが未確定の間は空文字を返す
func join_link() -> String:
	if public_address.is_empty():
		return ""
	return "%s/?s=%s" % [PAGES_URL, public_address]


## 動作確認用。`-- client <addr>` を付けて world.tscn を直接起動するとロビーを飛ばす。
## ホストは world.gd 側で mode == NONE をホスト扱いするので指定不要。
##   godot --headless --path . res://scenes/world.tscn
##   godot --headless --path . res://scenes/world.tscn -- client 127.0.0.1
func _apply_cmdline() -> void:
	var args := OS.get_cmdline_user_args()
	var i := args.find("client")
	if i < 0:
		return
	mode = Mode.CLIENT
	session_kind = SessionKind.ONLINE
	if i + 1 < args.size():
		join_address = args[i + 1]


## ホストを始める。始められなければ false を返し、理由は last_error に入れる。
##
## ポートが空いているかを**シーンを移る前に**確かめるのが肝。
## world.tscn へ移ってから create_server に失敗すると、画面はゲームなのに
## 誰ともつながらない状態になる。しかも前回の Godot が生きたまま 9999 を
## 掴んでいるので、配った参加リンクは**その古いホスト**につながってしまい、
## 「参加者からは begin しない・こちらの操作が届かない」という
## 極めて分かりにくい症状になる（実際にこれで詰まった）。
## @param is_online: true ならオンライン対戦（レート対象になり得る）、false ならソロ練習
func start_host(is_online: bool = false) -> bool:
	var probe := TCPServer.new()
	var err := probe.listen(PORT)
	probe.stop()
	if err != OK:
		last_error = tr("ポート %d が既に使われています。\n前に起動した Godot（ゲーム）が残っていないか確認して、閉じてから試してください。") % PORT
		return false
	mode = Mode.HOST
	session_kind = SessionKind.ONLINE if is_online else SessionKind.SOLO
	# ②EOSロビー経由の参加者が実際に接続できるよう、LAN IPを即座に解決しておく。
	# トンネル（インターネット越し）を使う場合は _launch_tunnel() 側で後から上書きする
	public_address = _resolve_lan_address()
	if not public_address.is_empty():
		public_address_ready.emit(public_address)
	MusicManager.stop_lobby_bgm()
	get_tree().change_scene_to_file(WORLD_SCENE)
	return true


## プライベートIPv4アドレスを1つ選ぶ（LAN内の参加者が直接繋げるアドレス）。
## WSL/Hyper-V/Dockerの仮想アダプタ(172.x)よりも物理LAN(192.168.x, 10.x)を優先する
func _resolve_lan_address() -> String:
	var addrs := IP.get_local_addresses()
	# 1. 192.168.x.x (家庭内LAN最優先)
	for addr in addrs:
		if addr.begins_with("192.168.") and addr.is_valid_ip_address():
			return addr
	# 2. 10.x.x.x
	for addr in addrs:
		if addr.begins_with("10.") and addr.is_valid_ip_address() and not ":" in addr:
			return addr
	# 3. 172.16.x.x - 172.31.x.x (WSL/Hyper-V等の仮想NICの可能性あり)
	for addr in addrs:
		if _is_private_ipv4(addr):
			return addr
	return ""


func _is_private_ipv4(addr: String) -> bool:
	if ":" in addr or not addr.is_valid_ip_address():
		return false  # IPv6 は対象外
	if addr.begins_with("127."):
		return false  # ループバック
	if addr.begins_with("192.168.") or addr.begins_with("10."):
		return true
	if addr.begins_with("172."):
		var second := addr.split(".")[1].to_int()
		return second >= 16 and second <= 31
	return false


func start_client(address: String) -> void:
	mode = Mode.CLIENT
	session_kind = SessionKind.ONLINE
	join_address = address
	MusicManager.stop_lobby_bgm()
	get_tree().change_scene_to_file(WORLD_SCENE)


## 入力されたアドレスを接続先 URL にする。
##
## LAN の IP は従来どおり平文の ws://IP:9999。ホスト名が来た場合は
## トンネル（Cloudflare 等）経由とみなして wss://host（443）にする。
## https で配信された Web ビルドからは ws:// が mixed content でブロックされるため、
## 外部公開の経路は必ず wss でなければならない。
func resolve_url(addr: String) -> String:
	if addr.begins_with("ws://") or addr.begins_with("wss://"):
		return addr
	var host := addr
	var port := PORT
	var colon := addr.rfind(":")
	if colon > 0:
		host = addr.substr(0, colon)
		port = addr.substr(colon + 1).to_int()
	if host == "localhost" or host.is_valid_ip_address():
		# 同一マシン内での接続（ローカルテスト等）の場合はファイアウォールや自己ルーティング問題を避けるため 127.0.0.1 に繋ぐ
		if host in IP.get_local_addresses():
			host = "127.0.0.1"
		return "ws://%s:%d" % [host, port]
	return "wss://%s" % host


## world._ready() から呼ばれ、実際にピアを生成する。
func setup_peer() -> Error:
	var peer := WebSocketMultiplayerPeer.new()
	var err: Error
	if mode == Mode.HOST:
		err = peer.create_server(PORT)
	else:
		err = peer.create_client(resolve_url(join_address))
	if err != OK:
		if mode == Mode.HOST:
			last_error = tr("ポート %d で待ち受けられませんでした。\n前に起動した Godot（ゲーム）が残っていないか確認してください。") % PORT
		else:
			last_error = tr("通信を開始できませんでした（エラー %d）") % err
		# ここは world.tscn の _ready() の途中。その場でシーンを差し替えると
		# 「Parent node is busy adding/removing children」で失敗し、
		# タイトルにも戻れない半端な状態のまま残る
		leave.call_deferred()
		return err
	multiplayer.multiplayer_peer = peer
	if mode == Mode.HOST:
		_launch_tunnel()
	return OK


## HOST 開始と同時に Cloudflare Tunnel を張って参加リンクを作る（tools/serve.ps1）。
## そのスクリプトは Get-NetTCPConnection / Set-Clipboard など Windows PowerShell 前提なので
## Windows デスクトップ版でのみ起動する。同一プロセス内で再ホストしても、前のトンネルが
## まだ生きていれば張り直さない（cloudflare 側のサブドメインが変わって混乱するのを防ぐ）。
##
## 窓は出さない（open_console=false）。以前は PowerShell の窓がユーザーに見えていたうえ、
## 誰も止めないので部屋を抜けてもゲームを閉じても cloudflared と公開トンネルが残り続けていた
## （2日前のトンネルが生きているのを実際に見つけた）。今は二重に止める:
##   - ゲーム側: leave() と _exit_tree() が _stop_tunnel() を呼ぶ
##   - serve.ps1 側: -ParentPid でこのプロセスを見張り、消えたら（強制終了・クラッシュで
##     GDScript が走らない場合）自分で cloudflared を止める
## なお Godot 4.7.2 の create_process(open_console=false) は子に窓付きコンソールを作らない
## ことを実測済み（子の GetConsoleWindow() が 0。open_console=true だと窓が作られる）
func _launch_tunnel() -> void:
	if OS.has_feature("web") or OS.get_name() != "Windows":
		return
	# ヘッドレス（テストや CI）ではトンネルを張らない。
	# ここを塞がないと tests/ でホストを起こすたびに公開トンネルが増え、
	# 実行が終わっても cloudflared が residual プロセスとして残り続ける
	if DisplayServer.get_name() == "headless":
		return
	if _tunnel_pid != -1 and OS.is_process_running(_tunnel_pid):
		# 前のトンネルを使い回す場合、poll は再始動しない（既に止まっている）ため、
		# ここで改めて emit しないと新しく作ったロビーの host_addr がLAN内IPのまま
		# 更新されず止まる（await_host_addr はホスト名が来るまで待ち続けるため）
		if not public_address.is_empty():
			public_address_ready.emit(public_address)
		return
	var script_path := _prepare_tunnel_script()
	if script_path.is_empty():
		return
	var host_file := ProjectSettings.globalize_path(TUNNEL_HOST_FILE)
	# 前回の記録が残っていると、今回まだ確立していないのに古いホスト名を拾ってしまう
	if FileAccess.file_exists(TUNNEL_HOST_FILE):
		DirAccess.remove_absolute(host_file)
	_remove_user_file(TUNNEL_ERROR_FILE)
	# TUNNEL_PID_FILE はここでは消さない。前回の cloudflared が孤児として残っていた場合、
	# serve.ps1 がこの記録を見て止める（PID の再利用に備えて名前も確かめる）
	# create_process は PID をそのまま返す（失敗時 -1）。辞書ではない
	# pwsh (PowerShell Core) が入っていない環境向けに、Windows PowerShell へフォールバックする
	# (tools/serve.ps1 自体はどちらでも動く内容で書かれている)
	# -ExecutionPolicy Bypass が要るのは、pwsh の無い素の Windows 11 では Windows PowerShell 5.1 の
	# 既定の実行ポリシーが Restricted で、-File のスクリプトが一切実行されないため（KAN-39）。
	# そのままだと serve.ps1 が何も書き出さずに終わる（_on_tunnel_poll_tick の launch_failed）。
	# 開発機は RemoteSigned 等に緩めてあるので、配布先でしか気付けない。この指定はこのプロセスだけに効き、
	# システムやユーザーの設定は変えない。-File より前に置くこと（後ろはスクリプトへの引数になる。pwsh / powershell 共通）
	var ps_args := ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script_path, "-HostAddrFile", host_file,
		"-ParentPid", str(OS.get_process_id()),
		"-PidFile", ProjectSettings.globalize_path(TUNNEL_PID_FILE),
		"-ErrorFile", ProjectSettings.globalize_path(TUNNEL_ERROR_FILE)]
	# 配布版は tools/export_windows.ps1 が exe の隣に cloudflared.exe を同梱している。
	# 配布先には winget で入れた cloudflared が無いので、PATH 任せだと必ず失敗する。
	# エディタ実行では exe の隣（Godot 本体のフォルダ）に無いので何も渡さず、
	# serve.ps1 が従来どおり PATH から探す
	var bundled := OS.get_executable_path().get_base_dir().path_join("cloudflared.exe")
	if FileAccess.file_exists(bundled):
		ps_args.append_array(["-CloudflaredExe", bundled])
	_tunnel_pid = OS.create_process("pwsh", ps_args, false)
	if _tunnel_pid == -1:
		_tunnel_pid = OS.create_process("powershell", ps_args, false)
	_start_tunnel_poll()


## トンネルを畳む（部屋を抜けた・アプリを終了する）。何も張っていなければ何もしない。
## serve.ps1 の PowerShell と cloudflared を両方止める。Windows の OS.kill() は
## TerminateProcess なので子プロセスは道連れにならず、PowerShell だけ止めると
## cloudflared が孤児として残る（serve.ps1 の finally も TerminateProcess では走らない）
func _stop_tunnel() -> void:
	_stop_tunnel_poll()
	# 張り直しの待ちは、まだ PowerShell が居ない（_tunnel_pid == -1）間にも走っているので、下の早期 return より前に消す
	_cancel_tunnel_retry()
	_tunnel_retry_count = 0
	if _tunnel_pid == -1:
		return
	if OS.is_process_running(_tunnel_pid):
		OS.kill(_tunnel_pid)
	_tunnel_pid = -1
	var cf_pid := _read_user_file(TUNNEL_PID_FILE).to_int()
	# serve.ps1 が終わるときは PID ファイルを消すので、残っているのは cloudflared が
	# まだ生きている（か、止める直前だった）場合だけ。
	# OS.is_process_running() で確かめてから止めてはいけない。Windows 版の実装は自分が
	# create_process した子しか追跡せず、孫の cloudflared には常に false を返すため、
	# 一度も止まらない（実測で踏んだ）。OS.kill() は任意の PID に効き、既に居なければ失敗するだけ
	if cf_pid > 0:
		OS.kill(cf_pid)
	_remove_user_file(TUNNEL_PID_FILE)
	_remove_user_file(TUNNEL_HOST_FILE)
	_remove_user_file(TUNNEL_ERROR_FILE)


## serve.ps1 が書くファイルを読む。Windows PowerShell 5.1 の -Encoding utf8 は BOM を付けるので取り除く
func _read_user_file(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	return f.get_as_text().replace("﻿", "").strip_edges()


func _remove_user_file(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## res://tools/serve.ps1 は（embed_pck の書き出し版では）PCK内の仮想パスで、
## OS側の実ファイルではないため pwsh/powershell の -File には直接渡せない
## （eos_credentials.cfg と違い、これは外部プロセスが直接開く必要があるため
## include_filter でPCKに含めるだけでは足りない）。毎回 user:// に実ファイルとして
## 書き出し、そちらの実パスを返す
func _prepare_tunnel_script() -> String:
	const EXTRACTED_PATH := "user://serve.ps1"
	var src := FileAccess.open("res://tools/serve.ps1", FileAccess.READ)
	if src == null:
		push_warning("[NetworkManager] tools/serve.ps1 を読み込めませんでした。トンネルを起動できません")
		return ""
	var content := src.get_as_text()
	src.close()
	var dst := FileAccess.open(EXTRACTED_PATH, FileAccess.WRITE)
	if dst == null:
		push_warning("[NetworkManager] serve.ps1 の書き出しに失敗しました。トンネルを起動できません")
		return ""
	# store_string() は BOM を付けない。Windows PowerShell 5.1 は BOM 無し .ps1 を
	# システムのANSIコードページとして読むため、日本語コメント/文字列が文字化けして
	# パースエラーになる。UTF-8 BOM を明示的に先頭へ書いて防ぐ
	dst.store_8(0xEF)
	dst.store_8(0xBB)
	dst.store_8(0xBF)
	dst.store_string(content)
	dst.close()
	return ProjectSettings.globalize_path(EXTRACTED_PATH)


## ②cloudflared の起動には数秒かかる。tools/serve.ps1 がホスト名をファイルに
## 書き出すのを短い間隔で待ち、見つかったら public_address をトンネル経由に昇格させる
func _start_tunnel_poll() -> void:
	if _tunnel_poll_timer:
		return
	_tunnel_poll_elapsed = 0.0
	_tunnel_poll_timer = Timer.new()
	_tunnel_poll_timer.wait_time = TUNNEL_POLL_INTERVAL
	_tunnel_poll_timer.timeout.connect(_on_tunnel_poll_tick)
	add_child(_tunnel_poll_timer)
	_tunnel_poll_timer.start()


func _on_tunnel_poll_tick() -> void:
	_tunnel_poll_elapsed += TUNNEL_POLL_INTERVAL
	var host := _read_user_file(TUNNEL_HOST_FILE)
	if not host.is_empty():
		public_address = host
		_tunnel_retry_count = 0
		public_address_ready.emit(public_address)
		_stop_tunnel_poll()
		return
	# 窓を出さなくなったので、cloudflared が無い・落ちた等はここで拾ってゲーム内に出すしかない
	var err := _read_user_file(TUNNEL_ERROR_FILE)
	if not err.is_empty():
		var reason := err.get_slice("\n", 0).strip_edges()
		push_warning("[NetworkManager] トンネルを張れませんでした: %s" % err)
		_stop_tunnel_poll()
		# 429 は時間が経てば通ることが多いので、使い切るまでは失敗を知らせず張り直す（KAN-105）。
		# 他の理由（cloudflared が無い・回線が切れている等）は待っても直らないので、従来どおりすぐ知らせる
		if reason == "rate_limited" and _tunnel_retry_count < TUNNEL_RETRY_DELAYS.size():
			_schedule_tunnel_retry()
			return
		tunnel_failed.emit(reason)
		return
	# serve.ps1 はトンネルを張ったあとも親が終わるまで居続けるので、ホスト名もエラーも無いまま
	# PowerShell が終わっていたら、スクリプト自体が走らなかった（実行ポリシーでの拒否など）。
	# serve.ps1 はエラーを書けないので、ここで拾わないとタイムアウトまで理由不明のまま待たされる。
	# 直接の子なので OS.is_process_running() が効く（孫の cloudflared には効かない。_stop_tunnel 参照）
	if _tunnel_pid == -1 or not OS.is_process_running(_tunnel_pid):
		# 書き終えて終了した直後に上の読み取りとすれ違った場合に備えて、もう一度だけ見る
		if not _read_user_file(TUNNEL_ERROR_FILE).is_empty():
			return
		push_warning("[NetworkManager] トンネル用の PowerShell が何も書かずに終了しました")
		tunnel_failed.emit("launch_failed")
		_stop_tunnel_poll()
		return
	if _tunnel_poll_elapsed >= TUNNEL_POLL_TIMEOUT:
		tunnel_failed.emit("timeout")
		_stop_tunnel_poll()


func _stop_tunnel_poll() -> void:
	if _tunnel_poll_timer:
		_tunnel_poll_timer.stop()
		_tunnel_poll_timer.queue_free()
		_tunnel_poll_timer = null


## KAN-105: rate_limited のあと、TUNNEL_RETRY_DELAYS の次の間を空けてトンネルを張り直す予定を立てる。
## SceneTreeTimer は後から取り消せないので、部屋を抜けたときに止められる Timer ノードを使う
func _schedule_tunnel_retry() -> void:
	_cancel_tunnel_retry()
	var delay: float = TUNNEL_RETRY_DELAYS[_tunnel_retry_count]
	_tunnel_retry_count += 1
	print("[NetworkManager] Cloudflare に断られたので %d 秒後にトンネルを張り直します (%d/%d)" \
		% [int(delay), _tunnel_retry_count, TUNNEL_RETRY_DELAYS.size()])
	_tunnel_retry_timer = Timer.new()
	_tunnel_retry_timer.one_shot = true
	_tunnel_retry_timer.wait_time = delay
	_tunnel_retry_timer.timeout.connect(_on_tunnel_retry_timeout)
	add_child(_tunnel_retry_timer)
	_tunnel_retry_timer.start()
	tunnel_retry_scheduled.emit(delay, _tunnel_retry_count, TUNNEL_RETRY_DELAYS.size())


## 張り直しの待ちだけを止める。回数は戻さない（戻すのは成功したときと、_stop_tunnel() で部屋を畳むとき）
func _cancel_tunnel_retry() -> void:
	if _tunnel_retry_timer:
		_tunnel_retry_timer.stop()
		_tunnel_retry_timer.queue_free()
		_tunnel_retry_timer = null


func _on_tunnel_retry_timeout() -> void:
	_cancel_tunnel_retry()
	# 待っている間に部屋を抜けていたら張らない（leave() は _stop_tunnel() で待ちを消すが、念のため）
	if mode != Mode.HOST:
		_tunnel_retry_count = 0
		return
	# 断られた serve.ps1 は自分で終わるが、終わり際とすれ違った場合に備えて止めてから張り直す。
	# _tunnel_pid を空にしておかないと、_launch_tunnel() が「前のトンネルが生きている」と見て使い回してしまう。
	# cloudflared の記録（TUNNEL_PID_FILE）は残す。新しい serve.ps1 が孤児として見つけて止める
	if _tunnel_pid != -1 and OS.is_process_running(_tunnel_pid):
		OS.kill(_tunnel_pid)
	_tunnel_pid = -1
	_launch_tunnel()


func leave() -> void:
	# ⑨connection_failed等、_migration_failed()を経由しない経路からleave()が
	# 呼ばれた場合の後始末(再接続試行中の接続失敗など)。既にクリア済みなら無害
	is_migrating = false
	_pending_host_penalty = {}
	_resume_snapshot = {}
	_resume_token += 1  # 残っている保険タイマーが、後のセッションの暗転を消さないようにする
	_pre_migration_host_addr = ""
	_hide_migration_overlay()
	mode = Mode.NONE
	session_kind = SessionKind.SOLO
	public_address = ""
	matched_via_eos_lobby = false
	eos_lobby_reverse_tag = false
	# 部屋を抜けた・解散した時点で参加リンクは用済み。残すと公開トンネルが開いたままになる
	_stop_tunnel()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	GameManager.reset()
	# EOSロビー経由のセッションだった場合、ここで明示的に抜けておかないと
	# ロビーがゴースト状態(検索には出るがホストの実体はもう無い)のまま残り続ける
	if not EosManager.current_lobby_id.is_empty():
		EosManager.leave_lobby()
	MusicManager.play_lobby_bgm()
	get_tree().change_scene_to_file(TITLE_SCENE)


func _on_connection_failed() -> void:
	last_error = tr("ホストに接続できませんでした")
	leave()


func _on_server_disconnected() -> void:
	last_error = tr("ホストとの接続が切れました")
	if not _should_attempt_migration():
		leave()
		return
	# ⑨旧ホスト(peer_id==1)のペナルティ計算に必要な情報は、まだ生きている今のうちに
	# ローカルのレプリケート済み状態から確保しておく(GameManager.reset()で失われる前)
	_pending_host_penalty = GameManager.snapshot_for_host_disconnect_penalty()
	# 進行中のラウンドも同じ理由で今のうちに確保し、引き継ぎ後に役割・残り時間・位置ごと再開する
	_resume_snapshot = GameManager.snapshot_for_resume()
	_disconnect_msec = Time.get_ticks_msec()
	# 旧ホストのpuidも同じ理由で今のうちに確保する(下の「昇格済みか」の判定に使う)
	var old_host_puid := String(GameManager.peer_profiles.get(1, {}).get("puid", ""))
	_pre_migration_host_addr = join_address
	is_migrating = true
	_show_migration_overlay(tr("ホストとの接続が切れました。引き継ぎ先を確認しています…"))
	_start_migration_timeout(MIGRATION_OWNER_WAIT_SEC, "owner_wait")
	# ⑨EOSの昇格通知(Promoted)は、ゲーム通信の切断検知より先に届くことがある。ホストが
	# 退出してleave_lobby()すればEOSは即座にオーナーを移すが、参加者はCloudflareトンネル経由の
	# wssで繋がっているため、切断に気づくのはCloudflareの端点が接続を閉じてからになる。
	# 先に届いた通知は is_migrating=false として_on_host_migrated()で捨てられているので、
	# ここでロビーの現オーナーを見て、既に移っていれば15秒待たずに続きを進める
	# (以前はこの順番になると、二度と来ない通知を待って必ずタイムアウトしていた)
	var current_owner := EosManager.current_owner_puid()
	if _owner_already_moved(old_host_puid, current_owner):
		_on_host_migrated.call_deferred(current_owner, EosManager.is_host)


## ⑨EOSロビーのオーナーが、切断した旧ホストから既に別の誰かへ移っているか。
## どちらかが分からない(空)なら「まだ」とみなし、従来どおりhost_migratedを待つ
static func _owner_already_moved(old_host_puid: String, current_owner_puid: String) -> bool:
	if old_host_puid.is_empty() or current_owner_puid.is_empty():
		return false
	return old_host_puid != current_owner_puid


## ⑨EOSロビー経由(クイックマッチ/ルームマッチ)の対戦のみマイグレーションを試みる。
## DirectConnect(招待リンク/IP直結)はEOSロビーを持たないため対象外(現状どおりleave()へ)
func _should_attempt_migration() -> bool:
	return matched_via_eos_lobby and EosManager.is_eos_available \
		and not EosManager.current_lobby_id.is_empty()


## EosManager.host_migrated(EOSロビーのオーナー自動昇格)を受けて、実際にホストを
## 差し替える。is_migrating中でなければ無関係なロビーイベントとして無視する
func _on_host_migrated(_new_owner_puid: String, i_am_new_host: bool) -> void:
	if not is_migrating:
		# 切断検知より先に届いた場合もここに来る(_on_server_disconnected()側で拾い直す)。
		# 実機で順番を確かめられるようにログだけ残す
		print("[NetworkManager] 引き継ぎ中でないので host_migrated を無視: new_owner=%s, i_am_new_host=%s"
			% [_new_owner_puid, i_am_new_host])
		return
	# EOSが異常切断を検知して昇格通知を出すまでの実測用(MIGRATION_OWNER_WAIT_SEC を詰める根拠)
	print("[NetworkManager] 昇格通知: 切断検知から %.1f秒" % ((Time.get_ticks_msec() - _disconnect_msec) / 1000.0))
	if i_am_new_host:
		if EosManager.can_host_of(EosManager.product_user_id):
			# ⑨自分がホストとして確定した時点でペナルティを報告する
			# (新ホストに昇格した端末だけが報告する。rating-apiは決定的ID(SHA-256)で導出した
			# match_idのUNIQUE制約により1回だけ反映されるため、_migration_failed()側の
			# 全員報告フォールバックと重複しても安全、C-03 R-5)
			_report_pending_host_penalty()
			_promote_self_to_host()
		elif await EosManager.handoff_if_incapable():
			# Web版等ホストになれない端末が昇格した場合。can_host=1の別メンバーへ委譲済みで、
			# 再度host_migratedが発火するのを待つ
			_update_migration_status(tr("別のプレイヤーへホストを引き継いでいます…"))
			_start_migration_timeout(MIGRATION_OWNER_WAIT_SEC, "owner_wait")
		else:
			_migration_failed(tr("ホストを引き継げるプレイヤーがいませんでした"))
	else:
		_update_migration_status(tr("新しいホストの準備を待っています…"))
		# ⑨オーナー確定待ち(15秒)のタイムアウトがまだ有効なままだと、新ホストの
		# トンネル確立を待っている最中(最大30秒)に誤って_migration_failed()してしまう。
		# 世代カウンタを進めて古いタイムアウトを無効化してから再接続待ちに入る
		_start_migration_timeout(MIGRATION_ADDR_TIMEOUT_SEC, "addr_wait")
		_reconnect_as_client()


func _promote_self_to_host() -> void:
	_update_migration_status(tr("あなたが新しいホストになりました。準備しています…"))
	_reset_for_migration()
	mode = Mode.HOST
	session_kind = SessionKind.ONLINE
	public_address = _resolve_lan_address()
	if not public_address.is_empty():
		public_address_ready.emit(public_address)
	_start_migration_timeout(MIGRATION_RECONNECT_WAIT_SEC, "host_setup")
	get_tree().change_scene_to_file(WORLD_SCENE)


## ⑨新ホストがhost_addr属性を更新するまでポーリングする
## (EosManager.await_host_addr()を長い待ち時間で再利用)
func _reconnect_as_client() -> void:
	_reconnect_gen += 1
	var gen := _reconnect_gen
	var addr := await EosManager.await_host_addr(
		EosManager.current_lobby_id, int(MIGRATION_ADDR_WAIT_SEC / 0.5), 0.5,
		_pre_migration_host_addr)
	if not is_migrating:
		return  # 待っている間にタイムアウト等で既に処理済み
	if gen != _reconnect_gen:
		return  # 後から始まった再接続待ち(委譲で2回目のhost_migrated)に任せる
	if addr.is_empty():
		_migration_failed(tr("新しいホストに接続できませんでした"))
		return
	# アドレス待ちと接続で別々の時間を割り当てる(MIGRATION_ADDR_WAIT_SEC参照)
	_start_migration_timeout(MIGRATION_CONNECT_WAIT_SEC, "connect")
	_reset_for_migration()
	start_client(addr)


## leave()のサブセット。GameManagerの試合状態はクリアするが、マイグレーション中は
## ロビー離脱・タイトル遷移をしない(それをするとマッチング自体が成立しなくなる)
func _reset_for_migration() -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	GameManager.reset()


func _migration_failed(reason: String) -> void:
	if not is_migrating:
		return
	last_error = reason
	# ⑨新ホストが決まらなかった場合、生存者全員が独立に報告する(rating-apiは決定的ID
	# (SHA-256)で導出したmatch_idのUNIQUE制約により、複数人が同じ値を送っても
	# 1回だけ反映される、C-03 R-5)
	_report_pending_host_penalty()
	is_migrating = false
	_hide_migration_overlay()
	leave()


func _report_pending_host_penalty() -> void:
	if _pending_host_penalty.is_empty():
		return
	var s: Dictionary = _pending_host_penalty
	_pending_host_penalty = {}
	# C-03 R-5: rating_report.gd.report_match_result()と同じ位置(ネットワーク呼び出し
	# 直前)にゲートを置く
	if not (BackendConfig.USE_LIVE_RATING_BACKEND and EosManager.is_eos_available):
		return
	# 固定値1500ではなく、reset()前にsnapshot_for_host_disconnect_penalty()が
	# 確保しておいた実際の相手陣営レートを使う(apply_match_end()と同じ修正)
	var opponent_rating := int(s.get("opponent_avg_rating", 1500))
	var delta := RankingManager.calculate_rating_delta(
		s.was_runner, false, s.survival, s.hunter_count, false, s.self_rating, opponent_rating)
	# 生存者全員が独立に(調整なしで)呼びうる。match_idはrating-api側がtarget_puid/
	# was_runner/hunter_count/self_ratingから決定的に導出するため、誰が先に届いても
	# match_logのUNIQUE制約で2件目以降は自然に無視される
	_RatingBackendClientScript.report_disconnect_penalty(
		self, s.puid, s.was_runner, s.hunter_count, s.self_rating, delta,
		s.survival, opponent_rating)


## SceneTreeTimerは後から止められないため、世代カウンタ(_migration_token)で
## 「発火時点でまだこの段階を待っているか」を確認してから_migration_failed()を呼ぶ
## stage は切れた段階の名前(どこで詰まったかをログで切り分けるため。UI文言には出さない)
func _start_migration_timeout(seconds: float, stage: String) -> void:
	_migration_token += 1
	var token := _migration_token
	get_tree().create_timer(seconds).timeout.connect(
		func() -> void:
			if is_migrating and token == _migration_token:
				print("[NetworkManager] 引き継ぎタイムアウト: stage=%s, %.0f秒" % [stage, seconds])
				_migration_failed(tr("ホストの引き継ぎがタイムアウトしました"))
	)


func _update_migration_status(text: String) -> void:
	if _migration_overlay != null:
		_migration_overlay.set_text(text)
	migration_status_changed.emit(text)


func _show_migration_overlay(text: String) -> void:
	if _migration_overlay == null:
		var scene: PackedScene = load(MIGRATION_OVERLAY_SCENE)
		_migration_overlay = scene.instantiate()
		get_tree().root.add_child(_migration_overlay)
	_update_migration_status(text)


func _hide_migration_overlay() -> void:
	if _migration_overlay != null:
		_migration_overlay.queue_free()
		_migration_overlay = null


## world.gd._ready()から、新ホストのシーン起動完了(is_server()分岐の末尾)または
## クライアントの新ホストへの接続確立(connected_to_server)のタイミングで呼ばれる。
## マイグレーション中でなければ無害(通常の新規参加時にも無条件で呼ばれるため)
func finish_migration_if_active() -> void:
	if not is_migrating:
		return
	is_migrating = false
	if _resume_snapshot.is_empty():
		_hide_migration_overlay()
		return
	# 進行中のラウンドを再開する場合は、他の生存者の再接続が揃うまで暗転を残す
	_update_migration_status(tr("ほかのプレイヤーの再接続を待っています…"))
	_resume_token += 1
	var token := _resume_token
	get_tree().create_timer(RESUME_OVERLAY_FAILSAFE_SEC).timeout.connect(
		func() -> void:
			if token == _resume_token:
				finish_resume()
	)


## 切断時点のスナップショット(空なら進行中のラウンドは無かった)。参照を返すだけ
func resume_snapshot() -> Dictionary:
	return _resume_snapshot


## 再開が終わった(または再開は無いと分かった)。スナップショットを捨て、暗転を消す
func finish_resume() -> void:
	_resume_snapshot = {}
	_hide_migration_overlay()
	_resume_token += 1
