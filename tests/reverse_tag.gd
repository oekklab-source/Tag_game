extends Node

## Reverse Tag（4対4・攻守入れ替え）の進行を検証する。
## test_phase1_rules.gd と同じく world.tscn をホストとして起動し、GameManager / TeamMode の
## 内部関数を直接呼ぶ（ホスト = peer 1 なので .rpc は手元でも実行される）。
##
##   pwsh tools/run_headless_test.ps1 res://tests/reverse_tag.tscn

var passed_count := 0
var failed_count := 0

var _team: Node


func _assert(condition: bool, msg: String) -> void:
	if condition:
		print("  [OK] %s" % msg)
		passed_count += 1
	else:
		printerr("  [FAIL] %s" % msg)
		failed_count += 1


func _ready() -> void:
	print("==================================================")
	print("【TEST】Reverse Tag（4対4・攻守入れ替え）")
	print("==================================================")
	await get_tree().process_frame

	var world: Node = load("res://scenes/world.tscn").instantiate()
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	for i in 30:
		await get_tree().physics_frame
	_team = GameManager.team

	await _test_start()
	await _test_touch_and_ghost()
	await _test_banana_revive(world)
	await _test_grace_overlap()
	await _test_ghost_banana_dropped()
	await _test_swap()
	await _test_slowdown()
	await _test_wipe()
	await _test_score_and_draw()
	await _test_leave(world)
	await _test_late_join()
	await _test_classic_unchanged()
	_test_result_copy()

	print("==================================================")
	print("reverse_tag 結果: PASS=%d, FAIL=%d" % [passed_count, failed_count])
	print("==================================================")
	if failed_count == 0:
		print("=> reverse_tag: ALL PASSED")
	else:
		printerr("=> reverse_tag: SOME TESTS FAILED")
	get_tree().quit()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


## 指定チームの、指定の状態のキャラを1体。人間（ホスト自身）は位置の権威が
## テスト側に無い操作を避けるため、できるだけ CPU を選ぶ
func _pick(team: int, hunter: bool, ghost := false) -> Node3D:
	var fallback: Node3D = null
	for n in _team.members(team):
		var nn := String(n.name)
		var ok: bool = (_team.is_ghost_name(nn) if ghost
			else (_team.is_hunter_name(nn) if hunter else _team.is_runner_name(nn)))
		if not ok:
			continue
		if nn.begins_with("CPU"):
			return n
		fallback = n
	return fallback


func _restart() -> void:
	if GameManager.state != GameManager.State.WAITING:
		GameManager._back_to_waiting()
	await _frames(3)
	GameManager.request_start_round()
	await _frames(5)


func _test_start() -> void:
	print("\n--- [1] ソロ開始で 4対4（人間1 + CPU7）になる ---")
	_team.set_enabled(true)
	_assert(_team.enabled, "ロビーでモードを切り替えられる")
	await _restart()
	_assert(GameManager.state == GameManager.State.PLAYING, "ラウンドが始まる")
	_assert(_team.team_of.size() == 8, "8人がチームに入る (%d)" % _team.team_of.size())
	_assert(_team.members(0).size() == 4 and _team.members(1).size() == 4, "4対4")
	_assert(_team.team_of.has("1"), "ホスト自身もチームに入る")
	var cpu_hunters := get_tree().get_nodes_in_group("cpu_hunters").size()
	var cpu_runners := get_tree().get_nodes_in_group("cpu_runners").size()
	_assert(cpu_hunters + cpu_runners == 7, "CPU は7体 (%d+%d)" % [cpu_hunters, cpu_runners])
	_assert(is_equal_approx(GameManager.time_left, _team.TURN_TIME), "時計は1ターンぶん")
	_assert(not GameManager.round_is_ranked, "レート対象外")
	var hunter := _pick(_team.hunting_team, true)
	_assert(hunter != null and GameManager.is_hunter_node(hunter), "鬼チームのキャラは鬼として扱われる")


