class_name CpuNavAssist
extends RefCounted

## CPU がナビリンク任せでギミック入口に引っかからないよう、
## 滑り台やジャンプボードへ明示的に誘導する。

const SLIDE_APPROACH_INSET := 3.0
const SLIDE_DIRECT_RADIUS := 6.0
const SLIDE_ENTRY_CAPTURE_RADIUS := 9.0
const SPRING_DIRECT_RADIUS := 2.2
const SPRING_CAPTURE_RADIUS := 8.0
const SPRING_AIRBORNE_HEIGHT := 2.0
## ダッシュパネルへ寄り道する条件。ナビ目標は差し替えず、進む向きに
## 上乗せするだけにする（目標を書き換えると経路探索が壊れる）
const BOOST_SEEK_RANGE := 12.0
const BOOST_SEEK_DOT := 0.64      # パネルの居場所と目的地方向の一致（約50°）
const BOOST_SEEK_WEIGHT := 1.2
## ？ブロックへ寄り道する条件。ダッシュパネル（BOOST_SEEK_*）と同じ形で、
## 「進路のついで」の範囲でしか曲げない。逃走者が手ぶらのときだけ使う
const ITEM_SEEK_RANGE := 16.0
const ITEM_SEEK_DOT := 0.35       # 進行方向とのなす角（約70°）以内の箱だけ
const ITEM_SEEK_WEIGHT := 1.0
## スロープの横腹を越えられる高さ。半径 0.35 のカプセルが登れるのは 0.1m ほど
const RAMP_STEP := 0.1
const RAMP_LOOKAHEAD := 4         # 経路の何点先までに横腹を通るかを見るか
const RAMP_SIDE_RANGE := 3.0      # スロープの縁からこの距離まで近づいたら回り込みを始める
const RAMP_FOOT_AHEAD := 0.8      # 足元の何m手前を回るか
const BUMPER_AVOID_LOOKAHEAD := 7.0
const BUMPER_AVOID_RADIUS := 4.5
const BUMPER_AVOID_WEIGHT := 1.5


static func slide_assist(pos: Vector3, final_goal: Vector3) -> Dictionary:
	var spring := _spring_assist(pos, final_goal)
	if spring["active"]:
		return spring

	var from_zone := WorldData.zone_index(pos)
	var to_zone := WorldData.zone_index(final_goal)
	for e in WorldData.SLIDES:
		if e[1] != to_zone:
			continue
		var pts := _slide_path(e)
		var entry: Vector3 = pts[0]
		var exit: Vector3 = pts[2]
		var high_enough := pos.y > WorldData.ZONE_GROUND[e[1]] + 1.0
		var near_entry := _xz_dist(pos, entry) <= SLIDE_ENTRY_CAPTURE_RADIUS
		if e[0] != from_zone and not (high_enough and near_entry):
			continue
		var inward := entry - pts[1]
		inward.y = 0.0
		inward = inward.normalized() if inward.length() > 0.01 else Vector3.ZERO
		var approach := entry + inward * SLIDE_APPROACH_INSET
		if _xz_dist(pos, entry) <= SLIDE_DIRECT_RADIUS:
			return {"active": true, "target": exit, "direct": true}
		return {"active": true, "target": approach, "direct": false}
	return {"active": false, "target": final_goal, "direct": false}


static func _spring_assist(pos: Vector3, final_goal: Vector3) -> Dictionary:
	var from_zone := WorldData.zone_index(pos)
	var to_zone := WorldData.zone_index(final_goal)
	for e in WorldData.SPRING_PADS:
		if e[3] != to_zone:
			continue
		var source_zone: int = e[0]
		var pad := WorldData.zone_point(source_zone, e[1], e[2])
		var pad_dist := _xz_dist(pos, pad)
		var source_ground: float = WorldData.ZONE_GROUND[source_zone]
		var target_ground: float = WorldData.ZONE_GROUND[to_zone]
		var launched := from_zone == source_zone \
			and pos.y > source_ground + SPRING_AIRBORNE_HEIGHT \
			and pos.y < target_ground + SPRING_AIRBORNE_HEIGHT
		if launched:
			return {"active": true, "target": final_goal, "direct": true}
		if from_zone != source_zone and not (pad_dist <= SPRING_CAPTURE_RADIUS and pos.y < target_ground):
			continue
		if pad_dist <= SPRING_DIRECT_RADIUS:
			return {"active": true, "target": pad, "direct": true}
		return {"active": true, "target": pad, "direct": false}
	return {"active": false, "target": final_goal, "direct": false}

