# App Store submission: The Travel Edit

Drafts to paste into App Store Connect. Fill in anything in [brackets] and check every answer against the
build you submit.

## 1. App information

- **Name:** The Travel Edit
- **Subtitle (30 characters max):** Save places from any post
- **Category:** Travel (primary), Lifestyle (secondary)
- **Age rating:** let the questionnaire work it out; don't aim for 4+. Answer from what the app shows:
  - Alcohol references: infrequent, not "None". Saved places and The Edit include bars and wineries.
  - AI assistant or chatbot: no. The concierge chat is off in this version (answer again if it comes back). AI does
    read posts and write The Edit, so count that text when answering how often other sensitive content appears.
  - User-generated content and social media: no. There's no public feed; trips are shared only with people invited.
  - Shared location: no. A shared trip shows its plan, not where anyone is.
  - Unrestricted web access: no. Links open one page at a time; there's no browser to type an address into.
- **Support URL:** https://my-tripit.fly.dev/support
- **Privacy policy URL:** https://my-tripit.fly.dev/privacy
- **Marketing URL (optional):** leave blank for now

## 2. Description

**Promotional text (170 characters max, can be changed without a review):**
Share a TikTok or Instagram post and the places in it are saved to your map, filed by city, ready to plan.

**Description:**

Found the perfect café on TikTok? A rooftop bar on Instagram? Share the post to The Travel Edit and the
places in it are saved: found on the map, filed by city, with what the post said about them.

SAVE FROM ANYWHERE
• Share TikTok, Instagram and YouTube posts, screenshots or map links
• Places are found and filed by city automatically
• Search and add places by hand at any time

PLAN TRIPS THAT WORK
• Make a trip for one city or several, with dates or without
• Your flights, trains and hotels sit on the plan at their times; add your places in the gaps
• Put places on their city's days in one tap
• Read a booking from a screenshot or a confirmation email

PACK AND GO
• A packing list made for your days and the weather, with a city filter on multi-city trips
• Reminders a week before, the night before, when to leave for the airport and each morning's plan
• Export any list or trip as a designed PDF, or to Notes or Notion (Plus)

THE EDIT
• A daily magazine of ideas from what you've saved, free for everyone

PLUS
Unlimited video saves, and export of any list or trip. Screenshots and map links stay free on every plan.
Plus is an auto-renewing subscription, monthly or yearly. Payment is charged to your Apple ID and renews
unless you cancel at least 24 hours before the end of the period. Manage it in Settings › your name ›
Subscriptions.
Terms: https://my-tripit.fly.dev/terms · Privacy: https://my-tripit.fly.dev/privacy

**Keywords (100 characters max, comma separated, no spaces after commas; no other companies' names, guideline 2.3.7):**
itinerary,trip planner,vacation,map,packing list,bookings,city guide,restaurants,wishlist,cafes

## 3. App privacy ("nutrition label")

Tracking: **No**. The app doesn't track you across apps or websites, and has no ad SDKs.

| Data type | Collected | Linked to you | Used for |
|---|---|---|---|
| Contact info › Email address | Yes | Yes | App functionality (account) |
| Contact info › Name | Yes, if shared through Sign in with Apple | Yes | App functionality |
| Identifiers › User ID | Yes | Yes | App functionality |
| Location › Precise location | Yes, while the app is open, for "near you" | Yes | App functionality |
| User content › Photos or videos | Yes, screenshots you add | Yes | App functionality |
| User content › Other user content | Yes: saved places, trips, notes, links | Yes | App functionality |
| Purchases › Purchase history | Yes | Yes | App functionality |
| Diagnostics › Crash data | Yes (Sentry), with the account ID | Yes | App functionality |

Third parties that receive data, for app functionality only: Anthropic (AI reading, after the in-app consent),
Google Maps Platform (place lookups), Unsplash (city photos, no personal data), Sentry (crash reports).
These match the app's privacy manifest.

## 4. App Review information

- **Sign-in required:** Yes. Demo account: [email] / [password]. Create it with email sign-up and
  leave it on the free plan with saves to spare: the reviewer has to be able to find and buy Plus.
- **Notes for the reviewer:**

> The Travel Edit saves places from social posts. To try it:
> 1. Sign in with the demo account. A sample trip (Lisbon) is already in it.
> 2. In Instagram, TikTok or Safari, tap Share on a post or page and choose The Travel Edit (it may be under
>    "More"). The first time, the app asks permission to read the post with AI (Anthropic's Claude), as
>    guideline 5.1.2 requires. The places appear in Library a few seconds later.
>    Test link if you don't have those apps: [a public TikTok/Instagram travel post URL]
> 3. Trips: Library › + › New trip. Bookings: + › Add a booking (a screenshot of a confirmation works).
> 4. Plus (unlimited video saves, and export of any list or trip) is an auto-renewing subscription bought in the app. Restore
>    is on the Plus screen. Accounts can be deleted in Profile › Delete account.
> AI features are off until the person allows them. Profile › About › AI reading turns them off again.

## 5. In-app purchases (create before submitting)

- **Subscription group:** Plus
- **Product IDs:** `plus.monthly` ($4.99 a month) and `plus.yearly` ($34.99 a year); the IDs must match the app
- Give each a display name, description, price, review screenshot (the Plus screen) and review notes, then
  add both to this version's submission.

## 6. Screenshots

Made with `ios/scripts/screenshots/render.js` (6.9", 1320 × 2868), on white, like the icon. The app is iPhone only, so no iPad screenshots. Suggested order, each with a one-line caption:
1. Share a post → places saved ("Save the places from any post")
2. Library by city ("Filed by city, automatically")
3. Trip plan with a flight and hotel ("Plan around your bookings")
4. Boarding pass on Home ("Your next trip, at a glance")
5. Packing list ("Packed for the weather")
6. The Edit cover ("A daily edit of ideas")
7. Trip map ("Every day, on the map")

## 7. Before you press Submit

- [ ] APNs key in GitHub secrets (APNS_KEY, APNS_KEY_ID, APNS_TEAM_ID) so "places saved" notifications arrive
- [ ] Sign in with Apple key on the server (APPLE_SIGNIN_KEY, APPLE_SIGNIN_KEY_ID) so deleting an account also
      revokes Apple sign-in
- [ ] Subscriptions created, and a sandbox purchase and restore tested on a phone
- [x] App availability set (Dec 23): every country except China mainland, and any Apple adds later
- [x] App Store Server Notifications address set for production and sandbox (App Information), so renewals,
  cancellations and refunds reach the server: `https://<server>/v1/appstore/notifications`, version 2
- [x] The "Test build: …" line, "Test sign-in" and "Send details" are left out of builds made from `main`, so submit one of those
- [ ] Unsplash production access requested (demo mode allows 50 searches an hour)
- [ ] Demo account made, with the sample trip
- [ ] Export, booking reading and the share extension tested on a phone with a fresh account
- [ ] `feature/lv-redesign` merged, and the release build made from main
