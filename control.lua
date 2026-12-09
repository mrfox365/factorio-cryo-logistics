-- ============================================================================
-- Cryo Logistics (Factorio 2.1 Space Age) - Runtime Control Script
-- ============================================================================
-- Key Features:
-- 1. Automatic Hot-Migration (`MOD_SCHEMA_VERSION = 6`).
-- 2. O(1) Stride Scheduler + Anti-Jitter Every-Tick Update for Opened Chests.
-- 3. Switchable Logistic Mode Dropdown (Buffer, Requester, Storage,
--    Passive Provider, Active Provider) for all 3 tiers.
-- 4. Quality-Scaled Spoil Preservation:
--    - Tier 1 (Refrigerated Chest): 60% -> 69.2% -> 75.0% -> 78.9% -> 84.0% (Legendary)
--    - Tier 2 (Isothermal Freezer): 90% -> 92.3% -> 93.8% -> 94.7% -> 96.0% (Legendary)
--    - Tier 3 (Cryostasis Chamber): 100% full cryostasis across all qualities.
-- 5. Full Space Vacuum Stasis (100%): All containers and player inventories in
--    space receive 100% stasis without any widget on the Space Platform Hub.
-- 6. Clean, minimal top widget: shows ONLY Chamber Efficiency, Spoil Speed,
--    Dynamic Power Draw, and the Logistic Mode Drop-Down Selector.
-- ============================================================================

local MOD_SCHEMA_VERSION = 7
local MIN_BG_INTERVAL = 15
local GUI_REFRESH_INTERVAL = 10

local cached_max_units_per_tick = 30
local cached_space_stasis = true

local function refresh_runtime_settings()
  if settings and settings.global then
    local s_max = settings.global["cryo-logistics-max-units-per-tick"]
    if s_max and s_max.value then
      cached_max_units_per_tick = math.max(1, tonumber(s_max.value) or 30)
    end
    local s_space = settings.global["cryo-logistics-space-platform-stasis"]
    if s_space ~= nil then
      cached_space_stasis = (s_space.value == true)
    end
  end
end
local GUI_FRAME_NAME = "cryo_logistics_inspector_frame"
local MODE_DROPDOWN_NAME = "cryo_logistics_mode_dropdown"

--- Base tier configurations.
local TIER_CONFIG = {
  ["refrigerated-chest"] = {
    base_efficiency = 0.60,
    idle_watts = 30 * 1000,
    max_watts  = 150 * 1000,
    idle_anim_speed = 0.25,
    work_anim_speed = 0.70,
    vapor_scale = 1.0,
    vapor_offset = {0, -0.15}
  },
  ["insulated-freezer"] = {
    base_efficiency = 0.90,
    idle_watts = 16 * 1000,
    max_watts  = 80 * 1000,
    idle_anim_speed = 0.30,
    work_anim_speed = 0.85,
    vapor_scale = 1.0,
    vapor_offset = {0, -0.15}
  },
  ["cryostasis-chamber"] = {
    base_efficiency = 1.00,
    idle_watts = 90 * 1000,
    max_watts  = 450 * 1000,
    idle_anim_speed = 0.35,
    work_anim_speed = 1.00,
    vapor_scale = 1.5,
    vapor_offset = {0, -0.25}
  }
}

--- Ordered list of switchable logistic modes for the dropdown menu.
local LOGISTIC_MODE_LIST = {
  {index = 1, mode = "buffer",            suffix = "",                  caption = {"cryo-gui.mode-buffer"}},
  {index = 2, mode = "requester",         suffix = "-requester",        caption = {"cryo-gui.mode-requester"}},
  {index = 3, mode = "storage",           suffix = "-storage",          caption = {"cryo-gui.mode-storage"}},
  {index = 4, mode = "passive-provider",  suffix = "-passive-provider", caption = {"cryo-gui.mode-passive-provider"}},
  {index = 5, mode = "active-provider",   suffix = "-active-provider",  caption = {"cryo-gui.mode-active-provider"}}
}

