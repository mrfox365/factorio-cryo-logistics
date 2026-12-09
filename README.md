# Cryo Logistics: Refrigerated & Cryostasis Storage

A **Factorio 2.1 (Space Age)** refrigeration and cryostasis storage mod for managing perishable items across Nauvis, Gleba, Vulcanus, Aquilo, and space platforms. Adds three tiers of active thermodynamic logistic containers with runtime-switchable logistic modes, load-based power scaling, quality bonuses, and animated cooling visuals.

- **Factorio Version:** 2.1 (Space Age + Quality required)
- **Mod Portal:** [Cryo Logistics on mods.factorio.com](https://mods.factorio.com/mod/cryo-logistics)
- **Localizations:** English, Ukrainian (`uk`), Russian (`ru`)
- **License:** MIT

## Features

### Storage Tiers

| Building | Size | Base Slots | Base Spoil Speed (Shelf Life) | Preservation Efficiency | Power Draw (Idle → Full Load) | Health |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Refrigerated Chest** | 2×2 | 32 | **40%** *(2.5×)* | 60% | 30 – 150 kW | 350 |
| **Isothermal Freezer** | 2×2 | 40 | **10%** *(10×)* | 90% | 16 – 80 kW | 500 |
| **Cryostasis Chamber** | 3×3 | 80 | **0%** *(Full Stasis)* | 100% | 90 – 450 kW | 800 |

### Mechanics
- **5 Switchable Logistic Modes:** Switch any placed unit on the fly via an in-GUI dropdown between **Buffer**, **Requester**, **Storage**, **Passive Provider**, and **Active Provider** while keeping items, filters, and circuit connections intact.
- **Dynamic Load-Based Power:** Each unit scales power consumption smoothly from **20% idle** to **100% full load** based on current fill level.
- **Quality Scaling:** Higher quality increases inventory slots, reduces power consumption (down to **1/6** at Legendary), and divides remaining spoil speed by `1 + 0.3 × quality_level` (up to **2.5×** longer preservation at Legendary).
- **Space Platform Vacuum Stasis:** Optional toggle (enabled by default) that grants full stasis to refrigerated storage on space platforms.
- **Animated Cooling Visuals:** 24-frame operating animations and 3-stage cold vapor effects based on storage fill level.

## Mod Settings (Runtime-Global)
- `cryo-logistics-max-units-per-tick` *(default: `30`, range `1–500`)* — Controls how many cooling units are processed per tick to balance precision and megabase UPS.
- `cryo-logistics-space-platform-stasis` *(default: `true`)* — Enables full vacuum stasis on space platforms.

## Installation

Install directly from the in-game Mod Manager / [Factorio Mod Portal](https://mods.factorio.com/mod/cryo-logistics), or download the latest `.zip` from [GitHub Releases](../../releases) and place it in your Factorio `mods` folder.

## License

Released under the [MIT License](LICENSE).
