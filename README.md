# STRIKE FORCE - MOBILE OPS  (Godot 4.3, GDScript)

Mobile 3D FPS. Everything (models, textures, sounds, music) is generated in code - no external assets.

## Open / run
1. Install Godot 4.3 (standard build). 2. Project > Import > select `project.godot`. 3. Press F5.
Desktop testing: WASD move, mouse look (click to capture), LMB fire, RMB aim, R reload, Q swap, C crouch, Space jump, Shift sprint, Esc pause.

## Build the APK
Needs: Godot 4.3 + export templates, JDK 17, Android SDK (platform-tools, build-tools 34, platforms;android-34).
Command line:  `GODOT=/path/to/godot ANDROID_SDK=/path/to/sdk ./tools/setup_android_and_build.sh`  -> `build/StrikeForce.apk`
Editor: Editor Settings > Export > Android (set SDK, JDK, debug keystore) > Project > Export > Android > Export Project.
Install: `adb install -r build/StrikeForce.apk` (USB debugging on), or copy the APK to the phone and open it.
Preset: `export_presets.cfg` (arm64-v8a, landscape, GL Compatibility, package com.strikeforce.mobileops).

## Touch controls
Left: floating stick (push to the top ring = sprint), optional left FIRE. Right: drag to look, FIRE, ADS (toggle), RELOAD, JUMP, CROUCH (toggle), SWAP, II pause.
Pause > EDIT BUTTON LAYOUT to drag buttons; Settings for sensitivity, button size/opacity.

## Layout
scripts/autoload (GameState: save/settings/progress, AudioManager) | player | weapons | enemies | maps | modes | ui | fx | data (WeaponDB, MissionDB) | tests
Add a weapon: one entry in `scripts/data/weapon_db.gd`. Add a mission: one entry in `mission_db.gd`. New map: extend `BaseMap` (see `urban_map.gd`).

## Tests (run with Godot)
`godot --headless --path . res://tests/smoke_test.tscn -- mode=campaign|survival|tdm`, `res://tests/save_test.tscn`.
Touch test needs a display: `xvfb-run godot --path . --rendering-driver opengl3 res://tests/smoke_test.tscn -- mode=touch`.

## Status
Done and tested: Urban Warfare map, 9 weapons, enemy AI, Campaign (6 missions), Team Deathmatch (vs AI), Survival, menus/HUD/minimap, progression + saves, procedural audio.
Not built yet: Desert Outpost, Forest Operations, Industrial Zone maps; real online multiplayer; hit-tested on a physical phone.
