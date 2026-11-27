-- Impact sparks: little glowing streaks that burst out of a point, arc up,
-- fall back down with gravity and bounce once or twice before fading.
--
-- They're simulated in script (positions + a fake height) and drawn as
-- stretched glow sprites through a ribbon, so they glow like the beam and
-- need no particle prototypes. A spark state is plain numbers only, so it's
-- safe to keep in storage.

local V = require("__WePlayBeamLib__/lib/vec")

local S = {}

--- opts (all optional):
---   rate = 1.2          new sparks per tick (fractions accumulate)
---   burst = 0           extra sparks spawned at once by sparks.burst
---   speed = 0.13        launch speed, tiles per tick
---   speed_jitter = 0.6  speed varies by up to this fraction
---   lift = 0.08         upward launch speed, tiles per tick
---   gravity = 0.009     tiles per tick per tick
---   bounce = 0.35       height speed kept after hitting the ground
---   friction = 0.6      ground speed kept after hitting the ground
---   life = 22           ticks
---   life_jitter = 0.5
---   streak = 3.5        streak length = speed * streak ticks (motion blur)
---   min_streak = 0.1    tiles
---   max = 40            hard cap on live sparks per emitter
---   inward = nil        {radius, radius_jitter, swirl, accel, spin, kill, squash}: sparks are
---                       born on a ring around the point and spiral *into* it instead
---                       of spraying out (see below). Since 0.19.0.
---
--- Inward sparks (since 0.19.0): born on a ring of `radius` tiles (default 3,
--- shrunk by up to `radius_jitter` = 0.35 of it), they fall toward the center at
--- `speed`, speeding up by `accel` (0.006) tiles per tick each tick, and circle it
--- as they go: `swirl` (0.8) is the starting sideways speed as a fraction of the
--- fall speed, and it grows as they get closer (angular momentum), so they whip
--- around just before vanishing at `kill` (0.12) tiles. `spin` = 1 or -1 sets the
--- direction. `squash` (1) scales the ring's height on screen, e.g. 0.57 for a disk
--- tilted 55 degrees. They have no height or gravity. Positions are kept relative to the
--- center, so they follow it when it moves. Change s.inward.radius any time,
--- e.g. as a vortex grows.
function S.new(opts)
  opts = opts or {}
  local inward
  if opts.inward then
    local o = opts.inward
    inward = {
      radius = o.radius or 3, radius_jitter = o.radius_jitter or 0.35,
      swirl = o.swirl or 0.8, accel = o.accel or 0.006,
      spin = (o.spin or 1) < 0 and -1 or 1, kill = o.kill or 0.12,
      squash = o.squash or 1,
    }
  end
  return {
    inward = inward,
    rate = opts.rate or 1.2,
    speed = opts.speed or 0.13,
    speed_jitter = opts.speed_jitter or 0.6,
    lift = opts.lift or 0.08,
    gravity = opts.gravity or 0.009,
    bounce = opts.bounce or 0.35,
    friction = opts.friction or 0.6,
    life = opts.life or 22,
    life_jitter = opts.life_jitter or 0.5,
    streak = opts.streak or 3.5,
    min_streak = opts.min_streak or 0.1,
    max = opts.max or 40,
    acc = 0,
    list = {},
  }
end

local function spawn_inward(s)
  local o = s.inward
  local rng = math.random
  local r0 = o.radius * (1 - o.radius_jitter * rng())
  s.list[#s.list + 1] = {
    r = r0, r0 = r0, ang = rng() * V.TAU,
    v = s.speed * (1 - s.speed_jitter * rng()),
    age = 0, life = s.life * (1 - s.life_jitter * rng()),
  }
end

local function spawn(s, pos)
  if #s.list >= s.max then return end
  if s.inward then return spawn_inward(s) end
  local rng = math.random
  local angle = rng() * V.TAU
  local speed = s.speed * (1 - s.speed_jitter * rng())
  local life = s.life * (1 - s.life_jitter * rng())
  s.list[#s.list + 1] = {
    x = pos.x, y = pos.y, z = 0.05,
    vx = math.cos(angle) * speed,
    vy = math.sin(angle) * speed,
    vz = s.lift * (0.4 + 0.6 * rng()),
    age = 0, life = life,
  }
end

