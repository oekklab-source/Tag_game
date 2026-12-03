extends Node

## スロープの横に立った CPU（逃走者と鬼）が、上のゾーンへ登れるかを全スロープで確認する
## （逃走者は KAN-108、鬼は KAN-111）。
##
##   pwsh tools/run_headless_test.ps1 res://tests/cpu_ramp.tscn
##
## ナビメッシュは低い段差（agent_max_climb）を登れるとみなすので、経路がスロープの横腹を通る。
## CPU の体はそこを登れず、横腹を押し続けたまま鬼に捕まっていた。cpu_escape がたまに落ちていた
## のはこれで、落ちなかった回も同じ場所で止まっていた（鬼がまだ来ていなかっただけ）。
## 行き先は固定し、足回り（CpuNavAssist.ramp_detour）だけを見る。
## 片方だけが止まる状態はソロモードの難しさを偏らせるので、必ず両方を見る

const TIME_LIMIT := 8.0
## 横腹のどこに立たせるか（足元からの距離の割合）
const ALONG: Array[float] = [0.2, 0.45, 0.8]
const SIDE_GAP := 0.5

var _fails := 0
var _world: Node = null
var _runner: Node3D = null
var _me: Node3D = null


func _ready() -> void:
	await get_tree().process_frame
	_world = load("res://scenes/world.tscn").instantiate()
	get_tree().root.add_child(_world)
	get_tree().current_scene = _world
	await _wait(1.5)
	GameManager.set_debug_cpu_runner(true)
	await _wait(0.5)
	GameManager.request_start_round()
	await _wait(0.5)
	_runner = GameManager.get_runner() as Node3D
	_me = GameManager._find_player(multiplayer.get_unique_id()) as Node3D
	if _runner == null or _me == null:
		_report("前提", false, "CPU逃走者か人間の鬼が見つからない")
	else:
		GameManager.head_start_left = 0.0  # 鬼は先行時間のあいだ動かない
		for kind in ["runner", "hunter"]:
			for along in ALONG:
				await _test_ramps(kind, along)
		await _test_chase_onto_ramp()
	print("=== cpu_ramp の結果: %s ===" % ["ALL OK" if _fails == 0 else "%d 件 FAIL" % _fails])
	get_tree().quit(_fails)


## 全スロープの左右に1体ずつ同時に立たせる。スロープ同士は離れているので干渉しない
## （同じ側に何体も置くと、互いに押し合って「登れない」のか「邪魔された」のか分からなくなる）
func _test_ramps(kind: String, along: float) -> void:
	var map: RID = _world.get_world_3d().navigation_map
	var probes := []
	for r in CpuNavAssist._ramps():
		for s in [-1.0, 1.0]:
			var p: Vector3 = r.foot + r.up * (r.run * along) \
				+ r.side * s * (WorldBuilder.RAMP_WIDTH * 0.5 + SIDE_GAP)
			var fit := NavigationServer3D.map_get_closest_point(map, p)
			if Vector2(fit.x - p.x, fit.z - p.z).length() > 1.0:
				continue  # 置き物に埋まる場所
			var goal: Vector3 = r.foot + r.up * (r.run + 5.0) + r.side * s * 3.0 \
				+ Vector3.UP * r.rise
			probes.append({"node": _spawn(kind, p + Vector3(0, 0.1, 0), goal), "ramp": r,
				"at": "%s(%+.0f)" % [r.name, s]})
	var total := probes.size()
	var left := TIME_LIMIT
	var slowest := 0.0
	while left > 0.0 and not probes.is_empty():
		await get_tree().physics_frame
		left -= 1.0 / Engine.physics_ticks_per_second
		# 本物の逃走者と人間の鬼は隅で静観させる（触れるとラウンドが終わる）
		_runner.teleport(WorldData.zone_point(0, -20.0, -20.0) + Vector3(0, 1, 0))
		_me.teleport(WorldData.zone_point(8, 20.0, 20.0) + Vector3(0, 1, 0))
		for p in probes.duplicate():
			var c: Node3D = p.node
			var d: Vector3 = c.global_position - p.ramp.foot
			if d.dot(p.ramp.up) > p.ramp.run - 0.5 and d.y > p.ramp.rise - 0.6:
				slowest = TIME_LIMIT - left
				probes.erase(p)
				c.queue_free()
	var stuck: Array[String] = []
	for p in probes:
		stuck.append("%s@%s" % [p.at, p.node.global_position.snappedf(0.1)])
		p.node.queue_free()
	_report("%sがスロープの横（足元から%.0f%%）から登る（%d体・最長%.1f秒）" % [
		"逃走者" if kind == "runner" else "鬼", along * 100.0, total, slowest],
		total > 0 and stuck.is_empty(),
		"%d体が%.0f秒で登れない %s" % [stuck.size(), TIME_LIMIT, ", ".join(stuck)])
	await get_tree().physics_frame


