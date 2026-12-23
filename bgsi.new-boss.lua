-- [[ Auto Glacier Guardian | BGSI | Standalone ]]

local WindUI = loadstring(game:HttpGet("https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"))()

local S = {
	Players = game:GetService("Players"),
	Run = game:GetService("RunService"),
	RS = game:GetService("ReplicatedStorage"),
}
local player = S.Players.LocalPlayer
local unloaded = false
local _tag = string.char(36, 102, 103, 116)

local Cleanup = { id = _tag, threads = {}, conns = {} }
local function trackThread(t) if t then Cleanup.threads[#Cleanup.threads + 1] = t end return t end
local function trackConn(c) if c then Cleanup.conns[#Cleanup.conns + 1] = c end return c end
local function registerControl() end
local function scheduleSave() end
pcall(function() player:SetAttribute("_sig", _tag) end)

local Window = WindUI:CreateWindow({
	Title = "Auto Glacier Guardian",
	Icon = "swords",
	Author = "BGSI",
	Folder = _tag,
	Size = UDim2.fromOffset(500, 420),
	Theme = "Dark",
	ToggleKey = Enum.KeyCode.RightShift,
	User = { Enabled = false },
})

local Tab = Window:Tab({ Title = "Босс", Icon = "swords" })

local network = S.RS:FindFirstChild("Shared")
	and S.RS.Shared:FindFirstChild("Framework")
	and S.RS.Shared.Framework:FindFirstChild("Network")
	and S.RS.Shared.Framework.Network:FindFirstChild("Remote")
local remote = network and network:FindFirstChild("RemoteEvent")
if not remote then
	warn("[Boss] RemoteEvent не найден — авто-босс не будет работать")
end

--================ AUTO GLACIER GUARDIAN ================
local BossSec = Tab:Section({ Title = "Auto Glacier Guardian", Icon = "swords" })

getgenv()[_tag .. "Profiler"] = getgenv()[_tag .. "Profiler"] or {
	pickSum = 0, pickMax = 0, pickN = 0,
	radiiSum = 0, radiiMax = 0, radiiN = 0,
	zonesSum = 0, zonesMax = 0, zonesN = 0,
	fireCount = 0,
}
local prof = getgenv()[_tag .. "Profiler"]

local function profAdd(keySum, keyMax, keyN, dtSec)
	local val = dtSec * 1000
	prof[keySum] = (prof[keySum] or 0) + val
	if val > (prof[keyMax] or 0) then prof[keyMax] = val end
	prof[keyN] = (prof[keyN] or 0) + 1
end

local bossState = {
	autoRunning = false,
	inFight = false,
	useTicket = true,
	diffIdx = 1,
	nextTryAt = 0,
	currentZone = nil,
	activeAttacks = {},
	dodgeUntil = 0,
	clickSeq = 0,
	lastClickAt = 0,
	wins = 0, losses = 0, hits = 0,
	lastBossHP = nil, playerHP = nil,
	arenaCenter = Vector3.new(16000, 1002, 0),
	threads = {},
	upgradeAuto = false,
	upgradeThread = nil,
	stripArenaFX = true,
}
local DIFFS = { "Demon", "Insane", "Hard", "Medium", "Easy" }
local UPGRADE_ORDER = { "ClickDamage", "ExtraDrops", "DoubleDropChance" }
local UPGRADE_INTERVAL = 60
local CLICK_DELAY = 0.05
local TP_OFFSET = Vector3.new(0, 4, 0)

local bossStatus = BossSec:Paragraph({ Title = "Статус", Content = "Ожидание" })
local bossStats  = BossSec:Paragraph({ Title = "Метрики", Content = "Побед: 0 | Пораж: 0 | MyHP: - | BossHP: - | Hits: 0" })

local function bossLog(msg)
	bossStatus:SetDesc(tostring(msg))
end

local function flatDist(a, b)
	return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude
end

-- Кеш HumanoidRootPart
local cachedRoot = nil
local function getRoot()
	if cachedRoot and cachedRoot.Parent then return cachedRoot end
	local c = player.Character
	local r = c and c:FindFirstChild("HumanoidRootPart")
	cachedRoot = (r and r:IsA("BasePart")) and r or nil
	return cachedRoot
end
trackConn(player.CharacterAdded:Connect(function() cachedRoot = nil end))

local function isZoneAlive(p)
	return p and p.Parent and p:IsA("BasePart") and p.Transparency < 0.65 and p.Size.Y >= 8 and p.Size.Z >= 8
end

-- Кеш и подписка на зоны Arena (без GetDescendants в бою)
local trackedArena = nil
local knownZones = {}
local arenaConns = {}
local zonesCache, zonesCacheAt = {}, 0

local function clearArenaTrack()
	for _, c in ipairs(arenaConns) do pcall(function() c:Disconnect() end) end
	table.clear(arenaConns)
	table.clear(knownZones)
	table.clear(zonesCache)
	trackedArena = nil
end

local function optimizeArenaObj(o)
	if not bossState.stripArenaFX then return end
	if o:IsA("ParticleEmitter") or o:IsA("Trail") or o:IsA("Beam")
		or o:IsA("PointLight") or o:IsA("SpotLight") or o:IsA("SurfaceLight") then
		o.Enabled = false
	elseif o:IsA("BasePart") and o.Name ~= "Zone" and o.Name ~= "zone" then
		o.CastShadow = false
	end
end

local function ensureArenaTracked()
	local arena = workspace:FindFirstChild("Arena")
	if not arena then
		if trackedArena then clearArenaTrack() end
		return nil
	end
	if trackedArena == arena then return arena end

	clearArenaTrack()
	trackedArena = arena

	for _, o in ipairs(arena:GetDescendants()) do
		if (o.Name == "Zone" or o.Name == "zone") and o:IsA("BasePart") then
			knownZones[o] = true
		else
			optimizeArenaObj(o)
		end
	end

	arenaConns[#arenaConns + 1] = trackConn(arena.DescendantAdded:Connect(function(o)
		if (o.Name == "Zone" or o.Name == "zone") and o:IsA("BasePart") then
			knownZones[o] = true
			zonesCacheAt = 0
		else
			optimizeArenaObj(o)
		end
	end))

	arenaConns[#arenaConns + 1] = trackConn(arena.DescendantRemoving:Connect(function(o)
		if knownZones[o] then
			knownZones[o] = nil
			zonesCacheAt = 0
		end
	end))

	return arena
