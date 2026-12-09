-- ============================================================================
-- Cryo Logistics (Factorio 2.1 Space Age)
-- Prototype definitions:
-- - 3 Tiers x 5 Switchable Logistic Modes (Buffer, Requester, Storage,
--   Passive Provider, Active Provider)
-- - Exact Tile Visual Scaling:
--   * Tier 1 & Tier 2: 256x256 px @ scale 0.25 = 64x64 logical px (exact 2x2 tiles)
--   * Tier 3: 320x320 px @ scale 0.30 = 96x96 logical px (exact 3x3 tiles)
-- - Hidden ElectricEnergyInterface for dynamic load-based power draw
-- - CustomInputPrototypes with include_selected_prototype = true for native
--   inventory slot inspection
-- ============================================================================

local hit_effects = require("__base__.prototypes.entity.hit-effects")
local item_sounds = require("__base__.prototypes.item_sounds")

local MOD_PATH = "__cryo-logistics__"

--- All 5 supported Factorio LogisticContainer modes.
local LOGISTIC_MODES = {
  {suffix = "",                 mode = "buffer",           is_default = true},
  {suffix = "-requester",       mode = "requester",        is_default = false},
  {suffix = "-storage",         mode = "storage",          is_default = false},
  {suffix = "-passive-provider",mode = "passive-provider", is_default = false},
  {suffix = "-active-provider", mode = "active-provider",  is_default = false}
}

--- Helper to generate quality-scaled power range strings for Factorio 2.1 tooltips.
--- Standard Factorio Quality reduces power usage by 1/6 per level (min 1/6 at Legendary).
--- @param min_kw number Idle power in kW (20% load).
--- @param max_kw number Max power in kW (100% load).
--- @return table Map of quality names to formatted power range strings.
local function make_quality_power_values(min_kw, max_kw)
  local multipliers = {
    normal = 1.0,
    uncommon = 5.0 / 6.0,
    rare = 4.0 / 6.0,
    epic = 3.0 / 6.0,
    legendary = 1.0 / 6.0
  }
  local out = {}
  for q_name, mult in pairs(multipliers) do
    local q_min = math.floor(min_kw * mult * 10 + 0.5) / 10
    local q_max = math.floor(max_kw * mult * 10 + 0.5) / 10
    out[q_name] = tostring(q_min) .. " - " .. tostring(q_max) .. " kW"
  end
  return out
end

--- Helper to format a number cleanly with up to 1 decimal place (stripping trailing .0).
--- @param val number Value to format.
--- @return string Formatted numeric string.
local function fmt_pct(val)
  local rounded = math.floor(val * 10 + 0.5) / 10
  if rounded == math.floor(rounded) then
    return tostring(math.floor(rounded))
  end
  return string.format("%.1f", rounded)
end

--- Helper to generate quality-scaled preservation efficiency and spoil speed values.
--- Quality divides remaining spoil speed by (1 + 0.3 * level):
--- Normal (lvl 0): /1.0 | Uncommon (lvl 1): /1.3 | Rare (lvl 2): /1.6 | Epic (lvl 3): /1.9 | Legendary (lvl 5): /2.5 (+150%).
--- @param base_spoil_percent number Base spoil speed percentage at Normal quality (40 for T1, 10 for T2).
--- @return table, table Quality maps for preservation_values and spoil_speed_values.
local function make_quality_spoil_values(base_spoil_percent)
  local levels = {
    normal = 0,
    uncommon = 1,
    rare = 2,
    epic = 3,
    legendary = 5
  }
  local preservation_values = {}
  local spoil_speed_values = {}
  for q_name, lvl in pairs(levels) do
    local factor = 1.0 + 0.3 * lvl
    local spoil_pct = base_spoil_percent / factor
    local preserve_pct = 100.0 - spoil_pct
    local life_mult = 100.0 / spoil_pct
    preservation_values[q_name] = fmt_pct(preserve_pct) .. "%"
    spoil_speed_values[q_name] = {
      "cryo-tooltip.spoil-rate-format",
      fmt_pct(spoil_pct),
      fmt_pct(life_mult)
    }
  end
  return preservation_values, spoil_speed_values
end

