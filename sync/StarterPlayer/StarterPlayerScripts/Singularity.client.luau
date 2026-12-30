--Roblox User : https://www.roblox.com/users/4103559844/profile (@Azzy_Wolf) 
--Discord : @z.lunar

--[[
	A black hole you hold with the mouse. It rips the towers apart, keeps the bricks in orbit,
	and blows everything away when you let go.

	Everything hangs off two values:

	_phase says what is happening right now.
		Idle      nothing is pulling, the bricks are just normal physics objects.
		Charge    the button is down. The core follows the mouse and _charge climbs from 0 to 1.
		Collapse  the button was released. The orbits shrink for a moment, then it detonates
		          and we are back to Idle.

	_charge says how strong it is. The pull radius, the size of the core, the darkness of the sky,
	the hum and the blast all read this one number, which is why they grow together without
	having to know about each other.

	The work is split across two events. PreSimulation owns the phases and the forces, PreRender only
	draws what it finds. Nothing in the drawing side ever changes the phase or pushes a brick, so
	a visual can be reworked or removed without any risk of breaking the orbits.
]]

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

-- The core floats (Hover) because the disk is tilted. Any lower and half of the orbit would be
-- dragging bricks through the floor.
const CORE = { Range = 160; Hover = 34; ChargeTime = 3; MinSize = 4; MaxSize = 17; };
-- Correction is how eagerly a brick returns to its own ring, Coupling is how quickly it picks up the
-- speed we ask for. Raising them makes the disk tidier but also stiffer, and it stops looking like debris.
-- MaxAccel is the safety net: a brick that starts far from its ring asks for a huge push and would
-- shoot straight through the core.
const ORBIT = { MinRadius = 21; MaxRadius = 46; Speed = 72; Correction = 3; Coupling = 5; MaxAccel = 900; };
-- The pull keeps going past the radius (Reach), just weaker. With a hard edge you could see the exact
-- line where bricks stopped reacting.
const CAPTURE = { MinRadius = 30; MaxRadius = 68; Reach = 2.4; };
-- Lift tips the blast upward. A purely outward push sends the lower half of the bricks into the ground
-- and most of the explosion is wasted there.
const BLAST = { CollapseTime = 0.4; Compression = 0.45; Radius = 150; MinSpeed = 90; MaxSpeed = 260; Lift = 0.45; Spin = 12; };
-- Heat is a smooth value, but it is only painted in Steps. Nobody notices 24 shades instead of infinite
-- ones, and it saves recoloring 290 parts on every frame.
const HEAT = { MinSpeed = 20; MaxSpeed = 65; Response = 6; Steps = 24; NeonStep = 4; };
const ARCS = { Count = 7; Interval = 0.06; Reach = 60; Curve = 20; };
const EXPLOSION = { MinScale = 0.5; MaxScale = 1.4; Lifetime = 4; };
const STORM = { MinScale = 0.25; Kick = 1.5; ColumnOpacity = 0.7; LightningNight = 0.35; PillarTime = 1.1; };
const CARD = { IdleColor = Color3.fromRGB(244, 241, 232); ActiveColor = Color3.fromRGB(255, 196, 40); ActiveScale = 1.08; Tween = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out); };
-- Night falls fast and leaves slowly on purpose: the explosion needs a dark sky behind it to look good.
const SKY = { DarkenSpeed = 5; RecoverSpeed = 1.1; };
-- How the world looks at full charge. Each entry is an instance and the values it should drift to, so
-- adding something else to the transition is one more line here and nothing in UpdateSky.
const NIGHT = {
	[LGT] = {
		ClockTime = 20; -- late enough for Roblox to bring out its own stars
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
-- Which control card lights up in each phase. Idle has none, so both simply turn off.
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
local _phase = `Idle`;
-- Stays untouched after the release, because the blast still needs to know how charged the hole was.
-- It only goes back to 0 when the next one opens.
local _charge = 0;
local _collapseClock = 0;
local _trauma = 0;
local _arcClock = 0;
local _Arcs = {};
local _Day = {}; -- the original look of the place, copied at startup so we always know what to return to

-- Anything that should ease instead of snapping goes through a spring. A higher Frequency reacts faster:
-- the core has to feel attached to the mouse, the sky can take its time.
local _CoreSpring = { Value = Vector3.zero; Velocity = Vector3.zero; Frequency = 9; };
local _FovSpring = { Value = 70; Velocity = 0; Frequency = 12; };
local _NightSpring = { Value = 0; Velocity = 0; Frequency = SKY.RecoverSpeed; };
local _FlashSpring = { Value = 0; Velocity = 0; Frequency = 7; };

local Arena = Instance.new(`Folder`);
Arena.Name = `_SINGULARITY`;
Arena.Parent = WPS;

local Storm = VFX:WaitForChild(`Storm`):Clone();
Storm.Parent = Arena;

-- One black hole lives here for the whole session and is hidden while idle. Cloning a new one per click
-- would reload every emitter right when the player expects an instant reaction.
local BlackHole = VFX.BlackHole:Clone();
BlackHole.Parent = Arena;
local Core = BlackHole.Core;
local BaseScale = BlackHole:GetScale() / Core.Size.X; -- lets the rest of the code think in studs instead of model scale

local CoreEmitters = Core.Attachment:GetChildren();
table.insert(CoreEmitters, BlackHole.Field.Infall);
for _, Emitter in Core.Ground:GetChildren() do
	table.insert(CoreEmitters, Emitter);
end;

-- // PRIVATE ;;
local function StepSpring(Spring, Target, Dt: number)
	-- This is the solved equation of a critically damped spring, not a step by step approximation.
	-- It lands in the same place at 30 or 240 FPS and never swings past the target, which matters
	-- here because an overshoot on the sky or the camera is very easy to notice.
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
	Sound.TimePosition = 0; -- clicking again quickly should restart the sound, not pick it up halfway
	Sound:Play();
end;

local function SetCard(Name: string, IsActive: boolean)
	local Card = Cards[Name];
	TS:Create(Card.Pop, CARD.Tween, { Scale = if IsActive then CARD.ActiveScale else 1; }):Play();
	Card.Face.BackgroundColor3 = if IsActive then CARD.ActiveColor else CARD.IdleColor; -- no tween here, a hard switch suits the flat look of the cards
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
	-- without a slight tint per brick, a tower of one color reads as a single solid block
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
		-- Every brick is born with its own ring to orbit on. That spread is what turns the crowd into
		-- a disk, with a shared radius they would all fight for space on one thin line.
		OrbitRadius = RNG:NextNumber(ORBIT.MinRadius, ORBIT.MaxRadius);
		Heat = 0;
		HeatStep = 0;
	});
