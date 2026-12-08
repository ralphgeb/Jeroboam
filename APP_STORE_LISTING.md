# Jero: App Store listing (copy and paste)

Everything App Store Connect asks for, in the order it asks. Character limits are checked.

## 0. Before you start
- App Store Connect > Apps > Jero (bundle ID `com.ralphgeb.jero`) > the new version "1.0" under iOS App.
- Business > Agreements: the Paid Apps Agreement, banking and tax must be "Active", or the subscription cannot sell.
- GitHub Pages must be on for this repo (Settings > Pages > Deploy from branch > main > /docs). Then open the two links in step 3 in a browser. Both must load.

## 1. App Information (left menu: General > App Information)
| Field | Enter |
|---|---|
| Name (max 30) | `Jero: Wine Course & Journal` (27) |
| Subtitle (max 30) | `Learn, taste and scan wine` (26) |
| Primary category | Education |
| Secondary category | Food & Drink |
| Content rights | Yes, you have the rights (photos and map data are public domain or Creative Commons and are credited inside the app) |
| Age rating | Answer the questionnaire truthfully. For alcohol references a wine app will probably come out 17+/18+. Accept it. |

If the name is taken: `Jero: Learn Wine` or `Jero - Wine School`.
Do not put WSET or any wine school's name in the name, subtitle or keywords (trademark rule 2.3.7).

## 2. Pricing and Availability
- Price: Free (the subscription is the only purchase).
- Availability: all countries (or start with your own).

## 3. Version page (1.0 Prepare for Submission)

**Promotional text (max 170, can change any time):**
```
Short daily wine lessons, real maps of every wine region, and a journal that knows the bottle in your hand. Start free.
```

**Keywords (max 100, no spaces after commas):**
```
sommelier,grape,vineyard,tasting,cellar,quiz,study,label,scanner,atlas,viticulture,winery,vintage
```

**Description (max 4000):**
```
Learn wine in minutes a day. Jero is a short-lesson wine course, an atlas of the wine world and a journal for the bottles you drink, all in one app.

LEARN
• Five levels, from Foundations to Expert, with over 250 short lessons
• Quick questions after every card, daily streaks, streak freezes and practice mixes
• Mistakes come back for review a few days later, so they stick
• Four mock exams for every level and a placement quiz that starts you at the right level

EXPLORE THE ATLAS
• 225 grapes, from the great classics to local rarities, with flavors, taste profiles and food
• Zoomable maps of wine countries, from big regions down to villages, with soil, grapes and a fun fact for every area
• Aroma wheel, color chart, tasting guide, label decoder, glossary and food pairings
• Wines of the world and hundreds of great wines to try

KEEP A WINE JOURNAL
• Scan a label to see the wine, its grapes, region, aromas, drinking window and an average price
• Reads labels in many alphabets: Greek, Cyrillic, Georgian, Japanese and more
• Build a cellar: see what it is worth, what you paid, and when each bottle is ready to drink
• Blind tasting: look, smell and taste, guess the grape and country, and get a score out of 100
• A stamp album of the grapes, countries and classics you have tasted

WIDGETS
• A wine fun fact and a wine to try on your home screen, in light, dark or automatic

MADE FOR YOUR PHONE
• Syncs through your own iCloud, no account needed
• Laid out for foldable iPhones too

JERO PLUS (OPTIONAL)
Jero is free to start: your starting level and its mock exam, practice quizzes, France in the atlas, 10 wine scans and a few atlas cards every month. Jero Plus unlocks every level, every country, the whole atlas, unlimited scans, your cellar with its value and charts, and blind tasting for $0.99 a month. Payment is charged to your Apple ID at confirmation of purchase. The subscription renews automatically unless it is canceled at least 24 hours before the end of the current period. Manage or cancel it any time in your Apple ID account settings.

Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
Privacy Policy: https://ralphgeb.github.io/Jeroboam/privacy.html

Wine lookups are estimates. Please drink responsibly. Jero is for adults of legal drinking age.
```

**Support URL:** `https://ralphgeb.github.io/Jeroboam/support.html`
**Marketing URL:** leave empty
**Privacy Policy URL (in App Information too):** `https://ralphgeb.github.io/Jeroboam/privacy.html`
**What's New:** `First release.`
**Copyright:** `2026 Ralph Gebara`
**Version:** 1.0. **Build:** choose the newest TestFlight build.
**Release:** "Manually release this version" is safest for a first launch.

## 4. Screenshots
- Required: the 6.9" iPhone set (1320 x 2868). iPad is not needed (iPhone only).
- 6 to 8 pictures, in this order, with one short caption each:
  1. Learn: "Learn wine in minutes a day"
  2. A lesson card: "Short lessons, quick questions"
  3. Atlas map: "Explore regions on real maps"
  4. A grape page: "225 grapes, flavors and food"
  5. Journal scan result: "Scan a label, know the wine"
  6. Cellar with a graph open: "See what your cellar is worth"
  7. Blind tasting score: "Taste blind, score out of 100"
  8. Widgets: "A wine fact on your home screen"