--- Builds CustomTooltipField array for the Entity prototype (preventing duplicate lines in Factoriopedia).
--- @param base_spoil_pct number Base remaining spoil percentage (40 for T1, 10 for T2, 0 for T3).
--- @param min_kw number Idle power consumption in kW (20% load).
--- @param max_kw number Full load power consumption in kW (100% load).
--- @return table Array of CustomTooltipField definitions.
local function make_custom_tooltip_fields(base_spoil_pct, min_kw, max_kw)
  if base_spoil_pct <= 0 then
    return {
      {
        name = {"cryo-tooltip.preservation-efficiency"},
        value = {"cryo-tooltip.stasis-preservation-value"}
      },
      {
        name = {"cryo-tooltip.spoil-speed-label"},
        value = {"cryo-tooltip.stasis-spoil-rate"}
      },
      {
        name = {"cryo-tooltip.power-consumption-range"},
        value = tostring(min_kw) .. " - " .. tostring(max_kw) .. " kW",
        quality_header = "quality-tooltip.decreases",
        quality_values = make_quality_power_values(min_kw, max_kw)
      }
    }
  end

  local pres_q, spoil_q = make_quality_spoil_values(base_spoil_pct)
  local base_pres_str = fmt_pct(100 - base_spoil_pct) .. "%"
  local base_mult_str = fmt_pct(100 / base_spoil_pct)

  return {
    {
      name = {"cryo-tooltip.preservation-efficiency"},
      value = base_pres_str,
      quality_header = "quality-tooltip.increases",
      quality_values = pres_q
    },
    {
      name = {"cryo-tooltip.spoil-speed-label"},
      value = {"cryo-tooltip.spoil-rate-format", fmt_pct(base_spoil_pct), base_mult_str},
      quality_header = "quality-tooltip.decreases",
      quality_values = spoil_q
    },
    {
      name = {"cryo-tooltip.power-consumption-range"},
      value = tostring(min_kw) .. " - " .. tostring(max_kw) .. " kW",
      quality_header = "quality-tooltip.decreases",
      quality_values = make_quality_power_values(min_kw, max_kw)
    }
  }
end