--- Spawn n sparks at once (e.g. when a target dies).
function S.burst(s, pos, n)
  if s.inward and pos then s.cx, s.cy = pos.x, pos.y end
  for _ = 1, n do spawn(s, pos) end
end

-- Inward sparks: polar coordinates around the (possibly moving) center.
local function step_inward(s, pos, emitting, dt)
  if pos then s.cx, s.cy = pos.x, pos.y end
  if emitting and pos then
    s.acc = s.acc + s.rate * dt
    while s.acc >= 1 do
      spawn_inward(s)
      s.acc = s.acc - 1
    end
  end
  local segs, keep = {}, {}
  local cx, cy = s.cx, s.cy
  if not cx then
    s.list = keep
    return segs
  end
  local o = s.inward
  for _, p in ipairs(s.list) do
    p.age = p.age + dt
    local r_prev, a_prev = p.r, p.ang
    for _ = 1, dt do
      p.v = p.v + o.accel
      p.r = p.r - p.v
      -- sideways speed grows as the spark closes in (capped so it can't spin forever)
      local side = o.swirl * s.speed * p.r0 / math.max(p.r, 0.3)
      p.ang = p.ang + o.spin * math.min(side / math.max(p.r, 0.3), 0.6)
    end
    if p.age < p.life and p.r > o.kill then
      keep[#keep + 1] = p
      local q = o.squash
      local x, y = cx + math.cos(p.ang) * p.r, cy + math.sin(p.ang) * p.r * q
      local px, py = cx + math.cos(a_prev) * r_prev, cy + math.sin(a_prev) * r_prev * q
      local dx, dy = x - px, y - py
      local sp = math.sqrt(dx * dx + dy * dy) / dt
      local len = math.max(sp * s.streak, s.min_streak)
      local ux, uy = 1, 0
      if sp > 1e-6 then ux, uy = dx / (sp * dt), dy / (sp * dt) end
      -- fade in at birth, brighten as it falls in
      local f = math.min(1, p.age / 4) * (0.45 + 0.55 * (1 - p.r / p.r0))
      segs[#segs + 1] = {
        a = {x = x - ux * len, y = y - uy * len},
        b = {x = x, y = y},
        w = 0.6 + 0.4 * f,
        i = f,
      }
    end
  end
  s.list = keep
  return segs
end

--- Advance dt ticks (default 1). Spawns new sparks at pos if emitting is true.
--- Physics runs every tick even when drawing is less frequent, so sparks
--- fly at the same speed however often you redraw.
--- Returns ribbon segments ({a, b, w, i}) for drawing.
function S.step(s, pos, emitting, dt)
  dt = dt or 1
  if s.inward then return step_inward(s, pos, emitting, dt) end
  if emitting and pos then
    s.acc = s.acc + s.rate * dt
    while s.acc >= 1 do
      spawn(s, pos)
      s.acc = s.acc - 1
    end
  end

  local segs = {}
  local keep = {}
  for _, p in ipairs(s.list) do
    p.age = p.age + dt
    if p.age < p.life then
      for _ = 1, dt do
        p.x, p.y, p.z = p.x + p.vx, p.y + p.vy, p.z + p.vz
        p.vz = p.vz - s.gravity
        if p.z < 0 then
          p.z = 0
          p.vz = -p.vz * s.bounce
          p.vx, p.vy = p.vx * s.friction, p.vy * s.friction
        end
      end
      keep[#keep + 1] = p

      -- On screen, height lifts the spark up (smaller y). The streak trails
      -- behind along the on-screen velocity.
      local sx, sy = p.x, p.y - p.z
      local dvx, dvy = p.vx, p.vy - p.vz
      local sp = math.sqrt(dvx * dvx + dvy * dvy)
      local len = math.max(sp * s.streak, s.min_streak)
      local ux, uy = 1, 0
      if sp > 1e-6 then ux, uy = dvx / sp, dvy / sp end
      local f = 1 - p.age / p.life
      segs[#segs + 1] = {
        a = {x = sx - ux * len, y = sy - uy * len},
        b = {x = sx, y = sy},
        w = 0.6 + 0.4 * f,
        i = math.sqrt(f),
      }
    end
  end
  s.list = keep
  return segs
end

function S.clear(s)
  s.list = {}
  s.acc = 0
end

return S
