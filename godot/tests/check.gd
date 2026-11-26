# 自動檢查的執行器：依序跑各主題檔的 check_*，畫面只印沒過的項目與總數，有失敗就以 1 結束
# 每一項的結果、單項量到的數字（CheckKit._note）、手感量測都寫進 tests/check_last.log（不進版控）
# 平常用 `node tools/release.mjs --check` 跑（含匯入與逾時）；直接跑：在 godot/ 內 <Godot console 執行檔> --headless --path . -s res://tests/check.gd
# 檢查本體在 core / player / combat / boss / map / loot / view / monster / event / net_checks.gd，共用工具在 check_kit.gd
# 數值都從資料表（Config、defs/）讀：調數值不用改檢查，只有機制改了才要改
# 清單依種類分組（PROJECT_GUIDELINES.md 第 17 節）：同一種機制的子檢查用 CheckKit.all_of 合成一項，子檢查各自獨立
# 打亂順序跑（驗證項目之間不互相依賴）：… -s res://tests/check.gd -- --shuffle=種子
# 只跑標題開頭相符的項目（逐項找洩漏、單獨重跑）：… -- --only=標題開頭
extends SceneTree

const LOG_PATH := "res://tests/check_last.log"
const SLOW_ITEM := 3.0   # 一項跑超過這麼多秒就在紀錄寫耗時（找逾時是哪一項慢）

var _t0 := Time.get_ticks_msec()   # 開始跑的時間（check_running.txt 寫已跑幾秒）
var _passed := 0
var _failed := 0
var _errors := _ErrorCounter.new()
var _log: FileAccess
var _items: Array = []   # [標題, 函式]：先登錄，全部登錄完才跑（--shuffle 時打亂）


