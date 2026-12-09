--- @module settings
--- Defines runtime-global configuration settings for the Cryo Logistics mod.

data:extend({
  {
    type = "int-setting",
    name = "cryo-logistics-max-units-per-tick",
    setting_type = "runtime-global",
    default_value = 30,
    minimum_value = 1,
    maximum_value = 500,
    order = "a[performance]-a[max-units-per-tick]"
  },
  {
    type = "bool-setting",
    name = "cryo-logistics-space-platform-stasis",
    setting_type = "runtime-global",
    default_value = true,
    order = "b[gameplay]-a[space-platform-stasis]"
  }
})