--- Creates all 5 LogisticContainerPrototype mode variants + hidden ElectricEnergyInterfacePrototype + work animation.
--- @param params table Configuration parameters for the storage tier.
local function make_cryo_storage_tier(params)
  local base_name = params.name
  local size = params.tile_size
  local half = size / 2.0
  local collision_box = {{-half + 0.15, -half + 0.15}, {half - 0.15, half - 0.15}}
  local selection_box = {{-half, -half}, {half, half}}
  local tooltip_fields = make_custom_tooltip_fields(params.base_spoil_pct, params.min_kw, params.max_kw)

  -- 1. Generate all 5 LogisticContainerPrototype mode variants for runtime dropdown switching
  for _, mdef in ipairs(LOGISTIC_MODES) do
    local ent_name = base_name .. mdef.suffix
    local lmode = mdef.mode

    -- Note on inventory_type:
    -- In Factorio 2.0/2.1, setting `inventory_type = "with_filters_and_bar"` on a logistic-container
    -- overrides the logistic UI with the generic filter-chest UI in certain modes.
    -- Leaving `inventory_type` nil (or default) on `logistic-container` ensures the full native
    -- Factorio 2.0/2.1 Logistic Network GUI (Logistic Requests, Trash Slots, Storage Filter, Drone counts)
    -- is always displayed!
    local container = {
      type = "logistic-container",
      name = ent_name,
      localised_name = {"", {"entity-name." .. base_name}, " (", {"cryo-gui.mode-short-" .. lmode}, ")"},
      localised_description = {"entity-description." .. base_name},
      icon = MOD_PATH .. "/" .. params.icon,
      icon_size = 64,
      flags = {"placeable-neutral", "player-creation"},
      minable = {mining_time = params.mining_time, result = base_name},
      placeable_by = {item = base_name, count = 1},
      max_health = params.max_health,
      corpse = params.tile_size == 3 and "big-remnants" or "medium-remnants",
      dying_explosion = "medium-explosion",
      open_sound = {filename = "__base__/sound/metallic-chest-open.ogg", volume = 0.65},
      close_sound = {filename = "__base__/sound/metallic-chest-close.ogg", volume = 0.65},
      resistances = params.resistances,
      collision_box = collision_box,
      selection_box = selection_box,
      damaged_trigger_effect = hit_effects.entity(),
      fast_replaceable_group = params.fast_replaceable_group,
      inventory_size = params.inventory_size,
      quality_affects_inventory_size = true,
      logistic_mode = lmode,
      max_logistic_slots = (lmode == "storage") and 1 or nil,
      trash_inventory_size = (lmode == "buffer" or lmode == "requester") and 10 or nil,
      render_not_in_network_icon = true,
      circuit_wire_max_distance = default_circuit_wire_max_distance,
      circuit_connector = circuit_connector_definitions["chest"],
      surface_conditions = {
        {
          property = "gravity",
          min = 0.1
        }
      },
      custom_tooltip_fields = tooltip_fields,
      hidden = not mdef.is_default,
      hidden_in_factoriopedia = not mdef.is_default,
      picture = {
        layers = {
          {
            filename = MOD_PATH .. "/" .. params.static_sprite,
            priority = "extra-high",
            width = params.sprite_px,
            height = params.sprite_px,
            scale = params.sprite_scale,
            shift = {0, 0}
          },
          {
            filename = MOD_PATH .. "/" .. params.shadow_sprite,
            priority = "extra-high",
            width = params.shadow_w,
            height = params.shadow_h,
            scale = params.sprite_scale,
            shift = params.shadow_shift,
            draw_as_shadow = true
          }
        }
      }
    }

    if mdef.is_default then
      container.localised_name = {"entity-name." .. base_name}
    end

    data:extend({container})
  end

  -- 2. Hidden ElectricEnergyInterface Entity for dynamic power draw (20% idle -> 100% full)
  local power_interface = {
    type = "electric-energy-interface",
    name = base_name .. "-power",
    icon = MOD_PATH .. "/" .. params.icon,
    icon_size = 64,
    localised_name = {"entity-name." .. base_name},
    localised_description = {"entity-description." .. base_name},
    flags = {
      "placeable-neutral",
      "not-on-map",
      "not-blueprintable",
      "not-deconstructable",
      "hide-alt-info",
      "not-flammable",
      "not-in-kill-statistics"
    },
    selectable_in_game = false,
    hidden = true,
    hidden_in_factoriopedia = true,
    max_health = params.max_health,
    collision_box = collision_box,
    collision_mask = {layers = {}},
    selection_box = selection_box,
    energy_source = {
      type = "electric",
      usage_priority = "secondary-input",
      buffer_capacity = params.buffer_capacity,
      input_flow_limit = params.max_power_str,
      output_flow_limit = "0W",
      drain = "0W"
    },
    energy_production = "0W",
    energy_usage = params.idle_power_str,
    gui_mode = "none"
  }

  -- 3. Animation Prototype for LuaRendering.draw_animation (Active / Idle states)
  local work_anim = {
    type = "animation",
    name = base_name .. "-work-anim",
    filename = MOD_PATH .. "/" .. params.work_sheet,
    priority = "high",
    width = params.sprite_px,
    height = params.sprite_px,
    frame_count = 24,
    line_length = 6,
    scale = params.sprite_scale,
    animation_speed = 0.5,
    shift = {0, 0}
  }

  data:extend({power_interface, work_anim})
end

-- ============================================================================
-- Shared Cold Vapor Animation Prototypes (3 Stages: <30%, 30-70%, >70%)
-- 256x256 px @ scale 0.25 = 64x64 logical px (exact 2x2 tile footprint)
-- ============================================================================
for stage = 1, 3 do
  data:extend({
    {
      type = "animation",
      name = "cryo-cold-vapor-stage" .. stage,
      filename = MOD_PATH .. "/graphics/entity/cold-vapor-stage" .. stage .. "-hr.png",
      priority = "high",
      width = 256,
      height = 256,
      frame_count = 24,
      line_length = 6,
      scale = 0.25,
      animation_speed = 0.35 + (stage * 0.08),
      blend_mode = "normal",
      shift = {0, 0}
    }
  })
end

-- ============================================================================
-- Tier 1: Refrigerated Chest (Nauvis, 2x2 tiles = 64x64 logical px -> scale 0.25)
-- ============================================================================
make_cryo_storage_tier({
  name = "refrigerated-chest",
  tile_size = 2,
  sprite_px = 256,
  sprite_scale = 0.25,
  shadow_w = 256,
  shadow_h = 256,
  shadow_shift = {0.20, 0.10},
  icon = "graphics/icons/refrigerated-chest.png",
  static_sprite = "graphics/entity/refrigerated-chest.png",
  shadow_sprite = "graphics/entity/refrigerated-chest-shadow.png",
  work_sheet = "graphics/entity/refrigerated-chest-work-hr.png",
  mining_time = 0.5,
  max_health = 350,
  inventory_size = 32,
  fast_replaceable_group = "logistic-container",
  idle_power_str = "30kW",
  max_power_str = "150kW",
  min_kw = 30,
  max_kw = 150,
  base_spoil_pct = 40,
  buffer_capacity = "300kJ",
  resistances = {
    {type = "fire", percent = 70},
    {type = "impact", percent = 50}
  }
})

