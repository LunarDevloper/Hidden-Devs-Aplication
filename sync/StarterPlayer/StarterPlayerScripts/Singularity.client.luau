--Roblox User : https://www.roblox.com/users/4103559844/profile (@Azzy_Wolf) 
--Discord : @z.lunar


-- // SERVICES ;;
local RPS = game:GetService(`ReplicatedStorage`);
local PLS = game:GetService(`Players`);
local WPS = game:GetService(`Workspace`);
local RS = game:GetService(`RunService`);
local TS = game:GetService(`TweenService`);
local UIS = game:GetService(`UserInputService`);
local LGT = game:GetService(`Lighting`);
local SS = game:GetService(`SoundService`);

-- // COMPONENTS ;;
local VFX = RPS:WaitForChild(`VFX`);
local Sounds = SS:WaitForChild(`Singularity`);
local Grade = LGT:WaitForChild(`Grade`);
local Controls = PLS.LocalPlayer:WaitForChild(`PlayerGui`):WaitForChild(`Screen`):WaitForChild(`Controls`);
local Cards = Controls:WaitForChild(`Cards`);
local ChargeGUI = Controls:WaitForChild(`Charge`);

-- // CONSTANTS ;;
const LP = PLS.LocalPlayer;
const UP = Vector3.yAxis;
const RNG = Random.new();
const HOT_COLOR = Color3.fromRGB(190, 55, 12);
const GLOW_COLOR = Color3.fromRGB(150, 90, 255);

-- Hover lifts the core off the ground so bodies have room to orbit underneath it
const CORE = { Range = 160; Hover = 20; ChargeTime = 3; MinSize = 3; MaxSize = 9; };
-- MaxAccel caps the steering force, otherwise far bodies get flung through the core
const ORBIT = { MinRadius = 15; MaxRadius = 34; Speed = 60; Correction = 3; Coupling = 5; MaxAccel = 900; };
-- Reach goes past the radius so the edge of the field only drags bodies instead of cutting off
const CAPTURE = { MinRadius = 14; MaxRadius = 48; Reach = 2.6; };
-- Lift bends the blast upward, without it most bodies just scrape along the floor
const BLAST = { CollapseTime = 0.4; Compression = 0.45; Radius = 110; MinSpeed = 90; MaxSpeed = 260; Lift = 0.45; Spin = 12; };
-- heat is split into Steps so 290 parts are not recolored every single frame
const HEAT = { MinSpeed = 20; MaxSpeed = 65; Response = 6; Steps = 24; NeonStep = 4; };
const ARCS = { Count = 7; Interval = 0.06; Reach = 44; Curve = 14; };
const EXPLOSION = { MinScale = 0.35; MaxScale = 0.8; Lifetime = 4; };
const CARD = { IdleTransparency = 0.65; ActiveScale = 1.08; Tween = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out); };
-- recovering slower than darkening leaves the blast time to be seen against the night
const SKY = { DarkenSpeed = 5; RecoverSpeed = 1.1; };
-- keyed by instance, so another effect can join the transition without touching UpdateSky
const NIGHT = {
	[LGT] = {
		ClockTime = 20; -- past sunset the engine draws the stars by itself, no second skybox needed
		Brightness = 1;
		ExposureCompensation = 0.35;
		Ambient = Color3.fromRGB(95, 82, 140);
		OutdoorAmbient = Color3.fromRGB(105, 90, 155);
		EnvironmentDiffuseScale = 0.2;
		EnvironmentSpecularScale = 0.4;
	};
	[LGT:WaitForChild(`Atmosphere`)] = { Density = 0.12; Color = Color3.fromRGB(90, 70, 150); Decay = Color3.fromRGB(40, 25, 80); };
	[LGT:WaitForChild(`Bloom`)] = { Intensity = 0.6; Size = 30; Threshold = 1.4; };
};
const PHASE_CARDS = { Charge = `Hold`; Collapse = `Release`; };

