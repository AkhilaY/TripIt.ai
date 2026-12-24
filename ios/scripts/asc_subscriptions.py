#!/usr/bin/env python3
"""Prints whether everything a Plus purchase needs is set up in App Store Connect. Read-only.

The repository's logs are public, so this prints states, counts and yes/no only: no ids, emails or links.
Needs the same ASC_* and TRIPIT_BUNDLE_ID variables as asc_signing.py.
"""

import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request

from asc_signing import token

HOST = "https://api.appstoreconnect.apple.com"
EXPECTED = ["plus.monthly", "plus.yearly"]


class Refused(Exception):
    pass


def get(path: str, **params) -> dict:
    query = "?" + urllib.parse.urlencode(params) if params else ""
    request = urllib.request.Request(HOST + path + query, headers={"Authorization": f"Bearer {token()}"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            titles = "; ".join(str(x.get("title")) for x in json.loads(e.read()).get("errors", []))
        except ValueError:
            titles = ""
        raise Refused(re.sub(r"[0-9a-f-]{8,}", "<id>", f"{e.code} {titles}".strip())) from None


def show(label: str, read) -> None:
    """One line per check; a refused request says so instead of stopping the rest."""
    try:
        print(f"{label}: {read()}")
    except Refused as e:
        print(f"{label}: couldn't read ({e})")
    except Exception as e:  # noqa: BLE001 - never print a traceback that could hold ids
        print(f"{label}: check failed ({type(e).__name__})")


def attrs(item: dict | None, *names: str) -> dict:
    return {n: ((item or {}).get("attributes") or {}).get(n) for n in names}


def main() -> None:
    bundle = os.environ["TRIPIT_BUNDLE_ID"].strip()

    def capabilities() -> str:
        found = [b for b in get("/v1/bundleIds", **{"filter[identifier]": bundle, "limit": 200})["data"]
                 if b["attributes"]["identifier"] == bundle]
        if not found:
            return "the App ID isn't registered"
        caps = sorted(c["attributes"]["capabilityType"] for c in get(f"/v1/bundleIds/{found[0]['id']}/bundleIdCapabilities")["data"])
        return f"In-App Purchase {'ON' if 'IN_APP_PURCHASE' in caps else 'NOT LISTED'}; all: {caps}"

    show("App ID capabilities", capabilities)

    apps = [a for a in get("/v1/apps", **{"filter[bundleId]": bundle})["data"] if a["attributes"]["bundleId"] == bundle]
    print("App records with this bundle ID:", len(apps))
    if not apps:
        return
    app = apps[0]["id"]
    a = apps[0]["attributes"]
    print("Server notification address: live", "set" if a.get("subscriptionStatusUrl") else "not set",
          "| sandbox", "set" if a.get("subscriptionStatusUrlForSandbox") else "not set")

    show("App versions", lambda: [attrs(v, "versionString", "appStoreState", "appVersionState")
                                  for v in get(f"/v1/apps/{app}/appStoreVersions", limit=5)["data"]])
    show("App price schedule", lambda: "set" if get(f"/v1/apps/{app}/appPriceSchedule").get("data") else "not set")

    def territories() -> str:
        try:
            got = get(f"/v1/apps/{app}/appAvailabilityV2")["data"]
        except Refused as e:
            if str(e).startswith("404"):
                return "NOT SET UP (Pricing and Availability)"
            raise
        rows = get(f"/v2/appAvailabilities/{got['id']}/territoryAvailabilities", limit=200, include="territory")["data"]
        usa = [r for r in rows if (r["relationships"]["territory"].get("data") or {}).get("id") == "USA"]
        return f"{sum(bool(r['attributes'].get('available')) for r in rows)} on; USA {attrs(usa[0], 'available', 'contentStatuses') if usa else 'missing'}"

    show("App availability", territories)
    show("Newest builds", lambda: [attrs(b, "version", "processingState", "expired", "minOsVersion")
                                   for b in get("/v1/builds", **{"filter[app]": app, "sort": "-uploadedDate", "limit": 3})["data"]])
    show("Sandbox test accounts", lambda: len(get("/v2/sandboxTesters", limit=200)["data"]))

    groups = get(f"/v1/apps/{app}/subscriptionGroups", limit=50)["data"]
    print("Subscription groups:", len(groups))
    seen = []
    for n, group in enumerate(groups, 1):
        print(f"\nGroup {n}")
        show("  group names shown to buyers", lambda g=group: [attrs(x, "locale", "name", "state") for x in
                                                              get(f"/v1/subscriptionGroups/{g['id']}/subscriptionGroupLocalizations")["data"]] or "NONE")
        for sub in get(f"/v1/subscriptionGroups/{group['id']}/subscriptions", limit=50)["data"]:
            sid, info = sub["id"], sub["attributes"]
            seen.append(info["productId"])
            print(f"  {info['productId']}: state {info['state']}, period {info['subscriptionPeriod']}, level {info['groupLevel']}")
            show("    names", lambda s=sid: [attrs(x, "locale", "name", "description", "state") for x in
                                             get(f"/v1/subscriptions/{s}/subscriptionLocalizations")["data"]] or "NONE")

            def price(s=sid) -> str:
                got = get(f"/v1/subscriptions/{s}/prices", **{"filter[territory]": "USA", "include": "subscriptionPricePoint", "limit": 10})
                points = [i["attributes"].get("customerPrice") for i in got.get("included", []) if i["type"] == "subscriptionPricePoints"]
                everywhere = get(f"/v1/subscriptions/{s}/prices", limit=200)
                total = (everywhere.get("meta", {}).get("paging", {}) or {}).get("total", len(everywhere["data"]))
                return f"USA {points or 'NONE'}, starts {[attrs(p, 'startDate')['startDate'] for p in got['data']]}; {total} prices in all"

            show("    price", price)

            def available(s=sid) -> str:
                got = get(f"/v1/subscriptions/{s}/subscriptionAvailability")["data"]
                rows = get(f"/v1/subscriptionAvailabilities/{got['id']}/availableTerritories", limit=200)["data"]
                return f"{len(rows)} countries, USA {'yes' if any(r['id'] == 'USA' for r in rows) else 'NO'}"

            show("    availability", available)
            show("    review screenshot", lambda s=sid: ((get(f"/v1/subscriptions/{s}/appStoreReviewScreenshot").get("data") or {})
                                                         .get("attributes", {}).get("assetDeliveryState") or {}).get("state", "NONE"))
    print("\nProduct IDs the app asks for:", {p: p in seen for p in EXPECTED})


if __name__ == "__main__":
    main()
