--!nonstrict
-- Place this LocalScript in StarterPlayer > StarterPlayerScripts.
-- Client camera mechanic for a game you develop. No server or external dependencies.
-- Settings survive character respawns, but reset when the player leaves.

--<< SERVICES >>---------------------------------------------------------------------
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local GUI_NAME = "SmoothLockSettings"
if playerGui:FindFirstChild(GUI_NAME) then
	warn("SmoothLock is already running. Keep only one copy in StarterPlayerScripts.")
	return
end

--<< SETTINGS >>---------------------------------------------------------------------
local Settings = {
	Enabled = true,
	TargetPlayers = true,
	TargetNPCs = false, -- Tag NPC Models "AimTarget" using Studio's Tags property.
	TeamCheck = true,
	LineOfSight = false,
	ShowRadius = false,
	ESP = true,
	ESPThroughWalls = true,
	ESPShowName = false,
	ESPShowDistance = false,
	ESPShowHealth = true,
	ESPShowOffscreen = true,
	LockMode = "Hold",
	ESPMode = "Toggle",
	Radius = 220, -- Screen pixels around the center of the viewport.
	MaxDistance = 500, -- Studs from the camera.
	Duration = 0.3, -- Seconds for initial acquisition / switching targets.
	Tracking = 15, -- Exponential response rate; larger = faster following.
	AimPart = "Head",
	Curve = {0.25, 0.10, 0.25, 1.00}, -- Cubic Bezier: x1, y1, x2, y2.
	Keys = {Lock = Enum.KeyCode.LeftControl, Next = Enum.KeyCode.T, Menu = Enum.KeyCode.RightShift, ESP = Enum.KeyCode.LeftAlt},
}

local connections = {}
local alive = true
local target, startRotation, goalRotation, currentRotation
local lastHeldTarget
local elapsed, blockedTime = 0, 0
local blockedGrace = 0.2
local captureAction, captureDeadline, suppressUntil = nil, 0, 0
local dragInput, dragCallback
local curveDirty = true
local refreshers, keyButtons, bindings = {}, {}, {}
local actionHandlers = {}
local inputActions = {}
local holdStates = {Lock = false, ESP = false}
local lastModePress = {Lock = 0, ESP = 0}
local DOUBLE_PRESS_WINDOW = 0.3
local renderName = "SmoothLock_" .. HttpService:GenerateGUID(false)
local context
local cleanup
local savedMouseBehavior, savedMouseIconEnabled
local mouseStateSaved = false

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

local function create(className, properties, parent)
	local object = Instance.new(className)
	for key, value in pairs(properties) do object[key] = value end
	object.Parent = parent
	return object
end

