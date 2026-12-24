# Usage data

How Vaulty reports the way it's used, so decisions about what to improve can rest on numbers. It goes to Google
Analytics, in the Firebase project **Vaulty** (`vaulty-e33af`).

## The rules

1. **Nothing from the vault is ever sent.** No titles, details, names, dates, photos, PDFs, file names or searches. `UsageEvent` in
   [analytics.dart](lib/services/analytics.dart) only accepts switches, counts and fixed choices, and throws on text.
   Keep it that way: never add a constructor that takes a `String`.
2. **Counts are ranges**: 0, 1-3, 4-10, 11-30, 31-100, over 100.
3. **Nothing is sent before permission.** Both platforms ship with collection off, and the app turns it on. On iOS the
   app doesn't even start Firebase until then, because starting it registers the install with Google.
   - In the EU, the rest of the EEA, the UK and Switzerland, people are asked once, after first opening the vault. Swiping
     the question away counts as no. It goes by the phone's region, and by its time zone too, because the region often
     just follows the language.
   - India joins them from **13 May 2027 00:00 IST**, when the consent rules under the DPDP Act take full effect: region
     `IN`, or time zone `Asia/Kolkata` (or the old `Asia/Calcutta`). The date is in the code (`indiaAsksFrom` in
     [consent_region.dart](lib/services/consent_region.dart)), so it applies whatever version people run. Someone in India
     who never chose stops sending on that day and is asked once on their next launch; a choice already made stays.
     It's worked out once per launch, so a phone left running past midnight asks on its next start.
   - Elsewhere it's on by default. The welcome page says so.
   - Everyone can change it under **You → Share usage data**. Turning it off also deletes what's waiting to be sent and
     resets the analytics ID.
4. **No advertising.** The Android advertising ID, SSAID, Apple's vendor ID, ad attribution and ad personalisation are
   all off. Vaulty never asks for tracking permission on iOS, so the advertising ID isn't available there either.

## What's reported

**Screens**, as `screen_view`: the four tabs, adding and editing, an item, calendar import and the rest of
`AppScreen`. Each onboarding step is a screen, to show where people stop.

**Events**

| Event | Details | Answers |
|---|---|---|
| `capture_started` | `added_by`, `template` | Which way of adding people reach for |
| `item_added` | `added_by`, `category`, `has_date`, `repeats`, `is_secret`, `has_photo`, `has_pdf`, `has_person_or_tag` | What people keep. Compare with `capture_started` for how many give up |
| `item_edited` | as above, without `added_by` | |
| `edit_discarded` | `is_new` | Where adding falls through |
| `scan_finished` | `result`: nothing, text, date, failed | Whether scanning works |
| `pdf_import_finished` | `result`: nothing, text, date, locked, failed; `is_scan` | Whether Vaulty can read the PDFs people start an item from, and how many are scans |
| `pdf_added` | `is_new` (a new item, or one they already had) | How PDFs come in |
| `pdf_refused` | `reason`: too_big, not_a_pdf | Whether 10 MB is enough |
| `pdf_opened` | `result`: shown, not_here_yet, offline, failed; `has_password`, `downloaded` | Whether people come back to their documents, and whether opening works |
| `item_deleted`, `item_delete_undone`, `item_archived`, `item_unarchived` | | |
| `item_renewed` | `from_reminder` | Whether reminders lead to a renewal |
| `secret_revealed`, `detail_copied` | | What people open an item for |
| `vault_searched` | `found` (a range, never the words) | How often search comes up empty |
| `search_example_used` | | |
| `person_or_tag_renamed`, `person_or_tag_removed` | | |
| `person_added` | `has_photo` | How often people are added from the People row, and with a photo |
| `person_photo_changed` | `has_photo` (false when the photo was removed) | |
| `group_added` | `suggested` (one of Family, Work, Friends) | Whether people use groups, and the starting ones |
| `group_renamed`, `group_removed` | | |
| `person_groups_changed` | `groups` (how many the person is in now) | |
| `group_filter_picked` | `is_all` | Whether the group chips get used. Group names are never sent |
| `calendar_access_answered` | `granted` | |
| `calendar_sync_changed`, `calendar_radar_changed` | `turned_on` | Calendar linked or not |
| `calendar_imported` | `picked` | |
| `calendar_event_opened` | | |
| `reminder_opened` | `kind`: item; `is_snoozed` | Whether reminders bring people back, and whether ones they put off do |
| `reminder_button_tapped` | `button`: renewed, remind_tomorrow, remind_next_week; `days_left` (a range, or `passed`); `is_snoozed` | Which button people use, and how early. Many put off at 11-30 days left means reminders come too soon |
| `reminders_changed` | | |
| `app_lock_changed`, `theme_changed` | `turned_on`, `theme` | |
| `vault_deleted_all` | | Every memory deleted from You, on every phone and in the account |
| `plan_picked` | `period` (monthly, yearly) | Which price people choose. Compare with `plan_started` for how many finish paying |
| `plan_started` | `restored` | Paid plans that turned on. Never the price or the store's purchase number |
| `invite_shared` | | The share sheet was opened from Invite a friend. Never the code |
| `invite_entered` | | A friend's code was accepted. Never the code or whose it is |
| `rate_tapped`, `update_check_tapped`, `update_put_off` | | |
| `goal_picked` | `goal` | What people come for |
| `onboarding_finished` | `goals`, `app_lock` | |

