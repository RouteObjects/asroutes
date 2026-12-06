<h1 align="left">
  <img src="Documentation/Assets/asroutes-icon.png" alt="asroutes icon" width="75" height="75" valign="middle">
  &nbsp;asroutes
</h1>

[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FRouteObjects%2Fasroutes%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/RouteObjects/asroutes)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FRouteObjects%2Fasroutes%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/RouteObjects/asroutes)

`asroutes` is a Swift command-line tool that lists IPv4 or IPv6 prefixes
registered in IRR route objects for a given origin Autonomous System. It uses
the standalone [`swift-irrd-client`](https://github.com/RouteObjects/swift-irrd-client)
library to query IRRd over SwiftNIO TCP.

The result is an IRR-derived view of registered routing intent. It is not a
snapshot of routes currently visible in the global BGP table.

## Requirements

- Swift 6.2 or newer to build from source
- macOS 15 or newer, or Ubuntu 22.04 or newer, to run the command-line
  executable
- TCP access to an IRRd raw-Whois service (normally port 43)

The [0.4.0 release notes](Documentation/ReleaseNotes/0.4.0.md) describe ASN
input from UNIX pipelines. For the earlier library migration from 0.2.0, see
the [0.3.0 notes](Documentation/ReleaseNotes/0.3.0.md).
[Package.resolved](Package.resolved) records the exact dependency versions.

## Install with Homebrew

Install a prebuilt command-line executable from the RouteObjects tap:

```sh
brew install RouteObjects/tap/asroutes
asroutes --version
```

Homebrew selects the appropriate macOS or Linux archive for the host platform.
No Swift toolchain is required to install or run the prebuilt executable.

## Build from source

From the `asroutes` checkout, build and test the current revision. To
reproduce a published version, check out its release tag first. SwiftPM
fetches dependencies from GitHub; no sibling checkout is needed.

```sh
swift build -c release --product asroutes
.build/release/asroutes --version
./scripts/test.sh
```

The SwiftPM executable product, source-built binary, and published command are
all named `asroutes`.

## Command-line usage

Pass one or more ASNs in canonical asplain form, either as bare decimal digits
or with an uppercase `AS` prefix:

```sh
swift run asroutes AS701
swift run asroutes 701 AS3356
```

IPv4 is the default. Use `-4` to select it explicitly or `-6` to retrieve IPv6
route objects instead:

```sh
swift run asroutes AS701       # IPv4 by default
swift run asroutes -4 AS701    # Explicit IPv4
swift run asroutes -6 AS701    # IPv6
```

`-4` and `-6` are mutually exclusive; each invocation retrieves exactly one
address family.

Noncanonical spellings such as `000701`, `AS000701`, `as701`, and `As701` are
rejected rather than silently normalized.

The defaults query `rr.ntt.net` on TCP port 43. The server's current source
selection is discovered and retained for the session. A different server,
port, or ordered source list can be selected explicitly:

```sh
swift run asroutes --host rr.ntt.net --port 43 --sources RADB,RIPE AS701
```

`--connect-timeout` and `--query-timeout` accept positive seconds when a
deployment needs values other than the 10-second connection and 30-second
response defaults.

### Read ASNs from standard input

Use `--stdin` to read ASNs from standard input instead of passing them on the
command line (available since 0.4.0). The flag
takes no value and cannot be combined with positional ASNs. To read a file,
use shell redirection: `.build/release/asroutes --stdin < asns.txt`.

Supply one canonical ASN per line (`701` or `AS701`). LF and CRLF are
accepted, and the last line need not end in a newline. Whitespace is not
trimmed; blank lines and comments are invalid. The stream is limited to 4 MiB
including line endings and 100,000 records before deduplication. The complete
input is checked before connecting: a malformed record reports its line number
on stderr and produces no route output. A zero-byte stream succeeds without
connecting; raw and grouped output are empty, and JSON is an empty array.

For example, with `irrresolve` available and the AS-LAB fixture served by a
local IRRd, select the same endpoint and source for both commands. Only
`asroutes` needs an address family:

```bash
set -o pipefail
irrresolve as-set --host 127.0.0.1 --port 4343 --sources LABA AS-LAB |
  .build/release/asroutes -4 --stdin --host 127.0.0.1 --port 4343 --sources LABA
irrresolve as-set --host 127.0.0.1 --port 4343 --sources LABA AS-LAB |
  .build/release/asroutes -6 --stdin --host 127.0.0.1 --port 4343 --sources LABA
```

`pipefail` distinguishes a failed producer from a successful lookup with no
visible members: either can send zero bytes to `asroutes`.

To test both pipelines without a running IRRd, pass the two built binaries to
the optional fixture test (Python 3). It serves the pinned AS-LAB data over
loopback and compares stdout byte for byte with the expected prefixes:

```sh
python3 scripts/test-as-lab-pipeline.py /path/to/irrresolve .build/release/asroutes
```

### Output formats

By default, `asroutes` writes only prefixes, one per line, with no ASN headers
or blank separators. The flat stream removes exact duplicates across all
requested ASNs and sorts the result numerically by network bits and then prefix
length. Covered more-specifics remain present. `--raw` selects that format
explicitly:

```sh
asroutes --raw AS701 AS3356
```

The default output is therefore directly composable with tools that accept
CIDR prefixes on standard input:

```sh
asroutes AS701 AS3356 | cidrmerge
asroutes AS701 AS3356 | cidrmerge --representation cidr
```

The first pipeline produces `cidrmerge`'s default minimal address-range
representation. The second requests a minimal CIDR-prefix representation
instead. In both cases, `asroutes` supplies the same unadorned prefix stream. If
no requested ASN has a visible prefix, raw output is empty.

Use `--grouped` or `-g` when human-readable ASN attribution is useful:

```sh
asroutes --grouped AS701 AS64500
```

```text
AS701:
10.0.0.0/8
203.0.113.0/24

AS64500:
(no prefixes)
```

Use `--json` or `-j` for structured output that preserves the association
between each ASN and its prefixes:

```json
[
  {
    "asn" : 701,
    "prefixes" : [
      "10.0.0.0/8",
      "203.0.113.0/24"
    ]
  },
  {
    "asn" : 64500,
    "prefixes" : []
  }
]
```

The top-level value is an array in first-seen ASN order. Each `asn` is an
unsigned decimal number, and each `prefixes` value is an array of canonical
CIDR strings in deterministic order. An ASN with no visible prefixes remains in
the result with an empty array.

Prefixes can be extracted from JSON for another command with `jq`:

```sh
asroutes --json AS701 AS3356 | jq -r '.[].prefixes[]' | cidrmerge
```

`--raw`, `--grouped`, and `--json` are mutually exclusive output selections.
Grouped and JSON output preserve first-seen ASN order and keep prefixes
associated with their ASN, including a prefix appearing under more than one
ASN; raw output intentionally discards that attribution. In every format,
`asroutes` retains covered more-specifics and does not aggregate or summarize
the server's answer.

In either input mode, duplicate ASNs are queried once and retain their
first-seen position.
An invalid operand, connection failure, timeout, malformed response, or invalid
prefix produces an error on standard error and a nonzero exit status. Output is
buffered until the entire query succeeds, so a failed request does not leave a
partial route snapshot on standard output.

## Library usage

Starting with 0.3.0, this package provides only the `asroutes` executable.
To query IRRd from a Swift application, depend on
[`swift-irrd-client` 0.1.x](https://github.com/RouteObjects/swift-irrd-client/tree/0.1.0#add-irrdclient-to-a-swift-package)
and import its `IRRdClient` product. That library supports iOS 18 and macOS 15
as well as Linux.

Coming from 0.2.0? Follow the [SwiftPM and source migration steps](Documentation/ReleaseNotes/0.3.0.md#migrating-a-swift-application-from-020).
Scripts that invoke the CLI do not need to change.

## Protocol and data caveats

The IRRd raw-Whois protocol on port 43 is plaintext: queries and responses are
neither encrypted nor authenticated. Choose and operate the server accordingly.

IRR sources differ in authority, maintenance, scope, filtering, and freshness.
The selected source order can materially change an answer. The compact IRRd
`!gAS<asn>` and `!6AS<asn>` responses contain only prefixes, so this client
cannot attach per-prefix source provenance to the result. If an application
needs auditable provenance, it must use a richer query path and retain the
returned route-object metadata.

IRR contents change over time. Live output counts should therefore not be used
as fixed test expectations.

## Comparing with bgpq4

For a useful comparison, point both tools at the same IRRd host and select the
same ordered sources. Because `asroutes` uses raw output by default, the
equivalent IPv4 direct-origin lookup is:

```sh
bgpq4 -h rr.ntt.net -S RADB,RIPE -4 -F '%n/%l\n' AS701
swift run asroutes -4 --host rr.ntt.net --sources RADB,RIPE AS701
```

For IPv6, use `-6` with both tools:

```sh
bgpq4 -h rr.ntt.net -S RADB,RIPE -6 -F '%n/%l\n' AS701
swift run asroutes -6 --host rr.ntt.net --sources RADB,RIPE AS701
```

The two prefix sets can be compared after applying the same deterministic sort.
Do not compare against a hard-coded count because the backing IRR databases are
mutable.

## Scope

The `asroutes` command supports direct-ASN IPv4 and IPv6 origin lookups, one
address family per invocation. Mixed-family output, AS-set expansion, prefix
aggregation, caching, policy generation, and RouteObjects UI integration remain
outside its scope.

## RouteObjects ecosystem

`asroutes` is part of the [RouteObjects](https://github.com/RouteObjects)
**Swift for Network Infrastructure** toolkit:

- [swift-cidr](https://github.com/RouteObjects/swift-cidr) — Strongly typed IP
  address, network, and CIDR primitives for Swift.
- [asroutes](https://github.com/RouteObjects/asroutes) — CLI for direct-ASN IPv4 and IPv6
  IRR origin-route lookups.
- [swift-irrd-client](https://github.com/RouteObjects/swift-irrd-client) — Swift
  library for typed origin-route lookups and compact IRRd queries.
- [cidrmerge](https://github.com/RouteObjects/cidrmerge) — Deterministic
  prefix-set consolidation into minimal address-range or CIDR representations.
- [swift-cidr-admission](https://github.com/RouteObjects/swift-cidr-admission) —
  CIDR-based admission policies for Swift services.
- [cidrwalk](https://github.com/RouteObjects/cidrwalk) — Address-range and CIDR
  traversal and inspection utility.

## License

`asroutes` is available under the Apache License 2.0. See [LICENSE](LICENSE).
Resolved dependency and binary-runtime attribution information is recorded in
[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).

## References

- [IRRd Whois query protocol](https://irrd.readthedocs.io/en/stable/users/queries/whois/)
- [bgpq4](https://github.com/bgp/bgpq4)