## 5. App Privacy (left menu: Trust & Safety > App Privacy)
- "Do you or your third-party partners collect data?" Yes.
- Tracking: No. (No ad networks, no tracking.)
- Data types to tick (every one: **not linked to the user**, **not used for tracking**, purpose **App Functionality**):
  1. Photos or Videos (a label photo is sent for identification when the text is unclear; a numeric fingerprint of each
     scanned label's look is kept in Jero's wine table for faster recognition; only if the user switches on Settings > Share
     label photos (on by default, can be switched off in Profile > Settings > Privacy) a small copy of each scanned label photo is stored. Google Lens (through SerpApi) or Google Cloud Vision also
     receives the label photo, only when nothing else can name the wine, to find matching web pages, and Brave Search receives the wine's name as a text query.)
  2. Other User Content (the text read from a label)
  3. Product Interaction under Usage Data (the anonymous wine count: which wines are looked up; from v1.0.2 also anonymous app use:
     time in the app, time per tab, how often features are used; no location. Answers unchanged, owner's choice 7 Dec)
  1b. Photos also covers restaurant wine-list photos and Other User Content the wines read from them (Share label and wine-list photos)
  5b. Coarse Location (from 8 Dec 2026): the city and country of each wine scan and wine list, from the internet connection
     (Cloudflare), never GPS; purpose **Analytics**, not linked, not used for tracking
  4. Device ID under Identifiers (a random number made by the app on first use, sent with wine lookups so Jero's server can
     keep each phone to its small daily allowance, and with each scan so it can count phones per day; purposes: App
     Functionality + Analytics; not the advertising ID, not linked to the person)
- Everything else: not collected (no name, email, contact, precise location, purchases, diagnostics). Coarse Location only as 5b.
- Privacy Policy URL: step 3 link.

## 6. Subscription (left menu: Monetization > Subscriptions)
The build workflow already made the group, the product `com.ralphgeb.jero.plus.monthly` and its text. Open it and fill the rest:
1. Subscription group display name: `Jero Plus`
2. Product reference name: `Jero Plus monthly`. Display name: `Jero Plus`. Description (max 45): `Every level, country, scan and blind tasting`
3. Price: $0.99 per month (check the other countries' prices it fills in)
4. Review screenshot: a picture of the Jero Plus offer screen (open it from Settings > Get Jero Plus)
5. Review notes (optional): `Unlocks levels 2-5, every country, unlimited scans and blind tasting.`
6. Status must change from "Missing Metadata" to "Ready to Submit".
7. On the version page, scroll to **In-App Purchases and Subscriptions** and add `Jero Plus`. Without this the first review fails.

## 7. App Review Information (bottom of the version page)
- Sign-in required: No.
- Contact: your name, phone and email (Apple only, not shown to users).
- Notes (paste):
```
Jero is a wine-learning app: short lessons, an atlas of grapes and wine regions with maps, and a wine journal.

ACCOUNT
No account and no sign-in. Progress, tastings and cellar sync through the user's own iCloud (Profile > Settings > About you > Sync with iCloud). "Erase all my data" in the same place deletes everything from the phone and iCloud.

HOW TO TEST
1. Finish onboarding (any answers; the placement quiz can be skipped).
2. Learn tab: open any lesson in your starting level.
3. Atlas tab: France is free; open a region, then "Full map" to explore its appellations.
4. Journal tab: tap "Scan a wine" and point the camera at any wine bottle label (a photo from the library works too).

AI AND PRIVACY
Before the first scan the app asks permission to send the label to AI services (Google and Anthropic) to identify the wine. It can be switched off any time in Profile > Settings > Privacy. No personal data is collected.

JERO PLUS
Auto-renewing monthly subscription (com.ralphgeb.jero.plus.monthly). Free: the starting level and its mock exam, practice quizzes, France in the atlas, 10 scans and a few atlas cards a month. Plus: every level, every country, the whole atlas, unlimited scans, the cellar (bottle pages, value, charts) and blind tasting. Please test with the sandbox account; Restore Purchases is on the subscription screen and in Settings.

CONTENT
Photos, map data and wine facts are original, public domain or Creative Commons and credited in the app (Settings > Regions & maps). The app is not affiliated with any wine school, producer or brand. Wine details and prices are estimates.
```

## 8. Export compliance
Already answered in the build (`ITSAppUsesNonExemptEncryption = false`). If asked: "No" to encryption beyond standard HTTPS.

## 9. Press "Add for Review", then "Submit"
Last checks:
- Open both policy links on your phone.
- Add an email address to the support page (the page now only says "open an issue on GitHub", and App Review prefers a contact email).
- If the review comes back with 4.3(a) (spam, as happened to Ahead): reply in the Resolution Center. Jero's content (250 lessons, 66 grapes, zoomable regional maps, wine journal with scanning) is not shared with any of your other apps.