end

local function getLiveZones()
	local t0 = os.clock()
	local now = t0
	if now - zonesCacheAt < 0.25 then
		profAdd("zonesSum", "zonesMax", "zonesN", os.clock() - t0)
		return zonesCache
	end

	local list = {}
	if ensureArenaTracked() then
		for z in pairs(knownZones) do
			if not z or not z.Parent then
				knownZones[z] = nil
			elseif isZoneAlive(z) then
				list[#list + 1] = z
			end
		end
	end

	zonesCache = list
	zonesCacheAt = now
	profAdd("zonesSum", "zonesMax", "zonesN", os.clock() - t0)
	return list
end

-- Кеш радиусов AOE-колец
local radiiCache, radiiCacheAt = nil, 0
local function readRingsRadii(force)
	local t0 = os.clock()
	if not force and (t0 - radiiCacheAt < 0.25) then
		profAdd("radiiSum", "radiiMax", "radiiN", os.clock() - t0)
		return radiiCache
	end

	local arena = workspace:FindFirstChild("Arena")
	local ringsPart = arena and arena:FindFirstChild("Rings")
	if not ringsPart or not ringsPart:IsA("BasePart") then
		radiiCache = nil
		radiiCacheAt = t0
		profAdd("radiiSum", "radiiMax", "radiiN", os.clock() - t0)
		return nil
	end
	local sg = ringsPart:FindFirstChildOfClass("SurfaceGui")
	if not sg then
		radiiCache = nil
		radiiCacheAt = t0
		profAdd("radiiSum", "radiiMax", "radiiN", os.clock() - t0)
		return nil
	end
	local half = ringsPart.Size.X * 0.5
	local radii = {}
	for _, ch in ipairs(sg:GetDescendants()) do
		if ch.Name == "Back" and ch:IsA("Frame") and ch.Size.X.Scale > 0.01 then
			radii[#radii + 1] = ch.Size.X.Scale * half
		end
	end
	if #radii == 0 then
		radiiCache = nil
	else
		table.sort(radii)
		radiiCache = radii
	end
	radiiCacheAt = t0
	profAdd("radiiSum", "radiiMax", "radiiN", os.clock() - t0)
	return radiiCache
end

local function insideWalls(pos)
	local c = bossState.arenaCenter
	return math.abs(pos.X - c.X) <= 84 and math.abs(pos.Z - c.Z) <= 84
end

local function getDangerScore(pos)
	local score, center = 0, bossState.arenaCenter
	for _, atk in pairs(bossState.activeAttacks) do
		local name = tostring(atk.Attack)
		if name == "Throw" and typeof(atk.Target) == "Vector3" then
			if flatDist(pos, atk.Target) < 22 then score += 100 end
		elseif name == "SlashSideways" then
			if flatDist(pos, center) < 84 and typeof(atk.Facing) == "Vector3" then
				local dir = Vector2.new(pos.X - center.X, pos.Z - center.Z)
				local face = Vector2.new(atk.Facing.X, atk.Facing.Z)
				if dir.Magnitude > 0.1 and face.Magnitude > 0.1 and dir.Unit:Dot(face.Unit) > 0.18 then
					score += 100
				end
			end
		elseif name == "AOE" then
			local dc = flatDist(pos, center)
			local radii = atk.ringRadii
			if radii and #radii > 0 then
				for _, r in ipairs(radii) do
					if math.abs(dc - r) < 15.5 then score += 100; break end
				end
			elseif dc > 15 then
				score += 80
			end
		else
			local lineDir = nil
			if typeof(atk.Target) == "Vector3" then
				local v = Vector2.new(atk.Target.X - center.X, atk.Target.Z - center.Z)
				if v.Magnitude > 1 then lineDir = v.Unit end
			end
			if not lineDir and typeof(atk.Facing) == "Vector3" then
				local v = Vector2.new(atk.Facing.X, atk.Facing.Z)
				if v.Magnitude > 0.1 then lineDir = v.Unit end
			end
			if lineDir then
				local toPos = Vector2.new(pos.X - center.X, pos.Z - center.Z)
				if toPos:Dot(lineDir) > 0 and math.abs(toPos.X * lineDir.Y - toPos.Y * lineDir.X) < 19 then
					score += 100
				end
			end
			if typeof(atk.Target) == "Vector3" and flatDist(pos, atk.Target) < 24 then score += 50 end
		end
	end
	return score
end

local function pickSafeSpot()
	local t0 = os.clock()
	local live = getLiveZones()
	local root = getRoot()
	local myPos = root and root.Position or Vector3.zero
	local bestZ, bestD = nil, math.huge
	for _, z in ipairs(live) do
		local d = getDangerScore(z.Position)
		if d < bestD or (d == bestD and bestZ and flatDist(z.Position, myPos) < flatDist(bestZ.Position, myPos)) then
			bestD = d; bestZ = z
		end
	end
	if bestZ and bestD == 0 then
		profAdd("pickSum", "pickMax", "pickN", os.clock() - t0)
		return bestZ.Position, bestZ, 0
	end

	local candRadii = {}
	for _, atk in pairs(bossState.activeAttacks) do
		if atk.Attack == "AOE" and atk.ringRadii and #atk.ringRadii >= 2 then
			for i = 1, #atk.ringRadii - 1 do
				local mid = (atk.ringRadii[i] + atk.ringRadii[i + 1]) * 0.5
				if mid >= 18 and mid <= 105 then candRadii[#candRadii + 1] = mid end
			end
		end
	end
	if #candRadii == 0 then candRadii = { 22, 55, 59, 82 } end

	local center = bossState.arenaCenter
	local bestPos, bestPosD = nil, math.huge
	for _, rad in ipairs(candRadii) do
		for i = 0, 15 do
			local ang = i * (math.pi / 8)
			local cand = Vector3.new(center.X + math.cos(ang) * rad, center.Y, center.Z + math.sin(ang) * rad)
			if insideWalls(cand) then
				local d = getDangerScore(cand)
				if d < bestPosD or (d == bestPosD and bestPos and flatDist(cand, myPos) < flatDist(bestPos, myPos)) then
					bestPosD = d; bestPos = cand
				end
			end
		end
	end
	profAdd("pickSum", "pickMax", "pickN", os.clock() - t0)
	if bestZ and bestD <= bestPosD then return bestZ.Position, bestZ, bestD end
	return bestPos, nil, bestPosD
end

local function tryDodgeNow(hitAt)
	local root = getRoot()
	if not bossState.autoRunning or not bossState.inFight or not root then return end
	if getDangerScore(root.Position) > 0 then
		local pos, zPart = pickSafeSpot()
		if pos then
			pcall(function() root.CFrame = CFrame.new(pos + TP_OFFSET) end)
			bossState.currentZone = zPart
			local rem = (hitAt and hitAt > 0) and (hitAt - workspace:GetServerTimeNow()) or 0.5
			bossState.dodgeUntil = math.max(bossState.dodgeUntil, os.clock() + math.clamp(rem, 0.1, 5) + 0.35)
		end
	end
end

local function stopBossThreads()
	for _, t in ipairs(bossState.threads) do pcall(task.cancel, t) end
	table.clear(bossState.threads)
	clearArenaTrack()
end

local function combatLoop()
	local nextPickAt = 0
	while bossState.autoRunning and not unloaded do
		S.Run.Heartbeat:Wait()
		if not bossState.autoRunning or unloaded then break end
		if bossState.inFight then
			local now = os.clock()
			local root = getRoot()
			if root and now >= bossState.dodgeUntil and now >= nextPickAt and not isZoneAlive(bossState.currentZone) then
				nextPickAt = now + 0.15
				local pos, zPart, d = pickSafeSpot()
				if zPart and d == 0 then
					bossState.currentZone = zPart
					pcall(function() root.CFrame = CFrame.new(pos + TP_OFFSET) end)
				end
			end
			if now - bossState.lastClickAt >= CLICK_DELAY then
				bossState.lastClickAt = now
				bossState.clickSeq += 1
				prof.fireCount = (prof.fireCount or 0) + 1
				pcall(function() remote:FireServer("BossClick", bossState.clickSeq) end)
			end
		end
	end
end

local function cycleLoop()
	while bossState.autoRunning and not unloaded do
		if not bossState.inFight then
			if os.clock() < bossState.nextTryAt then
				bossLog(string.format("Пауза %.1fс...", bossState.nextTryAt - os.clock()))
				task.wait(0.2)
				continue
			end
			local diff = DIFFS[bossState.diffIdx]
			bossLog("Запуск " .. diff .. "...")
			pcall(function() remote:FireServer("StartMinigame", "Glacier Guardian", diff) end)
			local t0 = os.clock()
			while bossState.autoRunning and not bossState.inFight and (os.clock() - t0 < 1.5) do task.wait(0.1) end
			if not bossState.autoRunning then break end
			if not bossState.inFight then
				if bossState.useTicket then
					bossLog("Юзаю Super Ticket...")
					pcall(function() remote:FireServer("SkipMinigameCooldown", "Glacier Guardian") end)
					task.wait(0.6)
					if not bossState.autoRunning then break end
					bossLog("Старт " .. diff .. "...")
					pcall(function() remote:FireServer("StartMinigame", "Glacier Guardian", diff) end)
					local t1 = os.clock()
					while bossState.autoRunning and not bossState.inFight and (os.clock() - t1 < 2.0) do task.wait(0.1) end
					if bossState.autoRunning and not bossState.inFight then
						bossLog("Не запустилось (нет тикетов?)")
						task.wait(3.0)
					end
				else
					bossLog("Ожидание КД...")
					task.wait(3.0)
				end
			end
		else
			task.wait(0.25)
		end
	end
end

local function upgradeLoop()
	while bossState.upgradeAuto and not unloaded do
		for _, name in ipairs(UPGRADE_ORDER) do
			if not bossState.upgradeAuto or unloaded then break end
			pcall(function() remote:FireServer("BuyGlacierBossUpgrade", name) end)
			task.wait(0.4)
		end
		local waited = 0
		while bossState.upgradeAuto and not unloaded and waited < UPGRADE_INTERVAL do
			task.wait(1)
			waited += 1
		end
	end
	bossState.upgradeThread = nil
end

if remote then
	trackConn(remote.OnClientEvent:Connect(function(ev, ...)
		local args = table.pack(...)
		if ev == "StartMinigame" then
			local a1 = args[1]
			if type(a1) == "table" and type(a1.Boss) == "table" then
				bossState.inFight = true
				bossState.currentZone = nil
				table.clear(bossState.activeAttacks)
				bossState.dodgeUntil = 0
				zonesCacheAt = 0
				radiiCacheAt = 0
				if typeof(a1.Boss.Origin) == "Vector3" then
					bossState.arenaCenter = Vector3.new(a1.Boss.Origin.X, a1.Boss.Origin.Y + 2.2, a1.Boss.Origin.Z)
				end
				bossState.playerHP = tonumber(a1.Boss.PlayerHealth) or bossState.playerHP
				bossState.lastBossHP = tonumber(a1.Boss.Health) or bossState.lastBossHP
				ensureArenaTracked()
				bossLog("В бою (" .. tostring(a1.Difficulty or DIFFS[bossState.diffIdx]) .. ")")
			end
		elseif ev == "FinishMinigame" then
			local res = tostring(args[1])
			bossState.inFight = false
			bossState.nextTryAt = os.clock() + 7
			table.clear(bossState.activeAttacks)
			bossState.currentZone = nil
			bossState.dodgeUntil = 0
			if res == "Win" then
				bossState.wins += 1
				bossLog("Победа! Ждём 7с...")
			else
				bossState.losses += 1
				bossLog(res .. " — ждём 7с...")
			end
		elseif ev == "BossAttack" then
			local a1 = args[1]
			if type(a1) == "table" then
				-- старый сервер: одна атака, новый: список атак
				local list = a1.Id and { a1 } or a1
				for _, atk in pairs(list) do
					if type(atk) == "table" and atk.Id then
						bossState.activeAttacks[atk.Id] = atk
						if atk.Attack == "AOE" then
							atk.ringRadii = readRingsRadii(true)
							if not atk.ringRadii then
								task.spawn(function()
									for _ = 1, 3 do
										task.wait(0.025)
										if bossState.activeAttacks[atk.Id] ~= atk then break end
										local r = readRingsRadii(true)
										if r then
											atk.ringRadii = r
											tryDodgeNow(atk.HitAt)
											break
										end
									end
								end)
							end
						end
					end
				end
				for _, atk in pairs(list) do
					if type(atk) == "table" and atk.Id then
						tryDodgeNow(atk.HitAt)
					end
				end
			end
		elseif ev == "BossAttackResolved" then
			local id, newHP = args[1], tonumber(args[2])
			bossState.activeAttacks[id] = nil
			if not next(bossState.activeAttacks) then bossState.dodgeUntil = 0 end
			if newHP then
				if bossState.playerHP and newHP < bossState.playerHP then
					bossState.hits += 1
				end
				bossState.playerHP = newHP
			end
		elseif ev == "BossHealth" then
			bossState.lastBossHP = tonumber(args[1])
		end
	end))
end

-- ===== UI =====
local bossToggle = BossSec:Toggle({
	Title = "Авто-Босс",
	Desc = "Запускает цикл боёв с Glacier Guardian",
	Value = false,
	Callback = function(v)
		bossState.autoRunning = v
		if v then
			stopBossThreads()
			bossState.currentZone = nil
			ensureArenaTracked()
			local root = getRoot()
			if root and flatDist(root.Position, bossState.arenaCenter) < 150 then
				bossState.inFight = true
				bossLog("В бою")
			else
				bossState.inFight = false
				bossState.nextTryAt = 0
			end
			bossState.threads[#bossState.threads + 1] = trackThread(task.spawn(combatLoop))
			bossState.threads[#bossState.threads + 1] = trackThread(task.spawn(cycleLoop))
		else
			stopBossThreads()
			bossLog("Остановлено")
		end
		scheduleSave()
	end,
})
registerControl("boss.auto", function(v) bossToggle:Set(v) end, function() return bossState.autoRunning end)

local diffDD = BossSec:Dropdown({
	Title = "Сложность",
	Desc = "Demon / Insane / Hard / Medium / Easy",
	Values = DIFFS,
	Value = DIFFS[bossState.diffIdx],
	Multi = false,
	Callback = function(sel)
		for i, d in ipairs(DIFFS) do if d == sel then bossState.diffIdx = i; break end end
		scheduleSave()
	end,
})
registerControl("boss.diff", function(v) diffDD:Set(v) end, function() return DIFFS[bossState.diffIdx] end)

local ticketToggle = BossSec:Toggle({
	Title = "Использовать Super Ticket",
	Desc = "Сбрасывает КД, если бой не стартовал",
	Value = true,
	Callback = function(v) bossState.useTicket = v; scheduleSave() end,
})
registerControl("boss.ticket", function(v) ticketToggle:Set(v) end, function() return bossState.useTicket end)

local upgradeToggle = BossSec:Toggle({
	Title = "Авто-апгрейды",
	Desc = "Раз в 60с шлёт ClickDamage → ExtraDrops → DoubleDropChance",
	Value = true,
	Callback = function(v)
		bossState.upgradeAuto = v
		if v then
			if not bossState.upgradeThread then
				bossState.upgradeThread = trackThread(task.spawn(upgradeLoop))
			end
		else
			if bossState.upgradeThread then
				pcall(task.cancel, bossState.upgradeThread)
				bossState.upgradeThread = nil
			end
		end
		scheduleSave()
	end,
})
registerControl("boss.upgrade", function(v) upgradeToggle:Set(v) end, function() return bossState.upgradeAuto end)

-- Обновление метрик раз в 0.25с
trackThread(task.spawn(function()
	while not unloaded do
		task.wait(0.25)
		if unloaded then break end
		bossStats:SetDesc(string.format("Побед:%d | Пораж:%d | MyHP:%s | BossHP:%s | Hits:%d",
			bossState.wins, bossState.losses,
			tostring(bossState.playerHP or "-"),
			tostring(bossState.lastBossHP or "-"),
			bossState.hits))
	end
end))
--================ КОНЕЦ AUTO GLACIER GUARDIAN ================

pcall(function() Tab:Select() end)