func _test_touch_and_ghost() -> void:
	print("\n--- [2] タッチで幽霊になり、鬼チームに1点 ---")
	GameManager.head_start_left = 0.0
	var ht: int = _team.hunting_team
	var h := _pick(ht, true)
	var r := _pick(1 - ht, false)
	var r2: Node3D = null
	for n in _team.members(1 - ht):
		if n != r and _team.is_runner_name(String(n.name)):
			r2 = n
	GameManager.report_touch(h, r)
	_assert(_team.is_ghost_name(String(r.name)), "タッチされた逃げ役が幽霊になる")
	_assert(_team.score[ht] == 1, "鬼チームに1点")
	_assert(GameManager.state == GameManager.State.PLAYING, "全滅していないので続く")
	GameManager.report_touch(h, r)
	_assert(_team.score[ht] == 1, "幽霊にもう一度触れても点は増えない")
	GameManager.report_touch(r, r2)
	_assert(not _team.is_ghost_name(String(r2.name)), "幽霊は逃げ役を捕まえられない")
	for other in _team.members(ht):
		if other != h:
			GameManager.report_touch(h, other)
	_assert(_team.score[ht] == 1 and _team.ghosts.size() == 1, "鬼同士の接触は無視")
	_assert((r as PhysicsBody3D).get_collision_exceptions().has(h), "幽霊は他のキャラとぶつからない（衝突例外）")
	_assert((h as PhysicsBody3D).get_collision_exceptions().has(r), "衝突例外は双方向")
	_assert(GameManager.is_ghost(r), "GameManager.is_ghost が幽霊を返す")


func _test_banana_revive(world: Node) -> void:
	print("\n--- [3] 幽霊のバナナが敵の鬼に当たると復活 ---")
	var ht: int = _team.hunting_team
	var ghost := _pick(1 - ht, false, true)
	var gname := String(ghost.name)
	var teammate := _pick(1 - ht, false)
	_team.on_banana_hit(gname, teammate)
	_assert(_team.is_ghost_name(gname), "味方に当てても復活しない")
	# 実際にバナナを投げて当てる。鬼が動かないよう静止中にしておく
	GameManager.head_start_left = 100.0
	var h := _pick(ht, true)
	# 幽霊でないときに投げたバナナは、当たる前に投げ手が幽霊になっても復活に使えない（KAN-107）
	var tname := String(teammate.name)
	world.spawn_dropped_item(Player.Item.BANANA, h.global_position + Vector3(0, 1.0, 0), 0.0,
		Vector3(0, -2.0, 0), -1, tname)
	_team.ghosts[tname] = true
	await _frames(20)
	_assert(_team.is_ghost_name(tname), "幽霊になる前に投げたバナナでは復活しない")
	_team.ghosts.erase(tname)
	_assert(_team.score[ht] == 1, "復活の前は鬼チームに1点 (%d)" % _team.score[ht])
	world.spawn_dropped_item(Player.Item.BANANA, h.global_position + Vector3(0, 1.0, 0), 0.0,
		Vector3(0, -2.0, 0), -1, gname)
	await _frames(20)
	_assert(not _team.is_ghost_name(gname), "敵の鬼に当てた幽霊が復活する")
	_assert(_team.score[ht] == 0, "復活すると捕まえた1点が取り消される (%d)" % _team.score[ht])
	GameManager.head_start_left = 0.0
	GameManager.report_touch(h, ghost)
	_assert(not _team.is_ghost_name(gname), "復活直後は捕まらない（REVIVE_GRACE）")
	_assert(not (ghost as PhysicsBody3D).get_collision_exceptions().has(h), "復活すると衝突例外が外れる")