const LAYOUT = {
	{ Shape = `Tower`; Angle = 0; Distance = 80; Height = 12; Color = Color3.fromRGB(90, 160, 255); };
	{ Shape = `Pyramid`; Angle = 72; Distance = 85; Height = 6; Color = Color3.fromRGB(255, 205, 90); };
	{ Shape = `Tower`; Angle = 144; Distance = 80; Height = 12; Color = Color3.fromRGB(255, 110, 130); };
	{ Shape = `Pyramid`; Angle = 216; Distance = 85; Height = 6; Color = Color3.fromRGB(190, 130, 255); };
	{ Shape = `Tower`; Angle = 288; Distance = 80; Height = 12; Color = Color3.fromRGB(110, 220, 150); };
};

-- // STATE ;;
local _Bodies = {};
local _phase = `Idle`; -- Idle -> Charge -> Collapse -> Idle
local _charge = 0;
local _collapseClock = 0;
local _trauma = 0;
local _arcClock = 0;
local _Arcs = {};
local _Day = {}; -- filled from Lighting at startup, so changing the day in Studio never needs a script edit

local _CoreSpring = { Value = Vector3.zero; Velocity = Vector3.zero; Frequency = 9; };
local _FovSpring = { Value = 70; Velocity = 0; Frequency = 12; };
local _NightSpring = { Value = 0; Velocity = 0; Frequency = SKY.RecoverSpeed; };
local _FlashSpring = { Value = 0; Velocity = 0; Frequency = 7; };

local Arena = Instance.new(`Folder`);
Arena.Name = `_SINGULARITY`;
Arena.Parent = WPS;

-- // PRIVATE ;;
local function StepSpring(Spring, Target, Dt: number)
	-- exact critically damped solution, stays stable at any frame rate and never overshoots
	local Decay = math.exp(-Spring.Frequency * Dt);
	local Offset = Spring.Value - Target;
	local Momentum = (Spring.Velocity + Offset * Spring.Frequency) * Dt;

	Spring.Velocity = (Spring.Velocity - Momentum * Spring.Frequency) * Decay;
	Spring.Value = Target + (Offset + Momentum) * Decay;
	return Spring.Value;
end;

local function PlaySound(Name: string, Speed: number?)
	local Sound = Sounds[Name];
	Sound.PlaybackSpeed = Speed or 1;
	Sound.TimePosition = 0; -- quick repeated clicks have to restart the sound, not resume it halfway
	Sound:Play();
end;

local function SetCard(Name: string, IsActive: boolean)
	local Card = Cards[Name];
	TS:Create(Card.Pop, CARD.Tween, { Scale = if IsActive then CARD.ActiveScale else 1; }):Play();
	TS:Create(Card.Outline, CARD.Tween, { Transparency = if IsActive then 0 else CARD.IdleTransparency; }):Play();
end;

local function SetPhase(Phase: string)
	_phase = Phase;
	for CardPhase, Name in PHASE_CARDS do
		SetCard(Name, CardPhase == Phase);
	end;
end;

local function AddBody(Origin: CFrame, Offset: Vector3, Size: Vector3, Color: Color3)
	local Part = Instance.new(`Part`);
	Part.Name = `Body`;
	Part.Size = Size;
	Part.CFrame = Origin * CFrame.new(Offset);
	-- small variation so each brick is readable inside a tower of one color
	Part.Color = Color:Lerp(Color3.new(1, 1, 1), RNG:NextNumber(0, 0.25));
	Part.Material = Enum.Material.SmoothPlastic;
	Part.Parent = Arena;

	local Top = Instance.new(`Attachment`);
	Top.Position = UP * Size.Y * 0.4;
	Top.Parent = Part;

	local Bottom = Instance.new(`Attachment`);
	Bottom.Position = -UP * Size.Y * 0.4;
	Bottom.Parent = Part;

	local Streak = VFX.Streak:Clone();
	Streak.Attachment0 = Top;
	Streak.Attachment1 = Bottom;
	Streak.Parent = Part;

	table.insert(_Bodies, {
		Part = Part;
		Anchor = Top;
		Streak = Streak;
		BaseColor = Part.Color;
		-- each body keeps its own radius, sharing one would pile everything into a thin ring
		OrbitRadius = RNG:NextNumber(ORBIT.MinRadius, ORBIT.MaxRadius);
		Heat = 0;
		HeatStep = 0;
	});
