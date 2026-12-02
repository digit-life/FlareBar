# Acknowledgements

FlareBar has no third-party package dependencies. It was built with reference to the following work.

## BLAKE3

`Sources/FlareCore/Blake3.swift` is an independent Swift implementation of the BLAKE3 hash function,
written against the BLAKE3 specification and checked against the official reference implementation.

- Specification and reference implementation: <https://github.com/BLAKE3-team/BLAKE3>
  (released into the public domain under CC0 1.0, alternatively licensed under Apache-2.0 or Apache-2.0 WITH LLVM-exception)

## Cloudflare workers-sdk (wrangler)

FlareBar's direct upload talks to the same Cloudflare Pages endpoints as `wrangler pages deploy` and follows
the same asset-hash formula and upload limits. No wrangler source code is included.

- <https://github.com/cloudflare/workers-sdk> (MIT OR Apache-2.0)

## Howard Hinnant's date algorithms

The ISO 8601 fast path in `Sources/FlareCore/FlareDate.swift` uses the `days_from_civil` algorithm.

- <https://howardhinnant.github.io/date_algorithms.html> (public domain)

## Trademarks

FlareBar is an independent open-source project. It is not affiliated with, sponsored by, or endorsed by
Cloudflare, Inc. "Cloudflare" and "Cloudflare Pages" are trademarks of Cloudflare, Inc., used here only to
describe the service this app works with.
