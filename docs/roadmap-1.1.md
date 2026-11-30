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

## Also queued
- Edits curation on Sonnet, after a side-by-side test
- iPad layout
- Report a shared trip
- Offer a new trip from a booking that has no trip
