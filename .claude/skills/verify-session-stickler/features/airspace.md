# Hold and release children

`session-airspace` freezes a child when RAM runs short and resumes it later.

## Sub-features

- `status`: RAM and each child.
- `hold`: stops the child and everything under it.
- `release`: resumes it.
- `guard`: holds and releases automatically by RAM threshold.

## How to get to it (user POV)

- `session-airspace status|hold|release|guard` from a terminal or a Claude session.

## Driving it with verify.sh

Preconditions: doctor passes.

- **Hold and release:** `verify.sh airspace`. `/proc` shows state `T` while held and another state after release, and the child then answers a prompt (`send.txt`).
- **Guard:** not driven here. `AIRSPACE_TEST_PCT` fakes the RAM percentage for it, as `tests/smoke.sh` does.

## Gotchas

- A hold stops growth; it does not free memory already in use.
