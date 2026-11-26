# 模擬核心：持有所有實體、CD、隨機數與事件，step() 推進一個固定步（只在權威端執行）
class_name World
extends RefCounted

const HOST_PEER_ID := 1   # 房主；單機時唯一的玩家也是 1
const TIME_EPSILON := 1e-6

var tick := 0
var rng := RandomNumberGenerator.new()
var cooldowns := CooldownManager.new()
var events: Array[Dictionary] = []   # 本步事件，只放 id 與數值，才能透過網路傳送
var hitboxes: Array[Dictionary] = [] # 本步出現的攻擊判定（sim/hitbox.gd 記錄；畫面層 F2 顯示用，不影響模擬）
var entities: Dictionary = {}        # id -> Entity
var players: Dictionary = {}         # peer_id -> Player
var player_classes: Dictionary = {}  # peer id → 職業（F2，ClassDefs）；reset 不清，重新開始照舊
var difficulty_mode: StringName = EventDefs.DEFAULT_MODE   # 選角畫面選的難度（EventDefs.MODES）；reset 不清，重新開始照舊
var friendly_fire: bool = Config.NET.friendly_fire   # 誤傷：大廳房主選（NetSession.lobby_friendly_fire）；reset 不清
var dice: DiceRun = null   # 骰子模式（DiceRun，docs/系統說明.md §55）：設定頁或 --game-mode=dice 開（連線照房主）；null = 一般模式；reset 不清（DiceRun.reset 重來）；客戶端照快照建
var bag_mode: StringName = BagDefs.MODE_BAGS   # 背包模式（袋子分開 / 背包合併）：設定頁或 --bag-mode 決定，房主的為準；客戶端從快照的背包拿，不用這個；reset 不清
var player_list: Array[Player] = []  # 同 players.values()（加入順序），每步大量查詢時不必每次配置新陣列（D5）
var enemies: Array[Entity] = []
var allies: Array[Entity] = []       # enemies 裡隊伍是玩家方的（G6 骷髏僕從）：怪的攻擊只要多看這幾隻，不必掃全部 enemies
var ghosts: Array[Player] = []       # 冤魂（死者裝備的複製、怪物方、電腦操作，GhostBrain）：不在 players / enemies 裡，Combat.hostiles_of 另外加
var projectiles: Array[Entity] = []
var torches: Array[Entity] = []     # 插在地上的火把（F8，sim/torch.gd）
var zones: Array[Dictionary] = []   # 地上的持續區域（F7 聖光圈，GroundZones）
var chests: Array[Entity] = []       # 寶箱（D3）
var pickups: Array[Entity] = []      # 掉在地上的道具（D3）
var relics: Array[Entity] = []       # 地上的遺物（Build 改版第 6 步：祭壇 / 石棺、Boss 的獎勵）
var forges: Array[Entity] = []       # 鍛造祭壇（Build 改版第 8 步，sim/forge.gd）
var delayed: Array[Dictionary] = []  # 技能晚一點才發生的效果（SkillBehaviors.later，只在權威端）：{ t, owner_id, fn }
var coins: Array[Entity] = []        # 掉在地上的金幣（v0.45，sim/coin.gd）
var souls := 0                        # 共用的靈魂（局內貨幣，D3）：殺怪賺、開祭壇 / 石棺花
var debug_drop_all := false          # 除錯（--loot-test）：每隻怪死掉都掉武器
var soul_carry := 0.0                 # 靈魂道具多給的小數部分（G1：小怪一隻只給 2，+15% 要累積才湊得到 1）
var run_coins := 0                   # 本局拿到的金幣（v0.45，局外貨幣）：多人時是每人各自拿到的數量（全員一樣）；Profile 存累計
var coin_rng := RandomNumberGenerator.new()   # 掉金幣專用的亂數：不動 rng 的序列，怪群、寶箱、武器掉落維持原樣
var packs: Array[Dictionary] = []    # 地圖預放的怪群（D5）：{ center, ids, awake }，只在權威端
var _noise: Array[Vector3] = []      # 最近 PACKS.notice_every 步的打鬥聲 [x, y, tick]（_update_packs 給休眠的怪群聽）
var spawn_packs := true              # reset 時是否散放怪群（地圖要有 "packs": true；check.gd 大部分檢查關掉）
var stats := {"wave": 0, "kills": 0, "time": 0.0}
var is_over := false                 # 通關後為 true（挖墳事件的地圖沒有通關，一層一層往下）
# 挖墳事件與層數（D6，sim/dig_event.gd）：每層基礎難度 = (層數 − 1) × DIFFICULTY.per_floor
var floor_num := 1
# 小關（地圖改版，sim/map_gen.gd）：產生地圖的這一層正在第幾小關（1 ~ MapGenDefs.STAGES 的最後一關）；0 = 這層的地圖不分小關
var stage_num := 0
var base_difficulty := 0.0
var event := DigEvent.new()
var hit_stop_timer := 0.0            # 剩餘的整體放慢（真實秒數），由主迴圈換算成時間縮放；v0.18.3 起只有打倒 Boss 時使用（一般命中改成畫面定格）
# 地圖（D1，defs/map_defs.gd）：場地大小、地形、尋路格子、出生點；每層的地圖照 MapDefs.floor_map，客戶端看快照的層數換成同一張
const PACK_ID_BASE := 1 << 30   # 怪群成員的 id 從這裡開始（每層每小關 PACK_ID_STRIDE 個），不跟照順序給的 id 撞
const RELIC_SPOT_TICKS := 12     # 每幾步看一次遺物有沒有被人看到（_spot_relics，只給小地圖）
const PACK_ID_STRIDE := 1024
const PACK_ID_STAGES := 8       # 每層留幾個小關的 id 區段
var _changing_floor := false
var run_stats := RunStats.new()     # 這一局每位玩家的統計（結算畫面用；權威端每步記，結算事件帶給客戶端）
var stage_tries := 0                 # 這一局「同一關重來」幾次（開發用，retry_stage）：快照帶給客戶端，客戶端照它重生本機的休眠怪群
var _stage_save := {}                # 進這一關時的存檔：{ souls, reward, builds: peer_id → Player.save_build() }（save_stage）
var layout: Dictionary = {}   # 這一局這一層的地形（MapDefs.layout）：blocks、開的門 doors、每格的區塊 zones
var layout_key := []          # 地形是照什麼建的（_layout_key_for）：畫面層比對它決定要不要重建場地
var _prebuilt: Dictionary = {}     # 先拼好的下一小關（prebuild_stage）：{ key: [地圖, 層, 小關, 種子], map }；load_map 用掉就清
var pack_digest := 0   # 這一層怪群的檢查碼（Spawner.spawn_packs 用生成的值算）：房主放進快照，客戶端比對本機算出來的
var run_seed := 0   # 這一局的種子（reset 傳入）：每層的配置（怪群、寶箱）用 floor_rng 從它算出來，客戶端從快照拿來顯示
var web_count := 0   # 蜘蛛網的編號（GroundZones.add_web；畫面燒掉時用來找網）
var map_id: StringName
var map: Dictionary
var half_extents := Vector2.ZERO     # 場地的一半大小（世界原點在中央）
var terrain: Terrain
var nav: Nav                         # 小怪用的尋路格子；Boss 用 nav_large（nav_for 依半徑選）
var nav_large: Nav
var spawn_point := Vector2.ZERO
var spawner := Spawner.new()
var boss_id := 0                     # 目前的 Boss（0 = 沒有），HUD 的 Boss 血條用
var victory_timer := 0.0
var is_defeated := false             # 全員倒下（已發出 game:defeat）
var practice := false                # 武器測試場（main.gd 設、reset 不清）：死了不結算，等測試面板的立即復活（Practice）
var practice_cheats := {}            # 武器測試場的作弊開關（Practice.CHEATS 的 key → true），每步開頭套用（Practice.apply_cheats）
var practice_stage := Vector2i(1, 1) # 武器測試場生怪照第幾層（x）第幾小關（y）的成長（Practice.stage_mul）
var attack_quota: Dictionary = Config.ATTACK_QUOTA.duplicate()   # 小怪的出手名額（AttackQuota；自動試玩 --quota 會改）
var attack_counts := {}              # AttackQuota 這一步數到的：{ tick, by: { 玩家 id: { melee, ranged, unseen } } }
var enemies_hold := false            # 武器測試場：怪物停手（Enemy.update 回到主狀態時改站著；招式出到一半照樣做完）
# 連線（docs/系統說明.md §8）：房主 / 單機為權威端；客戶端的 World 只是快照的鏡像，加上本機預測自己的角色（不扣血、不產生實體）
var is_authority := true
var run_id := 0                      # 每次 reset 加 1：客戶端靠它知道房主重新開始了
# 正在更新哪位玩家（peer id；0 = 不是玩家的動作）：這段期間的事件標上 actor，客戶端丟掉自己已經預測播過的
var event_actor := 0
# 延遲補償（v0.38.0，房主開了才記）：每步結束記下敵人與玩家的位置；更新某位客戶端玩家時 rewind_tick = 他畫面上的時間，
# 他的近戰判定（Hitbox.query）就用那時的位置——他看到打中就是打中。只補償近戰判定，投射物照房主的時間飛
var rewind_enabled := false
var rewind_tick := 0
var _pos_history: Array = []   # [[tick, {id: pos}], ...]，最舊在前，最多 Config.NET.rewind_max_ticks 筆

