@echo off
cd /d "%~dp0engine"
rem The engine's flint-player and flint, built with the packages flint.toml
rem lists and nothing else (Flint #1335); flint finds flint.toml above engine\.
rem Before the first build there is no flint that knows `build` (none at all,
rem or one from an older engine), so cargo makes one with no package and only
rem the build options (sound, gamepad, dialogs; `audio` is the audio PACKAGE
rem since Flint #1619, not a device option). It exists only to run `build`,
rem which then makes the pair again with flint.toml's packages.
rem Both run here in engine\, whose .cargo\config.toml cargo reads only from
rem here: from the game's root every crate would build a second time.
target\release\flint.exe build --help >nul 2>&1
if errorlevel 1 (
    cargo run --release -p flint-cli --no-default-features --features sound,gamepad,dialogs -- build --release
) else (
    target\release\flint.exe build --release
)
if errorlevel 1 (
    echo Build failed!
    exit /b 1
)
echo Build successful: engine\target\release\flint-player.exe / flint.exe
