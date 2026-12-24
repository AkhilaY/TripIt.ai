# The Travel Edit 1.1

## Boarding passes in the app
1. **From a screenshot:** the phone finds the barcode with Apple's Vision framework (no AI) and reads the
   flight, seat and booking reference from it (IATA BCBP). It attaches the pass to the matching flight booking
   and shows it full screen, at full brightness, for the gate scanner.
2. **From an airline's .pkpass file:** shared into the app, shown in the trip, with "Add to Apple Wallet"
   (PKAddPassesViewController). The airline's own live updates keep working.
3. **Later:** our own Apple Wallet pass made from a screenshot. Needs a Pass Type ID certificate and pass
   signing on the server.

Not possible: reading airline passes already in Wallet, or fetching them from airline accounts.

## Affiliate links
Tag the links people already use when they're about to book. The traveller pays the same price; you earn a
commission.
- **Nights without a stay:** Booking.com or Expedia search for that city and those dates (~4–6%).
- **Attractions that need booking, and tours in Edits:** GetYourGuide or Viator (~8%).
- **International trips:** an eSIM through Airalo (~10%).
- **Packing items** such as an adapter or power bank: Amazon Associates (~3–4%).
- **Road trips:** car rental through DiscoverCars (~5–8%).

Before building: apply to the programmes (free; approval takes days to weeks) and add the affiliate IDs to
GitHub secrets. Add a disclosure line ("We may earn a commission") in Profile → About and in the privacy
policy. Keep the links occasional and useful, never banners. Restaurant tables are left as they are.

## Also queued
- Edits curation on Sonnet, after a side-by-side test
- iPad layout
- Report a shared trip
- Offer a new trip from a booking that has no trip
