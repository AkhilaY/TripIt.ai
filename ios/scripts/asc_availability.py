#!/usr/bin/env python3
"""Sets where the app can be sold once it's approved: every country except China mainland, and any Apple adds later.
Only for an app with no availability yet; one that has it is left alone. It doesn't publish anything.

The repository's logs are public, so this prints outcomes only: no ids or links.
Needs the same ASC_* and TRIPIT_BUNDLE_ID variables as asc_signing.py.
"""

import json
import os
import re
import time
import urllib.error
import urllib.request

from asc_signing import token
from asc_subscriptions import HOST, Refused, get

LEFT_OUT = {"CHN"}  # China mainland


def current(app: str) -> dict | None:
    try:
        return get(f"/v1/apps/{app}/appAvailabilityV2")["data"]
    except Refused as e:
        if str(e).startswith("404"):
            return None
        raise


def main() -> None:
    bundle = os.environ["TRIPIT_BUNDLE_ID"].strip()
    app = next(a["id"] for a in get("/v1/apps", **{"filter[bundleId]": bundle})["data"] if a["attributes"]["bundleId"] == bundle)
    if current(app):
        print("Availability: already set, left alone")
    else:
        countries = sorted(t["id"] for t in get("/v1/territories", limit=200)["data"])
        if len(countries) < 150 or not LEFT_OUT <= set(countries):
            raise SystemExit(f"Apple listed {len(countries)} countries, which doesn't look right, so nothing was changed.")
        body = {
            "data": {
                "type": "appAvailabilities",
                "attributes": {"availableInNewTerritories": True},
                "relationships": {
                    "app": {"data": {"type": "apps", "id": app}},
                    "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": f"${{{c}}}"} for c in countries]},
                },
            },
            "included": [{
                "type": "territoryAvailabilities",
                "id": f"${{{c}}}",
                "attributes": {"available": c not in LEFT_OUT},
                "relationships": {"territory": {"data": {"type": "territories", "id": c}}},
            } for c in countries],
        }
        request = urllib.request.Request(f"{HOST}/v2/appAvailabilities", method="POST", data=json.dumps(body).encode(),
                                         headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
        try:
            urllib.request.urlopen(request, timeout=60).read()
        except urllib.error.HTTPError as e:
            errors = json.loads(e.read() or b"{}").get("errors", [])
            detail = "; ".join(f"{x.get('title')}: {x.get('detail')}" for x in errors[:3])
            raise SystemExit(f"App Store Connect refused the change: {e.code} {re.sub(r'[0-9a-f-]{8,}', '<id>', detail)}") from None
        print(f"Sent: {len(countries) - len(LEFT_OUT)} countries on, {len(LEFT_OUT)} off")

    # Read back; Apple can take a few seconds to show a change.
    for _ in range(6):
        if found := current(app):
            break
        time.sleep(5)
    else:
        raise SystemExit("Apple doesn't show an availability yet; run the check again in a few minutes.")
    rows = get(f"/v2/appAvailabilities/{found['id']}/territoryAvailabilities", limit=200, include="territory")["data"]
    off = sorted((r["relationships"]["territory"].get("data") or {}).get("id", "?") for r in rows if not r["attributes"]["available"])
    print(f"Availability: {len(rows) - len(off)} countries on, off: {off}, "
          f"new countries {'included' if found['attributes'].get('availableInNewTerritories') else 'NOT included'}")


if __name__ == "__main__":
    main()
