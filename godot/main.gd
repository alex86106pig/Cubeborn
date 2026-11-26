# 組合根：建立 World、輸入、畫面、HUD、音效與連線；主選單、固定步長主迴圈、通關慢動作、暫停 / 選單、靜音、重新開始、離開遊戲
# 三種模式（docs/系統說明.md §8）：單機（= 沒有連線的房主）、房主（跑唯一的 World、收輸入、送快照與事件）、客戶端（鏡像 World + 本機預測）
# 指令列參數（自動驗證、截圖、量效能、連線測試）在 debug/launch_args.gd；--perf 在 debug/perf_meter.gd；除錯鍵與開場布置在 debug/debug_tools.gd
extends Node3D

enum Mode { SINGLE, HOST, CLIENT }

const HUD_SCENE := preload("res://ui/hud.tscn")
const QUIT_AUDIO_DELAY := 0.2   # 結束前停音效後等幾秒（quit_game）：音效伺服器下一次混音才放掉播放物件

var mode := Mode.SINGLE
var _tray_return := 0.0   # 骰子模式擲完轉回自己還剩幾秒用慢的跟隨速度（DiceDefs.TRAY_RETURN_TIME）
var world := World.new()      # 單機 / 房主：權威的 World；客戶端：net_client.world（快照的鏡像）
var is_paused := false        # 單機暫停（連線時 Esc 只開選單，遊戲不停）
var is_menu_open := false     # 連線時的選單
var is_in_lobby := false      # 開房 / 加入後、開始遊戲前
var is_at_title := false      # 停在主選單（v0.39.0）：遊戲不跑、不收遊戲輸入

var camera_rig := CameraRig.new()
var world_view := WorldView.new()
var arena_view := ArenaView.new()
var input_collector := InputCollector.new()
var sound := Sound.new()
var net := NetSession.new()
var net_host: NetHost
var net_client: NetClient
var hud: HUD
var args: LaunchArgs          # 啟動參數（正常遊玩全部是預設值）
var perf: PerfMeter           # --perf 才有
var _frame_clock := FrameClock.new()   # --perf 的幀時間用實際間隔（delta 遇到慢幀會失真）
var in_weapon_test := false   # 在武器測試場裡（主選單入口，2026-10-27）
var _practice_meter := PracticeMeter.new()   # 武器測試場的傷害統計（測試面板上那一行）
var debug_tools := DebugTools.new()
var profile := Profile.new()  # 局外存檔（v0.45）：累計金幣

var _local_peer := World.HOST_PEER_ID
var _net_message := ""
var _sim_accumulator := 0.0
var _stepped_this_tick := false
var _elapsed := 0.0
var _lobby_elapsed := 0.0
var _start_pos := Vector2.INF
var _allies_seen := {}   # 自動驗證：這一局看過的玩家方骷髏僕從 id（G 連線檢查）
var _dice_frames_in := 0   # 自動驗證：收到幾段隊友的擲骰錄影
var _dice_done_seq := -1       # --auto-dice-roll：按過完成的那次擲骰（roll_seq）
var _dice_encounter_done := false   # --dice-encounter：已經開過那一場
var _warming := false                 # 開場預熱中（蓋著「準備中」）
var _spectate := 0                     # 本機陣亡後觀戰的隊友 peer id（0 = 沒在觀戰；_update_spectate）


func _ready() -> void:
	# RPC 的節點路徑以 main 為根：直接執行與在 tests/capture.tscn 裡執行的兩個程序也能互連
	get_tree().set_multiplayer(SceneMultiplayer.new(), get_path())
	InputCollector.register_actions()
	_apply_args()
	if args.pose_test != "" or args.anim_viewer:   # 動作表 / 動畫檢視器：不開遊戲，只看角色動作（debug/）
		if args.pose_test != "":
			add_child(PoseGallery.new(args.pose_test, args.pose_view))
		else:
			var viewer := AnimViewer.new(args.anim_viewer_pick)
			viewer.back_to_game = true
			add_child(viewer)
		set_process(false)
		set_physics_process(false)
		set_process_unhandled_input(false)
		return
	if perf != null:
		perf.mark("ready")
	add_child(camera_rig)
	add_child(world_view)
	add_child(arena_view)
	_sync_arena()
	input_collector.camera_rig = camera_rig
	add_child(input_collector)
	hud = HUD_SCENE.instantiate()
	hud.setup(world, camera_rig.camera)
	hud.health_bars.hidden_ids = world_view.hidden_ids   # 同一個字典，WorldView 每個 tick 原地更新
	hud.set_label_fade(world_view.fade_level)
	hud.run_log.net_info = _net_report
	hud.run_log.frame_context = _frame_context
	hud.quit_requested.connect(quit_game)
	get_tree().auto_accept_quit = false   # 關視窗也走 quit_game（先停音效）
	hud.title_requested.connect(return_to_title)
	hud.class_select.start_pressed.connect(start_single)
	hud.main_menu.weapon_test_pressed.connect(start_weapon_test)
	hud.main_menu.anim_viewer_pressed.connect(func() -> void:
		sound.stop_all()
		LaunchArgs.relaunch(get_tree(), true))
	_connect_test_panel()
	hud.main_menu.back_pressed.connect(_on_title_back)
	hud.inventory_panel.op_requested.connect(input_collector.queue_inventory_op)
	hud.forge_panel.op_requested.connect(input_collector.queue_inventory_op)
	hud.relic_panel.op_requested.connect(input_collector.queue_inventory_op)
	input_collector.relic_panel = hud.relic_panel
	hud.dice_panel.op_requested.connect(input_collector.queue_inventory_op)
	hud.dice_panel.sfx.connect(func(cue: String, gain: float, pitch: float) -> void: sound.play(cue, gain, 0.0, pitch))
	hud.dice_panel.table.suspense_changed.connect(sound.duck_music)
	hud.dice_panel.settings = hud.settings_panel
	input_collector.dice_panel = hud.dice_panel
	hud.dice_loadout.op_requested.connect(input_collector.queue_inventory_op)
	input_collector.dice_loadout = hud.dice_loadout
	hud.dice_loadout.visibility_changed.connect(func() -> void: input_collector.mouse_captured = hud.inventory_panel.visible or hud.dice_loadout.visible)
	input_collector.inventory_panel = hud.inventory_panel
	input_collector.test_panel = hud.test_panel
	input_collector.interact_list = hud.interact_list
	# 背包開著時滑鼠只給介面用；遺物面板自動開關背包（HUD.set_bag_open）也跟著
	hud.inventory_panel.visibility_changed.connect(func() -> void: input_collector.mouse_captured = hud.inventory_panel.visible)
	hud.inventory_full.connect(_open_inventory_for)
	hud.forge_opened.connect(_open_inventory)
	hud.retry_stage_requested.connect(retry_stage)
	if args.run_seconds > 0.0:
		hud.hints.save_path = ""   # 自動驗證（截圖、量效能）不記「看過的提示」，免得使用者自己玩時提示不跳
		profile.save_path = ""     # 也不把自動驗證拿到的金幣算進使用者的存檔
		hud.settings_panel.save_path = ""   # 量效能用預設設定（再用 --shadows / --lights 蓋），不讀使用者的
	profile.load_file()
	hud.profile = profile
	add_child(hud)
	sound.setup(world)
	add_child(sound)
	_load_settings()
	net.name = &"Net"
	add_child(net)
	_connect_net()
	# 骰子模式：骰盤放進遊戲的 3D 世界、擺在戰場右邊，正對遊戲的鏡頭（一般模式不會顯示）
	hud.dice_panel.use_world_table(world_view, camera_rig.camera,
		Vector3(camera_rig.screen_right.x, 0.0, camera_rig.screen_right.y), Config.CAMERA.azimuth)
	_emit_muted()
	GameEvents.event_emitted.connect(_on_event)
	restart()
	# 開場預熱（v0.37.0）：每種模型、剪影、特效、會出現的中文字先在鏡頭前畫幾幀，避免第一次出現時卡一下
	world_view.warm_up(_player_view_position(1.0))
	var warm_weapon: StringName = world.player_list[0].weapon_id if not world.player_list.is_empty() else &"swordShield"
	var warm_faces: Array = []
	for i in DiceDefs.DICE_COUNT:
		warm_faces.append(DiceDefs.weapon_die(warm_weapon))
	hud.dice_panel.warm_up(_player_view_position(1.0), warm_faces, warm_weapon)   # 骰盤、骰子、骰盅（設定頁可以隨時切骰子模式，一律預熱）
	hud.set_loading(true)
	_warming = true
	# 自動驗證（--seconds、--host、--join）直接開局；--menu-flow 照玩家的操作順序從主選單走（v0.39.0）
	if args.menu_flow or not args.auto_start():
		show_title(&"multi" if args.host or args.join != "" else &"home")
		if args.menu_flow and not (args.host or args.join != ""):
			start_single(args.start_class if args.start_class != &"" else ClassDefs.ORDER[0], EventDefs.DEFAULT_MODE)   # --menu-flow 單人：主選單「單人遊戲」→ 選角畫面「開始」
		elif args.weapon_test:
			start_weapon_test()   # --weapon-test（網頁版 ?weapon-test）：跳過主選單直接進武器測試場，?weapon= 指定武器
	if args.room:
		hud.net_panel.set_method(&"room")
	if args.host:
		start_hosting()
	elif args.join != "":
		start_joining(args.join)