end;

const SHAPES = {
	Tower = function(Origin: CFrame, Height: number, Color: Color3)
		for Layer = 0, Height - 1 do
			-- each layer is turned 90 degrees from the one below, like stacking blocks by hand.
			-- The bricks are loose, so this crossing is all that holds the tower up.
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
	table.clear(_Bodies); -- otherwise the physics loop keeps pushing bricks that are gone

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
	-- The mouse has to see through the debris. If it could hit a brick, the core would jump to it,
	-- the brick would move, and the whole thing would start shaking.
	Params.FilterDescendantsInstances = { Arena, LP.Character };

	local Hit = WPS:Raycast(Ray.Origin, Ray.Direction * CORE.Range, Params);
	local Point = if Hit then Hit.Position else Ray.Origin + Ray.Direction * CORE.Range;
	return Vector3.new(Point.X, math.max(Point.Y, 0) + CORE.Hover, Point.Z);
end;

-- The axis everything spins around, swaying a little so the disk never sits perfectly flat.
-- The physics and the glowing disk both ask for it here. If each had its own version, the bricks would
-- slowly drift out of the light they are supposed to be riding.
local function GetSpinAxis(): Vector3
	local Now = os.clock();
	return Vector3.new(math.sin(Now * 0.7) * 0.35, 1, math.cos(Now * 0.5) * 0.35).Unit;
end;

--[[
	The heart of the orbit. Real gravity alone does not work well for this: bricks either crash into the
	center or fly off, because nothing ever corrects them. So instead of only pulling, we decide which
	velocity each brick should have at its current spot and push it toward that.

	Three things add up to that velocity: going around the axis, returning to its own ring, and settling
	back onto the plane of the disk. Since it is still a push and not a teleport, bricks keep colliding,
	tumbling and arriving late, and that is where the natural look comes from.
]]
local function PullBodies(Center: Vector3, Dt: number)
	local Axis = GetSpinAxis();
	local CaptureRadius = math.lerp(CAPTURE.MinRadius, CAPTURE.MaxRadius, _charge);
	-- Collapse is the same orbit on smaller rings. The bricks squeeze together by themselves, and the
	-- blast then has a tight ball to open up from.
	local Compression = if _phase == `Collapse` then BLAST.Compression else 1;

	for _, Body in _Bodies do
		local Part = Body.Part;
		local Offset = Part.Position - Center;
		-- the minimum of 1 covers a brick sitting right on the core, where there is no direction to work with
		local Distance = math.max(Offset.Magnitude, 1);
		if Distance > CaptureRadius * CAPTURE.Reach then continue; end;

		local Height = Offset:Dot(Axis);
		-- Split the position in two: how far above the disk the brick is, and how far out along it.
		-- They are separate problems, and solving them together would drag bricks inward just for being high.
		local Planar = Offset - Axis * Height;
		local Radius = math.max(Planar.Magnitude, 1);
		local Outward = Planar / Radius;
		local TargetRadius = Body.OrbitRadius * Compression;
		-- Borrowed from real orbits, where speed drops with the square root of the distance. The inner
		-- bricks overtake the outer ones, so the disk swirls instead of turning like a solid plate.
		local OrbitSpeed = ORBIT.Speed * math.sqrt(ORBIT.MinRadius / TargetRadius);

		-- in order: go around, go back to your ring, go back to the plane of the disk
		local Desired = Axis:Cross(Outward) * OrbitSpeed
			- Outward * (Radius - TargetRadius) * ORBIT.Correction
			- Axis * Height * ORBIT.Correction;
		-- Moving in a circle takes a constant pull inward. Leave it out and every orbit slowly opens up.
		local Centripetal = -Outward * OrbitSpeed ^ 2 / Radius;
		-- Gravity is added back to cancel the world's own, otherwise the disk hangs lower than the core.
		local Accel = (Desired - Part.AssemblyLinearVelocity) * ORBIT.Coupling + Centripetal + UP * WPS.Gravity;
		if Accel.Magnitude > ORBIT.MaxAccel then
			Accel = Accel.Unit * ORBIT.MaxAccel;
		end;

		-- The pull fades with the square of the distance, so the near side of a tower goes first and the
		-- rest follows brick by brick. With an even pull the tower would lift off in one piece. The same
		-- falloff also weakens the gravity fix above, so distant bricks shake but stay on the ground.
		local Influence = math.min((CaptureRadius / Distance) ^ 2, 1);
		-- an impulse moves light parts more, multiplying by mass makes every brick obey the same way
		Part:ApplyImpulse(Accel * Influence * Part.AssemblyMass * Dt);
	end;
end;

-- Color follows speed, not the phase. Bricks glow because they are really moving, so they also stay hot
-- while flying away from the blast and cool down on their own once they land.
local function HeatBodies(Dt: number)
	-- walks backwards because bricks that fell off the map are removed along the way
	for Index = #_Bodies, 1, -1 do
		local Body = _Bodies[Index];
		if not Body.Part.Parent then
			table.remove(_Bodies, Index);
			continue;
		end;

		local Speed = Body.Part.AssemblyLinearVelocity.Magnitude;
		local Target = math.clamp((Speed - HEAT.MinSpeed) / (HEAT.MaxSpeed - HEAT.MinSpeed), 0, 1);
		-- eased, or every little collision would make the color flicker
		Body.Heat += (Target - Body.Heat) * (1 - math.exp(-HEAT.Response * Dt));

		local Step = math.round(Body.Heat * HEAT.Steps);
		-- most bricks did not change shade since the last frame, so there is nothing to repaint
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
		-- Each arc grabs a random brick every few hundredths of a second. Following the same one would look like
		-- a rope tied to it, constantly changing targets is what sells the electricity.
		local Body = _Bodies[RNG:NextInteger(1, math.max(#_Bodies, 1))];
		local IsNear = _phase ~= `Idle` and Body and (Body.Part.Position - Center).Magnitude < ARCS.Reach;
		Arc.Enabled = IsNear;
		if not IsNear then continue; end;

		Arc.Attachment1 = Body.Anchor; -- the trail already has an attachment there, so we borrow it
		Arc.CurveSize0 = RNG:NextNumber(-ARCS.Curve, ARCS.Curve);
		Arc.CurveSize1 = RNG:NextNumber(-ARCS.Curve, ARCS.Curve);
	end;
end;

-- Returns how dark it ended up, because the storm needs the eased value and not the raw charge.
local function UpdateSky(Target: number, Dt: number): number
	_NightSpring.Frequency = if Target > 0 then SKY.DarkenSpeed else SKY.RecoverSpeed;
	local Night = math.clamp(StepSpring(_NightSpring, Target, Dt), 0, 1);

	for Object, Goals in NIGHT do
		for Property, Goal in Goals do
			local Start = _Day[Object][Property];
			Object[Property] = if typeof(Goal) == `Color3` then Start:Lerp(Goal, Night) else math.lerp(Start, Goal, Night);
		end;
	end;

	return Night;
end;

-- The storm fades with the sky itself. After the blast the charge is over in an instant but the night is
-- not, and tying the clouds to Night lets them leave together with it.
local function UpdateStorm(Night: number, Flash: number)
	local Center = _CoreSpring.Value;
	local Floor = Vector3.new(Center.X, Center.Y - CORE.Hover, Center.Z);
	-- the flash of the blast gives the clouds a short kick outward, as if the shockwave had reached them
	local Scale = math.lerp(STORM.MinScale, 1, Night) * (1 + Flash * STORM.Kick);

	for _, Layer in Storm.Layers:GetChildren() do
		-- 2048 studs is the largest a part can be
		local Diameter = math.min(Layer:GetAttribute(`Diameter`) * Scale, 2048);
		Layer.Size = Vector3.new(Diameter, 0.1, Diameter);
		Layer.CFrame = CFrame.new(Floor + UP * Layer:GetAttribute(`Height`)) * CFrame.Angles(0, os.clock() * Layer:GetAttribute(`Speed`), 0);
		Layer.Bottom.Texture.ImageTransparency = 1 - Night * Layer:GetAttribute(`Opacity`);
	end;

	Storm.Lightning.Position = Floor + UP * 260;
	for _, Emitter in Storm.Lightning:GetChildren() do
		Emitter.Enabled = _phase ~= `Idle` and Night > STORM.LightningNight;
	end;

	Storm.Column.Position = Center;
	local Opacity = if _phase == `Idle` then 0 else _charge * STORM.ColumnOpacity;
	Storm.Column.Beam.Transparency = NumberSequence.new(1 - Opacity);
end;

local function UpdateCore(IsActive: boolean)
	local Center = _CoreSpring.Value;
	-- During Collapse the core shrinks on the same clock the physics is counting down, so it reaches its
	-- smallest point exactly when the blast goes off.
	local Shrink = if _phase == `Collapse` then math.max(_collapseClock / BLAST.CollapseTime, 0.05) else 1;
	local Pulse = 1 + math.sin(os.clock() * 14) * 0.05;
	local Diameter = math.lerp(CORE.MinSize, CORE.MaxSize, _charge) * Shrink * Pulse;

	-- scaling the model takes the particles along, changing only the part size would leave them behind
	BlackHole:ScaleTo(BaseScale * Diameter);
	local Axis = GetSpinAxis();
	BlackHole:PivotTo(CFrame.fromMatrix(Center, Axis:Cross(Vector3.zAxis).Unit, Axis));
	-- the swirl on the floor belongs to the floor, so it is placed by hand instead of tilting with the disk
	Core.Ground.WorldCFrame = CFrame.new(Center - UP * (CORE.Hover - 0.3));

	Core.Transparency = if IsActive then 0 else 1;
	Core.Glow.Brightness = if IsActive then 1 + _charge * 2 else 0;
	for _, Emitter in CoreEmitters do
		if Emitter.Enabled and not IsActive then
			Emitter:Clear(); -- turning it off only stops new particles, the old ones would linger around nothing
		end;
		Emitter.Enabled = IsActive;
	end;
end;

-- Two effects share the same color correction: the charge makes the colors richer, the flash washes them
-- out. They are summed in one place so neither overwrites the other.
local function UpdateGrade(Tension: number, Flash: number)
	Grade.Brightness = Flash - Tension * 0.04;
	Grade.Contrast = Tension * 0.06;
	Grade.Saturation = Tension * 0.2 - Flash * 0.6;
end;

-- The hum never stops playing, it only goes silent. Pitch and volume rise with the charge, so you can hear
-- how strong the hole is without looking at the bar.
local function UpdateHum(IsActive: boolean, Tension: number)
	Sounds.Hum.Volume = if IsActive then 0.3 + Tension * 0.9 else 0;
	Sounds.Hum.PlaybackSpeed = 0.8 + Tension * 0.7;
end;

local function UpdateChargeBar(Tension: number)
	ChargeGUI.Bar.Fill.Size = UDim2.fromScale(Tension, 1);
	ChargeGUI.Percent.Text = `{math.round(Tension * 100)}%`;
end;

-- Widens slowly while charging, as if the hole was pulling the view in. The punch on the blast comes from
-- Detonate shoving this same spring, and the clamp keeps that shove from distorting the screen.
local function UpdateFieldOfView(Tension: number, Dt: number)
	WPS.CurrentCamera.FieldOfView = math.clamp(StepSpring(_FovSpring, 70 + Tension * 12, Dt), 50, 110);
end;

local function UpdateShake(Tension: number, Dt: number)
	-- counted down before looking for the character, so dying mid blast does not save the shake for the respawn
	_trauma = math.max(_trauma - Dt * 1.2, 0);
	local Humanoid = LP.Character and LP.Character:FindFirstChildOfClass(`Humanoid`);
	if not Humanoid then return; end;

	-- Squaring the trauma keeps the start violent and lets the end die out gently. The second value is the
	-- faint rumble while charging, and whichever is stronger wins.
	local Shake = math.max(_trauma ^ 2 * 1.8, Tension * 0.08) * 2.5;
	local Clock = os.clock() * 22;
	-- Noise instead of random numbers, so the camera sways instead of teleporting around. It goes through
	-- CameraOffset because the default camera script rewrites the CFrame every frame.
	Humanoid.CameraOffset = Vector3.new(math.noise(Clock, 0), math.noise(0, Clock), math.noise(Clock, Clock)) * Shake;
end;

-- The part of the explosion meant to be seen from far away. Size, height and duration live as attributes
-- on each template, so a new wave is a new part in the folder and no code.
local function LaunchWaves(Center: Vector3)
	local Floor = Center - UP * CORE.Hover;
	local Strength = math.lerp(0.35, 1, _charge);

	for _, Template in VFX.Blast.Waves:GetChildren() do
		local Wave = Template:Clone();
		Wave.Position = Floor + UP * Template:GetAttribute(`Height`);
		Wave.Parent = Arena;

		local Info = TweenInfo.new(Template:GetAttribute(`Time`), Enum.EasingStyle.Quart, Enum.EasingDirection.Out);
		local Diameter = Template:GetAttribute(`Diameter`) * Strength;
		TS:Create(Wave, Info, { Size = Vector3.new(Diameter, 0.1, Diameter); }):Play();
		for _, Gui in Wave:GetChildren() do
			TS:Create(Gui.Texture, Info, { ImageTransparency = 1; }):Play();
		end;
		task.delay(Info.Time, Wave.Destroy, Wave);
	end;

	local Pillar = VFX.Blast.Pillar:Clone();
	Pillar.Position = Center;
	Pillar.Parent = Arena;
	for _, Beam in Pillar:GetChildren() do
		if not Beam:IsA(`Beam`) then continue; end;
		-- the beam narrows until it is gone, which feels like energy running out more than a fade does
		Beam.Width0 *= Strength;
		Beam.Width1 *= Strength;
		TS:Create(Beam, TweenInfo.new(STORM.PillarTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { Width0 = 0; Width1 = 0; }):Play();
	end;
	task.delay(STORM.PillarTime, Pillar.Destroy, Pillar);
end;

--[[
	Runs once, at the very end of Collapse. The physics part is a single impulse: from here on the bricks
	are on their own and Roblox handles the flight and the landing.

	For the screen effects it does not animate anything either. It just knocks the springs and the trauma
	out of place, and the render functions spend the next moments bringing them back to rest.
]]
local function Detonate(Center: Vector3)
	local Power = math.lerp(BLAST.MinSpeed, BLAST.MaxSpeed, _charge);

	local function Launch(Part: BasePart, Scale: number)
		local Offset = Part.Position - Center;
		local Falloff = math.max(1 - Offset.Magnitude / BLAST.Radius, 0);
		if Falloff == 0 then return; end; -- too far to feel it, so let those bricks keep sleeping

		local Direction = (Offset.Unit + UP * BLAST.Lift).Unit;
		Part:ApplyImpulse(Direction * Power * Falloff * Scale * Part.AssemblyMass);
	end;

	for _, Body in _Bodies do
		Launch(Body.Part, 1);
		Body.Part.AssemblyAngularVelocity += RNG:NextUnitVector() * BLAST.Spin;
	end;

	local Root = LP.Character and LP.Character:FindFirstChild(`HumanoidRootPart`);
	if Root then
		Launch(Root, 0.6); -- the player should feel it, not get launched off the map
	end;

	local Explosion = VFX.Explosion:Clone();
	Explosion:ScaleTo(Explosion:GetScale() * math.lerp(EXPLOSION.MinScale, EXPLOSION.MaxScale, _charge));
	Explosion:PivotTo(CFrame.new(Center));
	Explosion.Origin.Ground.WorldPosition = Center - UP * (CORE.Hover - 0.3); -- a hair above the floor, or the crack flickers against it
	Explosion.Parent = Arena;
	-- waits for the slowest particles, removing it sooner would make the smoke vanish midair
	task.delay(EXPLOSION.Lifetime, Explosion.Destroy, Explosion);
	for _, Emitter in Explosion:GetDescendants() do
		if Emitter:IsA(`ParticleEmitter`) then
			-- the burst size is stored on the emitter, so it can be tuned in Studio next to its other settings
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

	LaunchWaves(Center);
	PlaySound(`Boom`, math.lerp(1.3, 0.9, _charge));
	PlaySound(`Sub`);
	_FlashSpring.Value = math.lerp(0.1, 0.28, _charge);
	_FlashSpring.Velocity = 0;
	_trauma = math.lerp(0.5, 1, _charge);
	_FovSpring.Velocity += 500 * _charge;
end;

local function Release()
	-- Letting go of the mouse and leaving the window both end up here, sometimes one right after the other.
	-- Only a charging hole can be released, so the second call does nothing.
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

for _ = 1, ARCS.Count do
	local Arc = VFX.Arc:Clone();
	Arc.Attachment0 = Core.Attachment;
	Arc.Enabled = false;
	Arc.Parent = BlackHole;
	table.insert(_Arcs, Arc);
end;

Sounds.Ambience:Play();
Sounds.Hum:Play();

-- With streaming on, this script can start before the floor exists on the client. Building right away would
-- drop every tower into the void, so we wait until there is ground under the first one.
while not WPS:Raycast(Vector3.new(0, 50, -LAYOUT[1].Distance), -UP * 100) do
	task.wait();
end;
BuildArena();

UIS.InputBegan:Connect(function(Input, Processed)
	if Processed then return; end; -- typing an R in the chat should not rebuild the map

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

-- If the player tabs out while holding, Roblox never reports the button going up and the hole would stay
-- open forever. Leaving the window counts as letting go.
UIS.WindowFocusReleased:Connect(Release);

-- The simulation side: this is the only place that moves the phases forward. It runs right before the physics
-- step, so the push we calculate is used on this same frame and not one frame late.
RS.PreSimulation:Connect(function(DeltaTime)
	-- after a lag spike the frame time can be huge, and a push that big would scatter the whole disk
	local Dt = math.min(DeltaTime, 1 / 30);
	HeatBodies(Dt); -- runs in Idle too, the bricks still have to cool down after the blast
	if _phase == `Idle` then return; end;

	if _phase == `Charge` then
		_charge = math.min(_charge + Dt / CORE.ChargeTime, 1);
		StepSpring(_CoreSpring, GetAimPoint(), Dt);
	else
		_collapseClock -= Dt;
	end;

	PullBodies(_CoreSpring.Value, Dt);

	if _phase == `Collapse` and _collapseClock <= 0 then
		-- back to Idle first, so the pull is already off when the bricks get their impulse
		SetPhase(`Idle`);
		Detonate(_CoreSpring.Value);
	end;
end);

-- Drawing only. Each function takes care of one part of the experience and can be edited on its own.
RS.PreRender:Connect(function(DeltaTime)
	local Dt = math.min(DeltaTime, 1 / 30);
	local IsActive = _phase ~= `Idle`;
	-- _charge keeps its value after the blast, so what the visuals follow is this one, which drops to 0
	-- with the hole. The springs are what turn that sudden drop into a smooth recovery.
	local Tension = if IsActive then _charge else 0;
	-- both are stepped once here and handed out, stepping a spring twice in a frame would double its speed
	local Flash = StepSpring(_FlashSpring, 0, Dt);
	local Night = UpdateSky(Tension, Dt);

	UpdateCore(IsActive);
	UpdateArcs(_CoreSpring.Value, Dt);
	UpdateStorm(Night, Flash);
	UpdateGrade(Tension, Flash);
	UpdateHum(IsActive, Tension);
	UpdateChargeBar(Tension);
	UpdateFieldOfView(Tension, Dt);
	UpdateShake(Tension, Dt);
end);