func _test_grace_overlap() -> void:
	print("\n--- [3b] 復活の無敵が切れた時に鬼と重なっていれば捕まる ---")
	GameManager.head_start_left = 0.0
	var ht: int = _team.hunting_team
	var h := _pick(ht, true)
	var r := _pick(1 - ht, false)
	var rname := String(r.name)
	var before: int = _team.score[ht]
	# どちらも CPU なので AI を止め、重なったまま動かないようにする
	h.set_physics_process(false)
	r.set_physics_process(false)
	_team._revive_grace[rname] = 0.1
	r.global_position = h.global_position + Vector3(0.3, 0, 0)
	await _frames(3)
	_assert(not _team.is_ghost_name(rname), "無敵の間は重なっても捕まらない")
	await _frames(12)
	_assert(_team.is_ghost_name(rname), "無敵が切れた時点の重なりで捕まる")
	_assert(_team.score[ht] == before + 1, "鬼チームに1点 (%d)" % _team.score[ht])
	h.set_physics_process(true)
	r.set_physics_process(true)


func _test_ghost_banana_dropped() -> void:
	print("\n--- [3c] 幽霊のバナナは幽霊でなくなったら手放す ---")
	var me: Node = _team._character("1")
	me.item = Player.Item.NONE
	_team._set_ghost("1", true, _team.score[0], _team.score[1])
	await _frames(3)
	_assert(me.item == Player.Item.BANANA, "幽霊はバナナを持つ")
	_team._set_ghost("1", false, _team.score[0], _team.score[1])
	await _frames(3)
	_assert(me.item == Player.Item.NONE, "幽霊でなくなるとそのバナナを手放す (%d)" % me.item)


func _test_swap() -> void:
	print("\n--- [4] 時間で入れ替え（役割反転・全員復活・CPU の差し替え・新しい鬼の静止） ---")
	var ht: int = _team.hunting_team
	_team._revive_grace.clear()
	_team.on_touch(_pick(ht, true), _pick(1 - ht, false))
	var ghosts_before: int = _team.ghosts.size()
	GameManager.head_start_left = 0.0
	GameManager.time_left = 0.02
	await _frames(6)
	_assert(ghosts_before > 0, "入れ替え前に幽霊がいる")
	_assert(_team.turn == 1, "ターンが進む")
	_assert(_team.hunting_team == 1 - ht, "鬼チームが入れ替わる")
	_assert(_team.ghosts.is_empty(), "幽霊は全員復活")
	_assert(GameManager.head_start_left > 0.0, "新しい鬼は静止する")
	_assert(is_equal_approx(GameManager.time_left, _team.TURN_TIME), "時計が1ターンぶんに戻る")
	var ok := true
	for c in get_tree().get_nodes_in_group("cpu_hunters"):
		if _team.team_of_name(String(c.name)) != _team.hunting_team:
			ok = false
	for c in get_tree().get_nodes_in_group("cpu_runners"):
		if _team.team_of_name(String(c.name)) == _team.hunting_team:
			ok = false
	_assert(ok, "CPU が新しい役のシーンに差し替わる")
	_assert(_team.members(0).size() == 4 and _team.members(1).size() == 4, "差し替え後も4対4")


## 減速は「今の鬼」だけに掛かり、入れ替えのたびに移る。何度入れ替えても重ならず、戻し忘れも無い
func _test_slowdown() -> void:
	print("\n--- [4b] 鬼の減速は入れ替えで交代する ---")
	var me: Node3D = _team._character("1")
	for i in 4:
		GameManager.head_start_left = 0.0
		var wrong: Array[String] = []
		for n in _team.members(0) + _team.members(1):
			var want := 0.95 if _team.team_of_name(String(n.name)) == _team.hunting_team else 1.0
			if not is_equal_approx(GameManager.speed_mult_of(n), want):
				wrong.append("%s=%.3f" % [n.name, GameManager.speed_mult_of(n)])
		_assert(wrong.is_empty(), "入れ替え%d回目: 鬼チームだけが95%% %s" % [i, ", ".join(wrong)])
		# 倍率だけでなく、実際に走る速さも変わること
		var hunting: bool = _team.is_hunter_name("1")
		var v := await _run_speed(me)
		var want_v := Player.BASE_SPEED * (0.95 if hunting else 1.0)
		_assert(absf(v - want_v) < 0.05, "人間が%sの間は %.2f m/s で走る (%.2f)" % [
			"鬼" if hunting else "逃げ", want_v, v])
		_team.turn = 0  # 4ターン目の終わりで決着させない
		_team._swap_now()
		await _frames(3)