func _exit_tree() -> void:
	world.clear()   # 切斷實體與 World 的循環參照（連線在 NetSession 離開場景樹時關閉）
	if net_client != null:
		net_client.world.clear()


func _apply_args() -> void:
	args = LaunchArgs.from_os()
	input_collector.auto_move = args.auto_move
	world_view.debug_reveal = args.reveal
	input_collector.auto_attack = args.auto_attack
	input_collector.auto_special = args.auto_special
	input_collector.auto_interact = args.auto_interact
	if args.net_latency_ms >= 0:
		net.latency_ms = args.net_latency_ms
	if args.net_loss >= 0.0:
		net.loss = args.net_loss
	if args.perf:
		perf = PerfMeter.new()


func local_player() -> Player:
	return world.players.get(_local_peer)


# 單機與房主：重新開始一局（房主帶著大廳裡所有人；客戶端看到 run_id 變了就清掉鏡像）
func restart() -> void:
	if mode == Mode.CLIENT:
		return
	var peers: Array[int] = [World.HOST_PEER_ID]
	if mode == Mode.HOST:
		peers.assign(net.lobby_peers)
		peers.sort()
	var no_spawn := args.no_spawn or in_weapon_test
	world.spawn_packs = not no_spawn
	if mode == Mode.HOST:
		world.player_classes = net.classes()   # 大廳選的職業（F3）
		world.difficulty_mode = net.difficulty()
		world.friendly_fire = net.lobby_friendly_fire
	else:
		world.friendly_fire = Config.NET.friendly_fire   # 單機沒有隊友；從連線回到單機時不留著房主選的
	if args.start_class != &"":
		world.player_classes[World.HOST_PEER_ID] = args.start_class
	if EventDefs.MODES.has(args.difficulty):
		world.difficulty_mode = args.difficulty
	# 背包模式：單機與房主照設定頁（--bag-mode 蓋過），客戶端從房主的快照拿
	world.bag_mode = BagDefs.MODE_MERGED if hud.settings_panel.values.get("merged_bag", false) else BagDefs.MODE_BAGS
	if args.bag_mode in [BagDefs.MODE_BAGS, BagDefs.MODE_MERGED]:
		world.bag_mode = args.bag_mode
	hud.test_panel.set_bag_mode(world.bag_mode == BagDefs.MODE_MERGED)
	# 骰子模式（DiceRun）：單機照設定頁（--game-mode 蓋過）；房主照開局時廣播的 net.lobby_dice（start_net_game 照設定頁填）
	var dice_on := (net.lobby_dice if mode == Mode.HOST else _dice_setting()) and not in_weapon_test
	world.dice = DiceRun.new() if dice_on else null
	if dice_on:
		world.dice.physics = true   # 擲的人的物理擲骰桌（DiceTable）丟、停好後回報朝上的面（連線時客戶端也是自己的桌子丟）
	_show_dice_mode(dice_on)
	var seed_value := args.run_seed if args.run_seed >= 0 else randi()
	world.reset(seed_value, peers)
	print("seed=%d" % seed_value)
	world.spawner.finished = no_spawn
	var me := local_player()
	if args.start_weapon != &"":
		me.equip_weapon(args.start_weapon)
	if args.start_wave > 1:
		world.spawner.wave = args.start_wave - 1
	for item in args.start_items:
		me.add_item(item)
	if args.start_hp > 0.0:
		if args.start_hp > me.max_hp:   # 高於上限時上限一起拉高：有回血的職業第一次回血就會把生命截回上限（2026-10-27 量測時 --player-hp=99999 照樣死）
			me.stats.set_base(&"max_hp", args.start_hp)
		me.hp = args.start_hp
	DebugTools.setup_run(world, me, args)
	world.save_stage()   # 起始武器、道具給完之後再存一次：第一關重來才帶得到
	if in_weapon_test and not args.weapon_test:
		Spawner.spawn_training_dummies(world, me.pos, hud.test_panel.dummy_kind)
	_practice_meter.reset()
	_sim_accumulator = 0.0
	input_collector.consume_latched()
	GameEvents.emit_all(world.events)
	if mode == Mode.HOST:
		net.send_events(world.run_id, world.tick, world.events.duplicate())
	set_paused(false)
	camera_rig.follow(_player_view_position(1.0), 0.0, true)