end;

const SHAPES = {
	Tower = function(Origin: CFrame, Height: number, Color: Color3)
		for Layer = 0, Height - 1 do
			-- alternate layers cross each other, which is what keeps the tower standing
			local Turned = Origin * CFrame.Angles(0, Layer % 2 * math.pi / 2, 0);
			for Side = -1, 1 do
				AddBody(Turned, Vector3.new(Side * 3, Layer * 2 + 1, 0), Vector3.new(2.8, 2, 9), Color);
			end;
		end;
	end;

	Pyramid = function(Origin: CFrame, Height: number, Color: Color3)
		for Layer = 0, Height - 1 do
			local Half = (Height - Layer - 1) / 2;
			for X = -Half, Half do
				for Z = -Half, Half do
					AddBody(Origin, Vector3.new(X * 3.1, Layer * 3 + 1.5, Z * 3.1), Vector3.one * 3, Color);
				end;
			end;
		end;
	end;
};

local function BuildArena()
	for _, Body in _Bodies do
		Body.Part:Destroy();
	end;
	table.clear(_Bodies); -- destroyed parts would still be referenced here and keep receiving forces

	for _, Entry in LAYOUT do
		local Origin = CFrame.Angles(0, math.rad(Entry.Angle), 0) * CFrame.new(0, 0, -Entry.Distance);
		SHAPES[Entry.Shape](Origin, Entry.Height, Entry.Color);
	end;
end;

local function GetAimPoint(): Vector3
	local Camera = WPS.CurrentCamera;
	local Mouse = UIS:GetMouseLocation();
	local Ray = Camera:ViewportPointToRay(Mouse.X, Mouse.Y);

	local Params = RaycastParams.new();
	Params.FilterType = Enum.RaycastFilterType.Exclude;
	-- aiming must ignore orbiting bodies, or the core jitters toward whatever crosses the mouse
	Params.FilterDescendantsInstances = { Arena, LP.Character };

	local Hit = WPS:Raycast(Ray.Origin, Ray.Direction * CORE.Range, Params);
	local Point = if Hit then Hit.Position else Ray.Origin + Ray.Direction * CORE.Range;
	return Vector3.new(Point.X, math.max(Point.Y, 0) + CORE.Hover, Point.Z);
end;

local function PullBodies(Center: Vector3, Dt: number)
	local Now = os.clock();
	-- the axis slowly wobbles so the disk looks alive instead of perfectly flat
	local Axis = Vector3.new(math.sin(Now * 0.7) * 0.35, 1, math.cos(Now * 0.5) * 0.35).Unit;
	local CaptureRadius = math.lerp(CAPTURE.MinRadius, CAPTURE.MaxRadius, _charge);
	-- shrinking the orbits first makes the blast start from a dense ball
	local Compression = if _phase == `Collapse` then BLAST.Compression else 1;

	for _, Body in _Bodies do
		local Part = Body.Part;
		local Offset = Part.Position - Center;
		-- never below 1, a body sitting exactly on the core would divide by zero
		local Distance = math.max(Offset.Magnitude, 1);
		if Distance > CaptureRadius * CAPTURE.Reach then continue; end;

		local Height = Offset:Dot(Axis);
		-- distance inside the disk only, the height is corrected on its own below
		local Planar = Offset - Axis * Height;
		local Radius = math.max(Planar.Magnitude, 1);
		local Outward = Planar / Radius;
		local TargetRadius = Body.OrbitRadius * Compression;
		-- inner bodies travel faster, like real orbits (speed falls with the square root of radius)
		local OrbitSpeed = ORBIT.Speed * math.sqrt(ORBIT.MinRadius / TargetRadius);

		-- the tangent makes them circle, the other two terms pull them back to their ring and onto the disk
		local Desired = Axis:Cross(Outward) * OrbitSpeed
			- Outward * (Radius - TargetRadius) * ORBIT.Correction
			- Axis * Height * ORBIT.Correction;
		-- inward acceleration needed to hold a circle, without it orbits spiral outward
		local Centripetal = -Outward * OrbitSpeed ^ 2 / Radius;
		-- adding Gravity back cancels the world pull, so bodies do not sag while orbiting
		local Accel = (Desired - Part.AssemblyLinearVelocity) * ORBIT.Coupling + Centripetal + UP * WPS.Gravity;
		if Accel.Magnitude > ORBIT.MaxAccel then
			Accel = Accel.Unit * ORBIT.MaxAccel;
		end;

		-- inverse square falloff, this is why towers peel apart brick by brick
		local Influence = math.min((CaptureRadius / Distance) ^ 2, 1);
		-- multiplied by mass so heavy and light bricks follow the same orbit
		Part:ApplyImpulse(Accel * Influence * Part.AssemblyMass * Dt);
	end;