var _next_id := 1
var _next_weapon_uid := 0   # 武器實例的 uid（全場唯一：武器會在玩家之間經過地上轉手）
var _bodies: Array[Entity] = []


func _init(p_map_id: StringName = Config.WORLD.default_map) -> void:
	load_map(p_map_id)


# 地形 = 地圖的固定部分 + 這一局這一層照種子抽的門與分區（MapDefs.layout，用 floor_rng(&"layout")）：要先設好 run_seed 與 floor_num
# 產生的地圖（generator）：照種子拼出第 stage_num 小關（MapGen），拼不出來就用 FALLBACK_MAP 那張固定的
func load_map(p_map_id: StringName) -> void:
	map_id = p_map_id
	map = MapDefs.get_map(p_map_id)
	if map.has("generator"):
		if stage_num == 0:
			stage_num = MapGenDefs.START_STAGE
		var built: Dictionary = _prebuilt.map if _prebuilt.get("key", []) == [p_map_id, floor_num, stage_num, run_seed] else _build_stage(map, stage_num)
		_prebuilt = {}
		if built.is_empty():
			push_warning("第 %d 層第 %d 小關（種子 %d）產生失敗，改用 %s" % [floor_num, stage_num, run_seed, MapGenDefs.FALLBACK_MAP])
			built = MapDefs.get_map(MapGenDefs.FALLBACK_MAP)
		map = built
	else:
		stage_num = 0
	layout = MapDefs.layout(map, floor_rng(&"layout"))
	if map.has("stage"):
		layout.stage = map.stage
		layout.themes = (map.regions as Array).map(func(r: Dictionary) -> Array: return r.themes)
	layout_key = _layout_key_for(p_map_id)
	half_extents = (map.size as Vector2) / 2.0
	terrain = Terrain.new(MapDefs.world_blocks(map, layout.blocks))
	nav = Nav.new(terrain, half_extents, Config.NAV.margin)
	nav_large = Nav.new(terrain, half_extents, Config.NAV.margin_large)
	spawn_point = MapDefs.to_world(map, map.spawn)
	event.point = MapDefs.to_world(map, map.dig)   # 客戶端不跑 reset，挖墳點在這裡就設好（本機預測要判斷挖不挖得到）


# 換成這一層的地圖（MapDefs.floor_map）與這個種子的地形；地圖、層數、種子都一樣就不重建尋路格子
# 照種子拼出這一層第 stage 小關（跟 floor_rng 同一套種子，先算好或當下算結果一樣）
func _build_stage(base: Dictionary, stage: int) -> Dictionary:
	var plan_rng := RandomNumberGenerator.new()
	plan_rng.seed = hash([run_seed, floor_num, &"chest_plan"])   # 整層共用一份分配：不看小關，每小關算出來都一樣
	var layout_rng := RandomNumberGenerator.new()
	layout_rng.seed = hash([run_seed, floor_num, stage, &"layout"])   # 同 floor_rng(&"layout")（stage_num 不是 0）
	return MapGen.build_map(base, stage, layout_rng, MapGen.chest_plan(plan_rng).get(stage, {}))


# 換小關的過場全黑之後、真的換關之前（DigEvent，EventDefs.LEAVE.prebuild_left）先拼好下一小關的地圖：
# 換關那一步只剩地形、尋路格子與怪群，產生地圖的時間分到前面幾步（畫面一樣是黑的）。只在權威端；客戶端照舊收到換關才算
func prebuild_stage(stage: int) -> void:
	var id := MapDefs.floor_map(map_id, floor_num)
	var base := MapDefs.get_map(id)
	var key := [id, floor_num, stage, run_seed]
	if not base.has("generator") or _prebuilt.get("key", []) == key:
		return
	_prebuilt = {"key": key, "map": _build_stage(base, stage)}


func _load_floor_map(p_floor: int) -> void:
	var id := MapDefs.floor_map(map_id, p_floor)
	if _layout_key_for(id) != layout_key:
		load_map(id)


# 地形由什麼決定：有分區 / 門 / 產生的地圖看 [地圖, 層數, 小關, 種子]，其餘（測試場地）只看地圖
func _layout_key_for(id: StringName) -> Array:
	return [id, floor_num, stage_num, run_seed] if MapDefs.has_layout(MapDefs.get_map(id)) else [id]


# 客戶端：快照的層數或種子變了，換成同一張地圖、同一份地形（只由地圖、層數、種子決定，不另外同步；種子要先設好）
func sync_floor(p_floor: int) -> void:
	floor_num = p_floor
	_load_floor_map(p_floor)


func nav_for(radius: float) -> Nav:
	return nav_large if radius > Config.NAV.large_radius else nav


func reset(seed_value: int, peer_ids: Array[int] = [HOST_PEER_ID]) -> void:
	clear()
	run_seed = seed_value
	floor_num = 1
	stage_num = 0
	_load_floor_map(1)
	tick = 0
	rng.seed = seed_value
	coin_rng.seed = hash([seed_value, &"coin"])
	cooldowns.reset_all()
	stats = {"wave": 0, "kills": 0, "time": 0.0, "floor": 1, "stage": stage_num}
	is_over = false
	hit_stop_timer = 0.0
	boss_id = 0
	victory_timer = 0.0
	is_defeated = false
	event_actor = 0
	rewind_tick = 0
	_pos_history.clear()
	run_id += 1
	spawner.reset()
	_next_id = 1
	_next_weapon_uid = 0
	for peer_id in peer_ids:
		var p := Player.new(self, peer_id)
		p.apply_class(player_classes.get(peer_id, ClassDefs.NONE))
		p.pos = spawn_point
		p.height = terrain.ground_at(spawn_point)
		add_entity(p)
	souls = 0
	soul_carry = 0.0
	run_coins = 0
	floor_num = 1
	base_difficulty = 0.0
	stage_tries = 0
	run_stats.clear()
	if dice != null:
		dice.reset()
	_populate_floor()
	save_stage()
	emit_event("game:restart", {})


