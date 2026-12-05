import re
import sys

t = open(sys.argv[1], encoding="utf8").read()
plan = t.split("## 7. Implementation Plan")[1].split("## 8. Risks")[0]
matrix = t.split("### Traceability")[1].split("## 10. Open Questions")[0]
reqs = t.split("## 4. Requirements")[1].split("## 5. Architecture")[0]

frs = sorted(set(re.findall(r"^- (FR-\d+):", reqs, re.M)), key=lambda s: int(s[3:]))
print("FRs defined:", len(frs), frs[0], "..", frs[-1])
acs = re.findall(r"^  - (AC-\d+\.\d+) \(([^)]*)\)", plan, re.M)
print("ACs:", len(acs))
cited = set()
for ac, refs in acs:
    ids = re.findall(r"(?:FR|GC|NFR)-\d+", refs)
    if not ids:
        print("  AC without a requirement:", ac)
    cited.update(ids)
print("FRs with no AC:", [f for f in frs if f not in cited])
print("cited but undefined FRs:", sorted(i for i in cited if i.startswith("FR") and i not in frs))
gcs = set(re.findall(r"^- (GC-\d+):", reqs, re.M))
nfrs = set(re.findall(r"^- (NFR-\d+):", reqs, re.M))
print("GC/NFR never cited by an AC:", sorted((gcs | nfrs) - cited))
print("ACs missing from the matrix:", [a for a, _ in acs if a not in matrix])
print("matrix ACs not in plan:", sorted(set(re.findall(r"AC-\d+\.\d+", matrix)) - {a for a, _ in acs}))
mfr = set(re.findall(r"FR-\d+", matrix))
print("FRs missing from the matrix:", [f for f in frs if f not in mfr])
for ph in re.split(r"^### Phase ", plan, flags=re.M)[1:]:
    name = ph.splitlines()[0]
    n = len(re.findall(r"^  - AC-", ph, re.M))
    miss = [k for k in ("- Outcome:", "- Files:", "- Interfaces:", "Consumes:", "Produces:", "- Non-goals:", "- Depends on:", "- Acceptance criteria:") if k not in ph]
    files = len(re.findall(r"^  - (Create|Modify|Test):", ph, re.M))
    print(f"phase {name[:45]:45} ACs={n} files={files} missing={miss}")
drs = re.findall(r"^### (DR-\d+)", t, re.M)
risks = t.split("## 8. Risks")[1].split("## 9. Testing")[0]
print("DRs:", len(drs), "without 'rejected':", [d for d in drs if "rejected" not in t.split("### " + d)[1].split("### DR-")[0].split("## 7.")[0]])
print("DRs not named in a risk row:", [d for d in drs if d not in risks])
print("placeholder hits:")
for i, line in enumerate(t.splitlines(), 1):
    if re.search(r"TBD|TODO|FIXME|\bXXX\b|\.\.\.", line):
        print(f"  {i}: {line.strip()[:110]}")
print("angle tokens:", sorted(set(re.findall(r"<[A-Za-z][A-Za-z _-]*>", t))))

# identifiers: every cited V-, D-, DR- and fixed-text name is defined, and the marker line is spelled one way
defined = {
    "V": set(re.findall(r"^\| (V-\d+) \|", t, re.M)),
    "D": set(re.findall(r"^\| (D-\d+) \|", t, re.M)),
    "DR": set(drs),
    "text": set(re.findall(r"^- \*\*((?:M|R|B)-[A-Z]+)\*\*", t, re.M)),
}
cited = {
    "V": set(re.findall(r"\bV-\d+", t)),
    "D": set(re.findall(r"(?<![A-Z])\bD-\d+", t)),
    "DR": set(re.findall(r"\bDR-\d+", t)),
    "text": set(re.findall(r"\b(?:M|R|B)-[A-Z]{4,}\b", t)),
}
for kind in defined:
    print(f"{kind}: defined {len(defined[kind])}, cited but undefined {sorted(cited[kind] - defined[kind])}, "
          f"defined but never cited elsewhere {sorted(i for i in defined[kind] if len(re.findall(re.escape(i) + r'(?![0-9A-Z])', t)) < 2)}")
marker = "JOB NOT COMPLETE: unattended decisions await review."
print("marker line written in full:", t.count(marker), "times; phases:", len(re.findall(r"^### Phase \d+", t, re.M)),
      "; live criteria:", sorted(set(re.findall(r"(AC-\d+\.\d+) \([^)]*\) \*\*live\*\*", t))))
