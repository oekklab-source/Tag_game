extends Node

## Phase 6: ネットワーク異常系・切断検証スクリプト

var passed_count := 0
var failed_count := 0

func _assert(condition: bool, msg: String) -> void:
	if condition:
		print("  [OK] %s" % msg)
		passed_count += 1
	else:
		printerr("  [FAIL] %s" % msg)
		failed_count += 1


func _ready() -> void:
	print("==================================================")
	print("【TEST】Phase 6: ネットワーク異常系・切断検証")
	print("==================================================")
	await get_tree().process_frame

	await _test_lobby_disconnect()
	await _test_runner_disconnect_during_round()
	await _test_version_mismatch()
	await _test_tunnel_launch_failed()
	_test_tunnel_failure_notes()
	await _test_tunnel_note_in_room_match()
	_test_tunnel_rate_limited_retry()

	print("==================================================")
	print("Phase 6 結果: PASS=%d, FAIL=%d" % [passed_count, failed_count])
	print("==================================================")
	if failed_count == 0:
		print("=> Phase 6: ALL PASSED")
	else:
		printerr("=> Phase 6: SOME TESTS FAILED")
	get_tree().quit()


## 1. ロビー待機中のプレイヤー切断処理
func _test_lobby_disconnect() -> void:
	print("\n--- [1] ロビー待機中の切断・立候補リセット ---")
	GameManager.reset()
	GameManager.wanted_runner = 42
	GameManager.peer_profiles[42] = {"name": "Player42", "rating": 1500}

	_assert(GameManager.wanted_runner == 42, "立候補者 == 42")
	_assert(GameManager.peer_profiles.has(42), "peer_profiles に 42 が存在")

	# プレイヤー 42 が切断
	GameManager.on_player_left(42)

	_assert(GameManager.wanted_runner == -1, "立候補者が切断 -> wanted_runner が -1 (未定) に安全リセット")
	_assert(not GameManager.peer_profiles.has(42), "peer_profiles から 42 が削除")


## 2. ラウンド中の逃走者 (Runner) 切断処理
func _test_runner_disconnect_during_round() -> void:
	print("\n--- [2] ラウンド中の逃走者切断 (RUNNER_LEFT) ---")
	var spawns: Dictionary = {42: Vector3.ZERO}
	GameManager._start_round(42, 1.0, 1, spawns, true)
	GameManager.head_start_left = 0.0

	_assert(GameManager.state == GameManager.State.PLAYING, "ゲーム中 -> PLAYING")
	_assert(GameManager.runner_id == 42, "Runner ID == 42")

	# Runner が切断
	GameManager.on_player_left(42)

	_assert(GameManager.state == GameManager.State.RESULT, "Runner切断後 -> RESULT 状態へ遷移")
	_assert(GameManager.result_reason == GameManager.EndReason.RUNNER_LEFT, "終了理由 -> RUNNER_LEFT (不戦勝)")


## 3. プロトコルバージョン不一致ハンドシェイク
func _test_version_mismatch() -> void:
	print("\n--- [3] プロトコルバージョン不一致 ---")
	GameManager.reset()
	# バージョン不一致の通知をシミュレート
	GameManager.notify_host("参加者のビルドが違います")

	_assert(GameManager.peer_notice != "", "バージョン不一致 -> peer_notice に警告が表示")
	_assert(GameManager._peer_notice_left == 20.0, "警告のタイマーが 20.0s にセット")