--- Maps any entity variant name to its base tier name and mode index.
local ENTITY_TO_TIER = {}
for base_name, _ in pairs(TIER_CONFIG) do
  for _, m in ipairs(LOGISTIC_MODE_LIST) do
    ENTITY_TO_TIER[base_name .. m.suffix] = {
      base_name = base_name,
      mode = m.mode,
      mode_index = m.index
    }
  end
end

--- Initializes persistent storage tables.
local function init_storage()
  storage.containers = storage.containers or {}
  storage.by_unit = storage.by_unit or {}
end

--- Checks whether a LuaSurface represents outer space / a Space Platform.
--- @param surface LuaSurface|nil
--- @return boolean
local function is_space_surface(surface)
  if not (surface and surface.valid) then
    return false
  end
  if surface.platform ~= nil then
    return true
  end
  local sname = string.lower(surface.name or "")
  if string.find(sname, "platform", 1, true) or string.find(sname, "space", 1, true) or string.find(sname, "orbit", 1, true) then
    return true
  end
  if surface.planet == nil then
    local ok, grav = pcall(function() return surface.get_property("gravity") end)
    if ok and grav and grav == 0 then
      return true
    end
  end
  return false
end

--- Returns the quality power multiplier for an entity.
--- @param entity LuaEntity
--- @return number
local function get_quality_power_multiplier(entity)
  if entity and entity.valid and entity.quality then
    local level = entity.quality.level or 0
    return math.max(1.0 / 6.0, 1.0 - (level / 6.0))
  end
  return 1.0
end

--- Computes the quality-scaled spoilage preservation efficiency for an entity.
--- @param base_efficiency number
--- @param entity LuaEntity|nil
--- @return number
local function get_quality_efficiency(base_efficiency, entity)
  if base_efficiency >= 1.0 then
    return 1.0
  end
  local level = 0
  if entity and entity.valid and entity.quality then
    level = entity.quality.level or 0
  end
  local quality_factor = 1.0 + (0.3 * level)
  local base_spoil_rate = 1.0 - base_efficiency
  local effective_spoil_rate = base_spoil_rate / quality_factor
  return 1.0 - effective_spoil_rate
end

--- Formats a percentage value cleanly (up to 1 decimal place, stripping trailing .0).
--- @param pct number
--- @return string
local function format_pct(pct)
  local rounded = math.floor(pct * 10 + 0.5) / 10
  if rounded == math.floor(rounded) then
    return tostring(math.floor(rounded))
  end
  return string.format("%.1f", rounded)
end

--- Creates or recreates the LuaRenderObject animations for a registered container entry.
--- @param entry table
local function rebuild_entry_renders(entry)
  if entry.work_render and entry.work_render.valid then
    entry.work_render.destroy()
  end
  if entry.vapor_render and entry.vapor_render.valid then
    entry.vapor_render.destroy()
  end
  entry.work_render = nil
  entry.vapor_render = nil
  entry.last_vapor_stage = 0

  local entity = entry.entity
  local base_name = entry.tier_name
  local cfg = base_name and TIER_CONFIG[base_name] or nil
  if not (entity and entity.valid and cfg and base_name) then
    return
  end

  entry.work_render = rendering.draw_animation({
    animation = base_name .. "-work-anim",
    target = entity,
    surface = entity.surface,
    render_layer = "object",
    animation_speed = cfg.idle_anim_speed,
    visible = false
  })

  entry.vapor_render = rendering.draw_animation({
    animation = "cryo-cold-vapor-stage1",
    target = {entity = entity, offset = cfg.vapor_offset},
    surface = entity.surface,
    render_layer = "higher-object-above",
    x_scale = cfg.vapor_scale,
    y_scale = cfg.vapor_scale,
    visible = false
  })
end

