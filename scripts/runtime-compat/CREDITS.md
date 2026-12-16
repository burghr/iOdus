# Code from other projects in this folder

| Files | Source | License |
|---|---|---|
| `nexus-playfab-save-folder.c`, `nexus-playfab-save-folder.def`, `nexus-playfab-session.c`, `nexus-playfab-session.h` | [Xodus Nexus](https://github.com/domsvoboda/xodus-nexus), `scripts/runtime-compat` (`playfab-save-folder.*`, `playfab-session.*`). Unchanged, except the name of the included header. | MIT, see `scripts/nexus-runtime-patches/LICENSE-nexus-MIT.txt` |
| `highball-d3d12-shim.c`, `highball-d3d12-shim.def` | [Highball](https://github.com/gauthierpiarrette/highball), `spike/tsshim`. Changed: the export name in the `.def` file (`d3d12_iodus.dll`), and the SV_ShadingRate and dual-source blend fixes (`fix_shadingrate`, `fix_unused_blend`, `fix_dual_source`) from MacGameFix's `fixes/fh6-d3d12/d3d12.c`, and the exception chain install at load. | GPL-3.0, the same as iOdus |
| `dxil_shadingrate.c`, `dxil_shadingrate.h` | [MacGameFix](https://github.com/MathiasKowoll/MacGameFix), `fixes/fh6-d3d12`. Unchanged. | GPL-3.0, the same as iOdus |
| `exception_chain.h`, `exception_chain/` | [MacGameFix](https://github.com/MathiasKowoll/MacGameFix), `fixes/fh6-d3d12`. `exception_chain/` unchanged except the game build guard, which adds the Game Pass edition of build 498592 to MacGameFix's tested builds and lets `WINE_SOFTWARE_EXCEPTION_CHAIN=1` opt in other builds of `forzahorizon6.exe`; in `exception_chain.h` the hook is rewritten for CrossOver 26.3's `ntdll.dll` (found by its code, not by fixed addresses). | GPL-3.0-or-later |
| `wineloader/main.c`, `wineloader/wine_info.plist` | [Highball](https://github.com/gauthierpiarrette/highball), `spike/wineloader`: Wine 11.18's `loader/main.c` with Highball's changes for arm64 macOS (the `__PAGEZERO` range as Wine's low memory, and `ntdll.so` found along the links of the start path). Unchanged. `build-app.sh` builds it as the signed Wine loader (`Contents/Helpers/WineLoader.app`) for the native arm64 runtimes. | LGPL-2.1-or-later, see `licenses/LGPL-2.1.txt` |

The Gaming Services version that iOdus writes at a game start
(`GameRuntime.applyGamingServicesVersion`) follows Xodus Nexus,
`scripts/runtime-compat/gaming-services-version.c` (MIT).

The causes that `ffx-loader-guard.c` corrects (The Witcher 3) were found by the authors of
[witcher3-crossover-fix](https://github.com/tholtman1-del/witcher3-crossover-fix) and
[witcher3-501-crossover-fix](https://github.com/Dellety/witcher3-501-crossover-fix) (MIT).
The code is written for iOdus.

`iodus-wine-launch` does on macOS what the Xodus Nexus `wine-launcher.c` does
on Linux for the PlayFab save proxy. It is written for iOdus.

Thanks to the Xodus Nexus, Highball and MacGameFix projects, and to MACxus, whose notes on
Forza Horizon 6 on Apple Silicon showed the order of the problems.
