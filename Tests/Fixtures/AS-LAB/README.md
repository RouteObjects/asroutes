# AS-LAB: direct and nested membership

This synthetic, single-source fixture is an independent oracle for compact
IRRd set membership and origin queries. All names, contact data and objects
are lab-only. `LABA.rpsl` is a snapshot, **not** an update request. Its
`DummyValue` is IRRd's redacted password placeholder, not a usable credential.
The fixture does not describe live BGP announcements, address authorization,
or an operator's registration.

Select only source `LABA`. `AS-LAB` contains `AS64497` and `AS-LAB-CHILD`;
the child contains `AS64496` and `AS64497`. The duplicate path to AS64497
contributes just one member. Both ASNs originate `192.0.2.0/25`. Only AS64496
originates its sibling `192.0.2.128/25`. Keep both /25s, not their covering
/24. An exact route filter must also reject a more-specific /26.

| Check | Hand-written oracle |
|---|---|
| Recursive membership (`!iAS-LAB,1`), distinct numeric order | [asns.txt](expected/asns.txt) |
| Union of `!gAS64496` and `!gAS64497`, exact IPv4 networks | [ipv4.txt](expected/ipv4.txt) |
| Union of `!6AS64496` and `!6AS64497`, exact IPv6 networks | [ipv6.txt](expected/ipv6.txt) |
| Prefixes **per origin**, including the shared IPv4 prefix under both origins | [by-origin.json](expected/by-origin.json) |

The text files are the expected **CLI bytes** (ASCII, one canonical value per
line, final LF), not verbatim wire responses. The JSON is a fixture table, not
a new CLI schema. For an `asroutes --json` comparison, select the requested
family as `prefixes` for each ASN row.

The origin-client tests compare typed results with `by-origin.json`. The CLI
tests compare actual output bytes with `ipv4.txt` and `ipv6.txt`. Both use the
same loopback server and bundled fixture, without querying an external registry.

From the package root, check the dump against the oracles, including line
endings, without any dependency downloads, credentials, database, or sockets:

```sh
python3 Tests/Fixtures/AS-LAB/verify.py
```

This checks only the small subset of RPSL used here. It does not validate a
real IRRd deployment. For the later differential test, use an isolated,
empty lab source with no mirrors or suppression of the fixture records, and
use the same ordered sources and address family for both clients. Include
`-p` in `bgpq4` comparisons for the documentation ASNs. Wire-token order is
not the comparison criterion. Source precedence, mixed-source lookups,
by-reference membership, cycles, and range operators need separate fixtures.