--- Registers a container entity in the stride scheduler.
--- @param entity LuaEntity
local function register_container(entity)
  if not (entity and entity.valid and entity.unit_number) then
    return
  end
  init_storage()
  if storage.by_unit[entity.unit_number] then
    return
  end

  local name = entity.name
  local tier_info = ENTITY_TO_TIER[name]
  local base_name = tier_info and tier_info.base_name or nil
  local cfg = base_name and TIER_CONFIG[base_name] or nil
  local is_space = is_space_surface(entity.surface)
  local is_hub = (name == "space-platform-hub" or name == "cargo-bay")

  if not cfg and not is_space and not is_hub then
    return
  end

  local power_entity = nil
  if cfg and base_name then
    local existing = entity.surface.find_entities_filtered({
      name = base_name .. "-power",
      position = entity.position,
      radius = 0.5
    })
    if existing and existing[1] and existing[1].valid then
      power_entity = existing[1]
    else
      power_entity = entity.surface.create_entity({
        name = base_name .. "-power",
        position = entity.position,
        force = entity.force,
        quality = entity.quality,
        create_build_effect_smoke = false
      })
    end

    if power_entity and power_entity.valid then
      power_entity.destructible = false
      local q_mult = get_quality_power_multiplier(entity)
      local idle_j_per_tick = (cfg.idle_watts * q_mult) / 60.0
      power_entity.power_usage = idle_j_per_tick
      power_entity.electric_buffer_size = idle_j_per_tick * 120.0
    end
  end

  local entry = {
    unit_number = entity.unit_number,
    entity = entity,
    tier_name = base_name,
    mode_index = tier_info and tier_info.mode_index or 1,
    is_space = is_space,
    is_hub = is_hub,
    power_entity = power_entity,
    work_render = nil,
    vapor_render = nil,
    last_tick = game.tick,
    last_vapor_stage = 0,
    last_powered = false,
    current_efficiency = (is_space or is_hub) and 1.0 or (cfg and get_quality_efficiency(cfg.base_efficiency, entity) or 0.0),
    current_kw = 0,
    max_kw = cfg and ((cfg.max_watts * get_quality_power_multiplier(entity)) / 1000.0) or 0,
    fill_ratio = 0
  }

  rebuild_entry_renders(entry)

  table.insert(storage.containers, entry)
  storage.by_unit[entity.unit_number] = #storage.containers
end

--- Removes a container entry at index `idx` using O(1) swap-and-pop.
--- @param idx integer
--- @param keep_power boolean|nil
local function remove_container_at(idx, keep_power)
  local list = storage.containers
  local entry = list[idx]
  if not entry then
    return
  end

  if not keep_power and entry.power_entity and entry.power_entity.valid then
    entry.power_entity.destroy()
  end
  if entry.work_render and entry.work_render.valid then
    entry.work_render.destroy()
  end
  if entry.vapor_render and entry.vapor_render.valid then
    entry.vapor_render.destroy()
  end

  storage.by_unit[entry.unit_number] = nil

  local last_idx = #list
  if idx ~= last_idx then
    local last_entry = list[last_idx]
    list[idx] = last_entry
    storage.by_unit[last_entry.unit_number] = idx
  end
  list[last_idx] = nil
end

--- Unregisters a container by its unit_number.
--- @param unit_number integer
--- @param keep_power boolean|nil
local function unregister_by_unit_number(unit_number, keep_power)
  if not unit_number or not storage.by_unit then
    return
  end
  local idx = storage.by_unit[unit_number]
  if idx then
    remove_container_at(idx, keep_power)
  end
end