--<< UI HELPERS >>-------------------------------------------------------------------
local colors = {
	Background = Color3.fromRGB(14, 14, 16), Panel = Color3.fromRGB(23, 23, 26),
	Control = Color3.fromRGB(37, 37, 41), Text = Color3.fromRGB(242, 242, 244),
	Muted = Color3.fromRGB(145, 145, 152), Accent = Color3.fromRGB(205, 205, 210),
	Second = Color3.fromRGB(255, 255, 255), Visible = Color3.fromRGB(65, 214, 122),
	Grid = Color3.fromRGB(55, 55, 61), Danger = Color3.fromRGB(224, 72, 83),
	Positive = Color3.fromRGB(65, 214, 122), Slider = Color3.fromRGB(63, 137, 255),
}
local gui = create("ScreenGui", {
	Name = GUI_NAME, ResetOnSpawn = false, IgnoreGuiInset = true,
	DisplayOrder = 30, ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, playerGui)

local function round(object, radius)
	create("UICorner", {CornerRadius = UDim.new(0, radius or 7)}, object)
end

local function label(parent, text, size, position)
	return create("TextLabel", {
		Text = text, Size = size or UDim2.fromScale(1, 1), Position = position or UDim2.new(),
		BackgroundTransparency = 1, TextColor3 = colors.Text, TextSize = 13,
		Font = Enum.Font.Gotham, TextXAlignment = Enum.TextXAlignment.Left,
	}, parent)
end

local function button(parent, text, size, position)
	local b = create("TextButton", {
		Text = text, Size = size, Position = position or UDim2.new(), BorderSizePixel = 0,
		BackgroundColor3 = colors.Control, TextColor3 = colors.Text,
		Font = Enum.Font.GothamMedium, TextSize = 12, AutoButtonColor = true,
	}, parent)
	round(b)
	return b
end

-- The reticle uses full viewport coordinates, independently of the settings panel.
local radiusRing = create("Frame", {
	Name = "AcquisitionRadius", AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(440, 440),
	BackgroundTransparency = 1, BorderSizePixel = 0,
}, gui)
round(radiusRing, 10000)
create("UIStroke", {Color = colors.Accent, Transparency = 0.65, Thickness = 1}, radiusRing)
local marker = create("Frame", {
	Name = "TargetMarker", Size = UDim2.fromOffset(12, 12),
	AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1, Visible = false,
}, gui)
round(marker, 20)
create("UIStroke", {Color = colors.Accent, Thickness = 2}, marker)

local panel = create("Frame", {
	Name = "Panel", Size = UDim2.fromOffset(480, 500), Position = UDim2.fromOffset(20, 80),
	BackgroundColor3 = colors.Background, BorderSizePixel = 0, Active = true, ZIndex = 5,
}, gui)
round(panel, 14)
create("UIStroke", {Color = Color3.fromRGB(60, 60, 65), Transparency = 0.25, Thickness = 1}, panel)
local sidebar = create("Frame", {
	Name = "Navigation", Size = UDim2.new(0, 100, 1, 0),
	BackgroundColor3 = Color3.fromRGB(18, 18, 20), BorderSizePixel = 0,
}, panel)
round(sidebar, 14)
create("Frame", {
	Position = UDim2.new(1, -1, 0, 12), Size = UDim2.new(0, 1, 1, -24),
	BackgroundColor3 = colors.Grid, BorderSizePixel = 0,
}, sidebar)
local tabs = create("Frame", {
	Size = UDim2.new(1, -16, 0, 160), Position = UDim2.fromOffset(8, 12),
	BackgroundTransparency = 1,
}, sidebar)
local pages, tabButtons = {}, {}
local activePage = "Aim"
for i, name in ipairs({"Aim", "Easing", "Visuals", "Keybinds"}) do
	tabButtons[name] = button(tabs, name, UDim2.new(1, 0, 0, 32), UDim2.fromOffset(0, (i - 1) * 40))
	tabButtons[name].TextXAlignment = Enum.TextXAlignment.Left
	create("UIPadding", {PaddingLeft = UDim.new(0, 10)}, tabButtons[name])
	local page = create("ScrollingFrame", {
		Name = name, Position = UDim2.fromOffset(116, 12), Size = UDim2.new(1, -128, 1, -24),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 4,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(),
		ScrollingDirection = Enum.ScrollingDirection.Y, Visible = name == activePage,
		ClipDescendants = false
	}, panel)
	create("UIPadding", {PaddingRight = UDim.new(0, 10), PaddingBottom = UDim.new(0, 8)}, page)
	create("UIListLayout", {Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder}, page)
	pages[name] = page
end

local function setStatus(text)
	-- Status messages are intentionally hidden; controls remain uncluttered.
end

local function release(text)
	if holdStates.Lock and target then lastHeldTarget = target end
	target, startRotation, goalRotation, currentRotation = nil, nil, nil, nil
	elapsed, blockedTime = 0, 0
	marker.Visible = false
	setStatus(text or "Ready")
end

local function refresh()
	for _, callback in ipairs(refreshers) do callback() end
end

local function row(parent, height)
	local frame = create("Frame", {
		Size = UDim2.new(1, 0, 0, height), BackgroundColor3 = colors.Panel,
		BorderSizePixel = 0,
		LayoutOrder = #parent:GetChildren(),
	}, parent)
	round(frame, 9)
	create("UIStroke", {Color = colors.Grid, Transparency = 0.45, Thickness = 1}, frame)
	return frame
end

local function note(parent, text, height)
	local textLabel = label(row(parent, height or 46), text)
	textLabel.TextWrapped = true
	textLabel.TextColor3 = colors.Muted
	textLabel.TextSize = 12
	return textLabel
end

local function toggle(parent, text, key)
	local frame = row(parent, 36)
	label(frame, text, UDim2.new(1, -104, 1, 0), UDim2.fromOffset(12, 0))
	local b = button(frame, "", UDim2.fromOffset(64, 24), UDim2.new(1, -76, 0.5, -12))
	table.insert(refreshers, function()
		b.Text = Settings[key] and "ON" or "OFF"
		b.TextColor3 = Settings[key] and colors.Positive or colors.Danger
		b.BackgroundColor3 = Settings[key] and Color3.fromRGB(24, 53, 36) or Color3.fromRGB(57, 27, 31)
	end)
	connect(b.Activated, function()
		Settings[key] = not Settings[key]
		local visualOnly = key == "ShowRadius" or string.sub(key, 1, 3) == "ESP"
		if target and not visualOnly then release("Settings changed; select a target") end
		refresh()
	end)
end

local function modeControl(parent, text, key)
	local frame = row(parent, 36)
	label(frame, text, UDim2.new(1, -134, 1, 0), UDim2.fromOffset(12, 0))
	local b = button(frame, "", UDim2.fromOffset(92, 24), UDim2.new(1, -104, 0.5, -12))
	table.insert(refreshers, function()
		b.Text = Settings[key]
		b.TextColor3 = Settings[key] == "Hold" and colors.Text or colors.Muted
	end)
	connect(b.Activated, function()
		Settings[key] = Settings[key] == "Toggle" and "Hold" or "Toggle"
		if key == "LockMode" then
			lastModePress.Lock = 0
			holdStates.Lock = false
			release()
		else
			lastModePress.ESP = 0
			holdStates.ESP = false
			Settings.ESP = false
		end
		refresh()
	end)
end

local function pointer(input)
	return Vector2.new(input.Position.X, input.Position.Y)
end

local function stopDrag()
	dragInput, dragCallback = nil, nil
	for _, page in pairs(pages) do page.ScrollingEnabled = true end
end

local function beginDrag(input, callback)
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
	dragInput, dragCallback = input, callback
	for _, page in pairs(pages) do page.ScrollingEnabled = false end
	callback(pointer(input))
end

local function slider(parent, text, key, minimum, maximum, step, format)
	local frame = row(parent, 58)
	label(frame, text, UDim2.new(1, -112, 0, 26), UDim2.fromOffset(12, 1))
	local box = create("TextBox", {
		Size = UDim2.fromOffset(72, 22), Position = UDim2.new(1, -84, 0, 3),
		BackgroundColor3 = colors.Control, BorderSizePixel = 0, TextColor3 = colors.Text,
		Font = Enum.Font.Gotham, TextSize = 13, ClearTextOnFocus = false,
	}, frame)
	round(box)
	local track = button(frame, "", UDim2.new(1, -24, 0, 20), UDim2.fromOffset(12, 31))
	track.BackgroundTransparency = 1
	track.AutoButtonColor = false
	local rail = create("Frame", {
		Size = UDim2.new(1, 0, 0, 4), Position = UDim2.new(0, 0, 0.5, -2),
		BackgroundColor3 = colors.Grid, BorderSizePixel = 0,
	}, track)
	local fill = create("Frame", {Size = UDim2.fromScale(0, 1), BackgroundColor3 = colors.Slider, BorderSizePixel = 0}, rail)
	local knob = create("Frame", {
		Size = UDim2.fromOffset(14, 14), AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = colors.Slider, BorderSizePixel = 0,
	}, track)
	round(knob, 20)
	local function update()
		local value = Settings[key]
		local fraction = (value - minimum) / (maximum - minimum)
		fill.Size = UDim2.fromScale(fraction, 1)
		knob.Position = UDim2.fromScale(fraction, 0.5)
		if not box:IsFocused() then box.Text = string.format(format or "%.2f", value) end
	end
	local function set(value)
		if value ~= value or math.abs(value) == math.huge then update(); return end
		Settings[key] = math.clamp(math.round(value / step) * step, minimum, maximum)
		if key == "Duration" and target then release("Duration changed; select a target") end
		update()
	end
	table.insert(refreshers, update)
	connect(box.FocusLost, function() set(tonumber(box.Text) or Settings[key]); update() end)
	connect(track.InputBegan, function(input)
		beginDrag(input, function(position)
			local fraction = math.clamp((position.X - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
			set(minimum + fraction * (maximum - minimum))
		end)
	end)
end

--<< AIM SETTINGS >>-----------------------------------------------------------------
toggle(pages.Aim, "Enable camera lock", "Enabled")
modeControl(pages.Aim, "Aimlock input mode", "LockMode")
toggle(pages.Aim, "Target players", "TargetPlayers")
toggle(pages.Aim, "Target tagged NPCs", "TargetNPCs")
toggle(pages.Aim, "Ignore teammates", "TeamCheck")
toggle(pages.Aim, "Require line of sight", "LineOfSight")
slider(pages.Aim, "Acquisition radius (px)", "Radius", 40, 500, 5, "%d")
slider(pages.Aim, "Maximum distance (studs)", "MaxDistance", 25, 2000, 25, "%d")
slider(pages.Aim, "Tracking speed", "Tracking", 1, 30, 0.5, "%.1f")
local partRow = row(pages.Aim, 36)
label(partRow, "Aim point", UDim2.new(0.5, -12, 1, 0), UDim2.fromOffset(12, 0))
local partButton = button(partRow, "Head", UDim2.new(0.5, -18, 0, 24), UDim2.new(0.5, 6, 0.5, -12))
connect(partButton.Activated, function()
	Settings.AimPart = Settings.AimPart == "Head" and "HumanoidRootPart" or "Head"
	release("Aim point changed; select a target")
	refresh()
end)
table.insert(refreshers, function() partButton.Text = Settings.AimPart == "Head" and "Head" or "Root / torso" end)
--<< VISUAL SETTINGS >>--------------------------------------------------------------
toggle(pages.Visuals, "Enable ESP highlights", "ESP")
modeControl(pages.Visuals, "ESP input mode", "ESPMode")
toggle(pages.Visuals, "ESP through walls", "ESPThroughWalls")
toggle(pages.Visuals, "Show player name", "ESPShowName")
toggle(pages.Visuals, "Show distance", "ESPShowDistance")
toggle(pages.Visuals, "Show health", "ESPShowHealth")
toggle(pages.Visuals, "Off-screen indicators", "ESPShowOffscreen")
toggle(pages.Visuals, "Show acquisition circle", "ShowRadius")

--<< EASING GRAPH >>-----------------------------------------------------------------
-- Solve Bezier X(t) = time before evaluating Y(t). Using Y(time) directly is wrong.
local function cubic(t, a, b)
	local inverse = 1 - t
	return 3 * inverse * inverse * t * a + 3 * inverse * t * t * b + t * t * t
end

local function ease(time, curve)
	if time <= 0 then return 0 end
	if time >= 1 then return 1 end
	local low, high = 0, 1
	for _ = 1, 18 do
		local middle = (low + high) * 0.5
		if cubic(middle, curve[1], curve[3]) < time then low = middle else high = middle end
	end
	return cubic((low + high) * 0.5, curve[2], curve[4])
end

slider(pages.Easing, "Lock-on duration (seconds)", "Duration", 0.10, 2, 0.05, "%.2f")
note(pages.Easing, "Drag the two handles. X = elapsed time; Y = camera blend. The curve controls acquiring / switching targets; Tracking speed controls ongoing following.", 62)
local graphFrame = row(pages.Easing, 196)
local graph = create("Frame", {
	Name = "EasingGraph", Position = UDim2.fromOffset(18, 10), Size = UDim2.new(1, -36, 0, 158),
	BackgroundColor3 = colors.Panel, BorderSizePixel = 0, Active = true,
}, graphFrame)
round(graph)
local axis = label(graphFrame, "0                  TIME                  1", UDim2.new(1, 0, 0, 20), UDim2.fromOffset(0, 172))
axis.TextXAlignment = Enum.TextXAlignment.Center
axis.TextColor3 = colors.Muted
local curveLabel = note(pages.Easing, "", 24)
local segments, handleLines, handles = {}, {}, {}
for i = 1, 3 do
	create("Frame", {Position = UDim2.fromScale(i / 4, 0), Size = UDim2.new(0, 1, 1, 0), BackgroundColor3 = colors.Grid, BorderSizePixel = 0}, graph)
	create("Frame", {Position = UDim2.fromScale(0, i / 4), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = colors.Grid, BorderSizePixel = 0}, graph)
end
local function newLine(color, z)
	return create("Frame", {AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = color, BorderSizePixel = 0, ZIndex = z}, graph)
end
for i = 1, 64 do segments[i] = newLine(colors.Accent, 3) end
for i = 1, 2 do
	handleLines[i] = newLine(colors.Muted, 2)
	handles[i] = button(graph, tostring(i), UDim2.fromOffset(26, 26))
	handles[i].AnchorPoint = Vector2.new(0.5, 0.5)
	handles[i].BackgroundColor3 = i == 1 and colors.Accent or colors.Second
	handles[i].TextColor3 = colors.Background
	handles[i].ZIndex = 5
	round(handles[i], 20)
	connect(handles[i].InputBegan, function(input)
		beginDrag(input, function(position)
			local size, origin = graph.AbsoluteSize, graph.AbsolutePosition
			local x = math.clamp((position.X - origin.X) / math.max(1, size.X), 0, 1)
			local y = math.clamp(1 - (position.Y - origin.Y) / math.max(1, size.Y), 0, 1)
			local curve = Settings.Curve
			-- Ordered Y handles ensure a monotonic blend without reversals/overshoot.
			if i == 1 then curve[1], curve[2] = x, math.min(y, curve[4])
			else curve[3], curve[4] = x, math.max(y, curve[2]) end
			curveDirty = true
			if target then release("Curve changed; select a target") end
		end)
	end)
end
local preview = create("Frame", {
	Name = "Preview", Size = UDim2.fromOffset(9, 9), AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 4,
}, graph)
round(preview, 20)

local function lineBetween(line, a, b, thickness)
	local delta = b - a
	line.Position = UDim2.fromOffset((a.X + b.X) / 2, (a.Y + b.Y) / 2)
	line.Size = UDim2.fromOffset(delta.Magnitude, thickness)
	line.Rotation = math.deg(math.atan2(delta.Y, delta.X))
end

local function drawGraph()
	local size, curve = graph.AbsoluteSize, Settings.Curve
	if size.X < 1 or size.Y < 1 then return end
	local previous = Vector2.new(0, size.Y)
	for i, segment in ipairs(segments) do
		local time = i / #segments
		local point = Vector2.new(time * size.X, (1 - ease(time, curve)) * size.Y)
		lineBetween(segment, previous, point, 2)
		previous = point
	end
	for i = 1, 2 do
		local x, y = curve[i * 2 - 1], curve[i * 2]
		handles[i].Position = UDim2.fromScale(x, 1 - y)
		lineBetween(handleLines[i], i == 1 and Vector2.new(0, size.Y) or Vector2.new(size.X, 0), Vector2.new(x * size.X, (1 - y) * size.Y), 1)
	end
	curveLabel.Text = string.format("Bezier (%.2f, %.2f, %.2f, %.2f)", table.unpack(curve))
	curveDirty = false
end
connect(graph:GetPropertyChangedSignal("AbsoluteSize"), function() curveDirty = true end)
local presetRow = row(pages.Easing, 32)
local presets = {
	{"Linear", {0, 0, 1, 1}}, {"Ease in", {0.42, 0, 1, 1}},
	{"Ease out", {0, 0, 0.58, 1}}, {"In / out", {0.42, 0, 0.58, 1}},
}
for i, preset in ipairs(presets) do
	local b = button(presetRow, preset[1], UDim2.new(0.25, -4, 1, 0), UDim2.new((i - 1) * 0.25, 2, 0, 0))
	connect(b.Activated, function()
		Settings.Curve = table.clone(preset[2])
		curveDirty = true
		if target then release("Curve changed; select a target") end
	end)
end
--<< KEYBINDS >>---------------------------------------------------------------------
local keyNames = {Lock = "Aimlock", Next = "Next target", Menu = "Toggle UI", ESP = "ESP"}
local function keyText(key)
	if key == Enum.KeyCode.Unknown then return "Unbound" end
	return key.Name
end
for _, action in ipairs({"Lock", "Next", "Menu", "ESP"}) do
	local frame = row(pages.Keybinds, 38)
	label(frame, keyNames[action], UDim2.new(1, -154, 1, 0), UDim2.fromOffset(12, 0))
	local b = button(frame, "", UDim2.fromOffset(130, 28), UDim2.new(1, -142, 0.5, -14))
	keyButtons[action] = b
	connect(b.Activated, function()
		captureAction, captureDeadline = action, os.clock() + 10
		if context then context.Enabled = false end
		refresh()
	end)
	table.insert(refreshers, function() b.Text = captureAction == action and "Press input..." or keyText(Settings.Keys[action]) end)
end
local resetKeys = button(row(pages.Keybinds, 34), "Reset keybinds", UDim2.fromScale(1, 1))
local quitButton = button(row(pages.Keybinds, 34), "Quit Script", UDim2.fromScale(1, 1))
quitButton.BackgroundColor3 = Color3.fromRGB(92, 39, 45)
quitButton.TextColor3 = Color3.fromRGB(255, 220, 224)
connect(quitButton.Activated, function()
	if cleanup then cleanup(false) end
end)

local function cancelCapture()
	captureAction = nil
	suppressUntil = os.clock() + 0.15
	if context then context.Enabled = not UserInputService:GetFocusedTextBox() and not GuiService.MenuIsOpen end
	refresh()
end

local function captureMouseState()
	if mouseStateSaved then return end
	savedMouseBehavior = UserInputService.MouseBehavior
	savedMouseIconEnabled = UserInputService.MouseIconEnabled
	mouseStateSaved = true
end

local function forceMenuCursor()
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
end

local function restoreMouseState()
	if not mouseStateSaved then return end
	UserInputService.MouseBehavior = savedMouseBehavior
	UserInputService.MouseIconEnabled = savedMouseIconEnabled
	mouseStateSaved = false
end

local function setMenu(visible)
	if visible and not mouseStateSaved then captureMouseState() end
	panel.Visible = visible
	stopDrag()
	if captureAction then cancelCapture() end
	if visible then
		curveDirty = true
		forceMenuCursor()
	else
		restoreMouseState()
	end
end
for name, b in pairs(tabButtons) do
	connect(b.Activated, function()
		activePage = name
		stopDrag()
		if captureAction then cancelCapture() end
		for pageName, page in pairs(pages) do page.Visible = pageName == name end
		curveDirty = true
		refresh()
	end)
end
table.insert(refreshers, function()
	for name, b in pairs(tabButtons) do
		local selected = name == activePage
		b.TextColor3 = selected and colors.Text or colors.Muted
		b.BackgroundColor3 = selected and colors.Control or Color3.fromRGB(18, 18, 20)
	end
end)
--<< TARGETING >>--------------------------------------------------------------------
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true

local function localAlive()
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return humanoid and humanoid.Health > 0
end

local function targetPart(model)
	if not model:IsDescendantOf(workspace) or model == player.Character then return nil end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then return nil end
	local owner = Players:GetPlayerFromCharacter(model)
	if owner then
		if not Settings.TargetPlayers or owner == player then return nil end
		if Settings.TeamCheck and not player.Neutral and not owner.Neutral and player.Team ~= nil and owner.Team == player.Team then return nil end
	elseif not Settings.TargetNPCs or not CollectionService:HasTag(model, "AimTarget") then
		return nil
	end
	local part = model:FindFirstChild(Settings.AimPart) or model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	return part and part:IsA("BasePart") and part or nil
end

local function traceVisiblePoint(camera, model, point)
	local ignore = {camera}
	if player.Character then table.insert(ignore, player.Character) end
	local transmission = 1
	local origin = camera.CFrame.Position
	for _ = 1, 16 do
		rayParams.FilterDescendantsInstances = ignore
		local hit = workspace:Raycast(origin, point - origin, rayParams)
		if not hit or hit.Instance:IsDescendantOf(model) then return true end
		if not hit.Instance:IsA("BasePart") then return false end
		-- Combine replicated and client-only transparency. Multiple translucent
		-- layers reduce visibility cumulatively instead of becoming fully clear.
		local transparency = 1 - (1 - hit.Instance.Transparency) * (1 - hit.Instance.LocalTransparencyModifier)
		if transparency <= 0 then return false end
		transmission *= transparency
		if transmission < 0.2 then return false end
		table.insert(ignore, hit.Instance)
	end
	return false
end

local function hasLineOfSight(camera, model, part)
	local half = part.Size * 0.48
	local offsets = {
		Vector3.zero,
		Vector3.new(half.X, 0, 0), Vector3.new(-half.X, 0, 0),
		Vector3.new(0, half.Y, 0), Vector3.new(0, -half.Y, 0),
		Vector3.new(0, 0, half.Z), Vector3.new(0, 0, -half.Z),
	}
	for _, offset in ipairs(offsets) do
		if traceVisiblePoint(camera, model, part.CFrame:PointToWorldSpace(offset)) then return true end
	end
	return false
end

--<< ESP >>--------------------------------------------------------------------------
local espFolder = create("Folder", {Name = renderName .. "_ESP"}, ReplicatedStorage)
local espRecords = {}
local function clearESP()
	for model, record in pairs(espRecords) do
		record.Highlight:Destroy()
		record.Billboard:Destroy()
		record.Indicator:Destroy()
		record.IndicatorText:Destroy()
		espRecords[model] = nil
	end
end

local function createESPRecord(model, part)
	local highlight = create("Highlight", {
		Name = "TargetESP", Adornee = model, FillTransparency = 0.96,
		OutlineTransparency = 0, Enabled = true,
	}, espFolder)
	local billboard = create("BillboardGui", {
		Name = renderName .. "_Info", Adornee = part, Size = UDim2.fromOffset(180, 62),
		StudsOffsetWorldSpace = Vector3.new(0, 3.2, 0), AlwaysOnTop = true,
		LightInfluence = 0, MaxDistance = Settings.MaxDistance,
	}, playerGui)
	local nameLabel = label(billboard, "", UDim2.new(1, 0, 0, 18))
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 14
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.TextStrokeTransparency = 0.35
	local distanceLabel = label(billboard, "", UDim2.new(1, 0, 0, 15), UDim2.fromOffset(0, 18))
	distanceLabel.TextSize = 12
	distanceLabel.TextXAlignment = Enum.TextXAlignment.Center
	distanceLabel.TextStrokeTransparency = 0.35
	local healthLabel = label(billboard, "", UDim2.new(1, 0, 0, 15), UDim2.fromOffset(0, 33))
	healthLabel.TextSize = 11
	healthLabel.TextXAlignment = Enum.TextXAlignment.Center
	healthLabel.TextStrokeTransparency = 0.35
	local healthBack = create("Frame", {
		Size = UDim2.new(1, -36, 0, 6), Position = UDim2.fromOffset(18, 52),
		BackgroundColor3 = Color3.fromRGB(31, 31, 34), BorderSizePixel = 0,
	}, billboard)
	round(healthBack, 8)
	local healthFill = create("Frame", {
		Size = UDim2.fromScale(1, 1), BackgroundColor3 = colors.Visible, BorderSizePixel = 0,
	}, healthBack)
	round(healthFill, 8)
	local indicator = label(gui, "▲", UDim2.fromOffset(26, 26))
	indicator.Name = renderName .. "_Offscreen"
	indicator.AnchorPoint = Vector2.new(0.5, 0.5)
	indicator.Font = Enum.Font.GothamBold
	indicator.TextSize = 23
	indicator.TextXAlignment = Enum.TextXAlignment.Center
	indicator.Visible = false
	indicator.ZIndex = 3
	local indicatorText = label(gui, "", UDim2.fromOffset(120, 16))
	indicatorText.Name = renderName .. "_OffscreenText"
	indicatorText.AnchorPoint = Vector2.new(0.5, 0.5)
	indicatorText.TextSize = 11
	indicatorText.TextXAlignment = Enum.TextXAlignment.Center
	indicatorText.TextStrokeTransparency = 0.35
	indicatorText.Visible = false
	indicatorText.ZIndex = 3
	local record = {
		Highlight = highlight, Billboard = billboard, Name = nameLabel,
		Distance = distanceLabel, HealthLabel = healthLabel,
		HealthBack = healthBack, HealthFill = healthFill,
		Indicator = indicator, IndicatorText = indicatorText,
	}
	espRecords[model] = record
	return record
end

local function updateOffscreenIndicator(record, candidate, camera, color)
	if not Settings.ESPShowOffscreen then
		record.Indicator.Visible, record.IndicatorText.Visible = false, false
		return
	end
	local viewport = camera.ViewportSize
	local projected, onScreen = camera:WorldToViewportPoint(candidate.part.Position)
	if onScreen and projected.Z > 0 then
		record.Indicator.Visible, record.IndicatorText.Visible = false, false
		return
	end
	local center = viewport * 0.5
	local direction = Vector2.new(projected.X, projected.Y) - center
	if projected.Z < 0 then direction = -direction end
	if direction.Magnitude < 0.001 then direction = Vector2.new(0, -1) end
	direction = direction.Unit
	local bounds = Vector2.new(math.max(30, center.X - 62), math.max(30, center.Y - 46))
	local scaleX = bounds.X / math.max(math.abs(direction.X), 0.001)
	local scaleY = bounds.Y / math.max(math.abs(direction.Y), 0.001)
	local position = center + direction * math.min(scaleX, scaleY)
	record.Indicator.Position = UDim2.fromOffset(position.X, position.Y)
	record.Indicator.Rotation = math.deg(math.atan2(direction.Y, direction.X)) + 90
	record.Indicator.TextColor3 = color
	record.Indicator.Visible = true
	local textOffset = direction.Y > 0.65 and -20 or 20
	record.IndicatorText.Position = UDim2.fromOffset(position.X, position.Y + textOffset)
	record.IndicatorText.TextColor3 = color
	local name = candidate.owner and candidate.owner.DisplayName or candidate.model.Name
	if Settings.ESPShowName and Settings.ESPShowDistance then
		record.IndicatorText.Text = string.format("%s · %d", name, math.round(candidate.distance))
	elseif Settings.ESPShowName then
		record.IndicatorText.Text = name
	elseif Settings.ESPShowDistance then
		record.IndicatorText.Text = tostring(math.round(candidate.distance))
	else
		record.IndicatorText.Text = ""
	end
	record.IndicatorText.Visible = record.IndicatorText.Text ~= ""
end

local function updateESP()
	local camera = workspace.CurrentCamera
	if not Settings.ESP or not camera then clearESP(); return end
	local candidates, seen = {}, {}
	local function add(model)
		if not model or not model:IsA("Model") or seen[model] then return end
		seen[model] = true
		local part = targetPart(model)
		if not part then return end
		local distance = (part.Position - camera.CFrame.Position).Magnitude
		if distance <= Settings.MaxDistance then
			table.insert(candidates, {
				model = model, part = part, distance = distance,
				humanoid = model:FindFirstChildOfClass("Humanoid"),
				owner = Players:GetPlayerFromCharacter(model),
			})
		end
	end
	if Settings.TargetPlayers then
		for _, other in ipairs(Players:GetPlayers()) do if other ~= player then add(other.Character) end end
	end
	if Settings.TargetNPCs then
		for _, model in ipairs(CollectionService:GetTagged("AimTarget")) do add(model) end
	end
	table.sort(candidates, function(a, b) return a.distance < b.distance end)
	local keep = {}
	for i = 1, math.min(64, #candidates) do keep[candidates[i].model] = candidates[i] end
	-- Remove stale highlights before allocating replacements to keep the limit bounded.
	for model, record in pairs(espRecords) do
		if not keep[model] then
			record.Highlight:Destroy()
			record.Billboard:Destroy()
			record.Indicator:Destroy()
			record.IndicatorText:Destroy()
			espRecords[model] = nil
		end
	end
	for model, candidate in pairs(keep) do
		local record = espRecords[model] or createESPRecord(model, candidate.part)
		record.Billboard.Adornee = candidate.part
		record.Billboard.AlwaysOnTop = Settings.ESPThroughWalls
		record.Billboard.MaxDistance = Settings.MaxDistance
		record.Highlight.DepthMode = Settings.ESPThroughWalls and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
		local lineOfSight = hasLineOfSight(camera, model, candidate.part)
		local color = lineOfSight and colors.Visible or (model == target and colors.Second or colors.Accent)
		record.Highlight.FillColor, record.Highlight.OutlineColor = color, color
		record.Name.TextColor3, record.Distance.TextColor3 = color, color
		record.Name.Visible = Settings.ESPShowName
		record.Distance.Visible = Settings.ESPShowDistance
		record.HealthLabel.Visible = Settings.ESPShowHealth
		record.HealthBack.Visible = Settings.ESPShowHealth
		record.Billboard.Enabled = Settings.ESPShowName or Settings.ESPShowDistance or Settings.ESPShowHealth
		record.Name.Text = candidate.owner and candidate.owner.DisplayName or model.Name
		record.Distance.Text = string.format("%d studs", math.round(candidate.distance))
		local humanoid = candidate.humanoid
		local health = humanoid and math.max(0, humanoid.Health) or 0
		local maximum = humanoid and math.max(1, humanoid.MaxHealth) or 1
		local ratio = math.clamp(health / maximum, 0, 1)
		record.HealthLabel.Text = string.format("%d / %d HP", math.round(health), math.round(maximum))
		record.HealthFill.Size = UDim2.fromScale(ratio, 1)
		record.HealthFill.BackgroundColor3 = Color3.fromHSV(ratio * 0.33, 0.8, 1)
		updateOffscreenIndicator(record, candidate, camera, color)
	end
end
table.insert(refreshers, updateESP)
local espElapsed = 0
connect(RunService.Heartbeat, function(dt)
	if not Settings.ESP then return end
	espElapsed += dt
	if espElapsed >= 0.1 then espElapsed = 0; updateESP() end
end)

local function visible(camera, model, part)
	if not Settings.LineOfSight then return true end
	return hasLineOfSight(camera, model, part)
end

-- Aimlock owns yaw and pitch only. Roll is sampled from the camera every frame
-- so camera lean, weapon sway, and similar effects can continue independently.
local function rotationWithoutRoll(rotation)
	local look = rotation.LookVector
	local up = Vector3.yAxis
	if math.abs(look:Dot(up)) > 0.995 then
		up = rotation.RightVector:Cross(look)
	end
	return CFrame.lookAt(Vector3.zero, look, up).Rotation
end

local function cameraRoll(rotation)
	local base = rotationWithoutRoll(rotation)
	local _, _, roll = base:ToObjectSpace(rotation):ToOrientation()
	return roll
end

local function acquire(exclude)
	local camera = workspace.CurrentCamera
	if not Settings.Enabled then setStatus("Enable camera lock first"); return false end
	if not camera or camera.CameraType == Enum.CameraType.Scriptable or not localAlive() then
		setStatus("Waiting for the player camera")
		return false
	end
	local candidates, seen = {}, {}
	local function add(model)
		if model and model:IsA("Model") and model ~= exclude and not seen[model] then
			seen[model] = true
			table.insert(candidates, model)
		end
	end
	if Settings.TargetPlayers then
		for _, other in ipairs(Players:GetPlayers()) do if other ~= player then add(other.Character) end end
	end
	if Settings.TargetNPCs then
		for _, model in ipairs(CollectionService:GetTagged("AimTarget")) do add(model) end
	end
	local center = camera.ViewportSize * 0.5
	local best, bestScore = nil, math.huge
	for _, model in ipairs(candidates) do
		local part = targetPart(model)
		if part and (part.Position - camera.CFrame.Position).Magnitude <= Settings.MaxDistance then
			local screen, onScreen = camera:WorldToViewportPoint(part.Position)
			local score = (Vector2.new(screen.X, screen.Y) - center).Magnitude
			if onScreen and screen.Z > 0 and score <= Settings.Radius and score < bestScore and visible(camera, model, part) then
				best, bestScore = model, score
			end
		end
	end
	if not best then setStatus(target and "No other target in the circle" or "No visible target in the circle"); return false end
	target = best
	startRotation = rotationWithoutRoll(camera.CFrame.Rotation)
	goalRotation, currentRotation = startRotation, startRotation
	elapsed, blockedTime = 0, 0
	setStatus("Locked: " .. best.Name)
	return true
end

actionHandlers.Lock = function()
	if target then release() else acquire(nil) end
end
actionHandlers.Next = function() acquire(target) end
actionHandlers.Menu = function() setMenu(not panel.Visible) end
actionHandlers.ESP = function()
	Settings.ESP = not Settings.ESP
	refresh()
end

local function switchInputMode(actionName)
	local settingKey = actionName == "Lock" and "LockMode" or "ESPMode"
	Settings[settingKey] = Settings[settingKey] == "Toggle" and "Hold" or "Toggle"
	if actionName == "Lock" then
		holdStates.Lock = Settings.LockMode == "Hold"
		if holdStates.Lock and not target then acquire(nil) end
	else
		holdStates.ESP = Settings.ESPMode == "Hold"
		if holdStates.ESP then Settings.ESP = true end
	end
	refresh()
end

local function handleModeActionPressed(actionName)
	local now = os.clock()
	if now - lastModePress[actionName] <= DOUBLE_PRESS_WINDOW then
		lastModePress[actionName] = 0
		switchInputMode(actionName)
		return
	end
	lastModePress[actionName] = now
	local mode = actionName == "Lock" and Settings.LockMode or Settings.ESPMode
	if mode == "Hold" then
		holdStates[actionName] = true
		if actionName == "Lock" then
			if not target and not acquire(lastHeldTarget) then acquire(nil) end
		else
			Settings.ESP = true
			refresh()
		end
	else
		actionHandlers[actionName]()
	end
end

local function handleModeActionReleased(actionName)
	local mode = actionName == "Lock" and Settings.LockMode or Settings.ESPMode
	if mode ~= "Hold" then return end
	if actionName == "Lock" then
		lastHeldTarget = target or lastHeldTarget
		holdStates.Lock = false
		release()
	else
		holdStates.ESP = false
		Settings.ESP = false
		refresh()
	end
end

-- InputAction handles gameplay; UserInputService below is only for UI dragging/rebinding.
context = create("InputContext", {Name = renderName, Enabled = true, Priority = 2100, Sink = true}, ReplicatedStorage)
for _, actionName in ipairs({"Lock", "Next", "Menu", "ESP"}) do
	local action = create("InputAction", {Name = actionName, Type = Enum.InputActionType.Bool}, context)
	inputActions[actionName] = action
	bindings[actionName] = create("InputBinding", {Name = "UserBinding", KeyCode = Settings.Keys[actionName]}, action)
	connect(action.Pressed, function()
		if captureAction or UserInputService:GetFocusedTextBox() or GuiService.MenuIsOpen or os.clock() < suppressUntil then return end
		-- Defer mouse actions while settings are open; UI clicks must not toggle a lock.
		local key = Settings.Keys[actionName]
		if key == Enum.KeyCode.MouseLeftButton or key == Enum.KeyCode.MouseRightButton or key == Enum.KeyCode.MouseMiddleButton then
			if panel.Visible then return end
		end
		if actionName == "Lock" or actionName == "ESP" then
			handleModeActionPressed(actionName)
		else
			actionHandlers[actionName]()
		end
	end)
	connect(action.Released, function()
		if actionName == "Lock" or actionName == "ESP" then handleModeActionReleased(actionName) end
	end)
end

local reserved = {}
for _, name in ipairs({"Escape", "Delete", "F9", "F11", "F12", "Print", "Tab", "Slash", "Backquote", "Backspace", "BackSlash", "Return", "KeypadEnter", "W", "A", "S", "D", "Space", "Up", "Down", "Left", "Right", "I", "O", "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"}) do
	reserved[name] = true
end
local function applyBindings()
	for action, binding in pairs(bindings) do binding.KeyCode = Settings.Keys[action] end
	cancelCapture()
end
connect(resetKeys.Activated, function()
	Settings.Keys = {Lock = Enum.KeyCode.LeftControl, Next = Enum.KeyCode.LeftAlt, Menu = Enum.KeyCode.RightShift, ESP = Enum.KeyCode.RightAlt}
	applyBindings()
end)
connect(UserInputService.InputBegan, function(input)
	if not captureAction or UserInputService:GetFocusedTextBox() then return end
	local key = input.KeyCode
	if key == Enum.KeyCode.Escape then cancelCapture(); return end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then key = Enum.KeyCode.MouseLeftButton
	elseif input.UserInputType == Enum.UserInputType.MouseButton2 then key = Enum.KeyCode.MouseRightButton
	elseif input.UserInputType == Enum.UserInputType.MouseButton3 then key = Enum.KeyCode.MouseMiddleButton
	elseif input.UserInputType ~= Enum.UserInputType.Keyboard then return end
	if key == Enum.KeyCode.Delete then key = Enum.KeyCode.Unknown
	elseif reserved[key.Name] then setStatus("Reserved key; choose another input"); return end
	for action, assigned in pairs(Settings.Keys) do
		if action ~= captureAction and key ~= Enum.KeyCode.Unknown and assigned == key then
			setStatus("Already bound to " .. keyNames[action]); return
		end
	end
	Settings.Keys[captureAction] = key
	applyBindings()
	setStatus(target and "Locked: " .. target.Name or "Binding updated")
end)
connect(UserInputService.InputChanged, function(input)
	if dragCallback and (input == dragInput or (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)) then
		dragCallback(pointer(input))
	end
end)
connect(UserInputService.InputEnded, function(input)
	if input == dragInput or (dragInput and dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseButton1) then stopDrag() end
end)
connect(UserInputService.WindowFocusReleased, function()
	stopDrag()
	if captureAction then cancelCapture() end
	holdStates.Lock, holdStates.ESP = false, false
	if Settings.ESPMode == "Hold" then Settings.ESP = false; refresh() end
	release()
end)
connect(UserInputService.TextBoxFocused, function() context.Enabled = false end)
connect(UserInputService.TextBoxFocusReleased, function()
	context.Enabled = not captureAction and not GuiService.MenuIsOpen
end)
connect(GuiService.MenuOpened, function()
	stopDrag()
	if captureAction then cancelCapture() end
	holdStates.Lock, holdStates.ESP = false, false
	if Settings.ESPMode == "Hold" then Settings.ESP = false; refresh() end
	context.Enabled = false
	release()
end)
connect(GuiService.MenuClosed, function()
	context.Enabled = not captureAction and not UserInputService:GetFocusedTextBox()
end)
connect(player.CharacterRemoving, function() release("Respawning...") end)
connect(workspace:GetPropertyChangedSignal("CurrentCamera"), function() release("Camera changed") end)

local function resize()
	local camera = workspace.CurrentCamera
	if not camera then return end
	local view = camera.ViewportSize
	local topLeft, bottomRight = GuiService:GetGuiInset()
	local top = math.max(58, topLeft.Y + 8)
	panel.Size = UDim2.fromOffset(math.min(480, math.max(340, view.X - 24)), math.min(500, math.max(260, view.Y - top - bottomRight.Y - 12)))
	panel.Position = UDim2.fromOffset(12, top)
end

--<< CAMERA LOOP >>------------------------------------------------------------------
local lastViewport = Vector2.zero
local lastPanelVisible = false
local previewTime = 0
local holdAcquireElapsed = 0
RunService:BindToRenderStep(renderName, Enum.RenderPriority.Camera.Value + 1, function(dt)
	if not alive then return end
	-- Roblox's first-person camera can relock/hide the mouse every frame.
	-- Keep it usable while settings are open without losing the prior state.
	if panel.Visible then forceMenuCursor() end
	local camera = workspace.CurrentCamera
	if not camera then return end
	if camera.ViewportSize ~= lastViewport or panel.Visible ~= lastPanelVisible then
		lastViewport, lastPanelVisible = camera.ViewportSize, panel.Visible
		resize()
	end
	if captureAction and os.clock() >= captureDeadline then cancelCapture() end
	radiusRing.Visible = Settings.Enabled and Settings.ShowRadius
	radiusRing.Size = UDim2.fromOffset(Settings.Radius * 2, Settings.Radius * 2)
	if panel.Visible and activePage == "Easing" then
		if curveDirty then drawGraph() end
		previewTime = (previewTime + dt) % (Settings.Duration + 0.6)
		local progress = math.min(1, previewTime / Settings.Duration)
		preview.Position = UDim2.fromScale(progress, 1 - ease(progress, Settings.Curve))
	end
	if not target then
		if Settings.LockMode == "Hold" and holdStates.Lock then
			holdAcquireElapsed += dt
			if holdAcquireElapsed >= 0.15 then
				holdAcquireElapsed = 0
				if not acquire(lastHeldTarget) then acquire(nil) end
			end
		end
		return
	end
	holdAcquireElapsed = 0
	if not Settings.Enabled or not localAlive() or camera.CameraType == Enum.CameraType.Scriptable then release(); return end
	local part = targetPart(target)
	if not part then release("Target unavailable"); return end
	local position = camera.CFrame.Position
	local offset = part.Position - position
	if offset.Magnitude > Settings.MaxDistance or offset.Magnitude < 0.05 then release("Target out of range"); return end
	if not visible(camera, target, part) then
		blockedTime += dt
		marker.Visible = false
		-- Freeze lock correction immediately; release after a short visibility grace.
		if blockedTime >= blockedGrace then release("Target obscured") end
		local unlockedRotation = rotationWithoutRoll(camera.CFrame.Rotation)
		startRotation, goalRotation, currentRotation = unlockedRotation, unlockedRotation, unlockedRotation
		elapsed = 0
		return
	end
	blockedTime = 0
	-- Clamp large frame gaps so resuming after a stall does not instantly snap.
	local step = math.min(dt, 1 / 15)
	elapsed += step
	local leanRoll = cameraRoll(camera.CFrame.Rotation)
	local direction = offset.Unit
	local up = math.abs(direction:Dot(Vector3.yAxis)) > 0.995 and currentRotation.UpVector or Vector3.yAxis
	local desired = CFrame.lookAt(position, part.Position, up).Rotation
	local followAlpha = 1 - math.exp(-Settings.Tracking * step)
	goalRotation = goalRotation:Lerp(desired, followAlpha)
	local blend = ease(math.min(1, elapsed / Settings.Duration), Settings.Curve)
	currentRotation = startRotation:Lerp(goalRotation, blend)
	-- Retain the default camera's position, zoom, collision handling and subject.
	camera.CFrame = CFrame.new(position) * currentRotation * CFrame.Angles(0, 0, leanRoll)
	local screen, onScreen = camera:WorldToViewportPoint(part.Position)
	marker.Visible = onScreen and screen.Z > 0
	marker.Position = UDim2.fromOffset(screen.X, screen.Y)
end)

--<< CLEANUP >>----------------------------------------------------------------------
cleanup = function(guiDestroying)
	if not alive then return end
	alive = false
	restoreMouseState()
	RunService:UnbindFromRenderStep(renderName)
	for _, connection in ipairs(connections) do connection:Disconnect() end
	table.clear(connections)
	clearESP()
	espFolder:Destroy()
	if context then context:Destroy() end
	if not guiDestroying and gui.Parent then gui:Destroy() end
end
connect(script.Destroying, function() cleanup(false) end)
connect(gui.Destroying, function() cleanup(true) end)
refresh()
resize()
setMenu(true)