# 同一關重來（開發用，失敗畫面的按鈕或 Y）：單機死掉、多人全員倒下時，單機與房主可以按；所有玩家回到進這一關時的背包與武器
func retry_stage() -> void:
	if mode == Mode.CLIENT or is_at_title or in_weapon_test or not world.is_defeated or not world.can_retry_stage():
		return
	var before := world.events.size()   # 這一步的事件已經送過，只送重來新增的
	world.retry_stage()
	var fresh := world.events.slice(before)
	_sim_accumulator = 0.0
	input_collector.consume_latched()
	GameEvents.emit_all(fresh)
	if mode == Mode.HOST:
		net.send_events(world.run_id, world.tick, fresh.duplicate())
	camera_rig.follow(_player_view_position(1.0), 0.0, true)


# 單機才會真的暫停；只在遊戲進行中可以暫停（死亡、通關畫面已經停在結算）
func set_paused(paused: bool) -> void:
	var player := local_player()
	if paused and (is_at_title or mode != Mode.SINGLE or world.is_over or player == null or player.is_dead):
		return
	if is_paused == paused:
		return
	is_paused = paused
	world_view.effects.paused = paused
	GameEvents.event_emitted.emit("game:paused", {"name": "game:paused", "paused": paused})


# ───────── 主選單 ─────────

func show_title(page: StringName = &"home") -> void:
	set_paused(false)
	is_at_title = true
	is_menu_open = false
	hud.show_menu(false)
	hud.show_title(true, page)
	_refresh_net_panel()


func _leave_title() -> void:
	is_at_title = false
	hud.show_title(false)


# 武器測試場（主選單入口）：沒有怪群與波次，玩家旁邊擺木樁；上方的測試面板選職業、做武器、拿道具與技能、生怪（Practice），Esc 回主選單
func start_weapon_test() -> void:
	_net_message = ""
	_set_practice(true)
	world.player_classes.erase(World.HOST_PEER_ID)   # 共用基準數值，看武器本身
	restart()
	_leave_title()


func leave_weapon_test() -> void:
	_set_practice(false)
	restart()
	show_title(&"home")


# 進出武器測試場：換成方形空地 / 換回正式地圖（World.reset 照目前的地圖開局，不在 FLOOR_MAPS 的地圖不會被換掉）
func _set_practice(on: bool) -> void:
	in_weapon_test = on
	var want: StringName = MapDefs.PRACTICE_MAP if on else Config.WORLD.default_map
	if world.map_id != want and (on or MapDefs.is_practice(world.map_id)):
		world.load_map(want)
	world.practice = on
	world.enemies_hold = false
	world.practice_cheats.clear()
	world.practice_stage = Vector2i(1, 1)
	_practice_meter.reset()
	hud.test_panel.reset_choices()
	hud.test_panel.set_meter(_practice_meter.text(0.0))
	hud.test_panel.active = on
	hud.test_panel.set_collapsed(true)
	hud.test_panel.set_hold(false)
	hud.revive_button.visible = false


func _connect_test_panel() -> void:
	var tp := hud.test_panel
	tp.class_chosen.connect(_practice_class)
	tp.weapon_requested.connect(func(base: StringName, rarity: StringName) -> void:
		_practice(func(me: Player) -> String:
			var inst := Practice.make_weapon(world, base, rarity)
			var name := WeaponDropDefs.display_name(inst)
			return ("拿到 " if Practice.give_weapon(world, me, inst) else "背包滿了，放在腳邊：") + name))
	tp.item_requested.connect(func(id: StringName, level: int) -> void:
		_practice(func(me: Player) -> String: return Practice.give_item(world, me, id, level)))
	tp.inventory_cleared.connect(func() -> void: _practice(func(me: Player) -> String:
		Practice.clear_inventory(me)
		return "背包清空了（武器與袋子留著）"))
	tp.cheat_toggled.connect(func(id: StringName, on: bool) -> void: _practice(func(_me: Player) -> String:
		Practice.set_cheat(world, id, on)
		return "%s：%s" % [Practice.CHEATS[id], "開" if on else "關"]))
	tp.meter_reset.connect(func() -> void:
		_practice_meter.reset()
		hud.test_panel.set_meter(_practice_meter.text(0.0)))
	tp.stage_chosen.connect(func(floor_num: int, stage: int) -> void: _practice(func(_me: Player) -> String:
		Practice.set_stage(world, floor_num, stage)
		var mul := Practice.stage_mul(floor_num, stage)
		return "之後生的怪照 %d-%d：生命 ×%.2f、攻擊 ×%.2f" % [floor_num, stage, mul.hp, mul.damage]))
	tp.dummies_requested.connect(_reset_training_dummies)
	tp.bag_requested.connect(func(kind: StringName, tier: StringName) -> void:
		_practice(func(me: Player) -> String: return Practice.give_bag(world, me, kind, tier)))
	tp.unlock_requested.connect(func(action: StringName) -> void:
		_practice(func(me: Player) -> String: return Practice.unlock(world, me, action)))
	tp.bag_mode_toggled.connect(_practice_bag_mode)
	tp.enemy_requested.connect(func(type: StringName, rarity: StringName, count: int) -> void:
		_practice(func(me: Player) -> String:
			var made := Practice.spawn_enemies(world, me, type, rarity, count)
			var tag := "" if made[0].rarity == MonsterRarityDefs.NORMAL else "（%s）" % MonsterRarityDefs.RARITIES[made[0].rarity].name
			return "生出 %d 隻 %s%s" % [made.size(), EnemyDefs.def_of(type).get("name", String(type)), tag]))
	tp.hold_toggled.connect(_toggle_enemies_hold)
	tp.clear_enemies.connect(func() -> void: _practice(func(_me: Player) -> String:
		Practice.clear_enemies(world)
		return "怪物都清掉了"))
	hud.practice_revive.connect(func() -> void: _practice(func(me: Player) -> String:
		Practice.revive(world, me)
		return "復活了"))


# 武器測試場的傷害統計：每步收這一步的傷害事件；面板上的字每 METER_REFRESH 步更新一次
const METER_REFRESH := 6


func _update_practice_meter() -> void:
	var me := local_player()
	if me == null:
		return
	_practice_meter.feed(world, me.id)
	if world.tick % METER_REFRESH == 0:
		hud.test_panel.set_meter(_practice_meter.text(world.tick * Config.FIXED_DT))