## 4. トンネル用 PowerShell が何も書かずに終わった（実行ポリシーで serve.ps1 が拒否された等）
## ときに、タイムアウトを待たずに "launch_failed" として知らせること（KAN-39）。
## headless では _launch_tunnel() 自体が走らないので、ポーリングの1回分を直接呼ぶ
func _test_tunnel_launch_failed() -> void:
	print("\n--- [4] トンネル用 PowerShell の起動失敗の検知 ---")
	var reasons: Array[String] = []
	var on_failed := func(r: String) -> void: reasons.append(r)
	NetworkManager.tunnel_failed.connect(on_failed)
	var saved_pid: int = NetworkManager._tunnel_pid
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_HOST_FILE)
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)

	# (a) PowerShell がもう居ない・ホスト名もエラーも無い → launch_failed
	NetworkManager._tunnel_pid = -1
	NetworkManager._on_tunnel_poll_tick()
	_assert(reasons == ["launch_failed"], "PowerShell が居ない＋記録なし -> launch_failed (実際: %s)" % [reasons])

	# (b) serve.ps1 がエラーを書いて終わった場合は、そちらの理由を優先する
	reasons.clear()
	var f := FileAccess.open(NetworkManager.TUNNEL_ERROR_FILE, FileAccess.WRITE)
	f.store_string("not_found\ncloudflared が見つからない")
	f.close()
	NetworkManager._on_tunnel_poll_tick()
	_assert(reasons == ["not_found"], "エラーの記録があれば -> その理由 (not_found) を優先 (実際: %s)" % [reasons])
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)

	# (c) PowerShell がまだ生きていれば（cloudflared の起動待ち）何も知らせない
	reasons.clear()
	var alive_pid := OS.create_process("ping", ["-n", "6", "127.0.0.1"], false)
	_assert(alive_pid != -1, "生きている子プロセスを用意できた")
	NetworkManager._tunnel_pid = alive_pid
	NetworkManager._on_tunnel_poll_tick()
	_assert(reasons.is_empty(), "PowerShell が生きている間は失敗扱いにしない (実際: %s)" % [reasons])
	if alive_pid != -1:
		OS.kill(alive_pid)

	NetworkManager._tunnel_pid = saved_pid
	NetworkManager._tunnel_poll_elapsed = 0.0
	NetworkManager.tunnel_failed.disconnect(on_failed)


## 5. トンネルを張れなかったときのロビーの注記が、理由ごとに「次に何をするか」を言うこと（KAN-40）。
## 配布版は cloudflared.exe を同梱しているので、not_found の案内はエディタ実行と分ける
func _test_tunnel_failure_notes() -> void:
	print("\n--- [5] トンネル失敗時の案内文 ---")
	var LobbyPanel: GDScript = load("res://scenes/hud/lobby_panel.gd")
	var notes := {}
	for r in ["not_found", "launch_failed", "exited", "rate_limited", "timeout", "unknown_reason"]:
		notes[r] = LobbyPanel.tunnel_failure_note(r, true)
	var editor_not_found: String = LobbyPanel.tunnel_failure_note("not_found", false)

	var distinct := {}
	for r in notes:
		distinct[notes[r]] = true
	distinct[editor_not_found] = true
	_assert(distinct.size() == 7, "理由ごと・配布版/エディタで別の案内になる (%d 種類)" % distinct.size())
	_assert(notes["not_found"].contains("cloudflared.exe") and notes["not_found"].contains("フォルダ"),
		"配布版の not_found はフォルダの cloudflared.exe を案内する")
	_assert(editor_not_found.contains("winget"), "エディタ実行の not_found は winget での入れ方を案内する")
	for r in notes:
		_assert(notes[r].contains("同じLAN内の相手は参加できます"), "%s の案内に LAN 内なら参加できることが入っている" % r)
	for r in ["exited", "timeout", "unknown_reason"]:
		_assert(notes[r].contains("部屋を作り直して"), "%s の案内に「部屋を作り直す」が入っている" % r)
	_assert(notes["rate_limited"].contains("時間を空けて"), "rate_limited の案内は時間を空けるよう伝える")

	# 英語でも訳が当たること（en.po の msgid と一字一句合っていないと原文のまま出る）
	var saved_locale := TranslationServer.get_locale()
	TranslationServer.set_locale("en")
	for r in notes:
		var en: String = LobbyPanel.tunnel_failure_note(r, true)
		_assert(en.begins_with("* "), "%s の英訳が当たる (実際: %s)" % [r, en.left(40)])
	TranslationServer.set_locale(saved_locale)