-- ============================================================================
-- Tier 2: Isothermal Freezer (Gleba/Vulcanus, 2x2 tiles = 64x64 logical px -> scale 0.25)
-- ============================================================================
make_cryo_storage_tier({
  name = "insulated-freezer",
  tile_size = 2,
  sprite_px = 256,
  sprite_scale = 0.25,
  shadow_w = 256,
  shadow_h = 256,
  shadow_shift = {0.20, 0.10},
  icon = "graphics/icons/insulated-freezer.png",
  static_sprite = "graphics/entity/insulated-freezer.png",
  shadow_sprite = "graphics/entity/insulated-freezer-shadow.png",
  work_sheet = "graphics/entity/insulated-freezer-work-hr.png",
  mining_time = 0.6,
  max_health = 500,
  inventory_size = 40,
  fast_replaceable_group = "logistic-container",
  idle_power_str = "16kW",
  max_power_str = "80kW",
  min_kw = 16,
  max_kw = 80,
  base_spoil_pct = 10,
  buffer_capacity = "160kJ",
  resistances = {
    {type = "fire", percent = 90},
    {type = "impact", percent = 70}
  }
})

-- ============================================================================
-- Tier 3: Cryostasis Chamber (Aquilo, 3x3 tiles = 96x96 logical px -> 320 * 0.30 = 96)
-- ============================================================================
make_cryo_storage_tier({
  name = "cryostasis-chamber",
  tile_size = 3,
  sprite_px = 320,
  sprite_scale = 0.30,
  shadow_w = 320,
  shadow_h = 320,
  shadow_shift = {0.30, 0.15},
  icon = "graphics/icons/cryostasis-chamber.png",
  static_sprite = "graphics/entity/cryostasis-chamber.png",
  shadow_sprite = "graphics/entity/cryostasis-chamber-shadow.png",
  work_sheet = "graphics/entity/cryostasis-chamber-work-hr.png",
  mining_time = 0.8,
  max_health = 800,
  inventory_size = 80,
  fast_replaceable_group = "cryo-storage-3x3",
  idle_power_str = "90kW",
  max_power_str = "450kW",
  min_kw = 90,
  max_kw = 450,
  base_spoil_pct = 0,
  buffer_capacity = "900kJ",
  resistances = {
    {type = "fire", percent = 95},
    {type = "impact", percent = 85}
  }
})

-- ============================================================================
-- Items (Placed in "logistic-network" subgroup alongside vanilla logistic chests)
-- ============================================================================
data:extend({
  {
    type = "item",
    name = "refrigerated-chest",
    icon = MOD_PATH .. "/graphics/icons/refrigerated-chest.png",
    icon_size = 64,
    subgroup = "logistic-network",
    order = "b[storage]-f[refrigerated-chest]",
    inventory_move_sound = item_sounds.metal_chest_inventory_move,
    pick_sound = item_sounds.metal_chest_inventory_pickup,
    drop_sound = item_sounds.metal_chest_inventory_move,
    place_result = "refrigerated-chest",
    stack_size = 20,
    weight = 20 * kg
  },
  {
    type = "item",
    name = "insulated-freezer",
    icon = MOD_PATH .. "/graphics/icons/insulated-freezer.png",
    icon_size = 64,
    subgroup = "logistic-network",
    order = "b[storage]-g[insulated-freezer]",
    inventory_move_sound = item_sounds.metal_chest_inventory_move,
    pick_sound = item_sounds.metal_chest_inventory_pickup,
    drop_sound = item_sounds.metal_chest_inventory_move,
    place_result = "insulated-freezer",
    stack_size = 20,
    weight = 25 * kg
  },
  {
    type = "item",
    name = "cryostasis-chamber",
    icon = MOD_PATH .. "/graphics/icons/cryostasis-chamber.png",
    icon_size = 64,
    subgroup = "logistic-network",
    order = "b[storage]-h[cryostasis-chamber]",
    inventory_move_sound = item_sounds.metal_chest_inventory_move,
    pick_sound = item_sounds.metal_chest_inventory_pickup,
    drop_sound = item_sounds.metal_chest_inventory_move,
    place_result = "cryostasis-chamber",
    stack_size = 10,
    weight = 50 * kg
  }
})