# 測試面板的操作：只在武器測試場、本機玩家在的時候做；fn 回傳面板上要顯示的一句話
func _practice(fn: Callable) -> void:
	var me := local_player()
	if not in_weapon_test or me == null:
		return
	var before := world.events.size()   # 上一步的事件已經送過，只送這次新增的
	hud.test_panel.set_note(fn.call(me))
	GameEvents.emit_all(world.events.slice(before))


# 換職業：重新開始測試場（基礎數值、起始武器照職業）
func _practice_class(id: StringName) -> void:
	if not in_weapon_test:
		return
	if id == ClassDefs.NONE:
		world.player_classes.erase(World.HOST_PEER_ID)
	else:
		world.player_classes[World.HOST_PEER_ID] = id
	restart()
	hud.test_panel.set_note("職業：" + (ClassDefs.CLASSES[id].name if id != ClassDefs.NONE else "無職業"))


# 測試場換背包模式：照設定頁同一個開關（存檔），重新開始測試場
func _practice_bag_mode() -> void:
	if not in_weapon_test:
		return
	hud.settings_panel.set_value("merged_bag", not hud.settings_panel.values.get("merged_bag", false))
	restart()
	hud.test_panel.set_note("背包：" + ("合併" if world.bag_mode == BagDefs.MODE_MERGED else "袋子分開"))


func _toggle_enemies_hold() -> void:
	if not in_weapon_test:
		return
	world.enemies_hold = not world.enemies_hold
	hud.test_panel.set_hold(world.enemies_hold)


# 本機玩家撿不下地上的道具：和 Tab 一樣連屬性面板一起打開背包（已經開著就不動），標出那一件與建議拿掉哪件
func _open_inventory_for(pickup_id: int) -> void:
	if _open_inventory():
		hud.inventory_panel.show_full(pickup_id)


# 和 Tab 一樣連屬性面板一起打開背包（已經開著就不動；鍛造祭壇按 F 也走這裡）；暫停或開著選單時不開，回傳 false
func _open_inventory() -> bool:
	if is_paused or is_menu_open:
		return false
	if hud.bag_hidden():
		return false
	if not hud.inventory_panel.visible:
		if not hud.is_stats_panel_open():
			hud.toggle_stats_panel()
		hud.inventory_panel.visible = true
		input_collector.mouse_captured = true
	return true


# 木樁被打飛、埋掉後擺回原位，或換一種擺法（Spawner.TRAINING_KINDS）：清掉場上的木樁，在玩家旁邊重擺
func _reset_training_dummies(kind: StringName) -> void:
	_practice(func(me: Player) -> String:
		for e in world.enemies:
			if (e as Enemy).main_state == &"train":
				e.remove()   # World 下一步清掉已移除的實體
		Spawner.spawn_training_dummies(world, me.pos, kind)
		return "木樁：" + Spawner.TRAINING_KINDS[kind])


# 選角畫面按「開始」：開一局新的單人遊戲（F2）
func start_single(class_id: StringName, difficulty: StringName) -> void:
	_net_message = ""
	_set_practice(false)
	world.player_classes[World.HOST_PEER_ID] = class_id
	world.difficulty_mode = difficulty
	restart()
	_leave_title()


# 多人頁按「返回」：還在大廳就先離開連線
func _on_title_back() -> void:
	if mode != Mode.SINGLE:
		leave_net("")
	_net_message = ""
	show_title(&"method" if NetSession.ip_supported() else &"home")   # 桌面版回到選連線方式


# 暫停 / 選單按「回主選單」：連線中先離開連線，單機直接結束這局
func return_to_title() -> void:
	if mode != Mode.SINGLE:
		leave_net("")
	else:
		restart()
	_net_message = ""
	show_title(&"home")


# ───────── 連線 ─────────

func _connect_net() -> void:
	net.lobby_changed.connect(_on_lobby_changed)
	net.game_started.connect(_on_game_started)
	net.inputs_received.connect(func(peer_id: int, arrays: Array) -> void:
		if net_host != null:
			net_host.receive_inputs(peer_id, arrays))
	net.snapshot_received.connect(func(snap: Array) -> void:
		if net_client != null:
			net_client.receive_snapshot(snap))
	net.events_received.connect(func(run: int, tick: int, events: Array) -> void:
		if net_client != null:
			net_client.receive_events(run, tick, events))
	net.dice_frames_received.connect(hud.dice_panel.table.play_frames)
	net.dice_frames_received.connect(func(_data: PackedByteArray) -> void: _dice_frames_in += 1)
	hud.dice_panel.table.frames_recorded.connect(net.send_dice_frames)
	net.peer_left.connect(_on_peer_left)
	net.connection_failed.connect(func() -> void:
		leave_net(net.last_error if net.last_error != "" else ("連不上房主" if hud.net_panel.method == &"room" else "連不上房主（IP 或防火牆？）")))
	net.disconnected.connect(func() -> void: leave_net("和房主斷線了"))
	hud.net_panel.host_pressed.connect(start_hosting)
	hud.net_panel.join_pressed.connect(start_joining)
	hud.net_panel.leave_pressed.connect(leave_net.bind(""))
	# 大廳在選角畫面：選職業、準備、房主選難度與開始
	hud.class_select.class_chosen.connect(func(id: StringName) -> void: net.set_choice(id, net.is_ready(net.local_peer_id())))
	hud.class_select.ready_toggled.connect(func(on: bool) -> void: net.set_choice(net.class_of(net.local_peer_id()), on))
	hud.class_select.difficulty_chosen.connect(net.set_difficulty)
	hud.class_select.friendly_fire_chosen.connect(net.set_friendly_fire)
	hud.class_select.net_start_pressed.connect(start_net_game)
	hud.class_select.leave_pressed.connect(leave_net.bind(""))


# 網頁版用房號（WebRTC + 配對伺服器），桌面版用 IP（ENet）
func start_hosting() -> void:
	set_paused(false)   # 從單機的暫停選單開房：連線時遊戲不會暫停（v0.36.2 修正）
	var err := net.host_room() if hud.net_panel.method == &"room" else net.host(args.net_port)
	if err != OK:
		_net_message = "開房失敗（連接埠 %d 被占用？錯誤 %d）" % [args.net_port, err]
		_refresh_net_panel()
		return
	mode = Mode.HOST
	net_host = NetHost.new(world)
	is_in_lobby = true
	_open_menu(true)
	_refresh_net_panel()


