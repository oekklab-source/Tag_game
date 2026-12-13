extends MeshInstance3D

## キャラの周りの役割色のオーラ。体の色は衣装しだいで役割の目印にならず、頭上の文字は小さいので足した。
## 色と出し分けは兄弟の RoleLabel をそのまま写す。「誰にいつ役割を見せるか」を2か所に書くと、
## 片方だけ直して逃げの位置が割れる、といった食い違いが起きるため
const SHADER := preload("res://scenes/role_aura.gdshader")

@onready var _label: Label3D = get_node("../RoleLabel")
var _material := ShaderMaterial.new()


func _ready() -> void:
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.75
	capsule.height = 2.3
	# スマホでも最大16体ぶん描くので、分割は粗くする（ぼやけた色なので角は見えない）
	capsule.radial_segments = 24
	capsule.rings = 6
	mesh = capsule
	position.y = 0.95
	_material.shader = SHADER
	material_override = _material
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	visible = false


func _process(_delta: float) -> void:
	visible = _label.visible
	if visible:
		_material.set_shader_parameter("aura_color", _label.modulate)