--- Extends `spoil_tick` of all spoiling stacks inside an inventory and calculates stack fullness.
--- @param inv LuaInventory
--- @param dt integer
--- @param efficiency number
--- @return number, integer
local function process_inventory_spoilage(inv, dt, efficiency)
  local total_slots = #inv
  if total_slots == 0 then
    return 0.0, 0
  end

  local fullness_sum = 0.0
  local occupied_slots = 0
  local shift_ticks = 0

  if efficiency >= 1.0 then
    shift_ticks = dt
  elseif efficiency > 0.0 then
    local exact_shift = dt * efficiency
    local whole = math.floor(exact_shift)
    local frac = exact_shift - whole
    if ((game.tick % 100) / 100.0) < frac then
      whole = whole + 1
    end
    shift_ticks = whole
  end

  for i = 1, total_slots do
    local stack = inv[i]
    if stack and stack.valid_for_read then
      occupied_slots = occupied_slots + 1
      local proto = stack.prototype
      local max_stack = proto.stack_size or 1
      fullness_sum = fullness_sum + math.min(1.0, stack.count / max_stack)

      if shift_ticks > 0 and stack.spoil_tick > 0 then
        local max_spoil_duration = proto.get_spoil_ticks(stack.quality)
        local max_allowed_tick = game.tick + max_spoil_duration
        local new_spoil_tick = stack.spoil_tick + shift_ticks
        if new_spoil_tick > max_allowed_tick then
          new_spoil_tick = max_allowed_tick
        end
        stack.spoil_tick = new_spoil_tick
      end
    end
  end

  return math.min(1.0, fullness_sum / total_slots), occupied_slots
end

--- Updates a single registered container entry.
--- @param entry table
--- @param current_tick integer
--- @return boolean
local function update_container_entry(entry, current_tick)
  local entity = entry.entity
  if not (entity and entity.valid) then
    return false
  end

  local dt = current_tick - (entry.last_tick or current_tick)
  if dt <= 0 then
    return true
  end
  entry.last_tick = current_tick

  local inv = entity.get_inventory(defines.inventory.chest)
    or entity.get_inventory(defines.inventory.hub_main)
    or entity.get_output_inventory()
  if not (inv and inv.valid) then
    return true
  end

  local in_space = cached_space_stasis and (entry.is_space or entry.is_hub or is_space_surface(entity.surface))
  entry.is_space = in_space

  if in_space and not entry.tier_name then
    entry.current_efficiency = 1.0
    entry.current_kw = 0
    entry.max_kw = 0
    local fill_ratio = process_inventory_spoilage(inv, dt, 1.0)
    entry.fill_ratio = fill_ratio
    return true
  end

  local cfg = TIER_CONFIG[entry.tier_name]
  if not cfg then
    return false
  end

  local p_ent = entry.power_entity
  if not (p_ent and p_ent.valid) then
    p_ent = entity.surface.create_entity({
      name = entry.tier_name .. "-power",
      position = entity.position,
      force = entity.force,
      quality = entity.quality,
      create_build_effect_smoke = false
    })
    if p_ent and p_ent.valid then
      p_ent.destructible = false
    end
    entry.power_entity = p_ent
  end

  local is_powered = false
  if p_ent and p_ent.valid then
    is_powered = (p_ent.energy > 1.0)
  end

  local effective_efficiency = 0.0
  if in_space then
    effective_efficiency = 1.0
  elseif is_powered then
    effective_efficiency = get_quality_efficiency(cfg.base_efficiency, entity)
  end
  entry.current_efficiency = effective_efficiency

  local fill_ratio, occupied_slots = process_inventory_spoilage(inv, dt, effective_efficiency)
  entry.fill_ratio = fill_ratio

  local q_mult = get_quality_power_multiplier(entity)
  local target_watts = (cfg.idle_watts + (cfg.max_watts - cfg.idle_watts) * fill_ratio) * q_mult
  entry.current_kw = is_powered and (target_watts / 1000.0) or 0.0
  entry.max_kw = (cfg.max_watts * q_mult) / 1000.0

  if p_ent and p_ent.valid then
    local usage_j_per_tick = target_watts / 60.0
    p_ent.power_usage = usage_j_per_tick
    p_ent.electric_buffer_size = math.max(usage_j_per_tick * 120.0, 1000.0)
  end

  local work_render = entry.work_render
  local vapor_render = entry.vapor_render

  if not is_powered then
    if work_render and work_render.valid and work_render.visible then
      work_render.visible = false
    end
    if vapor_render and vapor_render.valid and vapor_render.visible then
      vapor_render.visible = false
    end
    entry.last_vapor_stage = 0
  elseif occupied_slots == 0 or fill_ratio <= 0.0001 then
    if work_render and work_render.valid then
      work_render.visible = true
      work_render.animation_speed = cfg.idle_anim_speed
    end
    if vapor_render and vapor_render.valid and vapor_render.visible then
      vapor_render.visible = false
    end
    entry.last_vapor_stage = 0
  else
    if work_render and work_render.valid then
      work_render.visible = true
      work_render.animation_speed = cfg.work_anim_speed
    end

    local desired_stage = 1
    if fill_ratio > 0.70 then
      desired_stage = 3
    elseif fill_ratio >= 0.30 then
      desired_stage = 2
    end

    if vapor_render and vapor_render.valid then
      vapor_render.visible = true
      if entry.last_vapor_stage ~= desired_stage then
        vapor_render.animation = "cryo-cold-vapor-stage" .. desired_stage
        entry.last_vapor_stage = desired_stage
      end
    end
  end

  entry.last_powered = is_powered
  return true