func start_joining(address: String) -> void:
	if address == "":
		return
	# 從單機的暫停選單加入：先解除暫停，不然連線後一直停在暫停（不收輸入、特效凍住；v0.36.2 修正）
	set_paused(false)
	var err := net.join_room(address) if hud.net_panel.method == &"room" else net.join(address, args.net_port)
	if err != OK:
		_net_message = "加入失敗（錯誤 %d）" % err
		_refresh_net_panel()
		return
	mode = Mode.CLIENT
	is_in_lobby = true
	_open_menu(true)
	_refresh_net_panel()


# 房主按下開始：大廳裡的人一起開局，之後不再接受加入
func start_net_game() -> void:
	if mode != Mode.HOST or not is_in_lobby:
		return
	net.lobby_dice = _dice_setting()
	net.start_game()
	is_in_lobby = false
	_leave_title()
	_open_menu(false)
	restart()
	_refresh_net_panel()


# --dice-encounter（房主）：時間到在第一位玩家旁邊生一隻怪、開一場（--no-spawn 沒有怪群也能擲骰）
func _debug_dice_encounter() -> void:
	if _dice_encounter_done or _elapsed < args.dice_encounter or net_client != null or world.dice.phase != DiceRun.EXPLORE:
		return
	var first := world.first_alive_player()
	if first == null:
		return
	_dice_encounter_done = true
	if args.dice_rig:   # 每顆骰子的空白面換 2 面成那顆的技能（陣列就地改：武器骰與這場的骰子共用同一份）
		var s := world.dice.seat_of(first)
		for group: Array in [s.wdice, s.pool]:
			for die: Array in group:
				var put := 0
				for k in die.size():
					if die[k] == DiceDefs.BLANK and put < 2:
						die[k] = die[0]
						put += 1
	var e := world.spawner.spawn_at(world, &"grunt", world.nav.nearest_walkable(first.pos + Vector2(5, 0)))
	world.dice.on_alert(world, [e.id])


# --auto-dice-roll：時間到之後輪到自己擲：桌子還沒丟就自動丟一次，停好了就按完成（連線檢查不用等 10 秒限時）
func _auto_dice_roll() -> void:
	var w := net_client.world if net_client != null else world
	var me := local_player()
	if _elapsed < args.auto_dice_roll or w.dice == null or me == null or w.dice.phase != DiceRun.ROLL or not hud.dice_panel.my_turn:
		return
	var s := w.dice.seat_of(me)
	var t := hud.dice_panel.table
	if not s.rolled and t.can_throw and t.state == DiceTable.State.IDLE:
		t.auto_throw(0.7)
	elif s.rolled and not w.dice.waiting and w.dice.settle <= 0.0 and t.state == DiceTable.State.SETTLED and _dice_done_seq != s.roll_seq:
		_dice_done_seq = s.roll_seq
		input_collector.queue_inventory_op([InputCmd.OP_DICE_DONE])


func _dice_setting() -> bool:
	return hud.settings_panel.values.get("dice_mode", false)   # --game-mode 開場已蓋進設定頁（_load_settings）


# 骰子模式的畫面：物理擲骰桌、沒有視野（全部看得到）。客戶端的 World.dice 照快照建，這裡只切畫面
func _show_dice_mode(on: bool) -> void:
	hud.dice_panel.physics = on
	hud.dice_panel.table.record_enabled = on and mode != Mode.SINGLE   # 連線時自己擲的錄下來給隊友播
	world_view.vision_enabled = not on
	world_view.debug_reveal = args.reveal or on


func _on_game_started(_peers: Array) -> void:
	set_paused(false)
	_local_peer = net.local_peer_id()
	net_client = NetClient.new(_local_peer)
	net_client.world.player_classes = net.classes()   # 快照建立角色時套用職業（F3）
	net_client.world.difficulty_mode = net.difficulty()   # HUD 的「難度 D」與回報文字在客戶端自己算
	net_client.world.friendly_fire = net.lobby_friendly_fire   # 客戶端預測打中回饋時也照房主選的
	_use_world(net_client.world)
	_show_dice_mode(net.lobby_dice)
	is_in_lobby = false
	_elapsed = 0.0
	_leave_title()
	_open_menu(false)
	_refresh_net_panel()


func _on_lobby_changed(peers: Array) -> void:
	_refresh_net_panel()
	if args.run_seconds > 0.0 and mode == Mode.HOST and peers.size() == 1 and net.room_code != "":
		print("net room=%s" % net.room_code)   # --room 自動驗證：另一個程序用這個房號加入
	if mode == Mode.HOST and is_in_lobby and args.autostart_players > 0 and peers.size() >= args.autostart_players:
		start_net_game()


# 房主：有人斷線就把他的角色移除
func _on_peer_left(peer_id: int) -> void:
	if net_host != null:
		net_host.remove_peer(peer_id)
	var p: Player = world.players.get(peer_id)
	if p != null:
		p.remove()


# 離開連線（自己按的、連不上、房主斷線）：回到主選單的多人頁，顯示原因
func leave_net(message: String) -> void:
	net.close()
	mode = Mode.SINGLE
	net_host = null
	_local_peer = World.HOST_PEER_ID
	if net_client != null:
		net_client.world.clear()
		net_client = null
		_use_world(World.new())
	is_in_lobby = false
	_net_message = message
	restart()
	show_title(&"multi")


# 設定頁（2026-10-27）：讀檔、套上啟動參數的蓋掉值，之後每次改動都套到音效與畫面
func _load_settings() -> void:
	var panel := hud.settings_panel
	panel.load_file()
	for key: String in args.video:
		panel.set_value(key, args.video[key], false)
	if args.game_mode != &"":   # --game-mode 蓋掉設定頁的「骰子模式」（不存）：設定頁顯示的就是這一局的模式（試玩 2026-11-26：網址開了骰子模式、設定頁卻寫關）
		panel.set_value("dice_mode", args.game_mode == &"dice", false)
	for key: String in panel.values:
		_apply_setting(key, panel.values[key])
	panel.changed.connect(_apply_setting)
	# 試聽只接在 changed：開場套設定時（上面的迴圈）不出聲
	panel.changed.connect(func(key: String, _value: Variant) -> void:
		if key == "sfx":
			sound.preview_sfx())


func _apply_setting(key: String, value: Variant) -> void:
	match key:
		"shadows":
			world_view.set_shadows(value)
		"lights":
			world_view.set_lights(value)
		"master":
			Sound.set_volume(&"Master", value)
		"music":
			Sound.set_volume(Sound.MUSIC_BUS, value)
		"sfx":
			Sound.set_volume(Sound.SFX_BUS, value)
		"ui_scale":
			get_tree().root.content_scale_factor = value * SettingsPanel.BASE_UI_SCALE   # 乘在 canvas_items 的視窗縮放上
	hud.run_log.video = hud.settings_panel.video_text()


