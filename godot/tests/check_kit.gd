# 自動檢查的共用工具（各 *_checks.gd 繼承這個類別，直接呼叫 _new_world、_run…）
# 建立的 World 都記在 _worlds，check.gd 結束前全部 clear()，避免循環參照造成洩漏警告
class_name CheckKit
extends RefCounted

const DT := 1.0 / 60.0


const EPS := 1e-3


static var _worlds: Array[World] = []   # 結束前全部 clear()，避免循環參照造成洩漏警告


# 清單上的一項由幾個子檢查組成（依種類分組，PROJECT_GUIDELINES.md 第 17 節）：依序跑，回傳第一個失敗並標出是哪個子檢查
# 子檢查各自建 World、不依賴彼此的狀態（check.gd --shuffle 打亂順序驗證）；子檢查可以 await（量介面尺寸要等畫面更新）
static func all_of(fns: Array) -> String:
	for fn: Callable in fns:
		var started := Time.get_ticks_msec()
		var result: Variant = await fn.call()
		var took := (Time.get_ticks_msec() - started) / 1000.0
		if took >= 2.0:   # 慢的子檢查記進紀錄（找檢查逾時是哪一段慢）
			_note("%s 耗時 %.1f 秒" % [fn.get_method(), took])
		var err: String = result if result is String else "檢查函式沒有回傳結果"
		if err != "":
			return "[%s] %s" % [fn.get_method(), err]
	return ""


# 預設關掉生成器，只測玩家；要測波次時傳 with_spawner = true
static func _new_world(seed_value: int = 12345, with_spawner: bool = false, map_id: StringName = &"test_arena") -> World:
	var w := World.new(map_id)
	w.spawn_packs = false   # 怪群（D5）另外檢查
	w.reset(seed_value)
	w.spawner.finished = not with_spawner
	_worlds.append(w)
	return w


static func _cmd(move: Vector2, aim: Vector2 = Vector2(0, 5), buttons: int = 0) -> InputCmd:
	var c := InputCmd.new()
	c.move = move
	c.aim = aim
	c.buttons = buttons
	return c


# 戰技的前搖要幾步（SkillDefs.CAST）：按下或袋子發動後，再跑這麼多步判定才出現
static func _wind_steps(id: StringName) -> int:
	return ceili(SkillDefs.cast_windup(id) / DT)


static func _run(w: World, cmd: InputCmd, steps: int) -> void:
	for i in steps:
		w.step({World.HOST_PEER_ID: cmd}, DT)


# 第一個是這個形狀的道具（形狀看稀有度，測試要某種形狀時用這個找，不寫死道具）
# 某個形狀的道具：先找數值道具（主袋與倉庫都放得下），沒有才找其他的
static func _shaped(shape: StringName) -> StringName:
	for stat_only: bool in [true, false]:
		for id: StringName in ItemDefs.ITEMS:
			if ItemDefs.ITEMS[id].kind == &"item" and ItemDefs.ITEMS[id].shape == shape and (not stat_only or ItemDefs.role_of(id) == ItemDefs.ROLE_STAT):
				return id
	assert(false, "沒有 %s 形狀的道具" % shape)
	return &""


static func _player(w: World) -> Player:
	return w.players[World.HOST_PEER_ID]


# 在 p 旁邊放一座鍛造祭壇（合成要站在旁邊，Build 改版第 8 步）
static func _forge_near(w: World, p: Player) -> Forge:
	var f := Forge.new(w, p.pos + Vector2(1.5, 0.0))
	w.add_entity(f)
	w.forges.append(f)
	return f


# 不會動的假敵人：血多、質量大（擊退位移小），放在 world.enemies 讓玩家的攻擊打得到
# 玩家拿著的道具（背包、主袋與袋子；武器與屍體不算）
static func _held_items(p: Player) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for where: int in p.loadout.active_wheres() + [Loadout.BAG]:
		for e in p.loadout.container(where).entries:
			if not e.has("weapon") and not e.has("bag") and e.id != &"corpse":
				out.append(e)
	return out


# 接上一個新的觸發袋（side 空 = 照 SIDE_ORDER 找第一個空位）；回傳袋子實例，接不下回傳 {}
static func _bag(p: Player, kind: StringName, side := &"", tier := &"small") -> Dictionary:
	var b := BagDefs.make(p.loadout.new_uid("bag"), kind, tier)
	var spot := p.loadout.attach_spot(b, side)
	if spot.is_empty():
		return {}
	b.side = spot.side
	b.offset = spot.offset
	p.loadout.bags.append(b)
	p.loadout.refresh_items(p)
	return b