# 一層開始時的地圖內容：寶箱、怪群、挖墳事件歸零
# 配置用這一層自己的亂數（floor_rng）：同一個種子每層的怪群與寶箱都一樣，不管前面打了什麼（world.rng 被戰鬥用掉多少）
func _populate_floor() -> void:
	event.reset(self)   # 先歸零：怪群的難度倍率要用這一層的基礎難度；Boss 在這一層的第一步才放（見 DigEvent.update）
	pack_digest = 0
	if dice != null:
		dice.on_stage_start(self)   # 每一關補擲骰次數
	if spawn_packs and map.get("packs", false):
		spawner.spawn_packs(self, floor_rng(&"packs"))
		if is_authority:
			spawner.spawn_wanderers(self, floor_rng(&"wander"))
	_place_chests(floor_rng(&"chests"))


# 怪群成員的 id：第 floor_num 層第 stage 小關第 index 隻（房主與客戶端都用這個，各自生出來才對得上）
static func pack_entity_id(p_floor: int, p_stage: int, index: int) -> int:
	return PACK_ID_BASE + (p_floor * PACK_ID_STAGES + p_stage) * PACK_ID_STRIDE + index


func pack_member_count() -> int:
	var n := 0
	for pk: Dictionary in packs:
		n += (pk.ids as Array).size()
	return n


# 這一層某種配置用的亂數：由 run_seed、層數、用途算出來，每種用途各一條（互不影響）
# 分小關的層每一關各一條（stage_num 進 hash）；不分小關的層照舊
func floor_rng(purpose: StringName) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = hash([run_seed, floor_num, purpose]) if stage_num == 0 else hash([run_seed, floor_num, stage_num, purpose])
	return r


# 寶箱（v0.44.0 隨機放）：每種數量 × 人數倍率；可走、走得到出生點、離出生點 / 挖墳點 / 地圖邊緣 / 其他寶箱夠遠
# 找不到夠遠的位置時，寶箱之間的距離逐步放寬（× 0.5、× 0）
# 鍛造祭壇（forge_count）排在寶箱後面、用同一套規則：寶箱的位置和沒有鍛造祭壇時一樣
func _place_chests(prng: RandomNumberGenerator) -> void:
	if not has_loot():
		return
	if map.has("chest_spots"):
		# 產生的地圖（MapGen）：祭壇與石棺照整層的分配擺；有鐵砧的關在起點旁放鐵砧（遺物的一種，每人用一次）
		for spot: Array in map.chest_spots:
			var chest := Chest.new(self, spot[2], MapDefs.to_world(map, Vector2(spot[0], spot[1])))
			add_entity(chest)
			chests.append(chest)
		if map.has("anvil"):
			drop_relic(&"small", MapDefs.to_world(map, map.anvil), &"anvil")
		return
	var c: Dictionary = LootDefs.CHEST_PLACEMENT
	var tiers: Array[StringName] = []
	var counts: Dictionary = map.get("chest_count", {})
	for tier: StringName in counts:
		for i in int(counts[tier]):
			tiers.append(tier)
	for i in int(map.get("forge_count", 0)):
		tiers.append(&"forge")
	var lim: Vector2 = half_extents - Vector2(c.edge_margin, c.edge_margin)
	var footprint: float = LootDefs.FORGE.radius   # 底面要平的範圍：所有種類裡最大的半徑（位置先抽、種類照順序對應）
	for tier: StringName in LootDefs.CHESTS:
		footprint = maxf(footprint, LootDefs.CHESTS[tier].radius)
	var placed: Array[Vector2] = []
	for gap_mul: float in [1.0, 0.5, 0.0]:
		for attempt in c.attempts:
			if placed.size() >= tiers.size():
				break
			var at := Vector2(prng.randf_range(-lim.x, lim.x), prng.randf_range(-lim.y, lim.y))
			if at.distance_to(spawn_point) < c.min_spawn_distance or at.distance_to(event.point) < c.min_dig_distance:
				continue
			if not nav.is_walkable(at) or not nav.same_region(at, spawn_point) or not _flat_at(at, footprint):
				continue
			if placed.any(func(o: Vector2) -> bool: return o.distance_to(at) < c.min_chest_distance * gap_mul):
				continue
			placed.append(at)
	for i in placed.size():
		if tiers[i] == &"forge":
			var forge := Forge.new(self, placed[i])
			add_entity(forge)
			forges.append(forge)
			continue
		var chest := Chest.new(self, tiers[i], placed[i])
		add_entity(chest)
		chests.append(chest)


# 以 at 為中心、半徑 r 的圓內地面都和中心同高（差不到一階）：祭壇 / 石棺不擺在台階邊緣，不然半邊懸空（使用者回報）
func _flat_at(at: Vector2, r: float) -> bool:
	var g := terrain.ground_at(at)
	for k in 16:
		for rr: float in [0.5, 1.0]:
			if absf(terrain.ground_at(at + Vector2.from_angle(k * TAU / 16.0) * r * rr) - g) > Config.HEIGHT.step:
				return false
	return true


# 目前難度（D6）：沒有挖墳事件的地圖固定 0
func difficulty() -> float:
	if DigEvent.enabled(self):
		return event.difficulty(self)
	return base_difficulty if stage_num > 0 else 0.0


# 這一局已經過了幾個小關（怪物的小關成長，EventDefs.DIFFICULTY.stage_hp）：這一層前面的小關 + 前面每個分小關的層 STAGES 個
func stages_cleared() -> int:
	var n := maxi(stage_num - 1, 0)
	for f in range(1, floor_num):
		if MapDefs.get_map(MapDefs.floor_map(map_id, f)).has("generator"):
			n += MapGenDefs.STAGES.size()
	return n


# 這張地圖是一層一層往下打的（挖墳地圖或小關）：沒有波次，介面顯示層數與難度
func has_floors() -> bool:
	return DigEvent.enabled(self) or stage_num > 0


# 「第 2 層」或分小關的層「1-3」
static func level_name(p_floor: int, p_stage: int) -> String:
	return "%d-%d" % [p_floor, p_stage] if p_stage > 0 else "第 %d 層" % p_floor


# 全員走進出口（D6）：同一張地圖重新來過、基礎難度 +per_floor；玩家保留背包、武器、生命與共用的靈魂
# 地上的東西、敵人、投射物、寶箱全部清掉重新放；有人背著死者的屍體時，死者在新的一層變成冤魂
func next_floor() -> void:
	gain_coins(LootDefs.RUN_COINS.floor_clear_per_floor * floor_num, &"floor")   # 過關的金幣（v0.45）：越後面的層越多
	floor_num += 1
	stage_num = 0   # 新的一層：分小關的地圖從 START_STAGE 開始（load_map）
	_change_level()
	save_stage()
	emit_event("floor:started", {"floor": floor_num, "stage": stage_num, "difficulty": base_difficulty})


# 走進小關出口的門（DigEvent 投票通過）：同一層的下一小關，跟換層一樣清場、換地圖、回出生點；門上的獎勵在新一關開始時給
func next_stage(reward: StringName) -> void:
	stage_num += 1
	_change_level()
	if bag_mode == BagDefs.MODE_MERGED and has_loot():   # 背包合併：過小關每人一輪三選一開格（打開背包點候選）
		for p in player_list:
			p.loadout.offer_unlock(p, rng)
	save_stage(reward)   # 門的獎勵發下去之前存：重來時照原樣再發一次
	_grant_stage_reward(reward)
	emit_event("stage:started", {"floor": floor_num, "stage": stage_num, "difficulty": base_difficulty, "reward": String(reward)})


# ───────── 同一關重來（開發期間方便測試；正式上線前拿掉：這一段、stage_tries、Player.save_build / load_build、HUD 的按鈕）─────────

