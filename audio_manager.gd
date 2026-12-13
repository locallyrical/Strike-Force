extends Node
## Audio system (autoload "AudioManager").
## All sounds are synthesised procedurally at startup, so the project ships
## with zero copyrighted audio and a tiny APK. Creates Music and SFX buses so
## master / music / effects volume can be adjusted independently.
## Uses pooled AudioStreamPlayer / AudioStreamPlayer3D nodes (no per-shot
## allocations).

const RATE := 22050
const POOL_2D := 8
const POOL_3D := 16

var sounds := {}            # name -> AudioStreamWAV
var _pool_2d: Array[AudioStreamPlayer] = []
var _pool_3d: Array[AudioStreamPlayer3D] = []
var _i2d := 0
var _i3d := 0
var _music: AudioStreamPlayer
var _ambience: AudioStreamPlayer
var _music_ready := false
var _want_music := false
var _want_ambience := false
var _rng := RandomNumberGenerator.new()
var _grng := RandomNumberGenerator.new()   # used only by the synthesis thread
var _build := {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_rng.randomize()
	_grng.seed = 1337
	_create_buses()
	GameState.apply_settings()
	for i in POOL_2D:
		var p := AudioStreamPlayer.new()
		p.bus = "SFX"
		add_child(p)
		_pool_2d.append(p)
	for i in POOL_3D:
		var p3 := AudioStreamPlayer3D.new()
		p3.bus = "SFX"
		p3.unit_size = 8.0
		p3.max_distance = 90.0
		p3.attenuation_filter_cutoff_hz = 6000.0
		add_child(p3)
		_pool_3d.append(p3)
	_music = AudioStreamPlayer.new()
	_music.bus = "Music"
	add_child(_music)
	_ambience = AudioStreamPlayer.new()
	_ambience.bus = "SFX"
	_ambience.volume_db = -14.0
	add_child(_ambience)
	# ALL synthesis runs on a worker thread after the first frame, so the
	# menu appears immediately. Sounds simply start working once ready.
	await get_tree().process_frame
	WorkerThreadPool.add_task(_generate_loops_threaded)


func _create_buses() -> void:
	for bus_name in ["Music", "SFX"]:
		if AudioServer.get_bus_index(bus_name) == -1:
			AudioServer.add_bus()
			var idx := AudioServer.bus_count - 1
			AudioServer.set_bus_name(idx, bus_name)
			AudioServer.set_bus_send(idx, "Master")


# ------------------------------------------------------------------ playback
func play_2d(sound_name: String, volume_db := 0.0, pitch := 1.0) -> void:
	if not sounds.has(sound_name):
		return
	var p := _pool_2d[_i2d]
	_i2d = (_i2d + 1) % POOL_2D
	p.stream = sounds[sound_name]
	p.volume_db = volume_db
	p.pitch_scale = pitch
	p.play()


func play_3d(sound_name: String, pos: Vector3, volume_db := 0.0, pitch := 1.0) -> void:
	if not sounds.has(sound_name):
		return
	var p := _pool_3d[_i3d]
	_i3d = (_i3d + 1) % POOL_3D
	p.stream = sounds[sound_name]
	p.global_position = pos
	p.volume_db = volume_db
	p.pitch_scale = pitch * _rng.randf_range(0.95, 1.05)
	p.play()


func play_ui() -> void:
	play_2d("ui_click", -6.0)


func play_music() -> void:
	_want_music = true
	if _music_ready and not _music.playing:
		_music.play()


func stop_music() -> void:
	_want_music = false
	_music.stop()


func play_ambience() -> void:
	_want_ambience = true
	if _music_ready and not _ambience.playing:
		_ambience.play()


func stop_ambience() -> void:
	_want_ambience = false
	_ambience.stop()


# ----------------------------------------------------------------- synthesis
func _to_wav(samples: PackedFloat32Array, loop := false) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	for i in samples.size():
		bytes.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = bytes
	if loop:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = samples.size()
	return w


func _gunshot(length: float, decay: float, boom_hz: float, boom_amt: float, tone: float, tail: float) -> PackedFloat32Array:
	## Noise burst + low "boom" + slight reverb tail. `tone` = lowpass amount (0..1).
	var n := int(length * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var lp := 0.0
	var a := clampf(tone, 0.05, 1.0)
	for i in n:
		var t := float(i) / RATE
		var noise := _grng.randf_range(-1.0, 1.0)
		lp += (noise - lp) * a
		var env := exp(-t * decay)
		var tail_env := exp(-t * decay * 0.25) * tail
		var boom := sin(TAU * boom_hz * t * (1.0 - t * 0.6)) * exp(-t * decay * 0.7) * boom_amt
		var crack := noise * exp(-t * 140.0) * 0.6
		out[i] = (lp * (env + tail_env) + boom + crack) * 0.9
	return out


func _click(freq: float, length: float, noise_amt: float) -> PackedFloat32Array:
	var n := int(length * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := exp(-t * 60.0)
		out[i] = (sin(TAU * freq * t) * 0.5 + _grng.randf_range(-1.0, 1.0) * noise_amt) * env * 0.8
	return out


func _concat(a: PackedFloat32Array, gap: float, b: PackedFloat32Array) -> PackedFloat32Array:
	var out := a.duplicate()
	var silence := PackedFloat32Array()
	silence.resize(int(gap * RATE))
	out.append_array(silence)
	out.append_array(b)
	return out


func _tone(freq: float, length: float, decay: float, shape := 0) -> PackedFloat32Array:
	var n := int(length * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var ph := fmod(freq * t, 1.0)
		var v := sin(TAU * ph) if shape == 0 else (1.0 if ph < 0.5 else -1.0) * 0.4
		out[i] = v * exp(-t * decay) * 0.6
	return out


func _generate_sfx() -> void:
	_build["rifle"] = _to_wav(_gunshot(0.45, 16.0, 95.0, 0.55, 0.55, 0.25))
	_build["smg"] = _to_wav(_gunshot(0.30, 24.0, 120.0, 0.4, 0.65, 0.2))
	_build["pistol"] = _to_wav(_gunshot(0.30, 26.0, 140.0, 0.4, 0.7, 0.18))
	_build["sniper"] = _to_wav(_gunshot(1.1, 7.0, 60.0, 0.85, 0.45, 0.45))
	_build["shotgun"] = _to_wav(_gunshot(0.7, 10.0, 70.0, 0.8, 0.4, 0.35))
	_build["enemy_fire"] = _to_wav(_gunshot(0.4, 14.0, 90.0, 0.4, 0.25, 0.3))
	_build["reload"] = _to_wav(_concat(_click(1800.0, 0.06, 0.6), 0.35, _click(2400.0, 0.08, 0.5)))
	_build["empty"] = _to_wav(_click(3000.0, 0.04, 0.3))
	_build["switch"] = _to_wav(_click(1200.0, 0.08, 0.7))
	_build["hit"] = _to_wav(_tone(1900.0, 0.06, 50.0))
	_build["headshot"] = _to_wav(_tone(2700.0, 0.16, 22.0))
	_build["ui_click"] = _to_wav(_tone(880.0, 0.07, 55.0))
	_build["pickup"] = _to_wav(_concat(_tone(660.0, 0.07, 30.0), 0.0, _tone(990.0, 0.1, 25.0)))
	_build["alert"] = _to_wav(_concat(_tone(700.0, 0.08, 10.0, 1), 0.03, _tone(520.0, 0.12, 10.0, 1)))
	# Footstep: very short low-passed thud.
	_build["footstep"] = _to_wav(_gunshot(0.12, 38.0, 70.0, 0.25, 0.12, 0.0))
	# Enemy pain grunt: falling buzzy tone.
	var grunt := PackedFloat32Array()
	var gn := int(0.28 * RATE)
	grunt.resize(gn)
	var lp := 0.0
	for i in gn:
		var t := float(i) / RATE
		var f := 140.0 - t * 160.0
		var saw := fmod(f * t, 1.0) * 2.0 - 1.0
		lp += (saw - lp) * 0.15
		grunt[i] = lp * sin(PI * t / 0.28) * 0.8
	_build["grunt"] = _to_wav(grunt)
	# Explosion: long rumbling low-passed noise.
	var ex := PackedFloat32Array()
	var en := int(1.8 * RATE)
	ex.resize(en)
	var l1 := 0.0
	var l2 := 0.0
	for i in en:
		var t := float(i) / RATE
		l1 += (_grng.randf_range(-1.0, 1.0) - l1) * 0.08
		l2 += (l1 - l2) * 0.2
		ex[i] = (l2 * 3.0 * exp(-t * 2.2) + sin(TAU * 42.0 * t) * exp(-t * 4.0) * 0.6 \
			+ _grng.randf_range(-1.0, 1.0) * exp(-t * 30.0) * 0.5)
	_build["explosion"] = _to_wav(ex)


func _generate_loops_threaded() -> void:
	_generate_sfx()
	var amb := _make_ambience()
	var mus := _make_music()
	call_deferred("_on_loops_ready", amb, mus)


func _on_loops_ready(amb: AudioStreamWAV, mus: AudioStreamWAV) -> void:
	sounds = _build
	_ambience.stream = amb
	_music.stream = mus
	_music_ready = true
	if _want_music:
		_music.play()
	if _want_ambience:
		_ambience.play()


func _make_ambience() -> AudioStreamWAV:
	## Wind / distant city rumble, crossfaded so it loops seamlessly.
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var length := 8.0
	var fade := 1.0
	var n := int((length + fade) * RATE)
	var raw := PackedFloat32Array()
	raw.resize(n)
	var b := 0.0
	var c := 0.0
	for i in n:
		var t := float(i) / RATE
		b += (rng.randf_range(-1.0, 1.0) - b) * 0.02
		c += (b - c) * 0.05
		var gust := 0.6 + 0.4 * sin(TAU * t / 4.0)
		raw[i] = c * 6.0 * gust
	var loop_n := int(length * RATE)
	var fade_n := int(fade * RATE)
	var out := PackedFloat32Array()
	out.resize(loop_n)
	for i in loop_n:
		var v := raw[i]
		if i < fade_n:
			var k := float(i) / fade_n
			v = raw[i] * k + raw[i + loop_n] * (1.0 - k)
		out[i] = clampf(v, -1.0, 1.0)
	return _to_wav(out, true)


func _make_music() -> AudioStreamWAV:
	## Dark military menu loop: 16 beats at 92 BPM with pad, bass, kick, hats.
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var bpm := 108.0
	var beat := 60.0 / bpm
	var beats := 16
	var n := int(beats * beat * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	# Chord roots (Hz) per 4 beats: Dm - Bb - F - C (minor, cinematic)
	var roots := [73.42, 58.27, 87.31, 65.41]
	var thirds := [1.189, 1.26, 1.26, 1.26]
	var lp_pad := 0.0
	for i in n:
		var t := float(i) / RATE
		var bi := int(t / beat)
		var bt := fmod(t, beat)
		var root: float = roots[(bi / 4) % 4]
		var third: float = thirds[(bi / 4) % 4]
		# Pad: three detuned saws, low-passed
		var pad := 0.0
		for f in [root * 2.0, root * 2.0 * third, root * 3.0, root * 2.003]:
			pad += fmod(f * t, 1.0) * 2.0 - 1.0
		lp_pad += (pad * 0.25 - lp_pad) * 0.04
		# Bass: pulsing on eighths
		var et := fmod(t, beat * 0.5)
		var bass := sin(TAU * root * t) * exp(-et * 5.0) * 0.5
		# Kick on beats 1 and 3 of each bar, plus a pickup
		var kick := 0.0
		if bi % 2 == 0 or (bi % 8 == 7 and bt > beat * 0.5):
			var kt := bt if bi % 2 == 0 else bt - beat * 0.5
			kick = sin(TAU * (50.0 + 80.0 * exp(-kt * 30.0)) * kt) * exp(-kt * 9.0) * 0.8
		# Snare-ish hit on 2 and 4
		var snare := 0.0
		if bi % 2 == 1:
			snare = rng.randf_range(-1.0, 1.0) * exp(-bt * 22.0) * 0.25
		# Hats on off-beats
		var hat := 0.0
		if bt > beat * 0.5:
			hat = rng.randf_range(-1.0, 1.0) * exp(-(bt - beat * 0.5) * 60.0) * 0.08
		out[i] = clampf((lp_pad * 0.55 + bass + kick + snare + hat) * 0.6, -1.0, 1.0)
	return _to_wav(out, true)