end;

local function HeatBodies(Dt: number)
	-- backwards because bodies that fell into the void are removed during the loop
	for Index = #_Bodies, 1, -1 do
		local Body = _Bodies[Index];
		if not Body.Part.Parent then
			table.remove(_Bodies, Index);
			continue;
		end;

		local Speed = Body.Part.AssemblyLinearVelocity.Magnitude;
		local Target = math.clamp((Speed - HEAT.MinSpeed) / (HEAT.MaxSpeed - HEAT.MinSpeed), 0, 1);
		-- eased so a single collision does not make the color flicker
		Body.Heat += (Target - Body.Heat) * (1 - math.exp(-HEAT.Response * Dt));

		local Step = math.round(Body.Heat * HEAT.Steps);
		-- most bodies keep the same step, skipping them saves the property writes
		if Step == Body.HeatStep then continue; end;

		Body.HeatStep = Step;
		Body.Part.Color = Body.BaseColor:Lerp(HOT_COLOR, Step / HEAT.Steps);
		Body.Part.Material = if Step >= HEAT.NeonStep then Enum.Material.Neon else Enum.Material.SmoothPlastic;
		Body.Streak.Enabled = Step >= HEAT.NeonStep;
	end;
end;

local function UpdateArcs(Center: Vector3, Dt: number)
	_arcClock -= Dt;
	if _arcClock > 0 then return; end;
	_arcClock = ARCS.Interval;

	for _, Arc in _Arcs do
		-- a random target on each tick is what makes the arcs flicker like lightning
		local Body = _Bodies[RNG:NextInteger(1, math.max(#_Bodies, 1))];
		local IsNear = _phase ~= `Idle` and Body and (Body.Part.Position - Center).Magnitude < ARCS.Reach;
		Arc.Enabled = IsNear;
		if not IsNear then continue; end;

		Arc.Attachment1 = Body.Anchor; -- reuses the trail attachment instead of creating one for every arc
		Arc.CurveSize0 = RNG:NextNumber(-ARCS.Curve, ARCS.Curve);
		Arc.CurveSize1 = RNG:NextNumber(-ARCS.Curve, ARCS.Curve);
	end;
end;

local function UpdateSky(Target: number, Dt: number)
	_NightSpring.Frequency = if Target > 0 then SKY.DarkenSpeed else SKY.RecoverSpeed;
	local Night = math.clamp(StepSpring(_NightSpring, Target, Dt), 0, 1);

	for Object, Goals in NIGHT do
		for Property, Goal in Goals do
			local Start = _Day[Object][Property];
			Object[Property] = if typeof(Goal) == `Color3` then Start:Lerp(Goal, Night) else math.lerp(Start, Goal, Night);
		end;
	end;
end;

local function Detonate(Center: Vector3)
	local Power = math.lerp(BLAST.MinSpeed, BLAST.MaxSpeed, _charge);

	local function Launch(Part: BasePart, Scale: number)
		local Offset = Part.Position - Center;
		local Falloff = math.max(1 - Offset.Magnitude / BLAST.Radius, 0);
		if Falloff == 0 then return; end; -- outside the blast, a zero impulse would still wake sleeping parts

		local Direction = (Offset.Unit + UP * BLAST.Lift).Unit;
		Part:ApplyImpulse(Direction * Power * Falloff * Scale * Part.AssemblyMass);
	end;

	for _, Body in _Bodies do
		Launch(Body.Part, 1);
		Body.Part.AssemblyAngularVelocity += RNG:NextUnitVector() * BLAST.Spin;
	end;

	local Root = LP.Character and LP.Character:FindFirstChild(`HumanoidRootPart`);
	if Root then
		Launch(Root, 0.6); -- weaker for the player, full power would throw them off the map
	end;

	local Explosion = VFX.Explosion:Clone();
	Explosion:ScaleTo(Explosion:GetScale() * math.lerp(EXPLOSION.MinScale, EXPLOSION.MaxScale, _charge));
	Explosion:PivotTo(CFrame.new(Center));
	Explosion.Parent = Arena;
	-- has to outlive the slowest particles, destroying it earlier cuts the smoke
	task.delay(EXPLOSION.Lifetime, Explosion.Destroy, Explosion);
	for _, Emitter in Explosion:GetDescendants() do
		if Emitter:IsA(`ParticleEmitter`) then
			-- each layer stores its own burst size, so tuning it does not need a script change
			Emitter:Emit(Emitter:GetAttribute(`EmitCount`));
		end;
	end;

	local Wave = Instance.new(`Part`);
	Wave.Name = `Shockwave`;
	Wave.Shape = Enum.PartType.Ball;
	Wave.Color = GLOW_COLOR;
	Wave.Material = Enum.Material.ForceField;
	Wave.Anchored = true;
	Wave.CanCollide = false;
	Wave.CanQuery = false;
	Wave.CastShadow = false;
	Wave.Position = Center;
	Wave.Size = Vector3.one * CORE.MinSize;
	Wave.Parent = Arena;

	local Tween = TS:Create(Wave, TweenInfo.new(0.8, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
		Size = Vector3.one * BLAST.Radius * math.lerp(0.8, 1.8, _charge);
		Transparency = 1;
	});
	Tween.Completed:Once(function()
		Wave:Destroy();
	end);
	Tween:Play();

	PlaySound(`Boom`, math.lerp(1.3, 0.9, _charge));
	PlaySound(`Sub`);
	_FlashSpring.Value = math.lerp(0.12, 0.35, _charge);
	_FlashSpring.Velocity = 0;
	_trauma = math.lerp(0.5, 1, _charge);
	_FovSpring.Velocity += 500 * _charge;
end;

local function Release()
	-- focus loss and mouse up can both call this, only the first one counts
	if _phase ~= `Charge` then return; end;
	SetPhase(`Collapse`);
	Sounds.Charge:Stop();
	PlaySound(`Collapse`, 2);
	_collapseClock = BLAST.CollapseTime;
end;

-- // INIT ;;
for Object, Goals in NIGHT do
	_Day[Object] = {};
	for Property in Goals do
		_Day[Object][Property] = Object[Property];
	end;
end;

local BlackHole = VFX.BlackHole:Clone();
BlackHole.Parent = Arena;
local Core = BlackHole.Core;
local CoreEmitters = Core.Attachment:GetChildren();
table.insert(CoreEmitters, BlackHole.Field.Infall);
local BaseScale = BlackHole:GetScale() / Core.Size.X;

for _ = 1, ARCS.Count do
	local Arc = VFX.Arc:Clone();
	Arc.Attachment0 = Core.Attachment;
	Arc.Enabled = false;
	Arc.Parent = BlackHole;
	table.insert(_Arcs, Arc);
end;

Sounds.Ambience:Play();
Sounds.Hum:Play();

-- with streaming the floor can arrive late, and bricks built before it fall into the void
while not WPS:Raycast(Vector3.new(0, 50, -LAYOUT[1].Distance), -UP * 100) do
	task.wait();
end;
BuildArena();

UIS.InputBegan:Connect(function(Input, Processed)
	if Processed then return; end; -- clicks on the GUI or typing in chat should not trigger anything

	if Input.KeyCode == Enum.KeyCode.R then
		BuildArena();
		PlaySound(`Rebuild`);
		SetCard(`Rebuild`, true);
		task.delay(0.25, SetCard, `Rebuild`, false);
		return;
	end;

	if Input.UserInputType ~= Enum.UserInputType.MouseButton1 or _phase ~= `Idle` then return; end;

	SetPhase(`Charge`);
	PlaySound(`Charge`, 2);
	_charge = 0;
	_CoreSpring.Value = GetAimPoint();
	_CoreSpring.Velocity = Vector3.zero;
end);

UIS.InputEnded:Connect(function(Input)
	if Input.UserInputType == Enum.UserInputType.MouseButton1 then
		Release();
	end;
end);

-- alt-tabbing swallows the mouse up event, which would leave the hole stuck open
UIS.WindowFocusReleased:Connect(Release);

-- forces go in right before the physics step so they apply on this same frame
RS.PreSimulation:Connect(function(DeltaTime)
	local Dt = math.min(DeltaTime, 1 / 30);
	HeatBodies(Dt);
	if _phase == `Idle` then return; end;

	if _phase == `Charge` then
		_charge = math.min(_charge + Dt / CORE.ChargeTime, 1);
		StepSpring(_CoreSpring, GetAimPoint(), Dt);
	else
		_collapseClock -= Dt;
	end;

	PullBodies(_CoreSpring.Value, Dt);

	if _phase == `Collapse` and _collapseClock <= 0 then
		SetPhase(`Idle`);
		Detonate(_CoreSpring.Value);
	end;
end);

RS.PreRender:Connect(function(DeltaTime)
	local Dt = math.min(DeltaTime, 1 / 30);
	local IsActive = _phase ~= `Idle`;
	local Shrink = if _phase == `Collapse` then math.max(_collapseClock / BLAST.CollapseTime, 0.05) else 1;
	local Pulse = 1 + math.sin(os.clock() * 14) * 0.05;
	local Diameter = math.lerp(CORE.MinSize, CORE.MaxSize, _charge) * Shrink * Pulse;

	-- ScaleTo also resizes the particles, setting Size alone would leave them behind
	BlackHole:ScaleTo(BaseScale * Diameter);
	BlackHole:PivotTo(CFrame.new(_CoreSpring.Value));
	Core.Transparency = if IsActive then 0 else 1;
	Core.Glow.Brightness = if IsActive then 3 + _charge * 9 else 0;
	for _, Emitter in CoreEmitters do
		if Emitter.Enabled and not IsActive then
			Emitter:Clear(); -- disabling only stops new particles, the old ones would hang in the air
		end;
		Emitter.Enabled = IsActive;
	end;
	UpdateArcs(_CoreSpring.Value, Dt);

	local Tension = if IsActive then _charge else 0;
	UpdateSky(Tension, Dt);
	local Flash = StepSpring(_FlashSpring, 0, Dt);
	Grade.Brightness = Flash - Tension * 0.04;
	Grade.Contrast = Tension * 0.06;
	Grade.Saturation = Tension * 0.2 - Flash * 0.6;
	Sounds.Hum.Volume = if IsActive then 0.3 + _charge * 0.9 else 0;
	Sounds.Hum.PlaybackSpeed = 0.8 + Tension * 0.7;
	ChargeGUI.Bar.Fill.Size = UDim2.fromScale(Tension, 1);
	ChargeGUI.Percent.Text = `{math.round(Tension * 100)}%`;

	WPS.CurrentCamera.FieldOfView = math.clamp(StepSpring(_FovSpring, if IsActive then 70 + _charge * 12 else 70, Dt), 50, 110);

	_trauma = math.max(_trauma - Dt * 1.2, 0);
	local Humanoid = LP.Character and LP.Character:FindFirstChildOfClass(`Humanoid`);
	if not Humanoid then return; end;

	-- trauma is squared so the shake fades out softly instead of stopping dead
	local Shake = math.max(_trauma ^ 2, if IsActive then _charge * 0.08 else 0) * 2.5;
	local Clock = os.clock() * 22;
	-- shaking the CFrame would fight the default camera script, the offset does not
	Humanoid.CameraOffset = Vector3.new(math.noise(Clock, 0), math.noise(0, Clock), math.noise(Clock, Clock)) * Shake;
end);
