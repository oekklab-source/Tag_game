extends Node

## 試合中の役割の帯（自分）とオーラ（ほかのキャラ）を検証する（KAN-109）。
## world.tscn をこのプロセスでホストとして起動し、CPU 相手にラウンドを回す。
##
##   pwsh tools/run_headless_test.ps1 res://tests/test_role_hud.tscn

const Hud := preload("res://scenes/hud.gd")

var passed_count := 0
var failed_count := 0
var _hud: Node


func _assert(condition: bool, msg: String) -> void:
	if condition:
		print("  [OK] %s" % msg)
		passed_count += 1
	else:
		printerr("  [FAIL] %s" % msg)
		failed_count += 1


func _ready() -> void:
	print("==================================================")
	print("【TEST】役割の帯とオーラ")
	print("==================================================")
	await get_tree().process_frame

	var world: Node = load("res://scenes/world.tscn").instantiate()
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	_hud = world.get_node("HUD")
	await _frames(30)

	print("\n--- [1] 待機中 ---")
	_assert(not _hud.top_band.visible and not _hud.bottom_band.visible, "待機中は帯が出ない")

	print("\n--- [2] 1人で開始（自分がにげ、CPU がおに） ---")
	await _start()
	_assert_band(Hud.BAND_RUNNER, "あなたは にげ　にげきれ！", "にげ")
	_assert_auras()
	await _stop()

	print("\n--- [3] 自分がおに（CPU がにげ） ---")
	# 直前のラウンドで立っていた場所に CPU の逃げ役が湧くと、開始と同時につかまって終わるので離れておく
	world.find_child("1", true, false).global_position += Vector3(30, 5, 30)
	await _frames(5)
	GameManager.debug_cpu_runner = true
	await _start()
	_assert_band(Hud.BAND_HUNTER, "あなたは おに　つかまえろ！", "おに")
	_assert_auras()
	await _stop()
	GameManager.debug_cpu_runner = false

	print("\n--- [4] Reverse Tag の入れかえと、ゆうれい ---")
	var team: Node = GameManager.team
	team.set_enabled(true)
	await _start()
	var mine: int = team.my_team()
	team.hunting_team = mine
	await _frames(5)
	_assert_band(Hud.BAND_HUNTER, "あなたは おに　つかまえろ！", "自分のチームがおに")
	team.hunting_team = 1 - mine
	await _frames(5)
	_assert_band(Hud.BAND_RUNNER, "あなたは にげ　にげきれ！", "入れかえ後はにげ")
	_assert_auras()
	team.ghosts["1"] = true
	await _frames(5)
	_assert_band(Hud.BAND_GHOST, "あなたは ゆうれい　バナナを当てて復活！", "つかまるとゆうれい")
	await _stop()

	_assert(not _hud.top_band.visible and not _hud.bottom_band.visible, "待機に戻ると帯が消える")
	team.set_enabled(false)

	print("==================================================")
	print("test_role_hud 結果: PASS=%d, FAIL=%d" % [passed_count, failed_count])
	print("==================================================")
	if failed_count == 0:
		print("=> test_role_hud: ALL PASSED")
	else:
		printerr("=> test_role_hud: SOME TESTS FAILED")
	get_tree().quit()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _start() -> void:
	GameManager.request_start_round()
	await _frames(10)
	_assert(GameManager.state == GameManager.State.PLAYING, "ラウンドが始まる")


func _stop() -> void:
	GameManager._back_to_waiting()
	await _frames(5)


func _assert_band(color: Color, text: String, label: String) -> void:
	_assert(_hud.top_band.visible and _hud.bottom_band.visible
		and _hud.top_band.color.is_equal_approx(color)
		and _hud.bottom_band.color.is_equal_approx(color), "%s: 帯がその色で出る" % label)
	_assert(_hud.role_text.text == tr(text), "%s: 帯の文 (%s)" % [label, _hud.role_text.text])


## 全キャラのオーラが、兄弟の RoleLabel と同じ出し分け・同じ色になっていること。
## 自分の分は出ない
func _assert_auras() -> void:
	var auras := get_tree().root.find_children("RoleAura", "MeshInstance3D", true, false)
	var shown := 0
	var mismatched: Array[String] = []
	for aura: MeshInstance3D in auras:
		var character := aura.get_parent()
		var role_label: Label3D = character.get_node("RoleLabel")
		if aura.visible != role_label.visible:
			mismatched.append(String(character.name))
		elif aura.visible:
			shown += 1
			var color: Color = aura.material_override.get_shader_parameter("aura_color")
			if not color.is_equal_approx(role_label.modulate):
				mismatched.append(String(character.name))
		if String(character.name) == "1":
			_assert(not aura.visible, "自分のオーラは出ない")
	_assert(mismatched.is_empty(), "オーラの表示と色が RoleLabel と一致する %s" % str(mismatched))
	_assert(shown > 0, "ほかのキャラにオーラが出る (%d)" % shown)


# --- 実セーブの保護（tests/save_guard.gd のヘッダを参照） ---
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
