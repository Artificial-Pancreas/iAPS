# Notice

iAPS is an open source automated insulin delivery system for iOS.

Copyright in individual contributions remains with their respective copyright holders. Third-party and upstream copyright notices remain applicable.

## Licences in this repository

iAPS carries two licences.

- **MIT** covers everything except the Boost package. The full text is in [`LICENSE.txt`](LICENSE.txt) and is reproduced below.
- **GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)** covers everything in `Packages/Boost`. The full text is in [`Packages/Boost/LICENSE`](Packages/Boost/LICENSE).

Boost is ported from AndroidAPS, which is released under the AGPL-3.0, so the port keeps that licence. Its origin is recorded in [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md).

## The app as a whole

The MIT licence allows MIT code to be combined with AGPL code, and the AGPL then applies to the combined work. The iAPS app is built with Boost inside it, so the app as a whole, in source or built form, is distributed under the AGPL-3.0-or-later:

- Anyone who distributes iAPS or a modified version must make the complete corresponding source of that version available under the AGPL, and keep the copyright and licence notices intact.
- Anyone who runs a modified version as a network service that other people interact with must offer those users the source of that version (AGPL section 13).
- The files outside `Packages/Boost` remain available under the MIT licence on their own. Anyone can take them, without Boost, on MIT terms.

The program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

Versions of iAPS without Boost are under the MIT licence alone.

## MIT notice

iAPS is built on [FreeAPS X](https://github.com/ivalkou/freeaps). Its notice travels with that code:

```
MIT License

Copyright (c) 2021 Ivan Valkou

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

## Bundled and third-party components

The pump drivers, CGM drivers and service integrations that iAPS builds against are separate projects, included as git submodules, and each keeps the licence in its own repository. Read the licence in each submodule before redistributing.
