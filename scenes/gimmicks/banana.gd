extends Area3D

## バナナ。踏んだキャラが一定時間転倒して操作不能になる。
##
## 被弾はサーバが決めて RPC で配信する（？ブロックと同じ形）。
## 効果の適用は被害者の権威ピアだけが行い、削除はサーバが行って
## MultiplayerSpawner に全ピアへ伝えさせる。

const STUN := 1.5
const LIFETIME := 30.0  # 拾われないまま残り続けないように自然消滅させる
const FLOOR_MASK := 9   # World(1) + Platform(8)。床・滑り台・置き壁に着地する
const FLOOR_PROBE := 0.08
const THROW_GRAVITY := 14.65  # 水平8.55m/s・上向き12.11m/sで約16m・最高点約6m

var _used := false
var _landed := false
var launch_velocity := Vector3.ZERO
var thrower_peer_id := -1
## 投げ手のノード名。サーバーだけが持つ（world.gd の spawn_dropped_item が入れる）。
## CPU は peer_id を持たないので、Reverse Tag の幽霊 CPU の投げたバナナも見分けられるよう名前で持つ
var thrower_name := ""
## 投げた時点で投げ手が Reverse Tag の幽霊だったか。サーバーだけが持つ（spawn_dropped_item が入れる）。
## 当たった時点の状態だけで見ると、鬼だったターンに投げて残っていたバナナ（最長 LIFETIME 秒）でも、
## 入れ替え後に投げ手が捕まって幽霊になっていれば復活できてしまう（KAN-107）
var thrown_by_ghost := false
var _velocity := Vector3.ZERO
var _support: Node3D = null
var _support_local_position := Vector3.ZERO
var _tracking_support := false


func _ready() -> void:
	_velocity = launch_velocity
	body_entered.connect(_on_body_entered)
	if multiplayer.is_server():
		await get_tree().create_timer(LIFETIME).timeout
		if is_inside_tree() and not _used:
			queue_free()


func _process(delta: float) -> void:
	rotate_y(delta * 2.0)  # 目印になるよう回しておく


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or _used:
		return
	if _landed:
		_update_support_position()
		return
	var gravity := THROW_GRAVITY if _thrown() \
		else float(ProjectSettings.get_setting("physics/3d/default_gravity"))
	_velocity.y -= gravity * delta
	var next := global_position + _velocity * delta
	var q := PhysicsRayQueryParameters3D.create(
		global_position + Vector3(0.0, FLOOR_PROBE, 0.0),
		next - Vector3(0.0, FLOOR_PROBE, 0.0),
		FLOOR_MASK)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		global_position = next
	elif hit.normal.y < 0.55:
		# 壁へ当たったら貫通させず、水平速度を失ってその場から落下する。
		global_position = hit.position + hit.normal * FLOOR_PROBE
		_velocity.x = 0.0
		_velocity.z = 0.0
	else:
		global_position = hit.position
		_velocity = Vector3.ZERO
		_landed = true
		_remember_support(hit.get("collider") as Node3D)


func _remember_support(collider: Node3D) -> void:
	# 通常床では更新不要。動く床と、消滅する置き壁だけを追跡する。
	if collider == null or not (collider is AnimatableBody3D \
			or collider.is_in_group("placed_blocks")):
		_support = null
		_tracking_support = false
		return
	_support = collider
	_support_local_position = collider.to_local(global_position)
	_tracking_support = true


func _update_support_position() -> void:
	if not _tracking_support:
		return
	if not is_instance_valid(_support):
		_support = null
		_tracking_support = false
		_landed = false
		_velocity = Vector3.ZERO
		return
	global_position = _support.to_global(_support_local_position)


func _on_body_entered(body: Node3D) -> void:
	if not multiplayer.is_server() or _used:
		return
	if not body.has_method("apply_stun"):
		return
	# 幽霊はバナナを踏まない（すり抜ける存在なので、拾って消してしまうと邪魔になる）
	if GameManager.is_ghost(body):
		return
	if not _landed and _thrown() and String(body.name) == thrower_name:
		return
	_used = true
	if thrown_by_ghost:
		GameManager.team.on_banana_hit(thrower_name, body)
	_hit.rpc(body.get_path())


## ノード名はピア間で一致する（プレイヤー=peer_id / CPU=CPUn）ため NodePath で被害者を指せる
@rpc("authority", "call_local", "reliable")
func _hit(victim: NodePath) -> void:
	_used = true
	visible = false
	var b := get_node_or_null(victim)
	if b and b.has_method("apply_stun") and b.is_multiplayer_authority():
		b.apply_stun(STUN)
	if multiplayer.is_server():
		# サーバが消せば MultiplayerSpawner が全ピアの複製も消す
		queue_free.call_deferred()


func _thrown() -> bool:
	return thrower_peer_id >= 0 or not thrower_name.is_empty()