"Remind me later" is tapped without the app opening, so it's noted on the phone (the button and the days, not the item)
and reported the next time Vaulty opens. Its time in reports is that opening, not the tap. Where usage data is off, the
note is dropped. A tap by someone who never opens Vaulty again is never reported.

Google Analytics adds its own: `first_open`, `session_start`, `user_engagement`, `app_update`, `app_remove` (Android), `os_update`.

**About the vault as a whole** (user properties, for comparing groups of people): `item_count`, `dated_count`,
`repeating_count`, `photo_count`, `pdf_count`, `people_count`, `calendar_sync`, `calendar_on_radar`, `app_lock`, `theme`,
`main_goal`. `photo_count` and `has_photo` leave PDFs out.

## Seeing the details in reports

Event names and screens show up by themselves. Details and user properties only show in reports once they're
registered as **custom dimensions**, and only from that day on. In Google Analytics: **Admin → Custom definitions →
Create custom dimension**. The free tier allows 50 for events and 25 for users.

These were registered on 14 December 2026:

| Scope | Names |
|---|---|
| User | `item_count`, `dated_count`, `repeating_count`, `photo_count`, `people_count`, `calendar_sync`, `calendar_on_radar`, `app_lock`, `theme`, `main_goal` |
| Event | `added_by`, `template`, `category`, `has_date`, `repeats`, `is_secret`, `has_photo`, `has_person_or_tag`, `is_new`, `result`, `found`, `granted`, `turned_on`, `picked`, `kind`, `goal` |

**Still to register**, for PDFs and reminder buttons (22 December 2026):

| Scope | Names |
|---|---|
| User | `pdf_count` |
| Event | `has_pdf`, `is_scan`, `reason`, `has_password`, `downloaded`, `button`, `days_left`, `is_snoozed`, `from_reminder` |

Still to register, once the paid plan is on sale (BILLING.md): `period` and `restored`, both for events.

Event data is kept for 2 months and user data for 14 (**Admin → Data retention**). PRIVACY.md quotes both, so change them
together.

## Adding an event

1. Add a constructor to `UsageEvent`, and call `Analytics.track` where the thing happens. Changes to a setting go in
   `settingsEvents` ([usage_state.dart](lib/state/usage_state.dart)) instead, so they're caught wherever it's flipped.
2. Add it to `everyEvent` in `test/analytics_test.dart`, which checks Google's limits and that nothing from an item gets in.
3. Open new pages with `screenRoute(AppScreen.x, …)`, and sheets with `showVSheet(…, screen: AppScreen.x)`.
4. Add it to the table above, and register any new detail as a custom dimension. If it's a new kind of information, update PRIVACY.md and STORE_PRIVACY.md first.

## Checking it

Debug builds send nothing and print what they would send (`usage: …`). To send from a debug build, or to watch any build
live in Firebase's **DebugView**:

```bash
flutter run --dart-define=ANALYTICS=true
```

```bash
adb shell setprop debug.firebase.analytics.app com.apex.vaulty.vaulty
```

On iOS, add the launch argument `-FIRDebugEnabled` in Xcode's scheme. Set the Android property to `.none.`, or launch
iOS once with `-FIRDebugDisabled`, to stop.

To see who gets asked without changing the emulator's region, time zone or clock, debug builds take these (release
builds ignore them):

```bash
flutter run --dart-define=USAGE_COUNTRY=IN --dart-define=USAGE_ZONE=Asia/Kolkata \
  --dart-define=USAGE_NOW=2027-05-13T00:00:00+05:30
```

With `USAGE_NOW` before that date the question doesn't appear; from it on, it appears once on the home screen for
someone who hasn't chosen. To see it again, clear the app's data or reinstall.

In the iOS Simulator, uploads after the first failed on iOS 18.4 (`-1005` and `-1017` network errors) and all worked on
18.3, with the same build. Prefer a real phone, or an older simulator.

## The setup files

`android/app/google-services.json` and [firebase_ios.dart](lib/services/firebase_ios.dart) say which Firebase project to
send to. They're in the repository because builds need them. Google doesn't treat what's in them as secret: they ship
inside every copy of the app.

**Don't add `GoogleService-Info.plist` to the iOS app**, whatever Firebase's setup guide or `flutterfire configure` says.
With it there, Firebase starts by itself at launch, before anyone is asked. Copy its values to `firebase_ios.dart` instead.

## Two copies of Google's helpers on iOS

ML Kit comes through CocoaPods and Firebase through Swift Package Manager, and each brings its own GoogleUtilities and
Promises. iOS uses whichever copy loads first and logs `Class GUL… is implemented in both …` at launch. That's harmless
while the two versions match closely, so after updating either one, compare `ios/Podfile.lock` with
`ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved` and bring them level:

```bash
cd ios && pod update GoogleUtilities PromisesObjC
```

It goes away once ML Kit's plugin supports Swift Package Manager.
