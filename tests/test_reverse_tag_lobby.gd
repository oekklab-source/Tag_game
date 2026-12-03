extends Node

## EOSロビー（部屋さがし・部屋をつくる・おまかせマッチ）で Reverse Tag の部屋を扱えるかを検証する（KAN-99）。
## 実 EOS には触れない。ロビーの一覧は手で作った辞書を渡し、ホスト側は reverse_tag.gd と同じく
## world.tscn をこのプロセスでホストとして起動する。
##
##   pwsh tools/run_headless_test.ps1 res://tests/test_reverse_tag_lobby.tscn

const RoomMatchDialog := preload("res://scenes/room_match_dialog.gd")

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
	print("【TEST】EOSロビーの Reverse Tag の部屋")
	print("==================================================")
	await get_tree().process_frame

	_test_pick_quick_match()
	await _test_dialog()
	await _test_host_mode()

	NetworkManager.matched_via_eos_lobby = false
	NetworkManager.eos_lobby_reverse_tag = false

	print("==================================================")
	print("test_reverse_tag_lobby 結果: PASS=%d, FAIL=%d" % [passed_count, failed_count])
	print("==================================================")
	if failed_count == 0:
		print("=> test_reverse_tag_lobby: ALL PASSED")
	else:
		printerr("=> test_reverse_tag_lobby: SOME TESTS FAILED")
	get_tree().quit()


func _lobbies() -> Array:
	return [
		{"id": "classic-near", "members": 2, "max_members": 8, "host_rating": 1510},
		{"id": "classic-far", "members": 5, "max_members": 8, "host_rating": 2400},
		{"id": "rt-small", "members": 1, "max_members": 8, "host_rating": 1500, "reverse_tag": true},
		{"id": "rt-big", "members": 5, "max_members": 8, "host_rating": 2400, "reverse_tag": true},
		{"id": "rt-full", "members": 8, "max_members": 8, "host_rating": 1500, "reverse_tag": true},
	]


func _test_pick_quick_match() -> void:
	print("\n--- [1] おまかせマッチの選び方 ---")
	var classic = RoomMatchDialog.pick_quick_match_lobby(_lobbies(), 1500, false)
	_assert(classic != null and classic.get("id") == "classic-near",
		"通常: 近いレート帯の通常の部屋を選ぶ (%s)" % str(classic))
	var rt = RoomMatchDialog.pick_quick_match_lobby(_lobbies(), 1500, true)
	_assert(rt != null and rt.get("id") == "rt-big",
		"Reverse Tag: レート差を見ず、満員でない部屋のうち人数が最多を選ぶ (%s)" % str(rt))
	var only_classic: Array = _lobbies().filter(func(l): return not l.get("reverse_tag", false))
	_assert(RoomMatchDialog.pick_quick_match_lobby(only_classic, 1500, true) == null,
		"Reverse Tag: 通常の部屋しか無ければ選ばない（新規作成へ）")
	var only_rt: Array = _lobbies().filter(func(l): return l.get("reverse_tag", false))
	_assert(RoomMatchDialog.pick_quick_match_lobby(only_rt, 1500, false) == null,
		"通常: Reverse Tag の部屋しか無ければ選ばない")


func _rows(dialog: Node) -> int:
	var n := 0
	for c in dialog.room_list_container.get_children():
		if c is HBoxContainer and not c.is_queued_for_deletion():
			n += 1
	return n