# 記下每位玩家現在的配置與全隊的靈魂：進新的一關時存（reset、next_floor、next_stage）；
# 開局後才給的起始武器 / 道具（main.restart 的啟動參數）要在給完之後再存一次
func save_stage(reward: StringName = &"") -> void:
	var builds := {}
	for p in player_list:
		builds[p.peer_id] = p.save_build()
	_stage_save = {"souls": souls, "soul_carry": soul_carry, "reward": reward, "builds": builds,
		"run_stats": run_stats.snapshot(), "kills": stats.kills, "time": stats.time}


func can_retry_stage() -> bool:
	return is_authority and not is_over and not _stage_save.is_empty()


# 這一關重來：每位玩家的背包、武器、技能等級、骰子、藥水回到進關時，生命與魔力補滿、全員復活（進關前就死掉的也復活）；
# 靈魂回到進關時；同一層、同一小關、同一個種子重新擺地圖、怪群、寶箱，門的獎勵照原樣再發。
# 擊殺數、時間、每位玩家的統計（run_stats）也回到進關時：結算是「前面過的關 + 這一輪」，重來幾次看 stage_tries
func retry_stage() -> void:
	if not can_retry_stage():
		return
	stage_tries += 1
	souls = _stage_save.souls
	soul_carry = _stage_save.soul_carry
	run_stats.restore(_stage_save.run_stats)
	stats.kills = _stage_save.kills
	stats.time = _stage_save.time
	is_defeated = false
	victory_timer = 0.0
	hit_stop_timer = 0.0
	cooldowns.reset_all()
	for p in player_list:
		if _stage_save.builds.has(p.peer_id):   # 這一關中途才加入的沒有存檔：配置不動
			p.load_build(_stage_save.builds[p.peer_id])
		if p.is_dead or p.is_downed:
			p.resurrect(spawn_point, 1.0)   # 先復活再換關：_change_level 不會把他變成冤魂
		p.buffs.clear()
		p.stun_timer = 0.0
		p.hp = p.max_hp
		p.mana = p.max_mana()
	_change_level()
	_grant_stage_reward(_stage_save.reward)
	emit_event("stage:retried", {"floor": floor_num, "stage": stage_num, "tries": stage_tries})


# 換層與換小關共用：基礎難度、清掉玩家以外的東西、換這一層 / 這一關的地圖、回出生點、重放寶箱與怪群；背著屍體的死者變冤魂
func _change_level() -> void:
	base_difficulty = (floor_num - 1) * EventDefs.DIFFICULTY.per_floor
	stats["floor"] = floor_num
	for e: Entity in entities.values():
		if not e is Player or (e as Player).is_ghost():   # 沒打倒的冤魂也清掉：死者還背在隊友身上，下一關再出現
			e.remove()
	_changing_floor = true   # 整層清掉：客戶端換層時自己清，不必一隻一隻通知
	_remove_dead_entities()
	_changing_floor = false
	packs.clear()
	delayed.clear()
	boss_id = 0
	_load_floor_map(floor_num)
	if stage_num > 0:
		base_difficulty += (stage_num - 1) * EventDefs.DIFFICULTY.per_stage
	stats["stage"] = stage_num
	for p in player_list:
		p.arrive_floor(spawn_point, terrain.ground_at(spawn_point))
	_populate_floor()
	for p in player_list:
		if p.is_dead and not corpse_carrier(p.peer_id).is_empty():
			_spawn_ghost(p)


# 門上的獎勵（MapGenDefs.REWARDS）：遺物放在出生點旁、靈魂全隊共用、骰子每人；空的（一扇門的關）不給
func _grant_stage_reward(reward: StringName) -> void:
	if dice != null:
		if reward != &"":
			dice.door_reward(self, reward)   # 骰子模式：4 選 1 或這一關重擲 +1（DiceDefs.DOOR_REWARDS）
		return
	if not has_loot():
		return
	match reward:
		&"relic", &"skill", &"bag":
			drop_relic(&"big", spawn_point + MapGenDefs.REWARD_DROP, &"item" if reward == &"relic" else reward)
		&"souls":
			var g: int = MapGenDefs.REWARDS.souls.amount
			souls += g
			emit_event("souls:gained", {"amount": g, "pos": spawn_point, "total": souls})
		&"dice":
			for p in player_list:
				p.dice += MapGenDefs.REWARDS.dice.amount


# 通關：延遲 victory_delay 秒後發 game:victory（測試場地打倒 Boss、挖墳地圖最後一層互動完）
func win() -> void:
	if is_over:
		return
	is_over = true
	victory_timer = Config.WORLD.victory_delay
	hit_stop(Config.WORLD.victory_hit_stop)
	emit_event("camera:shake", {"amount": Config.WORLD.victory_shake, "duration": Config.WORLD.victory_shake_duration})


# 背著某位死者屍體的玩家與背包條目 uid；沒有回傳 {}
func corpse_carrier(peer_id: int) -> Dictionary:
	var uid := Player.corpse_uid(peer_id)
	for p in player_list:
		if not p.is_dead and not p.inventory.find(uid).is_empty():
			return {"player": p, "uid": uid}
	return {}


# 冤魂：出生點附近 GHOST.distance 內、走得到的地方（抽到牆裡時就近找的空地也要在範圍內：出生的房間小時會更近）
func _spawn_ghost(dead: Player) -> void:
	var g: Dictionary = EventDefs.GHOST
	var at := spawn_point
	for attempt in 40:
		var a := rng.randf() * TAU
		var c := nav.nearest_walkable(spawn_point + Vector2(sin(a), cos(a)) * rng.randf_range(g.distance[0], g.distance[1]))
		var d := c.distance_to(spawn_point)
		if nav.is_walkable(c) and nav.same_region(c, spawn_point) and d >= g.distance[0] - 0.5 and d <= g.distance[1] + 0.5:
			at = c
			break
	var ghost := Player.make_ghost(self, dead)
	ghost.pos = at
	ghost.height = terrain.ground_at(at)
	ghost.facing = atan2(spawn_point.x - at.x, spawn_point.y - at.y)   # 面向出生點（玩家那邊）
	add_ghost(ghost)
	emit_event("ghost:spawned", {"player_id": dead.id, "ghost_id": ghost.id, "pos": at})


# 加入冤魂（客戶端沿用房主的 id）
func add_ghost(g: Player, p_id: int = 0) -> Player:
	add_entity_with_id(g, p_id if p_id > 0 else _next_id)
	ghosts.append(g)
	return g


# 冤魂被打倒：死者在冤魂的位置復活（裝備照舊，冤魂只是複製），背包裡的屍體消失
func on_ghost_defeated(ghost: Player) -> void:
	var dead: Player = players.get(ghost.ghost_of)
	if dead == null or not dead.is_dead:
		return
	var carrier := corpse_carrier(dead.peer_id)
	if not carrier.is_empty():
		(carrier.player as Player).remove_item(carrier.uid)
	dead.resurrect(ghost.pos, EventDefs.GHOST.revive_hp_ratio)


# 實體與 World 互相參照（RefCounted 循環），移除時必須 detach() 才會釋放
func clear() -> void:
	for e: Entity in entities.values():
		e.detach()
	events.clear()
	hitboxes.clear()
	entities.clear()
	players.clear()
	player_list.clear()
	ghosts.clear()
	enemies.clear()
	allies.clear()
	projectiles.clear()
	torches.clear()
	zones.clear()
	chests.clear()
	pickups.clear()
	relics.clear()
	forges.clear()
	delayed.clear()
	coins.clear()
	packs.clear()


func add_entity(e: Entity) -> Entity:
	return add_entity_with_id(e, _next_id)