# Godot 的執行期錯誤（SCRIPT ERROR）只會印出來、函式照樣往下跑，檢查本身看不出來；
# 掛一個 Logger 計數，檢查期間有任何錯誤就算失敗
class _ErrorCounter extends Logger:
	var count := 0
	var last := ""

	func _log_error(_function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		count += 1
		last = "%s（%s:%d）" % [rationale if rationale != "" else code, file, line]

	func _log_message(_message: String, _error: bool) -> void:
		pass


func _initialize() -> void:
	OS.add_logger(_errors)
	_log = FileAccess.open(LOG_PATH, FileAccess.WRITE)
	_log.store_line("Cubeborn Godot 自動檢查　%s\n" % Time.get_datetime_string_from_system(false, true))
	var all := CheckKit.all_of
	var feel := CheckKit._feel_lines

	# ───────── 核心規範與基礎系統 ─────────
	_check("編譯：專案內所有 .gd（含畫面層、main）都能編譯", CoreChecks.check_all_scripts_compile)
	_check("模擬層：sim/ 沒有使用禁止的 API（Input、節點、全域隨機、時間、讀檔、畫面層）", CoreChecks.check_sim_forbidden)
	_check("版號：version.gd 與 CHANGELOG 最新的已發布版本一致；[未發布] 只能在最上面", CoreChecks.check_versions)
	_check("CD：計時、進度、到期、長度 0 視為立即可用", CoreChecks.check_cooldowns)
	_check("狀態機：enter/exit 順序、can_exit 否決、time 累計、data 複製", CoreChecks.check_state_machine)
	_check("InputCmd：按鈕位元不重疊、陣列序列化來回一致", CoreChecks.check_input_cmd)
	_check("碰撞分離：重疊實體依質量比例推開到剛好接觸、固定不動的不被推；格子切分與兩兩比對結果一致（80 個實體）",
		all.bind([CoreChecks.check_separation, CoreChecks.check_grid_matches_brute_force]))
	_check("命中停頓：期間時間縮放變慢，到期恢復 1", CoreChecks.check_hit_stop)
	_check("事件：開場、戰鬥、死亡的事件 payload 只含可序列化的值（沒有物件參照）", CoreChecks.check_events_serializable)
	_check("決定性：有敵人與波次時，同種子、同輸入的兩個 World 結果相同（實體位置、朝向、亂數狀態）", CoreChecks.check_determinism_with_enemies)
	_check("記憶體：reset 與移除實體後舊實體會被釋放（切斷與 World 的循環參照）；敵人移除後 CD 清除",
		all.bind([CoreChecks.check_entity_release, CoreChecks.check_enemy_release]))
	_check("屬性系統：同類百分比相加、暫時效果與耗魔縮減相乘、取整、上下限、來源可移除、顯示格式；接上遊戲：攻速 ×2 普攻時間減半、耗魔 ×0.5、最大生命增加時目前生命同步增加、每秒回血、受傷後暫停回血、除錯移速加成",
		all.bind([CoreChecks.check_stats_formula, CoreChecks.check_stats_hooks]))
	_check("傷害公式：護甲 100 減傷 50%、護甲 8 減傷 7.4%；爆擊率 100% 時乘爆擊傷害、0% 不消耗亂數；傷害保留小數（12.5 實際扣 12.5），數字四捨五入、血量無條件進位",
		all.bind([CoreChecks.check_stats_armor_crit, CoreChecks.check_fractional_damage]))

	# ───────── 玩家操作 ─────────
	_check("移動與轉向：1 秒移動 move_speed 單位、斜向輸入長度被限制為 1；面朝瞄準點；停在場地邊界 arena_half_size - radius",
		all.bind([PlayerChecks.check_player_move, PlayerChecks.check_facing, PlayerChecks.check_arena_clamp]))
	_check("劍盾普攻與連段：三段時間合計 windup + active + recovery、期間移速照 move_speed_mul；前兩段照基礎傷害、第三段乘 finisher_mul 且後搖乘 finisher_recovery_mul、重擊與音效只有第三段、同一目標每次出手只中一次",
		all.bind([PlayerChecks.check_attack_timing, PlayerChecks.check_combo]))
	_check("盾擊（劍盾右鍵，2026-11-06）：按一下就推盾（不用按住）、扣魔、打出盾擊、推盾 0.4 秒內格擋後放下、移速減半、翻滾提前放下、魔力不夠不出招；推盾期間擋下的第一下 = 盾反（打得到盾擊外、盾反內）、之後擋下的不再盾反；正面擋得下揮砍與箭、背後擋不住；Boss 衝鋒擋得住但全額推退；Boss 砸地擋不住", PlayerChecks.check_block)
	_check("受擊：扣血後進入 stagger（移速照 stagger_move_speed_mul、持續 stagger_time）、無敵 invuln_time、畫面震動；硬直分級（持續傷害不硬直不給無敵、輕級先削韌性、中級 0.45、擊倒倒地按翻滾受身、韌性回滿、職業韌性）",
		all.bind([PlayerChecks.check_stagger, PlayerChecks.check_hurt_tiers]))
	_check("輸入緩衝：攻擊中按右鍵會在後搖取消並接特殊技；緩衝過期後不會被消化", PlayerChecks.check_buffer)
	_check("死亡：發出 player:died、移動層進入 dead、不再接受輸入", PlayerChecks.check_player_death)
	_check("數字鍵欄位：治療藥水（次數、不超過上限、滿血不能用、冷卻、用完不能用）；攻擊中按 1 會在後搖取消並使用、空欄位不提示；Ctrl 切換跑步（×1.4，跳躍翻滾不取消，攻擊、技能欄、硬直取消）",
		all.bind([PlayerChecks.check_heal_slot, PlayerChecks.check_run, PlayerChecks.check_slot_buffer]))
	_check("翻滾：duration 秒翻 distance 單位、移速 +50% 翻 1.5 倍遠、冷卻吃 roll_cooldown、次數 +1 可連翻兩次；開始後 invuln_time 內打不到、投射物穿過；普攻前後搖可取消，揮下去、特殊技、硬直中先緩衝",
		all.bind([PlayerChecks.check_roll_motion, PlayerChecks.check_roll_invuln, PlayerChecks.check_roll_cancel]))
	_check("跳躍：空中時間一半時到最高 JUMP.height、air_time 落地；空中不能再跳；攻擊中可以跳、硬直中不行；空中翻滾照常下墜且一樣遠；按住空白鍵落地馬上再跳、放開就停、不自動用掉二段跳",
		all.bind([PlayerChecks.check_jump_motion, PlayerChecks.check_jump_hold]))
	_check("動作手感：擊退總位移符合阻尼公式、轉身 180° 的步數符合 turn_speed、普攻與第三段前衝距離、連段窗口內接下一段、超過就重來", PlayerChecks.check_motion_feel)

	# ───────── 職業與武器 ─────────
	_check("職業（F2）：開局套用基礎數值、起始武器、被動；沒選職業照舊、重新開始保留；守墓騎士被隊友從背後打到減半", PlayerChecks.check_classes)
	_check("武器資料：behavior 存在、三段時間為正數、音效名稱都在 Sound.CUE_NAMES；每把武器都有道具資料與模型，職業的起始武器都存在；每一招都有畫好的圖示與說明；白裝每一招每一下的傷害都是整數（武器招式、技能）；每把武器有標籤與法術強度、每個技能有類別（戰技 / 法術 / 輔助技能，改寫袋子的才是輔助技能），武器需求的標籤有武器符合，說明框看得到", all.bind([CombatChecks.check_weapon_defs, CombatChecks.check_whole_damage, CombatChecks.check_skill_weapon_tags]))
	_check("武器基礎數值：面板攻擊力 / 攻速 / 範圍 = 武器資料 × 稀有度倍率；裝上綠劍盾後攻擊力與揮砍距離跟著倍率", CombatChecks.check_weapon_base_stats)
	_check("傷害屬性與抗性：基礎傷害 × 招式 % × 物理 / 屬性傷害；護甲只擋物理、所有抗性只擋物理以外；抗性 −50%~75%、秘術只吃一半；怪物照 resists；閃避率封頂 75% 且 0 時不擲骰；尋寶加權", CombatChecks.check_damage_types)
	_check("法杖：魔彈從前方 spawn_offset 產生、照速度飛、命中造成武器傷害、飛滿射程消失；奧術爆裂落點限制在 min_range ~ range、半徑內才受傷；普攻按住照三段時間連發、打中骷髏不擊退不硬直",
		all.bind([CombatChecks.check_fire_bolt, CombatChecks.check_arcane_burst, CombatChecks.check_staff_changes]))
	_check("短弓（F4）：快射是不擊退的箭、傷害照物理加成；散射 5 支平均分在 50° 內；盜墓遊俠移動中普攻不減速、右鍵與裝填照常減速；箭袋 6 支、最後一支重箭、射空裝填 1.2 秒、翻滾瞬間補滿；短弓的普攻箭不穿透、長弓穿過 pierce_count 隻", all.bind([CombatChecks.check_shortbow, CombatChecks.check_bow_pierce]))
	_check("長弓（F5）：重射可擊退；按住右鍵蓄力、放開射出穿透箭（沒蓄 150%、蓄滿 400%），一直線上每隻打一次", CombatChecks.check_longbow)
	_check("一次拿一把武器：武器資料沒有主副手欄位、長劍與木盾拿掉、武器欄 1 格；劍盾左鍵斬擊右鍵盾擊；突刺技能往前衝 distance 打一次 damage_pct；守墓騎士開局劍盾", CombatChecks.check_sword_shield)
	_check("雙匕首（F6）：五連刺第 5 下必爆擊且只有它擊退、每一下都讓怪硬直（連刺時怪的空檔比舉刀短）；影步瞬移到怪背後背刺必爆擊、沒有怪不瞬移只扣 miss_mana；竊影者開局雙持、翻滾 2 次、翻滾後攻速 +30% 持續 1.5 秒", CombatChecks.check_daggers)
	_check("驅魔權杖（F7）：敲擊是魔法、可擊退；聖光圈 4 秒每 0.5 秒對範圍內敵人持續傷害（不爆擊）、隊友回血；神官救人快 50%、救起回 50% 生命", CombatChecks.check_scepter)
	_check("火把（F8，2026-11-06 拿掉準備姿態與插火把）：右鍵直接噴火（前方扇形、扣魔、魔力不夠不出招）；揮擊與噴火都點燃；傭兵的起始技能在數字鍵 1；傭兵視野 +3、身邊 6", CombatChecks.check_torch)
	_check("鐵鏟（F9，2026-11-06 改成鏟拋）：右鍵鏟起面前的怪直接往準星拋出（有飛行過程、落地 200%、路上 150%）；Boss 抓不起來、沒抓到只扣 miss_mana；活埋（技能）埋 2 秒、受傷，埋著打得到、不被擊退，Boss 埋不了；掘墓人挖墳中受傷 −25%；搆得到正面牽制的屍犬；鏟拋隊友不扣血、被推走",
		CheckKit.all_of.bind([CombatChecks.check_shovel, CombatChecks.check_shovel_reach, CombatChecks.check_shovel_teammate]))
	_check("武器測試場（--weapon-test）：木樁爬出後站著不動、不打人，鐵鏟鏟拋得出去、活埋埋得下，落地 / 埋完回到站著；測試面板跟正式遊戲同一套規則（武器照掉落擲數值、灰色固定，技能拿第二次升級，袋子照撿到的接上、背包合併改開格，魔法 / 稀有怪照正式抽詞條）、背包滿了掉腳邊、怪物停手不打人放開照打、死了不結算、立即復活滿血滿魔、清除怪物；地圖是 64 × 64 的空地、重新開始不換掉；作弊開關（無限魔力、沒有冷卻、無敵）只在測試場有作用；一次生多隻、照選的層與小關成長並換外觀；木樁有護甲、會動、一群三種擺法；技能指定等級、清空背包、傷害統計只算自己打的",
		all.bind([CombatChecks.check_training_dummies, CombatChecks.check_practice, CombatChecks.check_practice_cheats, CombatChecks.check_practice_spawn,
			CombatChecks.check_training_kinds, CombatChecks.check_practice_inventory_meter]))

	# ───────── 小怪與戰鬥判定 ─────────
	_check("高度判定：最高點時箭從腳下飛過、地面會中箭；跳起來躲過 Boss 砸地；空中揮砍與空中魔彈打得到地上的怪", CombatChecks.check_height_hits)
	_check("打擊感：玩家打中不震動、模擬時間不放慢（hit_stop 只放進事件）；玩家被打與 Boss 砸地照常震動；沒有命中定格", CombatChecks.check_hit_feel)
	_check("小怪的出手名額：開局照 Config 的名額、0 = 不限行為不變；設了近戰上限，同時出招的不超過上限、沒輪到的近戰怪繞著走不站著排隊；魔法 / 稀有怪不佔也不受限；玩家看不到的另有上限、沒輪到的弓手不進冷卻", CombatChecks.check_attack_quota)
	_check("視野外出招的提示：快打到才亮——背後的弓手瞄準時不亮、箭再 LEAD 秒內打到才亮，骨輪蓄力時不亮、快撞到才亮，方向指向那邊；面前的、還沒出招的、對著隊友的不提示；設定頁有開關、預設開", CombatChecks.check_threat_marks)
	_check("沒有碰撞傷害：骷髏戰士（揮砍冷卻中）、弓手（不射箭時）、Boss（不出招時）貼身 2 秒都不扣血", CombatChecks.check_no_contact_damage)
	_check("骷髏戰士：爬出 spawn_time 後追擊、揮砍傷害照資料、間隔 ≥ 冷卻、受擊硬直 hurt_time；舉刀 windup 秒後才命中、扇形邊界（加目標半徑）、後半鎖定方向繞到側面就躲開、舉刀中被打會中斷",
		all.bind([CombatChecks.check_melee_enemy, CombatChecks.check_grunt_swing]))
	_check("骷髏弓手：瞄準 aim_time 後射箭、箭傷害照資料、保持在 preferred_range 附近", CombatChecks.check_ranged_enemy)
	_check("敵人移速與箭：小怪移速 = 基礎 × 波次成長 × 隨機 ±變異、Boss 固定；弓手的箭速與射程照資料", CombatChecks.check_enemy_speed)
	_check("投射物不穿牆：魔彈對牆射會在牆前消失；從高台往下射照樣打得到地上的怪", CombatChecks.check_projectile_walls)

	# ───────── Boss ─────────
	_check("瞬移砸地躲得掉（v0.42.0，每圈間隔 0.5 秒）：站著不動被第 1 圈打一次；看到預兆反應 0.3 秒往外直跑三圈都打不到；地板裂紋比每圈爆開早 ring_delay 爬滿、變亮到爆開後淡掉", BossChecks.check_teleport_slam_dodge.bind(feel))
	_check("Boss 砸地：近身時前搖後打中、擊飛 + 緩速、CD；一圈圈往外（外圈晚 ring_delay）、每人只被打一次；霸體不硬直、擊退乘 knockback_mul", BossChecks.check_boss_slam)
	_check("Boss 衝鋒：蓄力 windup、照 speed 衝刺、命中傷害並讓玩家暈眩 stun、撞牆自己暈眩 wall_stun", BossChecks.check_boss_charge)
	_check("Boss 直劈：沒有地面預警；舉劍 windup 秒後劈下；追蹤只做一半，繞圈走位躲得開", BossChecks.check_boss_cleave)
	_check("噬墓巨蟲（第 3 層）：冒在地面 surface.time 秒後鑽進地底（打不到、不能當目標、不擋路）；追到腳下停 warn 秒再衝出來，站著被打中擊飛、先跑開打不到；噴酸 lobs 團各留一個酸池；吞噬把前方的人拉過來咬一口；產卵 count 顆、hatch_time 秒後各孵 per_egg 隻不給靈魂的屍甲蟲；半血結蛹 transform.time 秒（受傷 × damage_taken）→ 屍蛾女王：飛著時地面的近戰打不到、投射物與跳起來的打得到；到時間落地產卵（近戰打得到）；鱗粉雲裡視野最多 dust.vision、拿火把不受影響；俯衝打路上的人；拍翅狂風吹退前方的人、吹散蛛網",
		all.bind([BossChecks.check_grave_worm, BossChecks.check_moth_queen]))
	_check("骸骨將軍（第 2 層）：半血脫甲無敵、碎片往外飛、吸掉骷髏屍體 → 萬骨聚合體受傷 × damage_taken；骨刺陣打線上不打線間；低掃跳得過、高掃打跳起來的；巨骨輪撞牆暈 stun 秒；吞屍吃掉 radius 內的骷髏回血", BossChecks.check_bone_general)
	_check("Boss 狂暴招式：衝鋒連 charge_count 次；召喚的骷髏戰士衝撞一次；砸地不管多遠都放（玩家腳下冒紫煙、不畫圈 → 瞬移 → 砸）", BossChecks.check_boss_enraged_moves)
	_check("怪物攻擊不畫預警圈：sim/ 只有玩家方的道具與聖光圈發 fx:telegraph；Boss 砸地、衝鋒、召喚、直劈的預備動作兩兩不同",
		all.bind([ViewChecks.check_no_monster_telegraph, ViewChecks.check_boss_windup_poses]))
	_check("Boss 召喚與狂暴：血量低於召喚門檻召喚 count 隻、低於狂暴門檻狂暴（移速、CD、前搖倍率）", BossChecks.check_boss_summon_enrage)
	_check("Boss 跳上高台：從地面跳上 1.0 石座；衝鋒遇到 1.0 石台直接跳上去不暈眩、遇到牆照樣暈眩；砸地打得到旁邊 1.0 石台上的玩家，跳起來躲得過", BossChecks.check_boss_high_ground)

	# ───────── 地圖、尋路與生成 ─────────
	_check("波次資料：只有最後一波是 Boss、其他波都有小怪、敵人類型存在、成長倍率線性", MapChecks.check_wave_defs)
	_check("生成：first_delay 後開第一波、第一波數量照資料、離玩家 min_distance 以上、第 3 波小怪套成長倍率", MapChecks.check_spawning)
	_check("一局流程：每波依序開始、打倒 Boss 後 is_over、victory_delay 秒後 game:victory、擊殺數正確", MapChecks.check_full_run)
	_check("地形：0.5 石台走不上去、跳得上去；從 0.5 跳上 1.0；走出邊緣會掉回地面；2.5 的牆跳不過去；起跳偵測的快速排除（Terrain.may_rise）在測試場地、墓園、墓窟都不漏掉會起跳的地方",
		all.bind([MapChecks.check_terrain, MapChecks.check_may_rise]))
	_check("每層的地圖（第 1 層環形墓園、第 2 層墓窟、第 3 層蟲蝕墓道，用 next_floor 走到；門與分區照種子抽，換 LAYOUT_SEEDS 個種子都要過、每種區塊與每邊的門都抽得到、怪群放得下）：大小與邊界一致、石台都在場地內、出生點與挖墳點可走且相連、可走的格子連成一片、相鄰可走格高低差 ≤ climb_height、牆比最高的地面高出跳躍高度以上；挖墳事件生的小怪都在離玩家 min ~ max_distance、走得到玩家的地方；每層的怪群與寶箱只看種子（第 1 層打法不同第 2 層照樣一樣）",
		all.bind([MapChecks.check_map_a, MapChecks.check_map_spawns, MapChecks.check_floor_seed]))
	_check("小關隨機地圖（MapGen）：每種小關掃 STAGE_SEEDS 個種子都產生得出來、符合地圖規則；門 / 挖墳點 / 鐵砧 / 寶箱 / 怪群都走得到出生點、寶箱放在平地、兩扇門獎勵不同、每扇門畫一座拱門；同種子同一關每次一樣（過場時先拼好的下一關也一樣）、換種子或小關就不同；產生器不用三角函數、開根號、randf；祭壇與石棺先定整層總數再分給各小關；整張地圖一塊擲骰台（整塊實心在地圖裡、不在門外）",
		all.bind([MapChecks.check_stage_maps, MapChecks.check_stage_map_seed, MapChecks.check_map_gen_source, MapChecks.check_floor_chests]))
	_check("怪物尋路：直線離牆小於 margin 不算看得到、繞到門口變慢的步數 < 30；玩家在圍牆內，骷髏戰士從牆外繞到這一局開的門打到、弓手繞進來射中；離目標超過 far_distance 時降低重新判斷頻率、走進來立刻判斷",
		all.bind([MapChecks.check_nav_clearance, MapChecks.check_enemy_pathing, MapChecks.check_far_repath]))
	_check("高台：骷髏戰士先蹲 jump_windup 再跳，經 0.5 跳上 1.0 打到玩家、Boss 也跳得上去；弓手射得到高台上的玩家、被牆擋住先移動不對牆射",
		all.bind([MapChecks.check_enemy_climb, MapChecks.check_archer_high_ground]))

	# ───────── 怪物稀有度與挖墳事件 ─────────
	_check("怪物種類只看資料表：每種怪的 behavior 都對應得到行為類別、建出來的類別一致；is_boss、freeze_immune 照資料；每層挖墳事件的 Boss 是 Boss、第 2 層換成骸骨將軍；各層怪群與挖墳怪潮只有 FLOOR_MIX 這一層的怪（第 2 層起約 UPPER_SHARE 是上一層的）、挖墳點只噴下一層自己的；召喚詞條叫出同種的怪",
		all.bind([MonsterChecks.check_enemy_defs, MonsterChecks.check_floor_mix]))
	_check("骷髏盾槍兵：正面舉盾擋下所有攻擊（含爆炸）、背後打得到；重攻擊破防 break_time 秒、破防中打得到；直刺打得到前方細長直線、打不到旁邊，舉槍時正面打得到", MonsterChecks.check_spearman)
	_check("骨輪：看得到目標就蓄力 roll.windup 秒再直線滾過去，撞到玩家打一次、照樣往前，撞牆（場地邊緣）散成骨堆 collapse 秒再組起來；被打不硬直；被盾擋下也算撞牆", MonsterChecks.check_bone_wheel)
	_check("屍甲蟲：鑽在地底打不到、不能當目標；爬到腳下停 emerge 秒才冒出來咬，先走開就咬不到；冒出來後在地面停 surface 秒打得到再鑽下去", MonsterChecks.check_beetle)
	_check("尖嘯幽影：筆直穿過牆飄向目標、高度不跟著牆頂變；貼近後吸氣 windup 秒尖嘯，radius 內的人受傷並恐懼 fear 秒（不能出招、被迫往反方向跑）後恢復；吸氣時走出範圍沒事；物理抗性照資料", MonsterChecks.check_wraith)
	_check("屍巫：唸咒後放 bolts.count 顆追蹤紫火，散開的也會轉回來飛到站著的目標身上、life 秒後消失；目標貼近到 blink.trigger_distance 內就閃到 blink.distance 外、冷卻中不再閃", MonsterChecks.check_lich)
	_check("蟲巢：不會動、推不動；醒著每 hatch.interval 秒孵 hatch.count 隻屍甲蟲、自己孵的最多 max_alive 隻、不給靈魂；被打破再孵 on_death 隻；目標進 acid.trigger_distance 內鼓 windup 秒噴酸、先走開噴不到；只在怪群裡、每群最多 pack_max 個，怪潮與出口噴怪抽不到", MonsterChecks.check_hive)
	_check("墓穴蜘蛛：吐蛛絲彈打中纏住 web.root 秒；被盾擋下在落點結網；站在網上移速 × web.slow；火焰傷害打到網上燒掉", MonsterChecks.check_spider)
	_check("腐屍：撲中抓住 grab_time 秒、撲 1 下 + 每 bite_interval 咬一口；被抓時按翻滾立刻掙脫；隊友打它就鬆手（抓著時被擊倒，鬆手後照樣站起來）；舉盾擋下不被抓、腐屍踉蹌；" 		+ "撿武器（走過去彎腰撿、地上消失、名字持〇腐屍、彎腰被打中斷、死掉掉回同一把；劍盾正面擋下背後打得到；8 種武器都打得到玩家、不再撲抱）",
		all.bind([MonsterChecks.check_zombie, MonsterChecks.check_armed_zombie]))
	_check("膨脹屍：撲抱抱住站著的玩家、脹 hold_swell_time 秒（被打不硬直）→ 自爆炸到玩家與旁邊的怪（抱住的 +hold_bonus、擊倒）、不給靈魂、不抽死亡爆炸詞條；留下腐氣持續傷害玩家與怪、不畫圈只冒煙；被打死 death_delay 秒後照樣炸、給靈魂", MonsterChecks.check_bloater)
	_check("屍犬：背對時在視野外就飛撲（照 pounce.tier 硬直、不倒地）、patience 內做到；一直看著它正面牽制側跳、patience 內不撲、之後從正面撲；繞圈方向不跟著玩家小幅轉身來回換邊；撲完先沿圈退到內圈才再撲；" 		+ "貼近快咬（輕級）後往後跳；附近翻滾撲向翻滾終點；4 隻同時出招不超過 pack.max_attackers",
		all.bind([MonsterChecks.check_hound, MonsterChecks.check_hound_steady_side, MonsterChecks.check_hound_retreat, MonsterChecks.check_hound_moves]))
	_check("守墓人（第 1 層 Boss）：假裝 NPC（旁邊 3 秒不開打；按 F 說話先冒台詞、不開挖、reveal_time 後開打；被打或有人開挖直接開打）；開打 grow.time 秒內慢慢變大到 grow.size 倍；" \
		+ "鐵鏟 windup 後打中（重級）；瘋狂鏟土落石鋪滿競技場、每人腳邊都有、看影子；噴火追著人走、最後轉一圈、留殘火；口哨叫不給靈魂的屍犬；不畫預警圈；" \
		+ "鏟起 A 拋到背後落地擊倒、受身躲得掉後面的土；B 埋地連按翻滾提早爬出、被直噴；隊友打斷；" \
		+ "半血轉型態（無敵 transform.time 秒 → 狼人移速、維持變大後的體型、嚎叫、提燈火堆；三連爪範圍邊緣吃滿 3 下、中了第一下一直按翻滾只中 1 下、每下 3 條爪痕、飛撲落地擊倒、狼嚎叫魔法屍犬並加速）",
		all.bind([MonsterChecks.check_gravekeeper_npc, MonsterChecks.check_gravekeeper_moves, MonsterChecks.check_gravekeeper_scoop, MonsterChecks.check_gravekeeper_transform]))
	_check("怪物稀有度（D5）：魔法 / 稀有骷髏的生命、攻擊力、體型照倍率；詞條數照 RARITIES.affixes 不重複、稀有怪有名字；每群魔法 magic_per_pack 隻、稀有 rare_chance（±1.5%）", MonsterChecks.check_rarity)
	_check("怪物屍體：死後擊退照樣往後滑，但不滑下高台（留在死掉時的高度）", MonsterChecks.check_corpse_ledge)
	_check("怪物詞條（D5）：迅捷 / 強壯 / 厚皮照 mods 倍率、再生、吸血、狂暴、死亡爆炸、召喚照資料", MonsterChecks.check_affixes)
	_check("怪群（D5）：地圖 A 散放 PACKS.count 群、每群 size 隻、距離限制、都走得到；開場休眠不播音效、不動、休眠的樣子照 def.idle 輪流；被發現或被打整群醒來；伏擊群被 alert_pack 叫醒也整圈爬出來、打得到；同種子結果相同", MonsterChecks.check_packs)
	_check("怪群模板：第 1 層每種模板都抽得到；啃食群圍一圈面向中間跪著啃、全清多給靈魂（一次）；伏擊埋著打不到不擋路、走到中心整圈爬出來；獨行的只有一隻稀有；遊蕩群醒著沿路走；第 2、3 層的模板都抽得到、盾陣的盾槍兵排前面面朝出生點、高台弓手不站在低處", MonsterChecks.check_pack_templates)
	_check("怪群發現玩家：正面 notice_sight 內、視線沒被牆擋住才發現，背後只有 notice_close 內；附近有打鬥會被吵醒；發現的那隻吼一聲、先停 alert_time 再追，同群其他的照距離依序晚追", MonsterChecks.check_pack_notice)
	_check("蒙皮小怪（D5 效能）：骷髏戰士 / 弓手 / 腐屍合成一個蒙皮網格（≤ 2 個網格、頂點數與原本零件相同），關節姿勢寫進骨架（含手肘、膝蓋的骨頭）", MonsterChecks.check_skinned_rig)
	_check("挖墳（D6）：DIG.range 內按住 F 開始事件並挖墳；挖墳中不能移動、跳，照樣轉向，被打不中斷不被擊退；總量 DIG.time × 活著的人數、一起挖速度相加、放手不掉（DIG.decay）、噴怪 +ERUPT.progress；挖完出口打開", EventChecks.check_dig)
	_check("事件難度（D6）：怪物生命 × difficulty_mul；生怪間隔遞減夾在 interval_min；每批隻數隨難度與人數增加；魔法 / 稀有機率隨難度；挖墳前不冒怪、開挖就開始怪潮、難度每秒 +per_second；選的難度（簡單 / 普通 / 困難）讓上升 ×0.75 / ×1 / ×1.5、重新開始保留；挖墳點噴怪（墳土隆起預警、不畫圈、數量、下一層難度、拋物線落地）；挖完停怪、難度不漲、場上的怪留著", EventChecks.check_difficulty)
	_check("出口與換層（D6）：挖完不會自動走；墳墓旁按 F，單人最後一層直接通關；換關先過場（level:leaving、LEAVE.cover 秒後才換，收圈在那之前全黑、地形換了才出關卡卡片與獎勵 / 鐵砧再打開）；多人投票（Esc 反對取消、發起人也能 Esc 取消、全員同意或 VOTE.time 秒到就走、陣亡的不用投）；換層回出生點、基礎難度 +per_floor、保留靈魂與背包、地上與怪物清空、寶箱重放、事件歸零；每層的出口外觀照 EXIT_STYLES（第 1 層墳墓、第 2 層石棺：棺蓋跟著進度滑開，打開後是發光的洞；第 3 層巨繭：兩半繭殼往兩邊剝開）；每過一個小關怪物生命 +stage_hp、第 2 層算過完第 1 層的小關；同一關重來（開發用）：全員倒下後背包、武器、技能等級、骰子、藥水回到進關時，滿血滿魔全員復活，靈魂與門的獎勵、地圖、怪群、擊殺數、時間、每位玩家的統計跟進關時一樣，客戶端與通關後不能重來",
		all.bind([EventChecks.check_next_floor, ViewChecks.check_exit_looks, EventChecks.check_stage_exit, ViewChecks.check_level_transition, EventChecks.check_retry_stage]))
	_check("Boss（D6）：挖墳地圖開局在 boss_room 裡巡邏、沒看到玩家不追、不出範圍；前方視野或貼近看到玩家、被打就開始追、不限範圍；打倒不通關，掉 1 把武器、1 個石棺的遺物、Boss 靈魂", EventChecks.check_boss_reward)
	_check("屍體與冤魂（D6）：多人時死亡留下屍體、撿進背包；背著換層出現冤魂（死者的武器、袋子、職業、最大生命，怪物方、不算隊友），打倒後冤魂消失、死者在那裡復活、裝備照舊、屍體消失；沒人帶屍體就沒有冤魂；冤魂自己走過來用武器打玩家、不喝藥水，玩家打得到、怪不打它，換關沒打倒就清掉；道具的連鎖閃電、落雷與鬼火打得到冤魂（冤魂的也打得到玩家），中毒等狀態對冤魂不發動；連線時客戶端建成冤魂",
		all.bind([EventChecks.check_corpse_ghost, EventChecks.check_ghost_fights, EventChecks.check_ghost_procs, EventChecks.check_net_ghost]))

	# ───────── 背包、祭壇與武器 ─────────
	_check("背包：倉庫大小照 BAG_SIZE、每格一件不管形狀；主袋與袋子照形狀，旋轉後格子正確；超出邊界、重疊放不下；自動找第一個空位（不夠時會轉向）；搬動成功 / 失敗；裝滿後撿不起來並發出 inventory:full；放不下時建議拿掉哪一件（占格最少），拿掉一件也不夠就不建議；放到只被 1 件佔住的位置就互換（主袋 ↔ 倉庫、倉庫裡兩件；換不回去都不動、發 inventory:denied），拿著的武器放到倉庫的武器上 = 那把換上、手上的放到空格不動，預覽跟結果一致",
		all.bind([LootChecks.check_inventory, LootChecks.check_inventory_suggest, LootChecks.check_inventory_swap]))
	_check("祭壇與石棺：數量照地圖資料、位置可走且夠遠、底面平的（不擺在台階邊緣）、殺怪靈魂照 KILL_SOULS（共用）、靈魂不夠開不了、開的人直接打開 N 選 1、夠了扣靈魂並開出一個遺物（選項照石棺的稀有度）、開過不能再開；隨機放（同種子相同）、多人時數量與靈魂不變、全清買不完；稀有度各抽 20000 次符合權重、不會開出武器",
		all.bind([LootChecks.check_soul_chests, LootChecks.check_chest_balance, LootChecks.check_chest_rarity]))
	_check("局外金幣（v0.45）：過第 1 / 2 層給 5 / 10；地上的金幣走近自動撿、倒地不撿、多人只記一個數字；Profile 存檔讀得回來；掉落率符合 RUN_COINS.drop_chance（±4 個標準差）、召喚出來的不掉",
		all.bind([LootChecks.check_run_coins, LootChecks.check_coin_drops]))
	_check("撿道具：按 F 撿起最近的道具，數值放主袋生效、效果放對應的袋子；剛按下那一步才算；兩人同一步按 F 只有一人拿到；丟掉後道具回到地上、效果移除；附近有倒地隊友時 F 先救人；從腳邊拖進主袋 / 倉庫放到指定格子（太遠、放不下、已被撿走不動，武器不放裝備欄）；撿不下的事件帶地上道具的 id；互動列表（疊在一起的由近到遠列出、按 F 跟選的那個互動、選的搆不到照最近的、撿了東西這次按著不開挖、挑了挖墳才開挖）",
		all.bind([LootChecks.check_pickups, LootChecks.check_pickup_to_cell, LootChecks.check_interact_choice]))
	_check("武器掉落：小怪掉落率照層數（MINION_DROP_BY_FLOOR，超過表用最後一層）、召喚出來的不掉、Boss 必掉、稀有度符合權重；武器沒有詞條、寶石座、印記格；手上的照稀有度套基礎倍率、倉庫不生效",
		all.bind([LootChecks.check_weapon_drops, LootChecks.check_weapon_affixes]))
	_check("武器的背包操作：開局劍盾；撿到的武器放倉庫、都滿撿不起來；倉庫的武器換上手、換下來的回那把原本的位置、武器欄只有 1 格、手上的不能丟；換武器時主袋的道具照樣生效、武器快照只有種類與稀有度；兩把同種同稀有度在鍛造祭壇旁合成 → 高一級，不同種 / 不同稀有度 / 橘色不能合成；自動試玩的機器人有一對能合成、這一關有鍛造祭壇就走過去合成",
		all.bind([LootChecks.check_weapon_pickup, LootChecks.check_weapon_merge, LootChecks.check_bot_merge]))

	# ───────── 道具（依效果種類：屬性 / 條件 / 觸發 / 能力）─────────
	_check("物品資料：每個稀有度都有道具，名稱不重複、欄位完整、形狀合法、格數看稀有度、技能 1 格且寫明能用的武器、效果都對應到存在的屬性 / 條件 / 觸發 / 能力；觸發袋的分類：道具與技能都分得出放主袋或袋子、觸發道具都對到一個效果與一種袋子、致命傷與死亡留在主袋、每個效果都有道具改寫過來", all.bind([LootChecks.check_item_defs, LootChecks.check_bag_roles]))
	_check("道具效果的類別：ItemDefs 標成已接上的條件與觸發，和 ItemEffects 的條件 / 動作類別一一對應", LootChecks.check_item_effect_registry)
	_check("道具屬性：放進身上照資料生效（百分比同類相加、最大生命與目前生命一起加、移除後回到原值、武器道具直接換武器）；命中回復有內部冷卻、吸血看實際扣血、投射物減傷、靈魂看擊殺者（小數累積）與精英倍率、祭壇價格看開的人、撿取範圍、視野距離與角度",
		all.bind([LootChecks.check_items_apply, LootChecks.check_item_stats]))
	_check("道具條件：對滿血敵人、低於門檻生命、擊殺後一段時間、翻滾後一段時間、本層每擊殺疊一層（有上限、換層歸零）；拿掉道具就沒了",
		all.bind([LootChecks.check_item_conditions, LootChecks.check_item_conditions_roll_kills]))
	_check("道具觸發（放進觸發袋的效果）：擊殺袋（爆炸、回魔、鬼火、召喚骷髏僕從）、命中袋（連鎖閃電、中毒、冰凍、點燃擴散、回血、爆炸）、受傷袋（反彈、爆炸，投射物也算）、出手袋（飛刀、斬波）、計時袋（落雷）、翻滾袋（減速）；左邊只被普攻觸發；效果自己的內部冷卻與上限；致命傷（守護亡靈、復活十字）放主袋",
		all.bind([LootChecks.check_item_procs, LootChecks.check_item_procs_hurt_ignite, LootChecks.check_item_procs_attack_timed,
			LootChecks.check_item_procs_lethal, LootChecks.check_item_procs_summon]))
	_check("道具能力：二段跳（沒有道具空中跳不了、有雙躍之靴可再跳一次、落地重置）；自動回充的護盾（先扣盾、recharge_delay 秒沒受傷才補滿）",
		all.bind([PlayerChecks.check_double_jump, LootChecks.check_item_shield]))
	_check("遺物：每人各自擲 N 選 1（N = 選項數屬性、不重複，石棺偶爾一個換成詛咒袋）、關掉再開同一組、骰子重擲用掉 1 顆（沒有就不能骰）、每人只選一次、全員選過才消失、放不下掉在腳邊、走遠就關掉；鐵砧：改造自己接著的袋子（加大、強化、換觸發），每人一次、用完不消失，沒有袋子改給新袋子；門與 Boss 的袋子 N 選 1；隊上有人看到過就記下（小地圖用、進快照）" \
		+ "鐵砧：手上的武器升一個稀有度、從 N 條新詞條選 1，再從這把武器的技能選 1，每人一次、用完不消失，傳說武器直接選技能；隊上有人看到過就記下（小地圖用、進快照）",
		all.bind([LootChecks.check_relic, LootChecks.check_anvil, LootChecks.check_relic_spotted]))
	_check("技能與按鍵袋：主袋不放技能、技能自動進按鍵袋；數字鍵 = 按鍵袋由左到右、Q 治療藥水；每個技能放得出來、扣魔力、有效果；戰技放出時角色做那招的動作（做滿 pose_time 清掉、法術不做、連線帶 skill / skill_time）；戰技的施放時間（按鍵放的先做前搖才出判定與扣魔、前搖與收招不能走、前搖可以轉向、翻滾取消前搖不扣魔、衝刺的位移中不能取消、收招可以取消；觸發袋接出來的只延後不定住角色；被有目標的袋子觸發時位移類角色自己做、其他在命中點出不做角色動作）；武器需求（手上的武器不符放不出來、不扣魔、同一袋跳過它接著放後面的，蓋上幻影就放得出來、傷害打折、耗魔加，換上符合的就能放，背包與說明標出來）、技能的物理 / 屬性加成看技能自己的屬性；傷害來源（傷害 = %（基礎傷害 × 武器係數 + 法術強度 × 法強係數），說明寫出吃什麼）；等級加傷減耗魔、看得到等級（說明框、遺物卡升級前後、技能欄）、稀有度的強度預算乘在傷害上（施放與說明框）、技能遺物（石棺必出、祭壇不出，有還沒滿級的技能時保證一個升級）；修飾的透明格蓋在技能上才有效（延長、火焰化、分裂；同一袋沒蓋到沒效）、每顆照強度加耗魔、節能減耗魔；透明格（擺放規則、蓋多格技能的延長 / 霜化 / 耗魔相乘、羈絆只算實心格、技能搬走修飾留著失效、自動擺放先蓋技能）；魔力（開局滿、回魔、上限、不夠放不出、魔力道具與命中回魔、進快照）；橘色技能（裂地斬打直線、天譴最多 4 隻、魂泉耗魔減半、回響再放一次、共鳴帶動緊鄰的袋子、血契扣生命不扣到死、噬魂刃疊層換層歸零、積怨越痛越痛、星位三角形）",
		all.bind([SkillChecks.check_gem_rules, SkillChecks.check_every_skill, SkillChecks.check_weapon_needs, SkillChecks.check_skill_scale, SkillChecks.check_skill_pose, SkillChecks.check_cast_time, SkillChecks.check_skill_level, SkillChecks.check_level_text, SkillChecks.check_skill_budget, SkillChecks.check_supports, SkillChecks.check_mana, SkillChecks.check_orange_skills]))
	_check("羈絆：道具標的羈絆都存在、掉落池只有屬於羈絆的（修飾、魔力道具例外）；格數 = 最大同色區塊（主袋與袋子一起、跨袋子也連、斜的不算、倉庫不算、跨羈絆兩種都算）；拿掉就扣；階數照門檻", LootChecks.check_bonds)
	_check("觸發袋的擺放：接哪幾邊看種類、在邊長內、同一邊不重疊、按鍵袋最多 4 個；撿到的袋子自動接、接不下進倉庫；換邊 / 滑動 / 拿下來（內容跟著）、接不下拒絕；袋子連同內容丟在地上、撿回來照原樣；詛咒袋接著時套缺點；快照來回一樣；左右鍵的袋子掛在武器上（換武器跟著走、換回接回原位、倉庫的武器快照與說明帶著、丟地上撿回來 uid 換新）；背包合併模式（開局開的格子、鎖格放不進去、三選一 / 自選開格、觸發區不能搬不能丟、換武器不動、快照、門 / Boss / 鐵砧改給開格、菁英怪掉武器）", CheckKit.all_of.bind([LootChecks.check_bag_layout, LootChecks.check_weapon_bags, LootChecks.check_merged_bag]))
	_check("觸發袋的發動：左邊只被普攻、右邊只被右鍵觸發；左鍵的命中袋每 N 下（武器的 trigger_every）發動一次、同一步只算一下；效果各自耗魔、不夠由左到右先放；同一袋照畫面左上 → 右下一招接一招放（技能銜接：後一招在前一招打到的怪身上放、打空就停；轉過的左右袋子也照畫面）；觸發袋裡的技能自動放；袋子放出來的與技能的傷害不再觸發袋子；計時袋照間隔、強化袋的倍率；有目標的袋子（命中、擊殺、受傷）技能在目標身上放：範圍與落點在目標、投射物從命中點射出、扇形只有中間那支打得到目標、位移朝目標、祝福留在自己身上，沒有目標的照舊；說明框乘好的結果（放一次打一隻的傷害 = 怪實際扣的、每把武器每秒打中的次數 = hits_per_sec、左鍵每分鐘照武器、計時照間隔、其他照自動試玩的平均）", all.bind([LootChecks.check_bag_triggers, LootChecks.check_bag_skill_target, LootChecks.check_bag_chain, LootChecks.check_bag_forecast]))
	_check("羈絆效果：物理（物理傷害、失衡、擊退撞怪、無視物理抗性、必爆擊與處決）、火焰（沒有羈絆 1 層、疊層、疊滿爆炸、死亡傳層）、冰霜（沒有羈絆 1 層、冰冷減速、疊滿凍結、碎冰加傷、冰錐、凍結中被殺沒有死亡效果）、防禦（護甲、招架回血、招架後必爆擊、衝擊波消箭、反彈）、鬼火（顆數、轉圈碰到怪、定時衝出去）",
		all.bind([BondChecks.check_phys, BondChecks.check_fire, BondChecks.check_cold, BondChecks.check_guard, BondChecks.check_wisp]))
	_check("道具掉落：全部道具的效果都已接上；寶箱開出所有效果都接上的道具（沒有羈絆的也開得出來）；沒有的稀有度往下一級找", LootChecks.check_item_drop_pool)

	# ───────── 畫面 ─────────
	_check("角色視野：前方扇形與 range 內看得到、身邊 near_radius 背後也看得到；牆擋視線、高台不擋；自己的投射物在背後也看得到、怪物的看不到；寶箱看中心、怪物看身體邊緣；方向看滑鼠（翻滾時身體轉向不影響；客戶端觀戰隊友照快照帶的隊友視野方向）",
		all.bind([ViewChecks.check_vision_rules, ViewChecks.check_vision_aim, NetChecks.check_net_view]))
	_check("視野畫面：背後的模型隱藏、前方的顯示；背後的特效不畫，留在地上的（聖光圈）先藏著、轉身看到再顯示；轉身時 fade_out / fade_in 淡出淡入；淡入淡出中換武器不碰已刪的網格、新武器跟著淡；本機選過的遺物維持半透明；本機角色陣亡後全部看得到；變暗遮罩最先畫；挖墳中朝向與遮罩跟著滑鼠",
		all.bind([ViewChecks.check_vision_view, ViewChecks.check_lingering_fx, ViewChecks.check_dig_vision]))
	_check("觀戰：多人時本機陣亡看第一位站著的隊友、左右切換、看的人死了或走進出口就換、沒人可看就不觀戰；視野改用隊友的；房主依 InputCmd.spectate 挑快照；復活後回到自己", ViewChecks.check_spectate)
	_check("頭頂血條：滿血不畫、受傷畫；自己頭上血條下方有魔力條（滿了不畫、位置不跳、倒地不畫）；弓裝填中血條右邊畫裝填圓圈（比例 = 已裝時間、倒地不畫）；自己與隊友綠、怪物紅；視野外、Boss、倒地、隱藏的不畫；比例 = hp / max_hp；不疊到詞條與名牌；畫在模型補間的位置（WorldView.render_pos）", ViewChecks.check_health_bars)
	_check("開場預熱：每一種怪、魔法 / 稀有怪、玩家、寶箱、金幣、鍛造祭壇、遺物、插地火把、道具、武器、投射物、每種稀有度的武器（含淡入淡出中的版本）都在鏡頭附近畫幾幀後移除；點光源前一半關後一半開；預熱文字含所有會用到的字", ViewChecks.check_warm_up)
	_check("牆後剪影：角色材質寫模板值；玩家一直有、怪物只有被牆擋住時才有；箭與魔彈被牆擋住時畫剪影（怪物紅、自己藍），同顏色的投射物共用材質；每一種實體類別（含之後新增的）都在預熱建模型、預設有剪影、材質都寫模板值（不要的列 XRAY_EXEMPT）；牆後的寶箱金色、鍛造祭壇灰白，同種物件共用材質",
		all.bind([ViewChecks.check_xray, ViewChecks.check_projectile_xray, ViewChecks.check_xray_every_entity, ViewChecks.check_object_xray]))
	_check("寶箱模型：已開過的寶箱重新建立模型時箱蓋直接打開、不重播開蓋；沒開過的關著", ViewChecks.check_chest_lid)
	_check("模型零件：依 anchor + 材質合併、外框不變、keep 的零件留在原位、法線朝外；零件數上限（遊戲裡用關節版畫的：騎士 ≤ 20、Boss ≤ 22、場地 ≤ 12；小怪看「蒙皮小怪」）；"
		+ "披風整片在軀幹後面、身體前方沒有披風色的零件；盾的尖角和盾面同一平面；騎士骨架有 back / forearm_l / head / hip_l / hip_r 掛點，盾掛 forearm_l、箭袋掛 back",
		all.bind([ViewChecks.check_merge_static, ViewChecks.check_mesh_counts, ViewChecks.check_body_parts]))
	_check("握武器與持弓：每把玩家武器的 grip 掛點在拳頭中心（手掌掛點）、手掌掛點上有拳頭；法杖類直立靠轉手掌（武器不另外轉）；骷髏與 Boss 的拳頭也在手掌掛點上；"
		+ "弓不拉弓時平放（弓梢連線水平、弓背朝下、弦在上）；骷髏弓手瞄準時舉平、拉弦拉到下巴、射完右手平滑放下、目標在射擊距離內左手停在預備高度、離開射擊距離才平滑放回垂直；玩家拉弓（普攻、右鍵、弓的戰技）雙手整條不穿過胸口與頭、手不在一步內甩過去、拉滿瞄準放箭時弓手不動、右手去勾弦（弦不自己黏過去）、拉弓時雙腳不交叉、箭從箭袋拿出來（出現在袋口、跟箭袋平行，翻過肩不穿頭，第一發也先去箭袋）；"
		+ "長劍待機刃朝上下（玩家、骷髏），骷髏往下劈時刃也朝下；三連砍 1 往左下劈、2 往右上撩、3 從頭後上方劈到前下方；權杖第 1 下、火把右上往左下斜揮；武器尖端不進地；雙匕首待機刀尖朝前上方、刺出朝正前方、刃朝上下",
		all.bind([ViewChecks.check_weapon_grip, ViewChecks.check_bow_rest, ViewChecks.check_archer_bow_arm, ViewChecks.check_bow_draw_clear, ViewChecks.check_bow_arrow_fetch, ViewChecks.check_sword_edge]))
	_check("角色骨架與動作：每種角色都有手肘與膝蓋（前臂、小腿各一節、零件掛在那一節，模板組出來的也一樣）；步態照真實動作（走路膝蓋最多 50~75°、跑步 90~125°、跑步髖部抬 55~85°、踩地的腳貼地）、上身前傾從髖部彎、蹲低時膝蓋彎；18 招戰技各有自己的動作、腳不踩進地裡；動作表與動畫檢視器每個角色的每個動作都錄得出來、播得完（腳步改成原地 / 跑也行）；守墓人的鏟起、提燈噴火拆成一段一招（起手、沒抓到、A 拋飛、B 埋地、B 噴火各一段），檢視器可以接著演（反白跟著走）、關掉只循環那一段；走跑循環時角色接著往前、步伐不斷、地板跟著；Boss 類倒地時手臂、拳頭、手上的武器不穿地、拳頭貼地，武器鬆手落在身旁、屍體沉完時一起沉到地面下，玩家拿 8 把武器趴倒時手臂、武器、盾不穿地；火把噴火推出時火把頭朝前、鏟拋先把鏟面插到地面再掀過頭；翻滾整段本體貼地（不浮空、不穿地，武器、盾、箭袋不算）、檢視器錄的翻滾翻完不轉身；屍巫唸咒兩手合攏在胸前、尖嘯幽影尖嘯時兩手往外張開",
		all.bind([ViewChecks.check_limb_joints, ViewChecks.check_gait_pose, ViewChecks.check_skill_poses, ViewChecks.check_anim_recorder, ViewChecks.check_anim_viewer, ViewChecks.check_dead_lie, ViewChecks.check_special_poses, ViewChecks.check_roll_pose, ViewChecks.check_floor3_poses]))
	_check("受擊閃白：只改自發光顏色、不切換 emission_enabled（切換會在第一次命中即時編譯著色器而卡頓）", ViewChecks.check_flash_no_shader_switch)
	_check("特效：模擬層發出的每個 fx:* 都有畫面處理、也列在 PROJECT_GUIDELINES 第 9 節，餵給 Effects 會產生粒子；粒子與弧光環有上限、拖尾 30 / 144 FPS 每秒粒子數相同、暫停時不產生；" \
		+ "守墓人噴火的火舌跟判定一樣大（追著噴的扇形、轉圈的一整圈、鏟起 B 的直噴）、有噴流粒子、噴完拿掉、開場預熱過；玩家揮砍的範圍平放在地上、武器尖端有拖尾、法杖普攻的魔彈畫面上從杖頭寶石出發",
		all.bind([ViewChecks.check_effects_events, ViewChecks.check_effects_limits, ViewChecks.check_flame_fx, ViewChecks.check_slash_fx, ViewChecks.check_staff_muzzle]))

	# ───────── 介面 ─────────
	_check("HUD：能建立、處理各種事件、顯示波次 / 血量 / 結算文字、暫停畫面有「離開遊戲」；別人撿到道具不跳橫幅；武器欄只寫手上那把；同一目標同時跳的傷害數字往上疊、地上物件名稱重疊時往上錯開；附帶的小傷害（燃燒 / 中毒 / 地面區域的一跳、附加屬性傷害）數字畫小、不佔疊層；小地圖只畫探索過的地方（牆擋視線、牆本身看得到、外框看過才亮）、換小關重畫；互動列表（兩個以上才開、滾輪 / 上下鍵換、頭尾接起來、選的離開範圍回到最近的、場上的 [F] 跟著選的）；失敗畫面有「同一關重來」（客戶端只有提示）、重來後收起；結算畫面先是墓碑頁（結果、被誰打倒、隊友各一列），點墓碑或隊友進詳細統計（傷害來源 / 受到傷害 / 每一關 / 遊玩紀錄），每一頁最多內容時塞得進 1920 × 1080",
		all.bind([ViewChecks.check_hud, ViewChecks.check_overlap_text, ViewChecks.check_minor_numbers, ViewChecks.check_minimap, ViewChecks.check_interact_list, ViewChecks.check_result_panel]))
	_check("背包介面：和屬性面板並排塞得進介面最大檔的畫面（背包合併的盤也塞得進、不用捲）；上下標題條的標題與倍率放得下、不跟耗魔疊；腳邊欄只列按得到 F 的地上道具（沒有就不顯示）、滑鼠停著顯示說明，拖進背包撿起放在那一格、背包的拖到腳邊丟掉；撿不下時 HUD 通知打開背包、提示拿掉哪一件就放得下，關掉就清除；遺物的 N 選 1 自動打開背包、卡片寫出拿過沒（已經放上去 / 倉庫裡有）、在介面上按下的左鍵放開前不普攻、很快按一下 F（放開了才送輸入）也算按到、卡片直排在背包左邊塞得進畫面、羈絆標籤寫目前格數、點卡片 / Esc 送出操作、自動打開的背包一起關、被打到（持續傷害不算）3 選 1 先不選並關掉背包、拿著東西時 R / Esc 不給遺物；鍛造祭壇旁開背包顯示鍛造面板：右鍵 / 拿著點格子 / 拖到同種武器上放進兩格、能合的發亮其他變暗、不能合寫原因、挑詞條按合成送出並清空、離開祭壇就關掉；開著背包時新手提示在屬性面板與背包中間、右上的層數與擊殺藏起來；屬性面板依組列出、核心屬性一直顯示，其他屬性與整組有加成才顯示；左鍵點一下拿起、再點一下放下（拖曳照舊），右鍵 / Esc 放回、點外面丟掉；右鍵直接裝上 / 拿下來（數值進主袋、技能進按鍵袋、主袋與袋子裡的回倉庫、手上的武器不拿下來）；物品依種類分畫法；羈絆欄只列收集到的；腳邊框不蓋到背包與技能欄（點一下拿起放進背包）", all.bind([ViewChecks.check_inventory_panel, ViewChecks.check_inventory_merged, ViewChecks.check_inventory_board, ViewChecks.check_relic_panel, ViewChecks.check_forge_panel, ViewChecks.check_hint_beside_bag, ViewChecks.check_stats_panel, ViewChecks.check_inventory_click, ViewChecks.check_inventory_layout, ViewChecks.check_ui_click_blocks_attack, ViewChecks.check_relic_owned]))
	_check("技能欄：每把武器只有左鍵普攻、右鍵招式兩格（右鍵帶耗魔，沒有招架 / 火把姿態 / 鐵鏟舉著的換招格）；CD 遮罩疊放順序 文字圖示 < 壓黑 < 秒數；按鍵袋的技能顯示耗魔、魔力不夠變暗、後面的 Q 藥水照樣顯示瓶數",
		all.bind([ViewChecks.check_skill_bar_parry, ViewChecks.check_skill_bar_cd_mask, ViewChecks.check_skill_bar_gem_skill]))
	_check("新手提示：開場跳操作與挖墳；撿到東西、開背包、可合成、出口打開、腳邊有東西（按住 Alt 看詳細）、隊友倒地各跳一次；看過不再跳；重設後再跳", ViewChecks.check_hints)
	_check("挖墳進度條：事件進行中所有人上方中央都看得到進度與說明，出口打開後收起；Boss 血條排在它下面、寬度塞得進 1920", ViewChecks.check_dig_bar)
	_check("主選單：按鈕是卡紙底墨色字、選中（按下）是金色粗框、主選單開著時遊戲中的介面整層藏起來、選角與壓黑是暖色（桌遊風格）、選角（含連線大廳）與設定頁開著時主選單與暫停畫面的金框收起；首頁有單人 / 多人 / 動畫檢視器 / 離開遊戲（網頁版不顯示離開）、桌面版先選房號 / IP、多人頁放連線面板與返回、塞得進 1920×1080；暫停畫面有「回主選單」；選角畫面（點職業只是選、按開始才開局帶難度、佔位選不到、數值條照職業、塞得進）；鍵盤（WASD 選、F 按，方向鍵不收、打字時不收；選角 WASD 換職業、Tab 換難度、F 開始、Esc 返回；暫停畫面 S 換、關掉框框收起）；武器測試場入口與測試面板（左上、預設收起、點分頁展開再點收起、開背包時藏起來、右緣離畫面中央 200 以上；武器照選的稀有度（有灰色、沒有詞條）、袋子分頁照背包模式換內容、生怪帶選的稀有度與隻數、成長 / 木樁 / 作弊 / 技能等級各自發出選的值、回到預設不發訊號、傷害統計的字不撐寬面板）", ViewChecks.check_main_menu)
	_check("設定頁：主選單與暫停畫面的「設定」打開、滑桿是木頭軌道、鍵盤（W / S 換行有框、A / D 拉滑桿、F 切開關）、塞得進 1920×1080、選單關掉一起關；改值存檔讀得回來（啟動參數蓋的不存）；音量套到 Music / SFX 匯流排、0% = −80 dB；陰影與光源開關套到太陽和精英怪的光（之後新建的也照設定）；--shadows / --lights", ViewChecks.check_settings)
	_check("按鈕：ui/ 裡都用 UiKit.button（選單 / 面板 / 一排很多顆三種尺寸），不自己 Button.new()", ViewChecks.check_buttons)
	_check("網頁版網址參數：?horde=200&perf&seconds=20 轉成 --horde=200 --perf --seconds=20；連線參數 host / join / room / net-autostart 也轉；不在開放清單的參數不轉", ViewChecks.check_url_query_args)
	_check("遊玩紀錄：自己的擊殺依種類、受到的傷害依攻擊者、被看不見的攻擊（含身邊的攻擊者剛進視野不到 REACT 秒就打中）、倒下被誰打倒；隊友誤傷寫「隊友（誤傷） · 武器名」；武器掉落 / 撿起 / 第一次撿不下 / 現在的武器幾分換上；結算畫面塞得進 1920×1080；「複製遊玩紀錄」內容完整；重新開始清空；連線卡住的時間點另起一行；客戶端換小關等鏡像換好才記；你造成的傷害依來源（左鍵、技能、道具效果、燃燒，僕從算召喚者），每一下都有來源、合計 = 實際扣的血；袋子裡的技能放出 / 魔力不夠的次數、魔力見底秒數、背包標出滿魔也放不出來的；這一局的統計（結算畫面用）：每位玩家的傷害依來源、每一關的傷害、受到的傷害依攻擊者、倒下、擊殺、回復、救人，存了再還原會回到存的時候，game:defeat 帶著整份",
		all.bind([ViewChecks.check_run_log, ViewChecks.check_run_log_weapons_react, ViewChecks.check_run_log_friendly, ViewChecks.check_run_log_net, ViewChecks.check_run_log_dealt, ViewChecks.check_run_log_mana, EventChecks.check_run_stats]))
	_check("字型：介面文字都在打包的 Noto Sans TC 裡（網頁版沒有系統字型），缺字的圖示改用向量圖", ViewChecks.check_font_coverage)

	# ───────── 音效 ─────────
	_check("音效素材：模擬層 sfx:cue 的名稱都在 Sound.CUE_NAMES；每個名稱都有配方與 wav（不是空的、峰值 ≤ 1）；背景音樂一般 / Boss 往前循環、長度 15.00 / 10.43 秒",
		all.bind([ViewChecks.check_sim_cues, ViewChecks.check_sfx_files, ViewChecks.check_music_files]))
	_check("音效播放：事件 → 音效、Boss 波換 Boss 曲、死亡停音樂；距離衰減（15 內全音量、35 外不播、中間 (1 − t)²）、sfx:cue 與受傷 / 死亡事件都帶位置、查不到位置的實體事件不播、「拒絕」音只給按的人、法杖普攻 −8 dB；左右聲道照發聲位置在畫面上偏左偏右；每種小怪的每一招出招時都有前搖音效、同一隻的兩招不同聲",
		all.bind([ViewChecks.check_sound_mapping, ViewChecks.check_sound_distance, CombatChecks.check_enemy_windup_sounds]))
	_check("結束程式不洩漏：主場景跑 3 秒（有怪、一直攻擊，音效還在播）後結束兩次，沒有 ObjectDB 洩漏、資源還在用", ViewChecks.check_quit_no_leak)

	# ───────── 連線 ─────────
	_check("快照：房主的實體序列化後客戶端建立同樣類別、位置、血量、武器的鏡像、動畫狀態相同時數值補間；地圖 A 怪群 + 4 人、P2 被 30 隻圍住時每份快照 ≤ 4.5 KB；背包 / 手上的武器 / 技能等級變了才連送、沒變只定期帶；休眠的怪群客戶端用種子在本機生（跟房主一致、不進快照；範圍外醒了移除、範圍內醒了照快照、休眠中被移除跟著移除、檢查碼不同就不用）；同一關重來後客戶端照重來次數重生本機的休眠怪群、玩家復活、背包回到進關時、收到的結算統計跟房主一樣",
		all.bind([NetChecks.check_codec, NetChecks.check_snapshot_size.bind(feel), NetChecks.check_snapshot_loadout, NetChecks.check_local_packs, NetChecks.check_net_stage, NetChecks.check_net_retry]))
	_check("網頁連線配對（v0.36.0）：PeerJS 網址、房主 ID、房號（4 碼、不含易混字）、訊息格式、伺服器訊息對應的訊號；桌面版 IP 與房號兩種都能用", NetChecks.check_web_signaling)
	_check("桌面版 WebRTC（v0.40.0）：同一程序兩條連線交換 SDP，照 NetSession 的設定建房主 / 客戶端，5 秒內連上且封包收得到；網頁版接收緩衝區至少 1024 KB", NetChecks.check_desktop_webrtc.bind(feel))
	_check("誤傷（C2）：大廳開關關著（預設）打不到隊友；開著時玩家揮劍打得到前方的隊友、打不到自己；魔彈打得到隊友、不打發射者；單機目標不含自己；幫隊友回血的技能（聖光柱）只回血不打隊友",
		CheckKit.all_of.bind([NetChecks.check_friendly_fire, NetChecks.check_heal_skill_spares_mates]))
	_check("人數調整（C3）：敵人數量不變、血量每多 1 人 +50%（Boss 也是）", NetChecks.check_player_count_scaling)
	_check("倒下與救援（C4）：多人時生命歸零先倒地假死、down_time 秒沒人救才死亡、最後一人倒下 game:defeat、單機直接死亡；範圍內按住 F 累積 revive_time 秒救起、期間不能動但會轉向、放開進度衰退、救起 revive_hp_ratio 的血",
		all.bind([NetChecks.check_downed, NetChecks.check_revive]))
	_check("大廳選職業（F3）：預設第一個職業、全員準備好才能開始；選角畫面的名單、舞台站位、客戶端準備鈕與難度鎖住、預選即時更新；房主改難度重設準備、佔位選不到；開局後房主與客戶端的角色職業、移速、武器一致", NetChecks.check_lobby_classes)
	_check("戰鬥同步（C2）：延遲 3 步、30 秒對打，客戶端套用的每筆快照擊殺 / 波次 / 敵人血量都和房主當時一致，事件順序一致", NetChecks.check_sync.bind(feel))
	_check("遊玩紀錄的連線數據：延遲 100 ms 時回應時間在「來回 + 快照間隔」內、快照最長間隔約 snapshot_interval 步、房主收輸入最長間隔約 1 步", NetChecks.check_net_stats.bind(feel))
	_check("延遲下的手感（C3）：延遲 100 ms + 掉包 10%，按下就在本機移動、修正誤差 < 0.25、停下後與房主差 < 0.01；別人的角色每步位移平順", NetChecks.check_prediction.bind(feel))
	_check("骰子模式（DiceRun，§55）：結算（同一招數幾次、別的武器的技能當空白、4 個以上換大招、骰到好幾種可以選、效果面各幾面）；一場的流程：碰到怪群就暫停擲骰（怪不動）、擲骰時骰子轉完才收操作、鎖住的那顆重擲不變、完成後右鍵換成骰到的技能（照威力、不耗魔、進冷卻）、效果面掛上（傷害、開場護盾、普攻變弱）、倒數完才開打、這一場的怪全倒先清場 1.5 秒（不暫停）再選 4 選 1 獎勵、選了生效並回到逛地圖；限時沒動作自動擲與自動完成；Boss 開追也開一場；一般模式發現玩家不暫停；沒有背包：不放寶箱與祭壇、殺怪與 Boss 只掉武器、不給靈魂、Tab 只開屬性面板；每一場都擲與重擲券：一般群也先擲、22 內的怪群併成一場、免費重擲用完花重擲券、逛地圖與戰鬥中按 R 不擲、打完一場 +1、換關 +2、最多 3；成長：4 選 1（種類不重複、稀有度看難度）、刻面自己選位置（滑鼠或 WASD 換格、F 刻；刻好的事件帶刻了什麼、第幾顆）、獎勵卡剛跳出來 0.5 秒內點了不算、新骰子放備用並換上、武器骰跟著武器走、備用武器與撿武器、門的 4 選 1 與重擲 +1（選獎勵時站在門前不能出門）；骰子與武器面板、4 張獎勵卡、刻面畫面放得進介面最大檔；組合（順子、葫蘆、三條、兩對）；物理擲骰：模擬層等桌子回報、鎖住不變、逾時自己抽，桌子真的丟（蓄力條、骰盅）停在桌面上、朝上是平的、回報的面對、保留區不動、平平疊著的移到桌上面不變（斜的才重新決定）、蓄力條每顆瞄桌上的落點（力道最大也先落在桌面上不撞牆）、點骰子照現在的位置（剛移進保留區的不會被點到）、甩骰盅時骰子不卡進盅壁；連線：客戶端照快照建、看得到隊友擲的面、擲骰時不預測移動、自己擲 / 鎖 / 重擲 / 完成經房主、右鍵與獎勵與擲骰次數兩邊一致、只收到自己的獎勵選項；擲骰錄播：隊友的桌子照錄影播（骰子凍住、不送 settled）、播完停在一樣的位置與面、撞擊聲跟著響；多人獎勵：共用 4 個暗選、都選好才揭曉、撞到比骰子（平手再擲）輸的隨機拿剩下的、還沒選的倒地不等、新骰子的技能只出隊伍裡的武器；霧牆：開打圍一圈、玩家出不去、圈外的怪群不會發現、打完收掉、伏擊也開一場；隊長帶隊：隊友跟在隊長身後、自己的移動與翻滾不算、太遠搬過去、開打後自己走；擲骰演出：中強化以上全隊亮起與震動、揭曉叮叮聲一聲比一聲高再中獎音效與橫幅、差一顆可惜、最後一顆能湊到 3 個時放慢與鏡頭推近（其他的面定了、還在滑也算；放慢時阻尼照倍速縮、不能睡；剛開始就停了整個取消）、霧牆畫面淡入淡出；倒地不倒數、打完自動站起 30%、逛地圖倒下馬上站起；倒數時結果總覽；重擲按鈕旁一枚次數籌碼（免費 / 券）、拿到重擲券一枚籌碼飛進右下（滿了不飛）、獎勵標題只寫「選一個獎勵」、新武器放備用回到逛地圖才教按 Tab 換上；逛地圖時怪群標一般 / 菁英；骰盤放進遊戲世界：轉向與位置照擺、真的丟停在骰盤上、滑鼠換算回桌面、擺在霧牆外、有擲骰台就用擲骰台、優先擺牆外、底下有牆時高度照地面、擲骰時底下的地形壓平收起來後長回來（一般模式不換材質）；骰子模式出現的每一招技能（各武器的技能池、大招）與效果都有去背的圖示；獎勵畫面的骰子：平常只有你帶的 6 顆、指著新骰子 / 新武器卡才多那顆、新骰子標出會換掉哪顆且箭頭指向它、底下攤平 6 面、拖曳會轉放開轉回、放得進畫面；選獎勵時被吵醒的怪群回到逛地圖馬上開打；打到一半叫出來的手下也算這一場（死光才選獎勵）；隔牆要繞路的怪群不併進這一場、隔牆靠近不會發現（一般模式照舊）；小模型：走路腳不跨步、不踩出底座，整隻跳著走左右晃、停下收回（一般模式照舊跨步）；骰盤在戰場旁時按在按鈕上的按下與放開不給骰盤、按在骰盤上照樣蓄力，倒數時鏡頭回到自己、骰盤與按鈕收起來只留結果總覽；兩個程序實測：房主開一場、兩人輪流擲，錄影互相送到、播完停在擲的人的面、自己擲的不會被轉回來",
		all.bind([DiceChecks.check_dice_evaluate, DiceChecks.check_dice_fight, DiceChecks.check_dice_auto, DiceChecks.check_dice_no_loot, DiceChecks.check_dice_charges, DiceChecks.check_dice_growth, DiceChecks.check_dice_panels, DiceChecks.check_dice_physics, DiceChecks.check_dice_replay, DiceChecks.check_dice_shared_reward, DiceChecks.check_dice_arena, DiceChecks.check_dice_follow, DiceChecks.check_dice_show, DiceChecks.check_dice_rules, DiceChecks.check_dice_tray, DiceChecks.check_dice_inspect, DiceChecks.check_dice_pending_alert, DiceChecks.check_dice_summoned, DiceChecks.check_dice_reach, DiceChecks.check_dice_figure, DiceChecks.check_dice_panel_clicks, NetChecks.check_net_dice.bind(feel), NetChecks.check_two_processes_dice.bind(feel)]))
	_check("打中回饋與延遲補償（v0.38.0）：延遲 100 ms 時客戶端的火花 / 音效 / 閃白在出招當下出現一次，房主的同一下標 predicted；側移的怪兩邊都判定打中", NetChecks.check_hit_prediction.bind(feel))
	_check("連線武器（D4）：客戶端把倉庫的武器換上手、拖曳合成，兩邊的裝備欄、手上武器、詞條一致；殺怪掉的武器兩邊都看得到", NetChecks.check_net_weapons)
	_check("連線守墓人：客戶端被埋進土裡時自己的畫面也只露半身、爬出來就恢復；守墓人開打變大後，客戶端的半徑與體型跟房主一致", NetChecks.check_net_gravekeeper)
	_check("連線稀有度（D5）：客戶端的稀有度、詞條、名字、半徑、最大生命與房主相同；普通怪的快照不帶稀有度欄位", MonsterChecks.check_net_rarity)
	_check("連線寶箱與背包（D3）：客戶端按 F 開箱、再按 F 打開遺物、重骰一次、選第一個（兩邊骰子與選過的人一致）、拖曳搬動與丟掉、從腳邊拖回背包指定的格子；兩邊的寶箱、靈魂、背包、生效道具一致", NetChecks.check_net_loot)
	_check("連線金幣（v0.45）：房主掉的金幣客戶端看得到；客戶端走過去撿起，兩邊本局金幣都是 1、地上都沒了", NetChecks.check_net_coins)
	_check("連線道具（G）：客戶端看到玩家方的骷髏僕從與鬼火；自己的護盾量跟房主一致（被打後也是）；守護亡靈救下後不倒地並收到 player:saved；碎骨爆裂特效收得到", NetChecks.check_net_items)
	_check("連線倒下與救援（C4）：客戶端跟著房主倒地、不能預測移動，被救起後站起來；客戶端按住 F 也能救起房主", NetChecks.check_net_downed)
	_check("連線挖墳（D6）：層數、事件狀態、進度、難度、怪潮、走進出口、屍體的主人與挖墳點在客戶端相同", EventChecks.check_net_event)
	_check("兩個程序連線（C1）：headless 照玩家順序（主選單多人頁開房 / 加入）連線（ENet），兩邊都沒停在暫停、收得到輸入、特效在走、自己的角色各移動約 13 單位，停下後兩邊的玩家位置一致（< 0.01）", NetChecks.check_two_processes.bind(feel))
	_check("兩個程序連線道具（G）：房主帶亡者大軍、骨製護盾、鬼火燈籠打一群怪，兩邊這一局都看過玩家方的骷髏僕從，兩份 log 沒有執行期錯誤", NetChecks.check_two_processes_items.bind(feel))

	await _run_all()
	_log.store_line("\n手感量測（給 docs/手感對照.md）：\n    " + "\n    ".join(CheckKit._feel_lines))
	for w in CheckKit._worlds:
		w.clear()
	CheckKit._worlds.clear()
	NetChecks.cleanup()
	MonsterChecks.cleanup()
	EventChecks.cleanup()
	var summary := "%d / %d 通過" % [_passed, _passed + _failed]
	_log.store_line("\n" + summary)
	_log.close()
	print(("\n" if _failed > 0 else "") + summary + "（完整結果：godot/tests/check_last.log）")
	OS.remove_logger(_errors)
	quit(1 if _failed > 0 else 0)


func _check(title: String, fn: Callable) -> void:
	_items.append([title, fn])


# --shuffle=種子：打亂順序跑，項目之間有依賴（共用的狀態、靜態快取、存檔）就會失敗；--only=標題開頭：只跑相符的項目
func _run_all() -> void:
	var only := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			only = arg.get_slice("=", 1)
		if arg.begins_with("--shuffle="):
			var rng := RandomNumberGenerator.new()
			rng.seed = arg.get_slice("=", 1).to_int()
			for i in range(_items.size() - 1, 0, -1):
				var j := rng.randi_range(0, i)
				var t: Variant = _items[i]
				_items[i] = _items[j]
				_items[j] = t
			_log.store_line("（打亂順序，種子 %s）\n" % arg.get_slice("=", 1))
	for it: Array in _items:
		if only == "" or (it[0] as String).begins_with(only):
			await _run_one(it[0], it[1])


# 檢查函式可以 await（要等畫面更新一幀才量得準的，例如換過文字的介面尺寸）；沒 await 的照舊同步跑完、不會多跑幀
func _run_one(title: String, fn: Callable) -> void:
	var errors_before := _errors.count
	# 跑到哪一項：被 release.mjs 逾時強制停止時，這個檔留下的就是卡住的那一項（2026-11-25、11-26 兩次都在第 143 項後超過 3 分鐘）
	var started := Time.get_ticks_msec()
	var running := FileAccess.open("res://tests/check_running.txt", FileAccess.WRITE)
	if running != null:
		running.store_line("第 %d 項開始（已跑 %.1f 秒）：%s" % [_passed + _failed + 1, (started - _t0) / 1000.0, title.left(60)])
		running.close()
	var result: Variant = await fn.call()
	var took := (Time.get_ticks_msec() - started) / 1000.0
	var err: String = result if result is String else "檢查函式沒有回傳結果"
	if _errors.count > errors_before:
		err = "執行期間發生 %d 個錯誤，最後一個：%s" % [_errors.count - errors_before, _errors.last]
	if err == "":
		_passed += 1
		_log.store_line("✔ " + title)
	else:
		_failed += 1
		var line := "✘ %s\n    %s" % [title, err]
		_log.store_line(line)
		print(line)
	if took >= SLOW_ITEM:
		_log.store_line("    耗時 %.1f 秒" % took)
	for note in CheckKit._notes:
		_log.store_line("    " + note)
	CheckKit._notes.clear()
