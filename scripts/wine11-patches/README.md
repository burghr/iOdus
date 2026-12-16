# Wine 11 patches

`scripts/build-wine-runtime.sh` applies these patches to the Wine source of
CrossOver 26.3, in name order. A patch that is already in the tree is skipped.

| Patch | Source | Why |
|---|---|---|
| `apisetschema-debug-minidump.patch` | iOdus | DIRT 5 imports `api-ms-win-core-debug-minidump-l1-1-0`, which the schema did not define. |
| `winebus-input-gate.patch` | iOdus | The controller driver stops the game input while the iOdus overlay is open. |
| `builtin-by-file-name.patch` | iOdus | A builtin listed in `WINE_BUILTIN_BY_FILE_NAME` is found by its file name, not its export name. The D3DMetal 4 runtime renames Apple's `d3d12.dll` to `d3d12_d3dmetal.dll` (no change to its content) so that the `d3d12.dll` layer can take its name. |
| `winemac-wgl-no-error.patch` | iOdus | The Mac driver accepts `WGL_CONTEXT_OPENGL_NO_ERROR_ARB`, which win32u lists; Grim Fandango Remastered asks for it (issue #4). |
| `winemac-cursor-clip-each-frame.patch` | iOdus | Fallout 76 clips the cursor to the middle of the screen and unclips it in each frame. The Mac driver held back the mouse events for each change, so the mouse lagged and then stopped at the edge of the screen. The clip now stays on while the game asks for it again and again. |
| `highball-0017-kernelbase-getintegrateddisplaysize-stub.patch` | [Highball engine](https://github.com/gauthierpiarrette/highball-engine) 0017, a backport of upstream Wine c68ed23672 (Paul Gofman) | Forza Horizon 6 calls `GetIntegratedDisplaySize`. |
| `highball-0018-macos-commit-charge-is-the-footprint.patch` | Highball engine 0018 | Wine reported address space as memory in use; Forza Horizon 6 warned about low memory. |
| `highball-0019-advapi32-credenumerate-empty-keychain-is-not-an-error.patch` | [Highball engine 0019](https://github.com/gauthierpiarrette/highball-engine/blob/main/patches/0019-advapi32-credenumerate-empty-keychain-is-not-an-error.patch) | `CredEnumerateW` must preserve matching registry credentials when the macOS Keychain has no match. Minecraft Dungeons otherwise stalls after Microsoft sign-in. |
| `highball-0029-concrt140-msvcp90-concurrent-vector-from-upstream.patch` | Highball engine 0029, a backport of upstream Wine de43f5434fe and d5c7ea9089e (Piotr Caban) | Forza Horizon 6 crashed in its first minute in `concrt140`. |
| `highball-0034-ntdll-dualstack-ipv4-options.patch` | [Highball engine 0034](https://github.com/gauthierpiarrette/highball-engine/pull/40) (prsloan) | macOS refuses IPv4 options on an IPv6 socket. Forza Horizon 6 sets two of them on its game socket, closed the socket, and showed "unable to join session". |
| `highball-0035-ws2_32-sio-udp-netreset-from-upstream.patch` | Highball engine 0035, a backport of upstream Wine 19d5fbd382 (Mikhail Zhadanov) | Wine refused `SIO_UDP_NETRESET`, which Forza Horizon 6 sets on the same socket. |
| `fh6onmac-0022-mmdevapi-spatial-static-object-order.patch` | [FH6-on-Mac](https://github.com/EDM115/FH6-on-Mac) 0022 | The static objects of a spatial audio stream (7.1, 7.1.4) were given their channels in the wrong order, so side and back channels were swapped. |
| `fh6onmac-0023-winecoreaudio-spatial-mixer-for-surround-beds.patch` | FH6-on-Mac 0023 | Core Audio plays only front left and right of a surround stream on a stereo device; Forza Horizon 6 lost its engine sound and dialogue. A surround stream on a device with fewer channels now goes through `AUSpatialMixer`. `HB_SPATIAL=0` turns it off. |
| `winhttp-xcurl-options.patch` | Upstream Wine [22aedfab35](https://gitlab.winehq.org/wine/wine/-/commit/22aedfab35d1f4ef0e9bbaf2418d8ae0eeb787d3) and [cefdd9ebe6](https://gitlab.winehq.org/wine/wine/-/commit/cefdd9ebe60188f3f021d9eb85b0fe7df01ad13a), with decompression input checks from later Wine | XCurl abandons requests when WinHTTP rejects decompression or IPv6 fast fallback. Subnautica 2 Game Preview failed to sign in to Sonar and could not create a friend code. |
| `winegstreamer-padded-video-rows.patch` | iOdus | The video decoder of macOS adds padding to the rows of a frame, and Wine ignored it: a video that is 1916 pixels wide was skewed (Hollow Knight: Silksong). |
| `gameinput-v3-on-xinput.patch` | iOdus | Wine has only a stub for GameInput. The Witcher 3 then used its own XInput code and crashed at the start. The patch adds the version 3 API for gamepads, on top of XInput. |

The Highball patches are unchanged copies. Like Wine, they are under the
GNU LGPL 2.1 or later (the Highball engine repository is LGPL-2.1). Thanks to
the Highball project for finding and documenting these fixes.

The FH6-on-Mac patches are unchanged copies, published under the MIT licence
(the FH6-on-Mac repository); they change LGPL Wine code. Thanks to EDM115 for
finding the surround audio problem.

The local regression probe in `scripts/wine11-tests/credenumerate.c` writes a
uniquely named dummy credential, verifies direct and filtered reads, deletes it,
and checks that a missing credential still returns `ERROR_NOT_FOUND`. It makes
no network requests and prints no credential contents. Compile it with
`x86_64-w64-mingw32-gcc -Wall -Wextra -Werror -o credenumerate.exe scripts/wine11-tests/credenumerate.c -ladvapi32`
and run it with the Wine runtime being tested in a disposable `WINEPREFIX`.
Before patch 0019, the filtered read fails with error 1168 even though its count
is 1; after the patch it succeeds, while the missing-credential check still
returns error 1168 and count 0.

The local regression probe `scripts/wine11-tests/winhttp-options.c` checks both
XCurl options and rejects malformed input. It creates WinHTTP handles without
sending requests. Build it with MinGW and run it in a disposable `WINEPREFIX`.