# 遊玩紀錄的最慢一幀：當時鏡頭裡亮著幾盞點光源、看得到幾隻怪
func _frame_context() -> String:
	var shown := world.enemies.size() - world_view.hidden_enemy_count(world)
	return "光 %d 盞、怪 %d 隻" % [world_view.lights_on_screen(camera_rig.camera), shown]


# 遊玩紀錄的連線數據（ui/run_log.gd）；單機回傳空的
func _net_report() -> Dictionary:
	if mode == Mode.SINGLE:
		return {}
	var out := {"role": "房主" if mode == Mode.HOST else "客戶端", "players": world.players.size()}
	if net_client != null:
		out.rtt_ms = net_client.rtt_ms
		out.snapshot_gap_max_ms = net_client.snapshot_gap_max_ms
		out.layout_mismatch = net_client.layout_mismatch
		out.stalls = net_client.stalls
		out.stall_count = net_client.stall_count
	if net_host != null:
		out.input_gap_max_ms = net_host.input_gap_max_ms
	return out


# 場地與環境光跟著 World 的地形：換層、換種子（房主 next_floor / reset、客戶端 sync_floor）時重建
func _sync_arena() -> void:
	if arena_view.layout_key == world.layout_key:
		return
	arena_view.layout_key = world.layout_key
	var t0 := Time.get_ticks_usec()
	var theme: StringName = world.map.get("theme", &"graveyard")
	var doors := []
	for d: Dictionary in DigEvent.doors(world):
		doors.append({"pos": MapDefs.to_world(world.map, d.at), "side": d.side})
	arena_view.build(world.half_extents, world.terrain, theme, doors, hash(world.layout_key), world.map.get("edge_blocks", 0), world.dice != null)
	if hud != null:   # 開場第一次建場時介面還沒建好（之後換關會再建一次）
		hud.dice_panel.set_ground_theme(theme)
	world_view.apply_theme(theme)
	if perf != null:   # 換小關 / 換層的卡頓拆成模擬（換關那一步，perf hitch 的 logic）與這裡的場地重建
		print("perf arena_build t=%.2f ms=%.1f blocks=%d" % [world.stats.time, (Time.get_ticks_usec() - t0) / 1000.0, world.terrain.blocks.size()])


func _use_world(w: World) -> void:
	if w != world:
		world.clear()
	world = w
	world_view.clear_views()
	hud.setup(world, camera_rig.camera)
	hud.set_local_peer(_local_peer)
	world_view.local_peer = _local_peer
	sound.setup(world)
	sound.local_peer = _local_peer   # 音效距離衰減以本機角色為準（v0.44.0）


func _open_menu(open: bool) -> void:
	if is_at_title:
		is_menu_open = false   # 從主選單開房 / 加入：大廳就顯示在主選單的多人頁
		return
	if mode == Mode.SINGLE:
		is_menu_open = false
		set_paused(open)
		return
	is_menu_open = open or is_in_lobby
	hud.show_menu(is_menu_open, "連線大廳" if is_in_lobby else "選單", "" if is_in_lobby else "按 Esc 關閉（連線中遊戲不會暫停）")


func _refresh_net_panel() -> void:
	var state := &"single"
	if mode == Mode.HOST:
		if not net.is_active():
			state = &"connecting"   # 網頁版：還在向配對伺服器註冊房號
		else:
			state = &"lobby_host" if is_in_lobby else &"playing"
	elif mode == Mode.CLIENT:
		# 網頁版的 WebRTC 在連上前就有自己的 peer id，所以也看「收到房主的大廳名單了沒」
		if not net.is_active() or net.local_peer_id() == World.HOST_PEER_ID or net.lobby_peers.is_empty():
			state = &"connecting"
		else:
			state = &"lobby_client" if is_in_lobby else &"playing"
	var peers: Array = net.lobby_peers.duplicate()
	peers.sort()
	hud.net_panel.room_code = net.room_code
	hud.net_panel.show_state(state, peers, net.local_peer_id(), _net_message, net.lobby_choices)
	if state == &"lobby_host" or state == &"lobby_client":
		var room := "房號 %s" % net.room_code if hud.net_panel.method == &"room" else "區網"
		var code := net.room_code if hud.net_panel.method == &"room" else ""
		hud.class_select.show_lobby(state, peers, net.local_peer_id(), net.lobby_choices, net.difficulty(), "%s（%d / %d 人）" % [room, peers.size(), Config.NET.max_players], code, net.lobby_friendly_fire)
	elif hud.class_select.mode != &"single":
		hud.class_select.close()


# ───────── 主迴圈 ─────────

func _physics_process(_delta: float) -> void:
	_stepped_this_tick = false
	input_collector.enabled = not (is_at_title or is_menu_open or is_paused or hud.net_panel.is_typing())
	var shown := net_client.world if mode == Mode.CLIENT and net_client != null else world
	hud.can_retry = mode != Mode.CLIENT
	input_collector.vote_pending = input_collector.enabled and shown.event.in_vote(shown, _local_peer)
	if mode == Mode.CLIENT:
		_client_physics()
	else:
		_authority_physics()


func _authority_physics() -> void:
	if is_paused or is_in_lobby or is_at_title:
		input_collector.consume_latched()   # 暫停中的點擊與按鍵不留到繼續之後
		return
	# 通關慢動作：真實時間照走，邏輯時間放慢到 5%，每步仍是 FIXED_DT（v0.18.3 起只剩打倒 Boss 時用；一般命中改成畫面層的命中定格）
	_sim_accumulator += Config.FIXED_DT * world.consume_hit_stop(Config.FIXED_DT)
	while _sim_accumulator >= Config.FIXED_DT - 1e-9:
		_sim_accumulator -= Config.FIXED_DT
		var cmds := net_host.take_cmds() if net_host != null else {}
		cmds[World.HOST_PEER_ID] = input_collector.build_cmd(world.tick + 1)
		var t0 := Time.get_ticks_usec()
		world.step(cmds, Config.FIXED_DT)
		if in_weapon_test:
			_update_practice_meter()
		if args.loot_test:
			DebugTools.loot_test_step(world, local_player())
		if args.flame_test:
			DebugTools.flame_test_step(world)
		if args.stage_hop > 0.0:
			DebugTools.stage_hop_step(world, args.stage_hop)
		var t1 := Time.get_ticks_usec()
		input_collector.consume_latched()
		GameEvents.emit_all(world.events)
		if perf != null:
			perf.add_step(t1 - t0, _elapsed, Time.get_ticks_usec() - t1)
		if mode == Mode.HOST:
			_broadcast_step()
		_stepped_this_tick = true