# 客戶端的鏡像實體沿用房主給的 id（_next_id 只在權威端遞增）
func add_entity_with_id(e: Entity, p_id: int) -> Entity:
	e.id = p_id
	_next_id = maxi(_next_id, p_id + 1)
	e.prev_pos = e.pos
	e.prev_facing = e.facing
	e.prev_height = e.height
	entities[e.id] = e
	if e is Player and not (e as Player).is_ghost():
		players[e.peer_id] = e
		player_list.assign(players.values())
	elif e is Enemy:
		e.on_added()
	return e


func add_enemy(e: Enemy, p_id: int = 0) -> Enemy:
	if p_id > 0:
		add_entity_with_id(e, p_id)
	else:
		add_entity(e)
	enemies.append(e)
	if e.team == &"player":
		allies.append(e)
	if e.is_boss():
		boss_id = e.id
	if dice != null:
		dice.on_enemy_added(e)   # 骰子模式：打到一半生在霧牆內的也算這一場
	return e


# 客戶端：快照裡已經沒有的實體立刻移除（權威端照常走 is_removed → _remove_dead_entities）
func remove_entity_now(p_id: int) -> void:
	var e: Entity = entities.get(p_id)
	if e == null:
		return
	e.is_removed = true
	_remove_dead_entities()


func first_alive_player() -> Player:
	for p in player_list:
		if not p.is_dead:
			return p
	return null


# killer_id：打死牠的實體（投射物算發射者）；是玩家時套他的靈魂道具（G1 錢袋、G2 貪婪之手），多給的小數累積到湊滿 1
func on_enemy_died(e: Enemy, killer_id: int = 0) -> void:
	if e.team == &"player":
		return   # 骷髏僕從（G6）倒下：不算擊殺、不給東西
	stats.kills += 1
	if dice != null:
		dice.on_enemy_died(self, e)
		_drop_enemy_weapon(e, false)   # 骰子模式只掉武器（帶自己的骰子）；沒有靈魂、金幣、袋子（啃食群的靈魂也不給）
		return
	_pack_looted(e)
	var g := 0 if e.no_souls else int(LootDefs.KILL_SOULS.get(e.type, 0))
	var killer: Entity = entities.get(killer_id)
	if g > 0 and killer is Player:
		soul_carry += g * (ItemEffects.soul_mul(killer as Player, e) - 1.0)
		var extra := floori(soul_carry)
		soul_carry -= extra
		g = maxi(0, g + extra)
	if g > 0:
		souls += g
		emit_event("souls:gained", {"amount": g, "pos": e.pos, "total": souls})
	# 局外金幣（v0.45）：極低機率掉 1 枚；召喚出來的不掉（和靈魂一樣避免刷）
	var coin_chance: float = LootDefs.RUN_COINS.drop_chance.get(e.type, 0.0)
	if not e.no_souls and coin_chance > 0.0 and coin_rng.randf() < coin_chance:
		drop_coin(e.pos)
	# 菁英怪（魔法 / 稀有）掉觸發袋：種類看怪（BagDefs.ELITE_BAG，沒列的隨機），召喚出來的不掉
	# 背包合併模式沒有袋子掉落：同樣的機率改掉一把武器（許家慶 2026-11-06）
	var bag_chance: float = BagDefs.ELITE_DROP.get(e.rarity, 0.0)
	var elite_weapon := false
	if not e.no_souls and bag_chance > 0.0 and rng.randf() < bag_chance:
		if bag_mode == BagDefs.MODE_MERGED:
			elite_weapon = true
		else:
			var kinds: Array = BagDefs.BAGS.keys()
			var kind: StringName = BagDefs.ELITE_BAG.get(e.type, kinds[rng.randi_range(0, kinds.size() - 1)])
			drop_item(BagDefs.BAGS[kind].item, e.pos)
	_drop_enemy_weapon(e, elite_weapon)


# 武器掉落（D4）：多人時也只掉一把（房主產生一個實體，先撿先得）；機率照層數，召喚出來的不掉（不然召喚者不死就能一直刷）
# 骰子模式：掉下來的武器帶自己的骰子（DiceRun.make_weapon_dice：開局骰子，稀有度決定幾顆多一面技能）
func _drop_enemy_weapon(e: Enemy, forced: bool) -> void:
	var chance: float = 1.0 if debug_drop_all or forced else (0.0 if e.no_souls else WeaponDropDefs.drop_chance(e.type, floor_num))
	if chance > 0.0 and (chance >= 1.0 or rng.randf() < chance):
		var source := &"boss" if e.is_boss() else &"minion"
		var bases := WeaponDropDefs.bases()
		var base := bases[rng.randi_range(0, bases.size() - 1)]
		var inst := WeaponDropDefs.make(new_weapon_uid(), base, WeaponDropDefs.roll_rarity(source, rng, team_treasure()), rng)
		if dice != null:
			DiceRun.make_weapon_dice(inst)
		drop_weapon(inst, e.pos)
		emit_event("weapon:dropped", {"uid": String(inst.uid), "base": String(base), "rarity": String(inst.rarity), "pos": e.pos})


# 有沒有背包的東西可拿（寶箱、祭壇、石棺、Boss 的遺物、殺怪的靈魂、金幣、袋子）：骰子模式沒有背包，全部不給（§55；門與武器另外給）
func has_loot() -> bool:
	return dice == null


# 殺怪掉落用全隊最高的尋寶（F1，Claude 暫定）：擊殺者常常是投射物、追不到是誰，靈魂本來也是全隊共用
func team_treasure() -> float:
	var best := 0.0
	for p in player_list:
		best = maxf(best, p.stats.value(&"treasure"))
	return best


func new_weapon_uid() -> StringName:
	_next_weapon_uid += 1
	return StringName("w%d" % _next_weapon_uid)


# 隊友的屍體（D6）：一般的地上物件，撿起來進背包（Player.add_corpse）
func drop_corpse(peer_id: int, at: Vector2) -> ItemPickup:
	var pickup := drop_item(&"corpse", at)
	pickup.corpse_of = peer_id
	return pickup


func drop_weapon(inst: Dictionary, at: Vector2) -> ItemPickup:
	return drop_item(inst.base, at, inst)


# 道具 / 武器掉在地上（開寶箱、殺怪、從背包丟出）；客戶端不產生（等快照）
# 放一個遺物（tier：祭壇 small / 石棺 big 的稀有度機率；kind 見 Relic 的 relic_kind）
func drop_relic(tier: StringName, at: Vector2, kind: StringName = &"item") -> Relic:
	var r := Relic.new(self, tier, nav.nearest_walkable(at), kind)
	if is_authority:
		add_entity(r)
		relics.append(r)
	return r


func drop_item(item_id: StringName, at: Vector2, weapon: Dictionary = {}) -> ItemPickup:
	var spot := nav.nearest_walkable(at)
	var pickup := ItemPickup.new(self, item_id, spot, weapon)
	if is_authority:
		add_entity(pickup)
		pickups.append(pickup)
	return pickup


func drop_coin(at: Vector2) -> Coin:
	var coin := Coin.new(self, nav.nearest_walkable(at))
	if is_authority:
		add_entity(coin)
		coins.append(coin)
	return coin


# 金幣進帳（過關 reason = &"floor"、撿到地上的 &"pickup"）：多人時全員各拿一份，所以只記一個數字
func gain_coins(amount: int, reason: StringName, at := Vector2.ZERO) -> void:
	if amount <= 0:
		return
	run_coins += amount
	emit_event("coins:gained", {"amount": amount, "total": run_coins, "reason": String(reason), "floor": floor_num, "pos": at})


# 遺物 / 鐵砧有沒有被隊上任何人看到過（只給小地圖用，不影響規則）：每 RELIC_SPOT_TICKS 步看一次，看過就不再看
func _spot_relics() -> void:
	if tick % RELIC_SPOT_TICKS != 0:
		return
	for r: Entity in relics:
		var relic := r as Relic
		if relic.spotted or relic.is_removed:
			continue
		for p: Player in player_list:
			if not p.is_dead and not p.descended and Vision.point_visible(self, p, relic.pos, relic.radius):
				relic.spotted = true
				break