-- ============================================================================
-- Recipes
-- ============================================================================
data:extend({
  {
    type = "recipe",
    name = "refrigerated-chest",
    enabled = false,
    energy_required = 4,
    ingredients = {
      {type = "item", name = "steel-chest", amount = 1},
      {type = "item", name = "electric-engine-unit", amount = 2},
      {type = "item", name = "advanced-circuit", amount = 5},
      {type = "item", name = "plastic-bar", amount = 10},
      {type = "item", name = "pipe", amount = 4}
    },
    results = {{type = "item", name = "refrigerated-chest", amount = 1}}
  },
  {
    type = "recipe",
    name = "insulated-freezer",
    categories = {"crafting-with-fluid"},
    enabled = false,
    energy_required = 8,
    ingredients = {
      {type = "item", name = "refrigerated-chest", amount = 1},
      {type = "item", name = "carbon-fiber", amount = 20},
      {type = "item", name = "tungsten-plate", amount = 15},
      {type = "item", name = "processing-unit", amount = 10},
      {type = "fluid", name = "lubricant", amount = 50}
    },
    results = {{type = "item", name = "insulated-freezer", amount = 1}}
  },
  {
    type = "recipe",
    name = "cryostasis-chamber",
    categories = {"cryogenics", "crafting-with-fluid"},
    enabled = false,
    energy_required = 15,
    ingredients = {
      {type = "item", name = "insulated-freezer", amount = 1},
      {type = "item", name = "quantum-processor", amount = 10},
      {type = "item", name = "superconductor", amount = 20},
      {type = "item", name = "lithium-plate", amount = 20},
      {type = "fluid", name = "fluoroketone-cold", amount = 100}
    },
    results = {{type = "item", name = "cryostasis-chamber", amount = 1}}
  }
})

-- ============================================================================
-- Technologies
-- ============================================================================
data:extend({
  {
    type = "technology",
    name = "refrigerated-storage",
    icon = MOD_PATH .. "/graphics/technology/refrigerated-chest-tech.png",
    icon_size = 256,
    effects = {
      {type = "unlock-recipe", recipe = "refrigerated-chest"}
    },
    prerequisites = {"electric-engine", "plastics", "logistic-system"},
    unit = {
      count = 250,
      ingredients = {
        {"automation-science-pack", 1},
        {"logistic-science-pack", 1},
        {"chemical-science-pack", 1}
      },
      time = 30
    }
  },
  {
    type = "technology",
    name = "isothermal-preservation",
    icon = MOD_PATH .. "/graphics/technology/insulated-freezer-tech.png",
    icon_size = 256,
    effects = {
      {type = "unlock-recipe", recipe = "insulated-freezer"}
    },
    prerequisites = {"refrigerated-storage", "carbon-fiber", "metallurgic-science-pack"},
    unit = {
      count = 1000,
      ingredients = {
        {"automation-science-pack", 1},
        {"logistic-science-pack", 1},
        {"chemical-science-pack", 1},
        {"production-science-pack", 1},
        {"space-science-pack", 1},
        {"agricultural-science-pack", 1},
        {"metallurgic-science-pack", 1}
      },
      time = 60
    }
  },
  {
    type = "technology",
    name = "cryostasis-preservation",
    icon = MOD_PATH .. "/graphics/technology/cryostasis-chamber-tech.png",
    icon_size = 256,
    effects = {
      {type = "unlock-recipe", recipe = "cryostasis-chamber"}
    },
    prerequisites = {"isothermal-preservation", "quantum-processor", "cryogenic-science-pack"},
    unit = {
      count = 2000,
      ingredients = {
        {"automation-science-pack", 1},
        {"logistic-science-pack", 1},
        {"chemical-science-pack", 1},
        {"production-science-pack", 1},
        {"utility-science-pack", 1},
        {"space-science-pack", 1},
        {"agricultural-science-pack", 1},
        {"metallurgic-science-pack", 1},
        {"electromagnetic-science-pack", 1},
        {"cryogenic-science-pack", 1}
      },
      time = 60
    }
  }
})