# 房主：事件每步送（reliable）、快照每 snapshot_interval 步送（unreliable）
func _broadcast_step() -> void:
	if not world.events.is_empty():
		net.send_events(world.run_id, world.tick, world.events.duplicate())
	if world.tick % Config.NET.snapshot_interval == 0:
		var snaps := net_host.snapshots()
		for peer_id: int in snaps:
			net.send_snapshot(peer_id, snaps[peer_id])


func _client_physics() -> void:
	if net_client == null:
		input_collector.consume_latched()
		return
	var events := net_client.step(input_collector.build_cmd(0), Config.FIXED_DT)
	input_collector.consume_latched()
	net.send_inputs(net_client.outgoing_inputs())
	GameEvents.emit_all(events)
	_stepped_this_tick = true


func _process(delta: float) -> void:
	var frame_seconds := _frame_clock.tick(delta)
	if perf != null:
		perf.log_hitch(frame_seconds, _elapsed, _warming)
	var alpha := Engine.get_physics_interpolation_fraction() if _stepped_this_tick else 1.0
	var step := 0
	if _spectate != 0 and not is_menu_open and not hud.is_stats_panel_open():
		if Input.is_action_just_pressed(&"attack") or Input.is_action_just_pressed(&"move_left"):
			step = -1
		elif Input.is_action_just_pressed(&"special") or Input.is_action_just_pressed(&"move_right"):
			step = 1
	_update_spectate(step)
	var me := local_player()
	hud.revive_button.visible = in_weapon_test and me != null and (me.is_dead or me.is_downed)
	_sync_arena()
	arena_view.update_cut(hud.dice_panel.tray_cut(), delta)   # 骰子模式擲骰時，骰盤底下的牆、樹壓平
	var t0 := Time.get_ticks_usec()
	world_view.sync(world, alpha, delta)
	if perf != null:
		# 這一幀第一次畫的東西，成本（編譯著色器、產生字形）會算在下一幀的 delta 裡
		perf.prev_first = world_view.first_seen + world_view.effects.first_seen
		perf.prev_sync_usec = Time.get_ticks_usec() - t0
		perf.prev_created = world_view.created
	world_view.created = 0
	world_view.first_seen.clear()
	world_view.effects.first_seen.clear()
	if _warming and not world_view.is_warming_up():
		_warming = false
		hud.set_loading(false)
		hud.dice_panel.end_warm_up()
		if perf != null:
			perf.mark("warm_done")
	if perf != null:
		perf.add_frame(frame_seconds, Time.get_ticks_usec() - t0, _elapsed)
	world_view.profile = perf != null and perf.recording(_elapsed)
	var tray: Variant = hud.dice_panel.camera_focus()   # 骰子模式擲骰：鏡頭轉到戰場旁的骰盤（放慢時推近那一顆）；倒數時回到自己
	if tray != null:
		var focus := hud.dice_panel.table.focus_point() != null
		var rate := DiceDefs.SUSPENSE_CAM_RATE if focus else DiceDefs.TRAY_CAM_RATE   # 醞釀：最後一顆通常只剩不到半秒（正常速度）就停，推近要快，不然推到了它也停了；平常慢慢轉過去
		_tray_return = DiceDefs.TRAY_RETURN_TIME
		camera_rig.follow(tray, delta, false, rate)
		camera_rig.zoom(DiceDefs.TRAY_VIEW_FOCUS if focus else DiceDefs.TRAY_VIEW, delta, rate)
		camera_rig.tilt(deg_to_rad(args.dice_tilt) if args.dice_tilt > 0.0 else DiceDefs.TRAY_ELEVATION, delta)
	else:
		var back := DiceDefs.TRAY_CAM_RATE if _tray_return > 0.0 else 1.0   # 擲完轉回自己：也慢慢轉回來
		_tray_return = maxf(0.0, _tray_return - delta)
		camera_rig.follow(_player_view_position(alpha), delta, false, back)
		camera_rig.zoom(Config.CAMERA.view_half_height * 2.0, delta, back)
		camera_rig.tilt(Config.CAMERA.elevation, delta)
	_check_auto_quit(delta)


# 觀戰（規則見 WorldView.spectate_target）：step = −1 換上一位（滑鼠左鍵、A）、+1 下一位（右鍵、D）；
# 視野、鏡頭、場上文字跟著換人，房主也改送他附近的實體（InputCmd.spectate）；復活後回到自己
func _update_spectate(step := 0) -> void:
	_spectate = WorldView.spectate_target(world, _local_peer, _spectate, step)
	world_view.spectate_peer = _spectate
	input_collector.spectate = _spectate
	hud.set_spectating(_spectate)


func _player_view_position(alpha: float) -> Vector3:
	var player: Player = world.players.get(_spectate) if _spectate != 0 else local_player()   # 觀戰時鏡頭跟著隊友
	if player == null:
		return Vector3.ZERO
	var p := player.prev_pos.lerp(player.pos, alpha)
	return Vector3(p.x, 0.0, p.y)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_echo():
		return
	if is_at_title and not event.is_action_pressed(&"mute"):
		return   # 主選單的按鍵由 MainMenu / ClassSelect 自己收（WASD 選、F 按，MenuNav）；M 靜音照常
	if event.is_action_pressed(&"pause"):
		if in_weapon_test:
			leave_weapon_test()   # 武器測試場：Esc 直接回主選單
		elif mode == Mode.SINGLE:
			set_paused(not is_paused)
		elif not is_in_lobby:
			_open_menu(not is_menu_open)
	elif event.is_action_pressed(&"restart"):
		var player := local_player()
		if mode != Mode.CLIENT and (world.is_over or world.is_defeated or player == null or player.is_dead):
			restart()
	elif event.is_action_pressed(&"retry_stage"):
		retry_stage()
	elif event.is_action_pressed(&"mute"):
		sound.toggle_mute()
		_emit_muted()
	elif event.is_action_pressed(&"debug_hitbox"):
		world_view.show_hitboxes = not world_view.show_hitboxes
	elif event.is_action_pressed(&"stats_panel") and not (is_paused or is_menu_open):   # 暫停 / 選單開著時不開關（2026-10-27 使用者回報）
		# Tab 同時開關背包與屬性面板（v0.27.0 使用者決定，取代 I）；開著時不暫停、角色照常移動，滑鼠只給背包用
		hud.toggle_stats_panel()
		hud.inventory_panel.visible = hud.is_stats_panel_open() and not hud.bag_hidden()
		input_collector.mouse_captured = hud.inventory_panel.visible
	elif mode != Mode.SINGLE:
		return   # 以下除錯鍵直接改模擬狀態、不經過 InputCmd，單機才有
	elif event.is_action_pressed(&"practice_hold"):
		_toggle_enemies_hold()
	elif event.is_action_pressed(&"debug_speed"):
		DebugTools.toggle_speed(local_player())
	elif event.is_action_pressed(&"debug_item"):
		debug_tools.add_next_item(world, local_player())
	elif event.is_action_pressed(&"debug_clear_items"):
		DebugTools.clear_items(local_player())


