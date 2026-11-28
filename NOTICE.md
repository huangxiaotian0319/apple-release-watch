# Notices

The scripts, the LuCI page and the tests in this repository are licensed under the MIT License (see `LICENSE`).

## Third-party data in this repository

**`audiences.json`** is a copy of `tasks/audiences.json` from the AppleDB project
(https://github.com/littlebyteorg/appledb). The watcher also downloads the current version of that file
once a day. AppleDB is licensed under the MIT License:

> MIT License
>
> Copyright (c) 2022 emiyl
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

**`apple-root.pem`** is Apple's public root certificate ("Apple Root CA"), downloaded from
https://www.apple.com/appleca/AppleIncRootCertificate.cer and converted to PEM. It is used only to verify
the TLS certificate of `gdmf.apple.com`.

**`tests/fixtures/live/`** holds responses captured from Apple's public release feed and software update
catalog, used to replay real data in the tests. They contain version and build information published by
Apple and no account or device-specific data.

## Trademarks

Apple, iOS, iPadOS, macOS and watchOS are trademarks of Apple Inc. This project is not affiliated with or
endorsed by Apple. Bark is an independent open-source project (https://github.com/Finb/Bark).