## 6. ルームマッチでは招待リンクの欄が隠れるので、トンネル失敗の注記は status_sub に出すこと。
## ここに出ないと、ホストは LAN の外から入れない部屋に気付けない
func _test_tunnel_note_in_room_match() -> void:
	print("\n--- [6] ルームマッチでのトンネル失敗の表示 ---")
	GameManager.reset()
	var saved_matched: bool = NetworkManager.matched_via_eos_lobby
	var saved_available: bool = EosManager.is_eos_available
	var hud: CanvasLayer = load("res://scenes/hud.tscn").instantiate()
	add_child(hud)
	await get_tree().process_frame
	var panel: Node = hud.get_node("Lobby")
	var status: Label = panel.get_node("Box/Col/StatusSub")

	NetworkManager.matched_via_eos_lobby = true
	EosManager.is_eos_available = true
	panel.update_lobby(false)
	_assert(not status.visible, "トンネルに問題が無ければ注記は出ない")

	# KAN-105: 張り直しを待っている間も、ルームマッチのホストに「やり直している」ことが見える
	NetworkManager.tunnel_retry_scheduled.emit(30.0, 1, 4)
	panel.update_lobby(false)
	_assert(status.visible and status.text == panel.tunnel_retry_note(1, 4) and status.text.contains("1/4"),
		"張り直しの待ちの間は、やり直している注記が出る (実際: %s)" % status.text.left(40))
	var saved_locale := TranslationServer.get_locale()
	TranslationServer.set_locale("en")
	var en_retry: String = panel.tunnel_retry_note(2, 4)
	_assert(en_retry.begins_with("* ") and en_retry.contains("2/4"), "張り直しの注記の英訳が当たる (実際: %s)" % en_retry.left(40))
	TranslationServer.set_locale(saved_locale)

	NetworkManager.tunnel_failed.emit("rate_limited")
	panel.update_lobby(false)
	_assert(status.visible and status.text == panel.tunnel_failure_note("rate_limited", OS.has_feature("template")),
		"ルームマッチのホストにトンネル失敗の注記が出る (実際: %s)" % status.text.left(30))

	NetworkManager.public_address_ready.emit("example.trycloudflare.com")
	panel.update_lobby(false)
	_assert(not status.visible, "あとからトンネルが確立したら注記は消える")

	NetworkManager.matched_via_eos_lobby = saved_matched
	EosManager.is_eos_available = saved_available
	hud.queue_free()