static func _slide_path(e: Array) -> Array[Vector3]:
	var hi: int = e[0]
	var lo: int = e[1]
	var offset: float = e[2]
	var along_x := WorldData.ZONE_COL[hi] != WorldData.ZONE_COL[lo]
	var ai := _low_side_index(hi, along_x)
	var bi := _low_side_index(lo, along_x)
	var boundary := -WorldData.BAND if mini(ai, bi) == 0 else WorldData.BAND
	var dir := 1.0 if bi > ai else -1.0
	var start := boundary + dir * WorldBuilder.SEAM_OVERLAP
	var ya: float = WorldData.ZONE_GROUND[hi]
	var yb: float = WorldData.ZONE_GROUND[lo]
	var run := maxf(WorldBuilder.SLIDE_MIN_RUN, absf(ya - yb) * WorldBuilder.SLIDE_RUN_PER_RISE)
	var perp_center: float = WorldData.AXIS_CENTER[
		WorldData.ZONE_ROW[hi] if along_x else WorldData.ZONE_COL[hi]]
	var perp := perp_center + offset
	return [
		_slide_point(along_x, start, perp, ya),
		_slide_point(along_x, start + dir * run, perp, yb),
		_slide_point(along_x, start + dir * (run + WorldBuilder.SLIDE_EXIT_RUN), perp, yb),
	]


static func _slide_point(along_x: bool, along: float, across: float, y: float) -> Vector3:
	return Vector3(along, y, across) if along_x else Vector3(across, y, along)


static func _low_side_index(zone: int, along_x: bool) -> int:
	return WorldData.ZONE_COL[zone] if along_x else WorldData.ZONE_ROW[zone]