# 活著、沒倒地、還沒走進出口的玩家走近就撿起（不用按 F）
func _collect_coins() -> void:
	for c in coins:
		if c.is_removed:
			continue
		for p in player_list:
			if p.is_dead or p.is_downed or p.descended:
				continue
			if c.pos.distance_to(p.pos) - p.radius <= LootDefs.RUN_COINS.collect_range * p.stats.value(&"pickup_radius"):
				c.remove()
				gain_coins(1, &"pickup", c.pos)
				emit_event("sfx:cue", {"cue": "potion", "pos": c.pos})
				break


# 離 p 最近、按得到 F 的寶箱 / 道具（已開的寶箱、已被撿走的道具不算）；沒有回傳 null
func nearest_interactable(p: Player, list: Array[Entity]) -> Entity:
	var best: Entity = null
	var best_d := INF
	for e in list:
		if e.is_removed or (e is Chest and (e as Chest).opened) or (e is Relic and (e as Relic).taken.has(p.peer_id)) or not can_reach(p, e):
			continue
		var d := reach_gap(p, e)
		if d < best_d:
			best_d = d
			best = e
	return best


# p 站在鍛造祭壇旁（LootDefs.FORGE.range 內）才能合成武器（Build 改版第 8 步）
func near_forge(p: Player) -> bool:
	for f in forges:
		if not f.is_removed and reach_gap(p, f) <= LootDefs.FORGE.range:
			return true
	return false


# p 按不按得到 F：身體邊緣到物件邊緣 INTERACT_RANGE 內（磁石（G1）放大）
func can_reach(p: Player, e: Entity) -> bool:
	return reach_gap(p, e) <= LootDefs.INTERACT_RANGE * p.stats.value(&"pickup_radius")


func reach_gap(p: Player, e: Entity) -> float:
	return e.pos.distance_to(p.pos) - e.radius - p.radius


# 按得到 F 的地上道具，由近到遠（背包介面的「腳邊」欄）；結果寫進 out（重複使用，不每幀配置）
func reachable_pickups(p: Player, out: Array[ItemPickup]) -> void:
	out.clear()
	for e in pickups:
		if not e.is_removed and can_reach(p, e):
			out.append(e as ItemPickup)
	out.sort_custom(func(a: ItemPickup, b: ItemPickup) -> bool: return reach_gap(p, a) < reach_gap(p, b))


# 打倒 Boss：挖墳事件的地圖（D6）不通關，額外掉一個石棺機率的遺物（武器與金幣照 on_enemy_died）；
# 測試場地照舊通關：其餘敵人一起倒下、敵方投射物消失，延遲後發出 game:victory
func on_boss_defeated(boss: Enemy) -> void:
	if DigEvent.enabled(self):
		if has_loot():
			var relic := drop_relic(&"big", boss.pos + Vector2(LootDefs.DROP_DISTANCE, 0.0))
			drop_relic(&"big", boss.pos - Vector2(LootDefs.DROP_DISTANCE, 0.0), &"bag_big")   # 大袋或強化袋 N 選 1（觸發袋）
			emit_event("boss:reward", {"relic_id": relic.id, "pos": boss.pos})
		hit_stop(Config.WORLD.victory_hit_stop)
		emit_event("camera:shake", {"amount": Config.WORLD.victory_shake, "duration": Config.WORLD.victory_shake_duration})
		return
	win()
	for e in enemies:
		if e != boss and not e.is_dead and not (e is Enemy and (e as Enemy).dormant):   # 還在休眠的怪群留著（D5）
			e.die()
	for p in projectiles:
		if p.team == &"enemy":
			p.remove()


# 投射物在玩家 / 敵人更新途中產生，同一步就會接著被更新（同網頁版）
# 客戶端本機預測時不產生（投射物由房主決定，等快照送來才出現）
func spawn_projectile(p: Projectile) -> Projectile:
	if not is_authority:
		return p
	add_entity(p)
	projectiles.append(p)
	return p


# payload 的 "name" 欄位保留給事件名稱（例如 sfx:cue 的音效名稱放在 "cue"）
func record_hitbox(h: Dictionary) -> void:
	h["tick"] = tick
	hitboxes.append(h)


func emit_event(name: String, payload: Dictionary) -> void:
	assert(not payload.has("name"), "payload 的 name 欄位保留給事件名稱：%s" % name)
	payload["name"] = name
	if event_actor != 0 and not payload.has("actor"):
		payload["actor"] = event_actor
	events.append(payload)


func hit_stop(duration: float) -> void:
	hit_stop_timer = maxf(hit_stop_timer, duration)


# 主迴圈每個真實固定步呼叫一次：回傳這段時間的邏輯時間縮放
func consume_hit_stop(real_dt: float) -> float:
	if hit_stop_timer <= TIME_EPSILON:   # 浮點殘差（例如 0.1 - 6/60）不算多停一步
		return 1.0
	hit_stop_timer -= real_dt
	return Config.HIT_STOP_TIME_SCALE


func is_any_player_alive() -> bool:
	for p in player_list:
		if not p.is_dead:
			return true
	return false


# cmds：peer_id -> InputCmd；沒送輸入的玩家沿用上一步的輸入
func step(cmds: Dictionary, dt: float) -> void:
	if not packs.is_empty():
		_collect_noise()   # 上一步的打鬥聲
	events.clear()
	hitboxes.clear()
	tick += 1
	for e: Entity in entities.values():
		e.prev_pos = e.pos
		e.prev_facing = e.facing
		e.prev_height = e.height
	# 骰子模式：擲骰、倒數、選獎勵時其他一切都停住（冷卻、怪、投射物、挖墳都不走）
	if dice != null:
		dice.take_ops(self, cmds)
		if dice.is_frozen():
			dice.step_frozen(self, dt)
			return

	cooldowns.tick(dt)
	if practice:
		Practice.apply_cheats(self)

	if dice != null:
		dice.note_leader(self)
		dice.step(self, dt)   # 清場的計時（世界照常動）
	for peer_id: int in players:
		var p: Player = players[peer_id]
		var cmd: InputCmd = cmds.get(peer_id)
		if dice != null and dice.follows(self, p):   # 骰子模式多人逛地圖：隊友跟著隊長走（DiceRun.follow_cmd）
			cmd = dice.follow_cmd(self, p, cmd)
		if cmd != null:
			p.apply_cmd(cmd)
		event_actor = peer_id
		rewind_tick = p.view_tick if rewind_enabled else 0
		p.update(dt)
		rewind_tick = 0
		event_actor = 0
	_update_packs()
	for g in ghosts:
		if not g.is_dead:
			g.apply_cmd(g.ghost_brain.decide(g, dt))
		g.update(dt)
	for e in enemies:
		e.update(dt)
	for e in projectiles:
		e.update(dt)
	GroundZones.update(self, dt)
	SkillBehaviors.update_world(self, dt)

	_bodies.clear()
	for p in player_list:
		if not p.descended:   # 已走進出口的不擋路（D6）
			_bodies.append(p)
	_bodies.append_array(ghosts)
	_bodies.append_array(enemies)
	for b in _bodies:
		if not b.fixed:   # 休眠的怪群速度為 0、也不會有擊退（被打就醒），不必積分（v0.30.0）
			var before := b.pos
			b.integrate(dt)
			# 屍體被擊退照樣往後滑，但不滑下高台：會滑到比腳下低超過一階的地方就停在原地（使用者回報死亡動畫掉到台下）
			if b.is_dead and terrain.ground_at(b.pos) < b.ground_height - Config.HEIGHT.step:
				b.pos = before
				b.knockback = Vector2.ZERO
	SimPhysics.separate(_bodies, rng)
	for b in _bodies:
		# 位置和上次算過地形時一樣、站在地上的（休眠的怪群、站著出招的）已經推出牆、落地過，不必再算（D5）
		if b.pos == b.terrain_checked_pos and b.vz == 0.0 and b.height == b.ground_height:
			continue
		if b.phases:   # 穿牆浮空：只留在場地內，高度維持出生時的
			SimPhysics.clamp_to_arena(b, half_extents)
			b.terrain_checked_pos = b.pos
			continue
		terrain.push_out(b)
		SimPhysics.clamp_to_arena(b, half_extents)
		b.integrate_vertical(dt, terrain)
		b.terrain_checked_pos = b.pos
	_bodies.clear()   # 不留參照，已移除的實體才能立即釋放
	if dice != null:
		dice.clamp_arena(self)   # 骰子模式的霧牆：玩家與這一場的怪推回圈裡

	_update_downed(dt)
	_collect_coins()
	_spot_relics()
	spawner.update(self, dt)
	event.update(self, dt)
	if is_authority:
		run_stats.feed(self)   # 在移除之前記：打出這一下的僕從、剛死的怪還查得到
	_remove_dead_entities()
	if boss_id != 0 and not entities.has(boss_id):
		boss_id = 0
	if not is_over and is_any_player_alive():
		stats.time += dt
	if not is_defeated and not is_over and not practice and not players.is_empty() and not is_any_player_alive():
		is_defeated = true
		emit_event("game:defeat", {"stats": stats.duplicate(), "run": run_stats.to_wire(self)})
	if victory_timer > 0.0:
		victory_timer -= dt
		if victory_timer <= 0.0:
			emit_event("game:victory", {"stats": stats.duplicate(), "run": run_stats.to_wire(self)})
	if rewind_enabled:
		_record_positions()


