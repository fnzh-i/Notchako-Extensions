# Third-party notices

Each extension is released on its own, so notices are listed per extension.
Release notes copy the section of the extension being released
(`Distribution/release-notes.sh`).

## NotchWho

NotchWho contains no third-party code. It ships no machine-learning model; the
user installs licensed models separately (see
`Extensions/NotchWho/Models/README.md`).

## Browser Live Audio

Browser Live Audio includes a vendored copy of **mediaremote-adapter**, built
into `MediaRemoteAdapter.framework` and shipped with its Perl helper script
inside the app. It lets the companion read what is playing in any app,
browsers included.

- Source: `Extensions/BrowserLiveAudio/Vendor/mediaremote-adapter`
- Upstream: https://github.com/ungive/mediaremote-adapter, commit
  `9e9dcbe4f05e322a35e818c256b3e960c3a74f28` (27 November 2026), as recorded in
  `VERSION.txt` next to the source.
- Licence: BSD 3-Clause, reproduced below and in `LICENSE` next to the source.

```
BSD 3-Clause License

Copyright (c) 2025, Jonas van den Berg and contributors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

The adapter reaches the private MediaRemote framework through Apple's own
`/usr/bin/perl`. That private interface can change in any macOS update; it is
listed among Browser Live Audio's known limitations.