# 靜音狀態給 HUD 顯示（開場時也送一次：上次關遊戲前可能是靜音）
func _emit_muted() -> void:
	GameEvents.event_emitted.emit("audio:muted", {"name": "audio:muted", "muted": sound.is_muted})


func _on_event(name: String, payload: Dictionary) -> void:
	if name == "coins:gained":
		profile.add_coins(payload.amount)   # 多人時全員各拿一份：每台電腦收到同一個事件，各自存自己的
	if name == "camera:shake":
		# 玩家被打的震動只給那位玩家（player_id）；Boss 招式、通關等照常
		var me := local_player()
		if not payload.has("player_id") or (me != null and payload.player_id == me.id):
			camera_rig.shake(payload.amount, payload.duration)
	world_view.on_event(name, payload)


# 切到其他視窗時自動暫停（單機才會），避免回來時已經被打死
func _notification(what: int) -> void:
	if args != null and (args.pose_test != "" or args.anim_viewer):   # 動作表、動畫檢視器沒有遊戲可以暫停
		return
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and args.run_seconds <= 0.0:
		set_paused(true)
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_game()   # auto_accept_quit 關掉了：關視窗也先停音效再結束


func _check_auto_quit(delta: float) -> void:
	if args.run_seconds <= 0.0:
		return
	if is_in_lobby or (mode == Mode.CLIENT and net_client == null):
		# 連線時從開始遊戲才計時；一直沒開始（大廳截圖）也在 --seconds 後結束
		_lobby_elapsed += delta
		if _lobby_elapsed < args.run_seconds:
			return
	else:
		_elapsed += delta
		var me := local_player()
		if _start_pos == Vector2.INF and me != null:
			_start_pos = me.pos   # 開始遊戲後自己角色的第一個位置（結束時印出移動了多遠）
		for a in world.allies:   # 連線檢查用（G）：這一局看過的玩家方骷髏僕從（結束時不一定還活著）
			_allies_seen[a.id] = true
	if args.auto_move_seconds > 0.0 and _elapsed >= args.auto_move_seconds:
		input_collector.auto_move = Vector2.ZERO
	if args.dice_encounter > 0.0 and world.dice != null:
		_debug_dice_encounter()
	if args.auto_dice_roll > 0.0:
		_auto_dice_roll()
	if _elapsed < args.run_seconds and _lobby_elapsed < args.run_seconds:
		return
	args.run_seconds = 0.0
	var player := local_player()
	if player != null:
		print("tick=%d player_pos=(%.2f, %.2f) hp=%.0f weapon=%s action=%s wave=%d enemies=%d projectiles=%d kills=%d" % [
			world.tick, player.pos.x, player.pos.y, player.hp, player.weapon_id, player.action.current_name,
			world.stats.wave, world.enemies.size(), world.projectiles.size(), world.stats.kills])
	# 連線檢查用：每位玩家（依 peer id）的位置，房主與客戶端各印一行比對
	var line := "players mode=%d" % mode
	var peers: Array = world.players.keys()
	peers.sort()
	for peer_id: int in peers:
		var p: Player = world.players[peer_id]
		line += " %d=(%.3f,%.3f)" % [peer_id, p.pos.x, p.pos.y]
	print(line)
	# 連線檢查用（G 道具）：玩家方的骷髏僕從、追蹤鬼火的數量，每位玩家的護盾（占最大生命的比例）
	var items_line := "items allies_seen=%d allies=%d wisps=%d" % [_allies_seen.size(),
		world.allies.filter(func(e: Entity) -> bool: return not e.is_dead).size(),
		world.projectiles.filter(func(e: Entity) -> bool: return (e as Projectile).homing > 0.0).size()]
	for peer_id: int in peers:
		items_line += " shield%d=%.3f" % [peer_id, (world.players[peer_id] as Player).anim.get("shield", 0.0)]
	print(items_line)
	var me := local_player()
	var moved := me.pos.distance_to(_start_pos) if me != null and _start_pos != Vector2.INF else -1.0
	print("state title=%d paused=%d input=%d effects_paused=%d self_moved=%.2f" % [int(is_at_title), int(is_paused), int(input_collector.enabled), int(world_view.effects.paused), moved])
	if net_client != null:
		print("net corrections=%d max_error=%.4f" % [net_client.corrections, net_client.max_error])
	if world.dice != null:   # 連線檢查用：本機桌上朝上的面、模擬層（客戶端是快照）每人的面、收到幾段隊友的擲骰錄影
		var dice_line := "dice phase=%s frames_in=%d replays=%d replayed=%s table=%s cam=%.1f focus=%s" % [world.dice.phase, _dice_frames_in, hud.dice_panel.table.replays_done, hud.dice_panel.table.replayed_faces, hud.dice_panel.table.up_faces(), camera_rig.camera.size, hud.dice_panel.table.focus_point() != null]
		for peer_id: int in world.dice.states:   # 照座位印（客戶端先結束離線了，房主這邊的座位還在）
			var seat: DiceRun.Seat = world.dice.states[peer_id]
			dice_line += " face%d=%s seq%d=%d" % [peer_id, seat.face, peer_id, seat.roll_seq]
		print(dice_line.replace(", ", ","))   # 陣列裡不留空白，檢查才好照空白切
	var boss: Enemy = world.entities.get(world.boss_id)
	if boss != null:
		print("boss state=%s hp=%.0f" % [boss.fsm.current_name if boss.fsm else &"", boss.hp])
	if perf != null:
		print("perf settings %s" % hud.settings_panel.video_text())   # 開場就印會被 release.mjs 當成遊戲開始跑
		perf.print_report(world, world_view)
	if args.screenshot_path != "":
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(args.screenshot_path)
		print("screenshot: ", args.screenshot_path)
	if mode != Mode.SINGLE:
		# 連線時晚 1 秒才結束：另一個程序也印完之前不要斷線（斷線會移除角色）
		await get_tree().create_timer(1.0).timeout
	quit_game()


# 結束程式（離開遊戲按鈕、關視窗、自動驗證跑完）：先停音效、等音效伺服器放掉播放物件再結束，
# 直接 quit 時還在播的音效會被回報「ObjectDB instances leaked」
func quit_game() -> void:
	sound.stop_all()
	await get_tree().create_timer(QUIT_AUDIO_DELAY, true, false, true).timeout
	get_tree().quit()
