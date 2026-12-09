@echo off
rem The soundscape playtest (#18): Float played headless on the game clock,
rem every sound event switched on in turn, and checked against what the
rem mixer started. No window, no sound card, no GPU. Exit 1 on a failure.
rem   playtest.bat              -> the main scene
rem   playtest.bat --json       -> extra flags pass through to flint playtest
cd /d "%~dp0"
engine\target\release\flint.exe playtest scenes\float.scene.toml --strict ^
  --test-script playtests\soundscape.rhai --timeout 170 %*