## 開けた所を走らせて速さの中央値を返す。測っている間に誰も捕まらないよう、無敵を延ばしておく
func _run_speed(me: Node3D) -> float:
	for n in _team.team_of:
		_team._revive_grace[n] = 10.0
	me.teleport(WorldData.zone_point(0, 0.0, 12.0) + Vector3(0, 0.5, 0))
	Input.action_press("move_forward")
	await _frames(20)
	var speeds: Array[float] = []
	for i in 20:
		await get_tree().physics_frame
		speeds.append(Vector2(me.velocity.x, me.velocity.z).length())
	Input.action_release("move_forward")
	_team._revive_grace.clear()
	speeds.sort()
	return speeds[speeds.size() / 2]


func _test_wipe() -> void:
	print("\n--- [5] 逃げチームが全員幽霊になったら即決着 ---")
	GameManager.head_start_left = 0.0
	var ht: int = _team.hunting_team
	var h := _pick(ht, true)
	for r in _team.members(1 - ht):
		if GameManager.state == GameManager.State.PLAYING:
			GameManager.report_touch(h, r)
	_assert(GameManager.state == GameManager.State.RESULT, "結果画面へ")
	_assert(GameManager.result_reason == GameManager.EndReason.TEAM_WIPE, "決着は全滅")
	_assert(GameManager.result_runner_won == (ht == 0), "runner_won は「チームAの勝ち」")


func _test_score_and_draw() -> void:
	print("\n--- [6] 最終ターン終了は得点の多い方、同点は引き分け ---")
	await _restart()
	_team.turn = _team.TURNS - 1
	_team.score[0] = 3
	_team.score[1] = 1
	GameManager.head_start_left = 0.0
	GameManager.time_left = 0.02
	await _frames(6)
	_assert(GameManager.state == GameManager.State.RESULT, "最終ターンの終わりで結果へ")
	_assert(GameManager.result_reason == GameManager.EndReason.TEAM_SCORE, "決着は得点")
	_assert(GameManager.result_runner_won, "3対1でチームAの勝ち")
	await _restart()
	_team.turn = _team.TURNS - 1
	_team.score[0] = 2
	_team.score[1] = 2
	GameManager.head_start_left = 0.0
	GameManager.time_left = 0.02
	await _frames(6)
	_assert(GameManager.result_reason == GameManager.EndReason.TEAM_DRAW, "同点は引き分け")


func _test_leave(_world: Node) -> void:
	print("\n--- [7] 抜けた人の穴は同じチーム・同じ役の CPU が埋める ---")
	await _restart()
	var ht: int = _team.hunting_team
	_team.team_of["77"] = 1 - ht
	_team.ghosts["77"] = true
	var before: int = get_tree().get_nodes_in_group("cpu_runners").size()
	_team.on_peer_left(77, Vector3(0, 5, 0))
	await _frames(2)
	_assert(not _team.team_of.has("77"), "抜けた人はチームから外れる")
	_assert(get_tree().get_nodes_in_group("cpu_runners").size() == before + 1, "逃げ役の CPU が1体増える")
	var replaced := false
	for n in _team.ghosts:
		if String(n).begins_with("CPU") and _team.team_of_name(n) == 1 - ht:
			replaced = true
	_assert(replaced, "幽霊だった人の代わりは幽霊の CPU")


func _team_size(t: int) -> int:
	var c := 0
	for k in _team.team_of:
		if _team.team_of_name(String(k)) == t:
			c += 1
	return c


