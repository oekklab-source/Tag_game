shader_type spatial;
// 役割のオーラ。裏面だけを描くので、キャラの後ろに回った面が体の周りにはみ出して見える。
// 縁（面が視線と平行になる所）ほど透明にして、枠線ではなく、にじんだ色にする。
// 深度テストは効かせたままなので、壁の向こうのキャラのオーラは見えない
render_mode unshaded, cull_front, depth_draw_never, blend_mix, shadows_disabled;

uniform vec4 aura_color : source_color = vec4(1.0);
uniform float strength = 0.8;

void fragment() {
	ALBEDO = aura_color.rgb;
	ALPHA = pow(abs(dot(normalize(NORMAL), normalize(VIEW))), 2.0) * strength;
}
