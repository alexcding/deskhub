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
headphones over from macOS (`Sources/DeskHub/Services/L2HC/L2HCLink.swift`) follows its method.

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

The L2HC encoder (`Sources/L2HCEncoder/`) is a C port of
[open-l2hc-v2](https://github.com/JngVedere/open-l2hc-v2), an independent implementation, used
under its MIT License. DeskHub is not affiliated with Huawei; L2HC may be covered by patents,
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

## WakeMenu

`Sources/DeskHub/Services/PCControl.swift` reuses the Wake-on-LAN, ARP and network code from
[WakeMenu](https://github.com/alexcding/wake-menu-mac), MIT License, Copyright (c) 2026 alexcding.
