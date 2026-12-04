"""Offline consistency check for this frozen fixture, not a general RPSL parser."""

import ipaddress
import json
from pathlib import Path


ROOT = Path(__file__).resolve().parent
EXPECTED = ROOT / "expected"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_raw(filename, lines):
    expected = "".join(f"{line}\n" for line in lines).encode("ascii")
    require((EXPECTED / filename).read_bytes() == expected, f"mismatch: {filename}")


def verify():
    # The restricted dump intentionally has one value per attribute occurrence,
    # no repeated attribute keys in a record, and no continuation lines.
    records = []
    for block in (ROOT / "LABA.rpsl").read_text(encoding="ascii").strip().split("\n\n"):
        attrs = {}
        for line in block.splitlines():
            key, separator, value = line.partition(":")
            require(separator and value.strip() and key not in attrs, f"invalid fixture line: {line}")
            attrs[key] = value.strip()
        require(attrs["source"] == "LABA", "unexpected IRR source")
        records.append(attrs)

    sets = {r["as-set"]: r["members"].split(", ") for r in records if "as-set" in r}
    # Lock the nested and direct paths, not just the final ASN union.
    require(sets == {"AS-LAB": ["AS64497", "AS-LAB-CHILD"],
                     "AS-LAB-CHILD": ["AS64496", "AS64497"]}, "unexpected set edges")
    members = {leaf for name in sets["AS-LAB"] for leaf in sets.get(name, [name])}
    require({r["aut-num"] for r in records if "aut-num" in r} == members, "aut-num mismatch")
    ordered = sorted(members, key=lambda name: int(name[2:]))
    check_raw("asns.txt", ordered)

    routes = {name: {4: set(), 6: set()} for name in members}
    for record in records:
        for key, family in (("route", 4), ("route6", 6)):
            if key not in record:
                continue
            network = ipaddress.ip_network(record[key], strict=True)
            require(network.version == family and str(network) == record[key], "noncanonical prefix")
            origin = routes[record["origin"]][family]
            require(network not in origin, "duplicate (origin, prefix) record")
            origin.add(network)

    for family in (4, 6):
        union = set().union(*(routes[name][family] for name in ordered))
        check_raw(f"ipv{family}.txt", sorted(union))
    by_origin = [
        {"asn": int(name[2:]), "ipv4": list(map(str, sorted(routes[name][4]))),
         "ipv6": list(map(str, sorted(routes[name][6])))}
        for name in ordered
    ]
    require(json.loads((EXPECTED / "by-origin.json").read_bytes()) == by_origin, "origin mismatch")
    return len(records)


if __name__ == "__main__":
    print(f"AS-LAB oracle OK: {verify()} LABA records; membership, IPv4/IPv6 and origin attribution")