func _record_positions() -> void:
	var at := {}
	for e in enemies:
		at[e.id] = e.pos
	for p in player_list:
		at[p.id] = p.pos
	_pos_history.append([tick, at])
	if _pos_history.size() > Config.NET.rewind_max_ticks:
		_pos_history.pop_front()


# 延遲補償：目前更新的玩家畫面上那一刻（rewind_tick 那一步結束時）的位置 {id: pos}；不用補償時回傳空的
# 太舊的夾到記錄裡最舊的那筆（補償上限 rewind_max_ticks 步，延遲再大就不完全補）；上一步就是現在的位置，也不必補
func rewound_positions() -> Dictionary:
	if rewind_tick <= 0 or _pos_history.is_empty() or rewind_tick >= tick - 1:
		return {}
	var oldest: int = _pos_history[0][0]
	var t := maxi(rewind_tick, oldest)
	return _pos_history[t - oldest][1] if t - oldest < _pos_history.size() and _pos_history[t - oldest][0] == t else {}


# 客戶端：只推進自己的角色（本機預測，C3）。順序同 step()，但不碰其他實體、不扣血、不產生投射物
func step_predicted(peer_id: int, cmd: InputCmd, dt: float) -> void:
	events.clear()
	hitboxes.clear()
	tick += 1
	var p: Player = players.get(peer_id)
	if p == null:
		return
	p.prev_pos = p.pos
	p.prev_facing = p.facing
	p.prev_height = p.height
	# 骰子模式擲骰、倒數、選獎勵時房主那邊玩家不動；跟著隊長走時位置是房主算的（NetClient 照快照補間）：都不預測
	if dice != null and (dice.is_frozen() or dice.follows(self, p)):
		return
	cooldowns.tick(dt)
	p.apply_cmd(cmd)
	event_actor = peer_id
	p.update(dt)
	event_actor = 0
	p.integrate(dt)
	terrain.push_out(p)
	SimPhysics.clamp_to_arena(p, half_extents)
	if dice != null:
		dice.clamp_body(p)
	p.integrate_vertical(dt, terrain)


# 怪群（D5、製作計畫 L 第 1 步）：休眠的怪各自看，每 notice_every 步看一次（照 id 錯開）——
# 正面 notice_arc 內 notice_sight 以內、視線沒被牆擋住，或身邊 notice_close 內不管方向，或附近 noise_radius 內有打鬥（_noise），
# 就發現玩家，整群依序醒（alert_pack）。從背後摸過去不會被發現
func _update_packs() -> void:
	var c: Dictionary = MonsterRarityDefs.PACKS
	var every: int = c.notice_every
	while not _noise.is_empty() and tick - int(_noise[0].z) > every:
		_noise.remove_at(0)
	for i in packs.size():
		if packs[i].awake:
			continue
		if packs[i].get("ambush", false):
			_update_ambush(i, c)
			continue
		for id: int in packs[i].ids:
			var e := entities.get(id) as Enemy
			if e == null or e.is_dead or (not e.dormant and not e.fsm.is_in(&"wander")) or (tick + id) % every != 0:
				continue
			if dice != null and not dice.in_arena(e.pos):   # 骰子模式打一場的時候，霧牆外的怪群不會發現玩家
				continue
			var target := _noticed_by(e, c)
			if target != null:
				alert_pack(i, e, target)
				break


# 伏擊（L 第 4 步）：埋著的看不到，玩家走到群中心 ambush_trigger 內（或旁邊 noise_radius 內有打鬥）就整圈爬出來（spawn 狀態），面向那位玩家
func _update_ambush(i: int, c: Dictionary) -> void:
	var pk: Dictionary = packs[i]
	if dice != null and not dice.in_arena(pk.center):
		return
	var target: Player = null
	var r2: float = c.ambush_trigger * c.ambush_trigger
	for p in player_list:
		if p.is_targetable() and p.pos.distance_squared_to(pk.center) <= r2:
			target = p
			break
	if target == null:
		var n2: float = c.noise_radius * c.noise_radius
		for n: Vector3 in _noise:
			if pk.center.distance_squared_to(Vector2(n.x, n.y)) <= n2:
				var first := entities.get(pk.ids[0]) as Enemy
				target = first.nearest_player() if first != null else null
				break
	if target == null:
		return
	_unbury(i, target)


# 伏擊群整圈爬出來（spawn 狀態）、面向 target：玩家走進群中心（_update_ambush），或被別的方式叫醒（alert_pack：骰子模式併進這一場、聽到打鬥）
# 一定要解除 lurking：埋著的打不到、不能當目標（Enemy.is_dodging），只叫醒不解除會變成「怪打得到你、你打不到怪」（2026-11-26 試玩：被腐屍壓在牆角左鍵沒扣血）
func _unbury(i: int, target: Entity) -> void:
	var pk: Dictionary = packs[i]
	pk.awake = true
	for id: int in pk.ids:
		var e := entities.get(id) as Enemy
		if e == null or e.is_dead:
			continue
		e.lurking = false
		e.dormant = false
		if target != null:
			e.facing = MathUtil.angle_to(e.pos, target.pos)
		e.fsm.change(&"spawn")
	emit_event("pack:alerted", {"pack": i, "entity_id": pk.ids[0], "target_id": target.id if target != null else 0, "ambush": true})
	if dice != null:
		dice.on_alert(self, pk.ids)   # 骰子模式：伏擊爬出來也開一場