end

--- Destroys the custom Cryo relative GUI frame for a player if it exists.
--- @param player LuaPlayer
local function destroy_inspector_gui(player)
  if not (player and player.valid) then
    return
  end
  local frame = player.gui.relative[GUI_FRAME_NAME]
  if frame and frame.valid then
    frame.destroy()
  end
end

--- Builds or updates the compact Cryo Chamber Control panel above an opened Cryo container.
--- Displays only Chamber Thermodynamic Stats + the Logistic Mode Drop-Down Selector.
--- @param player LuaPlayer
--- @param entry table
local function update_inspector_gui(player, entry)
  if not (player and player.valid and entry and entry.entity and entry.entity.valid) then
    destroy_inspector_gui(player)
    return
  end

  if entry.is_hub or not entry.tier_name then
    destroy_inspector_gui(player)
    return
  end

  local frame = player.gui.relative[GUI_FRAME_NAME]
  if not (frame and frame.valid) then
    frame = player.gui.relative.add({
      type = "frame",
      name = GUI_FRAME_NAME,
      caption = {"cryo-gui.panel-title"},
      direction = "vertical",
      anchor = {
        gui = defines.relative_gui_type.container_gui,
        position = defines.relative_gui_position.top
      }
    })
    frame.style.minimal_width = 450
    frame.style.maximal_width = 580
    frame.style.padding = 8
  end

  local inner = frame.inner_panel
  if not (inner and inner.valid) then
    frame.clear()
    inner = frame.add({
      type = "frame",
      name = "inner_panel",
      style = "inside_shallow_frame_with_padding",
      direction = "vertical"
    })
    inner.style.horizontally_stretchable = true

    -- Row 1: Thermodynamic stats
    local stats_flow = inner.add({
      type = "flow",
      name = "stats_flow",
      direction = "horizontal"
    })
    stats_flow.style.horizontally_stretchable = true
    stats_flow.style.horizontal_spacing = 14
    stats_flow.add({type = "label", name = "lbl_eff"}).style.font = "default-semibold"
    stats_flow.add({type = "label", name = "lbl_speed"}).style.font = "default-semibold"
    stats_flow.add({type = "label", name = "lbl_power"})

    inner.add({type = "line", direction = "horizontal"})

    -- Row 2: Logistic Mode Drop-Down Selector
    local mode_flow = inner.add({
      type = "flow",
      name = "mode_flow",
      direction = "horizontal"
    })
    mode_flow.style.vertical_align = "center"
    mode_flow.style.horizontal_spacing = 8
    mode_flow.style.top_margin = 2

    local mode_lbl = mode_flow.add({
      type = "label",
      caption = {"cryo-gui.logistic-mode-label"}
    })
    mode_lbl.style.font = "default-semibold"

    local items = {}
    for _, m in ipairs(LOGISTIC_MODE_LIST) do
      table.insert(items, m.caption)
    end
    local dd = mode_flow.add({
      type = "drop-down",
      name = MODE_DROPDOWN_NAME,
      items = items,
      selected_index = entry.mode_index or 1
    })
    dd.style.minimal_width = 270
  end

  local eff = entry.current_efficiency or 0.0
  local spoil_speed_pct = math.max(0.0, (1.0 - eff) * 100.0)
  local eff_pct = eff * 100.0
  local is_stasis = (eff >= 0.9999)

  local stats_flow = inner.stats_flow
  if stats_flow and stats_flow.valid then
    stats_flow.lbl_eff.caption = {"cryo-gui.efficiency-line", format_pct(eff_pct)}
    stats_flow.lbl_speed.caption = is_stasis
      and {"cryo-gui.spoil-speed-stasis"}
      or {"cryo-gui.spoil-speed-active", format_pct(spoil_speed_pct), format_pct(100.0 / math.max(0.01, spoil_speed_pct))}
    local kw_cur = string.format("%.1f", entry.current_kw or 0)
    local kw_max = string.format("%.0f", entry.max_kw or 0)
    local fill_pct = string.format("%.0f", (entry.fill_ratio or 0) * 100)
    stats_flow.lbl_power.caption = {"cryo-gui.power-line-short", kw_cur, kw_max, fill_pct}
  end

  local mode_flow = inner.mode_flow
  if mode_flow and mode_flow.valid and mode_flow[MODE_DROPDOWN_NAME] then
    local dd = mode_flow[MODE_DROPDOWN_NAME]
    local expected_idx = entry.mode_index or 1
    if dd.selected_index ~= expected_idx then
      dd.selected_index = expected_idx
    end
  end