static func _xz_dist(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


## 目的地の方にあるダッシュパネルが進路の近くにあれば、そこを踏みに寄る。
## パネルはどの向きから乗っても進行方向へ蹴ってくれるので、
## **見るのはパネルの居場所だけでよい**（向きは条件に入らない）。
## シーンではなく WorldData.BOOST_PANELS を直接見る（静的データなので
## ツリー探索が要らず、毎フレーム呼んでも安い）
static func boost_assist(pos: Vector3, dir: Vector3, goal: Vector3) -> Vector3:
	dir.y = 0.0
	if dir.length_squared() < 0.01:
		return dir
	var forward := dir.normalized()
	var to_goal := goal - pos
	to_goal.y = 0.0
	if to_goal.length_squared() < 1.0:
		return forward
	var goal_dir := to_goal.normalized()
	var steer := forward
	for e in WorldData.BOOST_PANELS:
		var pad := WorldData.zone_point(e[0], e[1], e[2])
		var to_pad := pad - pos
		to_pad.y = 0.0
		var pad_dist := to_pad.length()
		if pad_dist > BOOST_SEEK_RANGE or pad_dist < 0.5:
			continue
		if to_pad.normalized().dot(forward) <= 0.0:
			continue  # 後ろのパネルのために引き返さない
		if to_pad.normalized().dot(goal_dir) < BOOST_SEEK_DOT:
			continue  # 目的地と違う方向にあるパネルは寄るだけ損
		var pull := (1.0 - pad_dist / BOOST_SEEK_RANGE) * BOOST_SEEK_WEIGHT
		steer += to_pad.normalized() * pull
	return steer.normalized() if steer.length_squared() > 0.01 else forward


## 経路がスロープの横腹を通るなら、代わりに向かう点（足元の角）を返す。通らなければ Vector3.INF。
## ナビメッシュは agent_max_climb(0.3m) までの段差を登れるとみなし、最短経路として
## 足元寄りの横腹のうちいちばん奥（＝いちばん高い所）を通る。CPU の体はそこを登れず、
## 押し続けたまま鬼に捕まっていた（KAN-108）。
## 次の1点だけでなく先まで見るのは、横腹の手前の点が「床の上」にあり、そこへ着くたびに
## 引き返すのを繰り返すため。経路の途中に横腹があるうちは、足元を回りきるまで続ける。
## step は、この高さまでの横腹なら越えられるとみなす値（歩きなら RAMP_STEP）
static func ramp_detour(pos: Vector3, path: PackedVector3Array, index: int,
		step := RAMP_STEP) -> Vector3:
	for r in _ramps():
		var rel: Vector3 = pos - r.foot
		var along: float = rel.dot(r.up)
		var across: float = rel.dot(r.side)
		var half := WorldBuilder.RAMP_WIDTH * 0.5
		if rel.y > 0.6 or along > r.run or along < -RAMP_FOOT_AHEAD * 2.0 \
				or absf(across) < half or absf(across) > half + RAMP_SIDE_RANGE:
			continue
		if not _enters_ramp_side(r, along, across, path, index, step):
			continue
		var s := signf(across)
		# まず縁の外を足元の手前まで下り、そこから内側へ入る（斜めに入ると横腹に当たる）
		var lane := half + 0.6 if along > -RAMP_FOOT_AHEAD * 0.5 else half - 1.0
		return r.foot - r.up * RAMP_FOOT_AHEAD + r.side * s * lane
	return Vector3.INF


## 経路が最初に縁を越えて内側へ入る所が、登れない高さの横腹か
static func _enters_ramp_side(r: Dictionary, along: float, across: float,
		path: PackedVector3Array, index: int, step: float) -> bool:
	var half := WorldBuilder.RAMP_WIDTH * 0.5
	for i in range(index, mini(index + RAMP_LOOKAHEAD, path.size())):
		var rel: Vector3 = path[i] - r.foot
		var a: float = rel.dot(r.up)
		var c: float = rel.dot(r.side)
		if absf(c) < half:
			var t := (absf(across) - half) / maxf(absf(across) - absf(c), 0.001)
			var at := lerpf(along, a, t)
			return at < r.run and at * r.rise / r.run > step
		along = a
		across = c
	return false


static var _ramp_table: Array[Dictionary] = []


## 実際に架かっているスロープ。world_builder.gd の _ramp と同じ式で、
## foot = 低い側の足元の中央 / up = 登る向き / side = 横向き / run = 水平の長さ / rise = 高低差
static func _ramps() -> Array[Dictionary]:
	if not _ramp_table.is_empty():
		return _ramp_table
	for along_x in [true, false]:
		for pair in (WorldData.RAMP_PAIRS_X if along_x else WorldData.RAMP_PAIRS_Z):
			var ya: float = WorldData.ZONE_GROUND[pair[0]]
			var yb: float = WorldData.ZONE_GROUND[pair[1]]
			var rise := absf(yb - ya)
			if rise < 0.05 or WorldBuilder._has_slide(pair[0], pair[1]):
				continue
			var run := maxf(WorldBuilder.RAMP_MIN_RUN, rise * WorldBuilder.RAMP_RUN_PER_RISE)
			var dir := -1.0 if ya < yb else 1.0
			var edge := WorldData.BAND * (-1.0 if _low_side_index(pair[0], along_x) == 0 else 1.0)
			var start := edge + dir * WorldBuilder.SEAM_OVERLAP
			var across: float = WorldData.AXIS_CENTER[
				WorldData.ZONE_ROW[pair[0]] if along_x else WorldData.ZONE_COL[pair[0]]]
			var axis := Vector3.RIGHT if along_x else Vector3.BACK
			var side := Vector3.BACK if along_x else Vector3.RIGHT
			_ramp_table.append({
				"name": "%d-%d" % [pair[0], pair[1]],
				"foot": axis * (start + dir * run) + side * across + Vector3.UP * minf(ya, yb),
				"up": axis * -dir, "side": side, "run": run, "rise": rise})
	return _ramp_table


static func avoid_bumpers(pos: Vector3, dir: Vector3, tree: SceneTree) -> Vector3:
	dir.y = 0.0
	if tree == null or dir.length_squared() < 0.01:
		return dir
	var forward := dir.normalized()
	var steer := forward
	for n in tree.get_nodes_in_group("cpu_bumpers"):
		var bumper := n as Node3D
		if bumper == null:
			continue
		var to_bumper := bumper.global_position - pos
		to_bumper.y = 0.0
		var ahead := to_bumper.dot(forward)
		if ahead <= 0.0 or ahead > BUMPER_AVOID_LOOKAHEAD:
			continue
		var side_vec := to_bumper - forward * ahead
		var side_dist := side_vec.length()
		if side_dist > BUMPER_AVOID_RADIUS:
			continue
		var away := -side_vec.normalized() if side_dist > 0.05 else Vector3(-forward.z, 0.0, forward.x)
		var strength := (1.0 - side_dist / BUMPER_AVOID_RADIUS) \
			* (1.0 - ahead / BUMPER_AVOID_LOOKAHEAD) * BUMPER_AVOID_WEIGHT
		steer += away * strength
	return steer.normalized() if steer.length_squared() > 0.01 else forward


## 進路の近くにある？ブロックへ寄り道する。boost_assist と同じく**ナビ目標は
## 差し替えず、進む向きに上乗せするだけ**にする（目標を書き換えると経路探索が壊れる）。
##
## シーンではなく WorldData.QUESTION_BLOCKS を直接見る。取られている間（12秒）は
## そこに箱が無いが、寄り道は元々「進路のついで」の範囲しか曲げないので損は小さい。
## 呼ぶ側の責任で「安全な時（ROAM）かつ手ぶら」に限ること
static func item_assist(pos: Vector3, dir: Vector3, goal: Vector3) -> Vector3:
	dir.y = 0.0
	if dir.length_squared() < 0.01:
		return dir
	var forward := dir.normalized()
	var to_goal := goal - pos
	to_goal.y = 0.0
	if to_goal.length_squared() < 1.0:
		return forward
	var steer := forward
	for e in WorldData.QUESTION_BLOCKS:
		var box := WorldData.zone_point(e[0], e[1], e[2])
		var to_box := box - pos
		to_box.y = 0.0
		var box_dist := to_box.length()
		if box_dist > ITEM_SEEK_RANGE or box_dist < 0.5:
			continue
		if to_box.normalized().dot(forward) < ITEM_SEEK_DOT:
			continue  # 後ろや真横の箱のために引き返さない
		steer += to_box.normalized() * ((1.0 - box_dist / ITEM_SEEK_RANGE) * ITEM_SEEK_WEIGHT)
	return steer.normalized() if steer.length_squared() > 0.01 else forward