# 啃食群（模板有 loot）整群死光：給 PACKS.feast_souls 靈魂（全隊共用，一群只給一次）
func _pack_looted(e: Enemy) -> void:
	if e.pack_id < 0 or e.pack_id >= packs.size():
		return
	var pk: Dictionary = packs[e.pack_id]
	if not pk.get("loot", false) or pk.get("looted", false):
		return
	for id: int in pk.ids:
		var m := entities.get(id) as Enemy
		if m != null and not m.is_dead:
			return
	pk.looted = true
	var g: int = MonsterRarityDefs.PACKS.feast_souls
	souls += g
	emit_event("souls:gained", {"amount": g, "pos": pk.center, "total": souls})
	emit_event("pack:looted", {"pack": e.pack_id, "pos": pk.center, "souls": g})


# 休眠的 e 發現了哪位玩家（看得到的最近那位；被打鬥聲吵醒的找最近的）；沒發現回傳 null
func _noticed_by(e: Enemy, c: Dictionary) -> Player:
	var fwd := MathUtil.dir_from_angle(e.facing)
	var cos_half := cos(c.notice_arc * 0.5)
	var close2: float = c.notice_close * c.notice_close
	var sight2: float = c.notice_sight * c.notice_sight
	var best: Player = null
	var best_d := INF
	for p in player_list:
		if not p.is_targetable():
			continue
		var d := p.pos - e.pos
		var d2 := d.length_squared()
		if d2 >= best_d:
			continue
		var seen := d2 <= sight2 and d2 > 1e-6 and fwd.dot(d / sqrt(d2)) >= cos_half and not terrain.sight_blocked(e.pos, p.pos)
		if seen or (d2 <= close2 and _reaches(e.pos, p.pos, c.notice_close)):
			best = p
			best_d = d2
	if best != null:
		return best
	var noise2: float = c.noise_radius * c.noise_radius
	for n: Vector3 in _noise:
		var at := Vector2(n.x, n.y)
		if e.pos.distance_squared_to(at) <= noise2 and _reaches(e.pos, at, c.noise_radius):
			return e.nearest_player()
	return null


# 骰子模式：靠近、聽到打鬥要走得過去才算發現（隔著牆的不算，不然這一場會拉進繞路才走得到、被霧牆卡在圈邊的怪）；一般模式不看
func _reaches(a: Vector2, b: Vector2, limit: float) -> bool:
	return dice == null or nav.path_length(a, b) <= limit * DiceDefs.NOTICE_DETOUR


# 這一步的打鬥聲（有東西受傷、死掉的位置）記下來給休眠的怪群聽：[x, y, tick]
func _collect_noise() -> void:
	for ev: Dictionary in events:
		if ev.name != "entity:damaged" and ev.name != "entity:died":
			continue
		var t: Entity = entities.get(ev.get("target_id", ev.get("entity_id", 0)))
		if t != null:
			_noise.append(Vector3(t.pos.x, t.pos.y, tick))


# 整群醒來：first 先停下、轉向 target、吼 alert_time 秒再追；其他的照離 first 多遠依序醒（alert_spread），醒來停下轉頭 alert_follow 秒。
# 都馬上離開休眠（進快照，客戶端看得到在等的那幾隻）。first 沒給（測試、舊的呼叫）用第一隻還活著的；target 沒給找離 first 最近的玩家
func wake_pack(i: int, first: Enemy = null, target: Entity = null) -> void:
	var pk: Dictionary = packs[i]
	if pk.awake:
		return
	if first == null:
		for id: int in pk.ids:
			var e := entities.get(id) as Enemy
			if e != null and not e.is_dead:
				first = e
				break
	if first != null and target == null:
		target = first.nearest_player()
	alert_pack(i, first, target)


func alert_pack(i: int, first: Enemy, target: Entity) -> void:
	var pk: Dictionary = packs[i]
	if pk.awake:
		return
	if pk.get("ambush", false):   # 伏擊群：整圈爬出來（解除 lurking），不是直接醒
		_unbury(i, target)
		return
	pk.awake = true
	var c: Dictionary = MonsterRarityDefs.PACKS
	for id: int in pk.ids:
		var e := entities.get(id) as Enemy
		if e == null or e.is_dead:
			continue
		if first == null or e == first:
			e.alert(target, 0.0, c.alert_time, true)
		else:
			e.alert(target, c.alert_time * 0.5 + e.pos.distance_to(first.pos) * c.alert_spread, c.alert_follow, false)
	emit_event("pack:alerted", {"pack": i, "entity_id": first.id if first != null else 0, "target_id": target.id if target != null else 0})
	if dice != null:
		dice.on_alert(self, pk.ids)


# 倒下與救援（C4）：有隊友按住互動鍵就累積救援時間、倒數暫停；放開時累積的時間慢慢減少
# 沒有站著的玩家時，所有倒地的人直接死亡（全員倒下就輸；單機倒下就是死亡）
func _update_downed(dt: float) -> void:
	var standing := 0
	var reviving := {}   # 倒地者 id -> 救他的人（多人一起救取最快的；驅魔神官被動救得快、救起的血多，F7）
	for p in player_list:
		if not p.is_dead and not p.is_downed:
			standing += 1
			if p.revive_target_id != 0:
				var cur: Player = reviving.get(p.revive_target_id)
				if cur == null or p.class_passive("revive_speed", 1.0) > cur.class_passive("revive_speed", 1.0):
					reviving[p.revive_target_id] = p
	var r: Dictionary = Config.REVIVE
	for p in player_list:
		if not p.is_downed:
			continue
		if standing == 0:
			p.die()
		elif reviving.has(p.id):
			var rescuer: Player = reviving[p.id]
			p.revive_progress += dt * rescuer.class_passive("revive_speed", 1.0)
			if p.revive_progress >= r.revive_time - TIME_EPSILON:
				p.revive(rescuer.class_passive("revive_hp_ratio", r.revive_hp_ratio))
				run_stats.add_revive(rescuer.peer_id)
		elif dice != null:   # 骰子模式：倒地不倒數，這一場打完自動站起（DiceRun.revive_downed）；逛地圖、清場時倒下的馬上站起
			if dice.phase == DiceRun.EXPLORE or dice.phase == DiceRun.CLEAR:
				p.revive(DiceDefs.DOWNED_REVIVE_HP)
		else:
			p.revive_progress = maxf(0.0, p.revive_progress - r.decay_rate * dt)
			p.down_timer -= dt
			if p.down_timer <= TIME_EPSILON:
				p.die()


func _remove_dead_entities() -> void:
	for id: int in entities.keys():
		var e: Entity = entities[id]
		if e.is_removed:
			# 休眠中被移除（例如被吞掉）：客戶端的休眠怪是本機生的、不在快照裡，要另外通知
			if e is Enemy and (e as Enemy).dormant and (e as Enemy).pack_id >= 0 and is_authority and not _changing_floor:
				emit_event("pack:culled", {"entity_id": id})
			e.detach()
			entities.erase(id)
			if e is Player and not (e as Player).is_ghost():
				players.erase(e.peer_id)
				player_list.erase(e)
	if not ghosts.is_empty():
		ghosts.assign(ghosts.filter(func(g: Player) -> bool: return not g.is_removed))
	enemies.assign(enemies.filter(func(e: Entity) -> bool: return not e.is_removed))
	if not allies.is_empty():
		allies.assign(allies.filter(func(e: Entity) -> bool: return not e.is_removed))
	projectiles.assign(projectiles.filter(func(e: Entity) -> bool: return not e.is_removed))
	pickups.assign(pickups.filter(func(e: Entity) -> bool: return not e.is_removed))
	relics.assign(relics.filter(func(e: Entity) -> bool: return not e.is_removed))
	coins.assign(coins.filter(func(e: Entity) -> bool: return not e.is_removed))
	torches.assign(torches.filter(func(e: Entity) -> bool: return not e.is_removed))
	chests.assign(chests.filter(func(e: Entity) -> bool: return not e.is_removed))   # 換層時整批移除（D6）
	forges.assign(forges.filter(func(e: Entity) -> bool: return not e.is_removed))