end

--- Seamlessly swaps a Cryo container to a new logistic mode while preserving inventory,
--- exact `spoil_tick` on every stack, bar limit, circuit connections, and open GUI.
--- @param player LuaPlayer
--- @param entry table
--- @param new_mode_index integer
local function switch_container_logistic_mode(player, entry, new_mode_index)
  local old_ent = entry and entry.entity
  if not (old_ent and old_ent.valid and entry.tier_name) then
    return
  end
  local mode_def = LOGISTIC_MODE_LIST[new_mode_index]
  if not mode_def or entry.mode_index == new_mode_index then
    return
  end

  local new_name = entry.tier_name .. mode_def.suffix
  if old_ent.name == new_name then
    entry.mode_index = new_mode_index
    return
  end

  local surface = old_ent.surface
  local pos = old_ent.position
  local force = old_ent.force
  local quality = old_ent.quality
  local health = old_ent.health
  local old_unit = old_ent.unit_number

  local old_inv = old_ent.get_inventory(defines.inventory.chest)
  local temp_inv = nil
  local bar_limit = nil
  if old_inv and old_inv.valid then
    temp_inv = game.create_inventory(#old_inv)
    for i = 1, #old_inv do
      if old_inv[i].valid_for_read then
        temp_inv[i].transfer_stack(old_inv[i])
      end
    end
    if old_inv.supports_bar() then
      bar_limit = old_inv.get_bar()
    end
  end

  local old_trash = old_ent.get_inventory(defines.inventory.logistic_container_trash)
  local temp_trash = nil
  if old_trash and old_trash.valid and #old_trash > 0 then
    temp_trash = game.create_inventory(#old_trash)
    for i = 1, #old_trash do
      if old_trash[i].valid_for_read then
        temp_trash[i].transfer_stack(old_trash[i])
      end
    end
  end

  local wire_backups = {}
  if old_ent.get_wire_connectors then
    local connectors = old_ent.get_wire_connectors(false)
    if connectors then
      for conn_id, connector in pairs(connectors) do
        for _, connection in ipairs(connector.connections) do
          if connection.target and connection.target.valid and connection.target.owner and connection.target.owner ~= old_ent then
            table.insert(wire_backups, {
              source_id = conn_id,
              target_connector = connection.target
            })
          end
        end
      end
    end
  end

  unregister_by_unit_number(old_unit, true)
  old_ent.destroy()

  local new_ent = surface.create_entity({
    name = new_name,
    position = pos,
    force = force,
    quality = quality,
    create_build_effect_smoke = false
  })

  if not (new_ent and new_ent.valid) then
    if temp_inv then temp_inv.destroy() end
    if temp_trash then temp_trash.destroy() end
    return
  end

  new_ent.health = health

  local new_inv = new_ent.get_inventory(defines.inventory.chest)
  if temp_inv and new_inv and new_inv.valid then
    local limit = math.min(#temp_inv, #new_inv)
    for i = 1, limit do
      if temp_inv[i].valid_for_read then
        new_inv[i].transfer_stack(temp_inv[i])
      end
    end
    if bar_limit and new_inv.supports_bar() then
      new_inv.set_bar(bar_limit)
    end
  end
  if temp_inv then
    temp_inv.destroy()
  end

  if temp_trash then
    local new_trash = new_ent.get_inventory(defines.inventory.logistic_container_trash)
    for i = 1, #temp_trash do
      local st = temp_trash[i]
      if st.valid_for_read then
        if new_trash and new_trash.valid and i <= #new_trash then
          new_trash[i].transfer_stack(st)
        elseif new_inv and new_inv.valid then
          local inserted = new_inv.insert(st)
          if inserted < st.count then
            st.count = st.count - inserted
            surface.spill_item_stack({position = pos, stack = st, enable_looted = true, force = force})
          end
        end
      end
    end
    temp_trash.destroy()
  end

  if new_ent.get_wire_connector then
    for _, wb in ipairs(wire_backups) do
      local src_conn = new_ent.get_wire_connector(wb.source_id, true)
      if src_conn and wb.target_connector and wb.target_connector.valid then
        src_conn.connect_to(wb.target_connector, false)
      end
    end
  end

  register_container(new_ent)
  local new_idx = storage.by_unit[new_ent.unit_number]
  if new_idx and storage.containers[new_idx] then
    update_container_entry(storage.containers[new_idx], game.tick)
    if player and player.valid then
      player.opened = new_ent
      update_inspector_gui(player, storage.containers[new_idx])
    end
  end
end

--- Scans existing surfaces and migrates all existing Cryo chests, renders, and open GUIs in place.
local function migrate_and_register_all()
  init_storage()
  refresh_runtime_settings()
  storage.inspected_item = nil

  for _, player in pairs(game.players) do
    destroy_inspector_gui(player)
  end

  if storage.containers then
    for i = #storage.containers, 1, -1 do
      local entry = storage.containers[i]
      if not (entry and entry.entity and entry.entity.valid) then
        remove_container_at(i)
      else
        local tinfo = ENTITY_TO_TIER[entry.entity.name]
        if tinfo then
          entry.tier_name = tinfo.base_name
          entry.mode_index = tinfo.mode_index
          rebuild_entry_renders(entry)
        end
      end
    end
  end

  local names_to_find = {"space-platform-hub"}
  for k, _ in pairs(ENTITY_TO_TIER) do
    table.insert(names_to_find, k)
  end

  for _, surface in pairs(game.surfaces) do
    local entities = surface.find_entities_filtered({name = names_to_find})
    for _, ent in pairs(entities) do
      register_container(ent)
    end
    if is_space_surface(surface) then
      local space_chests = surface.find_entities_filtered({
        type = {"container", "logistic-container", "cargo-bay"}
      })
      for _, ent in pairs(space_chests) do
        register_container(ent)
      end
    end
  end

  storage.schema_version = MOD_SCHEMA_VERSION
end

-- ============================================================================
-- Lifecycle & Build/Destroy Event Handlers
-- ============================================================================
script.on_init(function()
  migrate_and_register_all()
end)

script.on_configuration_changed(function()
  migrate_and_register_all()
end)

local function on_entity_created(event)
  local entity = event.created_entity or event.entity or event.destination
  if entity and entity.valid then
    register_container(entity)
  end
end

local function on_entity_removed(event)
  local entity = event.entity
  if entity and entity.valid and entity.unit_number then
    unregister_by_unit_number(entity.unit_number)
  end
end

local build_events = {
  defines.events.on_built_entity,
  defines.events.on_robot_built_entity,
  defines.events.on_space_platform_built_entity,
  defines.events.script_raised_built,
  defines.events.script_raised_revive,
  defines.events.on_entity_cloned
}

for _, ev in ipairs(build_events) do
  if ev then
    script.on_event(ev, on_entity_created)
  end
end

local remove_events = {
  defines.events.on_player_mined_entity,
  defines.events.on_robot_mined_entity,
  defines.events.on_space_platform_mined_entity,
  defines.events.on_entity_died,
  defines.events.script_raised_destroy
}

for _, ev in ipairs(remove_events) do
  if ev then
    script.on_event(ev, on_entity_removed)
  end
end

-- ============================================================================
-- GUI Open / Close / Dropdown Mode Switch Events
-- ============================================================================
script.on_event(defines.events.on_gui_opened, function(event)
  local player = game.get_player(event.player_index)
  if not (player and player.valid) then
    return
  end
  local entity = event.entity
  if entity and entity.valid and entity.unit_number then
    register_container(entity)
    local idx = storage.by_unit[entity.unit_number]
    if idx then
      local entry = storage.containers[idx]
      if entry and entry.tier_name and not entry.is_hub then
        update_container_entry(entry, game.tick)
        update_inspector_gui(player, entry)
        return
      end
    end
  end
  destroy_inspector_gui(player)
end)

script.on_event(defines.events.on_gui_closed, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    destroy_inspector_gui(player)
  end
end)

script.on_event(defines.events.on_gui_selection_state_changed, function(event)
  local element = event.element
  if not (element and element.valid and element.name == MODE_DROPDOWN_NAME) then
    return
  end
  local player = game.get_player(event.player_index)
  if not (player and player.valid and player.opened and player.opened.valid and player.opened_gui_type == defines.gui_type.entity) then
    return
  end
  local idx = storage.by_unit and storage.by_unit[player.opened.unit_number]
  if idx and storage.containers[idx] then
    switch_container_logistic_mode(player, storage.containers[idx], element.selected_index)
  end
end)

-- ============================================================================
-- Main Tick Loop
-- ============================================================================
script.on_event(defines.events.on_tick, function(event)
  if not storage.schema_version or storage.schema_version ~= MOD_SCHEMA_VERSION then
    migrate_and_register_all()
  end

  local list = storage.containers
  if not list then
    return
  end

  local tick = event.tick

  for _, player in pairs(game.connected_players) do
    local opened = player.opened
    if opened and opened.valid and player.opened_gui_type == defines.gui_type.entity and opened.unit_number then
      local idx = storage.by_unit[opened.unit_number]
      if idx and list[idx] then
        update_container_entry(list[idx], tick)
        if (tick % GUI_REFRESH_INTERVAL) == 0 then
          update_inspector_gui(player, list[idx])
        end
      end
    end

    if cached_space_stasis and (tick % 15) == 0 and is_space_surface(player.surface) then
      local main_inv = player.get_main_inventory()
      if main_inv and main_inv.valid then
        process_inventory_spoilage(main_inv, 15, 1.0)
      end
      local trash_inv = player.get_inventory(defines.inventory.character_trash)
      if trash_inv and trash_inv.valid then
        process_inventory_spoilage(trash_inv, 15, 1.0)
      end
    end
  end

  local total = #list
  if total == 0 then
    return
  end

  -- Bounded round-robin scheduler: processes at most `cached_max_units_per_tick` containers per tick,
  -- while avoiding redundant updates on small bases by targeting ~15 ticks (0.25s) per full cycle.
  local budget = math.min(cached_max_units_per_tick, math.max(1, math.ceil(total / MIN_BG_INTERVAL)))
  local cursor = storage.bg_cursor or 1
  if cursor > total then
    cursor = 1
  end

  local processed = 0
  while processed < budget and total > 0 do
    if cursor > total then
      cursor = 1
    end
    local entry = list[cursor]
    if entry then
      local ok = update_container_entry(entry, tick)
      if not ok then
        remove_container_at(cursor)
        total = #list
      else
        cursor = cursor + 1
      end
    else
      cursor = cursor + 1
    end
    processed = processed + 1
  end
  storage.bg_cursor = cursor
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(event)
  refresh_runtime_settings()
end)

script.on_load(function()
  refresh_runtime_settings()
end)
