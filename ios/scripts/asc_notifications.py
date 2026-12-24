#!/usr/bin/env python3
"""Tells Apple where to send renewals, cancellations and refunds (App Store Server Notifications, version 2), for
live and test purchases. Fills in only what isn't set yet; an address already there is left alone.

The repository's logs are public, so this prints outcomes only: no ids or links.
Needs the same ASC_* and TRIPIT_BUNDLE_ID variables as asc_signing.py, and TRIPIT_HOST.
"""

import json
import os
import urllib.error
import urllib.request

from asc_signing import token
from asc_subscriptions import HOST, get

FIELDS = {"live": ("subscriptionStatusUrl", "subscriptionStatusUrlVersion"),
          "test": ("subscriptionStatusUrlForSandbox", "subscriptionStatusUrlVersionForSandbox")}


def answers(url: str) -> bool:
    """Whether our server is listening there: it refuses a notification Apple didn't sign with a 400."""
    request = urllib.request.Request(url, method="POST", data=json.dumps({"signedPayload": "check"}).encode(),
                                     headers={"Content-Type": "application/json"})
    try:
        urllib.request.urlopen(request, timeout=60)
        return False  # accepted something unsigned
    except urllib.error.HTTPError as e:
        print("Our server's answer to an unsigned notification:", e.code)
        return e.code == 400


def main() -> None:
    bundle = os.environ["TRIPIT_BUNDLE_ID"].strip()
    url = f"https://{os.environ['TRIPIT_HOST'].strip()}/v1/appstore/notifications"
    if not answers(url):
        raise SystemExit("The server didn't refuse an unsigned notification as expected, so nothing was changed.")

    def app() -> dict:
        return next(a for a in get("/v1/apps", **{"filter[bundleId]": bundle})["data"] if a["attributes"]["bundleId"] == bundle)

    before = app()
    changes = {}
    for name, (address, version) in FIELDS.items():
        if before["attributes"].get(address):
            print(f"{name}: already set, left alone")
        else:
            changes |= {address: url, version: "V2"}
    if changes:
        body = {"data": {"type": "apps", "id": before["id"], "attributes": changes}}
        request = urllib.request.Request(f"{HOST}/v1/apps/{before['id']}", method="PATCH", data=json.dumps(body).encode(),
                                         headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
        try:
            urllib.request.urlopen(request, timeout=60).read()
        except urllib.error.HTTPError as e:
            titles = "; ".join(str(x.get("title")) for x in json.loads(e.read() or b"{}").get("errors", []))
            raise SystemExit(f"App Store Connect refused the change: {e.code} {titles}") from None

    after = app()["attributes"]  # read back, rather than trusting the request
    for name, (address, version) in FIELDS.items():
        print(f"{name}: {'our server' if after.get(address) == url else 'another address' if after.get(address) else 'NOT SET'}, "
              f"version {after.get(version)}")


if __name__ == "__main__":
    main()