func _test_dialog() -> void:
	print("\n--- [2] ダイアログの一覧と作成タブ ---")
	var dialog: Control = load("res://scenes/room_match_dialog.tscn").instantiate()
	dialog.visible = false  # open() を通さない（実 EOS へ一覧を取りに行かないため）
	add_child(dialog)
	await get_tree().process_frame
	dialog.tier_filter.select(2)  # 通常の部屋はレート帯で絞らずに数える
	dialog._on_lobbies_received(_lobbies())
	await get_tree().process_frame
	_assert(_rows(dialog) == 2, "通常モードの一覧には通常の部屋だけが出る (%d)" % _rows(dialog))
	var classic_border: Color = dialog._panel_style.border_color
	var classic_icon: Texture2D = dialog.title_icon.texture
	var orange: Color = GameManager.team.TEAM_COLORS[1]

	dialog.mode_filter.select(RoomMatchDialog.MODE_REVERSE_TAG)
	dialog._on_mode_filter_changed()
	await get_tree().process_frame
	_assert(_rows(dialog) == 3, "Reverse Tag モードの一覧には Reverse Tag の部屋だけが出る (%d)" % _rows(dialog))
	_assert(dialog.tier_filter.disabled, "Reverse Tag ではレート帯の絞り込みを使えない")
	_assert(dialog.panel.get_theme_stylebox("panel").border_color.is_equal_approx(Color(orange, 0.8)),
		"Reverse Tag を選ぶと画面の枠がオレンジになる")
	_assert(dialog.title_icon.texture == RoomMatchDialog.REVERSE_TAG_ICON,
		"Reverse Tag を選ぶと上のアイコンが Reverse Tag のマークになる")

	dialog._on_create_open_pressed()
	_assert(dialog.mode_option.selected == RoomMatchDialog.MODE_REVERSE_TAG,
		"さがしていたモードのまま「部屋をつくる」へ移る")
	_assert(dialog.tier_lock_check.disabled and not dialog.tier_lock_check.button_pressed,
		"Reverse Tag の部屋では「同じレート帯のみ」を選べない")
	_assert(dialog._panel_style.border_color.is_equal_approx(Color(orange, 0.8)),
		"「部屋をつくる」でも Reverse Tag の色のまま")
	dialog.mode_option.select(0)
	dialog._on_mode_option_changed()
	_assert(not dialog.tier_lock_check.disabled, "通常の部屋に戻すと「同じレート帯のみ」を選べる")
	_assert(dialog._panel_style.border_color.is_equal_approx(classic_border)
		and dialog.title_icon.texture == classic_icon, "通常に戻すと元の色とアイコンに戻る")

	dialog.mode_option.select(RoomMatchDialog.MODE_REVERSE_TAG)
	dialog._on_mode_option_changed()
	dialog.tabs.current_tab = 2
	_assert(dialog._panel_style.border_color.is_equal_approx(classic_border),
		"「リンクで参加」タブはモードを持たないので通常の色になる")
	dialog.queue_free()
	await get_tree().process_frame


func _test_host_mode() -> void:
	print("\n--- [3] ホストの起動時にモードが入り、部屋の属性と違うモードへは切り替えられない ---")
	NetworkManager.matched_via_eos_lobby = true
	NetworkManager.eos_lobby_reverse_tag = true
	var world: Node = load("res://scenes/world.tscn").instantiate()
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	for i in 30:
		await get_tree().physics_frame
	var team: Node = GameManager.team
	_assert(team.enabled, "Reverse Tag の部屋のホストは起動時に Reverse Tag になる")
	team.set_enabled(false)
	_assert(team.enabled, "Reverse Tag の部屋では通常モードへ切り替えられない")

	GameManager.request_start_round()
	for i in 5:
		await get_tree().physics_frame
	_assert(GameManager.state == GameManager.State.PLAYING, "ラウンドが始まる")
	_assert(not GameManager.round_is_ranked, "EOSロビー経由でも Reverse Tag はレート対象外")
	GameManager._back_to_waiting()
	for i in 3:
		await get_tree().physics_frame

	# 通常(レーティング戦)の部屋
	NetworkManager.eos_lobby_reverse_tag = false
	team.set_enabled(false)
	_assert(not team.enabled, "通常の部屋の属性なら通常モードへ戻せる")
	team.set_enabled(true)
	_assert(not team.enabled, "通常の部屋では Reverse Tag へ切り替えられない")

	# 招待リンク/IP直結は従来どおり自由に切り替えられる
	NetworkManager.matched_via_eos_lobby = false
	team.set_enabled(true)
	_assert(team.enabled, "招待リンク/IP直結の部屋では Reverse Tag へ切り替えられる")
	team.set_enabled(false)
	_assert(not team.enabled, "招待リンク/IP直結の部屋では通常モードへ戻せる")


# --- 実セーブの保護（tests/save_guard.gd のヘッダを参照） ---
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
