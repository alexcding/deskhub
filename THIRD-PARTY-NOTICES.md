# Third-party notices

DeskHub is an independent, unofficial utility. It is not affiliated with, endorsed by, or
supported by Apple, BenQ, ADAM Audio or any other hardware maker. Product names are trademarks
of their respective owners.

## iScreenBar-StudioDisplay-Sync

The light bar code (`Sources/DeskHub/Services/LightBar/`, the light bar view models) and the
Philips Hue sync (`Sources/DeskHub/Services/HueSync.swift`) are adapted from [iScreenBar-StudioDisplay-Sync](https://github.com/rogerbush007-a11y/iScreenBar-StudioDisplay-Sync).

```
MIT License

Copyright (c) 2026 rogerbush007-a11y

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Blue Bloom

The classic Bluetooth channels, remote control and hands-free code (`Sources/ClassicBluetooth/`)
are from [Blue Bloom](https://github.com/jonathanlu98/bluebloom), and the way DeskHub takes
headphones over from macOS (`Sources/DeskHub/Services/Headphones/HeadphoneLink.swift`) follows its method. So do the settings
and packet formats of the LDAC, aptX, AAC and SBC streams in the same folder.

```
MIT License

Copyright (c) 2026 Blue Bloom contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## open-l2hc-v2

The L2HC encoder (`Sources/L2HCEncoder/`) began as a C port of
[open-l2hc-v2](https://github.com/JngVedere/open-l2hc-v2), an independent implementation, used
under its MIT License; how it divides the bits is DeskHub's own. DeskHub is not affiliated with Huawei; L2HC may be covered by patents,
which this licence does not grant rights to.

```
MIT License

Copyright (c) 2026 JngVedere

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

[WinClip](https://github.com/hyphy-void/WinClip) (MIT License) showed the order of the messages
Huawei headphones expect before they answer for L2HC. No code was copied from it.

## libldac

The LDAC encoder (`Sources/LDACEncoder/`) is Sony's, from the
[Android Open Source Project](https://android.googlesource.com/platform/external/libldac) (commit eeee1a3), unmodified.
Copyright (C) 2003 - 2017 Sony Corporation. Licensed under the Apache License, Version 2.0; see
[LICENSE](Sources/LDACEncoder/LICENSE) and [NOTICE](Sources/LDACEncoder/NOTICE). LDAC is a
trademark of Sony Corporation.

## Android's SBC encoder

The SBC encoder (`Sources/SBCEncoder/`) is from the Bluetooth stack of the Android Open Source
Project (commit 745ee92), unmodified. Copyright (C) 1999-2012 Broadcom Corporation. Licensed under the Apache License,
Version 2.0; see [NOTICE](Sources/SBCEncoder/NOTICE).

## libfreeaptx

The aptX and aptX HD encoder (`Sources/AptXEncoder/`) is
[libfreeaptx](https://github.com/regularhunter/libfreeaptx) (commit 476e2d5), unmodified. Copyright (C) 2017 Aurelien
Jacobs, 2018-2020 Pali Rohár, 2025 Hunter Wardlaw. Licensed under the GNU Lesser General Public
License, version 2.1 or later; see [COPYING](Sources/AptXEncoder/COPYING). To use a changed version,
replace the files there and run `./build.sh`. aptX is a trademark of Qualcomm Technologies,
Inc.

## WakeMenu

`Sources/DeskHub/Services/PCControl.swift` reuses the Wake-on-LAN, ARP and network code from
[WakeMenu](https://github.com/alexcding/wake-menu-mac), MIT License, Copyright (c) 2026 alexcding.