# 效果檢查只看效果本身：手上武器的 trigger_every 當 1（左鍵每打中 / 出手一下就發動；每 N 下的規則在 LootChecks.check_bag_triggers）
static func _every_hit(p: Player) -> void:
	p.weapon = p.weapon.duplicate()
	p.weapon.trigger_every = 1


# 把道具放進袋子 b（第一個空位）；放不下回傳 &""
static func _put(p: Player, b: Dictionary, id: StringName) -> StringName:
	var where := p.loadout.bags.find(b)
	var spot := p.loadout.container(where).find_spot(id)
	if spot.is_empty():
		return &""
	return p.loadout.add_item(p, id, spot, 0, where)


# 把道具放進袋子 b 的指定格子與方向；放不下回傳 &""
static func _put_at(p: Player, b: Dictionary, id: StringName, cell: Vector2i, rot := 0) -> StringName:
	var where := p.loadout.bags.find(b)
	if not p.loadout.container(where).fits(id, cell, rot):
		return &""
	return p.loadout.add_item(p, id, {"cell": cell, "rot": rot}, 0, where)


static func _dummy(w: World, at: Vector2, hp: float = 1000.0, mass: float = 1000.0) -> Entity:
	var e := Entity.new(w, &"test", &"enemy", 0.5, hp, mass)
	e.pos = at
	w.add_entity(e)
	w.enemies.append(e)
	return e


# 跑 steps 步並收集事件
static func _run_collect(w: World, cmd: InputCmd, steps: int, out: Array[Dictionary]) -> void:
	for i in steps:
		w.step({World.HOST_PEER_ID: cmd}, DT)
		out.append_array(w.events)


static func _named(events: Array[Dictionary], name: String) -> Array[Dictionary]:
	return events.filter(func(e: Dictionary) -> bool: return e.name == name)


static func _damage_amounts(events: Array[Dictionary], target_id: int) -> Array:
	var out := []
	for e in _named(events, "entity:damaged"):
		if e.target_id == target_id:
			out.append(e.amount)
	return out


# 音效名稱表（audio/sound.gd 的 CUE_NAMES）
static func _cue_names() -> Dictionary:
	var names := {}
	for n: String in _sound_script().CUE_NAMES:
		names[n] = true
	return names


static func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_as_text() if f else ""


static func _list_gd(dir_path: String) -> Array[String]:
	var out: Array[String] = []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return out
	for f in dir.get_files():
		if f.ends_with(".gd"):
			out.append(dir_path.path_join(f))
	for d in dir.get_directories():
		out.append_array(_list_gd(dir_path.path_join(d)))
	return out


static func _spawn(w: World, type: StringName, at: Vector2) -> Enemy:
	return w.spawner.spawn_at(w, type, at)


# 跑到 pred 成立為止（最多 max_steps 步），回傳跑了幾步；沒成立回傳 -1
static func _run_until(w: World, cmd: InputCmd, max_steps: int, events: Array[Dictionary], pred: Callable) -> int:
	for i in max_steps:
		w.step({World.HOST_PEER_ID: cmd}, DT)
		events.append_array(w.events)
		if pred.call():
			return i + 1
	return -1


static func _jump_cmd(move: Vector2 = Vector2.ZERO, extra: int = 0) -> InputCmd:
	return _cmd(move, Vector2(0, 5), InputCmd.BTN_JUMP | extra)


# 骷髏戰士爬出後馬上在玩家前方：回傳 grunt（已進入 swing 狀態）
static func _grunt_swinging(w: World, p: Player) -> MeleeEnemy:
	var g: MeleeEnemy = _spawn(w, &"grunt", Vector2(0, 0))
	p.pos = Vector2(0, 1.2)
	g.facing = 0.0
	var steps := 0
	while not g.fsm.is_in(&"swing") and steps < 120:
		p.pos = Vector2(0, 1.2)
		_run(w, _cmd(Vector2.ZERO), 1)
		steps += 1
	return g


static var _feel_lines: Array[String] = []


static func _feel(line: String) -> void:
	_feel_lines.append(line)


# 單項檢查順便量到的數字：不印在畫面上，由 check.gd 寫進 check_last.log 那一項的下面
static var _notes: Array[String] = []


static func _note(line: String) -> void:
	_notes.append(line)


# audio/sound.gd 用到 GameEvents（autoload），在檢查腳本編譯時還不存在，所以執行時才載入（同 HUD）
static func _sound_script() -> GDScript:
	return load("res://audio/sound.gd")

# 場景樹的根節點（HUD、畫面層的檢查要把節點掛上去才會 _ready）
static func _scene_root() -> Window:
	return (Engine.get_main_loop() as SceneTree).root