func _test_late_join() -> void:
	print("\n--- [7b] 途中参加は次の入れ替えで CPU と交代する（5対4にしない） ---")
	await _restart()
	GameManager.head_start_left = 0.0
	var host_team: int = _team.team_of_name("1")
	_team.on_peer_joined(88)
	_assert(_team.team_of_name("88") == 1 - host_team, "交代できる CPU が多いチーム（ホストのいない方）に入る")
	_assert(_team.is_ghost_name("88"), "ラウンド中は幽霊で待つ")
	# 復活できるかは敵の鬼に当てた時だけ問われるので、逃げ側に置いて確かめる
	var ht: int = _team.hunting_team
	_team.team_of["88"] = 1 - ht
	var before := [_team.score[0], _team.score[1]]
	_team.on_banana_hit("88", _pick(ht, true))
	_assert(_team.is_ghost_name("88"), "交代待ちの間は復活しない")
	_assert(_team.score[0] == before[0] and _team.score[1] == before[1], "点も変わらない")
	# 交代待ちのまま抜けたら、CPU で埋めない（まだ CPU と入れ替わっていない）
	_team.on_peer_joined(89)
	var cpus_before := get_tree().get_nodes_in_group("cpu_hunters").size() \
		+ get_tree().get_nodes_in_group("cpu_runners").size()
	_team.on_peer_left(89, Vector3(0, 5, 0))
	await _frames(2)
	var cpus_after := get_tree().get_nodes_in_group("cpu_hunters").size() \
		+ get_tree().get_nodes_in_group("cpu_runners").size()
	_assert(not _team.team_of.has("89") and cpus_after == cpus_before, "交代待ちが抜けても CPU は増えない")
	_assert(_team_size(1 - ht) == 5, "入れ替え前は待っている人のぶん5人 (%d)" % _team_size(1 - ht))
	GameManager.time_left = 0.02
	await _frames(6)
	_assert(_team.turn == 1, "入れ替わる")
	_assert(_team_size(0) == 4 and _team_size(1) == 4,
		"入れ替え後は4対4 (%d/%d)" % [_team_size(0), _team_size(1)])
	_assert(_team.team_of.has("88") and not _team.is_ghost_name("88"), "途中参加者は普通に参加する")
	_team.on_peer_left(88, Vector3(0, 5, 0))
	await _frames(2)
	_assert(_team_size(0) == 4 and _team_size(1) == 4, "その後に抜けたら CPU が埋める")


func _test_classic_unchanged() -> void:
	print("\n--- [8] 旧モードに戻すと従来どおり 1対3 ---")
	GameManager._back_to_waiting()
	await _frames(3)
	_team.set_enabled(false)
	GameManager.request_start_round()
	await _frames(5)
	_assert(GameManager.runner_id == 1, "ソロは自分が逃走者")
	_assert(get_tree().get_nodes_in_group("cpu_hunters").size() == GameManager.MAX_HUNTERS, "CPU 鬼が定員ぶん")
	_assert(_team.team_of.is_empty(), "チームの表は空")
	GameManager._back_to_waiting()


func _test_result_copy() -> void:
	print("
--- [9] 結果画面の文言（チーム戦） ---")
	var hud: GDScript = load("res://scenes/hud.gd")
	for reason in [GameManager.EndReason.TEAM_WIPE, GameManager.EndReason.TEAM_SCORE,
			GameManager.EndReason.TEAM_DRAW]:
		for won in [true, false]:
			var copy: PackedStringArray = hud.team_result_copy(won, reason)
			_assert(copy.size() == 2 and not copy[0].is_empty() and not copy[1].is_empty(),
				"理由%d・勝ち=%s の文言が空でない" % [reason, won])
	_assert(hud.team_result_copy(true, GameManager.EndReason.TEAM_SCORE)[0] 		!= hud.team_result_copy(false, GameManager.EndReason.TEAM_SCORE)[0], "勝ちと負けで見出しが違う")


# --- 実セーブの保護（tests/save_guard.gd のヘッダを参照） ---
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
