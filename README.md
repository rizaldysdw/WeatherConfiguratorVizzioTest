# Weather Configurator

A real-time weather and time-of-day configurator built in Unreal Engine 5.3. An on-screen UMG panel lets the user switch between weather patterns and scrub the time of day, with smooth interpolated transitions rather than instant cuts.

---

## 1. Engine Version & Setup

**Unreal Engine 5.3.2** (any `5.3.x` release from the Epic Games Launcher will work).

### Running the project

1. Unzip the project folder.
2. Double-click `WeatherConfigurator.uproject`.
3. Press **Play** (Alt+P).

That's it — no additional setup required.

`Lvl_Demo` is configured as both the editor startup map and the default game map, so it opens automatically when the project loads. If for any reason a different map opens, browse to `Content/WeatherConfigurator/Maps/Lvl_Demo` and open it manually.

### If you clone this from Git instead of using the zip

This repository stores all binary assets (`.uasset`, `.umap`, `.png`, `.fbx`) in **Git LFS**. You must have [Git LFS](https://git-lfs.com/) installed *before* cloning:

```bash
git lfs install
git clone https://github.com/rizaldysdw/WeatherConfiguratorVizzioTest.git
```

Without LFS, every asset arrives as a ~130 byte text pointer instead of real content, and the project will open with an empty Content Browser.

If that has already happened it is fully recoverable, and no data is lost — the pointers are just addresses. Run the bundled repair tool from the repository root:

```
Fix-UnrealLfsAssets.cmd
```

It detects stubbed assets, restores them from the local LFS cache, fetches anything missing from the remote, and verifies the result. Run it any time as a read-only health check; it only modifies files when something is actually broken. The manual equivalent is `git lfs install` followed by `git lfs pull`.

The supplied zip contains the real files, so this step only applies to cloning.

### About the Sky Creator plugin

The project uses the **Sky Creator** plugin (v1.41.3) for the underlying sky, atmosphere and weather VFX. It is bundled inside `Plugins/SkyCreatorPlugin/` and ships with **precompiled Win64 binaries**, so:

- You do **not** need Visual Studio or any C++ toolchain.
- You do **not** need to own or install the plugin from the Marketplace.
- The compiled modules target compatible engine version `5.3.0-27405482`, which is shared by all UE 5.3 hotfix releases.

If Unreal ever prompts to rebuild missing modules, it means the engine version is not 5.3 — check the version before doing anything else.

---

## 2. Architecture

The guiding idea is that **the UI never talks to the sky directly**. It sends intent through a Blueprint interface, and a single owner of the weather state decides what happens. Adding a new weather type is a data change, not a graph change.

```
WBP_WeatherAuthoring  ──(BI_WeatherAuthoring)──>  BP_PC_WeatherConfigurator  ──>  SkyCreator actor
        │                                                    │
        └──────────────(BI_SaveGame)──> BP_GI_WeatherConfigurator ──> BP_SG_WeatherConfigurator
```

### Where things live

All project assets are under `Content/WeatherConfigurator/`:

| Path | Contents |
| --- | --- |
| `Core/GameFramework/` | Game mode, game instance, player controller, HUD, character |
| `Core/Widgets/` | Main authoring panel + reusable components |
| `Core/Data/` | Weather data assets (the extension point) |
| `Core/Interface/` | Blueprint interfaces |
| `Core/SaveGame/` | Save game object |
| `Maps/` | `Lvl_Demo` |
| `Textures/Weather/` | Weather icons |

### The weather manager — `BP_PC_WeatherConfigurator`

The player controller acts as the weather manager. It holds the reference to the `SkyCreator` actor in the level and is the single place that mutates weather state. It implements `BI_WeatherAuthoring`:

- `SetWeather` — blends to a new preset
- `SetTimeOfDay` — drives the sun/moon position
- `GetCurrentPreset` — reports current state back to the UI and save system

Transitions are handled by `LerpWeatherPresets`, which drives a **timeline** to interpolate an alpha between `WeatherPresetA` (the outgoing preset) and `WeatherPresetB` (the incoming one). This is what prevents the hard popping you'd get from assigning a preset directly.

The game mode is assigned via **World Settings → GameMode Override** on `Lvl_Demo`, which wires up the controller, HUD and default pawn.

### The UI — `WBP_WeatherAuthoring`

Created by `BP_HUD_WeatherConfigurator` on begin play. It is composed of two reusable components:

- **`WBP_WeatherButton`** — one per weather type, showing an icon and label, with visual feedback for the active selection.
- **`WBP_TimeOfDaySlider`** — a normalised slider driving time of day.

The panel builds its button grid at runtime by iterating `WeatherDataAssetList`, so the UI layout is generated from data rather than hand-placed.

### Adding a new weather type

This is the part I most wanted to get right for extensibility. To add a weather type:

1. Create a new `BP_WeatherDataAsset` instance in `Core/Data/` (e.g. `DA_Weather_Hail`).
2. Set its three fields: **Icon**, **Name**, and **Preset** (a Sky Creator weather preset).
3. Add it to the `WeatherDataAssetList` on the authoring widget.

No Blueprint graph is modified, and no new button widget is authored. The existing six presets — Clear, Cloudy, Fog, Rain, Snow and Storm — are all defined this way.

### Save / load

`BP_GI_WeatherConfigurator` (the game instance) owns persistence, so state survives across level loads. On startup it loads the save slot if one exists, or creates a fresh one if not. `BP_SG_WeatherConfigurator` stores the last used **weather preset** and **time of day**, which are restored automatically on the next run.

---

## 3. Features Implemented

**Core**

- Real-time weather switching from the UI, with lighting, clouds, fog and precipitation all responding.
- Time-of-day slider driving a full day/night cycle.
- Timeline-based interpolation between presets — no popping.
- All controls are functional; there are no placeholder buttons.

**Bonus**

- Time-of-day control (day/night).
- Save/load of the last used settings.
- UI feedback — weather icons and active-selection highlighting on the buttons.

---

## 4. Known Limitations & What I'd Improve

**C++ base classes.** The prototype is Blueprint-only. Given more time I'd move the foundational classes — the weather manager, game instance, save game object and the data asset — into C++, leaving Blueprints as thin, designer-facing subclasses. That would give stronger typing, easier diffing and code review, and a cleaner place to unit-test the blend logic.

**Decoupling via GameplayMessageRouter.** Right now the UI reaches the weather manager through a Blueprint interface on the player controller, which means the widget needs a valid controller reference. I'd replace this with the **GameplayMessageRouter** plugin (the Lyra-style message subsystem), so the UI broadcasts a "weather change requested" message and any interested system subscribes. That removes the hard dependency between the widget and the controller entirely, and makes it trivial to add further listeners — analytics, audio, ambience — without touching the UI.

**Per-parameter controls.** Weather is currently selected at preset granularity. Exposing individual sliders for rain amount, wind speed and cloud coverage — grouped under clear "Rain", "Clouds" and "Lighting" headings — would give finer authoring control, and Sky Creator already exposes these parameters.

**Save behaviour.** Persistence is deliberately simple: a single slot, written on change. Multiple named slots or user profiles, and debouncing writes so a slider drag doesn't trigger repeated disk writes, would be the next steps.

**Live weather data.** Not implemented. Driving the scene from a live weather API by mapping a reported condition onto the nearest preset would be a natural extension of the existing data-asset structure.

**Weather manager placement.** Putting the manager on the player controller is convenient for a single-player prototype, but a dedicated `WorldSubsystem` or a level-placed manager actor would be the more correct home for world state, particularly if this ever needed to be multiplayer-aware.