## 7. Cloudflare が quick tunnel の発行を 429 で断ったら、部屋を開いたまま 30・60・120・240 秒の間を空けて
## 張り直し、使い切ったら rate_limited として知らせること。部屋を抜けたら張り直しを取り消すこと（KAN-105）。
## headless では _launch_tunnel() 自体が走らないので、ポーリングと張り直しのタイマーの1回分を直接呼ぶ
func _test_tunnel_rate_limited_retry() -> void:
	print("\n--- [7] 429 で断られたトンネルの張り直し ---")
	var failures: Array[String] = []
	var retries: Array = []
	var on_failed := func(r: String) -> void: failures.append(r)
	var on_retry := func(d: float, a: int, m: int) -> void: retries.append([d, a, m])
	NetworkManager.tunnel_failed.connect(on_failed)
	NetworkManager.tunnel_retry_scheduled.connect(on_retry)
	var saved_pid: int = NetworkManager._tunnel_pid
	var saved_mode = NetworkManager.mode
	var saved_addr: String = NetworkManager.public_address
	NetworkManager._tunnel_pid = -1
	NetworkManager._stop_tunnel()
	NetworkManager.mode = NetworkManager.Mode.HOST
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_HOST_FILE)
	var write_error := func(code: String) -> void:
		var f := FileAccess.open(NetworkManager.TUNNEL_ERROR_FILE, FileAccess.WRITE)
		f.store_string("%s\nERR Error unmarshaling QuickTunnel response: status 429" % code)
		f.close()

	# (a) 4回までは失敗を知らせず、倍々の間を空けて張り直す
	var expected := [30.0, 60.0, 120.0, 240.0]
	for i in expected.size():
		write_error.call("rate_limited")
		NetworkManager._tunnel_pid = -1  # 断られた serve.ps1 はもう終わっている
		NetworkManager._on_tunnel_poll_tick()
		var timer: Timer = NetworkManager._tunnel_retry_timer
		_assert(failures.is_empty() and retries.size() == i + 1 and retries[i] == [expected[i], i + 1, 4],
			"%d 回目の 429 -> %d 秒後に張り直す予定 (失敗: %s, 予定: %s)" % [i + 1, int(expected[i]), failures, retries.back() if not retries.is_empty() else null])
		_assert(timer != null and not timer.is_stopped() and is_equal_approx(timer.wait_time, expected[i]),
			"%d 回目: 張り直しのタイマーが %d 秒で動いている" % [i + 1, int(expected[i])])
		NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)
		NetworkManager._on_tunnel_retry_timeout()
		_assert(NetworkManager._tunnel_retry_timer == null, "%d 回目: 張り直した後はタイマーが残らない" % [i + 1])

	# (b) 使い切ったら、従来どおり rate_limited として知らせる（「時間を空けて作り直して」の案内になる）
	write_error.call("rate_limited")
	NetworkManager._on_tunnel_poll_tick()
	_assert(failures == ["rate_limited"] and retries.size() == 4,
		"5 回目の 429 -> 張り直さずに rate_limited を知らせる (失敗: %s, 予定 %d 件)" % [failures, retries.size()])
	_assert(NetworkManager._tunnel_retry_timer == null, "使い切った後は張り直しの予定が無い")
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)

	# (c) 429 以外は待っても直らないので、張り直さずにすぐ知らせる
	NetworkManager._stop_tunnel()
	failures.clear()
	retries.clear()
	write_error.call("exited")
	NetworkManager._on_tunnel_poll_tick()
	_assert(failures == ["exited"] and retries.is_empty(), "exited は張り直さずにすぐ知らせる (失敗: %s)" % [failures])
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)

	# (d) 部屋を抜けたら（leave() は _stop_tunnel() を呼ぶ）張り直しの待ちが消え、回数も戻る
	failures.clear()
	retries.clear()
	write_error.call("rate_limited")
	NetworkManager._on_tunnel_poll_tick()
	_assert(NetworkManager._tunnel_retry_timer != null, "429 のあと張り直しを待っている")
	NetworkManager._stop_tunnel()
	_assert(NetworkManager._tunnel_retry_timer == null and NetworkManager._tunnel_retry_count == 0,
		"部屋を畳むと張り直しの待ちが消え、回数も戻る")
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_ERROR_FILE)

	# (e) タイマーと部屋を抜けるのがすれ違っても、ホストでなければ張り直さない
	NetworkManager._tunnel_retry_count = 1
	NetworkManager.mode = NetworkManager.Mode.NONE
	NetworkManager._on_tunnel_retry_timeout()
	_assert(NetworkManager._tunnel_retry_count == 0 and NetworkManager._tunnel_retry_timer == null,
		"ホストでなくなっていたら張り直さず、回数を戻す")

	# (f) 張り直しが通ってホスト名が来たら、次に断られたときはまた 30 秒から始める
	NetworkManager.mode = NetworkManager.Mode.HOST
	NetworkManager._tunnel_retry_count = 3
	var f := FileAccess.open(NetworkManager.TUNNEL_HOST_FILE, FileAccess.WRITE)
	f.store_string("example.trycloudflare.com")
	f.close()
	NetworkManager._on_tunnel_poll_tick()
	_assert(NetworkManager._tunnel_retry_count == 0 and NetworkManager.public_address == "example.trycloudflare.com",
		"張り直しが通ったら回数を戻し、ホスト名を招待先にする")
	NetworkManager._remove_user_file(NetworkManager.TUNNEL_HOST_FILE)

	NetworkManager.tunnel_failed.disconnect(on_failed)
	NetworkManager.tunnel_retry_scheduled.disconnect(on_retry)
	NetworkManager._stop_tunnel()
	NetworkManager._tunnel_pid = saved_pid
	NetworkManager._tunnel_poll_elapsed = 0.0
	NetworkManager.mode = saved_mode
	NetworkManager.public_address = saved_addr

# --- 実セーブ(user://profile.json / settings.json)とクラウドセーブの保護 ---
# ラウンドを回さないテストでも、EOS にログインできる環境では起動時のクラウドセーブ同期が
# 実セーブを書き換える(2026-09-25 に boost_panel の実行中に実測)。どのテストが
# 踏むかを個別に見極めるより、全テストで一律に挟む。詳細は tests/save_guard.gd のヘッダ。
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