## スロープの上で立ち止まった逃走者へ、横にいる鬼が回り込んで届くか。
## 目の前の相手へ真っすぐ走る・飛びかかる判断は経路を見ないので、上の確認とは別に要る
## （高い横腹へダイブし続け、スロープの上が安全地帯になっていた）
func _test_chase_onto_ramp() -> void:
	GameManager._clear_cpu_hunters()
	var stuck: Array[String] = []
	var slowest := 0.0
	var side := 1.0
	for r in CpuNavAssist._ramps():
		side = -side
		var at: Vector3 = r.foot + r.up * (r.run * 0.5)
		var stand: Vector3 = at + Vector3.UP * (r.rise * 0.5 + 0.1)
		var from: Vector3 = at + r.side * side * (WorldBuilder.RAMP_WIDTH * 0.5 + 2.0) + Vector3.UP * 0.1
		var c: Node3D = load("res://scenes/cpu_hunter.tscn").instantiate()
		c.name = "CPUChaser%s" % r.name
		c.position = from
		c.sync_position = from
		c.rotation.y = atan2(from.x - stand.x, from.z - stand.z)  # 相手を見ている状態から始める
		_world.players.add_child(c)
		var left := TIME_LIMIT
		# 触れるとラウンドが終わるので、スロープに乗って目の前まで来たら届いたとみなす
		while left > 0.0:
			await get_tree().physics_frame
			left -= 1.0 / Engine.physics_ticks_per_second
			_runner.global_position = stand
			_runner.velocity = Vector3.ZERO
			_me.teleport(WorldData.zone_point(8, 20.0, 20.0) + Vector3(0, 1, 0))
			var d: Vector3 = c.global_position - stand
			if absf(d.y) < 1.2 and Vector2(d.x, d.z).length() < 3.0:
				break
		if left <= 0.0:
			stuck.append("%s(%+.0f)@%s" % [r.name, side, c.global_position.snappedf(0.1)])
		slowest = maxf(slowest, TIME_LIMIT - left)
		c.remove_from_group("cpu_hunters")
		c.queue_free()
	_report("スロープの上で立ち止まった逃走者に鬼が届く（最長%.1f秒）" % slowest, stuck.is_empty(),
		"届かない %s" % ", ".join(stuck))


## 行き先の選び方だけを固定した CPU を出す
func _spawn(kind: String, pos: Vector3, goal: Vector3) -> Node3D:
	var c: Node3D = load("res://scenes/cpu_%s.tscn" % kind).instantiate()
	c.set_script(_fixed_goal_script(kind))
	c.fixed_goal = goal
	c.name = "CPUProbe%d" % Time.get_ticks_usec()
	c.position = pos
	c.sync_position = pos
	_world.players.add_child(c)
	# 鬼の分担（GameManager.squad）や逃走者探しに、この見本を数えさせない
	c.remove_from_group("cpu_%ss" % kind)
	return c


var _scripts := {}


func _fixed_goal_script(kind: String) -> GDScript:
	if not _scripts.has(kind):
		var args := "_delta: float" if kind == "runner" else "_runner: Node3D, _delta: float"
		var gd := GDScript.new()
		gd.source_code = "extends \"res://scenes/cpu_%s.gd\"\n" % kind \
			+ "var fixed_goal := Vector3.ZERO\n" \
			+ "func _update_goal(%s) -> void:\n\t_goal = fixed_goal\n" % args
		gd.reload()
		_scripts[kind] = gd
	return _scripts[kind]


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec).timeout


func _report(what: String, ok: bool, why: String) -> void:
	if not ok:
		_fails += 1
	print("  %s  %s" % [what, "OK" if ok else "FAIL（%s）" % why])


# --- 実セーブの保護（tests/save_guard.gd のヘッダを参照） ---
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
